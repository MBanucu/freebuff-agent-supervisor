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
# commit gate: --areas is for iterating.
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
while [ $# -gt 0 ]; do
    case $1 in
        --no-wait) no_wait=--no-wait ;;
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
        -h|--help)
            printf 'usage: %s [--no-wait] [--areas A,B] [--changed [BASE]]\n' \
                "$(basename -- "$0")"
            printf '  --no-wait      do not wait for another suite (CI runs alone)\n'
            printf '  --areas A,B    run only these area files (test/<area>.sh)\n'
            printf '  --changed      run the areas the git diff touches\n'
            printf '                 (BASE defaults to origin/main; an empty\n'
            printf '                 diff falls back to the pair)\n'
            exit 0
            ;;
        *)
            printf '%s: unsupported argument: %s\n' "$0" "$1" >&2
            exit 2
            ;;
    esac
    shift
done

HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
# shellcheck source=test/lib.sh
. "$HERE/test/lib.sh"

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

# One suite at a time: four worktrees sharing this phone is what made the
# wait-actions curl time out and look like a broken diff (#160).
suite_lock_acquire 'cli suite' "${no_wait:-wait}"
suite_header 'cli suite'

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

case $chosen in
    areas|changed)
        for area in "${selected[@]+"${selected[@]}"}"; do
            run_area "$area"
        done
        ;;
    *)
        for area in "${SUITE_AREAS[@]}"; do
            run_area "$area"
        done
        ;;
esac

# `$SECONDS` runs from the shell's first line, so the suite total includes the
# wait for another suite's lock: that is what this run cost.
printf 'suite=cli areas=%d checks=%d seconds=%d\n' \
    "$area_count" "$total" "$SECONDS" >&2

if [ "$failed" -ne 0 ]; then
    printf '%d/%d checks failed\n' "$failed" "$total" >&2
    exit 1
fi
printf 'ok %d checks\n' "$total"

# `pair` is both suites, not every CLI area: shared code can break the server
# before any area names it. The parent holds the shared lock, so the gui suite
# runs inside it rather than queueing behind itself.
if [ "$chosen" = pair ] && [ -x "$HERE/gui-test.sh" ]; then
    "$HERE/gui-test.sh" --no-wait || exit $?
fi
