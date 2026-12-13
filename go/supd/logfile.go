package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// The daemon's log is evidence, not an archive: it records the start, the lock
// takeover, every start, send, sync and refusal, and the stop. It is capped the
// way the journal is, because a long-lived phone daemon must not grow an
// unbounded file beside the checkout (#676).

const (
	// logCap bounds the file. The newest entries are what a reader wants, and
	// history older than a megabyte is not worth a disk on a phone.
	logCap = 1 << 20
	// logKeep is what a rotation leaves: the newest lines that fit, so a
	// rotation is rare instead of one per append once the cap is reached.
	logKeep = logCap / 2
)

func (d *daemon) openLog() error {
	file, err := os.OpenFile(filepath.Join(d.opts.root, logName),
		os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	d.logFile = file
	// A restart appends to what the last daemon left, and the size it already
	// has is where the cap starts counting.
	if info, err := file.Stat(); err == nil {
		d.logSize = info.Size()
	}
	return nil
}

func (d *daemon) log(format string, args ...any) {
	line := fmt.Sprintf(format, args...)
	fmt.Fprintf(os.Stderr, "%s\n", line)
	d.appendLog(fmt.Sprintf("%s %s\n", isoUTC(d.now()), line))
}

// appendLog writes one line and rotates first when it would take the file past
// logCap. A rotation keeps the newest lines, so the current start/stop history
// survives while the oldest entries go.
func (d *daemon) appendLog(line string) {
	d.logMu.Lock()
	defer d.logMu.Unlock()
	if d.logFile == nil {
		return
	}
	if d.logSize+int64(len(line)) > logCap {
		d.rotateLogLocked()
	}
	if d.logFile == nil {
		return
	}
	written, err := io.WriteString(d.logFile, line)
	if err != nil {
		return
	}
	d.logSize += int64(written)
}

// rotateLogLocked rewrites the log with the newest lines that fit logKeep and
// reopens it. The writer holds the old inode, so it has to be closed: an
// append after the rename would grow a file no reader opens.
func (d *daemon) rotateLogLocked() {
	path := filepath.Join(d.opts.root, logName)
	raw, err := os.ReadFile(path)
	if err != nil {
		return
	}
	body := keepNewestLines(string(raw), logKeep)
	d.logFile.Close()
	d.logFile = nil
	d.logSize = 0
	if err := writeAtomic(path, []byte(body), 0o600); err == nil {
		d.logSize = int64(len(body))
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	d.logFile = file
	if d.logSize == 0 {
		// The rewrite failed, so the path still holds the file that was
		// there; its size is where the cap resumes.
		if info, err := file.Stat(); err == nil {
			d.logSize = info.Size()
		}
	}
}
