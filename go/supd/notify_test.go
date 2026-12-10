package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestNotificationLineIsTheSupervisorSentence pins the line an agent receives:
// a local timestamp to the millisecond, four spaces, and the target's name.
func TestNotificationLineIsTheSupervisorSentence(t *testing.T) {
	at := time.Date(2026, 12, 4, 23, 34, 42, 123000000, time.Local)
	line := notificationLine(at, "agent-603")
	if line != "2026-12-04 23:34:42.123    agent-603 is idling" {
		t.Fatalf("line = %q", line)
	}
}

// TestSubscribeTypesWhenTheTargetIdles is the feature end to end: a busy pane
// goes quiet at its composer, the daemon notices the turn is over, and the
// subscriber's chat receives the line through the same paste `send` uses.
func TestSubscribeTypesWhenTheTargetIdles(t *testing.T) {
	quiet, settle := paneSilence, paneSettle
	paneSilence, paneSettle = 300*time.Millisecond, 20*time.Millisecond
	t.Cleanup(func() { paneSilence, paneSettle = quiet, settle })

	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	if err := os.WriteFile(paneFile, []byte("working...\n▍Add to the current task (/ for commands)\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "subscriber")
	openSession(t, sb, "target")

	out, errOut, code := sb.run("notify", "--as", "subscriber", "--session", "target")
	if code != 0 {
		t.Fatalf("notify: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "notify=on subscriber=subscriber session=target") {
		t.Fatalf("notify answered %q", out)
	}
	if list, _, _ := sb.run("notifications"); !strings.Contains(list, "subscriber=subscriber session=target event=idle") {
		t.Fatalf("notifications = %q", list)
	}

	// The subscription attached before the feed started, so this pipe is the
	// watcher's. The first chunk gives it the busy screen as its baseline; the
	// turn then draws on, and the notifier's capture of that activity is what
	// records the turn (#724).
	pipe := sb.panePipe("fb-target")
	base := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, base+1)
	if err := os.WriteFile(paneFile,
		[]byte("working...  23s\n▍Add to the current task (/ for commands)\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	// The watcher captures the change and the notifier captures the turn.
	awaitCaptures(t, sb.tmuxDir, base+3)
	if err := os.WriteFile(paneFile, []byte("all done\nEnter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}

	await := func(want int) {
		t.Helper()
		deadline := time.Now().Add(15 * time.Second)
		for {
			got := 0
			for _, rec := range typedTexts(t, sb) {
				if rec.Session != "fb-subscriber" {
					continue
				}
				if !strings.HasSuffix(rec.Text, "    target is idling") {
					t.Fatalf("notification text = %q", rec.Text)
				}
				at, err := time.ParseInLocation("2006-01-02 15:04:05.000    target is idling", rec.Text, time.Local)
				if err != nil {
					t.Fatalf("notification text %q: %v", rec.Text, err)
				}
				if time.Since(at) > time.Minute || time.Since(at) < -time.Minute {
					t.Fatalf("notification timestamp is not now: %v", at)
				}
				got++
			}
			if got >= want {
				return
			}
			if time.Now().After(deadline) {
				t.Fatalf("the subscriber received %d idle line(s), want %d; typed=%#v",
					got, want, typedTexts(t, sb))
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	await(1)

	// A second turn must notify again: the activity between the two idle
	// screens opens the latch the first one closed. The settle's one capture
	// of the subscriber runs after the line was typed, so give it time to
	// finish before counting the next turn's captures.
	time.Sleep(400 * time.Millisecond)
	captured := captureCount(sb.tmuxDir)
	if err := os.WriteFile(paneFile, []byte("working...\n▍Add to the current task (/ for commands)\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	// The watcher sees the busy change and the notifier records the turn.
	awaitCaptures(t, sb.tmuxDir, captured+2)
	if err := os.WriteFile(paneFile, []byte("done again\nEnter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	await(2)
}

// TestNotifyIgnoresAReflowThatSettlesAtTheComposer: a window resize reflows
// the pane and leaves the composer on screen, but no turn ran, so the
// subscriber hears nothing (#724). Attaching the dashboard's terminal is
// itself a resize (#638), so the false positive would reach every subscriber.
func TestNotifyIgnoresAReflowThatSettlesAtTheComposer(t *testing.T) {
	quiet, settle := paneSilence, paneSettle
	paneSilence, paneSettle = 300*time.Millisecond, 20*time.Millisecond
	t.Cleanup(func() { paneSilence, paneSettle = quiet, settle })

	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	composer := "Enter a coding task or / for commands\n"
	if err := os.WriteFile(paneFile, []byte(composer), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "subscriber")
	openSession(t, sb, "target")
	if _, errOut, code := sb.run("notify", "--as", "subscriber", "--session", "target"); code != 0 {
		t.Fatalf("notify: code=%d stderr=%s", code, errOut)
	}

	// The first chunk is the watcher's baseline at the composer.
	pipe := sb.panePipe("fb-target")
	base := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, base+1)

	// The pane reflows to a wider screen that still ends at the composer. The
	// change is an activity, but its capture shows no turn, so the silence
	// after it must stay quiet too.
	reflowed := "  session target  " + strings.Repeat("─", 60) + "\n" + composer
	if err := os.WriteFile(paneFile, []byte(reflowed), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, base+3)
	time.Sleep(2 * paneSilence)
	if recs := typedTexts(t, sb); len(recs) != 0 {
		t.Fatalf("a reflow that settled at the composer notified: %#v", recs)
	}
}

// TestNotifyTypesIntoABusySubscriber: an idle line is news about the watched
// session, not a task for the subscriber, so it is typed the way
// `send --force` types — now, into whatever the subscriber's pane shows. The
// wait this replaces lost the line to a ready-timeout when the subscriber was
// mid-turn (#679).
func TestNotifyTypesIntoABusySubscriber(t *testing.T) {
	quiet, settle := paneSilence, paneSettle
	paneSilence, paneSettle = 300*time.Millisecond, 20*time.Millisecond
	t.Cleanup(func() { paneSilence, paneSettle = quiet, settle })

	sb := newSandbox(t)
	panes := t.TempDir()
	composer := []byte("Enter a coding task or / for commands\n")
	for _, name := range []string{"fb-subscriber", "fb-target"} {
		if err := os.WriteFile(filepath.Join(panes, name), composer, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("FAKE_TMUX_PANE_DIR", panes)
	sb.startDaemon(0)
	openSession(t, sb, "subscriber")
	openSession(t, sb, "target")
	if _, errOut, code := sb.run("notify", "--as", "subscriber", "--session", "target"); code != 0 {
		t.Fatalf("notify: code=%d stderr=%s", code, errOut)
	}

	// The subscriber is in a turn while the target comes back to rest.
	busy := []byte("  • Thinking\n working...  22s  • Esc\n▍Add to the current task (/ for commands)\n")
	if err := os.WriteFile(filepath.Join(panes, "fb-subscriber"), busy, 0o600); err != nil {
		t.Fatal(err)
	}
	pipe := sb.panePipe("fb-target")
	base := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, base+1)

	// The target's turn draws a busy screen, which the notifier records,
	// before it comes back to rest (#724).
	if err := os.WriteFile(filepath.Join(panes, "fb-target"),
		[]byte("working...  22s\n▍Add to the current task (/ for commands)\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, base+3)
	if err := os.WriteFile(filepath.Join(panes, "fb-target"),
		[]byte("all done\nEnter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}

	deadline := time.Now().Add(15 * time.Second)
	for {
		for _, rec := range typedTexts(t, sb) {
			if rec.Session == "fb-subscriber" && strings.HasSuffix(rec.Text, "    target is idling") {
				return
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("the busy subscriber received no idle line; typed=%#v", typedTexts(t, sb))
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// TestSubscriptionsSurviveADaemonRestart: unlike a `subscribe` reader, the
// pair is state in the root, so the next daemon arms it again for the sessions
// it finds live.
func TestSubscriptionsSurviveADaemonRestart(t *testing.T) {
	sb := newSandbox(t)
	first := sb.startDaemon(0)
	openSession(t, sb, "subscriber")
	openSession(t, sb, "target")
	if _, errOut, code := sb.run("notify", "--as", "subscriber", "--session", "target"); code != 0 {
		t.Fatalf("notify: code=%d stderr=%s", code, errOut)
	}
	raw, err := os.ReadFile(filepath.Join(sb.root, subscriptionsName))
	if err != nil || !strings.Contains(string(raw), `"subscriber":"subscriber"`) {
		t.Fatalf("subscriptions file = %q err=%v", raw, err)
	}

	sb.stopDaemon(first)
	sb.startDaemon(0)

	out, errOut, code := sb.run("notifications")
	if code != 0 {
		t.Fatalf("notifications: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "subscriber=subscriber session=target") {
		t.Fatalf("the restarted daemon did not rearm the pair: %q", out)
	}
}

// TestNotifyRefusesAPairItCannotDeliver: a typo in either name is answered,
// and a session watching itself is refused rather than delivering its own
// turns back to it.
func TestNotifyRefusesAPairItCannotDeliver(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	for _, tc := range []struct {
		args []string
		want string
	}{
		{[]string{"--as", "hello", "--session", "hello"}, "cannot subscribe to itself"},
		{[]string{"--as", "hello", "--session", "ghost"}, "unknown session: ghost"},
		{[]string{"--as", "ghost", "--session", "hello"}, "unknown session: ghost"},
		{[]string{"--session", "hello"}, "--as SUBSCRIBER"},
	} {
		_, errOut, code := sb.run(append([]string{"notify"}, tc.args...)...)
		if code == 0 || !strings.Contains(errOut, tc.want) {
			t.Fatalf("notify %v: code=%d stderr=%q, want %q", tc.args, code, errOut, tc.want)
		}
	}
	if out, _, code := sb.run("unnotify", "--as", "hello", "--session", "hello"); code == 0 {
		t.Fatalf("unnotify of a pair that was never armed exited 0: %q", out)
	}
}
