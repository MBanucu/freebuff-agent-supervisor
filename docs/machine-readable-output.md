# Machine-readable output

`sessions --json`, `status NAME --json` and `hours --json` emit the same data
as the table and the `key=value` lines, for a GUI, a dashboard or a script. The human output is
unchanged: `--json` is additive. There is no `jq` and no new dependency; the
JSON is built in bash with a real string escaper, so a pane's tabs, newlines
and the CR tmux leaves behind arrive as `\t`, `\n` and `\r` instead of raw
bytes, and the rest of the control range becomes `\u00XX`.

`sessions --json` is an array of objects in the table's order, `[]` when there
is nothing to report. `state` is the table's STATE column: the live session
state when it is running, the result state when it has stopped, so `state` can
read `done` while `result` reads `blocked` — RESULT is what the agent wrote, not
what the pane is doing. `result_check` is the CHECK column beside RESULT
(#310): for a result that says `done` it is `ok`, `no-commit`,
`commit-not-on-branch` or `commit-is-base` — the commit the result names is
checked against the worktree's branch tip and the branch point it left its
base — with `result_check_reason` saying why when it is not `ok`; every other
state is `null`, and `state` is never changed by it. `warm` is the WARM column: `true` only for a live
session whose slot `--keep-warm` deliberately keeps, which is a different fact
from `finished` (the agent is done). Its boundary is the same `hour` object.

`root` and `root_behind` are the root checkout's own state (#402), not the
row's: `root` is `clean`, `dirty` or `behind`, and `root_behind` is how many
commits the checkout's `HEAD` is behind its own `origin/<branch>` — `null`
unless `root` is `behind`. It is a table-wide reading, and an array has no
summary line, so every row carries it; the `--json-lines` stream patches the
same two fields per row, because a patch is how the stream carries `--json`'s
fields. Nothing fetches, so it is as fresh as the last fetch, and a checkout
level with its ref reads `clean`.

```json
[
  {
    "name": "test-999",
    "state": "done",
    "source": "pane",
    "root": "clean",
    "root_behind": null,
    "idle_seconds": null,
    "finished": false,
    "warm": false,
    "watcher": "pid:123",
    "wake_lock": "acquired",
    "model": {
      "name": "DeepSeek V4.1 Flash Fast",
      "hours": "free"
    },
    "worktree": "yes",
    "result": "blocked",
    "result_check": null,
    "result_check_reason": null,
    "branch": "test/999",
    "pr": null,
    "pr_state": null,
    "pr_mergeable": null,
    "hours": {
      "value": null,
      "age_seconds": null,
      "source": null
    },
    "hour": {
      "started_at": "2026-11-27T10:00:00Z",
      "ends_at": "2026-11-27T11:00:00Z",
      "remaining_seconds": 1234,
      "state": "active",
      "source": "local",
      "local": {"started_at": "2026-11-27T10:00:00Z", "ends_at": "2026-11-27T11:00:00Z"},
      "disagree": false
    },
    "since": "2026-11-27T10:31:00Z",
    "attempts": 3,
    "transitions": [
      {"at": "2026-11-27T10:29:12Z", "from": "working", "to": "released", "evidence": "released-session", "attempt": 2, "action": "observe"},
      {"at": "2026-11-27T10:30:02Z", "from": "released", "to": "working", "evidence": "busy-marker", "attempt": 1, "action": "observe"},
      {"at": "2026-11-27T10:31:00Z", "from": "working", "to": "released", "evidence": "released-session", "attempt": 3, "action": "observe"}
    ],
    "phrase": "released, 3 retries, since 10:31"
  }
]
```

`since`, `attempts`, `transitions` and `phrase` come from the append-only
transition ledger (`.supervisor-transitions.jsonl`), not from the pane: a live
`sessions` or `status` read appends one whole line per state change, and an
unchanged poll appends nothing. `since` is the UTC time the current run of
`state` began, `attempts` is how many times the session has entered that state
and `transitions` is the last three entries oldest first (`at`, `from`, `to`,
`evidence`, `attempt`, `action`); the queue policy's `model-switch` lines are
not session states and are skipped. `phrase` is
`<state>, <N> retries, since HH:MM`, or `<state>, since HH:MM` when the session
has entered that state only once — the first entry is not a retry. It is
`null` unless the ledger's last state is the row's `state`; it is what the GUI
card prints. All four are
`null`/`[]` for a session the ledger has not recorded. The ledger rotates to
`.1` at 1 MiB, so `attempts` counts the entries still in the file.

The `model` object is the choice `start --model` recorded in
`.supervisor.log`: `name` is the picker entry and `hours` its cost class
(`free`, `Nx`, `paid` or `daily`), which is the same value the table's MODEL
column appends in parentheses. Both are `null` for a run that chose no model,
including a worktree with no log; a failed picker attempt is recorded as
`model=no ...` and is not a choice, so it leaves both `null`. `status` prints
the same evidence as `model=<name> hours=<class>` when it exists.

The `hours` object is the account usage the TUI draws, in all three values the
human views show: `value` is the `N/M` string, `source` is `panel` when the
reading came from the hours overlay and `footer` when it came from the rest of
the pane, and `age_seconds` is `0` for a reading made this run. When neither
the pane nor `.supervisor-hours` has a fraction, all three are `null` and the
human view says `-`; a ledger reading keeps its `source` and reports how old
it is, so a stale number is never passed off as current. Every reading is
  appended to `.supervisor-hours` as
`ts=<epoch> hours=N/M source=panel|footer session=fb-X`.

The `hour` object is the session's paid-hour window, not the account budget:
the 60 minutes a session buys at its first message. `state` is `active` while
`ends_at` is in the future, `expired` after it, and `unknown` when neither
source has a window. `source` is `account` when the account API answered with
the live session's row, `local` when the window came from
`.supervisor-hour` (written by `start` at the first proven submission), and
`null` when there is no record at all. `local` repeats the tool's own record
when there is one, so a server window that disagrees is visible beside it
rather than replacing it, and `disagree` is `true` when their ends differ by
more than 60 seconds or one says active while the other says expired. The
`remaining_seconds` is 0 for an expired window and `null` for `unknown`.

`status` adds a `reuse` object: `verdict` is `yes` while the hour is active,
`no` with `reason` `expired` after it, and `unknown` with reason `no-record`
when there is no window. It is the same question `/new` asks, since a message
sent inside the hour is admitted without a new charge; the human line reads
`reuse=yes remaining=1234s`, `reuse=no reason=expired` or
`reuse=unknown reason=no-record`. A live pane on the released-session overlay
is `no` with reason `released` and `remaining_seconds` null: the model slot is
gone, so no message can be admitted until the session is retried with
`watch NAME --retry-released`. Neither object is inferred from the account
balance or from how long the TUI process has run.

`reuse NAME --json` is one object with the human line's fields: `name` is
the session name without the `fb-` prefix, `generation` the new task
generation, `issue` the issue the brief names (a number, or `null` when the
worktree records none), `hour` (`active|expired|unknown`), `sent` a boolean,
`reason` (`null` on success, otherwise `needs-new-hour`, `needs-assume-hour`,
`refused` or `submit-unproven`) and `previous_result` (the result it archived,
or `null`). The object is the only thing on stdout, so a refusal still parses;
the exit status is non-zero when `sent` is false.

`status NAME --json` is one object with the same fields plus the detail view's:
`running` and `dirty` as booleans, `input` (`raw|canonical|unknown`),
`session_state`, `turn_state`, `turn_outcome`, `commit`, `wake_lock`, the
`model` object (`name` and `hours`, both `null` when none was recorded), the
`hours` object, the `hour` and `reuse` objects, the `result_*` keys from
`.agent-result` (`result_check` and `result_check_reason` included: the same
verdict the table's CHECK column carries, `null` for a result that is not
`done`), `record`, `duration`, `bytes` and `parts` from the session cast, the
pane tail as a `pane` string, the classifier's decision as the `evidence`
object documented below, the queue as the `queue` object, and the same ledger
fields `sessions` carries:
`since`, `attempts`, `transitions` and `phrase`. A live `status` appends to
the ledger when `session_state` changed, so repeated calls do not grow it.

`status --json` also carries `account.slots`, the account's concurrency as far
as this machine can see it (#558):

```json
"account": {"slots": {"used": 2, "known": false, "unknown_reason": "the vendor names the limit only when it refuses"}}
```

`used` is the number of live `fb-*` sessions; it is 0 on a machine with none.
`known` is whether the account-wide cap itself is a number this tool measured,
and it is `false`: the vendor's sentence (`Your concurrent-session limit across
CLI and Desktop is reached`) names no figure, so the only read is a refusal.
`unknown_reason` says why — `no launch has run on this machine yet` before the
first launch, `no live session to count a cap against; a refusal is the only
read` on an idle machine that has launched, and `the vendor names the limit
only when it refuses` while sessions are live. A bare `status --json` carries
the same object beside its `active` and `names`. No limit is inferred from
`--max-sessions` or `--max-parallel`: those are this tool's own policy.

`record` is the cast's first file name (`session.cast` while a session is
live, `session.cast.gz` after `stop` gzipped it), and `duration` and `bytes`
are the whole cast's length in seconds and its size across every part;
`parts` is the number of files it took and `null` when the cast is a single
one (#538). All of them are `null` for a run launched with `--record=off` or a
worktree that never recorded. They are the same three
fields `stop` writes into `.agent-result`, so a reviewer finds the recording
from either file, and the human view prints them as one `record=... duration=...
bytes=...` line when there is one. `cast_total_bytes` is `null`: the key keeps
the object's shape, and the project-wide disk — every worktree's cast together
— is what `recordings` reports as `total_bytes`, because walking every cast
for one row made `status` the slowest read on a full tree (#450).

`recordings [NAME] --json` is one object: `recordings` is an array of
`{name, branch, issue, start, duration, bytes, events, parts, result, cast,
record, age_seconds, live, excerpt}` (the excerpt is a short redacted tail of
the cast, `bytes` and `events` are the whole rotated cast, and `parts` is how
many files it took), and `count` and `total_bytes` are the number of casts and
their combined size. `recordings --prune --older-than N --json` (or `--max-bytes
N`) is `{pruned, bytes, kept}` instead. `replay NAME --json` is
`{name, at, event, duration, cast, lines}`, where `at` and `event` are `null`
when no `--at` was given. The filing path never reads `session.cast*`: an
issue carries the pane window, never a cast.

`turn_state` is the turn log's verdict (`working`, `finished`, `failed` or
`unknown`) and `turn_outcome` its `outputType` (`lastMessage` or `error`).
They are additive and do not change `session_state` on their own: `null` when
there is no chat directory to read, `unknown` when the directory exists but
holds no complete start/end pair. `--source log` makes `session_state` come
from the same pair (a finished turn is `idle`; `done` stays the result file's
word), and `--source auto` uses the log when it has a verdict and otherwise
falls back to the pane. `--explain` names the source, the rule and the pair it
read.

`hours NAME --json` is one object with the human line's fields: `hours` is
the `N/M` figure read from the pane, `session` the live session it came from,
`age` the seconds since the pane last changed and `source` either `panel` or
`footer`. A value the tool could not read is `null` and the command exits 2:
with no live session all four are null, and a live pane that shows no figure
has `hours` and `source` null but keeps `session` and `age`.

```json
{"hours":"10/17","session":"fb-103","age":42,"source":"footer"}
```

`session_state` is one of the words `spawn-freebuff-agent states --json`
lists — today `done`, `blocked`, `failed`, `refused`, `working`, `queueing`,
`released`, `picker`, `idle`, `stopped`, `stalled`, `missing` or `unknown`.
That command is the enum: it renders the model table in `src/15-model.sh`, so a
state added there is in this list without a second edit (#496). `queueing` is
the vendor's capacity queue, `released` the client's released-session overlay
(`This session was released` / `Enter: retry`), which is distinct from the
hours and concurrent-session refusals, and `picker` an open model picker.

`--source pane|log|concord|auto` selects where `session_state` comes from. The
Concord fields are additive: `concord_status` is the raw status the agent
reported in `.concord/WORK_STATE.json`, `concord_task` its task id, and
`concord_reason` is `task` when the file produced a verdict or the reason it
did not (`missing`, `corrupt`, `no-task`, `unknown-status`). All three are
`null` on the default pane source. The result file and a recorded refusal
outrank every source. `state` is still the result file's/placeholder value,
not the selected source's state.

`status --explain` prints the classification decision line by line: the rule
that won, the line it matched, every marker that was checked, the window's line
count and hash, how many consecutive scans agreed, and the pane the rule read.

The same block is in `status --json` as an additive `evidence` object:

```json
"evidence": {
  "source": "pane",
  "rule": "no-rule-matched",
  "matched": null,
  "loser": null,
  "loser_state": null,
  "window_lines": 40,
  "window_sha256": "9f2c...",
  "stable_scans": 2
}
```

`source` names what produced the verdict: `pane` (a pane rule or the session
check), `log` (the turn log), `concord` (a Concord task), `result-file` or
`refusal`. When both a live pane and Concord have a verdict and disagree,
`loser` names the one that lost and `loser_state` its verdict; they are `null`
when there is no disagreement or only one source.

`rule` is one of `recorded-refusal`, `result-file`, `refusal-prose`,
`capacity-queue`, `busy-marker`, `released-overlay`, `picker`,
`resting-prompt`, `protected-window`, `no-rule-matched`, `unstable-window`,
`no-session`; for the turn log `turn-started`,
`turn-finished`, `turn-failed`, `no-turn-events` (a log with no complete pair)
and `no-turn-log` (no chat directory or no `log.jsonl`); and for the Concord
source `concord-task`, `concord-missing`, `concord-corrupt`, `concord-no-task`
and `concord-unknown-status`. `matched` is the first matching line or the
Concord task's status line, cut to 200 characters. `unstable-window` keeps the
old safe `working` answer for a pane that changed between the two scans without
matching a rule; it is rechecked on the next poll rather than reported as
`unknown`.

The `queue` object is `null` unless the pane is queued, and carries the five
fields a parked turn is known by: `model` (the name the queue line is waiting
for), `position` (the `#N` place), `eta_s` (the `about Ns` estimate, a number
or `null`) and `since`/`seen_s` — when the transition ledger first recorded
the queueing run, and how many seconds ago that was. The first read of a queue
starts the clock, so `seen_s` is `0` there and grows on the next read; the
human view prints the same five as `queue_model=`, `queue_position=`,
`queue_eta_s=`, `queue_since=` and `queue_seen_s=` (#266).

`queued` is what became of a steer `send` parked behind a turn (#537):
`pending` while nothing proves the agent saw it, `delivered` when the pane drew
the text as a submitted turn, `lost` when the session ended with it still
queued, and `null` when no queued send left a record. `queued_text` is that
record's first words, in the human view `queued=<state> text=<first words>`.
The record is the worktree's `.supervisor-queued`, with the text itself in
`.supervisor-queued.text`, which is what `resume --resend` types again; the log
keeps `queued=delivered`, `queued=lost` and `queued=resent` lines beside the
run's other evidence, and `sessions` names the same two fields as
`queued=... name=... text=...` beside the table.

The Concord map is exactly the status the agent reported: `active`,
`assigned` and `handoff_offered` are `working`; `blocked` is `blocked`;
`review_ready`, `handed_off`, `complete` and `closed` are `done`. A status
outside that set, including `proposed`, is `unknown` with the raw value in
`concord_status`; `auto` then falls back to the pane. Concord has no `failed`
or `refused` status, so those remain the result file's and the refusal file's
words.

A missing value is `null` rather than the table's `-`: `idle_seconds` when the
session is not running or its state is terminal (`done`, `stopped`, `blocked`,
`failed`) — a finished run has no idle time, so a done card cannot read `idle
5495s` — `result` with no `.agent-result`, `result_check` when the result is
not `done` (nothing claimed a finish to check), `branch` and `pr` for a session
with no worktree, `watcher` with no autostop recorded, `wake_lock` when the run did
not ask for one, the `model` fields when the run chose no model, and `pane`
when no session is running. The `hours` values are
`null` only when neither the pane nor the ledger has a reading; `age_seconds`
is `0` for a live read and the ledger's age otherwise. `wake_lock` is the
value `start` recorded (`acquired`, `unavailable` or `failed`), not a live
status: `termux-wake-lock` has no query, and the lock is never released by the
tool. Idle time comes back when the session is resumed and is no longer
terminal. `finished` is `true` for a session that is still running but whose
run is over — exactly the ones holding a vendor slot — and `false` otherwise,
including for a session that has already stopped.
`status` keeps `state` identical to the human
`state=` line (`unknown` when there is no result file) and adds
`result_state`, which is `null` in that case, so a consumer can tell "nothing
written yet" from "unusable state". `pr` in `sessions` is the row's PR URL;
in `status` it is an array of `{"number", "url", "title"}`, empty when the
branch has no PR at all and `null` with `--no-gh` or no `gh`. `pr_state` is
that PR's own state, `open`, `merged` or `closed` (#398): a merged one ends the
run, so `state` reads `done`, a `result` that was null reads `done` in
`sessions`, and `result_check` names `merged` where it was null. A closed,
unmerged PR names `closed` and changes nothing else. `pr_state` is also the
local answer when gh has no PR to read: `merged` when the branch tip is
already in `origin/<base>` and the branch has moved past the point its
worktree was created at — a branch merely behind `main` has made no commit of
its own and is never called merged. That is what `--no-gh` prints.
`pr_mergeable` is `conflicting` when GitHub answers `CONFLICTING` for the PR's
`mergeable` or `DIRTY` for its `mergeStateStatus` (#406): no `pull_request`
run is created for a merge commit GitHub cannot build, so `gh pr checks`
answers "no checks reported" forever and the row is one to rebase, not one to
wait on. `sessions` names it in `result_check` as `conflict`, and an `UNKNOWN`
merge state — GitHub still computing — says nothing. The field comes back with
the same `gh pr list` as `pr` and `pr_state`; `--no-gh` leaves it `null`.

## `launch-gap`: the recorded launch history

`launch-gap --json` is the machine's own view of the spacing question (#577),
joined from records that already exist: the root's `.supervisor-launch`, each
worktree's `.supervisor.log` and the `.refusal` a run ended with. It writes
nothing, spends no launch, calls no vendor and carries no brief text — names,
times, states and the vendor's sentence only.

```json
{"count": 3, "gap": 600, "launches": [
  {"at": "2027-01-15T08:00:00Z", "interval": null, "name": "first", "model": null, "refusal": null},
  {"at": "2027-01-15T08:30:00Z", "interval": 1800, "name": "second", "model": "Fast Thing", "refusal": null},
  {"at": "2027-01-15T09:30:00Z", "interval": 3600, "name": "third", "model": null, "refusal": "Refused: strike 2 today"}
]}
```

`launches` is oldest first, one row per proven launch; two records of the same
launch (the root ledger and the worktree log) are one row, and the worktree
log's fields win. `interval` is the seconds since the previous proven launch
and `null` for the oldest row. `model` is the `model=<name>` line the picker
recorded in that worktree, `refusal` the sentence `.refusal` holds, both
`null` when the records have none. `gap` is the configured spacing (`--gap`
reads `gap=` beside it in the human output). A machine with no record is
`{"count": 0, "gap": 600, "launches": []}` and the human output `launches=0`,
not an error. A record whose time cannot be parsed is skipped rather than
guessed.

## The phased line stream

`sessions --json-lines` asks the same read to stream instead of assembling,
so a reader can paint the rows it already knows while the expensive fields are
still being read. Every line is one complete JSON object, flushed as it is
written:

```
{"type": "row", "name": "test-999", "source": "pane", "worktree": "yes", "result": "blocked", "slot": false, "task": null, "generation": 1, "hours": {"value": null, "age_seconds": null, "source": null}}
{"type": "patch", "name": "test-999", "phase": 2, "field": "branch", "value": "test/999"}
{"type": "patch", "name": "test-999", "phase": 2, "field": "model", "value": {"name": "DeepSeek V4.1 Flash Fast", "hours": "free"}}
{"type": "patch", "name": "test-999", "phase": 3, "field": "pr", "value": null}
{"type": "patch", "name": "test-999", "phase": 3, "field": "pr_mergeable", "value": null}
{"type": "patch", "name": "test-999", "phase": 4, "field": "state", "value": "idle"}
{"type": "done", "sessions": 1, "seconds": 12, "root": "clean", "root_behind": null}
```

A `row` carries the fields a file read answers: `name`, `source`, `worktree`,
`result`, `slot`, `task`, `generation` and the `.supervisor-hours` reading as
`hours`. A `patch` carries one field and its final value, and every patch for a
row comes after that row's line. The patches are emitted one row at a time:
all of a row's patches come before the next row's, and within a row they are
phase 2, then phase 3, then phase 4, so the card a reader is looking at fills
in without waiting for the rest of the inventory (#443). A later patch for the
same field wins: `task` is patched by phase 2 when the branch answers it,
`hours` by phase 4 when a live pane answers better than the ledger did, and a
merged row's `state` by phase 3, which the pane cannot overrule. `done` counts the rows and says how many
seconds the run took, and carries the table-wide `root` reading (the root
checkout's `clean`/`dirty`/`behind` and `root_behind`, #402) in the phases that
answer it — `null` when phase 3 did not run. The phases together carry every field `--json` carries,
with the same value; it is the same read, not a second source.

`--phases` selects what runs, and a run does only what it names:

- `1` — `.worktrees/*`, `.agent-result`, the slot record and the hours ledger.
  **No git, gh or tmux**, so this is the contract the suite pins.
- `2` — the tmux inventory (one `list-sessions`) and the local fields:
  `branch`, `model`, `watcher`, `wake_lock`, `warm`, a stopped row's `state`
  and the ledger `hours` reading. No capture, no git and no gh.
- `3` — git first, then gh, for the row being read: the done check's one git
  pass, the root checkout's reading, the one `git status` that turns a stopped
  row into `stalled`, then `gh pr list` once for every branch, which also
  carries each PR's state and merge state (`pr`, `pr_state` and
  `pr_mergeable`), the merged row's `state`, `result`, `result_check`,
  `idle_seconds` and `finished` patches, and the account answer behind the
  `hour` window.
- `4` — the pane read of a live row: `state`, `idle_seconds`, `finished`, the
  pane `hours` reading and the row's transition-ledger patches. One capture
  per live row is the expensive read, so it is last in the row and a list
  that does not name it leaves it out.

The table-wide phase-3 reads — the root checkout and `gh pr list` — are asked
at the first row that needs them, not before the stream starts, so no phase
read stands in front of the first patch (#443).

A phase can be selected alone: `--phases 1` for the first paint and
`--phases 2,3` for the fill-in without a pane capture; `--phases 2,3,4` is
the same fill-in with a live row's state. A list without 4 leaves a live
row's `state`, `idle_seconds`, `finished` and pane `hours` to phase 4, and `4`
on its own reads only the panes. `--phases 3` alone cannot count the live sessions, so it reports the
local hour window and no account answer; `2,3` together do. `--json` and
`--json-lines` are exclusive, and `--json` is unchanged: it runs every phase,
so each row carries the value the four phases patch.

## `help --json`: the flag spec as data

`help --json` emits the one table that `help COMMAND`, `completion
bash|zsh|fish` and the generated `docs/cli.md` all render (#409), so a GUI or a
script reads the rows the terminal prints instead of parsing the manual.

```json
{
  "commands": [
    {
      "command": "start",
      "name": "start",
      "flags": [
        {
          "flag": "--name",
          "kind": "default",
          "label": "NAME",
          "default": "issue-N",
          "usage": "--name NAME",
          "doc": "worktree/session name (default: issue-N)"
        }
      ]
    }
  ]
}
```

`commands` is in the manual's order, one entry per section, so `command` is the
word completion answers for (`gui serve`, `pool assign`) while `name` is the
section it is printed under — a group form and its heading share a `name`.
`flags` is that section's own rows in printing order, with the shared `--help`
row last.

Every field is a string. `kind` is the completion kind, `label` is the word the
manual prints in the option column, and `usage` is that column rendered
(`--name NAME`) — print or compare `usage` and carry `label` separately. The
two differ where completion wants one thing and a reader another: `--claims` is
a `file` so Tab offers paths, and its label is `PATHS`. A switch has an empty
`kind` and an empty `label`, and a flag with no default says `-` rather than
`null`, so a reader never has to tell null from absent (#430).

A line of the manual is `usage`, two spaces, `doc`, so neither is a second copy
of the prose.
