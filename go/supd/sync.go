package main

// Keeping a row's directory and model true (#645). Both facts belong to the
// running session, not to the moment it was started: the directory is wherever
// the pane's process is now, and the model is whatever the client's status line
// says — a reader changes it with `/model` and nothing tells this process.
//
// The refresh is driven by the pane watcher, so it costs nothing while a pane
// is quiet: a silence event means the screen settled, which is exactly when a
// `cd` or a `/model` has finished drawing. No timer reads a pane here.

import "strings"

// paneCwd is where the pane's foreground process is. tmux follows `cd` for us:
// the pane reports the directory it is in now, not the one it started in.
func paneCwd(bin, tmuxName string) string {
	if bin == "" || tmuxName == "" {
		return ""
	}
	out, err := tmuxCall(bin).DisplayMessage(tmuxName, "#{pane_current_path}")
	if err != nil {
		return ""
	}
	return strings.TrimSpace(out)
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
