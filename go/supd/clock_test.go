package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// TestOneClockStampsJournalRowAndLaunch is #749's deterministic clock: the one
// function options injects is what the journal's `at`, a row's `age` and the
// launch countdown's seconds are measured against, so none of them can drift
// with the wall clock between the reads.
func TestOneClockStampsJournalRowAndLaunch(t *testing.T) {
	pinned := time.Date(2026, time.December, 13, 12, 0, 0, 0, time.UTC).Unix()
	launchAge := int64(100)
	rowAge := int64(42)

	root := t.TempDir()
	launchEpoch := pinned - launchAge
	launch := fmt.Sprintf("at=%s\nepoch=%d\nname=seeded\n", isoUTC(launchEpoch), launchEpoch)
	if err := os.WriteFile(filepath.Join(root, launchName), []byte(launch), 0o600); err != nil {
		t.Fatal(err)
	}

	journal := openJournal(filepath.Join(root, eventsName))
	d := &daemon{
		opts:    options{root: root, gap: 600, now: func() int64 { return pinned }},
		store:   &store{path: filepath.Join(root, storeName), sessions: map[string]*session{}},
		journal: journal,
		started: time.Unix(pinned, 0),
	}
	d.journal.now = d.now
	d.store.put(&session{Name: "pinned", Dir: "/w/pinned", Tmux: "fb-pinned",
		Model: "m-1", State: "started", At: pinned - rowAge})

	if err := d.journal.append("pinned", "starting", "started", ""); err != nil {
		t.Fatalf("append: %v", err)
	}
	events, _ := readJournal(journal.path, 0)
	if len(events) != 1 {
		t.Fatalf("the journal holds %d event(s), want 1", len(events))
	}
	if got, want := events[0].At, isoUTC(pinned); got != want {
		t.Fatalf("the journal's `at` is %q, want %q", got, want)
	}

	rows := d.rows(map[string]bool{}, false)
	if len(rows) != 1 {
		t.Fatalf("rows returned %d row(s), want 1", len(rows))
	}
	if rows[0].Age == nil {
		t.Fatal("the row has no age")
	}
	if got := *rows[0].Age; got != rowAge {
		t.Fatalf("the row's age is %ds, want %ds", got, rowAge)
	}

	doc := d.statusDoc()
	if doc.NextLaunch == nil {
		t.Fatal("status reports no next launch")
	}
	if got, want := doc.NextLaunch.Seconds, d.opts.gap-launchAge; got != want {
		t.Fatalf("the launch countdown is %ds, want %ds", got, want)
	}
	if got, want := doc.NextLaunch.At, isoUTC(launchEpoch+d.opts.gap); got != want {
		t.Fatalf("the launch countdown runs until %q, want %q", got, want)
	}
}
