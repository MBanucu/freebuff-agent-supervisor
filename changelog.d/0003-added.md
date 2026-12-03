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

