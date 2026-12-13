package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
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

// paneEvent reads the next `P` frame. A session watch carries the journal's
// events on the same connection, so a lifecycle or metadata event that arrives
// first is passed over rather than mistaken for a pane alert.
func (w *watchFrames) paneEvent() wire.PaneEvent {
	w.t.Helper()
	frame := w.next()
	for frame.Kind != 'P' {
		frame = w.next()
	}
	var ev wire.PaneEvent
	if err := json.Unmarshal([]byte(frame.Payload), &ev); err != nil {
		w.t.Fatalf("pane frame is not wire.PaneEvent JSON: %v (%s)", err, frame.Payload)
	}
	return ev
}

// journalEvent reads the next `O` frame, passing over the pane alerts a
// session watch interleaves with the journal's events.
func (w *watchFrames) journalEvent() wire.JournalEvent {
	w.t.Helper()
	frame := w.next()
	for frame.Kind != 'O' {
		frame = w.next()
	}
	var ev wire.JournalEvent
	if err := json.Unmarshal([]byte(frame.Payload), &ev); err != nil {
		w.t.Fatalf("journal frame is not journal JSON: %v (%s)", err, frame.Payload)
	}
	return ev
}

// panePipe waits for the watcher to open its pipe on the session and returns
// the write end tmux's `cat` would hold, so a test posts the chunk the pane
// would draw. Opening the write end blocks until the watcher's reader is there,
// which is the handshake a real tmux performs too.
func (sb *sandbox) panePipe(session string) *os.File {
	sb.t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		if command := recordedPipe(sb.tmuxDir, session); command != "" {
			return openFIFO(sb.t, pipeFIFO(command))
		}
		if time.Now().After(deadline) {
			sb.t.Fatalf("no pipe-pane was opened for %s", session)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// TestWatchStreamsPaneAlerts: `watch --session` starts the pane watch and
// hands the alert to the reader as a `P` frame naming the tmux session.
func TestWatchStreamsPaneAlerts(t *testing.T) {
	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	if err := os.WriteFile(paneFile, []byte("one\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "hello")

	stream := sb.watchStreams("--session", "hello")
	pipe := sb.panePipe("fb-hello")
	// The first capture is the baseline; the changed screen after it is
	// the activity the reader is owed (#633).
	before := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		sb.t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	if err := os.WriteFile(paneFile, []byte("one\ntwo\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		sb.t.Fatal(err)
	}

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
