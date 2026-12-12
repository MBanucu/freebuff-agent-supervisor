package main

import (
	"freebuff-agent-supervisor/go/internal/wire"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// The pane watcher is an internal API: these tests drive it against the fake
// tmux in roundtrip_test.go, which records the pipe it opens, lets a test open
// the FIFO's write end and post a chunk, answers capture-pane with the text a
// test wrote, and keeps the session list a real tmux would keep.

type watchSandbox struct {
	t       *testing.T
	root    string
	tmuxDir string
	session string
	pane    string
}

func newWatchSandbox(t *testing.T, session string) *watchSandbox {
	t.Helper()
	root := t.TempDir()
	dir, err := os.MkdirTemp("", "supd-watch")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	if err := os.WriteFile(filepath.Join(dir, "sessions"), []byte(session+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	pane := filepath.Join(dir, "pane")
	if err := os.WriteFile(pane, []byte(" ▍Enter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("SUPD_FAKE_TMUX", "1")
	t.Setenv("FAKE_TMUX_DIR", dir)
	t.Setenv("FAKE_TMUX_PANE_FILE", pane)
	return &watchSandbox{t: t, root: root, tmuxDir: dir, session: session, pane: pane}
}

// setPane writes the screen a capture-pane returns, so a test decides whether
// the text changed between two captures.
func (sb *watchSandbox) setPane(text string) {
	sb.t.Helper()
	if err := os.WriteFile(sb.pane, []byte(text), 0o600); err != nil {
		sb.t.Fatal(err)
	}
}

// captures is how many times the watcher has read the pane.
func (sb *watchSandbox) captures() int {
	return captureCount(sb.tmuxDir)
}

// awaitCapture waits until the watcher has captured the pane want times.
func (sb *watchSandbox) awaitCapture(want int) {
	sb.t.Helper()
	awaitCaptures(sb.t, sb.tmuxDir, want)
}

// fakeRecord is one option, hook or pipe change the fake tmux saw. Name is the
// option, hook or pipe command and Value follows it.
type fakeRecord struct {
	Op     string
	Target string
	Name   string
	Value  string
}

func (sb *watchSandbox) records(file string) []fakeRecord {
	sb.t.Helper()
	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, file))
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		sb.t.Fatal(err)
	}
	var out []fakeRecord
	for _, line := range strings.Split(strings.TrimRight(string(raw), "\n"), "\n") {
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "\t", 4)
		for len(parts) < 4 {
			parts = append(parts, "")
		}
		out = append(out, fakeRecord{Op: parts[0], Target: parts[1], Name: parts[2], Value: parts[3]})
	}
	return out
}

// awaitPipe waits for the watcher to open its pipe on the session and returns
// the FIFO path. Without asserting a timing detail: the fake tmux writes the
// record as soon as the pipe command lands.
func (sb *watchSandbox) awaitPipe() string {
	sb.t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		if command := recordedPipe(sb.tmuxDir, sb.session); command != "" {
			return pipeFIFO(command)
		}
		if time.Now().After(deadline) {
			sb.t.Fatal("the watcher never piped the session")
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// output opens the write end tmux's `cat` would hold and returns it, so a test
// posts the chunks the pane would draw.
func (sb *watchSandbox) output() *os.File {
	sb.t.Helper()
	return openFIFO(sb.t, sb.awaitPipe())
}

func nextEvent(t *testing.T, events <-chan wire.PaneEvent, wait time.Duration) wire.PaneEvent {
	t.Helper()
	select {
	case ev, ok := <-events:
		if !ok {
			t.Fatal("the event channel closed while an event was expected")
		}
		return ev
	case <-time.After(wait):
		t.Fatalf("no pane event within %s", wait)
	}
	return wire.PaneEvent{}
}

// TestPaneWatchChangesAreActivityAndDebounces is the source's contract after
// #633: a capture whose text changed is one activity event, a capture that
// shows the same screen is a redraw and nothing, and once the text has stayed
// the same for the quiet interval one silence follows.
func TestPaneWatchChangesAreActivityAndDebounces(t *testing.T) {
	quiet, settle := paneSilence, paneSettle
	paneSilence = 300 * time.Millisecond
	paneSettle = 20 * time.Millisecond
	t.Cleanup(func() { paneSilence, paneSettle = quiet, settle })

	sb := newWatchSandbox(t, "fb-watch")
	sb.setPane("one")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()
	pipe := sb.output()

	// The first capture is the screen as it stands: nothing changed yet.
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	sb.awaitCapture(1)

	sb.setPane("one, two")
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	first := nextEvent(t, events, 5*time.Second)
	if first.Kind != paneKindActivity || first.Session != "fb-watch" || first.At.IsZero() {
		t.Fatalf("first event = %+v", first)
	}

	// The same text again is a redraw: no event, and the quiet interval is
	// not reset by it.
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	sb.awaitCapture(3)
	select {
	case ev := <-events:
		t.Fatalf("a redraw reported %+v", ev)
	case <-time.After(paneSilence / 2):
	}

	silence := nextEvent(t, events, 5*time.Second)
	if silence.Kind != paneKindSilence || silence.Session != "fb-watch" || silence.At.IsZero() {
		t.Fatalf("silence event = %+v", silence)
	}
	if silence.At.Before(first.At) {
		t.Fatalf("events out of order: %v then %v", first.At, silence.At)
	}
}

// TestPaneWatchIdleRedrawsAreNotActivity is #633's measured case: the live
// client rewrites the literal block cursor `▍` in front of its composer about
// once a second, so the pipe carries text bytes forever while the screen's
// text is where it was. The capture compares equal, so that redraw is not
// activity and silence still arrives.
func TestPaneWatchIdleRedrawsAreNotActivity(t *testing.T) {
	quiet, settle := paneSilence, paneSettle
	paneSilence = 400 * time.Millisecond
	paneSettle = 20 * time.Millisecond
	t.Cleanup(func() { paneSilence, paneSettle = quiet, settle })

	sb := newWatchSandbox(t, "fb-watch")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()
	pipe := sb.output()

	// The redraw of an idle client: a synchronized update around a cursor
	// move and a colour change, with the block cursor drawn again. The
	// glyph blinks, so the captured text toggles between it and the space
	// it blinks to, and neither is a change.
	redraw := []byte("\x1b[?2026h\x1b[?25l\x1b[19;4H\x1b[38;2;172;179;191m ▍" +
		"\x1b[49m\x1b[0m\x1b[?25h\x1b[?2026l")
	blink := []string{
		"│  ▍Enter a coding task or / for commands │\n",
		"│   Enter a coding task or / for commands │\n",
	}
	start := time.Now()
	for i := 0; time.Since(start) < 2*paneSilence; i++ {
		sb.setPane(blink[i%len(blink)])
		if _, err := pipe.Write(redraw); err != nil {
			t.Fatal(err)
		}
		time.Sleep(paneSilence / 10)
	}

	ev := nextEvent(t, events, 5*time.Second)
	if ev.Kind != paneKindSilence {
		t.Fatalf("an idle redraw reported %q, want silence", ev.Kind)
	}
	if late := ev.At.Sub(start); late > 3*paneSilence {
		t.Fatalf("silence came %s after the first redraw, want it within %s", late, 3*paneSilence)
	}
	if got := sb.captures(); got == 0 {
		t.Fatal("the watcher never captured the pane: the redraw was counted as bytes")
	}
}

// TestPaneScreenNormalisesTheBlinkingCursor: the block cursor blinks
// between its glyph and a space (#633), so two captures that differ only by
// the blink are the same screen, while a real text change still differs.
func TestPaneScreenNormalisesTheBlinkingCursor(t *testing.T) {
	shown := "│  ▍Enter a coding task or / for commands │\n"
	hidden := "│   Enter a coding task or / for commands │\n"
	if paneScreen(shown) != paneScreen(hidden) {
		t.Fatalf("the blink reads as a change:\n%q\n%q", paneScreen(shown), paneScreen(hidden))
	}
	if paneScreen(hidden) == paneScreen("│   Enter a coding task or / for commands, done │\n") {
		t.Fatal("a real text change reads as the same screen")
	}
}

// TestPaneWatchQuietPaneDoesNoCaptures: a pane that draws nothing arms no
// capture; silence still arrives at the interval, and the pane is never read.
func TestPaneWatchQuietPaneDoesNoCaptures(t *testing.T) {
	quiet := paneSilence
	paneSilence = 300 * time.Millisecond
	t.Cleanup(func() { paneSilence = quiet })

	sb := newWatchSandbox(t, "fb-watch")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()
	sb.output()

	if ev := nextEvent(t, events, 5*time.Second); ev.Kind != paneKindSilence {
		t.Fatalf("a quiet pane reported %q, want silence", ev.Kind)
	}
	if got := sb.captures(); got != 0 {
		t.Fatalf("a quiet pane was captured %d time(s), want none", got)
	}
}

// TestPaneWatchPipesOneSessionAndStopRemovesIt: the registration is one
// pipe-pane on the session, never a hook or a control client, and stop closes
// that pipe, removes the FIFO, leaves the session alive and closes the
// channel.
func TestPaneWatchPipesOneSessionAndStopRemovesIt(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	sb.output()
	fifo := sb.awaitPipe()

	for _, rec := range sb.records("pipes") {
		if rec.Op != "set" {
			continue
		}
		if rec.Target != sb.session {
			t.Errorf("pipe-pane scoped to %q, want %q", rec.Target, sb.session)
		}
		if !strings.HasPrefix(rec.Name, "cat > '") {
			t.Errorf("pipe-pane runs %q, want `cat > '<fifo>'`", rec.Name)
		}
	}
	if got := len(sb.records("pipes")); got != 1 {
		t.Fatalf("pipe-pane ran %d times, want one registration", got)
	}

	stop()
	stop() // stop is idempotent

	var closed int
	for _, rec := range sb.records("pipes") {
		if rec.Target == sb.session && rec.Op == "unset" && rec.Name == "" {
			closed++
		}
	}
	if closed != 1 {
		t.Fatalf("pipe-pane was closed %d times, want one", closed)
	}
	if _, err := os.Stat(fifo); !os.IsNotExist(err) {
		t.Fatalf("the FIFO %s is still there (err=%v)", fifo, err)
	}
	if _, ok := <-events; ok {
		t.Fatal("the channel is still open after stop")
	}
	if sessions := tmuxSessions(filepath.Join(sb.tmuxDir, "sessions")); len(sessions) != 1 || sessions[0] != sb.session {
		t.Fatalf("stop changed the session list: %v", sessions)
	}
}

// TestPaneWatchStartIsIdempotent: a second start for the same session shares
// the watch instead of opening a second pipe, and the watch lives until the
// last caller stops it.
func TestPaneWatchStartIsIdempotent(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	first, stopFirst, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("first start: %v", err)
	}
	second, stopSecond, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("second start: %v", err)
	}
	if first != second {
		t.Fatal("a second start opened a second channel for the same session")
	}
	if got := len(sb.records("pipes")); got != 1 {
		t.Fatalf("pipe-pane ran %d times, want one registration", got)
	}

	pipe := sb.output()
	if _, err := pipe.Write([]byte("one")); err != nil {
		t.Fatal(err)
	}
	sb.awaitCapture(1) // the baseline

	sb.setPane("one, two")
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	if ev := nextEvent(t, first, 5*time.Second); ev.Kind != paneKindActivity {
		t.Fatalf("event after the first change = %+v", ev)
	}

	stopFirst()
	sb.setPane("one, two, three")
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	if ev := nextEvent(t, first, 5*time.Second); ev.Kind != paneKindActivity {
		t.Fatalf("event after one stop = %+v", ev)
	}

	stopSecond()
	if _, ok := <-first; ok {
		t.Fatal("the channel is still open after the last stop")
	}
}

// TestPaneWatchDeadSessionClosesTheChannel: a session that disappears ends the
// stream instead of leaving a reader behind. tmux's `cat` exits with the pane,
// so the write end closing is the EOF that ends the read.
func TestPaneWatchDeadSessionClosesTheChannel(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	before := runtime.NumGoroutine()
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()
	pipe := sb.output()

	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	pipe.Close()

	select {
	case ev, ok := <-events:
		if ok {
			t.Fatalf("event from a dead session: %+v", ev)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the channel stayed open after the session died")
	}

	deadline := time.Now().Add(5 * time.Second)
	for {
		if now := runtime.NumGoroutine(); now <= before {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%d goroutines after the watch closed, %d before it started", runtime.NumGoroutine(), before)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// TestPaneWatcherPipesInsteadOfAlerts is the issue's check: the watcher reads
// the pane's output through a FIFO and compares captures (#633), and no
// latched alert flag, alert hook or control client remains. The only timers
// are the capture settle and the silence debounce: no ticker and no sleep.
func TestPaneWatcherPipesInsteadOfAlerts(t *testing.T) {
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, "panewatch.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	banned := map[string]bool{
		"Sleep": true, "Tick": true, "NewTicker": true,
	}
	latched := []string{
		"alert-activity", "alert-silence",
		"monitor-activity", "monitor-silence",
		"wait-for", "-C",
	}
	ast.Inspect(file, func(n ast.Node) bool {
		switch node := n.(type) {
		case *ast.CallExpr:
			sel, ok := node.Fun.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			pkg, ok := sel.X.(*ast.Ident)
			if ok && pkg.Name == "time" && banned[sel.Sel.Name] {
				t.Errorf("panewatch.go calls time.%s at %s; a capture must follow output",
					sel.Sel.Name, fset.Position(node.Pos()))
			}
		case *ast.BasicLit:
			if node.Kind != token.STRING {
				return true
			}
			for _, word := range latched {
				if strings.Contains(node.Value, word) {
					t.Errorf("panewatch.go still names %q at %s", word, fset.Position(node.Pos()))
				}
			}
		}
		return true
	})
	raw, err := os.ReadFile("panewatch.go")
	if err != nil {
		t.Fatal(err)
	}
	// The argv itself lives in internal/tmux (#743), so the file is checked
	// for the two operations it asks for rather than for their spelling.
	if !strings.Contains(string(raw), ".PipePane(") {
		t.Error("panewatch.go does not open a pipe-pane")
	}
	if !strings.Contains(string(raw), ".CapturePane(") {
		t.Error("panewatch.go never captures the pane to compare its text (#633)")
	}
	if !strings.Contains(string(raw), "var paneSettle") {
		t.Error("panewatch.go has no capture settle; a redraw would be output (#633)")
	}
}
