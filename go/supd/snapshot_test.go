package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// writeTestCast writes one recording and returns its path. The header and the
// event lines are given verbatim, so a test states the format it is reading.
func writeTestCast(t *testing.T, header string, events ...string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "one.cast")
	body := header + "\n"
	if len(events) > 0 {
		body += strings.Join(events, "\n") + "\n"
	}
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

const v3Header = `{"version":3,"term":{"cols":12,"rows":3}}`

// TestSnapshotDrawsAV3CastAtASecond pins the whole contract of #695: a v3
// interval is counted from the event before it, only events at or before the
// second are drawn, the cursor is honoured, and the grid is the header's.
func TestSnapshotDrawsAV3CastAtASecond(t *testing.T) {
	path := writeTestCast(t, v3Header,
		`[0.5,"o","hello"]`,
		`[0.5,"o","\r\nworld"]`,
		`[0.5,"o","\u001b[1;1H\u001b[2Kbye"]`,
	)
	for _, want := range []struct {
		at    float64
		last  float64
		lines []string
	}{
		{0.4, 0, []string{"", "", ""}},
		{0.5, 0.5, []string{"hello", "", ""}},
		{1.0, 1.0, []string{"hello", "world", ""}},
		{1.2, 1.0, []string{"hello", "world", ""}},
		{1.5, 1.5, []string{"bye", "world", ""}},
		{60, 1.5, []string{"bye", "world", ""}},
	} {
		snap, err := snapshotCast(path, want.at)
		if err != nil {
			t.Fatalf("at %v: %v", want.at, err)
		}
		if snap.Cols != 12 || snap.Rows != 3 || len(snap.Lines) != 3 {
			t.Fatalf("at %v: geometry is %dx%d with %d lines", want.at, snap.Cols, snap.Rows, len(snap.Lines))
		}
		if snap.At != want.last {
			t.Fatalf("at %v: the answer says %v, want the last event drawn (%v)", want.at, snap.At, want.last)
		}
		if strings.Join(snap.Lines, "|") != strings.Join(want.lines, "|") {
			t.Fatalf("at %v: screen is %q, want %q", want.at, snap.Lines, want.lines)
		}
	}
}

// TestSnapshotKeepsIndentationAndCursorPlaces is the difference a tmux
// comparison found: blank cells before a rune are spaces, and a cursor address
// is a column, not the start of the line.
func TestSnapshotKeepsIndentationAndCursorPlaces(t *testing.T) {
	path := writeTestCast(t, v3Header,
		`[0.1,"o","   indented\r\n\tTab"]`,
		`[0.1,"o","\u001b[3;5H\u001b[1;1H"]`,
	)
	snap, err := snapshotCast(path, 10)
	if err != nil {
		t.Fatal(err)
	}
	if snap.Lines[0] != "   indented" {
		t.Fatalf("row 1 is %q, want its leading blanks kept", snap.Lines[0])
	}
	if snap.Lines[1] != "        Tab" {
		t.Fatalf("row 2 is %q, want the tab expanded to column 9", snap.Lines[1])
	}

	screen := newScreen(20, 10)
	screen.write("\u001b[7;5HX")
	if got := screen.lines()[6]; got != "    X" {
		t.Fatalf("a cursor address at column 5 drew %q", got)
	}
}

// TestSnapshotAppliesResizeEvents is #699: a v3 `r` event moves the grid, so
// the screen after it is drawn at the size the pane really had, and the
// answer's geometry is that size too.
func TestSnapshotAppliesResizeEvents(t *testing.T) {
	path := writeTestCast(t, `{"version":3,"term":{"cols":10,"rows":3}}`,
		`[0.1,"o","0123456789"]`,
		`[0.1,"r","5x2"]`,
		`[0.1,"o","\r\nAB"]`,
	)
	before, err := snapshotCast(path, 0.15)
	if err != nil {
		t.Fatal(err)
	}
	if before.Cols != 10 || before.Rows != 3 || before.Lines[0] != "0123456789" {
		t.Fatalf("before the resize the snapshot is %dx%d %q", before.Cols, before.Rows, before.Lines)
	}
	after, err := snapshotCast(path, 10)
	if err != nil {
		t.Fatal(err)
	}
	if after.Cols != 5 || after.Rows != 2 {
		t.Fatalf("after the resize the snapshot is %dx%d, want 5x2", after.Cols, after.Rows)
	}
	if after.Lines[0] != "01234" || after.Lines[1] != "AB" {
		t.Fatalf("the resized screen is %q, want the cells that fit and the new row", after.Lines)
	}
}

// TestSnapshotWrapsAndScrolls keeps the grid honest: the last column wraps
// rather than overwriting, and a line feed at the bottom scrolls the screen
// instead of falling off it.
func TestSnapshotWrapsAndScrolls(t *testing.T) {
	path := writeTestCast(t, `{"version":3,"term":{"cols":5,"rows":2}}`,
		`[0.1,"o","abcde"]`,
		`[0.1,"o","fghij"]`,
		`[0.1,"o","\r\nklm"]`,
	)
	snap, err := snapshotCast(path, 10)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(snap.Lines, "|"); got != "fghij|klm" {
		t.Fatalf("the screen is %q, want the wrap and scroll", snap.Lines)
	}
}

// TestSnapshotErasesTheScreen covers the erase sequence a client uses to clear
// before a redraw, and the alternate screen a full-screen client draws on.
func TestSnapshotErasesTheScreen(t *testing.T) {
	cleared := writeTestCast(t, v3Header,
		`[0.1,"o","one\r\ntwo"]`,
		`[0.1,"o","\u001b[2J"]`,
	)
	snap, err := snapshotCast(cleared, 10)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(snap.Lines, "|"); got != "||" {
		t.Fatalf("after CSI 2J the screen is %q, want three blank rows", snap.Lines)
	}

	alt := writeTestCast(t, v3Header,
		`[0.1,"o","main"]`,
		`[0.1,"o","\u001b[?1049h"]`,
		`[0.1,"o","alt"]`,
		`[0.1,"o","\u001b[?1049l"]`,
	)
	inside, err := snapshotCast(alt, 0.35)
	if err != nil {
		t.Fatal(err)
	}
	if inside.Lines[0] != "alt" {
		t.Fatalf("the alternate screen reads %q", inside.Lines)
	}
	back, err := snapshotCast(alt, 0.45)
	if err != nil {
		t.Fatal(err)
	}
	if back.Lines[0] != "main" {
		t.Fatalf("leaving the alternate screen reads %q, want the main screen back", back.Lines)
	}
}

// TestSnapshotIgnoresAnUnfinishedLine is the live-recording case: the writer is
// appending while the reader reads, so the last line may be half written. The
// events before it stand.
func TestSnapshotIgnoresAnUnfinishedLine(t *testing.T) {
	path := writeTestCast(t, v3Header,
		`[0.1,"o","kept"]`,
		`[0.1,"o","lost`,
	)
	snap, err := snapshotCast(path, 10)
	if err != nil {
		t.Fatalf("a half-written tail failed the snapshot: %v", err)
	}
	if snap.Lines[0] != "kept" {
		t.Fatalf("the screen is %q, want the whole event before the tail", snap.Lines)
	}
}

// TestSnapshotRefusesSomethingThatIsNotV3 is the format boundary: the writer
// can still append to a v2 file from before #690, but snapshot must not read
// its absolute clock as a v3 interval.
func TestSnapshotRefusesSomethingThatIsNotV3(t *testing.T) {
	path := writeTestCast(t, `{"version":2,"width":80,"height":24}`, `[1.0,"o","old"]`)
	if _, err := snapshotCast(path, 10); err == nil || !strings.Contains(err.Error(), "asciinema v2") {
		t.Fatalf("a v2 cast answered %v, want a version refusal", err)
	}
	empty := writeTestCast(t, "")
	if _, err := snapshotCast(empty, 10); err == nil {
		t.Fatal("an empty file was read as a recording")
	}
}

// TestSnapshotIsServedByTheVerb is the CLI and the dashboard route together: a
// recorded pane is snapshotted through the daemon, the answer is the screen
// rows, --json carries the geometry, and the page's route serves the same rows.
func TestSnapshotIsServedByTheVerb(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "kept")
	castPath := waitCast(t, sb.root, "kept")
	pipe := sb.panePipe("fb-kept")
	if _, err := pipe.Write([]byte("first line\r\nsecond line\r\n")); err != nil {
		t.Fatal(err)
	}
	waitContains(t, castPath, "second line")

	out, errs, code := sb.run("snapshot", "kept")
	if code != 0 {
		t.Fatalf("snapshot kept: code=%d stderr=%s", code, errs)
	}
	text := out
	for _, want := range []string{"first line", "second line"} {
		if !strings.Contains(text, want) {
			t.Fatalf("the snapshot does not carry %q:\n%s", want, text)
		}
	}

	out, errs, code = sb.run("snapshot", "--json", "kept")
	if code != 0 {
		t.Fatalf("snapshot --json kept: code=%d stderr=%s", code, errs)
	}
	var doc struct {
		Session string   `json:"session"`
		At      float64  `json:"at"`
		Cols    int      `json:"cols"`
		Rows    int      `json:"rows"`
		Screen  []string `json:"screen"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("snapshot --json did not answer one object: %v (%s)", err, out)
	}
	if doc.Session != "kept" || doc.Cols <= 0 || doc.Rows <= 0 || len(doc.Screen) != doc.Rows {
		t.Fatalf("the snapshot object is %+v", doc)
	}

	if _, errs, code = sb.run("snapshot", "ghost"); code == 0 ||
		!strings.Contains(errs, "no session named ghost") {
		t.Fatalf("an unknown session answered code=%d stderr=%s", code, errs)
	}
	if _, _, code = sb.run("snapshot", "--at", "soon", "kept"); code != 2 {
		t.Fatalf("snapshot --at soon answered %d, want 2", code)
	}

	handler := dashboardHandler(options{root: sb.root, socket: sb.sock, auth: "phone:secret"})
	get := func(where string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("GET", "https://127.0.0.1:8766"+where, nil)
		req.SetBasicAuth("phone", "secret")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		return rec
	}
	rec := get("/snapshot?session=kept")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "first line") {
		t.Fatalf("the page's snapshot answered %d: %s", rec.Code, rec.Body.String())
	}
	if rec := get("/snapshot?session=ghost"); rec.Code != http.StatusNotFound {
		t.Fatalf("an unknown session answered %d, want 404", rec.Code)
	}
	if rec := get("/snapshot?session=kept&seconds=soon"); rec.Code != http.StatusBadRequest {
		t.Fatalf("a bad second answered %d, want 400", rec.Code)
	}
	page := get("/").Body.String()
	for _, want := range []string{`id="termsnap"`, `id="termsnapat"`, `"/snapshot?session="`} {
		if !strings.Contains(page, want) {
			t.Fatalf("the page does not carry the snapshot control %q", want)
		}
	}
}

// TestMCPSnapshotsARecording is the agent's way in: the tool is listed and its
// call returns the same rows the CLI prints.
func TestMCPSnapshotsARecording(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "kept")
	castPath := waitCast(t, sb.root, "kept")
	pipe := sb.panePipe("fb-kept")
	if _, err := pipe.Write([]byte("snapshot me\r\n")); err != nil {
		t.Fatal(err)
	}
	waitContains(t, castPath, "snapshot me")

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"snapshot","arguments":{"session":"kept"}}}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"snapshot","arguments":{"session":"kept","at":-1}}}`,
	}, "\n") + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	tools, _ := frames[1].Result["tools"].([]any)
	listed := false
	for _, raw := range tools {
		if tool, _ := raw.(map[string]any); tool["name"] == "snapshot" {
			listed = true
		}
	}
	if !listed {
		t.Fatalf("tools/list does not carry snapshot: %s", out)
	}
	if text := toolText(t, frames[2]); !strings.Contains(text, "snapshot me") {
		t.Fatalf("the snapshot tool answered %q", text)
	}
	if frames[3].Result["isError"] != true {
		t.Fatalf("a negative at was not refused: %#v", frames[3].Result)
	}
}
