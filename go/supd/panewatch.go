package main

// Watching a pane without polling it (#621). `wait`, `tail --follow` and the
// dashboard learned about a pane by capturing it on a timer; tmux can say when
// the pane produces output and when it goes quiet, so this file turns those
// alerts into events and lets tmux, not a ticker, wake the daemon.
//
// The mechanism, and why each piece is needed in tmux 3.8:
//
//   - `monitor-activity on` and `monitor-silence SECONDS` are window options
//     that make tmux notice output and quiet. Turning them on is not enough:
//     `activity-action` and `silence-action` default to `other`, which excludes
//     the session's current window. A daemon pane is the only window of a
//     detached session, so it is always current and would never alert; both
//     actions are set to `any` for the watched session.
//   - `alert-activity` and `alert-silence` are the hooks tmux runs when those
//     alerts fire. Each is set on the session and runs `wait-for -S CHANNEL`,
//     a tmux command, so the hook needs no shell. The watcher itself blocks in
//     `tmux wait-for CHANNEL`; there is no capture, sleep or ticker anywhere.
//   - tmux latches an alert per window until a client views the window again
//     (`WINLINK_ACTIVITY`/`WINLINK_SILENCE`). A detached pane is never viewed,
//     so the first burst would be the only event ever delivered. The watcher
//     therefore keeps one control-mode client attached (`tmux -C attach`):
//     it draws nothing, takes no input and does not resize the window (tmux
//     3.8 sizes control clients to the session), but the window now counts as
//     viewed and every burst alerts again, which is what #620's stream needs.
//     That client also leaves when the session is destroyed, and its exit is
//     how a dead session closes the event channel.
//   - `tmux wait-for -S` before anyone is waiting leaves the channel unlocked,
//     so the next waiter returns at once; starting the waiters after the hooks
//     cannot lose an alert, and a second `-S` is what locks it again.
//
// The watcher reads no pane text and decides nothing about idle or busy: it
// reports that output happened or that the pane has been quiet for the
// configured interval. Deciding when a capture is justified is #622's job, and
// nothing here is wired into the daemon, the CLI or the dashboard.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// PaneEvent is one transition tmux reported for a pane. The JSON tags are the
// `watch` stream's `P` frame (#622): the session is the tmux name, `fb-NAME`.
type PaneEvent struct {
	Session string `json:"session"`
	// Kind is "activity" when the pane produced output and "silence" when it
	// has been quiet for the watched interval.
	Kind string    `json:"kind"`
	At   time.Time `json:"at"`
}

const (
	paneKindActivity = "activity"
	paneKindSilence  = "silence"
	// paneSilenceSeconds is the quiet period handed to monitor-silence. tmux
	// fires alert-silence once per quiet stretch, not once per second.
	paneSilenceSeconds = 2
)

// paneWatch is one running watch. A watch is shared: a second start for the
// same root and session returns the same channel instead of arming a second
// set of hooks, and the last stop removes it.
type paneWatch struct {
	key       string
	root      string
	session   string
	tmux      string
	events    chan PaneEvent
	activity  string
	silence   string
	refs      int
	ctx       context.Context
	cancel    context.CancelFunc
	done      chan struct{}
	keeperFor chan struct{}
	stdin     io.WriteCloser
	closeOnce sync.Once
	wg        sync.WaitGroup
}

// paneWatches coalesces watchers by root and session. One daemon per machine
// already owns the sessions, but the root keeps two roots watching a
// same-named session apart, and the key keeps the hooks from being armed
// twice for one pane.
var paneWatches = struct {
	sync.Mutex
	byKey map[string]*paneWatch
}{byKey: make(map[string]*paneWatch)}

// paneWatchSeq makes every watch's channels unique. A channel that outlived
// its watch is unlocked, so a reused name would hand the next watch a stale
// event the moment it starts waiting.
var paneWatchSeq atomic.Uint64

// startPaneWatch registers tmux monitoring for the session and returns events
// until stop is called. It does not poll: tmux's alert hooks signal the
// channels this watcher blocks in, and the watcher only translates a wakeup
// into a PaneEvent. Stop is idempotent, removes the hooks and the waiter and
// leaves the tmux session itself alone. A session that disappears closes the
// channel.
//
// session is the tmux session name (the daemon's `fb-NAME`). root keeps two
// roots apart; it is not otherwise read.
func startPaneWatch(root, session string) (<-chan PaneEvent, func(), error) {
	if session == "" {
		return nil, nil, errors.New("pane watch: session is required")
	}
	tmux := tmuxBin()
	if tmux == "" {
		return nil, nil, errors.New("pane watch: no tmux found (set FREEBUFF_TMUX)")
	}

	key := root + "\x00" + session
	paneWatches.Lock()
	if w, ok := paneWatches.byKey[key]; ok {
		w.refs++
		paneWatches.Unlock()
		return w.events, w.stopper(), nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	w := &paneWatch{
		key:       key,
		root:      root,
		session:   session,
		tmux:      tmux,
		events:    make(chan PaneEvent, 16),
		refs:      1,
		ctx:       ctx,
		cancel:    cancel,
		done:      make(chan struct{}),
		keeperFor: make(chan struct{}),
	}
	w.activity, w.silence = paneChannels(root, session)
	if err := w.start(); err != nil {
		paneWatches.Unlock()
		// The takeoff may have armed the hooks or the client before it
		// failed; close undoes both and never reports an error of its own.
		w.close()
		return nil, nil, err
	}
	paneWatches.byKey[key] = w
	paneWatches.Unlock()
	return w.events, w.stopper(), nil
}

// paneChannels derives the two channel names for one watch from the root and
// session, with a per-watch counter: the names are unique but carry nothing a
// reader could mistake for a tmux target.
func paneChannels(root, session string) (activity, silence string) {
	nonce := strconv.FormatUint(paneWatchSeq.Add(1), 10)
	sum := sha256.Sum256([]byte(root + "\x00" + session + "\x00" + nonce))
	base := "supd-" + hex.EncodeToString(sum[:8])
	return base + "-activity", base + "-silence"
}

// start checks the session, arms the waiters and the control client, then
// registers the tmux options and hooks. The order matters in one direction
// only: no hook exists until the watcher is ready to consume its signal, and a
// signal posted early is remembered by tmux anyway.
func (w *paneWatch) start() error {
	if err := runTmux(w.tmux, "has-session", "-t", w.session); err != nil {
		return fmt.Errorf("pane watch: session %s is not live", w.session)
	}

	w.wg.Add(2)
	go w.await(paneKindActivity, w.activity)
	go w.await(paneKindSilence, w.silence)

	// The control client is the "viewer" that keeps tmux re-arming its alert
	// flags, and the process whose exit closes the channel when the session
	// dies. Its stdin stays open for the life of the watch: closing it is
	// stop's way of detaching the client, which is a plain EOF rather than a
	// signal, so the session is left exactly as it was. The context belongs to
	// the waiters; killing this client would be a kill, not a detach.
	cmd := exec.Command(w.tmux, "-C", "attach-session", "-t", w.session)
	cmd.Stdout, cmd.Stderr = io.Discard, io.Discard
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return fmt.Errorf("pane watch: attach %s: %v", w.session, err)
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("pane watch: attach %s: %v", w.session, err)
	}
	w.stdin = stdin
	w.wg.Add(1)
	go func() {
		defer w.wg.Done()
		_ = cmd.Wait()
		close(w.keeperFor)
	}()
	// The client is the death notice, not part of the event path: when it
	// goes, the watch is over.
	go func() {
		select {
		case <-w.keeperFor:
			w.close()
		case <-w.done:
		}
	}()

	// Window options, because monitor-activity and monitor-silence are window
	// options; the two actions and the hooks are session options.
	for _, args := range [][]string{
		{"set-option", "-w", "-t", w.session, "monitor-activity", "on"},
		{"set-option", "-w", "-t", w.session, "monitor-silence", strconv.Itoa(paneSilenceSeconds)},
		{"set-option", "-t", w.session, "activity-action", "any"},
		{"set-option", "-t", w.session, "silence-action", "any"},
		{"set-hook", "-t", w.session, "alert-activity", "wait-for -S " + w.activity},
		{"set-hook", "-t", w.session, "alert-silence", "wait-for -S " + w.silence},
	} {
		if err := runTmux(w.tmux, args...); err != nil {
			return fmt.Errorf("pane watch: %v", err)
		}
	}
	return nil
}

// await blocks in `tmux wait-for` until tmux's hook signals the channel, and
// reports one event per wakeup. It exits when the watch closes, or when tmux
// can no longer answer: the keeper then reports the dead session.
func (w *paneWatch) await(kind, channel string) {
	defer w.wg.Done()
	for {
		if err := exec.CommandContext(w.ctx, w.tmux, "wait-for", channel).Run(); err != nil {
			return
		}
		if !w.emit(PaneEvent{Session: w.session, Kind: kind, At: time.Now()}) {
			return
		}
	}
}

// emit hands one event to the reader, or gives up if the watch is closing.
// Nothing sends on w.events after close returns (it waits for every waiter),
// so closing the channel cannot race a send.
func (w *paneWatch) emit(ev PaneEvent) bool {
	select {
	case w.events <- ev:
		return true
	case <-w.done:
		return false
	}
}

// stopper is the stop function handed to one caller. Calling it twice is the
// same as calling it once, so a caller that defers it and also calls it
// explicitly cannot steal a reference from another caller.
func (w *paneWatch) stopper() func() {
	var once sync.Once
	return func() {
		once.Do(w.release)
	}
}

// release drops this caller's reference and, when none are left, removes the
// watch from tmux and closes the channel.
func (w *paneWatch) release() {
	paneWatches.Lock()
	if w.refs > 0 {
		w.refs--
	}
	last := w.refs == 0
	paneWatches.Unlock()
	if last {
		w.close()
	}
}

// close tears the watch down once: the hooks and options it set are removed,
// the waiter and the control client are stopped, and the event channel is
// closed after every sender has returned.
func (w *paneWatch) close() {
	w.closeOnce.Do(func() {
		paneWatches.Lock()
		if paneWatches.byKey[w.key] == w {
			delete(paneWatches.byKey, w.key)
		}
		paneWatches.Unlock()

		w.unhook()
		close(w.done)
		w.cancel()
		if w.stdin != nil {
			_ = w.stdin.Close()
		}
		w.wg.Wait()
		close(w.events)
	})
}

// unhook removes exactly what start set. It is best-effort: a session that
// died has nothing left to unhook, and that is the case the close path is
// usually running for.
func (w *paneWatch) unhook() {
	for _, hook := range []string{"alert-activity", "alert-silence"} {
		runTmuxQuiet(w.tmux, "set-hook", "-u", "-t", w.session, hook)
	}
	for _, option := range []string{"activity-action", "silence-action"} {
		runTmuxQuiet(w.tmux, "set-option", "-u", "-t", w.session, option)
	}
	for _, option := range []string{"monitor-activity", "monitor-silence"} {
		runTmuxQuiet(w.tmux, "set-option", "-u", "-w", "-t", w.session, option)
	}
}

func runTmux(tmux string, args ...string) error {
	out, err := exec.Command(tmux, args...).CombinedOutput()
	if err != nil {
		if msg := strings.TrimSpace(string(out)); msg != "" {
			return fmt.Errorf("tmux %s: %s", args[0], msg)
		}
		return fmt.Errorf("tmux %s: %v", args[0], err)
	}
	return nil
}

func runTmuxQuiet(tmux string, args ...string) {
	_ = exec.Command(tmux, args...).Run()
}
