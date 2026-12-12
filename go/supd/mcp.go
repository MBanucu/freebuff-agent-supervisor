package main

// The MCP server (#655). Freebuff loads MCP servers from a repository's
// `.agents/mcp.json` (or `.mcp.json`) and starts this process beside the
// agent. It is a thin client of the daemon: every tool is one socket request,
// and the server itself keeps no event state.
//
//	supd mcp [--as NAME]
//
// The transport is stdio: one JSON-RPC 2.0 message per line in, one per line
// out, and nothing else on stdout. `--as` names the subscriber; without it the
// server reads SUPD_SESSION, the tmux session it was started in, or the live
// session whose recorded directory is its working directory. That last one is
// what a global `~/.agents/mcp.json` relies on: Freebuff strips the child's
// environment, but not its cwd.
//
// The tools:
//
//	spawn         start a new session in DIR, optionally named, on a model,
//	              with an initial message
//	models        list the model catalog with price and free status, without
//	              starting a session
//	subscribe     watch SESSION and type "NAME is idling" into this session's
//	              chat when it finishes a turn
//	unsubscribe   stop watching it
//	subscriptions list the armed pairs
//	send          type TEXT into another session's chat through the daemon
//	snapshot      return the screen a session's recording showed at a second
//
// Delivery is the daemon's, not this process's: a subscription survives this
// server being restarted by the client, and the line arrives through the
// pane's composer exactly as `supd send` arrives.

import (
	"bufio"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

const mcpProtocol = "2024-11-05"

// noSubscriber is the one refusal the tools make when the server has no
// identity: subscribe has no chat to deliver to, and a spawn that would arm a
// pair has nowhere to send the line. Both name the same fix.
const noSubscriber = "this MCP server has no subscriber; start it with --as NAME " +
	"(or set SUPD_SESSION) so the notification has a chat to arrive in"

func runMCP(opts options, args []string) int {
	as := ""
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--as":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "mcp: --as needs a session")
			}
			as = args[i+1]
			i++
		default:
			return fail(2, "mcp: unknown option: "+args[i])
		}
	}
	// A client starts this server in the session's working directory, which is
	// often a worktree below the daemon's root. When the default socket is not
	// there, the nearest ancestor that has one is the daemon this project is
	// supervised by, so one config works from a worktree without an absolute
	// --root.
	if _, err := os.Stat(opts.socket); err != nil {
		if socket := findSocket(opts.root); socket != "" {
			opts.root, opts.socket = filepath.Dir(socket), socket
		}
	}
	name := mcpIdentity(as)
	if name == "" {
		// Freebuff starts an MCP child with a sanitized environment: neither
		// SUPD_SESSION nor TMUX_PANE survives, but its working directory is
		// the session's directory, and the daemon knows which live session
		// runs there.
		name = mcpIdentityFromDir(opts)
	}
	return serveMCP(opts, name, os.Stdin, os.Stdout)
}

// mcpIdentityFromDir names the one live session whose directory is this
// process's working directory. Two sessions can share a directory; then the
// identity is ambiguous and stays empty rather than sending one session's
// notifications to the other.
func mcpIdentityFromDir(opts options) string {
	wd, err := os.Getwd()
	if err != nil {
		return ""
	}
	if resolved, err := filepath.EvalSymlinks(wd); err == nil {
		wd = resolved
	}
	result := request(opts, "sessions", []string{"--json"})
	if result.Code != 0 {
		return ""
	}
	var doc wire.SessionsDoc
	if err := json.Unmarshal([]byte(strings.Join(result.Out, "\n")), &doc); err != nil {
		return ""
	}
	name := ""
	for _, row := range doc.Sessions {
		if !row.Live || row.Dir == "" {
			continue
		}
		dir := row.Dir
		if resolved, err := filepath.EvalSymlinks(dir); err == nil {
			dir = resolved
		}
		if filepath.Clean(dir) != filepath.Clean(wd) {
			continue
		}
		if name != "" {
			return ""
		}
		name = row.Name
	}
	return name
}

// findSocket walks up from dir looking for the daemon's default socket.
func findSocket(dir string) string {
	for {
		candidate := filepath.Join(dir, sockName)
		if _, err := os.Stat(candidate); err == nil {
			return candidate
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
		dir = parent
	}
}

// mcpIdentity is who the notifications are for. The explicit flag wins, then
// the environment the supervisor hands a session, then the tmux session this
// process was started in. A server with no identity can still send and list;
// only subscribe refuses.
func mcpIdentity(explicit string) string {
	if explicit != "" {
		return strings.TrimPrefix(explicit, "fb-")
	}
	if name := os.Getenv("SUPD_SESSION"); name != "" {
		return strings.TrimPrefix(name, "fb-")
	}
	tmux := tmuxBin()
	pane := os.Getenv("TMUX_PANE")
	if tmux == "" || pane == "" {
		return ""
	}
	out, err := exec.Command(tmux, "display-message", "-p", "-t", pane, "#{session_name}").Output()
	if err != nil {
		return ""
	}
	return strings.TrimPrefix(strings.TrimSpace(string(out)), "fb-")
}

type rpcRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type rpcResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  any             `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

// serveMCP is the whole protocol. A notification (no id) is acknowledged with
// silence; a request is always answered, including the ones this server does
// not implement, because a client waiting on an id must not hang.
func serveMCP(opts options, as string, in io.Reader, out io.Writer) int {
	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	writer := bufio.NewWriter(out)
	defer writer.Flush()
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var req rpcRequest
		if err := json.Unmarshal([]byte(line), &req); err != nil {
			writeRPC(writer, rpcResponse{JSONRPC: "2.0", Error: &rpcError{Code: -32700, Message: "parse error"}})
			continue
		}
		if len(req.ID) == 0 {
			// notifications/initialized and notifications/cancelled: nothing
			// in this server has a lifecycle to cancel.
			continue
		}
		writeRPC(writer, mcpAnswer(opts, as, req))
	}
	if err := scanner.Err(); err != nil {
		fmt.Fprintf(os.Stderr, "%s: mcp: %v\n", prog, err)
		return 1
	}
	return 0
}

func writeRPC(w *bufio.Writer, res rpcResponse) {
	body, err := json.Marshal(res)
	if err != nil {
		return
	}
	w.Write(body)
	w.WriteByte('\n')
	w.Flush()
}

func mcpAnswer(opts options, as string, req rpcRequest) rpcResponse {
	answer := func(result any) rpcResponse {
		return rpcResponse{JSONRPC: "2.0", ID: req.ID, Result: result}
	}
	fail := func(code int, message string) rpcResponse {
		return rpcResponse{JSONRPC: "2.0", ID: req.ID, Error: &rpcError{Code: code, Message: message}}
	}
	switch req.Method {
	case "initialize":
		version := mcpProtocol
		var params struct {
			ProtocolVersion string `json:"protocolVersion"`
		}
		if len(req.Params) > 0 && json.Unmarshal(req.Params, &params) == nil && params.ProtocolVersion != "" {
			version = params.ProtocolVersion
		}
		return answer(map[string]any{
			"protocolVersion": version,
			"capabilities":    map[string]any{"tools": map[string]any{}},
			"serverInfo":      map[string]any{"name": "supd", "version": "1"},
		})
	case "ping":
		return answer(map[string]any{})
	case "tools/list":
		return answer(map[string]any{"tools": mcpTools()})
	case "tools/call":
		var params struct {
			Name      string         `json:"name"`
			Arguments map[string]any `json:"arguments"`
		}
		if err := json.Unmarshal(req.Params, &params); err != nil {
			return fail(-32602, "invalid params: "+err.Error())
		}
		text, isError := mcpCall(opts, as, params.Name, params.Arguments)
		return answer(map[string]any{
			"content": []map[string]any{{"type": "text", "text": text}},
			"isError": isError,
		})
	}
	return fail(-32601, "method not found: "+req.Method)
}

func mcpTools() []map[string]any {
	session := map[string]any{
		"type":        "string",
		"description": "the session to watch, by its supd name",
	}
	return []map[string]any{
		{
			"name": "spawn",
			"description": "Start a new Freebuff session in DIR, in its own tmux pane, and return " +
				"the name it runs under. The session is recorded before the tool answers. name is " +
				"optional: without it the daemon takes its next free codename. modelKey names a " +
				"catalog row by the key `models` lists and is the stable spelling; model takes a " +
				"display name. Omit both for the daemon's default; text, when given, is typed into " +
				"the new session before the tool returns. notify arms this session's idle line for " +
				"this server's subscriber before the answer, so a turn that ends at once is not missed.",
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"dir": map[string]any{
						"type":        "string",
						"description": "the existing directory the new session runs in",
					},
					"name": map[string]any{
						"type":        "string",
						"description": "the session name; omit to take the daemon's next codename",
					},
					"modelKey": map[string]any{
						"type":        "string",
						"description": "the catalog key of the model, as `models` lists it; omit for the daemon's default",
					},
					"model": map[string]any{
						"type":        "string",
						"description": "the model display name; modelKey is the stable spelling",
					},
					"text": map[string]any{
						"type":        "string",
						"description": "an initial message to type into the new session",
					},
					"notify": map[string]any{
						"type":        "boolean",
						"description": "arm this session's idle line for this server's subscriber before the tool returns; false by default",
					},
				},
				"required": []string{"dir"},
			},
		},
		{
			"name": "models",
			"description": "List the Freebuff model catalog from the account, with each model's " +
				"price and free status, without starting a session. Returns JSON.",
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			"name": "subscribe",
			"description": "Watch another session and receive a chat message in this session " +
				"when it finishes a turn and sits idle again. The subscription lives in the " +
				"supervisor daemon, so it is not tied to this process.",
			"inputSchema": map[string]any{
				"type":       "object",
				"properties": map[string]any{"session": session},
				"required":   []string{"session"},
			},
		},
		{
			"name":        "unsubscribe",
			"description": "Stop watching a session previously passed to subscribe.",
			"inputSchema": map[string]any{
				"type":       "object",
				"properties": map[string]any{"session": session},
				"required":   []string{"session"},
			},
		},
		{
			"name":        "subscriptions",
			"description": "List the session pairs the supervisor is delivering idle notifications for.",
			"inputSchema": map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			"name": "snapshot",
			"description": "Return the screen a session's recording showed at a given second, as plain " +
				"text rows, with the visible screen read at the recording's own geometry. It works " +
				"for a live session (recorded so far) and a stopped one; at defaults to the end of " +
				"the recording. The recording is asciinema v3; an older one is refused by version.",
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"session": session,
					"at": map[string]any{
						"type":        "number",
						"description": "seconds into the recording; omit for the end",
					},
				},
				"required": []string{"session"},
			},
		},
		{
			"name": "send",
			"description": "Send a message into another live session's chat through the supervisor, " +
				"as if it were typed there and submitted. mode=now fails if the session is busy; " +
				"mode=queue answers at once and the supervisor types it when the session idles; " +
				"mode=force types it into the pane immediately even mid-turn.",
			"inputSchema": map[string]any{
				"type": "object",
				"properties": map[string]any{
					"session": session,
					"text": map[string]any{
						"type":        "string",
						"description": "the message to type into that session",
					},
					"mode": map[string]any{
						"type":        "string",
						"enum":        []string{"now", "queue", "force"},
						"description": "now (default): send only if the session is at its composer; queue: return immediately and deliver when it idles; force: type it into the pane now even if it is busy.",
					},
				},
				"required": []string{"session", "text"},
			},
		},
	}
}

// singleLine keeps a daemon sentence on the answer's one line.
func singleLine(text string) string {
	return strings.Join(strings.Fields(text), " ")
}

// mcpCall maps one tool to one daemon request. The daemon's stdout/stderr
// lines become the tool's text, and its non-zero code becomes isError: an
// agent reads the same sentence a person would see in a shell.
func mcpCall(opts options, as, name string, args map[string]any) (string, bool) {
	arg := func(key string) string {
		value, _ := args[key].(string)
		return strings.TrimSpace(value)
	}
	// runResult is the daemon's typed answer, so a tool that needs a value
	// the daemon chose reads result.Fields rather than the sentence.
	runResult := func(verb string, argv ...string) wire.Result {
		return request(opts, verb, argv)
	}
	answerText := func(verb string, result wire.Result) string {
		lines := append(append([]string{}, result.Out...), result.Err...)
		text := strings.Join(lines, "\n")
		if text == "" {
			text = fmt.Sprintf("%s exited %d", verb, result.Code)
		}
		return text
	}
	run := func(verb string, argv ...string) (string, bool) {
		result := runResult(verb, argv...)
		return answerText(verb, result), result.Code != 0
	}
	switch name {
	case "models":
		reports, err := collectModels()
		if err != nil {
			return "models: " + err.Error(), true
		}
		text, err := modelsJSON(reports)
		if err != nil {
			return "models: cannot encode the catalog: " + err.Error(), true
		}
		return text, false
	case "spawn":
		dir := arg("dir")
		if dir == "" {
			return "spawn: dir is required (the directory the new session runs in)", true
		}
		notify, _ := args["notify"].(bool)
		if notify && as == "" {
			// Nothing is created: a session that nobody could be told about
			// is not what the caller asked for.
			return "spawn: " + noSubscriber, true
		}
		argv := []string{"--dir", dir}
		if name := arg("name"); name != "" {
			argv = append(argv, "--name", name)
		}
		if modelKey := arg("modelKey"); modelKey != "" {
			argv = append(argv, "--model-key", modelKey)
		}
		if model := arg("model"); model != "" {
			argv = append(argv, "--model", model)
		}
		if text := arg("text"); text != "" {
			argv = append(argv, "--text", text)
		}
		result := runResult("start", argv...)
		text, isError := answerText("start", result), result.Code != 0
		if isError || !notify {
			return text, isError
		}
		// The daemon may have picked the codename, so the pair is armed
		// against the name it answered with rather than the one requested.
		session := result.Fields["session"]
		if session == "" {
			return text + " notify=failed reason=the start answer names no session", false
		}
		armed, armFailed := run("notify", "--as", as, "--session", session)
		if armFailed {
			// The pane is live and the caller keeps its name; only the watch
			// is missing, so this is an answer, not an error.
			return text + " notify=failed reason=" + singleLine(armed), false
		}
		return text + " " + armed, false
	case "subscribe":
		target := arg("session")
		if target == "" {
			return "subscribe: session is required", true
		}
		if as == "" {
			return "subscribe: " + noSubscriber, true
		}
		return run("notify", "--as", as, "--session", target)
	case "unsubscribe":
		target := arg("session")
		if target == "" {
			return "unsubscribe: session is required", true
		}
		if as == "" {
			return "unsubscribe: this MCP server has no subscriber; start it with --as NAME", true
		}
		return run("unnotify", "--as", as, "--session", target)
	case "subscriptions":
		text, isError := run("notifications")
		if text == "" && !isError {
			text = "no subscriptions"
		}
		return text, isError
	case "snapshot":
		target := arg("session")
		if target == "" {
			return "snapshot: session is required", true
		}
		argv := []string{}
		if raw, ok := args["at"]; ok && raw != nil {
			seconds := 0.0
			valid := false
			switch value := raw.(type) {
			case float64:
				seconds, valid = value, true
			case string:
				if parsed, err := strconv.ParseFloat(strings.TrimSpace(value), 64); err == nil {
					seconds, valid = parsed, true
				}
			}
			if !valid || seconds < 0 {
				return "snapshot: at must be a number of seconds (0 or more)", true
			}
			argv = append(argv, "--at", strconv.FormatFloat(seconds, 'f', -1, 64))
		}
		argv = append(argv, target)
		return run("snapshot", argv...)
	case "send":
		target := arg("session")
		text := arg("text")
		if target == "" || text == "" {
			return "send: session and text are required", true
		}
		switch arg("mode") {
		case "", "now":
			return run("send", target, text)
		case "queue":
			return run("send", "--queue", target, text)
		case "force":
			return run("send", "--force", target, text)
		}
		return "send: mode must be \"now\", \"queue\" or \"force\"", true
	}
	return "unknown tool: " + name, true
}
