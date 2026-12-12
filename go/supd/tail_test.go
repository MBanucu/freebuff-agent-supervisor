package main

import (
	"bufio"
	"bytes"
	"freebuff-agent-supervisor/go/internal/wire"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// openSession starts one session the way a caller does, so tail and attach
// have a pane the fake tmux reports live.
func openSession(t *testing.T, sb *sandbox, name string) {
	t.Helper()
	dir := filepath.Join(sb.root, "work-"+name)
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("start", name, "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start %s: code=%d stderr=%s", name, code, errOut)
	}
}

// TestTailPrintsThePane is #603's read: the pane's captured lines, an unknown
// name refused, and a pane that is gone refused rather than captured empty.
func TestTailPrintsThePane(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	out, errOut, code := sb.run("tail", "hello")
	if code != 0 {
		t.Fatalf("tail hello: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "Enter a coding task") {
		t.Fatalf("tail printed %q, want the pane's lines", out)
	}

	if _, _, code := sb.run("tail"); code != 2 {
		t.Fatalf("tail without a name: code=%d, want 2", code)
	}
	_, errOut, code = sb.run("tail", "ghost")
	if code != 1 || !strings.Contains(errOut, "unknown session") {
		t.Fatalf("tail ghost: code=%d stderr=%s, want unknown session", code, errOut)
	}

	// The pane is gone while the row stays: the read refuses instead of
	// answering with an empty capture.
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	_, errOut, code = sb.run("tail", "hello")
	if code != 1 || !strings.Contains(errOut, "not live") {
		t.Fatalf("tail on a gone pane: code=%d stderr=%s, want a clean refusal", code, errOut)
	}
}

// notifyWriter records what was printed and wakes the test as it happens, so
// the follower's output can be checked between events without a sleep.
type notifyWriter struct {
	mu  sync.Mutex
	buf bytes.Buffer
	ch  chan string
}

func newNotifyWriter() *notifyWriter {
	return &notifyWriter{ch: make(chan string, 16)}
}

func (w *notifyWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	w.buf.Write(p)
	text := w.buf.String()
	w.mu.Unlock()
	select {
	case w.ch <- text:
	default:
	}
	return len(p), nil
}

func (w *notifyWriter) String() string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.buf.String()
}

// TestTailFollowPrintsOnlyNewLinesOnEvents is the reader's contract after
// #622: one capture per alert, and the lines that capture added. Nothing is
// read, and nothing is printed, between alerts.
func TestTailFollowPrintsOnlyNewLinesOnEvents(t *testing.T) {
	stream := newFakePaneEvents()
	pages := [][]string{
		{"one"},
		{"one", "two"},
		{"one", "two", "three"},
	}
	captures := 0
	capture := func() ([]string, []string, int) {
		if captures+1 >= len(pages) {
			t.Fatalf("the follower captured the pane %d time(s), want one per event", captures+1)
		}
		captures++
		return pages[captures], nil, 0
	}
	out, errOut := newNotifyWriter(), newNotifyWriter()
	result := make(chan int, 1)
	go func() { result <- followTail(stream, capture, pages[0], out, errOut) }()

	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindActivity}
	if got := <-out.ch; got != "two\n" {
		t.Fatalf("after one alert the follower printed %q, want only the new line", got)
	}
	stream.panes <- wire.PaneEvent{Session: "fb-hello", Kind: paneKindSilence}
	if got := <-out.ch; got != "two\nthree\n" {
		t.Fatalf("after the second alert the follower printed %q, want only the new line", got)
	}

	stream.finish("", 0)
	if code := <-result; code != 0 {
		t.Fatalf("the follower ended with code %d, want 0", code)
	}
	if got := captures; got != 2 {
		t.Fatalf("the follower captured the pane %d time(s), want one per event", got)
	}
	if errOut.String() != "" {
		t.Fatalf("the follower wrote %q to stderr", errOut.String())
	}
}

// TestTailFollowEndsWithThePane: a pane that goes away ends the stream, and
// the follower returns the daemon's answer rather than waiting forever.
func TestTailFollowEndsWithThePane(t *testing.T) {
	stream := newFakePaneEvents()
	stream.finish("watch: session is not live: hello", 1)
	errOut := newNotifyWriter()
	code := followTail(stream, func() ([]string, []string, int) {
		t.Fatal("a dead pane was captured")
		return nil, nil, 0
	}, nil, newNotifyWriter(), errOut)
	if code != 1 {
		t.Fatalf("the follower ended with code %d, want 1", code)
	}
	if !strings.Contains(errOut.String(), "tail: session is not live: hello") {
		t.Fatalf("stderr = %q, want tail's own sentence", errOut.String())
	}
}

// TestTailFollowReadsOnlyWhenTmuxSaysSo is the same rule across the real
// processes: the follower prints the pane once, prints nothing while nothing
// happens, and prints the new line when a pane alert arrives.
func TestTailFollowReadsOnlyWhenTmuxSaysSo(t *testing.T) {
	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	if err := os.WriteFile(paneFile, []byte("line one\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	argv := []string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock, "tail", "hello", "--follow"}
	cmd := exec.Command(os.Args[0], argv...)
	cmd.Dir = sb.root
	cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatalf("start the follower: %v", err)
	}
	t.Cleanup(func() {
		cmd.Process.Kill()
		cmd.Wait()
	})
	lines := make(chan string, 16)
	go func() {
		scanner := bufio.NewScanner(stdout)
		for scanner.Scan() {
			lines <- scanner.Text()
		}
		close(lines)
	}()
	next := func() string {
		t.Helper()
		select {
		case line, ok := <-lines:
			if !ok {
				t.Fatal("the follower's output ended")
			}
			return line
		case <-time.After(20 * time.Second):
			t.Fatal("the follower printed nothing within 20s")
		}
		return ""
	}

	if got := next(); got != "line one" {
		t.Fatalf("the follower's first line is %q, want the pane as it stands", got)
	}

	pipe := sb.panePipe("fb-hello")
	// The first chunk only arms the baseline capture: the screen has not
	// changed, so the follower is owed nothing (#633).
	before := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	if err := os.WriteFile(paneFile, []byte("line one\nline two\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	if got := next(); got != "line two" {
		t.Fatalf("the follower printed %q after the alert, want the new line", got)
	}
}

// TestAttachNamesThePaneAndRefusesAGoneSession is #603's attach: the daemon
// answers with the pane, the caller's process runs tmux attach for it and the
// pane is still the daemon's, while a stopped or unknown name is refused.
func TestAttachNamesThePaneAndRefusesAGoneSession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	out, errOut, code := sb.run("attach", "hello")
	if code != 0 {
		t.Fatalf("attach hello: code=%d stderr=%s", code, errOut)
	}
	if strings.Contains(out, "attach=") {
		t.Fatalf("attach answered on stdout instead of running tmux: %q", out)
	}
	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, "attached"))
	if err != nil || strings.TrimSpace(string(raw)) != "fb-hello" {
		t.Fatalf("tmux attach was asked for %q (err=%v), want fb-hello", raw, err)
	}
	if !sb.haveSession("fb-hello") {
		t.Fatal("attach took the pane away from the daemon")
	}

	if _, errOut, code := sb.run("stop", "hello"); code != 0 {
		t.Fatalf("stop hello: code=%d stderr=%s", code, errOut)
	}
	_, errOut, code = sb.run("attach", "hello")
	if code != 1 || !strings.Contains(errOut, "not live") {
		t.Fatalf("attach on a gone pane: code=%d stderr=%s, want a clean refusal", code, errOut)
	}
	_, errOut, code = sb.run("attach", "ghost")
	if code != 1 || !strings.Contains(errOut, "unknown session") {
		t.Fatalf("attach ghost: code=%d stderr=%s, want unknown session", code, errOut)
	}
	if _, _, code := sb.run("attach"); code != 2 {
		t.Fatalf("attach without a name: code=%d, want 2", code)
	}
}
