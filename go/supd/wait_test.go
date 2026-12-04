package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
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

func TestWaitReturnsAfterBusyToIdle(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	busy := busyPane(t, sb)
	go func() {
		time.Sleep(600 * time.Millisecond)
		os.Remove(busy)
	}()

	out, errOut, code := sb.run("wait", "hello", "--timeout", "5s", "--idle", "300ms")
	if code != 0 {
		t.Fatalf("wait: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "idle=yes session=hello") {
		t.Fatalf("wait answered %q, want idle=yes", out)
	}
}

func TestWaitTimesOutWhileBusy(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	busyPane(t, sb)

	out, errOut, code := sb.run("wait", "hello", "--timeout", "500ms", "--idle", "100ms")
	if code != 1 {
		t.Fatalf("wait: code=%d stderr=%s, want 1", code, errOut)
	}
	if !strings.Contains(errOut, "timeout after 500ms") {
		t.Fatalf("stderr = %q, want the timeout", errOut)
	}
	if !strings.Contains(out, "timeout=yes session=hello") {
		t.Fatalf("stdout = %q, want timeout=yes", out)
	}
}

func TestWaitDoesNotAnswerAnAlreadyIdleSession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	_, errOut, code := sb.run("wait", "hello", "--timeout", "400ms")
	if code != 1 || !strings.Contains(errOut, "timeout") {
		t.Fatalf("wait on an already-idle pane: code=%d stderr=%s, want a timeout", code, errOut)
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
