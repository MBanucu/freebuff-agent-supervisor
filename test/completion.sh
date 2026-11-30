#!/usr/bin/env bash
# Area: `completion bash` (#346, #347) — the printed script, the words it
# registers, the candidates at each position, the local reads behind the
# worktree, slot, ref and area kinds, and the drift between the table and the
# two surfaces it mirrors: the dispatch case and the flags `--help` documents.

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

# A missing or unknown shell is a named error, not an empty script.
if out=$("$TOOL" completion 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'name the shell'
if out=$("$TOOL" completion zsh 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'unsupported argument: zsh'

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

# Every --long flag the usage text puts at its column is in the table for that
# command. The prose wraps, so the column is the rule rather than a parse of
# the paragraphs: a flag documented on a continuation line is not checked, and
# -h/--help is offered by every command without a row of its own.
"$TOOL" --help >"$TMP/help.txt"
usage_flags=$(awk '
    /^  spawn-freebuff-agent / {
        cmd = $2
        if (cmd == "pool") cmd = "pool " $3
        next
    }
    /^      --[a-z]/ {
        flag = $1
        sub(/[^a-z-].*/, "", flag)
        if (flag == "--help") next
        print cmd "|" flag
    }
' "$TMP/help.txt" | sort -u)
table_flags=$(printf '%s\n' "$rows" |
    sed -n 's/^flag|\([^|]*\)|\(--[a-z0-9-]*\).*/\1|\2/p' | sort -u)
check contains "$usage_flags" 'status|--lines'
check contains "$usage_flags" 'pool assign|--seal'
check contains "$table_flags" 'status|--lines'
missing=$(comm -23 <(printf '%s\n' "$usage_flags") \
    <(printf '%s\n' "$table_flags"))
check test -z "$missing"
