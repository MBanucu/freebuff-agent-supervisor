#!/usr/bin/env bash
# The harness: the temporary repo, $TMP/$REPO/$WT, the check helpers, the
# suite lock and the tables that map a diff to areas (#141). Sourced by
# test/lib.sh, which every area sources.
#
# shellcheck shell=bash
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
# The launch-gap guard (#401) spaces two proven launches by --launch-gap (600s
# by default). An area drives a dozen launches in a row and none of them is a
# wave, so the suite turns the spacing off once here; test/launch-gap.sh
# unsets it to prove the default, the refusal and the override.
FREEBUFF_LAUNCH_GAP=0
export FREEBUFF_LAUNCH_GAP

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
SUITE_AREAS=(build-sync help cli-json snapshot-gui state-evidence
    vendor-model lifecycle-sessions released tail brief-refusals launch-gap
    readiness-submission wait-actions hours model-choice probe monitor reuse
    record replay export finish pool suite-lock runner-areas send-model queue
    recovery wait completion)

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
        10-argv.sh) printf 'cli-json help\n' ;;
        11-completion.sh) printf 'completion\n' ;;
        12-help.sh) printf 'help\n' ;;
        13-flags.sh) printf 'completion help cli-json\n' ;;
        15-model.sh) printf 'state-evidence probe\n' ;;
        20-discovery.sh) printf 'cli-json lifecycle-sessions\n' ;;
        30-preflight.sh) printf 'cli-json\n' ;;
        40-wakelock.sh) printf 'lifecycle-sessions\n' ;;
        50-refusal.sh) printf 'brief-refusals hours model-choice launch-gap\n' ;;
        60-json.sh) printf 'cli-json snapshot-gui wait-actions\n' ;;
        70-evidence.sh) printf 'state-evidence queue recovery\n' ;;
        75-brief.sh) printf 'readiness-submission brief-refusals\n' ;;
        78-picker.sh) printf 'model-choice\n' ;;
        79-model-key.sh) printf 'model-choice\n' ;;
        80-mirror.sh) printf 'snapshot-gui\n' ;;
        81-cast.sh) printf 'record replay\n' ;;
        82-claims.sh) printf 'lifecycle-sessions readiness-submission\n' ;;
        83-start.sh) printf 'launch-gap lifecycle-sessions readiness-submission model-choice\n' ;;
        84-resume.sh) printf 'launch-gap lifecycle-sessions\n' ;;
        85-status.sh) printf 'cli-json state-evidence lifecycle-sessions model-choice replay launch-gap\n' ;;
        86-list.sh) printf 'cli-json state-evidence lifecycle-sessions\n' ;;
        87-sessions.sh) printf 'state-evidence lifecycle-sessions hours launch-gap\n' ;;
        # The shared row is the table, the count line and the JSON rows: the
        # same four areas read src/87-sessions.sh (#511).
        87-sessions-output.sh) printf 'state-evidence lifecycle-sessions hours launch-gap\n' ;;
        88-hours.sh) printf 'hours model-choice\n' ;;
        89-models.sh) printf 'model-choice hours probe\n' ;;
        # The probe's schedule health is printed by status and sessions, so
        # the part's behaviour lands in their areas too (#544).
        89b-probe.sh) printf 'probe cli-json state-evidence\n' ;;
        90-export.sh) printf 'export\n' ;;
        91-watch.sh) printf 'released monitor state-evidence lifecycle-sessions recovery wait\n' ;;
        92-gui.sh) printf 'wait-actions snapshot-gui\n' ;;
        93-send.sh) printf 'reuse lifecycle-sessions send-model queue tail recovery\n' ;;
        94-lifecycle.sh) printf 'launch-gap reuse lifecycle-sessions send-model queue tail released recovery\n' ;;
        95-replay.sh) printf 'replay record\n' ;;
        96-finish.sh) printf 'finish\n' ;;
        97-pool.sh) printf 'pool\n' ;;
        99-dispatch.sh) printf 'cli-json help\n' ;;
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
            # The model's corpus is one area's subject, so a capture change
            # re-runs the area that measures it instead of the pair (#483).
            testdata/vendor/*) out+='vendor-model'$'\n' ;;
            test/lib.sh|test/harness.sh|test/fake-tools.sh|test/panes.sh|testdata/*|test/fixtures/*) pair=1 ;;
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
            # map's generator, the docs table it writes, and the generated
            # CLI reference (#410).
            scripts/*|docs/development.md|docs/cli.md|docs/vendor-model.md)
                out+='build-sync'$'\n'
                ;;
            # The changelog is generated too (#534): the fragments and the file
            # they render are the build's business, not docs that name no area,
            # so a PR adding an entry still runs the render it can make stale.
            changelog.d/*|CHANGELOG.md) out+='build-sync'$'\n' ;;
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

