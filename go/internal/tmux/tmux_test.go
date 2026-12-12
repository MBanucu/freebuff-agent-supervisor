package tmux

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// stubScript is the tmux these tests run: it records the argv it was given,
// one argument per \x1e so an argument with spaces stays one argument, and
// answers the two formats the adapter reads.
const stubScript = `#!/bin/sh
for arg in "$@"; do printf '%s\036' "$arg"; done >> "$STUB_LOG"
printf '\n' >> "$STUB_LOG"
case "$1" in
list-sessions)
	printf 'fb-one\nfb-two\n\n'
	;;
display-message)
	case "$*" in
	*'#{window_width}x#{window_height}'*) printf '120x40\n' ;;
	*) printf '/tmp/pane-cwd\n' ;;
	esac
	;;
capture-pane)
	printf 'Enter a coding task\n'
	;;
esac
if [ "$STUB_FAIL" = "1" ]; then
	printf 'no server running\n' >&2
	exit 3
fi
exit 0
`

// newStub returns an adapter pointed at a stub tmux that logs to a fresh file.
func newStub(t *testing.T) (Tmux, string) {
	t.Helper()
	dir := t.TempDir()
	log := filepath.Join(dir, "argv")
	bin := filepath.Join(dir, "tmux")
	if err := os.WriteFile(bin, []byte(stubScript), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STUB_LOG", log)
	return Tmux{Bin: bin}, log
}

// lastCall is the argv of the most recent invocation, or nil when the stub was
// never run.
func lastCall(t *testing.T, log string) []string {
	t.Helper()
	raw, err := os.ReadFile(log)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		t.Fatal(err)
	}
	calls := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	fields := strings.Split(calls[len(calls)-1], "\x1e")
	return fields[:len(fields)-1]
}

func equalArgv(t *testing.T, got, want []string) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("argv = %q, want %q", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("argv = %q, want %q", got, want)
		}
	}
}

// TestAdapterArgv is the adapter's one promise: each method runs the argv the
// call sites used to spell out by hand (#743). A stub binary answers, so the
// test proves the spelling without a tmux on the machine.
func TestAdapterArgv(t *testing.T) {
	tm, log := newStub(t)
	command := "TERM=xterm-256color /usr/bin/freebuff --cwd /tmp/dir"
	cases := []struct {
		name string
		call func() error
		want []string
	}{
		{
			name: "NewSession",
			call: func() error { return tm.NewSession("fb-one", "/tmp/dir", command) },
			want: []string{"new-session", "-d", "-s", "fb-one", "-c", "/tmp/dir", command},
		},
		{
			name: "HasSession",
			call: func() error { tm.HasSession("fb-one"); return nil },
			want: []string{"has-session", "-t", "fb-one"},
		},
		{
			name: "ListSessions",
			call: func() error { _, err := tm.ListSessions(); return err },
			want: []string{"list-sessions", "-F", "#{session_name}"},
		},
		{
			name: "KillSession",
			call: func() error { return tm.KillSession("fb-one") },
			want: []string{"kill-session", "-t", "fb-one"},
		},
		{
			name: "RenameSession",
			call: func() error { return tm.RenameSession("phone", "fb-phone") },
			want: []string{"rename-session", "-t", "phone", "fb-phone"},
		},
		{
			name: "SendKeys",
			call: func() error { return tm.SendKeys("fb-one", "C-m") },
			want: []string{"send-keys", "-t", "fb-one", "C-m"},
		},
		{
			name: "SendLiteral",
			call: func() error { return tm.SendLiteral("fb-one", "/model") },
			want: []string{"send-keys", "-t", "fb-one", "-l", "/model"},
		},
		{
			name: "CapturePane",
			call: func() error { _, err := tm.CapturePane("fb-one"); return err },
			want: []string{"capture-pane", "-p", "-t", "fb-one"},
		},
		{
			name: "LoadBuffer",
			call: func() error { return tm.LoadBuffer("supd-fb-one", "two\nlines") },
			want: []string{"load-buffer", "-b", "supd-fb-one", "-"},
		},
		{
			name: "PasteBuffer",
			call: func() error { return tm.PasteBuffer("supd-fb-one", "fb-one") },
			want: []string{"paste-buffer", "-d", "-p", "-b", "supd-fb-one", "-t", "fb-one"},
		},
		{
			name: "PipePane",
			call: func() error { return tm.PipePane("fb-one", "cat > /tmp/pane") },
			want: []string{"pipe-pane", "-t", "fb-one", "cat > /tmp/pane"},
		},
		{
			name: "PipePane closes the pipe",
			call: func() error { return tm.PipePane("fb-one", "") },
			want: []string{"pipe-pane", "-t", "fb-one"},
		},
		{
			name: "DisplayMessage",
			call: func() error { _, err := tm.DisplayMessage("fb-one", "#{pane_current_path}"); return err },
			want: []string{"display-message", "-p", "-t", "fb-one", "#{pane_current_path}"},
		},
		{
			name: "PaneSize",
			call: func() error { _, err := tm.PaneSize("fb-one"); return err },
			want: []string{"display-message", "-p", "-t", "fb-one", "#{window_width}x#{window_height}"},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if err := tc.call(); err != nil {
				t.Fatalf("%s: %v", tc.name, err)
			}
			equalArgv(t, lastCall(t, log), tc.want)
		})
	}
}

// TestAdapterAttachArgv: an attach is not run by the adapter, so the argv it
// hands back is the one the caller's process would start.
func TestAdapterAttachArgv(t *testing.T) {
	tm, _ := newStub(t)
	cases := []struct {
		name string
		call func() (*exec.Cmd, error)
		want []string
	}{
		{
			name: "Attach",
			call: func() (*exec.Cmd, error) { return tm.Attach("fb-one") },
			want: []string{"attach", "-t", "fb-one"},
		},
		{
			name: "AttachSession",
			call: func() (*exec.Cmd, error) { return tm.AttachSession("fb-one") },
			want: []string{"attach-session", "-t", "fb-one"},
		},
		{
			name: "AttachSessionKeepSize",
			call: func() (*exec.Cmd, error) { return tm.AttachSessionKeepSize("fb-one") },
			want: []string{"attach-session", "-f", "ignore-size", "-t", "fb-one"},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cmd, err := tc.call()
			if err != nil {
				t.Fatalf("%s: %v", tc.name, err)
			}
			// cmd.Args[0] is the resolved binary; the arguments follow.
			equalArgv(t, cmd.Args[1:], tc.want)
		})
	}
	if _, err := (Tmux{}).Attach("fb-one"); !errors.Is(err, ErrNoBin) {
		t.Fatalf("Attach with no binary = %v, want ErrNoBin", err)
	}
}

// TestAdapterReadsTheTwoFormats: the two answers the adapter parses are the
// session names and a pane's width by height, and nothing else in its output
// is interpreted.
func TestAdapterReadsTheTwoFormats(t *testing.T) {
	tm, _ := newStub(t)

	names, err := tm.ListSessions()
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != 2 || names[0] != "fb-one" || names[1] != "fb-two" {
		t.Fatalf("ListSessions = %q, want the two names", names)
	}

	size, err := tm.PaneSize("fb-one")
	if err != nil {
		t.Fatal(err)
	}
	if size.Cols != 120 || size.Rows != 40 {
		t.Fatalf("PaneSize = %+v, want 120x40", size)
	}

	text, err := tm.CapturePane("fb-one")
	if err != nil {
		t.Fatal(err)
	}
	if text != "Enter a coding task\n" {
		t.Fatalf("CapturePane = %q, want the pane's own bytes", text)
	}
}

// TestAdapterTypedErrors: a failed invocation and a shape it cannot read are
// different answers, and a call with no binary runs nothing at all.
func TestAdapterTypedErrors(t *testing.T) {
	tm, _ := newStub(t)
	t.Setenv("STUB_FAIL", "1")

	err := tm.KillSession("fb-one")
	var failure *Error
	if !errors.As(err, &failure) {
		t.Fatalf("KillSession error = %v, want *tmux.Error", err)
	}
	if failure.Op != "kill-session" || failure.Output != "no server running" {
		t.Fatalf("Error = %+v, want the op and tmux's own line", failure)
	}
	if !strings.Contains(err.Error(), "tmux kill-session: no server running") {
		t.Fatalf("Error() = %q, want the op and the sentence", err.Error())
	}
	if tm.HasSession("fb-one") {
		t.Fatal("HasSession = true for a tmux that failed")
	}

	if _, err := (Tmux{}).CapturePane("fb-one"); !errors.Is(err, ErrNoBin) {
		t.Fatalf("CapturePane with no binary = %v, want ErrNoBin", err)
	}
}

// TestAdapterRefusesAnotherSize: `#{window_width}x#{window_height}` is the one
// size format the adapter parses, and anything else is a format error rather
// than a size of zero.
func TestAdapterRefusesAnotherSize(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "tmux")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nprintf '94\\n'\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	size, err := (Tmux{Bin: bin}).PaneSize("fb-one")
	if !errors.Is(err, ErrFormat) {
		t.Fatalf("PaneSize = %+v, %v, want ErrFormat", size, err)
	}
}
