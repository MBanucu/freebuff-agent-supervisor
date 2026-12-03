#!/usr/bin/env bash
# Area: autostop, gc, the session inventory, graceful stop and capacity.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# One commit on main before the branch exists, so the branch point has a
# generation behind it. The done check must name only the best common ancestor
# the branch and main share, and an older commit they also share is what tells
# the two apart (#229).
if [ ! -d "$WT" ]; then
    printf 'earlier\n' >"$REPO/earlier.txt"
    git -C "$REPO" add earlier.txt
    git -C "$REPO" commit -qm 'test: earlier main work'
fi

# No session, no result and no readiness opt-in: a launch that cannot take
# input fails fast instead of polling the whole readiness window.
[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
rm -f "$WT/.agent-result" "$WT/.supervisor.log" "$WT/.refusal"
rm -f "$FAKE_DIR/ready" "$FAKE_DIR/ready_after" "$FAKE_DIR/pane_after_send"
fake_clear

# autostop: idle agent is stopped exactly once and evidence is kept
fake_session test-999 "$IDLE_PANE"
if "$TOOL" --root "$REPO" autostop test-999 --idle-seconds 0 --poll 0 \
    --timeout 10 >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
check test "$(grep -c . "$FAKE_DIR/killed")" = 1
check test -f "$WT/.supervisor.log"
check contains "$(cat "$WT/.supervisor.log")" 'reason=idle'
check contains "$(cat "$WT/.supervisor.log")" 'pane:'
check test -d "$WT"
check test "$(git -C "$WT" branch --show-current)" = test/999
check test -z "$(git -C "$WT" status --short)"

# gc: a busy session is skipped and dry-run changes nothing
fake_session test-999 "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --dry-run)
check contains "$out" 'skip name=test-999 reason=busy'
check test ! -s "$FAKE_DIR/killed"

# gc: an idle past the threshold is reported, not stopped, in dry-run
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 7200))"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --dry-run)
check contains "$out" 'would-stop name=test-999 reason=idle'
check test ! -s "$FAKE_DIR/killed"

# gc: a done session is stopped and evidence appended, but the cleanup
# command is opt-in: the default run offers no way to lose the worktree
printf 'state=done\npr=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1)
check contains "$out" 'stop name=test-999 reason=done'
check test -z "$(printf '%s\n' "$out" | grep 'cleanup=' || true)"
check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
check test -d "$WT"
check contains "$(cat "$WT/.supervisor.log")" 'reason=done'

# gc: --prune-worktrees prints what it would remove, and removes nothing
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --prune-worktrees --dry-run)
check contains "$out" 'would-stop name=test-999 reason=done'
check contains "$out" 'would-prune name=test-999 cleanup=git worktree remove .worktrees/test-999'
check test -d "$WT"
rm -f "$WT/.agent-result"

# gc: a refused session is stopped, but its worktree is never offered for
# pruning: the branch was never pushed and may hold the only copy of the work
printf 'concurrent-session limit\n' >"$WT/.refusal"
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --prune-worktrees)
check contains "$out" 'stop name=test-999 reason=refused'
check test -z "$(printf '%s\n' "$out" | grep 'cleanup=' || true)"
check test -d "$WT"
check test ! -f "$WT/.refusal"

# gc: a session whose worktree is gone only holds a slot, so plain gc stops
# it; --all is no longer needed to free a merged run
printf 'fb-ghost\n' >"$FAKE_DIR/session"
printf 'Enter a coding task\n' >"$FAKE_DIR/pane"
printf '%s\n' "$(date +%s)" >"$FAKE_DIR/activity"
: >"$FAKE_DIR/killed"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --dry-run)
check contains "$out" 'would-stop name=ghost reason=orphan'
check test ! -s "$FAKE_DIR/killed"

out=$("$TOOL" --root "$REPO" gc --idle-hours 1)
check contains "$out" 'stop name=ghost reason=orphan'
check grep -qxF 'fb-ghost' "$FAKE_DIR/killed"
check test -f "$REPO/.worktrees/.orphans.log"
check contains "$(cat "$REPO/.worktrees/.orphans.log")" 'reason=orphan'
# the old flag still parses
printf 'fb-ghost\n' >"$FAKE_DIR/session"
out=$("$TOOL" --root "$REPO" gc --all --idle-hours 1 --dry-run)
check contains "$out" 'would-stop name=ghost reason=orphan'

# gc: a worktree whose session is gone has no pane left to record, so the
# writer its pid file still names is offered for reaping; one whose session is
# still live is recording and is left alone (#276). The pid is never signalled
# by --dry-run, so a made-up one is enough to check the decision.
fake_session test-999 "$IDLE_PANE"
mkdir -p "$REPO/.worktrees/test-writer"
printf '999999\n' >"$REPO/.worktrees/test-writer/.supervisor-record.pid"
printf '999998\n' >"$WT/.supervisor-record.pid"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --dry-run)
check contains "$out" 'would-reap-writer name=test-writer'
check test -z "$(printf '%s\n' "$out" |
    grep 'would-reap-writer name=test-999' || true)"
rm -f "$WT/.supervisor-record.pid"
rm -rf "$REPO/.worktrees/test-writer"


# ---- session inventory (#11) ----

fake_session test-999 "$IDLE_PANE"
printf 'state=blocked\n' >"$WT/.agent-result"
fake_add_session ghost
# no autostop has been recorded yet: the watcher is `-`, and null in JSON
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $4 }')" = -
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"watcher": null'
printf 'autostop=pid:%s\n' "$$" >>"$WT/.supervisor.log"

out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'WORKTREE'
check contains "$out" 'RESULT'
check contains "$out" 'BRANCH'
check test "$(printf '%s\n' "$out" | grep -c '^test-999')" = 1
check test "$(printf '%s\n' "$out" | grep -c '^ghost')" = 1
# columns: NAME STATE IDLE WATCHER WORKTREE RESULT CHECK BRANCH
check test "$(printf '%s\n' "$out" | awk '$1 == "ghost" { print $5 }')" = missing
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $5 }')" = yes
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $4 }')" = "pid:$$"
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $6 }')" = blocked
# a live session whose result file is terminal shows no idle (#57)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $3 }')" = -
check test "$(printf '%s\n' "$out" | awk '$1 == "ghost" { print $3 }')" != -
check contains "$out" 'sessions=2 running=2 worktrees=1 orphans=1'

# the HOURS column: a live reading, then the ledger with its age and source,
# then - (#108, #393)
check contains "$out" 'HOURS'
rm -f "$REPO/.supervisor-hours"
fake_session test-999 "$HOURS_FOOTER_PANE"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $NF }')" = 3/4
# A reading made from the pane this run gives no source, because it is not a
# cached observation of some other moment.
check test -z "$(printf '%s\n' "$out" | grep -F 'source=' || true)"
printf 'ts=%s hours=1/2 source=panel session=fb-old\n' \
    "$(($(date +%s) - 2820))" >"$REPO/.supervisor-hours"
fake_clear
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $(NF-2), $(NF-1), $NF }')" = '1/2 age=47m source=panel'
# An account line in the ledger is the account's own figure, labelled with the
# source the ledger recorded.
printf 'ts=%s hours=21/21 source=account session=-\n' \
    "$(($(date +%s) - 120))" >"$REPO/.supervisor-hours"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $(NF-2), $(NF-1), $NF }')" = '21/21 age=2m source=account'
rm -f "$REPO/.supervisor-hours"
# restore the inventory the next checks read
fake_session test-999 "$IDLE_PANE"
fake_add_session ghost

# the MODEL column and its JSON object: what start recorded at launch (#136)
printf '2026-01-01T00:00:00Z model=DeepSeek V4.1 Flash Fast price=free elapsed=1.2s session=fb-test-999\n' \
    >>"$WT/.supervisor.log"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'MODEL'
check contains "$out" 'DeepSeek V4.1 Flash Fast (free)'
# a row with no recorded model says so, and WAKE/WARM/HOURS stay the last three
check test "$(printf '%s\n' "$out" | awk '$1 == "ghost" { print $9 }')" = -
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $(NF-2) }')" = -
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"model": {'
check contains "$out" '"name": "DeepSeek V4.1 Flash Fast",'
check contains "$out" '"hours": "free"'
# status prints the same evidence, and a failed picker attempt is not a model
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'model=DeepSeek V4.1 Flash Fast hours=free'
printf '2026-01-01T00:00:01Z model=no want=flash reason=resolve elapsed=0.1s session=fb-test-999\n' \
    >>"$WT/.supervisor.log"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"name": "DeepSeek V4.1 Flash Fast",'
# the failed line adds no second model= row: the choice is still the one
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check test "$(printf '%s\n' "$out" | grep -c '^model=')" = 1

# ---- the result check (#310) ----
# A done names a commit, and the tool can prove it against the worktree the
# result sits in instead of trusting the prose: the branch point it left main
# is the fabricated case, a commit another branch owns is not this branch's,
# and a commit this branch made is a done a reviewer can start from.
base_sha=$(git -C "$WT" merge-base HEAD main || true)
base_sha=${base_sha:0:7}
printf 'state=done\ncommit=%s\n' "$base_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = commit-is-base
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=done'
check contains "$out" 'result_check=commit-is-base'
check contains "$out" 'reason=commit '"$base_sha"' is the branch point with main'

printf 'own work\n' >"$WT/own.txt"
git -C "$WT" add own.txt
git -C "$WT" commit -qm 'test: own work'
own_sha=$(git -C "$WT" rev-parse --short HEAD)
printf 'state=done\ncommit=%s\n' "$own_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = ok
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check contains "$out" '"result_check": "ok"'
check contains "$out" '"result_check_reason": null'
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
# an ok is the whole line: no reason= suffix, and reason= elsewhere in the
# status (a reuse source, a refuted claim) is not this line's
check test "$(printf '%s\n' "$out" | grep -c '^result_check=ok$')" = 1

# Only the best common ancestor is the fabricated done. Once main moves on,
# the branch point is still where the branch left it, and an older commit both
# sides share is this branch's own history: a check that asked only "is it an
# ancestor of main too" would call it the branch point and lose the row. The
# short form is deliberate: the result file may name a prefix.
git -C "$REPO" checkout -q main
printf 'moved\n' >"$REPO/moved.txt"
git -C "$REPO" add moved.txt
git -C "$REPO" commit -qm 'test: main moved on'
root_sha=$(git -C "$REPO" rev-list --max-parents=0 main)
printf 'state=done\ncommit=%s\n' "${root_sha:0:7}" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = ok
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check contains "$out" '"result_check": "ok"'
# The commit main moved to is not on the branch at all.
main_sha=$(git -C "$REPO" rev-parse --short main)
printf 'state=done\ncommit=%s\n' "$main_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = commit-not-on-branch
# The branch point main moved away from is still the branch point.
base_sha=$(git -C "$WT" merge-base HEAD main)
printf 'state=done\ncommit=%s\n' "${base_sha:0:7}" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = commit-is-base

# The check reads a working tree's tip from its gitdir, and falls back to the
# per-row check for a worktree it cannot read that way: a HEAD naming a ref
# that does not exist still answers, and answers what status says.
own_sha=$(git -C "$WT" rev-parse --short HEAD)
WT_GITDIR=$(sed -n 's/^gitdir: //p' "$WT/.git")
printf 'ref: refs/heads/test/from-gitdir\n' >"$WT_GITDIR/HEAD"
printf 'state=done\ncommit=%s\n' "$own_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
row_check=$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')
check test -n "$row_check"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" "result_check=$row_check"
git -C "$WT" checkout -q test/999

# A commit another branch owns resolves in the repo but not in this branch's
# history, so the result names work the reviewer will never find here.
git -C "$REPO" checkout -q -b other main
printf 'other work\n' >"$REPO/other.txt"
git -C "$REPO" add other.txt
git -C "$REPO" commit -qm 'test: other work'
other_sha=$(git -C "$REPO" rev-parse --short HEAD)
git -C "$REPO" checkout -q main
printf 'state=done\ncommit=%s\n' "$other_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $7 }')" = commit-not-on-branch
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=done'
check contains "$out" 'result_check=commit-not-on-branch'
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check contains "$out" '"result_check": "commit-not-on-branch"'
check contains "$out" '"result_check_reason": "commit '"$other_sha"' is not an ancestor of the branch tip"'

# A result with no commit at all claims a finish it cannot name.
printf 'state=done\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'result_check=no-commit'

# Existing and on the branch is not the same as adding something (#360): a
# commit whose patch the base already has, and a branch that never left the
# base, both merge nothing even though the named commit resolves.
git -C "$REPO" checkout -q main
git -C "$REPO" cherry-pick "$(git -C "$WT" rev-parse HEAD)" >/dev/null
printf 'state=done\ncommit=%s\n' "$own_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'result_check=commit-already-merged'
check contains "$out" 'the PR would merge nothing'
git -C "$WT" reset -q --hard main
printf 'state=done\ncommit=%s\n' "$(git -C "$REPO" rev-parse --short HEAD~1)" \
    >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'result_check=no-own-commits'
check contains "$out" 'no commits of its own on top of'

# A blocked result claims no finish, so there is nothing to check and `state`
# is the only word: the check never changes it.
printf 'state=blocked\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=blocked'
check test -z "$(printf '%s\n' "$out" | grep -F 'result_check=' || true)"

# ---- the phased --json-lines stream (#240, #443) ----
# Phase 1 is file reads only, phase 2 the tmux inventory and the local fields,
# phase 3 git and the network (gh), and phase 4 the per-row pane read. The
# fakes record what ran, so the contract is pinned rather than timed. A repo
# of its own keeps this area's inventory unchanged, and the shared fake tmux is
# put back afterwards.
merge_ok() {
    # merge_ok JSON STREAM -> 0 when the row lines and the patches together
    # carry every field of `--json` with the same value. python3 parses both
    # when it is there; without it the field names still have to agree, which
    # is the structural half of the same promise.
    local json=$1 stream=$2
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$json" "$stream" <<'PY'
import json
import sys

rows = json.loads(sys.argv[1])
merged = {}
for line in sys.argv[2].splitlines():
    obj = json.loads(line)
    kind = obj.get("type")
    if kind == "row":
        row = dict(obj)
        row.pop("type", None)
        merged[obj["name"]] = row
    elif kind == "patch":
        merged.setdefault(obj["name"], {})[obj["field"]] = obj["value"]
for row in rows:
    got = merged.get(row["name"])
    if got is None:
        sys.exit("no streamed row for %s" % row["name"])
    for key, want in row.items():
        if got.get(key) != want:
            sys.exit("%s.%s: streamed %r, --json %r" %
                     (row["name"], key, got.get(key), want))
sys.exit(0)
PY
        return
    fi
    local stream_fields json_fields
    stream_fields=$(printf '%s\n' "$stream" | awk -F'"' '
        $4 == "row" {
            print "name"; print "source"; print "worktree"; print "result"
            print "checks"; print "checks_job"
            print "slot"; print "task"; print "generation"
            print "hours.value"; print "hours.age_seconds"; print "hours.source"
            next
        }
        $4 == "patch" {
            if ($14 == "model") { print "model.name"; print "model.hours"; next }
            if ($14 == "hours") next
            print $14
        }' | LC_ALL=C sort -u)
    json_fields=$(printf '%s\n' "$json" | awk '
        /^    "[a-z_]+": \{$/ {
            key = $0
            sub(/^    "/, "", key); sub(/": \{$/, "", key)
            nest = key
            next
        }
        /^    \},?$/ { nest = ""; next }
        nest != "" && /^      "[a-z_]+":/ {
            key = $0
            sub(/^      "/, "", key); sub(/":.*$/, "", key)
            print nest "." key
            next
        }
        /^    "[a-z_]+": / {
            key = $0
            sub(/^    "/, "", key); sub(/":.*$/, "", key)
            print key
        }' | LC_ALL=C sort -u)
    [ "$stream_fields" = "$json_fields" ]
}

SREPO="$TMP/stream-repo"
mkdir -p "$SREPO"
git -C "$SREPO" init -q
git -C "$SREPO" config user.email test@example.invalid
git -C "$SREPO" config user.name Test
git -C "$SREPO" config commit.gpgsign false
printf 'x\n' >"$SREPO/README.md"
git -C "$SREPO" add README.md
git -C "$SREPO" commit -qm init
git -C "$SREPO" branch -M main
git -C "$SREPO" remote add origin https://github.com/owner/stream.git
SLIVE="$SREPO/.worktrees/stream-live"
SQUIET="$SREPO/.worktrees/stream-quiet"
git -C "$SREPO" worktree add -q "$SLIVE" -b test/live
git -C "$SREPO" worktree add -q "$SQUIET" -b test/quiet
printf 'state=done\n' >"$SLIVE/.agent-result"
printf '2026-01-01T00:00:00Z model=DeepSeek V4.1 Flash Fast price=free elapsed=1.2s session=fb-stream-live\n' \
    >"$SLIVE/.supervisor.log"
printf 'started_epoch=0\nends_epoch=3600\nstarted_at=1970-01-01T00:00:00Z\nends_at=1970-01-01T01:00:00Z\n' \
    >"$SLIVE/.supervisor-hour"
printf 'warm=yes\n' >"$SLIVE/.supervisor-warm"
printf 'ts=0 hours=3/4 source=footer session=fb-stream-live\n' >"$SREPO/.supervisor-hours"
printf '=== 2026-01-01T00:00:00Z stop name=stream-quiet reason=idle session=fb-stream-quiet ===\n' \
    >"$SQUIET/.supervisor.log"
printf 'dirty\n' >"$SQUIET/dirty.txt"
printf 'test/live\t9\thttps://example.test/pr/9\tOPEN\ttest live\n' >"$FAKE_GH_PR_LIST"
fake_session stream-live "$HOURS_FOOTER_PANE" 0
fake_add_session ghost
fake_clock 0

# A recording git wrapper: phase 1 must not call git, and that is the
# contract the check pins.
REAL_GIT=$(command -v git)
mkdir -p "$TMP/git-bin"
cat >"$TMP/git-bin/git" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$TMP/git-calls"
exec "$REAL_GIT" "\$@"
FAKE
chmod +x "$TMP/git-bin/git"
SPATH="$TMP/git-bin:$FAKE_CLOCK_BIN:$PATH"

: >"$TMP/git-calls"
: >"$GH_LOG"
: >"$FAKE_DIR/tmux.log"
rows1=$(PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 1)
check test ! -s "$TMP/git-calls"
check test ! -s "$GH_LOG"
check test ! -s "$FAKE_DIR/tmux.log"
check test "$(printf '%s\n' "$rows1" | grep -c '"type": "row"')" = 2
check test -z "$(printf '%s\n' "$rows1" | grep '"type": "patch"' || true)"
check contains "$rows1" '"name": "stream-live"'
check contains "$rows1" '"worktree": "yes"'
check contains "$rows1" '"result": "done"'
check contains "$rows1" '"sessions": 2'

: >"$TMP/git-calls"
: >"$GH_LOG"
: >"$FAKE_DIR/tmux.log"
rows2=$(PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 2)
check test -s "$FAKE_DIR/tmux.log"
check test ! -s "$GH_LOG"
check test -z "$(printf '%s\n' "$rows2" | grep '"type": "row"' || true)"
check contains "$rows2" '"name": "ghost"'
check contains "$rows2" '"field": "branch"'
check contains "$rows2" '"field": "state"'
check contains "$rows2" '"sessions": 3'
# the stalled overlay is the one git call, and it is phase 3
check test "$(printf '%s\n' "$rows2" | awk -F'"' '$4 == "patch" && $8 == "stream-quiet" && $14 == "state" { v = $18 } END { print v }')" = stopped
# Phase 2 asks git nothing at all: the branch is the worktree's gitdir HEAD
# read as a file (#230), and the stalled tree's one `git status` is phase 3.
check test ! -s "$TMP/git-calls"
# Phase 2 names a live row but does not read its pane (#443): state, idle and
# the pane hours are phase 4's, so a fill-in that leaves 4 out pays no capture
# per live row. The live row's phase-2 state is unread, not guessed.
check test "$(grep -c '^capture-pane$' "$FAKE_DIR/tmux.log" || true)" = 0
check contains "$rows2" '"name": "stream-live", "phase": 2, "field": "state", "value": null}'

: >"$TMP/git-calls"
: >"$GH_LOG"
: >"$FAKE_DIR/tmux.log"
rows3=$(PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 3)
check test -s "$GH_LOG"
check test ! -s "$FAKE_DIR/tmux.log"
check test -z "$(printf '%s\n' "$rows3" | grep '"type": "row"' || true)"
check contains "$rows3" '"field": "pr"'
check contains "$rows3" 'https://example.test/pr/9'
check contains "$rows3" '"field": "hour"'
check contains "$rows3" '"sessions": 2'

all=$(PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines)
check test "$(printf '%s\n' "$all" | grep -c '"type": "row"')" = 3
bad=0
while IFS= read -r line; do
    [ -n "$line" ] || continue
    json_ok "$line" || bad=$((bad + 1))
done <<<"$all"
check test "$bad" -eq 0
# every row line comes before any patch for that name
check test "$(printf '%s\n' "$all" | awk -F'"' '
    $4 == "row" { seen[$8] = 1; next }
    $4 == "patch" && !($8 in seen) { bad = 1 }
    END { printf "%s", bad + 0 }')" = 0
# The stream is one row at a time (#443): a row's phase-2 patches are not split
# by another row's, and no row's phase-3 or phase-4 patch precedes its own
# phase-2 patch. A phase-4 patch is also never in front of its own phase 3.
check test "$(printf '%s\n' "$all" | awk -F'"' '
    $4 == "patch" {
        name = $8
        phase = $11
        gsub(/[^0-9]/, "", phase)
        if (phase == 2) {
            if (last2 != "" && last2 != name && (name in any2)) bad = 1
            last2 = name
            any2[name] = 1
        }
        if (phase == 3 && !(name in any2)) bad = 1
        if (phase == 4 && (!(name in any2) || !(name in any3))) bad = 1
        if (phase == 3) any3[name] = 1
    }
    END { printf "%s", bad + 0 }')" = 0
check contains "$(printf '%s\n' "$all" | tail -n 1)" '"type": "done"'
check test "$(printf '%s\n' "$all" | tail -n 1 | sed -n 's/.*"sessions": \([0-9]*\).*/\1/p')" = 3
check test "$(printf '%s\n' "$all" | awk -F'"' '$4 == "patch" && $8 == "stream-quiet" && $14 == "state" { v = $18 } END { print v }')" = stalled

# --json is untouched, and the phases together carry its fields and values
json=$(PATH="$FAKE_CLOCK_BIN:$PATH" "$TOOL" --root "$SREPO" sessions --json)
check json_ok "$json"
check merge_ok "$json" "$all"
check contains "$json" '"name": "stream-live"'

: >"$TMP/git-calls"
: >"$GH_LOG"
: >"$FAKE_DIR/tmux.log"
rows4=$(PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 4)
check test ! -s "$TMP/git-calls"
check test ! -s "$GH_LOG"
check test "$(grep -c '^capture-pane$' "$FAKE_DIR/tmux.log" || true)" -ge 1
check test -z "$(printf '%s\n' "$rows4" | grep '"type": "row"' || true)"
check test -z "$(printf '%s\n' "$rows4" | grep -E '"phase": [23]' || true)"
# The live row's state and hours are that row's now, and the patches say they
# are phase 4's rather than a phase-2 guess (#443). The state is the result
# file's `done`, which the classifier reads only in phase 4; the hours are the
# pane's footer fraction, which only a capture can answer.
check contains "$rows4" '"name": "stream-live", "phase": 4, "field": "state", "value": "done"}'
check contains "$rows4" '"name": "stream-live", "phase": 4, "field": "hours", "value": {"value": "3/4"'
check test "$(printf '%s\n' "$rows4" | tail -n 1 | sed -n 's/.*"sessions": \([0-9]*\).*/\1/p')" = 3

# the flags that cannot be combined, and the phase that does not exist
if "$TOOL" --root "$SREPO" sessions --json --phases 1 >"$TMP/ph.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/ph.out")" '--phases needs --json-lines'
if "$TOOL" --root "$SREPO" sessions --json --json-lines >"$TMP/ph.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/ph.out")" 'exclusive'
if "$TOOL" --root "$SREPO" sessions --json-lines --phases 5 >"$TMP/ph.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/ph.out")" 'unknown phase'

# an empty inventory is a legal stream: just the summary
mkdir -p "$TMP/stream-empty"
out=$(PATH="$FAKE_CLOCK_BIN:$PATH" "$TOOL" --root "$TMP/stream-empty" sessions --json-lines --phases 1)
# The summary keeps one shape: the root checkout's reading is null here because
# no phase read it (#402), rather than the key being absent, and the slot count
# is the read's own zero rather than a missing key (#493).
check test "$out" = \
    '{"type": "done", "sessions": 0, "active": 0, "seconds": 0, "root": null, "root_behind": null, "slots": 0, "probe": null, "strikes": null, "reset_at": null}'

# FREEBUFF_DEBUG=1 is the read's instrument (#509): one line per phase boundary
# that ran, then the total, on stderr -- and nothing on stdout, in --json or in
# the table, because an instrument that moves the answer it measures is not one.
# The switch is silent when it is off, so a caller who never asked sees the
# same read as before.
PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 1 \
    >"$TMP/dbg.off.out" 2>"$TMP/dbg.off.err"
FREEBUFF_DEBUG=1 PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json-lines --phases 1 \
    >"$TMP/dbg.on.out" 2>"$TMP/dbg.on.err"
check test ! -s "$TMP/dbg.off.err"
check test "$(cat "$TMP/dbg.on.out")" = "$(cat "$TMP/dbg.off.out")"
check contains "$(cat "$TMP/dbg.on.err")" 'sessions: phase=0 ms='
check contains "$(cat "$TMP/dbg.on.err")" 'sessions: phase=1 ms='
check test -z "$(grep -E 'phase=[234]' "$TMP/dbg.on.err" || true)"
check contains "$(cat "$TMP/dbg.on.err")" 'sessions: total ms='
# The row count of a phase is the rows that phase ran for, so it matches the
# `row` lines the same read painted rather than a second count of its own.
check test "$(sed -n 's/^sessions: phase=1 ms=[0-9]* cpu=[0-9]* rows=\([0-9]*\)$/\1/p' "$TMP/dbg.on.err")" \
    = "$(grep -c '"type": "row"' "$TMP/dbg.on.out" || true)"
# Wall and CPU are the two clocks a phase is judged by (#513): a slow phase that
# waited shows ms well above cpu, and CPU can never exceed the wall it ran in.
check test "$(sed -n 's/^sessions: phase=1 ms=\([0-9]*\) cpu=\([0-9]*\) rows=[0-9]*$/\1 \2/p' "$TMP/dbg.on.err" |
    awk '{ print ($2 <= $1 + 1000) ? "ok" : "cpu>ms" }')" = ok
check test "$(grep -c '^sessions: total ms=[0-9]* cpu=[0-9]* rows=' "$TMP/dbg.on.err" || true)" = 1
# A full read reports every phase, and --json is byte for byte the document it
# is without the switch: the timing is a diagnosis on stderr, never a field.
PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json >"$TMP/dbgjson.off" 2>/dev/null
FREEBUFF_DEBUG=1 PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --json \
    >"$TMP/dbgjson.on" 2>"$TMP/dbgjson.err"
check test "$(cat "$TMP/dbgjson.on")" = "$(cat "$TMP/dbgjson.off")"
check contains "$(cat "$TMP/dbgjson.err")" 'sessions: phase=4 ms='
check contains "$(cat "$TMP/dbgjson.err")" 'sessions: total ms='
# The table keeps its own lines: no debug line is ever painted into them.
FREEBUFF_DEBUG=1 PATH="$SPATH" "$TOOL" --root "$SREPO" sessions --no-gh \
    >"$TMP/dbgtab.out" 2>"$TMP/dbgtab.err"
check test -z "$(grep 'phase=' "$TMP/dbgtab.out" || true)"
check contains "$(cat "$TMP/dbgtab.err")" 'sessions: total ms='

# ---- a long table keeps the live rows on top (#559) ----
# Sixty stopped worktrees and two live sessions: the table sorts live first,
# marks them with `*`, --live keeps exactly those two and --json reports the
# table-wide count instead of making the reader recount. A bare status answers
# with the live set rather than a usage error.
LIVE_ROOT="$TMP/live-root"
mkdir -p "$LIVE_ROOT/.worktrees"
for n in $(seq 1 60); do
    mkdir -p "$LIVE_ROOT/.worktrees/stop-$n"
    printf 'state=done\n' >"$LIVE_ROOT/.worktrees/stop-$n/.agent-result"
done
mkdir -p "$LIVE_ROOT/.worktrees/live-a" "$LIVE_ROOT/.worktrees/live-b"
fake_clear
fake_session live-a "$IDLE_PANE"
fake_add_session live-b
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" sessions --no-gh)
check test "$(printf '%s\n' "$out" | sed -n '2,3p' | awk '{print $1}')" = "$(printf 'live-a\nlive-b')"
check test "$(printf '%s\n' "$out" | sed '1d;$d' | awk '$(NF-3) == "*"' | wc -l | tr -d ' ')" = 2
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" sessions --no-gh --live)
check test "$(printf '%s\n' "$out" | sed '1d;$d' | grep -c .)" = 2
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" sessions --no-gh --limit 3)
check test "$(printf '%s\n' "$out" | sed '1d;$d' | grep -c .)" = 3
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" sessions --json --no-gh)
check contains "$out" '"active": 2'
check json_ok "$out"
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" status --no-gh)
check test "$(printf '%s\n' "$out" | grep -c '^name=')" = 2
check contains "$out" 'name=live-a'
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" status --json --no-gh)
check contains "$out" '"active": 2'
check json_ok "$out"
fake_clear
fake_session live-a "$IDLE_PANE"
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" status --no-gh)
check contains "$out" 'name=live-a'
fake_clear
out=$(PATH="$SPATH" "$TOOL" --root "$LIVE_ROOT" status --no-gh)
check contains "$out" 'status: no live sessions'

# ---- the stalled probe's cache (#528) ----
# On this tree's phone mount one `git status` in a worktree measured 16 s, and
# phase 3 pays it once per row an idle stop left with no result, which is what
# made a 254-worktree listing minutes long. The verdict is kept beside the stop
# line it was read for; this check pins the cost shape devicelessly, without
# needing this phone: two roots of the same shape and different sizes, each
# listed twice, and the second listing of the larger one makes no more git
# calls than the second listing of the smaller one. A per-row call shows up as
# delta calls whatever a mount costs.
cache_root() {
    # cache_root DIR N -> a root of N rows, each a real worktree with
    # uncommitted work, an idle stop and no result: the state whose probe used
    # to cost one `git status` per row.
    local dir=$1 n=${2:-0} i=0 wt
    rm -rf "$dir"
    git init -q "$dir"
    git -C "$dir" -c user.email=a@b -c user.name=a \
        commit -q --allow-empty -m init
    while [ "$i" -lt "$n" ]; do
        i=$((i + 1))
        wt="$dir/.worktrees/row-$i"
        git -C "$dir" worktree add -q --detach "$wt" HEAD
        printf '# Task: issue #%s - cached row\n\nRepo: x\n\nBranch: `test/row-%s` (based on `main`)\n' \
            "$i" "$i" >"$wt/.task.md"
        printf '=== 2026-01-01T00:00:00Z stop name=row-%s reason=idle session=fb-row-%s ===\n' \
            "$i" "$i" >"$wt/.supervisor.log"
        printf 'dirty\n' >"$wt/dirty.txt"
    done
}

REAL_GIT=${REAL_GIT:-$(command -v git)}
mkdir -p "$TMP/cache-git-bin"
cat >"$TMP/cache-git-bin/git" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$TMP/cache-git-calls"
exec "$REAL_GIT" "\$@"
FAKE
chmod +x "$TMP/cache-git-bin/git"
CPATH="$TMP/cache-git-bin:$FAKE_CLOCK_BIN:$PATH"

fake_clear
cache_root "$TMP/cache-rows-a" 4
cache_root "$TMP/cache-rows-b" 12
# The first listing of each root is what fills the cache.
PATH="$CPATH" "$TOOL" --root "$TMP/cache-rows-a" sessions --json-lines \
    --phases 1,2,3 --no-gh >/dev/null
PATH="$CPATH" "$TOOL" --root "$TMP/cache-rows-b" sessions --json-lines \
    --phases 1,2,3 --no-gh >/dev/null
check test -f "$TMP/cache-rows-b/.supervisor-stalled"
check test "$(grep -c '^v1' "$TMP/cache-rows-b/.supervisor-stalled" || true)" = 12

: >"$TMP/cache-git-calls"
small=$(PATH="$CPATH" "$TOOL" --root "$TMP/cache-rows-a" sessions \
    --json-lines --phases 1,2,3 --no-gh)
small_calls=$(grep -c . "$TMP/cache-git-calls" || true)
: >"$TMP/cache-git-calls"
big=$(PATH="$CPATH" "$TOOL" --root "$TMP/cache-rows-b" sessions \
    --json-lines --phases 1,2,3 --no-gh)
big_calls=$(grep -c . "$TMP/cache-git-calls" || true)
# Eight more rows, no more git: a row costs no external command once it has
# been read.
check test "$((big_calls - small_calls))" = 0
# ... and the answer the cache keeps is the one the probe gave: a dirty tree
# under an idle stop with no result is still stalled.
check test "$(printf '%s\n' "$big" |
    grep -c '"field": "state", "value": "stalled"' || true)" = 12

# A row whose files moved is read again: the cache is an answer about bytes,
# never a source of its own.
printf 'state=done\n' >"$TMP/cache-rows-a/.worktrees/row-1/.agent-result"
moved=$(PATH="$CPATH" "$TOOL" --root "$TMP/cache-rows-a" sessions \
    --json-lines --phases 1,2,3 --no-gh)
check test "$(printf '%s\n' "$moved" | grep '"name": "row-1"' |
    grep -c '"result": "done"' || true)" = 1
check test -z "$(printf '%s\n' "$moved" | grep '"name": "row-1"' |
    grep 'value": "stalled"' || true)"
rm -rf "$TMP/cache-rows-a" "$TMP/cache-rows-b"

# put the shared fixture back for the rest of the area
: >"$FAKE_GH_PR_LIST"
fake_clear
fake_session test-999 "$IDLE_PANE"
fake_add_session ghost

# a watcher that was recorded but has gone is not reported as alive
printf 'autostop=pid:999999\n' >>"$WT/.supervisor.log"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $4 }')" = dead

# list names the orphan, so it cannot be reaped without ever being seen;
# its IDLE column follows the same terminal rule (#57)
out=$("$TOOL" --root "$REPO" list)
check contains "$out" 'orphans=ghost'
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $6 }')" = -

# even a root with no worktrees reports the orphan instead of only "no worktrees"
mkdir -p "$TMP/no-worktrees"
out=$("$TOOL" --root "$TMP/no-worktrees" list)
check contains "$out" 'no worktrees'
check contains "$out" 'orphans=test-999 ghost'
rm -f "$WT/.agent-result"

# ---- graceful stop (#10) ----

rm -f "$WT/.supervisor.log"
fake_session test-999 "$BUSY_PANE"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
: >"$FAKE_DIR/escaped"
if "$TOOL" --root "$REPO" stop test-999 --graceful --wait 5 \
    >"$TMP/stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check grep -qxF 'fb-test-999' "$FAKE_DIR/escaped"
check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
check contains "$(cat "$TMP/stop.out")" 'graceful=escape'
check contains "$(cat "$WT/.supervisor.log")" 'reason=graceful'
check contains "$(cat "$WT/.supervisor.log")" 'interrupted=yes'
check contains "$(cat "$WT/.supervisor.log")" 'pane_state=idle'

# a turn that does not end within the window is left running, not killed
rm -f "$FAKE_DIR/pane_after_escape"
fake_session test-999 "$BUSY_PANE"
if "$TOOL" --root "$REPO" stop test-999 --graceful --wait 1 \
    >"$TMP/stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check test ! -s "$FAKE_DIR/killed"
check contains "$(cat "$TMP/stop.out")" 'still busy'

# nothing to interrupt when the turn already ended
fake_session test-999 "$IDLE_PANE"
if "$TOOL" --root "$REPO" stop test-999 --graceful --wait 1 \
    >"$TMP/stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/stop.out")" 'graceful=already-idle'
check contains "$(cat "$WT/.supervisor.log")" 'interrupted=no'

# the hard stop keeps working and sends nothing
fake_session test-999 "$BUSY_PANE"
: >"$FAKE_DIR/escaped"
out=$("$TOOL" --root "$REPO" stop test-999)
check contains "$out" 'stopped=fb-test-999'
check test ! -s "$FAKE_DIR/escaped"

# ---- capacity before the worktree is spent (#12) ----

fake_session test-999 "$IDLE_PANE"
if "$TOOL" --root "$REPO" start --issue 1000 --name test-cap \
    --branch test/cap --title T --url U --max-sessions 1 --no-start \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'already live'
check test ! -e "$REPO/.worktrees/test-cap"

out=$("$TOOL" --root "$REPO" start --issue 1000 --name test-cap \
    --branch test/cap --title T --url U --max-sessions 1 --dry-run 2>&1)
check contains "$out" 'max_sessions=1 live=1 wait_slot=0'

if "$TOOL" --root "$REPO" start --issue 1000 --name test-cap \
    --branch test/cap --title T --url U --max-sessions 1 --wait-slot 0 \
    --no-start >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'nothing was created'
check test ! -e "$REPO/.worktrees/test-cap"

if "$TOOL" --root "$REPO" start --issue 1000 --name test-cap \
    --branch test/cap --title T --url U --wait-slot 5 --no-start \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'needs --max-sessions'

# A leftover branch is refused with its tip and its holder named (#299): the
# three cases (merged, abandoned, still checked out) need three next steps, so
# the refusal says which one this is.
git -C "$REPO" branch test/leftover >/dev/null 2>&1 || true
git -C "$REPO" worktree add "$TMP/holder" test/leftover >/dev/null 2>&1 || true
if "$TOOL" --root "$REPO" start --issue 1000 --name test-left \
    --branch test/leftover --title T --url U --no-start \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'branch already exists: test/leftover'
check contains "$(cat "$TMP/start.out")" 'tip '
check contains "$(cat "$TMP/start.out")" "checked out in $TMP/holder"
check contains "$(cat "$TMP/start.out")" 'Nothing was created.'
check test ! -e "$REPO/.worktrees/test-left"

# The holder lookup reads the whole listing (#497). A reader that exits on the
# first match kills git with SIGPIPE once the listing outruns the pipe buffer,
# and `set -euo pipefail` turns that into 141 from the substitution — before
# the refusal above is printed, so the one message an operator needs is lost.
# A fake git pads the listing past the buffer; the case above only passes on a
# tree small enough not to lose the race.
mkdir -p "$TMP/git-big"
real_git=$(command -v git)
cat >"$TMP/git-big/git" <<EOF
#!/bin/sh
case " \$* " in
    *" worktree list "*)
        "$real_git" "\$@"
        i=0
        while [ \$i -lt 1200 ]; do
            printf 'worktree /pad/%s\nHEAD 0000000000000000000000000000000000000000\nbranch refs/heads/pad/%s\n\n' "\$i" "\$i"
            i=\$((i + 1))
        done
        exit 0
        ;;
esac
exec "$real_git" "\$@"
EOF
chmod +x "$TMP/git-big/git"
if PATH="$TMP/git-big:$PATH" "$TOOL" --root "$REPO" start --issue 1000 \
    --name test-left-big --branch test/leftover --title T --url U --no-start \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" "checked out in $TMP/holder"

# A name that already has a worktree is refused before the plan, on --dry-run
# too, and the refusal names the branch that worktree is really on (#375):
# the plan used to print `branch=<requested>` and exit 0, while a real start
# died on stderr, so a dispatch looked like it had worked on a branch it
# never touched.
git -C "$REPO" worktree add "$REPO/.worktrees/reuse-holder" -b test/reused \
    >/dev/null 2>&1 || true
if "$TOOL" --root "$REPO" start --issue 1003 --name reuse-holder \
    --branch test/other --title T --url U --dry-run \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'worktree already exists'
check contains "$(cat "$TMP/start.out")" 'on branch test/reused'
check contains "$(cat "$TMP/start.out")" 'not the requested test/other'
check contains "$(cat "$TMP/start.out")" 'Nothing was created.'
check test -z "$(grep '^session=' "$TMP/start.out" || true)"
check test -z "$(grep '^branch=' "$TMP/start.out" || true)"
git -C "$REPO" worktree remove --force "$REPO/.worktrees/reuse-holder" \
    >/dev/null 2>&1 || true
git -C "$REPO" branch -D test/reused >/dev/null 2>&1 || true

# ---- the worktree a failed launch left behind is adopted (#434) ----

# A launch that dies before the client starts keeps its worktree and branch,
# and the name then used to be unusable: start refused the existing worktree
# and resume refused a clean tree with no commit of its own. Neither is true of
# a worktree nothing ever ran in, so start adopts it on the same name and
# branch. leftover NAME BRANCH ISSUE leaves exactly the state that failure
# leaves: created, clean, no commit, no record of a run.
# The adopted launch reaches the send, so the fake tools answer it.
PATH="$TMP/bin:$PATH"
export PATH

leftover() {
    "$TOOL" --root "$REPO" start --issue "$3" --name "$1" --branch "$2" \
        --title T --url U --no-start >/dev/null
}

leftover test-adopt test/adopt 1009
check test -z "$(git -C "$REPO/.worktrees/test-adopt" status --short)"
check test ! -e "$REPO/.worktrees/test-adopt/.supervisor-hour"
# the plan says what the real start will do with it
if "$TOOL" --root "$REPO" start --issue 1009 --name test-adopt \
    --branch test/adopt --title T --url U --dry-run >"$TMP/adopt.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/adopt.out")" 'adopt=yes reason=no-record'
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear
: >"$FAKE_DIR/ready"
if "$TOOL" --root "$REPO" start --issue 1009 --name test-adopt \
    --branch test/adopt --title T --url U >"$TMP/adopt.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/adopt.out")" "adopted=$REPO/.worktrees/test-adopt"
check test -z "$(grep -F 'created=' "$TMP/adopt.out" || true)"
check contains "$(cat "$TMP/adopt.out")" 'started=yes'
check contains "$(cat "$TMP/adopt.out")" 'sent=yes'
check test "$(git -C "$REPO/.worktrees/test-adopt" branch --show-current)" = test/adopt
check grep -qF -- "$REPO/.worktrees/test-adopt" "$FAKE_DIR/launch"
check test -f "$REPO/.worktrees/test-adopt/.supervisor-hour"

# A worktree a run did touch still refuses and names resume: a result, a dirty
# tree, a commit of its own, a paid-hour record or a live session each mean
# there is something to finish rather than something to reuse.
leftover test-held-result test/held-result 1010
printf 'state=done\npr=none\n' >"$REPO/.worktrees/test-held-result/.agent-result"
if "$TOOL" --root "$REPO" start --issue 1010 --name test-held-result \
    --branch test/held-result --title T --url U >"$TMP/held.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/held.out")" 'worktree already exists'
check contains "$(cat "$TMP/held.out")" 'resume test-held-result'

leftover test-held-dirty test/held-dirty 1011
printf 'work in progress\n' >"$REPO/.worktrees/test-held-dirty/wip.txt"
if "$TOOL" --root "$REPO" start --issue 1011 --name test-held-dirty \
    --branch test/held-dirty --title T --url U >"$TMP/held.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/held.out")" 'worktree already exists'
check contains "$(cat "$TMP/held.out")" 'resume test-held-dirty'

leftover test-held-commit test/held-commit 1012
printf 'committed work\n' >"$REPO/.worktrees/test-held-commit/work.txt"
git -C "$REPO/.worktrees/test-held-commit" add work.txt
git -C "$REPO/.worktrees/test-held-commit" commit -qm 'test: committed work'
if "$TOOL" --root "$REPO" start --issue 1012 --name test-held-commit \
    --branch test/held-commit --title T --url U >"$TMP/held.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/held.out")" 'worktree already exists'
check contains "$(cat "$TMP/held.out")" 'resume test-held-commit'

leftover test-held-hour test/held-hour 1013
printf 'started_epoch=1\nends_epoch=2\n' >"$REPO/.worktrees/test-held-hour/.supervisor-hour"
if "$TOOL" --root "$REPO" start --issue 1013 --name test-held-hour \
    --branch test/held-hour --title T --url U >"$TMP/held.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/held.out")" 'worktree already exists'
check contains "$(cat "$TMP/held.out")" 'resume test-held-hour'

leftover test-held-live test/held-live 1014
fake_session test-held-live "$IDLE_PANE"
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" start --issue 1014 --name test-held-live \
    --branch test/held-live --title T --url U >"$TMP/held.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/held.out")" 'worktree already exists'
check contains "$(cat "$TMP/held.out")" 'resume test-held-live'
check test ! -s "$FAKE_DIR/sent"

# The next block expects no live session and no readiness opt-in.
fake_clear
rm -f "$FAKE_DIR/ready"

# a launch that never takes input is stopped; the worktree is kept
if "$TOOL" --root "$REPO" start --issue 1001 --name test-dead \
    --branch test/dead --title T --url U >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'stopped it, worktree kept'
check grep -qxF 'fb-test-dead' "$FAKE_DIR/killed"
check test -d "$REPO/.worktrees/test-dead"
fake_clear

# ---- a finished session still holds a vendor slot (#90) ----

# Freebuff counts live TUIs, not runs, so a done session keeps the
# concurrent-session slot until something stops it. sessions counts those, the
# JSON marks them per row, and a start refused by the overlay names them, so
# the next step is `gc` instead of taking over an unrelated session.
PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
: >"$FAKE_DIR/ready"
RESULT_SAVED=''
[ -f "$WT/.agent-result" ] && RESULT_SAVED=$(cat "$WT/.agent-result")
printf 'state=done\n' >"$WT/.agent-result"
fake_session test-999 "$IDLE_PANE"
fake_add_session ghost
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'finished=1'
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check test "$(printf '%s\n' "$out" | grep -c '"finished": true' || true)" = 1
# every row carries the key; only a live finished one can be true
check test "$(printf '%s\n' "$out" | grep -c '"finished": false' || true)" -ge 1
# every row carries the pane's answer as `running` (#493): the run being over
# does not close the TUI, and that is exactly the row `stop` exists for.
check test "$(printf '%s\n' "$out" | grep -c '"running": true' || true)" = 2

# The summary's `slots=` is the slot limit's own count (#493): the rows doing
# work, not every live pane. This fixture is the case the issue found -- a
# `done` session whose pane was never stopped, plus an orphan at rest -- so
# the live count and the slot count differ by exactly the over-report.
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'running=2'
check contains "$out" 'slots=0'
# The done row stays visible as such: state `done`, RESULT `done`, live pane.
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $2 }')" = done
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $6 }')" = done
# With the pane on a turn the orphan is doing work, and the count is the
# number of working|starting|queueing rows in the same read, never a word.
printf '%s\n' "$BUSY_PANE" >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
slots=$(printf '%s\n' "$out" |
    grep -cE '"state": "(working|starting|queueing)"' || true)
check test "$slots" -ge 1
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'running=2'
check test "$(printf '%s\n' "$out" | sed -n 's/.* slots=\([0-9]*\)$/\1/p')" = "$slots"

printf '%s\n' "$REFUSED_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
if launch_brief test-refuse-slot 1018 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
# ghost has no worktree, so no result file is left to prove its run over;
# its slot is still dead weight and the refusal must name it too (#122)
check contains "$(cat "$TMP/start.out")" 'holding_slot=test-999,ghost'
check contains "$(cat "$TMP/start.out")" 'gc'
check test "$(printf '%s\n' "$(cat "$TMP/start.out")" | grep -c 'holding_slot=' || true)" = 1

# A --wait-slot that runs out names the same holders (#423): the count is how
# many sessions are in the way, never which, and the wave that waited the
# whole timeout had nothing to act on.
if launch_brief test-wait-slot 1019 --max-sessions 1 --wait-slot 1 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/start.out")" 'holding_slot=test-999,ghost'
check contains "$(cat "$TMP/start.out")" 'after 1s'
check contains "$(cat "$TMP/start.out")" 'nothing was created'
check test ! -e "$REPO/.worktrees/test-wait-slot"

# The issue mirrors the session: the launch labels it status:working, and a
# stop moves the label on and comments the evidence. GH_BIN is the fake from
# lib.sh, so this proves the calls without a request leaving the machine.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear
: >"$GH_LOG"
if launch_brief test-gh 1001 >"$TMP/gh-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -f "$REPO/.worktrees/test-gh/.supervisor-gh"
check contains "$(cat "$REPO/.worktrees/test-gh/.supervisor-gh")" 'issue=1001'
check contains "$(cat "$REPO/.worktrees/test-gh/.supervisor-gh")" 'slug=owner/repo'
check contains "$(cat "$GH_LOG")" 'issue edit 1001'
check contains "$(cat "$GH_LOG")" '--add-label status:working'
check contains "$(cat "$GH_LOG")" 'issue comment 1001'
# The issue's own Status field moves with the label (#334): that field is what
# the issue header and the repository board read.
check contains "$(cat "$GH_LOG")" 'api -X PATCH repos/owner/repo/issues/1001'
check contains "$(cat "$GH_LOG")" 'status=In progress'
# One status label at a time: the previous label is removed in the same edit.
printf 'status:working' >"$FAKE_GH_LABELS"
"$TOOL" --root "$REPO" stop test-gh >/dev/null 2>&1 || true
check contains "$(cat "$GH_LOG")" '--add-label status:stopped'
check contains "$(cat "$GH_LOG")" '--remove-label status:working'
# A stop is not a review: the status field is left where the launch put it.
check test -z "$(grep -F -- 'status=In review' "$GH_LOG" || true)"
# A dirty root checkout is named (#342): a run edits its worktree, and a
# stray edit in the root is what makes the next `git pull --ff-only` abort
# over a path nobody remembers touching. A clean root says nothing.
printf 'root file\n' >"$REPO/rootfile.txt"
git -C "$REPO" add rootfile.txt
git -C "$REPO" commit -qm 'test: a root file'
out=$("$TOOL" --root "$REPO" status --no-gh test-gh)
check test -z "$(printf '%s\n' "$out" | grep '^root=' || true)"
printf 'stray\n' >>"$REPO/rootfile.txt"
out=$("$TOOL" --root "$REPO" status --no-gh test-gh)
check contains "$out" 'root=dirty paths=rootfile.txt'
git -C "$REPO" checkout -- rootfile.txt

# A root checkout behind its own origin/main is named too (#402): a PR merged
# from the web leaves the root on an older commit, and the artifact it builds
# lacks the merge. The refs are the only evidence, so the answer is as fresh as
# the last fetch -- and no read path fetches.
borigin="$TMP/behind-origin"
broot="$TMP/behind-root"
git init -q "$borigin"
git -C "$borigin" config user.email test@example.invalid
git -C "$borigin" config user.name Test
git -C "$borigin" config commit.gpgsign false
printf 'one\n' >"$borigin/file.txt"
git -C "$borigin" add file.txt
git -C "$borigin" commit -qm 'test: first'
git -C "$borigin" branch -M main
git clone -q "$borigin" "$broot"
git -C "$broot" config user.email test@example.invalid
git -C "$broot" config user.name Test
git -C "$broot" worktree add -q .worktrees/behind -b test/behind
fake_clear
# An equal tip says nothing at all: the field exists only when it reads.
out=$("$TOOL" --root "$broot" status --no-gh behind)
check test -z "$(printf '%s\n' "$out" | grep '^root=' || true)"
printf 'two\n' >>"$borigin/file.txt"
git -C "$borigin" commit -qam 'test: second'
printf 'three\n' >>"$borigin/file.txt"
git -C "$borigin" commit -qam 'test: third'
git -C "$broot" fetch -q origin
out=$("$TOOL" --root "$broot" status --no-gh behind)
check contains "$out" 'root=behind n=2'
# --json carries the same answer as data, with the count named on its own.
out=$("$TOOL" --root "$broot" status --no-gh --json behind)
check json_ok "$out"
check contains "$out" '"root": "behind"'
check contains "$out" '"root_behind": 2'
# The table names it once, beside its counts, and its rows carry the value a
# consumer reads: an array has no hint line of its own.
out=$("$TOOL" --root "$broot" sessions --no-gh)
check test "$(printf '%s\n' "$out" | grep -c '^root=')" -eq 1
check contains "$out" 'root=behind n=2'
out=$("$TOOL" --root "$broot" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"root": "behind"'
check contains "$out" '"root_behind": 2'
# A poll never fetches: the recorded wrapper sees the reads, and none of them
# is a fetch.
: >"$TMP/git-calls"
PATH="$TMP/git-bin:$PATH" "$TOOL" --root "$broot" status --no-gh behind \
    >/dev/null 2>&1 || true
PATH="$TMP/git-bin:$PATH" "$TOOL" --root "$broot" sessions --no-gh \
    >/dev/null 2>&1 || true
check test -s "$TMP/git-calls"
check test -z "$(grep -E '^fetch( |$)' "$TMP/git-calls" || true)"

# A client that dies at once names the session that was already live (#349):
# freebuff admits one interactive client per account, and the bare "disappeared
# after 0.0s" left the operator to find the other pane with tmux.
rm -f "$FAKE_DIR/ready"
printf 'fb-other\n' >"$FAKE_DIR/session"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-dies 1003 >"$TMP/dies.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/dies.out")" 'others=fb-other'
check contains "$(cat "$TMP/dies.out")" 'one interactive client per account'
check contains "$(cat "$TMP/dies.out")" 'stop fb-other'

# The client's own sentence is quoted (#349): the pane died with the client,
# so start reads the stderr it redirected into the worktree. The second stub
# is the dropped-mount shape, named as a cause rather than a slow client.
cat >"$TMP/bin/freebuff-dies" <<'SH'
#!/usr/bin/env bash
# The preflight probes --version; the launch itself dies at once.
case " $* " in *' --version '*) printf 'freebuff 0.0.0\n'; exit 0 ;; esac
printf 'error: An unknown error occurred (Unexpected)\n' >&2
exit 1
SH
cat >"$TMP/bin/freebuff-unreadable" <<'SH'
#!/usr/bin/env bash
case " $* " in *' --version '*) printf 'freebuff 0.0.0\n'; exit 0 ;; esac
printf 'getcwd: cannot access parent directories: Transport endpoint is not connected\n' >&2
exit 1
SH
chmod +x "$TMP/bin/freebuff-dies" "$TMP/bin/freebuff-unreadable"
: >"$FAKE_DIR/exec_cmd"
export FREEBUFF_BIN="$TMP/bin/freebuff-dies"
if launch_brief test-client-err 1004 >"$TMP/client-err.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/client-err.out")" \
    'client=error: An unknown error occurred (Unexpected)'
check contains "$(cat "$TMP/client-err.out")" 'cause=client-error'
export FREEBUFF_BIN="$TMP/bin/freebuff-unreadable"
if launch_brief test-mount 1005 >"$TMP/mount.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/mount.out")" 'cause=worktree-unreadable'
check contains "$(cat "$TMP/mount.out")" 'retry once it is back'

# A tmux server that outlived a dropped mount is named instead of reading as
# a vendor exit (#396). The server is alive and lists its sessions, and every
# shell it starts dies in getcwd before the client runs, so the stderr the
# launch keeps is empty: only a probe of the server itself can say so.
export FREEBUFF_BIN="$TMP/bin/freebuff"
rm -f "$FAKE_DIR/exec_cmd" "$FAKE_DIR/probe_stale" "$FAKE_DIR/probe_session"
: >"$FAKE_DIR/ready"
printf 'fb-other\n' >"$FAKE_DIR/session"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/launch"
: >"$FAKE_DIR/probe_stale"
if launch_brief test-stale 1006 >"$TMP/stale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/stale.out")" 'reason=stale-tmux'
check contains "$(cat "$TMP/stale.out")" 'tmux kill-server'
check contains "$(cat "$TMP/stale.out")" '--restart-tmux'
# The refusal names the recovery for the name it keeps (#434): this is the
# failure that strands a worktree, and a retry on the same name adopts it.
check contains "$(cat "$TMP/stale.out")" '--name test-stale'
check contains "$(cat "$TMP/stale.out")" 'adopts it'
# The probe ran, the launch never did and nothing was typed: the worktree is
# kept for the adoption or the resume after the restart.
check test -s "$FAKE_DIR/probe_session"
check test -z "$(cat "$FAKE_DIR/launch")"
check test ! -s "$FAKE_DIR/sent"
check test -d "$REPO/.worktrees/test-stale"

# --restart-tmux replaces the stale server instead of refusing: the launch is
# what the operator wanted, and no separate tmux kill-server was needed.
: >"$FAKE_DIR/killed_server"
printf 'fb-other\n' >"$FAKE_DIR/session"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-restart 1007 --restart-tmux >"$TMP/restart.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/restart.out")" 'restart=tmux-server reason=stale-tmux'
check contains "$(cat "$FAKE_DIR/killed_server")" 'kill-server'
check contains "$(cat "$REPO/.worktrees/test-restart/.supervisor.log")" \
    'restart=tmux-server reason=stale-tmux'
check contains "$(cat "$TMP/restart.out")" 'started=yes'

# A relaunch in the same state is refused the same way, and the same flag is
# what makes it succeed: the acceptance for resume (#396).
RWT="$REPO/.worktrees/test-stale-resume"
"$TOOL" --root "$REPO" start --issue 1008 --name test-stale-resume \
    --branch test/stale-resume --title T --url U --no-start >/dev/null
printf 'work in progress\n' >"$RWT/wip.txt"
fake_clear
rm -f "$FAKE_DIR/probe_stale" "$FAKE_DIR/probe_session"
: >"$FAKE_DIR/ready"
printf 'fb-other\n' >"$FAKE_DIR/session"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/probe_stale"
if "$TOOL" --root "$REPO" resume test-stale-resume --assume-hour \
    >"$TMP/stale-resume.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/stale-resume.out")" 'reason=stale-tmux'
check test -z "$(cat "$FAKE_DIR/launch")"
check test ! -s "$FAKE_DIR/sent"
: >"$FAKE_DIR/killed_server"
printf 'fb-other\n' >"$FAKE_DIR/session"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if "$TOOL" --root "$REPO" resume test-stale-resume --assume-hour --restart-tmux \
    --ready-timeout 30 --ready-poll 0.5 --submit-timeout 5 \
    >"$TMP/stale-resume2.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/stale-resume2.out")" \
    'resumed=yes name=test-stale-resume'
check contains "$(cat "$FAKE_DIR/killed_server")" 'kill-server'
check grep -qF -- "$RWT" "$FAKE_DIR/launch"
rm -f "$FAKE_DIR/probe_stale" "$FAKE_DIR/probe_session"
fake_clear
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
export FREEBUFF_BIN="$TMP/bin/freebuff"
rm -f "$FAKE_DIR/exec_cmd"
: >"$FAKE_DIR/ready"
fake_clear
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"

# No issue, no sync: --no-gh leaves the state file out entirely.
: >"$GH_LOG"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
launch_brief test-nogh 1002 --no-gh >/dev/null 2>&1 || true
check test ! -f "$REPO/.worktrees/test-nogh/.supervisor-gh"
check test ! -s "$GH_LOG"

# ---- the opt-in Termux wake lock (#99) ----

# The lock is service-scoped, so the tool only ever acquires it: start asks
# once per launch, records the answer, and nothing (least of all stop) releases
# it. Both stubs log, so a release would be visible instead of assumed away.
mkdir -p "$TMP/wake-bin"
cat >"$TMP/wake-bin/termux-wake-lock" <<'FAKE'
#!/usr/bin/env bash
printf 'lock\n' >>"${WAKE_LOG:?}"
FAKE
cat >"$TMP/wake-bin/termux-wake-unlock" <<'FAKE'
#!/usr/bin/env bash
printf 'unlock\n' >>"${UNLOCK_LOG:?}"
FAKE
chmod +x "$TMP/wake-bin/termux-wake-lock" "$TMP/wake-bin/termux-wake-unlock"
: >"$TMP/wake.log"
: >"$TMP/unlock.log"
export WAKE_LOG="$TMP/wake.log" UNLOCK_LOG="$TMP/unlock.log"
PATH_SAVED="$PATH"
export PATH="$TMP/wake-bin:$PATH"

# --wake-lock acquires once and records it, on the launch and in the log.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-wake 1101 --wake-lock >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(grep -c . "$TMP/wake.log")" = 1
check contains "$(cat "$TMP/start.out")" 'wake_lock=acquired'
check contains "$(cat "$REPO/.worktrees/test-wake/.supervisor.log")" 'wake_lock=acquired'

# A second session asks again and releases nothing: the lock it already holds
# belongs to every session and the GUI, not to the first run.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-wake-two 1102 --wake-lock >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(grep -c . "$TMP/wake.log")" = 2
check contains "$(cat "$REPO/.worktrees/test-wake-two/.supervisor.log")" 'wake_lock=acquired'
check test ! -s "$TMP/unlock.log"

# stop never unlocks, even for the session that asked for the lock.
out=$("$TOOL" --root "$REPO" stop test-wake)
check contains "$out" 'stopped=fb-test-wake'
check test ! -s "$TMP/unlock.log"

# status and sessions report what was recorded at start, not a live claim.
out=$("$TOOL" --root "$REPO" status --no-gh test-wake)
check contains "$out" 'wake_lock=acquired'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-wake)
check contains "$out" '"wake_lock": "acquired"'
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-wake" { print $(NF-2) }')" = acquired
check test "$(printf '%s\n' "$out" | awk '$1 == "test-wake-two" { print $(NF-2) }')" = acquired

# FREEBUFF_WAKE_LOCK=1 is the same switch for a shell that always wants it.
: >"$TMP/wake.log"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
export FREEBUFF_WAKE_LOCK=1
if launch_brief test-wake-env 1103 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
unset FREEBUFF_WAKE_LOCK
check test "$rc" -eq 0
check test "$(grep -c . "$TMP/wake.log")" = 1
check contains "$(cat "$REPO/.worktrees/test-wake-env/.supervisor.log")" 'wake_lock=acquired'

# Without the binary the run is not blocked: it warns, starts, and records
# unavailable so a later reap has an explanation.
mv "$TMP/wake-bin/termux-wake-lock" "$TMP/wake-lock.stub"
: >"$TMP/wake.log"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-wake-none 1104 --wake-lock >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
mv "$TMP/wake-lock.stub" "$TMP/wake-bin/termux-wake-lock"
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'wake_lock=unavailable'
check contains "$(cat "$TMP/start.out")" 'not protected'
check contains "$(cat "$REPO/.worktrees/test-wake-none/.supervisor.log")" 'wake_lock=unavailable'
check test ! -s "$TMP/wake.log"

# A binary that fails is recorded as failed, and the run still starts.
mv "$TMP/wake-bin/termux-wake-lock" "$TMP/wake-lock.stub"
printf '#!/usr/bin/env bash\nexit 3\n' >"$TMP/wake-bin/termux-wake-lock"
chmod +x "$TMP/wake-bin/termux-wake-lock"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-wake-fail 1107 --wake-lock >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
rm -f "$TMP/wake-bin/termux-wake-lock"
mv "$TMP/wake-lock.stub" "$TMP/wake-bin/termux-wake-lock"
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'wake_lock=failed'
check contains "$(cat "$TMP/start.out")" 'exited 3'
check contains "$(cat "$REPO/.worktrees/test-wake-fail/.supervisor.log")" 'wake_lock=failed'

# A run without the flag is unchanged: no call and no wake_lock record.
: >"$TMP/wake.log"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if launch_brief test-nowake 1105 >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test ! -s "$TMP/wake.log"
check test -z "$(grep -F 'wake_lock=' "$REPO/.worktrees/test-nowake/.supervisor.log" 2>/dev/null || true)"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-nowake)
check contains "$out" '"wake_lock": null'

# The flag is part of the surface, and a dry run names the plan without
# acquiring anything.
check contains "$("$TOOL" help start 2>&1)" '--wake-lock'
out=$("$TOOL" --root "$REPO" start --issue 1106 --name test-wake-dry \
    --branch test/wake-dry --title T --url U --wake-lock --dry-run)
check contains "$out" 'wake_lock=requested'
check test ! -s "$TMP/wake.log"

# Put PATH back so the areas after this one see the fixture they expect.
export PATH="$PATH_SAVED"

# ---- send: the `--` form, the submission gate and a pane with no composer ----

# `send NAME -- TEXT` used to type the separator itself and drop the message.
# The text arrives as one argv element and nothing else is typed but Enter.
fake_session test-999 "$IDLE_PANE"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
out=$("$TOOL" --root "$REPO" send test-999 -- '-also a follow-up')
check contains "$out" 'send=fb-test-999 sent=yes proof=turn-began elapsed='
check grep -qF -- $'-also a follow-up\t' "$FAKE_DIR/sent"
check test "$(grep -c . "$FAKE_DIR/sent")" = 2

# A follow-up that starts a turn is proven the way a brief is: the composer
# cleared and the turn is in flight. One literal send and one Enter.
fake_session test-999 "$IDLE_PANE"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
out=$("$TOOL" --root "$REPO" send test-999 'continue')
check contains "$out" 'send=fb-test-999 sent=yes proof=turn-began'
check test "$(grep -c -- '-l' "$FAKE_DIR/sent")" = 1
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1

# A swallowed Enter is sent=no reason=no-turn: the pane the check read is
# printed, the invocation exits non-zero and the Enter is never retyped.
fake_session test-999 "$IDLE_PANE"
printf '%s\n' "$SWALLOWED_PANE" >"$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-999 'swallowed follow-up' \
    --submit-timeout 1 --poll 0.1 >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" 'send=fb-test-999 sent=no proof=none'
check contains "$(cat "$TMP/send.out")" 'reason=no-turn'
check contains "$(cat "$TMP/send.out")" '--- pane lines the check read ---'
check test "$(grep -c -- '-l' "$FAKE_DIR/sent")" = 1
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1
rm -f "$FAKE_DIR/pane_after_send"

# A pane that is already mid-turn takes the follow-up as a queue: sent=yes,
# proof=queued and queued=yes. That is acceptance, not a failure.
fake_session test-999 "$BUSY_PANE"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
out=$("$TOOL" --root "$REPO" send test-999 'a queued note' --json)
check json_ok "$out"
check contains "$out" '"name": "test-999"'
check contains "$out" '"sent": true'
check contains "$out" '"proof": "queued"'
check contains "$out" '"queued": true'
check contains "$out" '"reason": null'
check contains "$out" '"chars": 13'
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1

# ---- a queued steer is recorded, delivered or lost (#537) ----

# proof=queued is the transport's acceptance and not the agent's, so the send
# left a record: the text, its hash, the session it waits on and its first
# words. Those words are what the row, the log and a `--resend` read.
check test -f "$WT/.supervisor-queued"
check contains "$(cat "$WT/.supervisor-queued")" 'state=pending'
check contains "$(cat "$WT/.supervisor-queued")" 'session=fb-test-999'
check contains "$(cat "$WT/.supervisor-queued")" 'marker=a queued note'
check contains "$(cat "$WT/.supervisor-queued")" 'chars=13'
check test "$(cat "$WT/.supervisor-queued.text")" = 'a queued note'

# The row is marked from the record, not guessed at: a mid-turn pane does not
# draw the vendor's queue, so absence proves nothing.
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'queued=pending text=a queued note'
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'queued=pending name=test-999 text=a queued note'

# A pane that draws the text as a submitted turn — in the pane, outside the
# composer — is the one positive proof that a later turn consumed it: the
# record is cleared and the log says delivered.
printf '%s\n%s\n' "$BUSY_PANE" 'a queued note' >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'queued=delivered'
check test ! -e "$WT/.supervisor-queued"
check test ! -e "$WT/.supervisor-queued.text"
check contains "$(cat "$WT/.supervisor.log")" 'queued=delivered name=test-999 session=fb-test-999'

# A turn that outlives the session's hour loses the steer: stop settles the
# record as lost before the pane goes, names it in the log with its first
# words, and keeps the text for --resend.
QWT="$REPO/.worktrees/test-queued"
"$TOOL" --root "$REPO" start --issue 1201 --name test-queued \
    --branch test/queued --title T --url U --no-start >/dev/null
printf 'unfinished work\n' >"$QWT/wip.txt"
fake_session test-queued "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" send test-queued 'wrap up now: the hour ends' --json)
check contains "$out" '"queued": true'
check contains "$out" '"delivered": false'
check test -f "$QWT/.supervisor-queued"
"$TOOL" --root "$REPO" stop test-queued >/dev/null
check contains "$(cat "$QWT/.supervisor.log")" \
    'queued=lost name=test-queued session=fb-test-queued'
check contains "$(cat "$QWT/.supervisor.log")" 'text=wrap up now: the hour ends'
check contains "$(cat "$QWT/.supervisor-queued")" 'state=lost'
check test "$(cat "$QWT/.supervisor-queued.text")" = 'wrap up now: the hour ends'
out=$("$TOOL" --root "$REPO" status --no-gh test-queued)
check contains "$out" 'queued=lost text=wrap up now: the hour ends'

# A resume names the steer it finds and says which flag types it again, before
# it refuses the live session: a lost steer is not silently re-buried.
fake_session test-queued "$BUSY_PANE"
if "$TOOL" --root "$REPO" resume test-queued --assume-hour \
    >"$TMP/queued-resume.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/queued-resume.out")" \
    'queued=lost name=test-queued text=wrap up now: the hour ends resend=no'
check contains "$(cat "$TMP/queued-resume.out")" 'resume --resend'
check contains "$(cat "$TMP/queued-resume.out")" 'is running; use send'

# --resend types that text again and clears the record: the reason the
# operator queued it did not go away when the session did.
fake_clear
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
if "$TOOL" --root "$REPO" resume test-queued --assume-hour --resend \
    --ready-timeout 30 --ready-poll 0.5 --submit-timeout 5 \
    >"$TMP/queued-resend.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/queued-resend.out")" \
    'queued=lost name=test-queued text=wrap up now: the hour ends resend=yes'
check contains "$(cat "$TMP/queued-resend.out")" 'resumed=yes name=test-queued'
check contains "$(cat "$FAKE_DIR/sent")" 'wrap up now: the hour ends'
check test ! -e "$QWT/.supervisor-queued"
check test ! -e "$QWT/.supervisor-queued.text"
check contains "$(cat "$QWT/.supervisor.log")" \
    'queued=resent name=test-queued session=fb-test-queued'

# --resend with nothing recorded is refused by name, not typed as a guess.
RWT="$REPO/.worktrees/test-resend-none"
"$TOOL" --root "$REPO" start --issue 1202 --name test-resend-none \
    --branch test/resend-none --title T --url U --no-start >/dev/null
printf 'wip\n' >"$RWT/wip.txt"
fake_clear
if "$TOOL" --root "$REPO" resume test-resend-none --assume-hour --resend \
    >"$TMP/resend-none.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/resend-none.out")" '--resend needs a queued steer recorded for test-resend-none'
check test -z "$(cat "$FAKE_DIR/launch")"

# A send that starts its own turn is delivered by definition, and the JSON
# carries both halves rather than only the happy one.
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" send test-999 'plain follow-up' --json)
check contains "$out" '"queued": false'
check contains "$out" '"delivered": true'

# --stdin with three lines is one message, typed literally, and one Enter.
fake_session test-999 "$IDLE_PANE"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
out=$(printf 'line one\nline two\nline three\n' |
    "$TOOL" --root "$REPO" send test-999 --stdin)
check contains "$out" 'sent=yes proof=turn-began'
check contains "$(cat "$FAKE_DIR/sent")" $'line one\nline two\nline three'
check test "$(grep -c -- $'\t-l\t' "$FAKE_DIR/sent")" = 1
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1

# --file reads a long instruction the same way, and a missing one is refused
# before any key is typed.
printf 'first paragraph\n\nsecond paragraph\n' >"$TMP/instruction.txt"
fake_session test-999 "$IDLE_PANE"
rm -f "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
out=$("$TOOL" --root "$REPO" send test-999 --file "$TMP/instruction.txt")
check contains "$out" 'sent=yes proof=turn-began'
check contains "$(cat "$FAKE_DIR/sent")" $'first paragraph\n\nsecond paragraph'
check test "$(grep -c 'C-m' "$FAKE_DIR/sent")" = 1
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-999 --file "$TMP/no-such-note" \
    >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" '--file: no such file'
check test ! -s "$FAKE_DIR/sent"

# A `--` with nothing after it is a missing text, not a message of "--".
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-999 -- >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" 'send: TEXT is required'
check test ! -s "$FAKE_DIR/sent"

# A released session has an overlay, not a composer: typing there loses the
# text, so send refuses and names the step that retries the session.
fake_session test-999 "$RELEASED_PANE"
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send test-999 'continue' >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" 'released-session overlay'
check contains "$(cat "$TMP/send.out")" 'press Enter in the pane'
check test ! -s "$FAKE_DIR/sent"

# A stopped session is refused by name before any key is typed.
fake_clear
: >"$FAKE_DIR/sent"
if "$TOOL" --root "$REPO" send gone-session 'nope' >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/send.out")" 'send: session fb-gone-session is not running'
check test ! -s "$FAKE_DIR/sent"

# A detached worktree answers `HEAD`; the launch record keeps the branch the
# session was created on, so a retry does not lose it from the column.
fake_session test-999 "$IDLE_PANE"
printf 'branch=test/recorded\n' >"$WT/.supervisor-gh"
git -C "$WT" checkout --detach >/dev/null 2>&1
check test "$(git -C "$WT" rev-parse --abbrev-ref HEAD)" = HEAD
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $8 }')" = test/recorded
# Without the gh record, the branch .task.md was written with is the fallback.
rm -f "$WT/.supervisor-gh"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $8 }')" = test/999
git -C "$WT" checkout test/999 >/dev/null 2>&1

# ---- the branch is the gitdir's HEAD file, not a git call per row (#230) ----

# Rewrite the gitdir HEAD to a ref that does not exist: git's rev-parse
# answers `HEAD` for it, so only the file can produce this branch. The launch
# record still says test/999, which is what a fallback would report.
WT_GITDIR=$(sed -n 's/^gitdir: //p' "$WT/.git")
printf 'ref: refs/heads/test/from-gitdir\n' >"$WT_GITDIR/HEAD"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $8 }')" = test/from-gitdir
# The column follows the file back: restoring the real HEAD restores the branch.
git -C "$WT" checkout test/999 >/dev/null 2>&1
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $8 }')" = test/999

# A worktree whose gitdir has gone still answers: the row falls back to the
# launch record instead of dying with the file it wanted.
WT_GITFILE=$(cat "$WT/.git")
printf 'gitdir: %s\n' "$TMP/no-such-gitdir" >"$WT/.git"
rc=0
out=$("$TOOL" --root "$REPO" sessions --no-gh 2>&1) || rc=$?
check test "$rc" -eq 0
check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $8 }')" = test/999
printf '%s\n' "$WT_GITFILE" >"$WT/.git"

# ---- a stalled tree is not a done one (#169) ----

# The watcher stopped this run on its idle window and the tree still carries
# uncommitted work with no .agent-result: nothing finished, so neither the
# table nor the issue may say done. `stalled` is the word, and resume is the
# way back into it.
STALL_WT="$REPO/.worktrees/test-stalled"
"$TOOL" --root "$REPO" start --issue 1201 --name test-stalled \
    --branch test/stalled --title T --url U --no-start >/dev/null
printf 'half-done\n' >"$STALL_WT/wip.txt"
printf '=== 2026-01-01T00:00:00Z stop name=test-stalled reason=idle session=fb-test-stalled ===\n' \
    >>"$STALL_WT/.supervisor.log"
fake_clear
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-stalled" { print $2 }')" = stalled
out=$("$TOOL" --root "$REPO" status --no-gh test-stalled)
check contains "$out" 'state=stalled'

# A result file is the finish, whatever the diff says: done stays done.
printf 'state=done\npr=https://example.test/pr/9\n' >"$STALL_WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-stalled)
check contains "$out" 'state=done'
check test -z "$(printf '%s\n' "$out" | grep '^state=stalled' || true)"
rm -f "$STALL_WT/.agent-result"

# An idle stop with a clean tree is only stopped: there is no unfinished work
# to name, so `stalled` must not be claimed on the watcher's reason alone.
rm -f "$STALL_WT/wip.txt"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "test-stalled" { print $2 }')" = stopped

# The issue mirror gets the same word instead of the done the idle stop used
# to produce: the label is where an unfinished run read as a finish loudest.
printf 'issue=1201\nslug=owner/repo\nbranch=test/stalled\nsession=fb-test-stalled\n' \
    >"$STALL_WT/.supervisor-gh"
printf 'half-done\n' >"$STALL_WT/wip.txt"
: >"$GH_LOG"
fake_session test-stalled "$IDLE_PANE"
if "$TOOL" --root "$REPO" autostop test-stalled --idle-seconds 0 --poll 0 \
    --timeout 10 >"$TMP/stall.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$GH_LOG")" '--add-label status:stalled'
check test -z "$(grep -F -- '--add-label status:done' "$GH_LOG" || true)"
check contains "$(cat "$STALL_WT/.supervisor.log")" 'reason=idle'

# A done moves the issue to In review: the PR is what needs a person next,
# and the status field is where the issue header says so (#334).
rm -f "$STALL_WT/wip.txt"
printf 'state=done\npr=https://example.test/pr/9\n' >"$STALL_WT/.agent-result"
: >"$GH_LOG"
fake_session test-stalled "$IDLE_PANE"
if "$TOOL" --root "$REPO" autostop test-stalled --idle-seconds 0 --poll 0 \
    --timeout 10 >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$GH_LOG")" '--add-label status:done'
check contains "$(cat "$GH_LOG")" 'api -X PATCH repos/owner/repo/issues/1201'
check contains "$(cat "$GH_LOG")" 'status=In review'
rm -f "$STALL_WT/.agent-result"

# leave the fixture as it was found
if [ -n "$RESULT_SAVED" ]; then
    printf '%s\n' "$RESULT_SAVED" >"$WT/.agent-result"
else
    rm -f "$WT/.agent-result"
fi
fake_clear

# ---- the warm pool (#130) ----
# A finished session can be kept alive until the paid hour it already bought
# ends. The marker is run evidence; the hour record is the boundary. A second
# repo keeps these rows and the launch below out of the inventory above.
WREPO="$TMP/warm-repo"
git init -q "$WREPO"
git -C "$WREPO" config user.email test@example.invalid
git -C "$WREPO" config user.name Test
git -C "$WREPO" config commit.gpgsign false
printf 'warm\n' >"$WREPO/README.md"
git -C "$WREPO" add README.md
git -C "$WREPO" commit -qm init
git -C "$WREPO" branch -M main
git -C "$WREPO" remote add origin https://github.com/owner/repo.git

warm_setup() {
    # warm_setup NAME END [RESULT] -> a worktree with a warm marker and a paid
    # hour record ending at END. A warm session is a finished run, so the
    # result defaults to done.
    local wt="$WREPO/.worktrees/$1"
    mkdir -p "$wt"
    printf 'warm=yes\n' >"$wt/.supervisor-warm"
    printf 'state=%s\n' "${3:-done}" >"$wt/.agent-result"
    printf 'started_epoch=%s\nends_epoch=%s\n' "$(( $2 - 3600 ))" "$2" \
        >"$wt/.supervisor-hour"
}

NOW=$(date +%s)
warm_setup warm-open $((NOW + 600))
warm_setup warm-expired $((NOW - 60))
fake_session warm-open "$IDLE_PANE"
fake_add_session warm-expired

# gc without --keep-warm still stops a finished warm session: the default is
# unchanged, and the flag is the opt-in.
out=$("$TOOL" --root "$WREPO" gc --dry-run --idle-hours 1)
check contains "$out" 'would-stop name=warm-open reason=done'

# With --keep-warm a dry run skips the open hour and names the expired one it
# would stop, and kills nothing.
out=$("$TOOL" --root "$WREPO" gc --keep-warm --dry-run --idle-hours 1)
check contains "$out" 'skip name=warm-open reason=warm remaining='
check contains "$out" 'until='
check contains "$out" 'would-stop name=warm-expired reason=warm-expired'
check test ! -s "$FAKE_DIR/killed"
check test -f "$WREPO/.worktrees/warm-open/.supervisor-warm"
check test -f "$WREPO/.worktrees/warm-expired/.supervisor-warm"

out=$("$TOOL" --root "$WREPO" gc --keep-warm --idle-hours 1)
check contains "$out" 'skip name=warm-open reason=warm'
check contains "$out" 'stop name=warm-expired reason=warm-expired'
check test "$(grep -c . "$FAKE_DIR/killed")" = 1
check grep -qxF 'fb-warm-expired' "$FAKE_DIR/killed"
# The stopped hold is over; the open one still keeps its marker.
check test ! -e "$WREPO/.worktrees/warm-expired/.supervisor-warm"
check test -f "$WREPO/.worktrees/warm-open/.supervisor-warm"
# No worktree is removed in any case.
check test -d "$WREPO/.worktrees/warm-open"
check test -d "$WREPO/.worktrees/warm-expired"

# The inventory carries the hold and the counts agree: one live warm row,
# one stopped worktree, and finished=1 warm=1 beside the JSON booleans.
out=$("$TOOL" --root "$WREPO" sessions --no-gh)
check contains "$out" 'WARM'
check contains "$out" 'yes until='
check contains "$out" 'finished=1 warm=1'
out=$("$TOOL" --root "$WREPO" sessions --no-gh --json)
check json_ok "$out"
check test "$(printf '%s\n' "$out" | grep -c '"warm": true' || true)" = 1
check test "$(printf '%s\n' "$out" | grep -c '"warm": false' || true)" = 1
check contains "$out" '"hour": {"started_at"'

# ---- start --evict-warm: expired first, then least remaining (#130) ----
# Three warm sessions and one finished non-warm holder fill five slots at
# --max-sessions 3, so three evictions are needed. The working warm session
# has the least time left and the plain holder has even less: neither may be
# evicted.
fake_clear
warm_setup evict-expired $((NOW - 30))
warm_setup evict-soon $((NOW + 120))
warm_setup evict-late $((NOW + 900))
warm_setup evict-busy $((NOW + 60))
rm -f "$WREPO/.worktrees/evict-busy/.agent-result"
warm_setup evict-plain $((NOW + 30))
rm -f "$WREPO/.worktrees/evict-plain/.supervisor-warm"
fake_session evict-expired "$IDLE_PANE"
fake_add_session evict-soon
fake_add_session evict-late
fake_add_session evict-busy
fake_add_session evict-plain
# One fake pane serves every session, so a wrapper answers the busy row while
# the new launch sees the resting prompt it needs to become ready.
mkdir -p "$TMP/warm-bin"
cat >"$TMP/warm-bin/tmux" <<FAKE
#!/usr/bin/env bash
if [ "\${1:-}" = capture-pane ]; then
    case " \$* " in
        *" fb-evict-busy "*) cat "\${FAKE_DIR:?}/busy_pane"; exit 0 ;;
    esac
fi
exec "$TMP/bin/tmux" "\$@"
FAKE
chmod +x "$TMP/warm-bin/tmux"
printf '%s\n' "$BUSY_PANE" >"$FAKE_DIR/busy_pane"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/ready"

if PATH="$TMP/bin:$PATH" FREEBUFF_TMUX="$TMP/warm-bin/tmux" \
    FREEBUFF_START_JITTER=0 \
    "$TOOL" --root "$WREPO" start --issue 3001 --name warm-new \
    --branch test/warm-new --title T --url U --max-sessions 3 \
    --evict-warm --no-gh >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" \
    'evicted=fb-evict-expired reason=warm-expired'
check contains "$(cat "$TMP/start.out")" 'evicted=fb-evict-soon reason=warm-evict'
check contains "$(cat "$TMP/start.out")" 'evicted=fb-evict-late reason=warm-evict'
check test "$(grep -c '^evicted=' "$TMP/start.out")" = 3
# The order is the contract, not just the set: expired, least remaining, then
# the next least; the working pane and the non-warm holder are untouched.
check test "$(sed -n '1p' "$FAKE_DIR/killed")" = fb-evict-expired
check test "$(sed -n '2p' "$FAKE_DIR/killed")" = fb-evict-soon
check test "$(sed -n '3p' "$FAKE_DIR/killed")" = fb-evict-late
check test -z "$(grep -xF 'fb-evict-busy' "$FAKE_DIR/killed" || true)"
check test -z "$(grep -xF 'fb-evict-plain' "$FAKE_DIR/killed" || true)"
check test "$(grep -c . "$FAKE_DIR/killed")" = 3
# The evicted runs keep their worktrees; only the tmux session is gone.
check test -d "$WREPO/.worktrees/evict-expired"
check test ! -e "$WREPO/.worktrees/evict-expired/.supervisor-warm"
check test -d "$WREPO/.worktrees/warm-new"
check test ! -e "$WREPO/.worktrees/warm-new/.supervisor-warm"
check test "$(grep -c . "$FAKE_DIR/session")" = 3

# Without --evict-warm the limit still refuses and lists what holds a slot.
if PATH="$TMP/bin:$PATH" "$TOOL" --root "$WREPO" start --issue 3002 \
    --name warm-refused --branch test/warm-refused --title T --url U \
    --max-sessions 3 --no-gh >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'holding_slot=evict-plain'
check contains "$(cat "$TMP/start.out")" '--evict-warm'
check test ! -e "$WREPO/.worktrees/warm-refused"

# ---- start --keep-warm and autostop --keep-warm ----
fake_clear
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
: >"$FAKE_DIR/ready"
if PATH="$TMP/bin:$PATH" FREEBUFF_START_JITTER=0 \
    "$TOOL" --root "$WREPO" start --issue 3003 --name warm-mark \
    --branch test/warm-mark --title T --url U --keep-warm --no-gh \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
# Without a bound the hold is allowed but warns about the next admission.
check contains "$(cat "$TMP/start.out")" 'warn=keep-warm-without-max-sessions'
check contains "$(cat "$TMP/start.out")" 'warm=yes until='
check test -f "$WREPO/.worktrees/warm-mark/.supervisor-warm"
check contains "$(cat "$WREPO/.worktrees/warm-mark/.supervisor.log")" 'warm=kept'

# The watcher keeps the finished session until the window closes and then
# stops it, so an idle hold cannot outlive the hour it was kept for.
printf 'state=done\n' >"$WREPO/.worktrees/warm-mark/.agent-result"
NOW=$(date +%s)
printf 'started_epoch=%s\nends_epoch=%s\n' "$((NOW - 3598))" "$((NOW + 2))" \
    >"$WREPO/.worktrees/warm-mark/.supervisor-hour"
fake_session warm-mark "$IDLE_PANE"
if "$TOOL" --root "$WREPO" autostop warm-mark --keep-warm \
    --idle-seconds 0 --poll 1 --timeout 20 >"$TMP/autostop.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/autostop.out")" 'warm=kept'
check contains "$(cat "$TMP/autostop.out")" 'reason=warm-expired'
check grep -qxF 'fb-warm-mark' "$FAKE_DIR/killed"
check test ! -e "$WREPO/.worktrees/warm-mark/.supervisor-warm"
check test -d "$WREPO/.worktrees/warm-mark"

fake_clear

# ---- claims: the optional Concord overlap check (#69) ----
# The shim in lib.sh answers `concord check` from $FAKE_DIR/concord_claims, so
# no Concord install, MCP client or network is involved. The first session's
# claim is what its agent writes to the workspace after reading the brief
# (`concord work start`, now named in .task.md); the second launch only has
# to name it. FREEBUFF_CONCORD is the opt-in switch, so a developer's real
# Concord is never reached.
export FREEBUFF_CONCORD="$TMP/concord-bin/concord"
: >"$FAKE_DIR/concord_claims"

# No claim yet: --claims checks the paths before the worktree exists, records
# them in .task.md for the agent to claim, and otherwise changes nothing.
if "$TOOL" --root "$REPO" start --issue 1300 --name test-claims \
    --branch test/claims --title T --url U --no-start \
    --claims 'src/claimed.sh, src/other.sh' >"$TMP/claims.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/claims.out")" 'claims=ok files=2'
check contains "$(cat "$REPO/.worktrees/test-claims/.task.md")" '## Claims'
check contains "$(cat "$REPO/.worktrees/test-claims/.task.md")" '`src/claimed.sh`'
check contains "$(cat "$REPO/.worktrees/test-claims/.task.md")" '`src/other.sh`'
check contains "$(cat "$FAKE_DIR/concord_calls")" 'check src/claimed.sh src/other.sh'

# A second session on a path the first task claims fails before a worktree is
# spent, and the claimant is named rather than left in a raw log line.
printf 'T-first\tagent-a\tsrc/claimed.sh\n' >"$FAKE_DIR/concord_claims"
if "$TOOL" --root "$REPO" start --issue 1301 --name test-claims-two \
    --branch test/claims-two --title T --url U --no-start \
    --claims 'src/claimed.sh src/unclaimed.sh' >"$TMP/claims.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/claims.out")" 'claims=overlap files=2'
check contains "$(cat "$TMP/claims.out")" 'claimant=T-first (agent-a)'
check test ! -e "$REPO/.worktrees/test-claims-two"
check test -z "$(git -C "$REPO" show-ref --verify --quiet refs/heads/test/claims-two && echo made || true)"

# No Concord: a named skip, exit 0, and the worktree is created exactly as
# without the flag. This is the accepted no-behaviour-change case.
if FREEBUFF_CONCORD=/nonexistent/concord "$TOOL" --root "$REPO" start \
    --issue 1302 --name test-claims-off --branch test/claims-off --title T --url U \
    --no-start --claims src/new.sh >"$TMP/claims.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/claims.out")" 'claims=skipped reason=no-concord'
check test -d "$REPO/.worktrees/test-claims-off"

# The CI / pre-push path maps changed files (here an untracked one) to
# `concord check`, and --task excludes the run's own claim.
: >"$FAKE_DIR/concord_claims"
mkdir -p "$REPO/src"
printf 'x\n' >"$REPO/src/new.sh"
out=$("$TOOL" --root "$REPO" claims --base main)
# The untracked file is the only change against main, so the mapped set is
# exactly it; the test does not need the names echoed to prove that.
check contains "$out" 'claims=ok files=1'
printf 'T-mine\tagent-b\tsrc/new.sh\n' >"$FAKE_DIR/concord_claims"
if "$TOOL" --root "$REPO" claims --base main >"$TMP/claims.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/claims.out")" 'claims=overlap'
check contains "$(cat "$TMP/claims.out")" 'claimant=T-mine (agent-b)'
out=$("$TOOL" --root "$REPO" claims --base main --task T-mine)
check contains "$out" 'claims=ok'
# And without Concord the hook is a clean no-op, so it can be installed today.
if FREEBUFF_CONCORD=/nonexistent/concord "$TOOL" --root "$REPO" claims \
    --base main >"$TMP/claims.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/claims.out")" 'claims=skipped reason=no-concord'
rm -f "$REPO/src/new.sh"
rmdir "$REPO/src" 2>/dev/null || true

# ---- the Concord identity a session reports under (#104) ----
# Every linked worktree shares the primary checkout's store, so two sessions
# report as one agent unless each carries its own id. The command line the
# fake tmux recorded is what the client would have inherited, so these checks
# read the launch, not a note about it.
mkdir -p "$REPO/.concord"
: >"$FAKE_DIR/ready"
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
launch_lines=$(wc -l <"$FAKE_DIR/launch" 2>/dev/null | tr -d ' ' || true)
launch_lines=${launch_lines:-0}
if launch_brief test-id-one 1310 >"$TMP/id.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
id_line=$(sed -n "$((launch_lines + 1))p" "$FAKE_DIR/launch")
check contains "$id_line" 'CONCORD_AGENT_ID=freebuff:test-id-one'
check contains "$id_line" "CONCORD_REPO_ROOT=$REPO/.worktrees/test-id-one"
check contains "$(cat "$REPO/.worktrees/test-id-one/.supervisor.log")" \
    'concord=identity agent=freebuff:test-id-one'

# A second session at the same time gets a different id, because the id is the
# name and nothing else.
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
launch_lines=$((launch_lines + 1))
if launch_brief test-id-two 1311 >"$TMP/id.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
two_line=$(sed -n "$((launch_lines + 1))p" "$FAKE_DIR/launch")
check contains "$two_line" 'CONCORD_AGENT_ID=freebuff:test-id-two'
check contains "$two_line" "CONCORD_REPO_ROOT=$REPO/.worktrees/test-id-two"
check test "$two_line" != "$id_line"

# No store: the launch is exactly what it was, and one line says why.
rm -rf "$REPO/.concord"
: >"$FAKE_DIR/sent"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
launch_lines=$((launch_lines + 1))
if launch_brief test-id-off 1312 >"$TMP/id.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -z "$(sed -n "$((launch_lines + 1))p" "$FAKE_DIR/launch" |
    grep -F 'CONCORD_AGENT_ID' || true)"
check contains "$(cat "$REPO/.worktrees/test-id-off/.supervisor.log")" \
    'concord=skipped reason=no-concord'
unset FREEBUFF_CONCORD

# ---- a merged PR ends its row (#398) ----
# A PR that merged is the end of a run, but nothing in the session said so: the
# row kept reading `working` and kept spending the rest of its paid hour. The
# PR's own state is the evidence, and the branch tip's place in origin/main is
# the local answer when there is no PR to read. merged-a landed, merged-b is
# open, merged-c was closed without a merge and merged-d has made no commit of
# its own while main moved on past it.
MREPO="$TMP/merged-repo"
git init -q "$MREPO"
git -C "$MREPO" config user.email test@example.invalid
git -C "$MREPO" config user.name Test
git -C "$MREPO" config commit.gpgsign false
printf 'base\n' >"$MREPO/README.md"
git -C "$MREPO" add README.md
git -C "$MREPO" commit -qm init
git -C "$MREPO" branch -M main
git -C "$MREPO" remote add origin https://github.com/owner/merged.git

MA="$MREPO/.worktrees/merged-a"
git -C "$MREPO" worktree add -q "$MA" -b issue/398-a

MB="$MREPO/.worktrees/merged-b"
git -C "$MREPO" worktree add -q "$MB" -b issue/398-b
printf 'open\n' >"$MB/b.txt"
git -C "$MB" add b.txt
git -C "$MB" commit -qm 'feat: open work'

MC="$MREPO/.worktrees/merged-c"
git -C "$MREPO" worktree add -q "$MC" -b issue/398-c
printf 'withdrawn\n' >"$MC/c.txt"
git -C "$MC" add c.txt
git -C "$MC" commit -qm 'feat: withdrawn work'

# merged-d is created before main moves on, so its tip ends up an ancestor of
# origin/main without being its tip: the launch-before-the-last-merge case,
# which has made no commit of its own and so is not a merged one.
MD="$MREPO/.worktrees/merged-d"
git -C "$MREPO" worktree add -q "$MD" -b issue/398-d

printf 'landed\n' >"$MA/a.txt"
git -C "$MA" add a.txt
git -C "$MA" commit -qm 'feat: landed work'
# main takes the branch with a merge commit, so the branch tip is in main
# without being main's tip: the local answer, and not a fast-forward.
git -C "$MREPO" merge -q --no-ff issue/398-a -m 'merge issue/398-a'
git -C "$MREPO" update-ref refs/remotes/origin/main \
    "$(git -C "$MREPO" rev-parse main)"

# gh's own `--state all` answer: head, number, url, state and title, tab
# separated, which is the shape both the table pass and the row helpers parse.
printf 'issue/398-a\t401\thttps://example.test/pr/401\tMERGED\tfeat: landed work (#398)\nissue/398-b\t402\thttps://example.test/pr/402\tOPEN\tfeat: open work (#398)\nissue/398-c\t403\thttps://example.test/pr/403\tCLOSED\tfeat: withdrawn work (#398)\n' \
    >"$FAKE_GH_PR_LIST"
fake_clear
fake_session merged-a "$BUSY_PANE"
fake_add_session merged-b
fake_add_session merged-c
fake_add_session merged-d

# The table: the merged row is done and its CHECK names why, the closed one is
# named and left alone, and the open one keeps reading as work in flight.
out=$("$TOOL" --root "$MREPO" sessions)
check contains "$out" 'https://example.test/pr/401'
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-a" { print $2 }')" = done
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-a" { print $6 }')" = done
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-a" { print $7 }')" = merged
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-b" { print $2 }')" = working
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-b" { print $7 }')" = -
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-c" { print $2 }')" = working
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-c" { print $7 }')" = closed
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-d" { print $2 }')" = working
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-d" { print $7 }')" = -
check contains "$out" 'finished=1'

# --json names the state as its own field, and a merged row carries it into
# state, result and result_check so no consumer has to infer the merge.
out=$("$TOOL" --root "$MREPO" sessions --json)
check json_ok "$out"
check contains "$out" '"pr_state": "merged"'
check contains "$out" '"pr_state": "closed"'
check contains "$out" '"pr_state": null'

# status says the same, and a merged row's state is done, not unknown.
out=$("$TOOL" --root "$MREPO" status merged-a)
check contains "$out" 'state=done'
check contains "$out" 'pr=#401 https://example.test/pr/401 feat: landed work (#398)'
check contains "$out" 'pr_state=merged'
out=$("$TOOL" --root "$MREPO" status --json merged-a)
check json_ok "$out"
check contains "$out" '"state": "done"'
check contains "$out" '"result_state": null'
check contains "$out" '"pr_state": "merged"'
out=$("$TOOL" --root "$MREPO" status merged-c)
check contains "$out" 'pr_state=closed'
check contains "$out" 'state=unknown'

# --no-gh degrades to the local answer: the tip is in origin/main, so the row
# still ends, and a branch that has made no commit of its own is a run that
# has not started rather than one that finished.
: >"$FAKE_GH_PR_LIST"
out=$("$TOOL" --root "$MREPO" sessions --no-gh)
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-a" { print $2 }')" = done
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-a" { print $7 }')" = merged
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-b" { print $7 }')" = -
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-d" { print $2 }')" = working
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-d" { print $7 }')" = -
out=$("$TOOL" --root "$MREPO" status --no-gh merged-a)
check contains "$out" 'state=done'
check contains "$out" 'pr_state=merged'
out=$("$TOOL" --root "$MREPO" status --no-gh merged-d)
check test -z "$(printf '%s\n' "$out" | grep '^pr_state=' || true)"

# stop --pr-merged stops exactly the landed one and keeps the worktree, as
# stop always does; the open, closed and unstarted rows are named and kept.
printf 'issue/398-a\t401\thttps://example.test/pr/401\tMERGED\tfeat: landed work (#398)\nissue/398-b\t402\thttps://example.test/pr/402\tOPEN\tfeat: open work (#398)\nissue/398-c\t403\thttps://example.test/pr/403\tCLOSED\tfeat: withdrawn work (#398)\n' \
    >"$FAKE_GH_PR_LIST"
: >"$FAKE_DIR/killed"
out=$("$TOOL" --root "$MREPO" stop --pr-merged)
check contains "$out" 'stop name=merged-a reason=pr-merged'
check contains "$out" 'skip name=merged-b reason=pr-open'
check contains "$out" 'skip name=merged-c reason=pr-closed'
check contains "$out" 'skip name=merged-d reason=pr-none'
check contains "$out" 'stopped=1 kept=3'
check test "$(grep -c . "$FAKE_DIR/killed")" = 1
check grep -qxF 'fb-merged-a' "$FAKE_DIR/killed"
check test -d "$MA"
check test -d "$MB"
check contains "$(cat "$MA/.supervisor.log")" 'reason=pr-merged'

# A NAME and the sweep are different commands, and mixing them is refused
# rather than guessed at.
if "$TOOL" --root "$MREPO" stop --pr-merged merged-a >"$TMP/pr-merged.out" 2>&1
then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/pr-merged.out")" 'takes no NAME'

# ---- a conflicting PR is named instead of waited on (#406) ----
# GitHub creates no pull_request run for a PR whose merge commit it cannot
# build, so `gh pr checks` answers "no checks reported" and exits 0 forever.
# The merge state comes back with the `gh pr list` the table already pays for:
# CHECK names the conflict, and an UNKNOWN state (GitHub still computing) is
# not a conflict and keeps reading `-`.
CX="$MREPO/.worktrees/conflict-x"
git -C "$MREPO" worktree add -q "$CX" -b issue/406-x
printf 'conflict\n' >"$CX/x.txt"
git -C "$CX" add x.txt
git -C "$CX" commit -qm 'feat: conflicting work'
CY="$MREPO/.worktrees/conflict-y"
git -C "$MREPO" worktree add -q "$CY" -b issue/406-y
printf 'unknown\n' >"$CY/y.txt"
git -C "$CY" add y.txt
git -C "$CY" commit -qm 'feat: uncomputed work'

# gh's own shape: head, number, url, state, title, mergeable, mergeStateStatus.
printf 'issue/406-x\t406\thttps://example.test/pr/406\tOPEN\tfeat: conflicting work (#406)\tCONFLICTING\tDIRTY\nissue/406-y\t407\thttps://example.test/pr/407\tOPEN\tfeat: uncomputed work (#406)\tUNKNOWN\tUNKNOWN\nissue/398-b\t402\thttps://example.test/pr/402\tOPEN\tfeat: open work (#398)\tMERGEABLE\tCLEAN\n' \
    >"$FAKE_GH_PR_LIST"
fake_session conflict-x "$BUSY_PANE"
fake_add_session conflict-y

# One `gh pr list` answers every row: the merge state asks for no second call.
: >"$GH_LOG"
out=$("$TOOL" --root "$MREPO" sessions)
check test "$(grep -c 'pr list' "$GH_LOG")" -eq 1
check test "$(printf '%s\n' "$out" | awk '$1 == "conflict-x" { print $7 }')" = conflict
check test "$(printf '%s\n' "$out" | awk '$1 == "conflict-y" { print $7 }')" = -
check test "$(printf '%s\n' "$out" | awk '$1 == "merged-b" { print $7 }')" = -

out=$("$TOOL" --root "$MREPO" sessions --json)
check json_ok "$out"
check contains "$out" '"pr_mergeable": "conflicting"'
check contains "$out" '"pr_mergeable": null'
check contains "$out" '"pr_state": "open"'

# status names the merge state beside the PR line and in --json; the row's
# own state is untouched, because a conflict is a thing to rebase, not an end.
out=$("$TOOL" --root "$MREPO" status conflict-x)
check contains "$out" 'pr=#406 https://example.test/pr/406 feat: conflicting work (#406)'
check contains "$out" 'pr_state=open'
check contains "$out" 'pr_mergeable=conflicting'
# The state is the agent's result, not the PR's: a conflict changes no state.
check contains "$out" 'state=unknown'
out=$("$TOOL" --root "$MREPO" status --json conflict-x)
check json_ok "$out"
check contains "$out" '"pr_mergeable": "conflicting"'
check contains "$out" '"pr_state": "open"'
out=$("$TOOL" --root "$MREPO" status conflict-y)
check test -z "$(printf '%s\n' "$out" | grep '^pr_mergeable=' || true)"
out=$("$TOOL" --root "$MREPO" status --json conflict-y)
check contains "$out" '"pr_mergeable": null'

# --no-gh leaves the field empty rather than guessing a merge state it never
# read, the same way it leaves the PR column empty.
out=$("$TOOL" --root "$MREPO" sessions --no-gh --json)
check contains "$out" '"pr_mergeable": null'
out=$("$TOOL" --root "$MREPO" status --no-gh conflict-x)
check test -z "$(printf '%s\n' "$out" | grep '^pr_mergeable=' || true)"

: >"$FAKE_GH_PR_LIST"
fake_clear

# ---- one object from the launch that answers it (#493) ----
# A scripted launch cannot tell "started" from "still preparing" from "dead"
# while start prints note lines and then sits in the TUI. --json answers the
# same call with one object on both paths, built from the notes the launch
# already printed, and leaves the exit status alone.
export PATH="$TMP/bin:$PATH"
export FREEBUFF_BIN="$TMP/bin/freebuff"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear

json=$("$TOOL" --root "$REPO" start --issue 1030 --name test-json \
    --branch test/json --title T --url U --json --no-start)
check json_ok "$json"
check contains "$json" '"name": "test-json"'
check contains "$json" '"session": "fb-test-json"'
check contains "$json" "\"worktree\": \"$REPO/.worktrees/test-json\""
check contains "$json" '"branch": "test/json"'
check contains "$json" '"issue": 1030'
check contains "$json" '"sent": "no"'
check contains "$json" '"ready": "no"'
check contains "$json" '"reason": null'
# One object, and no note line beside it: the human view is what moved.
check test "$(printf '%s\n' "$json" | grep -c '^{')" = 1
check test -z "$(printf '%s\n' "$json" | grep '^session=' || true)"

# The same call that starts a session returns sent=yes and ready=yes.
: >"$FAKE_DIR/ready"
if launch_brief test-json-live 1031 --json --no-gh \
    >"$TMP/json-live.out" 2>"$TMP/json-live.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$(cat "$TMP/json-live.out")"
check contains "$(cat "$TMP/json-live.out")" '"session": "fb-test-json-live"'
check contains "$(cat "$TMP/json-live.out")" '"sent": "yes"'
check contains "$(cat "$TMP/json-live.out")" '"ready": "yes"'
check contains "$(cat "$TMP/json-live.out")" '"reason": null'
# The pane tail a person reads is on stderr, so stdout stays one object.
check test -s "$TMP/json-live.err"

# A refusal answers the same shape: the verdict and its word on stdout, the
# sentence a person reads on stderr, and exit 1 as without --json.
if "$TOOL" --root "$REPO" start --issue 1032 --name test-json-live \
    --branch test/json-ref --title T --url U --json --no-start \
    >"$TMP/json-ref.out" 2>"$TMP/json-ref.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check json_ok "$(cat "$TMP/json-ref.out")"
check contains "$(cat "$TMP/json-ref.out")" '"sent": "no"'
check contains "$(cat "$TMP/json-ref.out")" '"reason": "refused"'
check contains "$(cat "$TMP/json-ref.err")" 'worktree already exists'
check test -z "$(grep -F 'worktree already exists' "$TMP/json-ref.out" || true)"

fake_clear
rm -f "$FAKE_DIR/ready"
for name in test-json-live test-json; do
    git -C "$REPO" worktree remove --force "$REPO/.worktrees/$name" \
        >/dev/null 2>&1 || true
done
git -C "$REPO" branch -D test/json test/test-json-live >/dev/null 2>&1 || true

# ---- a launch names a stale base instead of cutting from it (#529) --------
# `start` cuts from the local main and never fetches, so a checkout left behind
# by a merge hands out a base that is already behind: the branch is behind
# before the agent types a key, and the PR comes back unmergeable. origin/<base>
# is what the last fetch left, so the launch names the distance and --json
# carries it. It is a warning, not a refusal, and --base origin/main is the
# fetched tip itself.
BREPO="$TMP/behind-base"
git init -q "$BREPO"
git -C "$BREPO" config user.email test@example.invalid
git -C "$BREPO" config user.name Test
git -C "$BREPO" config commit.gpgsign false
printf 'hello\n' >"$BREPO/README.md"
git -C "$BREPO" add README.md
git -C "$BREPO" commit -qm init
git -C "$BREPO" branch -M main
git -C "$BREPO" remote add origin https://github.com/owner/behind.git
# Two commits origin/main has and this main does not, left by a fetch nobody
# ran again: the ref is set directly, so nothing here touches a network.
git -C "$BREPO" checkout -q -b fetched main
for n in one two; do
    printf '%s\n' "$n" >"$BREPO/fetched-$n.txt"
    git -C "$BREPO" add "fetched-$n.txt"
    git -C "$BREPO" commit -qm "test: fetched $n"
done
git -C "$BREPO" update-ref refs/remotes/origin/main refs/heads/fetched
git -C "$BREPO" checkout -q main

if out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-base \
    --branch test/behind-base --title T --url U --no-start 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'base=main base_behind=2 hint=git fetch origin (or pass --base origin/main)'
# The count is a warning: the worktree is still cut, from the ref it was given,
# and the line comes before the worktree exists.
check test -d "$BREPO/.worktrees/behind-base"
check test "$(git -C "$BREPO" rev-parse main)" = "$(git -C "$BREPO" rev-parse test/behind-base)"

# --base origin/main is the documented answer, and it has nothing to compare:
# the ref is the fetched tip, so no warning and no count.
if out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-remote \
    --branch test/behind-remote --base origin/main --title T --url U --no-start 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -z "$(printf '%s\n' "$out" | grep 'base_behind=' || true)"
check test "$(git -C "$BREPO" rev-parse origin/main)" = "$(git -C "$BREPO" rev-parse test/behind-remote)"

# A base level with its remote says nothing at all.
git -C "$BREPO" update-ref refs/remotes/origin/main refs/heads/main
if out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-level \
    --branch test/behind-level --title T --url U --no-start 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -z "$(printf '%s\n' "$out" | grep 'base_behind=' || true)"

# The plan names it too, and nothing is created by a plan.
git -C "$BREPO" update-ref refs/remotes/origin/main refs/heads/fetched
out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-plan \
    --branch test/behind-plan --title T --url U --dry-run)
check contains "$out" 'base=main'
check contains "$out" 'base_behind=2 hint=git fetch origin (or pass --base origin/main)'
check test ! -e "$BREPO/.worktrees/behind-plan"

# --json carries the same answer as the number a script reads: 0 when the base
# is level, the distance when it is behind, and null when --base names the tip.
out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-json-dry \
    --branch test/behind-json-dry --title T --url U --json --dry-run)
check json_ok "$out"
check contains "$out" '"base_behind": 2'
check test ! -e "$BREPO/.worktrees/behind-json-dry"
git -C "$BREPO" update-ref refs/remotes/origin/main refs/heads/main
out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-json-level \
    --branch test/behind-json-level --title T --url U --json --dry-run)
check json_ok "$out"
check contains "$out" '"base_behind": 0'
out=$("$TOOL" --root "$BREPO" start --issue 529 --name behind-json-remote \
    --branch test/behind-json-remote --base origin/main --title T --url U \
    --json --dry-run)
check json_ok "$out"
check contains "$out" '"base_behind": null'

# The line is in the manual, not only in the code.
check contains "$("$TOOL" help start)" 'base_behind'

# ---- a live supd daemon owns the machine (#585) ---------------------------
# ADR 0004 makes the daemon the singleton owner of sessions; while it is live
# the CLI refuses to mutate the machine behind it. The pid file is the read, so
# the checks need no daemon: the test's own shell is the live process, and a
# number no process holds is the stale one.
printf 'pid=%s\n' "$$" >"$REPO/.supd.pid"
if out=$("$TOOL" --root "$REPO" start --issue 585 --name daemon-bypass \
    --branch test/daemon-bypass --title T --url U 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'a supd daemon owns this machine'
check contains "$out" "pid=$$"
check contains "$out" 'supd start'
check contains "$out" 'Nothing was created.'
check test ! -e "$REPO/.worktrees/daemon-bypass"

if out=$("$TOOL" --root "$REPO" resume test-999 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'resume: a supd daemon owns this machine'
check contains "$out" 'Nothing was created.'

if out=$("$TOOL" --root "$REPO" stop test-999 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'stop: a supd daemon owns this machine'
check contains "$out" 'Nothing was stopped.'

# A dry run is a read, so it still prints the plan the daemon would refuse.
if out=$("$TOOL" --root "$REPO" start --issue 585 --name daemon-dry \
    --branch test/daemon-dry --title T --url U --dry-run 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'worktree='
check test -z "$(printf '%s\n' "$out" | grep 'supd daemon' || true)"

# A stale pid is not an owner: the CLI behaves exactly as it did before.
printf 'pid=999999\n' >"$REPO/.supd.pid"
if out=$("$TOOL" --root "$REPO" stop no-such-session 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'stop: unknown session: no-such-session'
check test -z "$(printf '%s\n' "$out" | grep 'supd daemon' || true)"
rm -f "$REPO/.supd.pid"
