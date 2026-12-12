package main

import (
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

// Waiting for a session to go idle (#614), woken by tmux instead of a timer
// (#622). The daemon watches the pane through tmux's pipe and a FIFO (#629)
// and this client waits on `watch --session`: an `activity` event arms the
// wait, the first `silence` after it is the wakeup, and that one capture is
// where the at-rest composer is read. Silence is the quiet interval the
// watcher's debounce measured, and it means the pane's text stopped
// changing (#633): after output the watcher captures the pane and compares
// that text with the capture before, with the block cursor's blink
// normalised, so a redraw the client makes while it sits at rest (its block
// cursor blinks about once a second) is not a change and does not hold the
// debounce. Nothing here decides that a pane is
// idle by looking at it again and again.
//
// The stream is opened before the pane is read (#626): `send` can produce
// output while it types, before `wait` has subscribed, and a stream only
// carries what happens after it. So wait takes exactly one capture at start
// and arms when that screen is busy; the event is a bonus, not the only way
// to know a turn is in flight. That is a starting read, not the poll #622
// removed: nothing reads the pane again until an event asks for it.
//
// A session that was already idle when `wait` started never arms, so it times
// out: idle is a screen, not an event, and a caller that arrives after a turn
// was already over is not told that its turn finished. The wake still reads
// the pane once, because tmux can say the pane is quiet but not that its
// composer is at rest.

// paneTail is how many of the pane's last lines describe its input state: the
// composer and the status line sit at the bottom, while the transcript above
// may contain the same words historically.
const paneTail = 10

func runWait(opts options, args []string) int {
	name := ""
	timeout := 10 * time.Minute
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--timeout":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "wait: --timeout needs a duration")
			}
			value, err := time.ParseDuration(args[i+1])
			if err != nil || value <= 0 {
				return fail(2, "wait: --timeout must be a positive duration (e.g. 10m, 2s)")
			}
			timeout = value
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

	stream, err := openWatchStream(opts, name)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer stream.Close()
	return waitPane(name, timeout, stream, func() ([]string, []string, int) {
		return waitCapture(opts, name)
	}, os.Stdout, os.Stderr)
}

// waitPane is the whole rule: the one capture at start arms the wait when it
// shows a turn in flight (#626), a busy event also arms it, and the first
// silence after that buys one capture, which is the answer only if it shows
// the at-rest composer. A silence with nothing before it answers nothing; a
// screen that is still a dialog or a redraw asks for the next one.
func waitPane(name string, timeout time.Duration, stream paneEvents,
	capture paneCapture, out, errOut io.Writer) int {
	start := time.Now()
	deadline := time.NewTimer(timeout)
	defer deadline.Stop()
	// The stream is already open here, so an event it carries is still ahead;
	// the event that armed the caller may be behind it. The pane is the only
	// place that turn is still visible, and it is read exactly once. A screen
	// that cannot be read leaves the wait unarmed: the stream or the deadline
	// answers, as before.
	armed := false
	if lines, _, code := capture(); code == 0 && paneBusy(lines) {
		armed = true
	}
	for {
		select {
		case ev := <-stream.Panes():
			switch ev.Kind {
			case paneKindActivity:
				armed = true
			case paneKindSilence:
				if !armed {
					continue
				}
				lines, errs, code := capture()
				if code != 0 {
					printLines(errs, errOut)
					return code
				}
				if !paneIdle(lines) {
					// Quiet is not the same as at rest: the pane may be
					// showing a prompt. Stay armed and read again on the
					// next silence.
					continue
				}
				fmt.Fprintf(out, "idle=yes session=%s waited=%s\n",
					name, time.Since(start).Round(time.Millisecond))
				return 0
			}
		case <-stream.Done():
			sentence, code := stream.End()
			if line := verbSentence(sentence, "wait"); line != "" {
				fmt.Fprintln(errOut, line)
			}
			return code
		case <-deadline.C:
			fmt.Fprintf(errOut, "%s: wait: timeout after %s: session %s did not go idle\n",
				prog, timeout, name)
			fmt.Fprintf(out, "timeout=yes session=%s waited=%s\n",
				name, time.Since(start).Round(time.Millisecond))
			return 1
		}
	}
}

func waitCapture(opts options, name string) ([]string, []string, int) {
	result := request(opts, "tail", []string{name})
	return result.Out, result.Err, result.Code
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
