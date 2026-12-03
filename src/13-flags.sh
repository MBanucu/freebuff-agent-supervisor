# ---- the flag spec ----
# One table behind the three lists that used to be kept apart by hand (#409):
# the completion table, the manual's options, and the JSON `help --json`
# emits. A row is
#
#   flag|SECTION|--flag[:KIND|=KIND][+]|DEFAULT|LABEL|LEAD
#
# and every line indented two spaces under it is that flag's paragraph. The
# parsers stay hand-written (a spec-driven loop is the port question, #351) and
# are policed by test/completion.sh: it walks every command's case arms and
# names a flag the spec lacks and a spec row no parser accepts, so a flag
# cannot be parsed, documented and completable in three different shapes.
#
# SECTION is the manual's section (`gui serve`, `send resume`, `pool add`), so
# `help SECTION` renders exactly its rows. The completion table keeps one word
# for a command with several forms, and completion_key_set() maps that. The
# section `*` is the one row every section prints: `--help`, which is offered
# by every command and documented nowhere else. It is left out of the
# completion table, because the shells already offer it for every command
# (#430).
#
# FIELD 2 is the completion spelling and nothing else: `--flag` a switch,
# `--flag:KIND` a value (`--flag VALUE` and `--flag=VALUE`), `--flag=KIND` a
# switch that also takes `--flag=VALUE`, and a trailing `+` a flag that may be
# repeated. KIND is the vocabulary the completion script already knows (num,
# file, ref, source, ...); the manual's argument label is derived from it, so
# there is no second list of kinds.
#
# FIELD 5 is the argument label the manual and `help --json` print beside the
# flag (`--claims PATHS`), for the rows where the kind's own word would say the
# wrong thing. A kind serves completion first — `--claims` is a `file` so Tab
# offers paths — and a label is not a second kind: `-` is every row that reads
# fine with the kind's word, and the word is what the row gets (#430).

flag_spec() {
    # flag_spec -> the rows, in the manual's order. Every renderer below reads
    # this and nothing else: completion, `help SECTION`, `help --json` and the
    # parser check in test/completion.sh.
    cat <<'SPEC'
flag|start|--issue:num|required|-|GitHub issue number (required)
flag|start|--name:default|issue-N|NAME|worktree/session name (default: issue-N)
flag|start|--branch:branch|issue/N|-|new branch (default: issue/N)
flag|start|--base:ref|main|-|base ref (default: main)
  The branch point. A local branch is cut at its own
  tip and compared with origin/<base> as the last
  fetch left it, without fetching: when that ref is
  ahead, the launch prints base=main base_behind=N
  hint=git fetch origin (or pass --base origin/main)
  before the worktree exists, and --json carries
  base_behind (0 when they are level, null when the
  base names the remote tip itself). It is a warning,
  never a refusal: a stale base still builds. Pass
  --base origin/main to cut at the fetched tip.
flag|start|--pr-base:ref|--base|-|ref the brief tells the agent to open its PR
  against (default: --base). The branch point and the
  PR base are separate: a tree cut from a feature
  branch still opens its PR against main.
flag|start|--task-file:file|-|-|use a custom brief instead of the generic one
flag|start|--claims:file|-|PATHS|check the paths this session intends to edit
  against a Concord workspace before anything is
  created (`concord check`). PATHS is comma- or
  space-separated; a path an active task already
  claims fails the launch with the claimant named,
  and the paths are also written into .task.md so the
  agent claims them. Without the concord binary the
  launch prints claims=skipped reason=no-concord and
  behaves as if the flag were absent
  (FREEBUFF_CONCORD points at another binary).
flag|start|--title:default|-|-|issue title (otherwise read with gh)
flag|start|--url:default|-|URL|issue URL (otherwise read with gh)
flag|start|--sdk-dir:file|-|DIR|write sdk.dir into local.properties
flag|start|--auto-stop|off|-|stop fb-<name> after the agent finishes
flag|start|--idle-seconds:num|120|-|idle window for --auto-stop (default: 120)
flag|start|--poll:num|5|-|watcher poll interval in seconds (default: 5)
flag|start|--ready-timeout:num|120|-|seconds to wait for the TUI to take raw input
  (default: 120); a cold first launch can need more
  than the old fixed 45s
flag|start|--ready-poll:num|0.5|-|seconds between readiness checks (default: 0.5)
flag|start|--trust-agents|off|-|pass --trust-agents to Freebuff, which loads this
  worktree's .agents files and mcp.json without
  asking. It trusts repository-supplied code with
  your permissions, so it is opt-in and never a
  default; the vendor's own help describes it as
  "for CI", not a general answer to every prompt.
  Without it, a launch that stops at the trust
  prompt fails at once and names the directory.
flag|start|--submit-timeout:num|20|-|seconds after the Enter to see the turn begin or the
  chat title change (default: 20); a brief that never
  proves submission is reported as sent=no and the
  session is stopped, never retyped
flag|start|--queue-wait:num|120|-|seconds a queued brief waits for the capacity queue
  to clear before the model is changed (default: 120).
  The queue's own ETA short-circuits the wait: an
  `about 300s` line switches at once. At most 2
  switches per session, then queue=exhausted with the
  model, position and waited seconds, and no more
  keys. The session and the parked brief are kept.
flag|start|--force|off|-|launch even though a vendor strike is recorded for
  today. A strike is the account's: the refusal names
  `strike N today`, strikes reset with the daily hours,
  and every path that types a brief refuses while it
  stands -- start, its --slot and --reuse forms,
  `pool assign`, `reuse`, `resume` and `send` -- so a
  batch is not fed into the same detector (#388,
  #391). --slot and --reuse forward it to the command
  they delegate to.
flag|start|--launch-gap:num|600|-|refuse a launch that lands within N seconds of the
  last proven one (default: 600). The spacing is a
  precaution, not a measured threshold: a wave that
  launches issue after issue in seconds is the shape
  an automated-use detector reads as a script, but on
  2026-12-03 three launches inside twenty minutes --
  the last 172 s after the one before -- were all
  accepted, while the one refusal on record came with
  26 minutes between launches (#533). The refusal is
  `launch=no reason=launch-gap age=42s gap=600s
  next=...` before tmux, with the worktree kept and no
  key typed. Only a proven send moves the clock, a
  strike or a new day's reset stands it down, and 0
  disables the spacing. FREEBUFF_LAUNCH_GAP sets the
  default (#401).
flag|start|--max-sessions:num|0|-|refuse to start while N fb-* sessions are live
flag|start|--wait-slot|300|-|wait up to N seconds (default: 300) for a free slot
  instead of failing; requires --max-sessions
  With N > 1, each send is jittered by a random delay
  so a burst does not reach the TUI in one second.
  A launch that lands while another client is still
  booting is delayed the same way before tmux starts.
flag|start|--keep-warm|off|-|leave a finished session alive until the paid hour it
  bought ends, instead of letting the run be stopped
  at once. The session keeps its vendor slot and its
  hour keeps running, so this is opt-in and off by
  default. With --auto-stop the watcher stops it at
  hour.ends_at; without one, `gc --keep-warm` or a
  later `start --evict-warm` does. Allowed without
  --max-sessions, but warns: the next launch can still
  be refused by the vendor.
flag|start|--evict-warm|off|-|before refusing a launch because --max-sessions is
  reached, stop a warm session to free the slot:
  expired hours first, then the least remaining time.
  A `working` session is never evicted, and a session
  this flag did not mark warm is never touched.
flag|start|--reuse:worktree|-|-|spend the launch on a warm session instead of a new
  worktree: the brief is assigned with `reuse`, so the
  session must still be the same issue and branch.
flag|start|--slot:num|-|-|assign this issue to slot-N instead of creating a new
  worktree. The slot is created if it does not exist,
  and `pool assign slot-N --issue N` then runs: the
  previous task is sealed, the slot is switched to the
  new branch in place (its live TUI keeps the same cwd)
  and the previous branch is spun out into a review
  worktree at `.worktrees/<old-task>`. Combining --slot
  with --reuse, --no-start or a custom --task-file is
  not supported.
flag|start|--no-start|off|-|create the worktree and brief, do not launch
flag|start|--record=record|auto|-|record the session as an asciicast v2 file at
  .worktrees/<name>/session.cast (default: auto).
  auto runs the vendor's `asciinema rec` when it is
  installed and writes a v2 cast this tool replays,
  and falls back to the builtin writer otherwise
  (builtin
  pipes the pane through this tool, off records
  nothing). The file is gzipped when the session
  ends, and .agent-result and `status --json` name it.
  FREEBUFF_ASCIINEMA points the lookup at another
  recorder.
flag|start|--record-max-bytes:num|8388608|-|rotate the cast at N bytes into another part
  event instead of filling the disk (default:
  8388608)
flag|start|--prompt:default|-|-|send this message instead of the default brief
flag|start|--model:default|-|NAME|choose this model in the TUI before the brief is
  typed: an exact picker name, or a unique
  case-insensitive substring of one (`fast` is
  `DeepSeek V4.1 Flash Fast`). The client has no flag
  for it, so its /model picker is driven and the
  footer is read back before a key of the brief is
  sent. The run prints model=<name>
  price=<free|Nx|paid|daily>; `free` means the picker
  printed no hour multiplier under that entry, so the
  session spends none of the daily budget, while
  `paid` and `daily` are a Paid plan and a per-day
  session cap. A name the frame does not draw is
  found by scrolling the list. An ambiguous or
  unknown name fails before anything is sent. The
  client keeps its model in one global key, so the
  value found before the switch is put back once the
  brief is submitted. A model that costs more hours
  than the budget has left is refused before the
  brief is typed, with the picker entries that fit:
  the rate is the account's prices map and the
  picker's own line when that names no model, and
  the budget is the account's figure or the one the
  picker draws. Without --model, a launch whose
  observed-model set remembers a queued model today
  prefers a zero-hour entry the set does not remember
  queueing and prints `model=<name> ... queue=clean`;
  when every one of them is remembered it prints
  `model=none queue=all-queued` and launches on the
  client's own model anyway.
flag|start|--no-gh|off|-|do not label, comment on, or set the status of
  the issue
flag|start|--no-check|off|-|skip the preflight that names a missing tmux,
  freebuff, stty or git before anything is created
  (FREEBUFF_SKIP_PREFLIGHT=1 does the same)
flag|start|--no-local-suite|off|-|launch the session with FREEBUFF_SUITE_CI_ONLY=1, so
  every test area refuses without --local-ok (the
  runners export it for the run they were told to
  make), not only a run through the runners: the
  suite belongs on CI, and the worktree is not meant
  to spend four phone cores on it
flag|start|--wake-lock|off|-|ask Termux for a partial wake lock before tmux starts,
  so a run can outlive the screen; optional and never
  fatal, recorded in .supervisor.log and never released
  (FREEBUFF_WAKE_LOCK=1 does the same)
flag|start|--restart-tmux|off|-|replace a running tmux server that outlived a dropped
  mount, before launching. Such a server is alive but
  cannot start a shell in the worktree, so every launch
  in it dies as reason=no-session; this ends every
  fb-* session of that server, so check `sessions`
  first. Without it the launch is refused with that
  reason and this command named
flag|start|--json|off|-|emit one object when the launch ends, on success and
  on refusal: name, session, worktree, branch, issue,
  sent (yes|no), ready (yes|no|timeout) and model, plus
  reason when the launch was refused. The pane lines a
  failure prints move to stderr, so a script reads one
  object and never parses prose; the exit status is
  unchanged. The --slot and --reuse forms print the
  object of the command they delegate to
flag|start|--dry-run|off|-|print the plan, change nothing. A dry run types
  nothing and spends nothing, so --launch-gap does not space it: the plan is
  printed while the wave's spacing stands, and the launch that follows is the
  one spaced (#501)

flag|resume|--prompt:default|-|-|send this message instead of the resume brief
flag|resume|--resend|off|-|type the text a queued steer recorded and never
  delivered instead of the resume brief, and clear the record. A resume that
  finds a record names its first words either way, so a steer that never
  reached the agent is named rather than re-buried (#537)
flag|resume|--new-hour|off|-|allow a resume after the paid hour expired, which
  is a new admission and a new charge
flag|resume|--assume-hour|off|-|allow a resume when no paid-hour window is known
flag|resume|--max-sessions:num|0|-|jitter the send when N > 1, like start
flag|resume|--ready-timeout:num|120|-|as start (default: 120)
flag|resume|--ready-poll:num|0.5|-|as start (default: 0.5)
flag|resume|--submit-timeout:num|20|-|as start (default: 20)
flag|resume|--no-check|off|-|skip the preflight (tmux, freebuff, stty, git)
flag|resume|--no-local-suite|off|-|as start: the resumed session keeps the CI-only suite
  policy
flag|resume|--force|off|-|resume even though a vendor strike is recorded for
  today: the day's gate, the same one start reads
flag|resume|--launch-gap:num|600|-|refuse a resume that lands within N seconds of the
  last proven launch, as start does (default: 600; 0
  disables the spacing) (#401)
flag|resume|--restart-tmux|off|-|as start: replace a running tmux server that outlived
  a dropped mount before relaunching (its fb-* sessions
  end, so check `sessions` first)

flag|status|--lines:num|25|-|pane lines to show (default: 25)
flag|status|--no-gh|off|-|do not ask gh for the PR
flag|status|--json|off|-|emit the same fields as one JSON object, plus an evidence
  object naming the source, the rule, the matched line and
  the window, turn_state/turn_outcome from the turn log and
  the Concord fields when one is read
flag|status|--explain|off|-|print the classification decision line by line: every
  marker checked, the source that won, and when two are
  present, the losing source and its verdict
flag|status|--source:source|pane|-|where session_state comes from: pane (default) reads the
  terminal. log reads the client's per-chat turn log and
  reports turn_state=working|finished|failed with
  turn_outcome=lastMessage|error. concord reads the
  worktree's .concord/WORK_STATE.json and names the task an
  agent reported. auto prefers the log, then Concord, and
  falls back to the pane naming the reason (log=<reason>,
  concord=<reason>) so a missing or corrupt file never
  becomes `unknown` by accident
flag|status|--window:num|40|-|pane lines the classifier reads (default: 40)

flag|notify|--source:source|auto|-|which turn end is reported: auto (default) reads the
  worktree's .concord/events.jsonl first, then the client's
  per-chat log. concord reads only the event log, where a
  `handoff` line is a finished turn and turn_outcome is the
  handoff's outcome (review_ready, complete or closed);
  log and pane read only the client log. auto names the
  Concord reason when it falls back (concord=<reason>)

flag|claims|--base:ref|origin/main|-|diff to check when FILES is omitted (default: origin/main,
  then main)
flag|claims|--task:default|-|-|exclude this task's own claim (passed to concord check)

flag|sessions|--no-gh|off|-|answer the PR from local files instead
flag|sessions|--json|off|-|emit the same rows as one array of objects
flag|sessions|--json-lines|off|-|stream the same read as one object per line
flag|sessions|--phases:phases|-|-|which phases the streamed read runs
flag|sessions|--source:source|-|-|the live STATE column's source, as status reads it
flag|sessions|--live|off|-|print only sessions that are not stopped (the live set)
flag|sessions|--limit:num|-|-|print at most N rows after the live-first sort
flag|sessions|--count|off|-|print `active=N`, the table-wide live count, instead of rows

flag|hours|--source:source|pane|-|ask the account API instead: one GET with the client's
  default.authToken from ~/.config/manicode/credentials.json,
  no cookie jar. Prints hours=5/21 reset=2026-11-27T23:00:00Z
  session=- source=account, where the figures are the daily
  remaining and limit divided by five, the unit the TUI draws.
  A token the server rejects is named as hours=unknown
  source=account status=unauthorized (exit 2); a missing or
  tokenless credentials file prints account=unconfigured and
  falls back to the pane. The reading is also appended to the
  shared .supervisor-hours ledger, at most one line a minute,
  so `sessions` and `status` follow the account instead of a
  figure from before the window moved; a ledger reading older
  than an hour prints `stale=yes`.
flag|hours|--json|off|-|emit the same fields as one JSON object, with remaining,
  limit and reset_at (null when the pane is the source)

flag|models|--free|off|-|only the entries that carry no hour multiplier: the list a
  launch should pick from when the account's hours are short
flag|models|--json|off|-|emit the same rows as one JSON object, with free, source and
  each entry's daily pool (recent_count, limit, reset_at)
flag|models|--source:source|pane|-|ask the account API instead: one authenticated GET with the
  client's credentials, which needs no session and no NAME.
  Prints the same rows and
  models=<count> free=<n> session=- source=account, where
  `free` counts the entries that spend no hours and `daily`
  is a sessions-per-day cap. A rejected token prints
  model=none source=account status=unauthorized (exit 2); a
  missing token or curl, a timeout or no model data it can
  read prints account=<state> and falls back to the pane.

flag|states|--json|off|-|emit the states as one JSON object: `states`, one
  row per state with its word, its `class`, its `source` and whether it
  ends the run, plus `count`. The GUI reads this at startup, so a state
  row is the only place a word or a colour is spelled (#496)

flag|probe|--json|off|-|emit the probe report as one JSON object: probe, reason,
  at, the model's table sizes, count, drift, and one row per
  probe with its name, expected and observed word, match
  and the evidence that produced it; with --file-issues the
  filing decisions are its `issues` array. The exit code is
  the same as without the flag: 0 ok or skipped, 2 drift
flag|probe|--file-issues|off|-|open one GitHub issue per divergence: one per
  fingerprint (the probe, the modelled word and the observed
  word, hashed), with the account's answer verbatim in a
  fenced block, the model row it contradicts, the date and a
  link to docs/vendor-model.md. Dedup is the `vendor-drift`
  label set first — one `gh issue list` read for its marker,
  closed issues included — then the .state-monitor-issues
  ledger `monitor --file-issues` already writes, so a
  divergence that stays is one issue and a changed answer is
  a new one. A missing, unauthenticated or repo-less gh
  prints why and files nothing, and the drift exit code stays
  the verdict.
flag|probe|--max-issues:num|1|-|file at most N issues per run, with --file-issues
  (default: 1)
flag|probe|--dry-run|off|-|print the title and body --file-issues would send, and
  call no gh; the local ledger is the dedup it reads

flag|export|--chat:default|newest|-|read this chat instead of the newest
flag|export|--doctor|off|-|probe the store instead of reading it, for a Freebuff
  upgrade that moved a file: print the config root, the
  project and chat directories, whether chat-meta.json
  parses and whether chat-messages.json is the
  documented list of messages. NAME is optional and
  picks the project; without it only the store is
  checked. It needs no python3 and refuses the chat
  selectors, --raw, --format, --out and --from-record
flag|export|--latest|on|-|the newest chat (the default)
flag|export|--all|off|-|every chat in the project directory; already one
  document, or an array when --format json
flag|export|--format:format|md|-|md, json or txt (default md)
flag|export|--out:file|-|-|write there instead of stdout; the file is created
  0600 because a transcript can carry secrets
flag|export|--raw|off|-|copy chat-messages.json untouched instead of
  rendering it; needs no python3
flag|export|--from-record|off|-|read the recording `start --record` piped from the
  pane instead of the chat store, so a session whose
  store was pruned, renamed or never written still
  exports. ANSI escapes are removed and no python3 is
  needed; the raw cast is never rewritten
flag|export|--scrollback|off|-|read what tmux still holds instead: one capture-pane
  of the live session's own pane, for the run that
  ended before any record existed. Lossy by
  construction — TUI redraws repeat lines and anything
  scrolled past the pane's history-limit is gone — so
  the transcript opens with a header naming the source,
  that limitation and the history-limit, and the chat
  store is never read. Needs the session to be live; a
  stopped one has no pane. No python3
flag|export|--lines:num|-|-|with --scrollback, capture N lines of history instead
  of every line the pane kept; asking for more than
  history-limit warns and prints how to raise it
flag|export|--strip|off|-|with --from-record or --scrollback, collapse TUI
  redraws: a carriage return replaces the line it
  overwrote and a repeated frame prints once, so a
  spinner settles on its last frame. Without it every
  frame keeps its own line
flag|export|--tool-output-lines:num|40|-|tool output lines to keep in md and txt (default 40)

flag|recordings|--json|off|-|the same rows plus the cast fields and an excerpt
flag|recordings|--stale|off|-|keep only casts older than --older-than days
flag|recordings|--older-than:num|14|-|days --stale and --prune count back
flag|recordings|--prune|off|-|delete casts only, oldest first, and print
  pruned=N bytes=M kept=K. It never deletes a live session's
  cast, a worktree or .supervisor.log. --older-than N
  deletes casts older than N days; --max-bytes N deletes
  oldest first until the casts are under the cap and never
  deletes the newest one. stop leaves every cast in place:
  retention is this explicit command, so a cron line such as
  `recordings --prune --older-than 14` is the operator's
  choice.
flag|recordings|--max-bytes:num|0|-|with --prune, delete oldest first until the casts fit

flag|launch-gap|--json|off|-|one object: the count, the configured gap and a row
  per proven launch

flag|replay|--at:default|-|-|seek to the last log line carrying EVENT before the end
flag|replay|--speed:num|1|-|playback speed
flag|replay|--text|off|-|print the stripped transcript instead of replaying it
flag|replay|--from:num|-|-|start the clip at T seconds
flag|replay|--to:num|-|-|end the clip at T seconds
flag|replay|--json|off|-|emit {name, at, event, duration, cast, lines} for tooling
flag|replay|--unredacted|off|-|print the raw bytes for a local replay. This is never
  implied by another flag: it warns on stderr, names itself
  in the first output line and is the only way to reach the
  raw player (a redacted player would rewrite the cast).

flag|gui snapshot|--snapshot:file|-|-|write one self-contained page to FILE
flag|gui snapshot|--watch:num|0|-|rewrite the file every N seconds (adds a meta refresh)
flag|gui snapshot|--no-gh|off|-|do not ask gh for the PR
flag|gui snapshot|--source:source|pane|-|@SOURCE_LIST@ for the STATE column (see status)
flag|gui snapshot|--progressive|off|-|render the skeleton the phased page patches: every
  phase-2/3 value is an empty element carrying
  data-field="NAME:FIELD" on an <article data-name="NAME">,
  and the read is `sessions --json-lines --phases 1`, so the
  page paints without waiting for tmux or gh. Without the
  flag the page is byte for byte the one above, still with no
  script and default-src 'none'.

flag|gui serve|--serve|off|-|serve the dashboard and JSON API
flag|gui serve|--port:num|7788|-|port to bind
flag|gui serve|--host:default|127.0.0.1|-|address to bind
flag|gui serve|--token:default|generated|-|the token every POST must carry
flag|gui serve|--read-only|off|-|answer every POST 403 and type nothing
flag|gui serve|--allow-host:default+|-|-|also accept this Host name, repeatable
flag|gui serve|--ttyd|off|-|add a terminal link per session; GET /tty/<name> starts
  one loopback ttyd of `tmux attach -t fb-<name>` on
  demand and redirects to it. Read-only unless
  --interactive, which adds ttyd's -W.
flag|gui serve|--interactive|off|-|let the browser type into the agent; refused with
  --read-only
flag|gui serve|--refresh:num|0|-|reload /full, the frozen page, every N seconds
  (the progressive / patches itself and never reloads). This is
  the no-script fallback: a page that runs /live.js follows
  GET /api/events instead, so a stop or a merged PR arrives
  without a reload
flag|gui serve|--events-gh:num|60|-|refresh the open page's PR column every N seconds
  on the event stream; 0 keeps the reading the stream opened
  with. The stat tick reads no gh at all
flag|gui serve|--session-refresh:num|2|-|reload GET /session/<name> every N seconds
flag|gui serve|--send-max:num|2000|-|longest text the Send form accepts (default 2000); a
  longer POST is 413 and types nothing

flag|attach|--read-only|off|-|attach with tmux -r: the pane renders and every keystroke
  is dropped, so watching cannot type into the agent
flag|attach|--detach-on-done|off|-|detach the client when the run writes .agent-result or
  the session is gone; the session and its worktree stay
flag|attach|--timeout:num|0|-|with --detach-on-done, detach and exit 2 after N seconds
  (default: 0, never)
flag|attach|--print|off|-|print the tmux argv it would run and exit; needs no
  terminal, so a caller can compose its own invocation

flag|tail|--lines:num|40|-|lines to print, and the window each poll compares
  (default: 40)
flag|tail|--follow|off|-|keep polling and print only what changed
flag|tail|--interval:num|1|-|seconds between polls (default: 1)
flag|tail|--timeout:num|0|-|give up after N seconds (default: 0, never)
flag|tail|--until:until|-|-|stop when .agent-result appears or the session is gone;
  needs --follow

flag|send text|--file:file|-|-|read the text from PATH instead of the argument
flag|send text|--stdin|off|-|read the text from standard input (one message)
flag|send text|--submit-timeout:num|20|-|seconds after the Enter to see the text accepted
  (default: 20)
flag|send text|--poll:num|0.5|-|seconds between submission checks (default: 0.5)
flag|send text|--queue-wait:num|120|-|seconds a queued text waits before the model is
  changed (default: 120; 0 switches at once). The
  queue's ETA on the first sighting short-circuits
  it, and at most 2 switches are spent per session.
flag|send text|--force|off|-|send even though a vendor strike is recorded for
  today: the day's gate, before any key is typed
flag|send text|--launch-gap:num|600|-|the spacing a `send --resume` reads, as start does
  (default: 600; 0 disables it) (#401). A plain send
  to a live session is the steering channel and is
  never spaced: it creates no slot and spends no new
  hour (#412)
flag|send text|--json|off|-|emit one JSON object instead of the key=value line

flag|send model|--model:default|-|NAME|the model to leave the parked turn for

flag|send resume|--resume|off|-|relaunch the finished run and type TEXT first
flag|send resume|--new-hour|off|-|allow a resume after the paid hour expired
flag|send resume|--assume-hour|off|-|allow a resume when no paid-hour window is known
flag|send resume|--max-sessions:num|0|-|jitter the send when N > 1, like start

flag|reuse|--issue:num|the one the worktree was launched for|-|the issue the new brief names (default: the one
  the worktree was launched for)
flag|reuse|--prompt:default|-|-|send this text instead of the default brief
flag|reuse|--allow-issue-change|off|-|reuse the worktree for a different issue; the
  branch name stays the first issue's
flag|reuse|--new-hour|off|-|allow a reuse after the paid hour expired, which
  is a new admission and a new charge
flag|reuse|--assume-hour|off|-|allow a reuse when no paid-hour window is known,
  treating the hour as open
flag|reuse|--force|off|-|reuse even though a vendor strike is recorded for
  today: the day's gate, before any key is typed
flag|reuse|--launch-gap:num|600|-|refuse a reuse that lands within N seconds of the
  last proven launch, as start does (default: 600; 0
  disables the spacing) (#401)
flag|reuse|--submit-timeout:num|20|-|seconds after the Enter to see the turn begin or
  the chat title change (default: 20)
flag|reuse|--poll:num|0.5|-|seconds between submission checks (default: 0.5)
flag|reuse|--queue-wait:num|120|-|apply the queue policy to a /new that lands in the
  capacity queue, like send (default: 120)
flag|reuse|--max-sessions:num|0|-|jitter the send when N > 1, like start
flag|reuse|--no-gh|off|-|do not move the issue's status:* label back
flag|reuse|--json|off|-|emit one JSON object instead of the key=value line

flag|watch|--idle-seconds:num|120|-|idle window that ends the watch
flag|watch|--poll:num|5|-|seconds between scans
flag|watch|--timeout:num|0|-|give up after N seconds
flag|watch|--queue-wait:num|120|-|seconds a queue waits before the model is changed
  (default: 120; 0 switches at once)
flag|watch|--retry-released|off|-|when a poll sees the released-session overlay (its
  `This session was released` / `Enter: retry` pair), send
  one Enter and prove the pane left the frame and a turn
  began. Each attempt is logged as `released=yes retry=N/M`
  and its outcome as `retried=yes|no`; an exhausted set is
  `retried=no reason=exhausted` with `sent=no`. The hours and
  concurrent-session overlays are refusals and are never
  typed into. Off by default.
flag|watch|--max-retries:num|2|-|attempts for --retry-released (default: 2); needs
  --retry-released

flag|wait|--timeout:num|0|-|bound the whole wait, not each session (default: 0, no
  bound)
flag|wait|--interval:num|5|-|seconds between polls (default: 5). A single NAME blocks
  on the tmux channel a reap signals (`fb-done-NAME`), so the
  interval is the upper bound on the latency, not the
  latency; without `timeout` on the platform, or with
  several names, it polls at the interval as before
flag|wait|--any|off|-|return on the first session that is over
flag|wait|--all|on|-|wait for every session (the default)
flag|wait|--json|off|-|one object with outcome, waited_seconds and a sessions
  array of the rows, each with waited_seconds and the
  outcome it ended on (null while it has not ended)
flag|wait|--quiet|off|-|print nothing when the wait ends successfully
flag|wait|--verbose|off|-|print each session's line on every poll

flag|autostop|--idle-seconds:num|120|-|idle window that ends the watch
flag|autostop|--poll:num|5|-|seconds between scans
flag|autostop|--timeout:num|0|-|give up after N seconds
flag|autostop|--keep-warm|off|-|leave a finished session alive until its paid hour ends

flag|monitor|--interval:num|10|-|seconds between scans (default: 10)
flag|monitor|--once|off|-|one scan and exit, for cron or a test; never sleeps
flag|monitor|--stuck-after:num|1800|-|flag a non-terminal state held longer than N
  seconds (default: 1800). The flag is recorded in
  the ledger and reported once per run of that state
flag|monitor|--json|off|-|one JSON object per reported line, with the ledger
  fields and `flag` when it reports stuck or flapping
flag|monitor|--ledger:file|.state-monitor.jsonl|-|ledger file (default: .state-monitor.jsonl in the
  repository root)
flag|monitor|--ledger-max-bytes:num|1048576|-|rotate the ledger to PATH.1 at N bytes (default:
  1048576)
flag|monitor|--fail-on:fail-on|-|-|exit 3 when any live session is unclassified, for
  CI; without it the exit status is 0
flag|monitor|--file-issues|off|-|open one GitHub issue per distinct unclassified
  pane fingerprint, when the scan records the
  transition into `unknown`. Dedup is the label set
  first — one `gh issue list --label state-unknown
  --state all` per run, read for its fingerprint
  marker, because the search index lags right after
  a creation — then .state-monitor-issues on this
  machine. Only the last twelve normalised chrome
  lines are sent, and only after redaction ($HOME
  as ~, worktree paths as <worktree>, emails and
  long hex or base64 runs as <token>); a window left
  empty files nothing. A missing, unauthenticated or
  repo-less gh prints why and files nothing, and the
  exit status is still 0.
flag|monitor|--max-issues:num|1|-|file at most N issues per run, with --file-issues
  (default: 1)
flag|monitor|--dry-run|off|-|print the title and body --file-issues would send,
  and file and record nothing
flag|monitor|--ignore-fp:default+|-|-|record FP in .state-monitor-ignore and never file
  it, so a known benign chrome is silenced without
  touching code

flag|stop|--graceful|off|-|send Escape and wait for the turn before stopping
flag|stop|--wait:num|20|-|with --graceful, seconds to wait for the turn
flag|stop|--pr-merged|off|-|stop every live session whose PR has merged

flag|finish|--issue:num|the brief's|-|the issue the commit and PR name (default: the brief's)
flag|finish|--area:area|-|-|run test/A.sh instead of the areas the branch touched
flag|finish|--no-merge|off|-|skip the merge of the base ref
flag|finish|--no-build|off|-|skip the rebuild and its --check
flag|finish|--dry-run|off|-|print the five steps, with the composed commit subject,
  and change nothing
flag|finish|--json|off|-|emit one JSON object instead of the key=value line

flag|rebase|--base:ref|the brief's base, main|-|the ref to replay onto (default: the brief's base, main)
flag|rebase|--no-build|off|-|skip the rebuild and its --check
flag|rebase|--push|off|-|force-push the replayed branch, so the PR's head is the
  one CI re-runs (default: the replay stays local)
flag|rebase|--json|off|-|emit one JSON object instead of the key=value line

flag|land|--pr:num|-|N|name the PR instead of finding it from the branch, so
  a lookup that answers nothing is not the end; it is refused unless the
  PR's head is the worktree's branch
flag|land|--wait:num|1800|-|how long to wait for pending checks (default: 1800)
flag|land|--base:ref|the brief's base, main|-|the ref to replay onto (default: the brief's base, main)
flag|land|--force|off|-|stop a live session even when its run is not over, for
  the case where the agent is wedged
flag|land|--retries:num|2|-|replay and retry at most N times when the base
  moves between the checks and the merge (default: 2)
flag|land|--dry-run|off|-|print the plan (replay, merge, checks) and change
  nothing: no session stopped, no draft readied, no replay, merge or close
flag|land|--json|off|-|emit one JSON object instead of the key=value line

flag|pool add|--slots:num|1|-|number of slots (default: 1)
flag|pool add|--base:ref|main|-|ref a new slot is detached at (default: main)
flag|pool add|--issue:num|-|-|assign this issue to the first slot after creating it
flag|pool add|--name:default|-|NAME|name the one slot instead of slot-1 (needs --slots 1)
flag|pool add|--dry-run|off|-|print what would be created; create nothing
flag|pool add|--json|off|-|emit one array of {slot, worktree, created}

flag|pool assign|--issue:num|-|-|the issue the new task takes
flag|pool assign|--branch:branch|issue/N|-|branch for the new task (default: issue/N)
flag|pool assign|--base:ref|main|-|ref a new branch is cut from (default: main)
flag|pool assign|--pr-base:ref|--base|-|ref the brief tells the agent to open its PR against
flag|pool assign|--name:default|issue-N|NAME|task/review name (default: issue-N)
flag|pool assign|--seal:seal|refuse|MODE|refuse (default) when the slot is dirty and name the files;
  commit records `wip: <task> (sealed for slot reuse)` on the
  old branch; stash keeps the work in a labelled stash
flag|pool assign|--force|off|-|assign even though a vendor strike is recorded for today.
  The gate is the account's day, not this slot, so the first
  refusal stops a batch instead of taking the next slot
flag|pool assign|--launch-gap:num|600|-|refuse an assignment that lands within N seconds of the
  last proven launch, as start does (default: 600; 0 disables
  the spacing) (#401)
flag|pool assign|--prompt:default|-|-|send this text instead of the default brief
flag|pool assign|--submit-timeout:num|20|-|seconds to prove the /new was submitted
flag|pool assign|--poll:num|0.5|-|seconds between submission checks
flag|pool assign|--max-sessions:num|0|-|jitter the send when N > 1, like start
flag|pool assign|--no-gh|off|-|do not move the issue label or write .supervisor-gh
flag|pool assign|--dry-run|off|-|print the plan; change nothing and type nothing
flag|pool assign|--json|off|-|one JSON object instead of the key=value line

flag|pool status|--json|off|-|emit the slots as one JSON object

flag|gc|--idle-hours:num|12|-|stop sessions idle past N hours
flag|gc|--prune-worktrees|off|-|also print the remove command for each stopped session
flag|gc|--dry-run|off|-|print what would be stopped; stop nothing
flag|gc|--keep-warm|off|-|skip a warm session while its paid hour is open
flag|gc|--all|off|-|accepted for old callers; worktree-less sessions stop anyway

flag|completion|--command:file+|-|-|also register another invocation's word, for a wrapper
  or a copy installed under a different name; repeat it
  for more than one

# `--help` ends every section's options. One row for all of them, so a section
# added later cannot ship without it, and no completion row: `test/completion.sh`
# reads the shells as offering it everywhere already (#430).
flag|*|--help|off|-|this text

value|format|md json txt
value|record|auto builtin off
value|seal|refuse commit stash
value|until|done
value|fail-on|unknown
value|phases|1 2 3 4
# The topics `help` answers: every command word (the aliases are not sections,
# so `help ls` stays a typo), then the three closures. test/completion.sh
# compares this row against the command rows, so a new command cannot ship
# unsuggestible.
value|topic|start resume status claims list sessions hours models states probe export recordings launch-gap replay gui attach tail send reuse watch wait autostop notify monitor stop finish rebase land pool gc completion all env notes
value|source|@SOURCE_VALUES@
value|source@hours|pane account
value|source@models|pane account
SPEC
}

# The spec is read many times in one process (a section's flags, a kind's
# values, the JSON), and rebuilding it is a heredoc plus an expansion per row.
# It is read once into a variable: a cache of flag_spec(), never a second copy
# of the text. The *_set functions fill a variable instead of printing, because
# a command substitution per flag is a fork per flag, which is the one cost a
# phone notices (#229).
FLAG_SPEC_TEXT=''
FLAG_VALUE_TEXT=''
FLAG_SECTION=''
FLAG_SPELL=''
FLAG_DEFAULT=''
FLAG_LABEL=''
FLAG_LEAD=''
FLAG_NAME=''
FLAG_KIND=''
FLAG_ARG=''
FLAG_VALUES=''
FLAG_USAGE=''
COMPLETION_KEY=''

flag_spec_fill() {
    # flag_spec_fill -> FLAG_SPEC_TEXT, built once. @SOURCE_VALUES@ is the one
    # token: --source's values read SOURCE_VALUES, the list source_arg validates
    # against, so a fifth value cannot land in one of the places that print
    # them.
    if [ -z "$FLAG_SPEC_TEXT" ]; then
        FLAG_SPEC_TEXT=$(flag_spec)
        FLAG_SPEC_TEXT=${FLAG_SPEC_TEXT//@SOURCE_VALUES@/$SOURCE_VALUES}
        # A kind's values are asked for once per enumerated flag, so the rows
        # that carry them are split out here instead of scanned for in the
        # whole table each time.
        FLAG_VALUE_TEXT=$(printf '%s\n' "$FLAG_SPEC_TEXT" | grep '^value|')
    fi
}

completion_key_set() {
    # completion_key_set SECTION -> COMPLETION_KEY, the command word the
    # completion table knows. The manual splits `gui` and `send` into one
    # section per form and the table keeps one key for all of them, so those
    # rows merge.
    case ${1:-} in
        'gui snapshot'|'gui serve') COMPLETION_KEY=gui ;;
        'send text'|'send model'|'send resume') COMPLETION_KEY=send ;;
        *) COMPLETION_KEY=${1:-} ;;
    esac
}

flag_row_split() {
    # flag_row_split ROW -> FLAG_SECTION, FLAG_SPELL, FLAG_DEFAULT, FLAG_LABEL
    # and FLAG_LEAD for one `flag|` row. The label is the argument word the row
    # prints, `-` for the kind's own; the lead is what is left after the fifth
    # separator, so it may carry one of its own.
    local rest=${1#flag|}
    FLAG_SECTION=${rest%%|*}
    rest=${rest#*|}
    FLAG_SPELL=${rest%%|*}
    rest=${rest#*|}
    FLAG_DEFAULT=${rest%%|*}
    rest=${rest#*|}
    FLAG_LABEL=${rest%%|*}
    FLAG_LEAD=${rest#*|}
}

flag_parts_set() {
    # flag_parts_set SPELL -> FLAG_NAME, FLAG_KIND (empty for a switch) and
    # FLAG_MODE (`:` for a value, `=` for a switch that also takes
    # --flag=VALUE). The trailing `+` of a repeatable flag is not part of any.
    local spell=${1:-}
    case $spell in
        *+) spell=${spell%+} ;;
    esac
    FLAG_MODE=''
    FLAG_KIND=''
    FLAG_NAME=${spell%%[:=]*}
    case $spell in
        *:*)
            FLAG_MODE=:
            FLAG_KIND=${spell#*:}
            ;;
        *=*)
            FLAG_MODE='='
            FLAG_KIND=${spell#*=}
            ;;
    esac
}

flag_kind_values_set() {
    # flag_kind_values_set KIND [KEY] -> FLAG_VALUES, the values a KIND offers
    # joined by `|`, or 1 when it has no list. A per-command row
    # (`value|source@hours`) wins over the shared one.
    local kind=${1:-} key=${2:-} line prefix
    FLAG_VALUES=''
    [ -n "$kind" ] || return 1
    flag_spec_fill
    if [ -n "$key" ]; then
        prefix="value|$kind@$key|"
        while IFS= read -r line; do
            case $line in
                "$prefix"*)
                    FLAG_VALUES=${line#"$prefix"}
                    FLAG_VALUES=${FLAG_VALUES// /|}
                    return 0
                    ;;
            esac
        done <<<"$FLAG_SPEC_TEXT"
    fi
    prefix="value|$kind|"
    while IFS= read -r line; do
        case $line in
            "$prefix"*)
                FLAG_VALUES=${line#"$prefix"}
                FLAG_VALUES=${FLAG_VALUES// /|}
                return 0
                ;;
        esac
    done <<<"$FLAG_VALUE_TEXT"
    return 1
}

flag_kind_arg_set() {
    # flag_kind_arg_set KIND [KEY] -> FLAG_ARG, the argument label the manual
    # prints: the values an enumeration offers, the one word a plain kind
    # names, and nothing for a kind this vocabulary does not name.
    local kind=${1:-}
    FLAG_ARG=''
    case $kind in
        '') return 0 ;;
        num) FLAG_ARG=N ;;
        default) FLAG_ARG=TEXT ;;
        file) FLAG_ARG=FILE ;;
        ref) FLAG_ARG=REF ;;
        branch) FLAG_ARG=BRANCH ;;
        worktree) FLAG_ARG=NAME ;;
        slot) FLAG_ARG=SLOT ;;
        area) FLAG_ARG=AREA ;;
        topic) FLAG_ARG=TOPIC ;;
        *)
            # An enumeration's values go in the paragraph, never in the label
            # column: `--source pane|log|concord|auto` pushes the text onto a
            # second line and reads as a value, so the label is the kind's own
            # word and the doc names the choices.
            if flag_kind_values_set "$kind" "${2:-}"; then
                FLAG_ARG=${kind^^}
            fi
            ;;
    esac
}

flag_usage_set() {
    # flag_usage_set SECTION SPELL [LABEL] -> FLAG_USAGE, the usage field the
    # manual prints: the flag with its argument, or with the value form a `=`
    # spelling accepts. A row's own label wins over the kind's word, because a
    # kind answers for completion first: `--claims` is a `file` so Tab offers
    # paths, and it reads `PATHS` (#430).
    local section=${1:-} spell=${2:-} label=${3:-}
    FLAG_USAGE=''
    [ -n "$spell" ] || return 0
    flag_parts_set "$spell"
    completion_key_set "$section"
    flag_kind_arg_set "$FLAG_KIND" "$COMPLETION_KEY"
    case $label in
        ''|-) ;;
        *) FLAG_ARG=$label ;;
    esac
    case $FLAG_MODE in
        '') FLAG_USAGE=$FLAG_NAME ;;
        :)
            if [ -n "$FLAG_ARG" ]; then
                FLAG_USAGE="$FLAG_NAME $FLAG_ARG"
            else
                FLAG_USAGE=$FLAG_NAME
            fi
            ;;
        =) FLAG_USAGE="$FLAG_NAME[=${FLAG_ARG:-VALUE}]" ;;
    esac
}

flag_usage_line() {
    # flag_usage_line USAGE LEAD -> one option's first line. The usage field
    # owns 18 columns; a longer one keeps its description on the next line, at
    # the description column every paragraph uses.
    local usage=${1:-} lead=${2:-}
    if [ "${#usage}" -gt 18 ]; then
        printf '      %s\n' "$usage"
        [ -z "$lead" ] || printf '%25s%s\n' '' "$lead"
    elif [ -z "$lead" ]; then
        printf '      %s\n' "$usage"
    else
        printf '      %-18s %s\n' "$usage" "$lead"
    fi
}

flag_spec_rows() {
    # flag_spec_rows SECTION -> that section's rows, each with its paragraph,
    # in the spec's order, plus the `*` rows every section prints. awk does the
    # selection, so a section costs one pass over the table instead of a
    # compare per row inside a bash loop.
    local want=${1:-}
    flag_spec_fill
    awk -v want="$want" '
        /^flag\|/ {
            section = $0
            sub(/^flag\|/, "", section)
            sub(/\|.*/, "", section)
            on = (section == want || section == "*")
        }
        on { print }
    ' <<<"$FLAG_SPEC_TEXT"
}

flag_completion_rows() {
    # flag_completion_rows -> the `flag|CMD|SPELL` rows of completion_table,
    # read from the spec. A flag two forms share (`gui --source`, `send
    # --submit-timeout`) is one row, and its first spelling wins, so the
    # spec's order is the table's. The shared section `*` is left out: the
    # shells offer `-h`/`--help` for every command already (#430).
    local line section spell key seen=' '
    flag_spec_fill
    while IFS= read -r line; do
        case $line in
            'flag|'*) ;;
            *) continue ;;
        esac
        flag_row_split "$line"
        section=$FLAG_SECTION
        spell=$FLAG_SPELL
        case $section in
            '*') continue ;;
        esac
        completion_key_set "$section"
        key=$COMPLETION_KEY
        case $seen in
            *" $key $spell "*) continue ;;
        esac
        seen="$seen$key $spell "
        printf 'flag|%s|%s\n' "$key" "$spell"
    done <<<"$FLAG_SPEC_TEXT"
}

help_flags() {
    # help_flags SECTION -> the section's options, from the spec: the usage
    # field, the lead, then the paragraph. A row added to the spec appears
    # here with no second edit, and no section can document a flag the
    # parsers reject (#409). The shared `*` rows close every section, which is
    # how `--help` ends each one's options whether or not it has any of its
    # own (#430).
    local want=${1:-} line section open=''
    flag_spec_fill
    while IFS= read -r line; do
        case $line in
            'flag|'*)
                section=${line#flag|}
                section=${section%%|*}
                if [ "$section" != "$want" ] && [ "$section" != '*' ]; then
                    open=''
                    continue
                fi
                flag_row_split "$line"
                flag_usage_set "$want" "$FLAG_SPELL" "$FLAG_LABEL"
                flag_usage_line "$FLAG_USAGE" "$FLAG_LEAD"
                open=1
                ;;
            ' '*)
                if [ -n "$open" ]; then
                    printf '%25s%s\n' '' "${line#  }"
                fi
                ;;
            *) open='' ;;
        esac
    done <<<"$FLAG_SPEC_TEXT"
}

help_json_flag() {
    # help_json_flag ROW SECTION PARAGRAPH -> one `{"flag":...}` object,
    # escaped in place so a flag's object costs no fork. `label` is the word
    # the manual prints in the argument column and `usage` the whole column,
    # so a reader does not rebuild either from the prose (#430).
    flag_row_split "$1"
    local doc=$FLAG_LEAD text flag_json kind_json label_json
    local default_json usage_json doc_json
    if [ -n "${3:-}" ]; then
        doc="${doc:+$doc }$3"
    fi
    flag_parts_set "$FLAG_SPELL"
    flag_usage_set "${2:-}" "$FLAG_SPELL" "$FLAG_LABEL"
    json_str_into flag_json "$FLAG_NAME"
    json_str_into kind_json "$FLAG_KIND"
    json_str_into label_json "$FLAG_ARG"
    json_str_into default_json "$FLAG_DEFAULT"
    json_str_into usage_json "$FLAG_USAGE"
    json_str_into doc_json "$doc"
    printf '{"flag":%s,"kind":%s,"label":%s,"default":%s,"usage":%s,"doc":%s}' \
        "$flag_json" "$kind_json" "$label_json" "$default_json" \
        "$usage_json" "$doc_json"
}

flag_value_rows() {
    # flag_value_rows -> the spec's `value|` rows and the topic comment above
    # them, which is the tail of the completion table. A comment is printed
    # once a value row has opened the section, so the spec's own notes stay
    # notes.
    local line on=0
    flag_spec_fill
    while IFS= read -r line; do
        case $line in
            'value|'*)
                on=1
                printf '%s\n' "$line"
                ;;
            '#'*)
                if [ "$on" = 1 ]; then
                    printf '%s\n' "$line"
                fi
                ;;
        esac
    done <<<"$FLAG_SPEC_TEXT"
}

help_json_sections() {
    # help_json_sections NAME -> the manual's sections for one help name. `gui`
    # and `pool` are groups of forms, and each form is an entry of its own, as
    # `help 'gui serve'` answers.
    case ${1:-} in
        gui) printf '%s\n' 'gui snapshot' 'gui serve' ;;
        send) printf '%s\n' 'send text' 'send model' 'send resume' ;;
        pool) printf '%s\n' 'pool add' 'pool assign' 'pool status' ;;
        *) printf '%s\n' "${1:-}" ;;
    esac
}

help_json() {
    # help_json -> the spec as one JSON object (#409): every manual section with
    # its flags, each carrying the arg kind, the label and usage the manual
    # prints, the default and the text. Every field is a string — a switch's
    # kind and label are empty and a flag with no default says `-` — so a
    # reader never has to tell null from absent (#430).
    local name section line row doc first_cmd=1 first_flag
    local name_json command_json
    printf '{"commands":['
    for name in "${HELP_ORDER[@]}"; do
        while IFS= read -r section; do
            [ "$first_cmd" = 1 ] || printf ','
            first_cmd=0
            completion_key_set "$section"
            json_str_into command_json "$COMPLETION_KEY"
            json_str_into name_json "$section"
            printf '{"command":%s,"name":%s,"flags":[' \
                "$command_json" "$name_json"
            first_flag=1
            row=''
            doc=''
            while IFS= read -r line; do
                case $line in
                    'flag|'*)
                        if [ -n "$row" ]; then
                            [ "$first_flag" = 1 ] || printf ','
                            first_flag=0
                            help_json_flag "$row" "$section" "$doc"
                        fi
                        row=$line
                        doc=''
                        ;;
                    ' '*)
                        if [ -n "$row" ]; then
                            doc="${doc:+$doc }${line#  }"
                        fi
                        ;;
                esac
            done <<<"$(flag_spec_rows "$section")"
            if [ -n "$row" ]; then
                [ "$first_flag" = 1 ] || printf ','
                first_flag=0
                help_json_flag "$row" "$section" "$doc"
            fi
            printf ']}'
        done <<<"$(help_json_sections "$name")"
    done
    printf ']}\n'
}
