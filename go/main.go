// Command fbgo is the #354 spike: a hybrid front end that implements two read
// paths in Go and execs the bash artifact for every other argv. It is not
// shipped and nothing in the artifact depends on it.
//
// The hybrid is the point of the spike. Delegating with exec, not a fork and a
// copied exit code, is what keeps the streams, the signals and the exit status
// the bash file already promises, so the existing deviceless suite can run
// against this binary with FB_TOOL=go/fbgo before the port is finished.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// prog is the name the artifact prints in front of an error. A Go error and a
// delegated one read the same, which the tests compare against.
const prog = "spawn-freebuff-agent"

// root is the checkout the read paths work on: FREEBUFF_SUPERVISOR_ROOT, then
// --root, then the enclosing git repository, exactly as the dispatch does.
var root string

func main() {
	args := os.Args[1:]
	root = os.Getenv("FREEBUFF_SUPERVISOR_ROOT")
	i := 0
	for i < len(args) && args[i] == "--root" {
		if i+1 >= len(args) {
			die("--root needs a directory")
		}
		root = args[i+1]
		i += 2
	}
	rest := args[i:]
	// Help and completion are about the tool, not a checkout: the artifact
	// answers them before the root lookup, so they are delegated before it.
	if len(rest) == 0 {
		delegate(args)
		return
	}
	switch rest[0] {
	case "-h", "--help", "help", "completion":
		delegate(args)
	}
	if root == "" {
		root = gitTopLevel()
	}
	if root == "" {
		die("not inside a git repository")
	}
	if st, err := os.Stat(root); err != nil || !st.IsDir() {
		die("root does not exist: " + root)
	}

	switch rest[0] {
	case "export":
		if isJSONExport(rest[1:]) {
			os.Exit(cmdExport(rest[1:]))
		}
	case "recordings":
		if isJSONRecordings(rest[1:]) {
			os.Exit(cmdRecordings(rest[1:]))
		}
	}
	delegate(args)
}

// delegate execs the shipped bash artifact with the argv this process was
// given, keeping --root in it: the artifact peels that itself, so a delegated
// command cannot see a difference between fbgo and the artifact.
func delegate(args []string) {
	path := bashArtifact()
	if path == "" {
		fmt.Fprintf(os.Stderr, "%s: cannot find the bash artifact (set FREEBUFF_BASH_ARTIFACT)\n", prog)
		os.Exit(127)
	}
	argv := append([]string{path}, args...)
	if err := syscall.Exec(path, argv, os.Environ()); err != nil {
		fmt.Fprintf(os.Stderr, "%s: cannot run %s: %v\n", prog, path, err)
		os.Exit(127)
	}
}

// bashArtifact is the artifact this binary runs for a command it has not
// ported: FREEBUFF_BASH_ARTIFACT, then the file beside the binary, then the
// file above its directory (a checkout's go/fbgo finds the artifact beside
// src/), then one on PATH.
func bashArtifact() string {
	if path := os.Getenv("FREEBUFF_BASH_ARTIFACT"); path != "" {
		return path
	}
	if exe, err := os.Executable(); err == nil {
		dir := filepath.Dir(exe)
		for _, path := range []string{
			filepath.Join(dir, prog),
			filepath.Join(dir, "..", prog),
		} {
			if st, err := os.Stat(path); err == nil && !st.IsDir() {
				return path
			}
		}
	}
	if path, err := lookPath(prog); err == nil {
		return path
	}
	return ""
}

func die(msg string) {
	fmt.Fprintf(os.Stderr, "%s: %s\n", prog, msg)
	os.Exit(1)
}

func fail(code int, msg string) int {
	fmt.Fprintf(os.Stderr, "%s: %s\n", prog, msg)
	return code
}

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

func isFile(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

func isDir(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.IsDir()
}

// output runs COMMAND and returns its stdout, or "" when it fails. The ported
// paths read what the bash helpers read through the same programs (git, tmux,
// date), so the suite's fakes on PATH keep working.
func output(name string, args ...string) string {
	resolved, err := lookPath(name)
	if err != nil {
		return ""
	}
	out, err := exec.Command(resolved, args...).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

// execOK answers whether COMMAND exits 0, the shape `tmux has-session` and
// friends are read in.
func execOK(name string, args ...string) bool {
	resolved, err := lookPath(name)
	if err != nil {
		return false
	}
	return exec.Command(resolved, args...).Run() == nil
}
