package main

// A small WebSocket server (#593). The dashboard's terminal needs one duplex
// connection per browser, and this repository builds on the phone with no Go
// dependencies: the opening handshake and the frame codec are here rather than
// in a module. Only what a terminal uses is implemented — RFC 6455's upgrade,
// masked client frames, fragmentation, ping/pong and close.

import (
	"bufio"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

// webSocketGUID is the constant RFC 6455 hashes into Sec-WebSocket-Accept.
const webSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

// Opcodes. A terminal uses the two data opcodes and the three control ones.
const (
	wsContinuation = 0x0
	wsText         = 0x1
	wsBinary       = 0x2
	wsClose        = 0x8
	wsPing         = 0x9
	wsPong         = 0xa
)

// webSocketMax bounds a frame from the browser. A keystroke or a resize is a
// few bytes; a megabyte is not a terminal message, and reading one unbounded is
// how a page exhausts the daemon's memory.
const webSocketMax = 1 << 20

// webSocketWriteTimeout bounds one frame written to the page. A terminal is a
// stream, so it has no total deadline: each write is bounded on its own, and a
// browser that stopped reading is closed instead of pinning the handler (#675).
const webSocketWriteTimeout = 10 * time.Second

// webSocket is one upgraded connection. Reads are single-threaded (the
// terminal's read loop); writes are serialised because the pane's output and a
// pong can arrive on different goroutines.
type webSocket struct {
	conn net.Conn
	r    *bufio.Reader
	w    *bufio.Writer
	mu   sync.Mutex
	done bool
}

// upgradeWebSocket performs the handshake and takes the connection. It writes
// the failure itself and returns nil, so a handler only has to return.
func upgradeWebSocket(w http.ResponseWriter, r *http.Request) *webSocket {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return nil
	}
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") ||
		!headerHasToken(r.Header, "Connection", "upgrade") {
		http.Error(w, "websocket: this route is a WebSocket upgrade", http.StatusBadRequest)
		return nil
	}
	if r.Header.Get("Sec-WebSocket-Version") != "13" {
		w.Header().Set("Sec-WebSocket-Version", "13")
		http.Error(w, "websocket: version 13 required", http.StatusUpgradeRequired)
		return nil
	}
	key := strings.TrimSpace(r.Header.Get("Sec-WebSocket-Key"))
	if key == "" {
		http.Error(w, "websocket: Sec-WebSocket-Key is missing", http.StatusBadRequest)
		return nil
	}
	hijacker, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "websocket: the listener cannot hijack", http.StatusInternalServerError)
		return nil
	}
	conn, buf, err := hijacker.Hijack()
	if err != nil {
		// The response was already started by net/http; nothing to add.
		return nil
	}
	response := "HTTP/1.1 101 Switching Protocols\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Accept: " + webSocketAccept(key) + "\r\n\r\n"
	if _, err := buf.WriteString(response); err != nil {
		conn.Close()
		return nil
	}
	if err := buf.Flush(); err != nil {
		conn.Close()
		return nil
	}
	return &webSocket{conn: conn, r: buf.Reader, w: buf.Writer}
}

// webSocketAccept is the value RFC 6455 puts in Sec-WebSocket-Accept.
func webSocketAccept(key string) string {
	sum := sha1.Sum([]byte(key + webSocketGUID))
	return base64.StdEncoding.EncodeToString(sum[:])
}

// headerHasToken reports whether a comma-separated header carries TOKEN, which
// is how Connection: keep-alive, Upgrade has to be read.
func headerHasToken(h http.Header, name, token string) bool {
	for _, value := range h.Values(name) {
		for _, part := range strings.Split(value, ",") {
			if strings.EqualFold(strings.TrimSpace(part), token) {
				return true
			}
		}
	}
	return false
}

// read returns the next whole message. A control frame is answered here and
// never returned; a close ends the connection with io.EOF, which is the same
// answer a read on a closed pipe gives, so callers handle one case.
func (c *webSocket) read() (int, []byte, error) {
	var opcode int
	var payload []byte
	for {
		head := make([]byte, 2)
		if _, err := io.ReadFull(c.r, head); err != nil {
			return 0, nil, err
		}
		if head[0]&0x70 != 0 {
			return 0, nil, errors.New("websocket: reserved bits are set")
		}
		fin := head[0]&0x80 != 0
		op := int(head[0] & 0x0f)
		length := int64(head[1] & 0x7f)
		switch length {
		case 126:
			var b [2]byte
			if _, err := io.ReadFull(c.r, b[:]); err != nil {
				return 0, nil, err
			}
			length = int64(binary.BigEndian.Uint16(b[:]))
		case 127:
			var b [8]byte
			if _, err := io.ReadFull(c.r, b[:]); err != nil {
				return 0, nil, err
			}
			width := binary.BigEndian.Uint64(b[:])
			if width > webSocketMax {
				return 0, nil, errors.New("websocket: frame is too large")
			}
			length = int64(width)
		}
		if length < 0 || length > webSocketMax {
			return 0, nil, errors.New("websocket: frame is too large")
		}
		// A browser masks every frame it sends; an unmasked one is not a
		// browser, and accepting it would mean speaking two dialects.
		if head[1]&0x80 == 0 {
			return 0, nil, errors.New("websocket: client frame is not masked")
		}
		var mask [4]byte
		if _, err := io.ReadFull(c.r, mask[:]); err != nil {
			return 0, nil, err
		}
		body := make([]byte, length)
		if _, err := io.ReadFull(c.r, body); err != nil {
			return 0, nil, err
		}
		for i := range body {
			body[i] ^= mask[i%4]
		}
		if op >= wsClose {
			switch op {
			case wsPing:
				if err := c.write(wsPong, body); err != nil {
					return 0, nil, err
				}
			case wsClose:
				c.closeWith(1000)
				return 0, nil, io.EOF
			}
			// Pong and an unknown control frame are read and dropped.
			continue
		}
		if op == wsContinuation {
			if opcode == 0 {
				return 0, nil, errors.New("websocket: continuation without a message")
			}
			if len(payload)+len(body) > webSocketMax {
				return 0, nil, errors.New("websocket: message is too large")
			}
			payload = append(payload, body...)
		} else {
			if opcode != 0 {
				return 0, nil, errors.New("websocket: a new message before the last one ended")
			}
			opcode = op
			payload = body
		}
		if fin {
			return opcode, payload, nil
		}
	}
}

// write sends one message as a single frame. A finished connection drops it.
func (c *webSocket) write(op int, payload []byte) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.done {
		return io.ErrClosedPipe
	}
	return c.writeLocked(op, payload)
}

func (c *webSocket) writeLocked(op int, payload []byte) error {
	c.conn.SetWriteDeadline(time.Now().Add(webSocketWriteTimeout))
	var head []byte
	n := len(payload)
	switch {
	case n < 126:
		head = []byte{0x80 | byte(op), byte(n)}
	case n <= 0xffff:
		head = []byte{0x80 | byte(op), 126, byte(n >> 8), byte(n)}
	default:
		head = []byte{0x80 | byte(op), 127, 0, 0, 0, 0,
			byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}
	}
	if _, err := c.w.Write(head); err != nil {
		return err
	}
	if _, err := c.w.Write(payload); err != nil {
		return err
	}
	return c.w.Flush()
}

// closeWith sends a close frame and ends the connection. It is idempotent: the
// read side, the write side and the handler can all call it.
func (c *webSocket) closeWith(code uint16) {
	c.mu.Lock()
	if c.done {
		c.mu.Unlock()
		return
	}
	c.done = true
	body := []byte{byte(code >> 8), byte(code)}
	c.writeLocked(wsClose, body)
	c.mu.Unlock()
	c.conn.Close()
}

// close ends the connection with the normal-closure code.
func (c *webSocket) close() {
	c.closeWith(1000)
}

// closeNow drops the connection without a close frame, for a write that has
// already failed.
func (c *webSocket) closeNow() {
	c.mu.Lock()
	c.done = true
	c.mu.Unlock()
	c.conn.Close()
}
