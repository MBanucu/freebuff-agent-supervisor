#!/usr/bin/env bash
# Area: the released-session overlay named as `released`, and the bounded
# Enter retry `watch --retry-released` (#177).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# A settled worktree and no result file, so the pane is the only verdict.
[ -d "$WT" ] || bash "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
rm -f "$WT/.agent-result" "$WT/.refusal"
: >"$WT/.supervisor.log"
fake_clear

# ---- the state is named, not unknown/idle ----
fake_session test-999 "$RELEASED_PANE"
out=$(bash "$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=released'
check contains "$out" 'reuse=no reason=released'
check contains "$out" 'hint=watch test-999 --retry-released'

out=$(bash "$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"session_state": "released"'
check contains "$out" '"rule": "released-overlay"'
check contains "$out" '"reason": "released"'

out=$(bash "$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" |
    awk '$1 == "test-999" { print $2 }')" = released

# Without the flag the watcher names the state and types nothing.
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" watch test-999 --timeout 3 --poll 0 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=released'
check test ! -s "$FAKE_DIR/sent"

# ---- one Enter, then the proof ----
# The fake client answers Enter with the resting prompt, the fresh session a
# retry starts; the watcher proves the overlay is gone and reports retried=yes.
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_send"
if bash "$TOOL" --root "$REPO" watch test-999 --retry-released \
    --poll 0 --timeout 5 --idle-seconds 0 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(grep -c . "$FAKE_DIR/sent")" = 1
check grep -qF $'\tC-m\t' "$FAKE_DIR/sent"
check contains "$(cat "$TMP/watch.out")" 'released=yes retry=1/2'
check contains "$(cat "$TMP/watch.out")" 'retried=yes'
check contains "$(cat "$TMP/watch.out")" 'retry=1/2'
check contains "$(cat "$WT/.supervisor.log")" 'released=yes retry=1/2'
check contains "$(cat "$WT/.supervisor.log")" 'retried=yes proof='
rm -f "$FAKE_DIR/pane_after_send"

# A salvaged tree records the count in the result file the agent later writes.
printf 'state=done\npr=none\n' >"$WT/.agent-result"
if bash "$TOOL" --root "$REPO" watch test-999 --timeout 3 --poll 0 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$WT/.agent-result")" 'retries=1'
rm -f "$WT/.agent-result"

# ---- exhausted: one Enter and no more ----
# The frame never redraws, so the attempt fails; --max-retries 1 leaves one
# Enter, names the exhaustion and keeps sending nothing on later polls.
fake_session test-999 "$RELEASED_PANE"
: >"$FAKE_DIR/sent"
mv "$FAKE_DIR/turn_pane" "$FAKE_DIR/turn_pane.off"
if bash "$TOOL" --root "$REPO" watch test-999 --retry-released \
    --max-retries 1 --poll 0 --timeout 3 >"$TMP/watch.out" 2>&1; then
    rc=0
else
    rc=$?
fi
mv "$FAKE_DIR/turn_pane.off" "$FAKE_DIR/turn_pane"
check test "$rc" -eq 1
check test "$(grep -c . "$FAKE_DIR/sent")" = 1
check contains "$(cat "$TMP/watch.out")" 'released=yes retry=1/1'
check contains "$(cat "$TMP/watch.out")" 'retried=no reason=exhausted'
check contains "$(cat "$TMP/watch.out")" 'sent=no'
check contains "$(cat "$WT/.supervisor.log")" 'reason=exhausted retry=1/1 sent=no'
# The verdict names the state it reached and the attempts it spent, instead of
# letting the watch run on and call the stop a timeout (#260).
check contains "$(cat "$TMP/watch.out")" 'state=released-retry attempts=1/1 verdict=exhausted'

# ---- other overlays are refusals: no Enter ----
for pane in REFUSED_PANE HOURS_PANE STRIKE_PANE; do
    fake_session test-999 "${!pane}"
    : >"$FAKE_DIR/sent"
    if bash "$TOOL" --root "$REPO" watch test-999 --retry-released \
        --max-retries 2 --poll 0 --timeout 3 >"$TMP/watch.out" 2>&1; then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -eq 1
    check contains "$(cat "$TMP/watch.out")" 'state=refused'
    check test ! -s "$FAKE_DIR/sent"
done

# ---- send says why it refuses ----
fake_session test-999 "$RELEASED_PANE"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" send test-999 'continue' \
    >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" 'reason=released'
check contains "$(cat "$TMP/send.out")" '--retry-released'
check test ! -s "$FAKE_DIR/sent"

# --max-retries only means something with the retry switched on.
if bash "$TOOL" --root "$REPO" watch test-999 --max-retries 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/watch.out")" '--max-retries needs --retry-released'

# leave the fixture as it was found
rm -f "$WT/.agent-result" "$WT/.refusal"
fake_clear
