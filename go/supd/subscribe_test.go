package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// liveSubscription is one raw `subscribe` connection, so a test can read the
// frames the CLI prints without depending on its stdout buffering.
type liveSubscription struct {
	t       *testing.T
	conn    net.Conn
	scanner *bufio.Scanner
}

// subscribeSince opens a subscription. A negative since sends no --since, so
// the daemon uses its zero default.
func (sb *sandbox) subscribeSince(since int64) *liveSubscription {
	sb.t.Helper()
	conn, err := net.DialTimeout("unix", sb.sock, 5*time.Second)
	if err != nil {
		sb.t.Fatalf("dial %s: %v", sb.sock, err)
	}
	argv := []string{"subscribe"}
	if since >= 0 {
		argv = append(argv, "--since", strconv.FormatInt(since, 10))
	}
	fmt.Fprintf(conn, "supd/2 %d\n", len(argv))
	for _, arg := range argv {
		fmt.Fprintf(conn, "%d\n", len(arg))
		io.WriteString(conn, arg)
	}
	sb.t.Cleanup(func() { conn.Close() })
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1<<20)
	return &liveSubscription{t: sb.t, conn: conn, scanner: scanner}
}

// header waits for the H frame. It is the subscription's handshake: after it,
// the reader is registered and the replay that follows is fixed.
func (s *liveSubscription) header() {
	s.t.Helper()
	s.conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	for s.scanner.Scan() {
		line := s.scanner.Text()
		if strings.HasPrefix(line, "H ") {
			return
		}
		s.t.Fatalf("expected the subscription header, got %q", line)
	}
	s.t.Fatalf("no subscription header: %v", s.scanner.Err())
}

// event reads the next event frame and insists it is one JSON object, which is
// the shape both `GET /events` and the handler use.
func (s *liveSubscription) event() wire.JournalEvent {
	s.t.Helper()
	s.conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	for s.scanner.Scan() {
		line := s.scanner.Text()
		if strings.HasPrefix(line, "H ") {
			continue
		}
		if len(line) < 2 || line[1] != ' ' || line[0] != 'O' {
			s.t.Fatalf("frame is not an event: %q", line)
		}
		var ev wire.JournalEvent
		if err := json.Unmarshal([]byte(line[2:]), &ev); err != nil {
			s.t.Fatalf("event frame is not journal JSON: %v (%s)", err, line)
		}
		return ev
	}
	s.t.Fatalf("no event: %v", s.scanner.Err())
	return wire.JournalEvent{}
}

// lifecycleEvent reads the next event whose state moved. A metadata transition
// — a recording's cast path, a directory or model refresh — carries from == to:
// it is history a reader sees, but it is not a lifecycle fact, so a test that
// pins the sequence of facts skips it (#750).
func (s *liveSubscription) lifecycleEvent() wire.JournalEvent {
	s.t.Helper()
	for {
		ev := s.event()
		if ev.From != ev.To {
			return ev
		}
	}
}

// TestSubscribeTwoSubscribers is #620's first case: two readers of the same
// journal see a start, a refusal and a stop at the moment each happens, in
// cursor order and with identical cursors.
func TestSubscribeTwoSubscribers(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)
	one := sb.subscribeSince(-1)
	two := sb.subscribeSince(-1)
	one.header()
	two.header()

	if _, errOut, code := sb.run("start", "sub-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start sub-1: code=%d stderr=%s", code, errOut)
	}
	if _, _, code := sb.run("start", "sub-2", "--dir", newPlainDir(t), "--model", "m-1"); code != 1 {
		t.Fatalf("start sub-2 over the slot limit: code=%d, want 1", code)
	}
	if _, errOut, code := sb.run("stop", "sub-1"); code != 0 {
		t.Fatalf("stop sub-1: code=%d stderr=%s", code, errOut)
	}

	want := []struct{ session, to string }{
		{"sub-1", "started"},
		{"sub-2", "refused"},
		{"sub-1", "stopped"},
	}
	cursors := make([][]int64, 2)
	for i, sub := range []*liveSubscription{one, two} {
		for _, expected := range want {
			ev := sub.lifecycleEvent()
			if ev.Session != expected.session || ev.To != expected.to {
				t.Fatalf("subscriber %d saw session=%s to=%s, want session=%s to=%s",
					i, ev.Session, ev.To, expected.session, expected.to)
			}
			if n := len(cursors[i]); n > 0 && ev.Cursor <= cursors[i][n-1] {
				t.Fatalf("subscriber %d cursors are not increasing: %v then %d",
					i, cursors[i], ev.Cursor)
			}
			cursors[i] = append(cursors[i], ev.Cursor)
		}
	}
	for i := range cursors[0] {
		if cursors[0][i] != cursors[1][i] {
			t.Fatalf("the two subscribers saw different cursors: %v and %v",
				cursors[0], cursors[1])
		}
	}
}

// TestSubscribeSinceReplaysThenLives is #620's second case: --since replays
// exactly the journal entries `GET /events?since=` answers, in the same order,
// and then the same connection carries the next event live.
func TestSubscribeSinceReplaysThenLives(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)
	if _, errOut, code := sb.run("start", "replay-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start replay-1: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("stop", "replay-1"); code != 0 {
		t.Fatalf("stop replay-1: code=%d stderr=%s", code, errOut)
	}

	// The HTTP read is the contract: the stream must answer the same events.
	doc := sb.status()
	if doc.HTTP == "" {
		t.Fatal("status --json names no http address")
	}
	resp, err := http.Get("http://" + doc.HTTP + "/events?since=1")
	if err != nil {
		t.Fatalf("GET /events?since=1: %v", err)
	}
	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil {
		t.Fatalf("read /events: %v", err)
	}
	var viaHTTP wire.EventsDoc
	if err := json.Unmarshal(body, &viaHTTP); err != nil {
		t.Fatalf("/events is not events JSON: %v\n%s", err, body)
	}
	// The start also journaled its recording's metadata transition; this is
	// about the lifecycle facts, so the one stopped event is what it reads.
	var stopped wire.JournalEvent
	for _, ev := range viaHTTP.Events {
		if ev.From != ev.To {
			stopped = ev
		}
	}
	if stopped.To != "stopped" {
		t.Fatalf("/events?since=1 reads %+v", viaHTTP)
	}

	sub := sb.subscribeSince(1)
	sub.header()
	replayed := sub.lifecycleEvent()
	if replayed.Cursor != stopped.Cursor ||
		replayed.Session != stopped.Session ||
		replayed.From != stopped.From ||
		replayed.To != stopped.To ||
		replayed.At != stopped.At {
		t.Fatalf("the replay reads %+v, GET /events reads %+v", replayed, stopped)
	}

	// The same connection then carries a new event without another read.
	if _, errOut, code := sb.run("start", "replay-2", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start replay-2: code=%d stderr=%s", code, errOut)
	}
	live := sub.lifecycleEvent()
	if live.Session != "replay-2" || live.To != "started" || live.Cursor <= replayed.Cursor {
		t.Fatalf("the live event reads %+v after cursor %d", live, replayed.Cursor)
	}
}

// TestSubscribeClientGoneDoesNotAffectNext is #620's third case, through the
// CLI: `supd subscribe` prints one JSON event per line, and killing it (Ctrl-C)
// leaves the daemon serving, so the next subscriber sees the next event.
func TestSubscribeClientGoneDoesNotAffectNext(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	if _, errOut, code := sb.run("start", "gone-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start gone-1: code=%d stderr=%s", code, errOut)
	}

	argv := []string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock, "subscribe", "--since", "0"}
	cmd := exec.Command(os.Args[0], argv...)
	cmd.Dir = sb.root
	cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	var stderr strings.Builder
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		t.Fatalf("start the subscribe client: %v", err)
	}
	lines := make(chan string, 8)
	go func() {
		scanner := bufio.NewScanner(stdout)
		for scanner.Scan() {
			lines <- scanner.Text()
		}
		close(lines)
	}()

	var replayed wire.JournalEvent
	select {
	case line, ok := <-lines:
		if !ok {
			cmd.Process.Kill()
			cmd.Wait()
			t.Fatalf("the client printed nothing: stderr=%s", stderr.String())
		}
		if err := json.Unmarshal([]byte(line), &replayed); err != nil {
			cmd.Process.Kill()
			cmd.Wait()
			t.Fatalf("stdout is not one JSON event per line: %q (%v)", line, err)
		}
	case <-time.After(10 * time.Second):
		cmd.Process.Kill()
		cmd.Wait()
		t.Fatalf("the client printed no event: stderr=%s", stderr.String())
	}
	if replayed.Session != "gone-1" || replayed.To != "started" {
		t.Fatalf("the client printed %+v", replayed)
	}

	// Ctrl-C closes the socket. The daemon must forget the reader rather than
	// keeping a dead subscription alive.
	if err := cmd.Process.Kill(); err != nil {
		t.Fatalf("kill the subscribe client: %v", err)
	}
	cmd.Wait()

	// The next reader resumes after the event the departed one saw, so only
	// the new stop arrives live rather than the journal being replayed.
	next := sb.subscribeSince(replayed.Cursor)
	next.header()
	if _, errOut, code := sb.run("stop", "gone-1"); code != 0 {
		t.Fatalf("stop gone-1 after the client went away: code=%d stderr=%s", code, errOut)
	}
	ev := next.lifecycleEvent()
	if ev.Session != "gone-1" || ev.To != "stopped" {
		t.Fatalf("the next subscriber saw %+v", ev)
	}
	// The stop archived the row (#647), and the daemon still answers for it.
	doc := sb.status()
	if doc.Count != 0 || len(doc.Archived) != 1 || doc.Archived[0].Name != "gone-1" {
		t.Fatalf("the daemon stopped serving after a subscriber left: %+v / %+v", doc.Sessions, doc.Archived)
	}
}

// TestJournalDropsSlowSubscriber pins the bound: appending never waits for a
// reader, an unread queue is dropped, and the journal keeps serving readers
// that arrive after the drop.
func TestJournalDropsSlowSubscriber(t *testing.T) {
	j := openJournal(filepath.Join(t.TempDir(), "events.jsonl"))
	slow := j.subscribe()
	// This is exactly what append does while holding the journal's lock, so
	// the loop is the path a full queue sees, without 260 journal writes.
	j.mu.Lock()
	for i := 0; i < subscriberQueue+4; i++ {
		j.publishLocked(wire.JournalEvent{Cursor: int64(i + 1), Session: "s", To: "started"})
	}
	j.mu.Unlock()
	select {
	case <-slow.closed:
	default:
		t.Fatal("the journal did not drop a subscriber whose queue filled")
	}

	fresh := j.subscribe()
	j.append("s", "", "stopped", "")
	select {
	case ev := <-fresh.ch:
		if ev.To != "stopped" {
			t.Fatalf("a later subscriber saw %+v", ev)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("a later subscriber got no event after the slow one was dropped")
	}
	j.unsubscribe(slow)
	j.unsubscribe(fresh)
}
