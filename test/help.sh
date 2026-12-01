#!/usr/bin/env bash
# Area: `help` (#407) — the index bare `--help` prints, one command's text from
# `help COMMAND` / `COMMAND --help`, `help all` as the whole manual, the two
# topic closures, and the exit an unknown topic gets.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# ---- the index: short, and a list rather than the manual ----
index=$("$TOOL" --help 2>&1)
check test "$(printf '%s\n' "$index" | wc -l)" -le 120
check contains "$index" '  start'
check contains "$index" '  stop'
check contains "$index" '  land'
check contains "$index" 'help all'
# A flag lives behind `help COMMAND`; the index must not grow them back.
check test -z "$(printf '%s\n' "$index" | grep -F -- '--ready-timeout' || true)"
check test -z "$(printf '%s\n' "$index" | grep -F -- '--seal' || true)"

# ---- one command's section ----
start=$("$TOOL" help start 2>&1)
check contains "$start" 'spawn-freebuff-agent start --issue N'
check contains "$start" '--ready-timeout'
check test -z "$(printf '%s\n' "$start" | grep -F -- '--seal' || true)"
# A sibling's block is not in it: the point of the split (#407).
check test -z "$(printf '%s\n' "$start" | grep -F -- 'spawn-freebuff-agent export' || true)"

assign=$("$TOOL" pool assign --help 2>&1)
check contains "$assign" '--seal'
check test -z "$(printf '%s\n' "$assign" | grep -F -- '--ready-timeout' || true)"

# `COMMAND --help`, `COMMAND help` and `help COMMAND` are one section.
check test "$("$TOOL" start --help 2>&1)" = "$start"
check test "$("$TOOL" start help 2>&1)" = "$start"
check test "$("$TOOL" stop help 2>&1)" = "$("$TOOL" help stop 2>&1)"

# ---- help all: the manual that used to be the only answer ----
all=$("$TOOL" help all 2>&1)
check test "$(printf '%s\n' "$all" | wc -l)" -eq 1166
check test "$(printf '%s\n' "$all" | sed -n '1p')" = \
    'Spawn parallel Freebuff agents in isolated git worktrees.'
check contains "$all" 'Environment:'
check contains "$all" 'Notes:'
# A section is the same bytes inside it, so the two cannot drift.
status_section=$("$TOOL" help status 2>&1)
check test "$(printf '%s\n' "$all" |
    sed -n '/^  spawn-freebuff-agent status NAME/,/^$/p')" = "$status_section"
# The manual prints `recordings` directly under `export`, with no blank line
# between them, and every other section starts after one.
check test "$(printf '%s\n' "$all" | grep -A 1 -F \
    'the layout changed; the expectation is printed either way.')" = \
    "      the layout changed; the expectation is printed either way.
  spawn-freebuff-agent recordings [NAME] [--json] [--stale] [--older-than N]"

# ---- a command group prints its whole group ----
check contains "$("$TOOL" help gui 2>&1)" 'gui --snapshot'
check contains "$("$TOOL" help gui 2>&1)" 'gui --serve'
check test "$(printf '%s\n' "$("$TOOL" help pool 2>&1)" |
    grep -c '^  spawn-freebuff-agent pool ')" -eq 3

# ---- the two closures are their own topics ----
env_help=$("$TOOL" help env 2>&1)
check test "$(printf '%s\n' "$env_help" | sed -n '1p')" = 'Environment:'
check contains "$env_help" 'FREEBUFF_CONFIG_DIR'
check contains "$env_help" 'GH_BIN'
notes=$("$TOOL" help notes 2>&1)
check test "$(printf '%s\n' "$notes" | sed -n '1p')" = 'Notes:'
check test "$(printf '%s\n' "$notes" | wc -l)" -eq 112
check contains "$notes" 'git branch -D explicitly when the PR is done.'
check test -z "$(printf '%s\n' "$env_help" | grep -F -- 'Notes:' || true)"

# ---- an unknown topic exits 2 and names the command it probably was ----
if out=$("$TOOL" help stopp 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'help: no help for "stopp" (did you mean stop?)'
if out=$("$TOOL" help no-such-topic 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'help: no help for "no-such-topic"'

# ---- help needs no checkout and no vendor ----
# The index and a section answer from a directory that is not a repository.
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" --help 2>&1)
check contains "$out" 'help all'
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" help stop 2>&1)
check contains "$out" 'stop --pr-merged'
