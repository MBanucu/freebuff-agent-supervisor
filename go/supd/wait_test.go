package main

import (
	"bytes"
	"freebuff-agent-supervisor/go/internal/wire"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakePaneEvents is a stream a test drives by hand: no socket, no tmux and no
// timer, which is the point — wait and `tail --follow` must be woken by an
// event or by their own deadline, never by asking the pane again.
type fakePaneEvents struct {
	panes chan wire.PaneEvent
	done  chan struct{}
	once  sync.Once
	end   string
	code  int
}

func newFakePaneEvents() *fakePaneEvents {
	return &fakePaneEvents{panes: make(chan wire.PaneEvent, 16), done: make(chan struct{})}
}

func (f *fakePaneEvents) Panes() <-chan wire.PaneEvent { return f.panes }
func (f *fakePaneEvents) Done() <-chan struct{}        { return f.done }
func (f *fakePaneEvents) End() (string, int)           { return f.end, f.code }

// finish ends the fake stream the way the daemon ends a real one.
func (f *fakePaneEvents) finish(sentence string, code int) {
	f.once.Do(func() {
		f.end, f.code = sentence, code
		close(f.done)
	})
}

// idlePane is the client at rest; busyLines is a turn in flight. Both use the
// markers wait.go and the dashboard already recognize.
var (
	idlePane  = []string{"Enter a coding task or / for commands"}
	busyLines = []string{"  • Thinking", " working...   22s  • Esc", "▍Add to the current task (/ for commands)"}
)

// busyPane makes the fake tmux answer as a working client until the file is
// removed.
func busyPane(t *testing.T, sb *sandbox) string {
	t.Helper()
	path := filepath.Join(sb.tmuxDir, "busy")
	if err := os.WriteFile(path, []byte("1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

// TestWaitWakesOnActivityThenSilence is the issue's first case: a busy event
// arms the wait, the silence after it buys exactly one capture, and the
// at-rest composer in that capture is the answer. The pane was at rest when
// wait started, so the start read did not arm it.
func TestWaitWakesOnActivityThenSilence(t *testing.T) {
	stream := newFakePaneEvents()
	captures := 0
	capture := func() ([]string, []string, int) {
		captures++
		return idlePane, nil, 0
	}
	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindActivity}
	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindSilence}

	var out, errOut bytes.Buffer
	if code := waitPane("hello", 5*time.Second, stream, capture, &out, &errOut); code != 0 {
		t.Fatalf("wait: code=%d stderr=%s", code, errOut.String())
	}
	if captures != 2 {
		t.Fatalf("wait captured the pane %d time(s), want the start read and one per silence", captures)
	}
	if !strings.Contains(out.String(), "idle=yes session=hello") {
		t.Fatalf("wait answered %q, want idle=yes", out.String())
	}
	if errOut.Len() != 0 {
		t.Fatalf("wait wrote %q to stderr", errOut.String())
	}
}

// TestWaitTimesOutWithNoEvents is the second case: a pane that says nothing
// leaves the deadline to answer, and the pane is read only the one time the
// start offers.
func TestWaitTimesOutWithNoEvents(t *testing.T) {
	stream := newFakePaneEvents()
	captures := 0
	capture := func() ([]string, []string, int) {
		captures++
		return idlePane, nil, 0
	}

	var out, errOut bytes.Buffer
	code := waitPane("hello", 80*time.Millisecond, stream, capture, &out, &errOut)
	if code != 1 {
		t.Fatalf("wait: code=%d, want 1", code)
	}
	if captures != 1 {
		t.Fatalf("wait captured the pane %d time(s), want exactly the start read", captures)
	}
	if !strings.Contains(errOut.String(), "timeout after 80ms") {
		t.Fatalf("stderr = %q, want the timeout", errOut.String())
	}
	if !strings.Contains(out.String(), "timeout=yes session=hello") {
		t.Fatalf("stdout = %q, want timeout=yes", out.String())
	}
}

// TestWaitKeepsTheAlreadyIdleRule: idle is a screen, not an event. A pane that
// is already at rest does not arm the wait, so the caller is told it timed out
// instead of being told its turn finished. The start read is spent once to
// learn that, and no further capture follows.
func TestWaitKeepsTheAlreadyIdleRule(t *testing.T) {
	stream := newFakePaneEvents()
	captures := 0
	capture := func() ([]string, []string, int) {
		captures++
		return idlePane, nil, 0
	}

	var out, errOut bytes.Buffer
	if code := waitPane("hello", 60*time.Millisecond, stream, capture, &out, &errOut); code != 1 {
		t.Fatalf("wait on an already-idle pane: code=%d, want 1", code)
	}
	if captures != 1 {
		t.Fatalf("an already-idle pane was captured %d time(s), want the one start read", captures)
	}
	if !strings.Contains(errOut.String(), "timeout") {
		t.Fatalf("stderr = %q, want a timeout", errOut.String())
	}
}

// TestWaitIgnoresSilenceBeforeActivity: the silence must follow a busy screen;
// quiet with nothing before it is not the wakeup.
func TestWaitIgnoresSilenceBeforeActivity(t *testing.T) {
	stream := newFakePaneEvents()
	captures := 0
	capture := func() ([]string, []string, int) {
		captures++
		return idlePane, nil, 0
	}
	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindSilence}

	var out, errOut bytes.Buffer
	if code := waitPane("hello", 60*time.Millisecond, stream, capture, &out, &errOut); code != 1 {
		t.Fatalf("wait: code=%d, want 1", code)
	}
	if captures != 1 {
		t.Fatalf("a silence with nothing before it captured the pane %d time(s), want only the start read", captures)
	}
}

// TestWaitArmsFromTheInitialPane is #626: `send` produced the activity alert
// while it typed, before wait opened its stream, so no event that says the
// pane is busy will ever arrive. The one read at start sees the turn still in
// flight, and the silence that follows is the wakeup.
func TestWaitArmsFromTheInitialPane(t *testing.T) {
	stream := newFakePaneEvents()
	pages := [][]string{busyLines, idlePane}
	captures := 0
	capture := func() ([]string, []string, int) {
		page := pages[captures]
		captures++
		return page, nil, 0
	}
	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindSilence}

	var out, errOut bytes.Buffer
	if code := waitPane("hello", 5*time.Second, stream, capture, &out, &errOut); code != 0 {
		t.Fatalf("wait: code=%d stderr=%s", code, errOut.String())
	}
	if captures != 2 {
		t.Fatalf("wait captured %d time(s), want the start read and the silence", captures)
	}
	if !strings.Contains(out.String(), "idle=yes session=hello") {
		t.Fatalf("wait answered %q, want idle=yes", out.String())
	}
	if errOut.Len() != 0 {
		t.Fatalf("wait wrote %q to stderr", errOut.String())
	}
}

// TestWaitReadsAgainWhenTheScreenIsNotAtRest: quiet is not the same as at rest.
// A dialog or a redraw at the first silence asks for the next one, still armed.
func TestWaitReadsAgainWhenTheScreenIsNotAtRest(t *testing.T) {
	stream := newFakePaneEvents()
	pages := [][]string{idlePane, busyLines, idlePane}
	captures := 0
	capture := func() ([]string, []string, int) {
		page := pages[captures]
		captures++
		return page, nil, 0
	}
	for i := 0; i < 2; i++ {
		stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindActivity}
		stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindSilence}
	}

	var out, errOut bytes.Buffer
	if code := waitPane("hello", 5*time.Second, stream, capture, &out, &errOut); code != 0 {
		t.Fatalf("wait: code=%d stderr=%s", code, errOut.String())
	}
	if captures != 3 {
		t.Fatalf("wait captured %d time(s), want the start read and the second silence after a busy screen", captures)
	}
}

// TestWaitEndsWhenThePaneGoes: the stream's terminal sentence is the answer,
// and it is said in wait's own name rather than the daemon verb's.
func TestWaitEndsWhenThePaneGoes(t *testing.T) {
	stream := newFakePaneEvents()
	stream.finish("watch: session is not live: hello", 1)

	captures := 0
	capture := func() ([]string, []string, int) {
		captures++
		return idlePane, nil, 0
	}
	var out, errOut bytes.Buffer
	if code := waitPane("hello", 5*time.Second, stream, capture, &out, &errOut); code != 1 {
		t.Fatalf("wait: code=%d, want 1", code)
	}
	if captures != 1 {
		t.Fatalf("a dead pane was captured %d time(s), want the one start read", captures)
	}
	if !strings.Contains(errOut.String(), "wait: session is not live: hello") {
		t.Fatalf("stderr = %q, want wait's own sentence", errOut.String())
	}
}

func TestWaitRefusesUnknownAndBadDurations(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)

	_, errOut, code := sb.run("wait", "ghost", "--timeout", "1s")
	if code != 1 || !strings.Contains(errOut, "unknown session") {
		t.Fatalf("wait ghost: code=%d stderr=%s, want unknown session", code, errOut)
	}
	if _, _, code := sb.run("wait", "ghost", "--timeout", "soon"); code != 2 {
		t.Fatalf("bad duration: code=%d, want 2", code)
	}
	if _, _, code := sb.run("wait"); code != 2 {
		t.Fatalf("wait without a name: code=%d, want 2", code)
	}
}
