package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// TestMain is both the test runner and the binary the round trip starts. The
// test binary is re-executed with SUPD_EXEC=1 and the argv after `--`, so the
// CLI, the daemon and the socket between them are exercised without a `go
// build`; with SUPD_FAKE_TMUX=1 it answers as the fake tmux, so the daemon
// reads a recorder instead of a server. Nothing here needs Freebuff, tmux or
// the network: the vendor is never reachable from a test.
func TestMain(m *testing.M) {
	if args, ok := helperArgs(os.Args); ok {
		os.Exit(runCLI(args))
	}
	if os.Getenv("SUPD_FAKE_TMUX") == "1" {
		os.Exit(fakeTmux(os.Args[1:]))
	}
	os.Exit(m.Run())
}

func helperArgs(argv []string) ([]string, bool) {
	if os.Getenv("SUPD_EXEC") != "1" {
		return nil, false
	}
	for i, arg := range argv {
		if arg == "--" {
			return argv[i+1:], true
		}
	}
	return nil, false
}

// fakeTmux is the tmux the daemon finds: `new-session` records a name,
// `has-session` and `list-sessions` read the record back and `kill-session`
// drops one, so a test can tell a pane that was left behind from one that
// was not.
func fakeTmux(args []string) int {
	dir := os.Getenv("FAKE_TMUX_DIR")
	if dir == "" || len(args) == 0 {
		return 1
	}
	fakeTmuxBlock(args[0])
	sessions := filepath.Join(dir, "sessions")
	flagValue := func(name string) string {
		for i := 1; i < len(args); i++ {
			if args[i] == name && i+1 < len(args) {
				return args[i+1]
			}
		}
		return ""
	}
	switch args[0] {
	case "new-session":
		if os.Getenv("FAKE_TMUX_FAIL_NEW") == "1" {
			return 1
		}
		name := flagValue("-s")
		if name == "" {
			return 1
		}
		file, err := os.OpenFile(sessions, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			return 1
		}
		fmt.Fprintf(file, "%s\n", name)
		file.Close()
		// The cwd and the command are recorded beside the name, so a test can
		// tell a plain launch that ran in the caller's directory from one that
		// ran in a worktree.
		launches, err := os.OpenFile(filepath.Join(dir, "launches"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err == nil {
			fmt.Fprintf(launches, "%s\t%s\t%s\n", name, flagValue("-c"), args[len(args)-1])
			launches.Close()
		}
		return 0
	case "has-session":
		name := flagValue("-t")
		for _, have := range tmuxSessions(sessions) {
			if name != "" && have == name {
				return 0
			}
		}
		return 1
	case "rename-session":
		// Adoption renames a session this daemon did not start (#643).
		from := flagValue("-t")
		to := args[len(args)-1]
		var kept []string
		for _, have := range tmuxSessions(sessions) {
			if have == from {
				kept = append(kept, to)
				continue
			}
			kept = append(kept, have)
		}
		body := ""
		if len(kept) > 0 {
			body = strings.Join(kept, "\n") + "\n"
		}
		os.WriteFile(sessions, []byte(body), 0o600)
		return 0
	case "list-sessions":
		// A reader's one liveness read is recorded, so a test can prove a
		// status read runs it once and not once per row (#670).
		if record, err := os.OpenFile(filepath.Join(dir, "listsessions"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
			fmt.Fprintln(record, "list-sessions")
			record.Close()
		}
		for _, name := range tmuxSessions(sessions) {
			fmt.Println(name)
		}
		return 0
	case "kill-session":
		name := flagValue("-t")
		var kept []string
		for _, have := range tmuxSessions(sessions) {
			if have != name {
				kept = append(kept, have)
			}
		}
		body := ""
		if len(kept) > 0 {
			body = strings.Join(kept, "\n") + "\n"
		}
		os.WriteFile(sessions, []byte(body), 0o600)
		return 0
	case "set-option", "set", "set-window-option", "setw", "set-hook":
		// The pane watcher arms options and hooks; both are recorded with their
		// target, name and value so a test can prove the scope and the removal.
		file := "options"
		if args[0] == "set-hook" {
			file = "hooks"
		}
		return fakeSetting(dir, file, args)
	case "pipe-pane":
		// The pane watcher pipes the pane into a FIFO. The command is
		// recorded so a test can open the write end and post a chunk; no
		// command at all is the watcher closing the pipe.
		return fakePipes(dir, args)
	case "attach-session":
		// The dashboard's terminal attaches a session to a pty (#593). A test
		// needs a child that reads and writes like one, so the fake says it
		// attached and then echoes what it is given. The argv is recorded so a
		// test can prove `-f ignore-size` was asked for (#636).
		if record, err := os.OpenFile(filepath.Join(dir, "attaches"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
			fmt.Fprintf(record, "%s\n", strings.Join(args, " "))
			record.Close()
		}
		fmt.Println("attached")
		buf := make([]byte, 1024)
		for {
			n, err := os.Stdin.Read(buf)
			if n > 0 {
				os.Stdout.WriteString("echo:" + string(buf[:n]) + "\r\n")
			}
			if err != nil {
				return 0
			}
		}
	case "display-message":
		// Two readers ask: the terminal asks for the size the window already
		// has (#636) — width, content height, whether a status line is drawn —
		// and adoption asks for the pane's directory (#643).
		if format := args[len(args)-1]; strings.Contains(format, "pane_current_path") {
			fmt.Println("/tmp/adopted-dir")
			return 0
		}
		// A test that resizes a pane writes the new geometry here (#699);
		// without it the fake keeps one size for every reader.
		if raw, err := os.ReadFile(filepath.Join(dir, "windowsize")); err == nil {
			fmt.Print(string(raw))
			return 0
		}
		fmt.Println("94x28xoff")
		return 0
	case "capture-pane":
		// The pane watcher compares captures (#633). The read is recorded
		// so a test can prove a redraw was captured and compared, and that
		// a quiet pane was not read at all.
		if record, err := os.OpenFile(filepath.Join(dir, "captures"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
			fmt.Fprintf(record, "%s\n", flagValue("-t"))
			record.Close()
		}
		// A pane at rest shows the composer; a test can make it stay busy or
		// answer with a vendor refusal once something has been typed.
		if typed, err := os.ReadFile(filepath.Join(dir, "typed")); err == nil && len(typed) > 0 {
			if refuse := os.Getenv("FAKE_TMUX_REFUSE"); refuse != "" {
				fmt.Println(refuse)
				return 0
			}
		}
		if _, err := os.Stat(filepath.Join(dir, "busy")); err == nil {
			fmt.Println("  • Thinking")
			fmt.Println(" working...                                                      22s  • Esc")
			fmt.Println("▍Add to the current task (/ for commands)")
			return 0
		}
		// FAKE_TMUX_PANE_DIR holds one pane per session, for a test that needs
		// two sessions on different screens at once: a busy subscriber and an
		// idle target (#679).
		if panes := os.Getenv("FAKE_TMUX_PANE_DIR"); panes != "" {
			if raw, err := os.ReadFile(filepath.Join(panes, flagValue("-t"))); err == nil {
				fmt.Print(string(raw))
				return 0
			}
		}
		// FAKE_TMUX_PANE_FILE is a pane a test rewrites between captures, so
		// a reader woken by an alert can be shown new lines.
		if file := os.Getenv("FAKE_TMUX_PANE_FILE"); file != "" {
			if raw, err := os.ReadFile(file); err == nil {
				fmt.Print(string(raw))
				return 0
			}
		}
		// FAKE_TMUX_PANE is a pane a test wrote, so a reader that escapes
		// the client's own text can be read back from the page.
		if pane, ok := os.LookupEnv("FAKE_TMUX_PANE"); ok && pane != "" {
			fmt.Println(pane)
			return 0
		}
		// A blank-pane file draws nothing at all, which is a client that has
		// not painted yet: a launch gives it the composer wait, and removing
		// the file lets the same pane draw (#670).
		if _, err := os.Stat(filepath.Join(dir, "blank-pane")); err == nil {
			return 0
		}
		// A never-ready file holds the client on a screen that is not the
		// composer, and removing it lets the same pane draw (#670).
		if _, err := os.Stat(filepath.Join(dir, "never-ready")); err == nil {
			fmt.Println("starting the client")
			return 0
		}
		if os.Getenv("FAKE_TMUX_NEVER_READY") == "1" {
			fmt.Println("starting the client")
			return 0
		}
		fmt.Println("Enter a coding task or / for commands")
		return 0
	case "load-buffer":
		buf := flagValue("-b")
		if buf == "" {
			return 1
		}
		data, err := io.ReadAll(os.Stdin)
		if err != nil {
			return 1
		}
		return writeOrFail(filepath.Join(dir, "buf-"+buf), data)
	case "paste-buffer":
		buf, target := flagValue("-b"), flagValue("-t")
		if buf == "" || target == "" {
			return 1
		}
		path := filepath.Join(dir, "buf-"+buf)
		data, err := os.ReadFile(path)
		if err != nil {
			return 1
		}
		record, _ := json.Marshal(map[string]string{
			"session": target,
			"text":    base64.StdEncoding.EncodeToString(data),
		})
		file, err := os.OpenFile(filepath.Join(dir, "typed"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			return 1
		}
		fmt.Fprintf(file, "%s\n", record)
		file.Close()
		os.Remove(path)
		// A test can make the client refuse the turn only after it received
		// the paste, which is the state that produced issue #677.
		if release := os.Getenv("FAKE_TMUX_RELEASE_AFTER_PASTE"); release != "" {
			if pane := os.Getenv("FAKE_TMUX_PANE_FILE"); pane != "" {
				os.WriteFile(pane, []byte(release), 0o600)
			}
		}
		return 0
	case "send-keys":
		target := flagValue("-t")
		if target == "" || len(args) < 2 {
			return 1
		}
		// When a test gives the fake a model list, `/model` draws a picker,
		// Down/Up move its marker, and Enter writes the composer and the key
		// the client's picker would have written. Other tests record keys
		// exactly as before.
		if os.Getenv("FAKE_TMUX_PICKER_MODELS") != "" {
			fakePickerKey(dir, target, args[len(args)-1])
		}
		file, err := os.OpenFile(filepath.Join(dir, "keys"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			return 1
		}
		fmt.Fprintf(file, "%s\t%s\n", target, args[len(args)-1])
		file.Close()
		return 0
	case "attach":
		target := flagValue("-t")
		if target == "" {
			return 1
		}
		file, err := os.OpenFile(filepath.Join(dir, "attached"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			return 1
		}
		fmt.Fprintf(file, "%s\n", target)
		file.Close()
		return 0
	}
	return 0
}

// fakeTmuxBlock holds one subcommand inside tmux until the test releases it:
// the fake writes the handshake file named by FAKE_TMUX_BLOCK_FILE and waits
// for a matching `.release` file. A test uses it to prove that status answers
// while a verb is waiting on tmux (#747).
func fakeTmuxBlock(op string) {
	if os.Getenv("FAKE_TMUX_BLOCK_ON") != op {
		return
	}
	handshake := os.Getenv("FAKE_TMUX_BLOCK_FILE")
	if handshake == "" {
		return
	}
	os.WriteFile(handshake, nil, 0o600)
	release := handshake + ".release"
	deadline := time.Now().Add(30 * time.Second)
	for {
		if _, err := os.Stat(release); err == nil {
			return
		}
		if time.Now().After(deadline) {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// fakePickerKey is the picker behind FAKE_TMUX_PICKER_MODELS. The selected
// row and the open flag live in files, so the driver's capture between keys
// sees the same state a client would draw. FAKE_TMUX_PANE_DIR gives each
// session its own pane, so two launches can drive two pickers at once (#670).
func fakePickerKey(dir, target, key string) {
	pane := os.Getenv("FAKE_TMUX_PANE_FILE")
	if panes := os.Getenv("FAKE_TMUX_PANE_DIR"); panes != "" {
		pane = filepath.Join(panes, target)
	}
	raw := os.Getenv("FAKE_TMUX_PICKER_MODELS")
	if pane == "" || raw == "" {
		return
	}
	var names []string
	for _, name := range strings.Split(raw, "\n") {
		if name = strings.TrimSpace(name); name != "" {
			names = append(names, name)
		}
	}
	if len(names) == 0 {
		return
	}
	open := filepath.Join(dir, "picker-open")
	armed := filepath.Join(dir, "picker-armed")
	indexFile := filepath.Join(dir, "picker-index")
	if key == "/model" {
		// The command line is submitted with the next C-m; the picker
		// draws after that, not before, so the driver's wait has a frame.
		os.WriteFile(armed, nil, 0o600)
		return
	}
	if _, err := os.Stat(armed); err == nil && (key == "C-m" || key == "Enter") {
		os.Remove(armed)
		os.WriteFile(indexFile, []byte("0"), 0o600)
		os.WriteFile(open, nil, 0o600)
		fakePickerFrame(pane, names, 0)
		return
	}
	if _, err := os.Stat(open); err != nil {
		return
	}
	index := 0
	if raw, err := os.ReadFile(indexFile); err == nil {
		fmt.Sscanf(string(raw), "%d", &index)
	}
	switch key {
	case "Down":
		if index < len(names)-1 {
			index++
		}
	case "Up":
		if index > 0 {
			index--
		}
	case "Enter", "C-m":
		os.Remove(open)
		fakeModelPane(pane, names[index])
		if picked := os.Getenv("FAKE_TMUX_PICKER_KEY"); picked != "" {
			fakePickerSettings(picked)
		}
		return
	case "Escape":
		os.Remove(open)
		fakeModelPane(pane, names[index])
		return
	}
	os.WriteFile(indexFile, []byte(fmt.Sprintf("%d", index)), 0o600)
	fakePickerFrame(pane, names, index)
}

func fakePickerFrame(pane string, names []string, selected int) {
	var b strings.Builder
	b.WriteString(" ↑↓ choose model · Tab reasoning · Enter select · Esc cancel\n")
	for i, name := range names {
		marker := "  "
		if i == selected {
			marker = "› "
		}
		fmt.Fprintf(&b, " ┌────────────────────────────┐\n")
		fmt.Fprintf(&b, " │ %s%s • high · test          │\n", marker, name)
		fmt.Fprintf(&b, " └────────────────────────────┘\n")
	}
	os.WriteFile(pane, []byte(b.String()), 0o600)
}

func fakeModelPane(pane, model string) {
	body := "Enter a coding task or / for commands\n " + model +
		" • high · /work · /model to change · Chat: test\n"
	os.WriteFile(pane, []byte(body), 0o600)
}

// fakePickerSettings is the one write the picker really makes: the chosen
// row's key in the client's single settings file.
func fakePickerSettings(key string) {
	dir := os.Getenv("FREEBUFF_CONFIG_DIR")
	if dir == "" {
		return
	}
	path := filepath.Join(dir, "settings.json")
	doc := map[string]any{}
	if raw, err := os.ReadFile(path); err == nil {
		json.Unmarshal(raw, &doc)
	}
	doc["freebuffModelKey"] = key
	if body, err := json.MarshalIndent(doc, "", "  "); err == nil {
		os.WriteFile(path, append(body, '\n'), 0o600)
	}
}

// fakeSetting records one tmux option or hook change: the operation, the
// target it was scoped to, the option or hook name and its value (the command
// for a hook). A test reads the file back to assert where the watcher put its
// registration and that stop took it away.
func fakeSetting(dir, file string, args []string) int {
	op, target := "set", ""
	var rest []string
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "-t":
			if i+1 < len(args) {
				target = args[i+1]
				i++
			}
		case "-u", "-U":
			op = "unset"
		default:
			if !strings.HasPrefix(args[i], "-") {
				rest = append(rest, args[i])
			}
		}
	}
	name, value := "", ""
	if len(rest) > 0 {
		name = rest[0]
	}
	if len(rest) > 1 {
		value = strings.Join(rest[1:], " ")
	}
	record, err := os.OpenFile(filepath.Join(dir, file), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return 1
	}
	defer record.Close()
	fmt.Fprintf(record, "%s\t%s\t%s\t%s\n", op, target, name, value)
	return 0
}

// fakePipes records one `tmux pipe-pane`: the target session and the command
// (empty when the watcher closes the pipe). A test reads the record back to
// find the FIFO and to prove stop removed the pipe.
func fakePipes(dir string, args []string) int {
	target, command := "", ""
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "-t":
			if i+1 < len(args) {
				target = args[i+1]
				i++
			}
		default:
			if !strings.HasPrefix(args[i], "-") {
				command = args[i]
			}
		}
	}
	if target == "" {
		return 1
	}
	op := "set"
	if command == "" {
		op = "unset"
	}
	record, err := os.OpenFile(filepath.Join(dir, "pipes"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return 1
	}
	defer record.Close()
	fmt.Fprintf(record, "%s\t%s\t%s\n", op, target, command)
	return 0
}

// recordedPipe is the command the watcher most recently piped a session with,
// or "" when no pipe has been opened for it.
func recordedPipe(dir, session string) string {
	raw, err := os.ReadFile(filepath.Join(dir, "pipes"))
	if err != nil {
		return ""
	}
	command := ""
	for _, line := range strings.Split(strings.TrimRight(string(raw), "\n"), "\n") {
		parts := strings.SplitN(line, "\t", 3)
		if len(parts) == 3 && parts[0] == "set" && parts[1] == session {
			command = parts[2]
		}
	}
	return command
}

// pipeFIFO is the path out of the watcher's `cat > '<path>'` command.
func pipeFIFO(command string) string {
	path := strings.TrimPrefix(command, "cat > ")
	return strings.Trim(path, "'")
}

// openFIFO opens the write end a pane's `cat` would hold. The open blocks
// until the watcher's reader is there, so it runs in a goroutine with a
// deadline the way a real writer waits.
func openFIFO(t *testing.T, path string) *os.File {
	t.Helper()
	type opened struct {
		file *os.File
		err  error
	}
	ch := make(chan opened, 1)
	go func() {
		file, err := os.OpenFile(path, os.O_WRONLY, 0)
		ch <- opened{file: file, err: err}
	}()
	select {
	case o := <-ch:
		if o.err != nil {
			t.Fatalf("open %s: %v", path, o.err)
		}
		t.Cleanup(func() { o.file.Close() })
		return o.file
	case <-time.After(20 * time.Second):
		t.Fatalf("the watcher never read %s", path)
		return nil
	}
}

func writeOrFail(path string, data []byte) int {
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return 1
	}
	return 0
}

// captureCount is how many times the fake tmux has captured a pane.
func captureCount(dir string) int {
	raw, err := os.ReadFile(filepath.Join(dir, "captures"))
	if err != nil {
		return 0
	}
	return strings.Count(string(raw), "\n")
}

// awaitCaptures waits until the fake tmux has captured a pane want times, so a
// test can change the screen after a capture was read without a sleep.
func awaitCaptures(t *testing.T, dir string, want int) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for captureCount(dir) < want {
		if time.Now().After(deadline) {
			t.Fatalf("the fake tmux captured %d time(s), want %d", captureCount(dir), want)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func tmuxSessions(path string) []string {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var names []string
	for _, line := range strings.Split(string(raw), "\n") {
		if line != "" {
			names = append(names, line)
		}
	}
	return names
}

type sandbox struct {
	t       *testing.T
	root    string
	sock    string
	tmux    string
	tmuxDir string
}

func newSandbox(t *testing.T) *sandbox {
	t.Helper()
	root := t.TempDir()
	// A Unix socket path is bounded at about 108 bytes, so the socket lives in
	// a short directory of its own instead of under a long test name.
	sockDir, err := os.MkdirTemp("", "supd")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(sockDir) })
	tmuxDir, err := os.MkdirTemp("", "supd-tmux")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(tmuxDir) })

	if err := os.WriteFile(filepath.Join(root, "README.md"), []byte("hello\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	// A sandbox has no account credentials of its own: a model catalog read
	// fails at once instead of reaching the client config this machine holds.
	if os.Getenv("FREEBUFF_CONFIG_DIR") == "" {
		t.Setenv("FREEBUFF_CONFIG_DIR", t.TempDir())
	}

	// The fake tmux is this test binary: FREEBUFF_TMUX is the same override
	// the artifact honours, so the daemon resolves it without a server.
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("FAKE_TMUX_DIR", tmuxDir)
	t.Setenv("SUPD_FAKE_TMUX", "1")
	return &sandbox{t: t, root: root, sock: filepath.Join(sockDir, "s"),
		tmux: os.Args[0], tmuxDir: tmuxDir}
}

func (sb *sandbox) run(args ...string) (string, string, int) {
	sb.t.Helper()
	return sb.runWithin(30*time.Second, args...)
}

func (sb *sandbox) runWithin(timeout time.Duration, args ...string) (string, string, int) {
	sb.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	argv := append([]string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock}, args...)
	cmd := exec.CommandContext(ctx, os.Args[0], argv...)
	cmd.Dir = sb.root
	cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	code := 0
	if err := cmd.Run(); err != nil {
		var exitErr *exec.ExitError
		if !errors.As(err, &exitErr) {
			sb.t.Fatalf("run %v: %v (stdout=%s stderr=%s)", args, err, out.String(), errOut.String())
		}
		code = exitErr.ExitCode()
	}
	return out.String(), errOut.String(), code
}

// daemonProc is a daemon that was started but not waited for, so two of them
// can race for the lock before either one answers. `done` closes once, so a
// process that was killed and then stopped again is waited for without
// blocking on a second result no one will send.
type daemonProc struct {
	cmd     *exec.Cmd
	out     strings.Builder
	errOut  strings.Builder
	done    chan struct{}
	once    sync.Once
	waitErr error
}

func (p *daemonProc) wait() error {
	p.once.Do(func() {
		p.waitErr = p.cmd.Wait()
		close(p.done)
	})
	return p.waitErr
}

// spawnDaemon starts a daemon and leaves it running: whoever waits on `done`
// learns how it ended. Nothing here waits for the socket, so a caller can have
// two of them started before either has answered.
func (sb *sandbox) spawnDaemon(max int) *daemonProc {
	sb.t.Helper()
	argv := []string{"-test.run=TestNoTestRuns", "--", "--root", sb.root, "--socket", sb.sock}
	if max > 0 {
		argv = append(argv, "--max-sessions", strconv.Itoa(max))
	}
	proc := &daemonProc{cmd: exec.Command(os.Args[0], argv...), done: make(chan struct{})}
	proc.cmd.Dir = sb.root
	proc.cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	proc.cmd.Stdout, proc.cmd.Stderr = &proc.out, &proc.errOut
	if err := proc.cmd.Start(); err != nil {
		sb.t.Fatalf("start the daemon: %v", err)
	}
	go proc.wait()
	return proc
}

// waitServing waits until a daemon answers on the socket: a process that lost
// the lock exits before the winner has finished listening, so the winner's own
// readiness is what a read after the race has to wait for.
func (sb *sandbox) waitServing(proc *daemonProc) {
	sb.t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		if _, _, code := sb.run("status", "--json"); code == 0 {
			return
		}
		if time.Now().After(deadline) {
			sb.killDaemon(proc)
			sb.t.Fatalf("the daemon did not answer: stdout=%s stderr=%s", proc.out.String(), proc.errOut.String())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (sb *sandbox) startDaemon(max int) *daemonProc {
	sb.t.Helper()
	proc := sb.spawnDaemon(max)
	sb.waitServing(proc)
	sb.t.Cleanup(func() { sb.stopDaemon(proc) })
	return proc
}

func (sb *sandbox) stopDaemon(proc *daemonProc) {
	if proc == nil || proc.cmd.Process == nil {
		return
	}
	proc.cmd.Process.Signal(syscall.SIGTERM)
	<-proc.done
}

func (sb *sandbox) killDaemon(proc *daemonProc) {
	if proc == nil || proc.cmd.Process == nil {
		return
	}
	proc.cmd.Process.Kill()
	<-proc.done
}

// launchRecord is one new-session the fake tmux saw: the name, the cwd it was
// given and the command it was asked to run.
type launchRecord struct {
	Name    string
	Cwd     string
	Command string
}

func (sb *sandbox) launches() []launchRecord {
	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, "launches"))
	if err != nil {
		return nil
	}
	var out []launchRecord
	for _, line := range strings.Split(string(raw), "\n") {
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "\t", 3)
		if len(parts) != 3 {
			continue
		}
		out = append(out, launchRecord{Name: parts[0], Cwd: parts[1], Command: parts[2]})
	}
	return out
}

func (sb *sandbox) haveSession(name string) bool {
	for _, have := range tmuxSessions(filepath.Join(sb.tmuxDir, "sessions")) {
		if have == name {
			return true
		}
	}
	return false
}

func (sb *sandbox) status() wire.Status {
	sb.t.Helper()
	out, errOut, code := sb.run("status", "--json")
	if code != 0 {
		sb.t.Fatalf("status --json: code=%d stderr=%s", code, errOut)
	}
	var doc wire.Status
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		sb.t.Fatalf("status --json: %v\n%s", err, out)
	}
	return doc
}

func (sb *sandbox) logText() string {
	raw, err := os.ReadFile(filepath.Join(sb.root, logName))
	if err != nil {
		return ""
	}
	return string(raw)
}

func TestTwoDaemonsGiveOneDaemon(t *testing.T) {
	sb := newSandbox(t)
	first := sb.startDaemon(0)
	out, errOut, code := sb.runWithin(10 * time.Second)
	if code != 0 {
		t.Fatalf("the second daemon: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "already running") {
		t.Fatalf("the second daemon did not name the first: %q", out)
	}
	if !strings.Contains(out, fmt.Sprintf("pid=%d", first.cmd.Process.Pid)) {
		t.Fatalf("the second daemon did not name pid %d: %q", first.cmd.Process.Pid, out)
	}
	if !strings.Contains(out, sb.sock) {
		t.Fatalf("the second daemon did not name the socket %s: %q", sb.sock, out)
	}
	if doc := sb.status(); doc.PID != first.cmd.Process.Pid {
		t.Fatalf("status answered pid=%d, want %d", doc.PID, first.cmd.Process.Pid)
	}
}

// TestSimultaneousDaemonsGiveOneDaemon is the acceptance's "started at once",
// the case the sequential test cannot reach: both daemons are started before
// either has answered, so the loser may read the lock before the winner has
// written its pid file. It still has to exit 0 naming the daemon that serves.
func TestSimultaneousDaemonsGiveOneDaemon(t *testing.T) {
	sb := newSandbox(t)
	one := sb.spawnDaemon(0)
	two := sb.spawnDaemon(0)

	// The loser is the one that exits; the winner is the one still serving.
	var loser, winner *daemonProc
	select {
	case <-one.done:
		loser, winner = one, two
	case <-two.done:
		loser, winner = two, one
	case <-time.After(20 * time.Second):
		sb.killDaemon(one)
		sb.killDaemon(two)
		t.Fatal("neither daemon exited: two daemons hold the lock")
	}
	t.Cleanup(func() { sb.stopDaemon(winner) })
	if err := loser.wait(); err != nil {
		t.Fatalf("the loser exited non-zero: %v (stderr=%s)", err, loser.errOut.String())
	}
	// The winner may still be finishing its startup while the loser exits.
	sb.waitServing(winner)

	out := loser.out.String()
	if !strings.Contains(out, "already running") {
		t.Fatalf("the loser did not name the winner: %q", out)
	}
	if !strings.Contains(out, fmt.Sprintf("pid=%d", winner.cmd.Process.Pid)) {
		t.Fatalf("the loser did not name pid %d: %q", winner.cmd.Process.Pid, out)
	}
	if !strings.Contains(out, sb.sock) {
		t.Fatalf("the loser did not name the socket %s: %q", sb.sock, out)
	}
	if doc := sb.status(); doc.PID != winner.cmd.Process.Pid {
		t.Fatalf("status answered pid=%d, want %d", doc.PID, winner.cmd.Process.Pid)
	}
}

func TestStartRefuseStopRoundTrip(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)

	dir := newPlainDir(t)
	out, errOut, code := sb.run("start", "exp-1", "--dir", dir, "--model", "m-1")
	if code != 0 {
		t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "session=exp-1") || !strings.Contains(out, "tmux=fb-exp-1") {
		t.Fatalf("start exp-1 answered %q", out)
	}
	if got := fieldValue(t, out, "dir"); got != dir {
		t.Fatalf("start exp-1 answered dir=%s, want %s", got, dir)
	}
	if !sb.haveSession("fb-exp-1") {
		t.Fatal("start exp-1 left no tmux session")
	}

	// The account is at its limit: the refusal is recorded against the session
	// that hit it, it appears in status --json, and nothing was created.
	dir2 := newPlainDir(t)
	_, errOut, code = sb.run("start", "exp-2", "--dir", dir2, "--model", "m-1")
	if code != 1 {
		t.Fatalf("start exp-2: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "concurrent-session limit") {
		t.Fatalf("the refusal did not carry the limit's sentence: %s", errOut)
	}
	if sb.haveSession("fb-exp-2") {
		t.Fatal("a refused start left a tmux pane behind")
	}
	doc := sb.status()
	if doc.Refusal == nil {
		t.Fatal("status --json names no refusal")
	}
	if doc.Refusal.Session != "exp-2" || !strings.Contains(doc.Refusal.Sentence, "concurrent-session limit") {
		t.Fatalf("the refusal reads %+v", *doc.Refusal)
	}
	if doc.Slots.Used != 1 || doc.Slots.Max != 1 || doc.Slots.Free == nil || *doc.Slots.Free != 0 {
		t.Fatalf("slots read %+v", doc.Slots)
	}
	if doc.Count != 1 || len(doc.Sessions) != 1 ||
		doc.Sessions[0].Name != "exp-1" || !doc.Sessions[0].Live {
		t.Fatalf("sessions read %+v", doc.Sessions)
	}
	// The directory the start was given is in the store and readable, not a
	// field the store claims and nothing writes.
	if doc.Sessions[0].Dir != dir {
		t.Fatalf("the session's dir reads %q, want %s", doc.Sessions[0].Dir, dir)
	}

	// stop frees the slot and takes the derived refusal back; the next start
	// passes and the session it was refused for is created.
	out, errOut, code = sb.run("stop", "exp-1")
	if code != 0 {
		t.Fatalf("stop exp-1: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "stop=exp-1 live=yes") {
		t.Fatalf("stop exp-1 answered %q", out)
	}
	if sb.haveSession("fb-exp-1") {
		t.Fatal("stop exp-1 left the tmux session live")
	}
	if doc := sb.status(); doc.Refusal != nil || doc.Slots.Used != 0 {
		t.Fatalf("after the stop: refusal=%v slots=%+v", doc.Refusal, doc.Slots)
	}
	if _, errOut, code := sb.run("start", "exp-2", "--dir", dir2, "--model", "m-1"); code != 0 {
		t.Fatalf("start exp-2 after the stop: code=%d stderr=%s", code, errOut)
	}
	if !sb.haveSession("fb-exp-2") {
		t.Fatal("start exp-2 after the stop left no tmux session")
	}
}

// TestHTTPStatusReadOnly is #580: the loopback listener serves the same status
// document the socket answers, and nothing else.
func TestHTTPStatusReadOnly(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	doc := sb.status()
	if doc.HTTP == "" {
		t.Fatal("status --json names no http address")
	}
	base := "http://" + doc.HTTP

	resp, err := http.Get(base + "/status")
	if err != nil {
		t.Fatalf("GET /status: %v", err)
	}
	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil {
		t.Fatalf("read /status: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /status answered %d: %s", resp.StatusCode, body)
	}
	var viaHTTP wire.Status
	if err := json.Unmarshal(body, &viaHTTP); err != nil {
		t.Fatalf("the listener's body is not status JSON: %v\n%s", err, body)
	}
	if viaHTTP.PID != doc.PID || viaHTTP.Socket != doc.Socket ||
		viaHTTP.Count != doc.Count || viaHTTP.Slots != doc.Slots {
		t.Fatalf("http=%+v socket=%+v", viaHTTP, doc)
	}
	if viaHTTP.HTTP != doc.HTTP {
		t.Fatalf("the listener reports %q, status reports %q", viaHTTP.HTTP, doc.HTTP)
	}

	// The read is read-only: a POST is refused, and an unknown path is 404.
	post, err := http.Post(base+"/status", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatalf("POST /status: %v", err)
	}
	post.Body.Close()
	if post.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /status answered %d, want 405", post.StatusCode)
	}
	missing, err := http.Get(base + "/nope")
	if err != nil {
		t.Fatalf("GET /nope: %v", err)
	}
	missing.Body.Close()
	if missing.StatusCode != http.StatusNotFound {
		t.Fatalf("GET /nope answered %d, want 404", missing.StatusCode)
	}
}

// seedLaunch writes the wave's launch clock the artifact keeps, so a test can
// put a proven launch `age` seconds ago without starting a real one (#573).
func (sb *sandbox) seedLaunch(age int64) {
	sb.t.Helper()
	sec := time.Now().Unix() - age
	body := fmt.Sprintf("at=%s\nepoch=%d\nname=seeded\n", isoUTC(sec), sec)
	if err := os.WriteFile(filepath.Join(sb.root, launchName), []byte(body), 0o600); err != nil {
		sb.t.Fatal(err)
	}
}

// TestResumeEnforcesSlotsAndLaunchGap is #573: a resume that brings a pane back
// consumes a slot and a launch, so it is counted and spaced like start.
func TestResumeEnforcesSlotsAndLaunchGap(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)

	dir := newPlainDir(t)
	if _, errOut, code := sb.run("start", "exp-1", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("stop", "exp-1"); code != 0 {
		t.Fatalf("stop exp-1: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("start", "exp-2", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start exp-2: code=%d stderr=%s", code, errOut)
	}

	// One pane is live and the limit is one: resuming the stopped session would
	// be the second, so it is refused and leaves no pane.
	_, errOut, code := sb.run("resume", "exp-1")
	if code != 1 {
		t.Fatalf("resume exp-1 over the limit: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "concurrent-session limit") {
		t.Fatalf("the resume refusal did not carry the limit's sentence: %s", errOut)
	}
	if sb.haveSession("fb-exp-1") {
		t.Fatal("a refused resume left a tmux pane behind")
	}
	if doc := sb.status(); doc.Refusal == nil || doc.Refusal.Session != "exp-1" {
		t.Fatalf("the resume refusal is not recorded: %+v", doc.Refusal)
	}

	// The slot is free again, but a proven launch inside the gap holds the next
	// one: the same precaution the artifact's --launch-gap keeps. The stop
	// clears the refusal the refused resume recorded, as it does for the CLI.
	if _, errOut, code := sb.run("stop", "exp-1"); code != 0 {
		t.Fatalf("stop exp-1: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("stop", "exp-2"); code != 0 {
		t.Fatalf("stop exp-2: code=%d stderr=%s", code, errOut)
	}
	sb.seedLaunch(10)
	_, errOut, code = sb.run("resume", "exp-1")
	if code != 1 {
		t.Fatalf("resume exp-1 inside the gap: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "launch-gap") {
		t.Fatalf("the gap refusal did not name launch-gap: %s", errOut)
	}
	if sb.haveSession("fb-exp-1") {
		t.Fatal("a gap-refused resume left a tmux pane behind")
	}
	if doc := sb.status(); doc.NextLaunch == nil {
		t.Fatal("status --json promises no window while the gate refuses")
	}

	// The gate and status read the same clock: past the gap, the resume lands.
	os.Remove(filepath.Join(sb.root, launchName))
	if _, errOut, code := sb.run("stop", "exp-1"); code != 0 {
		t.Fatalf("stop exp-1 after the gap refusal: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("resume", "exp-1"); code != 0 {
		t.Fatalf("resume exp-1 after the gap: code=%d stderr=%s", code, errOut)
	}
	if !sb.haveSession("fb-exp-1") {
		t.Fatal("the resume that passed left no tmux session")
	}

	// start is gated the same way, and a gap refusal creates no worktree.
	if _, errOut, code := sb.run("stop", "exp-1"); code != 0 {
		t.Fatalf("stop exp-1: code=%d stderr=%s", code, errOut)
	}
	sb.seedLaunch(5)
	_, errOut, code = sb.run("start", "exp-3", "--dir", newPlainDir(t), "--model", "m-1")
	if code != 1 {
		t.Fatalf("start exp-3 inside the gap: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "launch-gap") {
		t.Fatalf("the start refusal did not name launch-gap: %s", errOut)
	}
	if sb.haveSession("fb-exp-3") {
		t.Fatal("a gap-refused start left a tmux pane behind")
	}
}

// TestLaunchGapGlobals pins the flag that turns the spacing off, which a test
// cannot prove through a running daemon without restarting it (#573).
func TestLaunchGapGlobals(t *testing.T) {
	opts, rest, code, ok := parseGlobals([]string{"--launch-gap", "0", "status"})
	if !ok || code != 0 {
		t.Fatalf("parseGlobals: code=%d ok=%t", code, ok)
	}
	if opts.gap != 0 || len(rest) != 1 || rest[0] != "status" {
		t.Fatalf("parseGlobals read gap=%d rest=%v", opts.gap, rest)
	}
	if opts, _, _, _ := parseGlobals([]string{"status"}); opts.gap != launchGapDefault() {
		t.Fatalf("the default gap reads %d", opts.gap)
	}
}

// TestRecoveryAfterKill is the acceptance's -9: the pid file and the socket
// stay behind, and the next daemon takes the lock over, reads the list back
// from the store and tmux, and says what it recovered.
func TestRecoveryAfterKill(t *testing.T) {
	sb := newSandbox(t)
	first := sb.startDaemon(0)
	if _, errOut, code := sb.run("start", "exp-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
	}
	sb.killDaemon(first)

	sb.startDaemon(0)
	logs := sb.logText()
	if !strings.Contains(logs, "reason=stale") {
		t.Fatalf("the log does not say the stale lock was taken over:\n%s", logs)
	}
	if !strings.Contains(logs, "recovered=1") {
		t.Fatalf("the log does not say what it recovered:\n%s", logs)
	}
	doc := sb.status()
	if doc.Count != 1 || len(doc.Sessions) != 1 {
		t.Fatalf("status reads %d sessions, want 1", doc.Count)
	}
	if doc.Sessions[0].Name != "exp-1" || !doc.Sessions[0].Live {
		t.Fatalf("the recovered session reads %+v", doc.Sessions[0])
	}
}

// TestEventsJournal is #581: the daemon records every transition with a
// cursor that only grows, `GET /events?since=` returns exactly the entries a
// caller has not seen, the cursor survives a restart, and a torn line is
// skipped instead of killing the read.
func TestEventsJournal(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(1)
	doc := sb.status()
	if doc.HTTP == "" {
		t.Fatal("status --json names no http address")
	}
	base := "http://" + doc.HTTP

	getEvents := func(since string) (wire.EventsDoc, int) {
		t.Helper()
		url := base + "/events"
		if since != "" {
			url += "?since=" + since
		}
		resp, err := http.Get(url)
		if err != nil {
			t.Fatalf("GET %s: %v", url, err)
		}
		body, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			t.Fatalf("read %s: %v", url, err)
		}
		if resp.StatusCode != http.StatusOK {
			return wire.EventsDoc{}, resp.StatusCode
		}
		var out wire.EventsDoc
		if err := json.Unmarshal(body, &out); err != nil {
			t.Fatalf("%s is not events JSON: %v\n%s", url, err, body)
		}
		return out, resp.StatusCode
	}

	// A daemon that recorded nothing answers a cursor of zero.
	if empty, _ := getEvents(""); empty.Cursor != 0 || len(empty.Events) != 0 {
		t.Fatalf("empty journal: %+v", empty)
	}
	if code := func() int {
		_, code := getEvents("nope")
		return code
	}(); code != http.StatusBadRequest {
		t.Fatalf("since=nope answered %d, want 400", code)
	}

	// A start journals its lifecycle transition and then its recording's
	// metadata one (from == to), each before the snapshot it belongs to. The
	// lifecycle facts are what this test is about, and the metadata event lands
	// from another goroutine, so a read is taken once the journal settled.
	lifecycle := func(events []wire.JournalEvent) []wire.JournalEvent {
		kept := []wire.JournalEvent{}
		for _, ev := range events {
			if ev.From != ev.To {
				kept = append(kept, ev)
			}
		}
		return kept
	}
	settled := func(since, want int64) wire.EventsDoc {
		t.Helper()
		query := ""
		if since > 0 {
			query = strconv.FormatInt(since, 10)
		}
		deadline := time.Now().Add(15 * time.Second)
		for {
			doc, _ := getEvents(query)
			if doc.Cursor >= want {
				return doc
			}
			if time.Now().After(deadline) {
				t.Fatalf("the journal settled at cursor %d, want %d", doc.Cursor, want)
			}
			time.Sleep(10 * time.Millisecond)
		}
	}

	if _, errOut, code := sb.run("start", "ev-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start ev-1: code=%d stderr=%s", code, errOut)
	}
	first := settled(0, 2)
	if facts := lifecycle(first.Events); len(facts) != 1 || facts[0].Session != "ev-1" ||
		facts[0].To != "started" || facts[0].Cursor != 1 {
		t.Fatalf("after start: %+v", first)
	}
	if first.Cursor != 2 {
		t.Fatalf("after start the cursor is %d, want 2", first.Cursor)
	}

	// A second read with that cursor has nothing to return and the same
	// cursor: no entry is delivered twice.
	if again, _ := getEvents(strconv.FormatInt(first.Cursor, 10)); len(again.Events) != 0 ||
		again.Cursor != first.Cursor {
		t.Fatalf("re-read with the cursor: %+v", again)
	}

	// A refused mutation is a transition too: the slot limit's sentence is
	// the event's reason.
	if _, _, code := sb.run("start", "ev-2", "--dir", newPlainDir(t), "--model", "m-1"); code == 0 {
		t.Fatal("start ev-2 was admitted over the slot limit")
	}
	refused, _ := getEvents(strconv.FormatInt(first.Cursor, 10))
	if len(refused.Events) != 1 || refused.Events[0].Session != "ev-2" ||
		refused.Events[0].To != "refused" ||
		!strings.Contains(refused.Events[0].Reason, "concurrent-session limit") {
		t.Fatalf("after a refusal: %+v", refused)
	}

	if _, errOut, code := sb.run("stop", "ev-1"); code != 0 {
		t.Fatalf("stop ev-1: code=%d stderr=%s", code, errOut)
	}
	stopped, _ := getEvents(strconv.FormatInt(refused.Cursor, 10))
	if len(stopped.Events) != 1 || stopped.Events[0].To != "stopped" ||
		stopped.Events[0].From != "started" {
		t.Fatalf("after stop: %+v", stopped)
	}

	// A torn line is what a killed writer leaves: it is skipped and the read
	// carries on to the entries after it.
	file, err := os.OpenFile(filepath.Join(sb.root, eventsName), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	file.WriteString("{\"cursor\": 99, torn\n")
	file.Close()
	if _, errOut, code := sb.run("start", "ev-3", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start ev-3: code=%d stderr=%s", code, errOut)
	}
	after := settled(stopped.Cursor, stopped.Cursor+2)
	if facts := lifecycle(after.Events); len(facts) != 1 || facts[0].Session != "ev-3" {
		t.Fatalf("after a corrupt line: %+v", after)
	}

	// The cursor is the file's, not the process's: a restart keeps counting
	// from the last line and an old cursor still returns only new entries.
	sb.stopDaemon(proc)
	proc = sb.startDaemon(1)
	// A restarted daemon binds an ephemeral port of its own, so the address
	// the earlier reads used is gone with it.
	doc = sb.status()
	base = "http://" + doc.HTTP
	if _, errOut, code := sb.run("stop", "ev-3"); code != 0 {
		t.Fatalf("stop ev-3 after restart: code=%d stderr=%s", code, errOut)
	}
	restarted, _ := getEvents(strconv.FormatInt(after.Cursor, 10))
	facts := lifecycle(restarted.Events)
	if len(facts) != 1 || facts[0].To != "stopped" || facts[0].Session != "ev-3" {
		t.Fatalf("after a restart: %+v", restarted)
	}
	if restarted.Cursor <= after.Cursor {
		t.Fatalf("the cursor went from %d to %d", after.Cursor, restarted.Cursor)
	}
}

// newPlainDir is a checkout outside the daemon's root, the shape a plain
// session runs in: launching there must not add a branch, a worktree or a
// dirty path to it.
func newPlainDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "README.md"), []byte("hello\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return dir
}

// fieldValue reads one key=value word from a verb's answer line.
func fieldValue(t *testing.T, line, key string) string {
	t.Helper()
	for _, word := range strings.Fields(line) {
		if value, ok := strings.CutPrefix(word, key+"="); ok {
			return value
		}
	}
	t.Fatalf("%q does not carry %s=", line, key)
	return ""
}

// TestLaunchPlainSessionRoundTrip is #590: a plain session runs in the caller's
// directory with no worktree, branch, brief or task, appears in both reads
// with its dir and model, and survives a daemon restart.
// TestAdoptBringsAnOutsideSessionUnderSupervision covers #643: a tmux session
// this daemon did not start is adopted while it runs, its directory is read
// from the pane rather than asked for, and the row goes when the pane does
// instead of lingering as a session nobody can resume.
func TestAdoptBringsAnOutsideSessionUnderSupervision(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(0)

	// Nothing to adopt is an error, not an empty success.
	if _, errOut, code := sb.run("adopt", "phone"); code != 1 {
		t.Fatalf("adopting a missing tmux session: code=%d (stderr=%s), want 1", code, errOut)
	}

	// A Freebuff started outside supd, in a tmux session under its own name.
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), []byte("phone\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("adopt", "phone")
	if code != 0 {
		t.Fatalf("adopt phone: code=%d stderr=%s", code, errOut)
	}
	for _, want := range []string{"adopted=phone", "tmux=fb-phone", "dir=/tmp/adopted-dir"} {
		if !strings.Contains(out, want) {
			t.Fatalf("adopt printed %q, want %q in it", out, want)
		}
	}
	if !sb.haveSession("fb-phone") {
		t.Fatal("the adopted tmux session was not renamed to fb-phone")
	}
	if sb.haveSession("phone") {
		t.Fatal("the old tmux name survived the adoption")
	}
	// Adopted without a restart: the daemon's own list already has it.
	seen := false
	for _, row := range sb.status().Sessions {
		if row.Name == "phone" {
			seen = true
			if !row.Live {
				t.Error("the adopted session reads not live")
			}
		}
	}
	if !seen {
		t.Fatal("the adopted session is not in the daemon's rows")
	}

	// Stopping an adopted session ends it outright: there is nothing to resume,
	// so no stopped row is left behind.
	if _, errOut, code := sb.run("stop", "phone"); code != 0 {
		t.Fatalf("stop phone: code=%d stderr=%s", code, errOut)
	}
	if sb.haveSession("fb-phone") {
		t.Fatal("stop left the adopted pane running")
	}
	for _, row := range sb.status().Sessions {
		if row.Name == "phone" {
			t.Fatalf("stop left a row for an adopted session: %+v", row)
		}
	}

	// A pane that disappears on its own takes its row with it on the next
	// rebuild, because an adopted session was never this daemon's to resume.
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), []byte("other\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("adopt", "other"); code != 0 {
		t.Fatalf("adopt other: code=%d stderr=%s", code, errOut)
	}
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), []byte(""), 0o600); err != nil {
		t.Fatal(err)
	}
	sb.stopDaemon(proc)
	sb.startDaemon(0)
	for _, row := range sb.status().Sessions {
		if row.Name == "other" {
			t.Fatalf("a gone adopted session is still a row: %+v", row)
		}
	}
	if raw, err := os.ReadFile(filepath.Join(sb.root, ".supd.sessions")); err == nil {
		if strings.Contains(string(raw), "session=other") {
			t.Fatalf("the store still carries the gone adopted session:\n%s", raw)
		}
	}
}

// TestStartWithoutANameGetsACodename pins that a name is optional too (#653):
// a start that names nothing takes the codename the daemon was offering, two
// such starts get two names, and the suggestion moves on in `status`.
func TestStartWithoutANameGetsACodename(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)

	suggested := sb.status().Suggested
	if suggested == "" {
		t.Fatal("status offers no codename to prefill with")
	}
	out, errOut, code := sb.run("start", "--dir", newPlainDir(t))
	if code != 0 {
		t.Fatalf("start with no name: code=%d stderr=%s", code, errOut)
	}
	name := fieldValue(t, out, "session")
	if name != suggested {
		t.Fatalf("start took the name %q, want the offered codename %q", name, suggested)
	}
	if !sb.haveSession("fb-" + name) {
		t.Fatalf("start left no tmux session fb-%s", name)
	}
	if next := sb.status().Suggested; next == "" || next == name {
		t.Fatalf("status still offers %q after it was taken", next)
	}

	// A second unnamed start gets a second name rather than a collision.
	out, errOut, code = sb.run("start", "--dir", newPlainDir(t))
	if code != 0 {
		t.Fatalf("second start with no name: code=%d stderr=%s", code, errOut)
	}
	if second := fieldValue(t, out, "session"); second == name || second == "" {
		t.Fatalf("the second unnamed start answered %q, want a new codename", second)
	}
}

// TestStartWithoutAModelRunsTheDefault pins that --model is optional (#651): a
// caller that names a directory and nothing else gets the one model a session
// runs by default, in the answer and in the row, rather than an error or
// whatever the client's picker happened to hold.
func TestStartWithoutAModelRunsTheDefault(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := newPlainDir(t)

	out, errOut, code := sb.run("start", "def-1", "--dir", dir)
	if code != 0 {
		t.Fatalf("start without --model: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "model="+defaultModel) {
		t.Fatalf("start answered %q, want model=%s", out, defaultModel)
	}
	raw, errOut, code := sb.run("sessions", "--json")
	if code != 0 {
		t.Fatalf("sessions --json: code=%d stderr=%s", code, errOut)
	}
	var doc wire.SessionsDoc
	if err := json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatalf("sessions --json: %v\n%s", err, raw)
	}
	if len(doc.Sessions) != 1 || doc.Sessions[0].Model != defaultModel {
		t.Fatalf("the row does not carry the default model: %+v", doc.Sessions)
	}

	// launch shares the start path, so it takes the same default.
	out, errOut, code = sb.run("launch", "--dir", newPlainDir(t))
	if code != 0 {
		t.Fatalf("launch without --model: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "model="+defaultModel) {
		t.Fatalf("launch answered %q, want model=%s", out, defaultModel)
	}
}

func TestLaunchPlainSessionRoundTrip(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(0)
	dir := newPlainDir(t)
	model := "DeepSeek V4.1 Flash Fast"

	out, errOut, code := sb.run("launch", "--dir", dir, "--model", model)
	if code != 0 {
		t.Fatalf("launch: code=%d stderr=%s", code, errOut)
	}
	name := fieldValue(t, out, "session")
	if got := fieldValue(t, out, "dir"); got != dir {
		t.Fatalf("launch answered dir=%s, want %s", got, dir)
	}
	// A model name may carry spaces, so it is matched as the rest of the
	// answer rather than as one word.
	if !strings.Contains(out, "model="+model) {
		t.Fatalf("launch answered %q, want it to name model=%s", out, model)
	}
	if !sb.haveSession("fb-" + name) {
		t.Fatalf("launch left no tmux session fb-%s", name)
	}
	var launch *launchRecord
	for _, rec := range sb.launches() {
		if rec.Name == "fb-"+name {
			copy := rec
			launch = &copy
		}
	}
	if launch == nil {
		t.Fatalf("tmux saw no new-session for fb-%s: %+v", name, sb.launches())
	}
	if launch.Cwd != dir {
		t.Fatalf("the pane started in %q, want %q", launch.Cwd, dir)
	}
	if !strings.Contains(launch.Command, "--cwd") || !strings.Contains(launch.Command, dir) {
		t.Fatalf("the command does not start the client in %s: %q", dir, launch.Command)
	}
	// The directory it ran in is untouched.
	if got, err := os.ReadFile(filepath.Join(dir, "README.md")); err != nil || string(got) != "hello\n" {
		t.Fatalf("the launch changed the directory: %q, %v", got, err)
	}

	// sessions --json names the plain row with dir and model and no agent
	// metadata at all.
	raw, errOut, code := sb.run("sessions", "--json")
	if code != 0 {
		t.Fatalf("sessions --json: code=%d stderr=%s", code, errOut)
	}
	for _, field := range []string{"\"brief\"", "\"worktree\"", "\"branch\"", "\"task\"", "\"pr\""} {
		if strings.Contains(raw, field) {
			t.Fatalf("a plain session's json carries %s:\n%s", field, raw)
		}
	}
	var doc wire.SessionsDoc
	if err := json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatalf("sessions --json: %v\n%s", err, raw)
	}
	if doc.Count != 1 || len(doc.Sessions) != 1 {
		t.Fatalf("sessions read %+v", doc.Sessions)
	}
	row := doc.Sessions[0]
	if row.Name != name || row.Dir != dir || row.Model != model || !row.Live {
		t.Fatalf("the plain row reads %+v", row)
	}
	statusDoc := sb.status()
	if statusDoc.Count != 1 || statusDoc.Sessions[0].Dir != dir ||
		statusDoc.Sessions[0].Model != model {
		t.Fatalf("status reads %+v", statusDoc.Sessions)
	}

	// A restart finds the same session from the store and tmux, with the same
	// dir and model.
	sb.stopDaemon(proc)
	proc = sb.startDaemon(0)
	_ = proc
	restarted := sb.status()
	if restarted.Count != 1 || len(restarted.Sessions) != 1 {
		t.Fatalf("after the restart status reads %+v", restarted.Sessions)
	}
	if got := restarted.Sessions[0]; got.Name != name || got.Dir != dir ||
		got.Model != model || !got.Live || got.State == "unknown" {
		t.Fatalf("the recovered plain row reads %+v", got)
	}

	// stop is the same lifecycle the agent sessions have, and the row keeps
	// its dir.
	out, errOut, code = sb.run("stop", name)
	if code != 0 {
		t.Fatalf("stop %s: code=%d stderr=%s", name, code, errOut)
	}
	if got := fieldValue(t, out, "dir"); got != dir {
		t.Fatalf("stop answered dir=%s, want %s", got, dir)
	}
	if sb.haveSession("fb-" + name) {
		t.Fatalf("stop left fb-%s live", name)
	}
}

// TestLaunchPlainRecoveryStopsAGoneSession is the acceptance's recovery case:
// a plain session whose process is gone is `stopped` after a restart, not
// `unknown`.
func TestLaunchPlainRecoveryStopsAGoneSession(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(0)
	dir := newPlainDir(t)
	out, errOut, code := sb.run("launch", "--dir", dir, "--model", "m-1")
	if code != 0 {
		t.Fatalf("launch: code=%d stderr=%s", code, errOut)
	}
	name := fieldValue(t, out, "session")

	// The daemon is down while the client exits, which is what a reboot or a
	// killed server leaves: the store still names the session, tmux no longer
	// holds it.
	sb.stopDaemon(proc)
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	proc = sb.startDaemon(0)
	_ = proc
	doc := sb.status()
	// The recovery stops the row and archives it (#647): what is left is the
	// record of the session, not a session the machine is running.
	if doc.Count != 0 || len(doc.Archived) != 1 {
		t.Fatalf("recovery reads %+v / %+v", doc.Sessions, doc.Archived)
	}
	row := doc.Archived[0]
	if row.Name != name || row.Dir != dir || row.Model != "m-1" {
		t.Fatalf("the recovered row lost its metadata: %+v", row)
	}
	if row.State != "stopped" || row.Live {
		t.Fatalf("a session whose pane is gone reads state=%s live=%t", row.State, row.Live)
	}
	if logs := sb.logText(); !strings.Contains(logs, "recovered=1") {
		t.Fatalf("the log does not say what it recovered:\n%s", logs)
	}
}

// TestLaunchPlainRefusals covers the refusals the issue names: a missing
// directory, a non-directory, a model the client would reject and a tmux that
// will not start all leave no session behind and record why.
func TestLaunchPlainRefusals(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(0)

	missing := filepath.Join(t.TempDir(), "absent")
	_, errOut, code := sb.run("launch", "--dir", missing, "--model", "m-1")
	if code != 1 {
		t.Fatalf("launch on a missing dir: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "not an existing directory") {
		t.Fatalf("the missing-dir refusal reads %s", errOut)
	}

	fileDir := filepath.Join(t.TempDir(), "file")
	if err := os.WriteFile(fileDir, []byte("x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	_, errOut, code = sb.run("launch", "--dir", fileDir, "--model", "m-1")
	if code != 1 {
		t.Fatalf("launch on a file: code=%d, want 1 (stderr=%s)", code, errOut)
	}

	_, errOut, code = sb.run("launch", "--dir", t.TempDir(), "--model", "none")
	if code != 1 {
		t.Fatalf("launch with a rejected model: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "rejected by the client") {
		t.Fatalf("the model refusal reads %s", errOut)
	}

	if _, _, code := sb.run("launch"); code != 2 {
		t.Fatalf("launch without options: code=%d, want 2", code)
	}
	if len(sb.launches()) != 0 {
		t.Fatalf("a refused launch started a pane: %+v", sb.launches())
	}
	if doc := sb.status(); doc.Count != 0 {
		t.Fatalf("a refused launch left a row: %+v", doc.Sessions)
	}
	if doc := sb.status(); doc.Refusal == nil || !strings.Contains(doc.Refusal.Sentence, "rejected by the client") {
		t.Fatalf("the last refusal is not recorded: %+v", doc.Refusal)
	}

	// A tmux that will not start is a refusal too, and it leaves nothing
	// behind either. The fake tmux reads this switch from the daemon's
	// environment, so the daemon is restarted with it on.
	sb.stopDaemon(proc)
	t.Setenv("FAKE_TMUX_FAIL_NEW", "1")
	proc = sb.startDaemon(0)
	_ = proc
	_, errOut, code = sb.run("launch", "--dir", newPlainDir(t), "--model", "m-1")
	if code != 1 {
		t.Fatalf("launch with a failing tmux: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "tmux new-session failed") {
		t.Fatalf("the tmux refusal reads %s", errOut)
	}
	if doc := sb.status(); doc.Count != 0 {
		t.Fatalf("the tmux refusal left a row: %+v", doc.Sessions)
	}
}

// TestLaunchPlainRespectsTheSlotLimit is start's own guard (#590): a plain
// session takes one of the account's slots, so a launch at --max-sessions
// refuses before it starts a pane instead of parking one behind the limit.
func TestLaunchPlainRespectsTheSlotLimit(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)
	_, errOut, code := sb.run("launch", "--dir", newPlainDir(t), "--model", "m-1")
	if code != 0 {
		t.Fatalf("first launch: code=%d stderr=%s", code, errOut)
	}
	_, errOut, code = sb.run("launch", "--dir", newPlainDir(t), "--model", "m-1")
	if code != 1 {
		t.Fatalf("a launch at the limit: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "concurrent-session limit") {
		t.Fatalf("the slot refusal reads %s", errOut)
	}
	if got := len(sb.launches()); got != 1 {
		t.Fatalf("a refused launch started %d pane(s), want 1", got)
	}
	if doc := sb.status(); doc.Count != 1 {
		t.Fatalf("a refused launch left a row: %+v", doc.Sessions)
	}
}
