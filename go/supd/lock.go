package main

import (
	"fmt"
	"os"
	"strings"
	"syscall"
	"time"
)

// lockInfo is what the pid file records: the process, the boot it was started
// on (a pid from another boot may have been recycled), the start time and the
// socket it listens on.
type lockInfo struct {
	PID    int
	Boot   string
	Start  int64
	Socket string
}

const (
	lockNone    = "none"
	lockLive    = "live"
	lockStale   = "stale"
	lockForeign = "foreign"
)

func readLockInfo(path string) (lockInfo, bool) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return lockInfo{}, false
	}
	var info lockInfo
	seen := false
	for _, line := range strings.Split(string(raw), "\n") {
		key, value, ok := strings.Cut(strings.TrimSuffix(line, "\r"), "=")
		if !ok {
			continue
		}
		switch key {
		case "pid":
			if isNum(value) {
				info.PID = atoi(value)
				seen = true
			}
		case "boot":
			info.Boot = value
		case "start":
			if isNum(value) {
				info.Start = atoi64(value)
			}
		case "socket":
			info.Socket = value
		}
	}
	return info, seen
}

// lockKind answers what a pid file says about the lock it names: `live` when
// the pid answers on this boot, `stale` when no process has that pid, and
// `foreign` when the record is from another boot. A foreign record outranks the
// pid's answer, because another boot may have given its pid to something else.
func lockKind(path string) string {
	info, ok := readLockInfo(path)
	if !ok {
		return lockNone
	}
	if info.Boot != "" {
		if boot := bootID(); boot != "" && boot != info.Boot {
			return lockForeign
		}
	}
	if !pidAlive(info.PID) {
		return lockStale
	}
	return lockLive
}

// bootID is the kernel's boot id, empty where the platform does not offer one:
// a comparison with nothing would call every record foreign, so the pid's
// answer is used instead.
func bootID() string {
	raw, err := os.ReadFile("/proc/sys/kernel/random/boot_id")
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(raw))
}

func pidAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err == nil || err == syscall.EPERM
}

func writeLockInfo(path string, info lockInfo) error {
	body := fmt.Sprintf("pid=%d\nboot=%s\nstart=%d\nsocket=%s\n",
		info.PID, info.Boot, info.Start, info.Socket)
	return writeAtomic(path, []byte(body), 0o600)
}

// waitForLock waits for the winner of a race to write its pid file, so the
// loser names the daemon instead of `pid=0`.
func waitForLock(path string) lockInfo {
	deadline := time.Now().Add(2 * time.Second)
	for {
		if info, ok := readLockInfo(path); ok && info.PID > 0 {
			return info
		}
		if time.Now().After(deadline) {
			return lockInfo{}
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// fileLock is the machine's one daemon. The flock, not the pid file, is what
// keeps it one: the kernel drops it when the process dies, even with -9, so a
// dead daemon's lock is taken over instead of leaking.
type fileLock struct {
	file *os.File
}

func acquireFileLock(path string) (*fileLock, error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		file.Close()
		return nil, err
	}
	return &fileLock{file: file}, nil
}

func (l *fileLock) release() {
	if l == nil || l.file == nil {
		return
	}
	syscall.Flock(int(l.file.Fd()), syscall.LOCK_UN)
	l.file.Close()
	l.file = nil
}
