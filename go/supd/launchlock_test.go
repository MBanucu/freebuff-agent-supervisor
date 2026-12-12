package main

// The launch path holds d.mu only long enough to reserve a name and a slot
// (#670). These tests are the acceptance: while a launch waits on the client's
// composer, status and the dashboard still answer, a reservation holds its slot,
// two launches do not race the one global model key (#134), and a read costs one
// `tmux list-sessions`.

import (
	"encoding/json"
	"errors"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type asyncResult struct {
	out    string
	errOut string
	code   int
}

// runAsync runs one CLI request without waiting for it, so a test can read the
// daemon while the request is still in flight.
func (sb *sandbox) runAsync(args ...string) <-chan asyncResult {
	sb.t.Helper()
	argv := append([]string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock}, args...)
	cmd := exec.Command(os.Args[0], argv...)
	cmd.Dir = sb.root
	cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	if err := cmd.Start(); err != nil {
		sb.t.Fatalf("start %v: %v", args, err)
	}
	done := make(chan asyncResult, 1)
	go func() {
		code := 0
		if err := cmd.Wait(); err != nil {
			var exitErr *exec.ExitError
			if errors.As(err, &exitErr) {
				code = exitErr.ExitCode()
			} else {
				code = -1
			}
		}
		done <- asyncResult{out: out.String(), errOut: errOut.String(), code: code}
	}()
	return done
}

// holdComposer makes the fake tmux draw an empty pane, which is a client that
// has not painted yet: a launch gives it the composer wait. Removing the file
// lets the same pane draw the composer.
func (sb *sandbox) holdComposer() (release func()) {
	sb.t.Helper()
	path := filepath.Join(sb.tmuxDir, "blank-pane")
	if err := os.WriteFile(path, nil, 0o600); err != nil {
		sb.t.Fatal(err)
	}
	return func() { os.Remove(path) }
}

// awaitStarting polls status until the launch's reservation is visible. It is
// the read the acceptance is about: it has to answer while `start` waits.
func awaitStarting(t *testing.T, sb *sandbox, name string, within time.Duration) wire.Status {
	t.Helper()
	deadline := time.Now().Add(within)
	for {
		doc := sb.status()
		for _, row := range doc.Sessions {
			if row.Name == name && row.Starting {
				return doc
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("status never showed %s starting: %+v", name, doc.Sessions)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func awaitResult(t *testing.T, done <-chan asyncResult, within time.Duration) asyncResult {
	t.Helper()
	select {
	case res := <-done:
		return res
	case <-time.After(within):
		t.Fatalf("the request did not answer within %s", within)
		return asyncResult{}
	}
}

// TestStatusAnswersWhileStartWaitsForTheComposer is the acceptance's reader
// case: the fake tmux holds the composer for the whole picker wait, and both
// `status` and the dashboard's status read still answer within a second.
func TestStatusAnswersWhileStartWaitsForTheComposer(t *testing.T) {
	sb := newSandbox(t)
	release := sb.holdComposer()
	sb.startDaemon(0)

	started := sb.runAsync("start", "slow-1", "--dir", newPlainDir(t), "--model", "m-1")
	awaitStarting(t, sb, "slow-1", 10*time.Second)

	begin := time.Now()
	doc := sb.status()
	if elapsed := time.Since(begin); elapsed > time.Second {
		t.Fatalf("status took %s while a launch waited on the composer", elapsed)
	}
	if len(doc.Sessions) != 1 || doc.Sessions[0].State != "starting" {
		t.Fatalf("the reservation reads %+v", doc.Sessions)
	}
	if doc.HTTP == "" {
		t.Fatal("status names no http address")
	}

	begin = time.Now()
	resp, err := http.Get("http://" + doc.HTTP + "/status")
	if err != nil {
		t.Fatalf("GET /status while starting: %v", err)
	}
	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil {
		t.Fatalf("read /status: %v", err)
	}
	if elapsed := time.Since(begin); elapsed > time.Second {
		t.Fatalf("the dashboard's status read took %s", elapsed)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /status answered %d: %s", resp.StatusCode, body)
	}

	// Releasing the composer lets the same launch commit.
	release()
	res := awaitResult(t, started, 30*time.Second)
	if res.code != 0 {
		t.Fatalf("start: code=%d stderr=%s", res.code, res.errOut)
	}
	if !sb.haveSession("fb-slow-1") {
		t.Fatal("the launch left no tmux session")
	}
	doc = sb.status()
	if len(doc.Sessions) != 1 || doc.Sessions[0].Starting || !doc.Sessions[0].Live {
		t.Fatalf("the committed row reads %+v", doc.Sessions)
	}
}

// blockTmux makes the fake tmux hold one subcommand until the returned
// release runs. The handshake file appears once the verb is inside tmux, which
// is when a test can read status and know the verb is waiting there.
func (sb *sandbox) blockTmux(op string) (handshake string, release func()) {
	sb.t.Helper()
	handshake = filepath.Join(sb.tmuxDir, "block-"+op)
	sb.t.Setenv("FAKE_TMUX_BLOCK_ON", op)
	sb.t.Setenv("FAKE_TMUX_BLOCK_FILE", handshake)
	release = func() { os.WriteFile(handshake+".release", nil, 0o600) }
	sb.t.Cleanup(release)
	return handshake, release
}

func awaitBlocked(t *testing.T, handshake string) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		if _, err := os.Stat(handshake); err == nil {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("the fake tmux never reached %s", filepath.Base(handshake))
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// statusAnswersWithin is the read every launch-lock test is about: a status
// request has to answer while a verb is still inside tmux.
func statusAnswersWithin(t *testing.T, sb *sandbox) wire.Status {
	t.Helper()
	begin := time.Now()
	doc := sb.status()
	if elapsed := time.Since(begin); elapsed > time.Second {
		t.Fatalf("status took %s while a verb waited on tmux", elapsed)
	}
	return doc
}

// TestStatusAnswersWhileResumeWaitsOnTmux is #747's resume case: the fake tmux
// holds the pane creation, and status still answers from the daemon's store.
func TestStatusAnswersWhileResumeWaitsOnTmux(t *testing.T) {
	sb := newSandbox(t)
	first := sb.startDaemon(0)
	dir := newPlainDir(t)
	if _, errOut, code := sb.run("start", "slow-1", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start slow-1: code=%d stderr=%s", code, errOut)
	}
	if _, errOut, code := sb.run("stop", "slow-1"); code != 0 {
		t.Fatalf("stop slow-1: code=%d stderr=%s", code, errOut)
	}
	sb.stopDaemon(first)

	handshake, release := sb.blockTmux("new-session")
	sb.startDaemon(0)

	resumed := sb.runAsync("resume", "slow-1")
	awaitBlocked(t, handshake)

	doc := statusAnswersWithin(t, sb)
	if doc.Slots.Used != 1 {
		t.Fatalf("the resume reservation is not counted: slots=%+v", doc.Slots)
	}

	release()
	res := awaitResult(t, resumed, 30*time.Second)
	if res.code != 0 {
		t.Fatalf("resume: code=%d stderr=%s", res.code, res.errOut)
	}
	if !sb.haveSession("fb-slow-1") {
		t.Fatal("the resume left no tmux session")
	}
	doc = sb.status()
	if doc.Count != 1 || doc.Sessions[0].Starting || !doc.Sessions[0].Live {
		t.Fatalf("the committed resume reads %+v", doc.Sessions)
	}
}

// TestStatusAnswersWhileStopWaitsOnTmux is #747's stop case: the fake tmux
// holds the kill, and status answers while the pane is still there.
func TestStatusAnswersWhileStopWaitsOnTmux(t *testing.T) {
	sb := newSandbox(t)
	first := sb.startDaemon(0)
	if _, errOut, code := sb.run("start", "slow-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start slow-1: code=%d stderr=%s", code, errOut)
	}
	sb.stopDaemon(first)

	handshake, release := sb.blockTmux("kill-session")
	sb.startDaemon(0)

	stopped := sb.runAsync("stop", "slow-1")
	awaitBlocked(t, handshake)

	doc := statusAnswersWithin(t, sb)
	if len(doc.Sessions) != 1 || doc.Sessions[0].Name != "slow-1" || !doc.Sessions[0].Live {
		t.Fatalf("the live row before the kill reads %+v", doc.Sessions)
	}

	release()
	res := awaitResult(t, stopped, 30*time.Second)
	if res.code != 0 {
		t.Fatalf("stop: code=%d stderr=%s", res.code, res.errOut)
	}
	if sb.haveSession("fb-slow-1") {
		t.Fatal("the stop left its pane live")
	}
	doc = sb.status()
	if doc.Count != 0 || len(doc.Archived) != 1 || doc.Archived[0].Name != "slow-1" {
		t.Fatalf("the archived stop reads %+v / %+v", doc.Sessions, doc.Archived)
	}
}

// TestStatusAnswersWhileAdoptWaitsOnTmux is #747's adopt case: the fake tmux
// holds the rename, and status answers before the adopted row exists.
func TestStatusAnswersWhileAdoptWaitsOnTmux(t *testing.T) {
	sb := newSandbox(t)
	if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), []byte("phone\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	handshake, release := sb.blockTmux("rename-session")
	sb.startDaemon(0)

	adopted := sb.runAsync("adopt", "phone")
	awaitBlocked(t, handshake)

	if doc := statusAnswersWithin(t, sb); doc.Count != 0 {
		t.Fatalf("status shows a row before the adopt committed: %+v", doc.Sessions)
	}

	release()
	res := awaitResult(t, adopted, 30*time.Second)
	if res.code != 0 {
		t.Fatalf("adopt: code=%d stderr=%s", res.code, res.errOut)
	}
	if !sb.haveSession("fb-phone") {
		t.Fatal("the adopted session was not renamed to fb-phone")
	}
	doc := sb.status()
	if doc.Count != 1 || doc.Sessions[0].Name != "phone" || !doc.Sessions[0].Live {
		t.Fatalf("the committed adopt reads %+v", doc.Sessions)
	}
}

// TestStartingReservationHoldsItsSlot is the acceptance's one-winner case: two
// simultaneous starts at one slot produce one launch, and the loser is refused
// before it spends a pane, because the reservation already counts.
func TestStartingReservationHoldsItsSlot(t *testing.T) {
	sb := newSandbox(t)
	release := sb.holdComposer()
	sb.startDaemon(1)

	first := sb.runAsync("start", "slow-1", "--dir", newPlainDir(t), "--model", "m-1")
	doc := awaitStarting(t, sb, "slow-1", 10*time.Second)
	if doc.Slots.Used != 1 {
		t.Fatalf("the reservation is not counted: slots=%+v", doc.Slots)
	}

	_, errOut, code := sb.run("start", "fast-2", "--dir", newPlainDir(t), "--model", "m-1")
	if code != 1 {
		t.Fatalf("the second start: code=%d, want 1 (stderr=%s)", code, errOut)
	}
	if !strings.Contains(errOut, "concurrent-session limit") {
		t.Fatalf("the second start's refusal reads %s", errOut)
	}
	if sb.haveSession("fb-fast-2") {
		t.Fatal("a refused start spent a pane")
	}

	release()
	res := awaitResult(t, first, 30*time.Second)
	if res.code != 0 {
		t.Fatalf("the winner: code=%d stderr=%s", res.code, res.errOut)
	}
	if doc := sb.status(); doc.Count != 1 || len(doc.Sessions) != 1 || doc.Sessions[0].Name != "slow-1" {
		t.Fatalf("after the launch status reads %+v", doc.Sessions)
	}
}

// TestTwoLaunchesKeepTheModelKey is #134 under #670: two starts run at once, both
// drive the picker, and the one global settings.json key is still the value the
// launches found.
func TestTwoLaunchesKeepTheModelKey(t *testing.T) {
	sb := newSandbox(t)
	cfg := filepath.Join(sb.root, "client-config")
	if err := os.Mkdir(cfg, 0o700); err != nil {
		t.Fatal(err)
	}
	settings := `{"mode":"DEFAULT","freebuffModelKey":"m-old"}`
	if err := os.WriteFile(filepath.Join(cfg, "settings.json"), []byte(settings), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)

	// Each launch gets its own pane, so both of them have to drive a picker to
	// reach the model they want.
	panes := filepath.Join(sb.tmuxDir, "panes")
	if err := os.Mkdir(panes, 0o700); err != nil {
		t.Fatal(err)
	}
	fakeModelPane(filepath.Join(panes, "fb-race-1"), "DeepSeek V4.1 Flash Fast")
	fakeModelPane(filepath.Join(panes, "fb-race-2"), "DeepSeek V4.1 Flash Fast")
	t.Setenv("FAKE_TMUX_PANE_DIR", panes)
	t.Setenv("FAKE_TMUX_PICKER_MODELS",
		"DeepSeek V4.1 Flash Fast\nDeepSeek V4.1 Flash Efficient")
	t.Setenv("FAKE_TMUX_PICKER_KEY", "m-picked")

	sb.startDaemon(0)
	one := sb.runAsync("start", "race-1", "--dir", newPlainDir(t),
		"--model", "DeepSeek V4.1 Flash Efficient")
	two := sb.runAsync("start", "race-2", "--dir", newPlainDir(t),
		"--model", "DeepSeek V4.1 Flash Efficient")

	for _, done := range []<-chan asyncResult{one, two} {
		if res := awaitResult(t, done, 60*time.Second); res.code != 0 {
			t.Fatalf("a racing start failed: code=%d stderr=%s", res.code, res.errOut)
		}
	}

	raw, err := os.ReadFile(filepath.Join(cfg, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), `"freebuffModelKey": "m-old"`) {
		t.Fatalf("the client's key was not put back: %s", raw)
	}
	// Both launches drove their own `/model`: the picker was serialised, not
	// shared, so neither launch saw the other's half-finished switch.
	keys, err := os.ReadFile(filepath.Join(sb.tmuxDir, "keys"))
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Count(string(keys), "\t/model\n"); got != 2 {
		t.Fatalf("the picker was driven %d time(s), want 2:\n%s", got, keys)
	}
	var doc wire.Status
	out, errOut, code := sb.run("status", "--json")
	if code != 0 {
		t.Fatalf("status --json: code=%d stderr=%s", code, errOut)
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("status --json: %v", err)
	}
	if doc.Count != 2 {
		t.Fatalf("two launches left %d row(s): %+v", doc.Count, doc.Sessions)
	}
}

// TestStopDuringStartingLaunchLeavesNoRow covers the reservation a stop reached:
// the launch kills the pane it spent and drops the row the stop archived, so a
// session that never existed keeps no name and cannot be resumed.
func TestStopDuringStartingLaunchLeavesNoRow(t *testing.T) {
	sb := newSandbox(t)
	release := sb.holdComposer()
	sb.startDaemon(0)
	dir := newPlainDir(t)

	started := sb.runAsync("start", "slow-1", "--dir", dir, "--model", "m-1")
	awaitStarting(t, sb, "slow-1", 10*time.Second)
	if _, errOut, code := sb.run("stop", "slow-1"); code != 0 {
		t.Fatalf("stop slow-1 while starting: code=%d stderr=%s", code, errOut)
	}
	release()

	res := awaitResult(t, started, 30*time.Second)
	if res.code != 1 {
		t.Fatalf("the stopped launch: code=%d stdout=%q stderr=%s", res.code, res.out, res.errOut)
	}
	if sb.haveSession("fb-slow-1") {
		t.Fatal("the stopped launch left its pane live")
	}

	// The row must not survive: not in the store, the live list or the archive.
	if raw, err := os.ReadFile(filepath.Join(sb.root, storeName)); err == nil {
		if strings.Contains(string(raw), "session=slow-1") {
			t.Fatalf("the store kept a row for a stopped launch:\n%s", raw)
		}
	}
	doc := sb.status()
	for _, rows := range [][]wire.Session{doc.Sessions, doc.Archived} {
		for _, row := range rows {
			if row.Name == "slow-1" {
				t.Fatalf("a stopped launch still reads %+v", row)
			}
		}
	}

	// The name is free again, and a real launch takes it.
	out, errOut, code := sb.run("start", "slow-1", "--dir", dir, "--model", "m-1")
	if code != 0 {
		t.Fatalf("start slow-1 after the stop: code=%d stderr=%s", code, errOut)
	}
	if !strings.Contains(out, "session=slow-1") {
		t.Fatalf("the re-start answered %q", out)
	}
	if !sb.haveSession("fb-slow-1") {
		t.Fatal("the re-start left no tmux session")
	}
}

// TestStatusReadsThePaneListOnce pins the second half of #670: one status read
// costs one `tmux list-sessions`, not one per read path.
func TestStatusReadsThePaneListOnce(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	os.Remove(filepath.Join(sb.tmuxDir, "listsessions"))

	sb.status()

	raw, err := os.ReadFile(filepath.Join(sb.tmuxDir, "listsessions"))
	if err != nil {
		t.Fatalf("status ran no list-sessions: %v", err)
	}
	if got := strings.Count(string(raw), "\n"); got != 1 {
		t.Fatalf("status ran %d list-sessions call(s), want 1", got)
	}
}
