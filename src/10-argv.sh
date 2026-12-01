# ---- argv and usage ----
# The defaults every subcommand shares, the usage text, and the predicates
# that validate an argument before anything is created.
COLS=180
ROWS=55
PROMPT='Read the file .task.md in this directory and execute it autonomously. Do not commit .task.md, .agent-result or local.properties. Follow the PR instructions in it exactly. Do not ask questions; if blocked, open a draft PR and explain.'
RESULT_FILE='.agent-result'
# Concord writes this export under the worktree's own .concord/ when an agent
# uses its work-state tools. status can read it instead of the pane (#68).
CONCORD_FILE='.concord/WORK_STATE.json'
# The four --source values status, sessions and gui accept (#155). The
# validator, its message and the usage text all read this list, so a fifth
# value cannot land in one of them only.
SOURCE_VALUES='pane log concord auto'
# Derived once: "pane, log, concord or auto" for the error, and
# "pane|log|concord|auto" for the usage block.
SOURCE_LIST="${SOURCE_VALUES// /, }"
SOURCE_LIST="${SOURCE_LIST%,*} or ${SOURCE_VALUES##* }"
SOURCE_CHOICES=${SOURCE_VALUES// /|}
# Written next to a worktree at launch: issue and slug, so a transition later
# (blocked, done, stopped) can label the right issue without asking the pane.
GH_STATE_FILE='.supervisor-gh'
# The slot pool (#131): a slot is a long-lived worktree at a stable path whose
# checkout changes between tasks, so the live TUI keeps one cwd while the
# content under it moves. The name namespace cannot collide with a task name:
# every slot is `slot-N`. The record beside the worktree names the task it
# currently holds, the branch, the issue and the generation.
SLOT_PREFIX='slot-'
SLOT_RECORD='.supervisor-slot'
# The session cast (#180): `start --record` writes a timed asciicast v2 file
# beside the worktree, so a turn that died leaves what the TUI drew instead of
# the 55-line sample the pane ever offered. It is on by default; `auto` uses
# the vendor's `asciinema rec` when it is installed and this file's own writer
# otherwise. The cap is per session because a phone has no room for an
# unbounded one, and the bare file is gzipped when the session ends.
RECORD_FILE='session.cast'
# The client's stderr, redirected into the worktree at launch: a client that
# dies at once takes its tmux pane with it, and this is the only copy of the
# sentence it printed (#349).
CLIENT_ERR_FILE='.supervisor-client.err'
# start's own record of what was recorded: mode, file, start time and, once
# the session ended, the duration and size. status reads it after the cast is
# gzipped or the worktree is the only thing left.
RECORD_STATE='.supervisor-record'
# The pid the builtin writer writes beside the cast, so stop can end the
# process tmux was handed. The `.pid` suffix is already ignored by the
# repository's .gitignore, and start excludes it in the worktree below.
RECORD_WRITER_PID='.supervisor-record.pid'
RECORD_MAX_BYTES=8388608
# The vendor refuses a message identical to a recent one as scripted use and
# counts a strike, so every sent brief is hashed here before it is typed. The
# file lives in the repository root and the last BRIEF_LEDGER_KEEP hashes are
# kept: a brief stops counting as a duplicate once it has aged out of the
# window, so a retry next week is not blocked by today's run.
BRIEF_LEDGER='.supervisor-briefs.jsonl'
BRIEF_LEDGER_KEEP=20
# The pane is the only completion signal Freebuff offers. Markers are matched
# against the bottom lines of the visible pane only, so prose in the agent's
# scrollback cannot keep a finished session alive.
# Verified against Freebuff 0.2.38: a running turn shows `thinking...` /
# `working...` with a `■ Esc` hint in the bottom-right; `esc to interrupt` and
# the spinner glyphs are kept for other builds.
BUSY_RE='esc to interrupt|thinking\.\.\.|working\.\.\.|■ Esc|[◐◓◑◒]'
PROTECTED_RE='approval|approve|Allow once|Allow always|Run command|permission|rate limit|Can.t reach Freebuff'
# A refusal is not only the concurrent-session overlay. The vendor also
# answers a brief as a finished turn, above the resting prompt: "Freebuff did
# not send this message to the model ... the same message sent over and over
# ... counts as strike 1 today", usually with an account budget line. A
# session that shows that answer is not healthy and idle: the account was
# penalised. Keep the phrases specific enough that an agent discussing the
# policy in its own prose does not match them.
REFUSED_RE='Not enough hours|session limit|Take over to stop another session|in use elsewhere|Take over to move it here|did not send this message to the model|Scripted or automated use|sent over and over|automated account or site farming|counts as strike [0-9]+|strike [0-9]+ today|account budget|daily budget|budget (is )?(exhausted|exceeded|reached|remaining|left)|remaining budget|out of (daily )?hours|daily hours (refill|reset)'
# A tmux server that outlived a filesystem drop keeps a dead handle on the
# mount it was started from, so every shell it spawns dies in getcwd before
# the client runs and the launch is left with reason=no-session (#396). The
# signature is the parent-directory read, not a vendor sentence.
STALE_TMUX_RE='Transport endpoint is not connected|cannot access parent directories|getcwd:'
# Only the overlay offers an Enter that takes over another live session, so
# send refuses to type into a pane carrying one of these strings.
REFUSAL_OVERLAY_RE='concurrent-session limit|session limit across CLI and Desktop|Take over to stop another session|in use elsewhere|Take over to move it here'
# One concurrent session per model, which is narrower than the account-wide
# concurrent-session limit: measured on this account, a launch on Glyph
# Cluster started and ran while Nemotron 3.5 Lightning held a live session,
# and a second launch on the model already in use drew this overlay. Its
# Enter moves the session here and stops the other instance, so it is never
# pressed; the session is told to change model or stop the holder instead.
# `Take over to stop another session` belongs to the account-wide overlay and
# is deliberately absent here.
MODEL_BUSY_RE='in use elsewhere|Take over to move it here'
# The account's other refusal: no hours are left for the chosen model, so the
# brief cannot run until the daily refill or another model. Its Enter opens the
# model picker instead of submitting, and a wait for submission would sit out
# the whole --submit-timeout over a refusal that was already on screen.
HOURS_OVERLAY_RE='Not enough hours'
# A released session has no composer: its overlay offers Enter (retry with a
# model, which starts a new session) and Escape, so typed text goes into the
# overlay and is lost. send refuses it instead of typing (#121), and the
# classifier names it `released` so a stuck wave is visible without reading
# the pane (#177).
#
# Two frames draw it, and they accept different actions (#258). The chooser
# (`This session was released` / `Choose a model to start a new session`) spends
# one Enter on the model picker; the mid-run release
# (`Your free session ended, so the agent stopped here`) puts the composer back
# under that sentence, so its Enter re-admits the session and the message that
# follows starts the turn. Both stay `released`; the rule name says which.
RELEASED_OVERLAY_RE='This session was released|Choose a model to start a new session|Your free session ended, so the agent stopped here'
# The chooser sentences, tested before the retry sentence so a frame that draws
# both (`released-model`) is never read as the re-admitting one.
RELEASED_CHOOSER_RE='This session was released|Choose a model to start a new session'
# The model picker is a full-screen frame with its own aid line. No composer
# and no busy marker is drawn behind it, so a rule that only knows those two
# calls an open picker `unknown`; it accepts navigation keys and nothing else
# (#257).
PICKER_RE='↑↓ choose model'
# How a `watch --retry-released` attempt works: one Enter, then a bounded
# proof that the overlay is gone and a turn (or a fresh idle prompt) is back.
# A retry never types into another overlay, and the attempts are bounded so a
# vendor daily cap cannot be hammered with Enters (#177).
RELEASED_RETRY_MAX=2
RELEASED_RETRY_POLLS=3
RELEASED_RETRY_BACKOFF=2
# The actor's own bounds (#258): no state is driven more than PANE_RETRY_MAX
# times in one run, and a run that keeps coming back to the state it started
# from stops after PANE_RETRY_CAP seconds even if its attempt budget is larger.
# watch passes the remaining --timeout as the cap, so its two budgets agree.
PANE_RETRY_MAX=2
PANE_RETRY_CAP=60
# Freebuff's trust gate runs in the plain terminal before the TUI mounts: a
# worktree with .agents/ (or an mcp.json) prints this and waits. The resting
# prompt cannot appear while it is open, so the readiness wait must name it
# instead of spending --ready-timeout. It is a user decision about running
# repository-supplied code; start never answers it.
TRUST_PROMPT='Load and run these?'
# A capacity queue is not a turn in flight. The vendor parks the turn and keeps
# drawing the same busy marker, so a queued pane reads as `working` forever and
# spends the hour waiting (#267). The line above the marker names the model it
# is waiting for and the position, which is the evidence the classifier needs.
QUEUE_RE='(is busy|is rate-limited right now)[^…]*(in the queue|holding your place in the queue)'
# A refusal is written here as well as to .supervisor.log. The file is what
# keeps status at refused after the sentence has scrolled away; stop removes
# it, so a refusal lasts until the session is explicitly stopped.
REFUSAL_FILE='.refusal'
# Every hours=N/M observation appends one line here, so the last reading
# outlives the session that showed it (#108):
#   ts=<epoch> hours=N/M source=panel|footer session=fb-X
# A reading from the ledger is always shown with its age, never as current.
# The vendor's strike is the account's, not the worktree's: the refusal names
# `strike N today` and says strikes reset with the daily hours, so one file in
# the root records it and the next launch is refused from it (#388).
STRIKE_FILE='.supervisor-strike'
HOURS_LEDGER='.supervisor-hours'
# A wave launched one issue at a time is the burst the vendor's automated-use
# detector has answered, so the time of the last *proven* launch is recorded
# in the root beside the strike ledger and the next launch reads it (#401).
# The gap is the account's, not the worktree's: every process launching in
# this repository sees the same record, only a proven send moves it, and
# --launch-gap 0 (or FREEBUFF_LAUNCH_GAP=0) turns the spacing off.
LAUNCH_FILE='.supervisor-launch'
LAUNCH_GAP=600
# Set by launch_gap_read: the gap being enforced, and the age, remaining
# seconds, stamp and name of the record it read.
LAUNCH_GAP_WANT=''
LAUNCH_GAP_AGE=''
LAUNCH_GAP_SECS=''
LAUNCH_GAP_AT=''
LAUNCH_GAP_NEXT=''
LAUNCH_GAP_NAME=''
# The account's answer is an hours observation too, and this ledger is "every
# observation, one line each", so it is recorded here as well — throttled,
# because reading the account is a network call and a polling caller must not
# grow the file line by line (#384).
HOURS_ACCOUNT_NOTE_EVERY=60
# An observation older than this is not a live reading: a window can move while
# nothing is launched, so a reader names the figure stale instead of printing it
# as the budget there is (#384).
HOURS_STALE_AFTER=3600
# Scrollback read for an hours line: the overlay sits above the resting
# prompt, and the footer is the last line.
HOURS_WINDOW=40
# Set by hours_read: the value and source of the reading, its age in seconds
# (0 for a live read, the ledger age otherwise) and whether it was read from
# the pane this run. FRESH=0 means the value came from the ledger.
HOURS_VALUE=''
STRIKE_COUNT=''
STRIKE_RESET=''
STRIKE_AT=''
HOURS_AGE=''
HOURS_SOURCE=''
HOURS_FRESH=0
# The paid hour a session buys at its first message (#129). The window is
# written next to the worktree when start proves that first submission, so a
# later reuse can tell whether /new is still free. The account API's own
# admittedAt/expiresAt wins for a live session when it answers; the record is
# the fallback and the only source for a session the tool launched before this
# existed. A local and a server window that differ by more than HOUR_SKEW
# seconds are both reported, never silently corrected.
HOUR_FILE='.supervisor-hour'
HOUR_SECONDS=3600
HOUR_SKEW=60
# Set by hour_window: the window in use, the local record beside it, the
# remaining seconds, the state (active|expired|unknown), the source
# (account|local|empty) and whether the two sources disagreed.
HOUR_STARTED_AT=''
HOUR_ENDS_AT=''
HOUR_REMAINING=''
HOUR_STATE=unknown
HOUR_SOURCE=''
HOUR_LOCAL_STARTED_AT=''
HOUR_LOCAL_ENDS_AT=''
HOUR_DISAGREE=0
# The warm pool (#130): a finished session can be kept alive until the paid
# hour it already bought ends, because the next task in the same worktree can
# spend the rest of that hour. Opt-in and off by default — an idle warm
# session holds a vendor slot. The marker is run evidence beside the worktree;
# the boundary is the same .supervisor-hour window reuse already guards.
WARM_FILE='.supervisor-warm'
# The account's own usage (#124): one authenticated GET answers what the pane
# scrape works around, so the figure is the account's rather than a session's.
# The token is the client's default.authToken and no fingerprint field or
# cookie jar is needed. curl is read-only like gh and stays optional: without
# it the state is named and the pane is still the fallback.
ACCOUNT_URL='https://freebuff.com/api/web/freebuff-session'
ACCOUNT_TIMEOUT=5
# Set by account_read: STATE names why a read failed (unconfigured, nocurl,
# request, novalue, unauthorized) and the figures it parsed.
ACCOUNT_STATE=''
ACCOUNT_REMAINING=''
ACCOUNT_LIMIT=''
ACCOUNT_RESET=''
ACCOUNT_HOURS=''
# The same answer carries the account's rate table (#133): `prices` is one
# `key:units` pair per model, and an hour on a model costs units/5 hours, the
# division the daily figures already use (10 units is 2 hours, 0 is free).
# ACCOUNT_PRICES holds those pairs as `key=units` lines, ACCOUNT_PRICE the one
# a lookup found.
ACCOUNT_PRICES=''
ACCOUNT_PRICE=''
# Set by hours_remaining: the hours a launch may spend, the `N/M` they are
# shown as, and whether they came from the account or a pane. REMAINING_STATE
# names why there was no figure: the account's own state, or `nopane`.
REMAINING_HOURS=''
REMAINING_SHOWN=''
REMAINING_SOURCE=''
REMAINING_STATE=''
# Set by model_cost_hours: what an hour on the chosen model costs, and whether
# the account's prices map or the picker's own price line answered.
MODEL_COST_HOURS=''
MODEL_COST_SOURCE=''
# The account answer can also carry the live session's paid-hour row, in the
# CLI's own field names (`admittedAt`/`expiresAt`). Empty when the answer has
# no such row, which is not an error: the daily figures still stand.
ACCOUNT_SESSION_START=''
ACCOUNT_SESSION_END=''
# Turn text sits above the visible prompt, so refusal detection reads this
# many lines of scrollback rather than the 12-line chrome window.
REFUSAL_WINDOW=40
# The state monitor (#43) records a transition, never a poll, so a long run is
# a history instead of a log. The ledger sits in the repository root beside the
# other ledgers and is rotated, because a phone has no room for an unbounded
# one: at --ledger-max-bytes it is renamed to <path>.1 and a fresh file starts.
STATE_LEDGER='.state-monitor.jsonl'
# The append-only transition ledger (#261): one line per transition, with UTC
# time, name, from, to, evidence, model, position, attempt and the action
# taken. The queue policy writes one entry per model switch here instead of a
# second log, and reads it back to keep the 2-switch budget across processes.
STATE_TRANSITIONS='.supervisor-transitions.jsonl'
TRANSITION_LEDGER_MAX=1048576
# Filing a state issue (#44) is opt-in and never files twice. The label set on
# GitHub is the shared memory; this ledger is the local second layer, so a
# network failure or a second machine cannot produce a duplicate. --ignore-fp
# writes the silence list by hand, one fingerprint per line.
STATE_ISSUE_LEDGER='.state-monitor-issues'
STATE_IGNORE='.state-monitor-ignore'
# One issue per run by default: a banner that appeared in ten sessions is one
# chrome, not ten issues.
MONITOR_MAX_ISSUES=1
# Seconds between scans. --once ignores it entirely and never sleeps.
MONITOR_INTERVAL=10
# A non-terminal state held longer than this is stuck. The flag is recorded in
# the ledger, so it fires once per run of that state and not on every poll.
MONITOR_STUCK_AFTER=1800
# More than MONITOR_FLAP_LIMIT transitions inside MONITOR_FLAP_WINDOW seconds
# usually means the pane markers disagree rather than the agent being busy.
MONITOR_FLAP_WINDOW=600
MONITOR_FLAP_LIMIT=3
# 1 MB, the default cap a phone can afford to lose to a ledger.
MONITOR_LEDGER_MAX=1048576
# No rule matching a pane used to fall through to `working`, which made new
# vendor chrome indistinguishable from a live turn. It is now `unknown`, but
# only once the same normalised window has been seen twice: a boot frame or a
# mid-repaint changes between scans and is not evidence of a new state.
UNKNOWN_RESCAN_DELAY=0.4
# Readiness gate: the TUI accepts the brief only once it is in raw mode and
# draws its resting prompt. A cold first launch in a fresh worktree pays for
# the banner, the trust prompt and the session scan, which outran the old
# fixed 45s gate, so the default deadline is generous and both values are
# per-start flags. A warm pane is ready on the first check and pays no poll.
READY_TIMEOUT=120
READY_POLL=0.5
# Note the wait every this many polls, so a slow launch leaves a trace in
# .supervisor.log instead of looking like a hang.
READY_NOTE_POLLS=10
# A readiness check can fail hard instead of being "not raw yet": tmux names
# no tty for the pane, or the stty binary is missing or cannot read that tty
# (toybox stty without -F, a pty the user cannot open). Those do not clear on
# their own, so after this many consecutive failures the wait names the fault
# instead of burning every poll in --ready-timeout. A cold start that has a
# tty but is not raw yet still gets the whole deadline.
READY_FAILS=3
# A stale tmux server is probed, not assumed: one throwaway session whose
# shell prints its own cwd, read for at most this many checks. A healthy
# server answers on the first one, so a launch pays one extra pane and no
# wait; a server whose mount dropped answers with the sentence and is named.
TMUX_PROBE_TRIES=10
TMUX_PROBE_POLL=0.1
# Set by wait_ready: seconds spent polling, and on a hard failure why the pane
# never became ready, the exact stty command, the tty and stty's error, for
# the log and the failure line.
READY_ELAPSED=0.0
READY_REASON=''
READY_STTY=''
READY_TTY=''
READY_ERROR=''
# The last stty -a reading, flattened to one line, and whether the resting
# prompt was already on screen while the tty stayed canonical. That pair is
# the #138 timeout: a drawn TUI whose pty never went raw is a late or stuck
# client, not a cold start, so the failure names it and records the reading
# with the last pane lines in .supervisor.log.
READY_STTY_OUT=''
READY_DRAWN=0
# A ready TUI can still swallow the Enter: the brief lands in the composer and
# is never submitted, the composer clears, and the session rests at the idle
# prompt looking healthy. So the Enter is not proof. After typing, start waits
# for the input line to clear and for a turn to begin (or the chat title to
# change) with the same poll-with-deadline shape as the readiness gate. The
# brief is never retyped automatically: a swallowed send is reported as
# sent=no with the pane, not doubled.
SUBMIT_TIMEOUT=20
# Set by await_submission: the signal that proved the send and the time it took.
SUBMIT_PROOF=''
SUBMIT_ELAPSED=0.0
# The /model picker (#125). The client has no --model flag, no environment
# override and no per-worktree setting: its model is one config key that the
# TUI's `/model` picker writes, so the picker is the only per-session switch.
# Its aid line is what says the frame is open; an entry's name line carries
# `•` and the line under it carries the only per-model price the client
# prints (`2x` for a model whose hour costs two, a phrase with no multiplier
# for one that spends none). Every step is read back from the pane.
MODEL_PICKER_AID='choose model'
MODEL_PICKER_TIMEOUT=15
MODEL_PICKER_POLL=0.5
# Up to this many arrow keys before the walk is called stuck. The real list is
# a few screens long, so this is a runaway guard, not a limit on the list.
MODEL_PICKER_STEPS=40
# The capacity-queue policy (#269). A queued turn produces nothing, so the
# actor waits this many seconds for the queue to clear and then leaves the
# model. The queue's own ETA short-circuits the wait when the first sighting
# already says it would outlast the budget. At most QUEUE_SWITCH_MAX switches
# per session, counted in the transition ledger, then a verdict and no more
# keys. `--queue-wait SECONDS` sets the wait on start, watch and send.
QUEUE_WAIT=120
QUEUE_SWITCH_MAX=2
# The models observed queueing today, kept with #259's observed-cost set in
# one file rather than a second cache. Tab separated, fixed columns so a model
# name may carry spaces:
#   date<TAB>model<TAB>queue<TAB>cost<TAB>ts
# `queue` is `queued` or `-`, `cost` is `free|costs|-` and only lines carrying
# today's UTC date count, so the midnight reset is the set's own reset.
MODEL_MEMORY='.supervisor-models'
# Set by model_resolve: the entry --model named, its price line, and why a
# name matched nothing. Set by model_choose: the seconds the switch took.
MODEL_RESOLVED=''
MODEL_PRICE=''
MODEL_ERROR=''
# Set by model_resolve: whether the name matched several entries. Ambiguity is
# not absence, so the scroll search must not walk the list over it.
MODEL_AMBIGUOUS=0
# The last pane captured by model_frame_get, which is the frame the search and
# the walk both read.
MODEL_FRAME=''
PICKER_ELAPSED=0
# The key the switch writes (#134). The client has one settings.json and the
# model is one key in it, so two launches that switch in the same minute race
# for it and the loser runs, and bills, the other launch's model. A launch
# snapshots the key, switches under a lock in the config dir, and writes the
# snapshot back once the brief is submitted. The lock waits up to this long
# before the launch gives up: it spans one switch and one submission.
MODEL_LOCK_TIMEOUT=300
MODEL_LOCK_POLL=0.5
# Set by model_key_take/model_key_put_back: the value to put back, whether the
# file had one at all, why the guard could not be taken, and whether this
# process owns the lock right now.
MODEL_KEY_SAVED=''
MODEL_KEY_MODE=''
MODEL_KEY_ERROR=''
MODEL_LOCK_HELD=0
# Preflight: `freebuff --version` must answer inside this many seconds, or the
# start says so instead of waiting out the readiness gate. A client that exists
# but cannot execute (the glibc binary on bionic Termux, #89) is the failure
# #98 is about, so the probe runs the command rather than testing -x.
PREFLIGHT_TIMEOUT=5

usage() {
    # The two @SOURCE@ tokens are replaced from SOURCE_VALUES, so the help
    # names the same values source_arg accepts instead of a second list.
    sed -e "s/@SOURCE_LIST@/$SOURCE_LIST/g" -e "s/@SOURCE@/$SOURCE_CHOICES/g" <<'USAGE'
Spawn parallel Freebuff agents in isolated git worktrees.

  spawn-freebuff-agent start --issue N [options]
      Create .worktrees/<name> on a new branch, write .task.md, and launch
      Freebuff in tmux session fb-<name> at 180x55.

      --issue N          GitHub issue number (required)
      --name NAME        worktree/session name (default: issue-N)
      --branch BRANCH    new branch (default: issue/N)
      --base REF         base ref (default: main)
      --pr-base REF      ref the brief tells the agent to open its PR
                         against (default: --base). The branch point and the
                         PR base are separate: a tree cut from a feature
                         branch still opens its PR against main.
      --task-file FILE   use a custom brief instead of the generic one
      --claims PATHS     check the paths this session intends to edit
                         against a Concord workspace before anything is
                         created (`concord check`). PATHS is comma- or
                         space-separated; a path an active task already
                         claims fails the launch with the claimant named,
                         and the paths are also written into .task.md so the
                         agent claims them. Without the concord binary the
                         launch prints claims=skipped reason=no-concord and
                         behaves as if the flag were absent
                         (FREEBUFF_CONCORD points at another binary).
      --title TEXT       issue title (otherwise read with gh)
      --url URL          issue URL (otherwise read with gh)
      --sdk-dir DIR      write sdk.dir into local.properties
      --auto-stop        stop fb-<name> after the agent finishes
      --idle-seconds N   idle window for --auto-stop (default: 120)
      --poll N           watcher poll interval in seconds (default: 5)
      --ready-timeout N  seconds to wait for the TUI to take raw input
                         (default: 120); a cold first launch can need more
                         than the old fixed 45s
      --ready-poll N     seconds between readiness checks (default: 0.5)
      --trust-agents     pass --trust-agents to Freebuff, which loads this
                         worktree's .agents files and mcp.json without
                         asking. It trusts repository-supplied code with
                         your permissions, so it is opt-in and never a
                         default; the vendor's own help describes it as
                         "for CI", not a general answer to every prompt.
                         Without it, a launch that stops at the trust
                         prompt fails at once and names the directory.
      --submit-timeout N seconds after the Enter to see the turn begin or the
                         chat title change (default: 20); a brief that never
                         proves submission is reported as sent=no and the
                         session is stopped, never retyped
      --queue-wait N     seconds a queued brief waits for the capacity queue
                         to clear before the model is changed (default: 120).
                         The queue's own ETA short-circuits the wait: an
                         `about 300s` line switches at once. At most 2
                         switches per session, then queue=exhausted with the
                         model, position and waited seconds, and no more
                         keys. The session and the parked brief are kept.
      --force            launch even though a vendor strike is recorded for
                         today. A strike is the account's: the refusal names
                         `strike N today`, strikes reset with the daily hours,
                         and every path that types a brief refuses while it
                         stands -- start, its --slot and --reuse forms,
                         `pool assign`, `reuse`, `resume` and `send` -- so a
                         batch is not fed into the same detector (#388,
                         #391). --slot and --reuse forward it to the command
                         they delegate to.
      --launch-gap N     refuse a launch that lands within N seconds of the
                         last proven one (default: 600). A wave launched one
                         issue at a time is a burst the vendor's
                         automated-use detector answers with a strike, so the
                         refusal is `launch=no reason=launch-gap
                         age=42s gap=600s next=...` before tmux, with the
                         worktree kept and no key typed. Only a proven send
                         moves the clock, a strike or a new day's reset
                         stands it down, and 0 disables the spacing.
                         FREEBUFF_LAUNCH_GAP sets the default (#401).
      --max-sessions N   refuse to start while N fb-* sessions are live
      --wait-slot [N]    wait up to N seconds (default: 300) for a free slot
                         instead of failing; requires --max-sessions
                         With N > 1, each send is jittered by a random delay
                         so a burst does not reach the TUI in one second.
                         A launch that lands while another client is still
                         booting is delayed the same way before tmux starts.
      --keep-warm        leave a finished session alive until the paid hour it
                         bought ends, instead of letting the run be stopped
                         at once. The session keeps its vendor slot and its
                         hour keeps running, so this is opt-in and off by
                         default. With --auto-stop the watcher stops it at
                         hour.ends_at; without one, `gc --keep-warm` or a
                         later `start --evict-warm` does. Allowed without
                         --max-sessions, but warns: the next launch can still
                         be refused by the vendor.
      --evict-warm       before refusing a launch because --max-sessions is
                         reached, stop a warm session to free the slot:
                         expired hours first, then the least remaining time.
                         A `working` session is never evicted, and a session
                         this flag did not mark warm is never touched.
      --reuse NAME       spend the launch on a warm session instead of a new
                         worktree: the brief is assigned with `reuse`, so the
                         session must still be the same issue and branch.
      --slot N           assign this issue to slot-N instead of creating a new
                         worktree. The slot is created if it does not exist,
                         and `pool assign slot-N --issue N` then runs: the
                         previous task is sealed, the slot is switched to the
                         new branch in place (its live TUI keeps the same cwd)
                         and the previous branch is spun out into a review
                         worktree at `.worktrees/<old-task>`. Combining --slot
                         with --reuse, --no-start or a custom --task-file is
                         not supported.
      --no-start         create the worktree and brief, do not launch
      --record[=auto|builtin|off]
                         record the session as an asciicast v2 file at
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
      --record-max-bytes N
                         stop recording at N bytes with a truncation marker
                         event instead of filling the disk (default:
                         8388608)
      --prompt TEXT      send this message instead of the default brief
      --model NAME       choose this model in the TUI before the brief is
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
      --no-gh            do not label, comment on, or set the status of
                         the issue
      --no-check         skip the preflight that names a missing tmux,
                         freebuff, stty or git before anything is created
                         (FREEBUFF_SKIP_PREFLIGHT=1 does the same)
            --no-local-suite   launch the session with FREEBUFF_SUITE_CI_ONLY=1, so
                         every test area refuses without --local-ok (the
                         runners export it for the run they were told to
                         make), not only a run through the runners: the
                         suite belongs on CI, and the worktree is not meant
                         to spend four phone cores on it
      --wake-lock        ask Termux for a partial wake lock before tmux starts,
                         so a run can outlive the screen; optional and never
                         fatal, recorded in .supervisor.log and never released
                         (FREEBUFF_WAKE_LOCK=1 does the same)
      --restart-tmux     replace a running tmux server that outlived a dropped
                         mount, before launching. Such a server is alive but
                         cannot start a shell in the worktree, so every launch
                         in it dies as reason=no-session; this ends every
                         fb-* session of that server, so check `sessions`
                         first. Without it the launch is refused with that
                         reason and this command named
      --dry-run          print the plan, change nothing
      --help             this text

  spawn-freebuff-agent resume NAME [--prompt TEXT] [--new-hour]
                                 [--assume-hour] [--max-sessions N]
                                 [--launch-gap N]
      Relaunch Freebuff in the worktree that is already there, on the branch
      it is already on: no new worktree, no new branch, and .supervisor.log
      is kept and appended to. It is the way back into a run the vendor let
      go idle with uncommitted work and no .agent-result; `start` cannot do
      it, because it refuses an existing worktree and branch.
      The default prompt is the missing finish, not the issue again: read
      .task.md and the uncommitted diff, finish what is left, run the areas
      the change touches, commit, push, open the PR against main, read the
      PR's checks and write .agent-result. Readiness and submission are proven exactly as start
      does, and a failed resume is named the same way (ready=no reason=...,
      sent=no). The previous .agent-result is archived as
      .agent-result.<generation> and .task.md gets generation=N, so the new
      run cannot be read as the old one. On success it prints
      resumed=yes name=... branch=... worktree=... generation=N
      A live session is refused (use send), and so is a worktree with no
      commit of its own and a clean tree (nothing to resume).
      The hour is guarded like reuse: an expired window needs --new-hour (a
      new admission and a new charge), and an unknown one needs
      --assume-hour.
      --prompt TEXT      send this message instead of the resume brief
      --new-hour         allow a resume after the paid hour expired, which
                         is a new admission and a new charge
      --assume-hour      allow a resume when no paid-hour window is known
      --force            resume even though a vendor strike is recorded for
                         today: the day's gate, the same one start reads
      --launch-gap N     refuse a resume that lands within N seconds of the
                         last proven launch, as start does (default: 600; 0
                         disables the spacing) (#401)
      --max-sessions N   jitter the send when N > 1, like start
      --ready-timeout N  as start (default: 120)
      --ready-poll N     as start (default: 0.5)
      --submit-timeout N as start (default: 20)
      --no-check         skip the preflight (tmux, freebuff, stty, git)
      --no-local-suite   as start: the resumed session keeps the CI-only suite
                         policy
      --restart-tmux     as start: replace a running tmux server that outlived
                         a dropped mount before relaunching (its fb-* sessions
                         end, so check `sessions` first)

  spawn-freebuff-agent status NAME [--lines N] [--no-gh] [--json] [--explain]
                              [--source @SOURCE@] [--window N]
      Show the session, input mode, result state, pane tail, branch, last
      commit and PR. model=<name> hours=<free|Nx|paid|daily> is the model
      the run was launched with, absent when it chose none. hours=N/M is
      this run's reading of the account usage;
      when the pane carries none, the last ledger line is shown with its age
      and the source it came from (hours=N/M age=47m source=footer), and no
      history at all is hours=-.
      hour=active|expired|unknown is the paid hour the session bought at its
      first message, and reuse=yes|no|unknown is that window as a verdict for
      /new: yes while it is open (remaining=1234s), no with reason=expired
      after the boundary, unknown with reason=no-record when neither the
      account API nor the start record has one.
      --lines N   pane lines to show (default: 25)
      --no-gh     do not ask gh for the PR
      --json      emit the same fields as one JSON object, plus an evidence
                  object naming the source, the rule, the matched line and
                  the window, turn_state/turn_outcome from the turn log and
                  the Concord fields when one is read
      --explain   print the classification decision line by line: every
                  marker checked, the source that won, and when two are
                  present, the losing source and its verdict
      --source S  where session_state comes from: pane (default) reads the
                  terminal. log reads the client's per-chat turn log and
                  reports turn_state=working|finished|failed with
                  turn_outcome=lastMessage|error. concord reads the
                  worktree's .concord/WORK_STATE.json and names the task an
                  agent reported. auto prefers the log, then Concord, and
                  falls back to the pane naming the reason (log=<reason>,
                  concord=<reason>) so a missing or corrupt file never
                  becomes `unknown` by accident
      The result file can also carry the PR's check verdict, written after
      `gh pr checks NAME`: checks=pass, checks=fail with
      checks_job=<the failing job>, or checks=pending while a job is still
      queued or running. status prints them, and --json adds `checks` and
      `checks_job`; a result with no checks= line prints neither and behaves
      exactly as it did before.
      A PR that already merged ends the run (#398): state reads done the way
      `sessions` reads it, and pr_state=merged names the evidence beside the
      PR line. A closed, unmerged PR prints pr_state=closed and changes
      nothing else. The newest PR is read with `--state all`, so a merged one
      no longer reads as `pr=none`; --no-gh still answers pr_state=merged from
      the local ancestry, a branch tip already in origin/<base> that moved
      past the point its worktree was created at.
      --window N  pane lines the classifier reads (default: 40)

  spawn-freebuff-agent claims [--base REF] [--task ID] [FILES...]
      Check changed files (or FILES) for an overlap with the active claims in
      a Concord workspace. This is the CI or pre-push path: the files default
      to the diff against --base plus the index, worktree and untracked
      files. Prints claims=ok files=N, or claims=overlap with
      claimant=<task> (agent) and exits 1. Without the concord binary it
      prints claims=skipped reason=no-concord and exits 0, so the hook stays
      optional; a concord that cannot check is claims=skipped
      reason=check-error and also exits 0.
      --base REF  diff to check when FILES is omitted (default: origin/main,
                  then main)
      --task ID   exclude this task's own claim (passed to concord check)

  spawn-freebuff-agent list
      List worktrees with session state, running flag and idle time.

  spawn-freebuff-agent sessions [--no-gh] [--json | --json-lines]
                                [--phases 1,2,3] [--source S]
      One table over every fb-* session and every worktree: live state, idle
      time, attached autostop watcher, whether a worktree exists, the result
      state, what that result claims (CHECK: `ok`, `no-commit`,
      `commit-not-on-branch`, `commit-is-base`, `no-own-commits` or
      `commit-already-merged` for a `done`, `-` otherwise),
      the branch, the branch's newest PR (open, merged or closed), the model
      the run was launched with
      (`Name (free)`, `Name (2x)` or -), the wake lock recorded at start, the
      warm hold (`yes until=<hour.ends_at>` or `no`) and the last account
      hours reading (N/M for a live read, N/M age=47m source=footer for the
      .supervisor-hours ledger, - when there is neither).
      A worktree the watcher stopped on its idle window, with no result file
      and uncommitted work, reads `stalled` rather than `done` or `stopped`:
      the run did not finish, it went quiet, and `resume` is the way back in.
      Sessions with no worktree are listed here instead of only being
      reapable by gc --all. --json emits the same rows as an array of
      objects, with the model as its own object ({name, hours}) and `warm` as
      a boolean. --source selects the live STATE column the same way status
      does (@SOURCE_LIST@). A `done` row is checked against its own branch
      (#310): the commit the result names must exist, be an ancestor of the
      branch tip and not be the branch point it left its base, and the verdict
      is the CHECK column, `result_check` in --json and a phase-3 patch in
      --json-lines, with `result_check_reason` when it is not `ok`. `state`
      stays the result file's word. A PR that already merged ends the run
      (#398): the row stops reading `working`, its RESULT column says `done`
      when the agent wrote no .agent-result, and CHECK names `merged`; a
      closed, unmerged PR is named `closed` and the row is left alone. The
      state comes back with the `gh pr list` the row already paid for, and
      --no-gh falls back to the local answer: a branch tip already in
      origin/<base> that has moved past the point its worktree was created
      at, so a branch merely behind main is not called merged. --json also
      carries each row's `hour`
      object, the paid-hour window with its state and source; the table keeps
      its width and does not gain an HOUR column. The last line counts `finished=`
      beside `warm=`: a warm session is still finished, but only the second
      count says its slot was deliberately kept.
      --json-lines streams the same read as one JSON object per line instead:
      a `row` per session with the fields a file read answers (name, source,
      worktree, result, checks, checks_job, slot, task, generation, ledger
      hours), then a `patch`
      per slow field as it is read with its `phase` (2 or 3), then a `done`
      summary with the row count and the seconds. Each line is flushed as it
      is written, so a reader paints the rows before the slow reads finish.
      --phases selects the phases: `1` is files only and calls no git, gh or
      tmux, `2` is tmux, `3` is gh and the one git status for `stalled`; all
      three by default. A phase can be selected alone (`--phases 1` for a
      first paint, `--phases 2,3` for the fill-in), and `--phases` needs
      --json-lines. `branch` and `model` arrive as phase-2 patches until
      #230 and #231 make them file reads, because they are still one git call
      and one log grep per row.
      A result whose check verdict is not pass is named beside the table
      (`checks=fail name=<name> job=<job>`, or `checks=pending` with `job=-`),
      counts as not finished and is left out of `finished=`; --json adds
      `checks` and `checks_job` per row. A result with no checks= line is
      unchanged.

  spawn-freebuff-agent hours [NAME] [--source pane|account] [--json]
      Read the remaining Freebuff hour budget. The default source is a live
      pane: the welcome panel's `N/M hours remaining` first, then the fraction
      in the footer next to the model (`DeepSeek V4.1 Flash 10/17 • high`).
      NAME defaults to any live fb-* session, and the value is an observation
      with an age (the seconds since the pane last changed), never an estimate.
      --source account
                  ask the account API instead: one GET with the client's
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
      --json      emit the same fields as one JSON object, with remaining,
                  limit and reset_at (null when the pane is the source)
      Prints hours=unknown and exits 2 when no live pane can be read.

  spawn-freebuff-agent models [NAME] [--free] [--json] [--source pane|account]
      List the models the client offers, read from a live session's /model
      picker: one `model=<name> hours=<free|2x|paid|daily>` line each, where
      `free` means the entry carries no hour multiplier, so a session on it
      spends none of the daily budget. The client has no catalog command, so
      the picker is the catalog: it is opened with /model, walked to the end
      of the list (the frame draws one page and the arrow keys scroll it) and
      closed with Escape, leaving the session as it was. Nothing is
      submitted, so listing spends no hours. NAME defaults to any live fb-*
      session. Prints model=none and exits 1 when there is no live session,
      and refuses to type into a working or refused one.
      --source account
                  ask the account API instead: one authenticated GET with the
                  client's credentials, which needs no session and no NAME.
                  Prints the same rows and
                  models=<count> free=<n> session=- source=account, where
                  `free` counts the entries that spend no hours and `daily`
                  is a sessions-per-day cap. A rejected token prints
                  model=none source=account status=unauthorized (exit 2); a
                  missing token or curl, a timeout or no model data it can
                  read prints account=<state> and falls back to the pane.
      --free      only the entries that carry no hour multiplier: the list a
                  launch should pick from when the account's hours are short
      --json      emit the same rows as one JSON object, with free, source and
                  each entry's daily pool (recent_count, limit, reset_at)

  spawn-freebuff-agent export [NAME] [--doctor] [--chat TIMESTAMP]
                                [--latest] [--all] [--format md|json|txt]
                                [--out FILE] [--raw] [--tool-output-lines N]
                                [--from-record [--strip]]
                                [--scrollback [--lines N] [--strip]]
      Read a session's conversation from the client's local chat store, which
      is <config>/projects/<name>/chats/<timestamp>/chat-messages.json. No
      TUI, no network and no gh. NAME is the worktree/session name, and the
      default chat is the newest by chat-meta.json's messagesMtimeMs,
      falling back to the ISO8601 directory name.
      md (default) renders user and assistant turns with their timestamps,
      tool calls as fenced JSON, and tool output truncated to
      --tool-output-lines; an unknown block or message variant is kept as
      fenced JSON. json emits the normalised message array (with --all, one
      {chat, messages} object per chat); txt is the same without markdown.
      --chat TIMESTAMP  read this chat instead of the newest
      --latest          the newest chat (the default)
      --all             every chat in the project directory; already one
                        document, or an array when --format json
      --format F        md, json or txt (default md)
      --out FILE        write there instead of stdout; the file is created
                        0600 because a transcript can carry secrets
      --raw             copy chat-messages.json untouched instead of
                        rendering it; needs no python3
      --from-record     read the recording `start --record` piped from the
                        pane instead of the chat store, so a session whose
                        store was pruned, renamed or never written still
                        exports. ANSI escapes are removed and no python3 is
                        needed; the raw cast is never rewritten
      --scrollback      read what tmux still holds instead: one capture-pane
                        of the live session's own pane, for the run that
                        ended before any record existed. Lossy by
                        construction — TUI redraws repeat lines and anything
                        scrolled past the pane's history-limit is gone — so
                        the transcript opens with a header naming the source,
                        that limitation and the history-limit, and the chat
                        store is never read. Needs the session to be live; a
                        stopped one has no pane. No python3
      --lines N         with --scrollback, capture N lines of history instead
                        of every line the pane kept; asking for more than
                        history-limit warns and prints how to raise it
      --strip           with --from-record or --scrollback, collapse TUI
                        redraws: a carriage return replaces the line it
                        overwrote and a repeated frame prints once, so a
                        spinner settles on its last frame. Without it every
                        frame keeps its own line
      --tool-output-lines N
                        tool output lines to keep in md and txt (default 40)
      --doctor          probe the store instead of reading it, for a Freebuff
                        upgrade that moved a file: print the config root, the
                        project and chat directories, whether chat-meta.json
                        parses and whether chat-messages.json is the
                        documented list of messages. NAME is optional and
                        picks the project; without it only the store is
                        checked. It needs no python3 and refuses the chat
                        selectors, --raw, --format, --out and --from-record
      Without --out the document is stdout and the summary is stderr, so
      `export NAME --format json | ...` stays valid JSON. Prints
      path=... messages=... bytes=... chat=...; with --all one line per chat
      and a final chats=N line. Exit 3 when the session has no chat (or has
      no recording with --from-record, or is not running with --scrollback),
      4 when
      NAME is not one of this repository's worktrees, 5 when the store or
      its layout is missing (the message names the expected path), and 6 as
      state=partial when chat-messages.json cannot be parsed after a brief
      retry — no half-written document is emitted. --doctor exits 0 when the
      store matches, 5 when the store or chat layout is missing and 7 when
      the layout changed; the expectation is printed either way.
  spawn-freebuff-agent recordings [NAME] [--json] [--stale] [--older-than N]
                    [--prune [--older-than N|--max-bytes N]]
      List the session casts under .worktrees/, newest first, as the index
      row name=... branch=... issue=... start=... duration=... bytes=...
      events=N result=..., then casts=<n> total_bytes=<n>: the disk the
      casts alone occupy, so a phone filling up is visible. start is the
      cast header's UTC timestamp; duration and bytes are the values status
      reads from the #180 sidecar, and events counts the cast's event lines.
      NAME limits the list to one worktree. --json emits the same rows plus
      cast, record, age_seconds, live and a short excerpt per cast; the
      excerpt is always redacted. --stale keeps only casts started more than
      --older-than days ago (default 14).
      --prune     delete casts only, oldest first, and print
                  pruned=N bytes=M kept=K. It never deletes a live session's
                  cast, a worktree or .supervisor.log. --older-than N
                  deletes casts older than N days; --max-bytes N deletes
                  oldest first until the casts are under the cap and never
                  deletes the newest one. stop leaves every cast in place:
                  retention is this explicit command, so a cron line such as
                  `recordings --prune --older-than 14` is the operator's
                  choice.

  spawn-freebuff-agent replay NAME [--at EVENT] [--speed N] [--text]
                                 [--from T] [--to T] [--json] [--unredacted]
      Play NAME's session cast, in event order. --at seeks to the last
      .supervisor.log line carrying EVENT before the cast's end, prints
      `at=<seconds> event=<line>` and plays from there; `sent=yes`,
      `refused=hours` and `released=yes` are the useful ones. The seek
      aligns log timestamps with the cast header's `timestamp` and prints
      `skew=<seconds>s` when the two disagree by more than a minute. An
      event the recording does not contain exits 3 with
      `replay: no <event> in this recording`. --from T / --to T clip the
      range in seconds, and --speed N sets playback speed (default 1).
      The cast is a complete terminal recording, so the read is redacted by
      default with the same list the issue-filing path uses: $HOME as ~,
      worktree paths as <worktree>, emails as <email>, bearer tokens,
      authToken values, sk- keys and long hex or base64 runs as <token>, and
      accessTier/email fields blanked. It prints `replay=redacted name=...
      file=...` and the stripped transcript; --text asks for that transcript
      explicitly. Without asciinema on PATH, --unredacted falls back to the
      raw transcript with a note.
      --unredacted
                  print the raw bytes for a local replay. This is never
                  implied by another flag: it warns on stderr, names itself
                  in the first output line and is the only way to reach the
                  raw player (a redacted player would rewrite the cast).
      --json      emit {name, at, event, duration, cast, lines} for tooling

  spawn-freebuff-agent gui --snapshot FILE [--watch N] [--no-gh] [--source S]
                              [--progressive]
      Write one self-contained HTML page from `sessions --json`: one card
      per session with done-versus-working visible at a glance and the model
      it was launched with, with its cost class, beside the hours reading.
      No server, no script, no external assets, so it opens from file://
      offline.
      --watch N   rewrite the file every N seconds (adds a meta refresh)
      --no-gh     do not ask gh for the PR
      --source S  @SOURCE_LIST@ for the STATE column (see status)
      --progressive
                  render the skeleton the phased page patches: every
                  phase-2/3 value is an empty element carrying
                  data-field="NAME:FIELD" on an <article data-name="NAME">,
                  and the read is `sessions --json-lines --phases 1`, so the
                  page paints without waiting for tmux or gh. Without the
                  flag the page is byte for byte the one above, still with no
                  script and default-src 'none'.

  spawn-freebuff-agent gui --serve [--port N] [--host H] [--token T] [--read-only]
                              [--allow-host NAME] [--ttyd [--interactive]]
                              [--refresh N] [--session-refresh N]
                              [--source S] [--send-max N]
      Serve the dashboard and JSON API from python3's standard library:
      GET / is the --snapshot page, GET /api/sessions is `sessions --json`
      verbatim and GET /api/session/<name>/pane is `status --json`.
      GET /live is the phased page: the same cards painted from the
      file-only `sessions --json-lines --phases 1` read, with the slow
      fields streamed in by GET /api/live and /live.js. It is the only
      route with a script (`script-src 'self'`); / and every snapshot keep
      no script and no script-src.
      GET /session/<name> is a read-only live view: one tmux capture-pane
      (55 lines by default, ?lines=N capped), escaped as text, with the
      worktree, branch and state in its header and the card's Stop / Stop
      (graceful) / Send forms. It never runs sessions, so it opens even
      while the dashboard is slow. POST
      /api/session/<name>/stop[?graceful=1], /api/session/<name>/send (JSON
      {"text": ...}) and /api/gc[?dry=1] run the matching CLI command and
      answer 202 with its key=value output. The served page carries Stop and
      gc forms that post to those routes; a form submission is
      cookie-authenticated, so it must carry the page nonce, passes an Origin
      check, and a successful stop answers 303 See Other to / (gc to the
      report). A live card also carries a collapsed Send form: the server
      requires its confirmation checkbox, refuses text longer than
      --send-max, answers 409 when the session is not live and 429 for a
      second send to the same session within 5 s, and logs the length only.
      Binds 127.0.0.1:7788 by default; a non-loopback host is refused unless
      --token is given. Without --token one is generated and printed once.
      Every POST needs the token even on loopback; --read-only answers them
      403. The page shows when its data was captured in UTC and how old it
      was at render, plus a Refresh link that reloads / through the cookie.
      --refresh N reloads the page itself every N seconds with a meta
      refresh (0, the default, is off; N below 5 is refused, because every
      reload shells out to sessions). Read-only still emits the tag: no form
      is there to lose text to a reload.
      --session-refresh N reloads GET /session/<name> every N seconds with
      a meta refresh (default 2; 0 is off; N below 1 is refused). One view
      render is one pane capture, so this is not the dashboard's 5 s floor. Only loopback Host names (and
      --host) are served; a foreign Host is 421, so a rebinding name gets
      nothing. --allow-host adds a name a proxy keeps, repeatable. No TLS:
      put a reverse proxy in front for LAN or Tailscale access.
      --ttyd          add a terminal link per session; GET /tty/<name> starts
                      one loopback ttyd of `tmux attach -t fb-<name>` on
                      demand and redirects to it. Read-only unless
                      --interactive, which adds ttyd's -W.
      --interactive   let the browser type into the agent; refused with
                      --read-only
      --source S      @SOURCE_LIST@, forwarded to sessions
                      and to the pane route's status, so the page and the
                      JSON API name the same source and the same loser
      --send-max N    longest text the Send form accepts (default 2000); a
                      longer POST is 413 and types nothing

  spawn-freebuff-agent attach NAME [-r|--read-only] [--detach-on-done]
                              [--timeout N] [--print]
      Attach to the tmux session (detach with Ctrl-b d). A session the tool
      reads as working is named on stderr first, because typing into a
      working agent corrupts its turn; the warning never enters the pane.
      --read-only   attach with tmux -r: the pane renders and every keystroke
                    is dropped, so watching cannot type into the agent
      --detach-on-done
                    detach the client when the run writes .agent-result or
                    the session is gone; the session and its worktree stay
      --timeout N   with --detach-on-done, detach and exit 2 after N seconds
                    (default: 0, never)
      --print       print the tmux argv it would run and exit; needs no
                    terminal, so a caller can compose its own invocation

  spawn-freebuff-agent tail NAME [--lines N] [--follow] [--interval N]
                              [--timeout N] [--until done]
      Print the pane without a terminal, so a script, a log file or a CI job
      can read a running agent. Without --follow it prints the last --lines
      lines and exits. --follow prints those once and then only the lines that
      changed; an unchanged pane prints nothing, and a one-line scroll prints
      one line rather than the whole pane. Output is plain pane text on
      stdout, so no TTY and no tmux client are needed. Exit 0 on a terminal
      state, 2 on timeout and 5 when the session is missing.
      --lines N     lines to print, and the window each poll compares
                    (default: 40)
      --follow      keep polling and print only what changed
      --interval N  seconds between polls (default: 1)
      --timeout N   give up after N seconds (default: 0, never)
      --until done  stop when .agent-result appears or the session is gone;
                    needs --follow

  spawn-freebuff-agent send NAME TEXT
  spawn-freebuff-agent send NAME -- TEXT
  spawn-freebuff-agent send NAME --file PATH|--stdin
                                 [--submit-timeout N] [--poll N]
                                 [--launch-gap N] [--json]
      Send a follow-up message to a running agent. `send NAME -- TEXT` passes
      text that starts with a dash; --file and --stdin carry a long or
      multi-line instruction, typed literally and submitted with one Enter.
      The Enter is not proof: send prints
      `send=fb-NAME sent=yes|no proof=... elapsed=...s`, with reason=no-turn
      when the composer never cleared or no turn began (nothing is retyped and
      the pane is left for inspection). A pane already mid-turn queues the
      text: that is sent=yes proof=queued queued=yes, not a failure. A queued
      text then gets the bounded policy: it waits --queue-wait seconds, leaves
      the model for a clean zero-hour one, and re-sends the text, or prints
      queue=exhausted after 2 switches and sends nothing more. A pane on the
      concurrent-session, hours or released-session overlay is refused
      instead of typed into; a released pane is refused with reason=released
      and the hint that names --retry-released. `send --new ...` is an
      alias for reuse. --json emits name, sent, proof, queued, reason and
      chars.
      --file PATH         read the text from PATH instead of the argument
      --stdin             read the text from standard input (one message)
      --submit-timeout N  seconds after the Enter to see the text accepted
                          (default: 20)
      --poll N            seconds between submission checks (default: 0.5)
      --queue-wait N      seconds a queued text waits before the model is
                          changed (default: 120; 0 switches at once). The
                          queue's ETA on the first sighting short-circuits
                          it, and at most 2 switches are spent per session.
      --force             send even though a vendor strike is recorded for
                          today: the day's gate, before any key is typed
      --launch-gap N      refuse a send that lands within N seconds of the
                          last proven launch, as start does (default: 600; 0
                          disables the spacing) (#401)
      --json              emit one JSON object instead of the key=value line

  spawn-freebuff-agent send NAME --model TARGET TEXT
                                 [--submit-timeout N] [--poll N]
                                 [--queue-wait N]
      Leave a turn parked in the vendor's capacity queue (#267) instead of
      queueing TEXT behind it: Escape to abandon the parked turn, /model, the
      same verified picker walk `start --model` uses, then TEXT. Nothing is
      reconstructed from scrollback, TEXT is the caller's. A target that is
      the model already in the footer, a draft Escape did not clear (typing
      would append to it), a picker that never opens, a name it cannot resolve
      or a `Paid plan` entry stops the transition with one line,
      `queue=left session=... from=... to=... steps=... switched=... sent=...`,
      and sends no further keys. The re-send keeps the plain send's proof: the
      line ends proof=turn-began, or the bounded policy continues when the
      new model queues too (--queue-wait, at most 2 switches per session,
      then queue=exhausted and exit 2). Exit 1 means the transition stopped
      and the pane is left for inspection.

  spawn-freebuff-agent send NAME --resume TEXT [--new-hour] [--assume-hour]
                                               [--max-sessions N]
      Follow up a finished run: relaunch the session in its existing worktree
      and branch and type TEXT as the first message, with the same readiness
      and submission proofs a launch has. The generation is bumped and the
      previous .agent-result archived, as reuse does. It prints
      send=fb-NAME resumed=yes generation=N sent=yes proof=turn-began
      A live session is not resumed (use a plain send); it prints
      resumed=no and stops. The hour is guarded as resume: an expired window
      needs --new-hour and an unknown one needs --assume-hour.

  spawn-freebuff-agent reuse NAME [--issue N] [--prompt TEXT]
                                 [--allow-issue-change] [--new-hour]
                                 [--assume-hour] [--submit-timeout N]
                                 [--poll N] [--queue-wait N]
                                 [--max-sessions N] [--launch-gap N]
                                 [--no-gh] [--json]
      Send `/new <brief>` into a live session so the next task uses the paid
      hour the session already bought, without a new worktree, branch or
      admission. It refuses a working or unknown pane (that is send's job),
      the concurrent-session, hours or released-session overlay, and a
      different issue without --allow-issue-change. The previous .agent-result
      is archived as .agent-result.<generation>, .task.md gets generation=N,
      and the brief names the generation so a second reuse is not a duplicate.
      The hour is guarded: an expired window needs --new-hour (a new admission
      and a new charge), and an unknown one needs --assume-hour, so a reuse
      never spends an hour silently. It prints
      `reuse=fb-NAME generation=N issue=N hour=active|expired|unknown
      sent=yes|no reason=...`; a swallowed Enter is sent=no, never retyped,
      and the pane is left for inspection. --json emits name, generation,
      issue, hour, sent, reason and previous_result.
      --issue N           the issue the new brief names (default: the one
                          the worktree was launched for)
      --prompt TEXT       send this text instead of the default brief
      --allow-issue-change
                          reuse the worktree for a different issue; the
                          branch name stays the first issue's
      --new-hour          allow a reuse after the paid hour expired, which
                          is a new admission and a new charge
      --assume-hour       allow a reuse when no paid-hour window is known,
                          treating the hour as open
      --force             reuse even though a vendor strike is recorded for
                          today: the day's gate, before any key is typed
      --launch-gap N      refuse a reuse that lands within N seconds of the
                          last proven launch, as start does (default: 600; 0
                          disables the spacing) (#401)
      --submit-timeout N  seconds after the Enter to see the turn begin or
                          the chat title change (default: 20)
      --poll N            seconds between submission checks (default: 0.5)
      --queue-wait N      apply the queue policy to a /new that lands in the
                          capacity queue, like send (default: 120)
      --max-sessions N    jitter the send when N > 1, like start
      --no-gh             do not move the issue's status:* label back
      --json              emit one JSON object instead of the key=value line

  spawn-freebuff-agent watch NAME [--idle-seconds N] [--poll N] [--timeout N]
                              [--queue-wait N]
                              [--retry-released [--max-retries N]]
      Report working/released/idle/done/blocked/failed/refused/unknown/missing
      transitions. Exits 0 when the agent is done or the pane has been idle
      past the window, 1 when watching stopped, 2 when the session is gone,
      3 when the agent reported blocked, 4 when it reported failed and 5 when
      the result says done but its checks=fail, because a done CI disagrees
      with is a look, not a finish. A checks=pending result is never pass, so
      the watch keeps polling rather than calling the run over. A stop
      is not a failure: the last line names the state the pane was in and a
      `verdict=timeout` (--timeout expired) or `verdict=exhausted` (the
      released-retry budget was spent), so a retry that worked is never
      reported as a timeout. A poll already running finishes before an
      expired --timeout is honoured, so a short budget never reports a state
      no scan saw; the same line carries `polls=` and the last evidence
      block's `rule=` and `window_lines=`. Never stops anything. A capacity queue gets one bounded attempt per run: wait
      --queue-wait seconds, change the model, or print queue=exhausted; the
      ledger's 2-switch budget is shared with send and start, so a watcher
      cannot loop on a queue.
      --queue-wait N
                  seconds a queue waits before the model is changed
                  (default: 120; 0 switches at once)
      --retry-released
                  when a poll sees the released-session overlay (its
                  `This session was released` / `Enter: retry` pair), send
                  one Enter and prove the pane left the frame and a turn
                  began. Each attempt is logged as `released=yes retry=N/M`
                  and its outcome as `retried=yes|no`; an exhausted set is
                  `retried=no reason=exhausted` with `sent=no`. The hours and
                  concurrent-session overlays are refusals and are never
                  typed into. Off by default.
      --max-retries N
                  attempts for --retry-released (default: 2); needs
                  --retry-released

      Its state follow is superseded by `wait`, which reports every named
      session at once and never calls a resting pane finished. watch keeps
      its idle window and its exit codes for existing callers, and stays the
      command for --retry-released.

  spawn-freebuff-agent wait NAME [NAME...] [--timeout N] [--interval N]
                                [--any] [--all] [--json] [--quiet] [--verbose]
      Block until the named sessions are over: their .agent-result says done,
      blocked or failed, or the session is missing. A resting prompt with no
      result file is an agent between turns, so idle is never a finish. Needs
      no tty, no tmux client and no dependency; with no tmux server at all
      every name is missing at once. Observation only: it creates, sends to
      and stops nothing, and writes no evidence.
      On exit it prints one line per session,
      `name=... state=... elapsed=...s result=...`, where result is what
      .agent-result says (done, blocked or failed, `-` when there is none); nothing is printed per poll
      unless --verbose, so a wait in a log is the answer, not a heartbeat.
      Exit: 0 every session done, 3 any blocked, 4 any failed, 5 any missing,
      2 timeout, 1 usage or argument error. With --all the most severe
      outcome wins (failed, then blocked, then missing); with --any the code
      is the state that ended the wait.
      --timeout N   bound the whole wait, not each session (default: 0, no
                    bound)
      --interval N  seconds between polls (default: 5). A single NAME blocks
                    on the tmux channel a reap signals (`fb-done-NAME`), so the
                    interval is the upper bound on the latency, not the
                    latency; without `timeout` on the platform, or with
                    several names, it polls at the interval as before
      --any         return on the first session that is over
      --all         wait for every session (the default)
      --json        one object with outcome, waited_seconds and a sessions
                    array of the rows, each with waited_seconds and the
                    outcome it ended on (null while it has not ended)
      --quiet       print nothing when the wait ends successfully
      --verbose     print each session's line on every poll

  spawn-freebuff-agent autostop NAME [--idle-seconds N] [--poll N] [--timeout N]
                                      [--keep-warm]
      Watch, then stop fb-<name> and record the run evidence. This is what
      start --auto-stop runs detached. A done, blocked or failed result stops
      the session, and so does a done with checks=fail (exit 5): the run is
      over, the checks need a look. The exit status is watch's (0, 3, 4 or 5).
      --keep-warm leaves a finished session alive until its paid hour ends,
      then stops it. Without it the session is stopped as soon as the run is
      over. The hold starts even for a session launched without the flag.

  spawn-freebuff-agent notify NAME
      Report the next turn end from the client's per-chat log.jsonl: a
      turn end is an earlier signal than .agent-result, not a replacement for
      it. Each call reads from a cursor in the worktree and advances it, so a
      turn fires once; the first call arms the cursor at the end of the log
      and reports nothing, so history is not replayed. A complete start/end
      pair prints event=turn-end with turn_state=finished|failed and
      turn_outcome=lastMessage|error; otherwise event=none with a reason.
      Missing chat directory or log.jsonl prints reason=no-turn-log and
      exits 2. It never sends, stops or waits.

  spawn-freebuff-agent monitor [--interval N] [--once] [--stuck-after N]
                               [--json] [--ledger PATH] [--ledger-max-bytes N]
                               [--fail-on unknown] [--file-issues]
                               [--max-issues N] [--dry-run] [--ignore-fp FP]
      Follow every live fb-* session and record what changes, not what is
      steady. Each session is classified once per scan with the same state
      function status uses, and every transition appends one line to
      .state-monitor.jsonl in the repository root:
      {ts,name,state,prev,rule,fingerprint,stuck_seconds}, mode 0600. A
      fingerprint is the window hash behind the verdict, or the state and
      rule when a file gave it, so two scans can say whether the same pane
      produced the same state. Prints one line per transition
      (`ts=… name=… state=… prev=… rule=…`) and nothing while a session holds
      its state; a read-only monitor, it never sends, stops or waits.
      --interval N        seconds between scans (default: 10)
      --once              one scan and exit, for cron or a test; never sleeps
      --stuck-after N     flag a non-terminal state held longer than N
                          seconds (default: 1800). The flag is recorded in
                          the ledger and reported once per run of that state
      --json              one JSON object per reported line, with the ledger
                          fields and `flag` when it reports stuck or flapping
      --ledger PATH       ledger file (default: .state-monitor.jsonl in the
                          repository root)
      --ledger-max-bytes N
                          rotate the ledger to PATH.1 at N bytes (default:
                          1048576)
      --fail-on unknown   exit 3 when any live session is unclassified, for
                          CI; without it the exit status is 0
      --file-issues       open one GitHub issue per distinct unclassified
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
      --max-issues N      file at most N issues per run, with --file-issues
                          (default: 1)
      --dry-run           print the title and body --file-issues would send,
                          and file and record nothing
      --ignore-fp FP      record FP in .state-monitor-ignore and never file
                          it, so a known benign chrome is silenced without
                          touching code
      Flapping is more than three transitions within ten minutes, reported
      once when the fourth arrives: a bound, not a count of polls.

  spawn-freebuff-agent stop NAME [--graceful [--wait N]]
  spawn-freebuff-agent stop --pr-merged
      Kill the tmux session; the worktree and branch are left in place.
      --graceful sends Escape, waits up to N seconds (default: 20) for the turn
      to end, then stops, recording the pane state. It refuses to kill a
      session that is still working when the wait expires.
      --pr-merged stops every live session whose PR has merged and leaves a
      session with an open or closed-unmerged PR alone, so a finished run
      cannot keep spending the rest of its paid hour. The PR's state is read
      from gh; a branch with no PR at all is merged when its tip already sits
      in origin/<base> and has moved past its worktree's creation point. It
      prints one `stop name=... reason=pr-merged` or
      `skip name=... reason=pr-...` line per live session and a
      `stopped=N kept=N` total, and takes no NAME.

  spawn-freebuff-agent finish NAME [--issue N] [--area A] [--no-merge]
                                  [--no-build] [--dry-run] [--json]
      Finish a worktree whose agent turn ended, without a vendor session and
      without spending a paid hour: commit whatever is staged or dirty (the
      subject comes from the brief's issue and title, with ` (#issue)`, and
      the body only says why the commit exists), merge the base ref, rebuild
      the artifact with `./build.sh` and `./build.sh --check`, run the area
      the branch touched, then push the branch and open the PR. It refuses a
      live session (use send or stop first), a clean worktree with no commits
      of its own (`finish: nothing to finish`), an open PR for the branch
      (`pr=N url=...`), a missing gh or remote, and an issue it cannot name.
      A merge conflict stops with `finish=no reason=conflict files=...` and
      leaves the conflict in place: it never picks a side with -X ours or
      -X theirs. A failing area opens no PR and prints its FAIL lines. The
      count and the area are attached to the PR body, and a successful run
      writes .agent-result with state=done, so status reads the PR. Prints
      `finish=pr url=... checks=N pr=N` (or `finish=no reason=...`).
      --issue N     the issue the commit and PR name (default: the brief's)
      --area A      run test/A.sh instead of the areas the branch touched
      --no-merge    skip the merge of the base ref
      --no-build    skip the rebuild and its --check
      --dry-run     print the five steps, with the composed commit subject,
                    and change nothing
      --json        emit one JSON object instead of the key=value line

  spawn-freebuff-agent rebase NAME [--base REF] [--no-build] [--json]
      Replay a worktree's branch onto its base, without a vendor session: the
      base is `origin/REF` when it resolves (else REF), defaulting to the one
      the brief names, else main. The generated artifact is dropped when it
      is the only dirty path, because a rebuild is not work and `git rebase`
      refuses over it; what is left dirty is named with
      `reason=dirty files=...`. A replay that conflicts stops with
      `rebase=no reason=conflict files=...` and is left in place: resolve the
      files, git add them, and run it again to continue. After a clean replay
      it runs `./build.sh` and `./build.sh --check`, commits a changed
      artifact as `chore: rebuild the artifact (#N)`, and prints
      `rebase=ok name=... branch=... base=... commit=... build=ok`.
      --base REF    the ref to replay onto (default: the brief's base, main)
      --no-build    skip the rebuild and its --check
      --json        emit one JSON object instead of the key=value line

  spawn-freebuff-agent land NAME [--wait SECONDS] [--base REF] [--json]
      Land a green PR without the seven hand steps: stop NAME when its session
      is still live, rebase onto the base, push the branch, wait for the PR's
      checks, ready it when it is a draft, squash-merge it with the
      `type: sentence (#issue) (#PR)` subject, fast-forward the root checkout
      and run ./build.sh there, then close the issue with `gh issue close`
      (a squash subject does not close anything). The PR is found from the
      worktree's branch, so a wrong number cannot merge someone else's work.
            Prints `land=merged pr=338 commit=3f95c94 issue=334 build=ok`, or
      `land=no` with a reason (`no-pr`, `draft`, `behind`, `not-green`,
      `checks-failed`, `checks-pending`, `conflict`, `push`, `merge`) and
      `pr=N`. A failure after the merge is `land=partial` with the step that
      is left (`root`, `build` or `close`), because a merge cannot be undone.
      --wait SECONDS  how long to wait for pending checks (default: 1800)
      --base REF      the ref to replay onto (default: the brief's base, main)
      --json          emit one JSON object instead of the key=value line

  spawn-freebuff-agent pool add [--slots N] [--base REF] [--issue N]
                                [--name SLOT] [--dry-run] [--json]
      Create N long-lived slot worktrees at .worktrees/slot-1..N, detached at
      --base, ready to hand a task to. A slot is the one live session whose
      checkout swaps between tasks, so its cwd never changes. With --issue,
      the first slot is assigned immediately. Slots are cheap: no session is
      launched until a slot is assigned. Prints `slot=<name> worktree=<path>
      created=yes|no` per slot and `slots=N`.
      --slots N   number of slots (default: 1)
      --base REF  ref a new slot is detached at (default: main)
      --issue N   assign this issue to the first slot after creating it
      --name SLOT name the one slot instead of slot-1 (needs --slots 1)
      --dry-run   print what would be created; create nothing
      --json      emit one array of {slot, worktree, created}

  spawn-freebuff-agent pool assign SLOT --issue N [--branch B] [--base REF]
                                         [--name TASK] [--seal=MODE]
                                         [--prompt TEXT] [--submit-timeout N]
                                         [--poll N] [--max-sessions N]
                                         [--launch-gap N]
                                         [--no-gh] [--dry-run] [--json]
      Give SLOT the next task without moving its live TUI: finish-gate the
      pane (a working slot or an overlay is refused, no key is typed), seal
      the old task (clean, or --seal), snapshot its evidence, check the new
      branch out in the same directory, add the old branch as a review
      worktree at .worktrees/<old-task> with the old .task.md/.agent-result,
      write the new brief, and send `/new <brief>` to the still-live pane.
      If the slot is stopped, the TUI is relaunched in the same directory
      first, and the first brief is sent without a /new prefix. Nothing is
      deleted: the slot is reused and the review worktree is the old task's
      worktree, exactly as a normal run would have left it.
      --seal=MODE refuse (default) when the slot is dirty and name the files;
                  commit records `wip: <task> (sealed for slot reuse)` on the
                  old branch; stash keeps the work in a labelled stash
      --force     assign even though a vendor strike is recorded for today.
                  The gate is the account's day, not this slot, so the first
                  refusal stops a batch instead of taking the next slot
      --launch-gap N
                  refuse an assignment that lands within N seconds of the
                  last proven launch, as start does (default: 600; 0 disables
                  the spacing) (#401)
      --branch B  branch for the new task (default: issue/N)
      --name T    task/review name (default: issue-N)
      --base REF  ref a new branch is cut from (default: main)
      --prompt TEXT  send this text instead of the default brief
      --no-gh     do not move the issue label or write .supervisor-gh
      --dry-run   print the plan; change nothing and type nothing
      --json      one JSON object instead of the key=value line
      A same-issue re-assign of the branch the slot already has bumps the
      generation in place instead of making a second review worktree.

  spawn-freebuff-agent pool status [--json]
      List every slot with the task it currently holds, its branch,
      generation, live state, whether the TUI is running, its warm hold and
      the paid-hour state. A stopped slot is still listed: its worktree is
      kept for the next assign.

  spawn-freebuff-agent gc [--idle-hours N] [--prune-worktrees] [--dry-run]
                          [--keep-warm]
      Stop finished sessions, sessions idle past N hours (default: 12),
      sessions stuck on the concurrent-session overlay, and fb-* sessions
      whose worktree no longer exists. Busy and approval panes are skipped.
      --keep-warm skips a finished session marked warm while its paid hour is
      still open (it prints `skip ... reason=warm`), and stops one whose hour
      has expired. Without it a warm session is stopped like any other
      finished one.
      --prune-worktrees also prints the git worktree remove / git branch -d
      command for each stopped session except a refused one; it never runs
      the command. Worktrees and branches are never removed. --all is still
      accepted, but a worktree-less session is stopped by plain gc now.

  spawn-freebuff-agent completion bash|zsh|fish [--command PATH]
      Print a self-contained completion script for one shell, all three from
      the same table: the command words, each command's flags with the kind of
      value they take, the NAME a command takes and the values a kind offers.
      Tab at the command position lists the commands and the global --root;
      after a command it lists that command's flags, never another command's,
      and add|assign|status after pool. A value-taking flag offers its own
      values (the source, format, record, seal, until, fail-on and phases
      lists); any other value, and a flag already used, falls back to file
      completion or no list. A `--` ends the flags. It needs no repository and
      no Freebuff install, and it answers before the git lookup like --help.
      bash and zsh match the word as typed, so each script registers
      spawn-freebuff-agent, ./spawn-freebuff-agent and the absolute path this
      file was run from. Source it once:
        source <(./spawn-freebuff-agent completion bash)   # ~/.bashrc
        source <(./spawn-freebuff-agent completion zsh)    # ~/.zshrc, after compinit
      fish matches a command by its name, so one registration covers a path
      invocation; write the script to its completions directory:
        ./spawn-freebuff-agent completion fish > \
            ~/.config/fish/completions/spawn-freebuff-agent.fish
      --command PATH  also register another invocation's word, for a wrapper
                      or a copy installed under a different name; repeat it
                      for more than one

Environment:
  FREEBUFF_CONFIG_DIR the Freebuff config root (default:
                      ${XDG_CONFIG_HOME:-$HOME/.config}/manicode); export and
                      the turn log read the chat store below it
  FREEBUFF_BIN        freebuff executable (default: freebuff on PATH)
  FREEBUFF_TMUX       tmux executable (default: tmux on PATH, then nix-shell)
  FREEBUFF_STTY       stty executable for the raw-mode check (default: stty on
                      PATH); point it at GNU stty if the PATH one has no -F
  FREEBUFF_START_JITTER  upper bound in seconds for the random delay before a
                         send when --max-sessions allows several, and before
                         a launch that races another client's boot (default:
                         2N; 0 disables both waits)
  FREEBUFF_TTYD       ttyd executable for gui --ttyd (default: ttyd on PATH)
  FREEBUFF_CONCORD    Concord CLI for --claims and the claims command
                      (default: concord on PATH; absent means skip)
  FREEBUFF_WAKE_LOCK  1 acquires the Termux wake lock for every start, like
                      --wake-lock
  FREEBUFF_SUPERVISOR_ROOT  repository root override (tests)
  GH_BIN              gh executable (default: gh on PATH)

Notes:
  - The TUI needs a 180x55 pane. Smaller panes stay in canonical mode and
    silently ignore the prompt; this tool waits for -icanon before sending,
    re-checking every --ready-poll seconds for up to --ready-timeout.
  - A worktree that carries .agents/ (or an mcp.json) makes Freebuff print
    `Load and run these? [y/N]` before the TUI mounts. start stops at once,
    types nothing and names the directory: answer `y` once in an interactive
    launch there to record the trust, or rerun start with --trust-agents.
  - A wait that gives up names the timeout it used, prints the last pane
    lines and records the elapsed seconds, those pane lines and the last
    stty -a reading in .supervisor.log, so a slow cold launch is
    distinguishable from a hung TUI. A resting prompt on a tty that stayed
    canonical is ready=timeout reason=canonical-drawn, printed with
    retry=safe: the pane is drawn, so a larger --ready-timeout cannot help.
  - --model drives the client's own /model picker. There is no client flag,
    environment override or per-worktree setting for the model, so start
    types /model, moves the `›` marker with the arrow keys the frame prints,
    and presses Enter only once that marker sits on the chosen name. The
    footer must then name the model, or the launch fails with no brief sent
    and the session stopped. The switch writes freebuffModelKey in the one
    settings.json every launch shares, so start snapshots the key it found,
    switches under a lock in that config dir, and writes the snapshot back
    once the brief is submitted — and on every later failure, so a launch
    that never sent leaves the key as it found it. A config whose key cannot
    be read is not switched at all, and a restore that fails is recorded as
    model_key=restore-failed in .supervisor.log instead of passing silently.
    The choice and its cost class are recorded in .supervisor.log, and status,
    sessions and the GUI card report them.
  - A ready pane can still swallow the Enter. After typing, start waits for
    the input line to clear and for the turn to begin (or the chat title to
    change) and prints sent=yes with the signal that proved it. A send that
    never proves submission prints sent=no with the pane, stops the session
    and exits non-zero; the brief is not retyped.
  - A follow-up is gated the same way. send types the text as one message,
    presses Enter once and prints `send=fb-NAME sent=yes proof=... elapsed=...s`;
    a swallowed Enter is sent=no reason=no-turn with the pane, never retyped
    and never stopped. A pane that is already mid-turn queues the text and
    says queued=yes instead of failing, because that turn is the agent's own.
  - A running agent runs shell commands with its normal approvals. Do not
    attach and type while it is working.
  - Every hours=N/M observation is appended to .supervisor-hours, one line
    per read, so status and sessions can still show the last account usage
    after the session that showed it is gone. A ledger reading is always
    labelled with its age; a number without an age came from this run.
  - The paid hour behind reuse starts at the session's first message, not at
    start. Once the brief is proven submitted, start records the window in
    .worktrees/<name>/.supervisor-hour (started_at, ends_at). status and
    sessions prefer the account API's admittedAt/expiresAt for a live
    session; when the two disagree by more than a minute both are reported
    (hour_disagree=yes in the human view, the local object and disagree in
    JSON) rather than one being corrected. A session the tool did not start,
    or one whose first send was not proven, is unknown; the account balance
    and the process start are never used to guess the boundary.
  - --keep-warm marks the worktree in .supervisor-warm and leaves the
    finished session alive; the hour window is the boundary, not a timer in
    the tool. `start --evict-warm` frees a slot at the --max-sessions limit
    only from warm sessions, expired first and then the one with the least
    remaining time; it never evicts a working session. `gc --keep-warm` is
    the other reaper. Stopping a session (gc, stop, autostop) removes the
    marker, because the slot it held is gone.
  - A brief is hashed into .supervisor-briefs.jsonl (last 20 kept) before it
    is typed; a repeat inside that window is a hard error and sends nothing,
    because Freebuff treats a repeated message as scripted use and counts a
    strike against the account. A brief the vendor refused is marked in the
    same ledger, kept past the window and never sent again.
  - A capacity queue (the `is busy — you're #N in the queue` line) is not a
    turn, so start, send, reuse and watch apply one bounded policy: wait
    --queue-wait seconds without pressing a key, then leave the model for a
    clean zero-hour entry and re-send the held text (watch has none, so the
    switch is the action). The queue's own ETA short-circuits the first
    wait. At most 2 switches per session, counted in
    .supervisor-transitions.jsonl; after that the actor prints
    `queue=exhausted model=<name> position=<N> waited=<Ns> switches=2`,
    types nothing more, and start/send keep the parked message rather than
    losing it. Models seen queueing are remembered for the day in
    .supervisor-models (one file with the observed-cost set), which makes
    `models --free` mark `queue=queued` and a launch without --model prefer
    a clean zero-hour entry.
  - Before a launch creates anything, start asks the account API for the
    remaining hours (the reader behind hours --source account) and refuses an
    empty budget as refused=hours with the reset time, without spending a
    worktree or a session slot. Only a definitive zero refuses, --model skips
    the check because a free model spends no hours, and an absent token, an
    absent curl or a server that does not answer never blocks a launch.
  - A refusal (the concurrent-session or hours overlay, or the vendor's
    anti-automation answer in the turn text) is recorded in
    .worktrees/<name>/.refusal and .supervisor.log. start prints refused=yes,
    or refused=hours with hours=N/M when the panel shows the account's usage,
    plus a hint naming the next step, and exits non-zero; an overlay gets no
    keys at all, and status keeps refused until stop clears it.
  - --wake-lock runs termux-wake-lock once, after the preflight and before
    tmux new-session, and records wake_lock=acquired|unavailable|failed in
    .supervisor.log. It is never fatal: without the binary the run starts
    unprotected and says so. The tool never releases the lock, because it is
    service-scoped: stop on one session would unlock every session and the
    GUI. It dies with the Termux app, keeps the CPU awake while held and costs
    battery; release it yourself with termux-wake-unlock. status and sessions
    report the value recorded at start, not a claim that it is still held.
  - Completion is either the agent's .agent-result file (stock brief) or an
    idle pane after the window; the pane heuristic is tied to the TUI. The
    stock brief's result also records the PR's check verdict
    (checks=pass|fail|pending, plus checks_job when one failed), so a done
    with a red check is a row that needs a look, not a finished run (#320). An
    idle stop that leaves uncommitted work and no result file is `stalled`,
    and resume is what finishes it in place.
  - `finish` merges the base ref it finds (origin/main, else main) and never
    fetches, so run git fetch first when the branch should include newer
    commits. A rebuild that changes the artifact is committed as
    `chore: rebuild the artifact (#N)`, and a merge conflict is left in the
    tree for a reviewer rather than resolved by picking a side.
  - The tool never deletes a worktree or branch. Use git worktree remove and
    git branch -D explicitly when the PR is done.
USAGE
}

die() {
    printf 'spawn-freebuff-agent: %s\n' "$*" >&2
    exit 1
}

note() {
    printf '%s\n' "$*"
}

is_num() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

is_duration() {
    # is_duration VALUE -> 0 for a positive number of seconds. Decimals are
    # allowed because --ready-poll defaults to 0.5 and sleep accepts fractions
    # on every target; zero is refused so a poll cannot busy-loop.
    case "${1:-}" in
        ''|*[!0-9.]*|*.*.*) return 1 ;;
        *[1-9]*) return 0 ;;
        *) return 1 ;;
    esac
}

valid_name() {
    case "${1:-}" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
        *) return 0 ;;
    esac
}

source_arg() {
    # source_arg CMD VALUE -> 0 when VALUE is one of SOURCE_VALUES, else die
    # naming CMD. status, sessions and gui share this one list and message.
    local cmd=${1:-} value=${2:-} v
    for v in $SOURCE_VALUES; do
        if [ "$value" = "$v" ]; then
            return 0
        fi
    done
    die "$cmd: --source must be $SOURCE_LIST"
}

