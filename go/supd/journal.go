package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"os"
	"strings"
	"sync"
	"time"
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
	// subscriberQueue bounds one live subscriber. Publishing never waits: a
	// subscriber that has this many unread events is dropped (see the
	// subscribe section in verbs.go), so a reader that stopped reading cannot
	// hold the daemon or another subscriber.
	subscriberQueue = 256
)

var (
	errNoJournal  = errors.New("the journal is not open")
	errEmptyEvent = errors.New("a journal event needs a session and a state")
)

type journal struct {
	path string
	mu   sync.Mutex
	last int64
	size int64
	// now is the clock every event's `at` is stamped from (#749). The daemon
	// hands it its own, so a test's fixed clock reaches the journal too.
	now func() int64
	// subs is the live readers of a `subscribe` connection. It is process
	// memory only: no daemon state is written for a reader, and a restart
	// drops every subscriber (#620).
	subs map[*subscriber]struct{}
}

// subscriber is one live reader's queue and its drop signal. closed is closed
// exactly once, when the journal drops the reader because its queue filled or
// when the connection's handler unsubscribes it.
type subscriber struct {
	ch     chan wire.JournalEvent
	closed chan struct{}
}

// subscribe registers a reader before its replay read, so an event appended
// while the handler catches up is delivered live rather than lost.
func (j *journal) subscribe() *subscriber {
	sub := &subscriber{
		ch:     make(chan wire.JournalEvent, subscriberQueue),
		closed: make(chan struct{}),
	}
	if j == nil {
		close(sub.closed)
		return sub
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.subs == nil {
		j.subs = make(map[*subscriber]struct{})
	}
	j.subs[sub] = struct{}{}
	return sub
}

// unsubscribe forgets a reader. It is safe to call after the journal already
// dropped it, so a handler that returns for any reason cleans up once.
func (j *journal) unsubscribe(sub *subscriber) {
	if j == nil || sub == nil {
		return
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if _, ok := j.subs[sub]; ok {
		delete(j.subs, sub)
		close(sub.closed)
	}
}

// publishLocked hands one event to every reader without waiting. The caller
// holds j.mu, so the queues see events in cursor order. A full queue is the
// signal that its reader stopped reading: the reader is dropped here and its
// handler ends with a final error frame.
func (j *journal) publishLocked(ev wire.JournalEvent) {
	for sub := range j.subs {
		select {
		case sub.ch <- ev:
		default:
			delete(j.subs, sub)
			close(sub.closed)
		}
	}
}

// openJournal reads the cursor and the size the file already has. A missing
// file is a journal that has recorded nothing yet, not an error. The journal
// starts on the wall clock; the daemon replaces it with its own clock.
func openJournal(path string) *journal {
	j := &journal{path: path, now: time.Now().Unix}
	if info, err := os.Stat(path); err == nil {
		j.size = info.Size()
	}
	_, j.last = readJournal(path, 0)
	return j
}

// readJournal returns the entries after since and the newest cursor the file
// holds. The cursor never goes backwards: a caller whose cursor is ahead of
// the file (a rotation or a rewrite) gets no events and keeps its cursor.
func readJournal(path string, since int64) ([]wire.JournalEvent, int64) {
	file, err := os.Open(path)
	if err != nil {
		return nil, since
	}
	defer file.Close()
	events := []wire.JournalEvent{}
	last := since
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 64*1024), journalCap)
	for scanner.Scan() {
		var ev wire.JournalEvent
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
// two writers (or one writer and a rotation) cannot reuse a number. The error
// is what the caller's commit order rests on (#672): a transition whose event
// could not be written must not reach the store.
func (j *journal) append(session, from, to, reason string) error {
	if j == nil {
		return errNoJournal
	}
	if session == "" || to == "" {
		return errEmptyEvent
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	ev := wire.JournalEvent{
		Cursor:  j.last + 1,
		At:      isoUTC(j.now()),
		Session: session,
		From:    oneLine(from),
		To:      oneLine(to),
		Reason:  oneLine(reason),
	}
	line, err := json.Marshal(ev)
	if err != nil {
		return err
	}
	data := append(line, '\n')
	if j.size+int64(len(data)) > journalCap {
		j.rotate()
	}
	file, err := os.OpenFile(j.path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return fmt.Errorf("cannot open the journal: %w", err)
	}
	written, err := file.Write(data)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err == nil && written != len(data) {
		// A short write is not reported by Write; the cursor would claim a
		// line the file does not hold, so a mismatch is a failed append.
		err = fmt.Errorf("wrote %d of %d bytes", written, len(data))
	}
	if err != nil {
		return fmt.Errorf("cannot append to the journal: %w", err)
	}
	// Only a line the file holds earns its cursor: a later append reuses the
	// number instead of leaving a gap a reader would wait for.
	j.last = ev.Cursor
	j.size += int64(written)
	// The event is published only once the journal holds it, so
	// `GET /events` and `subscribe` answer the same events: a reader that
	// reconnects with the cursor this event earned cannot miss it.
	j.publishLocked(ev)
	return nil
}

// rotate drops the oldest lines until the newest ones fit in journalKeep, and
// leaves the cursor alone: the next append continues from j.last, so a reader
// that held an older cursor still sees only new events.
func (j *journal) rotate() {
	raw, err := os.ReadFile(j.path)
	if err != nil {
		return
	}
	body := keepNewestLines(string(raw), journalKeep)
	if err := writeAtomic(j.path, []byte(body), 0o600); err != nil {
		return
	}
	j.size = int64(len(body))
}

// keepNewestLines returns the whole lines of raw, oldest first, that fit in
// limit bytes; at least the newest line is kept even when it alone is larger.
// The journal and the daemon log both keep their newest entries this way, so a
// rotation cannot leave either file truncated mid-line.
func keepNewestLines(raw string, limit int) string {
	lines := strings.Split(strings.TrimRight(raw, "\n"), "\n")
	keep := make([]string, 0, len(lines))
	size := 0
	for i := len(lines) - 1; i >= 0; i-- {
		line := lines[i]
		if line == "" {
			continue
		}
		if size+len(line)+1 > limit && len(keep) > 0 {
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
	return b.String()
}
