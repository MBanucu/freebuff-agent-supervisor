package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type screenVerdict struct {
	name     string
	file     string
	state    paneState
	idle     bool
	busy     bool
	badge    string
	refusal  string
	kindOn   string // the sentence refusalKind is asked about; empty falls back to refusal
	kind     string
	model    string
	picker   bool
	selected string
}

// screenVerdicts is the one table that says what every screen predicate thinks
// about a captured screen (#744). Five predicates read the same pane text and
// disagree, and no test stated their verdicts side by side, so any merge of
// them would be unverifiable.
//
// The predicates are paneStateOf (send.go), paneIdle and paneBusy (wait.go),
// paneBadge (dashboard.go), refusalInPane (send.go), refusalKind (daemon.go),
// paneModel (sync.go) and pickerOpen / pickerSelectedName (model.go).
//
// This table pins today's verdicts, not the verdicts they should have. It
// changes no production code. The disagreements it records are:
//
//   - "Thinking" alone: paneStateOf reads stateBusy, because send.go knows the
//     word, but paneBusy reads false, because wait.go only knows "Add to the
//     current task" and "working...". paneBadge therefore answers "unknown"
//     for a screen that shows a turn in flight (busy-thinking-only.txt).
//   - "prompt_policy_refused", "driven by another agent" and "usage limit
//     reached": refusalInPane sees the refusal and send stops the session, but
//     refusalKind models none of them and names the sentence "unmodelled"
//     (released-refusal-prompt-policy.txt, -driven-by-another-agent.txt,
//     -usage.txt, refusal-bare-usage.txt).
//   - "session limit", "in use elsewhere" and "budget": refusalKind names
//     them, while refusalInPane does not see a refusal in the same sentence
//     (refusal-session-limit.txt, refusal-in-use-elsewhere.txt,
//     refusal-budget.txt). "concurrent-session limit", "scripted or automated"
//     and "hours limit" are the three sentences both tables agree on.
//   - notify.go compensates for the first disagreement by OR-ing paneBusy with
//     paneStateOf == stateBusy on an activity event (#679); a single screen
//     predicate would not need that.
//
// Two verdicts are surprising but true today, and are pinned rather than
// fixed: paneModel answers nothing on the released dialog (the dialog's box
// border is not a statusRow stop, so the joined block starts on the border and
// is rejected for carrying no " · "), and it answers the section heading
// "POWERFUL" on the picker's own capture (the help line sits below the status
// block, so the fallback walk crosses the box and reaches the heading).
//
// A refusal screen is neither a composer, an idle screen nor a busy screen:
// the state predicates answer stateUnknown and paneBadge answers "unknown", so
// the refusal itself is the only thing that stops the session.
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
		state: stateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "composer typing a message",
		file:  "composer-typing.txt",
		state: stateComposer,
		idle:  true,
		badge: "idle",
		model: "Solar Mini 4.5",
	},
	{
		name:  "busy turn",
		file:  "busy-working.txt",
		state: stateBusy,
		busy:  true,
		badge: "working",
		model: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "busy screen with only Thinking",
		file:  "busy-thinking-only.txt",
		state: stateBusy,
		badge: "unknown",
	},
	{
		name:  "released dialog",
		file:  "released.txt",
		state: stateReleased,
		badge: "unknown",
	},
	{
		name:    "released dialog quoting the concurrent-session limit",
		file:    "released-refusal-concurrent.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "concurrent-session limit: 1 live session",
		kind:    "concurrent",
	},
	{
		name:    "released dialog quoting prompt_policy_refused",
		file:    "released-refusal-prompt-policy.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "prompt_policy_refused: this prompt names another account",
		kind:    "unmodelled",
	},
	{
		name:    "released dialog quoting a session driven by another agent",
		file:    "released-refusal-driven-by-another-agent.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "This session is driven by another agent",
		kind:    "unmodelled",
	},
	{
		name:    "released dialog quoting scripted or automated",
		file:    "released-refusal-scripted.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "scripted or automated clients are not allowed",
		kind:    "scripted",
	},
	{
		name:    "released dialog quoting the hours limit",
		file:    "released-refusal-hours.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "hours limit reached: try again in 3h",
		kind:    "hours",
	},
	{
		name:    "released dialog quoting the usage limit",
		file:    "released-refusal-usage.txt",
		state:   stateReleased,
		badge:   "unknown",
		refusal: "usage limit reached: try again later",
		kind:    "unmodelled",
	},
	{
		name:    "refusal screen with no dialog",
		file:    "refusal-bare-usage.txt",
		state:   stateUnknown,
		badge:   "unknown",
		refusal: "usage limit reached: try again later",
		kind:    "unmodelled",
	},
	{
		name:   "budget sentence only refusalKind knows",
		file:   "refusal-budget.txt",
		state:  stateUnknown,
		badge:  "unknown",
		kindOn: "Your weekly budget is exhausted",
		kind:   "budget",
	},
	{
		name:   "in use elsewhere sentence only refusalKind knows",
		file:   "refusal-in-use-elsewhere.txt",
		state:  stateUnknown,
		badge:  "unknown",
		kindOn: "this account is in use elsewhere",
		kind:   "concurrent",
	},
	{
		name:   "session limit sentence only refusalKind knows",
		file:   "refusal-session-limit.txt",
		state:  stateUnknown,
		badge:  "unknown",
		kindOn: "session limit reached",
		kind:   "concurrent",
	},
	{
		name:     "model picker",
		file:     "picker.txt",
		state:    stateUnknown,
		badge:    "unknown",
		model:    "POWERFUL",
		picker:   true,
		selected: "DeepSeek V4.1 Flash Fast",
	},
	{
		name:  "status line wrapped inside the directory",
		file:  "status-wrapped-directory.txt",
		state: stateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Efficient",
	},
	{
		name:  "status line below a prose mention",
		file:  "status-prose-mention.txt",
		state: stateComposer,
		idle:  true,
		badge: "idle",
		model: "DeepSeek V4.1 Flash Efficient",
	},
}

// TestScreenVerdicts asks every predicate about every fixture and compares the
// answer with the table.
func TestScreenVerdicts(t *testing.T) {
	for _, want := range screenVerdicts {
		t.Run(want.name, func(t *testing.T) {
			text := readScreen(t, want.file)
			lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")

			if got := paneStateOf(text); got != want.state {
				t.Errorf("paneStateOf = %s, want %s", paneStateName(got), paneStateName(want.state))
			}
			if got := paneIdle(lines); got != want.idle {
				t.Errorf("paneIdle = %v, want %v", got, want.idle)
			}
			if got := paneBusy(lines); got != want.busy {
				t.Errorf("paneBusy = %v, want %v", got, want.busy)
			}
			if got := paneBadge(true, lines); got != want.badge {
				t.Errorf("paneBadge(true) = %q, want %q", got, want.badge)
			}
			if got := refusalInPane(text); got != want.refusal {
				t.Errorf("refusalInPane = %q, want %q", got, want.refusal)
			}
			kindOn := want.kindOn
			if kindOn == "" {
				kindOn = want.refusal
			}
			if kindOn != "" {
				if got := refusalKind(kindOn); got != want.kind {
					t.Errorf("refusalKind(%q) = %q, want %q", kindOn, got, want.kind)
				}
			}
			if got := paneModel(text); got != want.model {
				t.Errorf("paneModel = %q, want %q", got, want.model)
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

func paneStateName(state paneState) string {
	switch state {
	case stateComposer:
		return "stateComposer"
	case stateBusy:
		return "stateBusy"
	case stateReleased:
		return "stateReleased"
	}
	return "stateUnknown"
}
