#!/usr/bin/env bash
# Area: finish (#178) — a dead worktree finished into a PR without a new
# vendor session: the commit and its subject, the merge and its conflict, the
# rebuild, the area gate, push and `gh pr create`, the refusals, --dry-run and
# --json. Every fixture is a repo and a bare remote of its own, so no session,
# no vendor slot and no network is involved.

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
    if cmp -s "$here/artifact" "$here/part.sh"; then
        printf 'build=ok\n'
        exit 0
    fi
    printf 'build=stale\n' >&2
    exit 1
fi
cat "$here/part.sh" >"$here/artifact"
printf 'build=ok out=%s\n' "$here/artifact"
SH
    chmod +x "$finish_root/build.sh"
    printf 'v1\n' >"$finish_root/part.sh"
    printf 'v1\n' >"$finish_root/artifact"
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
    git -C "$finish_root" add build.sh part.sh artifact test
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
    if out=$(bash "$TOOL" --root "$finish_root" finish "$@" 2>"$finish_err"); then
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
out=$(bash "$TOOL" --root "$finish_root" status t178-finish --no-gh)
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

check contains "$(bash "$TOOL" --help 2>&1)" 'finish NAME [--issue N]'
if out=$(bash "$TOOL" --root "$finish_root" finish 2>&1); then rc=0; else rc=$?; fi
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
