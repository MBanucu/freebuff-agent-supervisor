package main

// The dashboard's terminal (#593). A session is a tmux window, so the browser
// attaches to it the way a terminal would: the route hands the page a pty and
// runs `tmux attach-session` in it, then copies bytes both ways. Nothing is
// captured and nothing is polled — the pty is the connection, and it ends when
// the page closes it.

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

// termMessage is one message from the page. The protocol is JSON in both
// directions because a keystroke can be any byte: `data` carries what the
// terminal typed and `resize` carries its new size.
type termMessage struct {
	Type string `json:"type"`
	Data string `json:"data"`
	Cols int    `json:"cols"`
	Rows int    `json:"rows"`
}

// termFrame is what the page receives besides the pane's own bytes: the size
// the pty really took, so a browser whose fit was clamped still draws what the
// session draws. Fixed marks the size the tmux window already has, which is the
// one a client that ignores its own size draws at (#636).
type termFrame struct {
	Type  string `json:"type"`
	Cols  int    `json:"cols"`
	Rows  int    `json:"rows"`
	Fixed bool   `json:"fixed,omitempty"`
}

// serveDashboardTerminal upgrades one connection and attaches the session's
// tmux window to a pty this process owns.
func serveDashboardTerminal(w http.ResponseWriter, r *http.Request, opts options) {
	if opts.auth == "" {
		http.Error(w, "terminal is off: start the dashboard with --auth-file FILE or "+dashboardAuthEnv+" to allow input", http.StatusForbidden)
		return
	}
	// A terminal types into a live session, so only the page itself may open
	// one (#674): a WebSocket upgrade from a foreign Origin, or with a Host
	// this machine does not answer to, is refused before any pty exists.
	if reason := dashboardForeignOrigin(r); reason != "" {
		refuseDashboardRequest(w, r, reason)
		return
	}
	name := strings.TrimSpace(r.URL.Query().Get("session"))
	if name == "" || strings.ContainsAny(name, "/ \\") || strings.HasPrefix(name, "-") {
		http.Error(w, "terminal: a session name is required", http.StatusBadRequest)
		return
	}
	tmux := tmuxBin()
	if tmux == "" {
		http.Error(w, "terminal: no tmux found (set FREEBUFF_TMUX)", http.StatusInternalServerError)
		return
	}
	tmuxName := "fb-" + name
	if err := exec.Command(tmux, "has-session", "-t", tmuxName).Run(); err != nil {
		http.Error(w, "terminal: no session named "+name, http.StatusNotFound)
		return
	}
	// keepSize is the reader's choice (#636): tmux takes an attaching client's
	// size as the window's, which re-wraps the session under everyone else.
	// `-f ignore-size` leaves the window alone, and the page then draws at the
	// size the session already has instead of fitting its own.
	keepSize := r.URL.Query().Get("size") == "keep"
	ws := upgradeWebSocket(w, r)
	if ws == nil {
		return
	}
	master, slave, err := openPTY()
	if err != nil {
		// The upgrade already happened, so the sentence travels in a close
		// frame's place: the page shows the terminal as closed.
		ws.closeWith(1011)
		return
	}
	defer master.Close()
	// A size has to exist before the attach: tmux reads the terminal's size
	// as soon as it starts, and the page sends its own within a frame.
	cols, rows := 80, 24
	fixed := false
	if keepSize {
		if haveCols, haveRows, ok := tmuxWindowSize(tmux, tmuxName); ok {
			cols, rows, fixed = haveCols, haveRows, true
		}
	}
	if err := resizePTY(master, cols, rows); err == nil {
		ws.write(wsText, mustJSON(termFrame{Type: "size", Cols: cols, Rows: rows, Fixed: fixed}))
	}
	args := []string{"attach-session"}
	if keepSize {
		args = append(args, "-f", "ignore-size")
	}
	args = append(args, "-t", tmuxName)
	cmd := exec.Command(tmux, args...)
	cmd.Stdin = slave
	cmd.Stdout = slave
	cmd.Stderr = slave
	cmd.Env = append(os.Environ(), "TERM=xterm-256color")
	// A controlling terminal is what makes the attached client behave like a
	// terminal: without it tmux's own key handling and resize signals are the
	// ones of a pipe.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	if err := cmd.Start(); err != nil {
		slave.Close()
		ws.closeWith(1011)
		return
	}
	// The child holds the slave now; this end of it is what closes the pty
	// when the child exits.
	slave.Close()

	var once sync.Once
	stop := func() {
		once.Do(func() {
			if cmd.Process != nil {
				cmd.Process.Kill()
			}
			cmd.Wait()
		})
	}
	defer stop()

	// Pane to page. The reader is the only writer of the page's bytes; a
	// closed connection ends it.
	go func() {
		buf := make([]byte, 32*1024)
		for {
			n, err := master.Read(buf)
			if n > 0 {
				if err := ws.write(wsBinary, buf[:n]); err != nil {
					ws.closeNow()
					return
				}
			}
			if err != nil {
				ws.close()
				return
			}
		}
	}()

	// Page to pane.
	for {
		op, data, err := ws.read()
		if err != nil {
			stop()
			return
		}
		if op != wsText && op != wsBinary {
			continue
		}
		var msg termMessage
		if err := json.Unmarshal(data, &msg); err != nil {
			continue
		}
		switch msg.Type {
		case "data":
			if msg.Data == "" {
				continue
			}
			if _, err := master.Write([]byte(msg.Data)); err != nil {
				stop()
				return
			}
		case "resize":
			if keepSize {
				// The window's size is not the browser's to set here (#636).
				continue
			}
			if err := resizePTY(master, msg.Cols, msg.Rows); err != nil {
				continue
			}
			ws.write(wsText, mustJSON(termFrame{Type: "size", Cols: msg.Cols, Rows: msg.Rows}))
		}
	}
}

// tmuxWindowSize reads the size the window already has, which is what a client
// that ignores its own size draws at (#636). A session mid-resize or a tmux
// without the format answers nothing, and the terminal falls back to its own.
func tmuxWindowSize(tmux, tmuxName string) (cols, rows int, ok bool) {
	out, err := exec.Command(tmux, "display-message", "-p", "-t", tmuxName,
		"#{window_width}x#{window_height}x#{status}").Output()
	if err != nil {
		return 0, 0, false
	}
	parts := strings.Split(strings.TrimSpace(string(out)), "x")
	if len(parts) != 3 {
		return 0, 0, false
	}
	cols, errCols := strconv.Atoi(parts[0])
	height, errRows := strconv.Atoi(parts[1])
	if errCols != nil || errRows != nil || cols <= 0 || height <= 0 {
		return 0, 0, false
	}
	// window_height is the content rows; a terminal's rows are those plus the
	// status line it draws. Handing the content height back as the terminal's
	// own loses a row on every attach (#636).
	rows = height
	if parts[2] == "on" {
		rows++
	}
	return cols, rows, true
}

// errNoPTY is what a build without a pty implementation answers. The dashboard
// still serves; only the terminal route is missing.
var errNoPTY = errors.New("the browser terminal needs a Linux pty (this build is not linux)")

// mustJSON renders one control frame. The value is this process's own struct,
// so a failure cannot be a caller's input and is not worth a branch.
func mustJSON(v any) []byte {
	data, err := json.Marshal(v)
	if err != nil {
		return []byte(`{}`)
	}
	return data
}
