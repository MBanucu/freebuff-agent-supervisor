package main

// Watching a pane without polling (#621, #629). `wait`, `tail --follow` and the
// dashboard learn that a pane drew something and that it went quiet from tmux
// itself: `pipe-pane` hands the pane's output to a FIFO this file creates, and
// the daemon reads that FIFO. Nothing captures the pane to find out whether it
// changed.
//
// The mechanism:
//
//   - `tmux pipe-pane -t SESSION 'cat > FIFO'` opens one pipe for the
//     session's pane and runs `cat` on everything the pane draws. Without
//     `-o`, the command opens a new pipe or replaces the one a daemon that
//     died left behind; `-o` toggles an existing pipe off instead, so a
//     stale pipe would swallow the watch. A watch is shared, so there is no
//     second live watch for one pane.
//   - `cat` holds the FIFO open for the life of the pipe. When the pane (and
//     so the pipe) goes away, `cat` exits and the daemon's read returns EOF:
//     that is how a dead session closes the event channel. There is no control
//     client and no `alert-activity`/`alert-silence` hook: tmux latches those
//     per window until a client views the window, so a detached pane alerted
//     once (#629) and a live `wait` after `send` never woke.
//   - Each chunk read is one `activity` event. Silence is a debounce: one
//     timer starts quiet, every chunk resets it, and it reports `silence` when
//     the pane has drawn nothing for paneSilence. That is a timer the pane
//     resets, not a ticker, and the FIFO is read once — no capture, no sleep
//     loop.
//   - Stop closes the pipe (`pipe-pane -t SESSION` with no command), which
//     ends `cat`, then closes the FIFO and removes the temporary directory.
//     The tmux session itself is left alone.
//
// The watcher reads no pane text and decides nothing about idle or busy: it
// reports that output happened or that the pane has been quiet for the
// configured interval. Deciding when a capture is justified is #622's job;
// panestream.go shares these events with the daemon, the CLI and the dashboard.

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

// PaneEvent is one transition the watcher saw for a pane. The JSON tags are the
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
)

// paneSilence is the quiet interval. The debounce starts with it, every chunk
// of output resets it, and a watch reports `silence` when it elapses with no
// output. Two seconds was the quiet period #621 handed to tmux's
// monitor-silence.
var paneSilence = 2 * time.Second

// paneWatch is one running watch. A watch is shared: a second start for the
// same root and session returns the same channel instead of opening a second
// pipe, and the last stop removes it.
type paneWatch struct {
	key     string
	root    string
	session string
	tmux    string
	events  chan PaneEvent
	refs    int
	done    chan struct{}
	wake    chan struct{}
	// dir holds the FIFO and is removed by close; fifo is the path tmux writes
	// and the daemon reads. piped says stop has a pipe of ours to close.
	dir   string
	fifo  string
	piped bool
	// fileMu guards the open FIFO, because close and the reader run in
	// different goroutines. file is nil until the reader has opened it, and
	// opened is closed only after that assignment.
	fileMu sync.Mutex
	file   *os.File
	opened chan struct{}
	// readWG covers the reader, and is waited for only when it has opened
	// the FIFO: a reader still blocked in open(2) has no file to close.
	readWG sync.WaitGroup
	// debounceWG covers the timer goroutine, which close always waits for.
	debounceWG sync.WaitGroup
	// sendMu and closed keep a late reader from sending on the channel after
	// close has closed it. Both senders hold the read lock while they offer an
	// event, and close takes the write lock before closing the channel.
	sendMu sync.RWMutex
	closed bool
	// closeOnce makes close idempotent: a dead session and a stop can both
	// reach it.
	closeOnce sync.Once
}

// paneWatches coalesces watchers by root and session. One daemon per machine
// already owns the sessions, but the root keeps two roots watching a
// same-named session apart, and the key keeps the pipe from being opened
// twice for one pane.
var paneWatches = struct {
	sync.Mutex
	byKey map[string]*paneWatch
}{byKey: make(map[string]*paneWatch)}

// startPaneWatch registers a pipe on the session and returns events until stop
// is called. It does not poll: tmux runs `cat` on the pane's output, each read
// chunk is an activity event, and one debounce timer reports silence. Stop is
// idempotent, closes the pipe and removes the FIFO, and leaves the tmux
// session itself alone. A session that disappears closes the channel.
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
	w := &paneWatch{
		key:     key,
		root:    root,
		session: session,
		tmux:    tmux,
		events:  make(chan PaneEvent, 16),
		refs:    1,
		done:    make(chan struct{}),
		wake:    make(chan struct{}, 1),
		opened:  make(chan struct{}),
	}
	if err := w.start(); err != nil {
		paneWatches.Unlock()
		// The start may have created the FIFO or opened the pipe before it
		// failed; close undoes both and never reports an error of its own.
		w.close()
		return nil, nil, err
	}
	paneWatches.byKey[key] = w
	paneWatches.Unlock()
	return w.events, w.stopper(), nil
}

// start checks the session, creates the FIFO and opens the pipe, then starts
// the two readers. The pipe is opened before the FIFO is read, so tmux's `cat`
// is already waiting for the reader by the time the reader appears; the read
// is the one blocking operation and happens in its own goroutine.
func (w *paneWatch) start() error {
	if err := runTmux(w.tmux, "has-session", "-t", w.session); err != nil {
		return fmt.Errorf("pane watch: session %s is not live", w.session)
	}

	dir, err := os.MkdirTemp("", "supd-pipe-")
	if err != nil {
		return fmt.Errorf("pane watch: %v", err)
	}
	w.dir = dir
	w.fifo = filepath.Join(dir, "pane")
	if err := syscall.Mkfifo(w.fifo, 0o600); err != nil {
		os.RemoveAll(dir)
		w.dir, w.fifo = "", ""
		return fmt.Errorf("pane watch: create fifo: %v", err)
	}
	if err := runTmux(w.tmux, "pipe-pane", "-t", w.session, w.command()); err != nil {
		os.RemoveAll(dir)
		w.dir, w.fifo = "", ""
		return fmt.Errorf("pane watch: %v", err)
	}
	w.piped = true

	w.readWG.Add(1)
	w.debounceWG.Add(1)
	go w.read()
	go w.debounce()
	return nil
}

// command is the shell command tmux runs: copy the pane's output to the FIFO
// and nothing else. A single quote in the path is escaped for sh, although
// MkdirTemp's paths do not contain one.
func (w *paneWatch) command() string {
	return "cat > " + shellQuote(w.fifo)
}

// read opens the FIFO and turns each chunk into an activity event. The open
// blocks until tmux's `cat` opens the write end, so it runs after the pipe is
// set. EOF means the pipe is gone: the session died, or stop closed the file.
func (w *paneWatch) read() {
	defer w.readWG.Done()
	file, err := os.OpenFile(w.fifo, os.O_RDONLY, 0)
	if err != nil {
		select {
		case <-w.done:
		default:
			go w.close()
		}
		return
	}
	w.fileMu.Lock()
	w.file = file
	w.fileMu.Unlock()
	close(w.opened)
	buf := make([]byte, 32*1024)
	for {
		n, err := file.Read(buf)
		if n > 0 && !w.output() {
			break
		}
		if err != nil {
			break
		}
	}
	select {
	case <-w.done:
	default:
		// The session's pipe went away; close waits for this goroutine, so it
		// runs in another one.
		go w.close()
	}
}

// output reports one chunk as activity and resets the debounce. A watch that
// is already closing drops the chunk.
func (w *paneWatch) output() bool {
	if !w.emit(PaneEvent{Session: w.session, Kind: paneKindActivity, At: time.Now()}) {
		return false
	}
	select {
	case w.wake <- struct{}{}:
	default:
		// A reset is already pending; one reset per quiet stretch is enough.
	}
	return true
}

// debounce is the silence side: one timer starts quiet, a chunk resets it and
// it reports silence once the pane has drawn nothing for paneSilence. It stops
// with the watch.
func (w *paneWatch) debounce() {
	defer w.debounceWG.Done()
	timer := time.NewTimer(paneSilence)
	defer timer.Stop()
	for {
		select {
		case <-w.done:
			return
		case <-w.wake:
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			timer.Reset(paneSilence)
		case <-timer.C:
			if !w.emit(PaneEvent{Session: w.session, Kind: paneKindSilence, At: time.Now()}) {
				return
			}
			// The timer stays out until output asks for another quiet
			// stretch; silence is not a tick.
		}
	}
}

// emit hands one event to the reader, or gives up if the watch is closing.
// The read lock is held until the event is handed over or done is closed, and
// close takes the write lock before it closes the channel, so a late reader
// cannot send to a closed channel.
func (w *paneWatch) emit(ev PaneEvent) bool {
	w.sendMu.RLock()
	defer w.sendMu.RUnlock()
	if w.closed {
		return false
	}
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

// release drops this caller's reference and, when none are left, closes the
// watch.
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

// close tears the watch down once: the pipe is closed, the reader is woken and
// stopped, the FIFO is removed and the event channel is closed after every
// sender has returned.
func (w *paneWatch) close() {
	w.closeOnce.Do(func() {
		paneWatches.Lock()
		if paneWatches.byKey[w.key] == w {
			delete(paneWatches.byKey, w.key)
		}
		paneWatches.Unlock()

		close(w.done)
		if w.piped {
			runTmuxQuiet(w.tmux, "pipe-pane", "-t", w.session)
		}
		w.fileMu.Lock()
		file := w.file
		w.file = nil
		w.fileMu.Unlock()
		if file != nil {
			_ = file.Close()
		}
		// A reader that opened is released by closing its file. One still
		// blocked in open(2) has no file to close: opening the write end
		// releases it, and closing that end hands it EOF. If it has not
		// reached open yet, it is not waited for; its emit is refused by
		// closed, and the path is removed below.
		select {
		case <-w.opened:
			w.readWG.Wait()
		default:
			if w.fifo != "" {
				if f, err := os.OpenFile(w.fifo, os.O_WRONLY|syscall.O_NONBLOCK, 0); err == nil {
					_ = f.Close()
				}
			}
		}
		w.debounceWG.Wait()
		if w.dir != "" {
			os.RemoveAll(w.dir)
		}
		w.sendMu.Lock()
		w.closed = true
		close(w.events)
		w.sendMu.Unlock()
	})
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
