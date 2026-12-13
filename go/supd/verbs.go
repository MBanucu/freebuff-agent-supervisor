package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"math"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// The verbs the daemon owns. A session is a name, a directory and a model:
// `start` and `launch` run the client there, and the daemon counts slots,
// spaces launches and records what it saw (#600).

func (d *daemon) cmdStart(args []string) wire.Result {
	req, errLines, code := parseSession("start", args)
	if code != 0 {
		return wire.Result{Err: errLines, Code: code, Kind: wire.KindBadRequest}
	}
	model, err := chooseModel(req.modelKey, req.model)
	if err != nil {
		return wire.Result{Err: []string{"start: " + err.Error()}, Code: 1, Kind: wire.KindBadRequest}
	}
	name, dir, text := req.name, req.dir, req.text
	d.mu.Lock()
	if name == "" {
		// A caller with nothing to say gets the codename the daemon was
		// offering: one name, checked against the store and the panes (#653).
		name = d.takeSuggestionLocked(d.liveNames())
		if name == "" {
			d.mu.Unlock()
			return wire.Result{Err: []string{"start: no free name to suggest; pass one"}, Code: 1, Kind: wire.KindFailed}
		}
	} else if !validName(name) {
		d.mu.Unlock()
		return wire.Result{Err: []string{"start: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if _, ok := d.store.get(name); ok {
		d.mu.Unlock()
		return wire.Result{Err: []string{fmt.Sprintf(
			"start: session %s already exists in the store; resume or stop it", name)}, Code: 1, Kind: wire.KindBadRequest}.WithField("session", name)
	}
	d.mu.Unlock()
	res := d.reserveStart("start", name, dir, model)
	if res.Code != 0 {
		return res
	}
	return d.startSession("start", name, dir, model, text)
}

// cmdLaunch is the same session start with a name the caller may omit: the
// directory suggests `plain-<basename>`, numbered until it is free. It records
// the row before it answers and returns the name it chose, so the caller never
// has to guess what the daemon called the session.
func (d *daemon) cmdLaunch(args []string) wire.Result {
	req, errLines, code := parseSession("launch", args)
	if code != 0 {
		return wire.Result{Err: errLines, Code: code, Kind: wire.KindBadRequest}
	}
	if req.dir == "" {
		return wire.Result{Err: []string{"launch: --dir is required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	model, err := chooseModel(req.modelKey, req.model)
	if err != nil {
		return wire.Result{Err: []string{"launch: " + err.Error()}, Code: 1, Kind: wire.KindBadRequest}
	}
	name, dir, text := req.name, req.dir, req.text
	d.mu.Lock()
	if name == "" {
		// The name is chosen before a refusal can need one: a refusal is
		// recorded against the session it would have started.
		name = d.plainName(dir)
	} else {
		if !validName(name) {
			d.mu.Unlock()
			return wire.Result{Err: []string{"launch: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
		}
		if _, ok := d.store.get(name); ok {
			d.mu.Unlock()
			return wire.Result{Err: []string{fmt.Sprintf(
				"launch: session %s already exists in the store; resume or stop it", name)}, Code: 1, Kind: wire.KindBadRequest}.WithField("session", name)
		}
	}
	d.mu.Unlock()
	res := d.reserveStart("launch", name, dir, model)
	if res.Code != 0 {
		return res
	}
	return d.startSession("launch", name, dir, model, text)
}

// sessionArgs is the argv start and launch share: --dir DIR, --model NAME,
// --model-key KEY, --name NAME, and one positional NAME (start's spelling).
// Both verbs accept either spelling so a caller can name a session without
// losing the name it chose.
type sessionArgs struct {
	name     string
	dir      string
	model    string
	modelKey string
	text     string
}

func parseSession(verb string, args []string) (sessionArgs, []string, int) {
	var req sessionArgs
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--dir", "--model", "--model-key", "--name", "--text":
			flag := args[i]
			if i+1 >= len(args) || args[i+1] == "" {
				return sessionArgs{}, []string{verb + ": " + flag + " needs a value"}, 2
			}
			value := args[i+1]
			i++
			switch flag {
			case "--dir":
				req.dir = value
			case "--model":
				req.model = value
			case "--model-key":
				req.modelKey = value
			case "--name":
				req.name = value
			case "--text":
				req.text = value
			}
		default:
			if strings.HasPrefix(args[i], "-") {
				return sessionArgs{}, []string{verb + ": unknown option: " + args[i]}, 2
			}
			if req.name != "" {
				return sessionArgs{}, []string{verb + ": one NAME"}, 2
			}
			req.name = args[i]
		}
	}
	if req.dir == "" && verb == "start" {
		return sessionArgs{}, []string{"start: --dir is required"}, 2
	}
	return req, nil, 0
}

// defaultModel is the model a session runs when it names none and the catalog
// cannot be read. A session needs no choice of its own: the client's picker
// ends up somewhere, and "the one the phone had selected" is not a thing a
// caller can read back. The catalog's recommended row is the real default
// (#673); this is the last resort that keeps a start working offline.
const defaultModel = "DeepSeek V4.1 Flash Efficient"

// admissionRequest is the picture a verb has before it takes the lock: the one
// `tmux list-sessions` snapshot it read and the wave's launch clock. admit
// needs both, and neither may be read while d.mu is held (#748).
type admissionRequest struct {
	verb string
	live map[string]bool
	next *wire.Launch
}

// admission is admit's decision: the slot count it was measured against, the
// launch clock the request carried, and the sentence that refuses it.
type admission struct {
	allowed  bool
	used     int
	max      int
	kind     wire.Kind
	sentence string
	next     *wire.Launch
}

// admit decides whether a verb may take a slot, and a launch, now. The caller
// holds d.mu, so the in-flight reservations counted here and the `starting`
// row a launch writes after it are one critical section (#670); the pane list
// and the launch record in the request were read outside it (#748).
func (d *daemon) admit(req admissionRequest) admission {
	used := len(req.live) + d.startingCountLocked(req.live)
	decision := admission{allowed: true, used: used, max: d.opts.max, next: req.next}
	if d.opts.max > 0 && used >= d.opts.max {
		decision.allowed = false
		decision.kind = wire.KindSlotLimit
		decision.sentence = slotSentence(req.verb, used, d.opts.max)
		return decision
	}
	if req.next != nil {
		decision.allowed = false
		decision.kind = wire.KindLaunchGap
		decision.sentence = d.launchGapSentence(req.next)
	}
	return decision
}

// slotSentence is the one wording a slot refusal uses. start counts the panes
// and the launches already in flight; resume and adopt count the panes they
// would join, and adopt adopted nothing.
func slotSentence(verb string, used, max int) string {
	counted := "live"
	created := "Nothing was created."
	if verb == "start" || verb == "launch" {
		counted = "counted (live or starting)"
	}
	if verb == "adopt" {
		created = "Nothing was adopted."
	}
	return fmt.Sprintf(
		"concurrent-session limit: %d fb-* session(s) %s (--max-sessions %d); stop one, or raise --max-sessions. %s",
		used, counted, max, created)
}

// reserveStart validates a launch's request and writes the `starting` row that
// is its reservation: the row holds the name, the directory, the model and the
// slot, so a second launch can take neither the same name nor the last slot.
// Everything it reads runs before the lock, which it takes only for the row
// (#670, #748).
func (d *daemon) reserveStart(verb, name, dir, model string) wire.Result {
	if model == "" {
		model = defaultModel
	}
	refuse := func(kind wire.Kind, sentence string) wire.Result {
		d.mu.Lock()
		d.recordRefusal(name, sentence)
		d.mu.Unlock()
		return wire.Result{Err: []string{verb + ": " + sentence}, Code: 1, Kind: kind}.WithField("session", name)
	}
	if !validModel(model) {
		return refuse(wire.KindBadRequest, fmt.Sprintf(
			"model %q rejected by the client; name a one-line model from `models`. Nothing was created.", model))
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		abs = dir
	}
	if st, err := os.Stat(abs); err != nil || !st.IsDir() {
		return refuse(wire.KindBadRequest, fmt.Sprintf("%s is not an existing directory; nothing was created.", dir))
	}
	var live map[string]bool
	if d.opts.max > 0 {
		live = d.liveNames()
	}
	next := d.nextLaunch()
	at := d.now()
	d.mu.Lock()
	if decision := d.admit(admissionRequest{verb: verb, live: live, next: next}); !decision.allowed {
		d.mu.Unlock()
		return refuse(decision.kind, decision.sentence)
	}
	if _, taken := d.store.get(name); taken {
		// The name was checked outside this lock too; the row write is what
		// makes a name taken, so the check that counts is this one.
		d.mu.Unlock()
		return wire.Result{Err: []string{fmt.Sprintf(
			"%s: session %s already exists in the store; resume or stop it", verb, name)}, Code: 1, Kind: wire.KindBadRequest}.WithField("session", name)
	}
	d.store.put(&session{Name: name, Dir: abs, Tmux: "fb-" + name,
		Model: model, State: "starting", At: at})
	d.mu.Unlock()
	return wire.Result{}
}

// startingCountLocked is the launches already in flight. A reservation whose
// pane is live is not counted twice: the pane is the same slot.
func (d *daemon) startingCountLocked(live map[string]bool) int {
	count := 0
	for name, sess := range d.store.sessions {
		if sess.State == "starting" && !live[name] {
			count++
		}
	}
	return count
}

// dropReservation takes a launch's starting row back. It is a no-op once the
// row was committed, so a refusal after the commit cannot drop a session.
func (d *daemon) dropReservation(name string) {
	if sess, ok := d.store.get(name); ok && sess.State == "starting" {
		d.store.drop(name)
	}
}

// startSession runs one Freebuff session in an existing directory and records
// it. It owns the reservation reserveStart wrote and runs without d.mu: the
// tmux start, the composer wait and the picker can take half a minute, and a
// reader must not wait on them (#670). The model, the directory, the slots and
// the gap were settled under the lock.
func (d *daemon) startSession(verb, name, dir, model, text string) wire.Result {
	if model == "" {
		model = defaultModel
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		abs = dir
	}
	refuse := func(sentence string) wire.Result {
		d.mu.Lock()
		d.dropReservation(name)
		d.recordRefusal(name, sentence)
		d.mu.Unlock()
		return wire.Result{Err: []string{verb + ": " + sentence}, Code: 1, Kind: wire.KindFailed}.WithField("session", name)
	}
	if d.tmux == "" {
		return refuse("no tmux found (set FREEBUFF_TMUX); nothing was created.")
	}
	tmuxName := "fb-" + name
	if err := d.launchPane(tmuxName, abs, model); err != nil {
		return refuse(err.Error())
	}
	// The row is committed after the pane exists and before the answer, so a
	// reader never sees a session whose process is not there yet. A stop that
	// reached the reservation while the pane was being spent wins: the launch
	// leaves the pane it started rather than booking a session nobody asked
	// for.
	sess := &session{Name: name, Dir: abs, Tmux: tmuxName,
		Model: model, State: "started", At: d.now()}
	d.mu.Lock()
	if cur, ok := d.store.get(name); ok && cur.cancelled {
		// The stop wrote the row as stopped and archived before this launch
		// could commit, but the launch owns the reservation: the row goes
		// with the pane, so a session that never existed cannot keep its
		// name, appear in either read, or be resumed.
		from := cur.State
		d.store.drop(name)
		// The stop already recorded the row as stopped; the drop is its own
		// journaled transition, so a kill before the snapshot is replayed as
		// the same drop instead of leaving the row behind (#750).
		saveErr := d.commit(name, from, "dropped", "the launch was stopped while it was starting")
		d.mu.Unlock()
		tmuxCall(d.tmux).KillSession(tmuxName)
		if saveErr != nil {
			return wire.Result{Err: []string{verb + ": " + name + " was stopped while it was starting, and the drop could not be recorded: " + saveErr.Error()}, Code: 1, Kind: wire.KindFailed}.WithField("session", name)
		}
		return wire.Result{Err: []string{verb + ": " + name + " was stopped while it was starting; nothing was created"}, Code: 1, Kind: wire.KindFailed}.WithField("session", name)
	}
	d.store.put(sess)
	d.mu.Unlock()
	sent := ""
	if text != "" {
		if res := d.startText(verb, name, tmuxName, text); res.Code != 0 {
			return res.WithField("session", name)
		}
		sent = " sent=yes"
	}
	d.mu.Lock()
	d.clearRefusal(name)
	saveErr := d.commit(name, "", "started", "")
	if saveErr != nil {
		d.store.drop(name)
	}
	d.mu.Unlock()
	if saveErr != nil {
		// The pane is live but no reader can be answered for it: end it rather
		// than leave a session the store cannot describe. A restart still has
		// the journal's event to explain what happened (#672).
		tmuxCall(d.tmux).KillSession(tmuxName)
		return refuse(saveErr.Error())
	}
	d.log("supd: %s name=%s dir=%s model=%s", verb, name, abs, model)
	// The pane is recorded from here on, so the session can be replayed once
	// it is archived (#647).
	d.beginRecording(name, tmuxName)
	return wire.Result{Out: []string{fmt.Sprintf("session=%s dir=%s model=%s tmux=%s%s",
		name, abs, model, tmuxName, sent)}}.WithField("session", name)
}

// launchPane spends one pane and lands it on the model: tmux starts the
// client, the composer is given time to draw, and the picker is driven. It runs
// outside d.mu and takes the launch mutex, because the picker snapshots and
// restores the one global settings.json key (#134): two launches queue here,
// and a reader waits on neither.
func (d *daemon) launchPane(tmuxName, dir, model string) error {
	d.launchMu.Lock()
	defer d.launchMu.Unlock()
	fb, err := freebuffBin()
	if err != nil {
		return fmt.Errorf("%v; nothing was created", err)
	}
	// The client runs in the caller's directory: --cwd is the only option that
	// sets where Freebuff starts, and the command is one shell-quoted string
	// because tmux runs it through the user's shell.
	cmd := fmt.Sprintf("TERM=xterm-256color %s --cwd %s",
		shellQuote(fb), shellQuote(dir))
	if err := tmuxCall(d.tmux).NewSession(tmuxName, dir, cmd); err != nil {
		return fmt.Errorf("tmux new-session failed: %v", err)
	}
	if !tmuxCall(d.tmux).HasSession(tmuxName) {
		tmuxCall(d.tmux).KillSession(tmuxName)
		return fmt.Errorf("tmux did not keep %s; nothing was created", tmuxName)
	}
	// The model is the client's, not the argv's (#599). A pane that has not
	// drawn yet is given time to draw; a pane already showing something else
	// (a dialog, a test fixture) is left alone. Only after the switch is the
	// row written, so a refused switch leaves no session booked under a model
	// it is not running.
	if strings.TrimSpace(paneText(d.tmux, tmuxName)) == "" {
		d.sender.waitComposer(tmuxName, pickerWait)
	}
	if err := d.ensureModel(tmuxName, model); err != nil {
		tmuxCall(d.tmux).KillSession(tmuxName)
		return fmt.Errorf("could not choose model %q: %v. Stopped it; nothing was created", model, err)
	}
	return nil
}

// plainName is the session name a directory suggests: `plain-<basename>`
// reduced to the characters a session name accepts, then numbered until it is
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
		if !taken && !live[name] {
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

func (d *daemon) cmdResume(args []string) wire.Result {
	name, errLines, code := oneName("resume", args)
	if code != 0 {
		return wire.Result{Err: errLines, Code: code, Kind: wire.KindBadRequest}
	}

	// The row and the directory are the decision, taken under the lock. The
	// liveness and launch-clock reads run outside it, so a hung tmux cannot
	// block status (#747).
	d.mu.Lock()
	sess, ok := d.store.get(name)
	if !ok {
		d.mu.Unlock()
		return wire.Result{Err: []string{"resume: unknown session: " + name}, Code: 1, Kind: wire.KindUnknownSession}
	}
	if sess.Dir == "" {
		d.mu.Unlock()
		return wire.Result{Err: []string{"resume: " + name + " has no directory recorded; start it again"}, Code: 1, Kind: wire.KindFailed}
	}
	dir, prevState := sess.Dir, sess.State
	d.mu.Unlock()

	tmuxName := "fb-" + name
	// A resume that brings a pane back consumes a slot exactly as start does,
	// so it is counted and spaced the same way (#573). The pane list and the
	// launch record are read once, before the lock (#748).
	live := d.liveNames()
	next := d.nextLaunch()
	if !live[name] {
		d.mu.Lock()
		cur, ok := d.store.get(name)
		if !ok {
			d.mu.Unlock()
			return wire.Result{Err: []string{"resume: unknown session: " + name}, Code: 1, Kind: wire.KindUnknownSession}
		}
		prevState = cur.State
		if decision := d.admit(admissionRequest{verb: "resume", live: live, next: next}); !decision.allowed {
			d.recordRefusal(name, decision.sentence)
			d.mu.Unlock()
			return resumeRefusal(name, decision)
		}
		// The row becomes the reservation: `starting` holds the name while
		// the pane is created outside the lock, and a stop can cancel it.
		cur.State = "starting"
		d.mu.Unlock()

		fb, err := freebuffBin()
		if err != nil {
			d.mu.Lock()
			d.dropResumeReservation(name, prevState)
			d.recordRefusal(name, err.Error()+"; nothing was created.")
			d.mu.Unlock()
			return wire.Result{Err: []string{"resume: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		cmd := fmt.Sprintf("TERM=xterm-256color %s --cwd %s",
			shellQuote(fb), shellQuote(dir))
		if err := tmuxCall(d.tmux).NewSession(tmuxName, dir, cmd); err != nil {
			d.mu.Lock()
			d.dropResumeReservation(name, prevState)
			d.mu.Unlock()
			return wire.Result{Err: []string{"resume: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
	}

	// Commit under the lock again: re-read the row, honour a stop that
	// reached the reservation, and only then record the resume (#747).
	d.mu.Lock()
	cur, ok := d.store.get(name)
	if !ok {
		d.mu.Unlock()
		if !live[name] {
			tmuxCall(d.tmux).KillSession(tmuxName)
		}
		return wire.Result{Err: []string{"resume: " + name + " was stopped while it was resuming; nothing was created"}, Code: 1, Kind: wire.KindFailed}
	}
	if !live[name] && cur.cancelled {
		d.mu.Unlock()
		tmuxCall(d.tmux).KillSession(tmuxName)
		return wire.Result{Err: []string{"resume: " + name + " was stopped while it was resuming; nothing was created"}, Code: 1, Kind: wire.KindFailed}
	}
	prevArchived, prevCast, prevTmux := cur.Archived, cur.Cast, cur.Tmux
	cur.Tmux, cur.State, cur.At = tmuxName, "resumed", d.now()
	// A resumed session is a live session again: it leaves the archive, and
	// its new run gets its own recording rather than continuing the one the
	// archived run left behind.
	cur.Archived, cur.Cast = false, ""
	if err := d.commit(name, prevState, "resumed", ""); err != nil {
		cur.Archived, cur.Cast, cur.Tmux = prevArchived, prevCast, prevTmux
		cur.State = prevState
		d.mu.Unlock()
		return wire.Result{Err: []string{"resume: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	d.clearRefusal(name)
	d.mu.Unlock()
	d.log("supd: resume name=%s dir=%s tmux=%s", name, dir, tmuxName)
	d.beginRecording(name, tmuxName)
	return wire.Result{Out: []string{fmt.Sprintf("resumed=%s dir=%s tmux=%s", name, dir, tmuxName)}}
}

// resumeRefusal turns an admission refusal into resume's answer. A gap
// refusal names its session on the wire; a slot refusal never has (#573).
func resumeRefusal(name string, decision admission) wire.Result {
	res := wire.Result{Err: []string{"resume: " + decision.sentence}, Code: 1, Kind: decision.kind}
	if decision.kind == wire.KindLaunchGap {
		res = res.WithField("session", name)
	}
	return res
}

// dropResumeReservation puts the row back the way it was when a resume could
// not create its pane. A row a stop cancelled is left alone: the stop owns it
// by then. The caller holds d.mu.
func (d *daemon) dropResumeReservation(name, prevState string) {
	if sess, ok := d.store.get(name); ok && sess.State == "starting" && !sess.cancelled {
		sess.State = prevState
	}
}

// cmdAdopt puts a tmux session this daemon did not start under supervision
// (#643). supd supervises tmux panes, so a Freebuff running inside tmux is a
// session the moment its tmux name is `fb-NAME` and the store has a row: the
// tmux session is renamed if it has another name, the working directory comes
// from the pane itself, and the row is written. A Freebuff running outside
// tmux cannot be adopted: there is no way to take over a process in another
// terminal, so nothing pretends to.
func (d *daemon) cmdAdopt(args []string) wire.Result {
	src, name, dir, model := "", "", "", ""
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "--name" || args[i] == "--dir" || args[i] == "--model":
			if i+1 >= len(args) {
				return wire.Result{Err: []string{"adopt: " + args[i] + " needs a value"}, Code: 2, Kind: wire.KindBadRequest}
			}
			switch args[i] {
			case "--name":
				name = args[i+1]
			case "--dir":
				dir = args[i+1]
			case "--model":
				model = args[i+1]
			}
			i++
		case strings.HasPrefix(args[i], "-"):
			return wire.Result{Err: []string{"adopt: unknown option: " + args[i]}, Code: 2, Kind: wire.KindBadRequest}
		default:
			if src != "" {
				return wire.Result{Err: []string{"adopt: one tmux session at a time"}, Code: 2, Kind: wire.KindBadRequest}
			}
			src = args[i]
		}
	}
	if src == "" {
		return wire.Result{Err: []string{"adopt: name the tmux session to adopt (adopt SESSION [--name NAME])"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if name == "" {
		name = strings.TrimPrefix(src, "fb-")
	}
	if !validName(name) {
		return wire.Result{Err: []string{"adopt: invalid name: " + name + " (use --name)"}, Code: 2, Kind: wire.KindBadRequest}
	}
	// Every tmux call here runs outside the lock (#747): the check, the
	// rename and the pane's directory read can each wait on a hung server,
	// and status must answer through that wait.
	if d.tmux == "" {
		return wire.Result{Err: []string{"adopt: no tmux found (set FREEBUFF_TMUX)"}, Code: 1, Kind: wire.KindFailed}
	}
	if !tmuxCall(d.tmux).HasSession(src) {
		return wire.Result{Err: []string{"adopt: no tmux session named " + src}, Code: 1, Kind: wire.KindUnknownSession}
	}
	// Adopting adds a live session, so it is counted like a start (#573).
	// The pane list is read before the lock; an adopt takes a pane that is
	// already there, so the launch gap does not hold it (#748).
	var live map[string]bool
	if d.opts.max > 0 {
		live = d.liveNames()
	}
	d.mu.Lock()
	decision := d.admit(admissionRequest{verb: "adopt", live: live})
	if !decision.allowed {
		d.recordRefusal(name, decision.sentence)
		d.mu.Unlock()
		return wire.Result{Err: []string{"adopt: " + decision.sentence}, Code: 1, Kind: decision.kind}
	}
	d.mu.Unlock()
	target := "fb-" + name
	renamed := false
	if target != src {
		if tmuxCall(d.tmux).HasSession(target) {
			return wire.Result{Err: []string{"adopt: " + target + " already exists; adopt under another --name"}, Code: 1, Kind: wire.KindBadRequest}
		}
		if err := tmuxCall(d.tmux).RenameSession(src, target); err != nil {
			return wire.Result{Err: []string{"adopt: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		renamed = true
	}
	if dir == "" {
		// The pane knows the directory it was started in, and that is the one
		// a later `resume` would use.
		if out, err := tmuxCall(d.tmux).DisplayMessage(target, "#{pane_current_path}"); err == nil {
			dir = strings.TrimSpace(out)
		}
	}

	// The row is committed under the lock again, after the tmux work (#747).
	d.mu.Lock()
	prev := ""
	if old, ok := d.store.get(name); ok {
		prev = old.State
	}
	d.store.sessions[name] = &session{
		Name: name, Dir: dir, Tmux: target, Model: model,
		State: "started", At: d.now(), Adopted: true,
	}
	if err := d.commit(name, prev, "started", "adopted"); err != nil {
		d.mu.Unlock()
		// The rename is the caller's only lasting change; say what happened
		// rather than leaving both facts to be guessed.
		if renamed {
			return wire.Result{Err: []string{"adopt: tmux " + src + " is now " + target + ", but " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		return wire.Result{Err: []string{"adopt: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	d.clearRefusal(name)
	d.mu.Unlock()
	d.log("supd: adopt name=%s tmux=%s dir=%s from=%s", name, target, dir, src)
	d.beginRecording(name, target)
	where := dir
	if where == "" {
		where = "-"
	}
	from := src
	if target == src {
		from = "(already " + target + ")"
	}
	return wire.Result{Out: []string{fmt.Sprintf("adopted=%s tmux=%s dir=%s model=%s from=%s", name, target, where, modelOrDash(model), from)}}
}

func (d *daemon) cmdStop(args []string) wire.Result {
	name, errLines, code := oneName("stop", args)
	if code != 0 {
		return wire.Result{Err: errLines, Code: code, Kind: wire.KindBadRequest}
	}
	// Under the lock: name the pane, remember the row and cancel a launch
	// that has not committed. The kill and the liveness read run outside it,
	// so status answers through a hung tmux (#747).
	d.mu.Lock()
	tmuxName := "fb-" + name
	sess, known := d.store.get(name)
	dir := ""
	if known {
		dir = sess.Dir
		if sess.State == "starting" {
			// Stop reached a launch that has not committed yet: the launch
			// reads this and leaves the pane it spent alone, instead of
			// booking a session the caller already stopped (#670).
			sess.cancelled = true
		}
	}
	d.mu.Unlock()

	live := d.tmux != "" && tmuxCall(d.tmux).HasSession(tmuxName)
	if live {
		tmuxCall(d.tmux).KillSession(tmuxName)
	}
	// The slot count the refusal ledger is judged by is read here, outside
	// the lock, like every other tmux call in this verb (#747).
	slotsAfter := 0
	if d.opts.max > 0 {
		slotsAfter = len(d.liveNames())
	}

	// Under the lock again: archive or drop the row and commit the stop.
	d.mu.Lock()
	cur, ok := d.store.get(name)
	// A row that was here when the stop began but is gone now was dropped by
	// the launch this stop cancelled; recreating it would resurrect it.
	rowGone := known && !ok
	prevState := "unknown"
	if ok {
		prevState = cur.State
		if cur.State == "starting" {
			cur.cancelled = true
		}
		if cur.Adopted {
			// An adopted session is not this daemon's to resume (#643):
			// stopping it ends it, so the row goes with the pane instead of
			// waiting for a rebuild to notice.
			d.store.drop(name)
		} else {
			// A stopped session is an archive, not a row in the live list
			// (#647): the pane is gone, and what is left is its directory,
			// its model and its recording. `resume` still finds it.
			cur.State, cur.At, cur.Archived = "stopped", d.now(), true
		}
	} else if !known {
		if !live {
			d.mu.Unlock()
			return wire.Result{Err: []string{"stop: unknown session: " + name}, Code: 1, Kind: wire.KindUnknownSession}
		}
		cur = &session{Name: name, Tmux: tmuxName, State: "stopped", At: d.now()}
		d.store.put(cur)
	}
	if !rowGone {
		if err := d.commit(name, prevState, "stopped", ""); err != nil {
			d.mu.Unlock()
			return wire.Result{Err: []string{"stop: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
	}
	d.clearRefusal(name)
	// A refusal this daemon derived from the account's limit is true only
	// while the limit is reached: a stop that leaves room takes it back, and
	// the vendor's own sentence is kept until its session is stopped.
	if d.refusal != nil && strings.Contains(d.refusal.Sentence, concurrentSessionRefusal) &&
		d.opts.max > 0 && slotsAfter < d.opts.max {
		d.clearRefusal(d.refusal.Session)
	}
	d.mu.Unlock()
	if d.outbox != nil {
		d.outbox.dropSession(name)
	}
	if d.notifier != nil {
		d.notifier.dropSession(name)
	}
	d.log("supd: stop name=%s live=%t", name, live)
	answer := "no"
	if live {
		answer = "yes"
	}
	if dir == "" {
		dir = "-"
	}
	return wire.Result{Out: []string{fmt.Sprintf("stop=%s live=%s dir=%s", name, answer, dir)}}
}

// cmdTail prints the pane's recent lines and nothing the daemon did not see:
// the capture is the evidence, so there is no result to read (#603). The
// daemon answers one capture; --follow is the caller repeating this read,
// which is what makes an interrupt (or a pane that is gone) end it.
func (d *daemon) cmdTail(args []string) wire.Result {
	name := ""
	for _, arg := range args {
		if arg == "--follow" {
			continue
		}
		if strings.HasPrefix(arg, "-") {
			return wire.Result{Err: []string{"tail: unknown option: " + arg}, Code: 2, Kind: wire.KindBadRequest}
		}
		if name != "" {
			return wire.Result{Err: []string{"tail: one NAME"}, Code: 2, Kind: wire.KindBadRequest}
		}
		name = arg
	}
	if name == "" {
		return wire.Result{Err: []string{"tail: NAME is required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if !validName(name) {
		return wire.Result{Err: []string{"tail: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
	}
	tmux, tmuxName, res := d.paneOf("tail", name)
	if res.Code != 0 {
		return res
	}
	out, err := tmuxCall(tmux).CapturePane(tmuxName)
	if err != nil {
		return wire.Result{Err: []string{"tail: cannot capture the pane: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	text := strings.TrimSuffix(out, "\n")
	if text == "" {
		return wire.Result{}
	}
	return wire.Result{Out: strings.Split(text, "\n")}
}

// cmdSnapshot prints the screen a session's recording had at one second
// (#695). It reads the row's cast through the store, resolves it inside the
// recordings directory, and draws the v3 events up to --at with the daemon's
// own screen: the CLI, an MCP tool and the dashboard all get the same rows.
// `--at` is optional and means the end of the recording when it is left out; a
// cast still being written is read as far as it stands.
func (d *daemon) cmdSnapshot(args []string) wire.Result {
	name := ""
	at := math.Inf(1)
	asJSON := false
	for i := 0; i < len(args); i++ {
		switch arg := args[i]; arg {
		case "--at":
			if i+1 >= len(args) || args[i+1] == "" {
				return wire.Result{Err: []string{"snapshot: --at needs a number of seconds"}, Code: 2, Kind: wire.KindBadRequest}
			}
			seconds, err := strconv.ParseFloat(args[i+1], 64)
			if err != nil || seconds < 0 || math.IsNaN(seconds) || math.IsInf(seconds, 0) {
				return wire.Result{Err: []string{"snapshot: --at must be seconds (0 or more)"}, Code: 2, Kind: wire.KindBadRequest}
			}
			at = seconds
			i++
		case "--json":
			asJSON = true
		default:
			if strings.HasPrefix(arg, "-") {
				return wire.Result{Err: []string{"snapshot: unknown option: " + arg}, Code: 2, Kind: wire.KindBadRequest}
			}
			if name != "" {
				return wire.Result{Err: []string{"snapshot: one NAME"}, Code: 2, Kind: wire.KindBadRequest}
			}
			name = arg
		}
	}
	if name == "" {
		return wire.Result{Err: []string{"snapshot: NAME is required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if !validName(name) {
		return wire.Result{Err: []string{"snapshot: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
	}
	d.mu.Lock()
	sess, known := d.store.get(name)
	cast := ""
	if known {
		cast = sess.Cast
	}
	d.mu.Unlock()
	if !known {
		return wire.Result{Err: []string{"snapshot: no session named " + name}, Code: 1, Kind: wire.KindUnknownSession}
	}
	path, ok := castFile(d.opts.root, cast)
	if !ok {
		return wire.Result{Err: []string{"snapshot: " + name + " has no recording"}, Code: 1, Kind: wire.KindNotLive}
	}
	snap, err := snapshotCast(path, at)
	if err != nil {
		return wire.Result{Err: []string{"snapshot: " + name + ": " + err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	if asJSON {
		doc, err := json.Marshal(struct {
			Session string   `json:"session"`
			At      float64  `json:"at"`
			Cols    int      `json:"cols"`
			Rows    int      `json:"rows"`
			Screen  []string `json:"screen"`
		}{Session: name, At: snap.At, Cols: snap.Cols, Rows: snap.Rows, Screen: snap.Lines})
		if err != nil {
			return wire.Result{Err: []string{"snapshot: cannot encode the screen: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		return wire.Result{Out: []string{string(doc)}}
	}
	return wire.Result{Out: snap.Lines}
}

// subscribeWriteTimeout bounds one write to a subscriber. A peer that stopped
// reading its socket cannot keep a handler and its queue alive: the write
// fails, the handler returns and the daemon forgets the reader (#620).
const subscribeWriteTimeout = 5 * time.Second

// cmdSubscribe is the one verb whose answer outlives its request (#620). The
// handler calls it instead of dispatch: it registers a reader, replays the
// journal after --since, acknowledges with an H line and then writes each
// lifecycle event as it happens until the client goes away or the journal
// drops it with a final error frame. Nothing here polls the journal.
func (d *daemon) cmdSubscribe(conn net.Conn, reader *bufio.Reader, args []string) {
	since := int64(0)
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--since":
			if i+1 >= len(args) || args[i+1] == "" {
				writeSubscribeEnd(conn, 2, "subscribe: --since needs a cursor")
				return
			}
			if !isNum(args[i+1]) {
				writeSubscribeEnd(conn, 2, "subscribe: --since must be a non-negative cursor")
				return
			}
			since = atoi64(args[i+1])
			i++
		default:
			writeSubscribeEnd(conn, 2, "subscribe: unknown option: "+args[i])
			return
		}
	}
	if d.journal == nil {
		writeSubscribeEnd(conn, 1, "subscribe: the journal is not open")
		return
	}
	sub := d.journal.subscribe()
	defer d.journal.unsubscribe(sub)

	// The request ended at its header, so the next byte on the connection is
	// a disconnect: this is how Ctrl-C reaches the daemon, and it costs one
	// read rather than a poll.
	gone := make(chan struct{})
	go func() {
		io.Copy(io.Discard, reader)
		close(gone)
	}()

	// H is the header that says the subscription is live. It is not an
	// event: the client prints only O frames, so stdout stays one JSON event
	// per line.
	if !writeSubscribeLine(conn, wire.H, fmt.Sprintf("since=%d", since)) {
		return
	}
	// One scan from zero answers both the replay and the dedupe floor: an
	// event at or below the file's newest cursor was replayed here or was
	// already seen by this reader, and anything above it is live.
	events, last := readJournal(d.journal.path, 0)
	for _, ev := range events {
		if ev.Cursor <= since {
			continue
		}
		if !writeSubscribeEvent(conn, ev) {
			return
		}
	}
	for {
		// A dropped reader gets its error frame before any queued event, so
		// the client learns why the stream ended instead of draining a queue
		// the journal already stopped feeding.
		select {
		case <-sub.closed:
			writeSubscribeEnd(conn, 1, subscribeDropped(last))
			return
		default:
		}
		select {
		case ev := <-sub.ch:
			if ev.Cursor <= last {
				continue
			}
			last = ev.Cursor
			if !writeSubscribeEvent(conn, ev) {
				return
			}
		case <-sub.closed:
			writeSubscribeEnd(conn, 1, subscribeDropped(last))
			return
		case <-gone:
			return
		}
	}
}

// subscribeDropped is the final frame's sentence. The cursor is what a reader
// resumes from, so a gap in what it saw is bounded and named.
func subscribeDropped(last int64) string {
	return fmt.Sprintf(
		"subscribe: dropped: the %d-event queue filled because the reader fell behind; reconnect with `supd subscribe --since %d`",
		subscriberQueue, last)
}

func writeSubscribeLine(conn net.Conn, kind byte, text string) bool {
	conn.SetWriteDeadline(time.Now().Add(subscribeWriteTimeout))
	return wire.WriteLine(conn, kind, text) == nil
}

func writeSubscribeEvent(conn net.Conn, ev wire.JournalEvent) bool {
	conn.SetWriteDeadline(time.Now().Add(subscribeWriteTimeout))
	return wire.WriteEvent(conn, wire.O, ev) == nil
}

func writeSubscribeEnd(conn net.Conn, code int, sentence string) {
	conn.SetWriteDeadline(time.Now().Add(subscribeWriteTimeout))
	wire.WriteLine(conn, wire.X, oneLine(sentence))
	wire.WriteEnd(conn, code)
}

// cmdWatch is the one stream that carries pane alerts (#622). It is handled by
// the daemon's connection loop instead of dispatch, like `subscribe`, because
// its answer is the connection. `--session NAME` narrows it to one pane;
// without the option the stream covers every live pane and every lifecycle
// event, which is the dashboard's one subscription. A reader that goes away
// costs the daemon nothing: the connection's end releases its share of the
// feed, and the watch stops when its last reader has.
func (d *daemon) cmdWatch(conn net.Conn, reader *bufio.Reader, args []string) {
	only := ""
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--session":
			if i+1 >= len(args) || args[i+1] == "" {
				writeSubscribeEnd(conn, 2, "watch: --session needs a name")
				return
			}
			if !validName(args[i+1]) {
				writeSubscribeEnd(conn, 2, "watch: invalid name")
				return
			}
			only = args[i+1]
			i++
		default:
			writeSubscribeEnd(conn, 2, "watch: unknown option: "+args[i])
			return
		}
	}
	if d.journal == nil || d.panes == nil {
		writeSubscribeEnd(conn, 1, "watch: the daemon cannot stream events")
		return
	}
	tmuxName := ""
	if only != "" {
		var res wire.Result
		_, tmuxName, res = d.paneOf("watch", only)
		if res.Code != 0 {
			writeSubscribeEnd(conn, res.Code, res.Err[0])
			return
		}
	}

	// Register before anything is served, exactly as subscribe does: an event
	// journaled while this reader catches up is delivered live, not lost.
	sub := d.journal.subscribe()
	defer d.journal.unsubscribe(sub)
	pane := d.panes.attach(only)
	defer d.panes.detach(pane)

	// The request ended at its header, so the next byte on the connection is a
	// disconnect: that is how Ctrl-C reaches the daemon, at no polling cost.
	gone := make(chan struct{})
	go func() {
		io.Copy(io.Discard, reader)
		close(gone)
	}()

	if !writeSubscribeLine(conn, wire.H, "panes="+paneLabel(only)) {
		return
	}
	if only != "" {
		d.panes.ensure(only, tmuxName)
	} else {
		d.panes.sync(d.liveSessions())
	}

	for {
		// A dropped reader learns why before it drains a queue the journal
		// already stopped feeding.
		select {
		case <-sub.closed:
			writeSubscribeEnd(conn, 1, watchDropped())
			return
		default:
		}
		select {
		case ev := <-pane.ch:
			if !writePaneEvent(conn, ev) {
				return
			}
		case ev := <-sub.ch:
			if only == "" || ev.Session == only {
				if !writeSubscribeEvent(conn, ev) {
					return
				}
			}
			// A lifecycle event is the only thing that changes which panes
			// are live, so it is also the only reason to reconcile the feed.
			if livenessEvent(ev.To) {
				d.panes.sync(d.liveSessions())
			}
		case <-pane.dead:
			writeSubscribeEnd(conn, 1, "watch: session is not live: "+only)
			return
		case <-gone:
			return
		}
	}
}

// watchDropped is the final frame for a watch reader the journal dropped. A
// watch reader resumes by reconnecting, and the dashboard rereads the machine
// when it does, so there is no cursor to offer it.
func watchDropped() string {
	return fmt.Sprintf(
		"watch: dropped: the %d-event queue filled because the reader fell behind; reconnect",
		subscriberQueue)
}

// paneLabel keeps the header one word: a reader opens it to see that the watch
// is live, not to parse it.
func paneLabel(only string) string {
	if only == "" {
		return "all"
	}
	return only
}

// livenessEvent reports whether a journal transition can change which panes
// are live. `sent` cannot, so a send does not cost a `tmux list-sessions`.
func livenessEvent(to string) bool {
	switch to {
	case "started", "resumed", "stopped", "refused":
		return true
	}
	return false
}

func writePaneEvent(conn net.Conn, ev wire.PaneEvent) bool {
	conn.SetWriteDeadline(time.Now().Add(subscribeWriteTimeout))
	return wire.WriteEvent(conn, wire.P, ev) == nil
}

// cmdAttach proves the pane is there and names it. The caller's own process is
// what becomes `tmux attach`: the daemon keeps serving every other session
// instead of being replaced by one terminal (#603).
func (d *daemon) cmdAttach(args []string) wire.Result {
	name, errLines, code := oneName("attach", args)
	if code != 0 {
		return wire.Result{Err: errLines, Code: code, Kind: wire.KindBadRequest}
	}
	_, tmuxName, res := d.paneOf("attach", name)
	if res.Code != 0 {
		return res
	}
	return wire.Result{Out: []string{fmt.Sprintf("attach=yes session=%s tmux=%s", name, tmuxName)}}
}

// paneOf resolves a live session to the tmux binary and the pane's name, with
// the one answer every reading verb gives: a name the store does not hold is
// unknown, and a row whose pane is gone is not live.
func (d *daemon) paneOf(verb, name string) (tmux, tmuxName string, res wire.Result) {
	d.mu.Lock()
	sess, ok := d.store.get(name)
	tmux = d.tmux
	if ok {
		tmuxName = sess.Tmux
	}
	d.mu.Unlock()
	if !ok {
		return "", "", wire.Result{Err: []string{verb + ": unknown session: " + name}, Code: 1, Kind: wire.KindUnknownSession}
	}
	if tmuxName == "" {
		tmuxName = "fb-" + name
	}
	if tmux == "" || !tmuxCall(tmux).HasSession(tmuxName) {
		return "", "", wire.Result{Err: []string{verb + ": session is not live: " + name}, Code: 1, Kind: wire.KindNotLive}
	}
	return tmux, tmuxName, wire.Result{}
}

// cmdSessions is the one read a script makes: the store in memory plus one
// `tmux list-sessions`, never a process per session.
func (d *daemon) cmdSessions(args []string) wire.Result {
	jsonOut, all := false, false
	for _, arg := range args {
		switch arg {
		case "--json":
			jsonOut = true
		case "--all":
			// Archived rows are what a session left behind, not a session
			// (#647); a caller asking for the machine's history says so.
			all = true
		default:
			return wire.Result{Err: []string{"sessions: unknown option: " + arg}, Code: 2, Kind: wire.KindBadRequest}
		}
	}
	live := d.liveNames()
	d.mu.Lock()
	rows := d.rows(live, false)
	d.mu.Unlock()
	if !all {
		rows = listSessions(rows, false)
	}
	if jsonOut {
		body, err := json.MarshalIndent(wire.SessionsDoc{Count: len(rows), Sessions: rows}, "", "  ")
		if err != nil {
			return wire.Result{Err: []string{"sessions: cannot render json: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		return wire.Result{Out: strings.Split(string(body), "\n")}
	}
	lines := make([]string, 0, len(rows))
	for _, row := range rows {
		lines = append(lines, sessionLine(row))
	}
	return wire.Result{Out: lines}
}

func (d *daemon) cmdStatus(args []string) wire.Result {
	jsonOut := false
	for _, arg := range args {
		if arg != "--json" {
			return wire.Result{Err: []string{"status: unknown option: " + arg}, Code: 2, Kind: wire.KindBadRequest}
		}
		jsonOut = true
	}
	doc := d.statusDoc()
	if jsonOut {
		body, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return wire.Result{Err: []string{"status: cannot render json: " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		return wire.Result{Out: strings.Split(string(body), "\n")}
	}
	lines := []string{
		fmt.Sprintf("daemon=up pid=%d uptime=%ds socket=%s http=%s store=%s",
			doc.PID, doc.Uptime, doc.Socket, doc.HTTP, doc.Store),
		slotsLine(doc.Slots),
	}
	for _, row := range doc.Sessions {
		lines = append(lines, sessionLine(row))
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
	return wire.Result{Out: lines}
}

// rows is one list for every reader: the store, the caller's one liveness read,
// and the time since the last transition. A row whose pane is gone reads
// `stopped`; there is no result file to read there (#600). `withReason` adds the
// refusal sentence the daemon holds for that session, which `sessions` leaves
// out so the fast read stays one process. The caller passes in the live panes,
// so no read runs tmux under d.mu (#670).
func (d *daemon) rows(live map[string]bool, withReason bool) []wire.Session {
	nowSec := d.now()
	names := d.store.names()
	rows := make([]wire.Session, 0, len(names))
	for _, name := range names {
		sess := d.store.sessions[name]
		state := sess.State
		starting := state == "starting"
		switch {
		case starting:
			// A reservation is a launch in flight, not a session whose pane
			// is gone: its pane may not exist yet.
		case !live[name]:
			// A refused session is not live, but it is not merely stopped:
			// the refusal is the reason it has no pane.
			if state != "refused" {
				state = "stopped"
			}
		case state == "" || state == "stopped":
			state = "started"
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
		// The ledger is the durable sentence and the row is the live state: a
		// refusal explains a row with no pane, so a live session never reads
		// one left behind (#750).
		if withReason && !live[name] && d.refusal != nil && d.refusal.Session == name {
			reason = d.refusal.Sentence
		}
		rows = append(rows, wire.Session{
			Name:     name,
			Dir:      sess.Dir,
			Tmux:     sess.Tmux,
			Model:    sess.Model,
			Live:     live[name],
			State:    state,
			Age:      age,
			Reason:   reason,
			Archived: sess.Archived,
			Cast:     sess.Cast,
			Starting: starting,
		})
	}
	return rows
}

func sessionLine(r wire.Session) string {
	live, reason, dir := "no", r.Reason, r.Dir
	if r.Live {
		live = "yes"
	}
	if reason == "" {
		reason = "-"
	}
	if dir == "" {
		dir = "-"
	}
	age := "-"
	if r.Age != nil {
		age = fmt.Sprintf("%ds", *r.Age)
	}
	return fmt.Sprintf("session=%s dir=%s model=%s live=%s state=%s age=%s reason=%s",
		r.Name, dir, modelOrDash(r.Model), live, r.State, age, reason)
}

// statusDoc is the one document both `status --json` and the HTTP listener
// serve (#580), so the two cannot drift.
func (d *daemon) statusDoc() wire.Status {
	// One `tmux list-sessions`, taken before the lock: rows and the offered
	// codename read the same snapshot, and the read costs one process and no
	// waiting on a launch (#670).
	live := d.liveNames()
	d.mu.Lock()
	rows := d.rows(live, true)
	starting := d.startingCountLocked(live)
	refusal := d.refusal
	storePath := d.store.path
	suggested := d.suggestLocked(live)
	d.mu.Unlock()

	doc := wire.Status{
		PID:       d.pid,
		Uptime:    d.now() - d.started.Unix(),
		Socket:    d.opts.socket,
		HTTP:      d.httpAddr,
		Store:     storePath,
		Sessions:  listSessions(rows, false),
		Archived:  listSessions(rows, true),
		Suggested: suggested,
	}
	doc.Count = len(doc.Sessions)
	doc.ArchivedCount = len(doc.Archived)
	// A launch in flight holds its slot before its pane exists, so the count
	// a caller reads is the count the next start is refused by.
	doc.Slots.Used = len(live) + starting
	doc.Slots.Max = d.opts.max
	if d.opts.max > 0 {
		free := d.opts.max - doc.Slots.Used
		if free < 0 {
			free = 0
		}
		doc.Slots.Free = &free
	}
	if refusal != nil {
		doc.Refusal = &wire.Refusal{Session: refusal.Session, Sentence: refusal.Sentence, At: refusal.At}
	}
	doc.NextLaunch = d.nextLaunch()
	return doc
}

func slotsLine(s wire.Slots) string {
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
func (d *daemon) nextLaunch() *wire.Launch {
	raw, err := os.ReadFile(filepath.Join(d.opts.root, launchName))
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
	if epoch <= 0 || d.opts.gap <= 0 {
		return nil
	}
	nowSec := d.now()
	age := nowSec - epoch
	if age < 0 || age >= d.opts.gap {
		return nil
	}
	if len(at) >= 10 && at[:10] != isoUTC(nowSec)[:10] {
		return nil
	}
	return &wire.Launch{At: isoUTC(epoch + d.opts.gap), Seconds: d.opts.gap - age}
}

// launchGapSentence is the one wording a launch-gap refusal uses. The gate and
// status read the same launch clock, so the window it names is the one status
// promises (#533).
func (d *daemon) launchGapSentence(next *wire.Launch) string {
	return fmt.Sprintf(
		"launch-gap: the last proven launch was inside the %ds spacing launches are held to (--launch-gap), a precaution against a wave reading as one script -- no threshold was measured (#533); wait %ds until %s. Nothing was created.",
		d.opts.gap, next.Seconds, next.At)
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

func modelOrDash(model string) string {
	if model == "" {
		return "-"
	}
	return model
}

// listSessions is the one split between what the machine is running and what it
// has finished with (#647). An archived row is a session's remains: its
// directory, its model and its recording, kept for a resume or a replay. It is
// not counted, not listed, and not offered a terminal — but `sessions --all`
// and the dashboard's archive section ask for exactly those rows.
func listSessions(rows []wire.Session, archived bool) []wire.Session {
	out := make([]wire.Session, 0, len(rows))
	for _, row := range rows {
		if row.Archived == archived {
			out = append(out, row)
		}
	}
	return out
}
