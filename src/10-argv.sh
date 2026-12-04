# ---- argv and usage ----
# The defaults every subcommand shares, and the predicates that validate an
# argument before anything is created. The manual is src/12-help.sh (#407);
# this part keeps the values its @SOURCE@ tokens are rendered from.
COLS=180
ROWS=55
PROMPT='Read the file .task.md in this directory and execute it autonomously. Do not commit .task.md, .agent-result or local.properties. Follow the PR instructions in it exactly. Do not ask questions; if blocked, open a draft PR and explain.'
RESULT_FILE='.agent-result'
# The stalled probe's cache (#528): phase 3 asks `git status` in a stopped
# worktree to tell an idle stop that left work inside (`stalled`) from one that
# left nothing (`stopped`), and one such call measured 16 s on the phone mount
# this tree lives on. A stopped run's tree cannot move again without appending
# to its log — a `resume=yes`, or the next stop line — so the answer is kept
# beside the stop line it was read for in the repository root and reused while
# that line is still the last one. It holds run evidence, not a source:
# deleting it costs the next listing the probes it would have asked anyway.
STALLED_CACHE='.supervisor-stalled'
# Concord writes this export under the worktree's own .concord/ when an agent
# uses its work-state tools. status can read it instead of the pane (#68).
CONCORD_FILE='.concord/WORK_STATE.json'
# The event log the work-state tools append to, one flat JSON object per line,
# under the worktree's own .concord/ beside that export. notify reads a
# `handoff` line from it as a turn end (#70).
CONCORD_EVENTS='.concord/events.jsonl'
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
# A cast that reaches the cap rotates into another part instead of stopping
# (#538), so the cap is per part. This bounds the part count: a writer that
# kept going would fill the mount a phone has, and past it a part gets the
# truncation marker again.
RECORD_MAX_PARTS=64
RECORD_MAX_BYTES=8388608
# One event carries at most this many bytes. json_str's chained ${s//...}
# substitutions are quadratic in the string's length, and a full-screen TUI
# repaint arrives as one newline-free chunk: 8 KiB keeps one event's escape at
# ~15 ms, where a 348 KiB chunk cost 110 s (#596).
RECORD_EVENT_MAX=8192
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
# The refusal vocabulary is not spelled here. `src/15-model.sh` is the one
# table of the vendor's states and refusal sentences (#482), and the REFUSED_RE
# every reader greps is derived from its rows, so a sentence nobody modelled is
# a named `unknown` reason rather than a phrase added to this line.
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
# The daemon writes its pid here when it takes the machine (#552). A live one
# means supd owns every session, so the CLI refuses to start, resume or stop
# behind it instead of creating a pane the daemon cannot see (#585).
SUPD_PID_FILE='.supd.pid'
# Launching issue after issue in seconds is the shape an automated-use
# detector reads as a script, so the time of the last *proven* launch is
# recorded in the root beside the strike ledger and the next launch reads it
# (#401). The spacing is a precaution and no threshold was measured: three
# launches 172 s apart were all accepted on 2026-12-03, while the one refusal
# on record came 26 minutes after the launch before it (#533).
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
# A steer typed into a turn already in flight is accepted by the transport and
# not by the agent (#537): `send` answers proof=queued, and a turn that outlives
# the session's hour takes the text with it. The record a queued send leaves
# beside the worktree is run evidence, so stop, watch and resume can say what
# became of the steer, and `resume --resend` has the text to type again:
#   session=fb-X hash=... chars=N ts=<epoch> state=pending|lost text=<first words>
# The text itself is QUEUED_TEXT_FILE beside it, verbatim: a key=value record
# cannot carry a multi-line instruction unchanged, and a re-send has to be the
# same bytes. QUEUED_WORDS is how much of its first line the record keeps as
# the line a person reads and the pane is searched for.
QUEUED_FILE='.supervisor-queued'
QUEUED_TEXT_FILE='.supervisor-queued.text'
QUEUED_WORDS=40
# Set by queued_read and queued_settle: the record's fields and what became of
# the steer (pending, delivered or lost; empty when there is no record).
QUEUED_VERDICT=''
QUEUED_STATE=''
QUEUED_TEXT=''
QUEUED_MARKER=''
QUEUED_SESSION=''
QUEUED_TS=''
QUEUED_CHARS=''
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
# The answer itself (#485): account_models keeps the body it read, so a probe
# that drifts can file the vendor's own words verbatim instead of only the
# word it parsed out of them.
ACCOUNT_BODY=''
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

die() {
    # A failed `start --json` still owes its caller the one object (#493):
    # the launch's note fields are already collected, so its verdict is
    # printed before the sentence a person reads. The flag is cleared first,
    # so a failure inside the verdict cannot print a second object.
    if [ "${LAUNCH_JSON:-0}" = 1 ]; then
        LAUNCH_JSON=0
        launch_json_verdict refused || true
    fi
    printf 'spawn-freebuff-agent: %s\n' "$*" >&2
    exit 1
}

require_name() {
    # require_name COMMAND -> the NAME a by-name read needs, refusing with the
    # one command that prints the names. A caller who lost the name wants the
    # list, not the manual, and the message should say where it is (#454).
    die "$1: NAME is required (try: spawn-freebuff-agent sessions)"
}

note() {
    # note LINE -> one line on stdout, or one collected field when a launch is
    # answering `--json` (#493): the verdict `start` prints is built from
    # these lines, so a launch that fails while it waits still answers.
    if [ "${LAUNCH_JSON:-0}" = 1 ]; then
        LAUNCH_NOTES+="$*"$'\n'
        return 0
    fi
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

