package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
)

func TestLockKind(t *testing.T) {
	path := filepath.Join(t.TempDir(), pidName)
	if kind := lockKind(path); kind != lockNone {
		t.Fatalf("no pid file: kind=%q, want %q", kind, lockNone)
	}

	if err := writeLockInfo(path, lockInfo{PID: os.Getpid(), Boot: bootID(), Start: 1, Socket: "/s"}); err != nil {
		t.Fatal(err)
	}
	if kind := lockKind(path); kind != lockLive {
		t.Fatalf("this process on this boot: kind=%q, want %q", kind, lockLive)
	}

	if err := writeLockInfo(path, lockInfo{PID: deadPID(t), Boot: bootID(), Start: 1}); err != nil {
		t.Fatal(err)
	}
	if kind := lockKind(path); kind != lockStale {
		t.Fatalf("a pid no process has: kind=%q, want %q", kind, lockStale)
	}

	if bootID() == "" {
		t.Skip("no boot id on this platform: a foreign record cannot be told from a live one")
	}
	if err := writeLockInfo(path, lockInfo{PID: os.Getpid(), Boot: "00000000-0000-0000-0000-000000000000", Start: 1}); err != nil {
		t.Fatal(err)
	}
	if kind := lockKind(path); kind != lockForeign {
		t.Fatalf("another boot's record with a pid that answers: kind=%q, want %q", kind, lockForeign)
	}
}

func TestLockInfoRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), pidName)
	want := lockInfo{PID: 4242, Boot: "abc", Start: 1700000000, Socket: "/root/.supd.sock"}
	if err := writeLockInfo(path, want); err != nil {
		t.Fatal(err)
	}
	got, ok := readLockInfo(path)
	if !ok {
		t.Fatal("the pid file did not parse")
	}
	if got != want {
		t.Fatalf("read %+v, want %+v", got, want)
	}
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v, want 0600", st.Mode().Perm())
	}
}

// TestWaitForLockNamesTheHolderFromTheLockFile is the simultaneous start: the
// winner has taken the lock but has not written its pid file yet, so the loser
// names it from the record in the lock file rather than printing `pid=0`.
func TestWaitForLockNamesTheHolderFromTheLockFile(t *testing.T) {
	dir := t.TempDir()
	pidPath := filepath.Join(dir, pidName)
	lockPath := filepath.Join(dir, lockName)
	want := lockInfo{PID: os.Getpid(), Boot: bootID(), Start: 1, Socket: "/root/.supd.sock"}
	if err := os.WriteFile(lockPath, lockBody(want), 0o600); err != nil {
		t.Fatal(err)
	}
	info := waitForLock(pidPath, lockPath)
	if info != want {
		t.Fatalf("waitForLock read %+v, want the lock file's holder %+v", info, want)
	}
}

func TestAcquireFileLock(t *testing.T) {
	path := filepath.Join(t.TempDir(), lockName)
	first, err := acquireFileLock(path)
	if err != nil {
		t.Fatal(err)
	}
	second, err := acquireFileLock(path)
	if err == nil {
		second.release()
		t.Fatal("a second lock was taken while the first was held")
	}
	if !errors.Is(err, syscall.EWOULDBLOCK) {
		t.Fatalf("second lock: %v, want EWOULDBLOCK", err)
	}
	first.release()
	again, err := acquireFileLock(path)
	if err != nil {
		t.Fatalf("after the release: %v", err)
	}
	again.release()
}

// deadPID is a pid no process has: the child of a finished command, reaped, so
// the pid file's stale branch is read without waiting on a timeout.
func deadPID(t *testing.T) int {
	t.Helper()
	cmd := exec.Command("true")
	if err := cmd.Run(); err != nil {
		t.Skipf("no `true` to take a dead pid from: %v", err)
	}
	return cmd.Process.Pid
}
