#!/usr/bin/env bash
# Area: `completion bash` (#346, #347) — the printed script, the words it
# registers, the candidates at each position, the local reads behind the
# worktree, slot, ref and area kinds, and the drift between the table and the
# two surfaces it mirrors: the dispatch case and the flags `help all` documents.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

mkdir -p "$TMP/outside"

# ---- the script -------------------------------------------------------------
if "$TOOL" completion bash >"$TMP/completion.bash" 2>"$TMP/completion.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test ! -s "$TMP/completion.err"
check bash -n "$TMP/completion.bash"
check test -s "$TMP/completion.bash"

# ---- it answers before the checkout ----------------------------------------
# No repository and a --root that does not exist: the script still prints and
# exits 0, because completion describes the tool and not a checkout. This is
# the `--help` order, not the `git rev-parse` one.
if (cd "$TMP/outside" &&
    "$TOOL" --root "$TMP/does-not-exist" completion bash \
        >"$TMP/root.bash" 2>"$TMP/root.err"); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test ! -s "$TMP/root.err"
check bash -n "$TMP/root.bash"

# ---- the registrations ------------------------------------------------------
# `complete` matches the word literally, so the three spellings a user types
# each need a line: the PATH name, `./`, and the absolute path $0 resolves to.
# The script names the file that runs it, so a port that delegates gets the
# artifact's path rather than its own (#354); when $TOOL is the artifact — the
# ordinary run — the two are the same word.
self_word=$TOOL
[ "$TOOL" = "$ROOT/spawn-freebuff-agent" ] || self_word=$ROOT/spawn-freebuff-agent
. "$TMP/completion.bash"
for word in spawn-freebuff-agent ./spawn-freebuff-agent "$self_word"; do
    check contains "$(complete -p -- "$word" 2>&1)" \
        "_spawn_freebuff_agent_complete"
done
if out=$("$TOOL" completion bash --command wrap-name 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'complete -F _spawn_freebuff_agent_complete wrap-name'
# no trailing-space bug: bash adds the space itself for a unique completion.
check test "$(grep -c '^complete ' "$TMP/completion.bash")" -ge 3
check test "$(grep '^complete ' "$TMP/completion.bash" |
    grep -c nospace || true)" -eq 0

# A missing or unknown shell is a named error, not an empty script. The three
# names it does write, and the zsh and fish scripts themselves, are checked at
# the end of this area (#348).
if out=$("$TOOL" completion 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'name the shell'
if out=$("$TOOL" completion tcsh 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'unsupported argument: tcsh'

# ---- the candidates ---------------------------------------------------------
# The test calls the same function `complete -F` would, with the words bash
# would hand it: the last one is the word being completed.
candidates() {
    COMP_WORDS=("$@")
    COMP_CWORD=$((${#COMP_WORDS[@]} - 1))
    COMPREPLY=()
    _spawn_freebuff_agent_complete
    if [ ${#COMPREPLY[@]} -gt 0 ]; then
        printf '%s\n' "${COMPREPLY[@]}"
    fi
    return 0
}

# command position: every command, its aliases and the two globals
out=$(candidates ./spawn-freebuff-agent '')
check contains "$out" 'start'
check contains "$out" 'completion'
check contains "$out" 'ls'
check contains "$out" '--root'
check contains "$out" '--help'

# `help TOPIC` takes a command word, so Tab after `help` names the manual's
# topics: one section per command is only an improvement if the names are
# reachable from the shell (#414).
out=$(candidates ./spawn-freebuff-agent help '')
check contains "$out" 'start'
check contains "$out" 'completion'
check contains "$out" 'all'
check contains "$out" 'env'
check contains "$out" 'notes'
# `help ls` is not a section, so an alias is not a topic.
check test -z "$(printf '%s\n' "$out" | grep -x -e ls -e ps || true)"
# The prefix narrows the same list, as every other candidate does.
out=$(candidates ./spawn-freebuff-agent help st)
check contains "$out" 'start'
check contains "$out" 'stop'
check test -z "$(printf '%s\n' "$out" | grep -x 'land' || true)"

# a command's own flags, and never another command's
out=$(candidates ./spawn-freebuff-agent start --)
check contains "$out" '--issue'
check contains "$out" '--claims'
check contains "$out" '--record'
case "$out" in *'--lines'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent status --)
check contains "$out" '--lines'
check contains "$out" '--window'
check contains "$out" '--source'
case "$out" in *'--issue'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0

# the nested pool tree, one verb at a time
out=$(candidates ./spawn-freebuff-agent pool '')
check contains "$out" 'add'
check contains "$out" 'assign'
check contains "$out" 'status'
case "$out" in *'--json'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent pool assign --)
check contains "$out" '--seal'
check contains "$out" '--pr-base'
case "$out" in *'--snapshot'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent pool status --)
check contains "$out" '--json'
case "$out" in *'--seal'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0

# a value-taking flag offers its own values, in both forms
out=$(candidates ./spawn-freebuff-agent status --source '')
check contains "$out" 'pane'
check contains "$out" 'concord'
out=$(candidates ./spawn-freebuff-agent status --source=p)
check contains "$out" 'pane'
case "$out" in *'--lines'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent start --record=)
check contains "$out" 'auto'
check contains "$out" 'builtin'
out=$(candidates ./spawn-freebuff-agent pool assign --seal=)
check contains "$out" 'refuse'
check contains "$out" 'stash'
# an undeclared kind is file completion, not an empty list and not a flag list
out=$(candidates ./spawn-freebuff-agent start --name '')
case "$out" in *'--issue'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0

# `--` ends the flags: the rest is the command's text
out=$(candidates ./spawn-freebuff-agent start -- '')
check test -z "$out"

# a flag already used is not offered again, unless the table marks it
# repeatable; --allow-host is the repeatable one.
out=$(candidates ./spawn-freebuff-agent status --json '')
check contains "$out" '--lines'
case "$out" in *'--json'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent gui --json '')
case "$out" in *'--json'*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent gui --allow-host example.test '')
check contains "$out" '--allow-host'

# the globals are accepted before the command, so they do not hide it
out=$(candidates ./spawn-freebuff-agent --root /tmp '')
check contains "$out" 'start'
check test -z "$(candidates ./spawn-freebuff-agent status -- | sort | uniq -d)"

# ---- names, slots, refs, areas and per-command values (#347) ---------------
# Phase 2 reads the checkout at Tab time: the worktrees, one tmux
# list-sessions, one git for-each-ref and the test areas. The line carries
# --root, so no test has to cd, and PATH swaps the tmux in.
phase2="$TMP/phase2"
mkdir -p "$phase2/.worktrees/issue-1" "$phase2/.worktrees/slot-1" \
    "$phase2/.worktrees/slot-2" "$phase2/test"
: >"$phase2/test/wait.sh"
: >"$phase2/test/finish.sh"
git -C "$phase2" init -q -b main
git -C "$phase2" -c user.email=t@example.test -c user.name=t \
    commit -q --allow-empty -m init
git -C "$phase2" branch topic
git -C "$phase2" tag v1

# Two tmux stubs: one answers a live server, the other is the dead-socket
# shape -- an error on stderr and a non-zero exit.
mkdir -p "$TMP/tmux-live" "$TMP/tmux-dead"
cat >"$TMP/tmux-live/tmux" <<'FAKE_TMUX_LIVE'
#!/usr/bin/env bash
case " $* " in
    *" list-sessions "*) printf 'fb-t9-live\nother\n' ;;
esac
exit 0
FAKE_TMUX_LIVE
cat >"$TMP/tmux-dead/tmux" <<'FAKE_TMUX_DEAD'
#!/usr/bin/env bash
printf 'no server running on /tmp/tmux-0/default\n' >&2
exit 1
FAKE_TMUX_DEAD
chmod +x "$TMP/tmux-live/tmux" "$TMP/tmux-dead/tmux"

# `status <Tab>`: the worktrees and the live session names, without the `fb-`
# prefix. The dead socket answers the same list without a word of error.
out=$(PATH="$TMP/tmux-live:$PATH" candidates \
    ./spawn-freebuff-agent --root "$phase2" status '')
check contains "$out" 'issue-1'
check contains "$out" 'slot-1'
check contains "$out" 't9-live'
out=$(PATH="$TMP/tmux-dead:$PATH" candidates \
    ./spawn-freebuff-agent --root "$phase2" status '' 2>"$TMP/dead.err")
check contains "$out" 'issue-1'
check test ! -s "$TMP/dead.err"

# `pool assign <Tab>` is slots only, and `--base`/`--branch` split tags from
# heads: a ref may be a tag, a new branch may not.
out=$(candidates ./spawn-freebuff-agent --root "$phase2" pool assign '')
check contains "$out" 'slot-1'
check contains "$out" 'slot-2'
case "$out" in *issue-1*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent --root "$phase2" start --base '')
check contains "$out" 'topic'
check contains "$out" 'v1'
out=$(candidates ./spawn-freebuff-agent --root "$phase2" start --branch '')
check contains "$out" 'topic'
case "$out" in *v1*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0

# `--area` lists the suite's areas, and `--source` is per command: the four
# sources status reads against the two hours reads.
out=$(candidates ./spawn-freebuff-agent --root "$phase2" finish x --area '')
check contains "$out" 'wait'
check contains "$out" 'finish'
out=$(candidates ./spawn-freebuff-agent status --source '')
check contains "$out" 'log'
check contains "$out" 'concord'
out=$(candidates ./spawn-freebuff-agent hours --source '')
check contains "$out" 'account'
case "$out" in *concord*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0
out=$(candidates ./spawn-freebuff-agent models --source=)
check contains "$out" 'account'
case "$out" in *log*) rc=1 ;; *) rc=0 ;; esac
check test "$rc" -eq 0

# A path flag is still file completion, and outside a repo every read is
# silence: no candidates, no stderr, and no gh call.
: >"$phase2/brief.md"
out=$(candidates ./spawn-freebuff-agent start --task-file "$phase2/")
check contains "$out" 'brief.md'
out=$(cd "$TMP/outside" && candidates "$TOOL" start --base '' 2>"$TMP/outside.err")
check test -z "$out"
check test ! -s "$TMP/outside.err"
check test ! -s "$GH_LOG"

# ---- the table and the surface it mirrors -----------------------------------
# The table is data inside the printed script, so this reads what a user
# sources rather than a second copy in the tool.
rows=$(grep -E '^(cmd|alias|flag|value)\|' "$TMP/completion.bash" || true)
check test -n "$rows"
check contains "$rows" 'flag|start|--issue:num'
check contains "$rows" 'flag|pool add|--slots:num'

# Every user-facing command in the dispatch case is in the table, and every
# command word in the table is one the dispatch answers: `record-writer` is
# the internal pipe-pane writer, so it is the one word left out both ways.
# The case block is the artifact's even when $TOOL is a port: the table this
# script prints comes from there, and a port delegates the commands it has not
# ported to the same block (#354).
dispatch_commands=$(awk '/^case "\$cmd" in$/,/^esac$/' "$ROOT/spawn-freebuff-agent" |
    sed -n 's/^    \(.*\)) .*/\1/p' |
    tr '|' '\n' |
    grep -E '^[a-z][a-z0-9-]*$' |
    grep -v -x 'record-writer' |
    sort -u)
table_commands=$(printf '%s\n' "$rows" | sed -n 's/^cmd|//p' | sort -u)
check contains "$dispatch_commands" 'start'
check test "$table_commands" = "$dispatch_commands"

# The topics `help` answers are the command words plus the three closures, so a
# command that gains a row without gaining a topic fails here instead of
# shipping unsuggestible (#414). Three kinds of word are not topics: the
# aliases (`help ls` is a typo), `help` itself — it reads the manual rather
# than having a section in it — and the help pair and `--` every command
# offers.
topics=$(candidates ./spawn-freebuff-agent help '' | sed '/^-/d')
topic_want=$(
    printf '%s\n' "$table_commands" | grep -v -x -e ls -e ps -e help
    printf '%s\n' all env notes
)
check test "$(printf '%s\n' "$topics" | sort)" = \
    "$(printf '%s\n' "$topic_want" | sort)"

# ---- one spec behind the table and the parsers (#409) ----------------------
# The `flag|` rows above are the spec's, not a copy of it: a flag's spelling,
# its value kind and its default are written once, in `src/13-flags.sh`, and
# completion, the manual and `help --json` all render that row. These checks
# keep the hand-written parsers on the same table: a flag a parser accepts
# without a row fails naming the flag and the command, and a row no parser
# accepts fails the other way.
table_flags=$(printf '%s\n' "$rows" |
    sed -n 's/^flag|\([^|]*\)|\(--[a-z0-9-]*\).*/\1|\2/p' | sort -u)
check contains "$table_flags" 'status|--lines'
check contains "$table_flags" 'pool assign|--seal'

# `help --json` is the same spec, keyed the way the script keys it: `gui` and
# `send` keep one word for their forms, so the table and the JSON agree row for
# row (#409).
# One `COMMAND|FLAG|KIND` line per flag, read without python3: a section
# opens at `{"command":"` and a flag at `{"flag":"` inside it, so a brace in a
# doc (`{name, hours}`) cannot end a match early. `-h/--help` is offered by
# every command without a row of its own, so the table is the spec less it.
json=$("$TOOL" help --json 2>&1)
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
spec_flags=$(printf '%s\n' "$json_flags" |
    awk -F'|' '$2 != "--help" && $2 != "-h" { print $1 "|" $2 }' | sort -u)
check contains "$spec_flags" 'status|--lines'
check contains "$spec_flags" 'pool assign|--seal'
check test "$table_flags" = "$spec_flags"

# The arms of a command's argument loop, from the artifact: every word in
# `--flag)` and `--flag=*)` before the `)`. The function body is read to its
# closing brace, and an arm is a line whose first word ends in `)`, so a `gh`
# call that wraps a `--json ... --jq ...` argv is not mistaken for one.
parser_flags() {
    awk -v fn="$1" '
        $0 == fn "() {" { on = 1; next }
        on && /^}$/ { exit }
        on && $1 ~ /^-/ && $1 ~ /\)$/ {
            arm = $1
            sub(/\).*/, "", arm)
            n = split(arm, parts, "|")
            for (i = 1; i <= n; i++) {
                flag = parts[i]
                sub(/=.*/, "", flag)
                if (flag ~ /^--[a-z][a-z0-9-]*$/) print flag
            }
        }
    ' "$ROOT/spawn-freebuff-agent"
}

# The command word a parser answers with: the alias-spelled functions and the
# three `pool` verbs that are their own parsers.
parser_command() {
    case $1 in
        list_agents) printf 'list' ;;
        export_chat) printf 'export' ;;
        launch_gap) printf 'launch-gap' ;;
        tail_session) printf 'tail' ;;
        wait_for) printf 'wait' ;;
        pool_add) printf 'pool add' ;;
        pool_assign) printf 'pool assign' ;;
        pool_status) printf 'pool status' ;;
        *) printf '%s' "$1" ;;
    esac
}

# Flags a parser accepts and a user never types: the `gui` server's own
# plumbing, which `src/92-gui.sh` passes to itself, plus the pair and the
# terminator every parser offers without a row of their own.
internal=' --terminal-links --session-links --terminal-note --form-nonce --flash-file --meta-refresh --refresh-link --help --root -- '
for fn in start resume status claims list_agents sessions hours models \
    export_chat recordings launch_gap replay gui attach tail_session send reuse watch \
    wait_for autostop monitor stop finish rebase land pool_add pool_assign \
    pool_status gc completion; do
    key=$(parser_command "$fn")
    parsed=$(parser_flags "$fn" | while IFS= read -r flag; do
        case "$internal" in
            *" $flag "*) continue ;;
        esac
        printf '%s|%s\n' "$key" "$flag"
    done | sort -u)
    wanted=$(printf '%s\n' "$spec_flags" |
        grep -E "^$key[|]" | sort -u || true)
    unparsed=$(comm -13 <(printf '%s\n' "$wanted") \
        <(printf '%s\n' "$parsed") | tr '\n' ' ')
    unclaimed=$(comm -23 <(printf '%s\n' "$wanted") \
        <(printf '%s\n' "$parsed") | tr '\n' ' ')
    if [ -n "$unparsed$unclaimed" ]; then
        printf 'parser %s: spec lacks=%s parser lacks=%s\n' \
            "$fn" "${unparsed:--}" "${unclaimed:--}" >&2
    fi
    check test -z "$unparsed$unclaimed"
done

# ---- zsh and fish are emitted from the same table (#348) -------------------
# `completion` names the three shells it writes; anything else is the unknown
# argument error. Next to it, each script must carry the table unchanged: bash
# and zsh embed the same block, and every flag row reaches fish as one -l line.
if out=$("$TOOL" completion 2>&1); then rc=0; else rc=$?; fi
check contains "$out" 'bash, zsh or fish'
if "$TOOL" completion zsh >"$TMP/completion.zsh" 2>"$TMP/completion-zsh.err"
then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test ! -s "$TMP/completion-zsh.err"
zsh_script=$(cat "$TMP/completion.zsh")
check contains "$zsh_script" '#compdef spawn-freebuff-agent'
check contains "$zsh_script" \
    'compdef _spawn_freebuff_agent spawn-freebuff-agent ./spawn-freebuff-agent'
check contains "$zsh_script" 'completion zsh needs compinit'
if "$TOOL" completion fish >"$TMP/completion.fish" 2>"$TMP/completion-fish.err"
then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test ! -s "$TMP/completion-fish.err"
fish_script=$(cat "$TMP/completion.fish")
check contains "$fish_script" 'for cmd in spawn-freebuff-agent'
check contains "$fish_script" "-n '__fish_seen_subcommand_from start' -l issue -r"
check contains "$fish_script" "-n '__fish_seen_subcommand_from export' -l format -x -a 'md json txt'"
check contains "$fish_script" "-l area -x -a '(__spawn_freebuff_agent_areas)'"
# --command registers one more word in each of them.
check contains "$("$TOOL" completion zsh --command wrap-name 2>&1)" 'wrap-name'
check contains "$("$TOOL" completion fish --command wrap-name 2>&1)" \
    'for cmd in spawn-freebuff-agent wrap-name'

# One table, three scripts: the embedded block is byte for byte the bash one,
# and fish has exactly one -l line per flag row (a row that fails to parse
# would be a missing line, not a different count).
btable=$(sed -n "/^_SPAWN_FREEBUFF_AGENT_TABLE='/,/^'\$/p" "$TMP/completion.bash")
ztable=$(sed -n "/^_SPAWN_FREEBUFF_AGENT_TABLE='/,/^'\$/p" "$TMP/completion.zsh")
check test -n "$btable"
check test "$btable" = "$ztable"
check test "$(grep -c ' -l ' "$TMP/completion.fish")" -eq "$(printf '%s\n' "$rows" | grep -c '^flag|')"
# ...and the zsh script walks the same kinds: a NAME list and a flag value
# both come from the rows above.
check contains "$zsh_script" '_spawn_freebuff_agent_rows cmd'
check contains "$zsh_script" 'value|$kind@$key'
check contains "$zsh_script" '.worktrees/*(N/:t)'
check contains "$fish_script" 'refs/heads refs/remotes refs/tags'

# ---- the three scripts are the rendering, byte for byte (#409) -------------
# One spec renders the table, and the table renders each script, so a change to
# a row or to the rendering shows up as a diff against the committed copy
# instead of as a new script nobody reviewed. The absolute path this checkout
# registers is normalised: it belongs to the machine, not to the rendering.
for shell in bash zsh fish; do
    if "$TOOL" completion "$shell" >"$TMP/spec.$shell" 2>"$TMP/spec-$shell.err"
    then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -eq 0
    check test ! -s "$TMP/spec-$shell.err"
    sed -e "s|$ROOT/spawn-freebuff-agent|<tool>|g" -e "s|$TOOL|<tool>|g" \
        "$TMP/spec.$shell" >"$TMP/norm.$shell"
    if diff -u "$ROOT/test/fixtures/completion/$shell.txt" \
        "$TMP/norm.$shell" >"$TMP/$shell.diff" 2>&1; then
        : >"$TMP/$shell.diff"
    else
        printf 'completion %s changed against test/fixtures/completion:\n' \
            "$shell" >&2
        sed -n '1,20p' "$TMP/$shell.diff" >&2
    fi
    check test ! -s "$TMP/$shell.diff"
done

# Each script is parsed by the shell it is for, and a shell that is not
# installed is skipped out loud: a skipped shell is never a pass.
if command -v zsh >/dev/null 2>&1; then
    if zsh -n "$TMP/completion.zsh" 2>"$TMP/zsh-n.err"; then rc=0; else rc=$?; fi
    check test "$rc" -eq 0
    check test ! -s "$TMP/zsh-n.err"
else
    printf 'skip zsh -n: zsh is not installed\n' >&2
fi
if command -v fish >/dev/null 2>&1; then
    if fish -n "$TMP/completion.fish" 2>"$TMP/fish-n.err"; then rc=0; else rc=$?; fi
    check test "$rc" -eq 0
    check test ! -s "$TMP/fish-n.err"
else
    printf 'skip fish -n: fish is not installed\n' >&2
fi

# The zsh function is the one `compdef` runs: `words` is the line with the
# command at [1], `CURRENT` the word being completed, and compadd receives the
# candidates (zsh filters them against PREFIX itself, so they are unfiltered).
if command -v zsh >/dev/null 2>&1; then
    cat >"$TMP/zsh-candidates.zsh" <<'ZSH_CANDIDATES'
compadd() { local a; for a in "$@"; do [[ $a == '--' ]] && continue; print -r -- "$a"; done }
compset() { :; }
compdef() { :; }
_files() { print -r -- '<file>'; }
source "$COMPLETION_ZSH"
typeset -ga words
words=("$@")
CURRENT=${#words}
_spawn_freebuff_agent
ZSH_CANDIDATES
    zcandidates() {
        COMPLETION_ZSH="$TMP/completion.zsh" \
            zsh -f "$TMP/zsh-candidates.zsh" "$@" 2>"$TMP/zsh-run.err"
    }
    out=$(zcandidates ./spawn-freebuff-agent '')
    check contains "$out" 'completion'
    check contains "$out" '--root'
    out=$(zcandidates ./spawn-freebuff-agent status --source '')
    check contains "$out" 'concord'
    out=$(zcandidates ./spawn-freebuff-agent pool '')
    check contains "$out" 'assign'
    out=$(zcandidates ./spawn-freebuff-agent --root "$phase2" status '')
    check contains "$out" 'issue-1'
    out=$(zcandidates ./spawn-freebuff-agent --root "$phase2" finish x --area '')
    check contains "$out" 'wait'
    out=$(zcandidates ./spawn-freebuff-agent start --name '')
    check contains "$out" '<file>'
    out=$(zcandidates ./spawn-freebuff-agent sessions '')
    check contains "$out" '--json'
    out=$(zcandidates ./spawn-freebuff-agent ls '')
    check contains "$out" '-h'
    check test ! -s "$TMP/zsh-run.err"
else
    printf 'skip zsh candidates: zsh is not installed\n' >&2
fi

# fish answers `complete -C` for the same line, including the path form: it
# matches a command by its name, not by the path typed.
if command -v fish >/dev/null 2>&1; then
    fcomplete() {
        fish -c "source '$TMP/completion.fish'; complete -C'$1'" 2>"$TMP/fish-run.err"
    }
    out=$(cd "$TMP/outside" && fcomplete 'spawn-freebuff-agent ')
    check contains "$out" 'completion'
    out=$(cd "$TMP/outside" && fcomplete './spawn-freebuff-agent hours --source ')
    check contains "$out" 'account'
    case "$out" in *concord*) rc=1 ;; *) rc=0 ;; esac
    check test "$rc" -eq 0
    out=$(cd "$phase2" && fcomplete 'spawn-freebuff-agent status ')
    check contains "$out" 'issue-1'
    out=$(cd "$phase2" && fcomplete 'spawn-freebuff-agent finish x --area ')
    check contains "$out" 'wait'
    out=$(cd "$phase2" && fcomplete 'spawn-freebuff-agent start --name ')
    check contains "$out" 'brief.md'
    out=$(cd "$TMP/outside" && fcomplete 'spawn-freebuff-agent pool ')
    check contains "$out" 'assign'
    check test ! -s "$TMP/fish-run.err"
else
    printf 'skip fish candidates: fish is not installed\n' >&2
fi
