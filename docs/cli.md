# spawn-freebuff-agent CLI reference

Generated from the flag spec in `src/13-flags.sh` by `./build.sh`.
Do not edit it by hand: `./build.sh --check` fails when this file
drifts from the spec. `help COMMAND` prints the same rows as prose.

## start

```
  spawn-freebuff-agent start --issue N [options]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--issue N` | required | GitHub issue number (required) |
| `--name TEXT` | issue-N | worktree/session name (default: issue-N) |
| `--branch BRANCH` | issue/N | new branch (default: issue/N) |
| `--base REF` | main | base ref (default: main) The branch point. A local branch is cut at its own tip and compared with origin/<base> as the last fetch left it, without fetching: when that ref is ahead, the launch prints base=main base_behind=N hint=git fetch origin (or pass --base origin/main) before the worktree exists, and --json carries base_behind (0 when they are level, null when the base names the remote tip itself). It is a warning, never a refusal: a stale base still builds. Pass --base origin/main to cut at the fetched tip. |
| `--pr-base REF` | --base | ref the brief tells the agent to open its PR against (default: --base). The branch point and the PR base are separate: a tree cut from a feature branch still opens its PR against main. |
| `--task-file FILE` | - | use a custom brief instead of the generic one |
| `--claims FILE` | - | check the paths this session intends to edit against a Concord workspace before anything is created (`concord check`). PATHS is comma- or space-separated; a path an active task already claims fails the launch with the claimant named, and the paths are also written into .task.md so the agent claims them. Without the concord binary the launch prints claims=skipped reason=no-concord and behaves as if the flag were absent (FREEBUFF_CONCORD points at another binary). |
| `--title TEXT` | - | issue title (otherwise read with gh) |
| `--url TEXT` | - | issue URL (otherwise read with gh) |
| `--sdk-dir FILE` | - | write sdk.dir into local.properties |
| `--auto-stop` | off | stop fb-<name> after the agent finishes |
| `--idle-seconds N` | 120 | idle window for --auto-stop (default: 120) |
| `--poll N` | 5 | watcher poll interval in seconds (default: 5) |
| `--ready-timeout N` | 120 | seconds to wait for the TUI to take raw input (default: 120); a cold first launch can need more than the old fixed 45s |
| `--ready-poll N` | 0.5 | seconds between readiness checks (default: 0.5) |
| `--trust-agents` | off | pass --trust-agents to Freebuff, which loads this worktree's .agents files and mcp.json without asking. It trusts repository-supplied code with your permissions, so it is opt-in and never a default; the vendor's own help describes it as "for CI", not a general answer to every prompt. Without it, a launch that stops at the trust prompt fails at once and names the directory. |
| `--submit-timeout N` | 20 | seconds after the Enter to see the turn begin or the chat title change (default: 20); a brief that never proves submission is reported as sent=no and the session is stopped, never retyped |
| `--queue-wait N` | 120 | seconds a queued brief waits for the capacity queue to clear before the model is changed (default: 120). The queue's own ETA short-circuits the wait: an `about 300s` line switches at once. At most 2 switches per session, then queue=exhausted with the model, position and waited seconds, and no more keys. The session and the parked brief are kept. |
| `--force` | off | launch even though a vendor strike is recorded for today. A strike is the account's: the refusal names `strike N today`, strikes reset with the daily hours, and every path that types a brief refuses while it stands -- start, its --slot and --reuse forms, `pool assign`, `reuse`, `resume` and `send` -- so a batch is not fed into the same detector (#388, #391). --slot and --reuse forward it to the command they delegate to. |
| `--launch-gap N` | 600 | refuse a launch that lands within N seconds of the last proven one (default: 600). The spacing is a precaution, not a measured threshold: a wave that launches issue after issue in seconds is the shape an automated-use detector reads as a script, but on 2026-12-03 three launches inside twenty minutes -- the last 172 s after the one before -- were all accepted, while the one refusal on record came with 26 minutes between launches (#533). The refusal is `launch=no reason=launch-gap age=42s gap=600s next=...` before tmux, with the worktree kept and no key typed. Only a proven send moves the clock, a strike or a new day's reset stands it down, and 0 disables the spacing. FREEBUFF_LAUNCH_GAP sets the default (#401). |
| `--max-sessions N` | 0 | refuse to start while N fb-* sessions are live |
| `--wait-slot` | 300 | wait up to N seconds (default: 300) for a free slot instead of failing; requires --max-sessions With N > 1, each send is jittered by a random delay so a burst does not reach the TUI in one second. A launch that lands while another client is still booting is delayed the same way before tmux starts. |
| `--keep-warm` | off | leave a finished session alive until the paid hour it bought ends, instead of letting the run be stopped at once. The session keeps its vendor slot and its hour keeps running, so this is opt-in and off by default. With --auto-stop the watcher stops it at hour.ends_at; without one, `gc --keep-warm` or a later `start --evict-warm` does. Allowed without --max-sessions, but warns: the next launch can still be refused by the vendor. |
| `--evict-warm` | off | before refusing a launch because --max-sessions is reached, stop a warm session to free the slot: expired hours first, then the least remaining time. A `working` session is never evicted, and a session this flag did not mark warm is never touched. |
| `--reuse NAME` | - | spend the launch on a warm session instead of a new worktree: the brief is assigned with `reuse`, so the session must still be the same issue and branch. |
| `--slot N` | - | assign this issue to slot-N instead of creating a new worktree. The slot is created if it does not exist, and `pool assign slot-N --issue N` then runs: the previous task is sealed, the slot is switched to the new branch in place (its live TUI keeps the same cwd) and the previous branch is spun out into a review worktree at `.worktrees/<old-task>`. Combining --slot with --reuse, --no-start or a custom --task-file is not supported. |
| `--no-start` | off | create the worktree and brief, do not launch |
| `--record[=RECORD]` | auto | record the session as an asciicast v2 file at .worktrees/<name>/session.cast (default: auto). auto runs the vendor's `asciinema rec` when it is installed and writes a v2 cast this tool replays, and falls back to the builtin writer otherwise (builtin pipes the pane through this tool, off records nothing). The file is gzipped when the session ends, and .agent-result and `status --json` name it. FREEBUFF_ASCIINEMA points the lookup at another recorder. |
| `--record-max-bytes N` | 8388608 | rotate the cast at N bytes into another part event instead of filling the disk (default: 8388608) |
| `--prompt TEXT` | - | send this message instead of the default brief |
| `--model TEXT` | - | choose this model in the TUI before the brief is typed: an exact picker name, or a unique case-insensitive substring of one (`fast` is `DeepSeek V4.1 Flash Fast`). The client has no flag for it, so its /model picker is driven and the footer is read back before a key of the brief is sent. The run prints model=<name> price=<free\|Nx\|paid\|daily>; `free` means the picker printed no hour multiplier under that entry, so the session spends none of the daily budget, while `paid` and `daily` are a Paid plan and a per-day session cap. A name the frame does not draw is found by scrolling the list. An ambiguous or unknown name fails before anything is sent. The client keeps its model in one global key, so the value found before the switch is put back once the brief is submitted. A model that costs more hours than the budget has left is refused before the brief is typed, with the picker entries that fit: the rate is the account's prices map and the picker's own line when that names no model, and the budget is the account's figure or the one the picker draws. Without --model, a launch whose observed-model set remembers a queued model today prefers a zero-hour entry the set does not remember queueing and prints `model=<name> ... queue=clean`; when every one of them is remembered it prints `model=none queue=all-queued` and launches on the client's own model anyway. |
| `--no-gh` | off | do not label, comment on, or set the status of the issue |
| `--no-check` | off | skip the preflight that names a missing tmux, freebuff, stty or git before anything is created (FREEBUFF_SKIP_PREFLIGHT=1 does the same) |
| `--no-local-suite` | off | launch the session with FREEBUFF_SUITE_CI_ONLY=1, so every test area refuses without --local-ok (the runners export it for the run they were told to make), not only a run through the runners: the suite belongs on CI, and the worktree is not meant to spend four phone cores on it |
| `--wake-lock` | off | ask Termux for a partial wake lock before tmux starts, so a run can outlive the screen; optional and never fatal, recorded in .supervisor.log and never released (FREEBUFF_WAKE_LOCK=1 does the same) |
| `--restart-tmux` | off | replace a running tmux server that outlived a dropped mount, before launching. Such a server is alive but cannot start a shell in the worktree, so every launch in it dies as reason=no-session; this ends every fb-* session of that server, so check `sessions` first. Without it the launch is refused with that reason and this command named |
| `--json` | off | emit one object when the launch ends, on success and on refusal: name, session, worktree, branch, issue, sent (yes\|no), ready (yes\|no\|timeout) and model, plus reason when the launch was refused. The pane lines a failure prints move to stderr, so a script reads one object and never parses prose; the exit status is unchanged. The --slot and --reuse forms print the object of the command they delegate to |
| `--dry-run` | off | print the plan, change nothing. A dry run types nothing and spends nothing, so --launch-gap does not space it: the plan is printed while the wave's spacing stands, and the launch that follows is the one spaced (#501) |
| `--help` | off | this text |

## resume

```
  spawn-freebuff-agent resume NAME [--prompt TEXT] [--new-hour]
                                 [--assume-hour] [--max-sessions N]
                                 [--launch-gap N] [--resend]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--prompt TEXT` | - | send this message instead of the resume brief |
| `--resend` | off | type the text a queued steer recorded and never delivered instead of the resume brief, and clear the record. A resume that finds a record names its first words either way, so a steer that never reached the agent is named rather than re-buried (#537) |
| `--new-hour` | off | allow a resume after the paid hour expired, which is a new admission and a new charge |
| `--assume-hour` | off | allow a resume when no paid-hour window is known |
| `--max-sessions N` | 0 | jitter the send when N > 1, like start |
| `--ready-timeout N` | 120 | as start (default: 120) |
| `--ready-poll N` | 0.5 | as start (default: 0.5) |
| `--submit-timeout N` | 20 | as start (default: 20) |
| `--no-check` | off | skip the preflight (tmux, freebuff, stty, git) |
| `--no-local-suite` | off | as start: the resumed session keeps the CI-only suite policy |
| `--force` | off | resume even though a vendor strike is recorded for today: the day's gate, the same one start reads |
| `--launch-gap N` | 600 | refuse a resume that lands within N seconds of the last proven launch, as start does (default: 600; 0 disables the spacing) (#401) |
| `--restart-tmux` | off | as start: replace a running tmux server that outlived a dropped mount before relaunching (its fb-* sessions end, so check `sessions` first) |
| `--help` | off | this text |

## status

```
  spawn-freebuff-agent status NAME [--lines N] [--no-gh] [--json] [--explain]
                              [--source pane|log|concord|auto] [--window N]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--lines N` | 25 | pane lines to show (default: 25) |
| `--no-gh` | off | do not ask gh for the PR |
| `--json` | off | emit the same fields as one JSON object, plus an evidence object naming the source, the rule, the matched line and the window, turn_state/turn_outcome from the turn log and the Concord fields when one is read |
| `--explain` | off | print the classification decision line by line: every marker checked, the source that won, and when two are present, the losing source and its verdict |
| `--source SOURCE` | pane | where session_state comes from: pane (default) reads the terminal. log reads the client's per-chat turn log and reports turn_state=working\|finished\|failed with turn_outcome=lastMessage\|error. concord reads the worktree's .concord/WORK_STATE.json and names the task an agent reported. auto prefers the log, then Concord, and falls back to the pane naming the reason (log=<reason>, concord=<reason>) so a missing or corrupt file never becomes `unknown` by accident |
| `--window N` | 40 | pane lines the classifier reads (default: 40) |
| `--help` | off | this text |

## claims

```
  spawn-freebuff-agent claims [--base REF] [--task ID] [FILES...]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--base REF` | origin/main | diff to check when FILES is omitted (default: origin/main, then main) |
| `--task TEXT` | - | exclude this task's own claim (passed to concord check) |
| `--help` | off | this text |

## list

```
  spawn-freebuff-agent list
```

| Flag | Default | Description |
| --- | --- | --- |
| `--help` | off | this text |

## sessions

```
  spawn-freebuff-agent sessions [--no-gh] [--json | --json-lines]
                                [--phases 1,2,3,4] [--source S]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--no-gh` | off | answer the PR from local files instead |
| `--json` | off | emit the same rows as one array of objects |
| `--json-lines` | off | stream the same read as one object per line |
| `--phases PHASES` | - | which phases the streamed read runs |
| `--source SOURCE` | - | the live STATE column's source, as status reads it |
| `--live` | off | print only sessions that are not stopped (the live set) |
| `--limit N` | - | print at most N rows after the live-first sort |
| `--count` | off | print `active=N`, the table-wide live count, instead of rows |
| `--help` | off | this text |

## hours

```
  spawn-freebuff-agent hours [NAME] [--source pane|account] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--source SOURCE` | pane | ask the account API instead: one GET with the client's default.authToken from ~/.config/manicode/credentials.json, no cookie jar. Prints hours=5/21 reset=2026-11-27T23:00:00Z session=- source=account, where the figures are the daily remaining and limit divided by five, the unit the TUI draws. A token the server rejects is named as hours=unknown source=account status=unauthorized (exit 2); a missing or tokenless credentials file prints account=unconfigured and falls back to the pane. The reading is also appended to the shared .supervisor-hours ledger, at most one line a minute, so `sessions` and `status` follow the account instead of a figure from before the window moved; a ledger reading older than an hour prints `stale=yes`. |
| `--json` | off | emit the same fields as one JSON object, with remaining, limit and reset_at (null when the pane is the source) |
| `--help` | off | this text |

## models

```
  spawn-freebuff-agent models [NAME] [--free] [--json] [--source pane|account]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--free` | off | only the entries that carry no hour multiplier: the list a launch should pick from when the account's hours are short |
| `--json` | off | emit the same rows as one JSON object, with free, source and each entry's daily pool (recent_count, limit, reset_at) |
| `--source SOURCE` | pane | ask the account API instead: one authenticated GET with the client's credentials, which needs no session and no NAME. Prints the same rows and models=<count> free=<n> session=- source=account, where `free` counts the entries that spend no hours and `daily` is a sessions-per-day cap. A rejected token prints model=none source=account status=unauthorized (exit 2); a missing token or curl, a timeout or no model data it can read prints account=<state> and falls back to the pane. |
| `--help` | off | this text |

## states

```
  spawn-freebuff-agent states [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--json` | off | emit the states as one JSON object: `states`, one row per state with its word, its `class`, its `source` and whether it ends the run, plus `count`. The GUI reads this at startup, so a state row is the only place a word or a colour is spelled (#496) |
| `--help` | off | this text |

## probe

```
  spawn-freebuff-agent probe [--json] [--file-issues]
                                [--max-issues N] [--dry-run]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--json` | off | emit the probe report as one JSON object: probe, reason, at, the model's table sizes, count, drift, and one row per probe with its name, expected and observed word, match and the evidence that produced it; with --file-issues the filing decisions are its `issues` array. The exit code is the same as without the flag: 0 ok or skipped, 2 drift |
| `--file-issues` | off | open one GitHub issue per divergence: one per fingerprint (the probe, the modelled word and the observed word, hashed), with the account's answer verbatim in a fenced block, the model row it contradicts, the date and a link to docs/vendor-model.md. Dedup is the `vendor-drift` label set first — one `gh issue list` read for its marker, closed issues included — then the .state-monitor-issues ledger `monitor --file-issues` already writes, so a divergence that stays is one issue and a changed answer is a new one. A missing, unauthenticated or repo-less gh prints why and files nothing, and the drift exit code stays the verdict. |
| `--max-issues N` | 1 | file at most N issues per run, with --file-issues (default: 1) |
| `--dry-run` | off | print the title and body --file-issues would send, and call no gh; the local ledger is the dedup it reads |
| `--help` | off | this text |

## export

```
  spawn-freebuff-agent export [NAME] [--doctor] [--chat TIMESTAMP]
                                [--latest] [--all] [--format md|json|txt]
                                [--out FILE] [--raw] [--tool-output-lines N]
                                [--from-record [--strip]]
                                [--scrollback [--lines N] [--strip]]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--chat TEXT` | newest | read this chat instead of the newest |
| `--doctor` | off | probe the store instead of reading it, for a Freebuff upgrade that moved a file: print the config root, the project and chat directories, whether chat-meta.json parses and whether chat-messages.json is the documented list of messages. NAME is optional and picks the project; without it only the store is checked. It needs no python3 and refuses the chat selectors, --raw, --format, --out and --from-record |
| `--latest` | on | the newest chat (the default) |
| `--all` | off | every chat in the project directory; already one document, or an array when --format json |
| `--format FORMAT` | md | md, json or txt (default md) |
| `--out FILE` | - | write there instead of stdout; the file is created 0600 because a transcript can carry secrets |
| `--raw` | off | copy chat-messages.json untouched instead of rendering it; needs no python3 |
| `--from-record` | off | read the recording `start --record` piped from the pane instead of the chat store, so a session whose store was pruned, renamed or never written still exports. ANSI escapes are removed and no python3 is needed; the raw cast is never rewritten |
| `--scrollback` | off | read what tmux still holds instead: one capture-pane of the live session's own pane, for the run that ended before any record existed. Lossy by construction — TUI redraws repeat lines and anything scrolled past the pane's history-limit is gone — so the transcript opens with a header naming the source, that limitation and the history-limit, and the chat store is never read. Needs the session to be live; a stopped one has no pane. No python3 |
| `--lines N` | - | with --scrollback, capture N lines of history instead of every line the pane kept; asking for more than history-limit warns and prints how to raise it |
| `--strip` | off | with --from-record or --scrollback, collapse TUI redraws: a carriage return replaces the line it overwrote and a repeated frame prints once, so a spinner settles on its last frame. Without it every frame keeps its own line |
| `--tool-output-lines N` | 40 | tool output lines to keep in md and txt (default 40) |
| `--help` | off | this text |

## recordings

```
  spawn-freebuff-agent recordings [NAME] [--json] [--stale] [--older-than N]
                    [--prune [--older-than N|--max-bytes N]]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--json` | off | the same rows plus the cast fields and an excerpt |
| `--stale` | off | keep only casts older than --older-than days |
| `--older-than N` | 14 | days --stale and --prune count back |
| `--prune` | off | delete casts only, oldest first, and print pruned=N bytes=M kept=K. It never deletes a live session's cast, a worktree or .supervisor.log. --older-than N deletes casts older than N days; --max-bytes N deletes oldest first until the casts are under the cap and never deletes the newest one. stop leaves every cast in place: retention is this explicit command, so a cron line such as `recordings --prune --older-than 14` is the operator's choice. |
| `--max-bytes N` | 0 | with --prune, delete oldest first until the casts fit |
| `--help` | off | this text |

## launch-gap

```
  spawn-freebuff-agent launch-gap [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--json` | off | one object: the count, the configured gap and a row per proven launch |
| `--help` | off | this text |

## replay

```
  spawn-freebuff-agent replay NAME [--at EVENT] [--speed N] [--text]
                                 [--from T] [--to T] [--json] [--unredacted]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--at TEXT` | - | seek to the last log line carrying EVENT before the end |
| `--speed N` | 1 | playback speed |
| `--text` | off | print the stripped transcript instead of replaying it |
| `--from N` | - | start the clip at T seconds |
| `--to N` | - | end the clip at T seconds |
| `--json` | off | emit {name, at, event, duration, cast, lines} for tooling |
| `--unredacted` | off | print the raw bytes for a local replay. This is never implied by another flag: it warns on stderr, names itself in the first output line and is the only way to reach the raw player (a redacted player would rewrite the cast). |
| `--help` | off | this text |

## gui snapshot

```
  spawn-freebuff-agent gui --snapshot FILE [--watch N] [--no-gh] [--source S]
                              [--progressive]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--snapshot FILE` | - | write one self-contained page to FILE |
| `--watch N` | 0 | rewrite the file every N seconds (adds a meta refresh) |
| `--no-gh` | off | do not ask gh for the PR |
| `--source SOURCE` | pane | @SOURCE_LIST@ for the STATE column (see status) |
| `--progressive` | off | render the skeleton the phased page patches: every phase-2/3 value is an empty element carrying data-field="NAME:FIELD" on an <article data-name="NAME">, and the read is `sessions --json-lines --phases 1`, so the page paints without waiting for tmux or gh. Without the flag the page is byte for byte the one above, still with no script and default-src 'none'. |
| `--help` | off | this text |

## gui serve

```
  spawn-freebuff-agent gui --serve [--port N] [--host H] [--token T] [--read-only]
                              [--allow-host NAME] [--ttyd [--interactive]]
                              [--refresh N] [--session-refresh N]
                              [--events-gh N] [--source S] [--send-max N]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--serve` | off | serve the dashboard and JSON API |
| `--port N` | 7788 | port to bind |
| `--host TEXT` | 127.0.0.1 | address to bind |
| `--token TEXT` | generated | the token every POST must carry |
| `--read-only` | off | answer every POST 403 and type nothing |
| `--allow-host TEXT` | - | also accept this Host name, repeatable |
| `--ttyd` | off | add a terminal link per session; GET /tty/<name> starts one loopback ttyd of `tmux attach -t fb-<name>` on demand and redirects to it. Read-only unless --interactive, which adds ttyd's -W. |
| `--interactive` | off | let the browser type into the agent; refused with --read-only |
| `--refresh N` | 0 | reload /full, the frozen page, every N seconds (the progressive / patches itself and never reloads). This is the no-script fallback: a page that runs /live.js follows GET /api/events instead, so a stop or a merged PR arrives without a reload |
| `--events-gh N` | 60 | refresh the open page's PR column every N seconds on the event stream; 0 keeps the reading the stream opened with. The stat tick reads no gh at all |
| `--session-refresh N` | 2 | reload GET /session/<name> every N seconds |
| `--send-max N` | 2000 | longest text the Send form accepts (default 2000); a longer POST is 413 and types nothing |
| `--help` | off | this text |

## attach

```
  spawn-freebuff-agent attach NAME [-r|--read-only] [--detach-on-done]
                              [--timeout N] [--print]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--read-only` | off | attach with tmux -r: the pane renders and every keystroke is dropped, so watching cannot type into the agent |
| `--detach-on-done` | off | detach the client when the run writes .agent-result or the session is gone; the session and its worktree stay |
| `--timeout N` | 0 | with --detach-on-done, detach and exit 2 after N seconds (default: 0, never) |
| `--print` | off | print the tmux argv it would run and exit; needs no terminal, so a caller can compose its own invocation |
| `--help` | off | this text |

## tail

```
  spawn-freebuff-agent tail NAME [--lines N] [--follow] [--interval N]
                              [--timeout N] [--until done]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--lines N` | 40 | lines to print, and the window each poll compares (default: 40) |
| `--follow` | off | keep polling and print only what changed |
| `--interval N` | 1 | seconds between polls (default: 1) |
| `--timeout N` | 0 | give up after N seconds (default: 0, never) |
| `--until UNTIL` | - | stop when .agent-result appears or the session is gone; needs --follow |
| `--help` | off | this text |

## send text

```
  spawn-freebuff-agent send NAME TEXT
  spawn-freebuff-agent send NAME -- TEXT
  spawn-freebuff-agent send NAME --file PATH|--stdin
                                 [--submit-timeout N] [--poll N]
                                 [--launch-gap N] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--file FILE` | - | read the text from PATH instead of the argument |
| `--stdin` | off | read the text from standard input (one message) |
| `--submit-timeout N` | 20 | seconds after the Enter to see the text accepted (default: 20) |
| `--poll N` | 0.5 | seconds between submission checks (default: 0.5) |
| `--queue-wait N` | 120 | seconds a queued text waits before the model is changed (default: 120; 0 switches at once). The queue's ETA on the first sighting short-circuits it, and at most 2 switches are spent per session. |
| `--force` | off | send even though a vendor strike is recorded for today: the day's gate, before any key is typed |
| `--launch-gap N` | 600 | the spacing a `send --resume` reads, as start does (default: 600; 0 disables it) (#401). A plain send to a live session is the steering channel and is never spaced: it creates no slot and spends no new hour (#412) |
| `--json` | off | emit one JSON object instead of the key=value line |
| `--help` | off | this text |

## send model

```
  spawn-freebuff-agent send NAME --model TARGET TEXT
                                 [--submit-timeout N] [--poll N]
                                 [--queue-wait N]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--model TEXT` | - | the model to leave the parked turn for |
| `--help` | off | this text |

## send resume

```
  spawn-freebuff-agent send NAME --resume TEXT [--new-hour] [--assume-hour]
                                               [--max-sessions N]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--resume` | off | relaunch the finished run and type TEXT first |
| `--new-hour` | off | allow a resume after the paid hour expired |
| `--assume-hour` | off | allow a resume when no paid-hour window is known |
| `--max-sessions N` | 0 | jitter the send when N > 1, like start |
| `--help` | off | this text |

## reuse

```
  spawn-freebuff-agent reuse NAME [--issue N] [--prompt TEXT]
                                 [--allow-issue-change] [--new-hour]
                                 [--assume-hour] [--submit-timeout N]
                                 [--poll N] [--queue-wait N]
                                 [--max-sessions N] [--launch-gap N]
                                 [--no-gh] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--issue N` | the one the worktree was launched for | the issue the new brief names (default: the one the worktree was launched for) |
| `--prompt TEXT` | - | send this text instead of the default brief |
| `--allow-issue-change` | off | reuse the worktree for a different issue; the branch name stays the first issue's |
| `--new-hour` | off | allow a reuse after the paid hour expired, which is a new admission and a new charge |
| `--assume-hour` | off | allow a reuse when no paid-hour window is known, treating the hour as open |
| `--force` | off | reuse even though a vendor strike is recorded for today: the day's gate, before any key is typed |
| `--launch-gap N` | 600 | refuse a reuse that lands within N seconds of the last proven launch, as start does (default: 600; 0 disables the spacing) (#401) |
| `--submit-timeout N` | 20 | seconds after the Enter to see the turn begin or the chat title change (default: 20) |
| `--poll N` | 0.5 | seconds between submission checks (default: 0.5) |
| `--queue-wait N` | 120 | apply the queue policy to a /new that lands in the capacity queue, like send (default: 120) |
| `--max-sessions N` | 0 | jitter the send when N > 1, like start |
| `--no-gh` | off | do not move the issue's status:* label back |
| `--json` | off | emit one JSON object instead of the key=value line |
| `--help` | off | this text |

## watch

```
  spawn-freebuff-agent watch NAME [--idle-seconds N] [--poll N] [--timeout N]
                              [--queue-wait N]
                              [--retry-released [--max-retries N]]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--idle-seconds N` | 120 | idle window that ends the watch |
| `--poll N` | 5 | seconds between scans |
| `--timeout N` | 0 | give up after N seconds |
| `--queue-wait N` | 120 | seconds a queue waits before the model is changed (default: 120; 0 switches at once) |
| `--retry-released` | off | when a poll sees the released-session overlay (its `This session was released` / `Enter: retry` pair), send one Enter and prove the pane left the frame and a turn began. Each attempt is logged as `released=yes retry=N/M` and its outcome as `retried=yes\|no`; an exhausted set is `retried=no reason=exhausted` with `sent=no`. The hours and concurrent-session overlays are refusals and are never typed into. Off by default. |
| `--max-retries N` | 2 | attempts for --retry-released (default: 2); needs --retry-released |
| `--help` | off | this text |

## wait

```
  spawn-freebuff-agent wait NAME [NAME...] [--timeout N] [--interval N]
                                [--any] [--all] [--json] [--quiet] [--verbose]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--timeout N` | 0 | bound the whole wait, not each session (default: 0, no bound) |
| `--interval N` | 5 | seconds between polls (default: 5). A single NAME blocks on the tmux channel a reap signals (`fb-done-NAME`), so the interval is the upper bound on the latency, not the latency; without `timeout` on the platform, or with several names, it polls at the interval as before |
| `--any` | off | return on the first session that is over |
| `--all` | on | wait for every session (the default) |
| `--json` | off | one object with outcome, waited_seconds and a sessions array of the rows, each with waited_seconds and the outcome it ended on (null while it has not ended) |
| `--quiet` | off | print nothing when the wait ends successfully |
| `--verbose` | off | print each session's line on every poll |
| `--help` | off | this text |

## autostop

```
  spawn-freebuff-agent autostop NAME [--idle-seconds N] [--poll N] [--timeout N]
                                      [--keep-warm]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--idle-seconds N` | 120 | idle window that ends the watch |
| `--poll N` | 5 | seconds between scans |
| `--timeout N` | 0 | give up after N seconds |
| `--keep-warm` | off | leave a finished session alive until its paid hour ends |
| `--help` | off | this text |

## notify

```
  spawn-freebuff-agent notify NAME [--source pane|log|concord|auto]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--source SOURCE` | auto | which turn end is reported: auto (default) reads the worktree's .concord/events.jsonl first, then the client's per-chat log. concord reads only the event log, where a `handoff` line is a finished turn and turn_outcome is the handoff's outcome (review_ready, complete or closed); log and pane read only the client log. auto names the Concord reason when it falls back (concord=<reason>) |
| `--help` | off | this text |

## monitor

```
  spawn-freebuff-agent monitor [--interval N] [--once] [--stuck-after N]
                               [--json] [--ledger PATH] [--ledger-max-bytes N]
                               [--fail-on unknown] [--file-issues]
                               [--max-issues N] [--dry-run] [--ignore-fp FP]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--interval N` | 10 | seconds between scans (default: 10) |
| `--once` | off | one scan and exit, for cron or a test; never sleeps |
| `--stuck-after N` | 1800 | flag a non-terminal state held longer than N seconds (default: 1800). The flag is recorded in the ledger and reported once per run of that state |
| `--json` | off | one JSON object per reported line, with the ledger fields and `flag` when it reports stuck or flapping |
| `--ledger FILE` | .state-monitor.jsonl | ledger file (default: .state-monitor.jsonl in the repository root) |
| `--ledger-max-bytes N` | 1048576 | rotate the ledger to PATH.1 at N bytes (default: 1048576) |
| `--fail-on FAIL-ON` | - | exit 3 when any live session is unclassified, for CI; without it the exit status is 0 |
| `--file-issues` | off | open one GitHub issue per distinct unclassified pane fingerprint, when the scan records the transition into `unknown`. Dedup is the label set first — one `gh issue list --label state-unknown --state all` per run, read for its fingerprint marker, because the search index lags right after a creation — then .state-monitor-issues on this machine. Only the last twelve normalised chrome lines are sent, and only after redaction ($HOME as ~, worktree paths as <worktree>, emails and long hex or base64 runs as <token>); a window left empty files nothing. A missing, unauthenticated or repo-less gh prints why and files nothing, and the exit status is still 0. |
| `--max-issues N` | 1 | file at most N issues per run, with --file-issues (default: 1) |
| `--dry-run` | off | print the title and body --file-issues would send, and file and record nothing |
| `--ignore-fp TEXT` | - | record FP in .state-monitor-ignore and never file it, so a known benign chrome is silenced without touching code |
| `--help` | off | this text |

## stop

```
  spawn-freebuff-agent stop NAME [--graceful [--wait N]]
  spawn-freebuff-agent stop --pr-merged
```

| Flag | Default | Description |
| --- | --- | --- |
| `--graceful` | off | send Escape and wait for the turn before stopping |
| `--wait N` | 20 | with --graceful, seconds to wait for the turn |
| `--pr-merged` | off | stop every live session whose PR has merged |
| `--help` | off | this text |

## finish

```
  spawn-freebuff-agent finish NAME [--issue N] [--area A] [--no-merge]
                                  [--no-build] [--dry-run] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--issue N` | the brief's | the issue the commit and PR name (default: the brief's) |
| `--area AREA` | - | run test/A.sh instead of the areas the branch touched |
| `--no-merge` | off | skip the merge of the base ref |
| `--no-build` | off | skip the rebuild and its --check |
| `--dry-run` | off | print the five steps, with the composed commit subject, and change nothing |
| `--json` | off | emit one JSON object instead of the key=value line |
| `--help` | off | this text |

## rebase

```
  spawn-freebuff-agent rebase NAME [--base REF] [--no-build] [--push] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--base REF` | the brief's base, main | the ref to replay onto (default: the brief's base, main) |
| `--no-build` | off | skip the rebuild and its --check |
| `--push` | off | force-push the replayed branch, so the PR's head is the one CI re-runs (default: the replay stays local) |
| `--json` | off | emit one JSON object instead of the key=value line |
| `--help` | off | this text |

## land

```
  spawn-freebuff-agent land NAME [--pr N] [--wait SECONDS] [--base REF]
                          [--force] [--retries N] [--dry-run] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--pr N` | - | name the PR instead of finding it from the branch, so a lookup that answers nothing is not the end; it is refused unless the PR's head is the worktree's branch |
| `--wait N` | 1800 | how long to wait for pending checks (default: 1800) |
| `--base REF` | the brief's base, main | the ref to replay onto (default: the brief's base, main) |
| `--force` | off | stop a live session even when its run is not over, for the case where the agent is wedged |
| `--retries N` | 2 | replay and retry at most N times when the base moves between the checks and the merge (default: 2) |
| `--dry-run` | off | print the plan (replay, merge, checks) and change nothing: no session stopped, no draft readied, no replay, merge or close |
| `--json` | off | emit one JSON object instead of the key=value line |
| `--help` | off | this text |

## pool add

```
  spawn-freebuff-agent pool add [--slots N] [--base REF] [--issue N]
                                [--name SLOT] [--dry-run] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--slots N` | 1 | number of slots (default: 1) |
| `--base REF` | main | ref a new slot is detached at (default: main) |
| `--issue N` | - | assign this issue to the first slot after creating it |
| `--name TEXT` | - | name the one slot instead of slot-1 (needs --slots 1) |
| `--dry-run` | off | print what would be created; create nothing |
| `--json` | off | emit one array of {slot, worktree, created} |
| `--help` | off | this text |

## pool assign

```
  spawn-freebuff-agent pool assign SLOT --issue N [--branch B] [--base REF]
                                         [--name TASK] [--seal=MODE]
                                         [--prompt TEXT] [--submit-timeout N]
                                         [--poll N] [--max-sessions N]
                                         [--launch-gap N]
                                         [--no-gh] [--dry-run] [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--issue N` | - | the issue the new task takes |
| `--branch BRANCH` | issue/N | branch for the new task (default: issue/N) |
| `--base REF` | main | ref a new branch is cut from (default: main) |
| `--pr-base REF` | --base | ref the brief tells the agent to open its PR against |
| `--name TEXT` | issue-N | task/review name (default: issue-N) |
| `--seal SEAL` | refuse | refuse (default) when the slot is dirty and name the files; commit records `wip: <task> (sealed for slot reuse)` on the old branch; stash keeps the work in a labelled stash |
| `--force` | off | assign even though a vendor strike is recorded for today. The gate is the account's day, not this slot, so the first refusal stops a batch instead of taking the next slot |
| `--launch-gap N` | 600 | refuse an assignment that lands within N seconds of the last proven launch, as start does (default: 600; 0 disables the spacing) (#401) |
| `--prompt TEXT` | - | send this text instead of the default brief |
| `--submit-timeout N` | 20 | seconds to prove the /new was submitted |
| `--poll N` | 0.5 | seconds between submission checks |
| `--max-sessions N` | 0 | jitter the send when N > 1, like start |
| `--no-gh` | off | do not move the issue label or write .supervisor-gh |
| `--dry-run` | off | print the plan; change nothing and type nothing |
| `--json` | off | one JSON object instead of the key=value line |
| `--help` | off | this text |

## pool status

```
  spawn-freebuff-agent pool status [--json]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--json` | off | emit the slots as one JSON object |
| `--help` | off | this text |

## gc

```
  spawn-freebuff-agent gc [--idle-hours N] [--prune-worktrees] [--dry-run]
                          [--keep-warm]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--idle-hours N` | 12 | stop sessions idle past N hours |
| `--prune-worktrees` | off | also print the remove command for each stopped session |
| `--dry-run` | off | print what would be stopped; stop nothing |
| `--keep-warm` | off | skip a warm session while its paid hour is open |
| `--all` | off | accepted for old callers; worktree-less sessions stop anyway |
| `--help` | off | this text |

## completion

```
  spawn-freebuff-agent completion bash|zsh|fish [--command PATH]
```

| Flag | Default | Description |
| --- | --- | --- |
| `--command FILE` | - | also register another invocation's word, for a wrapper or a copy installed under a different name; repeat it for more than one |
| `--help` | off | this text |
