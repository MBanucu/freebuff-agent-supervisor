package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

// Typing into a session. The caller supplies the text; this file waits until
// the client's composer is on screen, pastes the string as one bracketed
// paste, presses Enter, and reads the pane once for a vendor refusal. It
// composes nothing: no prefix, no task, no template (#602).

const composerPoll = 250 * time.Millisecond

// waitComposer polls the pane until the client shows its input composer, and
// returns its last capture when the deadline passes instead of typing into a
// client that is not taking input.
func (d *daemon) waitComposer(tmuxName string) (string, error) {
	wait := readyWait()
	deadline := time.Now().Add(wait)
	for {
		text := paneText(d.tmux, tmuxName)
		if composerReady(text) {
			return text, nil
		}
		if !time.Now().Before(deadline) {
			last := strings.TrimSpace(text)
			if len(last) > 400 {
				last = last[len(last)-400:]
			}
			return text, fmt.Errorf(
				"ready-timeout: the composer did not appear within %s; last pane lines: %q",
				wait, last)
		}
		time.Sleep(composerPoll)
	}
}

func readyWait() time.Duration {
	if v := os.Getenv("SUPD_READY_TIMEOUT_MS"); v != "" {
		if ms, err := strconv.Atoi(v); err == nil && ms > 0 {
			return time.Duration(ms) * time.Millisecond
		}
	}
	return 90 * time.Second
}

// composerReady recognizes the client at rest. The marker is the composer's
// placeholder, not a sentence the agent might print.
func composerReady(text string) bool {
	for _, marker := range []string{
		"Enter a coding task",
		"Type your message",
	} {
		if strings.Contains(text, marker) {
			return true
		}
	}
	return false
}

func paneText(tmux, tmuxName string) string {
	out, err := exec.Command(tmux, "capture-pane", "-p", "-t", tmuxName).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

// pasteExact hands the bytes to tmux through a buffer and pastes it with
// bracketed paste, so newlines, quotes and leading dashes arrive unchanged.
func pasteExact(tmux, tmuxName, text string) error {
	buf := "supd-" + tmuxName
	load := exec.Command(tmux, "load-buffer", "-b", buf, "-")
	load.Stdin = strings.NewReader(text)
	if out, err := load.CombinedOutput(); err != nil {
		return fmt.Errorf("tmux load-buffer failed: %v: %s", err, strings.TrimSpace(string(out)))
	}
	if out, err := exec.Command(tmux, "paste-buffer", "-d", "-p", "-b", buf,
		"-t", tmuxName).CombinedOutput(); err != nil {
		return fmt.Errorf("tmux paste-buffer failed: %v: %s", err, strings.TrimSpace(string(out)))
	}
	if out, err := exec.Command(tmux, "send-keys", "-t", tmuxName, "Enter").CombinedOutput(); err != nil {
		return fmt.Errorf("tmux send-keys failed: %v: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// deliver waits, types and looks once for a refusal. dropOnTimeout is for a
// start: a pane that never accepted text leaves no session behind, while a
// refused one keeps its row so `status` can explain it.
func (d *daemon) deliver(verb, name, tmuxName, text string, dropOnTimeout bool) ([]string, []string, int) {
	if _, err := d.waitComposer(tmuxName); err != nil {
		// A start that never typed anything leaves no pane behind (#600).
		// A send is a message to a session that already exists — an adopted
		// one, or a session whose client is slow to draw — so a timeout
		// reports itself and the pane keeps running (#642).
		if dropOnTimeout {
			exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
			d.store.drop(name)
			d.store.save()
		}
		d.recordRefusal(name, err.Error())
		return nil, []string{verb + ": " + err.Error()}, 1
	}
	if err := pasteExact(d.tmux, tmuxName, text); err != nil {
		d.recordRefusal(name, err.Error())
		return nil, []string{verb + ": " + err.Error()}, 1
	}
	// One look, after the client has had a chance to answer. A refusal is a
	// sentence on the pane, not a guess about the agent's intent.
	time.Sleep(200 * time.Millisecond)
	if sentence := refusalInPane(paneText(d.tmux, tmuxName)); sentence != "" {
		d.recordRefusal(name, sentence)
		if sess, ok := d.store.get(name); ok {
			sess.State = "refused"
			d.store.save()
		}
		d.journal.append(name, "", "refused", sentence)
		exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
		return nil, []string{verb + ": refused: " + sentence}, 1
	}
	d.clearRefusal(name)
	return nil, nil, 0
}

func refusalInPane(text string) string {
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		lower := strings.ToLower(line)
		for _, marker := range []string{
			"concurrent-session limit",
			"prompt_policy_refused",
			"driven by another agent",
			"scripted or automated",
			"hours limit",
			"usage limit reached",
		} {
			if strings.Contains(lower, marker) {
				return line
			}
		}
	}
	return ""
}

// sendJSON is `send --json`'s one object: the session it typed into, whether
// the text was sent, whether a refusal stopped it and that sentence (#603).
type sendJSON struct {
	Session string `json:"session"`
	Sent    bool   `json:"sent"`
	Refused bool   `json:"refused"`
	Reason  string `json:"reason"`
}

// cmdSend types the one TEXT argument into a live session, unchanged. --json
// before NAME answers one object instead of the `sent=yes` line; it goes
// first so a TEXT can never be mistaken for it.
func (d *daemon) cmdSend(args []string) ([]string, []string, int) {
	jsonOut := false
	if len(args) > 0 && args[0] == "--json" {
		jsonOut = true
		args = args[1:]
	}
	if len(args) == 0 {
		return nil, []string{"send: NAME and TEXT are required"}, 2
	}
	if len(args) < 2 {
		return nil, []string{"send: TEXT is required"}, 2
	}
	if len(args) > 2 {
		return nil, []string{"send: one TEXT argument (quote text with spaces)"}, 2
	}
	name, text := args[0], args[1]
	if !validName(name) {
		return nil, []string{"send: invalid name"}, 2
	}
	answer := func(sent, refused bool, reason string) []string {
		body, err := json.Marshal(sendJSON{Session: name, Sent: sent, Refused: refused, Reason: reason})
		if err != nil {
			return nil
		}
		return []string{string(body)}
	}
	refuse := func(code int, reason string, refused bool) ([]string, []string, int) {
		if jsonOut {
			return answer(false, refused, reason), nil, code
		}
		return nil, []string{"send: " + reason}, code
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	sess, ok := d.store.get(name)
	if !ok {
		return refuse(1, "unknown session: "+name, false)
	}
	if !execOK(d.tmux, "has-session", "-t", sess.Tmux) {
		return refuse(1, "session is not live: "+name, false)
	}
	if _, errLines, code := d.deliver("send", name, sess.Tmux, text, false); code != 0 {
		if jsonOut {
			reason, refused := "", false
			if d.refusal != nil && d.refusal.Session == name {
				reason, refused = d.refusal.Sentence, true
			}
			return answer(false, refused, reason), nil, code
		}
		return nil, errLines, code
	}
	d.journal.append(name, "", "sent", "")
	if jsonOut {
		return answer(true, false, ""), nil, 0
	}
	return []string{"sent=yes session=" + name}, nil, 0
}
