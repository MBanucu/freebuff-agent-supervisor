package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestPaneModelReadsTheStatusLine pins the parse to the lines the client
// actually draws (#645): the model is the first field, the reasoning effort
// after `•` is not part of it, and a pane that is not the composer's status
// line answers nothing rather than a guess.
func TestPaneModelReadsTheStatusLine(t *testing.T) {
	cases := []struct {
		name string
		text string
		want string
	}{
		{
			name: "with a reasoning effort",
			text: " DeepSeek V4.1 Flash Fast • high · ~/projects/x · /model to change · Chat: y\n ← for history · ? for help",
			want: "DeepSeek V4.1 Flash Fast",
		},
		{
			name: "the narrow pane wraps the line",
			text: " Solar Mini 4.5 · ~/projects/freebuff-agent-supervisor/.git/agent-603 ·\n /model to change · Chat: Pipe-Pane Based Pane Watcher Fix",
			want: "Solar Mini 4.5",
		},
		{
			name: "the wrap happens inside the directory",
			text: " DeepSeek V4.1 Flash Fast • high · ~/projects/x/.git/\n model-live · /model to change · Chat: New chat",
			want: "DeepSeek V4.1 Flash Fast",
		},
		{
			name: "the whole line on one row",
			text: " Solar Mini 4.5 · ~/projects/x · /model to change · Chat: y",
			want: "Solar Mini 4.5",
		},
		{
			name: "a pane that is not the client",
			text: "~/projects $ echo hi\nhi\n~/projects $",
			want: "",
		},
	}
	for _, tc := range cases {
		if got := paneModel(tc.text); got != tc.want {
			t.Errorf("%s: paneModel = %q, want %q", tc.name, got, tc.want)
		}
	}
}

// TestTheNarrowStatusLineIsRead is the case the agent's own pane showed: the
// line wraps after the directory, so the model sits on the row above the
// `/model to change` marker. The reader has to join the two.
func TestTheNarrowStatusLineIsRead(t *testing.T) {
	text := " Solar Mini 4.5 · ~/projects/freebuff-agent-supervisor/.git/agent-603 ·\n" +
		" /model to change · Chat: a chat title\n"
	if got := paneModel(text); got != "Solar Mini 4.5" {
		t.Fatalf("paneModel = %q, want Solar Mini 4.5", got)
	}
}

// TestTheDirectoryFillsTheMarkerRow is the live case from #681: an 84-column
// pane and a `mktemp -d` directory wrap the status line so the marker row
// begins with the tail of the path. That tail is not a model, and the launch
// that read it refused a picker which had already chosen correctly.
func TestTheDirectoryFillsTheMarkerRow(t *testing.T) {
	text := "╰──────────────────────────────────────────────────────────────────────────────────╯\n" +
		" DeepSeek V4.1 Flash Efficient · /data/data/com.termux/files/usr/tmp/tmp.\n" +
		" 4IFAyrHjmv · /model to change · Chat: New chat\n" +
		" ← for history · ? for help\n"
	if got := paneModel(text); got != "DeepSeek V4.1 Flash Efficient" {
		t.Fatalf("paneModel = %q, want DeepSeek V4.1 Flash Efficient", got)
	}
}

// TestAProseMentionIsNotTheStatusLine is the regression #685: a chat transcript
// that says `/model to change` above the real status block must not be read as
// the status line, which recorded a sentence as a model name.
func TestAProseMentionIsNotTheStatusLine(t *testing.T) {
	text := " the picker had chosen correctly; the  /model to change  row begins with the tail\n" +
		" of the path, and the row above has no reasoning field, so the launch refused.\n" +
		"╰──────────────────────────────────────────────────────────────────────────────────╯\n" +
		" DeepSeek V4.1 Flash Efficient · ~/projects · /model to change · Chat: a title\n" +
		" ← for history · ? for help\n"
	if got := paneModel(text); got != "DeepSeek V4.1 Flash Efficient" {
		t.Fatalf("paneModel = %q, want DeepSeek V4.1 Flash Efficient", got)
	}
}

// TestTheFragmentSitsAlone keeps the sibling shape: the same directory wraps
// one row earlier, so the tail occupies a row of its own between the model and
// the marker.
func TestTheFragmentSitsAlone(t *testing.T) {
	text := " DeepSeek V4.1 Flash Fast • high · /data/data/com.termux/files/usr/tmp/\n" +
		" 4IFAyrHjmv\n" +
		" · /model to change · Chat: New chat\n"
	if got := paneModel(text); got != "DeepSeek V4.1 Flash Fast" {
		t.Fatalf("paneModel = %q, want DeepSeek V4.1 Flash Fast", got)
	}
}

// TestASettledPaneUpdatesTheRow is the whole path (#645): a pane draws, the
// watcher reports silence, and the row's directory and model move to what the
// pane says without anything asking for a refresh.
func TestASettledPaneUpdatesTheRow(t *testing.T) {
	sb := newSandbox(t)
	paneFile := filepath.Join(sb.tmuxDir, "pane")
	t.Setenv("FAKE_TMUX_PANE_FILE", paneFile)
	sb.startDaemon(0)
	openSession(t, sb, "hello")
	start := "Enter a coding task or / for commands\n DeepSeek V4.1 Flash Fast • high · ~/work · /model to change · Chat: x\n"
	if err := os.WriteFile(paneFile, []byte(start), 0o600); err != nil {
		t.Fatal(err)
	}

	// Something watches the pane: the dashboard does this whenever it is open,
	// and the watch is what drives the refresh.
	sb.watchStreams("--session", "hello")
	pipe := sb.panePipe("fb-hello")

	// The session changes both facts: the model in the status line, and the
	// directory the pane's process is in. The fake answers pane_current_path
	// with /tmp/adopted-dir.
	if err := os.WriteFile(paneFile, []byte(
		"Enter a coding task or / for commands\n Solar Mini 4.5 · /tmp/adopted-dir · /model to change · Chat: x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := pipe.Write([]byte("x")); err != nil {
		t.Fatal(err)
	}
	defer pipe.Close()

	deadline := time.Now().Add(15 * time.Second)
	for {
		var dir, model string
		for _, row := range sb.status().Sessions {
			if row.Name == "hello" {
				dir, model = row.Dir, row.Model
			}
		}
		if dir == "/tmp/adopted-dir" && model == "Solar Mini 4.5" {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("the row did not follow the pane: dir=%q model=%q", dir, model)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// TestDashboardStartsASession is the page's spawn (#645): the same `start`
// the CLI sends, refused without --auth, and refused for a directory that is
// not there rather than starting in the wrong one.
func TestDashboardStartsASession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	dir := filepath.Join(sb.root, "spawned")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	body := `{"name":"page","dir":"` + dir + `","model":"m-1"}`

	openHandler := dashboardHandler(options{root: sb.root, socket: sb.sock})
	rec := httptest.NewRecorder()
	openHandler.ServeHTTP(rec, httptest.NewRequest("POST", "https://127.0.0.1:8766/session", strings.NewReader(body)))
	if rec.Code != http.StatusForbidden {
		t.Fatalf("spawning without --auth answered %d, want 403", rec.Code)
	}

	handler := dashboardHandler(options{root: sb.root, socket: sb.sock, auth: "phone:secret"})
	post := func(payload string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("POST", "https://127.0.0.1:8766/session", strings.NewReader(payload))
		req.SetBasicAuth("phone", "secret")
		out := httptest.NewRecorder()
		handler.ServeHTTP(out, req)
		return out
	}

	if rec := post(`{"name":"page","dir":"/nope/nowhere"}`); rec.Code != http.StatusBadRequest {
		t.Fatalf("a missing directory answered %d, want 400 (%s)", rec.Code, rec.Body.String())
	}
	if rec := post(`{"name":"bad name","dir":"` + dir + `"}`); rec.Code != http.StatusBadRequest {
		t.Fatalf("an invalid name answered %d, want 400 (%s)", rec.Code, rec.Body.String())
	}

	rec = post(body)
	if rec.Code != http.StatusOK {
		t.Fatalf("start answered %d: %s", rec.Code, rec.Body.String())
	}
	started := false
	for _, row := range sb.status().Sessions {
		if row.Name == "page" {
			started = row.Live && row.Dir == dir && row.Model == "m-1"
		}
	}
	if !started {
		t.Fatalf("the session the page started is not the one in the rows: %+v", sb.status().Sessions)
	}
}
