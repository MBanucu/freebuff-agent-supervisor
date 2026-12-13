package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"freebuff-agent-supervisor/go/internal/tmux"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type daemon struct {
	opts    options
	tmux    string
	store   *store
	journal *journal
	refusal *refusal
	mu      sync.Mutex
	// launchMu serialises the launches themselves, never the reads: the
	// picker moves the one global settings.json key, so two launches must
	// not drive it at once (#134, #670).
	launchMu sync.Mutex
	logFile  *os.File
	// logMu serialises the log's writes and its rotation, and logSize is the
	// size the open file already has, so the cap is checked without a stat per
	// line (#676).
	logMu   sync.Mutex
	logSize int64
	pid     int
	started time.Time
	// httpAddr is the read-only listener's address as bound, for status to
	// report; httpSrv is what a clean stop closes (#580).
	httpAddr string
	httpSrv  *http.Server
	// panes is the daemon's pane feed: the one watcher per pane that
	// `watch` readers share (#622).
	panes *paneStream
	// notifier owns the idle subscriptions (#655). It is a reader of panes like
	// `watch` is, and it delivers its lines through send's composer wait.
	notifier *notifier
	// outbox is what `send --queue` waits in (#659): messages that answer now
	// and are typed when their pane is next at the composer.
	outbox *outbox
	// sender is the one place text reaches a pane (#746): a send, a queued
	// message and an idle line share its composer wait, paste and settle, and
	// one lock per pane serialises them.
	sender *sender
	// casts are the recordings in progress, one per recorded session (#647).
	// recordMu serialises opening and closing them, so a start and a stop
	// that race cannot leave two writers on one file.
	castsMu  sync.Mutex
	casts    map[string]*castWriter
	recordMu sync.Mutex
	// suggested is the codename the daemon is offering a caller that names
	// nothing (#653): `status` shows it as the prefill, and the next unnamed
	// start takes it.
	suggested string
}

// now is the one clock the daemon stamps with: a verb's row, a refusal, a
// journal event and a log line all read it, so a fixed clock reaches each
// (#749). The function comes from options, set at construction.
func (d *daemon) now() int64 {
	return d.opts.now()
}

// refusal is the last refusal the daemon recorded, and it owns the sentence in
// exactly one place — the root ledger (#750). A refusal is stated three ways
// and no reader has to guess which one is true:
//
//   - the ledger (`d.refusal`, written to .supd.refusal) is the durable
//     sentence: the vendor's when a pane showed one, the daemon's own when its
//     budget stopped a verb. It outlives the daemon and is what `status --json`
//     reports instead of a lost pane (#552).
//   - the journal is the history: a `refused` event names the sentence once, so
//     a reader polling events sees the refusal happen.
//   - the row is the live state: `refused` is a state unlike the others — it is
//     recorded against a session that may have no row at all (a refused start),
//     and it is not a lifecycle step a restart replays (transitionMovesRow).
//
// recordRefusal writes the ledger and the journal and leaves the row alone;
// markRefused is recordRefusal's pane case and moves the row as well; rows()
// merges the ledger into the rows that have no pane to explain themselves.
// clearRefusal is the one thing that takes a refusal back.
type refusal struct {
	Session  string
	Sentence string
	At       string
}

func runDaemon(opts options) int {
	pidPath := filepath.Join(opts.root, pidName)
	lockPath := filepath.Join(opts.root, lockName)
	lock, err := acquireFileLock(lockPath)
	if err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			// One daemon per machine: the second names the live one and
			// exits 0, so a caller that starts twice is not an error. The
			// winner records itself in the lock file, so a daemon started at
			// the same instant still names a pid rather than `pid=0`.
			if info := waitForLock(pidPath, lockPath); info.PID > 0 {
				fmt.Fprintf(os.Stdout, "%s: already running pid=%d socket=%s\n", prog, info.PID, info.Socket)
			} else {
				fmt.Fprintf(os.Stdout, "%s: already running (the lock is held; its pid file is not written yet)\n", prog)
			}
			return 0
		}
		return fail(1, "cannot take the lock: "+err.Error())
	}
	defer lock.release()

	kind := lockKind(pidPath)
	state, err := loadStore(filepath.Join(opts.root, storeName))
	if err != nil {
		// The file is left exactly where it is: refusing to start is better
		// than overwriting rows this daemon does not understand (#672).
		return fail(1, "cannot read the store: "+err.Error())
	}
	d := &daemon{
		opts:    opts,
		tmux:    tmuxBin(),
		store:   state,
		journal: openJournal(filepath.Join(opts.root, eventsName)),
		refusal: loadRefusal(filepath.Join(opts.root, refusalName)),
		pid:     os.Getpid(),
		started: time.Now(),
		casts:   make(map[string]*castWriter),
	}
	d.journal.now = d.now
	d.panes = newPaneStream(d)
	d.notifier = newNotifier(d, filepath.Join(opts.root, subscriptionsName))
	d.outbox = newOutbox(d)
	d.sender = newSender(d)
	// A log that cannot be written still gets a daemon: the log is the
	// evidence, and a read-only root is not a reason to refuse to serve.
	if err := d.openLog(); err != nil {
		d.logFile = nil
	}
	if kind == lockStale || kind == lockForeign {
		prev, _ := readLockInfo(pidPath)
		d.log("supd: taking over the lock pid=%d reason=%s", prev.PID, kind)
	}
	info := lockInfo{PID: d.pid, Boot: bootID(), Start: d.now(), Socket: opts.socket}
	// The lock file is recorded first, so a daemon that lost the race can
	// name this one from the moment it lost it.
	if err := lock.record(info); err != nil {
		d.log("supd: cannot record the lock holder: %v", err)
	}
	if err := writeLockInfo(pidPath, info); err != nil {
		return fail(1, "cannot write the pid file: "+err.Error())
	}
	// The journal is replayed before tmux is read: a transition the previous
	// daemon journaled but could not snapshot is restored first, so rebuild
	// classifies the repaired row rather than the stale one (#672). Both
	// write the store through commit when they change a row, so a start with
	// nothing to repair writes nothing (#750).
	reconciled := d.reconcile()
	recovered := d.rebuild()
	// A subscription outlives the daemon, so the pairs a previous process left
	// are armed again for the sessions that are still live (#655).
	d.notifier.restore()
	d.log("supd: reconciled=%d recovered=%d", reconciled, recovered)
	// A killed daemon leaves its socket as a file nobody listens on. The
	// flock, not the file, is what says no daemon is live, so it is removed
	// before the listen rather than making the next start fail.
	os.Remove(opts.socket)
	listener, err := net.Listen("unix", opts.socket)
	if err != nil {
		os.Remove(pidPath)
		return fail(1, "cannot listen on "+opts.socket+": "+err.Error())
	}
	os.Chmod(opts.socket, 0o600)
	// The read-only HTTP listener is started before the socket loop, so a
	// daemon that cannot bind its port fails the start instead of answering
	// half of what it promises (#580). It is loopback by default and status
	// names the address it actually got.
	if opts.http != "off" && opts.http != "none" {
		httpListener, err := net.Listen("tcp", opts.http)
		if err != nil {
			listener.Close()
			os.Remove(opts.socket)
			os.Remove(pidPath)
			return fail(1, "cannot listen on http "+opts.http+": "+err.Error())
		}
		d.httpAddr = httpListener.Addr().String()
		d.httpSrv = &http.Server{Handler: http.HandlerFunc(d.handleHTTP)}
		go d.httpSrv.Serve(httpListener)
	}
	d.log("supd: started pid=%d socket=%s http=%s root=%s", d.pid, opts.socket, d.httpAddr, opts.root)
	fmt.Fprintf(os.Stdout, "%s: listening socket=%s http=%s pid=%d\n", prog, opts.socket, d.httpAddr, d.pid)

	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-signals
		listener.Close()
		if d.httpSrv != nil {
			d.httpSrv.Close()
		}
	}()
	for {
		conn, err := listener.Accept()
		if err != nil {
			break
		}
		go d.handle(conn)
	}
	d.outbox.close()
	d.notifier.close()
	d.panes.closeAll()
	// A clean stop removes what it made. A kill -9 leaves the pid file and
	// the socket behind on purpose: the next start reads them, takes the lock
	// over and says what it recovered.
	os.Remove(opts.socket)
	if info, ok := readLockInfo(pidPath); ok && info.PID == d.pid {
		os.Remove(pidPath)
	}
	d.log("supd: stopped pid=%d", d.pid)
	return 0
}

// handleHTTP is the whole read-only surface: GET /status is the same document
// `supd status --json` prints, and GET /events?since=CURSOR reads the journal
// from that cursor (#580, #581). Nothing else is routed or accepted.
func (d *daemon) handleHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/status", "/events":
	default:
		http.NotFound(w, r)
		return
	}
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var doc any = d.statusDoc()
	if r.URL.Path == "/events" {
		since := int64(0)
		if raw := r.URL.Query().Get("since"); raw != "" {
			parsed, err := strconv.ParseInt(raw, 10, 64)
			if err != nil || parsed < 0 {
				http.Error(w, "since must be a non-negative cursor", http.StatusBadRequest)
				return
			}
			since = parsed
		}
		events, cursor := readJournal(d.journal.path, since)
		doc = wire.EventsDoc{Cursor: cursor, Events: events}
	}
	body, err := json.MarshalIndent(doc, "", "  ")
	if err != nil {
		http.Error(w, "cannot render "+r.URL.Path+": "+err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Write(body)
	w.Write([]byte("\n"))
}

// rebuild reads the list back from the store and tmux, so a daemon that was
// killed -9 answers for the same sessions again instead of for a stale store.
// The store supplies the row and tmux proves whether its pane still runs: one
// whose pane is gone reads `stopped`, and a live pane nobody wrote is kept so
// it still holds a slot (#600).
func (d *daemon) rebuild() int {
	live := d.liveNames()
	var transitions []transition
	fresh := make(map[string]*session)
	for _, name := range d.store.names() {
		old, ok := d.store.get(name)
		if !ok {
			continue
		}
		row := *old
		if row.Tmux == "" {
			row.Tmux = "fb-" + name
		}
		if row.Adopted && !live[name] {
			// An adopted session was never this daemon's to resume (#643):
			// once its pane is gone the row goes with it rather than
			// lingering as a stopped session nobody can bring back. The
			// removal is journaled as a drop, so the snapshot that follows
			// it is the only thing a crash can leave behind (#750).
			transitions = append(transitions, transition{
				name: name, from: old.State, to: "dropped", reason: "the adopted session's pane is gone"})
			continue
		}
		if live[name] {
			// A reservation a crash persisted is a session now: its pane is
			// proof the launch got as far as tmux (#670).
			if row.State == "" || row.State == "stopped" || row.State == "starting" {
				row.State = "started"
			}
		} else if row.State != "refused" {
			// The session is over (the daemon was down when it ended, or it
			// was stopped and this is the first look since): the row becomes
			// an archive, which is what keeps it out of the live list while
			// keeping its directory and its recording (#647).
			row.State, row.Archived = "stopped", true
		}
		// A recovered row is a transition like any other, so it is journaled
		// before the snapshot that holds it (#672).
		if row.State != old.State || row.Archived != old.Archived {
			transitions = append(transitions, transition{
				name: name, from: old.State, to: row.State, reason: "recovered"})
		}
		fresh[name] = &row
	}
	for name := range live {
		if _, ok := fresh[name]; ok {
			continue
		}
		fresh[name] = &session{Name: name, Tmux: "fb-" + name, State: "started"}
	}
	// A recovered or dropped row is a transition like any other, so it is
	// journaled before the snapshot that follows it (#672, #750). A start that
	// changes nothing writes nothing: a row rebuilt from a live pane the
	// store never held is the same discovery the next start makes again.
	d.store.sessions = fresh
	if err := d.commitAll(transitions); err != nil {
		d.log("supd: rebuild: %v", err)
	}
	// Every live session is recorded, including the ones this daemon found
	// already running: a replay is only possible if the recording exists
	// before the pane goes away (#647).
	for name := range live {
		row := fresh[name]
		if row == nil {
			continue
		}
		tmux := row.Tmux
		if tmux == "" {
			tmux = "fb-" + name
		}
		d.beginRecording(name, tmux)
	}
	return len(fresh)
}

// liveNames is one `tmux list-sessions`, not one `has-session` per session:
// the read must not shell out per row, or 262 sessions is 262 processes.
func (d *daemon) liveNames() map[string]bool {
	names := map[string]bool{}
	if d.tmux == "" {
		return names
	}
	listed, err := tmuxCall(d.tmux).ListSessions()
	if err != nil {
		return names
	}
	for _, have := range listed {
		if name, ok := strings.CutPrefix(have, "fb-"); ok && name != "" {
			names[name] = true
		}
	}
	return names
}

const (
	// requestReadTimeout bounds reading one request's header and arguments. A
	// peer that connects and then stalls is closed here instead of pinning a
	// handler and its buffers (#675).
	requestReadTimeout = 5 * time.Second
	// answerWriteTimeout bounds writing one verb's answer. A peer that stopped
	// reading cannot hold the handler; the answer is dropped and the
	// connection closed.
	answerWriteTimeout = 10 * time.Second
)

func (d *daemon) handle(conn net.Conn) {
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(requestReadTimeout))
	reader := bufio.NewReader(conn)
	args, ok := readRequest(reader, conn)
	if !ok {
		return
	}
	// The request is complete. Its answer can take minutes (a send waits for
	// the client's composer), so no total deadline covers it: a stream keeps
	// only its per-frame write deadlines, and a one-shot answer gets a write
	// deadline of its own (#675).
	conn.SetDeadline(time.Time{})
	// `subscribe` and `watch` are the verbs whose answers outlive their
	// requests: they stream event frames on this connection instead of
	// returning one answer for dispatch to write (#620, #622).
	switch args[0] {
	case "subscribe":
		d.cmdSubscribe(conn, reader, args[1:])
		return
	case "watch":
		d.cmdWatch(conn, reader, args[1:])
		return
	}
	result := d.dispatch(args)
	conn.SetWriteDeadline(time.Now().Add(answerWriteTimeout))
	writer := bufio.NewWriter(conn)
	for _, line := range result.Out {
		wire.WriteLine(writer, wire.O, oneLine(line))
	}
	for _, line := range result.Err {
		wire.WriteLine(writer, wire.X, oneLine(line))
	}
	wire.WriteKind(writer, result)
	wire.WriteEnd(writer, result.Code)
	writer.Flush()
}

// readRequest reads one request: the supd/2 header and its length-prefixed
// arguments, or supd/1's one line per argument. It writes the refusal itself
// when the frame is malformed and reports false when there is no complete
// request to dispatch (#740).
func readRequest(reader *bufio.Reader, answer io.Writer) ([]string, bool) {
	req, err := wire.ReadRequest(reader)
	if err != nil {
		if errors.Is(err, wire.ErrMalformed) {
			wire.WriteLine(answer, wire.X, prog+": bad request")
			wire.WriteEnd(answer, 2)
		}
		return nil, false
	}
	return append([]string{req.Verb}, req.Args...), true
}

func (d *daemon) dispatch(args []string) wire.Result {
	if len(args) == 0 {
		return wire.Result{Err: []string{prog + ": no command"}, Code: 2, Kind: wire.KindBadRequest}
	}
	switch args[0] {
	case "start":
		return d.cmdStart(args[1:])
	case "launch":
		return d.cmdLaunch(args[1:])
	case "resume":
		return d.cmdResume(args[1:])
	case "stop":
		return d.cmdStop(args[1:])
	case "sessions":
		return d.cmdSessions(args[1:])
	case "status":
		return d.cmdStatus(args[1:])
	case "send":
		return d.cmdSend(args[1:])
	case "adopt":
		return d.cmdAdopt(args[1:])
	case "tail":
		return d.cmdTail(args[1:])
	case "snapshot":
		return d.cmdSnapshot(args[1:])
	case "attach":
		return d.cmdAttach(args[1:])
	case "notify":
		return d.cmdNotify(args[1:])
	case "unnotify":
		return d.cmdUnnotify(args[1:])
	case "notifications":
		return d.cmdNotifications(args[1:])
	}
	return wire.Result{Err: []string{prog + ": unknown command: " + args[0]}, Code: 2, Kind: wire.KindBadRequest}
}

func tmuxBin() string {
	if v := os.Getenv("FREEBUFF_TMUX"); v != "" {
		return v
	}
	// Resolve without exec.LookPath, which calls faccessat2 and is blocked
	// by Android's seccomp policy (#550, #572).
	path, err := lookPath("tmux")
	if err != nil {
		return ""
	}
	return path
}

// tmuxCall is the adapter for one resolved tmux path. Resolution stays in
// tmuxBin (#572); the adapter only ever runs the path it is handed, so no call
// site spells an argv of its own (#743).
func tmuxCall(bin string) tmux.Tmux {
	return tmux.Tmux{Bin: bin}
}

// loadRefusal reads the root ledger; a ledger with no sentence is no refusal,
// rather than a refusal with nothing to say.
func loadRefusal(path string) *refusal {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	r := &refusal{}
	for _, line := range strings.Split(string(raw), "\n") {
		key, value, ok := strings.Cut(strings.TrimSuffix(line, "\r"), "=")
		if !ok {
			continue
		}
		switch key {
		case "session":
			r.Session = value
		case "sentence":
			r.Sentence = value
		case "at":
			r.At = value
		}
	}
	if r.Sentence == "" {
		return nil
	}
	return r
}

// recordRefusal states a refusal without touching a row: it writes the ledger
// (the durable sentence) and journals the event (the history). It is what a
// verb calls when nothing moved — a start that never spent a pane has no row,
// and a session that was refused keeps the state it had. markRefused in send.go
// is the pane case; the ownership itself is written down once, on refusal.
func (d *daemon) recordRefusal(name, sentence string) {
	sentence = oneLine(sentence)
	d.writeRefusalLedger(name, sentence)
	from := "unknown"
	if sess, ok := d.store.get(name); ok && sess.State != "" {
		from = sess.State
	}
	d.recordEvent(name, from, "refused", sentence)
	d.log("supd: refused session=%s sentence=%s", name, sentence)
}

// writeRefusalLedger writes the durable sentence and nothing else: no store and
// no journal line, so a caller that also changes a row commits that change
// exactly once (see refusal for which of the three holds what).
func (d *daemon) writeRefusalLedger(name, sentence string) {
	stamp := isoUTC(d.now())
	d.refusal = &refusal{Session: name, Sentence: sentence, At: stamp}
	body := fmt.Sprintf("session=%s\nat=%s\nsentence=%s\n", name, stamp, sentence)
	if err := writeAtomic(filepath.Join(d.opts.root, refusalName), []byte(body), 0o600); err != nil {
		d.log("supd: cannot write the refusal ledger: %v", err)
	}
}

// clearRefusal is what `stop` does to a refusal: it is the only thing that
// clears one, so a session on a refusal is resumed only after it was stopped.
func (d *daemon) clearRefusal(name string) {
	if d.refusal == nil || d.refusal.Session != name {
		return
	}
	d.refusal = nil
	os.Remove(filepath.Join(d.opts.root, refusalName))
}
