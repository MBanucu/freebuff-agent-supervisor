package main

// Snapshotting a recording (#695). A cast is a stream of chunks, not a screen:
// to answer "what did the pane show at 12.5s?" the events up to that second are
// drawn again. The dashboard already does that in xterm.js, but the CLI and an
// MCP tool cannot reach a browser, so the daemon keeps one small screen here and
// all three callers read the same rows.
//
// Only asciinema v3 is read. Its `[interval, "o", text]` events measure each
// interval from the one before, so the timestamp is the running sum. Its
// `[interval, "r", "COLSxROWS"]` events move the grid to a new size (#699),
// which is how a pane that was resized while it ran is drawn at the size it
// really had. The old v2 clock is absolute and is not applied: a recording
// whose header says anything else is refused by its version instead of being
// drawn with the wrong times.
//
// This is not a terminal emulator for arbitrary programs; it is the smallest
// fixed grid that draws what a pane's recording holds — text, CR/LF/BS/TAB,
// wraparound and scrolling, cursor addressing, erase, insert/delete, saved
// cursor, scroll regions and the alternate screen. Colour and the rest of SGR
// are ignored because a snapshot is text. The grid is the geometry the cast
// header names, so a reader gets the screen the pane had, not one re-wrapped
// for the reader.

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"
)

// castSnapshot is one rendering: the geometry the recording ran at, the time of
// the last event drawn, and the visible rows.
type castSnapshot struct {
	Cols  int
	Rows  int
	At    float64
	Lines []string
}

// castOp is one step of a recording: a resize to apply, or output to draw.
type castOp struct {
	text   string
	cols   int
	rows   int
	resize bool
}

// castFile resolves a store row's recording inside the recordings directory.
// The path comes from the store, never from the request, and a row that names
// something outside that directory resolves to nothing: snapshot reads only a
// file this daemon wrote.
func castFile(root, rel string) (string, bool) {
	if rel == "" {
		return "", false
	}
	path := filepath.Join(root, filepath.FromSlash(rel))
	within, err := filepath.Rel(castDir(root), path)
	if err != nil || within == ".." || strings.HasPrefix(within, ".."+string(filepath.Separator)) {
		return "", false
	}
	return path, true
}

// snapshotCast reads a v3 recording and draws the screen it had at `at`
// seconds. `at` may be +Inf, which is the end of the recording; a time past the
// end is the end too. An incomplete last line is ignored, so a live recording
// snapshots as far as it has been written.
func snapshotCast(path string, at float64) (castSnapshot, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return castSnapshot{}, err
	}
	var header struct {
		Version int `json:"version"`
		Term    struct {
			Cols int `json:"cols"`
			Rows int `json:"rows"`
		} `json:"term"`
	}
	var ops []castOp
	total := 0.0
	seenHeader := false
	for _, line := range strings.Split(string(raw), "\n") {
		line = strings.TrimSuffix(line, "\r")
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if !seenHeader {
			seenHeader = true
			if err := json.Unmarshal([]byte(line), &header); err != nil {
				return castSnapshot{}, fmt.Errorf("the recording has no header: %v", err)
			}
			if header.Version != 3 {
				return castSnapshot{}, fmt.Errorf("the recording is asciinema v%d; snapshot reads v3", header.Version)
			}
			continue
		}
		var ev []any
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			// A recording still being written can end in a half line; the
			// events before it are what the reader gets.
			break
		}
		if len(ev) < 3 {
			continue
		}
		interval, ok := ev[0].(float64)
		if !ok || interval < 0 || math.IsNaN(interval) {
			continue
		}
		if total+interval > at {
			break
		}
		total += interval
		payload, _ := ev[2].(string)
		switch ev[1] {
		case "o":
			ops = append(ops, castOp{text: payload})
		case "r":
			if c, r, ok := parseCastSize(payload); ok {
				ops = append(ops, castOp{cols: c, rows: r, resize: true})
			}
		}
	}
	if !seenHeader {
		return castSnapshot{}, fmt.Errorf("the recording is empty")
	}
	cols, rows := header.Term.Cols, header.Term.Rows
	if cols <= 0 || cols > 1000 {
		cols = 80
	}
	if rows <= 0 || rows > 500 {
		rows = 24
	}
	screen := newScreen(cols, rows)
	for _, op := range ops {
		if op.resize {
			screen.resize(op.cols, op.rows)
			continue
		}
		screen.write(op.text)
	}
	return castSnapshot{Cols: screen.cols, Rows: screen.rows, At: total, Lines: screen.lines()}, nil
}

// parseCastSize reads a v3 resize event's `COLSxROWS` payload. A size outside
// the bounds a header is held to is ignored, exactly as a bad header is.
func parseCastSize(v string) (cols, rows int, ok bool) {
	colsPart, rowsPart, cut := strings.Cut(v, "x")
	if !cut {
		return 0, 0, false
	}
	cols, errCols := strconv.Atoi(colsPart)
	rows, errRows := strconv.Atoi(rowsPart)
	if errCols != nil || errRows != nil || cols <= 0 || rows <= 0 || cols > 1000 || rows > 500 {
		return 0, 0, false
	}
	return cols, rows, true
}

// screen is one fixed grid and the cursor over it. A cell is 0 when nothing was
// drawn there, which is also what the second half of a wide rune holds: the
// snapshot is text, so a wide rune is one rune in one string.
type screen struct {
	cols, rows int
	cells      [][]rune
	x, y       int
	pending    bool
	savedX     int
	savedY     int
	top        int
	bottom     int
	// alt is the alternate buffer, which a full-screen client switches to and
	// back from. The main grid and the cursor are kept until it leaves.
	alt      bool
	altCells [][]rune
	altX     int
	altY     int
}

func newScreen(cols, rows int) *screen {
	s := &screen{cols: cols, rows: rows}
	s.cells = blankGrid(cols, rows)
	s.bottom = rows - 1
	return s
}

func blankGrid(cols, rows int) [][]rune {
	grid := make([][]rune, rows)
	for y := range grid {
		grid[y] = make([]rune, cols)
	}
	return grid
}

func (s *screen) lines() []string {
	out := make([]string, s.rows)
	for y := 0; y < s.rows; y++ {
		// A blank cell is a space, not something to drop: leading indentation
		// is part of the screen, and only the trailing blanks are trimmed.
		line := make([]rune, len(s.cells[y]))
		for x, r := range s.cells[y] {
			if r == 0 {
				r = ' '
			}
			line[x] = r
		}
		out[y] = strings.TrimRight(string(line), " ")
	}
	return out
}

// resize moves the grid to the size a v3 `r` event names (#699). The cells
// that still fit stay where they were, which is what a full-screen client
// redraws over; the recording's own redraw is the authority for the rest.
func (s *screen) resize(cols, rows int) {
	if cols <= 0 || rows <= 0 || (cols == s.cols && rows == s.rows) {
		return
	}
	s.cells = resizedGrid(s.cells, s.cols, cols, rows)
	if s.altCells != nil {
		s.altCells = resizedGrid(s.altCells, s.cols, cols, rows)
	}
	s.cols, s.rows = cols, rows
	if s.x >= cols {
		s.x = cols - 1
	}
	if s.y >= rows {
		s.y = rows - 1
	}
	if s.altX >= cols {
		s.altX = cols - 1
	}
	if s.altY >= rows {
		s.altY = rows - 1
	}
	s.pending = false
	s.top, s.bottom = 0, rows-1
}

// resizedGrid copies the rows and columns that fit into a grid of the new
// size; the remainder is blank.
func resizedGrid(old [][]rune, oldCols, cols, rows int) [][]rune {
	grid := blankGrid(cols, rows)
	for y := 0; y < rows && y < len(old); y++ {
		copy(grid[y], old[y][:min(cols, oldCols)])
	}
	return grid
}

func (s *screen) moveTo(x, y int) {
	if x < 0 {
		x = 0
	}
	if x >= s.cols {
		x = s.cols - 1
	}
	if y < 0 {
		y = 0
	}
	if y >= s.rows {
		y = s.rows - 1
	}
	s.x, s.y, s.pending = x, y, false
}

func (s *screen) lineFeed() {
	if s.y == s.bottom {
		s.scrollUp(1)
		return
	}
	if s.y < s.rows-1 {
		s.y++
	}
}

func (s *screen) tab() {
	next := (s.x/8 + 1) * 8
	if next >= s.cols {
		next = s.cols - 1
	}
	s.x = next
}

// put draws one printable rune, wrapping when the previous one filled the
// last column and scrolling when the wrap runs off the bottom.
func (s *screen) put(r rune) {
	width := runeWidth(r)
	if width == 0 {
		return
	}
	if s.pending {
		s.x = 0
		s.lineFeed()
		s.pending = false
	}
	if width == 2 && s.x == s.cols-1 {
		s.x = 0
		s.lineFeed()
	}
	s.cells[s.y][s.x] = r
	if width == 2 && s.x+1 < s.cols {
		s.cells[s.y][s.x+1] = 0
	}
	s.x += width
	if s.x >= s.cols {
		s.x = s.cols - 1
		s.pending = true
	}
}

func (s *screen) scrollUp(n int) {
	if s.top > s.bottom {
		return
	}
	if n > s.bottom-s.top+1 {
		n = s.bottom - s.top + 1
	}
	for i := 0; i < n; i++ {
		copy(s.cells[s.top:s.bottom], s.cells[s.top+1:s.bottom+1])
		s.cells[s.bottom] = make([]rune, s.cols)
	}
}

func (s *screen) scrollDown(n int) {
	if s.top > s.bottom {
		return
	}
	if n > s.bottom-s.top+1 {
		n = s.bottom - s.top + 1
	}
	for i := 0; i < n; i++ {
		copy(s.cells[s.top+1:s.bottom+1], s.cells[s.top:s.bottom])
		s.cells[s.top] = make([]rune, s.cols)
	}
}

func (s *screen) eraseDisplay(mode int) {
	blank := func(y int) { s.cells[y] = make([]rune, s.cols) }
	switch mode {
	case 1:
		for y := 0; y < s.y; y++ {
			blank(y)
		}
		for x := 0; x <= s.x && x < s.cols; x++ {
			s.cells[s.y][x] = 0
		}
	case 2, 3:
		for y := 0; y < s.rows; y++ {
			blank(y)
		}
	default:
		for x := s.x; x < s.cols; x++ {
			s.cells[s.y][x] = 0
		}
		for y := s.y + 1; y < s.rows; y++ {
			blank(y)
		}
	}
	s.pending = false
}

func (s *screen) eraseLine(mode int) {
	row := s.cells[s.y]
	switch mode {
	case 1:
		for x := 0; x <= s.x && x < s.cols; x++ {
			row[x] = 0
		}
	case 2:
		for x := range row {
			row[x] = 0
		}
	default:
		for x := s.x; x < s.cols; x++ {
			row[x] = 0
		}
	}
	s.pending = false
}

func (s *screen) eraseChars(n int) {
	for x := s.x; x < s.x+n && x < s.cols; x++ {
		s.cells[s.y][x] = 0
	}
	s.pending = false
}

func (s *screen) insertChars(n int) {
	row := s.cells[s.y]
	for x := s.cols - 1; x >= s.x+n; x-- {
		row[x] = row[x-n]
	}
	for x := s.x; x < s.x+n && x < s.cols; x++ {
		row[x] = 0
	}
	s.pending = false
}

func (s *screen) deleteChars(n int) {
	row := s.cells[s.y]
	for x := s.x; x < s.cols; x++ {
		if x+n < s.cols {
			row[x] = row[x+n]
		} else {
			row[x] = 0
		}
	}
	s.pending = false
}

func (s *screen) insertLines(n int) {
	if s.y < s.top || s.y > s.bottom {
		return
	}
	if n > s.bottom-s.y+1 {
		n = s.bottom - s.y + 1
	}
	for i := 0; i < n; i++ {
		copy(s.cells[s.y+1:s.bottom+1], s.cells[s.y:s.bottom])
		s.cells[s.y] = make([]rune, s.cols)
	}
	s.moveTo(0, s.y)
}

func (s *screen) deleteLines(n int) {
	if s.y < s.top || s.y > s.bottom {
		return
	}
	if n > s.bottom-s.y+1 {
		n = s.bottom - s.y + 1
	}
	for i := 0; i < n; i++ {
		copy(s.cells[s.y:s.bottom], s.cells[s.y+1:s.bottom+1])
		s.cells[s.bottom] = make([]rune, s.cols)
	}
	s.moveTo(0, s.y)
}

func (s *screen) setRegion(top, bottom int) {
	if top < 1 {
		top = 1
	}
	if bottom > s.rows {
		bottom = s.rows
	}
	if top >= bottom {
		top, bottom = 1, s.rows
	}
	s.top, s.bottom = top-1, bottom-1
	s.moveTo(0, 0)
}

// enterAlt and leaveAlt are the alternate screen a full-screen client draws on.
// The buffer is swapped rather than cleared so leaving it puts the shell's own
// screen back, as xterm does.
func (s *screen) enterAlt() {
	if s.alt {
		return
	}
	s.alt = true
	s.altCells, s.altX, s.altY = s.cells, s.x, s.y
	s.cells = blankGrid(s.cols, s.rows)
	s.x, s.y, s.pending = 0, 0, false
}

func (s *screen) leaveAlt() {
	if !s.alt {
		return
	}
	s.alt = false
	s.cells = s.altCells
	s.altCells = nil
	s.x, s.y, s.pending = s.altX, s.altY, false
}

// write draws a whole chunk. A chunk is one pane read, so the parser carries no
// state between calls except the screen itself.
func (s *screen) write(text string) {
	runes := []rune(text)
	for i := 0; i < len(runes); i++ {
		switch r := runes[i]; {
		case r == 0x1b:
			i = s.escape(runes, i+1)
		case r == 0x9b:
			i = s.control(runes, i+1)
		case r == '\r':
			s.x, s.pending = 0, false
		case r == '\n':
			s.lineFeed()
			s.pending = false
		case r == '\b':
			if s.x > 0 {
				s.x--
			}
			s.pending = false
		case r == '\t':
			s.tab()
			s.pending = false
		case r < 0x20 || r == 0x7f:
			// BEL, NUL and the rest of C0 draw nothing.
		default:
			s.put(r)
		}
	}
}

// escape consumes the sequence that starts after ESC and returns the index of
// its last rune.
func (s *screen) escape(runes []rune, i int) int {
	if i >= len(runes) {
		return i
	}
	switch runes[i] {
	case '[':
		return s.control(runes, i+1)
	case ']': // OSC: a title, a link, a clipboard write
		for j := i + 1; j < len(runes); j++ {
			if runes[j] == '\a' {
				return j
			}
			if runes[j] == 0x1b && j+1 < len(runes) && runes[j+1] == '\\' {
				return j + 1
			}
		}
		return len(runes) - 1
	case 'P', 'X', '^', '_': // DCS, SOS, PM, APC
		for j := i + 1; j < len(runes); j++ {
			if runes[j] == '\a' {
				return j
			}
			if runes[j] == 0x1b && j+1 < len(runes) && runes[j+1] == '\\' {
				return j + 1
			}
		}
		return len(runes) - 1
	case '(', ')', '*', '+', '-', '.', '/':
		return i + 1 // a charset designation: one more rune, then text
	case '7':
		s.savedX, s.savedY = s.x, s.y
	case '8':
		s.moveTo(s.savedX, s.savedY)
	case 'c':
		s.cells = blankGrid(s.cols, s.rows)
		s.top, s.bottom = 0, s.rows-1
		s.alt = false
		s.altCells = nil
		s.moveTo(0, 0)
	}
	return i
}

// control consumes a CSI sequence: the parameters run to a final byte in
// 0x40..0x7e, which is the operation.
func (s *screen) control(runes []rune, i int) int {
	start := i
	for i < len(runes) && !(runes[i] >= 0x40 && runes[i] <= 0x7e) {
		i++
	}
	if i >= len(runes) {
		return len(runes)
	}
	s.csi(string(runes[start:i]), runes[i])
	return i
}

func (s *screen) csi(params string, final rune) {
	private := false
	if params != "" {
		switch params[0] {
		case '?', '>', '!', '=':
			private = true
		}
	}
	args := csiArgs(params)
	arg := func(i, def int) int {
		if i < len(args) && args[i] > 0 {
			return args[i]
		}
		return def
	}
	// Private modes are h/l only in what matters here: the alternate screen.
	if private {
		if final == 'h' || final == 'l' {
			alt := false
			for _, n := range args {
				if n == 47 || n == 1047 || n == 1049 {
					alt = true
				}
			}
			if alt {
				if final == 'h' {
					s.enterAlt()
				} else {
					s.leaveAlt()
				}
			}
		}
		return
	}
	switch final {
	case 'A':
		s.moveTo(s.x, s.y-arg(0, 1))
	case 'B':
		s.moveTo(s.x, s.y+arg(0, 1))
	case 'C':
		s.moveTo(s.x+arg(0, 1), s.y)
	case 'D':
		s.moveTo(s.x-arg(0, 1), s.y)
	case 'E':
		s.moveTo(0, s.y+arg(0, 1))
	case 'F':
		s.moveTo(0, s.y-arg(0, 1))
	case 'G', '`':
		s.moveTo(arg(0, 1)-1, s.y)
	case 'd':
		s.moveTo(s.x, arg(0, 1)-1)
	case 'H', 'f':
		s.moveTo(arg(1, 1)-1, arg(0, 1)-1)
	case 'J':
		s.eraseDisplay(arg(0, 0))
	case 'K':
		s.eraseLine(arg(0, 0))
	case 'L':
		s.insertLines(arg(0, 1))
	case 'M':
		s.deleteLines(arg(0, 1))
	case '@':
		s.insertChars(arg(0, 1))
	case 'P':
		s.deleteChars(arg(0, 1))
	case 'X':
		s.eraseChars(arg(0, 1))
	case 'S':
		s.scrollUp(arg(0, 1))
	case 'T':
		s.scrollDown(arg(0, 1))
	case 'r':
		s.setRegion(arg(0, 1), arg(1, s.rows))
	case 's':
		s.savedX, s.savedY = s.x, s.y
	case 'u':
		s.moveTo(s.savedX, s.savedY)
	}
}

// csiArgs reads the `;`-separated numbers of a CSI sequence. An empty or
// unreadable field is 0, which every caller reads as "the default".
func csiArgs(params string) []int {
	if params == "" {
		return nil
	}
	fields := strings.Split(params, ";")
	args := make([]int, len(fields))
	for i, field := range fields {
		field = strings.TrimLeft(field, "?><!=")
		if field == "" {
			continue
		}
		n, err := strconv.Atoi(field)
		if err != nil {
			continue
		}
		args[i] = n
	}
	return args
}

// runeWidth is the number of cells a rune occupies: 0 for a combining mark, 2
// for the East Asian and emoji ranges a pane can draw, and 1 otherwise. The
// ranges are the common wide blocks, not a full Unicode table: a snapshot is
// text, and a wrong width costs a column, not the contents.
func runeWidth(r rune) int {
	if r == 0 || unicode.Is(unicode.Mn, r) || unicode.Is(unicode.Me, r) || unicode.Is(unicode.Cf, r) {
		return 0
	}
	switch {
	case r >= 0x1100 && r <= 0x115f,
		r >= 0x2e80 && r <= 0xa4cf,
		r >= 0xac00 && r <= 0xd7a3,
		r >= 0xf900 && r <= 0xfaff,
		r >= 0xfe30 && r <= 0xfe6f,
		r >= 0xff00 && r <= 0xff60,
		r >= 0xffe0 && r <= 0xffe6,
		r >= 0x1f300 && r <= 0x1f64f,
		r >= 0x1f900 && r <= 0x1f9ff,
		r >= 0x20000 && r <= 0x3fffd:
		return 2
	}
	return 1
}
