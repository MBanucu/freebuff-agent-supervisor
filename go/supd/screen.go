package main

import "strings"

// Reading the client's screen (#745). One pane capture answers one question:
// what is the client showing, and did it refuse anything? Every consumer —
// send, wait, notify, the model picker and the dashboard badge — reads the
// same verdict instead of reimplementing the markers it knows.
//
// The precedence is fixed: a released dialog wins over everything, a vendor
// refusal is next, then a turn in flight, then the at-rest composer, and
// anything else is unknown. Only the last paneTail lines are read, never the
// whole scrollback: a composer or dialog from an earlier screen must not
// decide what the client is showing now (#665).

// PaneState is what the bottom of the pane shows.
type PaneState int

const (
	StateUnknown PaneState = iota
	StateComposer
	StateBusy
	StateReleased
)

// Screen is one verdict over one capture. Refusal and RefusalKind are filled
// whenever the capture quotes a vendor refusal, including on a released
// dialog. Model is the status line's model, or nothing when the pane is not
// drawing one.
type Screen struct {
	State       PaneState
	Refusal     string
	RefusalKind string
	Model       string
}

// releasedScreenMarkers are the lines the client draws when it has released
// the session.
var releasedScreenMarkers = []string{
	"This session was released",
	"Choose a model to start a new session",
	"Enter: retry",
}

// refusalScreenMarker is one vendor refusal sentence and the kind it names.
type refusalScreenMarker struct {
	text string
	kind string
}

// concurrentSessionRefusal is the sentence the daemon derives from a full slot
// count; the ledger's copy is the one `stop` clears when a slot frees.
const concurrentSessionRefusal = "concurrent-session limit"

// refusalScreenMarkers are the sentences that stop a session. They are matched
// case-insensitively within one line, and the whole line becomes the sentence.
var refusalScreenMarkers = []refusalScreenMarker{
	{text: concurrentSessionRefusal, kind: "concurrent-session"},
	{text: "prompt_policy_refused", kind: "prompt-policy"},
	{text: "driven by another agent", kind: "driven-by-another-agent"},
	{text: "scripted or automated", kind: "scripted"},
	{text: "hours limit", kind: "hours-limit"},
	{text: "usage limit reached", kind: "usage-limit"},
}

// busyScreenMarkers are the composer and status-line shapes of a turn in
// flight. "Thinking" alone is enough: the client draws it before the composer
// changes.
var busyScreenMarkers = []string{
	"Add to the current task",
	"working...",
	"Thinking",
}

// composerScreenMarkers are the client's at-rest input prompt.
var composerScreenMarkers = []string{
	"Enter a coding task",
	"Type your message",
}

// ReadScreen classifies one pane capture. A released dialog is read first and
// keeps its refusal, if any; a bare refusal is neither composer nor busy, so
// it reads unknown.
func ReadScreen(text string) Screen {
	lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
	tail := lastLines(lines, paneTail)
	joined := strings.Join(tail, "\n")

	screen := Screen{State: StateUnknown, Model: paneModel(text)}
	screen.Refusal, screen.RefusalKind = refusalInScreen(tail)
	for _, marker := range releasedScreenMarkers {
		if strings.Contains(joined, marker) {
			screen.State = StateReleased
			return screen
		}
	}
	if screen.Refusal != "" {
		return screen
	}
	for _, marker := range busyScreenMarkers {
		if strings.Contains(joined, marker) {
			screen.State = StateBusy
			return screen
		}
	}
	for _, marker := range composerScreenMarkers {
		if strings.Contains(joined, marker) {
			screen.State = StateComposer
			return screen
		}
	}
	return screen
}

// refusalInScreen answers the first refusal sentence in the tail and its kind.
func refusalInScreen(tail []string) (string, string) {
	for _, line := range tail {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			continue
		}
		lower := strings.ToLower(trimmed)
		for _, marker := range refusalScreenMarkers {
			if strings.Contains(lower, marker.text) {
				return trimmed, marker.kind
			}
		}
	}
	return "", ""
}

// paneModel reads the client's model off its status line. The line is
// `MODEL[ • reasoning] · dir · /model to change · Chat: …`; the reasoning
// effort is not part of the model, and a line without the marker is not the
// status line.
func paneModel(text string) string {
	lines := strings.Split(text, "\n")
	// The client draws its help line under the status block, so that line is
	// where a status block ends. Anchoring on it keeps a chat transcript that
	// merely mentions `/model to change` from being read as a status line
	// (#685); the block is then joined and parsed as one row, so a wrapped
	// directory is not mistaken for a model either (#681).
	for i := len(lines) - 1; i >= 0; i-- {
		if !strings.Contains(lines[i], "← for history") {
			continue
		}
		if model := statusBlock(lines, i-1); model != "" {
			return model
		}
	}
	// A pane without the help line — a fake, or a client that scrolled it
	// away — still answers from the marker row and the rows directly above it.
	for i, line := range lines {
		if strings.Contains(line, "/model to change") {
			if model := statusBlock(lines, i); model != "" {
				return model
			}
		}
	}
	return ""
}

// statusBlock reads the wrapped status line that ends at row END. The model
// row and the directory rows above it are joined in order; a row that is not
// part of the block (a border, the composer, prose) ends the walk, and so does
// the row cap, which keeps a transcript from being joined above a status line
// that really is there.
func statusBlock(lines []string, end int) string {
	if end < 0 || end >= len(lines) || !strings.Contains(lines[end], "/model to change") {
		return ""
	}
	first := end
	for first > 0 && end-first < statusBlockRows && statusRow(lines[first-1]) {
		first--
	}
	block := make([]string, 0, end-first+1)
	for _, row := range lines[first : end+1] {
		block = append(block, strings.TrimSpace(row))
	}
	// The first row of a status block is the model row, and that row always
	// carries the ` · ` that starts its directory. A block that begins without
	// it is prose that happened to mention the marker, not a status line.
	if !strings.Contains(block[0], " · ") {
		return ""
	}
	return statusModel(strings.Join(block, " "))
}

// statusBlockRows bounds the walk above the `/model to change` marker: the
// model row and at most a couple of directory rows sit there.
const statusBlockRows = 4

// statusRow reports whether a row is part of the wrapped status block rather
// than its boundary: the composer, a border, the help line or a blank row.
func statusRow(line string) bool {
	row := strings.TrimSpace(line)
	if row == "" {
		return false
	}
	for _, stop := range []string{
		"╭", "╰", "│", "▄", "▀", "█", "▍",
		"Enter a coding task", "/ for commands", "← for history",
	} {
		if strings.Contains(row, stop) {
			return false
		}
	}
	return true
}

// statusModel is the model field of one status line, or nothing when the line
// is the rest of a wrapped one. The reasoning effort after `•` is not part of
// the model.
func statusModel(line string) string {
	head, _, _ := strings.Cut(line, " · ")
	head, _, _ = strings.Cut(head, " • ")
	head = strings.TrimSpace(head)
	if head == "" || strings.HasPrefix(head, "/model") || strings.Contains(head, "Chat:") {
		return ""
	}
	return head
}
