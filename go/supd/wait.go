package main

import (
	"fmt"
	"os"
	"strings"
	"time"
)

// Waiting for a session to go idle. The daemon holds no wait state: the client
// polls the same one-capture `tail` read it already has, and decides from the
// pane's last lines. Idle is "awaiting input", not "finished" (#614).

const waitPoll = 250 * time.Millisecond

// paneTail is how many of the pane's last lines describe its input state: the
// composer and the status line sit at the bottom, while the transcript above
// may contain the same words historically.
const paneTail = 10

func runWait(opts options, args []string) int {
	name := ""
	timeout, idle := 10*time.Minute, 2*time.Second
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--timeout", "--idle":
			flag := args[i]
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "wait: "+flag+" needs a duration")
			}
			value, err := time.ParseDuration(args[i+1])
			if err != nil || value <= 0 {
				return fail(2, "wait: "+flag+" must be a positive duration (e.g. 10m, 2s)")
			}
			if flag == "--timeout" {
				timeout = value
			} else {
				idle = value
			}
			i++
		default:
			if strings.HasPrefix(args[i], "-") {
				return fail(2, "wait: unknown option: "+args[i])
			}
			if name != "" {
				return fail(2, "wait: one NAME")
			}
			name = args[i]
		}
	}
	if name == "" {
		return fail(2, "wait: NAME is required")
	}
	if !validName(name) {
		return fail(2, "wait: invalid name")
	}

	start := time.Now()
	deadline := start.Add(timeout)
	busySeen := false
	var idleSince time.Time
	for {
		lines, code := waitCapture(opts, name)
		if code != 0 {
			return code
		}
		switch {
		case paneBusy(lines):
			busySeen = true
			idleSince = time.Time{}
		case paneIdle(lines) && busySeen:
			// The composer is back; count only after it has held for --idle.
			if idleSince.IsZero() {
				idleSince = time.Now()
			}
			if time.Since(idleSince) >= idle {
				fmt.Printf("idle=yes session=%s waited=%s\n",
					name, time.Since(start).Round(time.Millisecond))
				return 0
			}
		default:
			// Transitional screen (a prompt, a modal, a redraw): not idle yet.
			idleSince = time.Time{}
		}
		if !time.Now().Before(deadline) {
			fmt.Fprintf(os.Stderr, "%s: wait: timeout after %s: session %s did not go idle\n",
				prog, timeout, name)
			fmt.Printf("timeout=yes session=%s waited=%s\n",
				name, time.Since(start).Round(time.Millisecond))
			return 1
		}
		time.Sleep(waitPoll)
	}
}

func waitCapture(opts options, name string) ([]string, int) {
	out, errs, code := request(opts, "tail", []string{name})
	for _, line := range errs {
		fmt.Fprintln(os.Stderr, line)
	}
	return out, code
}

// paneIdle recognizes the client's at-rest composer. The same markers #602
// waits for before typing.
func paneIdle(lines []string) bool {
	tail := lastLines(lines, paneTail)
	for _, line := range tail {
		if strings.Contains(line, "Enter a coding task") ||
			strings.Contains(line, "Type your message") {
			return true
		}
	}
	return false
}

// paneBusy recognizes a turn in progress. The composer changes to "Add to the
// current task" and the status line shows `working...`; either is enough.
func paneBusy(lines []string) bool {
	tail := lastLines(lines, paneTail)
	for _, line := range tail {
		if strings.Contains(line, "Add to the current task") ||
			strings.Contains(line, "working...") {
			return true
		}
	}
	return false
}

func lastLines(lines []string, n int) []string {
	if len(lines) <= n {
		return lines
	}
	return lines[len(lines)-n:]
}
