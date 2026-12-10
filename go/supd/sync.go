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
	// The client draws its help line under the status block, so that line is
	// where a status block ends. Anchoring on it keeps a chat transcript that
	// merely mentions `/model to change` from being read as a status line
	// (#685); the block is then joined and parsed as one row, so a wrapped
	// directory is not mistaken for a model either (#681).
	for i := len(lines) - 1; i >= 0; i-- {
		if !strings.Contains(lines[i], "← for history") {
			continue
		}
		if model := statusBlock(lines, i-1); model != "" {
			return model
		}
	}
	// A pane without the help line — a fake, or a client that scrolled it
	// away — still answers from the marker row and the rows directly above it.
	for i, line := range lines {
		if strings.Contains(line, "/model to change") {
			if model := statusBlock(lines, i); model != "" {
				return model
			}
		}
	}
	return ""
}

// statusBlock reads the wrapped status line that ends at row END. The model
// row and the directory rows above it are joined in order; a row that is not
// part of the block (a border, the composer, prose) ends the walk, and so does
// the row cap, which keeps a transcript from being joined above a status line
// that really is there.
func statusBlock(lines []string, end int) string {
	if end < 0 || end >= len(lines) || !strings.Contains(lines[end], "/model to change") {
		return ""
	}
	first := end
	for first > 0 && end-first < statusBlockRows && statusRow(lines[first-1]) {
		first--
	}
	block := make([]string, 0, end-first+1)
	for _, row := range lines[first : end+1] {
		block = append(block, strings.TrimSpace(row))
	}
	// The first row of a status block is the model row, and that row always
	// carries the ` · ` that starts its directory. A block that begins without
	// it is prose that happened to mention the marker, not a status line.
	if !strings.Contains(block[0], " · ") {
		return ""
	}
	return statusModel(strings.Join(block, " "))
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
	// The state did not move, so the event carries it unchanged and says what
	// did move in its reason: a reader refreshing its rows on any journal
	// event picks the new directory and model up. It is journaled before the
	// snapshot like every other transition (#672).
	if err := d.commit(name, sess.State, sess.State, strings.Join(changed, " ")); err != nil {
		d.log("supd: sync name=%s: %v", name, err)
		return
	}
	d.log("supd: sync name=%s %s", name, strings.Join(changed, " "))
}
