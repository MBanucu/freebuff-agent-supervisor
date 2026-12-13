package main

import (
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"strings"
)

// `send` and a start's --text, as verbs. When and how the text reaches the
// pane is the sender's (#746); this file decides which verbs ask for it and
// how their answer reads.

// startText types a start's --text after its pane is committed. A pane that
// never accepted the text leaves no session behind, while a refused one keeps
// its row so `status` can explain it: a start that never typed anything is not
// a session (#600), but a refusal is.
func (d *daemon) startText(verb, name, tmuxName, text string) wire.Result {
	if _, err := d.sender.waitComposer(tmuxName, readyWait()); err != nil {
		tmuxCall(d.tmux).KillSession(tmuxName)
		d.mu.Lock()
		from := "unknown"
		if sess, ok := d.store.get(name); ok {
			from = sess.State
			d.store.drop(name)
		}
		// A pane that never took the text leaves no session, so the row goes
		// through the same commit as any other mutation: the drop is journaled
		// before the snapshot stops holding the row (#750).
		if dropErr := d.commit(name, from, "dropped", err.Error()); dropErr != nil {
			d.log("supd: start name=%s: %v", name, dropErr)
		}
		d.recordRefusal(name, err.Error())
		d.mu.Unlock()
		return withVerb(verb, wire.Result{Err: []string{err.Error()}, Code: 1, Kind: wire.KindTimeout})
	}
	res := d.sender.send(SendNow, name, tmuxName, text)
	if res.Code != 0 && res.Kind != wire.KindVendorRefusal {
		d.mu.Lock()
		d.recordRefusal(name, res.Err[0])
		d.mu.Unlock()
	}
	return withVerb(verb, res)
}

// markRefused records a vendor refusal and stops the pane that showed it: the
// ledger and the journal as recordRefusal writes them, and the row as well,
// because this refusal is what its session now reads (see refusal in daemon.go
// for what each place owns). The caller holds d.mu.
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
	tmuxCall(d.tmux).KillSession(tmuxName)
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
	jsonOut, mode := false, SendNow
	for len(args) > 0 && strings.HasPrefix(args[0], "-") {
		switch args[0] {
		case "--json":
			jsonOut = true
		case "--queue":
			mode = SendQueue
		case "--force":
			mode = SendForce
		case "--now":
			mode = SendNow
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
	if mode == SendQueue {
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
		if tmux == "" || !tmuxCall(tmux).HasSession(tmuxName) {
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
	if tmux == "" || !tmuxCall(tmux).HasSession(tmuxName) {
		return refuse(wire.KindNotLive, 1, "session is not live: "+name, false)
	}
	// A released client is recoverable, not busy: press its retry key and
	// wait for the composer before the sender decides the message can be
	// typed. The wait runs outside the pane lock.
	if mode != SendForce && ReadScreen(paneText(tmux, tmuxName)).State == StateReleased {
		if _, err := d.sender.waitComposer(tmuxName, readyWait()); err != nil {
			return refuse(wire.KindTimeout, 1, err.Error(), false)
		}
	}
	res := d.sender.send(mode, name, tmuxName, text)
	if res.Code != 0 {
		if jsonOut {
			d.mu.Lock()
			reason, refused := "", false
			if d.refusal != nil && d.refusal.Session == name {
				reason, refused = d.refusal.Sentence, true
			}
			d.mu.Unlock()
			if reason == "" && len(res.Err) > 0 {
				reason = res.Err[0]
			}
			return wire.Result{Out: answer(false, false, refused, reason), Code: res.Code}
		}
		return withVerb("send", res)
	}
	if jsonOut {
		return wire.Result{Out: answer(true, false, false, "")}
	}
	return wire.Result{Out: []string{"sent=yes session=" + name}}
}
