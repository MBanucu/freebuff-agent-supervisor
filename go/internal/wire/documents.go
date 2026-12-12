package wire

import "time"

// Session is the row both readers see: a name, the directory it runs in, the
// model it was started with and the last state the daemon recorded. A session
// is exactly those fields (#600). The human-readable line stays in the supd
// command, which owns that output format.
type Session struct {
	Name   string `json:"name"`
	Dir    string `json:"dir,omitempty"`
	Model  string `json:"model,omitempty"`
	Tmux   string `json:"tmux"`
	Live   bool   `json:"live"`
	State  string `json:"state"`
	Age    *int64 `json:"age"`
	Reason string `json:"reason"`
	// Archived marks a row whose session is over (#647). It is kept for its
	// directory and its recording, not listed as a session; Cast is the
	// recording that makes it replayable, relative to the root.
	Archived bool   `json:"archived,omitempty"`
	Cast     string `json:"cast,omitempty"`
	// Starting marks a launch in flight: the row is a reservation holding a
	// name and a slot, and its pane may not exist yet (#670).
	Starting bool `json:"starting,omitempty"`
}

// SessionsDoc is the answer to `sessions --json`.
type SessionsDoc struct {
	Count    int       `json:"count"`
	Sessions []Session `json:"sessions"`
}

// Slots is the vendor's concurrent-session count: used, free when the limit is
// known, and the configured maximum.
type Slots struct {
	Used int  `json:"used"`
	Free *int `json:"free"`
	Max  int  `json:"max"`
}

// Refusal is the last start, resume or adopt the slot count refused.
type Refusal struct {
	Session  string `json:"session"`
	Sentence string `json:"sentence"`
	At       string `json:"at"`
}

// Launch is the next launch the daemon's spacing allows.
type Launch struct {
	At      string `json:"at"`
	Seconds int64  `json:"seconds"`
}

// Status is one object for the whole machine: the daemon, one row per session,
// the slots the vendor counts, the last refusal and the wave's next allowed
// launch. A read that had to shell out per session would not answer this in one
// object at any number of sessions.
type Status struct {
	PID           int       `json:"pid"`
	ArchivedCount int       `json:"archived_count"`
	Uptime        int64     `json:"uptime"`
	Socket        string    `json:"socket"`
	HTTP          string    `json:"http,omitempty"`
	Store         string    `json:"store"`
	Count         int       `json:"count"`
	Slots         Slots     `json:"slots"`
	Sessions      []Session `json:"sessions"`
	Archived      []Session `json:"archived"`
	Refusal       *Refusal  `json:"refusal"`
	NextLaunch    *Launch   `json:"next_launch"`
	// Suggested is the codename a start that names nothing would take, so a
	// client can offer it as the prefill (#653).
	Suggested string `json:"suggested"`
}

// JournalEvent is one transition the journal recorded (#581). The cursor only
// grows, so a reader asks for what it has not seen.
type JournalEvent struct {
	Cursor  int64  `json:"cursor"`
	At      string `json:"at"`
	Session string `json:"session"`
	From    string `json:"from,omitempty"`
	To      string `json:"to"`
	Reason  string `json:"reason,omitempty"`
}

// EventsDoc is the answer to `GET /events` and `subscribe --json`'s replay.
type EventsDoc struct {
	Cursor int64          `json:"cursor"`
	Events []JournalEvent `json:"events"`
}

// PaneEvent is one transition the watcher saw for a pane. The JSON tags are the
// `watch` stream's `P` frame (#622): the session is the tmux name, `fb-NAME`.
type PaneEvent struct {
	Session string `json:"session"`
	// Kind is "activity" when the pane drew new text and "silence" when its
	// text has not changed for the watched interval.
	Kind string    `json:"kind"`
	At   time.Time `json:"at"`
}
