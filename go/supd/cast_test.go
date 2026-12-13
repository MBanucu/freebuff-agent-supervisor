package main

import (
	"bytes"
	"encoding/json"
	"freebuff-agent-supervisor/go/internal/wire"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestCastWritesAsciinemaV3 pins the format a player has to read (#690): a
// header naming the geometry, then one `[interval, "o", text]` line per chunk,
// with each interval measured from the chunk before it and never going
// backwards.
func TestCastWritesAsciinemaV3(t *testing.T) {
	root := t.TempDir()
	w, err := openCast(root, "hello", 94, 26)
	if err != nil {
		t.Fatal(err)
	}
	start := w.start
	w.write([]byte("first "), start)
	w.write([]byte("second\n"), start.Add(1500*time.Millisecond))
	w.close()

	raw, err := os.ReadFile(w.path)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	if len(lines) != 3 {
		t.Fatalf("the cast has %d lines, want a header and two chunks:\n%s", len(lines), raw)
	}
	var header struct {
		Version int `json:"version"`
		Term    struct {
			Cols int `json:"cols"`
			Rows int `json:"rows"`
		} `json:"term"`
	}
	if err := json.Unmarshal([]byte(lines[0]), &header); err != nil {
		t.Fatalf("the header is not JSON: %v (%s)", err, lines[0])
	}
	if header.Version != 3 || header.Term.Cols != 94 || header.Term.Rows != 26 {
		t.Fatalf("the header lost the geometry: %+v", header)
	}
	var at float64
	var text strings.Builder
	for _, line := range lines[1:] {
		var ev []any
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatalf("an event is not JSON: %v (%s)", err, line)
		}
		if len(ev) != 3 || ev[1] != "o" {
			t.Fatalf("an event is not [interval, o, text]: %s", line)
		}
		interval, ok := ev[0].(float64)
		if !ok || interval < 0 {
			t.Fatalf("the event's interval is not a duration: %s", line)
		}
		at += interval
		chunk, _ := ev[2].(string)
		text.WriteString(chunk)
	}
	if got := text.String(); got != "first second\n" {
		t.Fatalf("the cast records %q, want the chunks in order", got)
	}
	if at != 1.5 {
		t.Fatalf("the intervals add up to %v seconds, want 1.5", at)
	}
	if rel := w.rel(root); rel != filepath.Join(castDirName, filepath.Base(w.path)) {
		t.Fatalf("the cast's stored path is %q", rel)
	}
}

// TestACastStopsWhenTheDiskIsNearlyFull pins the only limit a recording has
// (#649): there is no size cap, so a run far past any fixed ceiling is still
// recorded, and writing stops when the filesystem drops below castMinFree and
// no sooner.
func TestACastStopsWhenTheDiskIsNearlyFull(t *testing.T) {
	old := castDisk
	defer func() { castDisk = old }()
	free, total := int64(50<<30), int64(100<<30)
	castDisk = func(string) (int64, int64, error) { return free, total, nil }

	w, err := openCast(t.TempDir(), "long", 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	start := w.start
	chunk := bytes.Repeat([]byte("x"), 1<<20)
	seconds := time.Duration(0)
	for i := 0; i < 34; i++ {
		seconds += time.Second
		w.write(chunk, start.Add(seconds))
	}
	if w.filled() {
		t.Fatal("half a disk free stopped the recording")
	}
	if w.size < 34<<20 {
		t.Fatalf("the recording holds %d bytes after 34 MiB of pane output; there should be no size cap", w.size)
	}

	free = total / 20 // 5% left: the phone is nearly full
	written := w.size
	w.write(chunk, start.Add(seconds+time.Second))
	w.write(chunk, start.Add(seconds+2*time.Second))
	if !w.filled() {
		t.Fatal("the recording went on with 5% of the disk free")
	}
	if w.size != written {
		t.Fatalf("the cast grew from %d to %d bytes below the free-space floor", written, w.size)
	}
	w.close()
}

// TestStoreKeepsTheArchive pins that a row's archive and its recording survive
// the store's own format: a daemon that restarted has them to answer with.
func TestStoreKeepsTheArchive(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions")
	st := &store{path: path, sessions: map[string]*session{"gone": {
		Name: "gone", Dir: "/tmp", Tmux: "fb-gone", Model: "m-1", State: "stopped",
		At: 1, Archived: true, Cast: filepath.Join(castDirName, "gone-1.cast"),
	}}}
	if err := st.save(); err != nil {
		t.Fatal(err)
	}
	back, err := loadStore(path)
	if err != nil {
		t.Fatal(err)
	}
	sess, ok := back.get("gone")
	if !ok {
		t.Fatal("the archived row did not survive the store")
	}
	if !sess.Archived || sess.Cast != filepath.Join(castDirName, "gone-1.cast") {
		t.Fatalf("the archive lost its fields: %+v", sess)
	}
}

// waitFiles waits for the recordings directory to hold one file and returns it.
func waitCast(t *testing.T, root, name string) string {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for {
		entries, err := os.ReadDir(castDir(root))
		if err == nil {
			for _, entry := range entries {
				if strings.HasPrefix(entry.Name(), name+"-") {
					return filepath.Join(castDir(root), entry.Name())
				}
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("no recording appeared for %s", name)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// waitContains waits for a file to carry a string, which is how a test sees the
// recording rather than the pipe that feeds it.
func waitContains(t *testing.T, path, want string) {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for {
		raw, err := os.ReadFile(path)
		if err == nil && strings.Contains(string(raw), want) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s never carried %q: %s", path, want, raw)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// TestASessionIsRecordedAndArchived is the whole path (#647): a session is
// recorded while it runs, stopping it moves it to the archive, the live list
// stops counting it, and the dashboard serves the recording it left.
func TestASessionIsRecordedAndArchived(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "kept")

	castPath := waitCast(t, sb.root, "kept")
	pipe := sb.panePipe("fb-kept")
	if _, err := pipe.Write([]byte("hello from the pane\r\n")); err != nil {
		t.Fatal(err)
	}
	pipe.Close()
	waitContains(t, castPath, "hello from the pane")

	if _, errOut, code := sb.run("stop", "kept"); code != 0 {
		t.Fatalf("stop kept: code=%d stderr=%s", code, errOut)
	}

	// The live list is about the machine, so the session it no longer runs is
	// not in it; the archive is what still answers for the name.
	if out, _, code := sb.run("sessions"); code != 0 || strings.Contains(out, "session=kept") {
		t.Fatalf("the stopped session is still a session:\n%s", out)
	}
	if out, _, code := sb.run("sessions", "--all"); code != 0 || !strings.Contains(out, "session=kept") {
		t.Fatalf("sessions --all does not carry the archive:\n%s", out)
	}
	doc := sb.status()
	if doc.Count != 0 || len(doc.Archived) != 1 {
		t.Fatalf("status reads %+v / %+v", doc.Sessions, doc.Archived)
	}
	row := doc.Archived[0]
	if row.Name != "kept" || row.State != "stopped" || !row.Archived || row.Cast == "" {
		t.Fatalf("the archived row lost something: %+v", row)
	}

	// The page plays what the session drew, from the daemon itself.
	handler := dashboardHandler(options{root: sb.root, socket: sb.sock, auth: "phone:secret"})
	get := func(where string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("GET", "https://127.0.0.1:8766"+where, nil)
		req.SetBasicAuth("phone", "secret")
		out := httptest.NewRecorder()
		handler.ServeHTTP(out, req)
		return out
	}
	rec := get("/cast?session=kept")
	if rec.Code != http.StatusOK {
		t.Fatalf("the recording answered %d: %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "hello from the pane") {
		t.Fatalf("the recording does not carry the pane's text:\n%s", rec.Body.String())
	}
	if !strings.HasPrefix(rec.Body.String(), `{"version":3`) || !strings.Contains(rec.Body.String(), `"term":{"cols":`) {
		t.Fatalf("the recording does not start with the cast header:\n%.200s", rec.Body.String())
	}
	if rec := get("/cast?session=unknown"); rec.Code != http.StatusNotFound {
		t.Fatalf("an unknown session's recording answered %d, want 404", rec.Code)
	}

	// A resume is the way back: the row is a session again, and its new run
	// records into a fresh cast.
	if _, errOut, code := sb.run("resume", "kept"); code != 0 {
		t.Fatalf("resume kept: code=%d stderr=%s", code, errOut)
	}
	doc = sb.status()
	if doc.Count != 1 || len(doc.Archived) != 0 {
		t.Fatalf("the resumed session is still archived: %+v / %+v", doc.Sessions, doc.Archived)
	}
}

// TestARecordingIsJournaledAsATransition pins #750's rule for the cast path:
// pointing a row at its recording moves no state, so it reaches the journal as
// a transition whose from and to are the row's state, with the file in its
// reason — and the row names that same file.
func TestARecordingIsJournaledAsATransition(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "recorded")

	// The recording is opened by a goroutine, and the row is committed after
	// the file exists: poll for the transition rather than guess at a sleep.
	deadline := time.Now().Add(15 * time.Second)
	for {
		row, found := func() (wire.Session, bool) {
			for _, row := range sb.status().Sessions {
				if row.Name == "recorded" {
					return row, true
				}
			}
			return wire.Session{}, false
		}()
		if found && row.Cast != "" {
			events, _ := readJournal(filepath.Join(sb.root, eventsName), 0)
			for _, ev := range events {
				if ev.Session != "recorded" || !strings.Contains(ev.Reason, "cast=") {
					continue
				}
				if ev.From != "started" || ev.To != "started" {
					t.Fatalf("the cast transition moved the row: %+v", ev)
				}
				if !strings.HasSuffix(ev.Reason, row.Cast) {
					t.Fatalf("the cast transition reads %q, want the row's %q", ev.Reason, row.Cast)
				}
				return
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("no cast transition was journaled (row=%+v)", row)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// TestARecordingCarriesAResize pins #699: the header names the pane's content
// size, and a pane resized while the run goes gets a v3 `r` event before the
// next chunk, so a snapshot after it uses the new grid.
func TestARecordingCarriesAResize(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "wide")
	castPath := waitCast(t, sb.root, "wide")
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "windowsize"), []byte("120x40\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	pipe := sb.panePipe("fb-wide")
	if _, err := pipe.Write([]byte("after the resize\r\n")); err != nil {
		t.Fatal(err)
	}
	waitContains(t, castPath, "after the resize")
	waitContains(t, castPath, `"r","120x40"`)

	out, errs, code := sb.run("snapshot", "wide", "--json")
	if code != 0 {
		t.Fatalf("snapshot wide --json: code=%d stderr=%s", code, errs)
	}
	var doc struct {
		Cols   int      `json:"cols"`
		Rows   int      `json:"rows"`
		Screen []string `json:"screen"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("snapshot --json: %v (%s)", err, out)
	}
	if doc.Cols != 120 || doc.Rows != 40 {
		t.Fatalf("the snapshot after the resize is %dx%d, want 120x40", doc.Cols, doc.Rows)
	}
	if !strings.Contains(strings.Join(doc.Screen, "\n"), "after the resize") {
		t.Fatalf("the text after the resize is missing:\n%s", strings.Join(doc.Screen, "\n"))
	}
}

// TestALiveSessionServesItsRecording is the other half of replay (#691): a
// session that has not ended answers `/cast` with the recording as it stands,
// and asking for it reads the file without touching the pane or the row.
func TestALiveSessionServesItsRecording(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "running")
	castPath := waitCast(t, sb.root, "running")
	pipe := sb.panePipe("fb-running")
	if _, err := pipe.Write([]byte("still working\r\n")); err != nil {
		t.Fatal(err)
	}
	waitContains(t, castPath, "still working")

	before := sb.status()
	if before.Count != 1 || len(before.Sessions) != 1 || before.Sessions[0].Cast == "" {
		t.Fatalf("the live row has no recording: %+v", before.Sessions)
	}
	handler := dashboardHandler(options{root: sb.root, socket: sb.sock, auth: "phone:secret"})
	req := httptest.NewRequest("GET", "https://127.0.0.1:8766/cast?session=running", nil)
	req.SetBasicAuth("phone", "secret")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("a live session's recording answered %d: %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "still working") {
		t.Fatalf("the recording does not carry the live pane's text:\n%s", rec.Body.String())
	}
	if !strings.HasPrefix(rec.Body.String(), `{"version":3`) {
		t.Fatalf("the recording does not start with the cast header:\n%.200s", rec.Body.String())
	}

	// Reading a recording is read-only: the session is still live, still a
	// session, and its row still names the same file.
	after := sb.status()
	if after.Count != 1 || len(after.Sessions) != 1 {
		t.Fatalf("serving a recording changed the sessions: %+v", after.Sessions)
	}
	row, was := after.Sessions[0], before.Sessions[0]
	if !row.Live || row.Archived || row.State != was.State || row.Cast != was.Cast {
		t.Fatalf("serving a recording changed the row: before %+v, after %+v", was, row)
	}
}

// TestAPaneThatDiesIsArchived is the automatic case (#647): nothing asks for
// the archive, the session simply ends — tmux loses the pane and the pipe stops
// — and the row moves to the archive with the recording it made.
func TestAPaneThatDiesIsArchived(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "gone")
	castPath := waitCast(t, sb.root, "gone")
	pipe := sb.panePipe("fb-gone")
	if _, err := pipe.Write([]byte("last words\r\n")); err != nil {
		t.Fatal(err)
	}
	waitContains(t, castPath, "last words")

	// The pane goes away: tmux no longer has the session, then the pipe ends
	// as a killed pane's would.
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	pipe.Close()

	deadline := time.Now().Add(15 * time.Second)
	for {
		doc := sb.status()
		if len(doc.Archived) == 1 {
			row := doc.Archived[0]
			if row.Name != "gone" || row.State != "stopped" || row.Cast == "" {
				t.Fatalf("the dead session's archive is incomplete: %+v", row)
			}
			if doc.Count != 0 {
				t.Fatalf("the dead session is still counted: %+v", doc.Sessions)
			}
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("a pane that died was not archived: %+v / %+v", doc.Sessions, doc.Archived)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// TestACastContinuesAfterARestart pins the append path (#647): a daemon that
// restarts while a session is live continues that run's recording instead of
// starting a second one, so the row still points at everything the session drew
// and no file is left unreachable. The continuation is measured from the last
// chunk's own time, so the file holds one v3 event stream and no second header.
func TestACastContinuesAfterARestart(t *testing.T) {
	root := t.TempDir()
	first, err := openCastFor(root, "kept", 94, 26, "")
	if err != nil {
		t.Fatal(err)
	}
	first.write([]byte("before "), first.start)
	first.write([]byte("restart\n"), first.start.Add(2*time.Second))
	rel := first.rel(root)
	first.close()

	second, err := openCastFor(root, "kept", 94, 26, rel)
	if err != nil {
		t.Fatal(err)
	}
	if second.path != first.path {
		t.Fatalf("the restart wrote a second file: %s and %s", first.path, second.path)
	}
	// A chunk read now continues the recording's clock at the last event's
	// time rather than starting the seconds again at zero.
	second.write([]byte("after\n"), time.Now())
	second.close()

	raw, err := os.ReadFile(second.path)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	if len(lines) != 4 {
		t.Fatalf("one header and three chunks read %d lines:\n%s", len(lines), raw)
	}
	var header struct {
		Version int `json:"version"`
	}
	if err := json.Unmarshal([]byte(lines[0]), &header); err != nil || header.Version != 3 {
		t.Fatalf("the append lost the header: %v (%s)", err, lines[0])
	}
	var at float64
	for _, line := range lines[1:] {
		var ev []any
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatal(err)
		}
		if interval, ok := ev[0].(float64); ok {
			at += interval
		}
	}
	if at < 1.9 || at > 3.5 {
		t.Fatalf("the recording's events add up to %v seconds, want about 2", at)
	}
	var last []any
	if err := json.Unmarshal([]byte(lines[3]), &last); err != nil {
		t.Fatal(err)
	}
	// The restart itself is the gap the reader must see: measured from the
	// file's mtime, which the first run just wrote.
	if interval, ok := last[0].(float64); !ok || interval < 0 || interval > 1 {
		t.Fatalf("the chunk after the restart is %v seconds after the one before, want about 0", last[0])
	}
	if got, _ := last[2].(string); got != "after\n" {
		t.Fatalf("the chunk after the restart is %q", got)
	}
}

// TestAnOldCastIsContinuedInItsOwnFormat pins the upgrade boundary: a session
// that was already being recorded when the daemon was replaced has a v2 file,
// and the new daemon must append to it without mixing absolute and interval
// times in one file.
func TestAnOldCastIsContinuedInItsOwnFormat(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.cast")
	old := `{"version":2,"width":80,"height":24,"timestamp":1}` + "\n" +
		`[0.5,"o","old"]` + "\n"
	if err := os.WriteFile(path, []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	w, err := appendCast(path, int64(len(old)))
	if err != nil {
		t.Fatal(err)
	}
	if !w.legacyV2 {
		t.Fatal("a v2 cast was appended to as if it were v3")
	}
	w.write([]byte("new"), time.Now())
	w.close()

	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	if len(lines) != 3 {
		t.Fatalf("the appended cast reads %d lines:\n%s", len(lines), raw)
	}
	var ev []any
	if err := json.Unmarshal([]byte(lines[2]), &ev); err != nil {
		t.Fatal(err)
	}
	if at, ok := ev[0].(float64); !ok || at < 0.4 || at > 1 {
		t.Fatalf("the chunk after the restart landed at %v seconds, want the v2 clock's 0.5", ev[0])
	}
}
