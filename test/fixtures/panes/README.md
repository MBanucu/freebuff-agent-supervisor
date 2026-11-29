# Lifecycle pane corpus

One capture per pane state the vendor can leave a live session in, for the
state machine in #255 and the issues under it. Each file is a 180x55 frame
trimmed to the pane's bottom (the same trimming policy as `testdata/panes/`),
preceded by a comment header:

```text
# state=<name>
# marker=<the line that recognises it>
# cleared=<the key or action that cleared it, or why none does>
# source=<where the frame came from>
```

The header is data for `pane_corpus_field`; the first non-`#` line starts the
pane, which `pane_corpus_fixture` returns unchanged. `pane_corpus` prints
`fixture=<name>` for every file, and `pane_corpus_check` asserts the capture is
non-empty, labelled with its state and clearing action, and still contains its
marker. `test/state-evidence.sh` runs both for the whole corpus, so a
truncated file cannot silently weaken a later classification test.

| Fixture | State | Marker | Cleared by |
| --- | --- | --- | --- |
| `working` | ordinary working | `working...` | no key; the turn ends and the composer returns |
| `idle` | ordinary idle at the composer | `Enter a coding task` | type a brief, then Enter starts the turn |
| `released-retry` | released mid-run | `Your free session ended, so the agent stopped here.` | one Enter re-admits a free session; a message then resumes the turn |
| `released-model` | released with a chooser | `This session was released. Choose a model to start a new session.` | Enter (retry); Esc returns to the draft |
| `released-before-start` | released between submit and turn start | `Your session ended before this request started.` | re-send the message; the first send was lost |
| `hours-refused` | hours refusal | `Not enough hours for DeepSeek V4.1 Flash Efficient: an hour on it takes 1 hour.` | no key here; change the model (Enter opens the picker, Esc returns to the draft) |
| `queueing` | capacity queue | `Beam 1.0 is busy — you're #453 in the queue (about 300s)…` | no key here; the row is a state to leave by changing model (#266) |
| `picker` | model picker open | `↑↓ choose model · Tab reasoning · Enter select · Esc cancel` | arrow keys navigate, Enter selects the marked model, Esc cancels |
| `concurrent-refused` | concurrent-session overlay | `Your concurrent-session limit across CLI and Desktop is reached.` | Enter takes over a live session; Esc returns to the draft |

## Provenance and redaction

The overlay sentences are the ones observed on this phone on 2026-11-29 and
recorded in #255 (the released, before-start, hours and queue lines), #267
(the queue line, its `• Thinking` line and its 180-column wrapping) and #177
(the chooser frame). The composer box, status line and footer are the 0.2.38
180x55 frame read from a live pane; the column positions are left as drawn.
Paths are `/tmp/x/proj`, the chat title is a task name, and no prompt, home
path, token, account identifier or conversation text is included.

Where a state was only recorded as its overlay lines, the frame is those lines
plus the chrome that surrounded them; it is not a fresh capture of an account
event. Capturing one would mean driving an authenticated session, which the
deviceless suite must never do. `testdata/panes/` stays the place for captures
that no rule claims (`unknown`); this directory is the named vocabulary used by
the classifier. When the TUI changes, replace the affected frame and say which
release it came from in its `source=` header.
