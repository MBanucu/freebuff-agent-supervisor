package main

// Typing into a session. Three callers ask the daemon to put text in a pane:
// `send` in its three modes, the queue behind `send --queue`, and the idle
// notifier. They differ only in when they type and in what a vendor refusal
// means, so the wait, the paste, the one look after it and the released-client
// retry live here once, behind one lock per pane.
//
// The caller supplies the text; this file composes nothing: no prefix, no task,
// no template (#602).

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"freebuff-agent-supervisor/go/internal/wire"
)

const composerPoll = 250 * time.Millisecond

// releasedRetryGap spaces the Enters pressed into a released client. The
// dialog prints its own retry key, and pressing it on every poll would hammer
// a modal that is not moving.
const (
	releasedRetryGap = 8 * time.Second
	releasedPressMax = 3
)

// releasedRetryWait bounds the post-paste retry. The client saves the message
// before it draws the released dialog, so one Enter is enough to let it start
// the session; this is how long the dialog gets to leave the screen before the
// send says the message did not land. A test may shorten it.
var releasedRetryWait = 5 * time.Second

// busySentence is the answer to a send that found the pane in a turn. It names
// the two modes that would have delivered the message anyway.
const busySentence = "session is busy; nothing was sent (pass --queue to deliver it when the session idles, or --force to type it into the busy pane)"

// SendMode is how a delivery treats a pane that is not at its composer.
// It is a mode rather than flags so each caller states one policy, and the
// sender decides everything else from it (AGENTS.md: no boolean policy
// parameters).
type SendMode int

const (
	// SendNow types only into a pane that is at its composer and refuses a
	// pane in a turn. `send` and a start's --text use it.
	SendNow SendMode = iota
	// SendQueue is the outbox's delivery: the queue already waited for the
	// composer, so the pane is typed when it is next at rest.
	SendQueue
	// SendForce types into the pane whatever it shows. `send --force` and an
	// idle notification use it, because their message must not wait.
	SendForce
)

// sender is the one place text reaches a pane. Everything that types takes the
// pane's lock around the paste and the look after it, so two deliveries to one
// pane cannot interleave their buffer, paste and Enter. The composer wait runs
// outside the lock: a pane in a turn must not hold up a forced line or a
// reader of another pane.
type sender struct {
	d *daemon

	mu    sync.Mutex
	panes map[string]*paneMutex
}

// paneMutex is one pane's lock with the count of deliveries waiting on it, so
// the map forgets a pane once nothing is typing into it.
type paneMutex struct {
	mu   sync.Mutex
	refs int
}

func newSender(d *daemon) *sender {
	return &sender{d: d, panes: make(map[string]*paneMutex)}
}

// lockPane serialises the paste and settle of one pane and answers the
// function that releases it.
func (s *sender) lockPane(tmuxName string) func() {
	s.mu.Lock()
	lock := s.panes[tmuxName]
	if lock == nil {
		lock = &paneMutex{}
		s.panes[tmuxName] = lock
	}
	lock.refs++
	s.mu.Unlock()
	lock.mu.Lock()
	return func() {
		lock.mu.Unlock()
		s.mu.Lock()
		lock.refs--
		if lock.refs == 0 {
			delete(s.panes, tmuxName)
		}
		s.mu.Unlock()
	}
}

// waitComposer polls the pane until the client shows its input composer, and
// returns its last capture when the deadline passes instead of typing into a
// client that is not taking input.
func (s *sender) waitComposer(tmuxName string, wait time.Duration) (string, error) {
	deadline := time.Now().Add(wait)
	presses := 0
	var pressed time.Time
	for {
		text := paneText(s.d.tmux, tmuxName)
		switch ReadScreen(text).State {
		case StateComposer:
			return text, nil
		case StateReleased:
			if presses < releasedPressMax && (pressed.IsZero() || time.Since(pressed) >= releasedRetryGap) {
				if err := tmuxCall(s.d.tmux).SendKeys(tmuxName, "Enter"); err == nil {
					presses++
					pressed = time.Now()
					s.d.log("supd: composer name=%s released, pressed Enter to retry", tmuxName)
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

// send delivers one message to one pane according to mode. The caller has
// already done whatever waiting its mode asks for; the paste and the look
// after it are this pane's alone while they run.
func (s *sender) send(mode SendMode, name, tmuxName, text string) wire.Result {
	unlock := s.lockPane(tmuxName)
	defer unlock()
	if mode == SendNow && ReadScreen(paneText(s.d.tmux, tmuxName)).State != StateComposer {
		return wire.Result{Err: []string{busySentence}, Code: 1, Kind: wire.KindFailed}
	}
	if err := s.paste(tmuxName, text); err != nil {
		return wire.Result{Err: []string{err.Error()}, Code: 1, Kind: wire.KindFailed}
	}
	return s.settle(mode, name, tmuxName)
}

// paste hands the bytes to tmux through a buffer and pastes it with bracketed
// paste, so newlines, quotes and leading dashes arrive unchanged.
func (s *sender) paste(tmuxName, text string) error {
	adapter := tmuxCall(s.d.tmux)
	buf := "supd-" + tmuxName
	if err := adapter.LoadBuffer(buf, text); err != nil {
		return err
	}
	if err := adapter.PasteBuffer(buf, tmuxName); err != nil {
		return err
	}
	return adapter.SendKeys(tmuxName, "Enter")
}

// settle is the one look after a paste. A vendor refusal stops the session; a
// released client is the other answer that means the text did not land. The
// release can appear only after the paste: the composer was on screen when the
// send was decided, and the client draws its retry dialog when it refuses the
// turn. The client has already saved the message, so the repair is one Enter
// and no second paste; an Enter that does not start the session is a failure,
// not a `sent=yes`. It takes d.mu itself for the records it writes, so the
// caller must not hold it.
func (s *sender) settle(mode SendMode, name, tmuxName string) wire.Result {
	time.Sleep(200 * time.Millisecond)
	screen := ReadScreen(paneText(s.d.tmux, tmuxName))
	if screen.Refusal != "" {
		return s.refusal(mode, name, tmuxName, screen.Refusal)
	}
	if screen.State == StateReleased {
		if err := s.retryReleased(tmuxName); err != nil {
			return wire.Result{Err: []string{err.Error()}, Code: 1, Kind: wire.KindFailed}
		}
		if screen := ReadScreen(paneText(s.d.tmux, tmuxName)); screen.Refusal != "" {
			return s.refusal(mode, name, tmuxName, screen.Refusal)
		}
	}
	s.recordDelivery(mode, name)
	return wire.Result{}
}

// refusal is the one outcome policy for a vendor sentence, stated per mode
// instead of at each caller. A send or a queued message is a task for the
// session, so the sentence is recorded and the refused pane stopped. A forced
// line is a note from a watcher, never a task, so it is only logged and the
// subscriber keeps its chat (#677).
func (s *sender) refusal(mode SendMode, name, tmuxName, sentence string) wire.Result {
	res := wire.Result{Err: []string{"refused: " + sentence}, Code: 1, Kind: wire.KindVendorRefusal}
	if mode == SendForce {
		s.d.log("supd: forced send name=%s: vendor refused: %s", name, sentence)
		return res
	}
	s.d.mu.Lock()
	s.d.markRefused(name, tmuxName, sentence)
	s.d.mu.Unlock()
	return res
}

// recordDelivery is what a landed message leaves behind, per mode: a direct
// send is an event, and a queued one is the same event with its reason. A
// notification is its own log line, written by the notifier.
func (s *sender) recordDelivery(mode SendMode, name string) {
	switch mode {
	case SendNow:
		s.d.mu.Lock()
		s.d.clearRefusal(name)
		s.d.recordEvent(name, "", "sent", "")
		s.d.mu.Unlock()
	case SendQueue:
		s.d.mu.Lock()
		s.d.clearRefusal(name)
		s.d.recordEvent(name, "", "sent", "queued")
		s.d.mu.Unlock()
		s.d.log("supd: queued send delivered name=%s", name)
	}
}

// retryReleased presses the dialog's own retry key once and waits for the
// released screen to go away. It never pastes the text again: the client saved
// it, and Enter is what starts the session with that saved message. A dialog
// that survives the retry is reported instead of being mistaken for a
// delivered message.
func (s *sender) retryReleased(tmuxName string) error {
	if err := tmuxCall(s.d.tmux).SendKeys(tmuxName, "Enter"); err != nil {
		return fmt.Errorf("released: cannot press Enter to retry: %v", err)
	}
	deadline := time.Now().Add(releasedRetryWait)
	for {
		time.Sleep(composerPoll)
		text := paneText(s.d.tmux, tmuxName)
		if text != "" && ReadScreen(text).State != StateReleased {
			s.d.log("supd: delivery name=%s released after paste, sent Enter to retry", tmuxName)
			return nil
		}
		if !time.Now().Before(deadline) {
			return fmt.Errorf("released: pressed Enter to retry, but the client still shows the released dialog after %s; the message was not sent", releasedRetryWait)
		}
	}
}

func paneText(bin, tmuxName string) string {
	out, err := tmuxCall(bin).CapturePane(tmuxName)
	if err != nil {
		return ""
	}
	return out
}

func readyWait() time.Duration {
	if v := os.Getenv("SUPD_READY_TIMEOUT_MS"); v != "" {
		if ms, err := strconv.Atoi(v); err == nil && ms > 0 {
			return time.Duration(ms) * time.Millisecond
		}
	}
	return 90 * time.Second
}

// withVerb puts a verb's name in front of a failure the sender answered, the
// way every other verb's error reads.
func withVerb(verb string, res wire.Result) wire.Result {
	if res.Code == 0 || len(res.Err) == 0 {
		return res
	}
	res.Err = []string{verb + ": " + res.Err[0]}
	return res
}
