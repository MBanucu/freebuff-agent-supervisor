package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestStoreRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), storeName)
	s := loadStore(path)
	if len(s.names()) != 0 {
		t.Fatalf("a missing store read %d sessions", len(s.names()))
	}
	s.put(&session{Name: "b", Worktree: "/w/b", Tmux: "fb-b", Brief: "abc",
		Model: "m2", State: "done", At: 1700000000})
	s.put(&session{Name: "a", Worktree: "/w/a", Tmux: "fb-a", State: "started",
		At: 1700000001, Reason: "a reason\nwith a newline"})
	s.put(&session{Name: "c", Kind: "plain", Dir: "/home/me/project", Tmux: "fb-c",
		Model: "m-3", State: "stopped", At: 1700000002})
	if err := s.save(); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v, want 0600", st.Mode().Perm())
	}

	back := loadStore(path)
	if got := back.names(); len(got) != 3 || got[0] != "a" || got[1] != "b" || got[2] != "c" {
		t.Fatalf("names %v, want [a b c]", got)
	}
	b, ok := back.get("b")
	if !ok {
		t.Fatal("b is missing")
	}
	if b.Worktree != "/w/b" || b.Tmux != "fb-b" || b.Brief != "abc" ||
		b.Model != "m2" || b.State != "done" || b.At != 1700000000 {
		t.Fatalf("b read back as %+v", *b)
	}
	a, _ := back.get("a")
	if strings.Contains(a.Reason, "\n") {
		t.Fatalf("a reason kept the newline that would become a key: %q", a.Reason)
	}
	if a.Kind != "" || a.Dir != "" {
		t.Fatalf("an agent row grew a plain field: %+v", *a)
	}
	c, ok := back.get("c")
	if !ok {
		t.Fatal("c is missing")
	}
	if c.Kind != "plain" || c.Dir != "/home/me/project" || c.Model != "m-3" ||
		c.Tmux != "fb-c" || c.State != "stopped" || c.At != 1700000002 {
		t.Fatalf("c read back as %+v", *c)
	}
	if c.Worktree != "" || c.Brief != "" {
		t.Fatalf("a plain row kept agent metadata: %+v", *c)
	}
	if !back.drop("a") || back.drop("a") {
		t.Fatal("drop did not answer once for a session it removed")
	}
}

// TestStoreReadsAHandWrittenFile is the recovery read: a file the daemon did
// not write still answers, and a line the store does not know is skipped
// rather than ending the parse.
func TestStoreReadsAHandWrittenFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), storeName)
	body := "version=1\n" +
		"session=exp-1\nworktree=/w/exp-1\ntmux=fb-exp-1\nstate=done\nat=1700000000\nfuture=kept-out\n" +
		"session=broken\nworktree=/w/broken\n"
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	s := loadStore(path)
	one, ok := s.get("exp-1")
	if !ok {
		t.Fatal("exp-1 is missing")
	}
	if one.State != "done" || one.At != 1700000000 || one.Tmux != "fb-exp-1" {
		t.Fatalf("exp-1 read back as %+v", *one)
	}
	if _, ok := s.get("broken"); !ok {
		t.Fatal("a session without a state was dropped")
	}
}
