package main

// Idle notifications (#655). A session can subscribe to another session's
// turns: when the watched pane finishes a turn and comes back to its at-rest
// composer, the daemon types one line into the subscriber's chat. This is the
// same screen rule `wait` uses (#614, #633), but it is edge-triggered by the
// pane watcher instead of a caller: nothing polls, and a subscription is a
// reader of the shared pane feed.
//
// The line is the one the supervisor uses when a person watches a board:
//
//	2026-12-04 23:34:42.123    agent-603 is idling
//
// Subscriptions are held in the root (`.supd.subscriptions`), unlike a
// `subscribe` reader: a daemon restart must not silently end a supervisor's
// watch. A pair whose sessions are no longer live is dropped at that restart.

import (
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"os"
	"strings"
	"sync"
	"time"
)

// notifyPending is the one line a subscription can hold while its delivery is
// in flight. A notification is typed immediately (#679), so a line that finds
// the previous one still being pasted is news that has already been overtaken;
// it is dropped with a log line rather than pasted late and out of order.
const notifyPending = 1

// notifySub is one subscriber watching one session. stop is closed by remove
// (or by the daemon's own close); pending carries the one line the deliver
// goroutine types.
type notifySub struct {
	subscriber string
	target     string
	subTmux    string
	targetTmux string
	reader     *paneReader
	pending    chan string
	stop       chan struct{}
	once       sync.Once
}

func (s *notifySub) halt() {
	s.once.Do(func() { close(s.stop) })
}

// notifyRecord is one line of the root file. Only the pair is stored: tmux
// names are resolved when the subscription is armed, and the event kind is
// fixed at idle for now.
type notifyRecord struct {
	Subscriber string `json:"subscriber"`
	Session    string `json:"session"`
}

type notifier struct {
	d    *daemon
	path string
	mu   sync.Mutex
	subs map[string]map[string]*notifySub // subscriber -> target -> subscription
}

func newNotifier(d *daemon, path string) *notifier {
	return &notifier{d: d, path: path, subs: make(map[string]map[string]*notifySub)}
}

// notificationLine is the message a subscriber receives. The clock is local:
// it is the caller's own supervisor time, not the journal's UTC stamp.
func notificationLine(at time.Time, target string) string {
	return fmt.Sprintf("%s    %s is idling", at.Format("2006-01-02 15:04:05.000"), target)
}

// cmdNotify registers one subscription. Both sessions must be live now: a
// subscription to a pane that is gone would never fire, and a subscriber with
// no chat has nowhere to receive the line.
func (d *daemon) cmdNotify(args []string) wire.Result {
	as, target := "", ""
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--as":
			if i+1 >= len(args) || args[i+1] == "" {
				return wire.Result{Err: []string{"notify: --as needs a session"}, Code: 2, Kind: wire.KindBadRequest}
			}
			as = args[i+1]
			i++
		case "--session":
			if i+1 >= len(args) || args[i+1] == "" {
				return wire.Result{Err: []string{"notify: --session needs a session"}, Code: 2, Kind: wire.KindBadRequest}
			}
			target = args[i+1]
			i++
		default:
			return wire.Result{Err: []string{"notify: unknown option: " + args[i]}, Code: 2, Kind: wire.KindBadRequest}
		}
	}
	if as == "" || target == "" {
		return wire.Result{Err: []string{"notify: --as SUBSCRIBER and --session SESSION are required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if !validName(as) || !validName(target) {
		return wire.Result{Err: []string{"notify: invalid name"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if as == target {
		return wire.Result{Err: []string{"notify: a session cannot subscribe to itself"}, Code: 2, Kind: wire.KindBadRequest}
	}
	_, subTmux, res := d.paneOf("notify", as)
	if res.Code != 0 {
		return res
	}
	_, targetTmux, res := d.paneOf("notify", target)
	if res.Code != 0 {
		return res
	}
	if d.notifier == nil {
		return wire.Result{Err: []string{"notify: the daemon has no notifier"}, Code: 1, Kind: wire.KindFailed}
	}
	d.notifier.add(as, target, subTmux, targetTmux)
	return wire.Result{Out: []string{fmt.Sprintf("notify=on subscriber=%s session=%s", as, target)}}
}

// cmdUnnotify removes a pair. An absent pair is not an error: a tool that
// repeats itself after a reconnect should not fail on the second call.
func (d *daemon) cmdUnnotify(args []string) wire.Result {
	as, target := "", ""
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--as":
			if i+1 >= len(args) || args[i+1] == "" {
				return wire.Result{Err: []string{"unnotify: --as needs a session"}, Code: 2, Kind: wire.KindBadRequest}
			}
			as = args[i+1]
			i++
		case "--session":
			if i+1 >= len(args) || args[i+1] == "" {
				return wire.Result{Err: []string{"unnotify: --session needs a session"}, Code: 2, Kind: wire.KindBadRequest}
			}
			target = args[i+1]
			i++
		default:
			return wire.Result{Err: []string{"unnotify: unknown option: " + args[i]}, Code: 2, Kind: wire.KindBadRequest}
		}
	}
	if as == "" || target == "" {
		return wire.Result{Err: []string{"unnotify: --as SUBSCRIBER and --session SESSION are required"}, Code: 2, Kind: wire.KindBadRequest}
	}
	if d.notifier == nil {
		return wire.Result{Err: []string{"unnotify: the daemon has no notifier"}, Code: 1, Kind: wire.KindFailed}
	}
	if !d.notifier.remove(as, target) {
		return wire.Result{Err: []string{"unnotify: no subscription: " + as + " watches " + target}, Code: 1, Kind: wire.KindUnknownSession}
	}
	return wire.Result{Out: []string{fmt.Sprintf("notify=off subscriber=%s session=%s", as, target)}}
}

// cmdNotifications lists the armed pairs, one line each, sorted by the order
// the subscriber names were added in is not stable; the list is short and a
// caller only needs the set.
func (d *daemon) cmdNotifications(args []string) wire.Result {
	if len(args) != 0 {
		return wire.Result{Err: []string{"notifications: unknown option: " + args[0]}, Code: 2, Kind: wire.KindBadRequest}
	}
	if d.notifier == nil {
		return wire.Result{}
	}
	var lines []string
	for _, sub := range d.notifier.list() {
		lines = append(lines, fmt.Sprintf("subscriber=%s session=%s event=idle", sub.subscriber, sub.target))
	}
	return wire.Result{Out: lines}
}

// add arms a pair, or leaves an existing one alone. A repeated subscribe is
// how an agent recovers from a lost answer, so it is idempotent.
func (n *notifier) add(subscriber, target, subTmux, targetTmux string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if _, ok := n.subs[subscriber][target]; ok {
		return
	}
	if n.subs[subscriber] == nil {
		n.subs[subscriber] = make(map[string]*notifySub)
	}
	sub := &notifySub{
		subscriber: subscriber,
		target:     target,
		subTmux:    subTmux,
		targetTmux: targetTmux,
		pending:    make(chan string, notifyPending),
		stop:       make(chan struct{}),
	}
	// The reader is attached before the feed starts, so the first silence
	// after the subscription is seen instead of being missed.
	sub.reader = n.d.panes.attach(target)
	n.subs[subscriber][target] = sub
	n.saveLocked()
	n.d.panes.ensure(target, targetTmux)
	go n.watch(sub)
	go n.deliver(sub)
	n.d.log("supd: notify subscriber=%s session=%s", subscriber, target)
}

// remove ends a pair. It answers false when the pair was not armed.
func (n *notifier) remove(subscriber, target string) bool {
	n.mu.Lock()
	sub, ok := n.subs[subscriber][target]
	if ok {
		delete(n.subs[subscriber], target)
		if len(n.subs[subscriber]) == 0 {
			delete(n.subs, subscriber)
		}
		n.saveLocked()
	}
	n.mu.Unlock()
	if !ok {
		return false
	}
	sub.halt()
	n.d.panes.detach(sub.reader)
	n.d.log("supd: unnotify subscriber=%s session=%s", subscriber, target)
	return true
}

// dropSession ends every subscription whose subscriber or target is the
// named session. A stopped pane has no chat to type into and cannot idle.
func (n *notifier) dropSession(name string) {
	n.mu.Lock()
	var gone [][2]string
	for subscriber, targets := range n.subs {
		for target := range targets {
			if subscriber == name || target == name {
				gone = append(gone, [2]string{subscriber, target})
			}
		}
	}
	n.mu.Unlock()
	for _, pair := range gone {
		n.remove(pair[0], pair[1])
	}
}

func (n *notifier) list() []*notifySub {
	n.mu.Lock()
	defer n.mu.Unlock()
	var subs []*notifySub
	for _, targets := range n.subs {
		for _, sub := range targets {
			subs = append(subs, sub)
		}
	}
	return subs
}

func (n *notifier) close() {
	n.mu.Lock()
	var subs []*notifySub
	for subscriber, targets := range n.subs {
		for _, sub := range targets {
			subs = append(subs, sub)
		}
		delete(n.subs, subscriber)
	}
	n.mu.Unlock()
	for _, sub := range subs {
		sub.halt()
		n.d.panes.detach(sub.reader)
	}
}

// watch turns the target's silence into one line per finished turn. The
// at-rest composer alone is not a turn: a resize, the status line's clock or a
// keystroke in another client redraws that same screen, and calling each one a
// finished turn tells every subscriber the agent is idling although it never
// ran (#724). So `turnSeen` records that an activity capture showed the client
// drawing a turn; a silence at the composer notifies only while it is set, and
// clears it with `idle` so the same turn is announced once. A long turn emits
// many activity events and the pane is captured only until the first shows a
// turn, not once per event. `idle` still latches, because a redraw of the
// at-rest composer must not reopen the turn that just ended.
func (n *notifier) watch(sub *notifySub) {
	idle := false
	turnSeen := false
	for {
		select {
		case ev := <-sub.reader.ch:
			// New output starts another turn: the idle latch must open again,
			// or only the first turn after subscribing would ever notify.
			if ev.Kind == paneKindActivity {
				idle = false
				// One capture per turn is enough; a turn that keeps drawing
				// already has its record.
				if turnSeen {
					continue
				}
				text := paneText(n.d.tmux, sub.targetTmux)
				lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
				if paneBusy(lines) || paneStateOf(text) == stateBusy {
					turnSeen = true
				}
				continue
			}
			if ev.Kind != paneKindSilence {
				continue
			}
			text := paneText(n.d.tmux, sub.targetTmux)
			lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
			if !paneIdle(lines) {
				idle = false
				continue
			}
			if !turnSeen || idle {
				continue
			}
			idle = true
			turnSeen = false
			line := notificationLine(time.Now(), sub.target)
			select {
			case sub.pending <- line:
			default:
				n.d.log("supd: notify subscriber=%s session=%s: delivery still in flight, dropped %q",
					sub.subscriber, sub.target, line)
			}
		case <-sub.reader.dead:
			n.remove(sub.subscriber, sub.target)
			return
		case <-sub.stop:
			return
		}
	}
}

// deliver types the line as soon as the watcher produces it, the way
// `send --force` types into a pane (#679). A notification is news about the
// watched session, not a task for the subscriber: it does not wait for the
// subscriber's composer, and a subscriber in a turn receives it in the middle
// of that turn instead of losing it to a timeout.
func (n *notifier) deliver(sub *notifySub) {
	for {
		select {
		case line := <-sub.pending:
			if subStopped(sub) {
				return
			}
			if err := pasteExact(n.d.tmux, sub.subTmux, line); err != nil {
				if subStopped(sub) {
					return
				}
				if n.d.tmux == "" || !execOK(n.d.tmux, "has-session", "-t", sub.subTmux) {
					n.remove(sub.subscriber, sub.target)
					return
				}
				n.d.log("supd: notify subscriber=%s session=%s: %v",
					sub.subscriber, sub.target, err)
				continue
			}
			n.settle(sub)
			n.d.log("supd: notified subscriber=%s session=%s", sub.subscriber, sub.target)
		case <-sub.stop:
			return
		}
	}
}

// settle is the one look after the paste that a send also makes: a client
// released by the force-paste has already saved the line, so the dialog's own
// retry key is what starts the turn (#677). A notification never records a
// refusal or stops a session — it is a note from a watcher, not a task.
func (n *notifier) settle(sub *notifySub) {
	time.Sleep(200 * time.Millisecond)
	if paneStateOf(paneText(n.d.tmux, sub.subTmux)) != stateReleased {
		return
	}
	if err := n.d.retryReleasedAfterPaste(sub.subTmux); err != nil {
		n.d.log("supd: notify subscriber=%s session=%s: %v", sub.subscriber, sub.target, err)
	}
}

// subStopped makes an unnotify win over a delivery that is already pasting.
func subStopped(sub *notifySub) bool {
	select {
	case <-sub.stop:
		return true
	default:
		return false
	}
}

func (n *notifier) saveLocked() {
	var records []notifyRecord
	for subscriber, targets := range n.subs {
		for target := range targets {
			records = append(records, notifyRecord{Subscriber: subscriber, Session: target})
		}
	}
	body := ""
	for _, rec := range records {
		line, err := json.Marshal(rec)
		if err != nil {
			continue
		}
		body += string(line) + "\n"
	}
	if err := os.WriteFile(n.path, []byte(body), 0o600); err != nil {
		n.d.log("supd: cannot write the subscriptions: %v", err)
	}
}

// restore arms the pairs a previous daemon left in the root. A pair whose
// sessions are gone is not restored: the file is rewritten with the live set,
// so a stale subscription does not accumulate.
func (n *notifier) restore() {
	raw, err := os.ReadFile(n.path)
	if err != nil {
		return
	}
	kept := make(map[string]map[string]bool)
	for _, line := range strings.Split(string(raw), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		var rec notifyRecord
		if err := json.Unmarshal([]byte(line), &rec); err != nil {
			n.d.log("supd: skipping a subscription line: %v", err)
			continue
		}
		if !validName(rec.Subscriber) || !validName(rec.Session) || rec.Subscriber == rec.Session {
			continue
		}
		if kept[rec.Subscriber] == nil {
			kept[rec.Subscriber] = make(map[string]bool)
		}
		kept[rec.Subscriber][rec.Session] = true
	}
	for subscriber, targets := range kept {
		for target := range targets {
			_, subTmux, res := n.d.paneOf("notify", subscriber)
			if res.Code != 0 {
				continue
			}
			_, targetTmux, res := n.d.paneOf("notify", target)
			if res.Code != 0 {
				continue
			}
			n.add(subscriber, target, subTmux, targetTmux)
		}
	}
	n.mu.Lock()
	n.saveLocked()
	n.mu.Unlock()
}
