package main

// A queued send (#659). `send --queue` answers at once and the daemon types the
// message when the target is next at its composer, instead of making the caller
// wait out a turn. This is the difference between an instruction and a note:
// a busy pane is not a reason to fail a message that can be delivered later,
// and an MCP client has its own request timeout, shorter than a long turn.
//
// The queue lives in memory. A daemon restart drops what was not delivered,
// because a message is about the session that was live when it was queued; the
// log names every drop. Messages for one session are delivered in order, one at
// a time: the paste makes the pane busy, so the next waits for the next rest.

import (
	"sync"
	"time"
)

type outbox struct {
	d       *daemon
	mu      sync.Mutex
	pending map[string][]string
	running map[string]bool
	stopped bool
}

func newOutbox(d *daemon) *outbox {
	return &outbox{
		d:       d,
		pending: make(map[string][]string),
		running: make(map[string]bool),
	}
}

// enqueue appends one message and starts the session's worker when none runs.
// It answers the number of messages ahead of this one, so a caller can tell an
// idle delivery from one behind a turn.
func (o *outbox) enqueue(name, tmuxName, text string) int {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.stopped {
		return -1
	}
	o.pending[name] = append(o.pending[name], text)
	ahead := len(o.pending[name]) - 1
	if !o.running[name] {
		o.running[name] = true
		go o.flush(name, tmuxName)
	}
	return ahead
}

// flush delivers the session's queue until it is empty or the session is gone.
func (o *outbox) flush(name, tmuxName string) {
	for {
		text, ok := o.next(name)
		if !ok {
			return
		}
		if !o.awaitComposer(name, tmuxName) {
			o.dropSession(name)
			o.d.log("supd: queued send name=%s dropped: the session is not live", name)
			return
		}
		if err := pasteExact(o.d.tmux, tmuxName, text); err != nil {
			o.d.log("supd: queued send name=%s: %v", name, err)
			continue
		}
		time.Sleep(200 * time.Millisecond)
		o.afterPaste(name, tmuxName)
	}
}

// next pops one message; when none is left it also retires the worker, so a
// later enqueue starts a fresh one.
func (o *outbox) next(name string) (string, bool) {
	o.mu.Lock()
	defer o.mu.Unlock()
	queue := o.pending[name]
	if len(queue) == 0 {
		delete(o.pending, name)
		delete(o.running, name)
		return "", false
	}
	text := queue[0]
	if len(queue) == 1 {
		o.pending[name] = nil
	} else {
		o.pending[name] = queue[1:]
	}
	return text, true
}

// awaitComposer waits until the pane shows its input composer, or until the
// pane is gone. It never gives up on a busy session: that is the promise of
// --queue. Each turn of the loop uses the same state machine as a direct send,
// so a released client is retried rather than waited on forever. The daemon
// lock is not held, so status, tail and another send keep answering.
func (o *outbox) awaitComposer(name, tmuxName string) bool {
	for {
		o.mu.Lock()
		stopped := o.stopped
		o.mu.Unlock()
		if stopped {
			return false
		}
		o.d.mu.Lock()
		_, known := o.d.store.get(name)
		tmux := o.d.tmux
		o.d.mu.Unlock()
		if !known || tmux == "" || !execOK(tmux, "has-session", "-t", tmuxName) {
			return false
		}
		if _, err := o.d.waitComposerFor(tmuxName, 30*time.Second); err == nil {
			return true
		}
	}
}

// afterPaste records the delivery and, when the paste drew a vendor sentence,
// marks the session refused and stops it exactly as a direct send does.
func (o *outbox) afterPaste(name, tmuxName string) {
	o.d.mu.Lock()
	defer o.d.mu.Unlock()
	if sentence := refusalInPane(paneText(o.d.tmux, tmuxName)); sentence != "" {
		o.d.markRefused(name, tmuxName, sentence)
		return
	}
	o.d.clearRefusal(name)
	o.d.journal.append(name, "", "sent", "queued")
	o.d.log("supd: queued send delivered name=%s", name)
}

// dropSession removes what is still queued for a session that stopped.
func (o *outbox) dropSession(name string) {
	o.mu.Lock()
	defer o.mu.Unlock()
	delete(o.pending, name)
	// running stays set until flush observes the empty queue and retires it;
	// the wait it is in checks the store and ends when the pane is gone.
}

func (o *outbox) close() {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.stopped = true
	o.pending = make(map[string][]string)
}
