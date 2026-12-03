# AGENTS.md

Rules for anyone — agent or person — changing this repository. The file map,
recipes for adding a subcommand or a check, and the failure-reading guide live
in [`docs/development.md`](docs/development.md); read that before your first
change.

## The shipped artifact

- `spawn-freebuff-agent` is one executable named `spawn-freebuff-agent`.
  Today it is the bash file built from `src/`, installed by copying it and
  running `chmod +x`; [#355](https://github.com/MBanucu/freebuff-agent-supervisor/issues/355)
  decided the target is one Go multicall binary, landing in slices with this
  bash file as the oracle until the last slice. Read
  [`docs/runtime.md`](docs/runtime.md) before starting a Go slice: the old
  "one bash file, nothing to install" contract is the migration's starting
  point, not its end state.
- **Edit `src/`, not the artifact.** The artifact is generated: the
  `src/NN-area.sh` parts concatenated by `./build.sh` in the order that file
  lists. Run `./build.sh` after a change and commit the result;
  `./build.sh --check` fails on a stale artifact, and CI runs it before the
  suite. CI also runs `./build.sh --edited <base>`, which refuses a commit that
  changed the artifact and no part and names the part the edit belongs in, so a
  hand edit is told to move into `src/` rather than to run the build. A new part
  goes into `PARTS` in `build.sh`.
- The function map at the top of `src/00-head.sh` and the part table in
  `docs/development.md` are generated: `scripts/map.sh` derives both from the
  `# ---- <area> ----` banners and `./build.sh` rewrites them between the
  markers, so `--check` fails when either is stale. Never edit between the
  markers; name the area in a banner.
- Keep it one file: it must not `source` a part or anything else it does not
  ship, and it may not gain a runtime dependency, a JSON helper or `jq`.
- The tests are not shipped, so `test/lib.sh` may be shared by both suites.
- Runtime needs are bash, git, tmux and Freebuff. `python3` is optional and
  only for `gui --serve` and `export --format json`; the Go migration removes
  both uses. `gh` enriches output but must not be required.

## Checks

- **Agents run the suites on CI, not on the phone.** Push the branch and open a
  pull request early (a draft is fine), then read `gh pr checks NAME --watch`
  and fix what it reports; a re-run is another push. A local suite is the
  last-step verification for a change CI cannot judge, and then only the areas
  the diff touches. The phone's four cores and the shared suite lock make a
  parallel local run the slowest way to learn what the runner already answered.

Run both suites before you commit:

```bash
./spawn-freebuff-agent-test.sh   # deviceless CLI suite
./gui-test.sh                    # gui server suite
```

- Each prints one `ok N checks` line and exits 0; a failure prints
  `FAIL <area>:<line> <command>`. Both runners take a shared lock
  (`${TMPDIR:-/tmp}/fb-supervisor-suite.lock`), so parallel worktrees queue for
  the suite instead of saturating the machine: the second run prints
  `waiting for another suite (pid N)`. While you edit, run only the areas your
  change touches through the real runner:

  ```bash
  ./spawn-freebuff-agent-test.sh --changed   # areas the diff touches
  ./spawn-freebuff-agent-test.sh --areas monitor,reuse
  ```

  It prints the choice as `areas=... source=...`, takes the same lock and keeps
  the `ok N checks` line and exit codes. `--changed` falls back to the pair
  (`source=pair`) for shared code; the whole pair is for the commit. Each run
  also prints one `area=<name> checks=N seconds=S` line per area on stderr, so
  a slow run names its area; `--jobs 4` runs four of them at once, one process
  per area, which is what CI does (#218, #222). Every area runs in such a
  process with its own temp repo, serial included, so a listing means what it
  says and no area may rely on another's leftovers (#200). CI runs `--changed` on a pull
  request, so only the areas the diff touches are checked there; a push to
  `main` and a manual run check every area (#220).
- The check counts must not drop. A pure move keeps the count identical; an
  issue that adds coverage says the new count in its PR. There is no number in
  this file to compare against: the suite grows with every area that lands, so a
  literal here is wrong within a week. Read the count `main` last answered with
  from CI (`gh run view --log | grep 'ok .* checks'` on the newest green run of
  the `deviceless` and `gui` workflows) and treat that as the baseline for your
  branch.
- `gui-test.sh` skips with exit 0 when `python3` or `curl` is missing. If it
  skipped for you, say so in the PR instead of reporting a gui pass.
- Add a check in the area file that owns the topic. Only add a new area file
  for a new topic, and then add it to `SUITE_AREAS` in `test/lib.sh`, and map
  its `src/` parts in `suite_area_src` and the docs table. See
  [`docs/development.md`](docs/development.md#how-to-add-a-check).

## The changelog

- A PR that changes behaviour adds a **fragment**, never a line: one file,
  `changelog.d/<issue>.md` (or `<issue>-<slug>.md` for a second entry on the
  same issue), opening with its section — `### Added`, `### Changed`,
  `### Deprecated`, `### Removed`, `### Fixed`, `### Security` — and carrying
  its bullets in the prose `CHANGELOG.md` already uses. Two PRs in a wave then
  touch two paths instead of one block, which is what made every merge of a
  wave a textual conflict in a file no build reads: #531 was replayed twice and
  spent two CI rounds on a four-line entry (#534).
- `CHANGELOG.md`'s `## [Unreleased]` body is generated: `scripts/changelog.sh`
  renders the fragments in issue-number order within Keep a Changelog's
  sections, `./build.sh` splices the region and commits the result, and
  `./build.sh --check` reports a forgotten rebuild as
  `stale=changelog file=CHANGELOG.md`. Never edit between the
  `<!-- changelog:begin -->` and `<!-- changelog:end -->` markers.
- The format is in [`changelog.d/README.md`](changelog.d/README.md), and the
  release commit that folds the fragments into its version section is step 2
  of "Making a release" in [`docs/development.md`](docs/development.md).

## Commits and pull requests

- Commit style: `type: sentence (#issue)`, for example
  `docs: add the contributor map (#86)`. Use a conventional type (`fix`,
  `feat`, `docs`, `test`, `refactor`) and one sentence.
- `main` only takes pull requests. Work on a branch, push it, open a PR; never
  push to `main`.
- Link the issue in the PR body and list what you actually ran.
- No AI attribution: no `Generated with ...` line, no `Co-Authored-By` trailer,
  no tool signature. The message is the change and its reason, nothing else.

## What not to delete

- Never delete a worktree or a branch. `stop`, autostop and `gc` only kill
  `fb-*` tmux sessions; the branch and `.worktrees/<name>` stay for review.
- Cleanup is the maintainer's explicit `git worktree remove` and
  `git branch -d`. `gc --prune-worktrees` prints them; the tool never runs
  them, and a `refused` launch is never offered for pruning.
- Do not commit generated state: `.task.md`, `.agent-result`,
  `local.properties`, `.worktrees/`, `.supervisor.log`,
  `.supervisor-briefs.jsonl` or `.supervisor-hours`.

## Fixtures

The fake tmux, fake stty, stub freebuff, captured pane fixtures and the
`check`/`contains`/`json_ok` helpers all live in `test/lib.sh`. Change a
fixture there once and both suites see it; `gui-test.sh` adds only its server
harness on top. Details and the pane-fixture policy are in
[`docs/development.md`](docs/development.md#fixtures-and-the-shared-harness).
