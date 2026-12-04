#!/usr/bin/env bash
# Area: the brief ledger (#48) and the refusal vocabulary and state (#47).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# ---- brief ledger: never the same text twice (#48) ----

# Reach the real send path: the lib's stub freebuff and fake stty report raw
# mode, and this area only needs a clean ledger and a ready pane.
PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
rm -f "$REPO/.supervisor-briefs.jsonl"
rm -f "$FAKE_DIR/ready_after" "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear
: >"$FAKE_DIR/sent"

sent_text() {
    # sent_text NAME -> the literal text argument of the last send
    grep -F -- '-l' "$FAKE_DIR/sent" | grep -F -- "fb-$1" | tail -n 1
}

if launch_brief test-brief-a 1002 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
sent_a=$(sent_text test-brief-a)
check contains "$sent_a" 'Session test-brief-a'
check contains "$sent_a" "worktree $REPO/.worktrees/test-brief-a"
check contains "$sent_a" 'Issue #1002'
check contains "$(cat "$REPO/.supervisor-briefs.jsonl")" '"name": "test-brief-a"'
check grep -qxF '.supervisor-briefs.jsonl' "$REPO/.git/info/exclude"

if launch_brief test-brief-b 1003 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
sent_b=$(sent_text test-brief-b)
check contains "$sent_b" 'Issue #1003'
check test "$sent_a" != "$sent_b"
# GitHub creates no run for some fresh heads (#543), so the brief names the
# one re-push and the way to finish without a green run: the fix is the text
# an agent follows, not the agent noticing the silence itself.
check contains "$(cat "$REPO/.worktrees/test-brief-b/.task.md")" \
    'git commit --allow-empty -m "ci: trigger"'
check contains "$(cat "$REPO/.worktrees/test-brief-b/.task.md")" 'gh pr comment'
check contains "$(cat "$REPO/.worktrees/test-brief-b/.task.md")" \
    'ci=none head=<sha>'
check contains "$(cat "$REPO/.worktrees/test-brief-b/.task.md")" 'checks=none'
check test "$(grep -c . "$REPO/.supervisor-briefs.jsonl" || true)" = 2

# start --auto-stop persists the watcher pid in the log watcher_state reads,
# so sessions shows pid:N while it lives and dead once it is killed.
if launch_brief test-auto-pid 1009 --auto-stop --idle-seconds 3600 --poll 60 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
AUTO_WT="$REPO/.worktrees/test-auto-pid"
check grep -qE '^autostop=pid:[0-9]+$' "$AUTO_WT/.supervisor.log"
auto_pid=$(sed -n 's/^autostop=pid:\([0-9]*\)$/\1/p' \
    "$AUTO_WT/.supervisor.log" | tail -n 1)
check test -n "$auto_pid"
check kill -0 "$auto_pid"
# The watcher must start through the interpreter, not through the artifact's
# shebang: a host without `/usr/bin/env` (Termux) kills a shebang exec with
# `setsid: failed to execute ...`, and the finished session stays live holding
# its slot (#560). /proc is the observable; a host without it skips the check.
if [ -r "/proc/$auto_pid/cmdline" ]; then
    check contains "$(tr '\0' ' ' <"/proc/$auto_pid/cmdline" | awk '{ print $1 }')" bash
fi
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-auto-pid" { print $4 }')" = "pid:$auto_pid"
kill "$auto_pid" 2>/dev/null || true
i=0
while [ "$i" -lt 100 ] && kill -0 "$auto_pid" 2>/dev/null; do
    sleep 0.05
    i=$((i + 1))
done
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-auto-pid" { print $4 }')" = dead

# A watcher survives the process group that launched it when setsid is
# available: start in a new session, tear that group down, and the recorded
# watcher must still answer kill -0.
if command -v setsid >/dev/null 2>&1 && setsid -w true 2>/dev/null; then
    SURVIVE_WT="$REPO/.worktrees/test-auto-survive"
    # The previous launch left its turn in the pane; readiness needs the
    # resting prompt, and a leftover busy pane would spend the whole
    # --ready-timeout before failing for the wrong reason. Reset it, keep the
    # gate short, and report the start's own output when it does fail.
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    if setsid -w bash -c 'echo $$ >"$1"; shift; exec "$@"' _ \
        "$TMP/survive.pgid" "$TOOL" --root "$REPO" start --issue 1016 \
        --name test-auto-survive --branch test/auto-survive --title T --url U \
        --auto-stop --idle-seconds 3600 --poll 60 --ready-timeout 10 \
        >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
    check test "$rc" -eq 0
    [ "$rc" -eq 0 ] || printf 'start out:\n%s\n' "$(cat "$TMP/start.out")" >&2
    survive_pgid=$(cat "$TMP/survive.pgid")
    survive_pid=$(sed -n 's/^autostop=pid:\([0-9]*\)$/\1/p' \
        "$SURVIVE_WT/.supervisor.log" | tail -n 1)
    check test -n "$survive_pid"
    kill -TERM -- "-$survive_pgid" 2>/dev/null || true
    sleep 0.2
    check kill -0 "$survive_pid"
    kill "$survive_pid" 2>/dev/null || true
fi

# Seed older entries so the next success also proves the window is trimmed
# to the last 20 rather than growing without bound.
for i in $(seq 1 25); do
    printf '{"at": "seed", "name": "seed", "branch": "seed", "hash": "seed%s"}\n' \
        "$i" >>"$REPO/.supervisor-briefs.jsonl"
done

# A reused --prompt is the case the ledger exists for: send it once, then the
# same literal text from another session must fail before any keystroke.
if launch_brief test-brief-c 1004 --prompt 'one identical brief' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(sent_text test-brief-c)" 'one identical brief'
check test "$(grep -c . "$REPO/.supervisor-briefs.jsonl" || true)" = 20

: >"$FAKE_DIR/sent"
if launch_brief test-brief-d 1005 --prompt 'one identical brief' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'refusing a duplicate brief'
check contains "$(cat "$TMP/start.out")" 'test-brief-c'
check contains "$(cat "$TMP/start.out")" 'scripted or automated use'
check test ! -s "$FAKE_DIR/sent"
check test ! -e "$REPO/.worktrees/test-brief-d"
check test "$(grep -c 'fb-test-brief-d' "$FAKE_DIR/session" || true)" = 0

# Several allowed slots jitter the send; the dry run names the bound only.
out=$("$TOOL" --root "$REPO" start --issue 1006 --name test-brief-j \
    --branch test/brief-j --title T --url U --max-sessions 2 --dry-run)
check contains "$out" 'jitter_max=4s'
check contains "$out" 'brief_hash='
check test ! -e "$REPO/.worktrees/test-brief-j"

# ---- refusal vocabulary and refusal state (#47) ----

# The overlay refuses before the brief: no keys at all, refused=yes, a
# non-zero exit, and the sentence recorded instead of the pane.
printf '%s\n' "$REFUSED_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/killed"
if launch_brief test-refuse-overlay 1007 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'refused=yes'
check contains "$(cat "$TMP/start.out")" 'concurrent-session limit'
check test ! -s "$FAKE_DIR/sent"
check grep -qxF 'fb-test-refuse-overlay' "$FAKE_DIR/killed"
REFUSE_WT="$REPO/.worktrees/test-refuse-overlay"
check test -f "$REFUSE_WT/.refusal"
check contains "$(cat "$REFUSE_WT/.refusal")" 'concurrent-session limit'
check contains "$(cat "$REFUSE_WT/.supervisor.log")" 'refused at='
# The cast opened before the overlay was read, so this launch settles it: a
# header-only cast reads record=empty with its byte count, not a sidecar left
# at record=started (#594).
check contains "$(cat "$REFUSE_WT/.supervisor-record")" 'empty=1'
check contains "$(cat "$REFUSE_WT/.supervisor.log")" 'record=empty bytes='
check contains "$(cat "$REFUSE_WT/.supervisor.log")" 'concurrent-session limit'
check test -z "$(grep -F 'pane:' "$REFUSE_WT/.supervisor.log" || true)"

# the session is gone, but status keeps the refusal until stop clears it
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" status --no-gh test-refuse-overlay)
check contains "$out" 'session_state=refused'
out=$("$TOOL" --root "$REPO" stop test-refuse-overlay)
check contains "$out" 'stopped=no'
check test ! -f "$REFUSE_WT/.refusal"
out=$("$TOOL" --root "$REPO" status --no-gh test-refuse-overlay)
check test -z "$(printf '%s\n' "$out" | grep 'session_state=refused' || true)"

# The per-model overlay (#304): a second launch on a model that is already
# in use is not a refusal of the brief. Nothing is typed, the worktree is
# kept, both ways out are named, and no .refusal is written: the same text
# runs on another model, so the ledger must not mark it refused.
printf '%s\n' "$MODEL_BUSY_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if launch_brief test-refuse-model-busy 1012 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'one concurrent session per model'
check contains "$(cat "$TMP/start.out")" '--model'
check contains "$(cat "$TMP/start.out")" 'refused=yes'
check test ! -s "$FAKE_DIR/sent"
check test ! -f "$REPO/.worktrees/test-refuse-model-busy/.refusal"
check contains "$(cat "$REPO/.worktrees/test-refuse-model-busy/.supervisor.log")" 'refusal=model-busy'
check test -z "$(grep -F 'pane:' "$REPO/.worktrees/test-refuse-model-busy/.supervisor.log" || true)"

# send refuses the same overlay instead of typing an Enter that would move
# the other session here.
fake_session test-refuse-model-send "$MODEL_BUSY_PANE"
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-refuse-model-send 'hello' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'concurrent-session overlay'
check test ! -s "$FAKE_DIR/sent"
fake_clear

# The anti-automation refusal arrives as a finished turn after the send. The
# fake pane flips only on Enter, so readiness sees a healthy prompt and start
# must notice the refusal afterwards instead of printing started=yes.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
printf '%s\n' "$STRIKE_PANE" >"$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
if launch_brief test-refuse-turn 1008 --prompt 'strike me once' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'refused=yes'
check contains "$(cat "$TMP/start.out")" 'sent over and over'
check test -s "$FAKE_DIR/sent"
TURN_WT="$REPO/.worktrees/test-refuse-turn"
check test -f "$TURN_WT/.refusal"
check contains "$(cat "$TURN_WT/.supervisor.log")" 'sent over and over'
check contains "$(cat "$REPO/.supervisor-briefs.jsonl")" '"refused": true'
check test -z "$(grep -F 'pane:' "$TURN_WT/.supervisor.log" || true)"

# A strike is the account's, not the worktree's (#388): the refusal lands in
# the root ledger with the sentence that earned it, so a launch from anywhere
# in the repository can read it.
check test -f "$REPO/.supervisor-strike"
check contains "$(cat "$REPO/.supervisor-strike")" 'count=1'
check contains "$(cat "$REPO/.supervisor-strike")" 'sent over and over'
check grep -qxF '.supervisor-strike' "$REPO/.git/info/exclude"
check contains "$(cat "$TURN_WT/.supervisor.log")" 'strike=1 day='

# One strike is a day-wide warning, not one session's bad luck: the next
# launch is refused before a worktree is spent and before any key is typed.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if launch_brief test-refuse-gate 1018 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check contains "$(cat "$TMP/start.out")" '--force'
check test ! -e "$REPO/.worktrees/test-refuse-gate"
check test ! -s "$FAKE_DIR/sent"

# the pane is back at the resting prompt, but the refusal survives it
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" status --no-gh test-refuse-turn)
check contains "$out" 'session_state=refused'
# The day's strike is named where the hours reading is read, so the operator
# sees the risk in the command that reports the budget.
check contains "$out" 'strike=1'
out=$("$TOOL" --root "$REPO" hours 2>&1 || true)
check contains "$out" 'strike=1'

# A refused brief is kept in the #48 ledger past the 20-entry window, so a
# later retry with the same text is refused locally with nothing sent.
for i in $(seq 1 25); do
    printf '{"at": "seed2", "name": "seed2", "branch": "seed2", "hash": "seed2%s"}\n' \
        "$i" >>"$REPO/.supervisor-briefs.jsonl"
done
# --force is the only way past the day's gate, and the launch it lets through
# is a normal one: the ledger and the send path are unchanged behind it.
if launch_brief test-refuse-next 1010 --force >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(grep -c . "$REPO/.supervisor-briefs.jsonl" || true)" = 21

# ---- the day's gate reaches every path that types a brief (#391) ----
# `start --issue` is not the only sender: `start --slot`, `start --reuse`,
# `pool assign`, `reuse`, `resume` and `send` all type a brief, so each one
# must refuse at the same gate before a key and let --force through. The
# strike recorded above is still in force for the whole section.

strike_ready() {
    # strike_ready -> an idle pane whose Enter begins a turn, nothing sent
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/pane_after_send"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/killed"
}

# start --slot delegates to pool assign, which builds its own flags: the gate
# is the pool's, and --force has to reach it or the delegated form is a way
# around the day's stop.
strike_ready
if launch_brief test-strike-slot 1022 --slot 3 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check contains "$(cat "$TMP/start.out")" 'reset='
check test ! -e "$REPO/.worktrees/slot-3"
check test ! -s "$FAKE_DIR/sent"
strike_ready
if launch_brief test-strike-slot 1022 --slot 3 --force \
    --submit-timeout 5 --ready-poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'assigned=slot-3 task=test-strike-slot issue=1022'
check grep -qF 'Issue #1022' "$FAKE_DIR/sent"

# start --reuse is the same delegation through reuse: mark the live session
# warm so the warm-pool check passes, then the gate is the only thing left.
printf 'warm=yes\nsince=2026-12-01T00:00:00Z\n' \
    >"$REPO/.worktrees/test-refuse-next/.supervisor-warm"
strike_ready
if "$TOOL" --root "$REPO" start --reuse test-refuse-next --issue 1010 \
    --branch test/test-refuse-next >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check test ! -s "$FAKE_DIR/sent"
strike_ready
if "$TOOL" --root "$REPO" start --reuse test-refuse-next --issue 1010 \
    --branch test/test-refuse-next --force --submit-timeout 5 --ready-poll 0.5 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'reuse=fb-test-refuse-next'
check grep -qF '/new ' "$FAKE_DIR/sent"

# reuse itself is a send path: /new <brief> must stop at the gate too.
strike_ready
if "$TOOL" --root "$REPO" reuse test-refuse-next >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check test ! -s "$FAKE_DIR/sent"

# send types a follow-up into a live session, so it reads the same ledger.
strike_ready
if "$TOOL" --root "$REPO" send test-refuse-next 'strike follow-up' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check test ! -s "$FAKE_DIR/sent"
strike_ready
if "$TOOL" --root "$REPO" send test-refuse-next 'strike follow-up' --force \
    --submit-timeout 5 --poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'sent=yes'
check grep -qF 'strike follow-up' "$FAKE_DIR/sent"

# resume relaunches a stopped tree and types the missing finish, so it gates
# before the worktree, the hour or the pane. The refused run has no commit of
# its own, so give it one to make it resumable.
RESUME_WT="$REPO/.worktrees/test-refuse-turn"
# The denied turn left its pane for inspection, so the session is still live;
# resume is for a stopped one. stop types nothing and only clears the refusal.
"$TOOL" --root "$REPO" stop test-refuse-turn >/dev/null 2>&1 || true
git -C "$RESUME_WT" -c user.name=test -c user.email=test@example.test \
    commit --allow-empty -q -m 'wip: make the refused run resumable'
strike_ready
if "$TOOL" --root "$REPO" resume test-refuse-turn --assume-hour \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check test ! -s "$FAKE_DIR/sent"
check test -z "$(grep 'resume=start' "$RESUME_WT/.supervisor.log" || true)"
strike_ready
if "$TOOL" --root "$REPO" resume test-refuse-turn --assume-hour --force \
    --submit-timeout 5 --ready-poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'resumed=yes'
check test -s "$FAKE_DIR/sent"

# pool assign stops on the refusal instead of taking the next slot: the
# branch it holds is untouched and no key is typed, and --force assigns it.
strike_ready
if "$TOOL" --root "$REPO" pool assign slot-3 --issue 1023 --no-gh \
    --submit-timeout 5 --poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'strike=1 today'
check contains "$(cat "$TMP/start.out")" 'reset='
check test "$(git -C "$REPO/.worktrees/slot-3" rev-parse --abbrev-ref HEAD)" \
    = test/test-strike-slot
check test ! -s "$FAKE_DIR/sent"
strike_ready
if "$TOOL" --root "$REPO" pool assign slot-3 --issue 1023 --force --no-gh \
    --submit-timeout 5 --poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'assigned=slot-3 task=issue-1023'
check grep -qF '/new ' "$FAKE_DIR/sent"

: >"$FAKE_DIR/sent"
if launch_brief test-refuse-retry 1011 --force --prompt 'strike me once' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'already refused'
check contains "$(cat "$TMP/start.out")" 'never resent'
check test ! -s "$FAKE_DIR/sent"
check test ! -e "$REPO/.worktrees/test-refuse-retry"

# A strike whose window has passed is yesterday's: the gate reads the reset the
# refusal named, not the file's existence.
printf 'count=1\nday=1999-01-01\nat=1999-01-01T00:00:00Z\nreset=1999-01-02T00:00:00Z\nreset_epoch=915235200\nsentence=It counts as strike 1 today.\n' \
    >"$REPO/.supervisor-strike"
if launch_brief test-strike-expired 1020 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
check test -z "$(grep 'strike=' "$TMP/start.out" || true)"
rm -f "$REPO/.supervisor-strike"

# send never types into the overlay either
fake_session test-refuse-send "$REFUSED_PANE"
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-refuse-send 'hello' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'concurrent-session overlay'
check test ! -s "$FAKE_DIR/sent"
fake_clear

# ---- the hours overlay is recoverable without spending an hour (#107/#259) ----
# The overlay means the model on screen costs hours. A launch now walks to a
# zero-hour entry, proves the switch, and types the brief there. Only a pane
# whose picker has no zero-hour entry is refused; the refusal keeps the same
# vocabulary as before.

hours_setup() {
    # hours_setup [PANE [PICKER]]: an hours overlay behind a resting composer,
    # a picker whose first free entry is Solar Pro 4, and a selection that
    # leaves the picker. Every file is reset so a previous recovery cannot
    # answer this one.
    printf '%s\n' "${1:-$HOURS_PANE}" >"$FAKE_DIR/pane"
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
    printf '%s\n' "${2:-$MODEL_PROMO_PICKER_PANE}" >"$FAKE_DIR/picker_pane"
    printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/killed"
    rm -f "$FAKE_DIR/pane_after_send" "$FAKE_DIR/picker_open"
}

rm -f "$REPO/.supervisor-models"
hours_setup
if launch_brief test-refuse-hours 1017 --submit-timeout 20 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
HOURS_OUT=$(cat "$TMP/start.out")
check contains "$HOURS_OUT" 'hours=left'
check contains "$HOURS_OUT" 'from=DeepSeek V4.1 Flash'
check contains "$HOURS_OUT" 'model=Solar Pro 4 price=free'
check contains "$HOURS_OUT" 'submit=yes proof=turn-began'
check contains "$HOURS_OUT" 'started=yes'
check test ! -e "$REPO/.worktrees/test-refuse-hours/.refusal"
# The refusal moved the launch to the promotional zero-hour entry, and the
# refused model is remembered as costing hours.
check contains "$(cat "$REPO/.worktrees/test-refuse-hours/.supervisor.log")" \
    'hours=left from=DeepSeek V4.1 Flash'
check test "$(awk -F'\t' '$2 == "DeepSeek V4.1 Flash" && $4 == "costs" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
check test "$(awk -F'\t' '$2 == "Solar Pro 4" && $4 == "free" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
# Escape dismissed the overlay before /model, and the brief went in once.
check grep -qxF 'fb-test-refuse-hours' "$FAKE_DIR/escaped"
check grep -qF '/model' "$FAKE_DIR/sent"
check test "$(grep -cF 'Read the file .task.md' "$FAKE_DIR/sent")" -eq 1
check test ! -s "$FAKE_DIR/killed"
# The pre-brief choice is the launch's own model line, naming what it chose.
check contains "$HOURS_OUT" 'source=picker'

# A panel that also draws the account's usage does not invent an hours= line:
# the launch recovered instead of recording a refusal, and the fraction stays
# out of the output.
hours_setup "$(printf '%s\n%s' "$HOURS_PANE" 'Hours today: 1/2')"
if launch_brief test-refuse-hours-quota 1018 >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'hours=left'
check contains "$(cat "$TMP/start.out")" 'model=Solar Pro 4 price=free'
check test -z "$(printf '%s\n' "$(cat "$TMP/start.out")" | grep -E '^hours=[0-9]' || true)"
check test -z "$(grep 'session=fb-test-refuse-hours-quota$' "$REPO/.supervisor-hours" 2>/dev/null || true)"
check contains "$(cat "$TMP/start.out")" 'started=yes'

# The observed case: the pane was ready and the Enter was taken, then the
# overlay appeared in place of the turn. The same brief is typed again on the
# zero-hour model rather than reported as a refusal.
hours_setup
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
printf '%s\n' "$HOURS_PANE" >"$FAKE_DIR/pane_after_send"
if launch_brief test-refuse-hours-turn 1019 --prompt 'hours after the send' \
    --submit-timeout 20 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
HOURS_TURN_OUT=$(cat "$TMP/start.out")
check contains "$HOURS_TURN_OUT" 'hours=left'
check contains "$HOURS_TURN_OUT" 'to=Solar Pro 4'
check contains "$HOURS_TURN_OUT" 'switched=yes sent=yes proof=turn-began'
check test ! -e "$REPO/.worktrees/test-refuse-hours-turn/.refusal"
check contains "$(cat "$REPO/.supervisor-briefs.jsonl")" '"name": "test-refuse-hours-turn"'
check test -z "$(grep -F 'test-refuse-hours-turn' "$REPO/.supervisor-briefs.jsonl" |
    grep -F '"refused": true' || true)"
check test "$(grep -cF 'hours after the send' "$FAKE_DIR/sent")" -eq 2
check grep -qxF 'fb-test-refuse-hours-turn' "$FAKE_DIR/escaped"

# The successful text is in the #48 ledger, so a retry with the same text is
# refused locally with nothing typed and no second worktree.
rm -f "$FAKE_DIR/pane_after_send"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if launch_brief test-refuse-hours-retry 1020 --prompt 'hours after the send' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'refusing a duplicate brief'
check test ! -s "$FAKE_DIR/sent"
check test ! -e "$REPO/.worktrees/test-refuse-hours-retry"

# No zero-hour entry: the picker lists Paid plans and a daily cap, so the
# recovery cannot spend an hour. The launch names the absence and stops; the
# worktree stays for inspection.
hours_setup "$HOURS_PANE" "$MODEL_PICKER_SCROLLED_PANE"
if launch_brief test-refuse-hours-none 1021 >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'model=none'
check contains "$(cat "$TMP/start.out")" 'model_error=no zero-hour model'
# /model was opened and dismissed; the brief itself was never typed.
check test -z "$(grep -F 'Session test-refuse-hours-none' "$FAKE_DIR/sent" || true)"
check grep -qxF 'fb-test-refuse-hours-none' "$FAKE_DIR/killed"
check test ! -e "$REPO/.worktrees/test-refuse-hours-none/.refusal"
check contains "$(cat "$REPO/.supervisor-models")" 'DeepSeek V4.1 Flash'

# send never types into the hours overlay itself: it dismisses it, switches
# to the zero-hour model, and types the follow-up there.
hours_setup
fake_session test-refuse-hours-send "$HOURS_PANE"
if "$TOOL" --root "$REPO" send test-refuse-hours-send 'hello' \
    --submit-timeout 2 --poll 0.5 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'hours=left'
check contains "$(cat "$TMP/start.out")" 'to=Solar Pro 4'
check contains "$(cat "$TMP/start.out")" 'sent=yes proof=turn-began'
check grep -qF 'hello' "$FAKE_DIR/sent"
check grep -qxF 'fb-test-refuse-hours-send' "$FAKE_DIR/escaped"

rm -f "$REPO/.supervisor-models" "$REPO/.supervisor-transitions.jsonl"
rm -f "$FAKE_DIR/picker_pane" "$FAKE_DIR/pane_after_model" \
    "$FAKE_DIR/pane_after_escape"
fake_clear
