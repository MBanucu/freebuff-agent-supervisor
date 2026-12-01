# Freebuff agent supervisor

Run one Freebuff agent per issue in its own git worktree and tmux session.

This was extracted from `wireless-adb-keeper`, where it ran the #100/#101/#102
agents in parallel. The tool is independent of that project: run it from any
git checkout, or point it at one with `--root`.

## Contents

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Install](#install)
- [Usage](#usage)
- [MCP](#mcp)
- [Completion](#completion)
- [Inspect and control](#inspect-and-control)
- [Machine-readable output](#machine-readable-output)
- [Static snapshot and browser GUI](#static-snapshot-and-browser-gui)
- [Threat model and deployment](#threat-model-and-deployment)
- [Concord: a second local store](#concord-a-second-local-store)
- [The 180x55 rule](#the-180x55-rule)
- [Vendor policy](#vendor-policy)
- [Safety](#safety)
- [Limitations](#limitations)
- [Upstream](#upstream)
- [Contributing](#contributing)
- [Changelog](CHANGELOG.md)

## What it does

1. creates `.worktrees/<name>` on a new branch from a base ref;
2. writes the brief to `.task.md` in that worktree;
3. starts Freebuff in a detached tmux session `fb-<name>` at **180x55**;
4. waits until the TUI accepts raw input, sends the "read `.task.md`" prompt,
   and requires proof that the turn began (not just that Enter was sent);
5. shows the pane, branch, result and PR with `status`, and stops it with
   `stop`;
6. optionally watches the run and stops the session when the agent reports a
   result, or when the pane has been idle past a window (`--auto-stop`).

The agent is told to commit, push and open the PR, then write a small
`.agent-result` file. The tool never commits, pushes, merges or deletes
anything, and it never modifies the main worktree.

## Requirements

- `freebuff` on `PATH` (or `FREEBUFF_BIN`).
- `tmux`. On NixOS the tool finds it with `nix-shell -p tmux` and caches the
  path; otherwise install it or set `FREEBUFF_TMUX`.
- GNU `stty` for the raw-mode check. A `PATH` that prefers toybox's `stty`
  (no `-F`) can be overridden with `FREEBUFF_STTY`.
- `gh` authenticated for the PR column and for the generated brief. The tool
  still works without it with `--title`/`--url` or `--no-gh`.
- `python3` is optional and used only by `gui --serve` and `export --format
  json`; every other command works without it. The [runtime
  decision](docs/runtime.md) removes both uses when the Go migration lands.
- `ttyd` is optional and used only by `gui --serve --ttyd` (or
  `FREEBUFF_TTYD`); the served page says whether the terminal links are on,
  off or missing, and probes for ttyd on every render.

On Termux, `pkg install tmux git` is the base and `pkg install gh python ttyd`
adds the optional parts. Keep the checkout under `$HOME`, not on
`~/storage/shared` (`/sdcard`): shared storage has no Unix permissions or
symlinks, so `git worktree add` fails there. For a run that outlives the
screen, hold a wake lock with `termux-wake-lock` (or pass `--wake-lock`).
Freebuff itself is not a Termux package — the client is a glibc binary and
Termux is bionic — so a phone needs a glibc layer or a remote host before
`start` can launch; the options and the rest of the Termux detail are in
[subagent mode on Termux](docs/termux.md).

## Install

```bash
chmod +x spawn-freebuff-agent spawn-freebuff-agent-test.sh
```

The bash artifact needs no build step and has no runtime dependencies beyond
bash, git, tmux and Freebuff. [#355](https://github.com/MBanucu/freebuff-agent-supervisor/issues/355)
chose one Go multicall binary as the target runtime; until the last migration
slice the shipped tool is still this bash file, so this install stays copy +
`chmod +x`. The target install is a static release binary with checksums,
named per platform, and no `python3`; see the [runtime
decision](docs/runtime.md).

### Tab completion

`completion bash|zsh|fish` prints a self-contained completion script from one
table in `src/11-completion.sh` — the command words, each command's flags with
the kind of value they take, the NAME a command takes and the values a kind
offers — so a row added for one shell reaches all three.

| shell | install once | registered words |
| --- | --- | --- |
| bash | `source <(./spawn-freebuff-agent completion bash)` in `~/.bashrc` | the name, `./name`, the absolute path |
| zsh | `source <(./spawn-freebuff-agent completion zsh)` in `~/.zshrc`, after `compinit` | the same three, one `compdef` each |
| fish | `./spawn-freebuff-agent completion fish > ~/.config/fish/completions/spawn-freebuff-agent.fish` | the command name |

bash and zsh match the word as typed, so `./spawn-freebuff-agent` needs a
registration of its own: bash gets a `complete` line per spelling and zsh a
`compdef` per spelling. fish matches a command by its name, so `./name` and an
absolute path complete from the single registration (checked with
`complete -C`). A wrapper or a copy installed under another name needs
`--command PATH` in any of the three; the fish file loops over the names it was
generated with.

Tab at the command position lists every command and `--root`; after a command
it lists that command's own flags, never another command's (and
`add|assign|status` after `pool`), together with the NAME the command takes —
worktree names and live session names for `status`, `send`, `finish`, `land`
and the rest, `slot-N` for `pool assign`. A value-taking flag offers its values
(`--source pane|log|concord|auto`, and `pane|account` for `hours` and `models`,
`--format md|json|txt`, `--seal refuse|commit|stash`, the areas under `test/`
for `--area`), `--base` and `--pr-base` list branches, tags and remotes while
`--branch` lists local branches only, and any other value — or a flag already
used, unless the table marks it repeatable like `--allow-host` — falls back to
file completion. Everything is read locally, at Tab time: the worktree
directory, one `tmux list-sessions`, one `git for-each-ref` run in the
checkout `--root` names. A missing source is an empty list, never an error in
the middle of a command line. A `--` ends the flags. Nothing is parsed out of
`--help`, so the print needs no repository and no Freebuff install.

Two differences follow from the shells themselves. bash and zsh read `--root`
when it is on the line; the fish functions read the current directory only.
fish has no depth, so `pool add` is matched by both of its words rather than by
position.

## Usage

Run it from the target repository:

```bash
/path/to/spawn-freebuff-agent start --issue 103 \
  --name 103-example --branch issue/103-example
```

Use `--root /path/to/repo` to target another checkout. The default name is
`issue-<N>`, the default branch is `issue/<N>`, and the default base is `main`.

`--sdk-dir DIR` writes `sdk.dir` into the worktree's ignored
`local.properties`; without it, the target repository's `local.properties` is
copied when present.

`--prompt TEXT` replaces the message typed into the TUI; the brief itself still
comes from `.task.md`. The default message names the session, its branch, its
worktree path and the issue number, so no two sessions receive byte-identical
text.

`--trust-agents` forwards Freebuff's own `--trust-agents` flag, which loads a
worktree's `.agents/` files and `mcp.json` without asking. That runs
repository-supplied code with your permissions, so `start` never passes it by
default; the vendor's help scopes it to loading this repository's agent files
"for CI", not a general "stop asking me" switch. Without it, a launch that
reaches the plain-terminal `Load and run these? [y/N]` prompt fails at once,
names the `.agents` directory, types nothing and keeps the worktree. Answer
`y` once in an interactive launch there to record the trust, or pass
`--trust-agents`. `--dry-run` prints `trust_agents=yes|no`.

`--claims PATHS` checks the paths this session intends to edit against the
[Concord](https://github.com/Get-Concord-AI/concord-mcp) workspace before
anything is created. PATHS is comma- or space-separated; `concord check` exits
1 when an active task claims one of them, so the launch prints
`claims=overlap` with `claimant=<task> (agent)` and stops without spending a
worktree or a branch. The paths are also appended to `.task.md`, so the agent
claims the same ones with its own `concord work start` and the next session's
check names it. Without the `concord` binary the launch prints
`claims=skipped reason=no-concord` and behaves exactly as if the flag were
absent; `FREEBUFF_CONCORD` points the lookup at another binary.

Every sent brief is hashed and appended to `.supervisor-briefs.jsonl` in the
repository root, which `start` also adds to `.git/info/exclude`. The last 20
hashes are kept: before a worktree is created, `start` refuses text whose hash
is still in that window and names the earlier session, time and hash. That is a
hard error with no keystroke sent, not a retry. `--prompt` text is hashed too,
so passing the same literal prompt to two sessions fails the second.

With `--max-sessions N` for N > 1, `start` waits a random 0–2N seconds before
typing, so a burst of launches does not reach the TUI within the same second.
A launch that starts while another client is still booting is delayed the same
way before `tmux new-session`, because two cold clients in the same second can
leave the second pane drawn but in canonical mode; a session that already
submitted its brief delays nothing. `FREEBUFF_START_JITTER` overrides the bound
(`0` disables the wait).

Jitter spreads the keystrokes of one launch; `--launch-gap N` spaces the
launches themselves, because a supervisor that launches a wave one issue at a
time has nothing else between it and the same detector. The time of every
*proven* launch is written to `.supervisor-launch` in the repository root, and
`start`, `resume`, `reuse` and `pool assign` refuse a call that lands
within `N` seconds (default 600) of it, before tmux and before a keystroke:
`launch=no reason=launch-gap age=42s gap=600s next=2026-12-01T10:07:00Z`. The
worktree is kept and nothing is typed. Only a proven launch moves the clock,
so a launch that was refused, timed out before the brief or ran `--no-start`
does not; a strike or a new day's reset stands the gap down, so the first
launch after one is never penalised twice. `--force` goes through,
`--launch-gap 0` turns the spacing off, and `FREEBUFF_LAUNCH_GAP` sets the
default. A plain `send` to a live session is not spaced: it creates no slot
and spends no new hour, and it is the normal way a reviewer steers a running
agent, so the gap neither refuses it nor moves its clock (#412); `send
--resume`, which begins a new turn, does both. `sessions` prints the same line
while the gap stands and `status` names it as `launch_gap=Ns` on a row with no
session.

`--keep-warm` keeps a finished session alive until the paid hour it bought
ends, instead of letting the run be stopped at once. The hold is opt-in and off
by default: an idle warm session keeps its vendor slot and its hour keeps
running. With `--auto-stop` the watcher stops it at `hour.ends_at`; without
one, `gc --keep-warm` or a later `start --evict-warm` frees the slot. The flag
is allowed without `--max-sessions` but warns, because the next launch can
still be refused by the vendor. `start --evict-warm` uses the pool as a
budget: at the `--max-sessions` limit it stops a warm session before refusing,
expired hours first and then the one with the least remaining time, and it
never evicts a `working` session or one it did not mark warm. `start --reuse
NAME` is the other half: it assigns the brief to a warm session with `reuse`
instead of creating a worktree, so it requires the same issue and branch the
session was launched with.

Use `--task-file FILE` when an issue needs a custom scope instead of the
generic issue brief. `--dry-run` prints the plan and changes nothing;
`--no-start` creates only the worktree, branch and `.task.md`.

`--model NAME` chooses the model before the brief is typed, which is the
difference between a launch that spends hours and one that does not. The client
has no flag for it, so `start` drives its own `/model` picker: it types
`/model`, walks the `›` marker onto the entry NAME resolves to, presses Enter,
and reads the footer back before a key of the brief is sent. NAME is an exact
picker name or a unique case-insensitive substring of one, so `--model fast`
is `DeepSeek V4.1 Flash Fast`. The launch prints `model=<name>
price=<free|Nx|paid|daily>`: `free` means the picker printed no hour
multiplier under that entry, so the session spends none of the daily budget,
`2x` means an hour on it costs two, and `paid`/`daily` are a Paid plan and a
sessions-per-day cap, which are not hours either. A model that costs more
hours than the account has left is refused before the brief is typed, so a
launch no longer spends a switch and a submit to be answered by the vendor's
hours overlay: `refused=hours`, `hours=N/M`, `model_hours=<cost> remaining=<hours>
source=<account|pane>` and a `hint=` naming the picker entries the budget can
pay for, with the session stopped, the worktree kept and no keys of the brief
sent. The rate is the account's `prices` map, where an hour on a model costs
`units/5` (`fbc/deepseek-flash` 10 is two hours, 0 is free), and the picker's
own price line when the map names no model for it or names two; the budget is
the account's daily figure, and the `N/M hours remaining` the picker draws when
the account cannot be read. A model that spends none of the hour budget always
passes, and an unknown budget never blocks a launch. A name the frame does not
draw is searched for by scrolling the list before it is called missing, so an
entry below the fold is reachable. The walk reads the `›` marker back after
every arrow key and stops without pressing Enter if the marker lands anywhere
but the next entry, and it never selects an entry the picker marks `Paid plan`.
If the vendor still answers with its hours overlay after the brief was typed,
the launch dismisses it, leaves the refused model for a zero-hour entry, and
types the same brief again; the refusal is remembered as that model costing
hours even when its picker line says free. An ambiguous or unknown name fails the launch after the
session starts but before the brief is sent — the session is stopped, the
worktree kept and nothing retyped. The switch writes `freebuffModelKey` in the
client's one `settings.json`, so `start` snapshots the value it found, switches
under a lock in the same config dir, and writes the snapshot back once the
brief is submitted; a launch that fails after the switch restores it too. Two
launches may therefore overlap safely, and `model_key=before`, `model_key=set`
and `model_key=restored` (or `model_key=restore-failed`) in `.supervisor.log`
record what happened. A config whose key cannot be read is not switched at all.

Without `--model`, a launch prefers a zero-hour model the tool has seen take a
free turn and skips every entry it has seen queueing or costing hours today:
`start` opens the picker, walks to that entry, and prints `model=<name>
price=free queue=clean source=remembered` (or `source=picker` for a clean entry
it has not seen yet). A model listed free whose turn was refused with `Not
enough hours` is remembered as costing hours, so the next choice avoids it even
while its picker line still says free. When the account budget is empty or an
hours overlay is already on screen the choice is required, and a picker with no
zero-hour entry prints `model=none`, `model_error=no zero-hour model`, stops
the session and keeps the worktree. Otherwise the preference is not worth the
worktree: if every zero-hour entry is remembered, the launch goes ahead on the
client's own model. The set is one day-scoped file shared with the queue
observation (the same columns carry both), so its midnight reset is also its
expiry.

A capacity queue (the `is busy — you're #N in the queue` line) is not a turn,
so `start`, `send`, `reuse` and `watch` apply one bounded policy to it. The
actor waits `--queue-wait N` seconds (default 120) without pressing a key,
then presses Escape, opens `/model`, walks to a clean zero-hour entry, and
re-sends the held text; a watcher has no held text, so the switch itself is
the action. The queue's own ETA short-circuits the first wait, so a 300s queue
with a 120s budget switches at once. At most two switches are spent per
session, counted in `.supervisor-transitions.jsonl` (one append-only line per
transition, shared with the #261 ledger), so a send and a later watch cannot
both start from zero. After the second the actor prints
`queue=exhausted model=<name> position=<N> waited=<Ns> switches=2`, types
nothing more, and leaves the parked message where it is: the session stays
alive, because stopping it would lose the brief.

A queued session carries the queue as its evidence rather than only the word:
`status` prints `queue_model`, `queue_position` and `queue_eta_s` from the
vendor's line, then `queue_since` and `queue_seen_s` from the transition
ledger's queueing run — when the queue was first seen and how long the pane
has shown it. The age is what tells a parked turn from a slow one: the
position moves, so waiting longer is not progress, while `queue_seen_s` keeps
climbing. `status --json` carries all five as one `queue` object (`null` when
the pane is not queued).

Before it creates anything, `start` checks the environment and prints one
`preflight=<command>` line per check: `tmux`, `freebuff`, `stty` and `git`, plus
`gh` when the run mirrors the issue. A missing command names the line that
installs it — `hint=pkg install tmux` on Termux (detected from `PREFIX` or
`termux-wake-lock`), `hint=install tmux or set FREEBUFF_TMUX` elsewhere — and
nothing is created. `freebuff` is probed with `--version` under a short timeout
(`FREEBUFF_PREFLIGHT_TIMEOUT`, default 5 seconds), so a client that exists but
cannot execute is reported with its exit status instead of as a readiness
timeout. A miss on `gh` is reported and does not stop the run, because a launch
can still be named with `--title`/`--url` or `--no-gh`. A healthy run prints
`preflight=ok`. `--no-check` or `FREEBUFF_SKIP_PREFLIGHT=1` skips the check and
keeps the old late lookup for a caller that knows its environment.

It then asks the account API for the remaining hours (the reader behind `hours
--source account`). An empty budget no longer refuses the launch before
anything is created: the picker still lists promotional zero-hour entries, so
the launch records `hours=N/M`, `reset=<time>` and `hours_empty=yes
want=zero-hour`, chooses one of those entries before the brief (see the
`--model` walk above), and prints `model=<name> price=free`. Only a definitive
zero takes this path — a missing token, a missing `curl` or a server that does
not answer never changes the launch — and a picker with no zero-hour entry
stops it with `model=none`. `--model` skips the empty-budget choice, because a
chosen model's rate is only known once the picker has named it: that launch is
gated after the switch instead, on the model's own price and the same remaining
hours.

`--wake-lock` (or `FREEBUFF_WAKE_LOCK=1`) asks Termux for a partial wake lock
with `termux-wake-lock`, once, after the preflight and before `tmux new-session`.
It is optional and never fatal: without the binary the run starts anyway, prints
one line saying the session is not protected, and records
`wake_lock=unavailable`; a command that fails records `wake_lock=failed`. A
successful call records `wake_lock=acquired` in `.supervisor.log`, which
`status` and `sessions` report afterwards.

The tool never releases the lock. It is service-scoped, so `stop` on one session
would release it for every session and the GUI. It also dies with the Termux
app, and while held it keeps the CPU awake at the battery's expense; release it
yourself with `termux-wake-unlock`. The recorded value is what `start` acquired,
not a claim that the lock is still held: `termux-wake-lock` has no status query.
Battery-optimisation exemption and the phantom-process monitor are separate
operator settings the tool does not change.

### Slots

`start` fixes a session's `--cwd`, and a process follows the directory inode,
not a path: moving or replacing a worktree leaves the live TUI in the old one.
A **slot** works around that. It is a long-lived worktree at a stable path,
`.worktrees/slot-1`, with a live TUI whose cwd is that path; the branch checked
out in it changes between tasks. `git checkout` swaps the files under the
running process without changing its cwd.

```bash
spawn-freebuff-agent pool add --slots 2 --issue 103   # create slot-1 and start #103
spawn-freebuff-agent pool assign slot-1 --issue 104   # seal #103, switch, spin out review
spawn-freebuff-agent pool status                      # slot -> current task
spawn-freebuff-agent status slot-1                    # same, with the pane
```

`pool assign SLOT --issue N` finish-gates the pane (a `working` slot or any
overlay is refused and no key is typed), seals the old task, snapshots its
evidence, checks the new branch out in the same directory, adds the old branch
as a review worktree at `.worktrees/<old-task>` with the old `.task.md` and
`.agent-result`, writes the new brief and sends `/new <brief>` to the
still-live TUI. A stopped slot is relaunched in the same directory first. The
day's strike gate covers the assignment too: a recorded strike refuses it
before the seal, the checkout or a key, and `--force` assigns anyway, so a
batch stops on the first refusal instead of taking the next slot. The
branch is free before the review worktree is added because the slot switched
away from it. A same-issue assignment bumps the generation in place instead of
creating a second review worktree; an old issue whose branch is already in its
review worktree gets a fresh `issue/N-r2` branch in the slot.

Nothing is discarded: a dirty slot is refused by default, `--seal=commit`
records `wip: <task> (sealed for slot reuse)` on the old branch and
`--seal=stash` keeps it in a labelled stash. `stop SLOT` stops the session but
keeps the slot worktree and the current branch, and `gc` never removes a slot
or a review worktree. `sessions --json` carries `slot`, `task` and
`generation` per row; the table keeps its width and prints one `slot=… task=…
generation=… warm=…` line per slot after it.

### Recording the session

`start` records the pane by default, so a turn that dies leaves what the TUI
drew instead of the 55-line sample a pane capture ever offered. The recording
is an [asciicast v2](https://docs.asciinema.org/manual/asciicast/v2/) file at
`.worktrees/<name>/session.cast`:

```bash
spawn-freebuff-agent start --issue 103                    # auto
spawn-freebuff-agent start --issue 103 --record=builtin   # this tool's writer
spawn-freebuff-agent start --issue 103 --record=off       # a phone with no disk
```

`--record` defaults to `auto`: when the installed `asciinema` writes a v2 cast
the client runs under `asciinema rec --append <file>`, and otherwise the tool
pipes the pane through its own writer, one `[<time>, "o", "<data>"]` event per
raw chunk the TUI writes — at most 4 KiB, or what arrived when 200 ms of
silence ends the read — with a monotonic `date +%s%N` time and the pane's own
`stty size` geometry in the header. A full-screen TUI draws with carriage
returns and escapes and may not write `\n` for minutes, so the chunk is bytes
rather than a line and a redraw reaches the cast while the pipe is still open
(#207). The recorder is probed once before a
worktree is spent, because asciinema 3 refuses `--overwrite` with `--append`
and writes a v3 header this tool's readers do not parse; an installed recorder
that cannot serve a v2 cast is named as `record=fallback reason=asciinema`
rather than wrapped around the client. The builtin writer is part of the one
shipped file, so recording adds no dependency. `FREEBUFF_ASCIINEMA` points the
lookup at another recorder.

`--record-max-bytes N` (default 8 MiB) closes the pipe at a chunk boundary with
a final `[<time>, "m", "truncated at N bytes"]` marker; a chunk that would
cross the cap is replaced by that marker whole, so cutting inside an escape
sequence still leaves every line of the cast parseable, and the session keeps
running. A writer that cannot write, or a tmux without `pipe-pane`, logs
`record=stopped reason=...` in `.supervisor.log` and the launch goes on:
recording never fails a session. `stop`, `--graceful`, the autostop watcher and
`gc` close the pipe so the last chunk is flushed before the kill, then gzip the
file to `session.cast.gz` when `gzip` is installed. `reuse` (and `send --new`)
appends a `reuse generation=N` marker to the same file instead of starting a
second one. `.agent-result` gains `record=session.cast.gz duration=<seconds>
bytes=<size>`, and `status` prints the same line and carries the three fields
in `--json`. Both files are run evidence and are excluded from git.

Read a cast back with `replay NAME [--at EVENT] [--from T] [--to T] [--speed
N] [--text]`. A cast is a complete terminal recording, so the read is redacted
by default with the same list the `monitor --file-issues` path uses: `$HOME`
as `~`, worktree paths as `<worktree>`, emails as `<email>`, bearer tokens,
`authToken` values, `sk-…` keys and long hex or base64 runs as `<token>`, and
the account's `accessTier`/email fields blanked. The file on disk is never
rewritten. `--at EVENT` seeks to the last `.supervisor.log` line carrying
EVENT (for example `sent=yes` or `stop reason=done`) and prints
`at=<seconds> event=<line>`; `--from`/`--to` clip the range and `--speed` sets
playback. The output is the stripped transcript by default. `--unredacted`
exists for a local replay only: it warns on stderr, names itself in the first
output line, and is the only way to reach the raw player, since a redacted
player would have to rewrite the cast. No flag combination implies it.

`recordings` lists every cast newest first as `name= branch= issue= start=
duration= bytes= events= result=`, then `casts=<n> total_bytes=<n>`: the disk
the casts occupy, so a phone filling up is visible before a launch fails.
`--stale` keeps only casts started more than `--older-than` days ago (default
14). `--json` carries the same fields plus `cast`, `record`, `age_seconds`,
`live` and a short redacted excerpt per cast, with the same total. Retention is
explicit:

```bash
spawn-freebuff-agent recordings --prune --older-than 14
spawn-freebuff-agent recordings --prune --max-bytes 200000000
```

`--prune` walks the same casts oldest first and deletes only those, printing
`pruned=N bytes=M kept=K`. It never deletes a live session's cast, a worktree
or `.supervisor.log`. `--older-than N` removes casts older than N days;
`--max-bytes N` removes oldest first until the casts are under the cap and
never removes the newest one. `stop` deletes nothing, so a cron line with
`--older-than 14` is the operator's decision. The filing path never reads
`session.cast*`: a filed issue carries the pane window, never a cast.

`--auto-stop` starts a detached watcher after the prompt is sent. It stops
`fb-<name>` as soon as the agent writes `.agent-result`, or when the pane has
been idle for `--idle-seconds` (default 120) with `--poll` seconds between
checks (default 5):

```bash
spawn-freebuff-agent start --issue 103 --auto-stop
```

The watcher writes transitions and the stop evidence to
`.worktrees/103/.supervisor.log`, so the run is inspectable after the session
is gone. `start` also appends `autostop=pid:<PID>` to that log before it
returns, which is what `sessions` and `status` read for the WATCHER field.
Where `setsid` is available the watcher runs in its own session, so it
survives the caller's process group being torn down (a closed terminal, a
finished CI step). Without `setsid` it falls back to `nohup`: that still
ignores SIGHUP, but the watcher stays in the caller's process group and can
be killed with it.

### GitHub state

A session is easier to trust when the issue says what it is doing. When `gh` is
on PATH and the repository has a remote, `start` writes
`.worktrees/<name>/.supervisor-gh` (the issue and slug — neither is recoverable
from a live pane later) and moves the issue to `status:working`, leaving one
comment naming the session, branch and worktree. Every later transition moves
the same label, so an issue carries exactly one state:

| state | set by |
| --- | --- |
| `status:working` | the launch that proved its brief |
| `status:blocked` | the watcher, when `.agent-result` says blocked |
| `status:done` | `autostop`, or `stop --graceful`, with the evidence line |
| `status:failed` | the same paths, when the result says failed |
| `status:stopped` | `stop`, or any other reason the session ended early |

The same transitions also set the issue's own **Status** field, the one the
issue header and the repository board read: a working run says `In progress`
and a done says `In review`, because the pull request is what needs a person
next. Every other state leaves the field alone — a refusal, a stop or a
failure has no status to say, and the next launch moves it back. Issue
statuses are a GitHub preview, so a repository without them answers an error
that is swallowed like the rest of the mirror.

The labels are created on demand. The sync is a mirror, never the authority:
every `gh` failure is swallowed, so a flaky API cannot cost a vendor slot or a
worktree, and the run's own result file still decides the outcome. `--no-gh` on
`start` and `FREEBUFF_GH_SYNC=0` turn it off; `GH_BIN` selects a different
executable.

## MCP

Freebuff is an MCP **client**: it starts the servers a `mcp.json` lists and
adds their tools to the agent's own tool list. This tool hosts nothing and has
no server of its own, so the tools a spawned session has are exactly the ones
the client loaded from the files below.

The file format is the familiar Claude Code / Cursor shape — `mcpServers`, one
entry per server, `stdio` with `command`/`args`/`env` or `http`/`sse` with
`url`/`headers`:

```json
{
  "mcpServers": {
    "concord": {
      "type": "stdio",
      "command": "concord-mcp",
      "args": ["--workspace", "."],
      "env": { "CONCORD_TOKEN": "$CONCORD_TOKEN" }
    }
  }
}
```

A `$VAR` inside `env` is resolved from the client's own environment.

### Where the file is read

`mcp.json` lives in an `.agents/` directory, and the client reads three of them
in this order, with **later winning**:

| # | Path | Scope |
| --- | --- | --- |
| 1 | `<cwd>/.agents/mcp.json` | the worktree the session runs in |
| 2 | `<cwd>/../.agents/mcp.json` | its parent — `.worktrees/.agents` for a worktree |
| 3 | `~/.agents/mcp.json` | every session on the machine |

Later winning means a home entry overrides a worktree entry that names the same
server: a worktree file adds tools, and cannot take away one the home file
gives.

### Getting tools into `.worktrees/<name>`

The parent lookup is what makes the intuitive answer wrong. A worktree sits at
`.worktrees/<name>`, so its parent is `.worktrees/`, **not** the repository
root: a `.agents/mcp.json` committed at the root is never read by a spawned
session. There are two working options:

- **Home config.** Put the server in `~/.agents/mcp.json`. Every worktree gets
  it, nothing in the repository changes, and no trust question is asked because
  the directory is yours. This is the right choice for a tool every session
  should have.
- **A worktree's own `.agents/`.** Create
  `.worktrees/<name>/.agents/mcp.json` to give one session extra tools. It
  loads only after that directory is trusted, which is a decision about
  running repository-supplied code (below).

### The trust gate

A directory holding an `mcp.json` — or an executable agent file — is
*untrusted* until it is recorded, because loading it runs repository-supplied
code with your permissions. The trusted directories are kept in
`<config>/trusted-agent-dirs.json`, keyed by realpath with
`{"trustedAt": "<iso>"}`, where `<config>` is `~/.config/manicode` unless
`FREEBUFF_CONFIG_DIR` moves it.

- An interactive launch (stdin and stdout are TTYs, which is what tmux gives
  it) prints `Load and run these? [y/N]` in the plain terminal **before** the
  TUI mounts and waits for an answer. `start` never types one: it prints
  `trust_prompt=yes` and `trust_dir=<dir>`, stops the session and keeps the
  worktree.
- A non-interactive launch skips the directory with `Not loading agents or
  mcp.json from <dir>: it has not been trusted and this is not an interactive
  terminal.`
- `--trust-agents` loads it without asking, and so does
  `CODEBUFF_TRUST_AGENT_DIRS=1` (also `true` or `yes`). Note the prefix: the
  variable is Codebuff's, `CODEBUFF_TRUST_AGENT_DIRS`, even in the Freebuff
  build, so a guessed `FREEBUFF_TRUST_AGENT_DIRS` is silently ignored. `start`
  forwards the flag, not the variable, and `--dry-run` prints
  `trust_agents=yes|no`.
- `~/.agents` is your own directory and never prompts, which is why the home
  option above needs no gate.

Answer `y` once in an interactive launch there (`freebuff --cwd <worktree>`) to
record the directory, or pass `--trust-agents`; the [Usage](#usage) section has
the flags. Prefer the home file where it will do: trusting a repository means
running its code, because an `mcp.json` names a command the client spawns and
an agent file is instructions to the agent.

### Verifying that a session loaded its servers

There is no `/mcp` command in the TUI, so the client's per-chat debug log is
the only check. A load writes `Loaded MCP servers from mcp.json` with the
server names and the source path:

```bash
grep -F 'Loaded MCP servers' \
  "${FREEBUFF_CONFIG_DIR:-$HOME/.config/manicode}"/projects/103-example/chats/*/log.jsonl
```

`103-example` is the worktree's directory name (the project directory is
`basename` of the cwd, not the full path). A directory that failed writes
`Failed to load MCP config from .agents directories` with the error instead,
which is the diagnosis the pane does not show.

## Completion

Freebuff 0.2.38 is a TUI and has no one-shot or headless mode; the process
stays alive at its input prompt after the agent finishes. There is no exit
event to subscribe to, so the supervisor uses two signals.

**The result file (preferred).** The generated brief ends with:

```
state=done            # done, blocked or failed
pr=<PR URL, or none>
commit=<short sha, or none>
tests=<one line: what you ran>
checks=pass           # pass, fail or pending, read from gh pr checks
checks_job=<name>     # the failing job, only when checks=fail
```

The file is written in the worktree root, is covered by
`.git/info/exclude`, and is never committed. `done`, `blocked` and `failed`
are kept distinct: `session_state` reports the result file's own state, and
`watch` exits `0`, `3` or `4` respectively. All three count as finished — a
draft PR plus an explanation is a valid outcome — but only `done` is success,
so a wait contract cannot read failure as completion. A custom `--task-file`
brief must include the same instruction, otherwise only the idle signal
applies.

The brief writes the result after it has read the PR's checks, so a `done`
says whether CI agreed. `checks=pass` is the finish; `checks=fail` names the
job that failed in `checks_job` and is a row that needs a look — `sessions`
leaves it out of `finished=` and names it under the table, and `watch` exits
`5` instead of `0`. `checks=pending` is never pass, because a job still queued
or running has not answered, so the watch keeps polling. `status` prints
`checks=` with `checks_job`, and `status --json` adds both fields. A result
with no `checks=` line is every worktree from before this, and it prints
neither field and keeps its old meaning.

**The idle pane (fallback).** `watch` captures the visible pane, looks at the
bottom lines, and treats the session as idle when the input prompt is visible,
no busy marker is present, and the pane is unchanged for the window. A shell
approval prompt, rate-limit notice or the concurrent-session overlay is never
treated as idle.

**The turn log (opt-in).** Freebuff also writes a per-chat debug log,
`<config>/projects/<worktree>/chats/<newest>/log.jsonl`, with a
`Sending message with sdk run config` line at each turn start and a
`Main prompt finished` line at each end. `status --source log` reads it and
reports `turn_state=working|finished|failed` from that pair, plus
`turn_outcome=lastMessage|error`; a finished turn maps to
`session_state=idle`, because the pane would rest at its prompt, and `done`
stays the result file's word. `--source auto` prefers the log and falls back
to the pane when there is no chat directory. It is an internal debug format,
not a contract, so the pane and `.agent-result` remain the fallback and the
authority.

`notify NAME` turns the same log into a one-shot event for a watcher: it reads
from a cursor stored in the worktree (`<worktree>/.turn-log-cursor`) and
advances it, so each turn ends as `event=turn-end` with
`turn_state=finished|failed` and `turn_outcome=lastMessage|error` exactly once.
The first call arms the cursor at the current end of the log instead of
replaying history, a half-written final line waits for the next poll, and a
missing chat directory or `log.jsonl` prints `reason=no-turn-log` and exits 2.
Nothing is sent, stopped or waited on; completion is still the result file's
call.

The marker vocabulary, captured from 0.2.38, how the classifier orders it,
the `unknown` fallback for a pane none of them claims, and the unverified
approval chrome are in
[TUI constraints](docs/tui-constraints.md#pane-markers-and-classification).

`status` reports both views:

```
state=done                  # from .agent-result
root=dirty paths=src/x      # the root checkout itself: absent when it is
                            # clean and level, `behind n=4` when it is behind
                            # its own origin/<branch> (#402), plus
                            # `dirty paths=...` when it has uncommitted paths
result_check=ok             # a done is checked against its own branch: ok,
                            # no-commit, commit-not-on-branch or
                            # commit-is-base, plus reason= when not ok (#310)
watcher=pid:123             # autostop watcher: pid:N, dead or -
wake_lock=acquired          # recorded at start; absent without --wake-lock
model=DeepSeek V4.1 Flash Fast hours=free   # recorded at start; absent
                            # without --model
record=session.cast.gz duration=52 bytes=8123   # the session cast; absent
                            # when the run recorded nothing
session_state=done          # live: done, blocked, failed, idle, working, refused,
                            #       unknown or missing
```

`session_state` is one of:

| State | What it means | Where it comes from |
| --- | --- | --- |
| `idle` | The TUI is resting at its composer, so the last turn finished | `▍Enter a coding task` in the pane |
| `working` | A turn is in flight, or the pane shows busy chrome | `thinking...`, `■ Esc`, `Add to the current task`, or the protected approval/retry window |
| `done` | The agent finished and wrote its result | `.agent-result` with `state=done` |
| `blocked` | The agent stopped and needs a decision | `.agent-result` with `state=blocked` |
| `failed` | The agent gave up | `.agent-result` with `state=failed` |
| `refused` | The vendor declined the brief or no session slot is free | `.refusal`, the refusal vocabulary, or the concurrent-session overlay |
| `queueing` | The turn is parked in the vendor's capacity queue | the queue line naming the model, position and ETA, plus the ledger's `queue_since`/`queue_seen_s` |
| `released` | The vendor released the session; one Enter re-admits it | the released overlay |
| `picker` | The model picker frame is open; it accepts navigation keys only | `↑↓ choose model · Tab reasoning · Enter select · Esc cancel` |
| `unknown` | No rule matched the pane, or a file source has no usable verdict | pane twice with the same normalised window, `concord=unknown-status` |
| `missing` | There is no live `fb-*` session | the tmux inventory |

`unknown` is the safe failure mode, not a synonym for idle or working: `watch`
keeps waiting, `gc` skips it, and `stop --graceful` refuses to kill it. The
markers that decide a pane state are captured from Freebuff 0.2.38 and listed
in [TUI constraints](docs/tui-constraints.md#pane-markers-and-classification).

**The Concord workspace (opt-in).** If the agent reports its work through
[Concord](https://github.com/Get-Concord-AI/concord-mcp), the worktree has a
`.concord/WORK_STATE.json` export. `status --source concord` reads the task on
the worktree's branch (a Concord workspace is shared by the main checkout and
every worktree, so the branch selects the run) and maps the status the agent
reported: `active`, `assigned` and `handoff_offered` are `working`; `blocked`
is `blocked`; `review_ready`, `handed_off`, `complete` and `closed` are
`done`. Anything else, including `proposed`, is `unknown` with the raw status
named. Concord has no `failed` or `refused` status, so those stay the result
file's and the refusal file's words, and `.agent-result` outranks every
source. `--source auto` uses Concord when it has a verdict and the pane
otherwise, printing `concord=missing|corrupt|no-task|unknown-status` (and the
rule in `--explain` or the `evidence` object) so a fallback is never silent.
`--source pane` is the default. The export is read, never written, and
reading it adds no dependency: `status` works without Concord installed. What
the workspace stores, what its installer writes and what its telemetry sends
are in [Concord: a second local store](#concord-a-second-local-store).

When both a live pane and Concord have a verdict and disagree, `--explain`
names the source that won and the loser's verdict (`explain: source=concord`,
`explain: loser=pane`, `explain: loser_state=idle`).

The decision trail `status --explain` prints, and the `evidence` object
`status --json` carries, are documented with the JSON in
[machine-readable output](docs/machine-readable-output.md).

A live `status` or `sessions` read also appends to
`.supervisor-transitions.jsonl`: one whole line per state change, carrying the
UTC time, the state it came from and went to, the rule that decided it, the
attempt number and the action. A poll that sees the same state appends
nothing, lines are never rewritten, and the file rotates to `.1` at 1 MiB, so
the history stays bounded. Both JSON views read it back as `since`,
`attempts`, the last three `transitions` and a dashboard `phrase` such as
`released, 3 retries, since 17:31`; the GUI card shows that phrase from the
same read, not from a second pane read, and omits the row for a session the
ledger has not seen (#261).

## Inspect and control

```bash
spawn-freebuff-agent list
spawn-freebuff-agent sessions
spawn-freebuff-agent sessions --json
spawn-freebuff-agent sessions --json-lines --phases 1   # first paint
spawn-freebuff-agent export 103-example            # newest chat as markdown
spawn-freebuff-agent export 103-example --all --format json
spawn-freebuff-agent gui --snapshot ${TMPDIR:-/tmp}/agents.html --watch 5
spawn-freebuff-agent status 103-example --lines 40
spawn-freebuff-agent status 103-example --no-gh
spawn-freebuff-agent status 103-example --json
spawn-freebuff-agent status 103-example --explain
spawn-freebuff-agent status 103-example --source log
spawn-freebuff-agent status 103-example --source concord --explain
spawn-freebuff-agent status 103-example --source auto
spawn-freebuff-agent sessions --source auto
spawn-freebuff-agent hours                 # any live fb-* session
spawn-freebuff-agent hours --json
spawn-freebuff-agent models --free         # entries that spend no hours
spawn-freebuff-agent gui --snapshot ${TMPDIR:-/tmp}/agents.html --source concord
spawn-freebuff-agent attach 103-example   # detach with Ctrl-b d
spawn-freebuff-agent attach 103-example --read-only  # watch, no keystrokes land
spawn-freebuff-agent attach 103-example --detach-on-done --timeout 900
spawn-freebuff-agent attach 103-example --print      # the tmux argv, no terminal
spawn-freebuff-agent tail 103-example              # last 40 lines, no TTY
spawn-freebuff-agent tail 103-example --follow     # changed lines until Ctrl-C
spawn-freebuff-agent tail 103-example --follow --until done --timeout 600
spawn-freebuff-agent send 103-example "Also run the new test"
spawn-freebuff-agent send 103-example -- "-a line that starts with a dash"
spawn-freebuff-agent send 103-example --file notes.txt
spawn-freebuff-agent send 103-example --resume "Rebase the PR on main and fix the conflicts"
spawn-freebuff-agent watch 103-example --idle-seconds 120 --poll 5
spawn-freebuff-agent autostop 103-example
spawn-freebuff-agent notify 103-example
spawn-freebuff-agent monitor --once      # one scan, for cron
spawn-freebuff-agent monitor             # follow every live session
spawn-freebuff-agent stop 103-example            # hard kill
spawn-freebuff-agent stop 103-example --graceful # end the turn first
spawn-freebuff-agent finish 103-example --dry-run  # print the recipe
spawn-freebuff-agent finish 103-example          # commit, merge, check, push, PR
spawn-freebuff-agent rebase 103-example          # replay the branch onto main
spawn-freebuff-agent rebase 103-example --no-build
spawn-freebuff-agent pool add --slots 2
spawn-freebuff-agent pool assign slot-1 --issue 104
spawn-freebuff-agent pool status --json
spawn-freebuff-agent claims --base origin/main  # CI / pre-push overlap check
spawn-freebuff-agent gc --dry-run
```

`attach` is the same pane in a tmux client, for a human at a keyboard, so it
needs a terminal; `--print` is how the construction is read without one, and
it writes the tmux argv the tool would run and exits, so a caller can compose
its own invocation. `-r`/`--read-only` attaches with tmux's `-r`: the pane
renders and every keystroke is dropped, so watching a working agent cannot type
into it. `--detach-on-done` detaches the client when the run writes
`.agent-result` or the session is gone; it never kills the session or its
worktree, and the client goes with `Ctrl-b d` as usual. `--timeout N` detaches
and exits `2` after N seconds. Before the client starts, a session the tool
reads as `working` is named on stderr: the warning is advice, not a refusal,
and stderr keeps it out of the pane.

`tail` is the pane for a caller that is not a human at a keyboard: plain pane
text on stdout, no tmux client and no TTY, so a script, a log file or a CI
transcript can read a running agent. Without `--follow` it prints the last
`--lines` lines (default 40) and exits. `--follow` prints those once and then
only what changed: a one-line scroll prints one line rather than the whole
pane, and an unchanged pane prints nothing. `--interval` sets the poll
(default 1 second). It exits `0` on a terminal state, `2` on `--timeout` and
`5` when the session is missing; `--until done` stops when `.agent-result`
appears or the session is gone.

`watch` prints
`state=working|released|idle|done|blocked|failed|refused|unknown|missing`, and
exits `0` when the result file says `done` or the pane has been idle past the
window, `1` on `--timeout`, `2` when the session is gone, `3` when the result
file says `blocked`, `4` when it says `failed` and `5` when it says `done` but
its `checks=fail`: a done CI disagrees with is a look, not a finish. A
`checks=pending` result is not accepted as done, so the watch keeps polling
until a job answers or `--timeout` stops it. It never stops anything.
`released` is the client's released-session overlay, in two frames: the
chooser (`This session was released. Choose a model…`) needs a model, and the
re-admitting frame (`Your free session ended… Send a message`) takes one
Enter and then a message, which the hours and concurrent-session refusals do
not. `--retry-released` makes the watcher press that Enter: one key per
attempt, then a bounded proof that the overlay is gone and a turn (or the
fresh idle prompt) is back. `--max-retries N` bounds the attempts (default 2),
and each is recorded as `released=yes retry=1/2` followed by `retried=yes` or
`retried=no reason=…` in `.supervisor.log`; an exhausted set prints
`retried=no reason=exhausted` with `sent=no` and the final
`state=released-retry attempts=N/M verdict=exhausted`. A message for the
chooser is not typed: it waits for the model choice. The retry never types into the
hours, concurrent-session or other refusal frames, and a run it salvaged
carries `retries=N` in `.agent-result` so it is not read as a clean first
attempt. A capacity queue gets the same policy once per run (`--queue-wait`),
so a watcher changes the model instead of looping on the queue.
`autostop` is `watch` followed by a stop and an evidence record; a
`done`, `blocked` or `failed` result is stopped, and so is a `done` whose
checks failed; the exit status is watch's (0, 3, 4 or 5). `autostop --keep-warm` keeps that finished session until its paid
hour ends and then stops it, so the hold cannot outlive the hour it was kept
for. `start --auto-stop` runs it detached, with `--keep-warm` when the launch
had it.

`wait` is the blocking form without a watcher: `wait NAME [NAME...]` returns
when every named session is over (`--any` returns on the first), with `done` as
0, `blocked` 3, `failed` 4, a session that is gone 5, a `--timeout` 2 and a
usage error 1, and it prints one `name=... state=... elapsed=...s result=...`
line per session at the end (`--json` for an object, `--quiet` for nothing on
success). A resting pane with no `.agent-result` is an agent between turns,
never a finish. It creates, sends to and stops nothing, needs no tty or tmux
client, and never calls a released pane done, so it is safe in a script:

```bash
spawn-freebuff-agent wait t355-runtime --timeout 600 || echo "not done: $?"
```

`claims` is the CI or pre-push form of the same guard: it maps the changed
files (the diff against `--base`, default `origin/main` then `main`, plus the
index, worktree and untracked files) to `concord check`, or checks the FILES
it is given. `claims=overlap` names the claimant and exits 1; `--task ID`
excludes that task's own claim. A missing Concord prints `claims=skipped
reason=no-concord` and exits 0, so the hook is safe to install before Concord
is:

```bash
# .git/hooks/pre-push
spawn-freebuff-agent claims --base origin/main || exit 1
```

`monitor` follows every live `fb-*` session at once and records what changes,
not what is steady: each scan classifies each session with the same state
function `status` uses and appends one line to `.state-monitor.jsonl` in the
repository root, mode `0600`,
`{ts,name,state,prev,rule,fingerprint,stuck_seconds}`. It prints one line per
transition (`ts=… name=… state=… prev=… rule=…`) and nothing while a session
holds its state, so its output is the history rather than a heartbeat. The
fingerprint is the window hash behind the verdict, or the state and rule when
a file gave it, so two records can say whether the same pane produced the
same state. A scan reads each pane once (aside from the classifier's own
unknown rescan), and the ledger is the monitor's only memory, so a cron
`--once` and a long `--interval` loop see the same past. It reports two
conditions beyond the raw state: `stuck`, a
non-terminal state held past `--stuck-after` (default 1800s), flagged once
per run of that state; and `flapping`, more than three transitions within ten
minutes, which usually means the pane markers disagree rather than the agent
being busy, and is reported once at the crossing. `--once` runs a single scan
and never sleeps; without it the monitor polls every `--interval` seconds
(default 10). It never sends, stops or waits. `--fail-on unknown` makes the
exit status `3` when a session is unclassified, for CI. The ledger is rotated
to `.1` at `--ledger-max-bytes` (default 1 MB), and each record is one short
append, so two monitors on one ledger interleave whole lines and never a
truncated one.

For cron, one scan per interval is enough; the ledger is the monitor's memory,
so a `--once` run and a long loop see the same history. For example:

```cron
*/5 * * * * cd /path/to/repo && spawn-freebuff-agent monitor --once >>.state-monitor.log 2>&1
```

`--file-issues` files one issue per distinct unclassified pane, and the dedup
is the whole feature: a monitor that opens a duplicate on every run is worse
than one that files nothing. When a scan records the transition into
`unknown`, it first reads the label set with one
`gh issue list --label state-unknown --state all` per run and parses every
`<!-- freebuff-state-fp: … -->` marker out of the bodies — a search is not the
primary mechanism, because the index lags right after a creation, which is
exactly when a repeated scan runs — then `.state-monitor-issues`, the local
ledger of what this machine filed, so a network failure or a second machine
cannot produce a duplicate.

The issue is labelled `state-unknown` (created with `--force` on first use) and
titled `monitor: unknown pane state (fp <first 12 hex>)`. Its body is exactly:

- the `<!-- freebuff-state-fp: FP -->` marker, first line;
- the session name as `fb-NAME`, and the first and last time it was seen, as
  epoch seconds;
- the commit of the tool copy that filed it (`tool: spawn-freebuff-agent …`);
- the last twelve normalised chrome lines, as its `### Window` block;
- the classifier's decision trail, as its `### Evidence` block.

Nothing else travels. The window is redacted first: `$HOME` becomes `~`,
worktree paths `<worktree>`, emails `<email>`, and long hex or base64 runs
`<token>`. A window that redaction leaves empty files nothing
(`skipped=empty-window`), because an empty report is not evidence. No prompt,
configuration file or repository content is sent.

`--max-issues` (default 1) caps creations per run; the rest print
`skipped=max-issues`. `--dry-run` prints the title and body it would send
without creating anything, and `--ignore-fp FP` records the fingerprint in
`.state-monitor-ignore`, one per line with `#` comments allowed, so a
known-benign chrome is silenced without touching code. A missing,
unauthenticated or repo-less `gh` prints why, files nothing and still exits
`0`: supervision must not fail because GitHub does, and a later run retries
because nothing was recorded.

`list` prints the branch, session, running flag, live state and idle time.
`status` prints the result state, the autostop `watcher`, `session_state`, idle
seconds, the pane tail, the last commit, whether the worktree is dirty, and the
branch's newest PR, open or not. A PR that already merged ends the run there
too (#398): `state=done` the way `sessions` reads it, with `pr_state=merged`
beside the PR line, and `--no-gh` still names the local answer. A closed,
unmerged PR prints `pr_state=closed` and leaves the state alone. A PR that
GitHub answers `CONFLICTING` or `DIRTY` for prints `pr_mergeable=conflicting`
beside the PR line and carries `pr_mergeable` in `--json`, because no
`pull_request` run is created for a PR whose merge commit it cannot build, so
waiting on the checks waits forever; an `UNKNOWN` merge state is GitHub still
computing and prints nothing, and `--no-gh` leaves it `null` instead of
guessing. A run launched with `--model` also prints
`model=<name> hours=<free|Nx|paid|daily>`, the choice `start` recorded, and
omits the line when the run chose none. It also prints `hours=N/M`, the account usage the TUI
draws, from a live pane when there is one. When the pane carries no fraction,
the last line of `.supervisor-hours` is used and labelled `age=47m
source=panel|footer|account`: a ledger reading is one session's observation,
not the account's daily pool, so it is never printed as a bare figure a live
read would be. A repo with no history prints `hours=-` instead of dressing a
guess as a reading.
`--window N` sets the scrollback the classifier reads (default 40) and
`--explain` adds the decision trail described in
[machine-readable output](docs/machine-readable-output.md). `--source` selects
where `session_state` comes from: `pane` (the default, the terminal), `log`
(the turn log above, which still answers after the session is gone), `concord`
(the worktree's `.concord/WORK_STATE.json`, which names the task an agent
reported) or `auto` (the log first, then Concord, the pane when neither has a
verdict, naming the loser when they disagree).

A session also prints its paid hour: `hour=active ends_at=... remaining=1234s
source=account|local` while the window the first message bought is open,
`hour=expired ends_at=...` after it, and `hour=unknown` when there is no
record. `reuse=yes remaining=1234s`, `reuse=no reason=expired` and
`reuse=unknown reason=no-record` are that window as the one question a `/new`
asks: a message inside the hour is admitted without another charge, and after
`expiresAt` it is a new admission. A live pane on the released chooser is
`reuse=no reason=released` with the `--retry-released` hint, because no new
message can be admitted until that session is retried. The re-admitting
released frame is a different row: its Enter is the retry, so `reuse` presses
it and then sends the `/new` brief, and `status` reports that frame under the
same `hour`/`reuse` verdicts as an idle pane. The window is written to
`.worktrees/<name>/.supervisor-hour` once `start` proves the first
submission; the account API's `admittedAt`/`expiresAt` is preferred for a live
session when it answers, and a disagreement beyond a minute is printed as
`hour_disagree=yes` with the local window beside it. The tool never guesses
from the account balance or from when tmux started, so a session it did not
start, or one whose first send was not proven, is `unknown` and not `active`.
`--json` carries the same data as an `hour` object and a `reuse` object.

`hours [NAME]` reads the remaining Freebuff hour budget from a live pane,
never from a guess or a file: the welcome panel's `N/M hours remaining` first,
then the footer fraction next to the model (`DeepSeek V4.1 Flash 10/17 •
high`). `NAME` defaults to any live `fb-*` session. It prints
`hours=N/M session=fb-X age=Ns source=panel|footer`, where the age is the
seconds since the pane last changed, so a stale reading is visible. With no
live session, or a pane that shows no figure, it prints `hours=unknown` and
exits 2. `--json` emits the same fields as one object.

`--source account` reads the same budget from the account instead of a pane:
one authenticated `GET https://freebuff.com/api/web/freebuff-session` with
the client's `default.authToken` from
`~/.config/manicode/credentials.json`, no cookie jar and no fingerprint. It
prints `hours=5/21 reset=2026-11-27T23:00:00Z session=- source=account`, where
the figures are the daily `remaining` and `limit` divided by five, the unit
the TUI draws, and `reset` is the daily refill. A token the server rejects is
named as `hours=unknown source=account status=unauthorized` with exit 2, so a
rejected token reads as the fixable state it is instead of a bare unknown
figure. A missing or tokenless credentials file, a missing `curl` or a server
that does not answer prints `account=unconfigured|nocurl|request` and falls
back to the pane; no token means no request. `--json` carries `remaining`,
`limit` and `reset_at` alongside `hours`, `session` and `source`. This daily
budget is not the same number as a session's paid hour: `hours` says how much
the account has left, while `status`'s `hour` and `reuse` say whether this
session's 60 minutes are still open.

`models [NAME]` lists what the client offers, because it offers no catalog
command: the `/model` picker is the catalog. It opens the picker in a live,
resting session, walks it to the end of the list (the frame draws one page and
the arrow keys scroll the rest into view), closes it with Escape and prints one
`model=<name> hours=<free|2x|paid|daily>` line each, plus
`models=<count> session=fb-X queued=N`. A model the day's set remembers
queueing carries `queue=queued` (JSON: `"queue": "queued"|"clean"`), so it is
marked instead of presented as an equal choice; `--free` keeps those rows too,
because free is still free. `hours=free` means the entry carries no hour
multiplier, so a session on that model spends none of the daily budget; `paid`
is a Paid plan and `daily` a sessions-per-day cap, which are different costs
and are not reported as free. `--free` keeps only the `free` rows and counts
what it printed, so it is the shortlist a launch should pick from when the
account's hours are short. Nothing is submitted, so listing spends no hours. A
session that is working or refused gets no keys at all, and a repo with no
live session prints `model=none` and exits 1. `--json` emits
`{session, count, free, source, queued, models: [{name, hours, price, queue}]}`.

`--source account` reads the same catalog from the account instead of a pane:
one authenticated `GET https://freebuff.com/api/web/freebuff-session` with the
client's token, the request `hours --source account` already makes, so no
session and no `NAME` are needed. The catalog is the two id-keyed maps in that
answer, `freebucks.prices` and `rateLimitsByModel`; the body carries no display
name (checked 2026-11-28), so a row's name is the model id. It prints the same
`model=<name> hours=...` rows and closes with `models=25 free=7 session=-
source=account`, where `free` counts the entries that spend no daily hours; a
Freebucks price of ten is the picker's `2x` (the pool runs five to the hour), a
per-model `rateLimitsByModel` cap with no price is `daily`, and a row with
neither needs a plan, which prints `paid`. `--json` adds `source`, `free` and
each entry's `daily` pool (`recent_count`, `limit`, `reset_at`, or null). A
token the server rejects prints `model=none source=account status=unauthorized`
with exit 2, so it reads as the fixable state it is. A missing or tokenless
credentials file, a missing `curl`, a timeout or a body with no model data it
can read prints `account=unconfigured|nocurl|request|novalue` and falls back to the
pane, which stays the default source; no token means no request.
open PR for the branch. `--window N` sets the scrollback the classifier reads
(default 40), `--source pane|log|concord|auto` selects where `session_state` comes
from (`pane` by default; see the Concord paragraph above), and `--explain` adds
the decision trail described in
[machine-readable output](docs/machine-readable-output.md).

`sessions` is the inventory: one row per `fb-*` session **and** per worktree,
with `WORKTREE yes|missing`, the attached `autostop` watcher (`pid:N`, `dead`
or `-`; the pid is the one `start --auto-stop` wrote to
`.supervisor.log`), the result state, the CHECK beside it, the branch, the
branch's newest PR, the MODEL
column (`Name (free)`, `Name (2x)`, `Name (paid)`, `Name (daily)` or `-` for a
run that chose none), the WAKE column (`acquired`, `unavailable`, `failed` or
`-` for a run that did not ask for the lock), the WARM column (`yes
until=<hour.ends_at>` for a live hold, `no` otherwise) and the HOURS column
(`N/M` for a reading made this run, `N/M age=47m source=panel|footer|account`
for the `.supervisor-hours` ledger, `-` with neither: the source is named
exactly when the reading came from the ledger, so one pane's own drawing of a
refused launch is not read as the account's budget). CHECK is the result check (#310): a `done` names a
commit that must exist, be an ancestor of the branch tip and not be the branch
point it left its base, so the row reads `ok`, `no-commit`,
`commit-not-on-branch` or `commit-is-base`; every other state leaves `-`, and
`state` stays whatever the result file said. An open PR whose merge state is
`CONFLICTING` or `DIRTY` reads `conflict` instead, because GitHub creates no
`pull_request` run for a merge commit it cannot build: the checks will never
start, so the row is one to rebase rather than one to wait on. A PR that already merged ends the
run (#398): the row stops reading `working`, RESULT says `done` when the agent
wrote no `.agent-result`, and CHECK names `merged` — a finished run cannot sit
in the table looking like one in the middle of a useful change. A closed,
unmerged PR is named `closed` and the row is left alone, because withdrawn
work is not delivered work. The state comes back with the `gh pr list` the row
already paid for, and `--no-gh` falls back to the local answer: a branch tip
already in `origin/<base>` that has moved past the point its worktree was
created at, so a branch only behind `main` is never called merged. The merge
state rides in that same `gh pr list`, so a row whose checks were already read
pays no extra call, and `--json` carries it per row as `pr_mergeable`:
`conflicting` for the row above, `null` for every other state, an `UNKNOWN`
merge that GitHub is still computing, and `--no-gh`. A mixed pool is therefore
auditable from one table, instead of by grepping each worktree's log. It
starts from `tmux list-sessions`, so a session with no worktree appears there
instead of only being found when `gc` kills it; `list` also names such
orphans.
`--no-gh` skips the PR column, and `--source` selects the live STATE column
the same way `status` does. The last line counts what was listed —
`sessions=`, `running=`, `worktrees=`, `orphans=`, `finished=` (the live
sessions whose run is already over) and `warm=` (the live finished sessions
whose slot is deliberately kept). When the root checkout is behind its own
`origin/<branch>` it is named once beside those counts, `root=behind n=4`,
because the artifact built from it lacks the merges it has not pulled (#402);
a checkout level with its ref prints no `root=` line at all. The two counts describe different things:
a warm session is still finished. Freebuff counts live TUIs against its
concurrent-session limit, not runs, so a `done` session still holds a slot
until `gc` stops it. A `start` refused by that overlay names them
(`holding_slot=a,b`) and prints the command that frees them, instead of leaving
the next step to guesswork. The hours overlay is recoverable instead: `start`
dismisses it, walks to a zero-hour entry, proves the switch in the footer and
sends the brief there, and `send` does the same with the follow-up. A pane
whose picker has no zero-hour entry is the only hours refusal left, and it
prints `model=none` with `model_error=no zero-hour model`. Neither overlay is
waited out as a submit timeout.

`send NAME TEXT` types a follow-up into the live session and presses Enter.
`send NAME -- TEXT` passes text that starts with a dash; `--file PATH` and
`--stdin` carry a long or multi-line instruction, typed literally and
submitted with exactly one Enter. The Enter is not proof: send waits for the
composer to clear and for the turn to begin (or the chat title to change) and
prints `send=fb-NAME sent=yes proof=turn-began|chat-title elapsed=...s`. A
pane that is already mid-turn queues the text rather than starting a turn,
which is reported as `proof=queued queued=yes` and is not a failure. A
swallowed Enter is `sent=no reason=no-turn` with the pane it read: nothing is
retyped and the session is left alone, exactly like a launch's unproven
brief. A queued text then gets the queue policy above: `--queue-wait` bounds
the wait, the text is re-sent on the next model, and an exhausted budget exits
2 with the verdict and the text still parked. `--submit-timeout` and `--poll`
bound the submission wait, and `--json` emits
`name`, `sent`, `proof`, `queued`, `reason` and `chars`. It refuses to type
into a pane showing the concurrent-session, hours or released chooser overlay,
or the model picker, where Enter takes over another session, opens the model
picker or only recovers a model instead of submitting the text, and says which
frame it saw. The released chooser is refused with `reason=released-model` and
a hint naming `watch NAME --retry-released`; `status` says `reuse=no
reason=released` for that chooser. The re-admitting released frame is not a
refusal: `send` presses its Enter, then types the message, exactly as `watch
--retry-released` does, and reports the turn it started.

`send --force` (and `resume --force`, `reuse --force`, `pool assign --force`)
sends past a recorded vendor strike for the day, exactly as `start --force`
does. Without it the day's gate refuses the call before any key is typed.

`send NAME --resume TEXT` follows up a finished run: the session is relaunched
in its existing worktree and branch, and TEXT is typed as its first message
instead of the resume brief. That is the case a plain `send` cannot reach,
where the run is over and the PR still needs a rebase or one more change. It
bumps `.task.md`'s generation and archives the previous `.agent-result`, as
`reuse` does, so the old `done` cannot be read as this run's evidence; the
hour is guarded the same way, with `--new-hour` for an expired window and
`--assume-hour` for an unknown one. It prints
`send=fb-NAME resumed=yes generation=N sent=yes proof=turn-began`. A live
session is not resumed: the flag is for a stopped one, and the refusal prints
`resumed=no`.

`reuse NAME [--issue N] [--prompt TEXT]` (alias: `send --new`) sends
`/new <brief>` into a live session, clearing the old conversation while the
paid hour and the concurrent slot stay open. `start --reuse NAME` is the same
assignment with a launch's flags, for consuming a session kept with
`--keep-warm`: it types nothing extra, refuses a session that is not warm, and
requires the same issue and branch the worktree was launched with. Use it for a review fix, a retry
after a failed test, or a follow-up on the same issue, where the previous
transcript is the problem rather than the task. It works only on an `idle`,
`done`, `blocked` or `failed` pane, or on the re-admitting released frame
where one Enter comes first: a `working` turn is `send`'s job and an `unknown`
pane is unreadable. It refuses the released chooser and the picker, which have
no composer to receive `/new`, and refuses a different issue unless
`--allow-issue-change` is given, because the
branch and worktree belong to the first issue. The brief names
`generation=N`, the previous `.agent-result` is archived as
`.agent-result.<generation>` and `.task.md` gets the new generation, so the old
`done` cannot make the new task look finished. The hour is guarded: an expired
window needs `--new-hour` (that send is a new admission and a new charge), and an
unknown one needs `--assume-hour`, so a reuse never spends an hour silently.
It prints `reuse=fb-NAME generation=N issue=N hour=active|expired|unknown
sent=yes|no reason=...`; `--json` carries the same fields plus
`previous_result`. A brief the ledger already saw is refused, an accepted send
is jittered when `--max-sessions` allows several, and the issue's `status:*`
label moves back to `working`. A swallowed Enter is reported as `sent=no`, is
never retyped, and leaves the pane for inspection.

`stop` is a hard kill. `stop --pr-merged` stops every live session whose PR has
already merged, so a run that has nothing left to deliver cannot spend the
rest of its paid hour: it reads the PR's state from gh (open, merged and
closed alike) and, for a branch with no PR at all, the branch tip already in
`origin/<base>` and past its worktree's creation point. A session whose PR is
open or closed-unmerged is skipped and
named, and the worktree and branch stay as they do for any stop.
`stop --graceful` sends `Escape` to end the turn, waits
up to `--wait` seconds (default 20) for the pane to reach `done`, `idle` or
`refused`, then stops and appends `pane_state=`, `interrupted=` and the wait
to `.supervisor.log`. If the pane is still `working` when the window expires
it stops nothing and exits 1, so a kill cannot land between an edit and its
commit by accident.

`gc` stops sessions that are `done`, `blocked` or `failed`, stuck on the
concurrent-session overlay, idle for more than `--idle-hours` (default 12), or
whose worktree no longer exists. Busy, approval and `unknown` panes are
skipped with a reason, and `--dry-run` only reports. `gc --keep-warm` skips a
finished warm session while its hour is still open (`skip ... reason=warm`)
and stops one whose hour has expired; an unknown window is skipped, because it
is not evidence of an expiry. Without the flag a warm session is stopped like
any other finished one. `gc` never removes worktrees or branches. `--prune-worktrees` opts in to the cleanup commands for
sessions it stopped: it prints them and never runs them, and it never offers
one for a `refused` launch, whose branch was never pushed and whose worktree
may hold the only copy of the agent's edits.

```bash
git worktree remove .worktrees/103-example
git branch -d issue/103-example
```

A session whose run is over is still a live TUI to the vendor, so it keeps
holding a concurrent-session slot until something stops it. `sessions` counts
these as `finished=`, and `gc` is the command that frees them: their result is
already recorded, so nothing is lost by stopping them. A session kept with
`--keep-warm` is the exception: its `warm=` count and WARM column mark the
slot as deliberately held until `hour.ends_at`, which is what a following
`start --reuse` or `reuse` spends.

`stop` only kills the tmux session; the worktree and branch remain.

`finish NAME` turns a worktree whose agent turn ended into a PR without a new
vendor session: no TUI, no account slot and no paid hour. That is the case the
released-session and idle-turn worktrees leave behind — a substantial diff, no
`.agent-result` and no PR. It runs the five steps a reviewer ran by hand:
commit whatever is staged or dirty (`git add -A`; the subject is the brief's
title with ` (#issue)`, and the body only says why the commit exists), merge
the base ref (`origin/main` when it exists, else `main`), rebuild with
`./build.sh` and `./build.sh --check`, run the area the branch touched
(`--area A` names `test/A.sh`, and a rebuild that changes the artifact is
committed as `chore: rebuild the artifact (#N)`), then push the branch and run
`gh pr create` with the check count in the body. `--no-merge` and `--no-build`
skip those steps and `--dry-run` prints the plan, including the composed
subject, without writing. The result is one line,
`finish=pr name=… branch=… commit=… merged=… checks=N pr=N url=…`; `--json`
emits the same fields as one object.

A worktree that still has a live session is refused (`use send or stop
first`), as is a clean tree with no commit of its own (`finish: nothing to
finish`), an open PR for the branch (`pr=N url=…`), a missing `gh` or remote,
and an issue it cannot name. A merge conflict stops with `finish=no
reason=conflict files=…` and leaves the conflict in place: `finish` never picks
a side with `-X ours` or `-X theirs`. A failing area opens no PR, prints the
`FAIL` lines and keeps the worktree and branch. On success the branch is
pushed, `.agent-result` records `state=done`, the PR URL, the commit and the
checks, so `status` reads the finished run afterwards; the brief, the result,
the refusal and the other run evidence are excluded from git and never
committed. Like every other subcommand, run it from the main checkout.

`rebase NAME [--base REF] [--no-build] [--json]` replays a worktree's branch
onto its base (the brief's base, default `main`, and `origin/` first when it
resolves) without a vendor session, for `git rebase` by hand. The generated
artifact is dropped when it is the only dirty path: it is what `src/` builds,
not work, and a dirty copy is exactly what makes `git rebase --continue`
refuse a tree whose conflicts are already resolved — and say so with a message
about merge conflicts. Anything else dirty is named in `reason=dirty
files=…` and left alone. A replay that conflicts stops with `rebase=no
reason=conflict files=…` and leaves the conflict in place; resolve the files,
`git add` them and run `rebase NAME` again to continue, which is safe because
the artifact in the way is dropped first. After a clean replay it runs
`./build.sh` and `./build.sh --check`, commits a changed artifact as
`chore: rebuild the artifact (#N)`, and reports `build=ok` itself instead of
leaving the stale artifact to CI. `--no-build` skips the rebuild and its
check, and `--json` emits the same fields as one object. A worktree with a
live session is refused (`reason=live`): finish or stop the turn first.

## Exporting a conversation

`export [NAME] [--doctor] [--chat TIMESTAMP] [--latest] [--all] [--format
md|json|txt] [--out FILE] [--raw] [--tool-output-lines N] [--from-record
[--strip]] [--scrollback [--lines N] [--strip]]` reads
the conversation the
client already wrote under `<config>/projects/<name>/chats/<timestamp>/`, with
no TUI, network call or `gh`. The config root is
`${FREEBUFF_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/manicode}`. The
default chat is the newest by `chat-meta.json`'s `messagesMtimeMs` (falling
back to the directory name); `--chat` names one and `--all` writes every chat
in the project directory. `md` renders user and assistant turns with their
timestamps, tool calls as fenced JSON, and tool output cut to
`--tool-output-lines` (default 40); `json` is the normalised message array;
`txt` is the same content without markdown; `--raw` copies
`chat-messages.json` untouched and needs no python3. A block or message
variant the renderer does not know is kept as fenced JSON rather than
dropped. `--out FILE` writes the document there, mode `0600`, because a
transcript can contain code and whatever secrets the agent saw; without it
the document is stdout and the summary (`path=… messages=… bytes=… chat=…`)
is stderr, so piping to a JSON tool stays valid. Exit `3` is no chat for the
session, `4` a name that is not a worktree, `5` a missing store or chat
layout (the message names the path), and `6` `state=partial` when a file
that is still being written does not parse after a brief retry; that path
never leaves a truncated document behind. The renderer needs python3 (the
same optional dependency as `gui --serve`); `--raw` does not.

`export --doctor [NAME]` answers whether that store is still the shape this
reader expects, without reading a chat: it prints the config root, the
project and chat directories, whether `chat-meta.json` parses and whether
`chat-messages.json` is the documented array of messages. It exits `0` when
the store matches, `5` when the store or the chat layout is missing, and `7`
when the layout is there and does not match — so a Freebuff upgrade that
renames a file reads as "layout changed" with the expectation named, never as
an empty transcript with exit 0. It needs no python3, and it reports a
project whose worktree is gone (`worktree=no`) instead of refusing the name.
NAME is optional: without it the probe checks the store and stops.

If you would rather have the client write the file itself, type `/export
[FILE]` in the TUI: Freebuff 0.2.38 writes the full conversation to
`freebuff-chat-<chatId>.md` in the project root by default, a `.json` name
writes the raw messages, an existing file is refused rather than overwritten,
and a path outside the project root is refused. It needs the live TUI, so it
is a manual escape hatch and never a CI check; `export` reads what the client
already wrote and still works after the session is gone.

`--from-record` reads the session's own cast instead — the one `start
--record` piped from the pane — so a run whose vendor store was pruned,
renamed or never written still exports. The transcript is the recorded bytes
with ANSI escapes removed, and `--strip` collapses TUI redraws: a carriage
return replaces the line it overwrote and a repeated frame prints once, so a
spinner settles on its last frame; without it every frame keeps its own line.
The raw cast on disk is never rewritten and the read needs no python3. A cast
the `--record-max-bytes` cap ended carries its `# truncated at N bytes`
marker in the transcript. `--strip` without `--from-record` is refused, as is
`--from-record` with the store selectors, and exit `3` also covers a worktree
with no recording.

`--scrollback` is the last resort, for a session that ended before any record
existed or a Freebuff build whose store layout differs: one `capture-pane` of
the pane the live session still draws into, keeping the screen plus as much
history as the pane holds, with the store never read. It is lossy by
construction — TUI redraws repeat lines and anything scrolled past the pane's
`history-limit` is gone — so the transcript opens, in every format, with a
header naming the source, that limitation and the limit; `json` also carries
`source`, `store`, `lossy`, `history_limit`, `truncated` and `lines`.
`--lines N` captures N lines of history instead of all of them, and asking for
more than `history-limit` warns with the limit and the `tmux set-option -g
history-limit` that raises it rather than returning a short transcript
quietly. A stopped session has no pane left to read, which is exit `3` and no
file; the same `--strip` collapses redraws here as in `--from-record`, the
bytes go through that one stripper, and no python3 is needed.

### Transcripts: what they hold, and how long they survive

A conversation read from the store, and a cast written by `start --record`,
both contain what the agent saw: your prompts, the code it read and wrote,
command output, and anything sensitive that passed through — a token in a
log, a key in a `.env`, a hostname. `export --out` and every cast are created
`0600`, and nothing here is uploaded: `export` reads local files, makes no
network call and calls no `gh`, and the cast is written by tmux on this
machine. Treat an exported file as a secret.

Nothing is deleted on a timer. A cast lives beside its worktree as
`.worktrees/<name>/session.cast` (gzipped by `stop`) and stays until you run
`recordings --prune --older-than N` or `--max-bytes N`, which never touches a
live session, or until you remove the worktree yourself. Freebuff's own chats
are the vendor's to keep: a 0.2.38 store still had chats from 2026-11-08 on
2026-12-01, so no pruning was observed, but the file name has changed — chat
directories written by an earlier build of the same client carry `log.jsonl`
and no `chat-messages.json`, which `export` reports as a missing layout and
`export --doctor` as `layout=changed`. Keep `start --record` on for a run
whose transcript matters, and read it back with `--from-record` when the
vendor store is gone.

## Machine-readable output

`sessions --json` and `status NAME --json` emit the table and the `key=value`
lines as JSON, for a GUI, a dashboard or a script. The human output is
unchanged and the JSON is built in bash without `jq`. The shapes, the `null`
rules for a missing value and the classifier's `evidence` object are in
[machine-readable output](docs/machine-readable-output.md). Both views also
carry the transition ledger's `since`, `attempts`, `transitions` and `phrase`,
which is what the GUI card renders.

`sessions --json-lines` streams the inventory instead of waiting for the
slowest field: one `{"type": "row"}` per session from the file-only fields, a
`{"type": "patch", "phase": 2|3, "field": ...}` per field as it is read, and
a final `{"type": "done", "sessions": N, "seconds": S}`. `--phases 1` is
file reads only and calls no git, `gh` or tmux, so a reader can paint before
the slow reads finish; `--phases 2` is the tmux runtime and `--phases 3` is
`gh` plus the one `git status` behind `stalled`. The protocol is in
[machine-readable output](docs/machine-readable-output.md).

## Static snapshot and browser GUI

`gui --snapshot FILE [--watch N]` writes one self-contained, read-only HTML
page from `sessions --json` — no server, no network and no external assets, so
it works on a phone over `file://`. `gui --serve` serves the same page over
HTTP from python3's standard library, with a token on every route, optional
forms — including a collapsed `Send` form per live session that a confirmation
checkbox and a length cap guard — and an optional ttyd terminal per card; the
CLI stays the only source of state. A card's heading opens a read-only pane
view (`/session/<name>`) that reloads every 2 s unless `--session-refresh N`
says otherwise (`0` off), and takes at most `?lines=` (55 by default, 300 at
most) lines from one `capture-pane`; once the session ends the view keeps its
last frame, or its result file's evidence, and says so instead of reloading. `--source` is forwarded to `sessions` and to the pane route's `status`,
so the cards, `/api/sessions` and `/api/session/<name>/pane` name the same
source and the same loser. `GET /live` is the progressive page: it paints the
same cards from the file-only `sessions --json-lines --phases 1` read and
streams the slow fields from `/api/live` into them, one flushed ndjson line per
field, through `/live.js`; it is the only route that carries a script and a
`script-src 'self'` policy, and `/` keeps the strict policy and no script. It
is at `http://127.0.0.1:7788/live` on a default `gui --serve` (or at the URL
`--port` prints); `gui --snapshot FILE --progressive` writes the same skeleton
as a file, still with no script and no `script-src`. Headers, the nonce and
`Origin` rules, ttyd and the routes are in
[static snapshot and browser GUI](docs/browser-gui.md).

## Threat model and deployment

The server is one shared secret in front of an inventory and three actions on
agents that each have a shell, bound to loopback by default. [The threat
model](docs/threat-model.md) covers what that protects and what it does not —
the token is not encryption and leaks through URLs, a `0.0.0.0` bind exposes
every pane, the response headers and the CSP, Host validation and DNS
rebinding — and how to put TLS and auth in a proxy in front.

## Concord: a second local store

[Concord](https://github.com/Get-Concord-AI/concord-mcp) is an optional
coordination layer whose state lives in the repository, under `.concord/`. This
tool neither installs nor drives it: `start --claims` and `claims` run
`concord check` when the binary is there, `status --source concord` reads
`.concord/WORK_STATE.json`, and without the binary both paths skip by name.
What follows is what the second store costs when it is there, and how to turn
each part off.

### What `.concord/` holds, and why it stays out of git

`concord setup` creates `.concord/` at the repository root: `concord.db` (the
SQLite store of agents, tasks, claims and messages), `HANDOFF.md` and
`REVIEW_PACKET.md` (the latest handoff and review packet as markdown),
`WORK_STATE.json` and `events.jsonl` (a snapshot and an append-only log of the
work state), and `.gitignore` — Concord's local-mode file table lists its entry
as `*`. Linked git worktrees share the primary checkout's store, so one
repository has one `.concord/` however many `fb-*` sessions run in it, and
`status` picks the run by the worktree's branch.

It is local: `concord setup` writes nothing else and `concord cloud login` does
not upload the store. Local is not private, though. The files are plaintext,
owned by your user and readable by any process running as you, and
`concord.db`, the handoff and the review packet hold messages, task text and
whatever an agent put there, exactly as the pane and `export` do; most of it is
another agent's view of this repository's work. The files outside the
repository are `~/.concord/global.db` (global mode), `~/.concord/config.json`,
`~/.concord/credentials.json` (mode `0600`, Cloud only), `~/.concord/machine.json`
and the telemetry identity below.

Concord's own setup writes `.concord/.gitignore`, so a setup tree commits none
of it. This tool does not rely on that: `start`, `resume`, `watch`, `finish`
and `pool` append `.concord/` to `.git/info/exclude` in the repository's common
git dir (#154), so every linked worktree inherits the exclusion and a session
that used its work-state tools is never reported dirty or committed by
`finish`. Verify the rule in your own checkout:

```bash
git check-ignore -v .concord/concord.db
```

If it prints nothing, no rule matches: add `.concord/` to `.gitignore` before
the next commit. A committed database is the whole coordination history, not a
file an agent meant to share.

### Telemetry is on by default; turn it off in the environment

Every `concord` and `concord-mcp` process sends product telemetry to
`getconcord.ai/api/telemetry/v2` and prints a one-time notice the first time it
runs. It sends random installation and invocation ids; irreversible per-install
pseudonyms for workspaces and task flows; Concord, Node and platform versions;
normalized client metadata; operation names, outcomes and durations; aggregate
overlap and edit-guard results; message delivery stages and latencies; task
lifecycle transitions and elapsed time; and any acceptance, integration,
human-intervention or rework outcome that was reported. It never sends code,
file or repository paths, remotes, usernames, raw task or agent ids, message
ids or content, command arguments, tool inputs or outputs, or task content. The
receiving server records the request's IP address and a derived country code,
with no automatic expiry. `concord cloud` commands send no telemetry, and
neither does a machine linked to Cloud.

Off is one variable, inherited by every child:

```bash
export CONCORD_TELEMETRY_DISABLED=1   # or: export DO_NOT_TRACK=1
export CONCORD_NO_UPDATE_CHECK=1      # the daily update check is its own request
```

Put it in your shell profile rather than on one command line: `start --claims`
and `claims` run `concord check` as a child of this tool and pass the
environment they inherit, so a variable exported in the shell that launched
`spawn-freebuff-agent` reaches the check. The installer above is the exception
— it only downloads the archive — so the variable matters from the first
`concord` command on. The identity lives in `~/.config/concord/telemetry.json`
(`$XDG_CONFIG_HOME/concord/` when set); deleting it resets the installation
id, it does not disable anything. To confirm the setting took, point
`CONCORD_TELEMETRY_URL` at a listener you control on a first run: the notice is
printed once, so its absence alone is not proof.

### Prompting stays disabled

Concord can prompt an agent: a reachable session can be sent a direct prompt or
reply, and its OpenCode adapter queues a prompt that starts a turn while the
session is idle. Freebuff is an MCP client, not a Concord-reachable host (the
open question in #64), so this tool cannot wire that path up — and it does not
try. Nothing here sends a message *through* Concord: `--claims` only runs
`concord check`, `--source concord` only reads an export, and both are absent
whenever the binary is. That is deliberate. A brief reaches a session through
this tool's hashed brief ledger (#48) and its refusal vocabulary (#47), which
see every character this tool types and refuse a duplicate before Enter; a
prompt Concord types into a TUI bypasses both. Prompting therefore stays off:
do not run `concord message` or a Concord adapter harness against an `fb-*`
session. If it is ever wanted, the prompt has to go through the same ledger
first — that is #48's work — rather than around it.

### What the installer puts on disk, and how to remove it

This tool has no Concord installer and never runs one. The documented one is
`curl -fsSL https://getconcord.ai/install.sh | sh`, which redirects to the
latest GitHub Release's `install.sh`, downloads `concord-<os>-<arch>.tar.gz`
plus a `.sha256` from the same release, verifies the checksum, and unpacks a
build that bundles its own Node runtime. It writes:

- `~/.concord/standalone/versions/<version>/` — the release, including
  `node/bin/node`, and a `lib/standalone.json` marker naming the install and
  bin directories;
- `~/.concord/standalone/current` — a symlink to that version; the previous
  version is kept for an MCP server that is still running;
- `~/.local/bin/concord` and `~/.local/bin/concord-mcp` — two-line `sh`
  launchers that `exec` the bundled node.

`CONCORD_INSTALL_DIR`, `CONCORD_BIN_DIR` and `CONCORD_VERSION` move or pin
those locations. The script needs `curl` and `tar`, refuses musl Linux (such as
Alpine) and any OS or architecture it has no build for, and is a pipe to `sh`
with no signature: the only integrity check is a checksum fetched from the same
origin, so it trusts getconcord.ai and GitHub Releases, not this repository.
Read it first if that matters:

```bash
curl -fsSL https://getconcord.ai/install.sh | less
```

Remove what it created, then what `concord setup` added:

```bash
rm -rf ~/.concord/standalone                        # or $CONCORD_INSTALL_DIR
rm -f ~/.local/bin/concord ~/.local/bin/concord-mcp # or $CONCORD_BIN_DIR
rm -rf <repo>/.concord ~/.concord/global.db ~/.config/concord
```

`concord setup` also merges an MCP entry into the client configs it finds
(`.mcp.json`, `.cursor/mcp.json`, `.gemini/settings.json`, `.grok/config.toml`,
`~/.codex/config.toml`) and a Concord block into `CLAUDE.md`; `concord setup
--global` writes user-level instruction files too, and `--no-global` removes
what it added. Review those with `git diff` and your client's config after
setup, and remove the block by hand if you uninstall. `~/.concord/config.json`,
`machine.json` and `credentials.json` are left by global mode and Cloud login
and can go with the rest once Concord is gone.

## The 180x55 rule

At 120x40 the Freebuff TUI stays in canonical mode and silently ignores the
prompt, so `start` waits for raw input and the `Enter a coding task` line
before sending, then requires proof that a turn began. The readiness
predicate, the submission proof and the capacity pre-flight are in
[TUI constraints](docs/tui-constraints.md).

### A tmux server that outlived its mount

tmux keeps the directory its server was started from, so a mount that drops
and comes back leaves the old server holding a dead handle on it: the server
is alive, `has-session` still lists its sessions, and every shell it spawns
dies in `getcwd` before Freebuff runs. A launch in that state used to read as
`reason=no-session`, which points at the vendor. `start` and `resume` now
probe the server before launching (one throwaway session whose shell prints
its own cwd) and refuse with `reason=stale-tmux`, naming `tmux kill-server`;
a launch that still fails this way is reported with the same reason.
`--restart-tmux` replaces the server for you, and it is opt-in because the
server is shared: restarting it ends every `fb-*` session on it, not only the
ones on the dead mount.

## Vendor policy

Freebuff polices scripted or automated use and counts a strike against the
account for a repeated message. The tool makes every stock brief unique by
construction, keeps a ledger of sent hashes, jitters launches and records a
refused send instead of retrying it; that avoids tripping the filter by
accident and does not make automation permissible. A refusal that names
`strike N today` is the account's and stops the day's next send on every
path that types a brief -- `start` and its `--slot`/`--reuse` forms,
`pool assign`, `reuse`, `resume` and `send` -- until the reset the refusal
named; each takes `--force` to send anyway. Between one launch and the next,
`--launch-gap` (default 600s) is the spacing a wave keeps, so a supervisor
working a list of issues one at a time is not itself the burst the detector
answers; a strike or a new day's reset stands that spacing down. See [vendor
policy](docs/vendor-policy.md).

## Safety

- The tool writes only under `.worktrees/` in the target repository, plus
  `.supervisor-briefs.jsonl` in its root (the last 20 sent-brief hashes, plus
  any refused hash), `.supervisor-hours` (one line per account-usage reading),
  `.state-monitor.jsonl` when `monitor` runs (one line per state transition,
  rotated to `.state-monitor.jsonl.1`), `.state-monitor-issues` (one line per
  filed state issue) and `.state-monitor-ignore` (the fingerprints `--ignore-fp`
  silences), plus `.git/info/exclude` entries for `.worktrees/`, `.task.md`,
  `.agent-result`, `.supervisor.log`, `.supervisor-briefs.jsonl`,
  `.supervisor-hours`, `.supervisor-launch` (the time of the last proven
  launch, the wave's spacing), `.supervisor-models` (the day's observed queue/cost
  set), `.supervisor-transitions.jsonl` (one append-only line per transition
  with its evidence and attempt, rotated to `.supervisor-transitions.jsonl.1`),
  `.supervisor-record`, `session.cast`,
  `session.cast.gz`, `.state-monitor.jsonl`, `.state-monitor-issues`,
  `.state-monitor-ignore`, `.concord/` (the work-state export a Concord
  workspace writes) and `local.properties`. With `--file-issues` the redacted
  chrome window is sent to `gh`. `--claims` and `claims` run `concord check`,
  the only other process this tool starts that talks to the network; see
  [Concord: a second local store](#concord-a-second-local-store) for what it
  sends and how to turn it off. A refusal also writes
  `.worktrees/<name>/.refusal`,
  which `stop` removes. The session cast is the pane's own bytes, so it stays
  local like `.supervisor.log`. `replay` and `recordings` read it; a cast is
  never attached to an issue.
- A running agent uses its normal shell approvals. Do not attach and type while
  it is working; use `send` for a deliberate follow-up.
- Auto-stop and `gc` only kill `fb-<name>`, after appending the pane tail,
  commit, dirty flag and PR to `.worktrees/<name>/.supervisor.log`.
- `hours --source account` and the `start` pre-flight make one read-only GET
  to `freebuff.com` with the bearer token from the client's
  `credentials.json`. Nothing else leaves the machine, and without a token no
  request is made at all.
- `stop`, auto-stop and `gc` leave the branch and worktree in place on purpose.

## Limitations

This is a TUI supervisor, not a headless API: status is a pane capture by
default, the markers are tied to the Freebuff release, and a session throttled
mid-run reads as `idle`. The Concord source is opt-in and reads only an export
another tool wrote; it does not install or drive Concord, and its `unknown`
map means the pane stays the fallback. The store that export comes from, its
telemetry and its installer are in
[Concord: a second local store](#concord-a-second-local-store). What the deviceless suite covers, and
the rest of the known limits, are in
[limitations](docs/tui-constraints.md#limitations).

## Upstream

Freebuff has no one-shot or headless mode and none is planned: the docs state
it, the requests for one are already filed, and the only movement is inside
the official binary. The `.agent-result` protocol and the pane markers are the
design, not a workaround. The evidence, and what each upstream patch would
change here, is in the [upstream
note](docs/tui-constraints.md#upstream-expect-the-tui-to-stay-the-only-mode).

## Contributing

Before changing anything, read [`AGENTS.md`](AGENTS.md) for the rules and
[`docs/development.md`](docs/development.md) for the file map, the recipes for
adding a subcommand or a check, and how to read a failing run.

`main` is protected by the ruleset `main: pull requests only`: a pull request
is required, with zero required approvals so a solo maintainer can still
self-merge. Deletion and non-fast-forward pushes are blocked, and the ruleset
has no bypass actors — the maintainer is subject to it too. Work therefore
arrives as a branch plus a PR, not as a direct push to `main`.
