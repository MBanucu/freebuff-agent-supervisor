package main

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// dashboardRun is a dashboard a test started: the base URL the page answers
// on, and the process behind it, for a test that reads its argv.
type dashboardRun struct {
	base string
	pid  int
}

// freshCatalog gives a test its own catalog cache, so an account read one test
// cached cannot answer another test's form (#671). The dashboard process has
// one cache; a test that serves the page or the stream in process needs the
// same isolation.
func freshCatalog(t *testing.T) {
	t.Helper()
	previous := dashboardCatalog
	dashboardCatalog = &catalogCache{}
	t.Cleanup(func() { dashboardCatalog = previous })
}

// startDashboard runs the dashboard verb in its own process, on a port the
// test picked, with any extra options the caller passes, and waits until the
// page answers. It is the client the issue describes: no daemon route is added
// for it, so the test starts it the way a person does.
func startDashboard(t *testing.T, sb *sandbox, extra ...string) string {
	t.Helper()
	return launchDashboard(t, sb, extra...).base
}

func launchDashboard(t *testing.T, sb *sandbox, extra ...string) dashboardRun {
	t.Helper()
	// The page offers the account catalog. A test that does not give the
	// dashboard a config gets an empty one, so a page load never reaches the
	// real account from the suite.
	if os.Getenv("FREEBUFF_CONFIG_DIR") == "" {
		t.Setenv("FREEBUFF_CONFIG_DIR", t.TempDir())
	}
	addr := freeLocalAddr(t)
	log, err := os.CreateTemp("", "supd-dashboard-*.log")
	if err != nil {
		t.Fatal(err)
	}
	argv := append([]string{"-test.run=TestNoTestRuns", "--",
		"--root", sb.root, "--socket", sb.sock, "dashboard", "--addr", addr}, extra...)
	cmd := exec.Command(os.Args[0], argv...)
	cmd.Dir = sb.root
	cmd.Env = append(os.Environ(), "SUPD_EXEC=1")
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Start(); err != nil {
		log.Close()
		os.Remove(log.Name())
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	t.Cleanup(func() {
		cmd.Process.Signal(syscall.SIGTERM)
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			cmd.Process.Kill()
			<-done
		}
		log.Close()
		os.Remove(log.Name())
	})

	client := dashboardClient()
	base := "https://" + addr
	deadline := time.Now().Add(15 * time.Second)
	for {
		resp, err := client.Get(base + "/")
		if err == nil {
			resp.Body.Close()
			// A dashboard started with credentials answers 401 here, which is
			// still the page answering.
			if resp.StatusCode == http.StatusOK || resp.StatusCode == http.StatusUnauthorized {
				return dashboardRun{base: base, pid: cmd.Process.Pid}
			}
		}
		if time.Now().After(deadline) {
			raw, _ := os.ReadFile(log.Name())
			t.Fatalf("the dashboard did not answer at %s:\n%s", base, raw)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// dashboardClient is how these tests read the page: the dashboard serves HTTPS
// only, and its certificate is self-signed, so the chain is not what a test is
// checking.
func dashboardClient() *http.Client {
	return &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
}

// freeLocalAddr asks the kernel for a loopback port and gives it straight
// back, so two dashboards in one test run do not fight over 8766.
func freeLocalAddr(t *testing.T) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	listener.Close()
	return addr
}

func dashboardBody(t *testing.T, url string) string {
	t.Helper()
	resp, err := dashboardClient().Get(url)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read %s: %v", url, err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET %s answered %d: %s", url, resp.StatusCode, body)
	}
	return string(body)
}

// TestDashboardListsEverySession is the page's own read: every row with its
// dir, model, liveness, state, age and badge, and a stopped session shown
// not-live instead of vanishing.
func TestDashboardListsEverySession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "alpha")
	openSession(t, sb, "beta")
	base := startDashboard(t, sb)

	body := dashboardBody(t, base+"/")
	for _, want := range []string{
		"alpha", "beta", "m-1",
		filepath.Join(sb.root, "work-alpha"),
		filepath.Join(sb.root, "work-beta"),
		"data-label=\"age\"", // the card layout labels the age
		"data-label=\"badge\"",
	} {
		if !strings.Contains(body, want) {
			t.Fatalf("the page does not carry %q:\n%s", want, body)
		}
	}
	// The first paint reads the status and nothing else (#671): a live row
	// is unknown until its pane is read over the page's event stream.
	if got := strings.Count(body, `<td data-label="badge"><span class="badge unknown">unknown</span></td>`); got != 2 {
		t.Fatalf("two live rows read %d unknown row badge(s), want 2:\n%s", got, body)
	}
	if strings.Contains(body, "Enter a coding task") {
		t.Fatalf("the first paint captured a pane:\n%s", body)
	}

	frames, stop := openSSE(t, base)
	defer stop()
	filled := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Count(upd.Rows, `<span class="badge idle">idle</span>`) == 2
	})
	if !strings.Contains(filled.Panes, "Enter a coding task") {
		t.Fatalf("the filled panes do not carry the pane's text: %+v", filled.Panes)
	}

	if _, errOut, code := sb.run("stop", "beta"); code != 0 {
		t.Fatalf("stop beta: code=%d stderr=%s", code, errOut)
	}
	body = dashboardBody(t, base+"/")
	if !strings.Contains(body, "beta") {
		t.Fatalf("the stopped session left the page:\n%s", body)
	}
	// A stopped session is archived (#647): the live table keeps only the
	// sessions that exist, and the archive row says when it stopped and
	// offers its recording instead of a terminal.
	if got := strings.Count(body, `<td data-label="badge"><span class="badge not-live">not-live</span></td>`); got != 0 {
		t.Fatalf("an archived session is still a live-table row (%d not-live badges):\n%s", got, body)
	}
	if !strings.Contains(body, `<td data-label="stopped">`) {
		t.Fatalf("the stopped session is not in the archive:\n%s", body)
	}
	if strings.Contains(body, "no pane: the session is not live") {
		t.Fatalf("an archived session still has a pane section:\n%s", body)
	}
}

// TestDashboardPrefillsACodename pins the new-session form's open state (#653):
// the name box arrives holding the codename the daemon is offering, so starting
// a session is one tap, and it is not required, so a reader may clear it and let
// the daemon name the session anyway.
func TestDashboardPrefillsACodename(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	base := startDashboard(t, sb)

	body := dashboardBody(t, base+"/")
	suggested := sb.status().Suggested
	if suggested == "" {
		t.Fatal("status offers no codename for the form to prefill")
	}
	if !strings.Contains(body, `name="name"`) || !strings.Contains(body, `value="`+suggested+`"`) {
		t.Fatalf("the form does not open with the codename %q:\n%s", suggested, body)
	}
	if strings.Contains(body, `<input name="name" required`) {
		t.Fatalf("the name box is still required, so an empty one is refused before the daemon can name it:\n%s", body)
	}
}

// TestDefaultSessionDir is #592's choice over fixture rows: the newest start
// wins, a row with no age is skipped, and a store with no rows answers the
// root.
func TestDefaultSessionDir(t *testing.T) {
	old, recent := int64(600), int64(3)
	rows := []wire.Session{
		{Name: "alpha", Dir: "/work/old", Age: &old},
		{Name: "beta", Dir: "/work/recent", Age: &recent},
		{Name: "unknown", Dir: "/work/unknown"},
	}
	if got := defaultSessionDir(rows, "/root"); got != "/work/recent" {
		t.Fatalf("defaultSessionDir = %q, want /work/recent", got)
	}
	if got := defaultSessionDir(nil, "/root"); got != "/root" {
		t.Fatalf("defaultSessionDir with no rows = %q, want the root", got)
	}
}

// TestDashboardDirDefaultsToTheNewestStart is #592 end to end: a fresh root
// offers the daemon's root, and after a start elsewhere a fresh page offers
// that directory instead. The value comes from the store, so it is the same
// for every browser and survives a restart.
func TestDashboardDirDefaultsToTheNewestStart(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	base := startDashboard(t, sb)

	body := dashboardBody(t, base+"/")
	if want := `name="dir" required size="30" value="` + sb.root + `"`; !strings.Contains(body, want) {
		t.Fatalf("a root with no sessions does not offer itself in the dir box (%q):\n%s", want, body)
	}

	dir := newPlainDir(t)
	if _, errOut, code := sb.run("start", "alpha", "--dir", dir, "--model", "m-1"); code != 0 {
		t.Fatalf("start alpha: code=%d stderr=%s", code, errOut)
	}
	body = dashboardBody(t, base+"/")
	if want := `name="dir" required size="30" value="` + dir + `"`; !strings.Contains(body, want) {
		t.Fatalf("the dir box does not offer %q after a start there (%q):\n%s", dir, want, body)
	}
}

// TestDashboardBadgeTracksThePane uses the fake tmux's busy file: the same
// session reads working while the pane is working and idle once it rests. The
// badge follows the pane events the stream already carries (#671), not a
// capture on the page's own read.
func TestDashboardBadgeTracksThePane(t *testing.T) {
	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	if err := os.WriteFile(paneFile, []byte("Enter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	base := startDashboard(t, sb)

	frames, stop := openSSE(t, base)
	defer stop()
	filler := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge idle">idle</span>`)
	})
	if !strings.Contains(filler.Panes, "Enter a coding task") {
		t.Fatalf("a resting pane's text is missing: %+v", filler.Panes)
	}

	pipe := sb.panePipe("fb-hello")
	// The first capture is the baseline; the busy screen after it is the
	// change the badge is owed (#633).
	before := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	busy := busyPane(t, sb)
	before = captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	working := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge working">working</span>`)
	})
	if strings.Contains(working.Rows, `<span class="badge idle">idle</span>`) {
		t.Fatalf("a busy pane also read idle: %+v", working.Rows)
	}
	if !strings.Contains(working.Panes, "Add to the current task") {
		t.Fatalf("the stream does not show the busy pane's text: %+v", working.Panes)
	}

	if err := os.Remove(busy); err != nil {
		t.Fatal(err)
	}
	before = captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge idle">idle</span>`)
	})
}

// TestDashboardEscapesThePane is the escaping the issue asks for: the pane is
// the client's text, so markup in it is shown, never interpreted.
func TestDashboardEscapesThePane(t *testing.T) {
	sb := newSandbox(t)
	t.Setenv("FAKE_TMUX_PANE", "<script>alert('pane')</script> & more")
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	base := startDashboard(t, sb)

	frames, stop := openSSE(t, base)
	defer stop()
	upd := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Panes, "&lt;script&gt;alert")
	})
	if strings.Contains(upd.Panes, "<script>alert") {
		t.Fatalf("the pane's script tag reached the page unescaped: %+v", upd.Panes)
	}
	for _, want := range []string{"&lt;script&gt;alert", "&amp; more"} {
		if !strings.Contains(upd.Panes, want) {
			t.Fatalf("the page does not carry the escaped pane text %q: %+v", want, upd.Panes)
		}
	}
}

// TestDashboardIsReadOnlyAndNeedsADaemon pins the two refusals: the page is a
// GET only, and a dashboard started without a daemon names that instead of
// binding a page that could never answer.
// openSSE connects to the page's event stream and hands back the update
// frames as they are written, in order.
func openSSE(t *testing.T, base string) (<-chan dashboardUpdate, func()) {
	t.Helper()
	resp, err := dashboardClient().Get(base + "/events")
	if err != nil {
		t.Fatalf("GET /events: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		t.Fatalf("GET /events answered %d: %s", resp.StatusCode, body)
	}
	if ct := resp.Header.Get("Content-Type"); !strings.HasPrefix(ct, "text/event-stream") {
		resp.Body.Close()
		t.Fatalf("GET /events is %q, want text/event-stream", ct)
	}
	frames := make(chan dashboardUpdate, 8)
	go func() {
		defer resp.Body.Close()
		scanner := bufio.NewScanner(resp.Body)
		scanner.Buffer(make([]byte, 0, 64*1024), 1<<20)
		for scanner.Scan() {
			line := scanner.Text()
			if !strings.HasPrefix(line, "data: ") {
				continue
			}
			var upd dashboardUpdate
			if err := json.Unmarshal([]byte(line[len("data: "):]), &upd); err != nil {
				close(frames)
				return
			}
			frames <- upd
		}
		close(frames)
	}()
	return frames, func() { resp.Body.Close() }
}

func nextUpdate(t *testing.T, frames <-chan dashboardUpdate) dashboardUpdate {
	t.Helper()
	select {
	case upd, ok := <-frames:
		if !ok {
			t.Fatal("the event stream ended")
		}
		return upd
	case <-time.After(20 * time.Second):
		t.Fatal("no update frame within 20s")
	}
	return dashboardUpdate{}
}

// awaitUpdate reads frames until one carries the state a test is waiting for.
// Badges and the catalog arrive over the stream after the first paint (#671),
// so a test that wants them reads frames rather than the served page.
func awaitUpdate(t *testing.T, frames <-chan dashboardUpdate, carries func(dashboardUpdate) bool) dashboardUpdate {
	t.Helper()
	deadline := time.After(20 * time.Second)
	for {
		select {
		case upd, ok := <-frames:
			if !ok {
				t.Fatal("the event stream ended")
			}
			if carries(upd) {
				return upd
			}
		case <-deadline:
			t.Fatal("no update frame carried the expected state within 20s")
		}
	}
}

// TestDashboardPageStreamsInsteadOfRefreshing is the page's half of #622: no
// meta refresh, one EventSource, and a stream whose first frame is the table
// as the page was served.
func TestDashboardPageStreamsInsteadOfRefreshing(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	base := startDashboard(t, sb)

	body := dashboardBody(t, base+"/")
	if strings.Contains(body, "http-equiv") {
		t.Fatalf("the page still carries a meta refresh:\n%s", body)
	}
	if !strings.Contains(body, `new EventSource("/events")`) {
		t.Fatalf("the page does not subscribe to /events:\n%s", body)
	}

	frames, stop := openSSE(t, base)
	defer stop()
	first := nextUpdate(t, frames)
	if !strings.Contains(first.Rows, "hello") {
		t.Fatalf("the first frame reads %+v, want the served table", first)
	}
	// The badge follows in a frame of its own, from the pane read the first
	// paint left out (#671).
	filled := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge idle">idle</span>`)
	})
	if !strings.Contains(filled.Panes, "Enter a coding task") {
		t.Fatalf("the filled frame does not carry the pane's text: %+v", filled.Panes)
	}
}

// TestDashboardStreamsALifecycleThenAPaneEvent is the order test: a lifecycle
// event updates the rows without capturing a pane, then a pane event captures
// that one pane and updates its badge. The stream is one subscription, and the
// two frames arrive in the order the daemon had the events.
func TestDashboardStreamsALifecycleThenAPaneEvent(t *testing.T) {
	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	if err := os.WriteFile(paneFile, []byte("Enter a coding task or / for commands\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "alpha")
	base := startDashboard(t, sb)

	frames, stop := openSSE(t, base)
	defer stop()
	// The first frame is the one status read the page was served from: the
	// pane is unknown until the stream reads it (#671).
	if first := nextUpdate(t, frames); !strings.Contains(first.Rows, "alpha") ||
		!strings.Contains(first.Rows, `<span class="badge unknown">unknown</span>`) {
		t.Fatalf("the first frame does not carry alpha unknown: %+v", first)
	}
	// The badge must change on the pane event, not just on a lifecycle event
	// (#626): the frame after connect reads alpha idle, and the frame a pane
	// alert buys reads it working.
	if filled := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge idle">idle</span>`)
	}); !strings.Contains(filled.Panes, "Enter a coding task") {
		t.Fatalf("the filled frame does not carry alpha's pane: %+v", filled)
	}

	if _, errOut, code := sb.run("start", "beta", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start beta: code=%d stderr=%s", code, errOut)
	}
	life := nextUpdate(t, frames)
	if !strings.Contains(life.Rows, "beta") {
		t.Fatalf("the lifecycle frame does not carry beta: %+v", life)
	}
	if strings.Contains(life.Rows, `<span class="badge working">working</span>`) {
		t.Fatalf("the lifecycle frame captured a pane: %+v", life)
	}

	pipe := sb.panePipe("fb-alpha")
	// The first capture is the baseline; the busy screen after it is the
	// change the badge is owed (#633).
	before := captureCount(sb.tmuxDir)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	awaitCaptures(t, sb.tmuxDir, before+1)
	busyPane(t, sb)
	if _, err := pipe.Write([]byte("chunk")); err != nil {
		t.Fatal(err)
	}
	// A start journals its recording's metadata transition after its lifecycle
	// one, and that event buys a frame of its own, so the frame the pane alert
	// buys is the one that reads alpha working (#626, #750).
	pane := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Rows, `<span class="badge working">working</span>`)
	})
	if !strings.Contains(pane.Panes, "Add to the current task") {
		t.Fatalf("the pane frame does not carry the captured pane: %+v", pane)
	}
	if !strings.Contains(pane.Panes, `<span class="badge working">working</span>`) {
		t.Fatalf("the pane frame does not carry the changed badge: %+v", pane)
	}
}

func TestDashboardIsReadOnlyAndNeedsADaemon(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	base := startDashboard(t, sb)

	post, err := dashboardClient().Post(base+"/", "text/html", strings.NewReader(""))
	if err != nil {
		t.Fatalf("POST /: %v", err)
	}
	post.Body.Close()
	if post.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST / answered %d, want 405", post.StatusCode)
	}
	missing, err := dashboardClient().Get(base + "/nope")
	if err != nil {
		t.Fatalf("GET /nope: %v", err)
	}
	missing.Body.Close()
	if missing.StatusCode != http.StatusNotFound {
		t.Fatalf("GET /nope answered %d, want 404", missing.StatusCode)
	}
	streamPost, err := dashboardClient().Post(base+"/events", "text/plain", strings.NewReader(""))
	if err != nil {
		t.Fatalf("POST /events: %v", err)
	}
	streamPost.Body.Close()
	if streamPost.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /events answered %d, want 405", streamPost.StatusCode)
	}

	if _, _, code := sb.run("dashboard", "--nope"); code != 2 {
		t.Fatalf("dashboard --nope: code=%d, want 2", code)
	}

	bare := newSandbox(t)
	_, errOut, code := bare.run("dashboard", "--addr", "127.0.0.1:0")
	if code != 1 || !strings.Contains(errOut, "not running") {
		t.Fatalf("dashboard without a daemon: code=%d stderr=%s, want 1 and not running", code, errOut)
	}
}

// TestDashboardRedirectsPlainHTTP: the port tells a handshake from a plaintext
// request by its first byte, and the plaintext one is only a redirect to the
// same URL over https (#717).
func TestDashboardRedirectsPlainHTTP(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	base := startDashboard(t, sb)
	addr := strings.TrimPrefix(base, "https://")
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}

	resp, err := client.Get("http://" + addr + "/events?since=7")
	if err != nil {
		t.Fatalf("GET http://%s/events: %v", addr, err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusPermanentRedirect {
		t.Fatalf("plain GET answered %d, want 308", resp.StatusCode)
	}
	if got, want := resp.Header.Get("Location"), base+"/events?since=7"; got != want {
		t.Fatalf("Location = %q, want %q", got, want)
	}

	post, err := client.Post("http://"+addr+"/session", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatalf("POST http://%s/session: %v", addr, err)
	}
	post.Body.Close()
	if post.StatusCode != http.StatusPermanentRedirect {
		t.Fatalf("plain POST answered %d, want 308", post.StatusCode)
	}
}

// dashboardDOMShim models the two browser behaviours #627 is about: replacing
// a region's innerHTML creates new <details> elements, so every one of them is
// closed afterwards, and querySelectorAll("details[open]") is how the page
// learns which ones a reader had opened. Everything else the page script
// touches is a stub, so the script itself runs unchanged.
const dashboardDOMShim = `var listeners = {};
var current = "";
var open = { "pane-hello": true };
var summaryNode = { set innerHTML(value) {} };
var rowsNode = { set innerHTML(value) {} };
var panesNode = {
  addEventListener: function () {},
  set innerHTML(html) {
    current = html;
    open = {};
  },
  querySelectorAll: function (selector) {
    if (selector !== "details[open]") return [];
    return Object.keys(open)
      .filter(function (id) { return open[id]; })
      .map(function (id) { return { id: id }; });
  }
};
var document = {
  getElementById: function (id) {
    if (id === "summary") return summaryNode;
    if (id === "rows") return rowsNode;
    if (id === "panes") return panesNode;
    if (current.indexOf('<details id="' + id + '"') < 0) return null;
    var node = { id: id };
    Object.defineProperty(node, "open", {
      get: function () { return !!open[id]; },
      set: function (value) { open[id] = !!value; }
    });
    return node;
  }
};
function EventSource() {
  return { addEventListener: function (name, handler) { listeners[name] = handler; } };
}
`

// TestDashboardKeepsAnOpenPaneAcrossAnUpdate is #627 with the shipped script:
// the page is rendered, an SSE frame for the same sessions is handed to the
// update listener under node, and the shim's wholesale replace is what would
// close every pane if the script did not reopen them. Node is the only way to
// run the page's own JavaScript without a browser; a machine without it skips
// this one test rather than pretending the script was read.
func TestDashboardKeepsAnOpenPaneAcrossAnUpdate(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed, so the page script is not exercised")
	}
	view := dashboardView{
		Count: 2, SlotsLine: "2 used", Now: "12:00:00 UTC",
		Rows: []dashboardRow{
			{Session: wire.Session{Name: "hello", Live: true, State: "started"},
				Badge: "working", AgeText: "3s", Pane: "working...", Anchor: "pane-hello"},
			{Session: wire.Session{Name: "beta", Live: true, State: "started"},
				Badge: "idle", AgeText: "5s", Pane: "idle", Anchor: "pane-beta"},
		},
	}
	var page, panes bytes.Buffer
	if err := dashboardTemplates.ExecuteTemplate(&page, "dashboard", view); err != nil {
		t.Fatal(err)
	}
	if err := dashboardTemplates.ExecuteTemplate(&panes, "panes", view); err != nil {
		t.Fatal(err)
	}
	_, rest, ok := strings.Cut(page.String(), "<script>")
	if !ok {
		t.Fatalf("the page carries no script:\n%s", page.String())
	}
	for _, want := range []string{"pointerdown", "400"} {
		if !strings.Contains(page.String(), want) {
			t.Fatalf("the page script does not coalesce or pause updates (%q missing)", want)
		}
	}
	script, _, ok := strings.Cut(rest, "</script>")
	if !ok {
		t.Fatalf("the page's script is not closed:\n%s", page.String())
	}
	paneJSON, err := json.Marshal(panes.String())
	if err != nil {
		t.Fatal(err)
	}

	body := dashboardDOMShim + script + "\n" +
		`listeners["update"]({ data: JSON.stringify({ summary: "", rows: "", panes: ` + string(paneJSON) + ` }) });` + "\n" +
		`var stillOpen = Object.keys(open).filter(function (id) { return open[id]; });` + "\n" +
		`console.log(JSON.stringify(stillOpen));` + "\n"
	path := filepath.Join(t.TempDir(), "page.js")
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}

	out, err := exec.Command(node, path).CombinedOutput()
	if err != nil {
		t.Fatalf("the page script failed under node: %v\n%s", err, out)
	}
	if got := strings.TrimSpace(string(out)); got != `["pane-hello"]` {
		t.Fatalf("open panes after the update = %s, want pane-hello open and pane-beta closed", got)
	}
}

// TestDashboardLiveRowOffersItsRecording is #691: a running session's replay
// sits beside its terminal, and a live row whose recording is missing says so
// instead of offering a button that would answer 404.
func TestDashboardLiveRowOffersItsRecording(t *testing.T) {
	view := dashboardView{
		Rows: []dashboardRow{
			{Session: wire.Session{Name: "alpha", Live: true, State: "started",
				Cast: filepath.Join(castDirName, "alpha-1.cast")},
				Badge: "idle", AgeText: "3s"},
			{Session: wire.Session{Name: "beta", Live: true, State: "started"},
				Badge: "idle", AgeText: "5s"},
		},
	}
	var body bytes.Buffer
	if err := dashboardTemplates.ExecuteTemplate(&body, "rows", view); err != nil {
		t.Fatal(err)
	}
	rows := body.String()
	terminal := strings.Index(rows, `<button type="button" class="termbtn" data-session="alpha">terminal</button>`)
	replay := strings.Index(rows, `<button type="button" class="castbtn" data-session="alpha"`)
	if terminal < 0 || replay < 0 || replay < terminal {
		t.Fatalf("a live row with a recording does not offer replay beside terminal:\n%s", rows)
	}
	if !strings.Contains(rows, "no recording") {
		t.Fatalf("a live row without a recording still offers the button:\n%s", rows)
	}
}

// TestDashboardOffersBothReplayPlayers is #693: the terminal bar carries the
// strategy selector, the page has a container for the asciinema player, and
// the bundle is fetched only when a reader chooses it.
func TestDashboardOffersBothReplayPlayers(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	body := dashboardBody(t, startDashboard(t, sb)+"/")
	for _, want := range []string{
		`<select id="termstrategy"`,
		`<option value="supd">supd player</option>`,
		`<option value="asciinema">asciinema</option>`,
		`<div id="ap"></div>`,
		`"/asciinema-player.js"`,
	} {
		if !strings.Contains(body, want) {
			t.Fatalf("the page is missing %q:\n%s", want, body)
		}
	}
	if strings.Contains(body, `<script src="/asciinema-player.js">`) {
		t.Fatal("the asciinema bundle is loaded up front instead of on demand")
	}
	// The page's own pre styling must not reach the player's internal
	// pre.ap-term-text (#705): a bare pre rule leaks in, clamps the text
	// layer's height, and drifts its rows away from the block canvas.
	if !strings.Contains(body, "#panes pre{") {
		t.Fatal("the pane text is not styled through #panes pre")
	}
	if strings.Contains(body, "\npre{") {
		t.Fatal("the page styles every pre, including the player's text layer")
	}
}

// TestDashboardOffersTheModelCatalog is the form change: the new-session box
// is a list of the account's models with what each costs, not a freeform name.
func TestDashboardOffersTheModelCatalog(t *testing.T) {
	freshCatalog(t)
	sb := newSandbox(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog":
			json.NewEncoder(w).Encode(map[string]any{"rows": []map[string]any{
				{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast",
					"placement": map[string]any{"recommended": true}},
				{"key": "m-luna", "displayName": "GPT-6 Luna"},
			}})
		case "/session":
			json.NewEncoder(w).Encode(map[string]any{
				"freebucks":         map[string]any{"prices": map[string]int{"openai/gpt-6-luna": 20}},
				"rateLimitsByModel": map[string]any{"deepseek/deepseek-v4-flash-fast": map[string]any{"limit": 6}},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL+"/catalog")
	t.Setenv("SUPD_SESSION_URL", srv.URL+"/session")
	cfg := t.TempDir()
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	sb.startDaemon(0)

	base := startDashboard(t, sb)
	// The catalog is read beside the page, never inside its render (#671), so
	// the form gets it from the event stream even when the page painted first.
	frames, stop := openSSE(t, base)
	defer stop()
	field := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Models, `<select name="modelKey">`)
	}).Models
	for _, want := range []string{
		`<select name="modelKey">`,
		`client default (DeepSeek V4.1 Flash Fast)`,
		`<option value="m-fast">DeepSeek V4.1 Flash Fast — free (daily) · recommended</option>`,
		`<option value="m-luna">GPT-6 Luna — 20 Freebucks</option>`,
	} {
		if !strings.Contains(field, want) {
			t.Fatalf("the form is missing %q:\n%s", want, field)
		}
	}
}

// TestDashboardStartsTheModelTheCatalogKeyNames is #673's dashboard
// acceptance: the form posts the key the catalog lists, and the session it
// starts records that row's display name.
func TestDashboardStartsTheModelTheCatalogKeyNames(t *testing.T) {
	freshCatalog(t)
	sb := newSandbox(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog":
			json.NewEncoder(w).Encode(map[string]any{"rows": []map[string]any{
				{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast",
					"placement": map[string]any{"recommended": true}},
				{"key": "m-luna", "displayName": "GPT-6 Luna"},
			}})
		default:
			json.NewEncoder(w).Encode(map[string]any{
				"freebucks": map[string]any{"prices": map[string]int{}},
			})
		}
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL+"/catalog")
	t.Setenv("SUPD_SESSION_URL", srv.URL+"/session")
	cfg := t.TempDir()
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	// The pane already runs the row the key names, so the launch needs no
	// picker work: what this test reads is which model the stored row got.
	t.Setenv("FAKE_TMUX_PANE", "Enter a coding task or / for commands\n GPT-6 Luna • high · test\n")
	sb.startDaemon(0)
	authFile := filepath.Join(t.TempDir(), "auth")
	if err := os.WriteFile(authFile, []byte("phone:secret\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	base := startDashboard(t, sb, "--auth-file", authFile)

	dir := newPlainDir(t)
	payload := fmt.Sprintf(`{"name":"page","dir":%q,"modelKey":"m-luna"}`, dir)
	req, err := http.NewRequest(http.MethodPost, base+"/session", strings.NewReader(payload))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.SetBasicAuth("phone", "secret")
	resp, err := dashboardClient().Do(req)
	if err != nil {
		t.Fatalf("POST /session: %v", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), `"ok":true`) {
		t.Fatalf("POST /session answered %d: %s", resp.StatusCode, body)
	}

	raw, errOut, code := sb.run("sessions", "--json")
	if code != 0 {
		t.Fatalf("sessions --json: code=%d stderr=%s", code, errOut)
	}
	var doc wire.SessionsDoc
	if err := json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatalf("sessions --json: %v\n%s", err, raw)
	}
	if len(doc.Sessions) != 1 || doc.Sessions[0].Model != "GPT-6 Luna" {
		t.Fatalf("the posted key did not become its catalog row: %+v", doc.Sessions)
	}
}

// TestDashboardFallsBackToFreeformWithoutACatalog keeps an unreadable account
// from removing the ability to start a session: the input is back and the page
// says why.
func TestDashboardFallsBackToFreeformWithoutACatalog(t *testing.T) {
	freshCatalog(t)
	sb := newSandbox(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "the account is having a day", http.StatusInternalServerError)
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL+"/catalog")
	t.Setenv("SUPD_SESSION_URL", srv.URL+"/session")
	cfg := t.TempDir()
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	sb.startDaemon(0)
	base := startDashboard(t, sb)

	if body := dashboardBody(t, base+"/"); !strings.Contains(body, `<input name="model"`) {
		t.Fatalf("the form has no freeform box to use while the account is unreadable:\n%s", body)
	}
	frames, stop := openSSE(t, base)
	defer stop()
	field := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Contains(upd.Models, "models unavailable")
	}).Models
	if !strings.Contains(field, `<input name="model"`) {
		t.Fatalf("the failed catalog removed the freeform box:\n%s", field)
	}
}

// TestDashboardFirstPaintWaitsForNeitherPanesNorTheCatalog is #671's
// acceptance: with ten live sessions and an account endpoint that takes five
// seconds, GET / answers the table in under a second, the badges arrive over
// the page's event stream, and the account is read beside the page instead of
// in its path.
func TestDashboardFirstPaintWaitsForNeitherPanesNorTheCatalog(t *testing.T) {
	freshCatalog(t)
	const livePanes = 10
	sb := newSandbox(t)
	release := make(chan struct{})
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-release:
		case <-r.Context().Done():
			return
		case <-time.After(5 * time.Second):
		}
		if r.URL.Path == "/catalog" {
			json.NewEncoder(w).Encode(map[string]any{"rows": []map[string]any{
				{"key": "m-slow", "displayName": "DeepSeek V4.1 Flash Slow"},
			}})
			return
		}
		json.NewEncoder(w).Encode(map[string]any{
			"freebucks": map[string]any{"prices": map[string]int{}},
		})
	}))
	t.Cleanup(func() {
		close(release)
		slow.Close()
	})
	t.Setenv("SUPD_CATALOG_URL", slow.URL+"/catalog")
	t.Setenv("SUPD_SESSION_URL", slow.URL+"/session")
	cfg := t.TempDir()
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	sb.startDaemon(0)
	for i := 0; i < livePanes; i++ {
		openSession(t, sb, fmt.Sprintf("pane%d", i))
	}
	base := startDashboard(t, sb)

	started := time.Now()
	body := dashboardBody(t, base+"/")
	if elapsed := time.Since(started); elapsed > time.Second {
		t.Fatalf("GET / took %s with a 5s account endpoint, want under 1s", elapsed)
	}
	for i := 0; i < livePanes; i++ {
		if name := fmt.Sprintf("pane%d", i); !strings.Contains(body, ">"+name+"<") {
			t.Fatalf("the table is missing %s:\n%s", name, body)
		}
	}
	// The first paint is one status read: no pane has been captured, and the
	// slow catalog has not arrived, so the form is still the freeform box.
	if strings.Contains(body, "badge idle") || strings.Contains(body, "badge working") {
		t.Fatalf("the first paint captured a pane:\n%s", body)
	}
	if !strings.Contains(body, `<input name="model"`) || !strings.Contains(body, "still loading") {
		t.Fatalf("the form does not open usable while the catalog is read:\n%s", body)
	}

	frames, stop := openSSE(t, base)
	defer stop()
	filled := awaitUpdate(t, frames, func(upd dashboardUpdate) bool {
		return strings.Count(upd.Rows, `<span class="badge idle">idle</span>`) == livePanes
	})
	if got := strings.Count(filled.Panes, "Enter a coding task"); got != livePanes {
		t.Fatalf("the stream carries %d captured pane(s), want %d: %+v", got, livePanes, filled.Panes)
	}
}

// dashboardStatusOf reads one URL and hands back only its status, with the
// credentials the caller names. The dashboard is HTTPS only, so it goes through
// the same client an unverified self-signed certificate needs.
func dashboardStatusOf(t *testing.T, url, user, pass string) int {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	if user != "" {
		req.SetBasicAuth(user, pass)
	}
	resp, err := dashboardClient().Do(req)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	resp.Body.Close()
	return resp.StatusCode
}

// TestDashboardCredentialsComeFromAFile is #674's first acceptance: the page
// asks for the credentials the file holds, and the password is nowhere in the
// process's argv.
func TestDashboardCredentialsComeFromAFile(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	authFile := filepath.Join(t.TempDir(), "auth")
	if err := os.WriteFile(authFile, []byte("phone:s3cret\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	run := launchDashboard(t, sb, "--auth-file", authFile)

	argv, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", run.pid))
	if err != nil {
		t.Skipf("cannot read /proc/%d/cmdline: %v", run.pid, err)
	}
	if strings.Contains(string(argv), "s3cret") {
		t.Fatalf("the password is in argv: %s", argv)
	}
	if !strings.Contains(string(argv), "--auth-file") {
		t.Fatalf("the dashboard was not started with --auth-file: %s", argv)
	}

	if got := dashboardStatusOf(t, run.base+"/", "", ""); got != http.StatusUnauthorized {
		t.Fatalf("the page answered %d without credentials, want 401", got)
	}
	if got := dashboardStatusOf(t, run.base+"/", "phone", "s3cret"); got != http.StatusOK {
		t.Fatalf("the page answered %d with the file's credentials, want 200", got)
	}
}

// TestDashboardCredentialsComeFromTheEnvironment is the other half of the same
// acceptance: SUPD_DASHBOARD_AUTH carries USER:PASS, and argv stays clean.
func TestDashboardCredentialsComeFromTheEnvironment(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	t.Setenv(dashboardAuthEnv, "phone:s3cret")
	run := launchDashboard(t, sb)

	argv, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", run.pid))
	if err != nil {
		t.Skipf("cannot read /proc/%d/cmdline: %v", run.pid, err)
	}
	if strings.Contains(string(argv), "s3cret") {
		t.Fatalf("the password is in argv: %s", argv)
	}
	if got := dashboardStatusOf(t, run.base+"/", "phone", "s3cret"); got != http.StatusOK {
		t.Fatalf("the page answered %d with the environment's credentials, want 200", got)
	}
}

// TestDashboardWarnsWhenThePasswordIsInArgv keeps --auth working and says what
// it costs, without repeating the password in the warning.
func TestDashboardWarnsWhenThePasswordIsInArgv(t *testing.T) {
	sb := newSandbox(t)
	_, errOut, code := sb.run("dashboard", "--addr", "127.0.0.1:0", "--auth", "phone:s3cret")
	if code != 1 || !strings.Contains(errOut, "not running") {
		t.Fatalf("dashboard without a daemon: code=%d stderr=%s, want 1 and not running", code, errOut)
	}
	if !strings.Contains(errOut, "--auth-file") || !strings.Contains(errOut, "argv") {
		t.Fatalf("--auth was accepted without a warning: %s", errOut)
	}
	if strings.Contains(errOut, "s3cret") {
		t.Fatalf("the warning repeats the password: %s", errOut)
	}
}

// TestDashboardRefusesRemoteWithoutAllowRemote is #674's second acceptance: a
// bind beyond loopback stops with a sentence naming what it would expose, and
// --allow-remote is what accepts it.
func TestDashboardRefusesRemoteWithoutAllowRemote(t *testing.T) {
	sb := newSandbox(t)
	_, errOut, code := sb.run("dashboard", "--addr", "0.0.0.0:8766")
	if code != 2 {
		t.Fatalf("a remote bind answered %d, want 2 (stderr=%s)", code, errOut)
	}
	for _, want := range []string{"--allow-remote", "terminal", "/session", "127.0.0.1:8766"} {
		if !strings.Contains(errOut, want) {
			t.Fatalf("the refusal does not name %q:\n%s", want, errOut)
		}
	}

	// With --allow-remote the exposure check passes and the missing daemon is
	// what stops it, so the flag is what changed the answer.
	_, errOut, code = sb.run("dashboard", "--addr", "0.0.0.0:0", "--allow-remote")
	if code != 1 || !strings.Contains(errOut, "not running") {
		t.Fatalf("--allow-remote was refused: code=%d stderr=%s", code, errOut)
	}

	// The default stays on this machine: no --addr and no flag still reaches
	// the daemon probe instead of the exposure check.
	_, errOut, code = sb.run("dashboard")
	if code != 1 || !strings.Contains(errOut, "not running") {
		t.Fatalf("the default address was refused: code=%d stderr=%s", code, errOut)
	}
}

// terminalRequest is a routed request to the terminal, with the page's own
// credentials as a browser would send them.
func terminalRequest(host, origin string) *http.Request {
	req := httptest.NewRequest("GET", "https://"+host+"/term?session=live", nil)
	req.Host = host
	req.SetBasicAuth("phone", "secret")
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	return req
}

// sessionRequest is a routed POST /session from the page's own form.
func sessionRequest(host, origin string) *http.Request {
	req := httptest.NewRequest("POST", "https://"+host+"/session",
		strings.NewReader(`{"name":"page","dir":"/nope/nowhere"}`))
	req.Host = host
	req.SetBasicAuth("phone", "secret")
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	return req
}

// TestDashboardSlotRefusalIs429 is the typed mapping (#742): the daemon's
// slot-limit refusal answers 429 here, without the page matching words in the
// sentence.
func TestDashboardSlotRefusalIs429(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)
	if _, errOut, code := sb.run("start", "first", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start first: code=%d stderr=%s", code, errOut)
	}
	dir := newPlainDir(t)
	req := httptest.NewRequest("POST", "https://127.0.0.1:8766/session",
		strings.NewReader(`{"name":"second","dir":"`+dir+`"}`))
	req.Host = "127.0.0.1:8766"
	req.SetBasicAuth("phone", "secret")
	rec := httptest.NewRecorder()
	dashboardHandler(options{auth: "phone:secret", socket: sb.sock, root: sb.root}).ServeHTTP(rec, req)
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("a slot-limit refusal answered %d, want 429: %s", rec.Code, rec.Body.String())
	}
	if sb.haveSession("fb-second") {
		t.Fatal("the refused spawn left a pane behind")
	}
}

// TestDashboardRefusesAForeignOrigin is #674's third acceptance: a WebSocket
// upgrade from another page is 403, and so is a spawn.
func TestDashboardRefusesAForeignOrigin(t *testing.T) {
	handler := dashboardHandler(options{auth: "phone:secret"})
	for _, probe := range []struct {
		name    string
		request *http.Request
	}{
		{"terminal", terminalRequest("127.0.0.1:8766", "https://evil.example")},
		{"session", sessionRequest("127.0.0.1:8766", "https://evil.example")},
	} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, probe.request)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("%s from a foreign origin answered %d, want 403", probe.name, rec.Code)
		}
		if !strings.Contains(rec.Body.String(), "evil.example") {
			t.Fatalf("%s does not name the origin it refused: %s", probe.name, rec.Body.String())
		}
	}
}

// TestDashboardRefusesAForeignHost is the DNS-rebinding half: a Host this
// machine does not answer to is refused even when the Origin agrees with it.
func TestDashboardRefusesAForeignHost(t *testing.T) {
	handler := dashboardHandler(options{auth: "phone:secret"})
	for _, probe := range []struct {
		name    string
		request *http.Request
	}{
		{"terminal", terminalRequest("evil.example", "https://evil.example")},
		{"session", sessionRequest("evil.example", "https://evil.example")},
	} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, probe.request)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("%s on a foreign Host answered %d, want 403", probe.name, rec.Code)
		}
	}
}

// TestDashboardAcceptsItsOwnOrigin keeps the guard from becoming a second
// wall: the page's own requests reach the routes they were meant for, and a
// request without an Origin (curl, the CLI) is not a browser to refuse.
func TestDashboardAcceptsItsOwnOrigin(t *testing.T) {
	handler := dashboardHandler(options{auth: "phone:secret"})
	for _, probe := range []struct {
		name    string
		request *http.Request
	}{
		{"terminal", terminalRequest("127.0.0.1:8766", "https://127.0.0.1:8766")},
		{"terminal without origin", terminalRequest("127.0.0.1:8766", "")},
		{"session", sessionRequest("127.0.0.1:8766", "https://127.0.0.1:8766")},
		{"session without origin", sessionRequest("127.0.0.1:8766", "")},
	} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, probe.request)
		if rec.Code == http.StatusForbidden {
			t.Fatalf("%s was refused: %s", probe.name, rec.Body.String())
		}
	}
	// The session route got as far as the directory check, which is past the
	// guard, so the request was served rather than refused.
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, sessionRequest("localhost:8766", "https://localhost:8766"))
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("a same-origin spawn answered %d, want 400 for the missing directory: %s", rec.Code, rec.Body.String())
	}
}

// TestDashboardPageCannotBeFramedOrGrown is the page's own hardening: a denied
// frame and a policy that allows nothing but this origin.
func TestDashboardPageCannotBeFramedOrGrown(t *testing.T) {
	handler := dashboardHandler(options{})
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://127.0.0.1:8766/", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("the page answered %d, want 200", rec.Code)
	}
	if got := rec.Header().Get("X-Frame-Options"); got != "DENY" {
		t.Fatalf("X-Frame-Options = %q, want DENY", got)
	}
	policy := rec.Header().Get("Content-Security-Policy")
	for _, want := range []string{"default-src 'none'", "script-src 'self'", "connect-src 'self'", "frame-ancestors 'none'",
		// The asciinema player's terminal is a WebAssembly module, and a
		// script-src without this keyword has the browser refuse it, so
		// that replay would stay blank.
		"'wasm-unsafe-eval'"} {
		if !strings.Contains(policy, want) {
			t.Fatalf("the policy does not carry %q: %q", want, policy)
		}
	}
	if strings.Contains(policy, "'unsafe-eval'") {
		t.Fatalf("the policy allows JavaScript eval, which the page does not need: %q", policy)
	}
}

// TestDashboardTunnelHostNeedsAllowRemote is the deployment #674 exists for: a
// tunnel terminates TLS at its own name and forwards Host: tunnel.example.com.
// With --allow-remote that page may spawn; without it the Host guard refuses,
// and the refusal is JSON like the route's other answers.
func TestDashboardTunnelHostNeedsAllowRemote(t *testing.T) {
	tunnel := sessionRequest("tunnel.example.com", "https://tunnel.example.com")

	allowed := httptest.NewRecorder()
	dashboardHandler(options{auth: "phone:secret", allowRemote: true}).ServeHTTP(allowed, tunnel)
	if allowed.Code == http.StatusForbidden {
		t.Fatalf("--allow-remote still refused the tunnel's Host: %s", allowed.Body.String())
	}

	rec := httptest.NewRecorder()
	dashboardHandler(options{auth: "phone:secret"}).ServeHTTP(rec, sessionRequest("tunnel.example.com", "https://tunnel.example.com"))
	if rec.Code != http.StatusForbidden {
		t.Fatalf("a tunnel Host without --allow-remote answered %d, want 403", rec.Code)
	}
	var answer struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &answer); err != nil {
		t.Fatalf("the 403 is not JSON (%s): %v", rec.Body.String(), err)
	}
	if answer.OK || !strings.Contains(answer.Error, "tunnel.example.com") {
		t.Fatalf("the JSON refusal reads %+v, want ok=false naming the Host", answer)
	}
}

// TestDashboardRefusesAForeignHostOnReads keeps a rebound name away from the
// read routes too: the page and /events carry every pane's text.
func TestDashboardRefusesAForeignHostOnReads(t *testing.T) {
	handler := dashboardHandler(options{})
	for _, target := range []string{"/", "/events"} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://evil.example"+target, nil))
		if rec.Code != http.StatusForbidden {
			t.Fatalf("GET %s on a rebound Host answered %d, want 403", target, rec.Code)
		}
	}

	// With --allow-remote the Host is the operator's choice, so the page is
	// past the guard; a missing daemon is the next thing it reports.
	rec := httptest.NewRecorder()
	dashboardHandler(options{allowRemote: true}).ServeHTTP(rec, httptest.NewRequest("GET", "https://tunnel.example.com/", nil))
	if rec.Code == http.StatusForbidden {
		t.Fatalf("--allow-remote still refused the page at the tunnel's Host: %s", rec.Body.String())
	}
}
