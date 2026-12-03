# Development

The map of this repository and the recipes for changing it. Read
[`AGENTS.md`](../AGENTS.md) first for the rules; this file explains where
things live and how a change lands.

Everything here is deviceless: both suites use a fake tmux and fixture panes,
so no Freebuff session, account slot, `gh` or network is needed. Neither suite
starts a real agent.

## The map

| Path | What lives there |
| --- | --- |
| `spawn-freebuff-agent` | The whole shipped tool, in one bash file: the help index and its sections (`usage`, `help all`), shared helpers, one function per subcommand (`start`, `status`, `sessions`, `hours`, `models`, `notify`, `gui`, `stop`, ...), and the subcommand dispatch at the bottom. It is **generated** — edit `src/` and run `./build.sh`. |
| `src/` | The source of truth, one part per area, in the order `build.sh` concatenates them; the generated table below names every part and the areas it owns. |
| `build.sh` | Concatenates `src/` into the artifact and checks it: `--check` fails when the shipped file or a generated region is stale (the completion fixtures and `CHANGELOG.md`'s Unreleased body are two of those regions, #507, #534), warns when the checkout is behind its own `origin/<branch>` (#402), `--edited REF` fails when the artifact changed against `REF` but no part did (and names the part from the banner above the edit), `--out FILE` builds elsewhere, and it renders `docs/cli.md` from the flag spec, failing `--check` when that reference is stale (#410). Bash only; the order of parts is the `PARTS` array. |
| `scripts/map.sh` | Derives the function map and the part table from the `src/` banners (#139); `build.sh` splices both between their markers. Not shipped. |
| `scripts/model.sh` | Renders the model table from `src/15-model.sh` (#482); `build.sh` splices the output into `docs/vendor-model.md` and fails `--check` when the page drifts. Not shipped. |
| `scripts/changelog.sh` | Renders the changelog body from `changelog.d/` (#534): one fragment per change, grouped into Keep a Changelog's six sections and ordered by issue number, so the same set always renders the same bytes whatever order the fragments arrived in. `build.sh` splices the region into `CHANGELOG.md` and `--check` names a stale render as `stale=changelog`. A fragment whose first line is not a section, or whose name carries no issue number, is refused by name rather than dropped. Not shipped. |
| `changelog.d/` | The fragments `scripts/changelog.sh` renders (#534): `<issue>.md` opens with its section and carries its bullets, so two PRs in a wave add two paths and neither needs a replay. The format and the rule are in its `README.md`, restated for a contributor in `AGENTS.md`. |
| `docs/cli.md` | The generated CLI reference (#410): one section per command, the flag spec's rows as a table. `./build.sh` writes it by running `help --markdown` on the artifact it just built, and `--check` fails when the committed file is not what `src/13-flags.sh` renders. Never edit it by hand. |
| `docs/vendor-model.md` | The vendor's state model for a human (#482): every state with its evidence and the events that leave it, the refusal sentences by kind, and the account's answers. The rows live in `src/15-model.sh`, `scripts/model.sh` renders them, and `./build.sh` fails `--check` when the page and the table disagree. Phase 0 of the [#481](https://github.com/MBanucu/freebuff-agent-supervisor/issues/481) epic. |
| `spawn-freebuff-agent-test.sh` | The deviceless runner. Sources `test/lib.sh`, then starts each area file in a process of its own, in order, and prints `ok N checks` plus one `area=<name> checks=N seconds=S` timing line per area on stderr (#218, #200). `--areas A,B` runs only those files and `--changed [BASE]` runs the areas a diff touches (#183). Before the first area it runs `./build.sh --check`, because every area calls the built artifact: an edit that was never built would otherwise test the old code and print `ok N checks` (#283). |
| `test/lib.sh` | The one file an area sources (#141): the `FREEBUFF_SUITE_CI_ONLY` gate, then `test/harness.sh`, `test/panes.sh` and `test/fake-tools.sh` in that order. |
| `test/harness.sh` | The harness: a temporary git repo per area process, `$TMP`/`$REPO`/`$WT`, the executable the areas run (`$TOOL`, overridable with `FB_TOOL`), `check`/`contains`/`json_ok`, the cleanup trap, the suite lock and the tables that turn a diff into areas. |
| `test/fake-tools.sh` | The fake tools, opt-in through `PATH`: the fail-closed `gh` stub, `curl`, `concord`, `tmux`, `stty`, `freebuff` and the clock, plus the `fake_*`/`launch_brief` helpers an area drives them with. |
| `test/panes.sh` | The captured pane fixtures, verbatim, with `pane_fixture`/`pane_corpus` reading them. |
| `testdata/panes/` | Real Freebuff 0.2.38 pane captures that are too large for a here-doc, one file per frame with provenance in its `README.md`. |
| `testdata/chat/` | The redacted 0.2.38 chat store the export area copies into its temporary config root (#38): two chats under `projects/exp-1`, with a user turn, an assistant turn, a tool call with output, an unknown block and an unknown message variant, and provenance in its `README.md`. |
| `testdata/vendor/` | The model's fixture corpus (#483): at least one tiny capture per state `src/15-model.sh` names, and a second shape where a rule's precedence decides the frame (#491) — a pane frame, an `.agent-result`, a `.supervisor.log` stop line — plus one account answer, each with its verdict (`# expect: state=refused strike=1`) on the first line, and the extension saying how it is fed. `test/vendor-model.sh` measures the whole directory against the table; provenance and the header vocabulary are in its `README.md`. |
| `test/fixtures/panes/` | The lifecycle corpus (#256): one labelled 180x55 capture per vendor pane state, with the marker and the key that cleared it in a header; read by `pane_corpus` in `test/panes.sh`. |
| `test/cli-json.sh` | Area: the CLI surface, the git exclude list, `--json` output and the remaining flags. |
| `src/13-flags.sh` | The flag spec (#409): one row per flag, the single list behind completion, the manual's options and `help --json`. |
| `test/fixtures/completion/` | The three generated completion scripts, byte for byte, so a rendering change is a reviewed diff (#409). Generated, not maintained: `./build.sh` renders them from the artifact it just built, in the same normalisation the suite diffs against, and `--check` reports a stale one as `stale=completion file=test/fixtures/completion/<shell>.txt` (#507). |
| `test/completion.sh` | Area: `completion bash` (#346) — the printed script, the words it registers, the candidates at each position, and the drift between its table, the dispatch case and the flags `help all` documents. |
| `test/help.sh` | Area: `help` (#407) — the index bare `--help` prints, one command's section from `help COMMAND` / `COMMAND --help`, `help all` as the whole manual and the sections it is composed from byte for byte (`HELP_ORDER` plus the two closures, #419), a section for every command the dispatch answers, the `env` and `notes` closures, the exit an unknown topic gets, `help --search` (#410), and the pager: a terminal pages, a pipe never does. |
| `test/export.sh` | Area: `export` — the committed fixture store, chat selection, the three formats, tool truncation, `--raw`, `--doctor` and its three outcomes, and the exit codes. |
| `test/snapshot-gui.sh` | Area: the static HTML snapshot, its escaping and `--watch`. |
| `test/state-evidence.sh` | Area: the `.agent-result` protocol, pane classification and its evidence, `--explain`, the Concord state source and its fallback, and the terminal-idle rule. |
| `test/vendor-model.sh` | Area: the vendor fixture corpus (#483) — every capture in `testdata/vendor/` classified through the tool and compared with its own header, a count check that every state the table names has a capture, the completed result's three checks verdicts, the refusal rows' strike cost and kind through the launch that records them, and two mutated captures that must read `unknown`/`refusal-unmodelled` in both shapes (`idle` once the sentence is dropped) and fail the header they used to satisfy. It also checks `states --json` against the table and the committed GUI fixture, and that no renderer outside `src/15-model.sh` spells a state of its own (#496). |
| `test/lifecycle-sessions.sh` | Area: autostop, `gc`, the `sessions` inventory, the warm pool, graceful stop, the capacity pre-flight, `start --claims` and the `claims` overlap check (#69). |
| `test/released.sh` | Area: the released-session overlay as `released`, `watch --retry-released` and its bounded Enter attempts (#177). |
| `test/tail.sh` | Area: `tail` — the one-shot pane tail without a TTY, the follow loop's new-line rule (prefix and overlap), `--until done`, and the exit codes (#30); also `attach`'s `--print` argv, its working warning and `--detach-on-done` (#29). |
| `test/brief-refusals.sh` | Area: the brief-hash ledger and the vendor refusal vocabulary and state. |
| `test/launch-gap.sh` | Area: the wave's spacing (#401) — the proven-launch record, a second launch inside `--launch-gap` refusing before tmux, a follow-up to a live session delivered inside it while a launch still refuses (#412), `--force`, the clock a refused or `--no-start` launch leaves alone, a `--dry-run` printing its plan inside the gap without moving that clock (#501), the gap read across processes, and `--launch-gap 0` disabling it. |
| `test/readiness-submission.sh` | Area: the readiness deadline and proof that the brief was submitted. |
| `test/wait-actions.sh` | Area: `gui --serve` — the read-only server, the POST actions and the ttyd route. |
| `test/wait.sh` | Area: `wait` — blocking on one or many sessions, the exit code each state deserves (0/3/4/5/2/1), `--any`, the timeout and the JSON rows (#28). |
| `test/hours.sh` | Area: the remaining hour budget, read from a live pane or the account API, and the paid-hour window behind `reuse`. |
| `test/model-choice.sh` | Area: the `/model` picker — `start --model`, its scroll search, `models` (pane or account source), and the client's global model key it writes. |
| `test/queue.sh` | Area: the bounded capacity-queue policy (#269) — the ETA short-circuit, the ledger's two-switch budget and its exhausted verdict, the zero-keys rules, `watch`'s own queue line over the `queueing` fixture (#270), and the launch's clean-model preference. |
| `test/recovery.sh` | Area: the state machine against the whole lifecycle corpus (#262) — the classifier's row per fixture, the passive states' silence, the released retry's keys and verdict, and the exhausted retry stopping once. |
| `test/reuse.sh` | Area: `reuse` / `send --new` — `/new` into a live session, the generation and result archive, the pane and hour guards, and the brief ledger. |
| `test/record.sh` | Area: the session cast (#180, #182) — `start --record`, the builtin writer's asciicast output and replay, the vendor recorder and its fallback, the byte cap, stop's gzip, the reuse marker, the fields status and `.agent-result` carry, redaction on read after `--unredacted`, and `recordings` pruning. |
| `test/replay.sh` | Area: the cast index and seek (#181, #206) — `recordings` rows, sorting and the stale cutoff, and `replay`'s seek, clip, skew, stripped text and no-player fallback. |
| `test/monitor.sh` | Area: `monitor` — the transition ledger, its rotation and mode, stuck and flapping reports, `--file-issues` filing and its dedup, `--once`, `--fail-on` and the flags it rejects. |
| `test/finish.sh` | Area: `finish` — committing a dead worktree, the merge and its conflict, the rebuild, the area gate, push and `gh pr create`, the refusals, `--dry-run` and `--json`; also `rebase` — the replay onto the base, the artifact it drops, the conflict it leaves and the rebuild it commits. |
| `test/pool.sh` | Area: the slot pool (#131) — `pool add`, the in-place branch swap, the seal gate, the per-task review worktree and its evidence, the generation bump, the finish gate and `pool status`. |
| `test/build-sync.sh` | Area: the artifact is what `src/` builds, the check fails when it is stale, `docs/cli.md` is what the flag spec renders (#410), and `docs/vendor-model.md` is what the state model renders (#482). |
| `test/runner-areas.sh` | Area: the runner's selection (#183) — `--areas`, `--changed`, the src-part table, and the lock and exit codes an area-only run keeps. |
| `gui-test.sh` | The second suite: curl checks for `gui/server.py`. It reuses `test/lib.sh` and prints `ok N gui checks`. |
| `gui/server.py` | The HTTP server for `gui --serve`, python3 standard library only. It paints `/` from its own [index of the worktrees](browser-gui.md#the-index) — the file-only half of a row, cached by `(mtime, size)` (#458) — and shells out to the CLI for `/full`, the action routes and `/api/live`, which stay the single source of git, `gh` and tmux. |
| `go/` | The #354 spike, **not shipped**: a throwaway `fbgo` that implements `export --format json` and `recordings --json` and execs the artifact for every other command, plus `parity-smoke.sh` and `.github/workflows/go.yml`, which runs the deviceless suite against it through `FB_TOOL` — the whole set when the diff touches the dispatch surface (`go/`, `src/`, the artifact, `build.sh`), the areas it touches otherwise (#461). Nothing in the artifact or the install reads this tree. `go/supd/` is #552's daemon: the singleton lock and pid file, the session store rebuilt from tmux and the worktrees after a `kill -9`, the budget that records its own refusal instead of parking a pane, and `status --json` in one read; its `go test ./...` runs in the same `go` job. The [runtime decision](runtime.md) makes it the seed of the Go migration. |
| `docs/runtime.md` | The #355 runtime and distribution decision: one Go multicall binary, read paths first, the bash artifact as the oracle, the Termux gate, and what changes for a user and a contributor. |
| `docs/adr/` | Numbered decision records. [`0002-dashboard-index.md`](adr/0002-dashboard-index.md) is the dashboard's index (#445): the serving process reads the file-only fields natively behind a stat-keyed cache, the measurements behind it, and why Node/TS was rejected. [`0003-merge-queue.md`](adr/0003-merge-queue.md) is `main`'s merge queue (#475): the ruleset as it stands, what a queued PR would run, the branch-ownership rule `finish` and `land` have to learn, and the one API call that enables it. `0001` is [`runtime.md`](runtime.md), which keeps its name. |
| `docs/freebuff-integration.md` | Research roadmap for MCP, hooks and completion notifications. Nothing in it is implemented. |
| `.github/workflows/deviceless.yml` | CI job `deviceless`: stubs `freebuff` on `PATH`, runs `./spawn-freebuff-agent-test.sh` — narrowed to the areas a pull request's diff touches, every area on a push to `main`, a manual run and a merge-queue build (#477). |
| `.github/workflows/gui.yml` | CI job `gui`: same stub, runs `./gui-test.sh`. |
| `README.md` | The user-facing reference: install, usage, behaviour, threat model, contributing. |
| `CHANGELOG.md` | The user-facing changelog, in [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) 1.1.0 format: `## [Unreleased]` first, then one `## [x.y.z] - ISO date` per release, entries grouped by Added/Changed/Fixed. Curated for a reader, never copied from the commit log. The `## [Unreleased]` body is **generated** from `changelog.d/` (#534): add a fragment, never a line, and run `./build.sh`. Not shipped in the artifact. |

`build.sh` concatenates those parts in the order it lists them, and each part
opens its areas with a `# ---- <area> ----` banner. The banners are the one
authority for the function map at the top of the artifact and for the table
below: `scripts/map.sh` derives both from them, `./build.sh` rewrites them
between the markers, and `--check` fails when either is stale. Add an area by
writing its banner, never by editing this table (`00-head.sh` carries the
shebang, the map and the constants and has no banner of its own).

<!-- map:begin -->
| Part | Areas |
| --- | --- |
| `00-head.sh` | — |
| `10-argv.sh` | argv and usage |
| `11-completion.sh` | completion |
| `12-help.sh` | help |
| `13-flags.sh` | the flag spec |
| `15-model.sh` | the vendor's state model |
| `20-discovery.sh` | tmux, freebuff and git discovery |
| `30-preflight.sh` | the preflight |
| `40-wakelock.sh` | the wake lock |
| `50-refusal.sh` | state files and refusals |
| `60-json.sh` | escaping and JSON |
| `70-evidence.sh` | state classification and evidence |
| `75-brief.sh` | the brief |
| `78-picker.sh` | the model picker |
| `79-model-key.sh` | the client's global model key |
| `80-mirror.sh` | the issue mirror |
| `81-cast.sh` | the session cast |
| `82-claims.sh` | claims |
| `83-start.sh` | start |
| `84-resume.sh` | resume |
| `85-status.sh` | status; the launch evidence report (#577) |
| `86-list.sh` | list |
| `87-sessions.sh` | sessions |
| `87-sessions-output.sh` | sessions output |
| `88-hours.sh` | hours |
| `89-models.sh` | models |
| `89b-probe.sh` | probe |
| `90-export.sh` | export |
| `91-watch.sh` | watch, autostop, notify, reap and gc |
| `92-gui.sh` | the GUI |
| `93-send.sh` | attach, tail, send and stop; the queued steer (#537) |
| `94-lifecycle.sh` | the lifecycle actor (#258) |
| `95-replay.sh` | replay: the cast index and its seek |
| `96-finish.sh` | finish; merge queue (ADR 0003, #478); rebase; land |
| `97-pool.sh` | the slot pool |
| `99-dispatch.sh` | the dispatch |
<!-- map:end -->

`.worktrees/`, `.supervisor-briefs.jsonl` and `.supervisor-hours` are runtime
state, explained at the end of this file. All three are ignored; none is
committed.

## The runtime decision

[`runtime.md`](runtime.md) records the #355 decision: one Go multicall binary,
landing in slices, with the bash artifact as the oracle until the last slice.
Until then this document's map, `build.sh --check`/`--edited`, the `src/`
parts and the two suites are still the rules for the shipped artifact. A Go
slice reads that page first, runs its area with `FB_TOOL`, and leaves the bash
artifact and the check count alone.

## Startup, measured

A bash script is parsed before its dispatch runs, so no `help` answer can be
printed before the rest of the artifact has been read: `--help`, `help
COMMAND`, `help all` and `help --search` all pay the same 732 KB parse first
(#351). #410 measured it instead of moving anything. On the four-core phone
this tree is developed on, `--help` took 0.07–0.10 s before the paging and
0.09–0.10 s after it, so the pager did not change what it costs; `help all`
takes 2.6 s and the build's `help --markdown` render about 4.2 s, the one new
cost, paid once per build. Paging itself adds one fork on a terminal and none
in a pipe, which is the only place it could have shown. A faster answer needs
the dispatch in front of the parts it serves — the Go multicall binary's job
in [`runtime.md`](runtime.md), not a bash reordering.

## How to add a subcommand

The tool is one shipped file built from `src/`, so a subcommand touches four
places:

1. **The function.** Add `cmdname() { ... }` beside the related functions in
   the part that owns the area (`src/83-start.sh`, `src/85-status.sh`,
   `src/90-export.sh`, `src/93-send.sh`, ...), then run `./build.sh`. The
   function map is generated from the banners, so the new function appears in
   it with no second edit; parse flags with the same `while [ $# -gt 0 ]` /
   `case` shape as its neighbours, reject unknown flags with `die`, and keep
   the output plain `key=value` lines. `--json`, when present, is additive and
   must not change the human output.
2. **The flag spec and the help section.** Add one row per flag to
   `flag_spec()` in `src/13-flags.sh`:

   ```text
   flag|SECTION|--flag[:KIND|=KIND][+]|DEFAULT|LABEL|LEAD
     the paragraph, two spaces in
   ```

   `SECTION` is the manual's section (`cmd` is that unless the command has
   forms: `gui snapshot`, `send resume`, `pool add`), `KIND` is the completion
   vocabulary, and the indented lines are the entry's paragraph. That row is
   the one place a flag is spelled: completion renders its `flag|` rows from
   it, `help SECTION` renders its option line and paragraph from it, and
   `help --json` emits it (#409). `LABEL` is the argument word the manual and
   `help --json` print beside the flag (`--claims PATHS`); `-` leaves it to the
   kind, which is what a row wants unless the kind reads wrong there, because
   a kind answers for completion first (#430). The section `*` holds the row
   every section prints last, `--help`; it has no completion row. Then add the section's synopsis and prose to
   `help_block()` in `src/12-help.sh` as a `cat <<'HELP'` heredoc followed by
   `help_flags 'SECTION'`, a fresh command to `HELP_ORDER` and `HELP_NAMES`,
   and a group line in `usage()` naming the task the command serves. The
   index's checks compare its words with the dispatch case, so a command that
   skips the group line fails `test/help.sh` (#408). Those rows also render
   into `docs/cli.md`, which `./build.sh` regenerates, so the reference needs
   no third edit. `usage_all` composes the
   same blocks, so `help COMMAND` and `help all` cannot drift apart, and
   `usage()` is the index bare `--help` prints. The parsers stay hand-written:
   `test/completion.sh` walks each command's case arms and names a flag the
   spec lacks and a row no parser accepts, so a flag cannot be parsed,
   documented and completable in three different shapes.
3. **The dispatch.** Add a case to the final `case "$cmd" in` block in
   `src/99-dispatch.sh`, for
   example `cmdname) cmdname "$@" ;;`. Existing aliases show the pattern
   (`list|ls`, `sessions|ps`); add one only when it helps.
4. **The tests, the README and the changelog.** Add checks to the area file
   that owns the topic — a new CLI surface belongs in `test/cli-json.sh`, a
   state rule in `test/state-evidence.sh`. Then document the command under the
   matching README section (`Usage`, `Inspect and control`, or the behaviour
   section it belongs to), and add its entry as a fragment,
   `changelog.d/<issue>.md` (#534), in the same PR rather than as a line in
   `CHANGELOG.md`.

Run the areas your change touches when you are done (`--changed`): that is the
selection a pull request's CI re-runs, and a diff of a shared file expands to
the pair. Push and read the PR's checks instead of running the pair again; the
pair locally is the fallback for when CI cannot answer. A new subcommand that
adds coverage raises the check count; state the new count in the PR. If you only
moved code, the count must be unchanged.

## How to add a check

Find the area that owns the behaviour:

| Behaviour | Area file |
| --- | --- |
| CLI flags, exclude list, `--json` shape | `test/cli-json.sh` |
| `completion bash`, its script, registrations and table | `test/completion.sh` |
| The help index, a command's section, `help all`, the topic closures | `test/help.sh` |
| A flag's row in the spec, its option line, `help --json` | `test/help.sh` |
| A parser arm, the completion table, the three scripts | `test/completion.sh` |
| Reading a chat from the store, the fixture, export formats, `--doctor` and exit codes | `test/export.sh` |
| Static snapshot, HTML escaping, `--watch` | `test/snapshot-gui.sh` |
| Result file, pane/Concord state, `--explain`, evidence | `test/state-evidence.sh` |
| The model against its fixture corpus, a state with no capture | `test/vendor-model.sh` |
| `autostop`, `gc`, `sessions`, graceful stop, capacity | `test/lifecycle-sessions.sh` |
| `start --claims`, the `claims` overlap check | `test/lifecycle-sessions.sh` |
| The released-session overlay, `watch --retry-released` | `test/released.sh` |
| Following a pane without a TTY, the follow loop's new lines | `test/tail.sh` |
| `attach`'s argv (`--print`), the working warning, detach-on-done | `test/tail.sh` |
| Brief ledger, refusals | `test/brief-refusals.sh` |
| The wave's launch spacing, its record, `--force` | `test/launch-gap.sh` |
| Readiness deadline, submission proof | `test/readiness-submission.sh` |
| `gui --serve` routes and actions | `test/wait-actions.sh` |
| Hours read from a pane or the account API | `test/hours.sh` |
| Model picker, `--model`, `models --source account`, the model key and its lock | `test/model-choice.sh` |
| Leaving a queued model: `send --model`, Escape, picker walk, re-send | `test/send-model.sh` |
| The queue wait, switch budget, exhausted verdict and its silence, `watch`'s queue line | `test/queue.sh` |
| Recovery from every corpus state, and the passive states typing nothing | `test/recovery.sh` |
| Transitions, the monitor ledger, stuck and flapping | `test/monitor.sh` |
| Finishing a dead worktree, its merge/conflict and the PR | `test/finish.sh` |
| Replaying a branch onto its base, the artifact and the stopped rebase | `test/finish.sh` |
| Pushing a replayed branch, `--push` and the hint without it | `test/finish.sh` |
| Slot worktrees, `pool add|assign|status`, the in-place swap | `test/pool.sh` |
| `reuse` / `send --new`, generations and the hour guard | `test/reuse.sh` |
| Session cast, `--record`, the writer's output and the byte cap | `test/record.sh` |
| Cast index rows, `--stale`, and `replay`'s seek and clip | `test/replay.sh` |

A check is one `check` call:

```bash
check test "$rc" -eq 0
check contains "$out" 'session_state=idle'
check json_ok "$out"
```

`check` increments the total and, on failure, prints
`FAIL <area>:<line> <command>` using its caller. `contains` is a literal
`grep -qF`; `json_ok` parses with python3 when available and otherwise checks
the JSON shape and the absence of raw tabs and CR bytes, so it still means
something on a bare phone. More helpers (`fake_session`, `fake_clear`,
`fake_add_session`, `launch_brief`) are defined in `test/fake-tools.sh`.

To answer the common question directly: a check that `status --json` keeps its
round-trip fields goes in `test/cli-json.sh`; a check about what
`session_state` or the `evidence` object says belongs in
`test/state-evidence.sh`.

Do not create a new area file for one check. If the topic is genuinely new,
add a file with a one-line `# Area:` header, source `test/lib.sh` from it, and
add its name to `SUITE_AREAS` in `test/lib.sh` (the runner's single summary
line depends on that list).

## Running checks

```bash
./spawn-freebuff-agent-test.sh   # deviceless CLI suite
./gui-test.sh                    # gui server suite
```

While you edit, run only the areas your change touches, through the real
runner:

```bash
./spawn-freebuff-agent-test.sh --changed             # against origin/main
./spawn-freebuff-agent-test.sh --changed origin/main
./spawn-freebuff-agent-test.sh --areas monitor,reuse
```

Both print `areas=... source=...` before the header, so a log says what ran
(`areas=monitor,reuse source=areas`). `--changed` reads `git diff --name-only
BASE...HEAD` plus the index, worktree and untracked files, and maps each path
with the table below. A path with no single area — `test/lib.sh`,
`src/00-head.sh`, `testdata/` (except `testdata/vendor/`, which selects
`vendor-model`), `test/fixtures/`, the GUI suite, CI — prints `areas=all
source=pair` and runs both suites in order, because shared code can break
anything. An empty diff falls back to the pair too, so `--changed` never
reports a run that checked nothing; a docs-only diff prints `areas=none`,
except the generated pages (`docs/development.md`, `docs/cli.md`,
`docs/vendor-model.md`) and `CHANGELOG.md` with its fragments in
`changelog.d/`, which select `build-sync`.
`--areas nope` exits 2 and names the area. An area-only run takes the same
lock and header, prints the area-only `ok N checks` line and exits 1 on a
failed check. The pair is still the gate when CI cannot answer. CI runs only
the areas a pull request touches (`--changed "origin/$GITHUB_BASE_REF"`, #220)
and every area on `main`, where a red run is the signal that an area-only pull
request missed something. The `go-port` job selects the same way, except for a
diff that touches `go/`, `src/`, the artifact or `build.sh`: that is the
surface fbgo delegates on, and `--changed` maps `go/` to no area at all, so
those four paths keep its whole set (#461).

Every run also says what it cost, on stderr: one `area=<name> checks=N
seconds=S` line as each area finishes, then `suite=cli areas=N checks=N
seconds=S`. The `area=` line is printed by the area's own worker; the `suite=`
line is the run's, printed once by the parent, so a worker keeps its area's
lines and nothing that reads the suite sees a per-area total. `--areas` and `--changed` report the same way, so an area-only run
says what it cost too. stdout keeps the single `ok N checks` line, so nothing
that reads the suite has to change. The seconds are wall clock, so a loaded
machine shows inflated ones: they are for finding the slow area — a regression
names its area instead of adding a minute to a number — and never a gate
(#218).

Every area runs as `bash spawn-freebuff-agent-test.sh --no-wait --areas
<area>`, so it gets its own `$TMP`, fake tmux, `gh` stub and temp repo and
cannot see what another one left behind: a serial run is a pool of one, and
`--jobs N` is the same path with N workers at a time (#200, #222). The parent
keeps the suite lock, prints each area's stderr in `SUITE_AREAS` order whatever
the completion order was, and sums the counts into the one `ok N checks` line.
With `--jobs N` it starts the longest areas first (the order is a hint from the
`area=` lines, not a promise); a serial run keeps the declared order. The
default is 1, a serial run; CI passes `--jobs 4`.

Both runners take a shared lock
(`${TMPDIR:-/tmp}/fb-supervisor-suite.lock`), so worktrees that start a suite
at the same time queue rather than compete for the CPUs: the second run prints
`<suite>: waiting for another suite (pid N)` and starts when the first ends.
`FB_SUITE_LOCK_DIR` moves the lock, `FB_SUITE_LOCK_WAIT` caps the wait in
seconds (default 900, then it runs anyway and says so), and `--no-wait` skips
the lock entirely — which is what CI runs, because CI has its own machine. `./spawn-freebuff-agent-test.sh` is the command CI
runs and the one whose `ok N checks` line and exit status count. A few
area checks are timing-sensitive (the pane-idle waits), so an area run can
fail where the full suite passes; rerun the full suite before believing it.

### The src part -> area table

This mirrors `suite_area_src` in `test/harness.sh`, and `test/runner-areas.sh`
compares the two, so a row in one and not the other is a failed check. A part
neither names is `pair`.

| `src/` part | Areas to run |
| --- | --- |
| `00-head.sh` | pair (every area reads it) |
| `10-argv.sh` | `cli-json help` |
| `11-completion.sh` | `completion` |
| `12-help.sh` | `help` |
| `13-flags.sh` | `completion help cli-json` |
| `15-model.sh` | `state-evidence probe` (every area classifies a state; `vendor-model` measures the table against the corpus) |
| `20-discovery.sh` | `cli-json lifecycle-sessions` |
| `30-preflight.sh` | `cli-json` |
| `40-wakelock.sh` | `lifecycle-sessions` |
| `50-refusal.sh` | `brief-refusals hours model-choice launch-gap` |
| `60-json.sh` | `cli-json snapshot-gui wait-actions` |
| `70-evidence.sh` | `state-evidence queue recovery` |
| `75-brief.sh` | `readiness-submission brief-refusals` |
| `78-picker.sh` | `model-choice` |
| `79-model-key.sh` | `model-choice` |
| `80-mirror.sh` | `snapshot-gui` |
| `81-cast.sh` | `record replay` |
| `82-claims.sh` | `lifecycle-sessions readiness-submission` |
| `83-start.sh` | `launch-gap lifecycle-sessions readiness-submission model-choice` |
| `84-resume.sh` | `launch-gap lifecycle-sessions` |
| `85-status.sh` | `cli-json state-evidence lifecycle-sessions model-choice replay launch-gap` |
| `86-list.sh` | `cli-json state-evidence lifecycle-sessions` |
| `87-sessions.sh` | `state-evidence lifecycle-sessions hours launch-gap` |
| `87-sessions-output.sh` | `state-evidence lifecycle-sessions hours launch-gap` |
| `88-hours.sh` | `hours model-choice` |
| `89-models.sh` | `model-choice hours probe` |
| `89b-probe.sh` | `probe cli-json state-evidence` |
| `90-export.sh` | `export` |
| `91-watch.sh` | `released monitor state-evidence lifecycle-sessions recovery wait` |
| `92-gui.sh` | `wait-actions snapshot-gui` |
| `93-send.sh` | `reuse lifecycle-sessions send-model queue tail recovery` |
| `94-lifecycle.sh` | `launch-gap reuse lifecycle-sessions send-model queue tail released recovery` |
| `95-replay.sh` | `replay record` |
| `96-finish.sh` | `finish` |
| `97-pool.sh` | `pool` |
| `99-dispatch.sh` | `cli-json help` |
| `build.sh`, `scripts/map.sh`, `scripts/changelog.sh`, `changelog.d/`, `CHANGELOG.md`, `docs/development.md`, the artifact | `build-sync` |
| `test/<area>.sh` | that area |
| `testdata/vendor/` | `vendor-model` |

A quick syntax check that needs nothing installed:

```bash
bash -n spawn-freebuff-agent
```

`gui-test.sh` drives the server on `--port 0`, waits for the
`listening=` line instead of sleeping, sends curl requests, and kills every
server it started through the cleanup hook. It skips (with exit 0 and a
`skip gui server checks` line) when `python3` or `curl` is missing, because
the CLI keeps working without python3 and only the server needs it. On a
machine without them this is a skip, not a gui pass.

## Reading a failing run

Locally, a failed assertion prints:

```text
FAIL state-evidence.sh:24 contains ... result_pr=https://example.test/pr/1
```

The file and line are where the check is written, and the rest is the command
as it was invoked. If an unguarded command fails instead, `set -e` ends the
suite and the ERR trap in `test/lib.sh` prints:

```text
error: line 203 exited 1
```

That line number is in the area file being sourced at the time (the trap is
shared, so it does not name the file); the nearest `FAIL` line or the runner's
last area identifies it. If no `FAIL` or `error:` line appears at all, the
suite's last stderr write is the only remaining clue — that silent case is
what #32 fixed by adding the trap. When the harness is sourced by a one-liner
with no caller frame, the trap itself can end with a `BASH_LINENO[0]: unbound
variable` line; the `error: line ...` line above it is still the real one.

For CI, list recent runs and read the failed job's log:

```bash
gh run list -R MBanucu/freebuff-agent-supervisor --limit 5
gh run view <run-id> --log
gh run view <run-id> --log-failed
```

The jobs are named `deviceless` and `gui`, and both stub `freebuff` on
`PATH`; a failure in the stub setup is not a suite failure. `--log` prints the
whole run, `--log-failed` only the failed steps. Reproduce locally with the
same command the workflow runs (`./spawn-freebuff-agent-test.sh` or
`./gui-test.sh`) before changing anything.

## Continuing a rebase by hand

`rebase NAME` covers the whole loop: it starts the replay, stops on a conflict
with the files named, and continues the replay when you run it again after
resolving and `git add`ing them. Both halves run git with `GIT_EDITOR=true`,
because this environment has no `$EDITOR` and the rewritten message needs no
edit.

Continuing with plain git needs the same assignment on the command:

```bash
GIT_EDITOR=true git rebase --continue
```

A bare `git rebase --continue` reaches for `nano` and stops with `there was a
problem with the editor 'nano'` / `could not commit staged changes`, which
reads like a failed commit although the conflict is already resolved. It
leaves the rebase stopped mid-flight, and a stopped rebase is what `git status`
shows as uncommitted work. The assignment belongs on the command rather than
in `core.editor`: an exported `GIT_EDITOR` outranks the config, so a shell
that exports a failing one still stops.

## Fixtures and the shared harness

`test/lib.sh` is the one place for:

- the temporary git repo (`$REPO`, one per area process, since every area runs
  in a process of its own — #200), its initial commit and the
  `.worktrees/test-999` path (`$WT`);
- the fake tmux (`$TMP/bin/tmux`, driven by `$FAKE_DIR`), the fake `stty`
  that reports raw mode, the stub `freebuff` that exits 0, the fail-closed
  `gh` stub in `$TMP/gh-bin` (first on `PATH`, and named by `GH_BIN`), the
  fake `curl` that answers the account API from `$FAKE_DIR`, and the fake
  `concord` in `$TMP/concord-bin` (opt-in through `FREEBUFF_CONCORD`, answering
  `check` from `$FAKE_DIR/concord_claims` so an area can see no Concord at
  all);
- the captured pane fixtures `IDLE_PANE`, `BUSY_PANE`, `REFUSED_PANE`,
  `STRIKE_PANE`, `BANNER_IDLE_PANE`, `TURN_PANE`, `SWALLOWED_PANE` and the
  rest, plus   the lifecycle corpus under `test/fixtures/panes/`, the larger
  real captures under `testdata/panes/`, the redacted chat store under
  `testdata/chat/` and the model's corpus under `testdata/vendor/`; the `pane_fixture`, `pane_corpus`,
  `pane_corpus_field`, `pane_corpus_fixture` and `pane_corpus_check` helpers;
  and `fake_session` / `fake_clear` / `fake_add_session` / `launch_brief`;
- the fake tmux's `pipe-pane`, which keeps the recorder command so
  `fake_pipe_write` can feed it pane bytes the way tmux would, and `fake_clock`,
  whose `date` stub steps `+%s%N` so a cast's event times are the test's;
- `check`, `contains`, `json_ok` and the cleanup hook that removes `$TMP`.
- `$TOOL`, the executable every area runs: the built artifact, or whatever
  `FB_TOOL` names (a candidate binary, a stub), started directly so the
  executable bit an install relies on is the one the tests use. A port runs
  these areas against its own build with `FB_TOOL=/path/to/binary`, and a
  check in `test/runner-areas.sh` keeps the interpreter prefix out (#352).

`gui-test.sh` sources the same file and adds only its server harness, so a
fixture change is one edit. The panes are captured from Freebuff 0.2.38; when
the TUI changes, update the fixture and say which release you captured. A
capture that is too large for a here-doc belongs in `testdata/panes/`, with
what produced it, the date and any redaction in its `README.md`. The `gh` stub
fails closed on an unexpected subcommand and sits first on `PATH`; a test
asserts `command -v gh` resolves to it, so no suite can reach a developer's
authenticated `gh` or the network. The suites never exercise the real TUI —
verify marker changes with one controlled run when upgrading Freebuff.

## `.worktrees/` and the root ledgers

`.worktrees/<name>` is a real git worktree that `start` creates on the new
branch. The agent works there; `stop`, autostop and `gc` only kill its
`fb-<name>` tmux session and leave the worktree and branch in place. It also
holds the run evidence: `.supervisor.log` (readiness, submission, stop and
autostop transitions, and the `pane|` lines a readiness timeout read),
`.turn-log-cursor` (where `notify` has read the client's turn log to), and
when applicable `.refusal` and `.agent-result`.

`.worktrees/slot-N` is a **slot** (#131): a long-lived worktree whose checkout
moves between tasks, so its live TUI keeps one cwd while `pool assign` swaps
the content with `git checkout`. `.supervisor-slot` beside it records the
current `task`, `issue`, `branch` and `generation`; `pool status` and
`sessions --json` read it. The old task is not deleted: it is spun out as a
normal task worktree at `.worktrees/<old-task>` (with its `.task.md`,
`.agent-result` and `.supervisor-gh` copied there), which is where review and
`status <old-task>` happen.
The directory is ignored by `.gitignore`; review happens through the branch
and PR, not by committing the worktree.

`.supervisor-briefs.jsonl` is the brief ledger in the repository root, also
excluded from git. `start` appends the hash of every brief it sends, keeps the
last 20, and refuses to send text whose hash is still in that window; refused
hashes are kept past the window and never sent again. It is a safety guard
against the vendor's repeated-message filter, not a cache: deleting it resets
the guard instead of fixing a refusal.

`.supervisor-hour` is the per-session paid-hour record inside a worktree,
written by `start` when the first submission is proven as `started_at`,
`ends_at` plus their epochs. `status` and `sessions` read it, and the account
API's `admittedAt`/`expiresAt` outranks it for a live session; it is run
evidence, not a cache, so deleting it turns the window into `unknown` instead
of a guess.

## Making a release

The changelog is the source of truth for what changed; a release is a move of
that text, not a tag on the commit log.

1. Everything landed since the last release is a fragment in `changelog.d/`,
   one file per change, naming the issue or PR where it helps: a PR that
   changes behaviour adds its fragment in the same PR (#534). `./build.sh`
   renders them into `## [Unreleased]`, so that body is generated — never edit
   it, and `--check` fails with `stale=changelog file=CHANGELOG.md` when a
   fragment was added without a rebuild.
2. Fold them into the release in one commit: copy the rendered Unreleased body
   into a new `## [x.y.z] - YYYY-MM-DD` section **without** the
   `<!-- changelog:begin -->` / `<!-- changelog:end -->` markers, leave a fresh
   `## [Unreleased]` carrying those markers above it (its render is then
   empty), and `git rm` the fragments that section folded in, keeping
   `README.md`. Run `./build.sh` to prove the release's text and the render
   agree. That is Keep a Changelog 1.1.0's order. Bump what SemVer says: a new
   flag or subcommand is minor, a fix is patch, and a change that breaks a
   documented command line or output is major (pre-1.0, minor).
3. Point the version's link at the comparison against the previous tag, and
   move the `[Unreleased]` link to `compare/vX.Y.Z...HEAD`.
4. Land that edit by PR like any other; then, from the merge commit,
   `git tag -a vX.Y.Z -m "vX.Y.Z"` and `git push origin vX.Y.Z`.
5. `gh release create vX.Y.Z --title vX.Y.Z --notes-file <(sed -n
   '/^## \[x.y.z\]/,/^## \[/p' CHANGELOG.md | sed '$d')` publishes that
   section; the tag is the comparison link the changelog now points at.
6. If a release is pulled, add `[YANKED]` to its heading rather than deleting
   it, so the comparison link stays meaningful.

`.supervisor-stalled` is the listing's stalled-probe cache (#528), excluded
from git like the ledgers. Phase 3 asks `git status` in a stopped worktree to
tell an idle stop that left work (`stalled`) from one that left nothing
(`stopped`), and one such call measured 16 s on the phone mount this tree
lives on. A stopped run's tree cannot move again without appending to its log
— a `resume=yes`, or the next stop line — so `sessions` keeps the verdict
beside the stop line it was read for and reuses it while that line is still
the last one; any other row asks git exactly as before. It is run evidence,
not a source: deleting it costs the next listing the probes it would have
asked anyway.

`.supervisor-hours` is the hours ledger, also excluded from git. A pane that
draws the account's usage (`hours_quota`) is appended as
`ts=<epoch> hours=N/M source=panel|footer session=fb-X`, and `status` and
`sessions` read the last line when the pane has no fraction, printing it with
its age. It is a cache of observations, so deleting it costs only the fallback
reading; unlike the brief ledger it guards nothing.
