package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// runStdin runs the CLI with input on stdin, which the MCP server needs: its
// answer is the conversation, not one request.
func (sb *sandbox) runStdin(input string, timeout time.Duration, args ...string) (string, string, int) {
	sb.t.Helper()
	return sb.runStdinIn(sb.root, input, timeout, args...)
}

// runStdinIn is runStdin with the server started in another working
// directory, which is how its identity fallback is tested.
func (sb *sandbox) runStdinIn(dir, input string, timeout time.Duration, args ...string) (string, string, int) {
	sb.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	argv := append([]string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock}, args...)
	cmd := exec.CommandContext(ctx, os.Args[0], argv...)
	cmd.Dir = dir
	// The identity fallbacks are stripped: a test that runs inside tmux must
	// still be able to ask what a config without --as does.
	env := []string{"SUPD_EXEC=1"}
	for _, kv := range os.Environ() {
		if strings.HasPrefix(kv, "SUPD_SESSION=") || strings.HasPrefix(kv, "TMUX_PANE=") {
			continue
		}
		env = append(env, kv)
	}
	cmd.Env = env
	cmd.Stdin = strings.NewReader(input)
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	code := 0
	if err := cmd.Run(); err != nil {
		var exitErr *exec.ExitError
		if !errors.As(err, &exitErr) {
			sb.t.Fatalf("run %v: %v", args, err)
		}
		code = exitErr.ExitCode()
	}
	return out.String(), errOut.String(), code
}

type mcpFrame struct {
	ID     int            `json:"id"`
	Result map[string]any `json:"result"`
	Error  map[string]any `json:"error"`
}

func mcpFrames(t *testing.T, body string) map[int]mcpFrame {
	t.Helper()
	frames := make(map[int]mcpFrame)
	for _, line := range strings.Split(strings.TrimSpace(body), "\n") {
		if line == "" {
			continue
		}
		var frame mcpFrame
		if err := json.Unmarshal([]byte(line), &frame); err != nil {
			t.Fatalf("MCP line %q: %v", line, err)
		}
		if frame.ID != 0 {
			frames[frame.ID] = frame
		}
	}
	return frames
}

func toolText(t *testing.T, frame mcpFrame) string {
	t.Helper()
	content, _ := frame.Result["content"].([]any)
	if len(content) != 1 {
		t.Fatalf("tool result = %#v", frame.Result)
	}
	part, _ := content[0].(map[string]any)
	text, _ := part["text"].(string)
	return text
}

// TestMCPServesSubscribeAndSend drives the stdio server the way an MCP client
// does: initialize, list the tools, arm a subscription, list it, and type into
// another session. The notification itself is the daemon's (#655), so this is
// the protocol surface, not a second test of delivery.
func TestMCPServesSubscribeAndSend(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "subscriber")
	openSession(t, sb, "target")

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"subscribe","arguments":{"session":"target"}}}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"subscriptions","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"send","arguments":{"session":"target","text":"hello from mcp"}}}`,
		`{"jsonrpc":"2.0","id":6,"method":"gone/missing"}`,
	}, "\n") + "\n"

	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "subscriber")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	if len(frames) != 6 {
		t.Fatalf("got %d answered frames, want 6:\n%s", len(frames), out)
	}
	if got := frames[1].Result["protocolVersion"]; got != "2025-06-18" {
		t.Fatalf("initialize answered protocolVersion=%v", got)
	}
	info, _ := frames[1].Result["serverInfo"].(map[string]any)
	if info["name"] != "supd" {
		t.Fatalf("serverInfo = %#v", frames[1].Result["serverInfo"])
	}
	tools, _ := frames[2].Result["tools"].([]any)
	var names []string
	for _, raw := range tools {
		tool, _ := raw.(map[string]any)
		names = append(names, tool["name"].(string))
	}
	if strings.Join(names, ",") != "spawn,models,subscribe,unsubscribe,subscriptions,snapshot,send" {
		t.Fatalf("tools = %v", names)
	}
	if text := toolText(t, frames[3]); !strings.Contains(text, "notify=on subscriber=subscriber session=target") {
		t.Fatalf("subscribe answered %q", text)
	}
	if text := toolText(t, frames[4]); !strings.Contains(text, "subscriber=subscriber session=target") {
		t.Fatalf("subscriptions answered %q", text)
	}
	if text := toolText(t, frames[5]); !strings.Contains(text, "sent=yes") {
		t.Fatalf("send answered %q", text)
	}
	if frames[6].Error == nil || frames[6].Error["code"] != float64(-32601) {
		t.Fatalf("unknown method = %#v", frames[6])
	}
	found := false
	for _, rec := range typedTexts(t, sb) {
		if rec.Session == "fb-target" && rec.Text == "hello from mcp" {
			found = true
		}
	}
	if !found {
		t.Fatalf("MCP send did not reach fb-target: %#v", typedTexts(t, sb))
	}

	// An unsubscribe is idempotent only in the sense that the second call was
	// never armed: the first removes the pair, the second reports it.
	again := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"unsubscribe","arguments":{"session":"target"}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"unsubscribe","arguments":{"session":"target"}}}`,
	}, "\n") + "\n"
	out, errOut, code = sb.runStdin(again, 30*time.Second, "mcp", "--as", "subscriber")
	if code != 0 {
		t.Fatalf("mcp unsubscribe: code=%d stderr=%s", code, errOut)
	}
	frames = mcpFrames(t, out)
	if text := toolText(t, frames[1]); !strings.Contains(text, "notify=off") {
		t.Fatalf("unsubscribe answered %q", text)
	}
	if frames[2].Result["isError"] != true {
		t.Fatalf("the second unsubscribe was not an error: %#v", frames[2])
	}
}

// TestMCPSpawnStartsASession drives the spawn tool: a named child is created
// and recorded with an initial message, an unnamed one takes the daemon's
// codename, and the answer carries the name either way (#666).
func TestMCPSpawnStartsASession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "spawn-child")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	dir2 := filepath.Join(sb.root, "spawn-unnamed")
	if err := os.Mkdir(dir2, 0o700); err != nil {
		t.Fatal(err)
	}

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dir + `","name":"child","model":"m-1","text":"hello from spawn"}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dir2 + `"}}}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"spawn","arguments":{}}}`,
	}, "\n") + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "parent")
	if code != 0 {
		t.Fatalf("mcp spawn: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	text := toolText(t, frames[1])
	if !strings.Contains(text, "session=child") || !strings.Contains(text, "dir="+dir) ||
		!strings.Contains(text, "model=m-1") {
		t.Fatalf("spawn answered %q", text)
	}
	if !sb.haveSession("fb-child") {
		t.Fatal("spawn did not leave fb-child live")
	}
	if pane, _, code := sb.run("tail", "child"); code != 0 || !strings.Contains(pane, "Enter a coding task") {
		t.Fatalf("spawned pane: code=%d pane=%q", code, pane)
	}
	found := false
	for _, rec := range typedTexts(t, sb) {
		if rec.Session == "fb-child" && rec.Text == "hello from spawn" {
			found = true
		}
	}
	if !found {
		t.Fatalf("spawn did not type its initial message: %#v", typedTexts(t, sb))
	}

	unnamed := toolText(t, frames[2])
	name := ""
	for _, field := range strings.Fields(unnamed) {
		if strings.HasPrefix(field, "session=") {
			name = strings.TrimPrefix(field, "session=")
		}
	}
	if name == "" || name == "child" {
		t.Fatalf("unnamed spawn answered %q, want a codename", unnamed)
	}
	if !sb.haveSession("fb-" + name) {
		t.Fatalf("unnamed spawn did not leave fb-%s live", name)
	}
	if _, _, code := sb.run("tail", name); code != 0 {
		t.Fatalf("tail %s: code=%d", name, code)
	}

	if frames[3].Result["isError"] != true || !strings.Contains(toolText(t, frames[3]), "dir is required") {
		t.Fatalf("spawn without dir = %#v", frames[3].Result)
	}
}

// TestMCPSpawnNotifyArmsThePair is #719: the call that creates the child also
// arms the idle pair, so a turn that ends before a second call lands is not
// missed.
func TestMCPSpawnNotifyArmsThePair(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "parent")
	dir := filepath.Join(sb.root, "spawn-notified")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dir + `","name":"child","notify":true}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"subscriptions","arguments":{}}}`,
	}, "\n") + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "parent")
	if code != 0 {
		t.Fatalf("mcp spawn notify: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	if frames[1].Result["isError"] == true {
		t.Fatalf("spawn with notify = %#v", frames[1].Result)
	}
	text := toolText(t, frames[1])
	if !strings.Contains(text, "session=child") ||
		!strings.Contains(text, "notify=on subscriber=parent session=child") {
		t.Fatalf("spawn with notify answered %q", text)
	}
	if list := toolText(t, frames[2]); !strings.Contains(list, "subscriber=parent session=child") {
		t.Fatalf("the pair was not armed by the spawn: %q", list)
	}
	if !sb.haveSession("fb-child") {
		t.Fatal("spawn did not leave fb-child live")
	}
}

// TestMCPSpawnWithoutNotifyArmsNothing: the flag absent and the flag false are
// exactly the spawn of before, and neither writes a pair.
func TestMCPSpawnWithoutNotifyArmsNothing(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "parent")
	dirs := []string{filepath.Join(sb.root, "spawn-default"), filepath.Join(sb.root, "spawn-false")}
	for _, dir := range dirs {
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dirs[0] + `","name":"default-child"}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dirs[1] + `","name":"false-child","notify":false}}}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"subscriptions","arguments":{}}}`,
	}, "\n") + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "parent")
	if code != 0 {
		t.Fatalf("mcp spawn: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	for _, id := range []int{1, 2} {
		if frames[id].Result["isError"] == true {
			t.Fatalf("spawn %d = %#v", id, frames[id].Result)
		}
		if text := toolText(t, frames[id]); strings.Contains(text, "notify=") {
			t.Fatalf("spawn %d armed something: %q", id, text)
		}
	}
	if list := toolText(t, frames[3]); strings.Contains(list, "subscriber=") {
		t.Fatalf("a spawn without notify wrote a pair: %q", list)
	}
	if !sb.haveSession("fb-default-child") || !sb.haveSession("fb-false-child") {
		t.Fatal("the spawns did not leave their sessions live")
	}
	if lines, _, code := sb.run("notifications"); code != 0 || strings.TrimSpace(lines) != "" {
		t.Fatalf("notifications = %q code=%d, want nothing", lines, code)
	}
}

// TestMCPSpawnNotifyWithoutASubscriberCreatesNothing: with no identity there is
// no chat for the line to arrive in, so the call names the missing --as and
// starts nothing.
func TestMCPSpawnNotifyWithoutASubscriberCreatesNothing(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "spawn-unarmed")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}

	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dir + `","name":"child","notify":true}}}` + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	if frames[1].Result["isError"] != true {
		t.Fatalf("a notify spawn without an identity = %#v", frames[1].Result)
	}
	text := toolText(t, frames[1])
	if !strings.Contains(text, "no subscriber") || !strings.Contains(text, "--as NAME") {
		t.Fatalf("the refusal does not name the fix: %q", text)
	}
	if lines := sb.launches(); len(lines) != 0 {
		t.Fatalf("the refused spawn started a pane: %#v", lines)
	}
	if sb.haveSession("fb-child") {
		t.Fatal("the refused spawn left fb-child live")
	}
}

// TestMCPSpawnNotifyArmFailureKeepsTheSession: the start committed, so a failed
// arming is reported as the session's name plus the reason and the pane is
// left running.
func TestMCPSpawnNotifyArmFailureKeepsTheSession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "spawn-arm-failed")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}

	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"spawn","arguments":{"dir":"` + dir + `","name":"child","notify":true}}}` + "\n"
	// ghost is a name with no live pane: the identity resolves from --as, so
	// the spawn goes ahead and only the arming fails.
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "ghost")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	if frames[1].Result["isError"] == true {
		t.Fatalf("an arm failure was answered as an error: %#v", frames[1].Result)
	}
	text := toolText(t, frames[1])
	if !strings.Contains(text, "session=child") || !strings.Contains(text, "notify=failed reason=") ||
		!strings.Contains(text, "unknown session: ghost") {
		t.Fatalf("the arm failure answered %q", text)
	}
	if !sb.haveSession("fb-child") {
		t.Fatal("the arm failure took the session down")
	}
	if _, errOut, code := sb.run("tail", "child"); code != 0 {
		t.Fatalf("the pane is gone after an arm failure: code=%d stderr=%s", code, errOut)
	}
	if lines, _, code := sb.run("notifications"); code != 0 || strings.Contains(lines, "ghost") {
		t.Fatalf("notifications = %q code=%d, want no pair", lines, code)
	}
}

// TestMCPSendQueuesWhenTheTargetIsBusy is #659's MCP half: mode=queue answers
// at once with a queue position instead of holding the request open until the
// target's turn ends, which is what outlived the MCP client's timeout before.
func TestMCPSendQueuesWhenTheTargetIsBusy(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "target")
	busy := filepath.Join(sb.tmuxDir, "busy")
	if err := os.WriteFile(busy, nil, 0o600); err != nil {
		t.Fatal(err)
	}

	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send","arguments":{"session":"target","text":"queued from mcp","mode":"queue"}}}` + "\n"
	start := time.Now()
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "probe")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	if waited := time.Since(start); waited > 10*time.Second {
		t.Fatalf("a queued send held the MCP request for %s", waited)
	}
	frame := mcpFrames(t, out)[1]
	if frame.Result["isError"] == true {
		t.Fatalf("queued send = %#v", frame.Result)
	}
	if text := toolText(t, frame); !strings.Contains(text, "queued=yes session=target") {
		t.Fatalf("queued send answered %q", text)
	}
	if typed := typedTexts(t, sb); len(typed) != 0 {
		t.Fatalf("a busy target was typed into: %#v", typed)
	}

	if err := os.Remove(busy); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		for _, rec := range typedTexts(t, sb) {
			if rec.Session == "fb-target" && rec.Text == "queued from mcp" {
				return
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("the queued MCP message never arrived: %#v", typedTexts(t, sb))
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// TestMCPSendForceTypesIntoABusyPane is #661's MCP half: mode=force is
// forwarded, and a target in a turn receives the text anyway.
func TestMCPSendForceTypesIntoABusyPane(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "target")
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "busy"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send","arguments":{"session":"target","text":"forced from mcp","mode":"force"}}}` + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp", "--as", "probe")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frame := mcpFrames(t, out)[1]
	if frame.Result["isError"] == true {
		t.Fatalf("forced send = %#v", frame.Result)
	}
	if text := toolText(t, frame); !strings.Contains(text, "sent=yes") {
		t.Fatalf("forced send answered %q", text)
	}
	found := false
	for _, rec := range typedTexts(t, sb) {
		if rec.Session == "fb-target" && rec.Text == "forced from mcp" {
			found = true
		}
	}
	if !found {
		t.Fatalf("forced MCP text did not reach the busy pane: %#v", typedTexts(t, sb))
	}
}

// TestFindSocketWalksUpToTheDaemonRoot: a config committed at the repository
// root still finds the socket when the client starts the server in a deep
// worktree.
func TestFindSocketWalksUpToTheDaemonRoot(t *testing.T) {
	root := t.TempDir()
	socket := filepath.Join(root, sockName)
	if err := os.WriteFile(socket, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	deep := filepath.Join(root, ".worktrees", "one", "two")
	if err := os.MkdirAll(deep, 0o700); err != nil {
		t.Fatal(err)
	}
	if got := findSocket(deep); got != socket {
		t.Fatalf("findSocket(%s) = %q, want %q", deep, got, socket)
	}
	if got := findSocket(t.TempDir()); got != "" {
		t.Fatalf("findSocket outside a root = %q", got)
	}
}

// TestMCPIdentityComesFromTheSessionDirectory is what a global config needs:
// the MCP child has no --as and a stripped environment, but its working
// directory is the one the daemon recorded for the session, so the subscriber
// is still known.
func TestMCPIdentityComesFromTheSessionDirectory(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "probe")
	openSession(t, sb, "target")

	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"subscribe","arguments":{"session":"target"}}}` + "\n"
	out, errOut, code := sb.runStdinIn(filepath.Join(sb.root, "work-probe"), input, 30*time.Second, "mcp")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frame := mcpFrames(t, out)[1]
	if frame.Result["isError"] == true {
		t.Fatalf("subscribe from the session directory = %#v", frame.Result)
	}
	if text := toolText(t, frame); !strings.Contains(text, "notify=on subscriber=probe session=target") {
		t.Fatalf("subscribe answered %q", text)
	}
	if _, errOut, code := sb.run("unnotify", "--as", "probe", "--session", "target"); code != 0 {
		t.Fatalf("unnotify: code=%d stderr=%s", code, errOut)
	}
}

// TestMCPSubscribeWithoutASubscriberExplainsItself: a config without --as and
// outside tmux cannot deliver a line, so the tool says what to set instead of
// arming a subscription that goes nowhere.
func TestMCPSubscribeWithoutASubscriberExplainsItself(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "target")

	input := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"subscribe","arguments":{"session":"target"}}}` + "\n"
	out, errOut, code := sb.runStdin(input, 30*time.Second, "mcp")
	if code != 0 {
		t.Fatalf("mcp: code=%d stderr=%s", code, errOut)
	}
	frames := mcpFrames(t, out)
	if frames[1].Result["isError"] != true {
		t.Fatalf("subscribe without an identity = %#v", frames[1])
	}
	if text := toolText(t, frames[1]); !strings.Contains(text, "--as NAME") {
		t.Fatalf("the refusal does not name the fix: %q", text)
	}
}
