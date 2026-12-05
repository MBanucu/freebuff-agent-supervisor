package main

import (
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
