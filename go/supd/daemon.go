package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"sort"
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
	logFile *os.File
	pid     int
	started time.Time
	// httpAddr is the read-only listener's address as bound, for status to
	// report; httpSrv is what a clean stop closes (#580).
	httpAddr string
	httpSrv  *http.Server
}

// refusal is the last refusal the daemon recorded. The sentence is the
// vendor's when a pane showed one, and the daemon's own when its budget
// stopped a start; either way it lives in the root ledger, because the pane it
// came from scrolls away while the account stays penalised, so the sentence is
// what `status --json` reports instead of a lost pane (#552).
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
	d := &daemon{
		opts:    opts,
		tmux:    tmuxBin(),
		store:   loadStore(filepath.Join(opts.root, storeName)),
		journal: openJournal(filepath.Join(opts.root, eventsName)),
		refusal: loadRefusal(filepath.Join(opts.root, refusalName)),
		pid:     os.Getpid(),
		started: time.Now(),
	}
	// A log that cannot be written still gets a daemon: the log is the
	// evidence, and a read-only root is not a reason to refuse to serve.
	if err := d.openLog(); err != nil {
		d.logFile = nil
	}
	if kind == lockStale || kind == lockForeign {
		prev, _ := readLockInfo(pidPath)
		d.log("supd: taking over the lock pid=%d reason=%s", prev.PID, kind)
	}
	info := lockInfo{PID: d.pid, Boot: bootID(), Start: now(), Socket: opts.socket}
	// The lock file is recorded first, so a daemon that lost the race can
	// name this one from the moment it lost it.
	if err := lock.record(info); err != nil {
		d.log("supd: cannot record the lock holder: %v", err)
	}
	if err := writeLockInfo(pidPath, info); err != nil {
		return fail(1, "cannot write the pid file: "+err.Error())
	}
	// The daemon's own files belong to the machine, not the project, so they
	// are excluded from the checkout's status before anything is written:
	// a start that left `root=dirty` behind would make the CLI's finish check
	// read the daemon's state as the agent's work (#588).
	d.excludeState()
	recovered := d.rebuild()
	d.log("supd: recovered=%d", recovered)
	if err := d.store.save(); err != nil {
		d.log("supd: cannot write the store: %v", err)
	}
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
		doc = eventsDoc{Cursor: cursor, Events: events}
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

func (d *daemon) openLog() error {
	file, err := os.OpenFile(filepath.Join(d.opts.root, logName),
		os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	d.logFile = file
	return nil
}

func (d *daemon) log(format string, args ...any) {
	line := fmt.Sprintf(format, args...)
	fmt.Fprintf(os.Stderr, "%s\n", line)
	if d.logFile == nil {
		return
	}
	fmt.Fprintf(d.logFile, "%s %s\n", isoUTC(now()), line)
}

// rebuild reads the list back from the worktrees and tmux, so a daemon that
// was killed -9 answers for the same sessions again instead of for the store
// it last wrote. The store only supplies what a directory cannot say. It
// answers how many sessions it recovered, which is the size of the list it
// rebuilt.
func (d *daemon) rebuild() int {
	live := d.liveNames()
	fresh := make(map[string]*session)
	found := 0
	for _, name := range d.worktreeNames() {
		wt := filepath.Join(d.opts.root, worktrees, name)
		sess := &session{Name: name, Worktree: wt, Tmux: "fb-" + name, State: "unknown"}
		if old, ok := d.store.get(name); ok {
			sess.Brief, sess.Model, sess.Reason = old.Brief, old.Model, old.Reason
			sess.State, sess.At = old.State, old.At
		}
		if state, at, ok := readResult(wt); ok {
			sess.State, sess.At = state, at
		}
		if sess.State == "" {
			sess.State = "unknown"
		}
		fresh[name] = sess
		found++
	}
	// A plain session has no worktree to find on disk, so the store is what
	// names it and tmux is what proves it still runs (#590). One whose pane is
	// gone is `stopped`, not the `unknown` a directory-less row would
	// otherwise fall back to.
	for _, name := range d.store.names() {
		old, ok := d.store.get(name)
		if !ok || old.Kind != "plain" {
			continue
		}
		if _, ok := fresh[name]; ok {
			continue
		}
		copy := *old
		if live[name] {
			if copy.State == "" {
				copy.State = "started"
			}
		} else {
			copy.State = "stopped"
		}
		if copy.Tmux == "" {
			copy.Tmux = "fb-" + name
		}
		fresh[name] = &copy
		found++
	}
	// A live pane whose worktree is gone still holds a slot, so the list
	// keeps it instead of answering for the directories alone.
	for name := range live {
		if _, ok := fresh[name]; ok {
			continue
		}
		if old, ok := d.store.get(name); ok {
			fresh[name] = old
		} else {
			fresh[name] = &session{Name: name, Tmux: "fb-" + name, State: "unknown"}
		}
		found++
	}
	d.store.sessions = fresh
	return found
}

func (d *daemon) worktreeNames() []string {
	entries, err := os.ReadDir(filepath.Join(d.opts.root, worktrees))
	if err != nil {
		return nil
	}
	var names []string
	for _, e := range entries {
		if !e.IsDir() || !validName(e.Name()) {
			continue
		}
		names = append(names, e.Name())
	}
	sort.Strings(names)
	return names
}

// liveNames is one `tmux list-sessions`, not one `has-session` per session:
// the read must not shell out per row, or 262 worktrees is 262 processes.
func (d *daemon) liveNames() map[string]bool {
	names := map[string]bool{}
	if d.tmux == "" {
		return names
	}
	out, err := exec.Command(d.tmux, "list-sessions", "-F", "#{session_name}").Output()
	if err != nil {
		return names
	}
	for _, line := range strings.Split(string(out), "\n") {
		if name, ok := strings.CutPrefix(strings.TrimSpace(line), "fb-"); ok && name != "" {
			names[name] = true
		}
	}
	return names
}

// readResult is result_state plus the file's time: `.agent-result` is the
// evidence a run left, and a value the tool does not know is `unknown` rather
// than a guess.
func readResult(wt string) (string, int64, bool) {
	path := filepath.Join(wt, resultFile)
	st, err := os.Stat(path)
	if err != nil {
		return "", 0, false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return "", 0, false
	}
	return resultState(string(raw)), st.ModTime().Unix(), true
}

func resultState(raw string) string {
	for _, line := range strings.Split(raw, "\n") {
		value, ok := strings.CutPrefix(strings.TrimSuffix(line, "\r"), "state=")
		if !ok {
			continue
		}
		switch value {
		case "done", "blocked", "failed":
			return value
		}
		return "unknown"
	}
	return "unknown"
}

func (d *daemon) handle(conn net.Conn) {
	defer conn.Close()
	reader := bufio.NewReader(conn)
	head, err := reader.ReadString('\n')
	if err != nil {
		return
	}
	fields := strings.Fields(strings.TrimSuffix(head, "\n"))
	if len(fields) != 2 || fields[0] != "supd/1" {
		fmt.Fprintf(conn, "X %s: bad request\nR 2\n", prog)
		return
	}
	n, err := strconv.Atoi(fields[1])
	if err != nil || n < 1 || n > 64 {
		fmt.Fprintf(conn, "X %s: bad request\nR 2\n", prog)
		return
	}
	args := make([]string, n)
	for i := 0; i < n; i++ {
		line, err := reader.ReadString('\n')
		if err != nil {
			return
		}
		args[i] = strings.TrimSuffix(line, "\n")
	}
	out, errLines, code := d.dispatch(args)
	writer := bufio.NewWriter(conn)
	for _, line := range out {
		fmt.Fprintf(writer, "O %s\n", oneLine(line))
	}
	for _, line := range errLines {
		fmt.Fprintf(writer, "X %s\n", oneLine(line))
	}
	fmt.Fprintf(writer, "R %d\n", code)
	writer.Flush()
}

func (d *daemon) dispatch(args []string) ([]string, []string, int) {
	if len(args) == 0 {
		return nil, []string{prog + ": no command"}, 2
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
	case "send", "finish", "land":
		return nil, []string{fmt.Sprintf(
			"%s: %s is not answered by this slice yet; run spawn-freebuff-agent %s",
			prog, args[0], args[0])}, 2
	}
	return nil, []string{prog + ": unknown command: " + args[0]}, 2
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

func execOK(name string, args ...string) bool {
	return exec.Command(name, args...).Run() == nil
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

// recordRefusal keeps the sentence in the root ledger and, when the session
// has a worktree, in its `.refusal` and its `.supervisor.log` — the two places
// the artifact already reads a refusal from. A sentence the budget wrote is
// the daemon's own, so `refusalKind` reads it as the concurrent limit it is
// rather than as something the vendor said.
func (d *daemon) recordRefusal(name, sentence string) {
	sentence = oneLine(sentence)
	stamp := isoUTC(now())
	d.refusal = &refusal{Session: name, Sentence: sentence, At: stamp}
	body := fmt.Sprintf("session=%s\nat=%s\nsentence=%s\n", name, stamp, sentence)
	if err := writeAtomic(filepath.Join(d.opts.root, refusalName), []byte(body), 0o600); err != nil {
		d.log("supd: cannot write the refusal ledger: %v", err)
	}
	wt := filepath.Join(d.opts.root, worktrees, name)
	if isDir(wt) {
		writeAtomic(filepath.Join(wt, refusalFile), []byte(sentence+"\n"), 0o600)
		d.appendWorktreeLog(wt, fmt.Sprintf("refused at=%s kind=%s sentence=%s",
			stamp, refusalKind(sentence), sentence))
	}
	from := "unknown"
	if sess, ok := d.store.get(name); ok && sess.State != "" {
		from = sess.State
	}
	d.journal.append(name, from, "refused", sentence)
	d.log("supd: refused session=%s sentence=%s", name, sentence)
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

// refusalKind is the refusal table's name for a sentence (src/15-model.sh), so
// the log says which answer the account gave without a reader matching phrases.
func refusalKind(sentence string) string {
	switch {
	case strings.Contains(sentence, "concurrent-session limit"),
		strings.Contains(sentence, "session limit"),
		strings.Contains(sentence, "in use elsewhere"):
		return "concurrent"
	case strings.Contains(sentence, "scripted or automated"):
		return "scripted"
	case strings.Contains(sentence, "hours"):
		return "hours"
	case strings.Contains(sentence, "budget"):
		return "budget"
	}
	return "unmodelled"
}

func refusalRecorded(wt string) string {
	raw, err := os.ReadFile(filepath.Join(wt, refusalFile))
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(raw), "\n") {
		if line = strings.TrimSuffix(line, "\r"); line != "" {
			return line
		}
	}
	return ""
}

func (d *daemon) appendWorktreeLog(wt, line string) {
	file, err := os.OpenFile(filepath.Join(wt, worktreeLog),
		os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	defer file.Close()
	fmt.Fprintf(file, "%s\n", line)
}

// excludeState records the daemon's runtime files in the checkout's
// `.git/info/exclude`, the same idempotent read-and-append the artifact's
// ensure_excludes does for its own files (#588). It is best-effort: a root
// that is not a git checkout, or a git that cannot answer, leaves the start
// exactly as it was, because the exclusion is a courtesy rather than a
// precondition.
func (d *daemon) excludeState() {
	git, err := gitBin()
	if err != nil {
		return
	}
	out, err := exec.Command(git, "-C", d.opts.root, "rev-parse", "--git-common-dir").Output()
	if err != nil {
		return
	}
	common := strings.TrimSpace(string(out))
	if common == "" {
		return
	}
	if !filepath.IsAbs(common) {
		common = filepath.Join(d.opts.root, common)
	}
	file := filepath.Join(common, "info", "exclude")
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		return
	}
	have, _ := os.ReadFile(file)
	text := string(have)
	var add strings.Builder
	// The sock may live outside the root (--socket), so only the names a
	// default start writes under the root are patterns here.
	for _, name := range []string{pidName, lockName, storeName, logName, refusalName, eventsName} {
		if text != "" && !strings.HasSuffix(text, "\n") {
			text += "\n"
			add.WriteString("\n")
		}
		if strings.Contains(text, name+"\n") {
			continue
		}
		add.WriteString(name + "\n")
		text += name + "\n"
	}
	if add.Len() == 0 {
		return
	}
	handle, err := os.OpenFile(file, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return
	}
	handle.WriteString(add.String())
	handle.Close()
}
