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
// session draws.
type termFrame struct {
	Type string `json:"type"`
	Cols int    `json:"cols"`
	Rows int    `json:"rows"`
}

// serveDashboardTerminal upgrades one connection and attaches the session's
// tmux window to a pty this process owns.
func serveDashboardTerminal(w http.ResponseWriter, r *http.Request, opts options) {
	if opts.auth == "" {
		http.Error(w, "terminal is off: start the dashboard with --auth USER:PASS to allow input", http.StatusForbidden)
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
	if err := resizePTY(master, 80, 24); err == nil {
		ws.write(wsText, mustJSON(termFrame{Type: "size", Cols: 80, Rows: 24}))
	}
	cmd := exec.Command(tmux, "attach-session", "-t", tmuxName)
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
			if err := resizePTY(master, msg.Cols, msg.Rows); err != nil {
				continue
			}
			ws.write(wsText, mustJSON(termFrame{Type: "size", Cols: msg.Cols, Rows: msg.Rows}))
		}
	}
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
