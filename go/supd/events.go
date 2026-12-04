package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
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
	Panes() <-chan PaneEvent
	Done() <-chan struct{}
	End() (string, int)
}

// paneCapture is one read of the pane, in the shape every reading verb already
// answers: the lines, the error lines and the exit code.
type paneCapture func() (lines []string, errs []string, code int)

// watchStream is one live `watch` connection.
type watchStream struct {
	conn  net.Conn
	panes chan PaneEvent
	life  chan journalEvent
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
	fmt.Fprintf(conn, "supd/2 %d\n", len(argv))
	for _, arg := range argv {
		fmt.Fprintf(conn, "%d\n", len(arg))
		io.WriteString(conn, arg)
	}
	st := &watchStream{
		conn:  conn,
		panes: make(chan PaneEvent, 32),
		life:  make(chan journalEvent, 32),
		stop:  make(chan struct{}),
		code:  -1,
	}
	go st.read()
	return st, nil
}

func (st *watchStream) Panes() <-chan PaneEvent     { return st.panes }
func (st *watchStream) Events() <-chan journalEvent { return st.life }
func (st *watchStream) Done() <-chan struct{}       { return st.stop }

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
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case 'P':
			var ev PaneEvent
			if err := json.Unmarshal([]byte(line[2:]), &ev); err != nil {
				continue
			}
			select {
			case st.panes <- ev:
			case <-st.stop:
				return
			}
		case 'O':
			var ev journalEvent
			if err := json.Unmarshal([]byte(line[2:]), &ev); err != nil {
				continue
			}
			select {
			case st.life <- ev:
			case <-st.stop:
				return
			}
		case 'X':
			st.mu.Lock()
			st.end = line[2:]
			st.mu.Unlock()
		case 'R':
			if isNum(line[2:]) {
				st.mu.Lock()
				st.code = atoi(line[2:])
				st.mu.Unlock()
			}
		}
	}
	st.finish()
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
