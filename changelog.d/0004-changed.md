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

