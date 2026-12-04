> **Historical.** This page describes the bash tool that was deleted in
> #606. The current implementation is `go/supd`; see its README for the
> live surface. The constraints and lessons here still apply to a session.

# The vendor's model

What this tool knows about the states a Freebuff session can be in, the
evidence that proves each one, and the answers the account gives when it is
asked about hours or models. It is the human half of one table:
`src/15-model.sh` holds the rows, every reader in the tool asks it, and the
region below is rendered from those same rows, so a new state is one row plus
a rebuild — never a row and a paragraph that drift apart.

The code that *proves* a state is the reader its `Source` names: `.agent-result`
for the result-file states, `.refusal` and the refusal table for `refused`, the
pane rules in `classify_chrome` (in the order its precedence comment gives) for
the pane states, `.supervisor.log` for `stopped` and `stalled`, and the tmux
inventory for `missing`. `unknown` is the fallback: no rule matched a stable
window, or a refusal sentence the table does not name yet. That second case is
what `reason=refusal-unmodelled` means in `status --explain` and in the
`evidence` object of `status --json`.

The refusal sentences are the vendor's own words. The two this tool has seen:

- `It breaks the usage policy (Scripted or automated use): it is the same
  message sent over and over, or automated account or site farming. It counts
  as strike 1 today. Strikes reset at midnight, when your daily hours refill.`
  — a refusal that may count a strike, `kind=scripted`.
- `It breaks the usage policy (Automated loop): it is one step of an automated
  loop running the same job again and again. It was not counted as a strike.`
  — a refusal with no strike, `kind=automated-loop`. The session it hits
  produced no work, but the account was not penalised, so nothing is written to
  the strike ledger (#481).

A sentence shaped like the envelope that no row matches stays `unknown`, with
the sentence attached as `matched=` and the reason naming the gap. That is the
signal that the vendor's vocabulary moved; adding the row is what makes the
next one a name instead of an unclassified pane. It outranks the resting
prompt below it, so an answer the tool cannot read is never reported as
`idle`; a busy marker, a queue, a release or a picker above it still wins,
and a frame with no envelope line keeps every rule it had (#491).

## How to add a state or a sentence

1. Add one row to the matching table in `src/15-model.sh`. A state row is
   `state~source~css-class~terminal~evidence~leaves on`; a refusal row is
   `kind~session-state~strike~sentence pattern`, where the pattern is a POSIX
   extended regex and `strike` is `yes` only when the vendor may count the
   sentence against the account.
2. Run `./build.sh`, which rewrites the region below and the artifact, then
   regenerate the GUI's copy of the vocabulary:
   `./spawn-freebuff-agent states --json > test/fixtures/gui-states.json`.
3. Add the capture to `testdata/vendor/`, named for the state and with the
   verdict (`# expect: state=refused strike=1`) on its first line: its
   `README.md` says how a capture is fed, and `test/vendor-model.sh` measures
   the whole corpus against this table, so a new row is red until it has one.
   A sentence that needs a behaviour check as well (what `start` types, what
   the send gate does) gets that check in `test/brief-refusals.sh`.
4. Nothing else: a row and a capture is all. `status` and `sessions` print the
   row's own word (`model_state_word`), `probe` reports the account states the
   rows name, and the GUI builds its badge text and colours from one
   `states --json` call at startup, so there is no renderer to edit. The drift
   check in `test/vendor-model.sh` fails when a renderer spells a state of its
   own, and says so if you forgot one.

<!-- model:begin -->
Generated from `src/15-model.sh` by `scripts/model.sh`: `./build.sh`
rewrites this region and `--check` fails when the page and the table
disagree. Do not edit it by hand.

## The states

| State | Source | Evidence | Leaves on | Ends the run |
| --- | --- | --- | --- | --- |
| `refused` | refusal or pane | a recorded `.refusal`, or a refusal sentence the pane accepts (see the refusal table) | stop clears `.refusal`; nothing else leaves it | no |
| `done` | result file | `.agent-result` says `state=done` | stop | yes |
| `blocked` | result file | `.agent-result` says `state=blocked` | stop | yes |
| `failed` | result file | `.agent-result` says `state=failed` | stop | yes |
| `queueing` | pane | the capacity-queue line above the busy marker | the queue is left, or the line stops naming this model | no |
| `working` | pane | a busy marker, or the protected approval window | a queue, a release, or a result written | no |
| `released` | pane | the released overlay, or the retry frame and its composer | one Enter re-admits it, or stop | no |
| `picker` | pane | the model picker aid line | Enter selects a model, Esc cancels | no |
| `idle` | pane | the resting composer, or a finished turn in the client log | a brief is sent | no |
| `stopped` | log | the watcher stop, with its reason in `.supervisor.log` | a new launch | yes |
| `stalled` | log | the idle stop with the work uncommitted and no `.agent-result` | resume | no |
| `missing` | tmux | there is no pane to read | a launch | no |
| `unknown` | none | no rule matched a stable window, or a refusal sentence no row models, which outranks the resting prompt below it but not a busy marker, a queue, a release or a picker above it | a later scan | no |

## The refusal sentences

`REFUSED_RE` is this column joined with `|`, so the classifier, the
send gate and the strike ledger all read one vocabulary.

| Kind | Session state | Strike | Sentence shape |
| --- | --- | --- | --- |
| `hours` | `refused` | no | `Not enough hours` |
| `automated-loop` | `refused` | no | `Automated loop` |
| `driven-by-agent` | `refused` | yes | `Driven by another agent` |
| `scripted` | `refused` | yes | `Scripted or automated use` |
| `scripted` | `refused` | yes | `sent over and over` |
| `scripted` | `refused` | yes | `automated account or site farming` |
| `scripted` | `refused` | yes | `did not send this message to the model` |
| `strike` | `refused` | yes | `counts as strike [0-9]+` |
| `strike` | `refused` | yes | `strike [0-9]+ today` |
| `concurrent` | `refused` | no | `session limit` |
| `concurrent` | `refused` | no | `Take over to stop another session` |
| `concurrent` | `refused` | no | `in use elsewhere` |
| `concurrent` | `refused` | no | `Take over to move it here` |
| `budget` | `refused` | no | `account budget` |
| `budget` | `refused` | no | `daily budget` |
| `budget` | `refused` | no | `budget (is )?(exhausted\|exceeded\|reached\|remaining\|left)` |
| `budget` | `refused` | no | `remaining budget` |
| `budget` | `refused` | no | `out of (daily )?hours` |
| `budget` | `refused` | no | `daily hours (refill\|reset)` |

## The account's answers

| State | What it means | Then |
| --- | --- | --- |
| `unconfigured` | there is no token in the client file `credentials.json` | hours falls back to the pane |
| `nocurl` | `curl` is not installed | hours falls back to the pane |
| `unauthorized` | the account answered 401 | the token expired; log in again |
| `request` | the request itself failed | hours falls back to the pane |
| `novalue` | the account answered without a usable figure | hours falls back to the pane |
<!-- model:end -->

The CSS class column is what the GUI and the static snapshot colour a card by:
`state_class` in the tool reads it, and `gui/server.py` gets the same rows from
`states --json` at startup, so a new state reaches the markup without a second
list (#496). The terminal column is what `state_is_terminal` answers and what
the GUI's Stop button follows: a `done`, `blocked`, `failed` or `stopped` run
has no idle clock, because a done card reading `idle 5495s` is a contradiction,
not a clock (#57).

The policy this model is a copy of is in
[`vendor-policy.md`](vendor-policy.md); the tool's mitigation is a bug guard,
not a policy argument. Phase 0 of the #481 epic built this table; later phases
probe the live account on a schedule and file an issue when the vendor's answer
and the table disagree. The schedule is daily, with a fallback after a green
`deviceless` build on `main` and at most one probe a day; `status` and
`sessions` print `probe=fresh|stale|never` with the newest run's age, so a
schedule that stopped firing is visible rather than silent (#544).
