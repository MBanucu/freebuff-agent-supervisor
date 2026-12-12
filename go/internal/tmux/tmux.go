// Package tmux is the supervisor's one way to run tmux: every invocation the
// tool makes is a method here, so the argv is written once instead of at each
// call site and a test can prove it against a stub binary (#743).
//
// The binary is resolved by the caller, in the supd command, where lookPath
// keeps exec.LookPath away from Android's seccomp policy (#572). The adapter
// only runs the path it is given; it never looks one up.
//
// It reads tmux's output only where tmux has no other answer: the
// `#{session_name}` lines of `list-sessions` and the
// `#{window_width}x#{window_height}` of a pane's size. Everything else is
// either not read or handed back as it came.
package tmux

import (
	"errors"
	"fmt"
	"os/exec"
	"strconv"
	"strings"
)

// ErrNoBin reports a call with no resolved binary. Running an empty path would
// be a different program, not tmux, so every method refuses it.
var ErrNoBin = errors.New("tmux: no binary resolved")

// ErrFormat reports output the call could not read: tmux answered, but not in
// the one shape this call expects.
var ErrFormat = errors.New("tmux: unexpected output")

// Error is a tmux command that failed. Op is the tmux command that ran, Output
// is what it printed (empty when it printed nothing) and Err is the exit
// status underneath, so a caller can tell a refusal from a missing binary.
type Error struct {
	Op     string
	Output string
	Err    error
}

func (e *Error) Error() string {
	detail := e.Output
	if detail == "" {
		detail = e.Err.Error()
	}
	return "tmux " + e.Op + ": " + detail
}

func (e *Error) Unwrap() error { return e.Err }

// Tmux runs one resolved tmux binary.
type Tmux struct {
	Bin string
}

// Size is the geometry of a pane: the cells a recording is drawn into.
type Size struct {
	Cols int
	Rows int
}

// NewSession starts a detached session named session, running command in dir.
func (t Tmux) NewSession(session, dir, command string) error {
	return t.run("new-session", "-d", "-s", session, "-c", dir, command)
}

// HasSession reports whether a session by that name exists. `has-session` says
// so with its exit status alone, which is why this is the one call whose
// failure is not an error: "no" is an answer.
func (t Tmux) HasSession(session string) bool {
	return t.run("has-session", "-t", session) == nil
}

// ListSessions is every session's name, in tmux's order.
func (t Tmux) ListSessions() ([]string, error) {
	out, err := t.output("list-sessions", "-F", "#{session_name}")
	if err != nil {
		return nil, err
	}
	var names []string
	for _, line := range strings.Split(out, "\n") {
		if name := strings.TrimSpace(line); name != "" {
			names = append(names, name)
		}
	}
	return names, nil
}

// KillSession ends a session. The pane goes with it.
func (t Tmux) KillSession(session string) error {
	return t.run("kill-session", "-t", session)
}

// RenameSession renames a session in place, keeping its pane.
func (t Tmux) RenameSession(from, to string) error {
	return t.run("rename-session", "-t", from, to)
}

// SendKeys presses one key in a session's pane: a name like Enter, C-m or Down.
func (t Tmux) SendKeys(session, key string) error {
	return t.run("send-keys", "-t", session, key)
}

// SendLiteral types text as literal characters, which is what a string that
// happens to name a key needs.
func (t Tmux) SendLiteral(session, text string) error {
	return t.run("send-keys", "-t", session, "-l", text)
}

// CapturePane is the pane's text as it stands, trailing newline included.
func (t Tmux) CapturePane(session string) (string, error) {
	return t.output("capture-pane", "-p", "-t", session)
}

// LoadBuffer puts text in a named tmux buffer, which is how a message with
// newlines, quotes or a leading dash reaches a pane unchanged.
func (t Tmux) LoadBuffer(buffer, text string) error {
	cmd, err := t.command("load-buffer", "-b", buffer, "-")
	if err != nil {
		return err
	}
	cmd.Stdin = strings.NewReader(text)
	return t.combined("load-buffer", cmd)
}

// PasteBuffer pastes a buffer into a session as one bracketed paste and
// deletes the buffer afterwards.
func (t Tmux) PasteBuffer(buffer, session string) error {
	return t.run("paste-buffer", "-d", "-p", "-b", buffer, "-t", session)
}

// PipePane points a session's pane output at command, or, with an empty
// command, closes the pipe that was open.
func (t Tmux) PipePane(session, command string) error {
	args := []string{"-t", session}
	if command != "" {
		args = append(args, command)
	}
	return t.run("pipe-pane", args...)
}

// DisplayMessage asks tmux to expand format for target and answers what it
// printed. The format is the caller's: this returns it unchanged, because the
// caller is the one that knows the shape.
func (t Tmux) DisplayMessage(target, format string) (string, error) {
	return t.output("display-message", "-p", "-t", target, format)
}

// PaneSize is the pane's own content size, the cells `pipe-pane` records. It
// is not the size of an attached client's terminal, which would include the
// status row (#699).
func (t Tmux) PaneSize(session string) (Size, error) {
	out, err := t.DisplayMessage(session, "#{window_width}x#{window_height}")
	if err != nil {
		return Size{}, err
	}
	value := strings.TrimSpace(out)
	parts := strings.Split(value, "x")
	if len(parts) < 2 {
		return Size{}, fmt.Errorf("%w: pane size %q is not WIDTHxHEIGHT", ErrFormat, value)
	}
	cols, errCols := strconv.Atoi(parts[0])
	rows, errRows := strconv.Atoi(parts[1])
	if errCols != nil || errRows != nil || cols <= 0 || rows <= 0 {
		return Size{}, fmt.Errorf("%w: pane size %q is not WIDTHxHEIGHT", ErrFormat, value)
	}
	return Size{Cols: cols, Rows: rows}, nil
}

// Attach is the command that attaches a terminal to a session, for a caller
// that owns the process: the caller wires the terminal up and waits for it.
func (t Tmux) Attach(session string) (*exec.Cmd, error) {
	return t.command("attach", "-t", session)
}

// AttachSession is the command that attaches a session's window to a pty.
func (t Tmux) AttachSession(session string) (*exec.Cmd, error) {
	return t.command("attach-session", "-t", session)
}

// AttachSessionKeepSize is AttachSession with `-f ignore-size`: the client
// takes the window's size instead of re-wrapping the session to its own
// (#636).
func (t Tmux) AttachSessionKeepSize(session string) (*exec.Cmd, error) {
	return t.command("attach-session", "-f", "ignore-size", "-t", session)
}

// command builds one invocation without running it. An empty binary is
// refused here so a caller cannot start some other program by accident.
func (t Tmux) command(op string, args ...string) (*exec.Cmd, error) {
	if t.Bin == "" {
		return nil, ErrNoBin
	}
	return exec.Command(t.Bin, append([]string{op}, args...)...), nil
}

// run runs a command whose output nobody reads.
func (t Tmux) run(op string, args ...string) error {
	cmd, err := t.command(op, args...)
	if err != nil {
		return err
	}
	return t.combined(op, cmd)
}

// output runs a command and answers its stdout.
func (t Tmux) output(op string, args ...string) (string, error) {
	cmd, err := t.command(op, args...)
	if err != nil {
		return "", err
	}
	out, err := cmd.Output()
	if err != nil {
		return "", failure(op, err, out)
	}
	return string(out), nil
}

// combined runs a command and folds what it printed into the error, because a
// tmux refusal explains itself on stderr rather than in the exit status.
func (t Tmux) combined(op string, cmd *exec.Cmd) error {
	out, err := cmd.CombinedOutput()
	if err != nil {
		return failure(op, err, out)
	}
	return nil
}

func failure(op string, err error, out []byte) error {
	return &Error{Op: op, Output: strings.TrimSpace(string(out)), Err: err}
}
