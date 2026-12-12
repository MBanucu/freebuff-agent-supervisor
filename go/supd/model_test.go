package main

import (
	"encoding/json"
	"freebuff-agent-supervisor/go/internal/wire"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestModelPickerFrame reads the picker frame captured live from Freebuff
// 0.2.38 and checks the row the driver would follow.
func TestModelPickerFrame(t *testing.T) {
	raw, err := os.ReadFile("testdata/model-picker.txt")
	if err != nil {
		t.Fatal(err)
	}
	if !pickerOpen(string(raw)) {
		t.Fatal("the recorded picker frame was not recognized")
	}
	if got := pickerSelectedName(string(raw)); got != "DeepSeek V4.1 Flash Fast" {
		t.Fatalf("selected = %q, want DeepSeek V4.1 Flash Fast", got)
	}
	names := strings.Join(pickerEntryNames(string(raw)), "|")
	if !strings.Contains(names, "DeepSeek V4.1 Flash Fast") {
		t.Fatalf("entries = %q", names)
	}
	if !modelNameMatches("DeepSeek V4.1 Flash Fast 10/17", "DeepSeek V4.1 Flash Fast") {
		t.Fatal("a dated row did not match its name")
	}
	if modelNameMatches("DeepSeek V4.1 Flash", "DeepSeek V4.1 Flash Fast") {
		t.Fatal("a shorter model matched a longer request")
	}
}

// TestStartChoosesTheModelThePaneIsNotOn is #599's roundtrip: the pane starts
// on one model, the fake picker moves on Down, Enter is pressed on the wanted
// row, the answer and the pane name the selected model, and the global key the
// picker wrote is put back.
func TestStartChoosesTheModelThePaneIsNotOn(t *testing.T) {
	sb := newSandbox(t)
	cfg := filepath.Join(sb.root, "client-config")
	if err := os.Mkdir(cfg, 0o700); err != nil {
		t.Fatal(err)
	}
	settings := `{"mode":"DEFAULT","freebuffModelKey":"m-old"}`
	if err := os.WriteFile(filepath.Join(cfg, "settings.json"), []byte(settings), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)

	pane := filepath.Join(sb.tmuxDir, "pane")
	fakeModelPane(pane, "DeepSeek V4.1 Flash Fast")
	t.Setenv("FAKE_TMUX_PANE_FILE", pane)
	t.Setenv("FAKE_TMUX_PICKER_MODELS",
		"DeepSeek V4.1 Flash Fast\nDeepSeek V4.1 Flash Efficient")
	t.Setenv("FAKE_TMUX_PICKER_KEY", "m-picked")

	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "chosen-work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("start", "chooser", "--dir", dir,
		"--model", "DeepSeek V4.1 Flash Efficient")
	if code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "model=DeepSeek V4.1 Flash Efficient") {
		t.Fatalf("start answered %q", out)
	}
	raw, err := os.ReadFile(pane)
	if err != nil {
		t.Fatal(err)
	}
	if got := paneModel(string(raw)); got != "DeepSeek V4.1 Flash Efficient" {
		t.Fatalf("pane model = %q", got)
	}
	keys, err := os.ReadFile(filepath.Join(sb.tmuxDir, "keys"))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"/model", "C-m", "Down", "Enter"} {
		if !strings.Contains(string(keys), "\t"+want+"\n") {
			t.Fatalf("keys = %q, missing %s", keys, want)
		}
	}
	restored, err := os.ReadFile(filepath.Join(cfg, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(restored), `"freebuffModelKey": "m-old"`) {
		t.Fatalf("the client's key was not put back: %s", restored)
	}
}

// TestStartChoosesTheDefaultModel is the reported case: no --model, the pane
// inherited the client's other global choice, and the launch must still land on
// the daemon's default instead of only recording it.
func TestStartChoosesTheDefaultModel(t *testing.T) {
	sb := newSandbox(t)
	cfg := filepath.Join(sb.root, "client-config")
	if err := os.Mkdir(cfg, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cfg, "settings.json"),
		[]byte(`{"mode":"DEFAULT","freebuffModelKey":"m-other"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)

	pane := filepath.Join(sb.tmuxDir, "pane")
	fakeModelPane(pane, "DeepSeek V4.1 Flash Efficient")
	t.Setenv("FAKE_TMUX_PANE_FILE", pane)
	t.Setenv("FAKE_TMUX_PICKER_MODELS",
		"DeepSeek V4.1 Flash Fast\nDeepSeek V4.1 Flash Efficient")
	t.Setenv("FAKE_TMUX_PICKER_KEY", "m-picked")

	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "default-work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("start", "defaulter", "--dir", dir)
	if code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "model="+defaultModel) {
		t.Fatalf("start answered %q, want model=%s", out, defaultModel)
	}
	raw, err := os.ReadFile(pane)
	if err != nil {
		t.Fatal(err)
	}
	if got := paneModel(string(raw)); got != defaultModel {
		t.Fatalf("pane model = %q, want %q", got, defaultModel)
	}
}

// TestStartWithACatalogKeySelectsThePickerRow is #673's acceptance: the caller
// names the catalog key, the picker draws that row under a different label, and
// the launch still lands on it instead of searching for the key as a name.
func TestStartWithACatalogKeySelectsThePickerRow(t *testing.T) {
	sb := newSandbox(t)
	cfg := filepath.Join(sb.root, "client-config")
	if err := os.Mkdir(cfg, 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	if err := os.WriteFile(filepath.Join(cfg, "settings.json"),
		[]byte(`{"mode":"DEFAULT","freebuffModelKey":"m-old"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"rows":[
			{"key":"m-fast","displayName":"DeepSeek V4.1 Flash Fast"},
			{"key":"m-eff","displayName":"DeepSeek V4.1 Flash Efficient"}
		]}`))
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL)

	pane := filepath.Join(sb.tmuxDir, "pane")
	fakeModelPane(pane, "DeepSeek V4.1 Flash Fast")
	t.Setenv("FAKE_TMUX_PANE_FILE", pane)
	t.Setenv("FAKE_TMUX_PICKER_MODELS",
		"DeepSeek V4.1 Flash Fast 10/17\nDeepSeek V4.1 Flash Efficient 10/17")
	t.Setenv("FAKE_TMUX_PICKER_KEY", "m-picked")

	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "keyed-work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("start", "keyed", "--dir", dir, "--model-key", "m-eff")
	if code != 0 {
		t.Fatalf("start --model-key: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "model=DeepSeek V4.1 Flash Efficient") {
		t.Fatalf("start answered %q, want the key's display name", out)
	}
	raw, err := os.ReadFile(pane)
	if err != nil {
		t.Fatal(err)
	}
	if got := paneModel(string(raw)); got != "DeepSeek V4.1 Flash Efficient 10/17" {
		t.Fatalf("pane model = %q, want the row the key names", got)
	}
	restored, err := os.ReadFile(filepath.Join(cfg, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(restored), `"freebuffModelKey": "m-old"`) {
		t.Fatalf("the client's key was not put back: %s", restored)
	}
}

// TestStartUnknownModelKeyIsRefusedBeforeTmux is #673's other half: a key the
// catalog does not hold is refused in one sentence before any pane or row
// exists, not searched for in the picker.
func TestStartUnknownModelKeyIsRefusedBeforeTmux(t *testing.T) {
	sb := newSandbox(t)
	cfg := filepath.Join(sb.root, "client-config")
	if err := os.Mkdir(cfg, 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"rows":[{"key":"m-fast","displayName":"DeepSeek V4.1 Flash Fast"}]}`))
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL)

	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "ghost-work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	_, errOut, code := sb.run("start", "ghosted", "--dir", dir, "--model-key", "m-ghost")
	if code != 1 {
		t.Fatalf("start with an unknown key: code=%d stderr=%s, want 1", code, errOut)
	}
	for _, want := range []string{`"m-ghost"`, "no catalog row", "Nothing was created"} {
		if !strings.Contains(errOut, want) {
			t.Fatalf("the refusal is missing %q: %s", want, errOut)
		}
	}
	if launches := sb.launches(); len(launches) != 0 {
		t.Fatalf("an unknown key spent a pane: %+v", launches)
	}
	if sb.haveSession("fb-ghosted") {
		t.Fatal("an unknown key created a tmux session")
	}
	raw, errOut, code := sb.run("sessions", "--json")
	if code != 0 {
		t.Fatalf("sessions --json: code=%d stderr=%s", code, errOut)
	}
	var doc wire.SessionsDoc
	if err := json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatalf("sessions --json: %v\n%s", err, raw)
	}
	if len(doc.Sessions) != 0 {
		t.Fatalf("an unknown key wrote a row: %+v", doc.Sessions)
	}
}
