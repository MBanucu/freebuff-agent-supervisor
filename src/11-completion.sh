# ---- completion ----
# `completion bash` prints a bash completion script and the words it registers
# (#346). The table below is the single list every completion reads: the
# command words, the aliases, each command's flags with their value kind, and
# the values a kind offers. `usage()` is prose that wraps and carries two
# irregular flags, so it is never parsed at run time; the suite compares the
# two instead, which is what keeps the table honest.
#
# A flag row is one of:
#   --flag           a switch
#   --flag:KIND      takes a value, as `--flag VALUE` or `--flag=VALUE`
#   --flag=KIND      a switch that also accepts `--flag=VALUE` (--record)
# and a trailing `+` marks a flag that may be repeated.
#
# `pos|CMD|KIND` is the NAME a command takes: `pos|status|worktree` is what
# makes `status <Tab>` list worktrees. A KIND resolves in that order: a
# `value|KIND@CMD` row, then a `value|KIND` row, then the kinds read at Tab
# time (`worktree`, `slot`, `ref`, `branch`, `area`), then file completion.
# `num`, `file` and `default` have no row, so they are files.
#
# The internal verbs are absent on purpose: `record-writer` is not in usage,
# and the gui server's own flags are not a user's surface.

completion_table() {
    # completion_table -> one `kind|a|b` row per fact. `cmd` is a command
    # word, `alias` another spelling of one, `flag` is KEY|ROW for one command
    # (a nested one is `pool add`), and `value` is KIND|CANDIDATES.
    cat <<'TABLE'
cmd|start
cmd|resume
cmd|status
cmd|claims
cmd|list
cmd|ls
cmd|sessions
cmd|ps
cmd|hours
cmd|models
cmd|export
cmd|recordings
cmd|replay
cmd|gui
cmd|attach
cmd|tail
cmd|send
cmd|reuse
cmd|watch
cmd|autostop
cmd|notify
cmd|monitor
cmd|stop
cmd|finish
cmd|rebase
cmd|land
cmd|pool
cmd|gc
cmd|completion
cmd|help
alias|ls|list
alias|ps|sessions
flag|start|--issue:num
flag|start|--name:default
flag|start|--branch:branch
flag|start|--base:ref
flag|start|--pr-base:ref
flag|start|--task-file:file
flag|start|--claims:file
flag|start|--title:default
flag|start|--url:default
flag|start|--sdk-dir:file
flag|start|--auto-stop
flag|start|--idle-seconds:num
flag|start|--poll:num
flag|start|--ready-timeout:num
flag|start|--ready-poll:num
flag|start|--trust-agents
flag|start|--submit-timeout:num
flag|start|--queue-wait:num
flag|start|--max-sessions:num
flag|start|--wait-slot
flag|start|--keep-warm
flag|start|--evict-warm
flag|start|--reuse:worktree
flag|start|--slot:num
flag|start|--no-start
flag|start|--record=record
flag|start|--record-max-bytes:num
flag|start|--prompt:default
flag|start|--model:default
flag|start|--no-gh
flag|start|--no-check
flag|start|--no-local-suite
flag|start|--wake-lock
flag|start|--dry-run
flag|resume|--prompt:default
flag|resume|--new-hour
flag|resume|--assume-hour
flag|resume|--max-sessions:num
flag|resume|--ready-timeout:num
flag|resume|--ready-poll:num
flag|resume|--submit-timeout:num
flag|resume|--no-check
flag|resume|--no-local-suite
flag|status|--lines:num
flag|status|--no-gh
flag|status|--json
flag|status|--explain
flag|status|--source:source
flag|status|--window:num
flag|claims|--base:ref
flag|claims|--task:default
flag|sessions|--no-gh
flag|sessions|--json
flag|sessions|--json-lines
flag|sessions|--phases:phases
flag|sessions|--source:source
flag|hours|--source:source
flag|hours|--json
flag|models|--free
flag|models|--json
flag|models|--source:source
flag|export|--chat:default
flag|export|--latest
flag|export|--all
flag|export|--format:format
flag|export|--out:file
flag|export|--raw
flag|export|--tool-output-lines:num
flag|recordings|--json
flag|recordings|--stale
flag|recordings|--older-than:num
flag|recordings|--prune
flag|recordings|--max-bytes:num
flag|replay|--at:default
flag|replay|--speed:num
flag|replay|--text
flag|replay|--from:num
flag|replay|--to:num
flag|replay|--json
flag|replay|--unredacted
flag|gui|--snapshot:file
flag|gui|--watch:num
flag|gui|--no-gh
flag|gui|--source:source
flag|gui|--progressive
flag|gui|--serve
flag|gui|--port:num
flag|gui|--host:default
flag|gui|--token:default
flag|gui|--read-only
flag|gui|--allow-host:default+
flag|gui|--ttyd
flag|gui|--interactive
flag|gui|--refresh:num
flag|gui|--session-refresh:num
flag|gui|--send-max:num
flag|tail|--lines:num
flag|tail|--follow
flag|tail|--interval:num
flag|tail|--timeout:num
flag|tail|--until:until
flag|send|--file:file
flag|send|--stdin
flag|send|--submit-timeout:num
flag|send|--poll:num
flag|send|--queue-wait:num
flag|send|--json
flag|send|--model:default
flag|send|--resume
flag|send|--new-hour
flag|send|--assume-hour
flag|send|--max-sessions:num
flag|reuse|--issue:num
flag|reuse|--prompt:default
flag|reuse|--allow-issue-change
flag|reuse|--new-hour
flag|reuse|--assume-hour
flag|reuse|--submit-timeout:num
flag|reuse|--poll:num
flag|reuse|--queue-wait:num
flag|reuse|--max-sessions:num
flag|reuse|--no-gh
flag|reuse|--json
flag|watch|--idle-seconds:num
flag|watch|--poll:num
flag|watch|--timeout:num
flag|watch|--queue-wait:num
flag|watch|--retry-released
flag|watch|--max-retries:num
flag|autostop|--idle-seconds:num
flag|autostop|--poll:num
flag|autostop|--timeout:num
flag|autostop|--keep-warm
flag|monitor|--interval:num
flag|monitor|--once
flag|monitor|--stuck-after:num
flag|monitor|--json
flag|monitor|--ledger:file
flag|monitor|--ledger-max-bytes:num
flag|monitor|--fail-on:fail-on
flag|monitor|--file-issues
flag|monitor|--max-issues:num
flag|monitor|--dry-run
flag|monitor|--ignore-fp:default+
flag|stop|--graceful
flag|stop|--wait:num
flag|finish|--issue:num
flag|finish|--area:area
flag|finish|--no-merge
flag|finish|--no-build
flag|finish|--dry-run
flag|finish|--json
flag|rebase|--base:ref
flag|rebase|--no-build
flag|rebase|--json
flag|land|--wait:num
flag|land|--base:ref
flag|land|--json
flag|pool add|--slots:num
flag|pool add|--base:ref
flag|pool add|--issue:num
flag|pool add|--name:default
flag|pool add|--dry-run
flag|pool add|--json
flag|pool assign|--issue:num
flag|pool assign|--branch:branch
flag|pool assign|--base:ref
flag|pool assign|--pr-base:ref
flag|pool assign|--name:default
flag|pool assign|--seal:seal
flag|pool assign|--prompt:default
flag|pool assign|--submit-timeout:num
flag|pool assign|--poll:num
flag|pool assign|--max-sessions:num
flag|pool assign|--no-gh
flag|pool assign|--dry-run
flag|pool assign|--json
flag|pool status|--json
flag|gc|--idle-hours:num
flag|gc|--prune-worktrees
flag|gc|--dry-run
flag|gc|--keep-warm
flag|gc|--all
flag|completion|--command:file+
pos|resume|worktree
pos|status|worktree
pos|hours|worktree
pos|models|worktree
pos|export|worktree
pos|recordings|worktree
pos|replay|worktree
pos|attach|worktree
pos|tail|worktree
pos|send|worktree
pos|reuse|worktree
pos|watch|worktree
pos|autostop|worktree
pos|notify|worktree
pos|stop|worktree
pos|finish|worktree
pos|rebase|worktree
pos|land|worktree
pos|pool assign|slot
value|format|md json txt
value|record|auto builtin off
value|seal|refuse commit stash
value|until|done
value|fail-on|unknown
value|phases|1 2 3
TABLE
    # The one enum that already has a constant: --source's values come from
    # SOURCE_VALUES, so a fifth value cannot land in one of them only. hours
    # and models read the account instead of a pane, so they get their own two.
    printf 'value|source|%s\n' "$SOURCE_VALUES"
    printf 'value|source@hours|pane account\n'
    printf 'value|source@models|pane account\n'
}

completion_self() {
    # completion_self -> the absolute path this tool was run from, empty when
    # $0 does not resolve. `complete` matches the word literally, so the
    # absolute spelling needs a registration of its own; a `./` invocation or
    # a PATH name answers with a relative path, which is made absolute here.
    local self=${0:-} found='' dir=''
    [ -n "$self" ] || return 0
    case "$self" in
        /*) found=$self ;;
        *) found=$(command -v -- "$self" 2>/dev/null || true) ;;
    esac
    case "$found" in
        '') return 0 ;;
        /*) printf '%s' "$found" ;;
        *)
            dir=$(CDPATH='' cd -- "$(dirname -- "$found")" 2>/dev/null && pwd) ||
                return 0
            printf '%s/%s' "${dir%/}" "$(basename -- "$found")"
            ;;
    esac
}

completion_bash() {
    # completion_bash [COMMAND...] -> the completion script, then one
    # `complete` line per word bash matches literally: the PATH name, `./`
    # and the absolute path this file was run from, plus any --command word.
    # The table is embedded verbatim, so the script needs nothing else from
    # this tool and neither a repository nor a Freebuff install.
    local word seen=' '
    cat <<'HEAD'
# bash completion for spawn-freebuff-agent (#346).
# Generated by `spawn-freebuff-agent completion bash`. Source it once:
#   source <(spawn-freebuff-agent completion bash)
# Tab at the command position lists the commands and --root; after a command
# it lists that command's NAME positionals, its flags and --help; a
# value-taking flag offers its own values, the worktree, slot and ref kinds
# read the checkout with local reads only, and anything else falls back to
# file completion.
_SPAWN_FREEBUFF_AGENT_TABLE='
HEAD
    completion_table
    cat <<'BODY'
'

# The rows under one table prefix, without the prefix: `cmd` is every command
# word, `flag|start` that command's flags, `value|source` a kind's values.
_spawn_freebuff_agent_rows()
{
    local prefix=$1 line
    while IFS= read -r line; do
        case $line in
            "$prefix"\|*) printf '%s\n' "${line#"$prefix"|}" ;;
        esac
    done <<<"$_SPAWN_FREEBUFF_AGENT_TABLE"
}

# What FLAG is for KEY: nothing for a switch, `:KIND` when it takes a value
# (`--flag VALUE` and `--flag=VALUE`), `=KIND` when it is a switch that also
# accepts `--flag=VALUE`.
_spawn_freebuff_agent_spec()
{
    local key=$1 flag=$2 row
    while IFS= read -r row; do
        case $row in
            "$flag"|"$flag"[:=]*) printf '%s' "${row#"$flag"}"; return 0 ;;
        esac
    done <<<"$(_spawn_freebuff_agent_rows "flag|$key")"
    return 0
}

# COMPREPLY becomes the candidates that start CUR, once each.
_spawn_freebuff_agent_reply()
{
    local cur=$1 word seen=' '
    shift
    COMPREPLY=()
    for word in "$@"; do
        [ -n "$word" ] || continue
        case $word in
            "$cur"*) ;;
            *) continue ;;
        esac
        case $seen in
            *" $word "*) continue ;;
        esac
        seen="$seen$word "
        COMPREPLY+=("$word")
    done
}

# A value whose kind has no candidate list is a file: an undeclared kind never
# offers an empty list.
_spawn_freebuff_agent_files()
{
    local cur=$1 f
    COMPREPLY=()
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if [ -d "$f" ]; then
            f="$f/"
        fi
        COMPREPLY+=("$f")
    done < <(compgen -f -- "$cur" 2>/dev/null)
    return 0
}

# The checkout the line is about: --root DIR when it is already typed, else the
# repository of the current directory. Empty outside a repo, never an error.
_spawn_freebuff_agent_root()
{
    local i=1 word
    while [ "$i" -lt "${#COMP_WORDS[@]}" ]; do
        word=${COMP_WORDS[$i]-}
        case $word in
            --root)
                printf '%s' "${COMP_WORDS[$((i + 1))]-}"
                return 0
                ;;
            --root=*)
                printf '%s' "${word#--root=}"
                return 0
                ;;
        esac
        i=$((i + 1))
    done
    git rev-parse --show-toplevel 2>/dev/null || true
}

# The kinds read at Tab time, one candidate per line, from local reads only:
# the worktree directory, one tmux list-sessions, one git for-each-ref, the
# test areas. Nothing here calls gh, curl, freebuff or this tool, and a
# missing source is silence: no stderr, no error text in a command line.
_spawn_freebuff_agent_dynamic()
{
    local kind=$1 root='' name
    case $kind in
        worktree|slot|ref|branch|area) ;;
        *) return 1 ;;
    esac
    root=$(_spawn_freebuff_agent_root)
    case $kind in
        worktree)
            if [ -n "$root" ]; then
                for name in "$root"/.worktrees/*; do
                    [ -d "$name" ] || continue
                    printf '%s\n' "${name##*/}"
                done
            fi
            if command -v tmux >/dev/null 2>&1; then
                tmux list-sessions -F '#{session_name}' 2>/dev/null |
                    while IFS= read -r name; do
                        case $name in
                            fb-*) printf '%s\n' "${name#fb-}" ;;
                        esac
                    done
            fi
            ;;
        slot)
            if [ -n "$root" ]; then
                for name in "$root"/.worktrees/slot-*; do
                    [ -d "$name" ] || continue
                    printf '%s\n' "${name##*/}"
                done
            fi
            ;;
        ref|branch)
            if [ -n "$root" ]; then
                if [ "$kind" = branch ]; then
                    git -C "$root" for-each-ref --format='%(refname:short)' \
                        refs/heads 2>/dev/null || true
                else
                    git -C "$root" for-each-ref --format='%(refname:short)' \
                        refs/heads refs/remotes refs/tags 2>/dev/null || true
                fi
            fi
            ;;
        area)
            if [ -n "$root" ]; then
                for name in "$root"/test/*.sh; do
                    [ -f "$name" ] || continue
                    name=${name##*/}
                    printf '%s\n' "${name%.sh}"
                done
            fi
            ;;
    esac
    return 0
}

# What a command's NAME positionals offer, one candidate per line.
_spawn_freebuff_agent_positions()
{
    local key=$1 kind
    for kind in $(_spawn_freebuff_agent_rows "pos|$key"); do
        _spawn_freebuff_agent_dynamic "$kind"
    done
    return 0
}

_spawn_freebuff_agent_value_reply()
{
    local kind=$1 cur=$2 key=$3 values='' dyn=''
    if [ -z "$kind" ]; then
        _spawn_freebuff_agent_files "$cur"
        return 0
    fi
    # A per-command list wins over the shared one: --source means four values
    # for status and two for hours.
    values=$(_spawn_freebuff_agent_rows "value|$kind@$key")
    if [ -z "$values" ]; then
        values=$(_spawn_freebuff_agent_rows "value|$kind")
    fi
    if [ -n "$values" ]; then
        # Word splitting is the point: the row is one candidate per word.
        _spawn_freebuff_agent_reply "$cur" $values
        return 0
    fi
    if dyn=$(_spawn_freebuff_agent_dynamic "$kind"); then
        _spawn_freebuff_agent_reply "$cur" $dyn
        return 0
    fi
    _spawn_freebuff_agent_files "$cur"
}

_spawn_freebuff_agent_complete()
{
    local cur prev key sub i j row flag suffix
    local ddash=0 value_flag='' used=' ' repeatable=0
    COMPREPLY=()
    cur=${COMP_WORDS[COMP_CWORD]-}

    # --root DIR, then the command word; --root is the one global with a value.
    if [ "${COMP_CWORD:-0}" -gt 0 ]; then
        prev=${COMP_WORDS[COMP_CWORD - 1]-}
        if [ "$prev" = --root ]; then
            _spawn_freebuff_agent_files "$cur"
            return 0
        fi
    fi
    key=''
    i=1
    while [ "$i" -lt "$COMP_CWORD" ]; do
        case ${COMP_WORDS[$i]} in
            --root) i=$((i + 2)) ;;
            --root=*) i=$((i + 1)) ;;
            -h|--help) i=$((i + 1)) ;;
            -*) i=$((i + 1)) ;;
            *)
                key=${COMP_WORDS[$i]}
                break
                ;;
        esac
    done
    if [ -z "$key" ]; then
        _spawn_freebuff_agent_reply "$cur" --root -h --help \
            $(_spawn_freebuff_agent_rows cmd)
        return 0
    fi
    case $key in
        ls) key=list ;;
        ps) key=sessions ;;
    esac
    j=$((i + 1))
    if [ "$key" = pool ]; then
        # The one nested sub-tree: add|assign|status, each with its own flags.
        sub=''
        while [ "$j" -lt "$COMP_CWORD" ]; do
            case ${COMP_WORDS[$j]} in
                -*) ;;
                *)
                    sub=${COMP_WORDS[$j]}
                    break
                    ;;
            esac
            j=$((j + 1))
        done
        if [ -z "$sub" ]; then
            _spawn_freebuff_agent_reply "$cur" add assign status -h --help
            return 0
        fi
        key="pool $sub"
        j=$((j + 1))
    fi
    # Walk the words before CUR: which flags were used, which value is due,
    # and whether a `--` has ended the flags.
    while [ "$j" -lt "$COMP_CWORD" ]; do
        row=${COMP_WORDS[$j]}
        if [ "$ddash" = 1 ]; then
            j=$((j + 1))
            continue
        fi
        case $row in
            --)
                ddash=1
                j=$((j + 1))
                ;;
            --*=*)
                used="$used${row%%=*} "
                j=$((j + 1))
                ;;
            -*)
                suffix=$(_spawn_freebuff_agent_spec "$key" "$row")
                case $suffix in
                    :*)
                        if [ $((j + 1)) -lt "$COMP_CWORD" ]; then
                            used="$used$row "
                            j=$((j + 2))
                        else
                            value_flag=$row
                            j=$((j + 1))
                        fi
                        ;;
                    *)
                        used="$used$row "
                        j=$((j + 1))
                        ;;
                esac
                ;;
            *) j=$((j + 1)) ;;
        esac
    done
    # After `--` the words are the command's text, not flags.
    if [ "$ddash" = 1 ]; then
        return 0
    fi
    if [ -n "$value_flag" ]; then
        suffix=$(_spawn_freebuff_agent_spec "$key" "$value_flag")
        _spawn_freebuff_agent_value_reply "${suffix#:}" "$cur" "$key"
        return 0
    fi
    # --flag=VALUE completes from the value side.
    case $cur in
        --*=*)
            flag=${cur%%=*}
            suffix=$(_spawn_freebuff_agent_spec "$key" "$flag")
            _spawn_freebuff_agent_value_reply "${suffix#[:=]}" "${cur#*=}" "$key"
            return 0
            ;;
    esac
    # Otherwise this command's own flags, without the ones already used, plus
    # the help pair every parser accepts and the `--` terminator. The NAME the
    # command takes comes with them, unless the word being completed is a flag.
    COMPREPLY=()
    case $cur in
        -*) ;;
        *)
            for row in $(_spawn_freebuff_agent_positions "$key"); do
                COMPREPLY+=("$row")
            done
            ;;
    esac
    for row in $(_spawn_freebuff_agent_rows "flag|$key"); do
        case $row in
            *+)
                repeatable=1
                row=${row%+}
                ;;
            *) repeatable=0 ;;
        esac
        flag=${row%%:*}
        flag=${flag%%=*}
        if [ "$repeatable" = 0 ]; then
            case $used in
                *" $flag "*) continue ;;
            esac
        fi
        COMPREPLY+=("$flag")
    done
    _spawn_freebuff_agent_reply "$cur" ${COMPREPLY[@]+"${COMPREPLY[@]}"} -h --help --
}
BODY
    for word in spawn-freebuff-agent ./spawn-freebuff-agent \
        "$(completion_self)" ${1+"$@"}; do
        [ -n "$word" ] || continue
        case "$seen" in
            *" $word "*) continue ;;
        esac
        seen="$seen$word "
        printf 'complete -F _spawn_freebuff_agent_complete %q\n' "$word"
    done
}

completion() {
    # completion bash [--command PATH] -> the completion script and its
    # registrations. It describes the tool, not a checkout, so the dispatch
    # answers it before the git lookup, exactly like --help.
    local shell='' word=''
    local extra=()
    while [ $# -gt 0 ]; do
        case "$1" in
            bash) shell=bash; shift ;;
            --command)
                word=${2:-}
                [ -n "$word" ] || die 'completion: --command needs a word'
                extra+=("$word")
                shift 2
                ;;
            --command=*)
                word=${1#--command=}
                [ -n "$word" ] || die 'completion: --command needs a word'
                extra+=("$word")
                shift
                ;;
            -h|--help) usage; exit 0 ;;
            *) die "completion: unsupported argument: $1" ;;
        esac
    done
    [ -n "$shell" ] ||
        die 'completion: name the shell to write a script for (bash)'
    if [ ${#extra[@]} -gt 0 ]; then
        completion_bash "${extra[@]}"
    else
        completion_bash
    fi
}
