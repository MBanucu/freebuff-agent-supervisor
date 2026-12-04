package main

// Watching a pane without polling (#621, #629), with silence measured on the
// screen (#633). `wait`, `tail --follow` and the dashboard learn that a pane
// changed and that it went quiet from tmux itself: `pipe-pane` hands the pane's
// output to a FIFO this file creates, and the daemon reads that FIFO. The
// capture that decides whether anything changed is taken only when output
// flows, never on a timer.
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
//   - Output is compared on the screen, not in the bytes (#633). A chunk arms
//     one capture; when it comes, the watcher reads the pane's text and
//     compares it with the text of the capture before. A different screen is
//     one `activity` event; the same screen is a redraw — the Freebuff client
//     rewrites its block cursor `▍` at rest, so text bytes never stop — and is
//     nothing. A pane that draws nothing arms no capture.
//   - Silence is a debounce: one timer starts quiet, every change resets it,
//     and it reports `silence` once the pane's text has stayed the same for
//     paneSilence. That is a timer the screen resets, not a ticker, and a
//     capture is taken only while output flows — no polling.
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
	// Kind is "activity" when the pane drew new text and "silence" when its
	// text has not changed for the watched interval.
	Kind string    `json:"kind"`
	At   time.Time `json:"at"`
}

const (
	paneKindActivity = "activity"
	paneKindSilence  = "silence"
)

// paneSilence is the quiet interval. The debounce starts with it, every
// change resets it, and a watch reports `silence` when the pane's text has
// stayed the same for it. Two seconds was the quiet period #621 handed to
// tmux's monitor-silence.
var paneSilence = 2 * time.Second

// paneSettle is how long after output the next capture compares the screen.
// A chunk arms one; while output keeps flowing a new capture is armed after
// each, so a streaming pane is read at most four times a second and an idle
// one about once per redraw. A chunk that arrives while a capture is already
// pending gives up its own: one capture per settle is enough.
var paneSettle = 250 * time.Millisecond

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
	// rec, when set, is handed every chunk the pane draws, before the chunk
	// is compared: it is how a session is recorded (#647). The slice it
	// receives is the reader's own buffer and is only valid during the call.
	// recMu guards it, because a recorder is attached and detached while the
	// reader runs: the recording starts when the session does, which is not
	// necessarily before a reader asked for the pane.
	recMu sync.Mutex
	rec   recorderFunc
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
// is called. It does not poll: tmux runs `cat` on the pane's output, a chunk
// arms one capture that compares the screen's text, and the debounce timer
// reports silence. Stop is idempotent, closes the pipe and removes the FIFO,
// and leaves the tmux session itself alone. A session that disappears closes
// the channel.
//
// session is the tmux session name (the daemon's `fb-NAME`). root keeps two
// roots apart; it is not otherwise read.
func startPaneWatch(root, session string) (<-chan PaneEvent, func(), error) {
	return startPaneWatchWith(root, session, nil)
}

// recorderFunc receives the pane's output as tmux's `cat` hands it over, with
// the time it arrived. It runs on the watcher's read goroutine, so it must not
// block for long, and the slice it is given is only valid during the call.
type recorderFunc func(chunk []byte, at time.Time)

// startPaneWatchWith is startPaneWatch for a watch that also records. A watch
// is shared, so a recorder joins the watch that is already running when there
// is one: a second pipe for the same pane would not be possible.
func startPaneWatchWith(root, session string, rec recorderFunc) (<-chan PaneEvent, func(), error) {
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
		w.setRecorder(rec)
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
		rec:     rec,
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

// recorder is the recorder this watch has, if any.
func (w *paneWatch) recorder() recorderFunc {
	w.recMu.Lock()
	defer w.recMu.Unlock()
	return w.rec
}

// setRecorder attaches a recorder to the watch, or clears it with nil. It is
// safe while the reader runs: a recording starts when its session does, which
// can be after a reader already asked for the pane, and it stops when the
// session does, which can be before the last reader leaves.
func (w *paneWatch) setRecorder(rec recorderFunc) {
	w.recMu.Lock()
	w.rec = rec
	w.recMu.Unlock()
}

// setPaneRecorder attaches a recorder to the watch that is already running for
// this root and session, and reports whether there was one. It is what keeps a
// recording from restarting a watch another reader is mid-way through: the pipe
// is shared, so the recorder joins it rather than opening a second one.
func setPaneRecorder(root, session string, rec recorderFunc) bool {
	key := root + "\x00" + session
	paneWatches.Lock()
	w, ok := paneWatches.byKey[key]
	paneWatches.Unlock()
	if !ok {
		return false
	}
	w.setRecorder(rec)
	return true
}

// command is the shell command tmux runs: copy the pane's output to the FIFO
// and nothing else. A single quote in the path is escaped for sh, although
// MkdirTemp's paths do not contain one.
func (w *paneWatch) command() string {
	return "cat > " + shellQuote(w.fifo)
}

// read opens the FIFO and arms one capture per chunk; comparing that capture
// is the debounce's job (#633). The open blocks until tmux's `cat` opens the
// write end, so it runs after the pipe is set. EOF means the pipe is gone:
// the session died, or stop closed the file.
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
		if n > 0 {
			// The recording sees the bytes first, so a cast is the
			// session's output and not a diff of screens (#647).
			if rec := w.recorder(); rec != nil {
				rec(buf[:n], time.Now())
			}
			// One capture per chunk: the screen it reads is compared
			// with the capture before.
			w.flow()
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

// flow arms one capture, or leaves the capture that is already queued. A
// chunk that arrives while one is pending asks for nothing new: one capture
// per settle is enough, and the screen it compares includes what this chunk
// drew too.
func (w *paneWatch) flow() {
	select {
	case w.wake <- struct{}{}:
	default:
		// A capture is already queued for this burst.
	}
}

// paneCursor is how the client draws its block cursor on screen. It blinks
// between that glyph and a space, so a capture has to replace it with the
// space it blinks to: the toggle is the only change an idle screen has, and
// reading it as text would make every blink a redraw that changed.
const paneCursor = "▍"

// paneScreen is the pane's text with the blinking cursor normalised, so two
// captures that differ only by the blink compare equal (#633).
func paneScreen(text string) string {
	return strings.ReplaceAll(text, paneCursor, " ")
}

// capture reads the pane's text, which is what a redraw leaves where it was.
// A capture that fails is not a change: the screen is read again after the
// next chunk.
func (w *paneWatch) capture() (string, bool) {
	out, err := exec.Command(w.tmux, "capture-pane", "-p", "-t", w.session).Output()
	if err != nil {
		return "", false
	}
	return paneScreen(string(out)), true
}

// debounce is the compare side: a chunk arms one capture, the capture's text
// is compared with the capture before, and the quiet timer starts over only
// when the screen changed. It reports `activity` for a change and `silence`
// once the text has stayed the same for paneSilence. It stops with the watch.
func (w *paneWatch) debounce() {
	defer w.debounceWG.Done()
	quiet := time.NewTimer(paneSilence)
	defer quiet.Stop()
	var settle *time.Timer
	var armed <-chan time.Time
	var last string
	var have bool
	for {
		select {
		case <-w.done:
			return
		case <-w.wake:
			if armed != nil {
				// A capture is already queued for this burst; it reads
				// the screen this chunk drew too.
				continue
			}
			if settle == nil {
				settle = time.NewTimer(paneSettle)
			} else {
				settle.Reset(paneSettle)
			}
			armed = settle.C
		case <-armed:
			armed = nil
			text, ok := w.capture()
			if !ok {
				// A pane that could not be read is not a change; the
				// next chunk tries again.
				continue
			}
			if !have {
				// The first capture is the screen as it stands:
				// nothing has changed yet, and a pane that is already
				// at rest goes silent without an activity event.
				last, have = text, true
				continue
			}
			if text == last {
				// A redraw writes the same text: the screen is where
				// it was, and the quiet timer is not reset.
				continue
			}
			last = text
			if !w.emit(PaneEvent{Session: w.session, Kind: paneKindActivity, At: time.Now()}) {
				return
			}
			if !quiet.Stop() {
				select {
				case <-quiet.C:
				default:
				}
			}
			quiet.Reset(paneSilence)
		case <-quiet.C:
			if !w.emit(PaneEvent{Session: w.session, Kind: paneKindSilence, At: time.Now()}) {
				return
			}
			// Silence is not a tick: it comes back only after the text
			// changes again.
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
