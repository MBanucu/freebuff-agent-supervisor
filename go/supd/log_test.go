package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// logDaemon is a daemon that only owns a root, which is all openLog and
// appendLog read.
func logDaemon(t *testing.T) *daemon {
	t.Helper()
	d := &daemon{opts: options{root: t.TempDir(), now: time.Now().Unix}}
	if err := d.openLog(); err != nil {
		t.Fatalf("open the log: %v", err)
	}
	t.Cleanup(func() {
		if d.logFile != nil {
			d.logFile.Close()
		}
	})
	return d
}

func readLog(t *testing.T, d *daemon) string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(d.opts.root, logName))
	if err != nil {
		t.Fatalf("read the log: %v", err)
	}
	return string(raw)
}

// TestDaemonLogStaysBounded is #676's first acceptance: writing past the cap
// leaves a file no larger than the cap that still holds the newest line, and
// the oldest entries are the ones a rotation drops.
func TestDaemonLogStaysBounded(t *testing.T) {
	d := logDaemon(t)
	filler := strings.Repeat("x", 64*1024)
	for i := 0; i < 32; i++ {
		d.appendLog(fmt.Sprintf("old %02d %s\n", i, filler))
	}
	last := "the newest line"
	d.appendLog(last + "\n")

	info, err := os.Stat(filepath.Join(d.opts.root, logName))
	if err != nil {
		t.Fatalf("stat the log: %v", err)
	}
	if info.Size() > logCap {
		t.Fatalf("the log is %d bytes after writing past the %d-byte cap", info.Size(), logCap)
	}
	body := readLog(t, d)
	if !strings.Contains(body, last) {
		t.Fatal("a rotation dropped the newest line")
	}
	if strings.Contains(body, "old 00 ") {
		t.Fatal("a rotation kept the oldest line instead of the newest entries")
	}
	if !strings.HasPrefix(body, "old ") {
		t.Fatalf("a rotation left a partial line at the start: %q", firstLine(body))
	}
}

// TestDaemonLogRestartDoesNotDuplicate is #676's second acceptance: a restart
// appends to the file the last daemon capped, so an old line is still there
// once and the bounded size holds across the restart.
func TestDaemonLogRestartDoesNotDuplicate(t *testing.T) {
	d := logDaemon(t)
	filler := strings.Repeat("y", 64*1024)
	for i := 0; i < 24; i++ {
		d.appendLog(fmt.Sprintf("before %02d %s\n", i, filler))
	}
	marker := "marker written before the restart"
	d.appendLog(marker + "\n")
	d.logFile.Close()
	d.logFile = nil

	restarted := &daemon{opts: d.opts}
	if err := restarted.openLog(); err != nil {
		t.Fatalf("reopen the log: %v", err)
	}
	defer restarted.logFile.Close()
	restarted.appendLog("written after the restart\n")

	body := readLog(t, restarted)
	if count := strings.Count(body, marker); count != 1 {
		t.Fatalf("the marker appears %d time(s) after a restart, want once", count)
	}
	if !strings.Contains(body, "written after the restart") {
		t.Fatal("the restarted daemon did not append its line")
	}
	if int64(len(body)) > logCap {
		t.Fatalf("the restarted log is %d bytes, want at most %d", len(body), logCap)
	}
}

func firstLine(body string) string {
	if i := strings.IndexByte(body, '\n'); i >= 0 {
		return body[:i]
	}
	return body
}
