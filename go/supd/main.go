// Command supd is the daemon that owns every session (#552).
//
// It is the one process allowed to create a session: `start`, `resume` and
// `stop` reach it over a Unix socket, so no caller can start a session behind
// another caller's back and every caller reads the same list. It is a slice of
// the Go migration, not the shipped tool: the bash artifact is still the tool
// until the last slice ([docs/runtime.md](../docs/runtime.md)).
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
	eventsName  = ".supd-events.jsonl"
	worktrees   = ".worktrees"
	refusalFile = ".refusal"
	resultFile  = ".agent-result"
	worktreeLog = ".supervisor.log"
	launchName  = ".supervisor-launch"
	launchGap   = 600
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
		opts.root = gitTopLevel()
	}
	if opts.root == "" {
		return fail(2, "not inside a git repository (pass --root DIR)")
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
	case "start", "launch", "resume", "stop", "send", "finish", "land", "sessions", "status":
		return callDaemon(opts, verb, rest[1:])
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
  %s start NAME [--model NAME] [--branch BRANCH] [--base REF] [--brief HASH]
  %s launch --dir DIR --model NAME
  %s resume NAME
  %s stop NAME
  %s sessions [--json]
  %s status [--json]

Every command reaches the running daemon over --socket (default
.worktrees' sibling .supd.sock in the root); a daemon that is already live
prints its pid and socket and the second exits 0. --max-sessions N is the
vendor's concurrent-session limit for this machine (0, the default, means
the limit was not set): a start at the limit records the refusal and
creates nothing, so no pane is parked behind a slot nobody can see.

start cuts a worktree and a branch for an issue. launch starts the Freebuff
client in a directory the caller already has, with no worktree, branch or
brief, and records its dir and model.

send, finish and land are named but not answered in this slice.
`, prog, prog, prog, prog, prog, prog, prog, prog)
}

func fail(code int, msg string) int {
	fmt.Fprintf(os.Stderr, "%s: %s\n", prog, msg)
	return code
}

// gitTopLevel is the root the artifact resolves: the enclosing repository.
// git is resolved through lookPath, never by name (#572).
func gitTopLevel() string {
	git, err := lookPath("git")
	if err != nil {
		return ""
	}
	out, err := exec.Command(git, "rev-parse", "--show-toplevel").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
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

// validName is the name a worktree may carry: the same set the artifact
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
