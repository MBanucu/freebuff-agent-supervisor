#!/usr/bin/env bash
# Area: `help` (#407, #408, #419, #430) — the index bare `--help` prints, one
# command's text from `help COMMAND` / `COMMAND --help`, `help all` as the whole
# manual and the sections it is composed from, the topic closures, and the exit
# an unknown topic gets.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# ---- the index: short, grouped by task, every command once ----------------
index=$("$TOOL" --help 2>&1)
check test "$(printf '%s\n' "$index" | wc -l)" -le 80
check contains "$index" 'land stop autostop'
check contains "$index" 'export recordings launch-gap replay'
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
# The whole manual, not a truncated one: the header opens it and the notes'
# last line closes it, so a block dropped from usage_all() shows up as a
# missing end rather than as a count nobody can maintain. The count is a
# floor: it was an equality once, which made every help paragraph edit a test
# edit and every two such branches a conflict (#419).
check test "$(printf '%s\n' "$all" | sed -n '1p')" = \
    'Spawn parallel Freebuff agents in isolated git worktrees.'
check test "$(printf '%s\n' "$all" | tail -n 1)" = \
    '    git branch -D explicitly when the PR is done.'
check test "$(printf '%s\n' "$all" | wc -l)" -gt 1000
check contains "$all" 'Environment:'
check contains "$all" 'Notes:'
status_section=$("$TOOL" help status 2>&1)
# A section is the same bytes inside it, so the two cannot drift.
# The options are generated, so the section ends at a blank line in
# more than one place: compare the whole text instead of a range.
case "$all" in
    *"$status_section"*) rc=0 ;;
    *) rc=1 ;;
esac
check test "$rc" -eq 0
start_section=$("$TOOL" help start 2>&1)
case "$all" in
    *"$start_section"*) rc=0 ;;
    *) rc=1 ;;
esac
check test "$rc" -eq 0
# The manual prints `recordings` directly under `export`, with no blank line
# between them, and every other section starts after one.
check test "$(printf '%s\n' "$all" | grep -A 1 -F \
    'the layout changed; the expectation is printed either way.')" = \
    "      the layout changed; the expectation is printed either way.
  spawn-freebuff-agent recordings [NAME] [--json] [--stale] [--older-than N]"

# ---- help all is the sections composed, byte for byte ----
# The manual's own order is HELP_ORDER in the artifact, the source the split
# promises to compose from, so this check needs no second list of its own to
# edit when a command lands (#419). usage_all() prints the header, then every
# section (no blank line before `recordings`, one before every other), then
# the two closures; comparing the bytes catches a block dropped from
# usage_all(), one printed out of order, and a section whose text at that place
# is not the text `help COMMAND` prints. The artifact is read rather than $TOOL
# because a port delegates the commands it has not ported to the same file
# (#354), as completion.sh already reads this case block.
help_order=$(sed -n '/^HELP_ORDER=(/,/)/p' "$ROOT/spawn-freebuff-agent" |
    sed -e 's/^HELP_ORDER=(//' -e 's/)$//')
check contains "$help_order" 'recordings'
composed() {
    printf '%s\n' 'Spawn parallel Freebuff agents in isolated git worktrees.'
    local name
    for name in $help_order; do
        [ "$name" = recordings ] || printf '\n'
        "$TOOL" help "$name"
    done
    printf '\n'
    "$TOOL" help env
    printf '\n'
    "$TOOL" help notes
}
check test "$all" = "$(composed)"

# ---- every command the dispatch answers has a section ----
# A command added to the dispatch case without a help block ships a topic that
# answers with the typo error, which a handful of commands named by hand
# cannot catch (#419). Three kinds of word are not topics: `record-writer` is
# the internal pipe-pane writer, `ls` and `ps` are aliases (`help ls` is a
# typo), and `help` reads the manual instead of having a section in it (#414).
dispatch_commands=$(awk '/^case "\$cmd" in$/,/^esac$/' \
    "$ROOT/spawn-freebuff-agent" |
    sed -n 's/^    \(.*\)) .*/\1/p' |
    tr '|' '\n' |
    grep -E '^[a-z][a-z0-9-]*$' |
    grep -v -x -e record-writer -e ls -e ps -e help |
    sort -u)
check contains "$dispatch_commands" 'rebase'
check test "$(printf '%s\n' "$dispatch_commands" | grep -c .)" -gt 20
missing=''
for cmd in $dispatch_commands; do
    if ! out=$("$TOOL" help "$cmd" 2>&1); then
        missing+=" $cmd"
        continue
    fi
    case "$out" in *'no help for'*) missing+=" $cmd" ;; esac
done
check test -z "$missing"
# ...and the manual's order is exactly those commands, so a section help
# prints for a word the dispatch does not answer cannot pass either.
check test "$(printf '%s\n' "$help_order" | tr ' ' '\n' | grep . | sort -u)" = \
    "$dispatch_commands"

# ---- a command group prints its whole group ----
check contains "$("$TOOL" help gui 2>&1)" 'gui --snapshot'
check contains "$("$TOOL" help gui 2>&1)" 'gui --serve'
check test "$(printf '%s\n' "$("$TOOL" help pool 2>&1)" |
    grep -c '^  spawn-freebuff-agent pool ')" -eq 3

# ---- the options are the flag spec's (#409) --------------------------------
# Every option a section prints comes from `src/13-flags.sh`, so a flag cannot
# be parsed, documented and completable in three different shapes. The JSON is
# that table: it names every section and every flag, with the arg kind and the
# default, and it has no nulls a reader would have to explain.
json=$("$TOOL" help --json 2>&1)
check json_ok "$json"
check test -z "$(printf '%s\n' "$json" | grep -c ':null' | grep -v '^0$' || true)"
if command -v jq >/dev/null 2>&1; then
    check test "$(printf '%s\n' "$json" | jq -r '.commands | length')" -gt 20
    check test "$(printf '%s\n' "$json" |
        jq -r '[.commands[].flags[]] | length')" -gt 150
    # No null anywhere, and every flag carries the three fields a reader
    # needs, so `jq .` is the whole schema.
    check test -z "$(printf '%s\n' "$json" |
        jq -r '[.. | select(. == null)] | length' | grep -v '^0$' || true)"
    check test -z "$(printf '%s\n' "$json" |
        jq -r '[.commands[].flags[] |
            select((.flag | type) != "string" or
                   (.kind | type) != "string" or
                   (.default | type) != "string" or
                   (.doc | type) != "string")] | length' |
        grep -v '^0$' || true)"
fi

# One `COMMAND|FLAG` line per flag, read without python3: a section opens at
# `{"command":"` and a flag at `{"flag":"` inside it, so a brace in a doc
# (`{name, hours}`) cannot end a match early.
json_flags=$(printf '%s\n' "$json" |
    sed -e 's/{"command":"/\n@@C@@/g' -e 's/{"flag":"/\n@@F@@/g' |
    awk '
        /^@@C@@/ {
            cmd = $0
            sub(/^@@C@@/, "", cmd)
            sub(/^"/, "", cmd)
            sub(/".*$/, "", cmd)
            next
        }
        /^@@F@@/ {
            flag = $0
            sub(/^@@F@@/, "", flag)
            sub(/^"/, "", flag)
            sub(/".*$/, "", flag)
            if (cmd != "") print cmd "|" flag
        }')

spec_flags() {
    # spec_flags COMMAND -> every flag the spec gives that command, one per
    # line, whichever form of it holds the row.
    awk -F'|' -v want="${1:-}" '
        $1 == want || index($1, want " ") == 1 { print $2 }
    ' <<<"$json_flags" | sort -u
}

# `usage` is the option column itself (`--name NAME`, `--seal MODE`), so the
# comparison is a prefix of the printed line instead of a guess about where the
# usage ends and the description begins — the guess #409 got wrong twice.
json_usages=$(printf '%s\n' "$json" |
    sed -e 's/{"command":"/\n@@C@@/g' -e 's/{"flag":"/\n@@F@@/g' \
        -e 's/,"usage":"/\n@@U@@/g' |
    awk '
        /^@@C@@/ {
            cmd = $0
            sub(/^@@C@@/, "", cmd)
            sub(/^"/, "", cmd)
            sub(/".*$/, "", cmd)
            next
        }
        /^@@U@@/ {
            usage = $0
            sub(/^@@U@@/, "", usage)
            sub(/^"/, "", usage)
            sub(/".*$/, "", usage)
            if (cmd != "") print cmd "|" usage
        }')

spec_usages() {
    # spec_usages COMMAND -> the usage column of every flag the spec gives that
    # command, one per line, in the manual's order.
    awk -F'|' -v want="${1:-}" '
        $1 == want || index($1, want " ") == 1 { print $2 }
    ' <<<"$json_usages"
}

usage_mismatch() {
    # usage_mismatch COMMAND -> one line per disagreement between the manual
    # and the spec: an option line no usage explains (a label that drifted from
    # the row) and a usage the section does not print (a row that fell out of
    # it). Silence is the check, so a failure names the line instead of a diff.
    local usage_file=$TMP/usage.${1// /-}
    spec_usages "$1" >"$usage_file"
    "$TOOL" help "$1" 2>&1 | awk -v want="$usage_file" '
        BEGIN {
            n = 0
            while ((getline row < want) > 0)
                if (row != "") rows[++n] = row
        }
        /^      --/ {
            line = substr($0, 7)
            hit = 0
            for (i = 1; i <= n; i++) {
                if (line == rows[i] || index(line, rows[i] " ") == 1) {
                    seen[i] = 1
                    hit = 1
                }
            }
            if (hit) next
            # A paragraph can open with a flag (`--json-lines, with ...`), and
            # that is prose, not an entry: an entry pads its usage away from
            # the text by two spaces or fills the line on its own.
            rest = line
            sub(/^--[a-z][a-z0-9-]*/, "", rest)
            if (rest == "" || rest ~ /^  /)
                print "unexplained option line: " line
        }
        END {
            for (i = 1; i <= n; i++)
                if (!seen[i]) print "not printed: " rows[i]
        }'
}

check contains "$(spec_usages status)" '--window N'
check contains "$(spec_usages pool)" '--seal MODE'
# The manual prints the spec's rows with the spec's column, for a plain
# command, a group of forms (`gui`, `pool`, `send`) and a command with a single
# option.
for name in start status sessions gui pool send gc completion list notify; do
    check test -z "$(usage_mismatch "$name")"
done

# ---- the labels a kind cannot carry (#430) ---------------------------------
# A kind answers for completion first: `--claims` is a `file` so Tab offers
# paths, and the label is the word the manual prints. These five are the rows
# that were hand-tuned before the options became generated, and they read as
# they did.
for row in '--name NAME' '--claims PATHS' '--url URL' '--sdk-dir DIR' \
    '--model NAME'; do
    check contains "$start" "$row"
    check contains "$json" "\"usage\":\"$row\""
done
check contains "$json" '"label":"PATHS"'
# A switch takes no argument, so its label is empty rather than a word the
# reader would look for in the synopsis.
check contains "$json" '{"flag":"--auto-stop","kind":"","label":"","default":"off",'

# ---- every section ends its options with `--help` --------------------------
# One shared row in the spec, printed last in every section, including the ones
# with no options of their own (`list`, `notify`) and the forms whose section
# is its own (`gui serve`, `pool assign`). It is kept out of the completion
# table, where the shells already offer `-h`/`--help` for every command.
help_option=$(printf '      %-18s %s' --help 'this text')
for name in $help_order; do
    check test "$("$TOOL" help "$name" 2>&1 |
        grep '^      --' | tail -n 1)" = "$help_option"
done
check contains "$(spec_usages list)" '--help'
# ...and it stays out of the completion table, where the shells offer it
# without a row of its own.
check test -z "$("$TOOL" completion bash |
    grep -E '^flag\|[^|]*\|--help$' || true)"

# A hand-written synopsis may not name a flag the spec lacks: the options
# under it are the spec's, so a flag that only the synopsis names would be
# documented and rejected by the parser.
for name in status sessions gui pool send; do
    # The synopsis is the usage line and its continuations; the prose that
    # follows starts at six spaces and may name a flag of another command
    # (`gc --all` in sessions), so the capture stops there.
    synopsis=$("$TOOL" help "$name" 2>&1 | sed -n '1,/^      /p')
    for flag in $(printf '%s\n' "$synopsis" | grep -o -- '--[a-z0-9-]*'); do
        check contains "$(spec_flags "$name")" "$flag"
    done
done

# ---- the three closures are their own topics ----
env_help=$("$TOOL" help env 2>&1)
check test "$(printf '%s\n' "$env_help" | sed -n '1p')" = 'Environment:'
check contains "$env_help" 'FREEBUFF_CONFIG_DIR'
check contains "$env_help" 'GH_BIN'
notes=$("$TOOL" help notes 2>&1)
check test "$(printf '%s\n' "$notes" | sed -n '1p')" = 'Notes:'
check test "$(printf '%s\n' "$notes" | wc -l)" -eq 112
check contains "$notes" 'git branch -D explicitly when the PR is done.'
check test -z "$(printf '%s\n' "$env_help" | grep -F -- 'Notes:' || true)"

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
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" help --json 2>&1)
check json_ok "$out"
check contains "$out" '"name":"stop"'

# ---- help --search names the sections that mention a word (#410) ----------
# "Which command takes --base" is one call: the match is literal and
# case-insensitive, and the section names come before the lines they matched.
found=$("$TOOL" help --search base 2>&1)
names=$(printf '%s\n' "$found" | grep -E '^[a-z][a-z -]*$')
for name in start resume rebase land pool; do
    check contains "$names" "$name"
done
check contains "$found" '--base REF'
check contains "$found" 'onto its base'
# Nothing found is an exit 1 with no output, so a script can ask.
if out=$("$TOOL" help --search zzz 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check test -z "$out"
# A term is required: no term is a usage error, not a match of everything.
if out=$("$TOOL" help --search 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" '--search needs a term'

# ---- a terminal pages, a pipe never does (#410) ---------------------------
# The pager is a script that marks its input, so the output says whether it
# ran. `script -qec` is the pty; every other check in this suite reads a pipe,
# which is exactly what must never reach a pager.
pager=$TMP/pager
cat >"$pager" <<'SH'
#!/usr/bin/env bash
sed 's/^/PAGED: /'
SH
chmod +x "$pager"
check test -z "$(PAGER="$pager" "$TOOL" --help 2>&1 | grep -F 'PAGED:' || true)"
check test -z "$(PAGER="$pager" "$TOOL" help start 2>&1 | grep -F 'PAGED:' || true)"
check test -z "$(PAGER="$pager" "$TOOL" help all 2>&1 | grep -F 'PAGED:' || true)"
if script -qec true /dev/null >/dev/null 2>&1; then
    out=$(PAGER="$pager" script -qec "$TOOL --help" /dev/null 2>&1)
    check contains "$out" 'PAGED: Spawn parallel Freebuff agents'
    out=$(PAGER="$pager" script -qec "$TOOL help stop" /dev/null 2>&1)
    check contains "$out" 'PAGED:   spawn-freebuff-agent stop'
    # `help all` is one pager run, not one per section.
    out=$(PAGER="$pager" script -qec "$TOOL help all" /dev/null 2>&1)
    check test "$(printf '%s\n' "$out" |
        grep -c 'PAGED: Spawn parallel Freebuff agents')" -eq 1
    check contains "$out" 'PAGED: Notes:'
    # --no-pager and PAGER=cat both print the manual itself.
    out=$(PAGER="$pager" script -qec "$TOOL --help --no-pager" /dev/null 2>&1)
    check contains "$out" 'Spawn parallel Freebuff agents'
    check test -z "$(printf '%s\n' "$out" | grep -F 'PAGED:' || true)"
    out=$(PAGER=cat script -qec "$TOOL help start" /dev/null 2>&1)
    check contains "$out" 'spawn-freebuff-agent start --issue N'
    check test -z "$(printf '%s\n' "$out" | grep -F 'PAGED:' || true)"
fi

# ---- help --markdown is the reference the build commits (#410) -------------
reference=$("$TOOL" help --markdown 2>&1)
check contains "$reference" 'Generated from the flag spec in `src/13-flags.sh`'
check contains "$reference" '## start'
check contains "$reference" '## pool assign'
check contains "$reference" '| `--issue N` | required |'
check test "$(printf '%s\n' "$reference" | grep -c '^## ')" -gt 30
# A value that carries a pipe cannot end its table cell early.
check contains "$reference" 'price=<free\|Nx\|paid\|daily>'
