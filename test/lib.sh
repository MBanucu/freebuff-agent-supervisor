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

# One file an area sources, three files it reads: the harness (temp repo,
# check helpers, the suite lock and the area tables), the fake tools (gh,
# curl, concord, tmux, stty, freebuff, clock and the fake_* helpers) and the
# captured panes (#141). An area still sources only this file.
FB_LIB_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
. "$FB_LIB_DIR/harness.sh"
. "$FB_LIB_DIR/panes.sh"
. "$FB_LIB_DIR/fake-tools.sh"
