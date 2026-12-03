package main

import (
	"bufio"
	"encoding/json"
	"os"
	"strings"
	"sync"
)

// The journal is the machine's transition history (#581): one JSON line per
// state change, with a cursor that only grows. The store keeps each session's
// last state; this keeps the steps that led there, so a reader can ask
// `GET /events?since=N` and get only what it has not seen.
//
// The cursor is derived from the file, never from process memory: a rewritten
// binary, a restarted daemon or a reader holding an old cursor all see the
// same sequence. A corrupt line is skipped rather than killing the read.

const (
	// journalCap bounds the file. A journal is evidence, not an archive: the
	// newest events are what a reader polls for, and history older than a
	// megabyte is not worth a disk on a phone.
	journalCap = 1 << 20
	// journalKeep is what a rotation leaves: the newest lines that fit, so a
	// rotation is rare instead of one per append once the cap is reached.
	journalKeep = journalCap / 2
)

type journalEvent struct {
	Cursor  int64  `json:"cursor"`
	At      string `json:"at"`
	Session string `json:"session"`
	From    string `json:"from,omitempty"`
	To      string `json:"to"`
	Reason  string `json:"reason,omitempty"`
}

type eventsDoc struct {
	Cursor int64          `json:"cursor"`
	Events []journalEvent `json:"events"`
}

type journal struct {
	path string
	mu   sync.Mutex
	last int64
	size int64
}

// openJournal reads the cursor and the size the file already has. A missing
// file is a journal that has recorded nothing yet, not an error.
func openJournal(path string) *journal {
	j := &journal{path: path}
	if info, err := os.Stat(path); err == nil {
		j.size = info.Size()
	}
	_, j.last = readJournal(path, 0)
	return j
}

// readJournal returns the entries after since and the newest cursor the file
// holds. The cursor never goes backwards: a caller whose cursor is ahead of
// the file (a rotation or a rewrite) gets no events and keeps its cursor.
func readJournal(path string, since int64) ([]journalEvent, int64) {
	file, err := os.Open(path)
	if err != nil {
		return nil, since
	}
	defer file.Close()
	events := []journalEvent{}
	last := since
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 64*1024), journalCap)
	for scanner.Scan() {
		var ev journalEvent
		if err := json.Unmarshal(scanner.Bytes(), &ev); err != nil {
			// A torn line is what a killed writer leaves. It is skipped, and
			// the cursors after it are still read.
			continue
		}
		if ev.Cursor <= 0 || ev.Session == "" || ev.To == "" {
			continue
		}
		if ev.Cursor > last {
			last = ev.Cursor
		}
		if ev.Cursor > since {
			events = append(events, ev)
		}
	}
	return events, last
}

// append records one transition. The cursor is the file's newest, plus one, so
// two writers (or one writer and a rotation) cannot reuse a number.
func (j *journal) append(session, from, to, reason string) {
	if j == nil || session == "" || to == "" {
		return
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	j.last++
	ev := journalEvent{
		Cursor:  j.last,
		At:      isoUTC(now()),
		Session: session,
		From:    oneLine(from),
		To:      oneLine(to),
		Reason:  oneLine(reason),
	}
	line, err := json.Marshal(ev)
	if err != nil {
		j.last--
		return
	}
	data := append(line, '\n')
	if j.size+int64(len(data)) > journalCap {
		j.rotate()
	}
	file, err := os.OpenFile(j.path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	written, err := file.Write(data)
	file.Close()
	if err == nil {
		j.size += int64(written)
	}
}

// rotate drops the oldest lines until the newest ones fit in journalKeep, and
// leaves the cursor alone: the next append continues from j.last, so a reader
// that held an older cursor still sees only new events.
func (j *journal) rotate() {
	raw, err := os.ReadFile(j.path)
	if err != nil {
		return
	}
	lines := strings.Split(strings.TrimRight(string(raw), "\n"), "\n")
	keep := make([]string, 0, len(lines))
	size := 0
	for i := len(lines) - 1; i >= 0; i-- {
		line := lines[i]
		if line == "" {
			continue
		}
		if size+len(line)+1 > journalKeep && len(keep) > 0 {
			break
		}
		keep = append(keep, line)
		size += len(line) + 1
	}
	// keep is newest first; the file is oldest first.
	var b strings.Builder
	for i := len(keep) - 1; i >= 0; i-- {
		b.WriteString(keep[i])
		b.WriteString("\n")
	}
	if err := writeAtomic(j.path, []byte(b.String()), 0o600); err != nil {
		return
	}
	j.size = int64(b.Len())
}
