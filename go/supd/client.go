package main

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"os"
	"time"
)

// The protocol is one request per connection:
//
//	supd/2 N        N length-prefixed arguments follow
//	<length>        the argument's byte count, then exactly that many bytes
//	O <line>        a line for the caller's stdout
//	X <line>        a line for the caller's stderr
//	R <exit code>   the verb's answer; the connection ends after it
//
// Arguments are length-prefixed so text reaches the daemon byte for byte:
// newlines, tabs and quotes are data, not framing. supd/1 (one line per
// argument) is still read by the daemon.
func callDaemon(opts options, verb string, args []string) int {
	conn, err := net.DialTimeout("unix", opts.socket, 2*time.Second)
	if err != nil {
		return fail(1, fmt.Sprintf("%s is not running (no socket at %s); start it with `supd`",
			prog, opts.socket))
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
