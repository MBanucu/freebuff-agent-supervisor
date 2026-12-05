package main

// Keeping a row's directory and model true (#645). Both facts belong to the
// running session, not to the moment it was started: the directory is wherever
// the pane's process is now, and the model is whatever the client's status line
// says — a reader changes it with `/model` and nothing tells this process.
//
// The refresh is driven by the pane watcher, so it costs nothing while a pane
// is quiet: a silence event means the screen settled, which is exactly when a
// `cd` or a `/model` has finished drawing. No timer reads a pane here.

import (
	"os/exec"
	"strings"
)

// paneModel reads the client's model off its status line. The line is
// `MODEL[ • reasoning] · dir · /model to change · Chat: …`; the reasoning
// effort is not part of the model, and a line without the marker is not the
// status line.
func paneModel(text string) string {
	lines := strings.Split(text, "\n")
	for i, line := range lines {
		if !strings.Contains(line, "/model to change") {
			continue
		}
		// A narrow pane wraps the status line, and a long directory can push
		// the marker onto a row that starts with the tail of the path
		// ("4YnEAsODcO · /model to change") — a fragment, not a model (#681).
		// The block is read as one line instead: the rows above the marker,
		// back to the composer's border, joined in order.
		first := i
		for first > 0 && i-first < statusBlockRows && statusRow(lines[first-1]) {
			first--
		}
		var block []string
		for _, row := range lines[first : i+1] {
			block = append(block, strings.TrimSpace(row))
		}
		if model := statusModel(strings.Join(block, " ")); model != "" {
			return model
		}
	}
	return ""
}

// statusBlockRows bounds the walk above the `/model to change` marker: the
// model row and at most a couple of directory rows sit there.
const statusBlockRows = 4

// statusRow reports whether a row is part of the wrapped status block rather
// than its boundary: the composer, a border, the help line or a blank row.
func statusRow(line string) bool {
	row := strings.TrimSpace(line)
	if row == "" {
		return false
	}
	for _, stop := range []string{
		"╭", "╰", "│", "▄", "▀", "█", "▍",
		"Enter a coding task", "/ for commands", "← for history",
	} {
		if strings.Contains(row, stop) {
			return false
		}
	}
	return true
}

// statusModel is the model field of one status line, or nothing when the line
// is the rest of a wrapped one. The reasoning effort after `•` is not part of
// the model.
func statusModel(line string) string {
	head, _, _ := strings.Cut(line, " · ")
	head, _, _ = strings.Cut(head, " • ")
	head = strings.TrimSpace(head)
	if head == "" || strings.HasPrefix(head, "/model") || strings.Contains(head, "Chat:") {
		return ""
	}
	return head
}

// paneCwd is where the pane's foreground process is. tmux follows `cd` for us:
// the pane reports the directory it is in now, not the one it started in.
func paneCwd(tmux, tmuxName string) string {
	if tmux == "" || tmuxName == "" {
		return ""
	}
	out, err := exec.Command(tmux, "display-message", "-p", "-t", tmuxName,
		"#{pane_current_path}").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

// syncPane brings one session's row up to date from its pane and journals the
// change, so every reader — the dashboard's rows, `status`, `sessions` — sees
// it without asking for a refresh. It is a no-op when nothing changed, which is
// the common case and costs one capture.
func (d *daemon) syncPane(tmuxName string) {
	name := strings.TrimPrefix(tmuxName, "fb-")
	if name == "" || d.tmux == "" {
		return
	}
	dir := paneCwd(d.tmux, tmuxName)
	model := paneModel(paneText(d.tmux, tmuxName))

	d.mu.Lock()
	defer d.mu.Unlock()
	sess, ok := d.store.get(name)
	if !ok {
		return
	}
	var changed []string
	if dir != "" && dir != sess.Dir {
		sess.Dir = dir
		changed = append(changed, "dir="+dir)
	}
	if model != "" && model != sess.Model {
		sess.Model = model
		changed = append(changed, "model="+model)
	}
	if len(changed) == 0 {
		return
	}
	if err := d.store.save(); err != nil {
		d.log("supd: sync name=%s: cannot write the store: %v", name, err)
		return
	}
	// The state did not move, so the event carries it unchanged and says what
	// did move in its reason: a reader refreshing its rows on any journal
	// event picks the new directory and model up.
	d.journal.append(name, sess.State, sess.State, strings.Join(changed, " "))
	d.log("supd: sync name=%s %s", name, strings.Join(changed, " "))
}
