package main

import (
	"bufio"
	"errors"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"time"
)

// The protocol is one request per connection, except `subscribe`, whose
// request keeps the connection open:
//
//	supd/2 N        N length-prefixed arguments follow
//	<length>        the argument's byte count, then exactly that many bytes
//	H since=N       subscribe only: the subscription is live
//	O <line>        a line for the caller's stdout
//	X <line>        a line for the caller's stderr
//	K <json>        the typed result: {"kind":...,"fields":{...}}
//	R <exit code>   the verb's answer; the connection ends after it
//
// Arguments are length-prefixed so text reaches the daemon byte for byte:
// newlines, tabs and quotes are data, not framing. supd/1 (one line per
// argument) is still read by the daemon.

const (
	// dialTimeout bounds connecting to the daemon's socket.
	dialTimeout = 2 * time.Second
	// readVerbDeadline is the whole request/answer for a verb the daemon
	// answers from its own state: status, sessions, tail, snapshot, attach.
	readVerbDeadline = 10 * time.Second
	// paneVerbDeadline covers the verbs that wait for the client's composer
	// (readyWait is 90s) and for the picker (pickerWait is 15s).
	paneVerbDeadline = 3 * time.Minute
	// streamHeaderDeadline bounds only the H header of `subscribe` and
	// `watch`; once the stream is live it has no total deadline, because a
	// quiet journal or an idle pane is a normal stream, not a stall (#675).
	streamHeaderDeadline = 10 * time.Second
)

// verbDeadline is the whole request/answer for one verb (#675). A verb that
// waits on the pane is given minutes; a read gets seconds. `wait` is not one
// request: its total bound is its own --timeout, its watch stream carries only
// the header deadline, and each capture it makes is a read.
func verbDeadline(verb string) time.Duration {
	switch verb {
	case "send", "start", "launch", "resume":
		return paneVerbDeadline
	}
	return readVerbDeadline
}

// isTimeout reports whether err is a deadline the client set, rather than a
// connection the peer closed.
func isTimeout(err error) bool {
	var netErr net.Error
	return errors.Is(err, os.ErrDeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout())
}

func request(opts options, verb string, args []string) wire.Result {
	deadline := verbDeadline(verb)
	conn, err := net.DialTimeout("unix", opts.socket, dialTimeout)
	if err != nil {
		return wire.Result{Err: []string{fmt.Sprintf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket)}, Code: 1}
	}
	defer conn.Close()
	// The deadline covers the write and the answer: a daemon that accepts and
	// never answers ends the verb instead of hanging it. A start that times out
	// is reported, never retried: its pane may already exist (#675).
	conn.SetDeadline(time.Now().Add(deadline))
	wire.WriteRequest(conn, wire.Request{Verb: verb, Args: args})
	result := wire.Result{Code: -1}
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case wire.O:
			result.Out = append(result.Out, line[2:])
		case wire.X:
			result.Err = append(result.Err, line[2:])
		case wire.K:
			if kind, fields, err := wire.ParseKind(line[2:]); err == nil {
				result.Kind, result.Fields = kind, fields
			}
		case wire.R:
			if value := line[2:]; isNum(value) {
				result.Code = atoi(value)
			}
		}
	}
	if result.Code < 0 {
		if err := scanner.Err(); err != nil && isTimeout(err) {
			return wire.Result{Out: result.Out, Err: append(result.Err, fmt.Sprintf(
				"%s: no answer within %s; the daemon accepted the request and stopped",
				verb, deadline)), Code: 1}
		}
		return wire.Result{Out: result.Out, Err: append(result.Err,
			prog+": the daemon closed the connection without an answer"), Code: 1}
	}
	return result
}

// callDaemon prints one round trip's answer on the caller's streams and
// returns its exit code: what every verb with nothing to do with the answer
// uses.
func callDaemon(opts options, verb string, args []string) int {
	result := request(opts, verb, args)
	printLines(result.Out, os.Stdout)
	printLines(result.Err, os.Stderr)
	return result.Code
}

func printLines(lines []string, w io.Writer) {
	for _, line := range lines {
		fmt.Fprintln(w, line)
	}
}

// runSubscribe prints one JSON event per line from a long-lived subscription
// and returns when it is interrupted or the daemon stops (#620). The H header
// and any frame other than O, X or R are framing, not output; a dropped
// subscription is the daemon's X sentence on stderr and its exit code.
func runSubscribe(opts options, args []string) int {
	since := ""
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--since":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "subscribe: --since needs a cursor")
			}
			if !isNum(args[i+1]) {
				return fail(2, "subscribe: --since must be a non-negative cursor")
			}
			since = args[i+1]
			i++
		default:
			return fail(2, "subscribe: unknown option: "+args[i])
		}
	}
	conn, err := net.DialTimeout("unix", opts.socket, 2*time.Second)
	if err != nil {
		return fail(1, fmt.Sprintf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket))
	}
	defer conn.Close()
	argv := []string{"subscribe"}
	if since != "" {
		argv = append(argv, "--since", since)
	}
	conn.SetWriteDeadline(time.Now().Add(streamHeaderDeadline))
	wire.WriteRequest(conn, wire.Request{Verb: argv[0], Args: argv[1:]})
	// Only the header is bounded: a live subscription stays open for as long
	// as the journal is quiet, so a total deadline would end a working stream.
	conn.SetReadDeadline(time.Now().Add(streamHeaderDeadline))
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	sawHeader := false
	for scanner.Scan() {
		if !sawHeader {
			sawHeader = true
			conn.SetReadDeadline(time.Time{})
		}
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case wire.O:
			fmt.Fprintln(os.Stdout, line[2:])
		case wire.X:
			fmt.Fprintln(os.Stderr, line[2:])
		case wire.R:
			if value := line[2:]; isNum(value) {
				return atoi(value)
			}
		}
	}
	if err := scanner.Err(); err != nil {
		if !sawHeader && isTimeout(err) {
			return fail(1, fmt.Sprintf(
				"subscribe: no answer within %s; the daemon accepted the request and stopped",
				streamHeaderDeadline))
		}
		return fail(1, "subscribe: "+err.Error())
	}
	// The daemon stopped (or closed the stream): the subscription ended with
	// no error of its own.
	return 0
}

// runTail prints the pane's recent lines. --follow opens one `watch` stream
// and reads the pane only when that stream says the pane changed: an activity
// or silence event is the wakeup, and the capture after it prints the lines
// this process has not printed yet. Ctrl-C ends it, and a pane that is gone
// ends the stream in the daemon's own words (#603, #622).
func runTail(opts options, args []string) int {
	follow := false
	rest := make([]string, 0, len(args))
	for _, arg := range args {
		if arg == "--follow" {
			follow = true
			continue
		}
		rest = append(rest, arg)
	}
	if !follow {
		return callDaemon(opts, "tail", rest)
	}
	// The first read is the baseline every later capture is compared with, and
	// it is the read that refuses a missing NAME or an unknown or gone pane in
	// tail's own words before a stream is opened.
	first := request(opts, "tail", rest)
	if first.Code != 0 {
		printLines(first.Err, os.Stderr)
		printLines(first.Out, os.Stdout)
		return first.Code
	}
	printLines(first.Out, os.Stdout)
	if len(rest) != 1 {
		// The read above answers anything but exactly one name; a successful
		// one therefore has exactly one.
		return 0
	}
	stream, err := openWatchStream(opts, rest[0])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer stream.Close()
	return followTail(stream, func() ([]string, []string, int) {
		result := request(opts, "tail", rest)
		return result.Out, result.Err, result.Code
	}, first.Out, os.Stdout, os.Stderr)
}

// followTail prints what each wakeup brought. The capture happens on the
// event, never between events, so a quiet pane costs nothing.
func followTail(stream paneEvents, capture paneCapture, prev []string,
	out, errOut io.Writer) int {
	for {
		select {
		case <-stream.Panes():
			next, errs, code := capture()
			if code != 0 {
				printLines(errs, errOut)
				return code
			}
			printLines(freshLines(prev, next), out)
			prev = next
		case <-stream.Done():
			sentence, code := stream.End()
			if line := verbSentence(sentence, "tail"); line != "" {
				fmt.Fprintln(errOut, line)
			}
			return code
		}
	}
}

// freshLines is what a wakeup added: the longest suffix of prev that is also
// the head of next is the overlap, and what follows it is new. A pane that
// scrolled its whole height between two captures shares nothing and is printed
// whole.
func freshLines(prev, next []string) []string {
	limit := len(prev)
	if len(next) < limit {
		limit = len(next)
	}
	for k := limit; k > 0; k-- {
		if sameLines(prev[len(prev)-k:], next[:k]) {
			return next[k:]
		}
	}
	return next
}

func sameLines(a, b []string) bool {
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// runAttach asks the daemon whether the pane is there, then becomes tmux
// attach in this process: detaching returns the caller to its shell and the
// daemon keeps serving every other session (#603).
func runAttach(opts options, args []string) int {
	result := request(opts, "attach", args)
	if result.Code != 0 {
		printLines(result.Out, os.Stdout)
		printLines(result.Err, os.Stderr)
		return result.Code
	}
	tmuxName := ""
	for _, line := range result.Out {
		for _, word := range strings.Fields(line) {
			if value, ok := strings.CutPrefix(word, "tmux="); ok {
				tmuxName = value
			}
		}
	}
	if tmuxName == "" {
		return fail(1, "the daemon named no pane to attach")
	}
	tmux := tmuxBin()
	if tmux == "" {
		return fail(1, "no tmux found (set FREEBUFF_TMUX)")
	}
	cmd, err := tmuxCall(tmux).Attach(tmuxName)
	if err != nil {
		return fail(1, err.Error())
	}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return exit.ExitCode()
		}
		return fail(1, "tmux attach failed: "+err.Error())
	}
	return 0
}
