package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// TestNoBareExternalCommands is #572's guard. exec.Command("git") makes the
// runtime call exec.LookPath, which uses faccessat2; Android's seccomp policy
// kills that with SIGSYS, so production code resolves the binary through
// lookPath and runs the absolute path. Tests are exempt: they run on the host.
func TestNoBareExternalCommands(t *testing.T) {
	bare := regexp.MustCompile(`exec\.Command(?:Context)?\("(git|date|tmux|sh|bash)"`)
	lookpath := regexp.MustCompile(`exec\.LookPath\(`)
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range files {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		raw, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		body := string(raw)
		if match := bare.FindString(body); match != "" {
			t.Errorf("%s runs a bare binary (%s); resolve it with lookPath (#572)", name, match)
		}
		if lookpath.MatchString(body) {
			t.Errorf("%s calls exec.LookPath; Android's seccomp policy forbids it (#572)", name)
		}
	}
}

// TestNoGitInvocation is #600's guard: git is not a feature of this project,
// so no production file may name it as a program. Comments may say the tool
// does not run git; a quoted "git" argument or a lookPath("git") is a call.
func TestNoGitInvocation(t *testing.T) {
	gitProgram := regexp.MustCompile(`"(git)"|lookPath\(\s*"git"\s*\)|output\(\s*"git"`)
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range files {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		raw, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		if match := gitProgram.FindString(string(raw)); match != "" {
			t.Errorf("%s invokes git (%s); git is the brief's, not the tool's (#600)", name, match)
		}
	}
}
