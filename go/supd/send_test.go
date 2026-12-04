package main

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type typedRecord struct {
	Session string `json:"session"`
	Text    string `json:"text"`
}

// typedTexts reads what the fake tmux was asked to paste, decoded back to the
// bytes the caller gave supd.
func typedTexts(t *testing.T, sb *sandbox) []typedRecord {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, "typed"))
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		t.Fatal(err)
	}
	var out []typedRecord
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		if line == "" {
			continue
		}
		var rec typedRecord
		if err := json.Unmarshal([]byte(line), &rec); err != nil {
			t.Fatalf("typed record %q: %v", line, err)
		}
		text, err := base64.StdEncoding.DecodeString(rec.Text)
		if err != nil {
			t.Fatalf("typed text: %v", err)
		}
		out = append(out, typedRecord{Session: rec.Session, Text: string(text)})
	}
	return out
}

func TestStartPassesTextUnchanged(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1",
		"--text", "say Hello World")
	if code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "sent=yes") {
		t.Fatalf("start did not report the text as sent: %s", out)
	}
	typed := typedTexts(t, sb)
	if len(typed) != 1 || typed[0].Text != "say Hello World" || typed[0].Session != "fb-hello" {
		t.Fatalf("typed = %#v, want one paste of `say Hello World` to fb-hello", typed)
	}
	keys, err := os.ReadFile(filepath.Join(sb.tmuxDir, "keys"))
	if err != nil || !strings.Contains(string(keys), "fb-hello\tEnter") {
		t.Fatalf("no Enter after the paste: keys=%q err=%v", keys, err)
	}
}

func TestSendPassesExactBytes(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	text := "line 1\nline '2'\n\t--dash and \"quotes\"\n"
	out, errOut, code := sb.run("send", "hello", text)
	if code != 0 {
		t.Fatalf("send: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "sent=yes") {
		t.Fatalf("send did not report sent: %s", out)
	}
	typed := typedTexts(t, sb)
	if len(typed) != 1 || typed[0].Text != text {
		t.Fatalf("typed = %#v, want the exact string", typed)
	}
}

// TestSendJSONAnswersOneObject is #603's send object: one JSON line naming
// the session and the outcome, not the `sent=yes` line.
func TestSendJSONAnswersOneObject(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	out, errOut, code := sb.run("send", "--json", "hello", "steer the turn")
	if code != 0 {
		t.Fatalf("send --json: code=%d stderr=%s", code, errOut)
	}
	var doc sendJSON
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &doc); err != nil {
		t.Fatalf("send --json answered %q: %v", out, err)
	}
	if doc.Session != "hello" || !doc.Sent || doc.Refused || doc.Reason != "" {
		t.Fatalf("send --json answered %+v", doc)
	}
	if typed := typedTexts(t, sb); len(typed) != 1 || typed[0].Text != "steer the turn" {
		t.Fatalf("typed = %#v, want the exact string", typed)
	}
}

// TestSendRefusalIsRecorded is #603's refusal: the vendor's sentence is the
// object's reason, the pane is stopped and status carries the sentence.
func TestSendRefusalIsRecorded(t *testing.T) {
	sb := newSandbox(t)
	t.Setenv("FAKE_TMUX_REFUSE", "usage limit reached: try again later")
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	out, _, code := sb.run("send", "--json", "hello", "steer the turn")
	if code != 1 {
		t.Fatalf("a refused send: code=%d, want 1 (stdout=%s)", code, out)
	}
	var doc sendJSON
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &doc); err != nil {
		t.Fatalf("send --json answered %q: %v", out, err)
	}
	if doc.Sent || !doc.Refused || !strings.Contains(doc.Reason, "usage limit reached") {
		t.Fatalf("the refusal object reads %+v", doc)
	}
	if sb.haveSession("fb-hello") {
		t.Fatal("a refused send left its pane behind")
	}
	if got := sb.status(); got.Refusal == nil || got.Refusal.Session != "hello" ||
		!strings.Contains(got.Refusal.Sentence, "usage limit reached") {
		t.Fatalf("the refusal is not recorded: %+v", got.Refusal)
	}
}

// TestSendRefusesAMissingPane is #603's acceptance: a name the store does not
// hold is `unknown session`, and a stopped session is refused before typing.
func TestSendRefusesAMissingPane(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	_, errOut, code := sb.run("send", "ghost", "hello")
	if code != 1 || !strings.Contains(errOut, "unknown session") {
		t.Fatalf("send ghost: code=%d stderr=%s, want unknown session", code, errOut)
	}
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("stop", "hello"); code != 0 {
		t.Fatalf("stop: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("send", "hello", "hello"); code != 1 ||
		!strings.Contains(errOut, "not live") {
		t.Fatalf("send to a stopped session: code=%d stderr=%s, want not live", code, errOut)
	}
	if typed := typedTexts(t, sb); len(typed) != 0 {
		t.Fatalf("typed %#v into a session that is not live", typed)
	}
}

func TestStartReadyTimeoutTypesNothing(t *testing.T) {
	sb := newSandbox(t)
	t.Setenv("SUPD_READY_TIMEOUT_MS", "400")
	t.Setenv("FAKE_TMUX_NEVER_READY", "1")
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	_, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1",
		"--text", "say Hello World")
	if code != 1 {
		t.Fatalf("start: code=%d stderr=%s, want 1", code, errOut)
	}
	if !strings.Contains(errOut, "ready-timeout") {
		t.Fatalf("stderr = %q, want ready-timeout", errOut)
	}
	if typed := typedTexts(t, sb); len(typed) != 0 {
		t.Fatalf("typed %#v, want nothing", typed)
	}
	if _, _, code := sb.run("status", "hello"); code == 0 {
		t.Fatal("a timed-out start left a session row")
	}
}

// TestSendNowRefusesABusyPane is the default mode (#659): a pane that is not
// at its composer is answered immediately with the way to queue the message,
// and the pane is left alone.
func TestSendNowRefusesABusyPane(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "phone")
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "busy"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	_, errOut, code := sb.run("send", "phone", "hello")
	if code != 1 || !strings.Contains(errOut, "session is busy") || !strings.Contains(errOut, "--queue") {
		t.Fatalf("send: code=%d stderr=%s, want a busy refusal naming --queue", code, errOut)
	}
	if !sb.haveSession("fb-phone") {
		t.Fatal("a busy send killed the pane it could not type into")
	}
	if typed := typedTexts(t, sb); len(typed) != 0 {
		t.Fatalf("typed %#v, want nothing", typed)
	}
}

// TestSendForceTypesIntoABusyPane is the third choice (#661): the caller can
// insist on now even when the pane is in a turn, and the bytes are pasted
// into whatever it shows.
func TestSendForceTypesIntoABusyPane(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "phone")
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "busy"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	out, errOut, code := sb.run("send", "--json", "--force", "phone", "forced hello")
	if code != 0 {
		t.Fatalf("send --force: code=%d stderr=%s", code, errOut)
	}
	var doc sendJSON
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &doc); err != nil {
		t.Fatalf("send --json --force answered %q: %v", out, err)
	}
	if !doc.Sent || doc.Queued || doc.Refused {
		t.Fatalf("the forced object reads %+v", doc)
	}
	typed := typedTexts(t, sb)
	if len(typed) != 1 || typed[0].Session != "fb-phone" || typed[0].Text != "forced hello" {
		t.Fatalf("typed = %#v, want one forced paste into fb-phone", typed)
	}
	if !sb.haveSession("fb-phone") {
		t.Fatal("a forced send killed the pane")
	}
}

// TestQueuedSendDeliversWhenTheComposerReturns is the other mode (#659): the
// request answers at once with the queue position, the daemon keeps serving
// other verbs while the pane is busy, and the message is pasted as soon as the
// composer is back.
func TestQueuedSendDeliversWhenTheComposerReturns(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "phone")
	busy := filepath.Join(sb.tmuxDir, "busy")
	if err := os.WriteFile(busy, nil, 0o600); err != nil {
		t.Fatal(err)
	}

	out, errOut, code := sb.run("send", "--json", "--queue", "phone", "queued hello")
	if code != 0 {
		t.Fatalf("send --queue: code=%d stderr=%s", code, errOut)
	}
	var doc sendJSON
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &doc); err != nil {
		t.Fatalf("send --json --queue answered %q: %v", out, err)
	}
	if doc.Sent || !doc.Queued || doc.Refused {
		t.Fatalf("the queued object reads %+v", doc)
	}
	// The wait is off the request path: another verb answers while it runs.
	if _, errOut, code := sb.run("status"); code != 0 {
		t.Fatalf("status while a message is queued: code=%d stderr=%s", code, errOut)
	}
	if typed := typedTexts(t, sb); len(typed) != 0 {
		t.Fatalf("queued text was typed into a busy pane: %#v", typed)
	}

	if err := os.Remove(busy); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		for _, rec := range typedTexts(t, sb) {
			if rec.Session == "fb-phone" && rec.Text == "queued hello" {
				return
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("the queued text never arrived: %#v", typedTexts(t, sb))
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestRefusalStopsTheSession(t *testing.T) {
	sb := newSandbox(t)
	t.Setenv("FAKE_TMUX_REFUSE", "concurrent-session limit: 1 live session")
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "work")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	_, errOut, code := sb.run("start", "hello", "--dir", dir, "--model", "m-1",
		"--text", "say Hello World")
	if code != 1 || !strings.Contains(errOut, "refused:") {
		t.Fatalf("start: code=%d stderr=%s, want a refusal", code, errOut)
	}
	out, _, code := sb.run("status", "--json")
	if code != 0 || !strings.Contains(out, `"refused"`) {
		t.Fatalf("status = %s (code=%d), want state refused", out, code)
	}
	if sessions := tmuxSessions(filepath.Join(sb.tmuxDir, "sessions")); len(sessions) != 0 {
		t.Fatalf("pane %v survived the refusal", sessions)
	}
}
