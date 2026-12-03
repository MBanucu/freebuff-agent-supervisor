#!/usr/bin/env bash
# Area: the launch-gap guard (#401) — a wave launched one issue at a time is
# spaced, so a burst cannot reach the vendor's automated-use detector. Two
# launches inside --launch-gap refuse before tmux, --force overrides the same
# launch, only a proven send moves the clock, the record is read across
# processes, and --launch-gap 0 disables the guard. A plain send to a live
# session is the steering channel, not a launch, so the gap never refuses it
# (#412); a start in the same window still does.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# The suite exports FREEBUFF_LAUNCH_GAP=0 so a run of launches is not spaced;
# this is the one area that proves the default stands, so it drops it here and
# exports it again only where a check shows the environment switch working.
unset FREEBUFF_LAUNCH_GAP

PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
fake_clear

launch_epoch() {
    # launch_epoch -> the epoch of the root's launch record, empty when there
    # is none. The record is the wave's clock; a launch that does not prove
    # itself must leave it alone.
    sed -n 's/^epoch=//p' "$REPO/.supervisor-launch" 2>/dev/null | head -n 1
}

# ---- a proven launch writes the clock, a second one inside the gap refuses ----
if launch_brief gap-one 1101 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
check test -f "$REPO/.supervisor-launch"
check contains "$(cat "$REPO/.supervisor-launch")" 'name=gap-one'
check contains "$(cat "$REPO/.supervisor-launch")" 'epoch='
check grep -qxF '.supervisor-launch' "$REPO/.git/info/exclude"
# The proof is recorded beside the run as well, so a later read of the
# worktree can say when its launch proved itself.
check contains "$(cat "$REPO/.worktrees/gap-one/.supervisor.log")" 'launch=proven'
first_epoch=$(launch_epoch)
check test -n "$first_epoch"

: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief gap-two 1102 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check contains "$(cat "$TMP/start.out")" 'gap=600s'
check contains "$(cat "$TMP/start.out")" 'next='
check contains "$(cat "$TMP/start.out")" '--force'
check contains "$(cat "$TMP/start.out")" '--launch-gap 0'
# Nothing was spent and nothing was typed: no worktree, no tmux session.
check test ! -e "$REPO/.worktrees/gap-two"
check test ! -s "$FAKE_DIR/sent"
check test -z "$(grep -F 'fb-gap-two' "$FAKE_DIR/session" 2>/dev/null || true)"
# The refusal points at the follow-up that is not spaced, and at the one a
# refused session needs instead (#501).
check contains "$(cat "$TMP/start.out")" 'send NAME TEXT steers a running agent'
check contains "$(cat "$TMP/start.out")" 'stop NAME, then resume NAME'

# ---- a dry run is not a launch: the plan prints inside the gap (#501) ----
# The spacing is a gate on typing, and a dry run types nothing, so a
# supervisor can still ask what the next launch would do while it waits. Two
# of them prove the first did not move the clock either.
for _ in 1 2; do
    if out=$("$TOOL" --root "$REPO" start --issue 1103 --name gap-dry \
        --branch test/gap-dry --title T \
        --url 'https://example.test/1103' --dry-run 2>&1); then rc=0; else rc=$?; fi
    check test "$rc" -eq 0
    check contains "$out" 'worktree='
    check contains "$out" 'session=fb-gap-dry'
    check test ! -e "$REPO/.worktrees/gap-dry"
done
check test -z "$(grep -F 'fb-gap-dry' "$FAKE_DIR/session" 2>/dev/null || true)"
# The clock stands: the launch that follows a dry run is still spaced.
: >"$FAKE_DIR/sent"
if launch_brief gap-three 1104 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check test ! -s "$FAKE_DIR/sent"
# A refused launch does not move the clock.
check test "$(launch_epoch)" = "$first_epoch"

# ---- --force overrides the same launch ----
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief gap-two 1102 --force >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
second_epoch=$(launch_epoch)
check test -n "$second_epoch"
check test "$second_epoch" -ge "$first_epoch"
check contains "$(cat "$REPO/.supervisor-launch")" 'name=gap-two'

# ---- the gap is read across processes ----
# Every CLI call is a separate process, so a third launch sees the record the
# second one wrote and refuses on it.
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if "$TOOL" --root "$REPO" start --issue 1103 --name gap-three \
    --branch test/gap-three --title T --url U >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'reason=launch-gap'
check test ! -s "$FAKE_DIR/sent"
check test ! -e "$REPO/.worktrees/gap-three"

# ---- a record older than the gap allows the launch ----
now=$(date +%s)
printf 'epoch=%s\nname=old\n' "$((now - 700))" >"$REPO/.supervisor-launch"
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief gap-three 1103 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
check contains "$(cat "$REPO/.supervisor-launch")" 'name=gap-three'

# ---- a --no-start launch types nothing, so it neither waits nor writes ----
before=$(launch_epoch)
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" start --issue 1104 --name gap-prep \
    --branch test/gap-prep --title T --url U --no-start \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'created='
check test -e "$REPO/.worktrees/gap-prep"
check test "$(launch_epoch)" = "$before"
check test ! -s "$FAKE_DIR/sent"

# ---- a send to a live session steers it inside the gap ----
# A follow-up creates no slot and spends no new hour, and it is the one way a
# reviewer corrects a running agent, so the gap never freezes it (#412).
fake_session gap-three "$IDLE_PANE"
rm -f "$FAKE_DIR/pane_after_send"
sent_epoch=$(launch_epoch)
if "$TOOL" --root "$REPO" send gap-three \
    'CI failed on your own fixture at line 492' >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'send=fb-gap-three sent=yes'
check contains "$(cat "$TMP/start.out")" 'proof=turn-began'
check grep -qF 'CI failed on your own fixture at line 492' "$FAKE_DIR/sent"
# It is not a launch, so it neither reads the clock nor moves it: the reviewer
# who steers a running agent can still launch the next one.
check test "$(launch_epoch)" = "$sent_epoch"
# The same window still spaces the launches: the gap is the wave's, not the
# conversation's.
: >"$FAKE_DIR/sent"
if launch_brief gap-nine 1112 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check contains "$(cat "$TMP/start.out")" '--force'
check test ! -s "$FAKE_DIR/sent"
check test ! -e "$REPO/.worktrees/gap-nine"

# ---- a reuse, a resume and an assignment still read the same clock ----

: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" reuse gap-three >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check test ! -s "$FAKE_DIR/sent"

: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" pool assign slot-1 --issue 1105 --no-gh \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check test ! -e "$REPO/.worktrees/slot-1"
check test ! -s "$FAKE_DIR/sent"

# A resume relaunches a stopped tree and types the missing finish, so the gate
# is the first thing that refuses it: stop the session, give the tree a commit
# of its own, and leave the hour guard out of it.
"$TOOL" --root "$REPO" stop gap-three >/dev/null 2>&1 || true
git -C "$REPO/.worktrees/gap-three" -c user.name=test -c user.email=test@example.test \
    commit --allow-empty -q -m 'wip: make the stopped tree resumable'
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" resume gap-three --assume-hour \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'launch=no reason=launch-gap'
check test ! -s "$FAKE_DIR/sent"

# ---- sessions names the wait, status names it on a row with no session ----
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'launch=no reason=launch-gap'
check contains "$out" 'gap=600s'
out=$("$TOOL" --root "$REPO" status --no-gh gap-three)
check contains "$out" 'running=no'
check contains "$out" 'launch_gap='

# ---- --launch-gap 0 disables the guard ----
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief gap-four 1106 --launch-gap 0 >"$TMP/start.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
check test -z "$(printf '%s\n' "$(cat "$TMP/start.out")" |
    grep 'reason=launch-gap' || true)"
# The launch it let through is proven, so it moved the clock like any other.
check contains "$(cat "$REPO/.supervisor-launch")" 'name=gap-four'

# ---- FREEBUFF_LAUNCH_GAP is the default the suites' launches read ----
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if FREEBUFF_LAUNCH_GAP=0 launch_brief gap-five 1107 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'

# ---- a strike stands the gap down: no launch is penalised twice ----
printf 'epoch=%s\nname=pre-strike\n' "$(date +%s)" >"$REPO/.supervisor-launch"
printf 'count=1\nday=%s\nat=%s\nreset=-\nreset_epoch=-\nsentence=It counts as strike 1 today.\n' \
    "$(date -u '+%Y-%m-%d')" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    >"$REPO/.supervisor-strike"
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief gap-six 1108 --force >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'
check test -z "$(grep 'reason=launch-gap' "$TMP/start.out" || true)"
# Without --force the day's gate is what refuses, not this launch's spacing.
: >"$FAKE_DIR/sent"
if launch_brief gap-seven 1109 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'a vendor strike is in force'
check test ! -s "$FAKE_DIR/sent"
rm -f "$REPO/.supervisor-strike"

# ---- a record from another day does not space today's launch ----
printf 'at=1999-01-01T00:00:00Z\nepoch=%s\nname=yesterday\n' "$(date +%s)" \
    >"$REPO/.supervisor-launch"
if launch_brief gap-eight 1110 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'started=yes'

# ---- a gap that is not a number is a named error, before anything is spent ----
if "$TOOL" --root "$REPO" start --issue 1111 --name gap-bad \
    --branch test/gap-bad --title T --url U --launch-gap soon \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" '--launch-gap must be a number'
check test ! -e "$REPO/.worktrees/gap-bad"

# ---- the launch evidence report (#577) -------------------------------------
# The spacing question needs the history the machine already keeps, so the
# report is read from a fixture root of its own: the launches above have left
# records behind, and this section is about joining exactly three.
evidence="$TMP/evidence"
mkdir -p "$evidence/.worktrees/first" "$evidence/.worktrees/second" \
    "$evidence/.worktrees/third"
iso_at() {
    date -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ'
}
base_epoch=1800000000
for pair in "first $base_epoch" "second $((base_epoch + 1800))" \
    "third $((base_epoch + 5400))"; do
    set -- $pair
    printf 'launch=proven at=%s name=%s\n' "$(iso_at "$2")" "$1" \
        >"$evidence/.worktrees/$1/.supervisor.log"
done
# The model the picker recorded and the refusal a run ended with are read from
# the same worktree records, not from the root ledger.
printf ' pick model=Fast Thing price=free\nlaunch=proven at=%s name=second\n' \
    "$(iso_at $((base_epoch + 1800)))" >>"$evidence/.worktrees/second/.supervisor.log"
printf 'Refused: strike 2 today\n' >"$evidence/.worktrees/third/.refusal"
printf 'at=%s\nepoch=%s\nname=third\n' \
    "$(iso_at $((base_epoch + 5400)))" "$((base_epoch + 5400))" \
    >"$evidence/.supervisor-launch"

out=$("$TOOL" --root "$evidence" launch-gap)
# Oldest first, with the interval between proven launches and the root
# ledger's repeat of the newest one collapsed into its worktree row.
check test "$(printf '%s\n' "$out" | sed -n 's/^launch at=\([^ ]*\).*$/\1/p')" = \
    "$(iso_at "$base_epoch")
$(iso_at $((base_epoch + 1800)))
$(iso_at $((base_epoch + 5400)))"
check contains "$out" "interval=- name=first"
check contains "$out" 'interval=1800 name=second model=Fast Thing refusal=-'
check contains "$out" 'interval=3600 name=third model=- refusal=Refused: strike 2 today'
check contains "$out" 'launches=3 gap=600s'
check test "$(printf '%s\n' "$out" | grep -c '^launch ')" = 3

json=$("$TOOL" --root "$evidence" launch-gap --json)
check contains "$json" '"count": 3'
check contains "$json" '"interval": null, "name": "first"'
check contains "$json" '"interval": 1800, "name": "second"'
check contains "$json" '"refusal": "Refused: strike 2 today"'
check test "$(printf '%s\n' "$json" | grep -o '"at":' | wc -l)" = 3

# A machine with no record answers a count, not an error.
empty="$TMP/evidence-empty"
mkdir -p "$empty"
out=$("$TOOL" --root "$empty" launch-gap)
check test "$out" = 'launches=0'
json=$("$TOOL" --root "$empty" launch-gap --json)
check contains "$json" '"count": 0'
check contains "$json" '"launches": []'

# The report is read-only: it writes no record and moves no clock.
before=$(cat "$evidence/.supervisor-launch")
"$TOOL" --root "$evidence" launch-gap >/dev/null
check test "$(cat "$evidence/.supervisor-launch")" = "$before"
check test ! -e "$evidence/.worktrees/second/.supervisor-launch"
