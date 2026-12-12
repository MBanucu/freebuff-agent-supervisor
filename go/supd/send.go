package main

import (
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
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

// releasedRetryGap spaces the Enters pressed into a released client. The
// dialog prints its own way out ("Enter: retry"), and pressing the same key on
// every poll would hammer a modal that is not moving.
const (
	releasedRetryGap = 8 * time.Second
	releasedPressMax = 3
)

// releasedRetryWait bounds the post-paste retry. The client saves the message
// before it draws the released dialog, so one Enter is enough to let it start
// the session; this is how long the dialog gets to leave the screen before the
// send says the message did not land. A test may shorten it.
var releasedRetryWait = 5 * time.Second

// paneState is what the bottom of the pane shows. Only the composer accepts a
// message; the released client is the one modal this file repairs, because the
// client prints the key that retries it.
type paneState int

const (
	stateUnknown paneState = iota
	stateComposer
	stateBusy
	stateReleased
)

// paneStateOf reads the last lines, never the whole scrollback: a composer or
// a dialog from an earlier screen must not decide what the client is showing
// now (#665).
func paneStateOf(text string) paneState {
	tail := lastLines(strings.Split(strings.TrimSuffix(text, "\n"), "\n"), paneTail)
	joined := strings.Join(tail, "\n")
	for _, marker := range []string{
		"This session was released",
		"Choose a model to start a new session",
		"Enter: retry",
	} {
		if strings.Contains(joined, marker) {
			return stateReleased
		}
	}
	for _, marker := range []string{"Enter a coding task", "Type your message"} {
		if strings.Contains(joined, marker) {
			return stateComposer
		}
	}
	for _, marker := range []string{"Add to the current task", "working...", "Thinking"} {
		if strings.Contains(joined, marker) {
			return stateBusy
		}
	}
	return stateUnknown
}

// waitComposer polls the pane until the client shows its input composer, and
// returns its last capture when the deadline passes instead of typing into a
// client that is not taking input.
func (d *daemon) waitComposer(tmuxName string) (string, error) {
	return d.waitComposerFor(tmuxName, readyWait())
}

// waitComposerFor is the small state machine behind every typed message. A
// released client is not a busier client: it has drawn "This session was
// released" and its own retry key, so the machine presses Enter (spaced and
// capped) and keeps waiting for the composer, rather than reporting a timeout
// and dropping the text. Any other screen is waited on untouched.
func (d *daemon) waitComposerFor(tmuxName string, wait time.Duration) (string, error) {
	deadline := time.Now().Add(wait)
	presses := 0
	var pressed time.Time
	for {
		text := paneText(d.tmux, tmuxName)
		switch paneStateOf(text) {
		case stateComposer:
			return text, nil
		case stateReleased:
			if presses < releasedPressMax && (pressed.IsZero() || time.Since(pressed) >= releasedRetryGap) {
				if err := exec.Command(d.tmux, "send-keys", "-t", tmuxName, "Enter").Run(); err == nil {
					presses++
					pressed = time.Now()
					d.log("supd: composer name=%s released, pressed Enter to retry", tmuxName)
				}
			}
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

// deliver waits, types and settles the one look after the paste: a refusal or
// a released client. dropOnTimeout is for a start: a pane that never accepted
// text leaves no session behind, while a refused one keeps its row so `status`
// can explain it. The composer wait runs without d.mu, and each record it writes
// takes the lock for itself, so a launch waiting on a slow client does not hold
// every reader (#670).
func (d *daemon) deliver(verb, name, tmuxName, text string, dropOnTimeout bool) wire.Result {
	if _, err := d.waitComposer(tmuxName); err != nil {
		// A start that never typed anything leaves no pane behind (#600).
		// A send is a message to a session that already exists — an adopted
		// one, or a session whose client is slow to draw — so a timeout
		// reports itself and the pane keeps running (#642).
		if dropOnTimeout {
			exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
		}
		d.mu.Lock()
		if dropOnTimeout {
			d.store.drop(name)
			d.store.save()
		}
		d.recordRefusal(name, err.Error())
		d.mu.Unlock()
		return wire.Result{Err: []string{verb + ": " + err.Error()}, Code: 1, Kind: wire.KindTimeout}
	}
	if err := pasteExact(d.tmux, tmuxName, text); err != nil {
		d.mu.Lock()
		d.recordRefusal(name, err.Error())
		d.mu.Unlock()
		return wire.Result{Err: []string{verb + ": " + err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	return d.settlePaste(verb, name, tmuxName)
}

// settlePaste is the one look after a paste. A vendor refusal stops the
// session; a released client is the other answer that means the text did not
// land. The release can appear only after the paste: the composer was on
// screen when the send was decided, and the client draws its retry dialog when
// it refuses the turn. The client has already saved the message, so the
// repair is one Enter and no second paste; an Enter that does not start the
// session is a failure, not a `sent=yes`. It takes d.mu itself for the records
// it writes, so the caller must not hold it.
func (d *daemon) settlePaste(verb, name, tmuxName string) wire.Result {
	time.Sleep(200 * time.Millisecond)
	text := paneText(d.tmux, tmuxName)
	if sentence := refusalInPane(text); sentence != "" {
		d.mu.Lock()
		d.markRefused(name, tmuxName, sentence)
		d.mu.Unlock()
		return wire.Result{Err: []string{verb + ": refused: " + sentence}, Code: 1, Kind: wire.KindVendorRefusal}
	}
	if paneStateOf(text) == stateReleased {
		if err := d.retryReleasedAfterPaste(tmuxName); err != nil {
			return wire.Result{Err: []string{verb + ": " + err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		if sentence := refusalInPane(paneText(d.tmux, tmuxName)); sentence != "" {
			d.mu.Lock()
			d.markRefused(name, tmuxName, sentence)
			d.mu.Unlock()
			return wire.Result{Err: []string{verb + ": refused: " + sentence}, Code: 1, Kind: wire.KindVendorRefusal}
		}
	}
	d.mu.Lock()
	d.clearRefusal(name)
	d.mu.Unlock()
	return wire.Result{}
}

// retryReleasedAfterPaste presses the dialog's own retry key once and waits
// for the released screen to go away. It never pastes the text again: the
// client saved it, and Enter is what starts the session with that saved
// message. A dialog that survives the retry is reported instead of being
// mistaken for a delivered message.
func (d *daemon) retryReleasedAfterPaste(tmuxName string) error {
	if err := exec.Command(d.tmux, "send-keys", "-t", tmuxName, "Enter").Run(); err != nil {
		return fmt.Errorf("released: cannot press Enter to retry: %v", err)
	}
	deadline := time.Now().Add(releasedRetryWait)
	for {
		time.Sleep(composerPoll)
		text := paneText(d.tmux, tmuxName)
		if text != "" && paneStateOf(text) != stateReleased {
			d.log("supd: delivery name=%s released after paste, sent Enter to retry", tmuxName)
			return nil
		}
		if !time.Now().Before(deadline) {
			return fmt.Errorf("released: pressed Enter to retry, but the client still shows the released dialog after %s; the message was not sent", releasedRetryWait)
		}
	}
}

// markRefused records a vendor refusal and stops the pane that showed it. The
// caller holds d.mu.
func (d *daemon) markRefused(name, tmuxName, sentence string) {
	from := "unknown"
	if sess, ok := d.store.get(name); ok {
		from = sess.State
		sess.State = "refused"
	}
	d.writeRefusalLedger(name, oneLine(sentence))
	if err := d.commit(name, from, "refused", sentence); err != nil {
		d.log("supd: refused name=%s: %v", name, err)
	}
	d.log("supd: refused session=%s sentence=%s", name, sentence)
	exec.Command(d.tmux, "kill-session", "-t", tmuxName).Run()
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
// the text was sent, whether it was queued, whether a refusal stopped it and
// that sentence (#603, #659).
type sendJSON struct {
	Session string `json:"session"`
	Sent    bool   `json:"sent"`
	Queued  bool   `json:"queued,omitempty"`
	Refused bool   `json:"refused"`
	Reason  string `json:"reason"`
}

// cmdSend types the one TEXT argument into a live session, unchanged. --json
// answers one object instead of the `sent=yes` line. The delivery choice is
// explicit: --now (the default) types only when the composer is on screen and
// refuses a busy pane, --queue answers at once and types when the session is
// next at its composer, and --force types into the pane now even mid-turn
// (#659, #661). All options go before NAME so a TEXT can never be mistaken
// for one.
func (d *daemon) cmdSend(args []string) wire.Result {
	jsonOut, mode := false, "now"
	for len(args) > 0 && strings.HasPrefix(args[0], "-") {
		switch args[0] {
		case "--json":
			jsonOut = true
		case "--queue":
			mode = "queue"
		case "--force":
			mode = "force"
		case "--now":
			mode = "now"
		default:
			return wire.Result{Err: []string{"send: unknown option: " + args[0]}, Code: 2, Kind: wire.KindBadRequest}
		}
		args = args[1:]
	}
	if len(args) == 0 {
		return wire.Result{Err: []string{"send: NAME and TEXT are required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if len(args) < 2 {
		return wire.Result{Err: []string{"send: TEXT is required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if len(args) > 2 {
		return wire.Result{Err: []string{"send: one TEXT argument (quote text with spaces)"}, Code: 2, Kind: wire.KindBadRequest}
	}
	name, text := args[0], args[1]
	if !validName(name) {
		return wire.Result{Err: []string{"send: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
	}
	answer := func(sent, queued, refused bool, reason string) []string {
		body, err := json.Marshal(sendJSON{Session: name, Sent: sent, Queued: queued, Refused: refused, Reason: reason})
		if err != nil {
			return nil
		}
		return []string{string(body)}
	}
	refuse := func(kind wire.Kind, code int, reason string, refused bool) wire.Result {
		if jsonOut {
			return wire.Result{Out: answer(false, false, refused, reason), Code: code, Kind: kind}
		}
		return wire.Result{Err: []string{"send: " + reason}, Code: code, Kind: kind}
	}

	// A queued message never holds the daemon lock while it waits: the queue
	// answers now and a worker delivers it later from outside this request.
	if mode == "queue" {
		d.mu.Lock()
		sess, ok := d.store.get(name)
		tmux := d.tmux
		d.mu.Unlock()
		if !ok {
			return refuse(wire.KindUnknownSession, 1, "unknown session: "+name, false)
		}
		tmuxName := sess.Tmux
		if tmuxName == "" {
			tmuxName = "fb-" + name
		}
		if tmux == "" || !execOK(tmux, "has-session", "-t", tmuxName) {
			return refuse(wire.KindNotLive, 1, "session is not live: "+name, false)
		}
		ahead := d.outbox.enqueue(name, tmuxName, text)
		if ahead < 0 {
			return refuse(wire.KindFailed, 1, "the daemon is stopping; nothing was queued", false)
		}
		d.log("supd: send queued name=%s ahead=%d", name, ahead)
		if jsonOut {
			return wire.Result{Out: answer(false, true, false, "")}
		}
		return wire.Result{Out: []string{fmt.Sprintf("queued=yes session=%s ahead=%d", name, ahead)}}
	}

	// Resolve and prove liveness without the lock: the released recovery
	// below can wait, and the daemon must keep answering meanwhile.
	d.mu.Lock()
	sess, ok := d.store.get(name)
	tmux := d.tmux
	d.mu.Unlock()
	if !ok {
		return refuse(wire.KindUnknownSession, 1, "unknown session: "+name, false)
	}
	tmuxName := sess.Tmux
	if tmuxName == "" {
		tmuxName = "fb-" + name
	}
	if tmux == "" || !execOK(tmux, "has-session", "-t", tmuxName) {
		return refuse(wire.KindNotLive, 1, "session is not live: "+name, false)
	}
	// A released client is recoverable, not busy: press its retry key and
	// wait for the composer before deciding the message can be typed.
	if mode != "force" && paneStateOf(paneText(tmux, tmuxName)) == stateReleased {
		if _, err := d.waitComposerFor(tmuxName, readyWait()); err != nil {
			return refuse(wire.KindTimeout, 1, err.Error(), false)
		}
	}
	// The composer check and the paste are one step under the lock, so two
	// sends to the same session cannot interleave their text. The settlement
	// sleeps and retries, so it runs without the lock (#670).
	d.mu.Lock()
	if mode != "force" && paneStateOf(paneText(d.tmux, tmuxName)) != stateComposer {
		d.mu.Unlock()
		return refuse(wire.KindFailed, 1, "session is busy; nothing was sent (pass --queue to deliver it when the session idles, or --force to type it into the busy pane)", false)
	}
	pasteErr := pasteExact(d.tmux, tmuxName, text)
	d.mu.Unlock()
	if pasteErr != nil {
		return wire.Result{Err: []string{"send: " + pasteErr.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	if res := d.settlePaste("send", name, tmuxName); res.Code != 0 {
		if jsonOut {
			d.mu.Lock()
			reason, refused := "", false
			if d.refusal != nil && d.refusal.Session == name {
				reason, refused = d.refusal.Sentence, true
			}
			d.mu.Unlock()
			if reason == "" && len(res.Err) > 0 {
				reason = strings.TrimPrefix(res.Err[0], "send: ")
			}
			return wire.Result{Out: answer(false, false, refused, reason), Code: res.Code}
		}
		return res
	}
	d.mu.Lock()
	d.recordEvent(name, "", "sent", "")
	d.mu.Unlock()
	if jsonOut {
		return wire.Result{Out: answer(true, false, false, "")}
	}
	return wire.Result{Out: []string{"sent=yes session=" + name}}
}
