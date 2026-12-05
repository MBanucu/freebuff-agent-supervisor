package main

// Choosing the model a launch runs (#599). The client has no --model flag;
// its picker is the only switch. The picker writes the selected row's key into
// the one global settings.json, so a launch snapshots the key, drives `/model`
// with the picker's own keys, reads the model back off the status line, and
// restores the key it found (#134).

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

const (
	pickerPoll  = 150 * time.Millisecond
	pickerWait  = 15 * time.Second
	pickerSteps = 80
	// The client persists the chosen key a beat after the status line
	// changes; restoring before that is written over (#134).
	pickerSettle = 1500 * time.Millisecond
)

// ensureModel makes the pane run WANT. It is a no-op when the pane already
// names it, and when the pane shows no model line at all (a client that has
// not drawn its status yet, or a test pane): then there is nothing to verify
// against and the launch is left as the client started it.
func (d *daemon) ensureModel(tmuxName, want string) error {
	if want == "" {
		return nil
	}
	text := paneText(d.tmux, tmuxName)
	// A picker is only driven from a resting composer: a released dialog, a
	// busy turn or a test pane is not a place to spend keystrokes.
	if paneModel(text) == "" || paneStateOf(text) != stateComposer {
		return nil
	}
	current := paneModel(text)
	if modelNameMatches(current, want) {
		return nil
	}
	snap, err := snapshotModelKey()
	if err != nil {
		return fmt.Errorf("cannot read the client's model key, so nothing was switched: %v", err)
	}
	if err := d.drivePicker(tmuxName, want); err != nil {
		return err
	}
	if err := restoreModelKey(snap); err != nil {
		d.log("supd: model name=%s want=%s key-restore=failed err=%v", tmuxName, want, err)
		return fmt.Errorf("the model was chosen, but the client's key could not be put back: %v", err)
	}
	return nil
}

// drivePicker opens /model and walks the picker until WANT is the selected
// row, then presses Enter. Every press is followed by a capture, so a list
// that scrolls is followed rather than counted.
func (d *daemon) drivePicker(tmuxName, want string) error {
	key := func(k string) {
		exec.Command(d.tmux, "send-keys", "-t", tmuxName, k).Run()
	}
	sendLiteral := func(s string) {
		exec.Command(d.tmux, "send-keys", "-t", tmuxName, "-l", s).Run()
	}

	sendLiteral("/model")
	time.Sleep(pickerPoll)
	key("C-m")

	frame, err := d.waitPicker(tmuxName)
	if err != nil {
		return err
	}
	if modelNameMatches(pickerSelectedName(frame), want) {
		key("Enter")
	} else {
		found := false
		for _, direction := range []string{"Down", "Up"} {
			previous := ""
			for step := 0; step < pickerSteps; step++ {
				before := pickerSelectedName(frame)
				key(direction)
				time.Sleep(pickerPoll)
				frame = paneText(d.tmux, tmuxName)
				if modelNameMatches(pickerSelectedName(frame), want) {
					found = true
					break
				}
				// The marker not moving means this end of the list is
				// reached; walk back the other way once.
				if before == pickerSelectedName(frame) && before == previous {
					break
				}
				previous = before
			}
			if found {
				break
			}
		}
		if !found {
			key("Escape")
			entries := strings.Join(pickerEntryNames(frame), ", ")
			if entries == "" {
				entries = "none"
			}
			return fmt.Errorf("no picker row matches %q (the list showed: %s)", want, entries)
		}
		key("Enter")
	}

	// The status line is the evidence, not the key press: the composer can
	// come back a frame before the model name changes.
	deadline := time.Now().Add(pickerWait)
	got := ""
	for {
		got = paneModel(paneText(d.tmux, tmuxName))
		if got != "" && modelNameMatches(got, want) {
			time.Sleep(pickerSettle)
			return nil
		}
		if !time.Now().Before(deadline) {
			return fmt.Errorf("the picker selected %q, not %q", got, want)
		}
		time.Sleep(pickerPoll)
	}
}

func (d *daemon) waitPicker(tmuxName string) (string, error) {
	deadline := time.Now().Add(pickerWait)
	for {
		text := paneText(d.tmux, tmuxName)
		if pickerOpen(text) {
			return text, nil
		}
		if !time.Now().Before(deadline) {
			return text, fmt.Errorf("/model did not open the picker within %s", pickerWait)
		}
		time.Sleep(pickerPoll)
	}
}

func pickerOpen(text string) bool {
	return strings.Contains(text, "choose model") && strings.Contains(text, "Enter select")
}

// pickerSelectedName is the name on the row carrying the picker's `›` marker.
func pickerSelectedName(text string) string {
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(strings.Trim(strings.TrimSpace(line), "│"))
		if !strings.HasPrefix(line, "›") {
			continue
		}
		return pickerName(strings.TrimSpace(strings.TrimPrefix(line, "›")))
	}
	return ""
}

func pickerName(line string) string {
	name, _, _ := strings.Cut(line, " • ")
	return strings.TrimSpace(strings.Trim(name, "│"))
}

// pickerEntryNames reads the rows the frame drew, for the refusal sentence.
func pickerEntryNames(text string) []string {
	var names []string
	for _, line := range strings.Split(text, "\n") {
		raw := strings.TrimSpace(line)
		if !strings.HasPrefix(raw, "│") {
			continue
		}
		body := strings.TrimSpace(strings.Trim(strings.TrimSpace(raw), "│"))
		body = strings.TrimSpace(strings.TrimPrefix(body, "›"))
		if body == "" || !strings.Contains(body, " • ") {
			continue
		}
		if strings.Contains(body, "May use data") || strings.Contains(body, "Recommended") {
			continue
		}
		if name := pickerName(body); name != "" {
			names = append(names, name)
		}
	}
	return names
}

// modelNameMatches compares a picker row with the requested name. A row can
// carry a suffix after the name (`10/17`), so the requested name is a prefix
// at a word boundary.
func modelNameMatches(row, want string) bool {
	row, want = normalizeModelName(row), normalizeModelName(want)
	if row == "" || want == "" {
		return false
	}
	return row == want || strings.HasPrefix(row, want+" ")
}

func normalizeModelName(v string) string {
	return strings.Join(strings.Fields(strings.ToLower(v)), " ")
}

// settingsPath is the client's one settings file. A launch can be given its
// own config dir through FREEBUFF_CONFIG_DIR, which is also how a test keeps
// the real one untouched.
func clientConfigDir() string {
	if dir := os.Getenv("FREEBUFF_CONFIG_DIR"); dir != "" {
		return dir
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, ".config", "manicode")
}

func settingsPath() string {
	dir := clientConfigDir()
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, "settings.json")
}

type modelKeySnapshot struct {
	path  string
	key   string
	had   bool
	valid bool
}

// snapshotModelKey reads the key the picker is about to move. A settings file
// that cannot be read or parsed refuses the switch, because a launch that
// cannot put the key back must not move it.
func snapshotModelKey() (modelKeySnapshot, error) {
	path := settingsPath()
	snap := modelKeySnapshot{path: path}
	if path == "" {
		return snap, fmt.Errorf("no home directory for the client's settings")
	}
	raw, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return snap, nil
	}
	if err != nil {
		return snap, err
	}
	var doc map[string]json.RawMessage
	if err := json.Unmarshal(raw, &doc); err != nil {
		return snap, err
	}
	snap.valid = true
	if value, ok := doc["freebuffModelKey"]; ok {
		var key string
		if err := json.Unmarshal(value, &key); err != nil {
			return snap, err
		}
		snap.key, snap.had = key, true
	}
	return snap, nil
}

func restoreModelKey(snap modelKeySnapshot) error {
	if !snap.valid {
		return nil
	}
	raw, err := os.ReadFile(snap.path)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	doc := map[string]json.RawMessage{}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &doc); err != nil {
			return err
		}
	}
	if snap.had {
		value, err := json.Marshal(snap.key)
		if err != nil {
			return err
		}
		doc["freebuffModelKey"] = value
	} else {
		delete(doc, "freebuffModelKey")
	}
	body, err := json.MarshalIndent(doc, "", "  ")
	if err != nil {
		return err
	}
	body = append(body, '\n')
	tmp := snap.path + ".supd.tmp"
	if err := os.WriteFile(tmp, body, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, snap.path)
}
