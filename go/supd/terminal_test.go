package main

import (
	"bufio"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestTerminalIsOffWithoutAuth is the default: the page is read-only, and a
// terminal — which types into a live session — is not something an unauthenticated
// listener offers.
func TestTerminalIsOffWithoutAuth(t *testing.T) {
	handler := dashboardHandler(options{})
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://127.0.0.1:8766/term?session=live", nil))
	if rec.Code != http.StatusForbidden {
		t.Fatalf("status is %d, want 403", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "--auth") {
		t.Errorf("the refusal does not say how to turn the terminal on: %q", rec.Body.String())
	}
}

// TestDashboardAsksForThePassword covers the gate itself: with --auth every
// route, terminal included, needs the credentials.
func TestDashboardAsksForThePassword(t *testing.T) {
	handler := dashboardHandler(options{auth: "phone:secret"})
	for _, target := range []string{"/", "/term?session=live", "/xterm.js"} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://127.0.0.1:8766"+target, nil))
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("%s answered %d without credentials, want 401", target, rec.Code)
		}
		if got := rec.Header().Get("WWW-Authenticate"); !strings.HasPrefix(got, "Basic ") {
			t.Errorf("%s does not offer basic auth: %q", target, got)
		}
		req := httptest.NewRequest("GET", "https://127.0.0.1:8766"+target, nil)
		req.SetBasicAuth("phone", "secret")
		rec = httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code == http.StatusUnauthorized {
			t.Fatalf("%s still answered 401 with the right credentials", target)
		}
		// The terminal needs a session to attach to, so it answers 404 here;
		// the point of this test is that the credentials were accepted.
		if strings.HasPrefix(target, "/term") {
			continue
		}
		if rec.Code != http.StatusOK {
			t.Fatalf("%s answered %d with credentials, want 200", target, rec.Code)
		}
	}
}

// TestDashboardServesTheTerminalBuild checks the embedded asset is reachable
// with a type a browser will execute.
func TestDashboardServesTheTerminalBuild(t *testing.T) {
	handler := dashboardHandler(options{})
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://127.0.0.1:8766/xterm.js", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("xterm.js answered %d, want 200", rec.Code)
	}
	if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "text/javascript") {
		t.Errorf("xterm.js is served as %q", got)
	}
	if !strings.Contains(rec.Body.String(), "Terminal") {
		t.Error("xterm.js does not look like the terminal library")
	}
}

// TestDashboardServesTheAsciinemaPlayer checks the vendored replay bundle
// (#693) is reachable with the types a browser executes and styles with.
func TestDashboardServesTheAsciinemaPlayer(t *testing.T) {
	handler := dashboardHandler(options{})
	for _, asset := range []struct {
		target string
		type_  string
		body   string
	}{
		{"/asciinema-player.js", "text/javascript", "AsciinemaPlayer"},
		{"/asciinema-player.css", "text/css", "asciinema-player"},
	} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest("GET", "https://127.0.0.1:8766"+asset.target, nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("%s answered %d, want 200", asset.target, rec.Code)
		}
		if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, asset.type_) {
			t.Errorf("%s is served as %q", asset.target, got)
		}
		if !strings.Contains(rec.Body.String(), asset.body) {
			t.Errorf("%s does not look like the player's %s", asset.target, asset.type_)
		}
	}
}

// TestTerminalAttachesAPTY runs the whole route: upgrade, pty, child, and bytes
// in both directions. The fake tmux is this test binary, whose attach-session
// echoes what it is given, so the round trip is exact.
func TestTerminalAttachesAPTY(t *testing.T) {
	if _, _, err := openPTY(); err != nil {
		t.Skipf("no pty on this machine: %v", err)
	}
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sessions"), []byte("fb-live\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("FAKE_TMUX_DIR", dir)
	t.Setenv("SUPD_FAKE_TMUX", "1")

	server := httptest.NewServer(dashboardHandler(options{auth: "phone:secret"}))
	defer server.Close()

	conn, reader := dialTerminal(t, server.URL, "/term?session=live", "phone:secret")
	defer conn.Close()

	// The route announces the size before the pane's own bytes (#593): tmux
	// reads the size as it starts, so the pty is given one first.
	sawSize := false
	sawBanner := false
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && !(sawSize && sawBanner) {
		op, payload := readFrame(t, conn, reader)
		switch op {
		case wsText:
			if strings.Contains(string(payload), `"type":"size"`) {
				sawSize = true
			}
		case wsBinary:
			if strings.Contains(string(payload), "attached") {
				sawBanner = true
			}
		}
	}
	if !sawSize {
		t.Error("the terminal never announced the pty's size")
	}
	if !sawBanner {
		t.Error("the attached client's output never reached the page")
	}

	// A keystroke goes in as JSON and comes back out of the pty.
	writeFrame(t, conn, wsText, []byte(`{"type":"data","data":"ping\n"}`))
	sawEcho := false
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && !sawEcho {
		op, payload := readFrame(t, conn, reader)
		if op == wsBinary && strings.Contains(string(payload), "ping") {
			sawEcho = true
		}
	}
	if !sawEcho {
		t.Error("what the page typed did not reach the pty")
	}

	// A resize is applied to the pty and acknowledged.
	writeFrame(t, conn, wsText, []byte(`{"type":"resize","cols":100,"rows":30}`))
	sawResize := false
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && !sawResize {
		op, payload := readFrame(t, conn, reader)
		if op == wsText && strings.Contains(string(payload), `"cols":100`) {
			sawResize = true
		}
	}
	if !sawResize {
		t.Error("the pty never took the page's size")
	}
}

// TestTerminalCanKeepTheWindowSize covers the reader's choice (#636): with
// size=keep the attach ignores the client's size, the pty is told the size the
// window already has, and the page is told to draw at it.
func TestTerminalCanKeepTheWindowSize(t *testing.T) {
	if _, _, err := openPTY(); err != nil {
		t.Skipf("no pty on this machine: %v", err)
	}
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sessions"), []byte("fb-live\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("FAKE_TMUX_DIR", dir)
	t.Setenv("SUPD_FAKE_TMUX", "1")

	server := httptest.NewServer(dashboardHandler(options{auth: "phone:secret"}))
	defer server.Close()
	conn, reader := dialTerminal(t, server.URL, "/term?session=live&size=keep", "phone:secret")
	defer conn.Close()

	sawFixed := false
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && !sawFixed {
		op, payload := readFrame(t, conn, reader)
		if op == wsText && strings.Contains(string(payload), `"fixed":true`) &&
			strings.Contains(string(payload), `"cols":94`) && strings.Contains(string(payload), `"rows":28`) {
			sawFixed = true
		}
	}
	if !sawFixed {
		t.Error("the page was not told to draw at the window's own size")
	}

	// The child starts after the frame that announces the size, so the record
	// of its argv appears a moment later.
	var recorded []byte
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); {
		if body, err := os.ReadFile(filepath.Join(dir, "attaches")); err == nil {
			recorded = body
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if len(recorded) == 0 {
		t.Fatal("the attach was never recorded")
	}
	if !strings.Contains(string(recorded), "-f ignore-size") {
		t.Errorf("the attach did not ask tmux to ignore the client's size: %q", recorded)
	}

	// A resize from the page is not applied: the window's size is not the
	// browser's to set, and nothing may be acknowledged.
	writeFrame(t, conn, wsText, []byte(`{"type":"resize","cols":10,"rows":10}`))
	conn.SetReadDeadline(time.Now().Add(700 * time.Millisecond))
	for {
		op, payload, err := readFrameErr(conn, reader)
		if err != nil {
			break
		}
		if op == wsText && strings.Contains(string(payload), `"cols":10`) {
			t.Fatal("a resize was applied while the window's size was kept")
		}
	}
}

// TestTerminalRejectsAnUnknownSession stops a route from attaching to a name
// that is not a session.
func TestTerminalRejectsAnUnknownSession(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sessions"), []byte("fb-live\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FREEBUFF_TMUX", os.Args[0])
	t.Setenv("FAKE_TMUX_DIR", dir)
	t.Setenv("SUPD_FAKE_TMUX", "1")
	handler := dashboardHandler(options{auth: "phone:secret"})
	req := httptest.NewRequest("GET", "https://127.0.0.1:8766/term?session=missing", nil)
	req.SetBasicAuth("phone", "secret")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("an unknown session answered %d, want 404", rec.Code)
	}
}

// dialTerminal opens the WebSocket route by hand: net/http has no client for
// one, and a test that used a library would not be checking this server's
// handshake.
func dialTerminal(t *testing.T, base, path, credentials string) (net.Conn, *bufio.Reader) {
	t.Helper()
	u, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	conn, err := net.Dial("tcp", u.Host)
	if err != nil {
		t.Fatal(err)
	}
	auth := base64.StdEncoding.EncodeToString([]byte(credentials))
	request := fmt.Sprintf("GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\n"+
		"Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"+
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nAuthorization: Basic %s\r\n\r\n",
		path, u.Host, auth)
	if _, err := io.WriteString(conn, request); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	response, err := http.ReadResponse(reader, nil)
	if err != nil {
		conn.Close()
		t.Fatal(err)
	}
	if response.StatusCode != http.StatusSwitchingProtocols {
		conn.Close()
		t.Fatalf("upgrade answered %d, want 101", response.StatusCode)
	}
	if got := response.Header.Get("Sec-WebSocket-Accept"); got != webSocketAccept("dGhlIHNhbXBsZSBub25jZQ==") {
		conn.Close()
		t.Fatalf("Sec-WebSocket-Accept is %q", got)
	}
	return conn, reader
}

// writeFrame sends one masked frame, the way a browser does.
func writeFrame(t *testing.T, conn net.Conn, op int, payload []byte) {
	t.Helper()
	head := []byte{0x80 | byte(op)}
	switch n := len(payload); {
	case n < 126:
		head = append(head, 0x80|byte(n))
	case n <= 0xffff:
		head = append(head, 0x80|126, byte(n>>8), byte(n))
	default:
		t.Fatal("test frame is too large")
	}
	mask := []byte{1, 2, 3, 4}
	head = append(head, mask...)
	body := make([]byte, len(payload))
	for i := range payload {
		body[i] = payload[i] ^ mask[i%4]
	}
	if _, err := conn.Write(append(head, body...)); err != nil {
		t.Fatal(err)
	}
}

// readFrameErr reads one server frame and returns a read or close as an error,
// for a test that expects the connection to go quiet.
func readFrameErr(conn net.Conn, reader *bufio.Reader) (int, []byte, error) {
	head := make([]byte, 2)
	if _, err := io.ReadFull(reader, head); err != nil {
		return 0, nil, err
	}
	op := int(head[0] & 0x0f)
	length := int64(head[1] & 0x7f)
	switch length {
	case 126:
		var b [2]byte
		if _, err := io.ReadFull(reader, b[:]); err != nil {
			return 0, nil, err
		}
		length = int64(binary.BigEndian.Uint16(b[:]))
	case 127:
		var b [8]byte
		if _, err := io.ReadFull(reader, b[:]); err != nil {
			return 0, nil, err
		}
		length = int64(binary.BigEndian.Uint64(b[:]))
	}
	payload := make([]byte, length)
	if _, err := io.ReadFull(reader, payload); err != nil {
		return 0, nil, err
	}
	return op, payload, nil
}

// readFrame reads one server frame. The server never masks, and a control
// frame is skipped except for a close, which fails the read.
func readFrame(t *testing.T, conn net.Conn, reader *bufio.Reader) (int, []byte) {
	t.Helper()
	conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		head := make([]byte, 2)
		if _, err := io.ReadFull(reader, head); err != nil {
			t.Fatalf("cannot read a frame: %v", err)
		}
		op := int(head[0] & 0x0f)
		length := int64(head[1] & 0x7f)
		switch length {
		case 126:
			var b [2]byte
			if _, err := io.ReadFull(reader, b[:]); err != nil {
				t.Fatalf("cannot read a frame length: %v", err)
			}
			length = int64(binary.BigEndian.Uint16(b[:]))
		case 127:
			var b [8]byte
			if _, err := io.ReadFull(reader, b[:]); err != nil {
				t.Fatalf("cannot read a frame length: %v", err)
			}
			length = int64(binary.BigEndian.Uint64(b[:]))
		}
		payload := make([]byte, length)
		if _, err := io.ReadFull(reader, payload); err != nil {
			t.Fatalf("cannot read a frame body: %v", err)
		}
		if op == wsClose {
			t.Fatalf("the terminal closed before the test finished: %q", payload)
		}
		if op >= wsClose {
			continue
		}
		return op, payload
	}
}
