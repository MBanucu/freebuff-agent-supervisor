package main

import (
	"os"
	"path/filepath"
	"strings"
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

// TestTailFollowPrintsNewLinesOnce checks that --follow polls until it is
// interrupted and does not reprint a pane that has not changed.
func TestTailFollowPrintsNewLinesOnce(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	out, _, code := sb.runWithin(1500*time.Millisecond, "tail", "hello", "--follow")
	if code == 0 {
		t.Fatal("the follower exited on its own; --follow polls until interrupted")
	}
	if n := strings.Count(out, "Enter a coding task"); n != 1 {
		t.Fatalf("--follow printed the same pane %d time(s), want once:\n%s", n, out)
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
