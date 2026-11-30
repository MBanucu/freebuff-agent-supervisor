#!/usr/bin/env bash
# Shared harness for the deviceless suites. Sourced by the runner, by every
# test area, and by gui-test.sh, so a fixture change is one edit.
#
# A temporary git repo stands in for the project; a fake tmux, a fake stty
# and a stub freebuff stand in for sessions, so no Freebuff, account slot,
# gh, network or phone is needed. The tree is one per area run: the runner
# starts every area in a process of its own, so a listing cannot see a
# worktree or a cast another area left behind (#200).

# shellcheck shell=bash
[ -n "${FB_TEST_LIB-}" ] && return 0
FB_TEST_LIB=1

# An agent session launched with --no-local-suite carries
# FREEBUFF_SUITE_CI_ONLY=1 (#311), and both runners refuse it. They are not
# the only way into an area: `bash test/hours.sh` is one command, and it used
# to walk past the gate and spend the phone's cores on a suite CI runs (#319).
# The refusal belongs here, where every area starts. The runner exports
# FREEBUFF_LOCAL_OK=1 for the run it was told to make with --local-ok, and
# that export is the only way past this.
if [ "${FREEBUFF_SUITE_CI_ONLY:-}" = 1 ] && [ "${FREEBUFF_LOCAL_OK:-}" != 1 ]; then
    printf 'local suites are off for this agent session\n' >&2
    printf '  push the branch and read the checks: gh pr checks NAME --watch\n' >&2
    printf '  a last-step check CI cannot answer is: %s --local-ok --areas ...\n' \
        "$(basename -- "$0")" >&2
    exit 2
fi

set -euo pipefail
# An unguarded command that fails ends a suite under `set -e`. Say which one:
# without this a CI run stops with no FAIL line and only the last stderr write
# for company, which is what took a whole suite rerun to explain (#32).
trap 'rc=$?; printf "error: line %s exited %s\n" "${BASH_LINENO[0]}" "$rc" >&2' ERR

TEST_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
ROOT=$(dirname -- "$TEST_DIR")
# The executable every area runs, and the one thing a port has to supply: the
# artifact is started directly, the way an install does, so the executable bit
# it ships with is exercised instead of bypassed by an interpreter prefix.
# FB_TOOL points the whole suite at another executable — a candidate binary or
# a stub — so a port can reuse these areas instead of growing a second suite
# (#352).
TOOL=${FB_TOOL:-$ROOT/spawn-freebuff-agent}

TMP=$(mktemp -d) || exit 1
REPO="$TMP/repo"
FAKE_DIR="$TMP/fake"
# The real sleep, resolved before any area puts its fake $TMP/bin on PATH. An
# area that shadows sleep has to exec this: `command -v sleep` taken later
# finds the wrapper the area is about to write, or one an earlier area left,
# and the wrapper execs itself forever.
REAL_SLEEP=$(command -v sleep)
WT="$REPO/.worktrees/test-999"
# The turn-log source reads <config>/projects/<name>/chats. Point it at the
# temp tree so a suite never reads the real ~/.config/manicode, and so a
# fixture chat directory is one mkdir away.
export FREEBUFF_CONFIG_DIR="$TMP/freebuff-config"
mkdir -p "$FREEBUFF_CONFIG_DIR"

_cleanup() {
    local rc=$?
    if [ -n "${TEST_CLEANUP_HOOK-}" ] && declare -F "$TEST_CLEANUP_HOOK" >/dev/null; then
        "$TEST_CLEANUP_HOOK" || true
    fi
    suite_lock_release || true
    rm -rf "$TMP"
    return "$rc"
}
trap _cleanup EXIT

mkdir -p "$REPO" "$FAKE_DIR" "$TMP/bin"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.invalid
git -C "$REPO" config user.name Test
git -C "$REPO" config commit.gpgsign false
printf 'hello\n' >"$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -qm init
git -C "$REPO" branch -M main
# A remote gives the fixture a slug, which is what the GitHub state sync needs
# before it will touch anything.
git -C "$REPO" remote add origin https://github.com/owner/repo.git

total=0
failed=0

check() {
    total=$((total + 1))
    if "$@"; then
        return 0
    fi
    failed=$((failed + 1))
    # Name the area file and the line that failed, not just the command: with
    # the suite split over several files, `FAIL test 2 = 1` says nothing about
    # where to look.
    printf 'FAIL %s:%s %s\n' "$(basename -- "${BASH_SOURCE[1]}")" \
        "${BASH_LINENO[0]}" "$*" >&2
}

contains() {
    # contains <text> <needle>
    # A here-string, not `printf | grep -q`: grep -q exits at the match, and
    # under `pipefail` the writer's SIGPIPE on a large text (the usage block)
    # made the same check pass or fail depending on scheduling.
    grep -qF -- "$2" <<<"$1"
}

json_ok() {
    # json_ok <text> -> 0 when it parses as JSON. Without python3, fall back to
    # the shape the emitters promise plus the absence of raw tab/CR bytes, so
    # the check still means something on a bare phone.
    local text=${1-}
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$text" | python3 -m json.tool >/dev/null 2>&1
        return
    fi
    case "$text" in
        '['*']'|'{'*'}') ;;
        *) return 1 ;;
    esac
    ! printf '%s' "$text" | LC_ALL=C grep -q $'[\t\r]'
}

# ---- one suite at a time ----
# Both suites are CPU-bound and drive the same fake tmux. Four agents in four
# worktrees starting one each put this 4-core phone at load 17 and timed out the
# 10 s curl inside wait-actions, which then looked like the diff's fault (#160).
# The lock is a directory, not flock: mkdir is atomic everywhere and flock is
# coreutils, which is not guaranteed on Termux. The holder writes its pid, so a
# run that was killed outright is reclaimed instead of blocking the next one,
# and a wait that never ends gives up and says so rather than hanging CI.
SUITE_LOCK_HELD=0

suite_lock_path() {
    printf '%s/fb-supervisor-suite.lock' "${FB_SUITE_LOCK_DIR:-${TMPDIR:-/tmp}}"
}

suite_load() {
    # suite_load -> "17.73 on 4 cpus", or "unknown on 4 cpus" off Linux.
    local load='' cpus
    cpus=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '?')
    if [ -r /proc/loadavg ]; then
        read -r load _ </proc/loadavg
    elif command -v sysctl >/dev/null 2>&1; then
        load=$(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{print $1}')
    fi
    printf '%s on %s cpus' "${load:-unknown}" "$cpus"
}

suite_header() {
    # One line before any check, so a later timeout can be read against the
    # machine it happened on without rerunning anything.
    printf '%s: pid %s, load %s\n' "${1:-suite}" "$$" "$(suite_load)"
}

suite_lock_acquire() {
    # suite_lock_acquire [NAME] [--no-wait]
    # --no-wait does not take the lock at all: CI has its own machine, and a
    # local run that insists on running beside others says so explicitly.
    local name=${1:-suite} mode=${2:-wait} dir pid='' waited=0 cap
    # Accept the flag as the caller writes it (`--no-wait`) and as the value it
    # means (`no-wait`), so a runner and a check cannot disagree by a dash.
    mode=${mode#--}
    dir=$(suite_lock_path)
    cap=${FB_SUITE_LOCK_WAIT:-900}
    if [ "$SUITE_LOCK_HELD" -eq 1 ]; then
        return 0
    fi
    while :; do
        if mkdir "$dir" 2>/dev/null; then
            printf '%s\n' "$$" >"$dir/pid"
            SUITE_LOCK_HELD=1
            return 0
        fi
        pid=$(cat "$dir/pid" 2>/dev/null || true)
        if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
            # The holder is gone. Removing a directory nobody holds is the only
            # reclaim that cannot steal a live lock; the test then races for it.
            rm -rf "$dir" 2>/dev/null || true
            continue
        fi
        if [ -z "$pid" ] && [ -d "$dir" ]; then
            # A directory with no pid is a holder that died between its mkdir
            # and its own pid write: nobody to wait for, so waiting the cap on
            # it would hang a suite behind a lock no process holds.
            rm -rf "$dir" 2>/dev/null || true
            continue
        fi
        if [ ! -d "$dir" ]; then
            # The path is not a lock at all: a file sits where the directory
            # should be, or its parent does not exist. Saying "another suite is
            # running (pid ?)" here names a holder that is not there and hides
            # that nothing is held (#289). Make the path usable once, and if it
            # still cannot be made, say that rather than invent a pid.
            mkdir -p "$(dirname -- "$dir")" 2>/dev/null || true
            rm -rf "$dir" 2>/dev/null || true
            if mkdir "$dir" 2>/dev/null; then
                printf '%s\n' "$$" >"$dir/pid"
                SUITE_LOCK_HELD=1
                return 0
            fi
            printf '%s: the lock path is not a directory (%s); running unguarded\n' \
                "$name" "$dir" >&2
            return 0
        fi
        if [ "$mode" = no-wait ]; then
            printf '%s: another suite is running (pid %s); not waiting\n' \
                "$name" "${pid:-?}" >&2
            return 0
        fi
        if [ "$waited" -eq 0 ]; then
            printf '%s: waiting for another suite (pid %s)\n' "$name" "${pid:-?}" >&2
        fi
        if [ "$waited" -ge "$cap" ]; then
            printf '%s: the lock is still held after %ss; running anyway\n' \
                "$name" "$waited" >&2
            return 0
        fi
        # The real sleep: an area that shadows sleep on PATH would otherwise
        # turn this backoff into a spin that exhausts the cap instantly.
        "${REAL_SLEEP:-sleep}" 2
        waited=$((waited + 2))
    done
}

suite_lock_release() {
    local dir pid
    [ "$SUITE_LOCK_HELD" -eq 1 ] || return 0
    dir=$(suite_lock_path)
    pid=$(cat "$dir/pid" 2>/dev/null || true)
    # Only the holder may remove it: a suite that outlived its lock must not
    # delete the lock a later run has taken.
    if [ "$pid" = "$$" ]; then
        rm -rf "$dir" 2>/dev/null || true
    fi
    SUITE_LOCK_HELD=0
}

# ---- which areas a change touches (#183) ----
# The runner reads this table to turn a diff into areas, and
# docs/development.md mirrors it in prose. `pair` means the change touches code
# every area reads, so no single area can check it.
# The order below is the serial run's order and the order a --jobs run prints
# in, but no area may depend on another having run first: every run starts
# each area in a process of its own, each with its own $TMP and temp repo, and
# --areas runs one area on its own the same way (#200, #222).
SUITE_AREAS=(build-sync cli-json snapshot-gui state-evidence lifecycle-sessions
    released tail brief-refusals readiness-submission wait-actions hours
    model-choice monitor reuse record replay export finish pool suite-lock
    runner-areas send-model queue recovery wait completion)

suite_area_known() {
    # suite_area_known NAME -> 0 when test/NAME.sh exists in this suite. The
    # name is a filename, so it must stay a filename: no slash, no `..`.
    local name=${1-}
    case $name in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    [ -f "$TEST_DIR/$name.sh" ]
}

suite_area_src() {
    # suite_area_src SRC_PART -> the areas that part's behaviour is tested in,
    # one per line, or `pair` when every area reads it. A part the table does
    # not name is `pair`, so a new part is never silently left unchecked.
    case ${1#src/} in
        10-argv.sh) printf 'cli-json\n' ;;
        11-completion.sh) printf 'completion\n' ;;
        20-discovery.sh) printf 'cli-json lifecycle-sessions\n' ;;
        30-preflight.sh) printf 'cli-json\n' ;;
        40-wakelock.sh) printf 'lifecycle-sessions\n' ;;
        50-refusal.sh) printf 'brief-refusals hours model-choice\n' ;;
        60-json.sh) printf 'cli-json snapshot-gui wait-actions\n' ;;
        70-evidence.sh) printf 'state-evidence queue recovery\n' ;;
        75-brief.sh) printf 'readiness-submission brief-refusals\n' ;;
        78-picker.sh) printf 'model-choice\n' ;;
        79-model-key.sh) printf 'model-choice\n' ;;
        80-mirror.sh) printf 'snapshot-gui\n' ;;
        81-cast.sh) printf 'record replay\n' ;;
        82-claims.sh) printf 'lifecycle-sessions readiness-submission\n' ;;
        83-start.sh) printf 'lifecycle-sessions readiness-submission model-choice\n' ;;
        84-resume.sh) printf 'lifecycle-sessions\n' ;;
        85-status.sh) printf 'cli-json state-evidence lifecycle-sessions model-choice replay\n' ;;
        86-list.sh) printf 'cli-json state-evidence lifecycle-sessions\n' ;;
        87-sessions.sh) printf 'state-evidence lifecycle-sessions hours\n' ;;
        88-hours.sh) printf 'hours model-choice\n' ;;
        89-models.sh) printf 'model-choice hours\n' ;;
        91-watch.sh) printf 'released monitor state-evidence lifecycle-sessions recovery wait\n' ;;
        92-gui.sh) printf 'wait-actions snapshot-gui\n' ;;
        93-send.sh) printf 'reuse lifecycle-sessions send-model queue tail recovery\n' ;;
        94-lifecycle.sh) printf 'reuse lifecycle-sessions send-model queue tail released recovery\n' ;;
        95-replay.sh) printf 'replay record\n' ;;
        96-finish.sh) printf 'finish\n' ;;
        99-dispatch.sh) printf 'cli-json\n' ;;
        *) printf 'pair\n' ;;
    esac
}

suite_changed_areas() {
    # suite_changed_areas REPO [BASE] -> the area names a change touches, one
    # per line: `pair` for shared code or an empty diff, nothing when only
    # files no area reads changed. BASE...HEAD is the branch's commits; the
    # index, the worktree and untracked files are added, so an uncommitted
    # edit selects too. The default base is origin/main.
    local repo=$1 base=${2:-origin/main} files f name part out='' pair=0
    files=$(
        {
            git -C "$repo" diff --name-only "$base...HEAD" 2>/dev/null || true
            git -C "$repo" diff --name-only HEAD 2>/dev/null || true
            git -C "$repo" ls-files --others --exclude-standard 2>/dev/null || true
        } | sort -u
    )
    if [ -z "$files" ]; then
        # Nothing changed against the base: the base is likely wrong or the
        # branch is the base itself. Fall back to everything rather than
        # report a clean run that checked nothing.
        printf 'pair\n'
        return 0
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case $f in
            test/lib.sh|testdata/*|test/fixtures/*) pair=1 ;;
            test/*.sh)
                name=${f#test/}
                name=${name%.sh}
                if [ "$name" != lib ] && suite_area_known "$name"; then
                    out+="$name"$'\n'
                fi
                ;;
            src/*.sh)
                part=$(suite_area_src "$f")
                if [ "$part" = pair ]; then
                    pair=1
                else
                    # The table lists a part's areas on one line; the runner
                    # reads one area per line.
                    out+="${part// /$'\n'}"$'\n'
                fi
                ;;
            # The generated regions are the build's business too (#139): the
            # map's generator, and the docs table it writes.
            scripts/*|docs/development.md) out+='build-sync'$'\n' ;;
            build.sh|spawn-freebuff-agent) out+='build-sync'$'\n' ;;
            # The GUI suite is the other half of the pair and the CLI runner's
            # areas do not cover it.
            gui/*|gui-test.sh) pair=1 ;;
            # CI owns the way both suites are invoked.
            .github/*) pair=1 ;;
        esac
    done <<<"$files"
    if [ "$pair" -eq 1 ]; then
        printf 'pair\n'
        return 0
    fi
    printf '%s' "$out" | sort -u
}

# ---- fake gh: records what the state sync asked for, fails closed ----
# The stub sits in its own directory on PATH and GH_BIN names it, so a test
# cannot reach a developer's authenticated gh: `command -v gh` is asserted to
# be this file (#45). An unexpected subcommand exits non-zero instead of
# succeeding silently, which turns a wrong call into a test failure.

: >"$TMP/gh.log"
export GH_LOG="$TMP/gh.log"
: >"$TMP/gh-labels"
export FAKE_GH_LABELS="$TMP/gh-labels"
mkdir -p "$TMP/gh-bin"
cat >"$TMP/gh-bin/gh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG:?}"
# $FAKE_GH_FAIL makes every call fail, which is how an unauthenticated gh
# answers; the suite must file nothing rather than guess what is open.
if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
    printf 'gh: To get started with GitHub CLI, please run: gh auth login\n' >&2
    exit 1
fi
case " ${1:-} ${2:-} " in
    ' issue view ')
        # The label query answers what the fake issue currently shows, so a
        # test can prove the old status label is removed rather than assumed.
        case " $* " in
            *labels*) cat "${FAKE_GH_LABELS:-/dev/null}" 2>/dev/null || true ;;
            *) printf '[]' ;;
        esac
        ;;
    ' issue list ')
        # $FAKE_GH_LIST holds the bodies the state-unknown label query answers,
        # marker and all; empty by default, which is the empty label set.
        cat "${FAKE_GH_LIST:-/dev/null}" 2>/dev/null || true
        ;;
    ' issue create ')
        printf 'https://example.test/issues/1\n'
        ;;
    ' api -X '*)
        # The issue status update is an `api -X PATCH` call (#334); like the
        # mutations above it answers nothing and is asserted through GH_LOG.
        ;;
    ' issue edit '|' issue comment '|' label create '|' issue close '|' pr ready '|' pr merge ')
        # Mutations answer nothing. A test asserts the argv it logged, not the
        # output it invented.
        ;;
    ' pr view ')
        # What `land` reads before a merge (#341): the draft flag, the merge
        # state and the title, in the `--jq` shape land asks for. $FAKE_GH_PR_VIEW
        # holds that one line; the default is a green, non-draft PR whose title
        # is the branch's own.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        if [ -s "${FAKE_GH_PR_VIEW:-/nonexistent}" ]; then
            cat "$FAKE_GH_PR_VIEW"
        else
            printf 'false\tCLEAN\tfeat: branch work (#178)\n'
        fi
        ;;
    ' pr checks ')
        # The bucket counts land asks `--jq` to compose: pending, failed,
        # passed and total, tab-separated. A test writes $FAKE_GH_CHECKS to
        # stage pending checks; the default is three passing checks.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        if [ -s "${FAKE_GH_CHECKS:-/nonexistent}" ]; then
            cat "$FAKE_GH_CHECKS"
        else
            printf '0\t0\t3\t3\n'
        fi
        ;;
    ' pr list ')
        # The open PR a branch already has, opt-in through $FAKE_GH_PR_LIST, so
        # `finish` can be tested against a worktree that was finished already.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            printf 'gh: To get started with GitHub CLI, please run: gh auth login\n' >&2
            exit 1
        fi
        cat "${FAKE_GH_PR_LIST:-/dev/null}" 2>/dev/null || true
        ;;
    ' pr create ')
        # The URL a real gh prints on success; $FAKE_GH_PR_URL names the number
        # the assertions and .agent-result then read back.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        printf '%s\n' "${FAKE_GH_PR_URL:-https://example.test/pr/1}"
        ;;
    *)
        printf 'fake gh: unexpected command: %s\n' "$*" >&2
        exit 64
        ;;
esac
exit 0
FAKE
chmod +x "$TMP/gh-bin/gh"
export GH_BIN="$TMP/gh-bin/gh"
export PATH="$TMP/gh-bin:$PATH"
# The state-unknown label query and a gh that cannot answer (#44): both opt-in
# files, empty by default, so an area that never touches them is no worse off.
: >"$TMP/gh-list"
export FAKE_GH_LIST="$TMP/gh-list"
export FAKE_GH_FAIL="$TMP/gh-fail"
# The open PR answer for `pr list`, and the URL `pr create` prints.
: >"$TMP/gh-pr-list"
export FAKE_GH_PR_LIST="$TMP/gh-pr-list"
export FAKE_GH_PR_URL="https://example.test/pr/1"
# The `land` reads (#341): the PR's view line and its check buckets, both
# opt-in files so an area that never lands is no worse off.
: >"$TMP/gh-pr-view"
export FAKE_GH_PR_VIEW="$TMP/gh-pr-view"
: >"$TMP/gh-checks"
export FAKE_GH_CHECKS="$TMP/gh-checks"

# ---- fake curl: the account API, opt-in through PATH (#124) ----
# The account source reads one authenticated GET. This fake answers with the
# body and http code a test writes, and records the arguments so a check can
# prove the bearer token and the URL. The defaults (empty body, 200, exit 0)
# are a successful answer without figures, so an area that never sets them is
# no worse off than a machine without a token. It sits in a directory of its
# own on PATH: the areas that add $TMP/bin keep the real curl their GUI
# checks drive, and only the account tests reach this one.
mkdir -p "$TMP/account-bin"
: >"$FAKE_DIR/curl_args"
cat >"$TMP/account-bin/curl" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
printf '%s\n' "$*" >>"$d/curl_args"
[ -f "$d/curl_body" ] && cat "$d/curl_body"
printf '\n%s' "$(cat "$d/curl_http" 2>/dev/null || printf '200')"
exit "$(cat "$d/curl_status" 2>/dev/null || printf '0')"
FAKE
chmod +x "$TMP/account-bin/curl"

# ---- fake concord: the overlap check start and claims run (#69) ----
# Opt-in through FREEBUFF_CONCORD rather than PATH, so a developer's real
# Concord is never reached and an area that does not ask sees no Concord at
# all (the flag's accepted case: no behaviour change). The shim answers
# `check` the way Concord does, reading the active claims from
# $FAKE_DIR/concord_claims (`task<TAB>agent<TAB>file`): exit 1 with the
# claimant named when one of the requested files is claimed, 0 otherwise, and
# `--task ID` excludes that task's own claims.
mkdir -p "$TMP/concord-bin"
: >"$FAKE_DIR/concord_claims"
: >"$FAKE_DIR/concord_calls"
cat >"$TMP/concord-bin/concord" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
printf '%s\n' "$*" >>"$d/concord_calls"
case "${1:-}" in
    check) ;;
    *)
        printf 'fake concord: unexpected command: %s\n' "$*" >&2
        exit 64
        ;;
esac
shift
task=''
files=()
while [ $# -gt 0 ]; do
    case "$1" in
        --task) task=${2:-}; shift 2 ;;
        *) files+=("$1"); shift ;;
    esac
done
[ "${#files[@]}" -gt 0 ] || exit 0
hits=$(
    awk -F'\t' -v skip="$task" -v want="$(printf '%s\n' "${files[@]}")" '
        BEGIN {
            n = split(want, a, "\n")
            for (i = 1; i <= n; i++) w[a[i]] = 1
        }
        $1 != "" && $1 != skip && w[$3] {
            printf "%s\t%s\t%s\n", $1, $2, $3
        }
    ' "${FAKE_CONCORD_CLAIMS:-$d/concord_claims}"
)
[ -n "$hits" ] || exit 0
count=$(printf '%s\n' "$hits" | grep -c .)
printf '%s\n' "$hits" | while IFS=$'\t' read -r t a f; do
    printf 'collide with %s active task(s): %s (%s): same file(s): %s\n' \
        "$count" "$t" "$a" "$f"
done
exit 1
FAKE
chmod +x "$TMP/concord-bin/concord"

# ---- fake tmux for lifecycle checks (#3, #4) ----

: >"$FAKE_DIR/tty"
: >"$FAKE_DIR/killed"
: >"$FAKE_DIR/escaped"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/pipe"
rm -f "$FAKE_DIR/pipe_cmd"
cat >"$TMP/bin/tmux" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
# Every subcommand is recorded, so a check can prove a read did not touch
# tmux at all: the phased `sessions --phases 1` contract (#240).
printf '%s\n' "${1:-}" >>"$d/tmux.log"
case "${1:-}" in
    has-session)
        grep -qxF -- "${3:-}" "$d/session" 2>/dev/null
        ;;
    capture-pane)
        # The tails captures ask for, in order, so a test can prove the
        # view's own bound reached tmux: `-S -55` by default, `-S -300` at the
        # top of the ?lines= range (#251). Appended rather than overwritten
        # because the header's `status` read captures too; a test clears the
        # file before one request and reads its first line. The pane is served
        # whole, so this is the request, not the client's own tailing.
        prev=''
        for arg in "${@:2}"; do
            if [ "$prev" = -S ]; then
                printf '%s\n' "$arg" >>"$d/capture_s"
            fi
            prev=$arg
        done
        # Opt-in frame sequence: $d/pane_frames/N is the Nth capture and the
        # last frame repeats once the sequence runs out, so a follow loop can
        # be driven frame by frame without a sleep race (#30). Without the
        # directory the pane is one fixed file, as everywhere else.
        if [ -d "$d/pane_frames" ]; then
            n=$(cat "$d/pane_frame" 2>/dev/null || printf 0)
            n=$((n + 1))
            printf '%s\n' "$n" >"$d/pane_frame"
            last=$n
            while [ "$last" -gt 1 ] && [ ! -f "$d/pane_frames/$last" ]; do
                last=$((last - 1))
            done
            cat "$d/pane_frames/$last" 2>/dev/null || true
        else
            cat "$d/pane" 2>/dev/null || true
        fi
        ;;
    display-message)
        fmt="${!#}"
        case "$fmt" in
            *pane_tty*)
                # Opt-in: ready_after N makes the pane report no tty for N
                # checks, so a tmux that cannot name its pane tty is
                # simulated as a poll count instead of a real wait.
                if [ -f "$d/ready_after" ]; then
                    left=$(cat "$d/ready_after" 2>/dev/null || printf '0')
                    if [ "$left" -gt 0 ]; then
                        printf '%s\n' "$((left - 1))" >"$d/ready_after"
                        exit 0
                    fi
                    rm -f "$d/ready_after"
                fi
                printf '%s\n' "$d/tty"
                ;;
            *session_activity*) cat "$d/activity" 2>/dev/null || printf '0\n' ;;
            *) printf '0\n' ;;
        esac
        ;;
    send-keys)
        last="${!#}"
        if [ "$last" = Escape ]; then
            printf '%s\n' "${3:-}" >>"$d/escaped"
            rm -f "$d/picker_open"
            if [ -f "$d/pane_after_escape" ]; then
                mv "$d/pane_after_escape" "$d/pane"
            fi
        else
            # One tab-separated line per call, so a test can prove that a
            # literal text arrived as a single argument instead of being
            # split by a shell.
            line=''
            for arg in "$@"; do line+="$arg"$'\t'; done
            printf '%s\n' "$line" >>"$d/sent"
            # What was typed, so the /model picker below can tell that the
            # slash command opened it and the brief did not.
            case "$last" in
                C-m|Up|Down|Tab|BSpace) ;;
                *) printf '%s' "$last" >"$d/last_text" ;;
            esac
            # The /model picker (#125), opt-in through $d/picker_pane: typing
            # /model and Enter draws the frame, an arrow key moves the `›`
            # marker (it does not wrap, like the real list at its ends), and
            # Enter on the frame shows $d/pane_after_model with @MODEL@
            # replaced by the selected name, which is the footer start reads
            # back. Without those files this stays the plain send path.
            case "$last" in
                Up|Down)
                    if [ -f "$d/picker_open" ] && [ -f "$d/picker_next_pane" ]; then
                        # A scroll: the list itself moved and revealed the page
                        # below the fold, which the marker logic cannot model.
                        mv "$d/picker_next_pane" "$d/pane"
                    elif [ -f "$d/picker_open" ]; then
                        # Opt-in overshoot: $d/picker_skip N moves N entries
                        # per arrow key, so a picker that jumps over the wanted
                        # entry can be tested without a real client.
                        skip=1
                        if [ -f "$d/picker_skip" ]; then
                            skip=$(cat "$d/picker_skip" 2>/dev/null || printf 1)
                            case "$skip" in ''|*[!0-9]*) skip=1 ;; esac
                        fi
                        awk -v dir="$last" -v skip="$skip" '
                            # An entry is a `│` row with a `•`, or the first row
                            # of a promotional box, which draws `·` and no
                            # bullet (#271).
                            function isentry(i) {
                                if (rows[i] !~ /│/) return 0
                                if (rows[i] ~ /•/) return 1
                                if (rows[i] ~ /·/ && rows[i - 1] ~ /┌/) return 1
                                return 0
                            }
                            { rows[NR] = $0 }
                            {
                                if (isentry(NR)) {
                                    n++
                                    at[n] = NR
                                    if ($0 ~ /│ › /) cur = n
                                }
                            }
                            END {
                                if (n == 0) exit 1
                                if (cur == 0) cur = 1
                                tgt = cur + (dir == "Down" ? skip : -skip)
                                if (tgt < 1) tgt = 1
                                if (tgt > n) tgt = n
                                for (i = 1; i <= n; i++) sub(/│ › /, "│   ", rows[at[i]])
                                sub(/│   /, "│ › ", rows[at[tgt]])
                                for (i = 1; i <= NR; i++) print rows[i]
                            }' "$d/pane" >"$d/pane.tmp" && mv "$d/pane.tmp" "$d/pane"
                    fi
                    ;;
                C-m)
                    if [ -f "$d/picker_open" ] && [ -f "$d/pane_after_model" ]; then
                        sel=$(awk '
                            # The selected row names the model: up to its first
                            # `•`, or up to its first `·` in a promotional box
                            # that draws no bullet (#271).
                            function isentry(i) {
                                if (rows[i] !~ /│/) return 0
                                if (rows[i] ~ /•/) return 1
                                if (rows[i] ~ /·/ && rows[i - 1] ~ /┌/) return 1
                                return 0
                            }
                            { rows[NR] = $0 }
                            {
                                if (isentry(NR)) {
                                    n++
                                    at[n] = NR
                                    if ($0 ~ /│ › /) cur = n
                                }
                            }
                            END {
                                if (cur == 0) exit 1
                                s = rows[at[cur]]
                                sub(/^.*│ › /, "", s)
                                sub(/ *[•·].*$/, "", s)
                                gsub(/^ +| +$/, "", s)
                                print s
                            }' "$d/pane")
                        rm -f "$d/picker_open"
                        # Enter on the picker also writes the client's one
                        # global model key (#134), which is what start has to
                        # put back. A config with no key gets one as the last
                        # member, the shape a restore has to undo.
                        if [ -n "${FREEBUFF_CONFIG_DIR:-}" ] &&
                            [ -d "${FREEBUFF_CONFIG_DIR:-}" ]; then
                            key="m-test-$(printf '%s' "$sel" |
                                tr -c 'A-Za-z0-9' '-' | tr 'A-Z' 'a-z')"
                            f="$FREEBUFF_CONFIG_DIR/settings.json"
                            if grep -q '"freebuffModelKey"' "$f" 2>/dev/null; then
                                sed -E "s|^([[:space:]]*\"freebuffModelKey\"[[:space:]]*:[[:space:]]*)\"[^\"]*\"|\1\"$key\"|" \
                                    "$f" >"$f.fake" && mv "$f.fake" "$f"
                            else
                                printf '{\n  "mode": "DEFAULT",\n  "freebuffModelKey": "%s"\n}\n' \
                                    "$key" >"$f"
                            fi
                        fi
                        sed "s/@MODEL@/$sel/" "$d/pane_after_model" >"$d/pane"
                    elif [ -f "$d/picker_pane" ] &&
                        [ "$(cat "$d/last_text" 2>/dev/null)" = /model ]; then
                        cp "$d/picker_pane" "$d/pane"
                        : >"$d/picker_open"
                    elif [ -f "$d/pane_after_send" ]; then
                        # After Enter the pane shows what the TUI did with the
                        # brief. A fixture file overrides it (a refusal, a
                        # swallowed Enter); by default the send was accepted,
                        # so the pane becomes a turn in flight, which is what
                        # start now requires before started=yes.
                        mv "$d/pane_after_send" "$d/pane"
                    elif [ -f "$d/turn_pane" ]; then
                        # Opt-in: $d/send_hold N holds the accepted send for N
                        # seconds, so a second launch can be started inside the
                        # first one's model-switch window (#134) without the
                        # test racing that window on a loaded machine.
                        if [ -f "$d/send_hold" ]; then
                            sleep "$(cat "$d/send_hold")"
                        fi
                        cp "$d/turn_pane" "$d/pane"
                    fi
                    ;;
            esac
        fi
        ;;
    pipe-pane)
        # pipe-pane [-o] -t SESSION [COMMAND]: the pane recorder (#180). The
        # command is kept so a test can feed it bytes the way tmux would
        # through fake_pipe_write; a call with no COMMAND is the close.
        session=''
        cmd=''
        prev=''
        for arg in "${@:2}"; do
            if [ "$prev" = -t ]; then
                session=$arg
                prev=''
                continue
            fi
            case "$arg" in
                -o|-t) prev=$arg ;;
                *) cmd=$arg ;;
            esac
        done
        if [ -n "$cmd" ]; then
            printf '%s\n' "$cmd" >"$d/pipe_cmd"
            printf 'open %s\n' "$session" >>"$d/pipe"
        else
            rm -f "$d/pipe_cmd"
            printf 'close %s\n' "$session" >>"$d/pipe"
        fi
        ;;
    kill-session)
        printf '%s\n' "${3:-}" >>"$d/killed"
        if [ -f "$d/session" ]; then
            grep -vxF -- "${3:-}" "$d/session" >"$d/session.tmp" 2>/dev/null || true
            mv "$d/session.tmp" "$d/session"
        fi
        ;;
    new-session)
        # The command line is the last argument; keep it so a test can prove
        # which flags start actually passed to Freebuff.
        printf '%s\n' "${!#}" >>"$d/launch"
        # Opt-in: run the command once, the way tmux would, so a stub client
        # can die at once and leave the stderr the launch redirected (#349).
        if [ -f "$d/exec_cmd" ]; then
            bash -c "${!#}" >/dev/null 2>&1 || true
        fi
        # Opt-in: only a test that reaches the send path creates the ready
        # file, so a launch in a pane that cannot take input still fails fast
        # (wait_ready would otherwise poll for the whole window).
        if [ -f "$d/ready" ]; then
            prev=''
            for arg in "$@"; do
                if [ "$prev" = -s ]; then printf '%s\n' "$arg" >>"$d/session"; fi
                prev=$arg
            done
        fi
        ;;
    list-sessions)
        cat "$d/session" 2>/dev/null || true
        ;;
    *)
        exit 0
        ;;
esac
FAKE
chmod +x "$TMP/bin/tmux"
export FREEBUFF_TMUX="$TMP/bin/tmux"
export FAKE_TMUX_DIR="$FAKE_DIR"

# A fake stty reports raw mode, and a stub freebuff keeps the launch path
# honest on a runner without the real CLI. Areas that send put $TMP/bin on
# PATH. Opt-in: raw_after N reports canonical mode for N checks, so a cold
# launch that has a tty but has not reached raw input yet is simulated as a
# poll count instead of a real wait; the happy path stays raw.
cat >"$TMP/bin/stty" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
# `stty -F tty size` answers the pane geometry a cast header records (#180),
# as the 180x55 pane tmux was asked for. The raw-mode readings below are the
# mode checks; nothing here needs a real tty.
for arg in "$@"; do
    if [ "$arg" = size ]; then
        printf '55 180\n'
        exit 0
    fi
done
if [ -f "$d/raw_after" ]; then
    left=$(cat "$d/raw_after" 2>/dev/null || printf '0')
    if [ "$left" -gt 0 ]; then
        printf '%s\n' "$((left - 1))" >"$d/raw_after"
        printf '%s\n' 'speed 38400 baud; line = 0; icanon echo'
        exit 0
    fi
    rm -f "$d/raw_after"
fi
printf '%s\n' 'speed 38400 baud; line = 0; -icanon -echo'
FAKE
cat >"$TMP/bin/freebuff" <<'FAKE'
#!/usr/bin/env bash
exit 0
FAKE
chmod +x "$TMP/bin/stty" "$TMP/bin/freebuff"
# Freebuff is named the way FREEBUFF_TMUX names tmux: the preflight of every
# start probes it, so an area must not depend on the real client being
# installed, or on it being absent. An area that wants a broken client points
# FREEBUFF_BIN at its own stub.
export FREEBUFF_BIN="$TMP/bin/freebuff"
# The send-path areas opt in to PATH too; until then the real tools answer, so
# status input mode matches a launch that has not reached a pane.

# ---- fake clock for the session cast (#180) ----
# A cast times its events with `date +%s%N`. A test that wants the same bytes
# twice, or an exact duration, puts this stub first on PATH: `+%s%N` answers
# the stored clock and steps it, `+%s` answers that clock in whole seconds, and
# every other date call is the real date.
REAL_DATE=$(command -v date)
FAKE_CLOCK_BIN="$TMP/clock-bin"
fake_clock() {
    # fake_clock NS [STEP_NS] -> start the stub clock at NS and advance it by
    # STEP_NS on every `+%s%N` read (default 1 second).
    local now=${1:-0} step=${2:-1000000000}
    mkdir -p "$FAKE_CLOCK_BIN"
    printf '%s\n' "$now" >"$FAKE_CLOCK_BIN/now"
    cat >"$FAKE_CLOCK_BIN/date" <<FAKE
#!/usr/bin/env bash
now=\$(cat "$FAKE_CLOCK_BIN/now" 2>/dev/null || printf '%s' "$now")
case "\${1:-}" in
    '+%s%N')
        printf '%s\\n' "\$now"
        printf '%s\\n' "\$((now + $step))" >"$FAKE_CLOCK_BIN/now"
        ;;
    '+%s') printf '%s\\n' "\$((now / 1000000000))" ;;
    *) exec "$REAL_DATE" "\$@" ;;
esac
FAKE
    chmod +x "$FAKE_CLOCK_BIN/date"
}

fake_session() {
    printf '%s\n' "$2" >"$FAKE_DIR/pane"
    printf 'fb-%s\n' "$1" >"$FAKE_DIR/session"
    rm -rf "$FAKE_DIR/pane_frames"
    rm -f "$FAKE_DIR/pane_frame"
    printf '%s\n' "${3:-$(date +%s)}" >"$FAKE_DIR/activity"
    : >"$FAKE_DIR/killed"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/launch"
    : >"$FAKE_DIR/pipe"
    : >"$FAKE_DIR/concord_calls"
    rm -f "$FAKE_DIR/pipe_cmd"
    rm -f "$FAKE_DIR/capture_s"
    rm -f "$FAKE_DIR/exec_cmd"
}

fake_clear() {
    rm -f "$FAKE_DIR/session"
    rm -rf "$FAKE_DIR/pane_frames"
    rm -f "$FAKE_DIR/pane_frame"
    : >"$FAKE_DIR/killed"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/launch"
    : >"$FAKE_DIR/pipe"
    : >"$FAKE_DIR/concord_calls"
    rm -f "$FAKE_DIR/pipe_cmd"
    rm -f "$FAKE_DIR/capture_s"
    rm -f "$FAKE_DIR/exec_cmd"
}

fake_pipe_write() {
    # fake_pipe_write TEXT -> what tmux would feed the open pane pipe: TEXT is
    # handed to the recorder command's stdin unchanged. Returns 1 when no pipe
    # is open, so a test can tell a closed pipe from an empty cast.
    local cmd
    [ -f "$FAKE_DIR/pipe_cmd" ] || return 1
    cmd=$(cat "$FAKE_DIR/pipe_cmd")
    [ -n "$cmd" ] || return 1
    printf '%s' "$1" | eval "$cmd"
}

fake_add_session() {
    # fake_add_session NAME: add a live fb-* session next to the fixture one
    printf 'fb-%s\n' "$1" >>"$FAKE_DIR/session"
}

launch_brief() {
    # launch_brief NAME ISSUE [extra...]: one start that reaches the send. The
    # caller puts $TMP/bin on PATH and opts in with : >"$FAKE_DIR/ready".
    # An accepted launch leaves the fake pane on a turn in flight, so a next
    # launch would never become ready. Reset only that leftover turn: a pane
    # a caller set on purpose (the concurrent-session overlay) is kept.
    if [ "$(cat "$FAKE_DIR/pane" 2>/dev/null)" = "$TURN_PANE" ]; then
        printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    fi
    "$TOOL" --root "$REPO" start --issue "$2" --name "$1" \
        --branch "test/$1" --title T --url U ${3+"${@:3}"}
}

# Real captures that are too large for a here-doc live under testdata/panes/,
# one file per frame with its provenance in that directory's README.
PANE_DIR="$ROOT/testdata/panes"
pane_fixture() {
    cat "$PANE_DIR/$1"
}

# The lifecycle corpus (#256): one capture per vendor pane state, each with a
# `# key=value` header naming its state, the marker that recognises it and the
# key or action that cleared it. The first non-`#` line begins the pane, so a
# fixture is served without its header. `pane_corpus` is the name list later
# classification tests assert against; a truncated or unlabelled file fails in
# `pane_corpus_check` instead of weakening those tests.
PANE_CORPUS_DIR="$ROOT/test/fixtures/panes"
pane_corpus() {
    local file
    for file in "$PANE_CORPUS_DIR"/*.pane; do
        [ -f "$file" ] || continue
        printf 'fixture=%s\n' "$(basename -- "$file" .pane)"
    done
}

pane_corpus_field() {
    # pane_corpus_field NAME KEY -> the fixture header's value, empty when
    # absent. The header is comments only, so it never reaches the pane.
    sed -n "s/^# $2=//p" "$PANE_CORPUS_DIR/$1.pane" 2>/dev/null | head -n 1
}

pane_corpus_fixture() {
    # pane_corpus_fixture NAME -> the capture bytes, header comments removed.
    awk 'body || !/^#/ { body = 1; print }' "$PANE_CORPUS_DIR/$1.pane"
}

pane_corpus_check() {
    # pane_corpus_check NAME -> 0 when the capture is non-empty, labelled with
    # its state and clearing action, and contains the marker it names.
    local name=$1 body marker
    body=$(pane_corpus_fixture "$name") || return 1
    marker=$(pane_corpus_field "$name" marker) || return 1
    [ -n "$body" ] || return 1
    [ -n "$marker" ] || return 1
    [ -n "$(pane_corpus_field "$name" state)" ] || return 1
    [ -n "$(pane_corpus_field "$name" cleared)" ] || return 1
    grep -qF -- "$marker" <<<"$body"
}

# Panes as captured from Freebuff 0.2.38.
IDLE_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
BUSY_PANE='thinking...                                      7s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# A pane with no busy marker and no idle prompt: no rule can classify it, so
# it is `unknown` with evidence instead of the old working fallback.
NOMARKER_PANE='⎘ • 6s • △▽
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
REFUSED_PANE='Your concurrent-session limit across CLI and Desktop is reached.
Enter: take over  Esc: back to draft'
# The per-model overlay (#304), captured from 0.2.38 while another session
# held the same model: it is narrower than the account-wide limit above, and
# its Enter moves the session here instead of submitting the brief.
MODEL_BUSY_PANE='Your paid session is in use elsewhere. Take over to move it here and stop its current instance.
Enter: take over  Esc: back to draft'
# The hours overlay (#107): the account has no hours left for the chosen
# model. Its Enter opens the model picker, so it is a refusal that takes no
# keys either, and it must not be waited out as a submit timeout.
HOURS_PANE='Not enough hours for DeepSeek V4.1 Flash: an hour on it takes 2 hours.
Choose another model or visit https://freebuff.com/plans.
Enter: choose another model   Esc: back to draft'
# The released-session overlay (#121): the model slot is gone, there is no
# composer behind it, and Enter retries with a model instead of submitting.
RELEASED_PANE='This session was released. Choose a model to start a new session.
Enter: retry  Esc: back to draft
╭──────────────────╮
│  ▍Add to the current task (/ for commands)
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# The TUI also draws the account's usage in its footer, with no overlay open:
# that is a footer reading in the hours ledger (#108).
HOURS_FOOTER_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · Hours today: 3/4'
# The trust gate runs in the plain terminal before the TUI mounts, so this
# pane never draws the resting prompt and the readiness wait must name it.
TRUST_PANE='Found agent configuration in /tmp/x/repo/.worktrees/test-trust/.agents
Load and run these? [y/N]'
# The anti-automation refusal is a finished turn, not chrome: the sentence
# sits above the resting prompt, so a chrome-only check reads this as idle.
STRIKE_PANE='Freebuff did not send this message to the model. It breaks the usage policy (Scripted or automated use): it is the same message sent over and over, or automated account or site farming. It counts as strike 1 today. Strikes reset at midnight, when your daily hours refill.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# Agent prose that quotes the refusal vocabulary while the turn is in flight
# (#63): the thinking paragraph is a mention of the policy, not the vendor's
# answer, and the busy marker below it is the evidence.
POLICY_PROSE_PANE='The refusal docs mention the concurrent-session limit and "Not enough hours" for the day.
thinking...                                      12s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# The account budget line is part of the same refusal vocabulary.
BUDGET_PANE='Your account budget for today is exhausted.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
APPROVAL_PANE='Run command: git status
Allow once   Allow always   Deny'
# Captured from 0.2.38: the startup banner sits inside the 12-line window
# together with the resting prompt, so the prompt has to win.
BANNER_IDLE_PANE=' Can.t reach Freebuff.s servers. Retrying… Try another network.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash 10/17 • high · /tmp/x/proj · /model to change · Chat: New chat'
# The welcome panel (#106) draws the account's budget as `N/M hours remaining`
# above the resting prompt. Its figure differs from the footer's, so a read
# that prefers the panel is visible in its answer.
HOURS_PANEL_PANE=' Welcome to Freebuff
 0/21 hours remaining
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash 10/17 • high · /tmp/x/proj · /model to change · Chat: New chat'
# A submitted brief: the composer is empty again, the turn is in flight and
# the chat title now names the task instead of `New chat`.
TURN_PANE='thinking...                                      7s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
# The swallowed Enter (#39), exactly as observed: the composer is empty again
# and the session rests at the idle prompt with the title untouched.
SWALLOWED_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# An Enter that never arrived: the brief is still drawn in the input line.
TYPED_PANE='╭──────────────────╮
│  ▍Read the file .task.md in this directory and execute it…
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# The client took the brief and named the chat, but the turn chrome has not
# been drawn yet: the changed title is the only proof the send was accepted.
TITLE_ONLY_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
# Same banner with a turn in flight: no busy marker, mid-turn prompt.
BANNER_BUSY_PANE=' Can.t reach Freebuff.s servers. Retrying… Try another network.
⎘ • 6s • △▽
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# Agent prose mentioning a permission must not outrank the resting prompt.
PROSE_AT_PROMPT_PANE='No permission was required for that deletion.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'

# The /model picker (#125) as 0.2.38 draws it: an aid line, a section
# heading, one box per model, and under each name the only per-model price the
# client prints (`2x` for a model whose hour costs two, a phrase with no
# multiplier for one that spends none). `›` marks the selection.
MODEL_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 13 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PREMIUM · Strongest price-to-performance models
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › DeepSeek V4.1 Flash Fast • high · Fastest · Images                         │
 │                  Recommended · May use data for AI training                  │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   DeepSeek V4.1 Flash • high · Steady speed · Images                         │
 │                      2x · May use data for AI training                       │
 └──────────────────────────────────────────────────────────────────────────────┘
 POWERFUL · Frontier models like GPT-6.1 Sol and more
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   GPT-6 Luna • high · Strong all-around · Images                             │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# A picker page whose free entries are promotional (#271). These boxes draw
# their name with `·` separators and no `•`, which used to leave the name empty
# and the entry unselectable exactly when the account had no hours left.
MODEL_PROMO_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 15 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PROMOTIONAL · Free while the promotion runs
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › Solar Pro 4 · Upstage flagship · Promotional                               │
 │                         May use data for AI training                         │
 │ Temporary price. It goes up when the promotion ends.                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Solar Mini 4 · Fast and light · Promotional                                │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# A free entry the vendor still charges for: the account refused an hour on
# `DeepSeek V4.1 Flash Efficient` (#259), though this frame draws no hourly
# multiplier under it. The observed refusal, not this line, is what marks it.
MODEL_CHARGED_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 15 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PROMOTIONAL · Free while the promotion runs
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › DeepSeek V4.1 Flash Efficient · Efficient · Promotional                    │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Solar Pro 4 · Upstage flagship · Promotional                               │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# The pane after Enter on the picker: the footer names the model that was
# chosen, which is the proof start reads back. @MODEL@ is the selected name.
MODEL_AFTER_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 @MODEL@ • high · /tmp/x/proj · /model to change · Chat: New chat'
# The picker one page further down: the frame draws what fits 55 rows, so a
# model below the fold only appears after the list scrolls. Shown by the fake
# on the first arrow key through $FAKE_DIR/picker_next_pane, with the `›`
# marker where the scroll left it.
MODEL_PICKER_SCROLLED_PANE=' ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 POWERFUL · Frontier models like GPT-6.1 Sol and more
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Claude Haiku 5.5 · 100k context • medium · Anthropic · fast · Images       │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › GPT-6.1 Terra • medium · OpenAI · 2 sessions a day · Images · 2 per day   │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   GPT-5.5 • high · Strong all-around · Images                                │
 │                              2 sessions a day                                │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'

# The default outcome of an Enter: the brief was taken and a turn is running.
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
