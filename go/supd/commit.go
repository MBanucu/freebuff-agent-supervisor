package main

import (
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"time"
)

// One transition, one commit order (#672). The journal is append-only and the
// store is a snapshot, so the two can only be kept in one order: the event is
// journaled first, then the row reaches the snapshot. A crash between the two
// writes then leaves a transition the journal holds and the store has not
// applied, which reconcile replays on startup. The other order would leave a
// row whose transition was never recorded, with no way to know what it was.
//
// Every verb records a transition through commit or commitAll; nothing writes
// the store and then the journal for the same change.

// transition is one row change a caller has already made in memory.
type transition struct {
	name   string
	from   string
	to     string
	reason string
}

// commit records one transition. The caller holds d.mu, or owns the row for
// the length of the call.
func (d *daemon) commit(name, from, to, reason string) error {
	return d.commitAll([]transition{{name: name, from: from, to: to, reason: reason}})
}

// commitAll journals every transition, then writes the snapshot once. It is
// what a rebuild uses to record many recovered rows without a write per row.
func (d *daemon) commitAll(transitions []transition) error {
	if len(transitions) == 0 {
		return nil
	}
	for _, tr := range transitions {
		if err := d.journal.append(tr.name, tr.from, tr.to, tr.reason); err != nil {
			return fmt.Errorf("%s: cannot record the transition: %w", tr.name, err)
		}
	}
	if err := d.store.save(); err != nil {
		return fmt.Errorf("cannot write the store: %w", err)
	}
	return nil
}

// recordEvent journals a transition that does not change a row, such as a
// delivered message. A reader polls the journal for those, but there is no
// snapshot to disagree with.
func (d *daemon) recordEvent(name, from, to, reason string) {
	if err := d.journal.append(name, from, to, reason); err != nil {
		d.log("supd: %s: %v", name, err)
	}
}

// transitionMovesRow reports whether a journal state describes a store row.
// `sent` and `refused` do not: a message is not a lifecycle step, and a
// refusal is recorded against a session that may have no row at all.
func transitionMovesRow(to string) bool {
	switch to {
	case "started", "resumed", "stopped":
		return true
	}
	return false
}

// reconcile brings the store back in line with the journal after a crash
// between the two writes. The newest lifecycle event per session is the truth,
// because commit wrote it first; a row that disagrees is repaired, saved, and
// reported. A row the journal no longer mentions is kept and counted: a
// rotation can drop its transitions, and the store is then all there is.
func (d *daemon) reconcile() int {
	events, _ := readJournal(d.journal.path, 0)
	newest := make(map[string]wire.JournalEvent)
	for _, ev := range events {
		if transitionMovesRow(ev.To) {
			newest[ev.Session] = ev
		}
	}
	repaired, unjournaled := 0, 0
	for _, name := range d.store.names() {
		sess, ok := d.store.get(name)
		if !ok {
			continue
		}
		ev, ok := newest[name]
		if !ok {
			unjournaled++
			continue
		}
		if sess.State == ev.To {
			continue
		}
		at := eventUnix(ev.At)
		if at != 0 && at < sess.At {
			// The row was moved after the journal's last lifecycle event — by
			// a refusal, which is recorded separately — so the snapshot is the
			// newer fact and the event does not describe it.
			continue
		}
		from := sess.State
		sess.State = ev.To
		if at != 0 {
			sess.At = at
		}
		if ev.Reason != "" {
			sess.Reason = ev.Reason
		}
		// The row's archive follows its state: a resumed or started session
		// is live, and a stopped one is the recording a session left behind.
		sess.Archived = ev.To == "stopped"
		d.log("supd: reconcile name=%s %s -> %s (the store missed the journal's transition)",
			name, from, ev.To)
		repaired++
	}
	if repaired > 0 {
		if err := d.store.save(); err != nil {
			d.log("supd: reconcile: cannot write the store: %v", err)
		}
	}
	if unjournaled > 0 {
		d.log("supd: reconcile: %d row(s) have no journal transition; the store's rows are kept", unjournaled)
	}
	return repaired
}

// eventUnix reads an event's timestamp back into the seconds a row keeps. A
// line without a readable time leaves the row's own time alone.
func eventUnix(at string) int64 {
	parsed, err := time.Parse(time.RFC3339, at)
	if err != nil {
		return 0
	}
	return parsed.Unix()
}
