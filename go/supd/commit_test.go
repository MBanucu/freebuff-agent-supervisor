package main

import (
	"errors"
	"freebuff-agent-supervisor/go/internal/wire"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// awaitJournal reads the journal until it holds want events. A start journals
// its recording's metadata transition from another goroutine, so a test that
// compares history across a restart has to read a settled journal (#750).
func awaitJournal(t *testing.T, path string, want int) ([]wire.JournalEvent, int64) {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for {
		events, cursor := readJournal(path, 0)
		if len(events) >= want {
			return events, cursor
		}
		if time.Now().After(deadline) {
			t.Fatalf("the journal holds %d event(s), want %d", len(events), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func mustLoadStore(t *testing.T, path string) *store {
	t.Helper()
	st, err := loadStore(path)
	if err != nil {
		t.Fatalf("loadStore(%s): %v", path, err)
	}
	return st
}

// TestCommitLeavesRestartableStateWhenTheStoreWriteFails is the acceptance's
// half-crash: the journal took the transition and the snapshot did not. The
// commit reports the failure, the journal holds the row's new state, and a
// restart reconciles the row from it (#672).
func TestCommitLeavesRestartableStateWhenTheStoreWriteFails(t *testing.T) {
	root := t.TempDir()
	storePath := filepath.Join(root, storeName)
	journalPath := filepath.Join(root, eventsName)

	before := &store{path: storePath, sessions: map[string]*session{"crash": {
		Name: "crash", Dir: "/w/crash", Tmux: "fb-crash", Model: "m-1",
		State: "stopped", At: 1700000000, Archived: true,
	}}}
	if err := before.save(); err != nil {
		t.Fatal(err)
	}
	d := &daemon{opts: options{now: time.Now().Unix}, store: mustLoadStore(t, storePath),
		journal: openJournal(journalPath)}

	// The snapshot write cannot land, as a full or read-only root leaves it.
	backup := storePath + ".crashed"
	if err := os.Rename(storePath, backup); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(storePath, 0o700); err != nil {
		t.Fatal(err)
	}

	row, _ := d.store.get("crash")
	row.State, row.Archived = "started", false
	err := d.commit("crash", "stopped", "started", "")
	if err == nil || !strings.Contains(err.Error(), "cannot write the store") {
		t.Fatalf("commit on a store that cannot be written: %v", err)
	}
	events, _ := readJournal(journalPath, 0)
	if len(events) != 1 || events[0].Session != "crash" || events[0].To != "started" {
		t.Fatalf("the journal does not hold the transition: %+v", events)
	}

	// The crash left the earlier snapshot on disk. A restart must repair the
	// row from the journal before rebuilding from tmux.
	if err := os.Remove(storePath); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(backup, storePath); err != nil {
		t.Fatal(err)
	}
	restarted := &daemon{opts: options{now: time.Now().Unix}, store: mustLoadStore(t, storePath),
		journal: openJournal(journalPath)}
	if got := restarted.reconcile(); got != 1 {
		t.Fatalf("reconcile repaired %d row(s), want 1", got)
	}
	repaired, ok := restarted.store.get("crash")
	if !ok {
		t.Fatal("the reconciled row is missing")
	}
	if repaired.State != "started" || repaired.Archived {
		t.Fatalf("the reconciled row reads %+v", *repaired)
	}
	// The repair reached the snapshot, so the next reader agrees.
	again := mustLoadStore(t, storePath)
	persisted, _ := again.get("crash")
	if persisted == nil || persisted.State != "started" || persisted.Archived {
		t.Fatalf("the repaired row did not reach the store: %+v", persisted)
	}
}

// TestCommitDoesNotWriteTheStoreWhenTheJournalFails pins the order from the
// other side: an event that could not be journaled must not reach the snapshot,
// or the row would be a transition history cannot explain.
func TestCommitDoesNotWriteTheStoreWhenTheJournalFails(t *testing.T) {
	root := t.TempDir()
	storePath := filepath.Join(root, storeName)
	journalPath := filepath.Join(root, eventsName)

	before := &store{path: storePath, sessions: map[string]*session{"row": {
		Name: "row", Dir: "/w/row", Tmux: "fb-row", State: "started", At: 1700000000,
	}}}
	if err := before.save(); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(journalPath, 0o700); err != nil {
		t.Fatal(err)
	}
	d := &daemon{opts: options{now: time.Now().Unix}, store: mustLoadStore(t, storePath),
		journal: openJournal(journalPath)}

	row, _ := d.store.get("row")
	row.State, row.Archived = "stopped", true
	if err := d.commit("row", "started", "stopped", ""); err == nil {
		t.Fatal("commit wrote a store for an event the journal refused")
	}
	back := mustLoadStore(t, storePath)
	row, _ = back.get("row")
	if row.State != "started" || row.Archived {
		t.Fatalf("the store moved without a journal line: %+v", *row)
	}
}

// TestReconcileKeepsARowTheJournalCannotDescribe: a refusal moves a row after
// its last lifecycle event, and the event must not roll it back on restart.
func TestReconcileKeepsARowTheJournalCannotDescribe(t *testing.T) {
	root := t.TempDir()
	storePath := filepath.Join(root, storeName)
	journalPath := filepath.Join(root, eventsName)
	saved := &store{path: storePath, sessions: map[string]*session{"held": {
		Name: "held", State: "refused", At: time.Now().Unix() + 3600,
	}}}
	if err := saved.save(); err != nil {
		t.Fatal(err)
	}
	j := openJournal(journalPath)
	if err := j.append("held", "started", "started", ""); err != nil {
		t.Fatal(err)
	}
	d := &daemon{opts: options{now: time.Now().Unix}, store: mustLoadStore(t, storePath), journal: j}
	if got := d.reconcile(); got != 0 {
		t.Fatalf("reconcile repaired %d row(s), want the refused row left alone", got)
	}
	row, _ := d.store.get("held")
	if row.State != "refused" {
		t.Fatalf("the refused row reads %+v", *row)
	}
}

// TestStoreRefusesAnUnknownVersion is the acceptance's version case: version 1
// is read, a file predating the field is read as 1, and anything else is
// refused rather than guessed at.
func TestStoreRefusesAnUnknownVersion(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, storeName)
	if err := os.WriteFile(path, []byte("version=2\nsession=future\nstate=started\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadStore(path); err == nil || !strings.Contains(err.Error(), "unknown store version 2") {
		t.Fatalf("loadStore read an unknown version: %v", err)
	}

	legacy := filepath.Join(dir, "legacy")
	if err := os.WriteFile(legacy, []byte("session=old\nstate=stopped\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	st := mustLoadStore(t, legacy)
	if _, ok := st.get("old"); !ok {
		t.Fatal("a store without a version line was not read as version 1")
	}
}

// TestDaemonRefusesAnUnknownStoreVersion is the refusal a caller sees: the
// daemon exits instead of starting on rows it does not understand, and the file
// is left where it was.
func TestDaemonRefusesAnUnknownStoreVersion(t *testing.T) {
	sb := newSandbox(t)
	path := filepath.Join(sb.root, storeName)
	body := "version=2\nsession=future\nstate=started\n"
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	proc := sb.spawnDaemon(0)
	err := proc.wait()
	if err == nil {
		t.Fatal("the daemon started on an unknown store version")
	}
	var exitErr *exec.ExitError
	if !errors.As(err, &exitErr) || exitErr.ExitCode() != 1 {
		t.Fatalf("the daemon ended with %v, want exit 1", err)
	}
	if errOut := proc.errOut.String(); !strings.Contains(errOut, "unknown store version 2") {
		t.Fatalf("the refusal reads %q", errOut)
	}
	raw, readErr := os.ReadFile(path)
	if readErr != nil || string(raw) != body {
		t.Fatalf("the refused store was changed: %q (%v)", raw, readErr)
	}
}

// TestRebuildAfterCrashRestoresRowsAndHistory is the acceptance's rebuild: the
// journal holds the `started` transition, the snapshot still has the row at its
// pre-commit state, and a restarted daemon reconciles and rebuilds the row the
// journal describes without adding history of its own.
func TestRebuildAfterCrashRestoresRowsAndHistory(t *testing.T) {
	sb := newSandbox(t)
	proc := sb.startDaemon(0)
	dir := newPlainDir(t)
	if _, errOut, code := sb.run("start", "crash-1", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start crash-1: code=%d stderr=%s", code, errOut)
	}
	journalPath := filepath.Join(sb.root, eventsName)
	before, cursor := awaitJournal(t, journalPath, 2)
	if before[0].To != "started" {
		t.Fatalf("the journal before the crash: %+v", before)
	}

	// -9 loses the snapshot's transition but not the journal line, which was
	// written first.
	sb.killDaemon(proc)
	storePath := filepath.Join(sb.root, storeName)
	raw, err := os.ReadFile(storePath)
	if err != nil {
		t.Fatal(err)
	}
	stale := strings.Replace(string(raw), "state=started", "state=starting", 1)
	if stale == string(raw) {
		t.Fatalf("the store did not hold the row's state:\n%s", raw)
	}
	if err := os.WriteFile(storePath, []byte(stale), 0o600); err != nil {
		t.Fatal(err)
	}

	proc = sb.startDaemon(0)
	doc := sb.status()
	if doc.Count != 1 || len(doc.Sessions) != 1 {
		t.Fatalf("after the crash status reads %+v", doc.Sessions)
	}
	row := doc.Sessions[0]
	if row.Name != "crash-1" || row.State != "started" || !row.Live {
		t.Fatalf("the rebuilt row reads %+v", row)
	}
	if row.Dir != dir || row.Model != "m-1" {
		t.Fatalf("the rebuilt row lost its facts: %+v", row)
	}
	after, afterCursor := readJournal(journalPath, 0)
	if len(after) != len(before) || afterCursor != cursor {
		t.Fatalf("the rebuild rewrote history: before=%+v after=%+v", before, after)
	}
}

// TestKillBetweenTheTwoWritesReplaysTheTransition is the matrix for the two
// mutations that used to reach the store without a journal line: pointing a row
// at its recording, and dropping an adopted row whose pane is gone. Each case
// starts from the state a kill between commit's two writes leaves — the journal
// holds the transition, the snapshot does not — and states what a restart makes
// of it (#750).
func TestKillBetweenTheTwoWritesReplaysTheTransition(t *testing.T) {
	cases := []struct {
		name string
		// row is what the snapshot holds: the store the killed daemon left.
		row session
		// record is the transition that reached the journal before the kill.
		record transition
		// wantState, wantArchived and wantCast are the row a restart leaves
		// in memory; wantGone is the other answer, a row the drop removed.
		wantGone     bool
		wantState    string
		wantArchived bool
		wantCast     string
		wantRepaired int
	}{
		{
			name:         "cast assignment",
			row:          session{Name: "kept", Dir: "/w/kept", Tmux: "fb-kept", State: "started", At: 1700000000},
			record:       transition{name: "kept", from: "started", to: "started", reason: "cast=" + filepath.Join(castDirName, "kept-1.cast")},
			wantState:    "started",
			wantRepaired: 0,
		},
		{
			name:         "adopted drop",
			row:          session{Name: "kept", Dir: "/w/kept", Tmux: "fb-kept", State: "started", At: 1700000000, Adopted: true},
			record:       transition{name: "kept", from: "started", to: "dropped", reason: "the adopted session's pane is gone"},
			wantGone:     true,
			wantRepaired: 1,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			storePath := filepath.Join(root, storeName)
			journalPath := filepath.Join(root, eventsName)

			row := tc.row
			before := &store{path: storePath, sessions: map[string]*session{row.Name: &row}}
			if err := before.save(); err != nil {
				t.Fatal(err)
			}
			j := openJournal(journalPath)
			if err := j.append(tc.record.name, tc.record.from, tc.record.to, tc.record.reason); err != nil {
				t.Fatal(err)
			}

			d := &daemon{opts: options{now: time.Now().Unix}, store: mustLoadStore(t, storePath), journal: j}
			if got := d.reconcile(); got != tc.wantRepaired {
				t.Fatalf("reconcile repaired %d row(s), want %d", got, tc.wantRepaired)
			}
			// The restart reads what reconcile left, so the repair itself must
			// be in the snapshot, not only in memory.
			after := mustLoadStore(t, storePath)
			for _, each := range []*store{d.store, after} {
				got, ok := each.get(tc.row.Name)
				if tc.wantGone {
					if ok {
						t.Fatalf("the dropped row survived the restart: %+v", *got)
					}
					continue
				}
				if !ok {
					t.Fatal("the row is missing after the restart")
				}
				if got.State != tc.wantState || got.Archived != tc.wantArchived || got.Cast != tc.wantCast {
					t.Fatalf("the row reads %+v, want state=%s archived=%t cast=%q",
						*got, tc.wantState, tc.wantArchived, tc.wantCast)
				}
			}
		})
	}
}

// TestALiveSessionDoesNotReadAStaleLedger pins refusal ownership (#750): the
// ledger is the durable sentence and rows() merges it into a row with no pane to
// explain itself, so a sentence left behind for a session that is running again
// cannot turn a live row into a refused one.
func TestALiveSessionDoesNotReadAStaleLedger(t *testing.T) {
	stale := &refusal{Session: "kept", Sentence: "the account is at its concurrent-session limit", At: isoUTC(1700000000)}
	newDaemon := func() *daemon {
		return &daemon{
			opts: options{now: func() int64 { return 1700000100 }},
			store: &store{sessions: map[string]*session{"kept": {
				Name: "kept", Tmux: "fb-kept", State: "started", At: 1700000000,
			}}},
			refusal: stale,
		}
	}

	live := newDaemon().rows(map[string]bool{"kept": true}, true)
	if len(live) != 1 {
		t.Fatalf("rows returned %d row(s), want 1", len(live))
	}
	if live[0].State != "started" || live[0].Reason != "" {
		t.Fatalf("a live session read the stale ledger: %+v", live[0])
	}

	// With no pane, the ledger is exactly what the row has to say.
	idle := newDaemon().rows(map[string]bool{}, true)
	if len(idle) != 1 || idle[0].Reason != stale.Sentence || idle[0].State != "stopped" {
		t.Fatalf("a row with no pane did not read the ledger: %+v", idle)
	}
}
