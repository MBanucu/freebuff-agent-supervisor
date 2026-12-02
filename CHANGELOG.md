# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `notify` reads the worktree's Concord event log as a second source of a turn
  end (#70): a `handoff` line in `.concord/events.jsonl` — what
  `concord work finish` writes, with the outcome in `detail` — reports
  `event=turn-end source=concord turn_state=finished` with
  `turn_outcome=review_ready|complete|closed`, and the follow-up line for the
  same call (`review_ready`, `close_task`) is not a second turn. `--source`
  picks `auto` (event log, then the client log, naming the fallback with
  `concord=<reason>`), `concord`, `log` or `pane`, and a recorded refusal fires
  none of them. The rule was written from a real capture in `testdata/concord/`
  — the evidence the Concord half was blocked on — which also corrected the
  issue's assumption: the log records the action (`handoff`), never the tool
  name (`finish_work`).

- `start` and `resume` give each session its own Concord identity (#104):
  `CONCORD_AGENT_ID=freebuff:<name>` and `CONCORD_REPO_ROOT=<worktree>`, set on
  the client's command line before the brief, so the client, an
  `.agents/mcp.json` `env` block and every child the brief starts all report
  the same id. Two worktrees share one `.concord/` store, and until now both
  inherited whatever the launching shell carried, so Concord could conflate
  them. The id is derived from the session name and dies with the session;
  without the binary or the store the command is unchanged and the launch
  records `concord=skipped reason=no-concord`.

- `start --json` answers a scripted launch with one object when it ends, on the
  success and the refused path alike (#493): `name`, `session`, `worktree`,
  `branch`, `issue`, `sent`, `ready` and `model`, plus `reason` when the launch
  was refused. Every field is a note line the launch already printed; the pane
  lines a failure shows move to stderr so stdout stays one object, and the exit
  status is unchanged. The `--slot` and `--reuse` forms print the object of the
  command they delegate to.

- `sessions` names the count the vendor's slot limit uses (#493): `slots=` is
  the rows doing work (`working`, `starting`, `queueing`), so a `done` session
  whose pane was never stopped no longer reads as one more running session;
  `running=` keeps counting live panes and a `--json` row carries that answer
  as `running`, beside `finished`, because a finished run with its TUI still
  open is exactly the row `stop` exists for. `--json-lines`'s `done` line
  carries the same slot count.

### Fixed

- `start --dry-run` is no longer refused by `--launch-gap` (#501). The spacing
  is a gate on typing, and a dry run types nothing and spends nothing, so a
  supervisor kept waiting out the gap can now still ask what the next launch
  would do. The clock is untouched: the launch that follows a dry run is still
  spaced. The gap's refusal now also names the recovery a refused session
  actually needs — `stop NAME`, then `resume NAME` in the worktree it left —
  instead of pointing `send` at a pane a refusal makes unsteerable.

- The vendor's `Driven by another agent` refusal is its own kind (#502). The
  refusal table listed the envelope sentence `did not send this message to the
  model` above every sentence a refusal is about, so the new answer matched it
  first and was read as `scripted` with a strike — for a sentence that ends
  "It was not counted as a strike". A `driven-by-agent` row now sits above the
  envelope with `strike=no`, the corpus carries the capture, and a supervisor
  that reads the strike gate no longer backs off for a refusal the vendor
  explicitly did not charge for.

- `start` names the worktree holding a leftover branch again (#497). The
  holder lookup read the listing with an `awk` that exits on the first match,
  which kills `git` with SIGPIPE once the tree is large enough, and under
  `set -euo pipefail` that returned 141 from the substitution and exited
  before `branch already exists: … checked out in <path>` was printed — so the
  one message that says what to do next was lost on a machine with 239
  worktrees. The reader now consumes the whole stream, in the picker's
  `picker_selected`/`picker_price` too, and the area reproduces it with a fake
  `git` whose listing outruns the pipe buffer.

### Added

- `probe` compares the vendor's account answers with the model (#484, phase 2
  of #481). It is read-only — the one authenticated GET `models --source
  account` makes, no brief, no slot, no hours — and reports per probe
  `probe=<name> expected=<word> observed=<word> match=yes|no`, where both words
  are the model's own account states, so a drift names what the account
  answered instead of inventing a word. A configured token is expected to read
  a catalog, and a catalog to carry a daily pool for at least one model; a
  report says `probe=ok`, `probe=drift` (exit 2, the scheduled run goes red) or
  `probe=skipped reason=no-token|nocurl` (exit 0, because a fork without the
  secret must not fail). `--json` emits the same fields as one object with the
  model's table sizes. `.github/workflows/vendor-probe.yml` runs it daily and
  on demand, keeps the report as an artifact, and is not a required check.

- `probe --file-issues` turns a divergence into the artifact a maintainer
  works from (#485, phase 3 of #481): one issue per fingerprint — the probe,
  the modelled word and the observed word, hashed — with the account's answer
  verbatim in a fenced block, the model row it contradicts, the date and one
  instruction, so a divergence that stays for a month is one issue and not
  thirty. It reuses the ledger and the marker machine `monitor --file-issues`
  already has, so a closed issue is re-filed only when the fingerprint
  changes, and it takes `--max-issues N` (default 1) and `--dry-run`, which
  prints the exact title and body and calls no `gh`. The vendor-probe workflow
  gains a `file_issues` dispatch input, off by default, so the daily run stays
  quiet and an operator can ask for issues after reading the report.

- An open dashboard follows its sessions instead of freezing after the first
  fill (#444). `GET /api/events` is a `text/event-stream` — one connection per
  page, no polling in the browser — and it carries the `/api/live` patch shape,
  plus a `row` for a session that appeared and a `remove` for one whose
  worktree is gone. One shared thread per server stats each worktree's
  `.agent-result`, `.supervisor-record`, `.supervisor-hour` and gitdir `HEAD`
  on a 1 s tick and runs one `sessions` read only when a signal moved, so an
  idle page cost 0.6 % of a core at 50 worktrees and 1.2 % at 200, with no
  read at all; a stop or a merged PR reached the page in 2.4 s and 5.2 s, one
  tick plus the read `/api/live` already pays. `--events-gh N` (default 60, `0`
  keeps the first reading) sets the interval of the PR column's `gh pr list`,
  a heartbeat comment notices a dead connection, and `/live.js` reconnects
  with a doubling delay and says so in one note. `--refresh` is now documented
  as the no-script fallback.

- `sessions --json-lines` sends a row's slow fields as that row is read (#443).
  The table-wide phase-3 reads — the root checkout's reading and `gh pr list` —
  ran before the first line, and a live row's state, idle time and hours were
  read with a `capture-pane` in phase 2, before the next row started. Both now
  happen where they are needed: the git and `gh` reads at the first row that
  asks for them, and the pane read as its own `--phases 4`, which the default
  phase set includes and a list that does not name it leaves out. A
  `--phases 2,3` fill-in therefore paints every card before spending a capture
  per live row, and `--json` is unchanged.

- `help --json` is documented (#436): `docs/machine-readable-output.md` now
  describes the object it emits — `commands` in the manual's order, each
  section's `flags` with `kind`, `label`, `usage`, `default` and `doc` — and
  says every field is a string, so a switch's `kind` and `label` are empty and
  a missing default is `-`. The `help json` topic names it, since that topic is
  what a reader sees before this file.
- The generated manual carries its argument labels again, and every section's
  options end with `--help` (#430). An option's argument came from the
  completion kind, and a kind answers for completion first: `--claims` is a
  `file` so Tab offers paths, so it read `--claims FILE` while its own
  paragraph calls the list PATHS. A row now has an optional label —
  `--name NAME`, `--claims PATHS`, `--url URL`, `--sdk-dir DIR`, `--model NAME`
  and `--seal MODE` read as they did — and the kind's word stays the fallback.
  `--help` is one shared row printed last in every section and kept out of the
  completion table, which is unchanged. `help --json` carries each flag's
  `label` and its rendered `usage` (`--name NAME`, `--seal MODE`), so a test or
  the GUI no longer rebuilds the option column from the prose, and
  `test/help.sh` compares the manual through `usage`.
- `docs/cli.md` is generated from the flag spec, and `--help` pages on a
  terminal (#410). `./build.sh` writes the CLI reference by rendering the spec
  through `help --markdown`, and `--check` fails when the committed file drifts
  from it, the same honesty the artifact and the function map already get; the
  README's usage section is a quickstart that links it. `--help`, `help
  COMMAND` and `help all` page through `${PAGER:-less -R}` only when stdout is
  a terminal, so `--help | head` still reads plain bytes, and `--no-pager` (or
  `PAGER=cat`) turns it off. `help --search TERM` names the sections that
  mention a word — `help --search base` finds `start`, `resume`, `rebase`,
  `land` and `pool` — and exits 1 when none does.

- The browser GUI names a conflicting PR on its card (#428). `sessions` has
  carried `pr_mergeable` since #406, but the dashboard had no cell for it, so
  a card whose PR GitHub cannot build looked exactly like one waiting for CI.
  The card now carries a `conflicting` tag beside the PR — written on the
  static page and as the `pr_mergeable` cell in the progressive skeleton, which
  `gui/live.js` fills from the patch the stream already sent.

- `start --wait-slot` names the sessions that hold the slots (#423). The count
  alone said how many were in the way and never which, so a wave that waited
  out the whole timeout had nothing to act on; the first `waiting-for-slot=`
  line and the timeout message now carry `holding_slot=NAME,OTHER` for the
  sessions whose run is over but whose TUI still holds a vendor slot.

- The brief asks for `Closes #N` in the PR body instead of a plain link (#420).
  The closing keyword is what closes the issue on merge, so a brief that only
  linked the issue left it open after the merge, and a wave read that open
  issue as work still to do and re-dispatched it.

- One flag spec behind `help`, completion and the parsers (#409). A flag is
  spelled once, as a row in `src/13-flags.sh`, and everything else renders it:
  `help COMMAND` prints its option line and paragraph, `completion bash|zsh|fish`
  prints its row, and the new `help --json` emits the whole table with each
  flag's argument kind and default. The hand-written parsers stay as they are;
  `test/completion.sh` now walks every command's `case` arms and fails naming a
  flag the spec lacks and a spec row no parser accepts, so a flag cannot be
  parsed, documented and completable in three different shapes. The three
  completion scripts are checked byte for byte against
  `test/fixtures/completion/`.

- A PR GitHub cannot build a merge commit for is named instead of waited on
  (#406). No `pull_request` workflow is created for such a PR, so
  `gh pr checks` answers "no checks reported" and exits 0 forever; the merge
  state now comes back with the `gh pr list` the row already pays for.
  `sessions` reads CHECK `conflict` for an open `CONFLICTING`/`DIRTY` PR and
  `--json` carries `pr_mergeable`, `status` prints `pr_mergeable=conflicting`
  beside the PR line and in `--json`, and `land` refuses with
  `reason=conflict` before its checks loop instead of after the `--wait`
  deadline. An `UNKNOWN` merge state is GitHub still computing, not a
  conflict, and prints nothing; `--no-gh` leaves the field null.

- `spawn-freebuff-agent help <Tab>` lists the help topics, so the per-command
  sections are reachable from the shell without reading the index first
  (#414). The topics are one `value|topic` row beside the command rows in the
  completion table — every command word is one, plus `all`, `env` and
  `notes` — so a command cannot ship unsuggestible, and bash, zsh and fish all
  read the same row.
- `--launch-gap N` spaces the launches of a wave (#401). The time of every
  proven launch is recorded in `.supervisor-launch` at the root, and `start`,
  `resume`, `reuse`, `send` and `pool assign` refuse a call that lands within
  N seconds (default 600) of it with
  `launch=no reason=launch-gap age=42s gap=600s next=...`, before tmux and
  before any key, keeping the worktree. Only a proven launch moves the clock; a
  strike or a new day's reset stands the gap down; `--force` overrides it,
  `--launch-gap 0` (or `FREEBUFF_LAUNCH_GAP=0`) disables it, and `sessions`
  and `status` name the remaining wait.

- A root checkout that is behind its own `origin/<branch>` is named, so the
  artifact being run is not silently stale (#402): `status` prints
  `root=behind n=N` and `--json` carries `root` and `root_behind`, `sessions`
  says the same once beside its counts (each `--json` row carries it), and
  `./build.sh --check` warns with both commits. Nothing fetches on a read
  path, so the answer is only as fresh as the last fetch, and a checkout level
  with its ref says nothing.

- `start --restart-tmux` and `resume --restart-tmux` replace a tmux server
  that outlived a dropped mount before launching into it (#396). It is opt-in
  because the server is shared: restarting it ends every `fb-*` session on it,
  not only the ones whose mount is gone.
- A merged PR ends its session's row instead of leaving it reading `working`
  for the rest of the paid hour (#398). `sessions` asks `gh pr list --state
  all` for the PR the row already showed, so `pr_state` names `merged` or
  `closed`; a merged row's RESULT says `done` when the agent wrote no
  `.agent-result`, its CHECK says `merged`, and its STATE stops reading
  `working`. `status` prints the same `pr_state` beside the PR line and
  reports `state=done`. `stop --pr-merged` stops exactly the sessions whose PR
  merged and leaves an open or closed-unmerged one alone. `--no-gh` and a
  deleted PR fall back to the local answer, a branch tip already in
  `origin/<base>` past the point its worktree was created at, so a branch only
  behind `main` is never read as merged.

- `export NAME --scrollback [--lines N] [--strip]` reads the pane tmux still
  holds when neither the store nor a recording exists (#37): one
  `capture-pane` of the live session, stripped through the same redraw
  collapser `--from-record` uses, in the `md|json|txt` shape of the store
  export. The transcript is labelled in every format — pane scrollback, not the
  store, lossy and truncated to `history-limit` — a request larger than that
  limit warns and prints the `tmux set-option -g history-limit` that raises it,
  and a stopped session is exit `3` with no file written.
- The day's strike gate covers every path that types a brief (#391).
  `start --issue` refused the launch after a recorded strike, but
  `start --slot`, `start --reuse`, `pool assign`, `reuse`, `resume` and `send`
  built their own briefs and typed them into the same detector. One
  `strike_gate` in the refusal helpers now answers for all of them, `--force`
  reaches the delegated forms, and a `pool assign` refusal stops a batch
  before the seal, the checkout or a key instead of taking the next slot.

- `start --force` launches past a recorded vendor strike (#388). A refusal that
  names `strike N today` is the account's, so `start` records it in
  `.supervisor-strike` at the root (count, the UTC day, the account's reset and
  the sentence) and refuses the next launch with `strike=N today reset=ISO`
  before a worktree is spent or a key is typed. The gate reads the window, not
  the file: once the reset the refusal named has passed it stops applying, and
  `--force` is the only way past it while it stands. `status` and `hours` print
  the day's strike beside the budget reading.

- `export --doctor [NAME]` probes the vendor chat store instead of reading it
  (#38) and names the expectation it checked: the config root, the project
  and chat directories, whether `chat-meta.json` parses and whether
  `chat-messages.json` is the documented message array. It exits `0` when the
  store matches, `5` when the store or chat layout is missing and `7` when
  the layout changed, so a Freebuff upgrade that renames a file reads as
  "layout changed" rather than as an empty transcript with exit `0`. The
  probe needs no python3 and still answers for a project whose worktree is
  gone. The export area reads a committed, redacted 0.2.38 capture under
  `testdata/chat/` instead of a here-doc store, and the README says what a
  transcript holds, that its files are `0600`, that nothing is uploaded and
  how long casts and vendor chats survive.

- `attach NAME` grew the view-only and unattended forms (#29): `-r` /
  `--read-only` attaches with tmux's `-r` so no keystroke reaches the agent,
  `--detach-on-done [--timeout N]` detaches the client when the run writes
  `.agent-result` or the session is gone (exit `2` on the timeout) and never
  kills the session or its worktree, `--print` writes the tmux argv and exits
  so the construction needs no terminal, and a session read as `working` is
  named on stderr before the client starts.

- `wait NAME` wakes on a tmux channel instead of sleeping through its
  `--interval` (#31): `stop`, `gc` and the autostop reap signal
  `fb-done-NAME` after the kill, and a single-name wait blocks on it under
  `timeout`, so a finished session returns a wait immediately while the
  interval stays the bound. Several names keep polling (one channel cannot
  say which finished), and a platform without `timeout` keeps the old sleep,
  so the signal is an optimisation and the state read is still the answer.

- `completion bash [--command PATH]` prints a self-contained bash completion
  script and registers the spellings bash matches literally —
  `spawn-freebuff-agent`, `./spawn-freebuff-agent` and the absolute path it
  was run from — so `source <(./spawn-freebuff-agent completion bash)` in
  `~/.bashrc` completes the commands at the command position and only that
  command's flags after it, with `add|assign|status` after `pool`, enum
  values for a value-taking flag and file completion for anything else. One
  table in the new `src/11-completion.sh` is the single list it reads; a suite
  area checks it against the dispatch case and the flags `--help` documents,
  and it answers before the git lookup like `--help` (#346).

- Completion now offers the values, not just the flags (#347): the NAME a
  command takes completes to worktree names and live session names, `pool
  assign` to `slot-N`, `--base`/`--pr-base` to branches, tags and remotes,
  `--branch` to local branches, `--area` to the areas under `test/`, and
  `--source` to the four values `status` reads or the two `hours` and `models`
  read. Everything comes from local reads at Tab time — the worktree
  directory, one `tmux list-sessions`, one `git for-each-ref` in the
  `--root` checkout — and a missing source is an empty list, never an error.

- `completion zsh` and `completion fish` print from the same table (#348): zsh
  gets a `#compdef` script whose function walks the line the way the bash one
  does, registered for `spawn-freebuff-agent`, `./spawn-freebuff-agent` and the
  absolute path, and it says so when `compinit` has not run instead of failing
  silently; fish gets a block of `complete` lines generated from the rows, one
  registration per command name (fish matches a path by its basename, checked
  with `complete -C`) and five small functions for the reads it cannot do
  itself. `completion` with no shell, or one this tool does not write, names
  the three and exits 2. A suite area parses each script with its own shell
  when it is installed and prints `skip` when it is not, and the bash output is
  unchanged.

- `export NAME --from-record [--strip]` reads the session back from the cast
  `start --record` piped from the pane instead of the vendor's chat store,
  which can be pruned, renamed or absent on another Freebuff build (#36). The
  transcript drops ANSI escapes and needs no python3; `--strip` collapses the
  TUI's redraws (a carriage return replaces its line, a repeated frame prints
  once), while without it every frame keeps a line of its own so a tool output
  that only quotes an escape keeps its content. The raw cast is never
  rewritten, a cap the writer hit comes through as its `# truncated at N
  bytes` marker, and `--strip` alone is refused.

- `land NAME [--wait SECONDS] [--base REF] [--json]` lands a green PR without
  the seven hand steps: stop a live session, rebase, push, wait for the
  checks, ready a draft, squash-merge with the `(#issue) (#PR)` subject,
  fast-forward the root checkout and rebuild it, then close the issue with
  `gh issue close`. Every stop is a named refusal (`no-pr`, `behind`,
  `checks-failed`, `conflict`, ...), and a failure after the merge is
  `land=partial` naming the one step left (#341).

- A dirty root checkout is reported instead of waited on: a launch prints
  `root=clean` or `root=dirty paths=...` with a hint that a run edits its own
  worktree, and `status` names the same field when it is dirty. A stray edit in
  the root is what makes the next `git pull --ff-only` abort and what can ship
  in a later build (#342).

- `rebase NAME [--base REF] [--no-build] [--json]` replays a worktree's branch
  onto its base without a vendor session. The generated artifact is dropped
  when it is the only dirty path, since a rebuild is not work and a dirty copy
  is what makes `git rebase --continue` refuse a tree whose conflicts are
  already resolved and blame merge conflicts; anything else dirty is named in
  `reason=dirty files=...`. A conflict stops with `rebase=no
  reason=conflict files=...` and is continued by running it again, and after a
  clean replay `./build.sh` and `./build.sh --check` report the artifact
  themselves, committing `chore: rebuild the artifact (#N)` when it changed, so
  the branch is pushable without a manual stash (#325).
- The issue mirror also sets GitHub's own issue **Status**: a run that proved
  its brief moves the issue to `In progress` and a done moves it to
  `In review`, so the issue header and the repository board say what a
  subagent is doing without reading the `status:*` label. A refusal, a stop or
  a failure leaves the field alone, `--no-gh` skips it with the label, and the
  preview API's error is swallowed like every other mirror write (#334).

- A preflight timeout names the knob that fixes it: the probe gives a busy
  machine `FREEBUFF_PREFLIGHT_TIMEOUT=N` (default 5 seconds) instead of
  pointing at `FREEBUFF_BIN`, which cannot help when the client is fine and
  only slow, and the test asserts the message says so (#327).

- `.agent-result` can carry the PR's check verdict: `checks=pass|fail|pending`,
  written after `gh pr checks` rather than right after `gh pr create`, plus
  `checks_job=<the failing job>` when one failed. `status` prints both and
  `status --json` adds them; `sessions` names a row whose checks failed or are
  still pending under the table and keeps it out of `finished=`; `watch` exits
  `5` on a `done` whose checks failed instead of calling it finished, and does
  not accept `checks=pending` as pass. A result with no `checks=` line behaves
  exactly as it did (#320).
- A `done` result is checked against the branch it claims: `status` prints
  `result_check=ok|no-commit|commit-not-on-branch|commit-is-base` (with
  `reason=` when it is not `ok`), `sessions` shows the same verdict in a CHECK
  column beside RESULT and in `--json`, and the GUI card turns an unverified
  done amber with the verdict as a tag, so a result naming no commit of its own
  branch, another branch's commit, or the branch point it left `main` is
  visible instead of trusted. `state` and the exit codes are unchanged (#310).

- `status` dates a turn parked in the vendor's capacity queue: `queue_model`,
  `queue_position` and `queue_eta_s` come from the queue line, and
  `queue_since`/`queue_seen_s` from the transition ledger's queueing run, so
  the age of the wait survives the next poll; `status --json` carries all five
  as one `queue` object (`null` when the pane is not queued). A queue left in
  scrollback after a model switch still names the old model and stays
  `working` (#266).

- A launch or send that meets the vendor's hours overlay no longer stops: it
  dismisses the overlay, walks the model picker to a zero-hour entry, verifies
  the footer, and types the held text there. Every arrow step is checked, a
  `Paid plan` entry is never selected, and a model that refused an hour is
  remembered as costing hours even when its picker line says free, so   the next
  choice avoids it. An empty account budget now chooses a zero-hour entry
  instead of refusing the launch; a picker with none stops with `model=none`
  (#259).
- The served dashboard has a progressive page: `GET /live` paints every card
  from `sessions --json-lines --phases 1` through `gui --snapshot
  --progressive`, and `GET /api/live` streams the phase-2/3 patches as
  `application/x-ndjson`, one flushed line per field, so `GET /live.js` (from
  `gui/live.js`) can fill each `data-field` cell in place. `/live` is the only
  route that carries a script and a `script-src 'self'` policy, `/` and every
  other route keep the strict policy, and both reads are bounded by
  `RENDER_TIMEOUT`, whose overrun ends the stream with an error line instead
  of a hang (#242).
- `gui --snapshot --progressive` renders the card skeleton the phased page
  patches: every phase-2/3 value is an empty cell carrying
  `data-field="NAME:FIELD"` on a `data-name="NAME"` article, and the read is
  `sessions --json-lines --phases 1`, so the paint waits for no tmux or gh.
  Without the flag the page is unchanged and still carries no script (#241).
- On the served dashboard a card's heading is a link to that session's live
  view, so a tile is a door and not just a label; a row with no worktree has
  nothing to open and keeps its plain heading, and a `gui --snapshot` file has
  no `/session` route, so its bytes are exactly what they were (#248).

- The live pane view behind a card's heading is documented: `/session/<name>`
  is one `capture-pane` and never `sessions`, `?lines=` defaults to 55 and
  clamps at 300, `--session-refresh` defaults to 2 s and `0` turns it off, and
  a session that ends mid-page keeps its frame instead of an empty view. The
  threat model says what that view exposes to a token holder (#252).
- `status --json` and `sessions --json` read a session's history back from the
  append-only `.supervisor-transitions.jsonl` ledger: `since`, `attempts`, the
  last three `transitions` (time, from, to, evidence, attempt and action) and
  the dashboard `phrase` (`released, 3 retries, since 17:31`). A live read
  appends one whole line per state change with its evidence and attempt
  number, an unchanged poll appends nothing, and the ledger rotates to `.1` at
  1 MiB so it stays bounded; the GUI card shows the phrase without a second
  pane read, and a session with no ledger entries renders exactly as before
  (#261).
- `--queue-wait N` puts one bounded policy on the vendor's capacity queue for
  `start`, `send`, `reuse` and `watch`: wait up to N seconds (default 120)
  without a key, leave the model for a clean zero-hour entry, and re-send the
  held text, with the queue's ETA short-circuiting the first wait. Two
  switches per session at most, counted in `.supervisor-transitions.jsonl`,
  then `queue=exhausted model=... position=... waited=...s switches=2` and no
  more keys. Models seen queueing are remembered for the day in
  `.supervisor-models`, so `models --free` marks them `queue=queued` and a
  launch without `--model` prefers a clean zero-hour entry (#269).
- `send NAME --model TARGET TEXT` leaves a turn parked in the vendor's
  capacity queue instead of queueing behind it: Escape, `/model`, the same
  verified picker walk `start --model` uses, then the caller's text, reported
  as `queue=left from=... to=... steps=... switched=... sent=...` and only
  proof=turn-began counting as success (#268).
- `start --claims` checks the paths a session intends to edit with
  `concord check` before spending a worktree, fails with the claimant named,
  and records the paths in `.task.md`; the new `claims` command makes the same
  check over changed files for CI or a pre-push hook. Both are no-ops without
  Concord installed (#69).
- `tail NAME [--follow]` prints a session's pane for a pipe, a log file or a
  CI job without a TTY; `--follow` prints only the lines that changed,
  `--until done` stops when `.agent-result` appears, and a missing session is
  exit 5 (#30).
- `sessions --json-lines` streams the inventory as one JSON object per line —
  a row per session from the file-only fields, a patch per slow field as it is
  read, then a summary — so a reader can paint before the slow reads finish;
  `--phases 1|2|3` selects which reads run (#240).
- The README documents Concord as a second local store (#71): what
  `.concord/` holds, that it is local but not private, the `.gitignore` and
  `.git/info/exclude` rules that keep it out of commits, the telemetry that is
  on by default and the environment variables that turn it off, why prompting
  through Concord stays disabled, and what the `curl | sh` installer writes so
  it can be removed.

### Changed

- `status`, `sessions`, `probe` and the GUI take a state's word and colour from
  the one table in `src/15-model.sh`, and the new `states [--json]` command is
  the reader a renderer outside it gets: the GUI loads its badge text, its CSS
  classes and its terminal set from one `states --json` call at startup, and an
  unrecognised word renders as the table's `unknown` row. A new state is one
  table row plus one capture, with no renderer to edit; the drift check in
  `test/vendor-model.sh` fails when one spells a state of its own (#496, phase 4
  of #481).

- `finish`, `rebase` and `land` know about the merge queue (#478). ADR
  [0003](docs/adr/0003-merge-queue.md) has `main` taking a queue, and a queue
  tests the head its entry names: a replay and a force-push from a writer that
  ignores it leave the entry validating history nobody merges. All three ask one
  question — `gh api graphql` for `isInMergeQueue`, because gh 2.106's
  `pr view --json` has no such field — and a queued branch is refused as
  `reason=queued` with a hint naming the PR page, since `gh` cannot dequeue. On
  a base whose rules include `merge_queue`, `land` enqueues with `gh pr merge`
  and waits instead of replaying: the replay, the force-push and the `behind`
  retry are gone there, an entry the queue puts back is `reason=queue`, and a
  `--wait` that ends first is `reason=queue-timeout`. The answers fail open, so
  a base without a queue lands exactly as before.

- `unknown` now says *why* it is unknown, and the vendor's states live in one
  table (#482). `src/15-model.sh` is the only definition of the states
  `session_state` prints, the refusal sentences and the answers the account
  gives: the pane classifier, `session_state`, `state_is_terminal`,
  `state_class`, the refusal recorder, the strike ledger, `models` and `hours`
  read it, `REFUSED_RE` is derived from its refusal rows, and
  `docs/vendor-model.md` is the same table rendered by
  `scripts/model.sh`, which `./build.sh --check` compares. The words a caller
  sees do not change. `status --explain` gains `reason=` on `unknown`
  (`no-rule-matched`, or `refusal-unmodelled` with the sentence), and
  `status --json` carries it as `evidence.reason`. The new vendor sentence —
  `It breaks the usage policy (Automated loop) … It was not counted as a
  strike` — is a named refusal row (`kind=automated-loop`) instead of an
  unclassified pane: it reports `refused` and records no strike, which is the
  one classification change here, and it is the row doing it, not a caller.

- `deviceless` and `gui` answer a merge-queue build (#477). ADR
  [0003](docs/adr/0003-merge-queue.md) has `main` taking a queue, and a queued
  build is a `merge_group` event: a required workflow without that trigger never
  reports, so every merge would wait for the check timeout. Both jobs listen
  now, and `deviceless` says in its step that `--changed` belongs to a pull
  request only — a merge-group build has no base branch, so it runs every area,
  as a push to `main` does. `go-port` is a measurement and stays out, or a queue
  entry would wait on it.

- The `go-port` job runs the whole deviceless suite against `fbgo` only when a
  pull request's diff touches `go/`, `src/`, the artifact or `build.sh`; any
  other diff runs the areas it touches, as `deviceless` does (#461). Those four
  paths are the surface fbgo delegates on, and `--changed` maps `go/` to no
  area at all, so they keep the full run; a docs-only pull request used to
  spend 3m11s on ~4,000 checks whose answer could not move, and `go-port` was
  the last job every refresh waited on. A push to `main` and a manual run still
  check every area.

- `main` takes GitHub's merge queue instead of strict required checks and a
  hand rebase per merge, decided in
  [`docs/adr/0003-merge-queue.md`](docs/adr/0003-merge-queue.md) (#475). A
  queued PR is replayed onto the queue's own `gh-readonly-queue/main/pr-N`
  branch and `deviceless` + `gui` run once against the combined tip, so eight
  parallel PRs cost eight runs per workflow instead of the thirty-six the
  strictly-up-to-date ruleset spent on the night of 2026-12-01. The rule is not
  enabled by this change: the record carries the one `gh api` call, the
  `merge_group` trigger the two required workflows still need, and the
  `reason=queued` refusal `finish` and `land` must gain before an agent is
  allowed near a queued branch.

- The dashboard's index is decided in
  [`docs/adr/0002-dashboard-index.md`](docs/adr/0002-dashboard-index.md) (#445):
  the process that serves the page owns the file-only half of a row
  (`gui/server.py` today, the Go binary at #351's last slice), reads it natively
  behind a stat-keyed cache, and leaves every git, `gh` and tmux read to the
  CLI. A Node/TS server is rejected on the measurements in that record. Nothing
  observable changes: no flag, no `--json` shape and no runtime for the CLI.

- `GET /` is the progressive page, and the frozen one moved to `GET /full`
  (#442). The URL `gui --serve` prints used to be one full `sessions` read —
  minutes on a tree with 200 worktrees — with nothing painted until the last
  row; it now serves the phase-1 skeleton and its `/live.js` patcher, so the
  first card lands with the file-only read and the slow fields fill in place.
  The frozen page is not gone: `/full` is what `/` was, with the action forms,
  the `?gc=<key>` report and `--refresh`, and the two link to each other in the
  header (`frozen copy` from `/`, `live` from `/full`). `/live` stays as an
  alias, `--refresh N` now names the page it reloads (`refresh_page=/full` at
  startup) because `/` patches itself, and the gc report redirects to
  `/full?gc=<key>`.

- `/` paints from the server's own index of the worktrees (#458):
  `gui/server.py` reads the file-only half of a row itself — one `readdir` per
  worktree, one open per input that exists and the shared hours ledger once —
  behind a `(mtime, size)` cache, so a cold first paint is one 1.5 s read
  instead of the 9.9 s `sessions --json-lines --phases 1` subprocess the
  dashboard index decision measured at 222 worktrees (#445). The ten keys and
  their precedence stay the CLI's, as
  [`machine-readable-output.md`](docs/machine-readable-output.md) writes them
  down, so the page and `sessions` cannot disagree: `gui-test.sh` compares
  the index's row with the CLI's field by field, a second read opens nothing,
  and one changed input re-reads one row rather than the table. `/full` and
  `/api/live` still shell out to the CLI, and the git fallback for a `commit`
  no `.agent-result` names stays on `/full`.

- The `--help` index is grouped by the task a reader has — `launch`,
  `observe`, `review`, `data`, `setup` — with every dispatch command named
  once, the five flags every command shares (`--root`, `--json`, `--no-gh`,
  `--force`, `--help`) in one block instead of only inside each section, and
  three first steps; `help json` points at
  [`docs/machine-readable-output.md`](docs/machine-readable-output.md)
  rather than copying the shapes, and it is a topic, so `help all` is still
  the manual byte for byte. `test/help.sh` fails when a dispatch command is
  missing from the index or named twice, when a shared flag is not named
  exactly once, when an example's flag is not in that command's section, and
  when an index line is wider than 79 columns (#408).

- `--help` prints a short index instead of the 1,166-line manual (#407):
  `help COMMAND` (and `COMMAND --help`, `COMMAND help`) prints one command's
  text, `help env` and `help notes` the two closures, and `help all` the whole
  manual byte for byte. An unknown topic exits 2 with the command it probably
  meant. The manual is now one section per command in `src/12-help.sh`, and
  `test/help.sh` is the area that keeps it honest.

- `test/lib.sh` is split into `test/harness.sh` (the temp repo, the check
  helpers, the suite lock and the diff-to-area tables), `test/fake-tools.sh`
  (the fake gh, curl, concord, tmux, stty, freebuff and clock) and
  `test/panes.sh` (the captured panes), with `test/lib.sh` sourcing the three
  in that order. Every area still sources one file, and `--changed` treats the
  three as shared code so a fixture edit runs both suites (#141).

- CI runs the completion area's shell checks instead of skipping them: the
  `deviceless` job installs `zsh` and `fish` and fails when the area prints a
  `skip` line, so an emitter that stopped parsing merges red (#372).

- `wait NAME [NAME...]` blocks until the named sessions are over instead of
  guessing from a pane: `done` is 0, `blocked` 3, `failed` 4, a session that is
  gone 5, a `--timeout` 2 and a usage error 1, with `--any` returning on the
  first and `--all` (the default) reporting the worst of them. A resting prompt
  with no `.agent-result` is an agent between turns, so it is never a finish.
  It creates, sends to and stops nothing, needs no tty or tmux client, and
  prints one `name=… state=… elapsed=…s result=…` line per session at the end
  (`--json` for the object, `--verbose` for a line per poll, `--quiet` for
  nothing on success). `watch` keeps its idle window and exit codes and says in
  its help that `wait` supersedes its state follow (#28).

- `src/85-start.sh`, `src/88-views.sh` and `src/94-send.sh` are split into
  topic parts — the session cast, claims, start and resume; status, list,
  sessions, hours and models; the input commands and the lifecycle actor — so
  changing one command reads one part instead of a 2,500-line file. A pure
  move: no function body changed, the regenerated map and table name the new
  parts, and `--changed` maps each of them to the areas that tested the old
  part (#353).

- The runtime and distribution decision is recorded in
  [`docs/runtime.md`](docs/runtime.md): one Go multicall binary, read paths
  first, with the bash artifact kept as the oracle and the shipped tool until
  the last slice. The first slice is #370. Today's commands and install are
  unchanged (#355).

- Both suites run the shipped artifact as an executable instead of through a
  `bash` prefix, so the executable bit an install relies on is the one the
  tests use, and `FB_TOOL=/path/to/binary` points every area at another
  executable: a port runs these same areas against its own build instead of
  growing a second suite (#352).

- One transition table and one bounded actor now drive a lifecycle pane in
  `send`, `watch --retry-released` and `reuse`: an idle composer takes the
  message, the re-admitting released frame takes Enter then the message, and
  the released chooser, picker, hours/concurrent refusal, queue and working
  turn take no key that would spend hours or take over a session. `send` and
  `reuse` now recover the re-admitting frame themselves instead of refusing
  it, and `watch` reports the state it reached with
  `state=released-retry attempts=N/M verdict=exhausted` on a spent budget
  (#258).
- The brief a subagent is given sends it to CI for the full pair: run the areas
  the change touches (`--changed`, the selection a pull request's CI re-runs),
  commit, push, open the PR and read its checks, instead of spending the
  phone's CPU on the pair again "for the commit". The pair stays the local
  fallback for when CI cannot answer, and the resume prompt and
  `--help` say the same (#287).
- `status` no longer walks every worktree's cast for the project-wide total
  (#450). One row paid for every cast on the tree — 1.1 s when the machine was
  quiet and 4.7 s under load, on a hundred casts — so `status --json` keeps
  `cast_total_bytes` and reports `null` (the "not read" value these objects
  already use). `recordings` still reports the disk as `casts=<n>
  total_bytes=<n>` and in `--json`, read in one `wc -c` pass instead of a fork
  per cast, and `record_disk_bytes` keeps its answer for the rest of the
  process.

### Fixed

- A refusal sentence no refusal row models reads `unknown` above the resting
  prompt instead of `idle` (#491). The envelope check ran after the
  resting-prompt rule, so a vendor answer that named no kind was claimed by
  the composer below it and a refused turn looked finished. The check now
  runs before that rule when the frame carries an envelope line; a counted
  strike is still `refused`, a busy marker, a queue, a release or a picker
  still wins, and a frame with no envelope line classifies as it did. The
  corpus carries the resting shape beside the mid-turn one, and both mutated
  captures prove the area red when the sentence's verdict moves.

- `gui --snapshot` names the FILE it needs instead of swallowing the next flag
  (#470). `--snapshot --progressive` took `--progressive` as the path and
  reported `dirname: unrecognized option '--progressive'` from inside the
  render; a flag-shaped word is now refused with the working spelling, and
  `--snapshot` with no value refuses too rather than shifting past itself.

- `runner-areas` proves `--areas` on `suite-lock` instead of `build-sync`
  (#452): the nested run repeated `build-sync`'s first check, the manual's
  render in `./build.sh --check`, so one failed render failed two areas of
  one job — the nested run failed on one CI attempt and passed on the next
  while the same tree passed — and a test ran a whole build inside a suite.
  The proof is the same: a real area, run on its own through the real
  runner, printing `source=areas` and its own count of 39 checks rather
  than the suite's. The nested run is now told the artifact check this run
  already answered, as a `--jobs` child is, so it repeats no render.

- `build.sh --edited` reads the changed names on a here-string instead of a
  pipe (#452): `printf ... | grep -q` let the reader exit at the first
  match, and under `set -o pipefail` a printf still writing failed the
  pipeline — which read as "the artifact did not change". 7 of 10 runs on a
  long diff called a hand edit unchanged and passed the commit, and the same
  tree passed on a retry. The manual's render already reads its text that
  way (#443) and its failure was the CI log that named this issue.

- `--json` escapes a pane in one pass per character class instead of one bash
  iteration per byte (#441): the loop's `${s:i:1}` is quadratic in the length,
  so `status NAME --json` spent 37 s of user CPU on a 77 KB pane and both
  `sessions --json` and the dashboard's `GET /` paid it. A quote, a backslash,
  a tab, a newline, a CR, a backspace and a form feed are now pattern
  substitutions, and the rest of the control range — which a pane usually does
  not carry — is one pass per code that is present. The output is unchanged.

- `land` retries a base that moves between the checks and the merge instead of
  refusing the very case it exists for (#438). Another PR merging after a green
  poll leaves GitHub answering "head branch is not up to date" and every other
  green PR in the wave became `land=no reason=behind` with a hint pointing at a
  tree that was fine. The race is now replayed — fetch the base, rebase onto
  it, rebuild the artifact, force-push with `--force-with-lease`, wait for the
  new head's checks, merge — up to `--retries N` (default 2), each retry
  printing `rebase=retry n=N` on stderr so a green run that did not merge its
  first head is visible. The capped attempt is still `reason=behind`, and its
  hint says the checks passed and the base moved rather than reading the PR.

- `start` adopts the worktree a failed launch left behind (#434): a launch
  that dies before the client starts keeps its worktree and branch, and both
  commands then refused it — `start` because the worktree existed, `resume`
  because a clean tree with no commit of its own has nothing to finish — so
  the name stayed unusable until someone removed the worktree by hand. A
  worktree on the requested branch with a clean tree, no commit of its own, no
  `.supervisor-hour` record, no `.agent-result`, no warm marker and no live
  `fb-*` session is adopted by the same `--name` and `--branch`, since nothing
  ever ran in it; anything else still refuses, naming `resume`. The
  stale-tmux refusal, the failure that produces that state, now says the kept
  worktree is adopted by the retry instead of only saying it is kept.

- `rebase` never asks for an editor (#431): the environment has no `$EDITOR`,
  so a hand `git rebase --continue` stopped at `nano` with `there was a problem
  with the editor` even though the conflict was resolved, and left the replay
  mid-flight — the state a dirty `git status` reports as uncommitted work.
  Both the replay and the continue now run with `GIT_EDITOR=true`, and
  `docs/development.md` and the brief name the same form for continuing by
  hand.

- `land` no longer stops a live session whose run is not over (#425):
  `tmux has-session` says the session is live, not that the agent finished,
  so landing a name mid-task killed the run and merged whatever the branch
  held at that moment. A session whose `.agent-result` is absent or still
  working is now refused as `land=no reason=working`, with nothing rebased,
  pushed or merged, and the hint names waiting for the run and `--force` to
  stop a wedged agent anyway. A result that says done, blocked or failed is
  still stopped as before.

- A follow-up to a live session is no longer refused by the launch gap
  (#412): `send` to a running agent creates no slot and spends no new hour, so
  the spacing that keeps a wave of launches from reaching the vendor's
  automated-use detector never freezes the one channel a reviewer has to steer
  it. Such a send neither reads the clock nor moves it. `start`, `resume`,
  `reuse` and `pool assign` keep the gap, and the refusal names `--force` as
  the escape.

- A stale tmux server is named instead of `reason=no-session` (#396): a server
  that outlived a filesystem drop is alive and still lists its sessions, and
  every shell it starts dies in `getcwd` before the client runs, so the launch
  pointed at the vendor and kept an empty `.supervisor-client.err`. `start`
  and `resume` probe the server before launching and refuse with
  `reason=stale-tmux` and `tmux kill-server` named, so the one failure a user
  can fix with a single command no longer looks like one they cannot; a launch
  whose session vanishes mid-flight names the same reason.

- The HOURS cell and `status` name the source of a ledger reading (#393):
  `hours=0/21 age=1d source=footer` instead of a bare `0/21 age=1d`, so one
  pane's own drawing of a refused launch no longer reads as the account having
  no hours left. A reading made from a live pane this run is still printed
  without a source, `source=account` keeps the account's figure when that is
  what the ledger holds, and `stale=yes` keeps its #384 meaning.

- One vendor strike no longer becomes a streak (#388): the refusal was visible
  in `session_state=refused` but nothing acted on it, so the next issue was
  dispatched into the same automated-use detector. `.supervisor-strike` is one
  file for the account's day, every other refusal still behaves as before, and
  `.supervisor-strike` is excluded from the tree like the other ledgers.

- The hours ledger follows the account, and a stale reading is named (#384):
  `hours --source account` now appends its reading to `.supervisor-hours`, at
  most one line a minute, so `sessions` still shows the budget after a refill
  the machine never launched into, and a ledger reading older than an hour
  prints `hours=N/M age=… stale=yes` instead of reading like a live figure.

- `watch`'s timeout note says what its verdict rests on (#378): a poll already
  running finishes before an expired `--timeout` is honoured, so a 1s budget on
  a loaded runner can no longer report `state=unknown` with no scan behind it,
  and the line now carries `polls=`, `rule=` and `window_lines=` so an empty
  capture (`window_lines=0`) reads differently from a full window no rule
  claimed.

- `start --dry-run` prints no plan a real start would refuse (#375): the name
  and branch refusals now run before the plan, so a name that already has a
  worktree answers `worktree already exists: … on branch <actual> (not the
  requested <branch>)` and exits non-zero instead of printing
  `branch=<requested>` and 0. That mismatch was the second half of a silent
  dispatch: the plan named a branch the dispatch never touched, and the real
  start's refusal went to stderr.

- `land` names the branch the root checkout is on when its catch-up cannot
  fast-forward, and the hint that follows carries the two commands that fix it.
  A root on a local feature branch refuses `merge --ff-only` with a git fatal
  that says nothing about the branch, so the refusal used to cost a `git
  status` to read (#366).

- The `hint=` line after a `land` refusal is printed again: `land_stop` used to
  return 2 for a refusal, and the artifact runs under `set -e`, so the hint was
  dead code and every failure named its reason without the sentence that fixes
  it (#366).

- `land` polls an empty `gh pr checks` answer instead of refusing on it: right
  after the push GitHub has not registered a run for the new head and answers
  nothing, which is pending rather than unreadable, so `--wait` applies and
  the same command no longer has to be run twice. `reason=checks` is reported
  once the deadline is reached, and a PR with no checks at all still refuses
  as `no-checks` (#363).

- A `done` result whose branch adds nothing to its base is no longer `ok`: a
  replay of an already-merged commit reads `commit-already-merged` and a
  branch still at the base reads `no-own-commits`, with a reason that says the
  PR would merge nothing. One run reset its branch and amended an
  already-merged commit while `status` still said `result_check=ok` (#360).

- A launch whose client dies at once names the sessions that were already
  live: `others=fb-a` plus the hint that freebuff admits one interactive client
  per account, instead of only `disappeared before it reached raw input after
  0.0s` (#349).

- A launch whose client dies at once also quotes what the client printed: its
  stderr is kept in the worktree's `.supervisor-client.err`, so the refusal
  says `client=error: An unknown error occurred (Unexpected)`, and a checkout
  that could not be read (`getcwd:` / `Transport endpoint is not connected`)
  is named `cause=worktree-unreadable` with a retry hint instead of the elapsed
  time alone (#349).

- `rebase` commits the regions `./build.sh` rewrites along with the artifact,
  so a branch rebased over a conflict in the generated map block no longer
  passes `--check` locally and then fails CI with `stale=map` (#339).

- The CI-only suite policy (`--no-local-suite`, #311) now guards every test
  area, not only a run through the two runners: a direct
  `bash test/<area>.sh` used to walk past the gate and spend the phone's
  cores on a suite CI runs. The refusal lives in `test/lib.sh`, the one file
  every area sources, and the runners export the `--local-ok` opt-in for the
  run they were told to make (#319).
- A read no longer writes the hours ledger: `sessions` and `status` show a
  live pane's fraction without appending it, so an inventory leaves the
  file's bytes and mtime alone and a read-only root cannot fail the JSON
  read. The launch path is the one writer (`hours_note`), which keeps the
  observation a later inventory can show with its age (#232).
- The live view keeps a session's last frame instead of turning into a `409`
  when it ends: the route answers `200` with the frame it last rendered (or
  the `.agent-result` evidence when it never rendered one), a `session ended`
  banner names the state and when the result was written, the refresh tag is
  dropped, and Stop/Send are not offered for a run that is over (#249).
- `sessions` reads each row's branch from the worktree's own gitdir `HEAD`
  instead of running `git rev-parse` per row, which was 0.25s of every row's
  phase 2 across a large worktree set. A detached HEAD, an unreadable gitdir
  and the `HEAD` sentinel still fall back to the launch record (#230).
- `watch` reports the state it reached with a separate verdict instead of
  calling every non-done outcome a timeout: `state=working verdict=timeout`
  when `--timeout` stops it, and `state=released-retry attempts=N/M
  verdict=exhausted` when the retry budget is spent, at which point it stops
  once instead of polling on (#260).
- `gc` reaps a `record-writer` whose session is gone but whose pid file still
  names it, instead of skipping that worktree: a writer that outlives a session
  that died without `stop` kept a core busy for hours (#276).
- `start --model` names a promotional picker entry, which the frame draws with
  `·` separators and no `•`, so a zero-hour model is selectable instead of
  reported as missing (#271).
- The browser GUI documentation records the phased page: the field-to-phase
  table, what `/live` promises (first paint from the phase-1 read, patches
  after), and the fence that `gui --snapshot` and `/` still carry no script
  and no `script-src`. The threat model argues why the one same-origin
  `live.js` is acceptable where injected markup is not, and names its limits;
  `--help` and the README point at the `/live` URL and the `--progressive`
  snapshot opt-in (#244).
- `gui --serve` always states whether terminal links are on, off or missing —
  naming the ttyd it found — and probes ttyd on every render, so a binary
  installed under a running server shows up at the next reload (#254).

### Fixed

- A dashboard with hundreds of cards renders in about a tenth of the time it
  took (#449). `gui --snapshot` escaped every value, classified every state and
  read each `.agent-result` through a `$(...)` per value and per key — about
  twenty forks a card — so on a phone the renderer was the largest term left
  once the phased read was fast. Each card's result file is now read once and
  every cell is filled with `printf`, which takes 217 cards from 16 s to 1.5 s
  and the progressive page from 43 traced forks a card to 1. The markup is
  byte for byte unchanged, progressive `data-field` cells included.

- A progressive render no longer forks twice a card for the hours cell (#463).
  Every row `sessions` prints carries that cell — the ledger's figure with its
  age label and the source it was drawn from — and it was a `$(...)` holding a
  second `$(hours_age_label ...)` for the label, so on a real tree, where every
  row has a ledger line, the `--json-lines --phases 1` read paid two process
  spawns a card and the progressive page paid them before its first paint.
  The cell and its label are now filled into variables, the way #449 took the
  per-field forks out of the renderer: a 60-row tree whose rows carry a brief,
  a launch log, a result and an hour record goes from 141 to 21 traced clones,
  and the markup, the `--json-lines` stream and the table are byte for byte
  unchanged.

## [0.1.0] - 2026-11-29

The first baseline, written from the tool as it stands rather than replayed from
the commit log.

### Added

- `start` creates `.worktrees/<name>` on a new branch and launches Freebuff in
  tmux session `fb-<name>` at 180x55 with the brief in `.task.md`; `--base` and
  `--pr-base` keep the branch point and the PR base separate.
- A launch reports `started=yes` only once the pane proves the brief was
  submitted: `--submit-timeout` expiry reports `sent=no` and stops the session
  instead of retyping the brief.
- `status`, `sessions` (`ps`), `watch` and `monitor` classify a session as
  `idle`, `working`, `done`, `blocked`, `failed`, `refused`, `unknown` or
  `missing` from the pane, `.agent-result`, the Concord state source and the tmux
  inventory, with the evidence behind each verdict.
- `stop`, autostop (`--auto-stop`) and `gc` end sessions and leave the worktree
  and the branch in place for review.
- `hours` and `models` read the remaining budget and the model list from the pane
  or the account API; `start --model` picks a model in the TUI picker and refuses
  one the remaining hours cannot pay for (#133).
- `pool` slots (#131): long-lived `slot-N` worktrees whose checkout moves between
  tasks with `pool assign`, and a review worktree spun out for the old task.
- `reuse` and `send --new` reuse a live session with `/new`; `send --resume`
  delivers a follow-up to a stopped session after resuming its worktree
  (#204, #203).
- `record` captures a session as an asciicast, `recordings` lists and prunes the
  captures, and `replay` seeks to a supervisor event inside one
  (#180, #181, #206).
- `export` reads the local chat store and writes the conversation as text,
  markdown or JSON.
- `gui --serve` serves a read-only page and POST actions from `gui/server.py`;
  the static snapshot is one HTML file.
- `finish` commits a dead worktree, merges, rebuilds, runs the area gate, pushes
  and opens the PR, and refuses while the tree is dirty or the gate fails.
- `--json` machine-readable output on the read commands, and
  `monitor --file-issues` filing one issue per stuck session with dedup.

### Changed

- `spawn-freebuff-agent` is generated from `src/`: `./build.sh --check` fails a
  stale artifact, and `--edited` names the part an artifact-only edit belongs in.

### Security

- Recordings and exports are redacted on read, with `--unredacted` to opt out.

### Fixed

- A full-screen TUI's cast is no longer empty until EOF: the builtin writer read
  lines, so a frame without a newline was never flushed (#207).
- A worktree path no longer leaks past the redactor when the normaliser rewrote
  its prefix into `<time>` (#212).

[Unreleased]: https://github.com/MBanucu/freebuff-agent-supervisor/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/MBanucu/freebuff-agent-supervisor/releases/tag/v0.1.0
