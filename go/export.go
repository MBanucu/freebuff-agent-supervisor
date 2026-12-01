package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// The ported path of `export`: the renderer in src/89-export.sh runs python3,
// and this is the same document without it. `--format md`, `--format txt` and
// `--raw` are not ported: those argv shapes are delegated to the artifact, so
// the spike measures the python-backed path the issue names and nothing else.

// roles is the vendor variant -> role map. An unknown variant stays `unknown`
// and the message is kept whole under `raw`.
var roles = map[string]string{
	"user":      "user",
	"ai":        "assistant",
	"assistant": "assistant",
	"error":     "error",
}

// Message is normalise_message's output. The field order is the dict order the
// python renderer writes, so a diff of the two outputs is readable.
type Message struct {
	Role      string `json:"role"`
	Variant   any    `json:"variant"`
	Timestamp any    `json:"timestamp"`
	Content   string `json:"content"`
	Blocks    []any  `json:"blocks"`
	Raw       any    `json:"raw,omitempty"`
}

type TextBlock struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

type ToolBlock struct {
	Type   string `json:"type"`
	Name   string `json:"name"`
	Input  any    `json:"input"`
	Output any    `json:"output"`
}

type ModeBlock struct {
	Type string `json:"type"`
	Mode any    `json:"mode"`
}

type JSONBlock struct {
	Type  string `json:"type"`
	Value any    `json:"value"`
}

type ChatDoc struct {
	Chat     string    `json:"chat"`
	Messages []Message `json:"messages"`
}

// isJSONExport decides whether this argv is the ported path: --format json
// without --raw (where --raw wins and the file is copied untouched) and
// without -h. Everything else goes to the artifact unchanged, and so does any
// argv carrying a selector this spike does not port: the store renderer is
// the path it measures, while --from-record and --scrollback read a cast or a
// pane the Go side has no reader for, and --strip/--lines only mean something
// with one of them.
func isJSONExport(args []string) bool {
	format := ""
	raw := false
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "-h", "--help":
			return false
		case "--raw":
			raw = true
		case "--from-record", "--scrollback", "--strip", "--lines":
			return false
		case "--format":
			if i+1 < len(args) {
				format = args[i+1]
				i++
			}
		}
	}
	return format == "json" && !raw
}

func cmdExport(args []string) int {
	var (
		name        string
		chat        string
		latest      bool
		all         bool
		raw         bool
		formatSet   bool
		format      = "md"
		out         string
		toolLinesIn = "40"
	)
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch arg {
		case "--chat":
			if i+1 >= len(args) || args[i+1] == "" {
				die("export: --chat needs a timestamp")
			}
			chat = args[i+1]
			i++
		case "--latest":
			latest = true
		case "--all":
			all = true
		case "--format":
			if i+1 >= len(args) || args[i+1] == "" {
				die("export: --format needs a value")
			}
			format = args[i+1]
			formatSet = true
			i++
		case "--out":
			if i+1 >= len(args) || args[i+1] == "" {
				die("export: --out needs a file")
			}
			out = args[i+1]
			i++
		case "--raw":
			raw = true
		case "--tool-output-lines":
			if i+1 >= len(args) || args[i+1] == "" {
				die("export: --tool-output-lines needs a number")
			}
			toolLinesIn = args[i+1]
			i++
		default:
			if strings.HasPrefix(arg, "-") {
				die("export: unknown option: " + arg)
			}
			if name != "" {
				die("export: one NAME")
			}
			name = arg
		}
	}

	// The same refusals, in the same order and with the same words, as the
	// bash command: a caller scripting the json path sees one contract.
	if name == "" {
		die("export: NAME is required")
	}
	if !validName(name) {
		die("export: invalid name")
	}
	if !isNum(toolLinesIn) {
		die("export: --tool-output-lines must be a number")
	}
	// The value is validated and then not used: the json document carries
	// tool output whole, and the limit only shapes the md and txt renderers,
	// which are delegated.
	switch format {
	case "md", "json", "txt":
	default:
		die("export: --format must be md, json or txt")
	}
	if raw && formatSet && format != "json" {
		die("export: --raw cannot be combined with --format md or txt")
	}
	if all && (chat != "" || latest) {
		die("export: --all cannot be combined with --chat or --latest")
	}
	if chat != "" && latest {
		die("export: --chat cannot be combined with --latest")
	}
	if raw && all {
		die("export: --raw cannot be combined with --all")
	}

	wt := filepath.Join(root, ".worktrees", name)
	if !isDir(wt) {
		return fail(4, fmt.Sprintf("export: unknown session: %s (no worktree at %s/.worktrees/%s)",
			name, root, name))
	}
	projects := filepath.Join(freebuffConfigDir(), "projects")
	if !isDir(projects) {
		return fail(5, "export: no chat store at "+projects+
			" (expected projects/<name>/chats/<timestamp>)")
	}
	chats := filepath.Join(projects, name, "chats")
	if !isDir(chats) {
		return fail(5, "export: no chat layout at "+chats+
			" (expected chat-messages.json per chat)")
	}

	var names []string
	if chat != "" {
		if strings.Contains(chat, "/") || strings.HasPrefix(chat, ".") {
			die("export: invalid chat: " + chat)
		}
		dir := filepath.Join(chats, chat)
		if !isDir(dir) {
			return fail(3, fmt.Sprintf("export: no chat %s for %s at %s", chat, name, dir))
		}
		if !isFile(filepath.Join(dir, "chat-messages.json")) {
			return fail(5, "export: chat layout missing "+dir+"/chat-messages.json")
		}
		names = []string{chat}
	} else {
		dirs := chatDirs(chats)
		if all {
			for _, d := range dirs {
				if isFile(filepath.Join(chats, d, "chat-messages.json")) {
					names = append(names, d)
				}
			}
		} else if latestName := chatLatest(chats, dirs); latestName != "" {
			names = []string{latestName}
		}
		if len(names) == 0 {
			if len(dirs) > 0 {
				return fail(5, "export: chat layout missing under "+chats+
					" (expected chat-messages.json)")
			}
			return fail(3, "export: no chat for "+name+" at "+chats)
		}
	}

	// A chat the agent is still writing can be read mid-write. Read once, and
	// on a parse failure retry briefly, so no half-written document is left:
	// the same retry the bash renderer's exit 6 drives.
	var docs [][]Message
	var readErr error
	for attempt := 1; ; attempt++ {
		docs, readErr = readChats(chats, names)
		if readErr == nil || attempt >= 5 {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if readErr != nil {
		target := out
		if target == "" {
			target = "stdout"
		}
		fmt.Fprintf(os.Stderr, "state=partial chat=%s path=%s messages=0\n",
			strings.Join(names, ","), target)
		return 6
	}

	rendered := make([]string, len(names))
	for i := range names {
		body, err := encodeIndent(docs[i])
		if err != nil {
			die("export: renderer failed (exit 1)")
		}
		rendered[i] = body + "\n"
	}
	body := ""
	if all || len(names) > 1 {
		wrapped := make([]ChatDoc, len(names))
		for i := range names {
			wrapped[i] = ChatDoc{Chat: names[i], Messages: docs[i]}
		}
		w, err := encodeIndent(wrapped)
		if err != nil {
			die("export: renderer failed (exit 1)")
		}
		body = w + "\n"
	} else {
		body = rendered[0]
	}

	data := []byte(body)
	if out != "" {
		if err := writeAtomic(out, data); err != nil {
			fmt.Fprintf(os.Stderr, "export: cannot write %s: %v\n", out, err)
			return 1
		}
	} else if _, err := os.Stdout.Write(data); err != nil {
		return 1
	}

	// The summary goes where bash sends it: stdout when a file was written,
	// stderr when the document itself is stdout.
	stream := os.Stderr
	target := "stdout"
	if out != "" {
		stream = os.Stdout
		target = out
	}
	for i, n := range names {
		fmt.Fprintf(stream, "path=%s messages=%d bytes=%d chat=%s\n",
			target, len(docs[i]), len(rendered[i]), n)
	}
	if all || len(names) > 1 {
		fmt.Fprintf(stream, "path=%s bytes=%d chats=%d\n", target, len(data), len(names))
	}
	return 0
}

// freebuffConfigDir is freebuff_config_dir: the client's config root, with the
// same overrides the client honours.
func freebuffConfigDir() string {
	if v := os.Getenv("FREEBUFF_CONFIG_DIR"); v != "" {
		return v
	}
	if v := os.Getenv("XDG_CONFIG_HOME"); v != "" {
		return filepath.Join(v, "manicode")
	}
	return filepath.Join(os.Getenv("HOME"), ".config", "manicode")
}

// chatDirs is the sorted subdirectory list of a chats directory, the set a
// `"$chats"/*/` glob gives: dot entries are not chats.
func chatDirs(chats string) []string {
	entries, err := os.ReadDir(chats)
	if err != nil {
		return nil
	}
	var dirs []string
	for _, e := range entries {
		if !e.IsDir() || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		dirs = append(dirs, e.Name())
	}
	sort.Strings(dirs)
	return dirs
}

// chatLatest is chat_latest: the largest messagesMtimeMs wins, and a chat
// without one sorts last and is broken by name, descending.
func chatLatest(chats string, dirs []string) string {
	best := ""
	var bestMtime int64 = -1
	for _, name := range dirs {
		dir := filepath.Join(chats, name)
		if !isFile(filepath.Join(dir, "chat-messages.json")) {
			continue
		}
		mtime := chatMetaMtime(dir)
		if mtime > bestMtime || (mtime == bestMtime && name > best) {
			best, bestMtime = name, mtime
		}
	}
	return best
}

// chatMetaMtime is chat_meta_mtime: chat-meta.json's messagesMtimeMs, 0 when
// the file or the key is missing.
func chatMetaMtime(dir string) int64 {
	raw, err := os.ReadFile(filepath.Join(dir, "chat-meta.json"))
	if err != nil {
		return 0
	}
	value := scrapeNumber(string(raw), `"messagesMtimeMs"`)
	if !isNum(value) {
		return 0
	}
	n, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		return 0
	}
	return n
}

// scrapeNumber is the sed the bash helpers use: the digits after the first
// occurrence of key, past any whitespace and a colon.
func scrapeNumber(text, key string) string {
	i := strings.Index(text, key)
	if i < 0 {
		return ""
	}
	rest := text[i+len(key):]
	rest = strings.TrimLeft(rest, " \t\r\n")
	if !strings.HasPrefix(rest, ":") {
		return ""
	}
	rest = strings.TrimLeft(rest[len(":"):], " \t\r\n")
	j := 0
	for j < len(rest) && (rest[j] >= '0' && rest[j] <= '9' || rest[j] == '.') {
		j++
	}
	if j == 0 {
		return ""
	}
	return rest[:j]
}

// readChats reads and normalises every chat, all of them or none: a parse
// failure is the exit 6 the caller retries, never a partial document.
func readChats(chats string, names []string) ([][]Message, error) {
	docs := make([][]Message, len(names))
	for i, name := range names {
		raw, err := os.ReadFile(filepath.Join(chats, name, "chat-messages.json"))
		if err != nil {
			return nil, err
		}
		if !utf8.Valid(raw) {
			return nil, errors.New("not UTF-8")
		}
		doc, err := decodeJSON(raw)
		if err != nil {
			return nil, err
		}
		msgs, err := normaliseDocument(doc)
		if err != nil {
			return nil, err
		}
		docs[i] = msgs
	}
	return docs, nil
}

// decodeJSON is json.loads with numbers kept as their literal text, so an
// integer re-renders the way python's json writes it.
func decodeJSON(raw []byte) (any, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var doc any
	if err := dec.Decode(&doc); err != nil {
		return nil, err
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return nil, errors.New("trailing data")
	}
	return doc, nil
}

func normaliseDocument(doc any) ([]Message, error) {
	var list []any
	switch d := doc.(type) {
	case []any:
		list = d
	case map[string]any:
		if msgs, ok := d["messages"].([]any); ok {
			list = msgs
		} else {
			return nil, errors.New("not a message array")
		}
	default:
		return nil, errors.New("not a message array")
	}
	out := make([]Message, len(list))
	for i, v := range list {
		out[i] = normaliseMessage(v)
	}
	return out, nil
}

func normaliseMessage(v any) Message {
	m, ok := v.(map[string]any)
	if !ok {
		return Message{
			Role:   "unknown",
			Blocks: []any{JSONBlock{Type: "json", Value: v}},
		}
	}
	variant := m["variant"]
	role := "unknown"
	if s, ok := variant.(string); ok {
		if mapped, ok := roles[s]; ok {
			role = mapped
		}
	}
	content := pyStr(m["content"])
	var blocks []any
	if raw, ok := m["blocks"].([]any); ok {
		for _, b := range raw {
			blocks = append(blocks, normaliseBlock(b))
		}
	}
	if len(blocks) == 0 && content != "" {
		blocks = []any{TextBlock{Type: "text", Text: content}}
	}
	if blocks == nil {
		blocks = []any{}
	}
	out := Message{
		Role:      role,
		Variant:   variant,
		Timestamp: m["timestamp"],
		Content:   content,
		Blocks:    blocks,
	}
	if role == "unknown" {
		// A newer vendor shape stays visible to the caller instead of
		// silently becoming empty prose.
		out.Raw = m
	}
	return out
}

func normaliseBlock(v any) any {
	m, ok := v.(map[string]any)
	if !ok {
		return JSONBlock{Type: "json", Value: v}
	}
	kind, _ := m["type"].(string)
	switch kind {
	case "text":
		text, _ := m["content"].(string)
		return TextBlock{Type: "text", Text: text}
	case "tool":
		name := ""
		if s, ok := m["toolName"].(string); ok && s != "" {
			name = s
		} else if s, ok := m["toolCallId"].(string); ok && s != "" {
			name = s
		} else {
			name = "tool"
		}
		return ToolBlock{Type: "tool", Name: name, Input: m["input"], Output: m["output"]}
	case "mode-divider":
		return ModeBlock{Type: "mode-divider", Mode: m["mode"]}
	}
	// ask-user and any later vendor block: kept whole rather than dropped.
	return JSONBlock{Type: "json", Value: v}
}

// pyStr is the `str(content)` the python renderer applies to a non-string
// content: a string is itself, None is empty, and a scalar reads the way repr
// would. A list or an object is rendered as JSON instead of python's repr,
// which the spike notes as a known difference.
func pyStr(v any) string {
	switch t := v.(type) {
	case nil:
		return ""
	case string:
		return t
	case bool:
		if t {
			return "True"
		}
		return "False"
	case json.Number:
		return t.String()
	case float64:
		return strconv.FormatFloat(t, 'g', -1, 64)
	}
	if encoded, err := json.Marshal(v); err == nil {
		return string(encoded)
	}
	return ""
}

// writeAtomic is write_atomically: a temp file beside the target, mode 0600,
// renamed into place, so a reader never sees half a document.
func writeAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	if dir == "" {
		dir = "."
	}
	tmp := filepath.Join(dir, "."+filepath.Base(path)+".tmp."+strconv.Itoa(os.Getpid()))
	fd, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := fd.Write(data); err != nil {
		fd.Close()
		os.Remove(tmp)
		return err
	}
	if err := fd.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}
