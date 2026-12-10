package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestStoreRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), storeName)
	s, err := loadStore(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(s.names()) != 0 {
		t.Fatalf("a missing store read %d sessions", len(s.names()))
	}
	s.put(&session{Name: "b", Dir: "/w/b", Tmux: "fb-b",
		Model: "m2", State: "done", At: 1700000000})
	s.put(&session{Name: "a", Dir: "/w/a", Tmux: "fb-a", State: "started",
		At: 1700000001, Reason: "a reason\nwith a newline"})
	s.put(&session{Name: "c", Dir: "/home/me/project", Tmux: "fb-c",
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
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	// A session has no branch, worktree or brief, so the store names none
	// (#600).
	for _, absent := range []string{"worktree=", "branch=", "brief=", "kind="} {
		if strings.Contains(string(raw), absent) {
			t.Fatalf("the store wrote %q:\n%s", absent, raw)
		}
	}

	back, err := loadStore(path)
	if err != nil {
		t.Fatal(err)
	}
	if got := back.names(); len(got) != 3 || got[0] != "a" || got[1] != "b" || got[2] != "c" {
		t.Fatalf("names %v, want [a b c]", got)
	}
	b, ok := back.get("b")
	if !ok {
		t.Fatal("b is missing")
	}
	if b.Dir != "/w/b" || b.Tmux != "fb-b" || b.Model != "m2" ||
		b.State != "done" || b.At != 1700000000 {
		t.Fatalf("b read back as %+v", *b)
	}
	a, _ := back.get("a")
	if strings.Contains(a.Reason, "\n") {
		t.Fatalf("a reason kept the newline that would become a key: %q", a.Reason)
	}
	if a.Dir != "/w/a" {
		t.Fatalf("a read back as %+v", *a)
	}
	c, ok := back.get("c")
	if !ok {
		t.Fatal("c is missing")
	}
	if c.Dir != "/home/me/project" || c.Model != "m-3" ||
		c.Tmux != "fb-c" || c.State != "stopped" || c.At != 1700000002 {
		t.Fatalf("c read back as %+v", *c)
	}
	if !back.drop("a") || back.drop("a") {
		t.Fatal("drop did not answer once for a session it removed")
	}
}

// TestStoreReadsAHandWrittenFile is the recovery read: a file the daemon did
// not write still answers, an unknown line is skipped rather than ending the
// parse, and a row with no state is kept.
func TestStoreReadsAHandWrittenFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), storeName)
	body := "version=1\n" +
		"session=exp-1\ndir=/w/exp-1\ntmux=fb-exp-1\nstate=done\nat=1700000000\nfuture=kept-out\n" +
		"session=dir-row\ndir=/home/me/project\ntmux=fb-dir-row\nmodel=m-1\n" +
		"session=broken\ndir=/w/broken\n"
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := loadStore(path)
	if err != nil {
		t.Fatal(err)
	}
	one, ok := s.get("exp-1")
	if !ok {
		t.Fatal("exp-1 is missing")
	}
	if one.State != "done" || one.At != 1700000000 || one.Tmux != "fb-exp-1" {
		t.Fatalf("exp-1 read back as %+v", *one)
	}
	if one.Dir != "/w/exp-1" {
		t.Fatalf("the dir line read as %q", one.Dir)
	}
	dirRow, ok := s.get("dir-row")
	if !ok || dirRow.Dir != "/home/me/project" || dirRow.Model != "m-1" {
		t.Fatalf("the dir row read as %+v", dirRow)
	}
	if _, ok := s.get("broken"); !ok {
		t.Fatal("a session without a state was dropped")
	}
}
