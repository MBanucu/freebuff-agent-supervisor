#!/usr/bin/env bash
# Area: reuse (#128) — `/new` and a fresh brief into a live session without a
# new admission, its generation and result archive, the hour guard and the
# ledger/jitter rules.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
rm -f "$FAKE_DIR/ready_after" "$FAKE_DIR/pane_after_send" "$FAKE_DIR/turn_pane"
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear

# The fake records one tab-separated line per send-keys call. The literal text
# is the argument before the trailing tab; the Enter is its own call.
last_literal() {
    awk -F'\t' '/\t-l\t/ { text = $(NF - 1) } END { print text }' "$FAKE_DIR/sent"
}

# launch_reuse NAME ISSUE -> a real start that reaches the send, then an idle
# pane so the session is in a state reuse accepts. --no-gh keeps the fixture
# off the label path; worktree_issue reads the task header instead.
launch_reuse() {
    rm -f "$FAKE_DIR/pane_after_send"
    printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    if launch_brief "$1" "$2" --no-gh >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    rm -f "$FAKE_DIR/turn_pane"
    return "$rc"
}

# ready_reuse -> an idle pane whose Enter produces an accepted turn.
ready_reuse() {
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/pane_after_send"
    : >"$FAKE_DIR/sent"
}

set_hour() {
    # set_hour NAME START END -> the local paid-hour record hour_window reads
    printf 'started_epoch=%s\nends_epoch=%s\n' "$2" "$3" \
        >"$REPO/.worktrees/$1/.supervisor-hour"
}

# ---- /new and a fresh brief in one literal argv ---- #

if launch_reuse test-reuse 2001; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_REUSE="$REPO/.worktrees/test-reuse"
printf 'state=done\npr=https://example.test/pr/1\n' >"$WT_REUSE/.agent-result"
check contains "$(cat "$WT_REUSE/.task.md")" '# Task: issue #2001'
check test -z "$(grep '^generation=' "$WT_REUSE/.task.md" || true)"

ready_reuse
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 5 --poll 0.5 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/reuse.out")" \
    'reuse=fb-test-reuse generation=2 issue=2001 hour=active sent=yes'
text=$(last_literal)
check test "$(printf '%s' "$text" | cut -c1-5)" = '/new '
check contains "$text" 'Session test-reuse'
check contains "$text" 'Issue #2001'
check contains "$text" 'generation=2'
check test "$(grep -c -- '-l' "$FAKE_DIR/sent")" = 1
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1

# The previous result is archived and the task names the new generation, so
# the old `done` cannot make the new task look finished.
check test ! -e "$WT_REUSE/.agent-result"
check contains "$(cat "$WT_REUSE/.agent-result.1")" 'state=done'
check contains "$(cat "$WT_REUSE/.task.md")" 'generation=2'
out=$(bash "$TOOL" --root "$REPO" status test-reuse --no-gh)
check test -z "$(grep '^state=done' <<<"$out" || true)"
# The new generation gets its own result, and status reads that one.
printf 'state=done\ntests=reuse suite\n' >"$WT_REUSE/.agent-result"
out=$(bash "$TOOL" --root "$REPO" status test-reuse --no-gh)
check contains "$out" 'state=done'
check contains "$out" 'result_tests=reuse suite'

# The exclude list carries the archive pattern, not only the current file.
check grep -qxF '.agent-result.*' "$REPO/.git/info/exclude"

# The ledger is the #48 one, recorded with the reused name.
check contains "$(cat "$REPO/.supervisor-briefs.jsonl")" '"name": "test-reuse"'

# ---- send --new is the alias ---- #

if launch_reuse test-alias 2002; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
ready_reuse
if bash "$TOOL" --root "$REPO" send --new test-alias --submit-timeout 5 \
    --poll 0.5 >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/reuse.out")" 'reuse=fb-test-alias generation=2'
check contains "$(last_literal)" 'Issue #2002'

# ---- only an idle-like pane; never working or unknown ---- #

# The current generation's result is deliberately gone here: a done result
# outranks the pane, and these checks are about the pane state itself.
rm -f "$WT_REUSE/.agent-result"

printf '%s\n' "$BUSY_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 2 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'is working, not idle/done/blocked/failed'
check contains "$(cat "$TMP/reuse.out")" 'no keys were sent'
check test ! -s "$FAKE_DIR/sent"

printf '%s\n' "$NOMARKER_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 2 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'is unknown, not idle/done/blocked/failed'
check test ! -s "$FAKE_DIR/sent"

# ---- the overlays take no keys ---- #

printf '%s\n' "$REFUSED_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'concurrent-session overlay or the hours overlay'
check test ! -s "$FAKE_DIR/sent"

printf '%s\n' "$HOURS_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'concurrent-session overlay or the hours overlay'
check test ! -s "$FAKE_DIR/sent"

# ---- a mid-run release retries before /new ---- #

# The same actor send and watch use drives the released-retry row (#258): one
# Enter re-admits the session, the pane returns to its composer, and only then
# is the /new brief typed. The hour is still the one the launch bought.
printf '%s\n' "$(pane_corpus_fixture released-retry)" >"$FAKE_DIR/pane"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_send"
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 5 \
    --poll 0.5 >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(awk -F'\t' 'NR == 1 { print $(NF - 1) }' "$FAKE_DIR/sent")" = C-m
check test "$(awk -F'\t' 'NR == 2 { print $(NF - 1) }' "$FAKE_DIR/sent" | cut -c1-5)" = '/new '
check test "$(awk -F'\t' 'NR == 3 { print $(NF - 1) }' "$FAKE_DIR/sent")" = C-m
check test "$(grep -c . "$FAKE_DIR/sent")" = 3
check contains "$(cat "$TMP/reuse.out")" 'sent=yes'
rm -f "$FAKE_DIR/pane_after_send"

# ---- a different issue needs --allow-issue-change ---- #

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --issue 9999 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'belongs to issue #2001, not #9999'
check contains "$(cat "$TMP/reuse.out")" '--allow-issue-change'
check test ! -s "$FAKE_DIR/sent"

# ---- the paid hour is guarded ---- #

NOW=$(date +%s)
set_hour test-reuse "$((NOW - 3700))" "$((NOW - 100))"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 2 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" \
    'hour=expired sent=no reason=needs-new-hour'
check contains "$(cat "$TMP/reuse.out")" '--new-hour'
check test ! -s "$FAKE_DIR/sent"

ready_reuse
if bash "$TOOL" --root "$REPO" reuse test-reuse --new-hour --submit-timeout 5 \
    --poll 0.5 >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/reuse.out")" 'hour=expired sent=yes'
ends=$(sed -n 's/^ends_epoch=//p' "$WT_REUSE/.supervisor-hour")
check test "$ends" -gt "$(date +%s)"

rm -f "$WT_REUSE/.supervisor-hour"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --submit-timeout 2 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" \
    'hour=unknown sent=no reason=needs-assume-hour'
check contains "$(cat "$TMP/reuse.out")" '--assume-hour'
check test ! -s "$FAKE_DIR/sent"

ready_reuse
if bash "$TOOL" --root "$REPO" reuse test-reuse --assume-hour --submit-timeout 5 \
    --poll 0.5 >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/reuse.out")" 'hour=unknown sent=yes'

# ---- a swallowed Enter is sent=no and not retyped ---- #

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
printf '%s\n' "$SWALLOWED_PANE" >"$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/killed"
if bash "$TOOL" --root "$REPO" reuse test-reuse --assume-hour \
    --submit-timeout 2 --poll 0.5 \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/reuse.out")" \
    'sent=no reason=submit-unproven'
check contains "$(cat "$TMP/reuse.out")" '--- pane lines the check read ---'
check test "$(grep -c -- '-l' "$FAKE_DIR/sent")" = 1
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1
# The pane is left for inspection, so the session is not stopped.
check test -z "$(grep -xF 'fb-test-reuse' "$FAKE_DIR/killed" || true)"
rm -f "$FAKE_DIR/pane_after_send"

# ---- the ledger catches a duplicate brief after /new ---- #

G=$(sed -n 's/^generation=\([0-9][0-9]*\)$/\1/p' "$WT_REUSE/.task.md" | tail -n 1)
ready_reuse
if bash "$TOOL" --root "$REPO" reuse test-reuse --assume-hour --submit-timeout 5 \
    --poll 0.5 >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
# Put the task back to the generation the successful send just used, so the
# next reuse composes byte-identical text; the ledger must stop it.
awk '!/^generation=[0-9][0-9]*$/' "$WT_REUSE/.task.md" >"$WT_REUSE/.task.md.tmp" &&
    mv "$WT_REUSE/.task.md.tmp" "$WT_REUSE/.task.md"
printf 'generation=%s\n' "$G" >>"$WT_REUSE/.task.md"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" reuse test-reuse --assume-hour \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/reuse.out")" 'refusing a duplicate brief'
check test ! -s "$FAKE_DIR/sent"
# Advance past the duplicate so the JSON success is a fresh generation.
awk '!/^generation=[0-9][0-9]*$/' "$WT_REUSE/.task.md" >"$WT_REUSE/.task.md.tmp" &&
    mv "$WT_REUSE/.task.md.tmp" "$WT_REUSE/.task.md"
printf 'generation=%s\n' "$((G + 1))" >>"$WT_REUSE/.task.md"

# ---- --json carries the same fields ---- #

ready_reuse
if bash "$TOOL" --root "$REPO" reuse test-reuse --assume-hour --json \
    --submit-timeout 5 --poll 0.5 >"$TMP/reuse.out" 2>"$TMP/reuse.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$(cat "$TMP/reuse.out")"
check contains "$(cat "$TMP/reuse.out")" '"name": "test-reuse"'
check contains "$(cat "$TMP/reuse.out")" '"generation": '
check contains "$(cat "$TMP/reuse.out")" '"issue": 2001'
check contains "$(cat "$TMP/reuse.out")" '"hour": "unknown"'
check contains "$(cat "$TMP/reuse.out")" '"sent": true'
check contains "$(cat "$TMP/reuse.out")" '"previous_result": '

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
NOW=$(date +%s)
set_hour test-reuse "$((NOW - 3700))" "$((NOW - 100))"
if bash "$TOOL" --root "$REPO" reuse test-reuse --json \
    >"$TMP/reuse.out" 2>"$TMP/reuse.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check json_ok "$(cat "$TMP/reuse.out")"
check contains "$(cat "$TMP/reuse.out")" '"hour": "expired"'
check contains "$(cat "$TMP/reuse.out")" '"sent": false'
check contains "$(cat "$TMP/reuse.out")" '"reason": "needs-new-hour"'

# ---- start --reuse is the warm pool's consumer (#130) ----

launch_warm() {
    rm -f "$FAKE_DIR/pane_after_send"
    printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    if FREEBUFF_START_JITTER=0 launch_brief "$1" "$2" --no-gh --keep-warm \
        >"$TMP/start.out" 2>&1; then
        rc=0
    else
        rc=$?
    fi
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    rm -f "$FAKE_DIR/turn_pane"
    return "$rc"
}

if launch_warm test-warm-reuse 2201; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_WARM="$REPO/.worktrees/test-warm-reuse"
check test -f "$WT_WARM/.supervisor-warm"
printf 'state=done\n' >"$WT_WARM/.agent-result"
ready_reuse
if bash "$TOOL" --root "$REPO" start --reuse test-warm-reuse --issue 2201 \
    --branch test/test-warm-reuse --submit-timeout 5 --ready-poll 0.5 --no-gh \
    >"$TMP/reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/reuse.out")" \
    'reuse=fb-test-warm-reuse generation=2 issue=2201 hour=active sent=yes'
check contains "$(last_literal)" 'Issue #2201'
check contains "$(cat "$WT_WARM/.task.md")" 'generation=2'
check test -f "$WT_WARM/.supervisor-warm"

# The same session and the same branch are required: a warm hold is not a
# shortcut across issues or across a branch it never had.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" start --reuse test-warm-reuse --issue 2202 \
    --branch test/test-warm-reuse >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'belongs to issue #2201, not #2202'
check test ! -s "$FAKE_DIR/sent"

if bash "$TOOL" --root "$REPO" start --reuse test-warm-reuse --issue 2201 \
    --branch test/other >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'is on branch test/test-warm-reuse, not test/other'
check test ! -s "$FAKE_DIR/sent"

if bash "$TOOL" --root "$REPO" start --reuse test-reuse --issue 2001 \
    --branch test/test-reuse >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'is not warm'
check test ! -s "$FAKE_DIR/sent"

# ---- the help names the verb and the alias ---- #

out=$(bash "$TOOL" --help 2>&1)
check contains "$out" 'spawn-freebuff-agent reuse NAME'
check contains "$out" 'alias for reuse'
check contains "$out" '--allow-issue-change'
check contains "$out" '--assume-hour'
