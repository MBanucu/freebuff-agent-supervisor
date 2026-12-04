package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

// The verbs the daemon owns. `start` is the one that creates a worktree and a
// tmux session, so it is the one the budget gate guards: a start at the limit
// records the refusal and creates nothing, instead of parking a pane behind a
// slot nobody can see (#552).

func (d *daemon) cmdStart(args []string) ([]string, []string, int) {
	var (
		name   string
		model  string
		branch string
		brief  string
		base   = "HEAD"
	)
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--model":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"start: --model needs a name"}, 2
			}
			model = args[i+1]
			i++
		case "--branch":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"start: --branch needs a branch"}, 2
			}
			branch = args[i+1]
			i++
		case "--base":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"start: --base needs a ref"}, 2
			}
			base = args[i+1]
			i++
		case "--brief":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"start: --brief needs a hash"}, 2
			}
			brief = args[i+1]
			i++
		default:
			if strings.HasPrefix(args[i], "-") {
				return nil, []string{"start: unknown option: " + args[i]}, 2
			}
			if name != "" {
				return nil, []string{"start: one NAME"}, 2
			}
			name = args[i]
		}
	}
	if name == "" {
		return nil, []string{"start: NAME is required"}, 2
	}
	if !validName(name) {
		return nil, []string{"start: invalid name"}, 2
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.startLocked(name, model, branch, base, brief)
}

func (d *daemon) startLocked(name, model, branch, base, brief string) ([]string, []string, int) {
	if _, ok := d.store.get(name); ok {
		return nil, []string{fmt.Sprintf(
			"start: session %s already exists in the store; resume or stop it", name)}, 1
	}
	wt := filepath.Join(d.opts.root, worktrees, name)
	if isDir(wt) {
		if sentence := refusalRecorded(wt); sentence != "" {
			d.recordRefusal(name, sentence)
			return nil, []string{fmt.Sprintf(
				"start: %s is on a refusal: %s; stop %s, then resume it", name, sentence, name)}, 1
		}
		return nil, []string{"start: worktree exists at " + wt}, 1
	}
	// The account's limit, counted before a worktree is spent: every refused
	// start here would otherwise park a pane the vendor will not admit.
	if d.opts.max > 0 {
		if live := len(d.liveNames()); live >= d.opts.max {
			sentence := fmt.Sprintf(
				"concurrent-session limit: %d fb-* session(s) live (--max-sessions %d); stop one, or raise --max-sessions. Nothing was created.",
				live, d.opts.max)
			d.recordRefusal(name, sentence)
			return nil, []string{"start: " + sentence}, 1
		}
	}
	// The wave's spacing, asked before a worktree is spent for the same reason
	// the slot limit is: a refusal must leave nothing behind (#573).
	if out, errLines, code := d.launchGate("start", name); code != 0 {
		return out, errLines, code
	}
	if d.tmux == "" {
		return nil, []string{"start: no tmux found (set FREEBUFF_TMUX)"}, 2
	}
	if branch == "" {
		branch = "fb/" + name
	}
	if err := os.MkdirAll(filepath.Join(d.opts.root, worktrees), 0o700); err != nil {
		return nil, []string{"start: cannot create " + worktrees + ": " + err.Error()}, 1
	}
	git, err := gitBin()
	if err != nil {
		return nil, []string{"start: " + err.Error()}, 2
	}
	if out, err := exec.Command(git, "-C", d.opts.root, "worktree", "add",
		"-b", branch, wt, base).CombinedOutput(); err != nil {
		return nil, []string{"start: git worktree add failed: " + firstLine(string(out))}, 1
	}
	tmuxName := "fb-" + name
	if err := exec.Command(d.tmux, "new-session", "-d", "-s", tmuxName, "-c", wt).Run(); err != nil {
		d.undo(tmuxName, wt, branch)
		return nil, []string{"start: tmux new-session failed: " + err.Error()}, 1
	}
	if !execOK(d.tmux, "has-session", "-t", tmuxName) {
		d.undo(tmuxName, wt, branch)
		return nil, []string{"start: tmux did not keep " + tmuxName}, 1
	}
	// The brief hash is the caller's: it is what `start` submitted, and the
	// store keeps it so a later read can tell which brief a session ran.
	d.store.put(&session{Name: name, Worktree: wt, Tmux: tmuxName,
		Brief: brief, Model: model, State: "started", At: now()})
	if err := d.store.save(); err != nil {
		// The store is written after the worktree and the session exist, so a
		// failure here takes both back rather than leaving a session that
		// nothing lists.
		d.store.drop(name)
		d.undo(tmuxName, wt, branch)
		return nil, []string{"start: cannot write the store: " + err.Error()}, 1
	}
	d.clearRefusal(name)
	d.journal.append(name, "", "started", "")
	d.log("supd: start name=%s worktree=%s branch=%s model=%s", name, wt, branch, modelOrDash(model))
	return []string{fmt.Sprintf("session=%s worktree=%s branch=%s tmux=%s",
		name, wt, branch, tmuxName)}, nil, 0
}

// cmdLaunch starts a plain, worktree-free interactive session (#590): the
// client runs in a directory the caller already has, with no worktree, branch,
// brief or task. It records the row before it answers and returns the name it
// chose, so the caller never has to guess what the daemon called the session.
func (d *daemon) cmdLaunch(args []string) ([]string, []string, int) {
	var dir, model string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--dir":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"launch: --dir needs a directory"}, 2
			}
			dir = args[i+1]
			i++
		case "--model":
			if i+1 >= len(args) || args[i+1] == "" {
				return nil, []string{"launch: --model needs a name"}, 2
			}
			model = args[i+1]
			i++
		default:
			if strings.HasPrefix(args[i], "-") {
				return nil, []string{"launch: unknown option: " + args[i]}, 2
			}
			return nil, []string{"launch: takes --dir and --model, not a NAME"}, 2
		}
	}
	if dir == "" {
		return nil, []string{"launch: --dir is required"}, 2
	}
	if model == "" {
		return nil, []string{"launch: --model is required"}, 2
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	// The name is chosen before a refusal can need one: a refusal is recorded
	// against the session it would have started, like every other refusal.
	name := d.plainName(dir)
	if !validModel(model) {
		sentence := fmt.Sprintf(
			"launch: model %q rejected by the client; name a one-line model from `models`. Nothing was created.", model)
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		abs = dir
	}
	if st, err := os.Stat(abs); err != nil || !st.IsDir() {
		sentence := fmt.Sprintf(
			"launch: %s is not an existing directory; nothing was created.", dir)
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	if d.tmux == "" {
		sentence := "launch: no tmux found (set FREEBUFF_TMUX); nothing was created."
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	fb, err := freebuffBin()
	if err != nil {
		sentence := "launch: " + err.Error() + "; nothing was created."
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	// The account's limit, counted before a pane is spent: a plain session
	// takes one of the vendor's slots exactly like an agent session, and a
	// launch past the limit would park a pane nobody asked for (#590).
	if d.opts.max > 0 {
		if live := len(d.liveNames()); live >= d.opts.max {
			sentence := fmt.Sprintf(
				"concurrent-session limit: %d fb-* session(s) live (--max-sessions %d); stop one, or raise --max-sessions. Nothing was created.",
				live, d.opts.max)
			d.recordRefusal(name, sentence)
			return nil, []string{"launch: " + sentence}, 1
		}
	}
	tmuxName := "fb-" + name
	// The client runs in the caller's directory, not a worktree: --cwd is the
	// only option that sets where Freebuff starts, and the command is one
	// shell-quoted string because tmux runs it through the user's shell.
	cmd := fmt.Sprintf("TERM=xterm-256color %s --cwd %s",
		shellQuote(fb), shellQuote(abs))
	if err := exec.Command(d.tmux, "new-session", "-d", "-s", tmuxName,
		"-c", abs, cmd).Run(); err != nil {
		sentence := "launch: tmux new-session failed: " + err.Error()
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	if !execOK(d.tmux, "has-session", "-t", tmuxName) {
		exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
		sentence := "launch: tmux did not keep " + tmuxName + "; nothing was created."
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	// The row is written after the pane exists and before the answer, so a
	// reader never sees a session whose process is not there yet.
	d.store.put(&session{Name: name, Kind: "plain", Dir: abs, Tmux: tmuxName,
		Model: model, State: "started", At: now()})
	if err := d.store.save(); err != nil {
		d.store.drop(name)
		exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
		sentence := "launch: cannot write the store: " + err.Error()
		d.recordRefusal(name, sentence)
		return nil, []string{sentence}, 1
	}
	d.clearRefusal(name)
	d.journal.append(name, "", "started", "")
	d.log("supd: launch name=%s dir=%s model=%s", name, abs, model)
	return []string{fmt.Sprintf("session=%s kind=plain dir=%s model=%s tmux=%s",
		name, abs, model, tmuxName)}, nil, 0
}

// plainName is the session name a directory suggests: `plain-<basename>`
// reduced to the characters a worktree name accepts, then numbered until it is
// free. A plain session shares the fb- name space and the slot count with the
// agent sessions, so a name is never reused behind a live one.
func (d *daemon) plainName(dir string) string {
	base := "plain"
	if clean := sanitizeName(filepath.Base(filepath.Clean(dir))); clean != "" {
		base = "plain-" + clean
	}
	if len(base) > 64 {
		base = base[:64]
	}
	live := d.liveNames()
	name := base
	for i := 2; ; i++ {
		_, taken := d.store.get(name)
		if !taken && !live[name] && !isDir(filepath.Join(d.opts.root, worktrees, name)) {
			return name
		}
		name = fmt.Sprintf("%s-%d", base, i)
	}
}

func sanitizeName(v string) string {
	var b strings.Builder
	for _, c := range v {
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_':
			b.WriteRune(c)
		case c == '-' || c == ' ' || c == '.':
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

// validModel is the client's name for a model, one line and nothing the
// picker would refuse to look up. `none` and `auto` are the artifact's words
// for no choice at all, not a model.
func validModel(v string) bool {
	if v == "" {
		return false
	}
	if v == "none" || v == "auto" {
		return false
	}
	for _, c := range v {
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

// freebuffBin resolves the client the same way the artifact does: FREEBUFF_BIN
// first, then PATH, then the user-local install.
func freebuffBin() (string, error) {
	if v := os.Getenv("FREEBUFF_BIN"); v != "" {
		return lookPath(v)
	}
	if path, err := lookPath("freebuff"); err == nil {
		return path, nil
	}
	if home, err := os.UserHomeDir(); err == nil {
		if path, err := lookPath(filepath.Join(home, ".local", "bin", "freebuff")); err == nil {
			return path, nil
		}
	}
	return "", fmt.Errorf("freebuff not found on PATH (install it or set FREEBUFF_BIN)")
}

// shellQuote makes a value one word for the shell tmux starts the command
// with: no argument a caller supplies can become a second word or a command.
func shellQuote(v string) string {
	return "'" + strings.ReplaceAll(v, "'", `'\''`) + "'"
}

func (d *daemon) cmdResume(args []string) ([]string, []string, int) {
	name, errLines, code := oneName("resume", args)
	if code != 0 {
		return nil, errLines, code
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	wt := filepath.Join(d.opts.root, worktrees, name)
	if !isDir(wt) {
		return nil, []string{"resume: unknown session: " + name + " (no worktree at " + wt + ")"}, 1
	}
	if sentence := refusalRecorded(wt); sentence != "" {
		d.recordRefusal(name, sentence)
		return nil, []string{fmt.Sprintf(
			"resume: %s is on a refusal: %s; stop %s first", name, sentence, name)}, 1
	}
	if d.tmux == "" {
		return nil, []string{"resume: no tmux found (set FREEBUFF_TMUX)"}, 2
	}
	tmuxName := "fb-" + name
	live := execOK(d.tmux, "has-session", "-t", tmuxName)
	// A resume that brings a pane back consumes a slot exactly as start does,
	// so it is counted and spaced the same way (#573).
	if !live && d.opts.max > 0 {
		if slots := len(d.liveNames()); slots >= d.opts.max {
			sentence := fmt.Sprintf(
				"concurrent-session limit: %d fb-* session(s) live (--max-sessions %d); stop one, or raise --max-sessions. Nothing was created.",
				slots, d.opts.max)
			d.recordRefusal(name, sentence)
			return nil, []string{"resume: " + sentence}, 1
		}
	}
	if !live {
		if out, errLines, code := d.launchGate("resume", name); code != 0 {
			return out, errLines, code
		}
	}
	if !live {
		if err := exec.Command(d.tmux, "new-session", "-d", "-s", tmuxName, "-c", wt).Run(); err != nil {
			return nil, []string{"resume: tmux new-session failed: " + err.Error()}, 1
		}
	}
	sess, ok := d.store.get(name)
	if !ok {
		sess = &session{Name: name, Worktree: wt, Tmux: tmuxName}
		d.store.put(sess)
	}
	prevState := sess.State
	sess.Worktree, sess.Tmux, sess.State, sess.At = wt, tmuxName, "resumed", now()
	if err := d.store.save(); err != nil {
		return nil, []string{"resume: cannot write the store: " + err.Error()}, 1
	}
	d.clearRefusal(name)
	d.journal.append(name, prevState, "resumed", "")
	d.log("supd: resume name=%s tmux=%s", name, tmuxName)
	return []string{"resumed=" + name + " tmux=" + tmuxName}, nil, 0
}

func (d *daemon) cmdStop(args []string) ([]string, []string, int) {
	name, errLines, code := oneName("stop", args)
	if code != 0 {
		return nil, errLines, code
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	wt := filepath.Join(d.opts.root, worktrees, name)
	tmuxName := "fb-" + name
	_, known := d.store.get(name)
	live := d.tmux != "" && execOK(d.tmux, "has-session", "-t", tmuxName)
	if !isDir(wt) && !known && !live {
		return nil, []string{"stop: unknown session: " + name}, 1
	}
	if live {
		exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
	}
	// stop is the one thing that clears a refusal: the pane may still be live
	// under it, and the next resume needs the file gone.
	if isDir(wt) {
		os.Remove(filepath.Join(wt, refusalFile))
	}
	prevState := "unknown"
	if sess, ok := d.store.get(name); ok {
		prevState = sess.State
		sess.State, sess.At = "stopped", now()
	} else {
		d.store.put(&session{Name: name, Worktree: wt, Tmux: tmuxName, State: "stopped", At: now()})
	}
	if err := d.store.save(); err != nil {
		return nil, []string{"stop: cannot write the store: " + err.Error()}, 1
	}
	d.clearRefusal(name)
	// A refusal this daemon derived from the account's limit is true only
	// while the limit is reached: a stop that leaves room takes it back, and
	// the vendor's own sentence is kept until its session is stopped.
	if d.refusal != nil && strings.Contains(d.refusal.Sentence, "concurrent-session limit") &&
		d.opts.max > 0 && len(d.liveNames()) < d.opts.max {
		d.clearRefusal(d.refusal.Session)
	}
	d.journal.append(name, prevState, "stopped", "")
	d.log("supd: stop name=%s live=%t", name, live)
	answer := "no"
	if live {
		answer = "yes"
	}
	if sess, ok := d.store.get(name); ok && sess.Kind == "plain" {
		return []string{fmt.Sprintf("stop=%s live=%s dir=%s", name, answer, sess.Dir)}, nil, 0
	}
	return []string{fmt.Sprintf("stop=%s live=%s worktree=%s", name, answer, wt)}, nil, 0
}

// cmdSessions is the one read a script makes: the store in memory plus one
// `tmux list-sessions`, never a process per session.
func (d *daemon) cmdSessions(args []string) ([]string, []string, int) {
	jsonOut := false
	for _, arg := range args {
		if arg != "--json" {
			return nil, []string{"sessions: unknown option: " + arg}, 2
		}
		jsonOut = true
	}
	d.mu.Lock()
	rows := d.rows(false)
	d.mu.Unlock()
	if jsonOut {
		body, err := json.MarshalIndent(sessionsDoc{Count: len(rows), Sessions: rows}, "", "  ")
		if err != nil {
			return nil, []string{"sessions: cannot render json: " + err.Error()}, 1
		}
		return strings.Split(string(body), "\n"), nil, 0
	}
	lines := make([]string, 0, len(rows))
	for _, row := range rows {
		lines = append(lines, row.line())
	}
	return lines, nil, 0
}

func (d *daemon) cmdStatus(args []string) ([]string, []string, int) {
	jsonOut := false
	for _, arg := range args {
		if arg != "--json" {
			return nil, []string{"status: unknown option: " + arg}, 2
		}
		jsonOut = true
	}
	doc := d.statusDoc()
	if jsonOut {
		body, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return nil, []string{"status: cannot render json: " + err.Error()}, 1
		}
		return strings.Split(string(body), "\n"), nil, 0
	}
	lines := []string{
		fmt.Sprintf("daemon=up pid=%d uptime=%ds socket=%s http=%s store=%s",
			doc.PID, doc.Uptime, doc.Socket, doc.HTTP, doc.Store),
		slotsLine(doc.Slots),
	}
	for _, row := range doc.Sessions {
		lines = append(lines, row.line())
	}
	if doc.Refusal != nil {
		lines = append(lines, fmt.Sprintf("refusal session=%s at=%s sentence=%s",
			doc.Refusal.Session, doc.Refusal.At, doc.Refusal.Sentence))
	} else {
		lines = append(lines, "refusal=none")
	}
	if doc.NextLaunch != nil {
		lines = append(lines, fmt.Sprintf("launch=wait seconds=%d at=%s",
			doc.NextLaunch.Seconds, doc.NextLaunch.At))
	} else {
		lines = append(lines, "launch=none")
	}
	return lines, nil, 0
}

// rows is one list for every reader: the store, one liveness read, and the
// time since the last transition. `withReason` reads the worktree's `.refusal`,
// which `sessions` leaves out so the fast read stays one process.
func (d *daemon) rows(withReason bool) []sessionJSON {
	live := d.liveNames()
	nowSec := now()
	names := d.store.names()
	rows := make([]sessionJSON, 0, len(names))
	for _, name := range names {
		sess := d.store.sessions[name]
		state := sess.State
		if state == "" {
			state = "unknown"
		}
		// A session with no recorded transition has no age: `0s` would read as
		// one that just moved, so the row says `-` and `null` instead.
		var age *int64
		if sess.At > 0 {
			seconds := nowSec - sess.At
			if seconds < 0 {
				seconds = 0
			}
			age = &seconds
		}
		reason := sess.Reason
		if withReason && sess.Worktree != "" {
			if sentence := refusalRecorded(sess.Worktree); sentence != "" {
				reason = sentence
			}
		}
		// A plain session exists only while its pane does: the daemon has no
		// worktree result file to read, so a pane that is gone is `stopped`
		// rather than a state nobody can prove (#590).
		if sess.Kind == "plain" && !live[name] {
			state = "stopped"
		}
		rows = append(rows, sessionJSON{
			Name:     name,
			Kind:     sess.Kind,
			Dir:      sess.Dir,
			Worktree: sess.Worktree,
			Tmux:     sess.Tmux,
			Brief:    sess.Brief,
			Model:    sess.Model,
			Live:     live[name],
			State:    state,
			Age:      age,
			Reason:   reason,
		})
	}
	return rows
}

// sessionJSON is the row both readers see. Kind and Dir are empty for an agent
// and the old fields keep their shape; MarshalJSON gives a plain row its own
// shape instead, so a consumer never has to read a plain session's empty
// brief or worktree as agent metadata.
type sessionJSON struct {
	Name     string `json:"name"`
	Kind     string `json:"kind,omitempty"`
	Dir      string `json:"dir,omitempty"`
	Worktree string `json:"worktree"`
	Tmux     string `json:"tmux"`
	Brief    string `json:"brief"`
	Model    string `json:"model,omitempty"`
	Live     bool   `json:"live"`
	State    string `json:"state"`
	Age      *int64 `json:"age"`
	Reason   string `json:"reason"`
}

type agentRowJSON struct {
	Name     string `json:"name"`
	Worktree string `json:"worktree"`
	Tmux     string `json:"tmux"`
	Brief    string `json:"brief"`
	Live     bool   `json:"live"`
	State    string `json:"state"`
	Age      *int64 `json:"age"`
	Reason   string `json:"reason"`
}

type plainRowJSON struct {
	Name   string `json:"name"`
	Kind   string `json:"kind"`
	Dir    string `json:"dir"`
	Model  string `json:"model"`
	Tmux   string `json:"tmux"`
	Live   bool   `json:"live"`
	State  string `json:"state"`
	Age    *int64 `json:"age"`
	Reason string `json:"reason"`
}

func (r sessionJSON) MarshalJSON() ([]byte, error) {
	if r.Kind == "plain" {
		return json.Marshal(plainRowJSON{
			Name: r.Name, Kind: r.Kind, Dir: r.Dir, Model: r.Model, Tmux: r.Tmux,
			Live: r.Live, State: r.State, Age: r.Age, Reason: r.Reason,
		})
	}
	return json.Marshal(agentRowJSON{
		Name: r.Name, Worktree: r.Worktree, Tmux: r.Tmux, Brief: r.Brief,
		Live: r.Live, State: r.State, Age: r.Age, Reason: r.Reason,
	})
}

func (r sessionJSON) line() string {
	live, reason, worktree := "no", r.Reason, r.Worktree
	if r.Live {
		live = "yes"
	}
	if reason == "" {
		reason = "-"
	}
	if worktree == "" {
		worktree = "-"
	}
	age := "-"
	if r.Age != nil {
		age = fmt.Sprintf("%ds", *r.Age)
	}
	if r.Kind == "plain" {
		dir := r.Dir
		if dir == "" {
			dir = "-"
		}
		return fmt.Sprintf("session=%s kind=plain dir=%s model=%s live=%s state=%s age=%s reason=%s",
			r.Name, dir, modelOrDash(r.Model), live, r.State, age, reason)
	}
	return fmt.Sprintf("session=%s live=%s state=%s age=%s worktree=%s reason=%s",
		r.Name, live, r.State, age, worktree, reason)
}

type sessionsDoc struct {
	Count    int           `json:"count"`
	Sessions []sessionJSON `json:"sessions"`
}

type slotsJSON struct {
	Used int  `json:"used"`
	Free *int `json:"free"`
	Max  int  `json:"max"`
}

type refusalJSON struct {
	Session  string `json:"session"`
	Sentence string `json:"sentence"`
	At       string `json:"at"`
}

type launchJSON struct {
	At      string `json:"at"`
	Seconds int64  `json:"seconds"`
}

// statusDoc is one object for the whole machine: the daemon, one row per
// session, the slots the vendor counts, the last refusal and the wave's next
// allowed launch. A read that had to shell out per session would not answer
// this in one object at 262 worktrees.
type statusDoc struct {
	PID        int           `json:"pid"`
	Uptime     int64         `json:"uptime"`
	Socket     string        `json:"socket"`
	HTTP       string        `json:"http,omitempty"`
	Store      string        `json:"store"`
	Count      int           `json:"count"`
	Slots      slotsJSON     `json:"slots"`
	Sessions   []sessionJSON `json:"sessions"`
	Refusal    *refusalJSON  `json:"refusal"`
	NextLaunch *launchJSON   `json:"next_launch"`
}

// statusDoc is the one document both `status --json` and the HTTP listener
// serve (#580), so the two cannot drift.
func (d *daemon) statusDoc() statusDoc {
	d.mu.Lock()
	rows := d.rows(true)
	live := d.liveNames()
	refusal := d.refusal
	storePath := d.store.path
	d.mu.Unlock()

	doc := statusDoc{
		PID:      d.pid,
		Uptime:   now() - d.started.Unix(),
		Socket:   d.opts.socket,
		HTTP:     d.httpAddr,
		Store:    storePath,
		Count:    len(rows),
		Sessions: rows,
	}
	doc.Slots.Used = len(live)
	doc.Slots.Max = d.opts.max
	if d.opts.max > 0 {
		free := d.opts.max - doc.Slots.Used
		if free < 0 {
			free = 0
		}
		doc.Slots.Free = &free
	}
	if refusal != nil {
		doc.Refusal = &refusalJSON{Session: refusal.Session, Sentence: refusal.Sentence, At: refusal.At}
	}
	doc.NextLaunch = nextLaunch(d.opts.root, d.opts.gap)
	return doc
}

func slotsLine(s slotsJSON) string {
	free := "-"
	if s.Free != nil {
		free = strconv.Itoa(*s.Free)
	}
	return fmt.Sprintf("slots used=%d free=%s max=%d", s.Used, free, s.Max)
}

// nextLaunch reads the wave's launch clock in the root, the one start,
// resume and send all move. It is the .supervisor-launch record the artifact
// already writes; a disabled gap, a record from another day and an age past
// the gap are all no wait.
func nextLaunch(root string, gap int64) *launchJSON {
	raw, err := os.ReadFile(filepath.Join(root, launchName))
	if err != nil {
		return nil
	}
	epoch := int64(0)
	at := ""
	for _, line := range strings.Split(string(raw), "\n") {
		key, value, ok := strings.Cut(strings.TrimSuffix(line, "\r"), "=")
		if !ok {
			continue
		}
		switch key {
		case "epoch":
			if isNum(value) {
				epoch = atoi64(value)
			}
		case "at":
			at = value
		}
	}
	if epoch <= 0 || gap <= 0 {
		return nil
	}
	nowSec := now()
	age := nowSec - epoch
	if age < 0 || age >= gap {
		return nil
	}
	if len(at) >= 10 && at[:10] != isoUTC(nowSec)[:10] {
		return nil
	}
	return &launchJSON{At: isoUTC(epoch + gap), Seconds: gap - age}
}

// launchGate refuses a launch (or a resume that brings a pane back) inside the
// wave's spacing. It reads the same record nextLaunch reads, so status can
// never promise a window the gate would not keep, and it records the refusal
// exactly as a slot refusal is recorded (#573).
func (d *daemon) launchGate(verb, name string) ([]string, []string, int) {
	next := nextLaunch(d.opts.root, d.opts.gap)
	if next == nil {
		return nil, nil, 0
	}
	sentence := fmt.Sprintf(
		"launch-gap: the last proven launch was inside the %ds spacing launches are held to (--launch-gap), a precaution against a wave reading as one script -- no threshold was measured (#533); wait %ds until %s. Nothing was created.",
		d.opts.gap, next.Seconds, next.At)
	d.recordRefusal(name, sentence)
	return nil, []string{verb + ": " + sentence}, 1
}

// gitBin resolves git once per call through lookPath, so no production path
// reaches exec.LookPath and Android's seccomp policy cannot kill it (#572).
func gitBin() (string, error) {
	git, err := lookPath("git")
	if err != nil {
		return "", fmt.Errorf("git not found on PATH (install git or put it on PATH)")
	}
	return git, nil
}

func launchGapDefault() int64 {
	if v := os.Getenv("FREEBUFF_LAUNCH_GAP"); isNum(v) {
		return atoi64(v)
	}
	return launchGap
}

// oneName is the NAME-only argv of resume and stop, refused in the same words
// as the artifact's own parsers.
func oneName(verb string, args []string) (string, []string, int) {
	name := ""
	for _, arg := range args {
		if strings.HasPrefix(arg, "-") {
			return "", []string{verb + ": unknown option: " + arg}, 2
		}
		if name != "" {
			return "", []string{verb + ": one NAME"}, 2
		}
		name = arg
	}
	if name == "" {
		return "", []string{verb + ": NAME is required"}, 2
	}
	if !validName(name) {
		return "", []string{verb + ": invalid name"}, 2
	}
	return name, nil, 0
}

// undo takes back what a start made when a later step failed: the worktree
// and the branch the same start created.
func (d *daemon) undo(tmuxName, wt, branch string) {
	if d.tmux != "" {
		exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
	}
	git, err := gitBin()
	if err != nil {
		return
	}
	exec.Command(git, "-C", d.opts.root, "worktree", "remove", "--force", wt).Run()
	if branch != "" {
		exec.Command(git, "-C", d.opts.root, "branch", "-D", branch).Run()
	}
}

func firstLine(text string) string {
	if i := strings.IndexByte(text, '\n'); i >= 0 {
		text = text[:i]
	}
	return strings.TrimSpace(text)
}

func modelOrDash(model string) string {
	if model == "" {
		return "-"
	}
	return model
}
