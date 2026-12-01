#!/usr/bin/env bash
# Area: `help` (#407, #408) — the index bare `--help` prints, one command's text
# from `help COMMAND` / `COMMAND --help`, `help all` as the whole manual, the
# three topic closures, and the exit an unknown topic gets.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# ---- the index: short, grouped by task, every command once ----------------
index=$("$TOOL" --help 2>&1)
check test "$(printf '%s\n' "$index" | wc -l)" -le 80
check contains "$index" '  start'
check contains "$index" '  stop'
check contains "$index" '  land'
check contains "$index" 'help all'
# The groups are the reader's tasks, so each one is named.
for group in launch observe review data setup; do
    check contains "$index" "  $group"
done
# It is read on a phone and in a pipe: 80 columns, and 79 is the widest line.
check test -z "$(printf '%s\n' "$index" | awk 'length > 79' || true)"
# A flag lives behind `help COMMAND`; the index must not grow them back.
check test -z "$(printf '%s\n' "$index" | grep -F -- '--ready-timeout' || true)"
check test -z "$(printf '%s\n' "$index" | grep -F -- '--seal' || true)"

# The five flags every command shares are named once, in the index, instead of
# only inside each section's prose (#408).
for flag in --root --json --no-gh --force --help; do
    check test "$(printf '%s\n' "$index" | grep -oF -- "$flag" | wc -l)" -eq 1
done

# A new command cannot ship unnamed: the words in the group lines are compared
# with the dispatch case, one occurrence each. `record-writer` is the internal
# pipe-pane writer and stays out of both, as the completion table does.
index_commands=$(printf '%s\n' "$index" |
    awk '/^  [a-z][a-z0-9-]*  +[a-z]/ &&
         !/^  (spawn-freebuff-agent|help) / {
        for (i = 2; i <= NF; i++) print $i
    }' |
    grep -E '^[a-z][a-z0-9-]*$' | sort)
dispatch_commands=$(awk '/^case "\$cmd" in$/,/^esac$/' \
    "$ROOT/spawn-freebuff-agent" |
    sed -n 's/^    \(.*\)) .*/\1/p' |
    sed 's/|.*//' |
    grep -E '^[a-z][a-z0-9-]*$' |
    grep -v -x 'record-writer' |
    sort -u)
check contains "$dispatch_commands" 'start'
check test -z "$(printf '%s\n' "$index_commands" | uniq -d)"
check test "$(printf '%s\n' "$index_commands" | sort -u)" = "$dispatch_commands"

# ---- the three examples run exactly as printed -----------------------------
# Each one names a dispatch command, and every flag it shows is in that
# command's own section, so an example cannot print a flag that does not exist.
examples=$(printf '%s\n' "$index" |
    awk '/^First steps:$/ { on = 1; next } on && /^$/ { exit } on { print }')
check test "$(printf '%s\n' "$examples" | wc -l)" -eq 3
check contains "$examples" '  spawn-freebuff-agent start --issue 42 --name i42'
check contains "$examples" '  spawn-freebuff-agent sessions'
check contains "$examples" '  spawn-freebuff-agent land i42'
while IFS= read -r example; do
    name=$(printf '%s\n' "$example" | awk '{ print $2 }')
    check test "$(printf '%s\n' "$index_commands" | grep -c -x "$name")" -eq 1
    section=$("$TOOL" help "$name" 2>&1)
    for flag in $(printf '%s\n' "$example" | grep -o -- '--[a-z0-9-]*'); do
        check contains "$section" "$flag"
    done
done <<<"$examples"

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
check test "$(printf '%s\n' "$all" | wc -l)" -eq 1181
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

# ---- the three closures are their own topics ----
env_help=$("$TOOL" help env 2>&1)
check test "$(printf '%s\n' "$env_help" | sed -n '1p')" = 'Environment:'
check contains "$env_help" 'FREEBUFF_CONFIG_DIR'
check contains "$env_help" 'GH_BIN'
notes=$("$TOOL" help notes 2>&1)
check test "$(printf '%s\n' "$notes" | sed -n '1p')" = 'Notes:'
check test "$(printf '%s\n' "$notes" | wc -l)" -eq 112
check contains "$notes" 'git branch -D explicitly when the PR is done.'
check test -z "$(printf '%s\n' "$env_help" | grep -F -- 'Notes:' || true)

# `help json` points at the shapes instead of copying them, and stays a topic:
# the manual is untouched, so `help all` keeps its bytes and line count (#408).
json_help=$("$TOOL" help json 2>&1)
check contains "$json_help" 'docs/machine-readable-output.md'
check contains "$json_help" 'sessions --json'
check contains "$json_help" '--json-lines'
check test -z "$(printf '%s\n' "$all" | grep -F -- 'machine-readable-output.md' || true)"

# ---- an unknown topic exits 2 and names the command it probably was ----
if out=$("$TOOL" help stopp 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'help: no help for "stopp" (did you mean stop?)'
if out=$("$TOOL" help no-such-topic 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'help: no help for "no-such-topic"'
# A typo of a topic is suggested the way a typo of a command is.
if out=$("$TOOL" help jso 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'did you mean json?'

# ---- help needs no checkout and no vendor ----
# The index and a section answer from a directory that is not a repository.
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" --help 2>&1)
check contains "$out" 'help all'
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" help stop 2>&1)
check contains "$out" 'stop --pr-merged'
