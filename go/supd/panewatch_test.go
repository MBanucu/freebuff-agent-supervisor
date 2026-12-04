package main

import (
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
// tmux in roundtrip_test.go, which records the options and hooks it arms, lets
// a test post the signal a hook would post, and keeps a control client until
// the session is gone.

type watchSandbox struct {
	t       *testing.T
	root    string
	tmuxDir string
	session string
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
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("SUPD_FAKE_TMUX", "1")
	t.Setenv("FAKE_TMUX_DIR", dir)
	return &watchSandbox{t: t, root: root, tmuxDir: dir, session: session}
}

// fakeRecord is one option or hook change the fake tmux saw.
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

func (sb *watchSandbox) named(op, name string) []fakeRecord {
	sb.t.Helper()
	var out []fakeRecord
	for _, rec := range sb.records("hooks") {
		if rec.Op == op && rec.Name == name {
			out = append(out, rec)
		}
	}
	return out
}

// channelOf reads the channel a hook command signals back out of the record.
func (sb *watchSandbox) channelOf(hook string) string {
	sb.t.Helper()
	sets := sb.named("set", hook)
	if len(sets) != 1 {
		sb.t.Fatalf("%s registrations = %+v, want one", hook, sets)
	}
	words := strings.Fields(sets[0].Value)
	if len(words) != 3 || words[0] != "wait-for" || words[1] != "-S" {
		sb.t.Fatalf("%s runs %q, want `wait-for -S CHANNEL`", hook, sets[0].Value)
	}
	return words[2]
}

func (sb *watchSandbox) signal(channel string) {
	sb.t.Helper()
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "signal-"+channel), nil, 0o600); err != nil {
		sb.t.Fatal(err)
	}
}

// awaitFile waits, without asserting an implementation detail's timing, for a
// file the fake tmux writes; it is the test's half of a handshake.
func (sb *watchSandbox) awaitFile(name string) {
	sb.t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		if _, err := os.Stat(filepath.Join(sb.tmuxDir, name)); err == nil {
			return
		}
		if time.Now().After(deadline) {
			sb.t.Fatalf("timed out waiting for %s", name)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// awaitWaiter makes sure the watcher has a `wait-for` blocked on the channel
// before a test posts a signal, so the event is tmux's wakeup and not the
// channel's remembered state.
func (sb *watchSandbox) awaitWaiter(channel string) {
	sb.t.Helper()
	sb.awaitFile("waiting-" + channel)
}

func (sb *watchSandbox) killSession() {
	sb.t.Helper()
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), nil, 0o600); err != nil {
		sb.t.Fatal(err)
	}
}

func nextEvent(t *testing.T, events <-chan PaneEvent, wait time.Duration) PaneEvent {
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
	return PaneEvent{}
}

// TestPaneWatchDeliversActivityThenSilence is the source's whole contract:
// tmux's alert wakes the watcher, and the event says which pane and which
// kind, in the order the alerts happened.
func TestPaneWatchDeliversActivityThenSilence(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()

	activity := sb.channelOf("alert-activity")
	silence := sb.channelOf("alert-silence")
	if activity == "" || silence == "" || activity == silence {
		t.Fatalf("channels activity=%q silence=%q", activity, silence)
	}
	sb.awaitWaiter(activity)
	sb.awaitWaiter(silence)

	sb.signal(activity)
	first := nextEvent(t, events, 5*time.Second)
	if first.Kind != "activity" || first.Session != "fb-watch" || first.At.IsZero() {
		t.Fatalf("first event = %+v", first)
	}

	sb.signal(silence)
	second := nextEvent(t, events, 5*time.Second)
	if second.Kind != "silence" || second.Session != "fb-watch" || second.At.IsZero() {
		t.Fatalf("second event = %+v", second)
	}
	if second.At.Before(first.At) {
		t.Fatalf("events out of order: %v then %v", first.At, second.At)
	}
}

// TestPaneWatchScopesAndRemovesHooks is the registration half: every option
// and hook lands on the session (never globally), it carries the documented
// values, and stop unsets exactly those hooks, leaves the session alive and
// closes the channel.
func TestPaneWatchScopesAndRemovesHooks(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}

	for _, rec := range append(sb.records("options"), sb.records("hooks")...) {
		if rec.Op != "set" {
			continue
		}
		if rec.Target != sb.session {
			t.Errorf("%s %s scoped to %q, want %q", rec.Name, rec.Op, rec.Target, sb.session)
		}
	}
	want := map[string]string{
		"monitor-activity": "on",
		"monitor-silence":  "2",
		"activity-action":  "any",
		"silence-action":   "any",
	}
	for name, value := range want {
		var found string
		for _, rec := range sb.records("options") {
			if rec.Op == "set" && rec.Name == name {
				found = rec.Value
			}
		}
		if found != value {
			t.Errorf("%s = %q, want %q", name, found, value)
		}
	}
	if got := len(sb.named("set", "alert-activity")); got != 1 {
		t.Fatalf("alert-activity armed %d times", got)
	}
	if got := len(sb.named("set", "alert-silence")); got != 1 {
		t.Fatalf("alert-silence armed %d times", got)
	}

	stop()
	stop() // stop is idempotent

	for _, hook := range []string{"alert-activity", "alert-silence"} {
		unset := sb.named("unset", hook)
		if len(unset) != 1 || unset[0].Target != sb.session {
			t.Fatalf("%s unset = %+v, want one on %s", hook, unset, sb.session)
		}
	}
	if _, ok := <-events; ok {
		t.Fatal("the channel is still open after stop")
	}
	if sessions := tmuxSessions(filepath.Join(sb.tmuxDir, "sessions")); len(sessions) != 1 || sessions[0] != sb.session {
		t.Fatalf("stop changed the session list: %v", sessions)
	}
	sb.awaitFile("control-end-" + sb.session)
}

// TestPaneWatchStartIsIdempotent: a second start for the same session shares
// the watch instead of arming a second hook, and the watch lives until the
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
	if got := len(sb.named("set", "alert-activity")); got != 1 {
		t.Fatalf("alert-activity armed %d times, want 1", got)
	}

	stopFirst()
	activity := sb.channelOf("alert-activity")
	sb.awaitWaiter(activity)
	sb.signal(activity)
	if ev := nextEvent(t, first, 5*time.Second); ev.Kind != "activity" {
		t.Fatalf("event after one stop = %+v", ev)
	}

	stopSecond()
	if _, ok := <-first; ok {
		t.Fatal("the channel is still open after the last stop")
	}
}

// TestPaneWatchDeadSessionClosesTheChannel: a session that disappears ends the
// stream instead of leaving a waiter behind.
func TestPaneWatchDeadSessionClosesTheChannel(t *testing.T) {
	sb := newWatchSandbox(t, "fb-watch")
	before := runtime.NumGoroutine()
	events, stop, err := startPaneWatch(sb.root, sb.session)
	if err != nil {
		t.Fatalf("startPaneWatch: %v", err)
	}
	defer stop()
	sb.awaitFile("control-" + sb.session)

	sb.killSession()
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

// TestPaneWatcherPollsNothing is the issue's build-failing check: the watcher
// file contains no timer, no sleep loop and no capture, so the only thing that
// can wake it is tmux.
func TestPaneWatcherPollsNothing(t *testing.T) {
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, "panewatch.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	banned := map[string]bool{
		"Sleep": true, "Tick": true, "NewTicker": true,
		"After": true, "NewTimer": true, "AfterFunc": true,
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
				t.Errorf("panewatch.go calls time.%s at %s; tmux must wake the watcher",
					sel.Sel.Name, fset.Position(node.Pos()))
			}
		case *ast.BasicLit:
			if node.Kind == token.STRING && strings.Contains(node.Value, "capture-pane") {
				t.Errorf("panewatch.go captures a pane at %s", fset.Position(node.Pos()))
			}
		}
		return true
	})
}
