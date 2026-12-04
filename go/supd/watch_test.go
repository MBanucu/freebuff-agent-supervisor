package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The `watch` stream is the daemon's side of #622: tmux's alerts reach one
// shared pane watch and every reader of that pane sees them. These tests drive
// it over the real socket and the fake tmux in roundtrip_test.go, which
// records the hooks and lets a test post the signal a hook would post.

// watchFrames is one raw `watch` connection, so a test reads the frames the
// client parses without depending on a verb's output.
type watchFrames struct {
	t       *testing.T
	conn    net.Conn
	scanner *bufio.Scanner
	// pending holds frames that arrived before the header, so a refusal is
	// not consumed while the connection is being opened.
	pending []streamFrame
}

type streamFrame struct {
	Kind    byte
	Payload string
}

// watchStreams opens `watch` with the given options.
func (sb *sandbox) watchStreams(args ...string) *watchFrames {
	sb.t.Helper()
	conn, err := net.DialTimeout("unix", sb.sock, 5*time.Second)
	if err != nil {
		sb.t.Fatalf("dial %s: %v", sb.sock, err)
	}
	sb.t.Cleanup(func() { conn.Close() })
	argv := append([]string{"watch"}, args...)
	fmt.Fprintf(conn, "supd/2 %d\n", len(argv))
	for _, arg := range argv {
		fmt.Fprintf(conn, "%d\n", len(arg))
		io.WriteString(conn, arg)
	}
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1<<20)
	stream := &watchFrames{t: sb.t, conn: conn, scanner: scanner}
	// The header means the daemon has registered the reader and armed the
	// watch, so a test may read the fake tmux's hooks as soon as this returns.
	// A refused request answers without one; those frames are kept for next.
	conn.SetReadDeadline(time.Now().Add(20 * time.Second))
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, "H ") {
			break
		}
		if len(line) >= 2 && line[1] == ' ' {
			stream.pending = append(stream.pending, streamFrame{Kind: line[0], Payload: line[2:]})
		}
	}
	return stream
}

// next reads the next frame after the header.
func (w *watchFrames) next() streamFrame {
	w.t.Helper()
	if len(w.pending) > 0 {
		frame := w.pending[0]
		w.pending = w.pending[1:]
		return frame
	}
	w.conn.SetReadDeadline(time.Now().Add(20 * time.Second))
	for w.scanner.Scan() {
		line := w.scanner.Text()
		if len(line) < 2 || line[1] != ' ' || line[0] == 'H' {
			continue
		}
		return streamFrame{Kind: line[0], Payload: line[2:]}
	}
	w.t.Fatalf("the watch stream ended: %v", w.scanner.Err())
	return streamFrame{}
}

func (w *watchFrames) paneEvent() PaneEvent {
	w.t.Helper()
	frame := w.next()
	if frame.Kind != 'P' {
		w.t.Fatalf("frame %c %q, want a pane event", frame.Kind, frame.Payload)
	}
	var ev PaneEvent
	if err := json.Unmarshal([]byte(frame.Payload), &ev); err != nil {
		w.t.Fatalf("pane frame is not PaneEvent JSON: %v (%s)", err, frame.Payload)
	}
	return ev
}

func (w *watchFrames) journalEvent() journalEvent {
	w.t.Helper()
	frame := w.next()
	if frame.Kind != 'O' {
		w.t.Fatalf("frame %c %q, want a journal event", frame.Kind, frame.Payload)
	}
	var ev journalEvent
	if err := json.Unmarshal([]byte(frame.Payload), &ev); err != nil {
		w.t.Fatalf("journal frame is not journal JSON: %v (%s)", err, frame.Payload)
	}
	return ev
}

// paneChannel reads back the channel a pane watch's hook signals, for one
// session, waiting for a client that arms it after the test has started. The
// last registration wins: a restarted watch replaces the hook.
func (sb *sandbox) paneChannel(session, hook string) string {
	sb.t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		if channel := sb.findPaneChannel(session, hook); channel != "" {
			return channel
		}
		if time.Now().After(deadline) {
			sb.t.Fatalf("no %s channel was armed for %s", hook, session)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func (sb *sandbox) findPaneChannel(session, hook string) string {
	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, "hooks"))
	if err != nil {
		return ""
	}
	channel := ""
	for _, line := range strings.Split(string(raw), "\n") {
		parts := strings.SplitN(line, "\t", 4)
		if len(parts) < 4 || parts[0] != "set" || parts[1] != session || parts[2] != hook {
			continue
		}
		words := strings.Fields(parts[3])
		if len(words) == 3 && words[0] == "wait-for" && words[1] == "-S" {
			channel = words[2]
		}
	}
	return channel
}

// awaitPaneWaiter makes sure the watcher is blocked on the channel before a
// test posts the signal that hook would post.
func (sb *sandbox) awaitPaneWaiter(channel string) {
	sb.t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		if _, err := os.Stat(filepath.Join(sb.tmuxDir, "waiting-"+channel)); err == nil {
			return
		}
		if time.Now().After(deadline) {
			sb.t.Fatalf("the pane watcher never waited on %s", channel)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func (sb *sandbox) signalPane(channel string) {
	sb.t.Helper()
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "signal-"+channel), nil, 0o600); err != nil {
		sb.t.Fatal(err)
	}
}

// TestWatchStreamsPaneAlerts: `watch --session` starts the pane watch and
// hands the alert to the reader as a `P` frame naming the tmux session.
func TestWatchStreamsPaneAlerts(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	stream := sb.watchStreams("--session", "hello")
	activity := sb.paneChannel("fb-hello", "alert-activity")
	sb.awaitPaneWaiter(activity)
	sb.signalPane(activity)

	ev := stream.paneEvent()
	if ev.Session != "fb-hello" || ev.Kind != paneKindActivity {
		t.Fatalf("pane event = %+v, want an activity alert for fb-hello", ev)
	}
	if ev.At.IsZero() {
		t.Fatalf("pane event carries no time: %+v", ev)
	}
}

// TestWatchStreamsLifecycleEvents is the dashboard's stream: `watch` with no
// session carries the journal's lifecycle events, and a session started after
// the reader connected reaches it without another request.
func TestWatchStreamsLifecycleEvents(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)

	stream := sb.watchStreams()
	if _, errOut, code := sb.run("start", "beta", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start beta: code=%d stderr=%s", code, errOut)
	}
	ev := stream.journalEvent()
	if ev.Session != "beta" || ev.To != "started" {
		t.Fatalf("lifecycle event = %+v, want beta started", ev)
	}
	if ev.Cursor <= 0 {
		t.Fatalf("lifecycle event carries no cursor: %+v", ev)
	}
}

// TestWatchRefusesAnUnknownSession: the stream validates before it streams, so
// a caller waiting on a name that does not exist is answered instead of
// hanging.
func TestWatchRefusesAnUnknownSession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)

	stream := sb.watchStreams("--session", "ghost")
	frame := stream.next()
	if frame.Kind != 'X' || !strings.Contains(frame.Payload, "unknown session") {
		t.Fatalf("frame %c %q, want watch: unknown session", frame.Kind, frame.Payload)
	}
	end := stream.next()
	if end.Kind != 'R' || end.Payload != "1" {
		t.Fatalf("frame %c %q, want R 1", end.Kind, end.Payload)
	}
}
