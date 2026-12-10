// Command supd is the daemon that owns every session (#552).
//
// It is the one process allowed to create a session: `start`, `resume` and
// `stop` reach it over a Unix socket, so no caller can start a session behind
// another caller's back and every caller reads the same list. It is the one
// implementation: the bash artifact it was checked against was deleted in
// #606 ([docs/runtime.md](../docs/runtime.md)).
package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const prog = "supd"

// The state a machine keeps, all in the root: one lock, one socket, one store
// and one ledger, so a second caller sees what the first one did (#552).
const (
	pidName     = ".supd.pid"
	sockName    = ".supd.sock"
	lockName    = ".supd.lock"
	storeName   = ".supd.sessions"
	logName     = ".supd.log"
	refusalName = ".supd.refusal"
	// eventsName is the append-only transition journal behind /events (#581).
	eventsName = ".supd-events.jsonl"
	// subscriptionsName is the idle-notification pairs (#655). Unlike a
	// `subscribe` reader these outlive the daemon: the file is what rearms a
	// supervisor's watch after a restart.
	subscriptionsName = ".supd.subscriptions"
	launchName        = ".supervisor-launch"
	launchGap         = 600
)

type options struct {
	root   string
	socket string
	max    int
	// gap is the wave's launch spacing, in seconds: the same precaution the
	// artifact's --launch-gap keeps. 0 disables it (#573).
	gap int64
	// http is the read-only listener's address (#580). The default is loopback
	// on an ephemeral port, reported by status --json so a client can find it;
	// "off" disables it.
	http string
	// auth is the dashboard's USER:PASS (#593). Without it the dashboard stays
	// read-only and refuses to open a terminal, because a terminal types into a
	// live session.
	auth string
	// allowRemote is --allow-remote (#674): the listener was deliberately put
	// beyond loopback, so a request whose Host is the tunnel or proxy's own
	// name is served, as long as a write's Origin agrees with that Host.
	allowRemote bool
}

func main() {
	os.Exit(runCLI(os.Args[1:]))
}

// runCLI parses the argv a caller gave and either runs the daemon or forwards
// the verb to the one that is already running. No verb is answered here: a
// command that skipped the socket would be a second process creating a session.
func runCLI(args []string) int {
	opts, rest, code, ok := parseGlobals(args)
	if !ok {
		return code
	}
	if opts.root == "" {
		// The root is where the caller stands: a session runs in the working
		// directory the caller names.
		wd, err := os.Getwd()
		if err != nil {
			return fail(2, "cannot read the working directory (pass --root DIR)")
		}
		opts.root = wd
	}
	if !isDir(opts.root) {
		return fail(2, "root does not exist: "+opts.root)
	}
	if abs, err := filepath.Abs(opts.root); err == nil {
		opts.root = abs
	}
	if opts.socket == "" {
		opts.socket = filepath.Join(opts.root, sockName)
	}
	if len(rest) == 0 {
		return runDaemon(opts)
	}
	switch verb := rest[0]; verb {
	case "start", "launch", "adopt", "resume", "stop", "send", "sessions", "status",
		"notify", "unnotify", "notifications", "snapshot":
		return callDaemon(opts, verb, rest[1:])
	case "tail":
		return runTail(opts, rest[1:])
	case "wait":
		return runWait(opts, rest[1:])
	case "subscribe":
		return runSubscribe(opts, rest[1:])
	case "attach":
		return runAttach(opts, rest[1:])
	case "dashboard":
		return runDashboard(opts, rest[1:])
	case "mcp":
		return runMCP(opts, rest[1:])
	case "models":
		return runModels(rest[1:])
	default:
		return fail(2, "unknown command: "+verb+" (try --help)")
	}
}

// parseGlobals peels --root, --socket and --max-sessions, which may come
// before the verb like the artifact's own --root.
func parseGlobals(args []string) (options, []string, int, bool) {
	opts := options{gap: launchGapDefault(), http: "127.0.0.1:0"}
	i := 0
	for i < len(args) {
		arg := args[i]
		switch arg {
		case "--root":
			if i+1 >= len(args) || args[i+1] == "" {
				return opts, nil, fail(2, "--root needs a directory"), false
			}
			opts.root = args[i+1]
			i += 2
		case "--socket":
			if i+1 >= len(args) || args[i+1] == "" {
				return opts, nil, fail(2, "--socket needs a path"), false
			}
			opts.socket = args[i+1]
			i += 2
		case "--max-sessions":
			if i+1 >= len(args) {
				return opts, nil, fail(2, "--max-sessions needs a number"), false
			}
			if !isNum(args[i+1]) {
				return opts, nil, fail(2, "--max-sessions must be a number"), false
			}
			opts.max = atoi(args[i+1])
			i += 2
		case "--http":
			if i+1 >= len(args) || args[i+1] == "" {
				return opts, nil, fail(2, "--http needs an address (127.0.0.1:0, or off)"), false
			}
			opts.http = args[i+1]
			i += 2
		case "--launch-gap":
			if i+1 >= len(args) {
				return opts, nil, fail(2, "--launch-gap needs a number"), false
			}
			if !isNum(args[i+1]) {
				return opts, nil, fail(2, "--launch-gap must be a number"), false
			}
			opts.gap = atoi64(args[i+1])
			i += 2
		case "-h", "--help":
			usage()
			return opts, nil, 0, false
		default:
			if strings.HasPrefix(arg, "-") {
				return opts, nil, fail(2, "unknown option: "+arg+" (try --help)"), false
			}
			return opts, args[i:], 0, true
		}
	}
	return opts, nil, 0, true
}

func usage() {
	fmt.Fprintf(os.Stdout, `%s: the one process that starts a session

usage:
  %s [--root DIR] [--socket PATH] [--max-sessions N] [--launch-gap N]
     [--http ADDR]                                       run the daemon
  %s start [NAME] --dir DIR [--model NAME | --model-key KEY] [--text TEXT]
  %s launch --dir DIR [--model NAME | --model-key KEY] [--name NAME] [--text TEXT]
  %s send [--json] [--now|--queue|--force] NAME TEXT    (options first)
  %s tail NAME [--follow]
  %s snapshot NAME [--at SECONDS] [--json]
  %s wait NAME [--timeout 10m]
  %s subscribe [--since N]
  %s notify --as SUBSCRIBER --session SESSION
  %s unnotify --as SUBSCRIBER --session SESSION
  %s notifications
  %s mcp [--as NAME]            (stdio; tools for models, subscribe and send)
  %s attach NAME
  %s dashboard [--addr 127.0.0.1:8766] [--auth-file FILE] [--allow-remote]
  %s adopt SESSION [--name NAME] [--dir DIR] [--model NAME]
  %s resume NAME
  %s stop NAME
  %s sessions [--json] [--all]
  %s models [--json]
  %s status [--json]

Every command reaches the running daemon over --socket (default
.supd.sock in the root); a daemon that is already live
prints its pid and socket and the second exits 0. --max-sessions N is the
vendor's concurrent-session limit for this machine (0, the default, means
the limit was not set): a start at the limit records the refusal and
creates nothing, so no pane is parked behind a slot nobody can see.

models reads the picker's catalog from the account instead of a pane: one
model=NAME line per row in catalog order, then models=N source=account, with
--json carrying each row's key and recommended flag. It needs no session and
no tmux; a missing or rejected token is its own answer, not an empty list.

A session is a name, a directory and a model: start and launch run the
Freebuff client in that directory, record it and report it. The name is
optional too: left out, start takes the codename the daemon is offering
(status prints it as "suggested"), an adjective-animal pair from
codenames.txt such as noble-numbat, checked against every name the store and
the panes already hold. The model is optional: --model-key names a catalog row
by the key "models" lists and is resolved to the display name the picker draws
before a pane exists, an absent key is refused, and --model takes a display
name for callers that already have one. Left out, the model is the catalog's
recommended row, else the row the client's settings hold, else "DeepSeek V4.1
Flash Efficient". Every session's
pane is also recorded while it runs (.supd-casts), so a session that stops is
archived rather than forgotten: sessions and status list the live ones, and
sessions --all adds the archive, which keeps each stopped session's directory,
model and recording for a resume or a replay. The caller passes
any text the agent should receive (#602); the tool composes and manages
nothing.

--text and send pass the string to the client unchanged: one paste and Enter
after its composer appears. Nothing is composed, prefixed or rewritten (#602).
send does not wait by default: a pane that is in a turn is answered with
"session is busy" and nothing is typed. send --queue answers at once and the
daemon types the message when the session is next at its composer, so a
supervisor can leave a note for an agent that is working (#659). send --force
types into the pane now even mid-turn: the text lands in whatever the pane
shows, and the same refusal look applies (#661).

tail prints the pane's recent lines; --follow reads it again only when tmux
reports the pane changed, printing the lines it has not printed yet. wait is
woken by tmux: an activity event arms it, the first silence after it captures
the pane once and checks the at-rest composer, and a session that was already
idle times out. attach refuses a pane that is gone and otherwise runs tmux
attach for it. None reads a result or keeps a turn log: the pane is the
evidence (#603, #614, #622).

snapshot draws a recording's screen at one second: NAME's cast is read up to
--at (the end of the recording when it is left out), the v3 events are fed to
the daemon's own fixed grid, and the visible rows are printed with trailing
blanks trimmed. --json carries the session, the time drawn, the geometry and
the rows as an array. A live session snapshots the recording as far as it
stands; a session with no recording is refused by name, and a cast that is not
asciinema v3 is refused by its version rather than read with the wrong clock
(#695).

subscribe keeps one connection open and prints one JSON journal event per line
as it happens: --since N replays the entries after that cursor and then the
stream continues live. It is the same schema and order GET /events answers, and
no daemon state is written for a reader (#620).

notify subscribes one session to another's turns: when the watched pane returns
to its at-rest composer, the daemon types a line such as
"2026-12-04 23:34:42.123    agent-603 is idling" into the subscriber's chat.
The pairs are kept in .supd.subscriptions and survive a restart. mcp serves the
same subscription and send over stdio to an agent's MCP client, so an agent can
subscribe and message another one without a shell (#655).

dashboard serves a page on this machine (127.0.0.1:8766 by default): every
session with the badge wait says about its pane, each live pane's text, a form
that starts a session with the same start this CLI sends, and rows whose
directory and model follow the session as it changes (#645). It is a client,
not a daemon route: it serves the page at once and then streams updates over
Server-Sent Events, capturing a pane only when the daemon says its pane changed
(#616, #622). An --addr beyond loopback is refused unless --allow-remote is
given, because it exposes the page, the terminal and POST /session to that
network (#674). Credentials come from --auth-file FILE or SUPD_DASHBOARD_AUTH,
which keep the password out of argv; --auth USER:PASS still works and warns.
With credentials the page asks for them and every row gets a terminal, which
attaches that session's tmux window over a pty (#593).

adopt brings a tmux session this daemon did not start under supervision: the
tmux session is renamed to fb-NAME if it is called something else, its working
directory is read from the pane, and the row is written, so send, tail, wait,
attach and the dashboard work on it without restarting the daemon (#643). A
Freebuff running outside tmux cannot be adopted: supd supervises tmux panes,
and there is no way to take over a process in another terminal.
`, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog, prog)
}

func fail(code int, msg string) int {
	fmt.Fprintf(os.Stderr, "%s: %s\n", prog, msg)
	return code
}

// now is `date +%s`. The suite's clock is a stub `date` on PATH, so a reader
// must not read the wall clock directly (#354's first finding).
func now() int64 {
	date, err := lookPath("date")
	if err != nil {
		return time.Now().Unix()
	}
	out, err := exec.Command(date, "+%s").Output()
	if err != nil {
		return time.Now().Unix()
	}
	value := strings.TrimSpace(string(out))
	if !isNum(value) {
		return time.Now().Unix()
	}
	return atoi64(value)
}

func isoUTC(sec int64) string {
	return time.Unix(sec, 0).UTC().Format("2006-01-02T15:04:05Z")
}

func isNum(v string) bool {
	if v == "" {
		return false
	}
	for _, c := range v {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func atoi(v string) int {
	n, err := strconv.Atoi(v)
	if err != nil {
		return 0
	}
	return n
}

func atoi64(v string) int64 {
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil {
		return 0
	}
	return n
}

// validName is the name a session may carry: the same set the artifact
// accepts, so a name one caller can start is a name the other can stop.
func validName(v string) bool {
	if v == "" {
		return false
	}
	for _, c := range v {
		switch {
		case c >= 'a' && c <= 'z':
		case c >= 'A' && c <= 'Z':
		case c >= '0' && c <= '9':
		case c == '_' || c == '-':
		default:
			return false
		}
	}
	return true
}

func isDir(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.IsDir()
}
