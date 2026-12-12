package main

import (
	"os"
	"path/filepath"
	"testing"
)

type screenVerdict struct {
	name     string
	file     string
	state    PaneState
	idle     bool
	busy     bool
	badge    string
	refusal  string
	model    string
	picker   bool
	selected string
}

// screenVerdicts is the one table that says what the screen classifier thinks
// about a captured screen (#744, #745). It used to pin five independent
// predicates side by side; now every row is one ReadScreen verdict, with idle
// and busy derived from State and badge from paneBadge.
//
// The one verdict the merge intentionally changed is "busy screen with only
// Thinking": paneStateOf read stateBusy, paneBusy read false, and paneBadge
// answered "unknown". One classifier reads the same screen as StateBusy, so
// the busy flag and the badge follow the state (#745).
//
// Two verdicts are surprising but true today, and are pinned rather than
// fixed: paneModel answers nothing on the released dialog (the dialog's box
// border is not a statusRow stop, so the joined block starts on the border and
// is rejected for carrying no " · "), and it answers the section heading
// "POWERFUL" on the picker's own capture (the help line sits below the status
// block, so the fallback walk crosses the box and reaches the heading).
//
// A refusal screen is neither a composer, an idle screen nor a busy screen:
// ReadScreen answers StateUnknown, so the refusal itself is the only thing
// that stops the session. A released dialog that quotes a refusal keeps
// StateReleased and carries the sentence.
//
// The screens under testdata/screens are small, verbatim-shaped captures: the
// composer, busy and released screens from the fake client in
// roundtrip_test.go, the release dialog and status line from
// testdata/agent-603-released.txt, the picker from testdata/model-picker.txt,
// and the #681 / #685 status-line shapes pinned in sync_test.go.
var screenVerdicts = []screenVerdict{
	{
		name:  "composer",
		file:  "composer.txt",
		state: StateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "composer typing a message",
		file:  "composer-typing.txt",
		state: StateComposer,
		idle:  true,
		badge: "idle",
		model: "Solar Mini 4.5",
	},
	{
		name:  "busy turn",
		file:  "busy-working.txt",
		state: StateBusy,
		busy:  true,
		badge: "working",
		model: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "busy screen with only Thinking",
		file:  "busy-thinking-only.txt",
		state: StateBusy,
		busy:  true,
		badge: "working",
	},
	{
		name:  "released dialog",
		file:  "released.txt",
		state: StateReleased,
		badge: "unknown",
	},
	{
		name:    "released dialog quoting the concurrent-session limit",
		file:    "released-refusal-concurrent.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "concurrent-session limit: 1 live session",
	},
	{
		name:    "released dialog quoting prompt_policy_refused",
		file:    "released-refusal-prompt-policy.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "prompt_policy_refused: this prompt names another account",
	},
	{
		name:    "released dialog quoting a session driven by another agent",
		file:    "released-refusal-driven-by-another-agent.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "This session is driven by another agent",
	},
	{
		name:    "released dialog quoting scripted or automated",
		file:    "released-refusal-scripted.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "scripted or automated clients are not allowed",
	},
	{
		name:    "released dialog quoting the hours limit",
		file:    "released-refusal-hours.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "hours limit reached: try again in 3h",
	},
	{
		name:    "released dialog quoting the usage limit",
		file:    "released-refusal-usage.txt",
		state:   StateReleased,
		badge:   "unknown",
		refusal: "usage limit reached: try again later",
	},
	{
		name:    "refusal screen with no dialog",
		file:    "refusal-bare-usage.txt",
		state:   StateUnknown,
		badge:   "unknown",
		refusal: "usage limit reached: try again later",
	},
	{
		name:  "budget sentence",
		file:  "refusal-budget.txt",
		state: StateUnknown,
		badge: "unknown",
	},
	{
		name:  "in use elsewhere sentence",
		file:  "refusal-in-use-elsewhere.txt",
		state: StateUnknown,
		badge: "unknown",
	},
	{
		name:  "session limit sentence",
		file:  "refusal-session-limit.txt",
		state: StateUnknown,
		badge: "unknown",
	},
	{
		name:     "model picker",
		file:     "picker.txt",
		state:    StateUnknown,
		badge:    "unknown",
		model:    "POWERFUL",
		picker:   true,
		selected: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "status line wrapped inside the directory",
		file:  "status-wrapped-directory.txt",
		state: StateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Efficient",
	},
	{
		name:  "status line below a prose mention",
		file:  "status-prose-mention.txt",
		state: StateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Efficient",
	},
}

// TestScreenVerdicts asks ReadScreen about every fixture and compares the
// answer with the table.
func TestScreenVerdicts(t *testing.T) {
	for _, want := range screenVerdicts {
		t.Run(want.name, func(t *testing.T) {
			text := readScreen(t, want.file)
			screen := ReadScreen(text)

			if screen.State != want.state {
				t.Errorf("ReadScreen.State = %s, want %s", paneStateName(screen.State), paneStateName(want.state))
			}
			if got := screen.State == StateComposer; got != want.idle {
				t.Errorf("idle = %v, want %v", got, want.idle)
			}
			if got := screen.State == StateBusy; got != want.busy {
				t.Errorf("busy = %v, want %v", got, want.busy)
			}
			if got := paneBadge(screen.State); got != want.badge {
				t.Errorf("paneBadge = %q, want %q", got, want.badge)
			}
			if screen.Refusal != want.refusal {
				t.Errorf("Refusal = %q, want %q", screen.Refusal, want.refusal)
			}
			if screen.Model != want.model {
				t.Errorf("Model = %q, want %q", screen.Model, want.model)
			}
			if got := pickerOpen(text); got != want.picker {
				t.Errorf("pickerOpen = %v, want %v", got, want.picker)
			}
			if got := pickerSelectedName(text); got != want.selected {
				t.Errorf("pickerSelectedName = %q, want %q", got, want.selected)
			}
		})
	}
}

// TestEveryScreenHasAVerdict keeps the table complete: a fixture nobody lists
// would pin nothing.
func TestEveryScreenHasAVerdict(t *testing.T) {
	entries, err := os.ReadDir(filepath.Join("testdata", "screens"))
	if err != nil {
		t.Fatal(err)
	}
	listed := map[string]bool{}
	for _, verdict := range screenVerdicts {
		listed[verdict.file] = true
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		if !listed[entry.Name()] {
			t.Errorf("testdata/screens/%s has no verdict in the table", entry.Name())
		}
	}
}

func readScreen(t *testing.T, name string) string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("testdata", "screens", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func paneStateName(state PaneState) string {
	switch state {
	case StateComposer:
		return "StateComposer"
	case StateBusy:
		return "StateBusy"
	case StateReleased:
		return "StateReleased"
	}
	return "StateUnknown"
}
