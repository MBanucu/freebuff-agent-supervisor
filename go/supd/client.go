package main

import (
	"bufio"
	"errors"
	"fmt"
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
//	R <exit code>   the verb's answer; the connection ends after it
//
// Arguments are length-prefixed so text reaches the daemon byte for byte:
// newlines, tabs and quotes are data, not framing. supd/1 (one line per
// argument) is still read by the daemon.
func request(opts options, verb string, args []string) (out, errs []string, code int) {
	conn, err := net.DialTimeout("unix", opts.socket, 2*time.Second)
	if err != nil {
		return nil, []string{fmt.Sprintf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket)}, 1
	}
	defer conn.Close()
	fmt.Fprintf(conn, "supd/2 %d\n", len(args)+1)
	writeArg := func(arg string) {
		fmt.Fprintf(conn, "%d\n", len(arg))
		io.WriteString(conn, arg)
	}
	writeArg(verb)
	for _, arg := range args {
		writeArg(arg)
	}
	code = -1
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case 'O':
			out = append(out, line[2:])
		case 'X':
			errs = append(errs, line[2:])
		case 'R':
			if value := line[2:]; isNum(value) {
				code = atoi(value)
			}
		}
	}
	if code < 0 {
		return out, append(errs, prog+": the daemon closed the connection without an answer"), 1
	}
	return out, errs, code
}

// callDaemon prints one round trip's answer on the caller's streams and
// returns its exit code: what every verb with nothing to do with the answer
// uses.
func callDaemon(opts options, verb string, args []string) int {
	out, errs, code := request(opts, verb, args)
	printLines(out, os.Stdout)
	printLines(errs, os.Stderr)
	return code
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
	fmt.Fprintf(conn, "supd/2 %d\n", len(argv))
	for _, arg := range argv {
		fmt.Fprintf(conn, "%d\n", len(arg))
		io.WriteString(conn, arg)
	}
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case 'O':
			fmt.Fprintln(os.Stdout, line[2:])
		case 'X':
			fmt.Fprintln(os.Stderr, line[2:])
		case 'R':
			if value := line[2:]; isNum(value) {
				return atoi(value)
			}
		}
	}
	if err := scanner.Err(); err != nil {
		return fail(1, "subscribe: "+err.Error())
	}
	// The daemon stopped (or closed the stream): the subscription ended with
	// no error of its own.
	return 0
}

// runTail prints the pane's recent lines. --follow opens one `watch` stream
// and reads the pane only when that stream says the pane changed: an activity
// or silence alert is the wakeup, and the capture after it prints the lines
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
	prev, errs, code := request(opts, "tail", rest)
	if code != 0 {
		printLines(errs, os.Stderr)
		printLines(prev, os.Stdout)
		return code
	}
	printLines(prev, os.Stdout)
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
		return request(opts, "tail", rest)
	}, prev, os.Stdout, os.Stderr)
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
	out, errs, code := request(opts, "attach", args)
	if code != 0 {
		printLines(out, os.Stdout)
		printLines(errs, os.Stderr)
		return code
	}
	tmuxName := ""
	for _, line := range out {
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
	cmd := exec.Command(tmux, "attach", "-t", tmuxName)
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
