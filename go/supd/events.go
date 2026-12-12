package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"net"
	"strings"
	"sync"
	"time"
)

// The client's half of `watch` (#622). It is the subscription protocol again:
// one connection, an `H` header, then frames until the daemon or the caller
// ends it. What is new is the frame kind: `P` carries one pane event, while
// `O` keeps the journal event #620 defined. Nothing here reads a pane; the
// verb that opened the stream decides what a wakeup is worth.

// paneEvents is what `wait` and `tail --follow` need from a stream: the events,
// the end of the stream, and why it ended. `watchStream` is the real one; a
// test supplies its own channels instead of a socket and tmux.
type paneEvents interface {
	Panes() <-chan wire.PaneEvent
	Done() <-chan struct{}
	End() (string, int)
}

// paneCapture is one read of the pane, in the shape every reading verb already
// answers: the lines, the error lines and the exit code.
type paneCapture func() (lines []string, errs []string, code int)

// watchStream is one live `watch` connection.
type watchStream struct {
	conn  net.Conn
	panes chan wire.PaneEvent
	life  chan wire.JournalEvent
	stop  chan struct{}
	once  sync.Once
	mu    sync.Mutex
	end   string
	code  int
}

// openWatchStream asks the daemon for one stream: `only` names the one pane to
// watch, or "" asks for every live pane and every lifecycle event. A daemon
// that is not running is refused here, before any verb starts waiting.
func openWatchStream(opts options, only string) (*watchStream, error) {
	conn, err := net.DialTimeout("unix", opts.socket, 2*time.Second)
	if err != nil {
		return nil, fmt.Errorf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket)
	}
	argv := []string{"watch"}
	if only != "" {
		argv = append(argv, "--session", only)
	}
	conn.SetWriteDeadline(time.Now().Add(streamHeaderDeadline))
	wire.WriteRequest(conn, wire.Request{Verb: argv[0], Args: argv[1:]})
	// A watch has no total deadline: an idle pane is a normal watch, not a
	// stall. Only the header is bounded, and read clears that bound (#675).
	conn.SetReadDeadline(time.Now().Add(streamHeaderDeadline))
	st := &watchStream{
		conn:  conn,
		panes: make(chan wire.PaneEvent, 32),
		life:  make(chan wire.JournalEvent, 32),
		stop:  make(chan struct{}),
		code:  -1,
	}
	go st.read()
	return st, nil
}

func (st *watchStream) Panes() <-chan wire.PaneEvent     { return st.panes }
func (st *watchStream) Events() <-chan wire.JournalEvent { return st.life }
func (st *watchStream) Done() <-chan struct{}            { return st.stop }

// End is why the stream stopped: the daemon's sentence, if it gave one, and
// its exit code. A connection that ends without an answer is a failure, the
// same rule the one-shot request makes.
func (st *watchStream) End() (string, int) {
	st.mu.Lock()
	defer st.mu.Unlock()
	return st.end, st.code
}

// Close ends the stream from this side. The daemon sees the disconnect and
// drops its share of the watch; nothing is sent for it.
func (st *watchStream) Close() {
	st.conn.Close()
	st.halt()
}

func (st *watchStream) halt() {
	st.once.Do(func() { close(st.stop) })
}

func (st *watchStream) read() {
	scanner := bufio.NewScanner(st.conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	sawHeader := false
	for scanner.Scan() {
		if !sawHeader {
			sawHeader = true
			st.conn.SetReadDeadline(time.Time{})
		}
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case wire.P:
			var ev wire.PaneEvent
			if err := json.Unmarshal([]byte(line[2:]), &ev); err != nil {
				continue
			}
			select {
			case st.panes <- ev:
			case <-st.stop:
				return
			}
		case wire.O:
			var ev wire.JournalEvent
			if err := json.Unmarshal([]byte(line[2:]), &ev); err != nil {
				continue
			}
			select {
			case st.life <- ev:
			case <-st.stop:
				return
			}
		case wire.X:
			st.mu.Lock()
			st.end = line[2:]
			st.mu.Unlock()
		case wire.R:
			if isNum(line[2:]) {
				st.mu.Lock()
				st.code = atoi(line[2:])
				st.mu.Unlock()
			}
		}
	}
	if err := scanner.Err(); err != nil && !sawHeader && isTimeout(err) {
		st.setEnd(fmt.Sprintf("%s: watch: no answer within %s; the daemon accepted the request and stopped",
			prog, streamHeaderDeadline), 1)
	}
	st.finish()
}

// setEnd records why a stream stopped before finish decides on a default.
func (st *watchStream) setEnd(sentence string, code int) {
	st.mu.Lock()
	st.end, st.code = sentence, code
	st.mu.Unlock()
}

// finish records the stream's end once: a daemon that closed without an answer
// is an error rather than a quiet success.
func (st *watchStream) finish() {
	st.mu.Lock()
	if st.code < 0 {
		st.code = 1
		if st.end == "" {
			st.end = prog + ": the daemon closed the watch without an answer"
		}
	}
	st.mu.Unlock()
	st.conn.Close()
	st.halt()
}

// verbSentence renames a stream's terminal sentence for the reader that asked:
// the daemon writes `watch: …`, and `wait` or `tail` should say so in its own
// name.
func verbSentence(sentence, verb string) string {
	if sentence == "" {
		return ""
	}
	return strings.Replace(sentence, "watch: ", verb+": ", 1)
}
