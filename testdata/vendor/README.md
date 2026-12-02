# The model's fixture corpus

One captured artifact per state the vendor's model names (#483), plus the
second shape where a rule's precedence is what decides the frame (#491), so a
state can be checked without a Freebuff account, a live pane, the network or a
token.
[`src/15-model.sh`](../../src/15-model.sh) is the table;
[`test/vendor-model.sh`](../../test/vendor-model.sh) feeds every file here to
the tool and compares the answer with the file's own first line, and
[`docs/vendor-model.md`](../../docs/vendor-model.md) is the same table for a
human. The corpus is the measurement of the table, never the authority: a row
is not changed to fit a capture.

## The files

| Fixture | Proves | Fed as |
| --- | --- | --- |
| `working.pane` | a turn in flight: the busy marker | pane |
| `idle.pane` | the resting composer: the last turn finished | pane |
| `queueing.pane` | the capacity queue, with its model, position and ETA | pane |
| `released.pane` | the released-session overlay and its retry key | pane |
| `picker.pane` | the model picker frame: navigation keys only | pane |
| `refused.pane` | the `scripted` refusal sentence: `refused`, one strike | pane |
| `refused-automated-loop.pane` | the `automated-loop` sentence: `refused`, no strike | pane |
| `refused-driven-by-agent.pane` | the `driven-by-agent` sentence, which says it was not counted as a strike | pane |
| `refused-driven-by-agent-struck.pane` | the same sentence ending `It counts as strike 1 today`: the cost is the sentence's, not the row's (#522) | pane |
| `refused-hours.pane` | the `hours` overlay: `refused`, no strike | pane |
| `unknown.pane` | a sentence in the refusal envelope no row models | pane |
| `refused-unmodelled-resting.pane` | the same sentence above the resting prompt: still `unknown` | pane |
| `missing.pane` | no pane at all: the tmux inventory is the evidence | pane |
| `done.result` | a completed run, with its CI verdict | `.agent-result` |
| `blocked.result` | a run the agent blocked | `.agent-result` |
| `failed.result` | a run that failed | `.agent-result` |
| `stopped.log` | the watcher's stop, reason in the log | `.supervisor.log` |
| `stalled.log` | the same idle stop with the work uncommitted | `.supervisor.log` |
| `account.json` | the account's own answer: free, paid and daily models, and an exhausted daily budget | fake `curl` |

The account answer is the second half of the same machine (`MODEL_ACCOUNT_STATES`
in the table): it is not a session state, so it carries no `state=`.

## The header

The first line is the expectation, so the capture carries its own verdict:

```text
# expect: state=refused strike=1 kind=scripted
```

`state=` is the model's word for the capture. The keys beside it are what the
capture can also prove:

- `strike=` and `kind=` — the refusal row's strike cost and kind, measured
  through the launch that records the refusal, not read back off the sentence;
- `reason=` — the reason an `unknown` gives (`refusal-unmodelled`);
- `position=` — the place the pane's queue line names;
- `checks=` — the CI verdict a completed result carries (`pass`, `fail`,
  `pending`);
- `hours=`, `models=`, `free=`, `daily=` — what the account's answer parses
  into;
- `dirty=yes` — the one key that is a feed hint rather than a verdict: a
  `stalled` tree is recognised by the work it still has uncommitted, so the
  test leaves one behind.

Lines after the first that start with `#` are provenance and are not part of
the capture. Pane captures are at most 200 lines, the account answer is one
object; a fixture is small enough to read.

## The extension is how a capture is fed

| Extension | Fed to the tool as | Classified by |
| --- | --- | --- |
| `.pane` | the pane of a fake tmux session | `status --json`'s `session_state` |
| `.result` | the worktree's `.agent-result` | `status --json`'s `state` |
| `.log` | the worktree's `.supervisor.log` | `sessions`' state column |
| `.json` | the account's answer, through the fake `curl` | `models --source account` and `hours --source account` |

## Provenance and redaction

The pane frames and refusal sentences are the Freebuff 0.2.38 shapes this
repository already captured in `test/fixtures/panes/` and `test/panes.sh`,
trimmed to the lines the classifier reads; the composer, status line and
footer are the 0.2.38 frame, and the paths are `/tmp/x/proj`. Every prompt,
conversation, home path, account name, token and email is replaced or absent;
`unknown.pane` is that sentence above the turn's own composer and
`refused-unmodelled-resting.pane` the same sentence above the resting
prompt; both are an invented kind inside the vendor's own refusal envelope
(the same shape `test/panes.sh` keeps as `UNMODELLED_REFUSAL_PANE`), because
the next sentence the vendor invents is exactly what no capture can have yet.
The account answer keeps the API's minified shape and field names with invented
model ids; the token the test writes lives in the test's temporary config root
and is not in any fixture.

When the vendor's TUI or vocabulary changes, take a fresh capture, redact it
the same way, and say which release it came from in the fixture's `# source=`
line.

## Adding a state

1. Add the row to the matching table in `src/15-model.sh` (never the other way
   round: a fixture does not invent a state).
2. Drop a capture here whose first line names that state, named for it, and run
   `./build.sh` — the table is in the shipped artifact, so the render and the
   model page move with it.
3. Nothing else: `test/vendor-model.sh` reads the table and fails until the new
   state has a fixture, then classifies it. A new refusal sentence is one row
   and one capture with `strike=`/`kind=` on its first line.

The corpus is what phase 2's probe (#484) compares against: a probe run that
does not match a shape here is the report that the world moved.
