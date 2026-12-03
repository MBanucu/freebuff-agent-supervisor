#!/usr/bin/env bash
# Area: finish (#178) — a dead worktree finished into a PR without a new
# vendor session: the commit and its subject, the merge and its conflict, the
# rebuild, the area gate, push and `gh pr create`, the refusals, --dry-run and
# --json. Also `rebase` (#325), the replay onto the base that drops the built
# artifact and continues a stopped rebase without blaming a conflict, and its
# `--push` (#525), which lands the head that replay rewrote. Every
# fixture is a repo and a bare remote of its own, so no session, no vendor slot
# and no network is involved.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

finish_root=''
finish_wt=''
finish_remote=''
finish_err="$TMP/finish-err"

finish_setup() {
    # finish_setup -> a fresh repo, a bare remote and one branch worktree at
    # $finish_root/.worktrees/t178-finish. origin stays GitHub-shaped so
    # repo_slug answers, and its push URL is the bare repo so finish pushes
    # offline. The fixture files are committed on main, so a worktree cut from
    # it starts clean and with no commit of its own.
    rm -rf "$TMP/finish-repo" "$TMP/finish-remote.git"
    finish_root="$TMP/finish-repo"
    finish_wt="$finish_root/.worktrees/t178-finish"
    finish_remote="$TMP/finish-remote.git"
    git init -q --bare "$finish_remote"
    mkdir -p "$finish_root"
    git -C "$finish_root" init -q
    git -C "$finish_root" config user.email test@example.invalid
    git -C "$finish_root" config user.name Test
    git -C "$finish_root" config commit.gpgsign false
    git -C "$finish_root" remote add origin https://github.com/owner/repo.git
    git -C "$finish_root" remote set-url --push origin "$finish_remote"
    printf 'hello\n' >"$finish_root/README.md"
    git -C "$finish_root" add README.md
    git -C "$finish_root" commit -qm init
    git -C "$finish_root" branch -M main

    # A build script that really rebuilds and checks, so step 3 is the two
    # commands and not a stub that proves nothing.
    cat >"$finish_root/build.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
if [ "${1:-}" = --check ]; then
    if cmp -s "$here/spawn-freebuff-agent" "$here/part.sh"; then
        printf 'build=ok\n'
        exit 0
    fi
    printf 'build=stale\n' >&2
    exit 1
fi
# A region the build owns, like src/00-head.sh's map block (#139): a rebuild
# rewrites it, so a branch rebased over a conflict there has it dirty while
# the artifact looks right.
cat "$here/part.sh" >"$here/gen.txt"
cat "$here/part.sh" >"$here/spawn-freebuff-agent"
printf 'build=ok out=%s\n' "$here/spawn-freebuff-agent"
SH
    chmod +x "$finish_root/build.sh"
    # The artifact keeps the name the delivered tool knows (#325), so the
    # rebase fixture exercises the real path and not a stand-in.
    printf 'v1\n' >"$finish_root/part.sh"
    printf 'v1\n' >"$finish_root/spawn-freebuff-agent"
    printf 'v1\n' >"$finish_root/gen.txt"
    # A minimal harness and two areas, so finish runs the same
    # `. test/lib.sh && . test/<area>.sh` shape the delivered tool runs while
    # the fixture stays free of any recursion into this suite.
    mkdir -p "$finish_root/test"
    cat >"$finish_root/test/lib.sh" <<'SH'
total=0
failed=0
check() {
    total=$((total + 1))
    "$@" || { failed=$((failed + 1)); printf 'FAIL %s\n' "$*" >&2; }
}
SH
    printf 'check true\ncheck test 1 -eq 1\n' >"$finish_root/test/sample.sh"
    printf 'check false\n' >"$finish_root/test/flaky.sh"
    git -C "$finish_root" add build.sh part.sh spawn-freebuff-agent gen.txt test
    git -C "$finish_root" commit -qm 'test: fixture'
    git -C "$finish_root" update-ref refs/remotes/origin/main refs/heads/main
    git -C "$finish_root" push -q origin main

    git -C "$finish_root" worktree add -q -b feat/178-finish "$finish_wt" main
    # The generated brief is the subject's source; it is run evidence and is
    # excluded, so it never enters the commit.
    cat >"$finish_wt/.task.md" <<'TASK'
# Task: issue #178 — feat: finish a dead worktree into a PR without a new vendor session

Repo: owner/repo. Branch: `feat/178-finish` (based on `main`).
Issue: https://github.com/owner/repo/issues/178
TASK
    fake_clear
    : >"$FAKE_GH_PR_LIST"
    : >"$FAKE_GH_QUEUE"
    : >"$FAKE_GH_RULES"
    : >"$GH_LOG"
}

finish_main_moves() {
    # finish_main_moves -> one commit on main that the branch does not have,
    # pushed, so finish's merge is a real merge and not an up-to-date no-op.
    printf 'main\n' >"$finish_root/main.txt"
    git -C "$finish_root" add main.txt
    git -C "$finish_root" commit -qm 'docs: main moved'
    git -C "$finish_root" update-ref refs/remotes/origin/main refs/heads/main
    git -C "$finish_root" push -q origin main
}

finish_dirty() {
    # finish_dirty -> one uncommitted file, the work the agent left behind.
    printf 'feature\n' >"$finish_wt/feature.txt"
}

finish_run() {
    # finish_run ARGS... -> the tool's status in $rc, stdout in $out and
    # stderr in $finish_err.
    if out=$("$TOOL" --root "$finish_root" finish "$@" 2>"$finish_err"); then
        rc=0
    else
        rc=$?
    fi
}

finish_remote_has() {
    # finish_remote_has -> 0 when the bare remote has the branch.
    git --git-dir="$finish_remote" rev-parse --verify --quiet \
        refs/heads/feat/178-finish >/dev/null 2>&1
}

rebase_run() {
    # rebase_run ARGS... -> the tool's status in $rc, stdout in $out and
    # stderr in $finish_err.
    if out=$("$TOOL" --root "$finish_root" rebase "$@" 2>"$finish_err"); then
        rc=0
    else
        rc=$?
    fi
}

rebase_branch_commit() {
    # rebase_branch_commit MESSAGE FILE -> one commit on the worktree branch,
    # so the replay has something of its own to put onto main.
    printf 'branch work\n' >"$finish_wt/$2"
    git -C "$finish_wt" add "$2"
    git -C "$finish_wt" commit -qm "$1"
}

rebase_main_moves_file() {
    # rebase_main_moves_file FILE CONTENT -> one commit on main, pushed, that
    # changes FILE, so replaying the branch's own change to it conflicts.
    printf '%s\n' "$2" >"$finish_root/$1"
    git -C "$finish_root" add "$1"
    git -C "$finish_root" commit -qm "docs: main changes $1"
    git -C "$finish_root" update-ref refs/remotes/origin/main refs/heads/main
    git -C "$finish_root" push -q origin main
}

rebase_in_progress() {
    # rebase_in_progress -> 0 while the worktree has a stopped rebase.
    local path
    path=$(git -C "$finish_wt" rev-parse --git-path rebase-merge 2>/dev/null || true)
    [ -n "$path" ] && [ -e "$path" ]
}

rebase_idle() {
    # rebase_idle -> 0 when no rebase is left stopped in the worktree. A
    # function, because `test ! cmd` tests a string and always fails.
    ! rebase_in_progress
}

rebase_editor_stub() {
    # rebase_editor_stub PATH -> an $EDITOR that records the call and fails,
    # so a rebase that reaches for one is caught instead of quietly using the
    # developer's (#431).
    cat >"$1" <<'SH'
#!/usr/bin/env bash
printf 'called\n' >>"${REBASE_EDITOR_LOG:?}"
exit 1
SH
    chmod +x "$1"
}

# ---- a dirty worktree, no result file: commit, merge, rebuild, check, PR ----

finish_setup
finish_dirty
finish_main_moves
# A stopped refusal is run evidence too: it must not become a commit.
printf 'The vendor refused this brief.\n' >"$finish_wt/.refusal"
finish_run t178-finish --area sample
check test "$rc" -eq 0
check contains "$out" 'finish=pr'
check contains "$out" 'name=t178-finish'
check contains "$out" 'branch=feat/178-finish'
check contains "$out" 'merged=yes'
check contains "$out" 'build=ok'
check contains "$out" 'checks=2'
check contains "$out" 'checks_failed=0'
check contains "$out" "url=$FAKE_GH_PR_URL"
check test ! -s "$finish_err"
# The worktree is clean and the merge really landed.
check test -z "$(git -C "$finish_wt" status --porcelain)"
check test -f "$finish_wt/main.txt"
# The subject is the brief's title with the issue; the body says why, and no
# changelog was invented.
check test "$(git -C "$finish_wt" log -1 --pretty=%s HEAD^1)" = \
    'feat: finish a dead worktree into a PR without a new vendor session (#178)'
check contains "$(git -C "$finish_wt" log -1 --pretty=%b HEAD^1)" 'The agent ended its turn'
# The recorded refusal is cleared; its sentence stays in the log instead.
check test ! -e "$finish_wt/.refusal"
# The brief, the result and the recorded refusal are never committed.
check test -z "$(git -C "$finish_wt" ls-files .task.md .agent-result .refusal local.properties)"
# The branch is on the remote, at the commit the worktree has.
check finish_remote_has
check test "$(git --git-dir="$finish_remote" rev-parse refs/heads/feat/178-finish)" = \
    "$(git -C "$finish_wt" rev-parse HEAD)"
# gh got the branch, the base, and a body with the issue link and the count.
check grep -q 'pr create' "$GH_LOG"
check grep -q -- '-R owner/repo' "$GH_LOG"
check grep -q -- '--base main' "$GH_LOG"
check grep -q -- '--head feat/178-finish' "$GH_LOG"
check grep -q 'Closes #178' "$GH_LOG"
check grep -q 'ok 2 checks (0 failed)' "$GH_LOG"
# The session reads finished afterwards: state=done and the PR from the file.
out=$("$TOOL" --root "$finish_root" status t178-finish --no-gh)
check contains "$out" 'state=done'
check contains "$out" "result_pr=$FAKE_GH_PR_URL"
check contains "$out" 'result_tests=test/sample.sh: ok 2 checks (0 failed)'

# ---- a clean worktree with no commit of its own: refused, nothing written ----

finish_setup
head_before=$(git -C "$finish_wt" rev-parse HEAD)
finish_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'finish=no reason=nothing'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check test ! -e "$finish_wt/.agent-result"
check test ! -s "$GH_LOG"
check test -z "$(git -C "$finish_wt" status --porcelain)"

# ---- a conflict: stop, name the files, leave the conflict in place ----

finish_setup
finish_main_moves
printf 'branch side\n' >"$finish_wt/main.txt"
head_before=$(git -C "$finish_wt" rev-parse HEAD)
finish_run t178-finish --area sample
check test "$rc" -eq 2
check contains "$out" 'finish=no'
check contains "$out" 'reason=conflict'
check contains "$out" 'files=main.txt'
# The commit happened; the merge was left unresolved for a reviewer.
check test "$(git -C "$finish_wt" rev-parse HEAD)" != "$head_before"
check test -n "$(git -C "$finish_wt" diff --name-only --diff-filter=U)"
check contains "$(cat "$finish_wt/main.txt")" '<<<<<<<'
# Nothing was pushed and no PR was opened.
check test ! -e "$finish_wt/.agent-result"
check test -z "$(grep 'pr create' "$GH_LOG" || true)"
check test "$(git --git-dir="$finish_remote" rev-parse --verify --quiet refs/heads/feat/178-finish || true)" = ''

# ---- an area with a failure: no PR is opened ----

finish_setup
finish_dirty
finish_run t178-finish --area flaky
check test "$rc" -eq 2
check contains "$out" 'finish=no'
check contains "$out" 'reason=checks'
check contains "$out" 'checks=1'
check contains "$out" 'checks_failed=1'
check contains "$(cat "$finish_err")" 'FAIL false'
check test ! -e "$finish_wt/.agent-result"
check test -z "$(grep 'pr create' "$GH_LOG" || true)"
check test "$(git --git-dir="$finish_remote" rev-parse --verify --quiet refs/heads/feat/178-finish || true)" = ''

# ---- a live session on the name: refused, nothing committed ----

finish_setup
finish_dirty
fake_session t178-finish "$IDLE_PANE"
head_before=$(git -C "$finish_wt" rev-parse HEAD)
finish_run t178-finish --area sample
check test "$rc" -eq 2
check contains "$out" 'finish=no'
check contains "$out" 'reason=live'
check contains "$out" 'session=fb-t178-finish'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check test -n "$(git -C "$finish_wt" status --porcelain)"
check test -z "$(grep 'pr create' "$GH_LOG" || true)"
fake_clear

# ---- an open PR on the branch: report it, write nothing ----

finish_setup
finish_dirty
printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
head_before=$(git -C "$finish_wt" rev-parse HEAD)
finish_run t178-finish --area sample
check test "$rc" -eq 2
check contains "$out" 'finish=no'
check contains "$out" 'reason=pr-exists'
check contains "$out" 'pr=7'
check contains "$out" 'url=https://example.test/pr/7'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check test -n "$(git -C "$finish_wt" status --porcelain)"
: >"$FAKE_GH_PR_LIST"

# ---- --dry-run prints the five steps and writes nothing ----

finish_setup
finish_dirty
finish_main_moves
head_before=$(git -C "$finish_wt" rev-parse HEAD)
finish_run t178-finish --dry-run --area sample
check test "$rc" -eq 0
check contains "$out" 'finish=dry-run'
check contains "$out" 'feat: finish a dead worktree into a PR without a new vendor session (#178)'
check contains "$out" 'step=1 commit'
check contains "$out" 'step=2 merge ref=origin/main'
check contains "$out" 'step=3 build'
check contains "$out" 'step=4 checks area=sample'
check contains "$out" 'step=5 publish'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check test -n "$(git -C "$finish_wt" status --porcelain)"
check test ! -e "$finish_wt/.agent-result"
check test -z "$(grep 'pr create' "$GH_LOG" || true)"
check test "$(git --git-dir="$finish_remote" rev-parse --verify --quiet refs/heads/feat/178-finish || true)" = ''

# ---- --no-merge and --no-build skip those steps ----

finish_setup
finish_dirty
finish_run t178-finish --area sample --no-merge --no-build
check test "$rc" -eq 0
check contains "$out" 'merged=no'
check contains "$out" 'build=skipped'
check contains "$out" 'finish=pr'

# ---- --json mirrors the same fields ----

finish_setup
finish_dirty
finish_main_moves
finish_run t178-finish --area sample --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"finish": "pr"'
check contains "$out" '"name": "t178-finish"'
check contains "$out" '"branch": "feat/178-finish"'
check contains "$out" '"merged": "yes"'
check contains "$out" '"build": "ok"'
check contains "$out" '"checks": 2'
check contains "$out" '"checks_failed": 0'
check contains "$out" '"pr": "1"'
check contains "$out" "\"url\": \"$FAKE_GH_PR_URL\""
check contains "$out" '"reason": null'

# A refusal is the same object with the reason named. The live case also
# proves the human hint stays off stdout, or the object would not parse.
finish_setup
finish_dirty
fake_session t178-finish "$IDLE_PANE"
finish_run t178-finish --json
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"finish": "no"'
check contains "$out" '"reason": "live"'
check contains "$out" '"url": null'
fake_clear

# ---- argument handling ----

check contains "$("$TOOL" help finish 2>&1)" 'finish NAME [--issue N]'
if out=$("$TOOL" --root "$finish_root" finish 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'NAME is required'
finish_run t178-finish --bogus
check test "$rc" -eq 1
finish_run t178-finish --area ../evil
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" '--area may only contain'
finish_run no-such-worktree --area sample
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" 'no worktree at'

# ---- rebase: only the built artifact is dirty, so it is dropped and rebuilt ----

finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
# A rebuild the branch never committed is the one dirty path, which is the
# tree `git rebase` refuses: the issue's blocker, before any conflict exists.
printf 'a local rebuild\n' >"$finish_wt/spawn-freebuff-agent"
rebase_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
check contains "$out" 'artifact=discarded'
check contains "$out" 'build=ok'
check contains "$out" 'base=main'
# A replay stays local, so the command the operator used to type by hand is
# the tool's own hint rather than gh's "head branch is not up to date" (#525).
check contains "$out" 'hint=push the replayed branch with:'
check contains "$out" 'push --force-with-lease origin feat/178-finish'
# The replay landed on main, the artifact is what src/ builds, and nothing is
# left dirty: no stash to pop before a push.
check git -C "$finish_wt" merge-base --is-ancestor origin/main HEAD
check test "$(git -C "$finish_wt" rev-parse HEAD^)" = \
    "$(git -C "$finish_root" rev-parse refs/heads/main)"
check test -z "$(git -C "$finish_wt" status --porcelain)"
check cmp -s "$finish_wt/spawn-freebuff-agent" "$finish_wt/part.sh"

# ---- rebase: a real conflict stops, names the file, and continues later ----

finish_setup
printf 'branch side\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
git -C "$finish_wt" commit -qm 'fix: branch changes the source'
rebase_main_moves_file part.sh 'main side'
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'rebase=no'
check contains "$out" 'reason=conflict'
check contains "$out" 'files=part.sh'
check test -n "$(git -C "$finish_wt" diff --name-only --diff-filter=U)"
check contains "$(cat "$finish_wt/part.sh")" '<<<<<<<'
check rebase_in_progress
# A second call before the conflict is resolved says so again instead of
# guessing or restarting the replay.
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'reason=conflict'
check contains "$out" 'files=part.sh'
# The issue's exact state: the conflict is resolved and staged, and the only
# thing left in the worktree is the rebuilt artifact, dirty and unstaged.
# A bare `git rebase --continue` refuses that tree and blames merge conflicts.
printf 'resolved\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
check test -z "$(git -C "$finish_wt" diff --name-only --diff-filter=U)"
# The staged resolution is not in the way; a dirty path that is not the
# artifact still is, and is still named.
printf 'wip\n' >"$finish_wt/notes.txt"
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'rebase=no reason=dirty'
check contains "$out" 'files=notes.txt'
rm -f "$finish_wt/notes.txt"
cat "$finish_wt/part.sh" >"$finish_wt/spawn-freebuff-agent"
check contains "$(git -C "$finish_wt" status --porcelain)" 'spawn-freebuff-agent'
rebase_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
check contains "$out" 'build=ok'
# The rebuilt artifact is a commit, so the branch is pushable as it stands and
# CI's artifact check reads it back.
check contains "$out" 'artifact=committed'
check rebase_idle
check test -z "$(git -C "$finish_wt" status --porcelain)"
check test "$(git -C "$finish_wt" log -1 --pretty=%s)" = \
    'chore: rebuild the artifact (#178)'
check test "$(cat "$finish_wt/part.sh")" = 'resolved'
check cmp -s "$finish_wt/spawn-freebuff-agent" "$finish_wt/part.sh"
# The region the build rewrote rides in the commit with the artifact instead
# of being left dirty for the next CI --check to call stale (#339).
check contains "$(git -C "$finish_wt" show --name-only --pretty=format: HEAD)" 'gen.txt'
check contains "$(git -C "$finish_wt" show --name-only --pretty=format: HEAD)" 'spawn-freebuff-agent'
check cmp -s "$finish_wt/gen.txt" "$finish_wt/part.sh"
check git -C "$finish_wt" merge-base --is-ancestor origin/main HEAD

# ---- rebase: neither the replay nor the continue reaches an editor (#431) ----

# This environment has no $EDITOR, and the rewritten message needs no edit.
# Both halves of the loop run with an editor that fails on the first prompt:
# the replay stops on the conflict, and the continue after the resolution
# still lands instead of stopping at `could not commit staged changes`.
finish_setup
printf 'branch side\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
git -C "$finish_wt" commit -qm 'fix: branch changes the source'
rebase_main_moves_file part.sh 'main side'
rebase_editor_stub "$TMP/rebase-editor"
rebase_editor_log="$TMP/rebase-editor.log"
rm -f "$rebase_editor_log"
export EDITOR="$TMP/rebase-editor" GIT_EDITOR="$TMP/rebase-editor"
export REBASE_EDITOR_LOG="$rebase_editor_log"
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'reason=conflict'
printf 'resolved\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
rebase_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
# The failing stub was never asked, so no prompt could have stopped the run.
check test ! -e "$rebase_editor_log"
check rebase_idle
unset EDITOR GIT_EDITOR REBASE_EDITOR_LOG

# ---- rebase: a dirty path that is not the artifact is named, not overwritten ----

finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'uncommitted\n' >"$finish_wt/notes.txt"
head_before=$(git -C "$finish_wt" rev-parse HEAD)
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'rebase=no'
check contains "$out" 'reason=dirty'
check contains "$out" 'files=notes.txt'
check test "$(cat "$finish_wt/notes.txt")" = 'uncommitted'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check rebase_idle

# ---- rebase: --no-build leaves the artifact to ./build.sh --check ----

finish_setup
# The source changed in a commit that forgot the rebuild, so the artifact is
# stale while the tree is clean.
printf 'v2\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
git -C "$finish_wt" commit -qm 'fix: branch changes the source'
rebase_run t178-finish --no-build
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
check contains "$out" 'build=skipped'
if out=$(cd "$finish_wt" && bash ./build.sh --check 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'build=stale'

# ---- rebase: refusals, --base and --json ----

finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
fake_session t178-finish "$IDLE_PANE"
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'rebase=no reason=live'
check contains "$out" 'session=fb-t178-finish'
fake_clear

finish_setup
rebase_run t178-finish --base no-such-base
check test "$rc" -eq 2
check contains "$out" 'rebase=no reason=no-base'

finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'a local rebuild\n' >"$finish_wt/spawn-freebuff-agent"
rebase_run t178-finish --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"rebase": "ok"'
check contains "$out" '"name": "t178-finish"'
check contains "$out" '"branch": "feat/178-finish"'
check contains "$out" '"base": "main"'
check contains "$out" '"build": "ok"'
check contains "$out" '"pushed": false'
check contains "$out" '"artifact": "discarded"'
check contains "$out" '"reason": null'
check contains "$out" '"files": []'

# A refusal is the same object with the reason named; the hint stays off
# stdout, or the object would not parse.
printf 'uncommitted\n' >"$finish_wt/notes.txt"
rebase_run t178-finish --json
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"rebase": "no"'
check contains "$out" '"reason": "dirty"'
check contains "$out" '"files": ["notes.txt"]'

check contains "$("$TOOL" help rebase 2>&1)" 'rebase NAME [--base REF]'
if out=$("$TOOL" --root "$finish_root" rebase 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'NAME is required'
rebase_run t178-finish --bogus
check test "$rc" -eq 1
rebase_run no-such-worktree
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" 'no worktree at'

# ---- rebase: --push lands the head the replay rewrote (#525) ----

# Without the flag the bare remote keeps what it had, so the PR would still
# report the head the replay replaced. --push is that one command, and the
# verdict says so; the branch the remote has is the replayed one.
finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
rebase_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
check test -z "$(git --git-dir="$finish_remote" rev-parse --verify --quiet \
    refs/heads/feat/178-finish 2>/dev/null || true)"
rebase_run t178-finish --push
check test "$rc" -eq 0
check contains "$out" 'rebase=ok'
check contains "$out" 'build=ok push=ok'
check test -z "$(printf '%s\n' "$out" |
    grep -F 'hint=push the replayed branch' || true)"
check test "$(git --git-dir="$finish_remote" rev-parse \
    refs/heads/feat/178-finish 2>/dev/null || true)" = \
    "$(git -C "$finish_wt" rev-parse HEAD)"

# The queue tests the head its entry names, so a --push on a queued PR is the
# queue refusal and not a force-push: nothing reaches the remote.
finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
printf 'OPEN\ttrue\t1\tQUEUED\n' >"$FAKE_GH_QUEUE"
rebase_run t178-finish --push
check test "$rc" -eq 2
check contains "$out" 'rebase=no reason=queued'
check test -z "$(git --git-dir="$finish_remote" rev-parse --verify --quiet \
    refs/heads/feat/178-finish 2>/dev/null || true)"

# ---- finish: a branch whose PR is in the merge queue is refused (#478) ----

# ADR 0003 has main taking a queue, and a queue tests the head its entry names:
# a push here would leave the entry validating history nobody merges. The
# refusal names the queue rather than the generic `pr-exists`, because the way
# out is a click on the PR page and gh cannot dequeue.
finish_setup
finish_dirty
printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
printf 'OPEN\ttrue\t1\tQUEUED\n' >"$FAKE_GH_QUEUE"
finish_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'finish=no reason=queued'
check contains "$out" 'pr=7'
check contains "$out" 'gh cannot dequeue'
check test -z "$(git --git-dir="$finish_remote" rev-parse --verify --quiet \
    refs/heads/feat/178-finish 2>/dev/null || true)"

# The same branch with a PR nobody queued is still the plain refusal.
finish_setup
finish_dirty
printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
finish_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'finish=no reason=pr-exists'

# ---- rebase: a queued branch is not replayed (#478) ----

# A replay of a branch whose PR is in the queue is the same break finish and
# land refuse by another name: the queue is testing that head.
finish_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
printf 'OPEN\ttrue\t1\tQUEUED\n' >"$FAKE_GH_QUEUE"
rebase_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'rebase=no reason=queued'
check contains "$out" 'gh cannot dequeue'
# Still the branch's own commit and no replay onto main.
check test "$(git -C "$finish_wt" rev-list --count origin/main..HEAD)" -eq 1

# ---- land: stop, rebase, push, wait, merge, rebuild the root, close (#341) ----

land_run() {
    # land_run ARGS... -> the tool's status in $rc, stdout in $out and stderr
    # in $finish_err.
    if out=$("$TOOL" --root "$finish_root" land "$@" 2>"$finish_err"); then
        rc=0
    else
        rc=$?
    fi
}

land_setup() {
    # land_setup -> the finish fixture plus the two things land needs: a bare
    # remote the root checkout can fetch from (land fast-forwards the root),
    # and an open PR whose view and checks are green by default. The defaults
    # live in test/lib.sh's fake gh, so a test only writes the file when it
    # stages a refusal.
    finish_setup
    git -C "$finish_root" remote set-url origin "$finish_remote"
    printf '7\thttps://example.test/pr/7\n' >"$FAKE_GH_PR_LIST"
    : >"$FAKE_GH_PR_VIEW"
    : >"$FAKE_GH_CHECKS"
    printf '7\thttps://example.test/pr/7\tfeat/178-finish\n' >"$FAKE_GH_PR_REF"
    # A first-polls-empty wrapper from the previous test must not outlive it.
    GH_BIN="$TMP/gh-bin/gh"
    rm -f "$TMP/land-gh-left"
    : >"$GH_LOG"
}

land_pr() {
    # land_pr NUMBER -> the open PR `gh pr list` answers for the branch.
    printf '%s\thttps://example.test/pr/%s\n' "$1" "$1" >"$FAKE_GH_PR_LIST"
}

land_checks_empty() {
    # land_checks_empty N -> point $GH_BIN at a gh that answers the next N
    # `pr checks` calls with nothing, the way GitHub does before it has
    # registered a run for a just-pushed head (#363), then hands every call to
    # the suite's stub. The calls left are kept in $TMP/land-gh-left, so a
    # check can prove the loop polled instead of giving up on the first one.
    local n=$1
    cat >"$TMP/land-gh" <<'SH'
#!/usr/bin/env bash
real=${FAKE_GH_REAL:?}
left=$(cat "${FAKE_GH_CHECKS_LEFT:?}" 2>/dev/null || printf '0')
if [ "${1:-}" = pr ] && [ "${2:-}" = checks ] && [ "$left" -gt 0 ]; then
    printf '%s\n' "$((left - 1))" >"$FAKE_GH_CHECKS_LEFT"
    exit 0
fi
exec "$real" "$@"
SH
    chmod +x "$TMP/land-gh"
    export FAKE_GH_REAL="$TMP/gh-bin/gh"
    export FAKE_GH_CHECKS_LEFT="$TMP/land-gh-left"
    printf '%s\n' "$n" >"$FAKE_GH_CHECKS_LEFT"
    GH_BIN="$TMP/land-gh"
}

land_queue_frames() {
    # land_queue_frames LINES... -> $GH_BIN answers each `api graphql` with the
    # next line, the last repeating, so an entry that is accepted, sits and
    # then merges is a poll count instead of a sleep race (#478). The calls
    # made are counted in $TMP/queue-frames/calls. Every other call is the
    # suite's stub.
    local i=0 line
    rm -rf "$TMP/queue-frames"
    mkdir -p "$TMP/queue-frames"
    for line in "$@"; do
        i=$((i + 1))
        printf '%s\n' "$line" >"$TMP/queue-frames/$i"
    done
    printf '0\n' >"$TMP/queue-frames/calls"
    cat >"$TMP/land-gh-queue" <<SH
#!/usr/bin/env bash
real=\${FAKE_GH_REAL:?}
if [ "\${1:-}" = api ] && [ "\${2:-}" = graphql ]; then
    n=\$((\$(cat "$TMP/queue-frames/calls" 2>/dev/null || printf 0) + 1))
    printf '%s\\n' "\$n" >"$TMP/queue-frames/calls"
    last=\$(ls "$TMP/queue-frames" | grep -c '^[0-9]')
    [ "\$n" -le "\$last" ] || n=\$last
    cat "$TMP/queue-frames/\$n"
    exit 0
fi
exec "\$real" "\$@"
SH
    chmod +x "$TMP/land-gh-queue"
    export FAKE_GH_REAL="$TMP/gh-bin/gh"
    GH_BIN="$TMP/land-gh-queue"
}

land_view_frames() {
    # land_view_frames LINES... -> $GH_BIN answers each `pr view` with the next
    # line, the last repeating: the state GitHub reports for a head, then the
    # one it reports for the head a replay pushed (#542). The calls made are
    # counted in $TMP/land-view/calls. Every other call, including the `--pr`
    # read that names the head, is the suite's stub.
    local i=0 line
    rm -rf "$TMP/land-view"
    mkdir -p "$TMP/land-view"
    for line in "$@"; do
        i=$((i + 1))
        printf '%s\n' "$line" >"$TMP/land-view/$i"
    done
    printf '0\n' >"$TMP/land-view/calls"
    cat >"$TMP/land-view-gh" <<SH
#!/usr/bin/env bash
real=\${FAKE_GH_REAL:?}
if [ "\${1:-}" = pr ] && [ "\${2:-}" = view ]; then
    case " \$* " in
        *headRefName*) ;;
        *)
            n=\$((\$(cat "$TMP/land-view/calls" 2>/dev/null || printf 0) + 1))
            printf '%s\\n' "\$n" >"$TMP/land-view/calls"
            last=\$(ls "$TMP/land-view" | grep -c '^[0-9]')
            [ "\$n" -le "\$last" ] || n=\$last
            cat "$TMP/land-view/\$n"
            exit 0
            ;;
    esac
fi
exec "\$real" "\$@"
SH
    chmod +x "$TMP/land-view-gh"
    export FAKE_GH_REAL="$TMP/gh-bin/gh"
    GH_BIN="$TMP/land-view-gh"
}

land_push_log() {
    # land_push_log -> record every push the bare remote receives as
    # `<ref> <new-head>` in $TMP/land-pushes, so a check can count the
    # force-pushes a retried land made. A local push runs the same
    # receive-pack hook the real remote would.
    : >"$TMP/land-pushes"
    cat >"$finish_remote/hooks/post-receive" <<SH
#!/usr/bin/env bash
while read -r old new ref; do
    printf '%s %s\n' "\$ref" "\$new" >>"$TMP/land-pushes"
done
SH
    chmod +x "$finish_remote/hooks/post-receive"
}

land_race() {
    # land_race -> point $GH_BIN at a gh whose first `pr merge` moves the base
    # the way another PR landing does: one commit on main, pushed to the same
    # bare remote land fetches from, then GitHub's refusal for a head that is
    # no longer up to date. Every other call, and the merge after the retry,
    # is the suite's stub. The move happens after the checks poll already
    # answered green, which is the race (#438), and the retry must fetch to
    # see it because a local origin/main is stale by definition.
    cat >"$TMP/land-gh-race" <<SH
#!/usr/bin/env bash
real=\${FAKE_GH_REAL:?}
if [ "\${1:-}" = pr ] && [ "\${2:-}" = merge ] && [ ! -e "$TMP/land-raced" ]; then
    : >"$TMP/land-raced"
    printf 'race\n' >"$finish_root/race.txt"
    git -C "$finish_root" add race.txt
    git -C "$finish_root" commit -qm 'docs: another PR landed'
    git -C "$finish_root" push -q origin main
    printf 'X Pull request 7 is not mergeable: the head branch is not up to date with the base branch.\n' >&2
    exit 1
fi
exec "\$real" "\$@"
SH
    chmod +x "$TMP/land-gh-race"
    rm -f "$TMP/land-raced"
    export FAKE_GH_REAL="$TMP/gh-bin/gh"
    GH_BIN="$TMP/land-gh-race"
}

# ---- land: an up-to-date, green PR is merged without a replay (#542) ----

# land removes the hand sequence; it must not add one. A force-push on a head
# that already passed starts a fresh CI round (4-6 minutes), which is exactly
# what a wave of parallel PRs pays for nothing, so a CLEAN head is merged as
# it stands.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
land_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'pr=7'
check contains "$out" 'issue=178'
check contains "$out" 'build=ok'
check contains "$out" 'stopped=no'
check contains "$out" 'replays=0'
check test ! -s "$finish_err"
check test ! -s "$TMP/land-pushes"
check test -z "$(grep 'rebase=retry' "$finish_err" || true)"
# The merge subject carries the title once, the issue once and the PR once.
check grep -q -- 'pr merge 7 .*--squash --delete-branch=false --subject feat: branch work (#178) (#7)' "$GH_LOG"
check grep -q -- 'issue close 178 .*--reason completed' "$GH_LOG"

# ---- land: a BEHIND PR is replayed once, then merged (#542) ----

# The state an operator fixes by hand every time: another PR landed, GitHub
# reports the head BEHIND and `gh pr merge` refuses it. The replay is the fix,
# the push is the head CI re-runs, and the CLEAN the next read answers is what
# the merge sees.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
land_view_frames $'false\tBEHIND\tfeat: branch work (#178)' \
    $'false\tCLEAN\tfeat: branch work (#178)'
land_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'replays=1'
check contains "$out" 'pr=7'
check contains "$out" 'issue=178'
check contains "$out" 'stopped=no'
check test ! -s "$finish_err"
check test "$(cat "$TMP/land-view/calls")" -ge 2
# One replay, one force-push, at the head land built and on top of main.
check test "$(grep -c '^refs/heads/feat/178-finish ' "$TMP/land-pushes")" -eq 1
check test "$(git --git-dir="$finish_remote" rev-parse refs/heads/feat/178-finish)" = \
    "$(git -C "$finish_wt" rev-parse HEAD)"
check git -C "$finish_wt" merge-base --is-ancestor origin/main HEAD
check grep -q -- 'pr merge 7 .*--squash' "$GH_LOG"
check grep -q -- 'issue close 178 .*--reason completed' "$GH_LOG"

# ---- land: a PR in the merge queue is refused, not replayed (#478) ----

# The entry tests the head it names, so a rebase and a force-push would leave
# it validating history nobody merges. gh cannot dequeue, so the refusal names
# the page rather than leaving an agent to retry.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
printf 'OPEN\ttrue\t2\tQUEUED\n' >"$FAKE_GH_QUEUE"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=queued'
check contains "$out" 'pr=7'
check contains "$out" 'gh cannot dequeue'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"
check test ! -s "$TMP/land-pushes"

# ---- land: a queued base enqueues and waits instead of replaying (#478) ----

# With a merge queue on the base the queue is what resolves "behind", so the
# replay, the force-push and the `behind` retry are gone: land readies a draft,
# enqueues with `gh pr merge` and waits for the entry to merge. The three
# frames are the guard's answer (not queued), the queue taking the entry, and
# the queue merging it.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
printf 'merge_queue\n' >"$FAKE_GH_RULES"
land_queue_frames $'OPEN\tfalse\t0\t-' $'OPEN\ttrue\t1\tMERGEABLE' \
    $'MERGED\tfalse\t0\t-'
export FREEBUFF_LAND_POLL=0
land_run t178-finish --wait 30
unset FREEBUFF_LAND_POLL
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'issue=178'
check grep -q -- 'pr merge 7 .*--squash --delete-branch=false --subject feat: branch work (#178) (#7)' "$GH_LOG"
check grep -q -- 'issue close 178 .*--reason completed' "$GH_LOG"
check test "$(cat "$TMP/queue-frames/calls")" -eq 3
# Nothing was pushed: the head the queue tested is the branch's own.
check test ! -s "$TMP/land-pushes"

# ---- land: an entry the queue puts back is named, not retried (#478) ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'merge_queue\n' >"$FAKE_GH_RULES"
land_queue_frames $'OPEN\tfalse\t0\t-' $'OPEN\ttrue\t1\tMERGEABLE' \
    $'OPEN\tfalse\t0\t-'
export FREEBUFF_LAND_POLL=0
land_run t178-finish --wait 30
unset FREEBUFF_LAND_POLL
check test "$rc" -eq 2
check contains "$out" 'land=no reason=queue'
check contains "$out" 'put the entry back'
check test "$(grep -c 'rebase=retry' "$finish_err" || true)" -eq 0

# ---- land: pending checks are waited out, then refused as checks-pending ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf '2\t0\t1\t3\n' >"$FAKE_GH_CHECKS"
land_run t178-finish --wait 0
check test "$rc" -eq 2
check contains "$out" 'land=no reason=checks-pending'
check contains "$out" 'pr=7'
check contains "$out" 'pending=2'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"
check test -z "$(grep 'issue close' "$GH_LOG" || true)"

# ---- land: an empty checks answer is pending, not a verdict (#363) ----

# Right after the push GitHub has registered no run, so `gh pr checks`
# answers nothing. That is waited out like a pending count and green then
# lands the PR, instead of refusing with reason=checks on the first answer.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_checks_empty 2
export FREEBUFF_LAND_POLL=0
land_run t178-finish --wait 30
unset FREEBUFF_LAND_POLL
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'checks=3'
check test "$(cat "$FAKE_GH_CHECKS_LEFT")" -eq 0
check grep -q -- 'pr merge 7' "$GH_LOG"

# No answer for the whole --wait budget is still a refusal, and it is named
# once the deadline is reached rather than on the first empty answer.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_checks_empty 99
export FREEBUFF_LAND_POLL=1
land_run t178-finish --wait 1
unset FREEBUFF_LAND_POLL
check test "$rc" -eq 2
check contains "$out" 'land=no reason=checks'
check test "$(cat "$FAKE_GH_CHECKS_LEFT")" -lt 99
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# ---- land: a conflicting PR is refused before the checks loop (#406) ----

# GitHub creates no pull_request run for a PR whose merge commit it cannot
# build, so `gh pr checks` would answer "no checks reported" until --wait
# expired. The merge state is read with the `pr view` land already makes, and
# the refusal is named on the first poll, with no `pr checks` call at all.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'false\tDIRTY\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_run t178-finish --wait 30
check test "$rc" -eq 2
check contains "$out" 'land=no reason=conflict'
check contains "$out" 'pr=7'
# A DIRTY head is replayed first -- that is the fix a human applies -- and the
# state it reports after the replay is still the conflict.
check contains "$out" 'replays=1'
check test -z "$(grep 'pr checks' "$GH_LOG" || true)"
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# CONFLICTING is the same PR named the other way the API answers it.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'false\tCONFLICTING\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_run t178-finish --wait 30
check test "$rc" -eq 2
check contains "$out" 'land=no reason=conflict'
check contains "$out" 'replays=1'
check test -z "$(grep 'pr checks' "$GH_LOG" || true)"

# ---- land: a failing check refuses with the count ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf '0\t1\t2\t3\n' >"$FAKE_GH_CHECKS"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=checks-failed'
check contains "$out" 'checks=3 checks_failed=1'
# A red check is not a reason to rewrite the branch: nothing was replayed or
# pushed, and nothing was merged.
check contains "$out" 'replays=0'
check test -z "$(git --git-dir="$finish_remote" rev-parse --verify --quiet \
    refs/heads/feat/178-finish 2>/dev/null || true)"
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# ---- land: a base that moves between the checks poll and the merge (#438) ----

# The rebase did its job; another PR merged between the green poll and the
# merge, so GitHub answers `not up to date` and the checks that just passed
# were for a head the base has left behind. One retry replays onto the moved
# base, force-pushes the new head and waits for its checks, and the PR lands
# instead of being refused for being parallel.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
land_race
land_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$(cat "$finish_err")" 'rebase=retry n=2'
# One force-push: the first attempt merged the head as it stood (CLEAN), so
# only the retry replayed one.
check test "$(grep -c '^refs/heads/feat/178-finish ' "$TMP/land-pushes")" -eq 1
# The replayed head is on the base that moved, not the one the first replay
# saw, which is the whole point of the retry.
check test -f "$finish_wt/race.txt"
check git -C "$finish_wt" merge-base --is-ancestor origin/main HEAD
check grep -q -- 'pr merge 7' "$GH_LOG"

# The retry note is stderr, so a --json run still emits one object.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
land_race
land_run t178-finish --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"land": "merged"'
check contains "$(cat "$finish_err")" 'rebase=retry n=2'

# ---- land: a behind PR is retried to the cap, then refused ----

# The base never moves and the PR stays BEHIND across every replay: the retry
# is bounded, each replay is named on stderr, and the capped verdict is the
# refusal land made before the retry existed. Only one branch update reaches
# the remote, not one per attempt: replaying onto the same base produces the
# same head, so the retried `git push` is up-to-date and the hook fires once.
# The two retry lines are what proves the replays happened.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'false\tBEHIND\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_push_log
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=behind'
check contains "$out" 'the checks passed and the base moved'
check contains "$(cat "$finish_err")" 'rebase=retry n=2'
check contains "$(cat "$finish_err")" 'rebase=retry n=3'
check test "$(grep -c '^refs/heads/feat/178-finish ' "$TMP/land-pushes")" -eq 1
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# --retries 0 is the behaviour before the retry: one replay, one refusal, and
# no retry line to mistake for a landed wave.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'false\tBEHIND\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_push_log
land_run t178-finish --retries 0
check test "$rc" -eq 2
check contains "$out" 'land=no reason=behind'
check test -z "$(grep 'rebase=retry' "$finish_err" || true)"
check test "$(grep -c '^refs/heads/feat/178-finish ' "$TMP/land-pushes")" -eq 1

# ---- land: a draft is readied before the merge ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
printf 'true\tCLEAN\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check grep -q -- 'pr ready 7' "$GH_LOG"
check grep -q -- 'pr merge 7' "$GH_LOG"

# ---- land: a live session whose run is over is stopped, not a refusal ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
fake_session t178-finish "$IDLE_PANE"
printf 'state=done\n' >"$finish_wt/.agent-result"
land_run t178-finish
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'stopped=yes'
rm -f "$finish_wt/.agent-result"
fake_clear

# ---- land: a live session whose run is not over is refused (#425) ----

# `tmux has-session` says the session is live, not that the agent is finished:
# a run with no `.agent-result` is mid-task, and stopping it would kill the run
# and merge the half-finished branch. So it is refused as `working`, nothing is
# rebased or merged, the session is left alone, and the hint names both ways
# on: wait for the run, or --force the stop.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
fake_session t178-finish "$IDLE_PANE"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=working'
check contains "$out" 'pr=7'
check contains "$out" 'stopped=no'
check contains "$out" 'wait for the run to finish'
check contains "$out" 'land t178-finish --force'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"
check test -z "$(grep 'issue close' "$GH_LOG" || true)"
check contains "$(cat "$FAKE_DIR/session")" 'fb-t178-finish'

# `state=working` is the same run said out loud: only a terminal result lets
# land stop a live session.
printf 'state=working\n' >"$finish_wt/.agent-result"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=working'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# --force stops it anyway, for the case where the agent is wedged.
land_run t178-finish --force
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'stopped=yes'
check grep -q -- 'pr merge 7' "$GH_LOG"
rm -f "$finish_wt/.agent-result"
fake_clear

# ---- land: no PR, and a rebase conflict, are named refusals ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
: >"$FAKE_GH_PR_LIST"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=no-pr'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

land_setup
printf 'branch side\n' >"$finish_wt/part.sh"
git -C "$finish_wt" add part.sh
git -C "$finish_wt" commit -qm 'fix: branch changes the source'
rebase_main_moves_file part.sh 'main side'
# The PR is BEHIND, so the replay runs -- and it conflicts, which is left in
# place for a human rather than resolved for them.
printf 'false\tBEHIND\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=no reason=conflict'
check contains "$out" 'files=part.sh'
check rebase_in_progress
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# ---- land: a root checkout on another branch names it (#366) ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
# A local branch with its own commit, and main moving on past it: the root is
# clean, so this is neither a dirty-tree nor a rebase refusal, and the two
# histories diverge, which is what makes --ff-only refuse.
git -C "$finish_root" checkout -q -b local-root
printf 'local\n' >"$finish_root/local.txt"
git -C "$finish_root" add local.txt
git -C "$finish_root" commit -qm 'docs: local root work'
git -C "$finish_root" checkout -q main
rebase_main_moves_file gen.txt 'main again'
git -C "$finish_root" checkout -q local-root
land_run t178-finish
check test "$rc" -eq 2
check contains "$out" 'land=partial reason=root'
check contains "$out" 'root_branch=local-root'
check contains "$out" 'checkout main'
check grep -q -- 'pr merge 7 .*--squash' "$GH_LOG"
git -C "$finish_root" checkout -q main

# ---- land --dry-run prints the plan and writes nothing (#542) ----

# The plan is the two decisions a run makes -- replay and merge -- read from
# the PR, and none of the writes: the live session is not stopped, nothing is
# replayed, pushed, merged or closed, and the head stays where it is.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
fake_session t178-finish "$IDLE_PANE"
printf 'state=done\n' >"$finish_wt/.agent-result"
head_before=$(git -C "$finish_wt" rev-parse HEAD)
land_run t178-finish --dry-run
check test "$rc" -eq 0
check contains "$out" 'land=dry-run'
check contains "$out" 'replay=no'
check contains "$out" 'merge=yes'
check contains "$out" 'checks=3'
check contains "$out" 'stopped=no'
check test "$(git -C "$finish_wt" rev-parse HEAD)" = "$head_before"
check test ! -s "$TMP/land-pushes"
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"
check test -z "$(grep 'issue close' "$GH_LOG" || true)"
check contains "$(cat "$FAKE_DIR/session")" 'fb-t178-finish'

# A pending check is a wait the plan cannot forecast, so it merges nothing.
printf '2\t0\t1\t3\n' >"$FAKE_GH_CHECKS"
land_run t178-finish --dry-run
check test "$rc" -eq 0
check contains "$out" 'land=dry-run'
check contains "$out" 'merge=no'
check contains "$out" 'pending=2'
rm -f "$finish_wt/.agent-result"
fake_clear

# A BEHIND head is the replay, and the plan says so without making one.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_push_log
printf 'false\tBEHIND\tfeat: branch work (#178)\n' >"$FAKE_GH_PR_VIEW"
land_run t178-finish --dry-run
check test "$rc" -eq 0
check contains "$out" 'land=dry-run'
check contains "$out" 'replay=yes'
check contains "$out" 'merge=no'
check test ! -s "$TMP/land-pushes"
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# ---- land --pr names the PR and refuses another branch (#542) ----

# A lookup that answers nothing is not the end: the operator names the PR. The
# head is checked before anything is pushed, because the replay and the merge
# subject are the worktree branch's, not some other PR's.
land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
: >"$FAKE_GH_PR_LIST"
printf '7\thttps://example.test/pr/7\tfeat/999-other\n' >"$FAKE_GH_PR_REF"
land_run t178-finish --pr 7
check test "$rc" -eq 2
check contains "$out" 'land=no reason=pr-branch'
check contains "$out" 'pr=7'
check contains "$out" 'the worktree has feat/178-finish'
check test -z "$(grep 'pr merge' "$GH_LOG" || true)"

# The same number with the worktree's head lands it, without the lookup.
printf '7\thttps://example.test/pr/7\tfeat/178-finish\n' >"$FAKE_GH_PR_REF"
land_run t178-finish --pr 7
check test "$rc" -eq 0
check contains "$out" 'land=merged'
check contains "$out" 'pr=7'
check grep -q -- 'pr merge 7' "$GH_LOG"

# ---- land --json and argument handling ----

land_setup
rebase_branch_commit 'feat: branch work' feature.txt
finish_main_moves
land_run t178-finish --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"land": "merged"'
check contains "$out" '"name": "t178-finish"'
check contains "$out" '"branch": "feat/178-finish"'
check contains "$out" '"pr": "7"'
check contains "$out" '"issue": "178"'
check contains "$out" '"build": "ok"'
check contains "$out" '"stopped": "no"'
check contains "$out" '"reason": null'
check contains "$out" '"checks": 3'
check contains "$out" '"replays": 0'
check contains "$out" '"replay": null'

check contains "$("$TOOL" help land 2>&1)" 'land NAME [--pr N] [--wait SECONDS]'
if out=$("$TOOL" --root "$finish_root" land 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'NAME is required'
land_run t178-finish --bogus
check test "$rc" -eq 1
land_run t178-finish --retries nope
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" '--retries must be a number'
land_run t178-finish --pr nope
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" '--pr must be a number'
land_run no-such-worktree
check test "$rc" -eq 1
check contains "$(cat "$finish_err")" 'no worktree at'
