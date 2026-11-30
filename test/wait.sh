#!/usr/bin/env bash
# Area: `wait` — block until the named sessions are over, with the exit code
# the state deserves (#28).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# Two worktrees: a wait is only interesting when it can return early, and that
# needs a session that is over next to one that is not.
[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
[ -d "$REPO/.worktrees/test-998" ] ||
    "$TOOL" --root "$REPO" start --issue 998 --name test-998 \
        --branch test/998 --title 'Other issue' \
        --url 'https://example.test/issues/998' --no-start >/dev/null
rm -f "$WT/.agent-result" "$REPO/.worktrees/test-998/.agent-result"
: >"$WT/.supervisor.log"
fake_clear
fake_session test-999 "$IDLE_PANE"
fake_add_session test-998
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/killed"

# ---- a usage error is exit 1, named ----
if out=$("$TOOL" --root "$REPO" wait 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'wait: at least one NAME is required'

if out=$("$TOOL" --root "$REPO" wait test-999 --nope 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'wait: unsupported argument: --nope'

# ---- a session that is gone is missing, and reports at once ----
if out=$("$TOOL" --root "$REPO" wait ghost --timeout 5 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 5
check contains "$out" 'name=ghost state=missing'

# ---- done is 0 ----
printf 'state=done\npr=none\n' >"$WT/.agent-result"
if out=$("$TOOL" --root "$REPO" wait test-999 --timeout 5 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'name=test-999 state=done'
check contains "$out" 'elapsed='
check contains "$out" 'result=done'

# ---- blocked is 3, failed is 4, and --all reports the worst ----
printf 'state=blocked\nreason=hours\n' >"$WT/.agent-result"
if out=$("$TOOL" --root "$REPO" wait test-999 --timeout 5 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 3

printf 'state=failed\n' >"$WT/.agent-result"
if out=$("$TOOL" --root "$REPO" wait test-999 --timeout 5 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 4

printf 'state=done\npr=none\n' >"$WT/.agent-result"
printf 'state=failed\n' >"$REPO/.worktrees/test-998/.agent-result"
if out=$("$TOOL" --root "$REPO" wait test-999 test-998 --timeout 5 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 4
check contains "$out" 'name=test-999 state=done'
check contains "$out" 'name=test-998 state=failed'

# ---- --any returns on the first that is over, not on the last ----
rm -f "$REPO/.worktrees/test-998/.agent-result"
started=$SECONDS
if out=$("$TOOL" --root "$REPO" wait test-999 test-998 --any --timeout 10 \
    --json 2>&1); then rc=0; else rc=$?; fi
elapsed_any=$((SECONDS - started))
check test "$rc" -eq 0
check test "$elapsed_any" -lt 5
check json_ok "$out"
check contains "$out" '"outcome": "done"'

# ---- a working session with no result is never a finish: timeout is 2 ----
rm -f "$WT/.agent-result"
fake_session test-999 "$BUSY_PANE"
started=$SECONDS
if out=$("$TOOL" --root "$REPO" wait test-999 --timeout 2 --interval 0 2>&1); then rc=0; else rc=$?; fi
elapsed_timeout=$((SECONDS - started))
check test "$rc" -eq 2
check test "$elapsed_timeout" -ge 2
check test "$elapsed_timeout" -lt 10
check contains "$out" 'name=test-999 state='
check test -z "$(printf '%s\n' "$out" | grep 'outcome=done' || true)"

# ---- --json is one object with the outcome, the wait and the rows ----
printf 'state=done\npr=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" wait test-999 --json --timeout 5 2>&1)
check json_ok "$out"
check contains "$out" '"outcome": "done"'
check contains "$out" '"waited_seconds":'
check contains "$out" '"sessions": ['
check contains "$out" '"name": "test-999"'
check contains "$out" '"result": "done"'

# ---- --quiet is silent when the wait succeeds ----
out=$("$TOOL" --root "$REPO" wait test-999 --quiet --timeout 5 2>&1)
check test -z "$out"

# ---- observation only: nothing is sent, stopped or written ----
check test ! -s "$FAKE_DIR/sent"
check test ! -s "$FAKE_DIR/killed"
check test ! -s "$WT/.supervisor.log"

# ---- a single name blocks on the channel a reap signals (#31) ----
# With --interval 5 a poll would take five seconds to notice; the channel makes
# the wait return when the session ends, so the interval bounds the latency
# instead of setting it.
fake_clear
fake_session test-999 "$BUSY_PANE"
rm -f "$WT/.agent-result"
check test ! -s "$FAKE_DIR/wakeups"
started=$SECONDS
"$TOOL" --root "$REPO" wait test-999 --timeout 30 --interval 5 \
    >"$TMP/wake.out" 2>&1 &
pid=$!
sleep 1
printf 'state=done\npr=none\n' >"$WT/.agent-result"
"$FREEBUFF_TMUX" wait-for -S fb-done-test-999
if wait "$pid"; then rc=0; else rc=$?; fi
elapsed_wake=$((SECONDS - started))
check test "$rc" -eq 0
check test "$elapsed_wake" -lt 4
check contains "$(cat "$TMP/wake.out")" 'name=test-999 state=done'

# ---- stop signals the channel, so a wait on a session that is stopped wakes ----
: >"$FAKE_DIR/wakeups"
fake_session test-998 "$BUSY_PANE"
"$TOOL" --root "$REPO" stop test-998 >/dev/null 2>&1 || true
check grep -qxF 'fb-done-test-998' "$FAKE_DIR/wakeups"

# ---- the signal is best effort: a missing session still wakes the channel ----
: >"$FAKE_DIR/wakeups"
"$TOOL" --root "$REPO" stop test-997 >/dev/null 2>&1 || true
check grep -qxF 'fb-done-test-997' "$FAKE_DIR/wakeups"
