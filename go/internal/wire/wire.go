// Package wire is the supervisor's one protocol definition: the request frame
// the client writes and the daemon reads, the answer frames both sides speak,
// and the JSON documents the daemon serves and every client decodes.
//
// A one-shot answer is O lines for stdout, X lines for stderr, one K frame and
// the R exit code. The K frame is `K <json>`: {"kind":"slot-limit","fields":
// {"session":"name"}}. Kind names why a verb answered non-zero and Fields
// carries data the caller would otherwise parse back out of a sentence; both
// are omitted when empty, and a parser that knows only O/X/R ignores the
// unknown K prefix. The sentence lines are unchanged.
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
// K is the typed result before R, H is a stream's header, P one pane event,
// and R the exit code that ends a one-shot answer.
const (
	O = 'O'
	X = 'X'
	K = 'K'
	R = 'R'
	H = 'H'
	P = 'P'
)

// Kind names why a verb answered non-zero, so a consumer can branch on the
// answer instead of on the words the daemon printed for a person. The zero
// Kind is a successful answer.
type Kind string

const (
	// KindSlotLimit is a start, launch, resume or adopt the vendor's
	// concurrent-session count refused.
	KindSlotLimit Kind = "slot-limit"
	// KindLaunchGap is a start, launch or resume held by the wave's spacing.
	KindLaunchGap Kind = "launch-gap"
	// KindUnknownSession is a name no row in the store answers for.
	KindUnknownSession Kind = "unknown-session"
	// KindNotLive is a session whose row exists but whose pane is gone or
	// whose composer is not taking a message.
	KindNotLive Kind = "not-live"
	// KindBadRequest is a request whose own arguments cannot be used.
	KindBadRequest Kind = "bad-request"
	// KindVendorRefusal is a sentence the client printed in its pane.
	KindVendorRefusal Kind = "vendor-refusal"
	// KindTimeout is a wait the client's pane did not answer in time.
	KindTimeout Kind = "timeout"
	// KindFailed is anything else that stopped a verb.
	KindFailed Kind = "failed"
)

// Result is one verb's answer: the exit code, the lines for the caller's
// stdout and stderr, the kind of a non-zero answer, and the data a caller
// would otherwise have to read back out of a sentence. The sentence lines are
// the CLI contract and stay unchanged whatever the Kind says.
type Result struct {
	Code   int
	Out    []string
	Err    []string
	Kind   Kind
	Fields map[string]string
}

// WithField returns the result carrying one named value, for a verb that
// answers with data the caller reads instead of parsing.
func (r Result) WithField(key, value string) Result {
	if r.Fields == nil {
		r.Fields = make(map[string]string, 1)
	}
	r.Fields[key] = value
	return r
}

// kindPayload is the K frame's JSON body. Fields is a flat map because the
// frame carries a verb's few named values, not a schema of its own.
type kindPayload struct {
	Kind   Kind              `json:"kind,omitempty"`
	Fields map[string]string `json:"fields,omitempty"`
}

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

// WriteKind writes the K frame that precedes R: the result's kind and fields
// as JSON. It writes an empty object for a successful answer, so every one-shot
// answer has the same frame order and a reader never has to guess whether to
// expect one.
func WriteKind(w io.Writer, result Result) error {
	return WriteEvent(w, K, kindPayload{Kind: result.Kind, Fields: result.Fields})
}

// ParseKind decodes a K frame's payload. An unknown or empty kind is reported
// as the zero Kind, so a newer daemon does not make an older client fail.
func ParseKind(text string) (Kind, map[string]string, error) {
	var payload kindPayload
	if err := json.Unmarshal([]byte(text), &payload); err != nil {
		return "", nil, err
	}
	return payload.Kind, payload.Fields, nil
}

// WriteEnd writes the exit code frame that ends a one-shot answer.
func WriteEnd(w io.Writer, code int) error {
	_, err := fmt.Fprintf(w, "%c %d\n", R, code)
	return err
}
