package main

// Recording a session (#647). A stopped session keeps no screen: tmux has no
// pane to capture, so "replay" can only mean a recording made while the
// session ran. The pane watcher is already handed every byte the pane draws —
// that is how it knows the pane moved at all — so the recording is one file
// beside the store and no second pipe. The format is asciinema's v3 cast: a
// JSON header naming the geometry, then one `[interval, "o", text]` line per
// chunk, which is what the page plays back.
//
// v3 measures each event from the one before it rather than from the recording's
// start, so a resumed run does not have to remember where the clock was — only
// when the last chunk was written, which the file's own mtime holds. The
// intervals are rounded to milliseconds with the rounding error carried into
// the next one (the v3 spec's advice), so a long recording does not drift.
//
// A pane can be resized while it runs (#699), so the header is not the whole
// story: the recorder asks tmux for the pane's content size before a chunk, at
// most once per castSizeEvery, and writes a v3 `[interval, "r", "COLSxROWS"]`
// event when it changed. A restarted daemon that appends to a cast emits the
// current size at once when it differs from the header. The header holds the
// content size the run began at — window_width by window_height — not the
// attached client's terminal, whose extra row is tmux's status line and not
// part of what `pipe-pane` records.
//
// A cast is opened when a session starts and closed when its pane goes away. It
// is named after the run, not after the session, so resuming a name keeps the
// previous run's recording instead of overwriting it; the store row names the
// file that belongs to the run it describes.
//
// A cast is readable while the run is still going (#691): the file may end in a
// half-written line, so a reader takes the lines that parse and stops at the
// last complete event. That is what the dashboard's replay does for a live
// session, and "the end of the recording" there means "recorded so far".

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// castDirName is the directory under the root that holds the recordings. It is
// runtime state beside the store, the journal and the lock, and like them it is
// not project content.
const castDirName = ".supd-casts"

// castMinFree is the percentage of the filesystem a recording must leave free.
// There is no size cap: a pane that streams for hours is recorded for as long
// as the phone has room, and the file stops growing only when the disk itself
// is nearly full — at which point it is left as it stands, still valid up to
// its last whole line.
const castMinFree = 10

// castCheckEvery is how many bytes are written between two looks at the disk.
// A statfs per chunk would cost more than the write it guards.
const castCheckEvery = 1 << 20

// castSizeEvery bounds how often a recording looks at the pane's geometry. A
// `display-message` per chunk would cost more than the resize it guards, and a
// pane cannot usefully resize faster than this.
const castSizeEvery = 500 * time.Millisecond

// castDisk reports the free and total bytes of the filesystem holding path.
// It is a variable so a test can put the phone near full without filling one.
var castDisk = diskFree

// diskFree is statfs: Bavail rather than Bfree, since the blocks only root may
// use are not room a recording can count on.
func diskFree(path string) (free, total int64, err error) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		return 0, 0, err
	}
	return int64(st.Bavail) * int64(st.Bsize), int64(st.Blocks) * int64(st.Bsize), nil
}

// lowDisk says the filesystem is below castMinFree. A statfs that fails is not
// a full disk: the recording goes on rather than stopping on a guess.
func lowDisk(dir string) bool {
	free, total, err := castDisk(dir)
	if err != nil || total <= 0 {
		return false
	}
	return free*100 < total*castMinFree
}
func castDir(root string) string {
	return filepath.Join(root, castDirName)
}

// tmuxPaneSize is the pane's content size: the cells the recorded bytes are
// drawn into. It is not tmuxWindowSize, which answers for an attached client's
// terminal and adds the status row; `pipe-pane` records the pane alone (#699).
func tmuxPaneSize(tmux, tmuxName string) (cols, rows int, ok bool) {
	out, err := exec.Command(tmux, "display-message", "-p", "-t", tmuxName,
		"#{window_width}x#{window_height}").Output()
	if err != nil {
		return 0, 0, false
	}
	parts := strings.Split(strings.TrimSpace(string(out)), "x")
	if len(parts) < 2 {
		return 0, 0, false
	}
	cols, errCols := strconv.Atoi(parts[0])
	rows, errRows := strconv.Atoi(parts[1])
	if errCols != nil || errRows != nil || cols <= 0 || rows <= 0 {
		return 0, 0, false
	}
	return cols, rows, true
}

// castWriter is one session's recording. write is called from the pane
// watcher's single reader goroutine, and close from whichever goroutine ends
// the session, so the file has a mutex rather than an assumption.
type castWriter struct {
	mu   sync.Mutex
	file *os.File
	// last is when the previous chunk was drawn; each v3 event's interval is
	// measured from it. carry is the sub-millisecond part of the previous
	// interval, added to the next one so rounding does not accumulate.
	last time.Time
	// start and legacyV2 keep a recording that began before v3 readable:
	// its file is already v2, whose events are absolute, so appending
	// continues in v2 rather than mixing the two clocks.
	start    time.Time
	legacyV2 bool
	carry    time.Duration
	path     string
	// cols and rows are the geometry the next chunk is drawn at. A v3 cast
	// follows a resize with an `r` event (#699): the header names the size the
	// run started at, and every later size is a line of its own.
	cols int
	rows int
	// size counts the bytes written and checked is where the last look at
	// the disk was taken, so the free-space test runs once per MiB rather
	// than once per chunk.
	size    int
	checked int
	// full says the disk fell below castMinFree: the file is left as it
	// stands, still a valid cast up to its last line.
	full bool
	err  error
}

// openCast creates the recording for one run of a session.
func openCast(root, name string, cols, rows int) (*castWriter, error) {
	return openCastFor(root, name, cols, rows, "")
}

// openCastFor is openCast for a session that may already be recording: `rel`
// is the row's cast, and a file that is still there is appended to rather than
// replaced. A daemon that restarts says nothing about the session — the pane is
// the same pane, mid-run — so the recording continues where it stopped instead
// of splitting the run in two and leaving the first half unreachable.
func openCastFor(root, name string, cols, rows int, rel string) (*castWriter, error) {
	if rel != "" {
		path := filepath.Join(root, filepath.FromSlash(rel))
		if within, err := filepath.Rel(castDir(root), path); err == nil &&
			within != ".." && !strings.HasPrefix(within, ".."+string(filepath.Separator)) {
			if info, err := os.Stat(path); err == nil && info.Size() > 0 {
				w, err := appendCast(path, info.Size())
				if err != nil {
					return nil, err
				}
				// The pane may have been resized while the daemon was away,
				// and the header still names the size the run began at. Mark
				// the new size before the next chunk is written.
				if !w.legacyV2 && cols > 0 && rows > 0 && (w.cols != cols || w.rows != rows) {
					w.resize(cols, rows, time.Now())
				}
				return w, nil
			}
		}
	}
	return createCast(root, name, cols, rows)
}

// appendCast continues a cast: the file is opened for appending and the
// recording's clock restarts where the last event left it, so the player sees
// one continuous run rather than a second header in the middle. A v3 file's
// intervals start again from the moment the previous chunk landed (the file's
// mtime), which is the gap the reader saw; a v2 file made before the upgrade is
// continued in its own absolute clock.
func appendCast(path string, size int64) (*castWriter, error) {
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, fmt.Errorf("cast: %v", err)
	}
	now := time.Now()
	w := &castWriter{file: file, path: path, size: int(size), last: now, start: now}
	w.cols, w.rows = castGeometry(path)
	if castVersion(path) == 2 {
		w.legacyV2 = true
		if last := lastCastTime(path, size); last > 0 {
			w.start = now.Add(-time.Duration(last * float64(time.Second)))
		}
		return w, nil
	}
	if info, err := os.Stat(path); err == nil && info.ModTime().Before(now) {
		w.last = info.ModTime()
	}
	return w, nil
}

// castGeometry reads a cast's header for the size its run started at. A file
// that cannot be read answers 0, which the resize check treats as unknown.
func castGeometry(path string) (cols, rows int) {
	file, err := os.Open(path)
	if err != nil {
		return 0, 0
	}
	defer file.Close()
	line, _ := bufio.NewReader(file).ReadString('\n')
	var header struct {
		Term struct {
			Cols int `json:"cols"`
			Rows int `json:"rows"`
		} `json:"term"`
		Width  int `json:"width"`
		Height int `json:"height"`
	}
	if json.Unmarshal([]byte(line), &header) != nil {
		return 0, 0
	}
	cols, rows = header.Term.Cols, header.Term.Rows
	if cols == 0 {
		cols, rows = header.Width, header.Height
	}
	return cols, rows
}

// castVersion reads a cast's first line for the format it names. A file that
// cannot be read or has no version answers 0, which is treated as a v3 file:
// the writer is the only thing that appends, and it writes v3.
func castVersion(path string) int {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	line, _ := bufio.NewReader(file).ReadString('\n')
	var header struct {
		Version int `json:"version"`
	}
	if json.Unmarshal([]byte(line), &header) != nil {
		return 0
	}
	return header.Version
}

// lastCastTime reads the tail of a cast for its last chunk's time. A file that
// cannot be read or whose last line is not a whole one answers 0: the recording
// then continues from now, which is where it would have continued anyway.
func lastCastTime(path string, size int64) float64 {
	const tail = 8 << 10
	if size > tail {
		size = tail
	}
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	if _, err := file.Seek(-size, io.SeekEnd); err != nil {
		return 0
	}
	raw, err := io.ReadAll(file)
	if err != nil {
		return 0
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	for i := len(lines) - 1; i >= 0; i-- {
		if lines[i] == "" {
			continue
		}
		var ev []any
		if err := json.Unmarshal([]byte(lines[i]), &ev); err != nil || len(ev) < 3 {
			return 0
		}
		at, ok := ev[0].(float64)
		if !ok {
			return 0
		}
		return at
	}
	return 0
}

// createCast writes a new recording and its header. The header carries
// the geometry the pane had when the recording started, so a player that knows
// nothing else can still draw the right screen: cols and rows are the size the
// session ran at, not the size of whatever reads it later.
func createCast(root, name string, cols, rows int) (*castWriter, error) {
	dir := castDir(root)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("cast: %v", err)
	}
	if cols <= 0 {
		cols = 80
	}
	if rows <= 0 {
		rows = 24
	}
	// The run's own name; a second run in the same second adds a counter
	// rather than replacing the first run's recording.
	base := fmt.Sprintf("%s-%d", sanitizeName(name), time.Now().Unix())
	var file *os.File
	var path string
	for n := 0; n < 100; n++ {
		path = filepath.Join(dir, base)
		if n > 0 {
			path = fmt.Sprintf("%s-%d", filepath.Join(dir, base), n)
		}
		path += ".cast"
		var err error
		file, err = os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
		if err == nil {
			break
		}
		if !os.IsExist(err) {
			return nil, fmt.Errorf("cast: %v", err)
		}
		file = nil
	}
	if file == nil {
		return nil, fmt.Errorf("cast: cannot name a file for %s", name)
	}
	now := time.Now()
	header := struct {
		Version int `json:"version"`
		Term    struct {
			Cols int `json:"cols"`
			Rows int `json:"rows"`
		} `json:"term"`
		Timestamp int64  `json:"timestamp"`
		Title     string `json:"title"`
	}{Version: 3, Timestamp: now.Unix(), Title: "supd session " + name}
	header.Term.Cols, header.Term.Rows = cols, rows
	line, err := json.Marshal(header)
	if err != nil {
		file.Close()
		os.Remove(path)
		return nil, fmt.Errorf("cast: %v", err)
	}
	line = append(line, '\n')
	if _, err := file.Write(line); err != nil {
		file.Close()
		os.Remove(path)
		return nil, fmt.Errorf("cast: %v", err)
	}
	return &castWriter{file: file, start: now, last: now, path: path, size: len(line), cols: cols, rows: rows}, nil
}

// write records one chunk. The pane watcher hands over the buffer it just read
// into, so the chunk is encoded here and not kept. An error is remembered and
// the recording goes on: a disk that filled is not a reason to stop watching
// the pane.
func (w *castWriter) write(chunk []byte, at time.Time) {
	if len(chunk) == 0 {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.file == nil || w.full || w.err != nil {
		return
	}
	w.emitLocked(w.gapLocked(at), "o", string(chunk))
}

// resize records the pane's new geometry as the v3 `r` event a player expects
// (#699), measured on the same clock as an output chunk. A v2 file has no
// resize event and is left alone: its header is all a v2 reader knows.
func (w *castWriter) resize(cols, rows int, at time.Time) {
	if cols <= 0 || rows <= 0 || cols == w.cols && rows == w.rows {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.file == nil || w.full || w.err != nil || w.legacyV2 {
		return
	}
	w.cols, w.rows = cols, rows
	w.emitLocked(w.gapLocked(at), "r", fmt.Sprintf("%dx%d", cols, rows))
}

// gapLocked is the interval this event sits at, and advances the recording's
// clock to it. v3 measures from the previous event and carries the rounding
// error into the next one; v2 is absolute from the run's start.
func (w *castWriter) gapLocked(at time.Time) float64 {
	if w.legacyV2 {
		seconds := at.Sub(w.start).Seconds()
		if seconds < 0 {
			return 0
		}
		return seconds
	}
	gap := at.Sub(w.last) + w.carry
	if gap < 0 {
		gap = 0
		w.carry = 0
	} else {
		w.carry = gap - gap.Round(time.Millisecond)
	}
	w.last = at
	return gap.Round(time.Millisecond).Seconds()
}

// emitLocked appends one whole v3 event line, with the free-space check the
// writer makes once per MiB. It is called with the lock held.
func (w *castWriter) emitLocked(seconds float64, kind, payload string) {
	data, err := json.Marshal([]any{seconds, kind, payload})
	if err != nil {
		w.err = err
		return
	}
	data = append(data, '\n')
	if w.size-w.checked >= castCheckEvery {
		w.checked = w.size
		if lowDisk(filepath.Dir(w.path)) {
			// The disk is nearly full: the recording ends here, whole
			// lines only, and the pane keeps being watched.
			w.full = true
			return
		}
	}
	if _, err := w.file.Write(data); err != nil {
		w.err = err
		return
	}
	w.size += len(data)
}

// filled says the recording stopped because the disk filled, so the daemon can
// say why the tail of a run has no replay.
func (w *castWriter) filled() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.full
}

// close ends the recording. It is idempotent, because a stop command and a
// pane that died both reach it.
func (w *castWriter) close() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.file == nil {
		return
	}
	w.file.Close()
	w.file = nil
}

// rel is the recording's path as the store keeps it: relative to the root, so
// the store stays readable if the checkout moves.
func (w *castWriter) rel(root string) string {
	path, err := filepath.Rel(root, w.path)
	if err != nil {
		return w.path
	}
	return path
}

// beginRecording records a session that has just started. It runs beside the
// verb that started the pane because that verb holds the daemon's lock, and the
// recording writes the row's cast path under it: the session is already live,
// so the few milliseconds before the pipe is opened cost the client's own
// startup banner and nothing a reader would miss.
func (d *daemon) beginRecording(name, tmuxName string) {
	go d.startRecording(name, tmuxName)
}

// startRecording opens the cast for a live session and points its pane's pipe
// at it. A session that stopped between the verb and this call has nothing to
// record, and a pane that is gone fails the liveness check rather than leaving
// a file behind.
func (d *daemon) startRecording(name, tmuxName string) {
	d.recordMu.Lock()
	defer d.recordMu.Unlock()
	if d.tmux == "" || tmuxName == "" || !execOK(d.tmux, "has-session", "-t", tmuxName) {
		return
	}
	d.mu.Lock()
	sess, known := d.store.get(name)
	existing := ""
	if known && !sess.Archived {
		existing = sess.Cast
	}
	d.mu.Unlock()
	if !known {
		return
	}
	cols, rows := 80, 24
	if c, r, ok := tmuxPaneSize(d.tmux, tmuxName); ok {
		cols, rows = c, r
	}
	w, err := openCastFor(d.opts.root, name, cols, rows, existing)
	if err != nil {
		d.log("supd: record name=%s: %v", name, err)
		return
	}
	rel := w.rel(d.opts.root)
	d.mu.Lock()
	if sess, ok := d.store.get(name); ok {
		sess.Cast = rel
		if err := d.store.save(); err != nil {
			d.log("supd: record name=%s: cannot write the store: %v", name, err)
		}
	}
	d.mu.Unlock()
	d.castsMu.Lock()
	d.casts[name] = w
	d.castsMu.Unlock()
	d.panes.record(name, tmuxName, d.recordChunk(w, tmuxName))
	d.log("supd: record name=%s cast=%s", name, rel)
}

// recordChunk is the recorder a pane watch is given (#699). Before a chunk is
// written it asks tmux for the pane's content size, at most once per
// castSizeEvery, so a resize event lands before the bytes drawn for the new
// grid rather than behind them. The clock is the watcher's, so the event and
// the chunk it precedes measure their intervals from the same run of events.
func (d *daemon) recordChunk(w *castWriter, tmuxName string) recorderFunc {
	cols, rows := w.cols, w.rows
	var checked time.Time
	return func(chunk []byte, at time.Time) {
		if checked.IsZero() || at.Sub(checked) >= castSizeEvery {
			checked = at
			if c, r, ok := tmuxPaneSize(d.tmux, tmuxName); ok && (c != cols || r != rows) {
				cols, rows = c, r
				w.resize(c, r, at)
			}
		}
		w.write(chunk, at)
	}
}

// closeCast ends one session's recording, if it has one. The file stays where
// it is: it is what the archived row replays.
func (d *daemon) closeCast(name string) {
	d.castsMu.Lock()
	w := d.casts[name]
	delete(d.casts, name)
	d.castsMu.Unlock()
	if w != nil {
		filled := w.filled()
		w.close()
		if filled {
			d.log("supd: record name=%s stopped: less than %d%% of the disk is free", name, castMinFree)
		}
	}
}

// sessionEnded is what the end of a pane's feed means (#647): the recording is
// closed, and when the pane is really gone the row becomes an archive instead
// of lingering as a session the machine is running. A feed also ends when the
// daemon exits, so liveness is what decides — the panes outlive this process.
func (d *daemon) sessionEnded(name string) {
	d.panes.unrecord(name)
	d.closeCast(name)
	d.mu.Lock()
	sess, ok := d.store.get(name)
	tmux := ""
	if ok {
		tmux = sess.Tmux
	}
	d.mu.Unlock()
	if !ok {
		return
	}
	if tmux == "" {
		tmux = "fb-" + name
	}
	if d.tmux == "" || execOK(d.tmux, "has-session", "-t", tmux) {
		return
	}
	d.archive(name, "the pane is gone")
}

// archive turns a row into a recording of a session that is over. An adopted
// session is dropped rather than archived: it was never this daemon's to
// resume, so a row for it would offer a future it cannot have (#643).
func (d *daemon) archive(name, reason string) {
	d.recordMu.Lock()
	defer d.recordMu.Unlock()
	d.mu.Lock()
	sess, ok := d.store.get(name)
	if !ok || sess.Archived {
		d.mu.Unlock()
		return
	}
	if sess.Adopted {
		d.store.drop(name)
		err := d.store.save()
		d.mu.Unlock()
		if err != nil {
			d.log("supd: archive name=%s: cannot write the store: %v", name, err)
		}
		if d.outbox != nil {
			d.outbox.dropSession(name)
		}
		if d.notifier != nil {
			d.notifier.dropSession(name)
		}
		return
	}
	prev := sess.State
	sess.State, sess.At, sess.Archived = "stopped", now(), true
	if reason != "" {
		sess.Reason = reason
	}
	err := d.store.save()
	d.mu.Unlock()
	if err != nil {
		d.log("supd: archive name=%s: cannot write the store: %v", name, err)
		return
	}
	d.journal.append(name, prev, "stopped", reason)
	if d.outbox != nil {
		d.outbox.dropSession(name)
	}
	if d.notifier != nil {
		d.notifier.dropSession(name)
	}
	d.log("supd: archived name=%s reason=%s", name, reason)
}
