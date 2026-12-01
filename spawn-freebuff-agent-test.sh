#!/usr/bin/env bash
# Device-free checks for spawn-freebuff-agent. test/lib.sh owns the temp repo,
# the fake tmux/stty/freebuff and the fixtures; each area file owns one section
# of the suite, so a failure points at a small file and an area can be run on
# its own:
#
#     ./spawn-freebuff-agent-test.sh --areas monitor
#     ./spawn-freebuff-agent-test.sh --changed
#
# --areas runs only the named files through this runner, and --changed derives
# the list from the diff plus the working tree. Both print `areas=... source=...`
# first, so a log says what it actually ran (#183). The whole pair is still the
# commit gate: --areas is for iterating. Every area runs in a process of its
# own, serial included, so each one gets its own temp repo and no listing can
# see what another area left behind (#200); `--jobs N` runs N of them at once
# (#222).
#
# Each area also prints `area=<name> checks=N seconds=S` on stderr as it
# finishes, and the run ends with `suite=cli areas=N checks=N seconds=S`, so a
# slow run says which area spent the time (#218). Stdout stays the single
# `ok N checks` line, which is what every other reader looks at.
#
# No Freebuff, gh, network or phone is needed.
set -euo pipefail

no_wait=''
areas_set=''
areas_arg=''
changed=''
changed_base=''
jobs=1
local_ok=''
while [ $# -gt 0 ]; do
    case $1 in
        --no-wait) no_wait=--no-wait ;;
        --jobs) jobs=${2-}; shift ;;
        --jobs=*) jobs=${1#--jobs=} ;;
        --areas) areas_set=1; areas_arg=${2-}; shift ;;
        --areas=*) areas_set=1; areas_arg=${1#--areas=} ;;
        --changed)
            changed=1
            # An optional BASE, but never the next flag.
            if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then
                changed_base=$2
                shift
            fi
            ;;
        --changed=*) changed=1; changed_base=${1#--changed=} ;;
        --local-ok) local_ok=1 ;;
        -h|--help)
            printf 'usage: %s [--no-wait] [--jobs N] [--areas A,B] [--changed [BASE]]\n' \
                "$(basename -- "$0")"
            printf '  --no-wait      do not wait for another suite (CI runs alone)\n'
            printf '  --jobs N       run N areas at once, one process each (default 1)\n'
            printf '  --areas A,B    run only these area files (test/<area>.sh)\n'
            printf '  --changed      run the areas the git diff touches\n'
            printf '                 (BASE defaults to origin/main; an empty\n'
            printf '                 diff falls back to the pair)\n'
            printf '  --local-ok     run despite FREEBUFF_SUITE_CI_ONLY (a last-step\n'
            printf '                 check CI cannot answer)\n'
            exit 0
            ;;
        *)
            printf '%s: unsupported argument: %s\n' "$0" "$1" >&2
            exit 2
            ;;
    esac
    shift
done

# An agent session launched with --no-local-suite carries this (#311). The
# brief says the suites belong on CI; this makes the runner hold the session to
# it instead of trusting a model to read a paragraph while two other agents and
# the GUI already use four cores. --local-ok is the documented escape hatch.
if [ "${FREEBUFF_SUITE_CI_ONLY:-}" = 1 ] && [ -z "$local_ok" ]; then
    printf '%s: local suites are off for this agent session\n' "$0" >&2
    printf '  push the branch and read the checks: gh pr checks NAME --watch\n' >&2
    printf '  a last-step check CI cannot answer is: %s --local-ok ...\n' \
        "$(basename -- "$0")" >&2
    exit 2
fi

# The same refusal guards a direct `bash test/<area>.sh`, where it lives in
# test/lib.sh (#319). This export is the one opt-in that gate accepts, and only
# the run asked for with --local-ok carries it, so a child area started here
# does not meet the refusal itself.
[ -z "$local_ok" ] || export FREEBUFF_LOCAL_OK=1

HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
# shellcheck source=test/lib.sh
. "$HERE/test/lib.sh"
# --jobs starts each child through this path, not `$0`, so a run started as
# `./spawn-freebuff-agent-test.sh` from another directory still finds itself.
self=$HERE/$(basename -- "$0")

area_die() {
    # area_die MESSAGE... -> say why and exit 2. The harness's ERR trap would
    # report this deliberate exit as an unguarded crash, so remove it first;
    # the EXIT trap still releases the lock.
    local msg
    for msg in "$@"; do printf '%s\n' "$msg" >&2; done
    trap - ERR
    exit 2
}

if [ -n "$areas_set" ] && [ -n "$changed" ]; then
    area_die "$0: use --areas or --changed, not both"
fi

case $jobs in
    ''|*[!0-9]*) area_die "$0: --jobs wants a number, not '$jobs'" ;;
esac
if [ "$jobs" -lt 1 ]; then
    area_die "$0: --jobs must be at least 1"
fi

# A worker is the process run_areas starts for one area (#200). Its parent has
# already printed the selection header and prints the run's one suite total, so
# a worker keeps only the lines that belong to its own area. Read once into a
# local and clear it before any area runs: an area that starts this runner
# itself (runner-areas does, to prove the selection) has to announce its own
# run instead of inheriting a parent's worker mode.
worker=${FB_SUITE_WORKER:-}
unset FB_SUITE_WORKER

# ---- the suite runs the artifact, so the artifact has to be current ----
# Every area calls `$TOOL`, the built `spawn-freebuff-agent`, and nothing in a
# run compared it with `src/`: an edited part that was never built made the
# suite test the old code and print `ok N checks`, while CI's deviceless job
# failed on `build=stale` — the local signal was the false one (#283). Ask the
# same question here, once, so a stale build is refused in the run that would
# otherwise lie. A scratch tree with no artifact beside the runner
# (test/runner-areas.sh's copies) has nothing to compare and is left alone; a
# --jobs child is told the parent already answered, instead of rebuilding 20
# times. FB_ARTIFACT_CHECKED is passed to those children explicitly and never
# exported: an area that runs the runner itself (runner-areas does, to prove
# this refusal) must meet the check, not inherit a pass.
# Read once into a local and clear it before any area runs: a --jobs child gets
# it on its command line, which puts it in that child's environment, and a
# suite the area launches itself would inherit a pass for a tree nobody
# checked. That is how the stale-artifact fixture passed on stale code (#291).
artifact_checked=${FB_ARTIFACT_CHECKED:-}
unset FB_ARTIFACT_CHECKED
if [ -z "$artifact_checked" ] && [ -x "$HERE/build.sh" ] &&
    [ -f "$HERE/spawn-freebuff-agent" ]; then
    build_out=''
    if ! build_out=$("$HERE/build.sh" --check 2>&1); then
        area_die 'build: spawn-freebuff-agent is not what src/ builds' \
            "$build_out" \
            'run ./build.sh, commit the result, and run the suite again'
    fi
fi

# Selected area names, in the order they run. `chosen` says how they were
# picked, which is what the first line of the log reports (`source=`).
selected=()
chosen=all
if [ -n "$areas_set" ]; then
    chosen=areas
    IFS=',' read -r -a selected <<<"$areas_arg"
    if [ ${#selected[@]} -eq 0 ]; then
        area_die 'unknown area: (none named)' \
            "known areas: ${SUITE_AREAS[*]}"
    fi
    for area in "${selected[@]}"; do
        if ! suite_area_known "$area"; then
            area_die "unknown area: $area" "known areas: ${SUITE_AREAS[*]}"
        fi
    done
elif [ -n "$changed" ]; then
    changed_base=${changed_base:-origin/main}
    if ! git -C "$HERE" rev-parse --verify --quiet "$changed_base^{commit}" >/dev/null; then
        area_die "unknown base: $changed_base"
    fi
    picked=$(suite_changed_areas "$HERE" "$changed_base")
    if [ "$picked" = pair ]; then
        chosen=pair
    else
        chosen=changed
        while IFS= read -r area; do
            [ -n "$area" ] && selected+=("$area")
        done <<<"$picked"
    fi
fi

if [ -z "$worker" ]; then
    case $chosen in
        pair)
            printf 'areas=all source=pair (shared code has no single area)\n' >&2
            ;;
        changed)
            if [ -z "$picked" ]; then
                printf 'areas=none source=changed (no area reads the changed files)\n' >&2
            else
                printf 'areas=%s source=changed\n' "$(IFS=,; printf '%s' "${selected[*]}")" >&2
            fi
            ;;
        areas)
            printf 'areas=%s source=areas\n' "$areas_arg" >&2
            ;;
    esac
fi

# One suite at a time: four worktrees sharing this phone is what made the
# wait-actions curl time out and look like a broken diff (#160).
suite_lock_acquire 'cli suite' "${no_wait:-wait}"
[ -n "$worker" ] || suite_header 'cli suite'

# ---- what each area cost (#218) ----
# A five-minute suite that printed only `ok 2306 checks` read as one number:
# the CI log was 212 lines of git's own fixture output and nothing about the
# twenty areas behind it. One line per area on stderr, and stdout keeps the
# single `ok N checks` line the runner, the area checks and AGENTS.md read.
# Slow is not a failure: a shared runner's timing is not a promise, and #160
# already showed what four worktrees do to this suite.
area_count=0
run_area() {
    # run_area NAME -> source the area file and report what it cost. SECONDS is
    # a bash builtin, so the line costs no fork; both numbers are whole seconds.
    # The locals are prefixed because the area file runs in this scope: an area
    # that assigns `started` (monitor.sh does, from `date +%s`) would land in
    # our copy of it, and the line would print a 1970-sized negative.
    local fb_area=$1 fb_checks=$total fb_started=$SECONDS
    # shellcheck source=/dev/null
    . "$HERE/test/$fb_area.sh"
    printf 'area=%s checks=%d seconds=%d\n' \
        "$fb_area" "$((total - fb_checks))" "$((SECONDS - fb_started))" >&2
    area_count=$((area_count + 1))
}

# ---- one process per area (#200, #222) ----
# The twenty areas are independent: each sources test/lib.sh, gets its own
# $TMP, fake tmux and gh stub, and needs nothing the previous one left behind.
# They ran in one process only because the runner sources them in order, which
# made one area's leftover worktree, cast or result visible to the next one
# (#200). Every run now starts each area as `bash "$0" --no-wait --areas
# <area>`, serial included, so an area gets exactly the process — and the temp
# repo — a contributor's area-only run gets. `--jobs N` is the same path with N
# of those workers at a time. There is no next area in the same process to leak
# into, so an unfiltered listing means what it says.
suite_area_hint() {
    # suite_area_hint NAME -> the seconds that area took on the maintainer's
    # phone, read off #218's `area=` lines. It only picks a start order for
    # --jobs: a stale hint costs a few seconds of parallelism, never a check.
    case $1 in
        lifecycle-sessions) printf 78 ;;
        state-evidence) printf 75 ;;
        model-choice) printf 53 ;;
        readiness-submission) printf 44 ;;
        monitor) printf 43 ;;
        runner-areas) printf 43 ;;
        wait-actions) printf 39 ;;
        record) printf 34 ;;
        brief-refusals) printf 30 ;;
        reuse) printf 27 ;;
        pool) printf 20 ;;
        hours) printf 19 ;;
        released) printf 19 ;;
        replay) printf 14 ;;
        cli-json) printf 14 ;;
        finish) printf 12 ;;
        snapshot-gui) printf 7 ;;
        export) printf 5 ;;
        build-sync) printf 3 ;;
        suite-lock) printf 1 ;;
        *) printf 0 ;;
    esac
}

run_areas() {
    # run_areas NAME... -> run each named area in a process of its own, at most
    # $jobs at a time, then print each one's stderr in the order given and add
    # its counts to $total / $failed. A pid list and `kill -0` is enough here
    # and works on the older bash a contributor may have, where `wait -n` does
    # not. A worker never gets here with a list to fork: it sources its one area
    # in its own process, so this recursion is one level deep.
    local -a order=("$@") queue=() pids=() rcs=()
    local work cursor=0 printed=0 running=0 progressed idx rc area line n hint i
    [ "${#order[@]}" -gt 0 ] || return 0
    work=$(mktemp -d "${TMPDIR:-/tmp}/fb-areas.XXXXXX") || exit 1
    if [ "$jobs" -gt 1 ]; then
        # The longest first is a start order for parallelism, never a check. A
        # serial run keeps the declared order, which is the order lib.sh's
        # SUITE_AREAS comment and the docs describe.
        {
            for i in "${!order[@]}"; do
                printf '%s %s\n' "$(suite_area_hint "${order[$i]}")" "$i"
            done
        } | sort -k1,1nr -k2,2n >"$work/queue"
        while read -r hint idx; do
            queue+=("$idx")
        done <"$work/queue"
    else
        for i in "${!order[@]}"; do
            queue+=("$i")
        done
    fi

    while [ "$printed" -lt "${#order[@]}" ]; do
        while [ "$running" -lt "$jobs" ] && [ "$cursor" -lt "${#queue[@]}" ]; do
            idx=${queue[$cursor]}
            cursor=$((cursor + 1))
            # A lock directory of its own: the parent already holds the suite
            # lock, and a child that queued on it would report "another suite
            # is running" about its own parent on every one of twenty lines.
            # FB_SUITE_WORKER keeps the child from announcing a run of its own
            # and from forking again; it clears the variable before its area
            # runs, so a suite the area starts itself still announces itself.
            # --local-ok goes to the worker when this run had it: the CI-only
            # gate reads the flag, not the export, in front of lib.sh (#311).
            FB_SUITE_WORKER=1 FB_SUITE_LOCK_DIR="$work/lock-$idx" \
                FB_ARTIFACT_CHECKED=1 \
                bash "$self" --no-wait ${local_ok:+--local-ok} \
                --areas "${order[$idx]}" \
                >"$work/$idx.out" 2>"$work/$idx.err" &
            pids[$idx]=$!
            running=$((running + 1))
        done
        progressed=0
        for idx in "${!order[@]}"; do
            [ -n "${pids[$idx]-}" ] || continue
            [ -z "${rcs[$idx]-}" ] || continue
            if kill -0 "${pids[$idx]}" 2>/dev/null; then
                continue
            fi
            rc=0
            wait "${pids[$idx]}" || rc=$?
            rcs[$idx]=$rc
            running=$((running - 1))
            progressed=1
        done
        # Print in the order a serial run would, whatever finished first, so
        # two logs of the same suite read the same.
        while [ "$printed" -lt "${#order[@]}" ] && [ -n "${rcs[$printed]-}" ]; do
            area=${order[$printed]}
            if [ -s "$work/$printed.err" ]; then
                cat "$work/$printed.err" >&2
            fi
            rc=${rcs[$printed]}
            if [ "$rc" -eq 0 ]; then
                n=$(sed -n 's/^ok \([0-9][0-9]*\) checks$/\1/p' \
                    "$work/$printed.out" | tail -n 1)
                if [ -z "$n" ]; then
                    printf 'error: %s exited 0 without an "ok N checks" line\n' \
                        "$area" >&2
                    n=1
                    failed=$((failed + 1))
                fi
                total=$((total + n))
            else
                line=$(sed -n \
                    's/^\([0-9][0-9]*\)\/\([0-9][0-9]*\) checks failed$/\1 \2/p' \
                    "$work/$printed.err" | tail -n 1)
                if [ -n "$line" ]; then
                    failed=$((failed + ${line%% *}))
                    total=$((total + ${line##* }))
                else
                    # A child that died from set -e without a FAIL line still
                    # fails the run; its stderr is already above.
                    printf 'error: %s exited %s without a summary line\n' \
                        "$area" "$rc" >&2
                    failed=$((failed + 1))
                    total=$((total + 1))
                fi
            fi
            printed=$((printed + 1))
        done
        if [ "$progressed" -eq 0 ] && [ "$running" -gt 0 ]; then
            "${REAL_SLEEP:-sleep}" 0.2 2>/dev/null ||
                "${REAL_SLEEP:-sleep}" 1
        fi
    done
    rm -rf "$work"
}

run_list=()
case $chosen in
    areas|changed) run_list=("${selected[@]+"${selected[@]}"}") ;;
    *) run_list=("${SUITE_AREAS[@]}") ;;
esac

if [ -n "$worker" ]; then
    # One area, sourced here in the worker's own process: the fork happens in
    # the parent and never here.
    for area in "${run_list[@]}"; do
        run_area "$area"
    done
else
    if [ "$jobs" -gt 1 ] && [ "${#run_list[@]}" -gt 1 ]; then
        printf 'jobs=%d areas=%d\n' "$jobs" "${#run_list[@]}" >&2
    fi
    run_areas "${run_list[@]}"
fi
area_count=${#run_list[@]}

# `$SECONDS` runs from the shell's first line, so the suite total includes the
# wait for another suite's lock: that is what this run cost. A worker's own
# total is one area of the parent's run, so the parent prints the only one.
if [ -z "$worker" ]; then
    printf 'suite=cli areas=%d checks=%d seconds=%d\n' \
        "$area_count" "$total" "$SECONDS" >&2
fi

if [ "$failed" -ne 0 ]; then
    printf '%d/%d checks failed\n' "$failed" "$total" >&2
    exit 1
fi
printf 'ok %d checks\n' "$total"

# `pair` is both suites, not every CLI area: shared code can break the server
# before any area names it. The parent holds the shared lock, so the gui suite
# runs inside it rather than queueing behind itself.
if [ "$chosen" = pair ] && [ -x "$HERE/gui-test.sh" ]; then
    # The gui suite wraps the shipped artifact -- it copies the script and swaps
    # one command to force a slow or failing read -- so a candidate binary
    # cannot stand in for it (#480). `--areas` is what selects against FB_TOOL,
    # so the suite is simply not run here, and the log says so: a go-port run
    # that stayed silent would read as a suite that passed.
    if [ -n "${FB_TOOL:-}" ]; then
        printf 'gui=skipped reason=FB_TOOL source=%s\n' "$FB_TOOL" >&2
    else
        "$HERE/gui-test.sh" --no-wait || exit $?
    fi
fi
