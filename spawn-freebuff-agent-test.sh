#!/usr/bin/env bash
# Device-free checks for spawn-freebuff-agent. test/lib.sh owns the temp repo,
# the fake tmux/stty/freebuff and the fixtures; each area file owns one section
# of the suite, so a failure points at a small file and an area can be run on
# its own:
#
#     . test/lib.sh && . test/state-evidence.sh
#
# No Freebuff, gh, network or phone is needed.
set -euo pipefail

no_wait=''
while [ $# -gt 0 ]; do
    case $1 in
        --no-wait) no_wait=--no-wait ;;
        -h|--help)
            printf 'usage: %s [--no-wait]\n' "$(basename -- "$0")"
            printf '  --no-wait  do not wait for another suite (CI runs alone)\n'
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

# One suite at a time: four worktrees sharing this phone is what made the
# wait-actions curl time out and look like a broken diff (#160).
suite_lock_acquire 'cli suite' "${no_wait:-wait}"
suite_header 'cli suite'

for area in build-sync cli-json snapshot-gui state-evidence lifecycle-sessions \
    released brief-refusals readiness-submission wait-actions hours model-choice \
    monitor reuse record replay finish suite-lock; do
    # shellcheck source=/dev/null
    . "$HERE/test/$area.sh"
done

if [ "$failed" -ne 0 ]; then
    printf '%d/%d checks failed\n' "$failed" "$total" >&2
    exit 1
fi
printf 'ok %d checks\n' "$total"
