#!/usr/bin/env bash
# Area: the slot pool (#131) — stable slot worktrees whose checkout swaps
# between tasks, the seal gate, the review worktree spun out per task, the
# in-place branch swap and `pool status`.
#
# The assertions are made against a real temporary git repo (test/lib.sh's
# $REPO) and the fake tmux, so the checkout order is the filesystem's, not a
# sentence in the output.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
export FREEBUFF_START_JITTER=0
rm -f "$FAKE_DIR/ready_after" "$FAKE_DIR/pane_after_send" "$FAKE_DIR/turn_pane"
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear

last_literal() {
    awk -F'\t' '/\t-l\t/ { text = $(NF - 1) } END { print text }' "$FAKE_DIR/sent"
}

# ready_assign -> an idle pane whose Enter produces an accepted turn.
ready_assign() {
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/pane_after_send"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/killed"
}

assign() {
    bash "$TOOL" --root "$REPO" pool assign slot-1 "$@" --no-gh \
        --submit-timeout 5 --poll 0.5
}

# ---- the slot is created detached and assigned in place ---- #

SPOOL="$REPO/.worktrees/slot-1"
if bash "$TOOL" --root "$REPO" pool add --slots 1 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'slot=slot-1'
check contains "$(cat "$TMP/pool.out")" 'created=yes'
check contains "$(cat "$TMP/pool.out")" 'slots=1'
check test -d "$SPOOL"
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = HEAD

if bash "$TOOL" --root "$REPO" pool add --slots 1 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'created=no'

# The first assignment launches the TUI in the slot directory and sends the
# plain brief: there is no old conversation to clear with /new yet.
ready_assign
if assign --issue 2101 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'assigned=slot-1 task=issue-2101 issue=2101 branch=issue/2101 generation=1'
check contains "$(cat "$TMP/pool.out")" 'hour=unknown sent=yes'
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2101
check contains "$(cat "$FAKE_DIR/launch")" '--cwd'
check contains "$(last_literal)" 'Issue #2101'
check test "$(printf '%s' "$(last_literal)" | cut -c1-5)" != '/new '
check contains "$(cat "$SPOOL/.supervisor-slot")" 'task=issue-2101'
check contains "$(cat "$SPOOL/.supervisor-slot")" 'generation=1'

# ---- the second assignment: seal, checkout, review worktree ---- #

printf 'state=done\npr=https://example.test/pr/2101\n' >"$SPOOL/.agent-result"
OLD2101=$(git -C "$REPO" rev-parse issue/2101)
NOW=$(date +%s)
printf 'started_epoch=%s\nends_epoch=%s\n' "$((NOW - 3700))" "$((NOW - 100))" \
    >"$SPOOL/.supervisor-hour"
ready_assign
if assign --issue 2102 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'assigned=slot-1 task=issue-2102 issue=2102 branch=issue/2102 generation=1'
check contains "$(cat "$TMP/pool.out")" 'review=issue-2101'
check contains "$(cat "$TMP/pool.out")" 'hour=expired sent=yes'
# The content swap happened in the same directory: the slot's inode is still
# the one the TUI was started in.
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2102
check test -d "$REPO/.worktrees/issue-2101"
check test "$(git -C "$REPO/.worktrees/issue-2101" rev-parse --abbrev-ref HEAD)" = issue/2101
# The old head is unchanged unless the seal asked for a commit.
check test "$(git -C "$REPO" rev-parse issue/2101)" = "$OLD2101"
# Evidence moved to the review worktree, not left in the slot.
check test -f "$REPO/.worktrees/issue-2101/.agent-result"
check contains "$(cat "$REPO/.worktrees/issue-2101/.agent-result")" 'pr=https://example.test/pr/2101'
check test ! -e "$SPOOL/.agent-result"
check contains "$(cat "$REPO/.worktrees/issue-2101/.task.md")" '# Task: issue #2101'
check contains "$(cat "$SPOOL/.task.md")" '# Task: issue #2102'
# The still-live TUI got a literal /new and a fresh brief.
check test "$(printf '%s' "$(last_literal)" | cut -c1-5)" = '/new '
check contains "$(last_literal)" 'Issue #2102'
check contains "$(last_literal)" 'generation=1'
# An expired hour is a new admission: a new window was recorded.
ends=$(sed -n 's/^ends_epoch=//p' "$SPOOL/.supervisor-hour")
check test "$ends" -gt "$(date +%s)"

WR2101="$REPO/.worktrees/issue-2101"
out=$(bash "$TOOL" --root "$REPO" status slot-1 --no-gh)
check contains "$out" 'slot=yes'
check contains "$out" 'task=issue-2102 generation=1'
out=$(bash "$TOOL" --root "$REPO" status issue-2101 --no-gh)
check contains "$out" 'slot=no'
check contains "$out" 'task=issue-2101 generation=1'
check contains "$out" 'state=done'

# ---- a dirty slot is refused by default, and --seal=commit records it ---- #

printf 'scrap\n' >>"$SPOOL/README.md"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/killed"
if assign --issue 2103 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/pool.out")" 'uncommitted changes'
check contains "$(cat "$TMP/pool.out")" '--seal=commit'
check test ! -s "$FAKE_DIR/sent"
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2102
check test ! -e "$REPO/.worktrees/issue-2102"

ready_assign
if assign --issue 2103 --seal=commit >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'seal=commit'
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2103
check test -d "$REPO/.worktrees/issue-2102"
WR2102="$REPO/.worktrees/issue-2102"
check test "$(git -C "$WR2102" log -1 --format=%s)" = \
    'wip: issue-2102 (sealed for slot reuse)'
check contains "$(cat "$WR2102/README.md")" 'scrap'
check test "$(git -C "$WR2102" rev-parse --abbrev-ref HEAD)" = issue/2102

# After two assignments the pool is one live slot plus two review worktrees:
# the main worktree, the slot and the two review worktrees, and nothing per
# assignment beyond them. The count is over this area's own paths, because
# every area shares lib.sh's temp repo and the earlier ones leave worktrees
# behind: an unfiltered count only holds when this file runs alone.
trees=$(git -C "$REPO" worktree list --porcelain |
    grep -c -e "^worktree $REPO\$" -e '/\.worktrees/slot-1$' \
        -e '/\.worktrees/issue-2101$' -e '/\.worktrees/issue-2102$')
check test "$trees" -eq 4
for branch in issue/2101 issue/2102 issue/2103; do
    check git -C "$REPO" show-ref --verify --quiet "refs/heads/$branch"
done

# ---- a working slot, an overlay and a released pane take no keys ---- #

printf '%s\n' "$BUSY_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if assign --issue 2104 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/pool.out")" 'is working, not idle/done/blocked/failed'
check contains "$(cat "$TMP/pool.out")" 'no keys were sent'
check test ! -s "$FAKE_DIR/sent"
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2103

printf '%s\n' "$REFUSED_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if assign --issue 2104 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/pool.out")" 'overlay'
check test ! -s "$FAKE_DIR/sent"

printf '%s\n' "$RELEASED_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if assign --issue 2104 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/pool.out")" 'released-session overlay'
check test ! -s "$FAKE_DIR/sent"

# ---- the same branch is a generation bump, not a second review tree ---- #

ready_assign
if assign --issue 2103 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'generation=2'
check contains "$(cat "$TMP/pool.out")" 'review=none'
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2103
check test ! -e "$REPO/.worktrees/issue-2103"

# ---- pool status is the slot view ---- #

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
out=$(bash "$TOOL" --root "$REPO" pool status)
check contains "$out" 'SLOT'
check test "$(printf '%s\n' "$out" | awk '$1 == "slot-1" { print $2 }')" = issue-2103
check test "$(printf '%s\n' "$out" | awk '$1 == "slot-1" { print $4 }')" = 2
check test "$(printf '%s\n' "$out" | awk '$1 == "slot-1" { print $5 }')" = idle
check contains "$out" 'slots=1'
out=$(bash "$TOOL" --root "$REPO" pool status --json)
check json_ok "$out"
check contains "$out" '"slot": "slot-1"'
check contains "$out" '"task": "issue-2103"'
check contains "$out" '"generation": 2'

# ---- sessions --json carries the slot, task and generation ---- #

out=$(bash "$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'slot=slot-1 task=issue-2103 generation=2 warm=no'
out=$(bash "$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"name": "slot-1"'
check contains "$out" '"slot": true'
check contains "$out" '"task": "issue-2103"'
check contains "$out" '"name": "issue-2101"'
check contains "$out" '"slot": false'
check contains "$out" '"task": "issue-2101"'

# ---- stop keeps the slot and the next assign relaunches it ---- #

if bash "$TOOL" --root "$REPO" stop slot-1 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -d "$SPOOL"
check git -C "$REPO" show-ref --verify --quiet refs/heads/issue/2103
out=$(bash "$TOOL" --root "$REPO" pool status)
check contains "$out" 'stopped'

ready_assign
if assign --issue 2104 >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/pool.out")" 'assigned=slot-1 task=issue-2104'
check contains "$(cat "$FAKE_DIR/launch")" '--cwd'
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2104
check test -d "$REPO/.worktrees/issue-2103"

# ---- a retry of an old issue gets a fresh branch in the slot ---- #

# issue/2101 is still checked out in its review worktree, so the slot cannot
# take it; it gets issue/2101-r2 and the review worktree is left alone.
ready_assign
if assign --issue 2101 --prompt 'retry issue 2101 in the slot' \
    >"$TMP/pool.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(git -C "$SPOOL" rev-parse --abbrev-ref HEAD)" = issue/2101-r2
check test "$(git -C "$WR2101" rev-parse --abbrev-ref HEAD)" = issue/2101
check contains "$(cat "$TMP/pool.out")" 'review=issue-2104'
check test -d "$REPO/.worktrees/issue-2104"

# ---- the help names the pool verbs ---- #

out=$(bash "$TOOL" --help 2>&1)
check contains "$out" 'spawn-freebuff-agent pool add'
check contains "$out" 'spawn-freebuff-agent pool assign'
check contains "$out" 'spawn-freebuff-agent pool status'
check contains "$out" '--slot N'

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear
