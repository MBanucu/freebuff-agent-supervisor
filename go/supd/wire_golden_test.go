package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// wireStatusDoc is a fully populated status document with fixed values, so the
// golden fixture pins every JSON name the dashboard and MCP read (#740).
func wireStatusDoc() wire.Status {
	age := int64(3600)
	free := 2
	return wire.Status{
		PID:           4242,
		ArchivedCount: 1,
		Uptime:        3600,
		Socket:        "/run/supd/supd.sock",
		HTTP:          "127.0.0.1:8766",
		Store:         "/home/freebuff/.supd.json",
		Count:         1,
		Slots:         wire.Slots{Used: 3, Free: &free, Max: 5},
		Sessions: []wire.Session{{
			Name:   "agent-603",
			Dir:    "/home/freebuff/src/app",
			Model:  "m-model-1",
			Tmux:   "fb-agent-603",
			Live:   true,
			State:  "working",
			Age:    &age,
			Reason: "",
		}},
		Archived: []wire.Session{{
			Name:     "agent-602",
			Dir:      "/home/freebuff/src/old",
			Tmux:     "fb-agent-602",
			State:    "stopped",
			Reason:   "stopped",
			Archived: true,
			Cast:     "agent-602/recording.cast",
		}},
		Refusal: &wire.Refusal{
			Session:  "agent-604",
			Sentence: "concurrent-session limit: 5 fb-* session(s) live (--max-sessions 5); stop one, or raise --max-sessions. Nothing was created.",
			At:       "2026-12-12T09:30:00Z",
		},
		NextLaunch: &wire.Launch{At: "2026-12-12T09:41:00Z", Seconds: 480},
		Suggested:  "agent-605",
	}
}

// TestStatusDocumentGolden pins the status document's field names by decoding
// the encoder's output and the committed fixture into maps and comparing every
// key recursively: a renamed JSON tag fails here, formatting does not.
func TestStatusDocumentGolden(t *testing.T) {
	encoded, err := json.MarshalIndent(wireStatusDoc(), "", "  ")
	if err != nil {
		t.Fatalf("marshal the status document: %v", err)
	}
	path := filepath.Join("testdata", "wire", "status.json")
	fixture, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	sameJSON(t, decodeJSON(t, fixture), decodeJSON(t, encoded), "status")
}

func decodeJSON(t *testing.T, raw []byte) any {
	t.Helper()
	var value any
	if err := json.Unmarshal(raw, &value); err != nil {
		t.Fatalf("decode %s: %v", raw, err)
	}
	return value
}

// sameJSON compares two decoded JSON values key by key, so both a missing and
// an unexpected field is a test failure naming its path.
func sameJSON(t *testing.T, want, got any, path string) {
	t.Helper()
	switch expected := want.(type) {
	case map[string]any:
		actual, ok := got.(map[string]any)
		if !ok {
			t.Errorf("%s: want an object, got %T", path, got)
			return
		}
		for key, value := range expected {
			other, ok := actual[key]
			if !ok {
				t.Errorf("%s: missing key %q", path, key)
				continue
			}
			sameJSON(t, value, other, path+"."+key)
		}
		for key := range actual {
			if _, ok := expected[key]; !ok {
				t.Errorf("%s: unexpected key %q", path, key)
			}
		}
	case []any:
		actual, ok := got.([]any)
		if !ok {
			t.Errorf("%s: want an array, got %T", path, got)
			return
		}
		if len(expected) != len(actual) {
			t.Errorf("%s: want %d element(s), got %d", path, len(expected), len(actual))
		}
		for i := range expected {
			if i >= len(actual) {
				break
			}
			sameJSON(t, expected[i], actual[i], fmt.Sprintf("%s[%d]", path, i))
		}
	default:
		if !reflect.DeepEqual(want, got) {
			t.Errorf("%s: want %v, got %v", path, want, got)
		}
	}
}

// TestWireSupd2RequestRoundTrip sends a supd/2 request through the client's own
// encoder and parses it with the daemon's readRequest: the arguments must come
// back byte for byte, newlines and tabs included (#740). The verb is never
// dispatched; the listener only reads the frame and answers it.
func TestWireSupd2RequestRoundTrip(t *testing.T) {
	dir := t.TempDir()
	sock := filepath.Join(dir, "supd.sock")
	listener, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer listener.Close()

	want := []string{"status", "first line\nsecond line", "\ttabbed\ttext\t",
		"quotes \" and backslashes \\", ""}
	received := make(chan []string, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			received <- nil
			return
		}
		defer conn.Close()
		var refusal bytes.Buffer
		args, ok := readRequest(bufio.NewReader(conn), &refusal)
		if !ok {
			received <- nil
			return
		}
		received <- args
		fmt.Fprint(conn, "O read\nR 0\n")
	}()

	result := request(options{socket: sock}, want[0], want[1:])
	if result.Code != 0 || len(result.Err) != 0 || len(result.Out) != 1 || result.Out[0] != "read" {
		t.Fatalf("the request answered code=%d out=%q errs=%q", result.Code, result.Out, result.Err)
	}
	select {
	case got := <-received:
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("the daemon read %q, want %q", got, want)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the daemon never read the request")
	}
}

// refusalCase is one refusal the daemon answers, driven through the CLI so the
// sentence and the exit code are the caller's, not the function's (#740).
type refusalCase struct {
	name     string
	max      int
	env      map[string]string
	run      func(t *testing.T, sb *sandbox) (string, int)
	want     func() string
	wantCode int
}

// TestRefusalSentencesArePinned fixes the wording and exit code of the five
// refusal sites (#740). A later rewording is then a deliberate test diff.
func TestRefusalSentencesArePinned(t *testing.T) {
	var launchAt int64
	cases := []refusalCase{
		{
			name: "start over the slot limit",
			max:  1,
			run: func(t *testing.T, sb *sandbox) (string, int) {
				if _, errOut, code := sb.run("start", "exp-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
					t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
				}
				_, errOut, code := sb.run("start", "exp-2", "--dir", newPlainDir(t), "--model", "m-1")
				return errOut, code
			},
			want: func() string {
				return "start: concurrent-session limit: 1 fb-* session(s) counted (live or starting) (--max-sessions 1); stop one, or raise --max-sessions. Nothing was created."
			},
			wantCode: 1,
		},
		{
			name: "resume over the slot limit",
			max:  1,
			run: func(t *testing.T, sb *sandbox) (string, int) {
				if _, errOut, code := sb.run("start", "exp-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
					t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
				}
				if _, errOut, code := sb.run("stop", "exp-1"); code != 0 {
					t.Fatalf("stop exp-1: code=%d stderr=%s", code, errOut)
				}
				if _, errOut, code := sb.run("start", "exp-2", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
					t.Fatalf("start exp-2: code=%d stderr=%s", code, errOut)
				}
				_, errOut, code := sb.run("resume", "exp-1")
				return errOut, code
			},
			want: func() string {
				return "resume: concurrent-session limit: 1 fb-* session(s) live (--max-sessions 1); stop one, or raise --max-sessions. Nothing was created."
			},
			wantCode: 1,
		},
		{
			name: "adopt over the slot limit",
			max:  1,
			run: func(t *testing.T, sb *sandbox) (string, int) {
				if _, errOut, code := sb.run("start", "exp-1", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
					t.Fatalf("start exp-1: code=%d stderr=%s", code, errOut)
				}
				if err := os.WriteFile(filepath.Join(sb.tmuxDir, "sessions"), []byte("fb-exp-1\noutside\n"), 0o600); err != nil {
					t.Fatal(err)
				}
				_, errOut, code := sb.run("adopt", "outside")
				return errOut, code
			},
			want: func() string {
				return "adopt: concurrent-session limit: 1 fb-* session(s) live (--max-sessions 1); stop one, or raise --max-sessions. Nothing was adopted."
			},
			wantCode: 1,
		},
		{
			name: "start inside the launch gap",
			run: func(t *testing.T, sb *sandbox) (string, int) {
				// The sentence carries the seconds still to wait, so the request
				// must run in the same clock second its launch record was seeded
				// in; a crossed second re-seeds and asks again.
				for attempt := 0; attempt < 3; attempt++ {
					launchAt = time.Now().Unix()
					body := fmt.Sprintf("at=%s\nepoch=%d\nname=seeded\n", isoUTC(launchAt), launchAt)
					if err := os.WriteFile(filepath.Join(sb.root, launchName), []byte(body), 0o600); err != nil {
						t.Fatal(err)
					}
					_, errOut, code := sb.run("start", "exp-1", "--dir", newPlainDir(t), "--model", "m-1")
					if time.Now().Unix() == launchAt {
						return errOut, code
					}
				}
				t.Fatal("the launch-gap request never ran inside its clock second")
				return "", 0
			},
			want: func() string {
				return fmt.Sprintf("start: launch-gap: the last proven launch was inside the %ds spacing launches are held to (--launch-gap), a precaution against a wave reading as one script -- no threshold was measured (#533); wait %ds until %s. Nothing was created.",
					launchGap, launchGap, isoUTC(launchAt+launchGap))
			},
			wantCode: 1,
		},
		{
			name: "send into a pane that refused the turn",
			env:  map[string]string{"FAKE_TMUX_REFUSE": "usage limit reached: try again in 3 hours"},
			run: func(t *testing.T, sb *sandbox) (string, int) {
				if _, errOut, code := sb.run("start", "phone", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
					t.Fatalf("start phone: code=%d stderr=%s", code, errOut)
				}
				_, errOut, code := sb.run("send", "phone", "hello")
				return errOut, code
			},
			want: func() string {
				return "send: refused: usage limit reached: try again in 3 hours"
			},
			wantCode: 1,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			sb := newSandbox(t)
			for key, value := range tc.env {
				t.Setenv(key, value)
			}
			sb.startDaemon(tc.max)
			errOut, code := tc.run(t, sb)
			if code != tc.wantCode {
				t.Fatalf("code=%d, want %d (stderr=%q)", code, tc.wantCode, errOut)
			}
			if want := tc.want() + "\n"; errOut != want {
				t.Fatalf("the refusal reads %q, want %q", errOut, want)
			}
		})
	}
}

// TestDaemonRefusalCarriesKindAndSession is the wire half of #742: a refused
// start answers a K frame that names the kind and the session it would have
// started, then the unchanged R exit code. It reads the raw socket, so no
// client parsing stands between the daemon and the assertion.
func TestDaemonRefusalCarriesKindAndSession(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(1)
	if _, errOut, code := sb.run("start", "first", "--dir", newPlainDir(t), "--model", "m-1"); code != 0 {
		t.Fatalf("start first: code=%d stderr=%s", code, errOut)
	}
	conn, err := net.Dial("unix", sb.sock)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := wire.WriteRequest(conn, wire.Request{Verb: "start", Args: []string{
		"second", "--dir", newPlainDir(t), "--model", "m-1",
	}}); err != nil {
		t.Fatal(err)
	}
	kind := wire.Kind("")
	fields := map[string]string(nil)
	sentence := ""
	code := -1
	scanner := bufio.NewScanner(conn)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case wire.X:
			sentence = line[2:]
		case wire.K:
			if parsedKind, parsedFields, err := wire.ParseKind(line[2:]); err == nil {
				kind, fields = parsedKind, parsedFields
			}
		case wire.R:
			fmt.Sscanf(line[2:], "%d", &code)
		}
	}
	if err := scanner.Err(); err != nil {
		t.Fatal(err)
	}
	if kind != wire.KindSlotLimit {
		t.Fatalf("the refusal's kind reads %q, want %q", kind, wire.KindSlotLimit)
	}
	if fields["session"] != "second" {
		t.Fatalf("the refusal's fields read %v, want session=second", fields)
	}
	if code != 1 {
		t.Fatalf("the refusal's exit code reads %d, want 1", code)
	}
	if !strings.Contains(sentence, "concurrent-session limit") {
		t.Fatalf("the refusal's sentence reads %q", sentence)
	}
}

// TestWireSupd1RequestParses pins the old frame the daemon still accepts: one
// line per argument, with the line's own spaces and tabs intact (#740).
func TestWireSupd1RequestParses(t *testing.T) {
	raw := "supd/1 2\nsend\ntwo words\tand a tab\n"
	var refusal bytes.Buffer
	args, ok := readRequest(bufio.NewReader(strings.NewReader(raw)), &refusal)
	if !ok {
		t.Fatalf("supd/1 was refused: %q", refusal.String())
	}
	want := []string{"send", "two words\tand a tab"}
	if !reflect.DeepEqual(args, want) {
		t.Fatalf("supd/1 parsed %q, want %q", args, want)
	}
	if refusal.Len() != 0 {
		t.Fatalf("a good supd/1 frame answered %q", refusal.String())
	}
}
