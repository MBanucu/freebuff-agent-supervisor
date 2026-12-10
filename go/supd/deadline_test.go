package main

import (
	"errors"
	"io"
	"net"
	"strings"
	"sync"
	"testing"
	"time"
)

// silentDaemon accepts every connection at sock and never writes a byte. It is
// the daemon #675 describes: a listener that takes the request and stalls.
func silentDaemon(t *testing.T, sock string) {
	t.Helper()
	listener, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen on %s: %v", sock, err)
	}
	t.Cleanup(func() { listener.Close() })
	var mu sync.Mutex
	var held []net.Conn
	t.Cleanup(func() {
		mu.Lock()
		defer mu.Unlock()
		for _, conn := range held {
			conn.Close()
		}
	})
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			mu.Lock()
			held = append(held, conn)
			mu.Unlock()
		}
	}()
}

// TestStatusTimeoutAgainstASilentDaemon is the issue's first acceptance: a
// status read against a daemon that accepts and never answers exits non-zero,
// names status and the deadline, and does so within the deadline.
func TestStatusTimeoutAgainstASilentDaemon(t *testing.T) {
	sb := newSandbox(t)
	silentDaemon(t, sb.sock)

	start := time.Now()
	_, errOut, code := sb.runWithin(readVerbDeadline+10*time.Second, "status")
	elapsed := time.Since(start)

	if code == 0 {
		t.Fatalf("status against a silent daemon: code=0, want non-zero (stderr=%s)", errOut)
	}
	if !strings.Contains(errOut, "status:") || !strings.Contains(errOut, "no answer within") {
		t.Fatalf("status stderr = %q, want status's own timeout sentence", errOut)
	}
	if elapsed > readVerbDeadline+3*time.Second {
		t.Fatalf("status exited after %s, want within the %s read deadline", elapsed, readVerbDeadline)
	}
}

// TestAHeaderOnlyClientIsDisconnected is the issue's second acceptance: a
// client that writes a header and then stalls is closed by the daemon's read
// deadline, and the daemon keeps serving everyone else.
func TestAHeaderOnlyClientIsDisconnected(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)

	conn, err := net.Dial("unix", sb.sock)
	if err != nil {
		t.Fatalf("dial %s: %v", sb.sock, err)
	}
	defer conn.Close()
	// supd/2 announces two arguments; only the header follows.
	if _, err := io.WriteString(conn, "supd/2 2\n"); err != nil {
		t.Fatalf("write the header: %v", err)
	}
	conn.SetReadDeadline(time.Now().Add(requestReadTimeout + 10*time.Second))

	start := time.Now()
	n, err := conn.Read(make([]byte, 8))
	elapsed := time.Since(start)

	if n != 0 || !errors.Is(err, io.EOF) {
		t.Fatalf("read = %d, %v; want the daemon to close the half-sent request", n, err)
	}
	if elapsed > requestReadTimeout+3*time.Second {
		t.Fatalf("the handler held the half-sent request for %s, want about %s", elapsed, requestReadTimeout)
	}
	if _, errOut, code := sb.run("status"); code != 0 {
		t.Fatalf("status after the disconnect: code=%d stderr=%s", code, errOut)
	}
}

// TestVerbDeadlinesArePerVerb locks the table #675 asks for: reads get the
// short deadline and the verbs that wait on the pane get the long one, so a
// send is not cut off before its composer wait can finish.
func TestVerbDeadlinesArePerVerb(t *testing.T) {
	if got := verbDeadline("status"); got != readVerbDeadline {
		t.Fatalf("status deadline = %s, want %s", got, readVerbDeadline)
	}
	for _, verb := range []string{"send", "start", "launch", "resume"} {
		if got := verbDeadline(verb); got != paneVerbDeadline {
			t.Fatalf("%s deadline = %s, want %s", verb, got, paneVerbDeadline)
		}
	}
	if paneVerbDeadline <= readVerbDeadline {
		t.Fatalf("pane deadline %s is not longer than the read deadline %s", paneVerbDeadline, readVerbDeadline)
	}
}
