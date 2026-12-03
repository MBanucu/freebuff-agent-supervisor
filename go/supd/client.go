package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

// The protocol is one request per connection, one line per frame:
//
//	supd/1 N        N arguments follow, one line each
//	O <line>        a line for the caller's stdout
//	X <line>        a line for the caller's stderr
//	R <exit code>   the verb's answer; the connection ends after it
//
// A line is the frame, so an argument carrying a newline is refused at the
// client rather than read as two arguments by the daemon.
func callDaemon(opts options, verb string, args []string) int {
	for _, arg := range append([]string{verb}, args...) {
		if strings.ContainsAny(arg, "\n\r") {
			return fail(2, "argument contains a newline")
		}
	}
	conn, err := net.DialTimeout("unix", opts.socket, 2*time.Second)
	if err != nil {
		return fail(1, fmt.Sprintf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket))
	}
	defer conn.Close()
	fmt.Fprintf(conn, "supd/1 %d\n", len(args)+1)
	fmt.Fprintf(conn, "%s\n", verb)
	for _, arg := range args {
		fmt.Fprintf(conn, "%s\n", arg)
	}
	code := -1
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case 'O':
			fmt.Fprintf(os.Stdout, "%s\n", line[2:])
		case 'X':
			fmt.Fprintf(os.Stderr, "%s\n", line[2:])
		case 'R':
			if value := line[2:]; isNum(value) {
				code = atoi(value)
			}
		}
	}
	if code < 0 {
		return fail(1, "the daemon closed the connection without an answer")
	}
	return code
}
