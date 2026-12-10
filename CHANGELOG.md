# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

<!-- changelog:begin -->
Generated from the fragments in `changelog.d/` by `scripts/changelog.sh`:
`./build.sh` rewrites this region and `--check` fails when it is stale.
Add a fragment, never a line here.

### Added

- `android/`, a launcher that starts `supd dashboard` in Termux from the phone (#711): Start asks Termux's `RUN_COMMAND` service for a background `supd --root <root> dashboard --addr <addr>`, Stop kills only the dashboard at that address, and Open sends the page to the browser. It is a client of the daemon, not a second supervisor.

### Changed

- `supd dashboard` listens on `0.0.0.0:8766` by default (#713): a dashboard started on the phone answers another machine over the same address the phone uses, instead of needing an `adb forward`, a relay on the device or a reverse tunnel, and `--addr 127.0.0.1:8766` keeps it on this machine. The Android launcher carries the same default.

- `supd dashboard` serves the page over HTTPS and only over HTTPS, with a certificate the process signs itself and keeps in the root (#715): `.supd-tls.crt` and `.supd-tls.key` (key 0600) are reused across restarts, so a browser is asked once, and are re-signed when they are missing, unreadable, close to expiry or stop naming an address the machine has. The certificate covers localhost, the hostname and every interface address, and is signed as a CA as well as a leaf, so importing it as a user certificate on the phone removes the prompt; a real name and chain still belong to a proxy in front.

- `supd dashboard` sends a plain `http://` request on its port to the same URL over `https://` with a `308` (#717): the port tells a TLS handshake from a plaintext request by its first byte, so an old link opens the encrypted page instead of Go's `400 Client sent an HTTP request to an HTTPS server`. Nothing is served without TLS, and a `Host` the redirect cannot safely echo gets no redirect at all.
<!-- changelog:end -->

## [0.2.0] - 2026-12-06

The first release cut from the fragments: everything landed since the
0.1.0 baseline, folded in as it was rendered and then removed from
`changelog.d/`.

### Added

- `start` names a base that is behind its remote instead of handing it out
  (#529): when the local branch it would cut from is behind `origin/<base>` as
  the last fetch left it — the tool never fetches, because a fetch costs
  minutes on a phone — the launch prints `base=main base_behind=N hint=git
  fetch origin (or pass --base origin/main)` before the worktree is created,
  and `--json` carries `base_behind`. The count is 0 when the two are level and
  null when `--base` names the remote tip itself. It is a warning, not a
  refusal: a stale base still builds, and a phone that cannot fetch right now
  is not blocked. The `--slot` form inherits it through `pool assign`.

- the `go` job runs the arm64 binary it cross-compiles (#524): the step after
  `./go/build.sh --arm64` registers arm64 emulation and starts that binary
  twice — `--help` with `FREEBUFF_BASH_ARTIFACT` set, which proves an emulated
  arm64 process can exec the bash tool, and `recordings --json`, which is
  implemented in `go/` and therefore proves arm64 code runs. A build that
  compiles but does not start now fails the job that built it, instead of
  waiting for the phone run #370's gate asks for. The emulation is registered
  by `docker/setup-qemu-action` because the runner image no longer carries
  `qemu-user-static` (`apt` answers "has no installation candidate" on
  ubuntu-24.04), the binary runs inside an arm64 container, and a runner with
  no emulation reports `arm64-run=skipped reason=no-emulation` instead of
  failing.

- `rebase --push` lands the head its replay rewrote (#525): the replay
  changes the branch a PR names, so `git push --force-with-lease origin
  BRANCH` is what makes the PR report the head CI tests. The verdict carries
  it as `push=ok`, or `rebase=no reason=push` with git's own line, leaving
  only that push to run again with --push. Without the flag nothing is pushed
  and the `rebase=ok` line is followed by one hint naming that command, so a
  replay stays local by default; `--json` carries the same fact as `pushed`.

- `sessions` gets the instrument its phases promised (#509): with
  `FREEBUFF_DEBUG=1` it writes one `sessions: phase=N ms=… cpu=… rows=…` line
  per phase boundary to stderr, then the read's `total ms=… cpu=… rows=…
  worktrees=… running=…`, so a slow read on a loaded host names its phase
  instead of needing a hand profile — and the CPU column says whether that
  phase worked or waited (#513). stdout, `--json` and the table are unchanged,
  and nothing is timed unless the switch is on.

- `./build.sh` renders the three completion fixtures (#507): `test/fixtures/completion/{bash,zsh,fish}.txt` are generated by the artifact the build just concatenated, normalised the way `test/completion.sh` normalises them, and `--check` reports a stale one as `stale=completion file=test/fixtures/completion/<shell>.txt` beside the other generated regions. A flag row that changes a script used to be three diffs CI reported with no command that writes them; one `./build.sh` now rewrites them.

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

- `supd models [--json]` lists the picker's catalog from the account, with no
  session and no tmux: it reads `default.authToken` from the client's
  `credentials.json`, `GET /api/v1/freebuff/models`, and the prices and daily
  pools in the session body. Each row prints
  `model=NAME price=P free=yes|no|unknown`, then `models=N free=F
  source=account`; `--json` carries the key, price, free flag and recommended
  flag. A missing or rejected token is named instead of reading as an empty
  catalog. The MCP server exposes the same list as its `models` tool, and the
  dashboard's New session form offers it as a select with the same price and
  free labels, keeping the client default as the first option and falling back
  to the freeform box when the account cannot be read. This restores the
  account source the bash tool had (#135) after the Go port (#606).

- `supd`, the Go daemon that owns every session (#552): one process per
  machine, kept one by `$ROOT/.supd.lock` with `$ROOT/.supd.pid` naming the
  pid, the boot id, the start and the socket. Two daemons started at once
  give one server, and the second exits 0 naming the first; a lock whose pid
  is gone or whose boot id differs is taken over, with a line in
  `.supd.log`. `start`, `resume` and `stop` reach it over a temporary
  socket, and the store it writes atomically holds each session's worktree,
  tmux session, the brief hash `start --brief` was given, the model and last
  transition.

- `supd start` counts the live sessions before it spends a worktree
  (#552): at `--max-sessions N` it records `concurrent-session limit`
  against the session that hit it, prints that sentence and creates
  nothing, so no tmux pane is parked behind a slot nobody can see. That
  sentence is the daemon's own, not one the vendor gave: the vendor never
  saw the start. Only a sentence a worktree's `.refusal` already carries,
  which a later `start` or `resume` reads back, is the vendor's. The last
  refusal appears in `supd status --json`, which answers in one object
  — the daemon's pid and uptime, one row per session with `state`, `age`
  and `reason`, slots used and free, the refusal and the wave's next
  allowed launch — and `supd sessions` stays one read of the store plus one
  `tmux list-sessions`, so 262 worktrees is milliseconds rather than
  seconds. After a `kill -9` the next start rebuilds the same list from the
  worktrees and tmux and logs `recovered=N`.

- the lock, the store and the scripted start/refuse/stop round trip are
  tested by `go test ./...` in the `go` job (#552): over a temporary
  socket, with the test binary as a fake tmux, so no test depends on the
  vendor being reachable.

- `status --json` carries `account.slots` — `{used, known, unknown_reason}` — so
  a caller can read how many live sessions the machine sees, and why the
  account's cap is not a number it can schedule by: the vendor names the limit
  only when it refuses (#558).

- `sessions --count` prints `active=N` without a table: the same table-wide
  live count each row carries, so a consumer can read the number even when
  `--live` or `--limit` leaves no row to read it from (#570).

- `launch-gap` prints the launch history the machine already records: one row
  per proven launch with the UTC time, the seconds since the previous proven
  launch, the session, the model when the record has it and the refusal when
  the run ended in one, plus `--json`. It is read-only evidence for #533 —
  no vendor call, no new state file, no brief text (#577).

- `supd --http ADDR` serves `GET /status` on a loopback listener (default
  `127.0.0.1:0`), returning exactly the document `supd status --json` prints, so
  a client on the same device can read the machine without the socket. Every
  other path is 404 and every other method is 405; the bound address rides in
  `status --json` as `http` (#580).

- `supd` records every transition in `.supd-events.jsonl` and serves
  `GET /events?since=CURSOR`: one JSON line per `start`, `resume`, `stop` and
  refused mutation with a cursor that only grows. The cursor is the file's
  last line, so a restarted daemon continues it and an old reader never sees
  an entry twice; the file is capped at 1 MiB with the cursor preserved, and a
  corrupt line is skipped rather than failing the read (#581).

- `supd launch --dir DIR --model NAME` gives the daemon a second session kind
  (#590): the Freebuff client runs in an existing directory with no worktree,
  branch, brief or task. The store carries `kind=plain`, `dir` and `model`
  beside the state and lifecycle fields an agent row already has, and an agent
  row keeps its old shape. `sessions --json` and `status --json` name a plain
  row with its `dir` and `model` and no `worktree` or `brief`; a missing or
  non-directory `dir`, a model the client would reject, a missing client and a
  tmux that will not start each record the reason and create nothing. A daemon
  restart rebuilds the same plain sessions from the store and tmux, and one
  whose pane is gone reads `stopped` rather than `unknown`.

- the dashboard opens a terminal on a session (#593). With `--auth USER:PASS`
  the whole page sits behind basic auth and every row carries a `terminal`
  button: the browser attaches to that session's tmux window over one
  WebSocket, in front of a pty the dashboard process owns, and draws it with
  the xterm.js build embedded in the binary. Keystrokes reach the pane, the pty
  takes the browser's size, a resize is acknowledged with the size the pty
  really has, and closing the panel ends the client and the pty with it.
  `assets/vendor.json` records the version, url and sha256 of each vendored
  file and a test recomputes them, so the page works on a phone with no
  network and the build carries exactly the bytes that were reviewed. Without
  `--auth` the page stays read-only and the terminal route answers 403: typing
  into a live session is not something an unauthenticated listener offers. No
  Go dependency is added — the handshake and frame codec are in
  `websocket.go` and the Linux pty ioctls in `pty_linux.go` — so the daemon
  still builds on the phone with the standard library alone.

- `send`, `tail` and `attach` steer a live session (#603). `send NAME TEXT`
  types the caller's text unchanged, with the composer wait, the exact-bytes
  paste and the refusal rules `--text` already has, and `send --json NAME TEXT`
  answers one object with `session`, `sent`, `refused` and `reason`. `tail NAME`
  prints the pane's recent lines from `tmux capture-pane -p`, and `--follow`
  repeats that read every 250ms, printing only the lines it has not printed,
  until it is interrupted. `attach NAME` refuses an unknown or stopped session
  and otherwise runs `tmux attach -t fb-NAME` in the caller's process, so the
  daemon keeps serving every other session. Nothing parses a result, infers a
  finished turn or keeps a turn log: `state` is what the daemon recorded and
  the pane is the evidence.

- `wait NAME [--timeout 10m] [--idle 2s]` blocks until a session goes from
  working to idle, or answers `timeout=yes` after `--timeout` (#614). It polls
  the same one-capture `tail` read and holds no daemon state: a busy composer
  or `working...` must be seen first, then the at-rest composer must hold for
  `--idle`. Idle means awaiting input, not finished, and no result or turn log
  is read.

- `supd dashboard [--addr 127.0.0.1:8766]` serves a read-only browser view of
  every session on the machine (#616). The page lists each session's name,
  directory, model, liveness, state, age and a `working` / `idle` / `not-live`
  badge, and shows each live pane's text collapsed and HTML-escaped. It reads
  the existing daemon `status` and `tail` requests — no new daemon route, no
  daemon state, no writes — reuses the `wait` markers for its badge, refreshes
  every two seconds and binds loopback unless `--addr` says otherwise.

- `supd subscribe [--since N]` streams the journal on one long-lived connection
  (#620). The daemon registers the reader, replays the entries after `--since`
  and then pushes every journaled lifecycle event — `started`, `resumed`,
  `stopped`, `refused`, `sent` — at the moment it happens, in cursor order and
  in the same schema and order as `GET /events?since=N`. One JSON event per line, no polling and no second
  format; Ctrl-C closes it and the daemon forgets the reader. Each subscriber
  has a bounded queue: one that stops reading is dropped with a final error
  frame, leaving the daemon and the other subscribers untouched, and no daemon
  state is written for a reader.

- the daemon can watch a pane from tmux's own alerts (#621): `startPaneWatch`
  arms tmux 3.8's `monitor-activity`/`monitor-silence` options and
  `alert-activity`/`alert-silence` hooks for a session and returns `activity`
  and `silence` events until stop, which removes the hooks and the waiter and
  leaves the session alone. The watcher blocks in `tmux wait-for`: nothing
  sleeps, ticks or captures the pane to find out that it changed. It is an
  internal API; no verb, daemon route or page uses it yet (#622 does that).

- the dashboard terminal can leave the session's own size alone (#636). An
  attaching tmux client's size becomes the window's, so a browser re-wrapped
  the pane under everyone else; the panel now carries an `ignore size`
  checkbox, remembered between visits, that reconnects with `tmux
  attach-session -f ignore-size` and draws the session at the size it already
  has instead of fitting the browser. A resize from the page is not applied
  while it is ticked, and the terminal asks tmux for the window's size (content
  rows plus the status line it draws, so an attach no longer loses a row) and
  answers the page with it. Unticked, the browser sizes the session as before.

- the dashboard terminal has a `fullscreen` button (#640). It asks the
  Fullscreen API for the panel, so the terminal is alone on the display with
  the browser's address and navigation bars gone, and the button reads `exit
  full screen` until it is pressed again or Escape leaves it. The viewport
  changes on both edges of that transition, so the terminal re-fits and the pty
  is told the new size (unless `ignore size` is on), and closing the panel
  leaves fullscreen with it rather than leaving an empty fullscreen element
  behind.

- `supd adopt SESSION [--name NAME] [--dir DIR] [--model NAME]` takes a tmux
  session this daemon did not start under supervision (#643). The tmux session
  is renamed to `fb-NAME` if it is called something else, the working directory
  is read from the pane itself, and the row is written at once, so `send`,
  `tail`, `wait`, `attach`, `status` and the dashboard work on it without a
  daemon restart; `stop` ends it and takes the row with it, because an adopted
  session was never this daemon's to resume. The row is marked `adopted=yes` in
  the store, and a rebuild drops one whose pane is gone instead of leaving a
  `stopped` session nobody can bring back. A Freebuff running outside tmux
  cannot be adopted — supd supervises tmux panes and there is no way to take
  over a process in another terminal — and the verb says so.

- the dashboard starts sessions and follows them as they change (#645). A
  `New session` form (`name`, `dir`, `model`) sends the same `start` the CLI
  sends, over the daemon's socket, so the page inherits the slot limit, the
  launch gap and the refusal sentence instead of keeping a second copy of them;
  it needs `--auth USER:PASS` like the terminal, because starting a session
  writes to the machine. A row's directory and model also follow the session
  itself: on the pane watcher's silence event — the moment a `cd` or a `/model`
  has finished drawing — the daemon rereads the pane's own working directory
  (`#{pane_current_path}`) and the model from the client's status line, writes
  the store when either moved and journals the change, so the table updates
  without a reload and `status` stops reporting the model the session was
  started with. Nothing polls: a quiet pane costs nothing, and the refresh is
  driven by the events the watcher already emits.

- sessions left the table as if they had never run: a stopped row sat among
  the live ones with no screen left to look at. A session is now recorded while
  it runs — the pane watcher is already handed every byte the pane draws, so
  each run writes an asciinema v2 cast under `.supd-casts/`, named after the
  run rather than the session and continued, not restarted, when the daemon
  restarts mid-run — and a session that stops is archived rather
  than merely stopped (#647). Archiving is automatic, from `stop`, from a
  pane that dies, and from the rebuild after a restart; the row keeps its
  directory, its model and the path of its recording, `sessions` and `status`
  list only the sessions the machine has (`sessions --all` adds the archive),
  and `resume` brings a row back and records its new run separately. The
  dashboard gained the archive below the table: each row says when it stopped
  and, when it has one, offers `replay`, which plays the recording back in the
  terminal panel at the speed it was made, with pause/play and a progress bar
  that seeks. A recording is the only way to see a stopped session again: the
  pane, and the screen it drew, are gone.

- a session had to be named by whoever started it, and the names callers reach
  for — `work`, `test`, `agent-2` — are the ones a session list cannot tell
  apart. A name is now optional: `start` without one takes the codename the
  daemon is offering, an adjective and an animal in the shape every Ubuntu
  release has (`noble-numbat`, `mantic-minotaur`), shown as `suggested` in
  `status` and prefilled in the dashboard's new-session box, which no longer
  requires one (#653). The words are Ubuntu's own release codenames, downloaded
  once from distro-info-data into `go/supd/codenames.txt` and embedded, so a
  phone suggests names with no network; the generator pairs the two vocabularies
  freshly and checks each pair against every store row and every live pane, so a
  suggestion never collides and the pool of a few thousand outlives a phone's
  archive. `launch` is unchanged: it still names a session after its directory,
  because that name says where it runs.

- an agent had to block in `wait` or poll a pane to learn that another agent had
  finished a turn, and it had no way to reach another session from its chat. A
  session can now subscribe to another's idling: `notify --as SUBSCRIBER
  --session NAME` watches `NAME` through the same tmux pipe `wait` uses, and
  when the pane is back at its at-rest composer the daemon types
  `2026-12-04 23:34:42.123    agent-603 is idling` into `SUBSCRIBER`'s chat
  through `send`'s composer wait (#655). The same idle screen on a later
  silence is not a second turn, the pairs are state in `.supd.subscriptions`
  and are rearmed after a daemon restart, and `notifications` lists them. The
  subscriptions and `send` are also served as MCP tools by `supd mcp`, so an
  agent configures them from its chat: the subscriber is `--as`,
  `SUPD_SESSION`, or the tmux session the server was started in, and the
  daemon's socket is discovered above the working directory so one
  `.agents/mcp.json` works from a worktree.

- `send` had one speed: wait up to 90s for the target's composer. A message to
  an agent in a long turn therefore held the daemon's lock, outlived an MCP
  client's request timeout, and was refused without ever being typed. The
  caller now chooses (#659): the default `now` answers `session is busy` at
  once and types nothing, while `send --queue` (MCP `mode: "queue"`) records
  the message and answers `queued=yes session=NAME ahead=N` immediately; a
  daemon worker pastes it when that pane is next at its composer, in order and
  one message at a time, without holding the lock while it waits. Queued
  messages are dropped with a log line when the session stops or the daemon
  restarts.

- `send` had two choices: refuse a busy pane or wait for its composer. There is
  now a third: `send --force` pastes into the pane immediately, even mid-turn,
  for the caller that means to interrupt; MCP `send` takes `mode: "force"`
  (#661). The same refusal look and recording follows the paste, and the two
  other modes are unchanged: `now` (the default) still refuses a busy pane and
  `--queue` still delivers at the next idle composer.

- `supd mcp` exposes `spawn`: start a new session in an existing directory,
  optionally named, on a model, with an initial message. It answers with the
  session's name — the daemon's next free codename when none was given — and
  the pane is recorded before the tool answers, so an agent can hand off work
  without leaving its own chat (#666).

- A session that has not ended can be replayed from the dashboard (#691). A
  live row now offers `replay` beside `terminal`, and a live row with no
  recording says `no recording` instead of offering a button. The player reads
  the recording as it stands and stops at its last complete event, so the end
  of a live replay is "recorded so far"; clicking `replay` again re-reads the
  file so a reader can catch up without attaching to the pane. A replay stays
  read-only: no pane watch, no resize, no keys, and the store row is unchanged.

- The dashboard offers both replay players, selectable in the terminal bar
  (#693). The page's own xterm.js player stays the default; choosing
  `asciinema` loads the vendored asciinema-player bundle on demand and replays
  the recording with its WASM virtual terminal, whose seek rebuilds the screen
  without visibly fast-forwarding. Switching strategy while a replay is open
  restarts it in the other player, a live terminal attach stays on xterm, and a
  reader who never selects asciinema does not fetch its script.

- A recording's screen can be read at a given second (#695): `supd snapshot
  NAME [--at SECONDS] [--json]` draws the asciinema v3 events up to that
  second on the daemon's own fixed grid and prints the visible rows at the
  recording's geometry, with the end of the recording when `--at` is left out.
  The same answer reaches an agent as the MCP `snapshot` tool and a reader as
  the replay panel's `at` box and `snapshot` button, which shows the rows with
  a `save .txt` action and fetches the daemon's answer instead of rendering its
  own. A live session snapshots what has been recorded so far, an unfinished
  last line is ignored, and a cast whose header is not v3 is refused by its
  version rather than read with the wrong clock.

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

- the launch gap is documented as the precaution it is (#533). `--help start`,
  `docs/cli.md` and the refusal said a wave launched one issue at a time "is a
  burst the vendor's automated-use detector answers with a strike", a cause
  nothing in the repository recorded: on 2026-12-03 three launches inside
  twenty minutes — the last 172 s after the one before, while a third session
  was live — were all accepted with `submit=yes` and no strike, while the one
  refusal on record arrived **26 minutes** after the launch before it, six
  times the spacing the tool enforces. The default stays 600 s; what changes is
  the claim around it, which now says the number is not a measured threshold
  and carries the observation instead.

- A changelog entry is a fragment in `changelog.d/`, rendered by `./build.sh`
  (#534). Every pull request added its bullet to the same block under
  `## [Unreleased]`, so merging one made the rest of the wave textually
  conflicting in the changelog while their code did not overlap at all: #531
  was replayed twice and spent two full CI rounds on a four-line entry. A PR now
  adds `changelog.d/<issue>.md` — the section, then its bullets — and
  `scripts/changelog.sh` renders the Unreleased body from the fragments in
  issue-number order, so the same set always renders the same bytes whatever
  order the fragments arrived in. Two fragments are two paths and the wave
  merges without a replay. `--check` reports a forgotten rebuild as
  `stale=changelog file=CHANGELOG.md` beside the other generated regions, a
  fragment whose first line is not one of the six sections is refused by name
  instead of dropped, and the release commit folds the rendered entries into
  its version section and removes the fragments it folded in.

- `land` replays a branch only when the PR is BEHIND or conflicting (#542).
  It used to rebase and force-push every head it landed, and a force-push on a
  head that just passed starts a fresh CI round of 4–6 minutes, so a wave of
  parallel PRs paid a replay each for nothing. A head GitHub already finds up
  to date is merged as it stands; the verdict carries `replays=N` for the
  replays it made and `waited=Ns` for the checks it waited out.

### Added

- `land --dry-run` prints the plan and changes nothing (#542): `replay=` and
  `merge=` are the two decisions, with the check buckets the run would poll,
  and no session is stopped, no draft readied, and nothing replayed, pushed,
  merged or closed.
- `land --pr N` names the PR instead of finding it from the branch (#542). It
  is refused as `reason=pr-branch` unless the PR's head is the worktree's
  branch, because the replay pushes that branch, so a wrong number still
  cannot merge someone else's work.

- `sessions` sorts live rows first and then newest first, marks a live row with
  `*` in the table, and takes `--live` (only sessions that are not stopped) and
  `--limit N`, so the four rows that matter no longer sit in the middle of
  fifty stopped ones (#559).
- `sessions --json` rows and the stream's `done` object carry the table-wide
  `active` count, so a reader no longer recounts the rows (#559).
- A bare `status` no longer fails with a usage error: it renders the only live
  session when there is exactly one, prints `name=<n>` lines when there are
  several, and says `status: no live sessions` when there are none; `--json`
  answers `{"active": N, "names": [...]}` (#559).

- `start`, `resume` and `stop` refuse to mutate the machine while a live `supd`
  daemon owns it: the pid file is read, and the refusal names the pid and both
  ways out instead of creating a pane the daemon cannot see (#585). A machine
  that never ran the daemon behaves exactly as before, `start --dry-run` still
  prints its plan, and `send` is not gated.

- `supd` is session-only (#601, part of #600). `start NAME --dir DIR --model
  NAME` and `launch --dir DIR --model NAME [--name NAME]` share one start that
  runs the Freebuff client in the caller's directory; the daemon no longer
  creates a worktree or a branch, scans `.worktrees` on recovery, reads
  `.agent-result`, or asks git for the root and for an exclude file. The store
  row is `name/dir/tmux/model/state/at`; a file from before this change that
  carries `worktree=` is read as `dir=`, so a migrated session still resumes.
  Both reads answer `name`, `dir`, `model`, `tmux`, `live`, `state`, `age` and
  `reason` with no `worktree` or `brief`, and a row whose pane is gone reads
  `stopped`.
- `resume` and `stop` operate on the stored directory. A resume that brings a
  pane back still consumes a slot and the launch gap.
- Behaviour change: `supd` without `--root` uses the current directory instead
  of the enclosing repository, and the daemon's `.supd.*` files are left for
  the operator to ignore — the tool no longer writes `.git/info/exclude`.

- `wait`, `tail --follow` and `dashboard` are woken by events instead of timers
  (#622). The daemon shares one pane watch per session (#621) and streams its
  `activity`/`silence` alerts beside the journal's lifecycle events on the
  internal `watch` stream, so `tail --follow` captures the pane only when tmux
  says it changed, `wait` arms on a busy alert and captures once on the first
  silence after it — that one capture still checks the at-rest composer,
  because a pane is a screen, not an event — and the dashboard serves its page
  immediately and then updates it over Server-Sent Events. A lifecycle event
  updates the rows without reading a pane; a pane event captures exactly that
  pane and only then. `--timeout`, the already-idle timeout rule, the exit
  codes and the bytes printed are unchanged, no polling is left in the three
  readers, the page has no refresh tag, and nothing new is written to disk.
- `wait --idle` is gone: the quiet period `wait` waits for is the one tmux
  measures (`monitor-silence`), so a second client-side idle timer would be
  the poll this change removes. `wait --timeout` is unchanged.

- a recording stopped at 32 MiB, which a pane that redraws its whole screen
  reaches in about an hour and a half, so the tail of a long run was lost on a
  phone with gigabytes to spare. A cast now has no size cap: it is written for
  as long as the pane draws, and stops only when the filesystem holding
  `.supd-casts/` is below 10% free — the check runs once per MiB, a statfs that
  fails is not taken for a full disk, and `.supd.log` says when a recording
  ended early for this reason (#649).

- `start` and `launch` refused to run without `--model`, which made a session
  a two-part answer even when the caller had no preference and left the model
  to whatever the client's picker happened to hold. `--model` is now optional
  and a session that names none runs `DeepSeek V4.1 Flash Fast`, so the answer,
  the row and the journal all name the same model every time (#651). A model
  that is passed is still checked the way the picker would check it, and the
  dashboard's new-session form takes the same default: its model box is
  optional and shows the default as its placeholder.

- An idle notification is typed at once instead of waiting for the subscriber
  (#679): `notify` used to hold its idle line until the subscriber's composer
  appeared, which cost the line when the subscriber was mid-turn or on another
  screen: the only trace was a `ready-timeout` in the log. The line is now typed
  the way `send --force` types — immediately, into whatever the subscriber's
  pane shows — and the one look after the paste presses the released dialog's
  retry key. A line that arrives while the previous one is still being pasted is
  dropped with a log entry rather than delivered late, so a subscription never
  builds a queue.

- A session started without `--model` runs DeepSeek V4.1 Flash Efficient
  (#681): `defaultModel` is now `DeepSeek V4.1 Flash Efficient`, so `start`,
  `launch`, `spawn` and the dashboard's blank model field all land on it instead
  of the Fast variant. `--model` is unchanged, and a name that is given still
  has to be one the client's picker accepts.

- `go/bin/` is ignored, so the binary `cd go && go build -o bin/supd ./supd`
  writes no longer shows up in `git status` and cannot be committed by accident
  (#687).

- Session recordings are asciicast v3 (#690): the header names the geometry
  under `term`, and each event's time is the interval since the event before it
  rather than seconds since the recording started, rounded to milliseconds with
  the error carried forward. A session that was already being recorded when the
  daemon was replaced keeps its v2 file in its own clock, and replay reads both
  versions, so the archive's older casts still play.

### Removed

- six `.fuse_hidden*` files are untracked again (#306). They are the FUSE
  mount's placeholders for a file deleted while still open — overlayfs copies
  of the bash client #606 deleted, about 5 MB in all — and nothing reads them.
  The `git add -A` that shipped #607 swept them in after the same commit
  dropped `.gitignore`'s `.fuse_hidden*` rule, so the tree stops carrying them
  here.

- the bash CLI is gone (#606). `spawn-freebuff-agent`, `src/` (36 parts),
  `build.sh` and its generated artifact, the deviceless shell suite and its
  fixtures, the HTML dashboard (`gui/`, `gui-test.sh`) and the `fbgo` spike
  (`go/main.go`, `export.go`, `recordings.go`) are deleted. The repository has
  one implementation: `go/supd`.
- with the bash tool went the git surface: `start`'s worktree and branch,
  `finish`, `land`, `rebase`, `reuse`, `gc`, `pool`, and every read of
  `.worktrees`, a branch or a pull request. No code in the repository invokes
  `git`; a test in `go/supd` fails if a production file names it.
- the commands that only the bash tool answered are gone: `watch`, `autostop`,
  `hours`, `probe`, `models`, `styles`, `list`, `states`, `wait`, `notify`,
  `claims`, `recordings`, `replay`, `export`, `record`, `completion`, `gui`.
  Each belonged to a surface this tool no longer owns; ask for one back as its
  own issue.

### Changed

- the `deviceless` CI job runs `go test ./...`; the required `gui` job name now
  runs `gofmt` and `go vet`. Both answer merge-queue builds.
- the changelog is spliced by hand from `scripts/changelog.sh`; there is no
  build to render it.

### Fixed

- the tmux staleness probe no longer reads a healthy server as stale (#530).
  The throwaway session it starts was created without a size, so its pane was
  80 columns wide and `pwd` wrapped while this repository's worktree paths are
  longer than that: the path never appeared on one line, the probe could not
  match it and `start` refused with `reason=stale-tmux` — whose named recovery,
  `--restart-tmux`, kills every `fb-*` session on the server, including the
  ones still working. The probe now asks for a 300-column session, and the
  fake tmux wraps its pane at the width it was given, so a probe that stops
  asking for the width fails the launch checks instead of passing them.

- the `Driven by another agent` refusal is modelled `strike=yes` (#522). The
  same sentence ends both `It was not counted as a strike` and `It counts as
  strike 1 today`, and the row said `no`, so a strike the account had already
  charged was never written to the ledger and `strike_read` kept answering
  nothing. Both endings are captures under `testdata/vendor/`, and the number
  the sentence carries is what decides, which is the rule `scripted` has
  always used.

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

- `sessions` stops paying `git status` again for a row it already judged
  (#528): one such call in a stopped worktree measured 16 s on the phone mount
  this tree lives on, and phase 3 pays it once per row an idle stop left with
  no result — two such rows were 32 s of the command's 45 s of git. The
  verdict is kept in `.supervisor-stalled` beside the stop line it was read
  for, so a row whose log has not moved is answered without git and anything
  else asks exactly as before. The rows, the `key=value` summary and `--json`
  are unchanged. The per-worktree file reads (58 s of the same listing) are
  the next slice.

- a steer queued behind a running turn is no longer reported as delivered when
  the turn outlives the session's hour (#537). `send`'s `proof=queued` is the
  transport's acceptance and not the agent's: the text waits behind the turn,
  and a turn that outlives the hour takes it with it without a word. The queued
  send now records the steer in `.worktrees/<name>/.supervisor-queued` — its
  hash, its first words and the text itself in `.supervisor-queued.text` —
  `status` and `sessions` mark the row `queued=pending`, `stop` and `watch` log
  `queued=lost name=... text=...` when the session ends with it still queued,
  and a pane that later draws the text as a submitted turn clears the record as
  `queued=delivered`. `resume` names a lost steer and `resume --resend` types
  that text again and clears the record, and `send --json` carries `queued` and
  `delivered` separately, so `queued=yes delivered=no` is visible to a script.

- a session long enough to reach `--record-max-bytes` no longer loses its
  cast: the writer rotates into `session.cast.2`, `.3` … instead of stopping,
  each part carries the same header and a marker naming the next, `stop` gzips
  every part, and `.agent-result`, `status`, `recordings` and `replay` report
  and read the whole turn with its `parts=<n>` count (#538).

- A head GitHub creates no run for no longer leaves an agent polling out its
  hour (#543). Event delivery for `pull_request` is not guaranteed: #527 and
  #541 both had an empty `gh pr checks` answer until a second push produced
  the three runs. The brief now names the whole path — wait for a run on the
  head commit, push once more (`git commit --allow-empty -m "ci: trigger"`),
  and when the head still has no run note `ci=none head=<sha>` on the PR and
  finish — so the failure is in the text an agent follows rather than in it
  noticing the silence. `checks=none` is a value of its own: `status` prints
  it, `status --json` carries `"checks": "none"`, `sessions` names it beside
  the table (`checks=none name=<name> job=-`) and leaves it out of
  `finished=`, and `watch` logs `state=done checks=none ci=none` in the
  session log and exits `0`, so a script can tell "no run" from "not started"
  and a reviewer sees why the run ended without a green check.

- The daily vendor probe has a second path: `vendor-probe` also runs after a
  `deviceless` build on `main`, and skips itself when the newest probe run is
  younger than a day, so #481's "within a day" detector no longer depends on a
  schedule that had never fired (#544).
- `status` and `sessions` print the probe schedule's own health —
  `probe=fresh age=3h`, `probe=stale age=27h` or `probe=never age=-` — read
  from the newest `vendor-probe` run, so a quiet detector is visible where the
  hours and the vendor state already are; a machine without `gh` or a
  `--no-gh` read prints nothing, and `status --json`, `sessions --json` and
  the stream's `done` object carry the same answer with a null age when there
  is no run (#544).

- `go/` resolves command names with `os.Stat` instead of `exec.LookPath`, which
  calls `faccessat2` — a syscall Android's seccomp policy blocks, so the
  `linux/arm64` binary died with `SIGSYS` before it answered anything on
  Termux. `bashArtifact`, `gitTopLevel`, `output`, `execOK` and `tmuxBin` now
  resolve through `lookPath` and hand `exec.Command` absolute paths, so no
  delegated call consults `PATH` itself. `go/*.go` contains no `exec.LookPath`,
  and the `go-port` job fails if one is added back.

- A slot refusal no longer poisons the brief ledger: the concurrency overlay is classified as retryable, so the same brief can be dispatched again once a slot frees, and the session is stopped to release it (issue #556).

- `start --auto-stop` launches its watcher through the interpreter that is
  running the file (`"${BASH:-bash}" spawn-freebuff-agent …`) instead of through
  the artifact's `#!/usr/bin/env bash` line. On Termux, where `/usr/bin/env` does
  not exist, the old spawn died with `setsid: failed to execute …` and the
  finished session was never stopped: it stayed live and held its vendor slot
  until someone noticed.
- `start` says `autostop=failed pid:N reason=did-not-start` on its output when
  the watcher does not survive its own launch, instead of leaving one `setsid:`
  line in `.supervisor.log` that no read prints.

- `supd` records its runtime files in the checkout's `.git/info/exclude` when it
  starts, so running the daemon no longer leaves `git status` reporting
  `.supd.pid`, `.supd.lock`, `.supd.sessions`, `.supd.log`, `.supd.refusal` and
  `.supd-events.jsonl` as the agent's untracked work (#588). The exclusion is
  best-effort, idempotent, and a root that is not a checkout starts as before.

- `start`, `launch`, and MCP `spawn` recorded `--model` but never applied it,
  so a session launched on the client's inherited model while its row claimed
  the requested one. The daemon now drives the client's `/model` picker before
  typing anything, walks to the requested name, reads it back off the status
  line, and restores the global `freebuffModelKey` the picker moved. A model
  the picker does not offer refuses the launch and stops the pane instead of
  booking it under the wrong name (#599).

- `dashboard` turns each session row into a labelled card under 700px instead
  of squeezing a seven-column table into a phone width (#618). The desktop
  table is unchanged; the cards read their labels from each cell's `data-label`.

- `wait` reads the pane once at start and arms when that screen is busy, so a
  live `send` followed immediately by `wait` no longer times out (#626). The
  stream is opened first, so an alert that arrives after it is still caught;
  the alert `send` produced while typing is not needed, because the pane shows
  the turn that is still in flight. An already-idle pane still times out,
  `--timeout` and the output are unchanged, and there is still no ticker or
  repeated capture. The dashboard's `/events` stream was verified against a
  real pane: a pane alert changes the badge and the pane text, not only the
  lifecycle rows.

- The dashboard page remembers which panes were open before it applies an SSE
  update and reopens them after the panes region is replaced, so a lifecycle or
  pane event no longer collapses an expanded pane; a pane the reader closed
  stays closed (#627).

- The pane watcher reads the pane through `tmux pipe-pane` and a FIFO instead
  of tmux's `alert-activity`/`alert-silence` hooks and a control client
  (#629). Each chunk the FIFO delivers is one `activity` event and one debounce
  timer, reset by output, reports `silence`; tmux latches an alert per window
  until a client views it, so a detached pane alerted once and a live `wait`
  after `send` never woke. `stop` closes the pipe and removes the FIFO, the tmux
  session itself is left alone, a dead session still ends the channel, and no
  ticker, sleep loop or repeated capture is added. `wait` still reads the pane
  once at start (#626) and the dashboard still reopens an expanded pane (#627).

- the dashboard coalesces its event updates to at most one per 400 ms and pauses
  them for 1.5 s after a `pointerdown` on the panes (#630), so taps are not
  applied to a replaced pane. With ~11 updates/s a tap landed on a new node and
  a pane took many tries to open.

- `wait` no longer times out on a live pane whose client redraws its block
  cursor at rest (#633). #629 measured silence in bytes, and Freebuff keeps
  writing them: at its composer it rewrites the literal `▍` about once a
  second (40 text bytes in 10s), so `activity` fired forever and the silence
  debounce never ran out. Output is now compared on the screen: a chunk arms
  one `capture-pane`, a capture whose text changed is `activity`, a capture
  that shows the same screen is a redraw and is nothing, and `silence` comes
  once the text has stayed the same for the quiet interval. The block cursor
  blinks between its glyph and a space, so the capture normalises it before
  comparing, and the blink is not a change. A pane that draws
  nothing is never captured, a streaming turn keeps changing and stays
  activity, `tail --follow` still prints only new lines, and no ticker, sleep
  loop or capture loop is added.

- the `ignore size` choice is offered before the terminal opens, not only
  inside it (#638). Attaching is what hands the browser's size to the tmux
  window, so a checkbox in the panel could only be ticked after the resize it
  prevents; the dashboard now carries `terminal: ignore size` on the page, and
  the panel's box is the same preference, so either one applies to the next
  attach and a fresh profile no longer pays one resize before the choice
  exists. Toggling either box while a terminal is open reconnects at once.

- a `send` that never finds the composer no longer kills the pane it could not
  type into (#642). The timeout path killed the tmux session for every verb,
  which is what a `start` wants — a pane that never accepted text leaves no
  session behind — but a `send` is a message to a session that already exists,
  so it now reports `ready-timeout` and leaves the pane running. An adopted
  session made this visible: one `send` to a pane without a Freebuff composer
  took the whole session down.

- the idle-notification pairs are runtime state beside the checkout, like the
  store and the journal, but `.supd.subscriptions` was not ignored, so every
  subscription showed up as an untracked change (#657).

- a global `~/.agents/mcp.json` loaded in every session, but `subscribe` still
  refused: Freebuff starts an MCP child with a stripped environment, so neither
  `TMUX_PANE` nor `SUPD_SESSION` reached `supd mcp` and it had no subscriber
  name. The server now falls back to the session's working directory — Freebuff
  starts the child in the directory the daemon records for the session — and
  names the one live session that matches; two sessions in one directory stay
  unidentified rather than being guessed (#663). With `--root` naming the
  daemon, one home entry now serves every session.

- a client showing `This session was released` was treated as merely busy, so
  `send --now` refused and a queued or notification message waited out its
  timeout and was dropped. Every typed delivery now reads the bottom of the
  pane as a state: composer, busy, or released. A released client is repaired
  by pressing the retry key its own dialog prints (spaced by 8s, at most three
  times), and the message is typed at the composer that comes back. Markers are
  read from the bottom lines only, so an old composer in scrollback no longer
  makes a modal look ready (#665).

- a release that appeared only after the paste was answered `sent=yes` while
  the message sat in the client's saved draft, and only a manual Enter started
  it. The supervisor now treats that dialog as an undelivered message: it
  presses the dialog's Enter once (the client saved the text, so nothing is
  pasted again), waits for the released screen to go away, and reports success
  only then. A dialog that survives the retry fails the send instead of
  claiming delivery (#677).

- A wrapped status line no longer makes the directory's tail look like a model
  (#683): `paneModel` now reads the wrapped status block as one line: the rows
  above the `/model to change` marker, back to the composer's border, joined in
  order. On a narrow pane a long directory used to push its tail onto the marker
  row (`4YnEAsODcO · /model to change`), and a model without a
  ` • reasoning` field gave the reader no fallback, so a launch refused a picker
  that had chosen correctly and `sync` recorded the path fragment as the model.

- A chat transcript is no longer read as a session's status line (#685):
  `paneModel` anchors on the client's help line (`← for history · ? for help`),
  which is drawn under the status block, and requires the block's first row to
  carry the status line's ` · ` separator. A transcript that merely mentions
  `/model to change` was being joined into a model name, and `sync` wrote the
  sentence into the session row.

- A recording follows a pane that is resized while it runs (#699). The cast
  header now names the pane's content size — `window_width` by
  `window_height`, without the status row an attached client has — and the
  recorder writes a v3 `[interval, "r", "COLSxROWS"]` event when the size
  changes, asking tmux at most once per 500 ms and before the chunk drawn for
  the new grid. A daemon that restarts and appends to a cast emits the current
  size at once when it differs from the header. `snapshot` applies those
  events, so a screen taken after a resize is drawn on the new grid and its
  `cols`/`rows` are the size at that second; a recording made before this has
  no resize events and is still drawn at its header's geometry.

- The dashboard's new-session form no longer makes a narrow screen scroll
  sideways (#701). On a screen up to 700 px wide its fields take the row and
  the input and model select shrink to it, instead of an inline-flex label
  holding a select at its full intrinsic width and stretching the page.

- The dashboard's replay draws at the recording's grid, not the panel's
  (#703). A cast is one screen, so the page now sizes xterm to the header's
  geometry — `term.cols`/`term.rows` for v3, `width`/`height` for v2 — applies
  the recording's `r` resize events as it plays and seeks, and scales the font
  so that grid fills the panel instead of re-wrapping the recording at the
  panel's width. An 80x25 cast that used to end on a stale welcome frame now
  ends on the screen it recorded, and output after a resize event no longer
  plays early because the event's interval was counted.

- The asciinema replay's text no longer lands on its own grid (#705). The
  dashboard's `pre` rule — written for the pane text — also matched the
  player's internal `pre.ap-term-text`, and its `max-height:28rem` clamped
  that text layer to 448px while the block canvas kept the terminal's full
  height. Text rows were then laid out on a 448px grid and drifted away from
  their backgrounds and box borders by an amount that changed with the fitted
  font size, so a zoomed page looked wrong. The rule is now scoped to
  `#panes pre`, and the snapshot panel keeps its own background.
<!-- changelog:end -->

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

[Unreleased]: https://github.com/MBanucu/freebuff-agent-supervisor/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/MBanucu/freebuff-agent-supervisor/releases/tag/v0.2.0
[0.1.0]: https://github.com/MBanucu/freebuff-agent-supervisor/releases/tag/v0.1.0
