// Package wire is the supervisor's one protocol definition: the request frame
// the client writes and the daemon reads, the answer frames both sides speak,
// and the JSON documents the daemon serves and every client decodes.
//
// It has no third-party dependency and no behaviour of its own: a verb body,
// the daemon and the dashboard stay in the supd command, and this package only
// names the bytes they exchange.
package wire

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// Version is the framed request the client writes: a header, then each
// argument's byte count and exactly that many bytes. Length-prefixing is what
// makes newlines, tabs and quotes data instead of framing.
const Version = "supd/2"

// VersionLegacy is the one line per argument frame the daemon still accepts.
const VersionLegacy = "supd/1"

// The answer frames. O and X carry a line for the caller's stdout and stderr,
// H is a stream's header, P one pane event, and R the exit code that ends a
// one-shot answer.
const (
	O = 'O'
	X = 'X'
	R = 'R'
	H = 'H'
	P = 'P'
)

const (
	// maxArgs bounds one request's argument count.
	maxArgs = 64
	// maxArgLen bounds one length-prefixed argument. It matches the client's
	// scanner buffer, so a frame the daemon reads is one the client can write.
	maxArgLen = 1 << 20
)

// ErrMalformed reports a frame that cannot be read as a request: an unknown
// header, a count out of range, or a length out of range. A frame that ends
// before its last byte returns the underlying I/O error instead, so a peer
// that disconnects mid-frame is not answered.
var ErrMalformed = errors.New("malformed request frame")

// Request is one verb invocation: the verb's name and its arguments in order.
type Request struct {
	Verb string
	Args []string
}

// ReadRequest reads one request: Version's length-prefixed arguments or
// VersionLegacy's one line per argument.
func ReadRequest(reader *bufio.Reader) (Request, error) {
	head, err := reader.ReadString('\n')
	if err != nil {
		return Request{}, err
	}
	fields := strings.Fields(strings.TrimSuffix(head, "\n"))
	if len(fields) != 2 || (fields[0] != Version && fields[0] != VersionLegacy) {
		return Request{}, ErrMalformed
	}
	n, err := strconv.Atoi(fields[1])
	if err != nil || n < 1 || n > maxArgs {
		return Request{}, ErrMalformed
	}
	args := make([]string, n)
	for i := range args {
		if fields[0] == Version {
			size, err := reader.ReadString('\n')
			if err != nil {
				return Request{}, err
			}
			length, err := strconv.Atoi(strings.TrimSuffix(size, "\n"))
			if err != nil || length < 0 || length > maxArgLen {
				return Request{}, ErrMalformed
			}
			buf := make([]byte, length)
			if _, err := io.ReadFull(reader, buf); err != nil {
				return Request{}, err
			}
			args[i] = string(buf)
			continue
		}
		line, err := reader.ReadString('\n')
		if err != nil {
			return Request{}, err
		}
		args[i] = strings.TrimSuffix(line, "\n")
	}
	return Request{Verb: args[0], Args: args[1:]}, nil
}

// WriteRequest writes one Version request.
func WriteRequest(w io.Writer, req Request) error {
	args := make([]string, 0, len(req.Args)+1)
	args = append(args, req.Verb)
	args = append(args, req.Args...)
	if _, err := fmt.Fprintf(w, "%s %d\n", Version, len(args)); err != nil {
		return err
	}
	for _, arg := range args {
		if _, err := fmt.Fprintf(w, "%d\n", len(arg)); err != nil {
			return err
		}
		if _, err := io.WriteString(w, arg); err != nil {
			return err
		}
	}
	return nil
}

// WriteLine writes one line frame: the kind, a space, the text and a newline.
func WriteLine(w io.Writer, kind byte, text string) error {
	_, err := fmt.Fprintf(w, "%c %s\n", kind, text)
	return err
}

// WriteEvent writes one frame whose payload is value's JSON.
func WriteEvent(w io.Writer, kind byte, value any) error {
	body, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return WriteLine(w, kind, string(body))
}

// WriteEnd writes the exit code frame that ends a one-shot answer.
func WriteEnd(w io.Writer, code int) error {
	_, err := fmt.Fprintf(w, "%c %d\n", R, code)
	return err
}
