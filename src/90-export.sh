# ---- export ----
# Reading a session's conversation from the client's local chat store (#35).
# The primary export path is the file Freebuff already wrote: no TUI, no
# network call and no gh. The store is
# <config>/projects/<name>/chats/<ISO8601>/chat-messages.json, with chat-meta
# beside it for the newest-chat pick. Parsing JSON in bash is not reasonable,
# so the renderer is python3; it is optional like gui --serve, and the rest of
# the CLI never notices it is missing.
#
# The vendor format is undocumented, so `export --doctor` answers whether the
# store still has the shape read here (#38): an upgrade that renames a file
# must read as `layout=changed` with the expectation named, never as an empty
# transcript with exit 0. The probe is bash and awk only, because it has to
# answer on the machine where python3 is missing.
chat_store_dir() {
    printf '%s/projects' "$(freebuff_config_dir)"
}

chat_project_dir() {
    # chat_project_dir NAME -> the client's project directory. The client names
    # it basename(cwd), and a worktree name is unique, so the name is not
    # re-derived from git here.
    printf '%s/%s' "$(chat_store_dir)" "$(basename -- "$ROOT/.worktrees/$1")"
}

chat_chats_dir() {
    printf '%s/chats' "$(chat_project_dir "$1")"
}

chat_known() {
    # chat_known NAME -> 0 when the name is one of this repository's
    # worktrees, which is what `list` enumerates. A name the tool never made is
    # not an export target even if a stray project directory shares it.
    [ -d "$ROOT/.worktrees/${1:-}" ]
}

chat_meta_mtime() {
    # chat_meta_mtime CHATDIR -> chat-meta.json's messagesMtimeMs, empty when
    # the file or the key is missing. It is one number on one line, so sed is
    # enough; a missing value falls back to the directory name.
    sed -n 's/.*"messagesMtimeMs"[[:space:]]*:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' \
        "${1-}/chat-meta.json" 2>/dev/null | head -n 1 || true
}

chat_latest() {
    # chat_latest CHATSDIR -> the newest chat's directory name. Newest is the
    # largest messagesMtimeMs; chats without one sort last and fall back to the
    # name, which is the ISO8601 timestamp.
    local chats=$1 d name mtime latest=''
    while IFS=$'\t' read -r mtime name; do
        latest=$name
    done <<<"$(for d in "$chats"/*/; do
        [ -d "$d" ] || continue
        [ -f "$d/chat-messages.json" ] || continue
        name=$(basename -- "$d")
        mtime=$(chat_meta_mtime "$d")
        printf '%s\t%s\n' "${mtime:-0}" "$name"
    done | sort -t$'\t' -k1,1n -k2,2r)"
    printf '%s' "$latest"
}

chat_message_count() {
    # chat_message_count CHATDIR -> the count in chat-meta.json, or - when
    # there is none. --raw needs a count without parsing the file it copies.
    local n
    n=$(sed -n 's/.*"messageCount"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' \
        "${1-}/chat-meta.json" 2>/dev/null | head -n 1 || true)
    printf '%s' "${n:--}"
}

chat_json_shape() {
    # chat_json_shape FILE -> list, wrapped, invalid or missing. The vendor
    # writes a top-level array; the renderer also accepts {"messages": [...]},
    # which an older build wrote, so the probe names that shape instead of
    # calling it a change. First and last non-space byte plus that one key, so
    # no python3 is needed and a half-written file reads as invalid; the
    # renderer, not the probe, is what retries a file mid-write.
    local file=$1
    [ -f "$file" ] || {
        printf 'missing'
        return 0
    }
    awk '
        { text = text $0 }
        END {
            sub(/^[[:space:]]+/, "", text)
            sub(/[[:space:]]+$/, "", text)
            if (text ~ /^\[.*\]$/) { print "list"; exit }
            if (text ~ /^\{.*\}$/ && text ~ /"messages"[[:space:]]*:/) {
                print "wrapped"
                exit
            }
            print "invalid"
        }
    ' "$file"
}

chat_meta_state() {
    # chat_meta_state CHATDIR -> ok, missing or bad. The vendor writes an
    # object with messageCount, firstPrompt, messagesSize and messagesMtimeMs;
    # the two numbers are what export reads, so those keys are what `ok`
    # means. A meta that does not parse falls back for export (the directory
    # name wins), which is why doctor reports it without failing the store.
    local dir=$1
    [ -f "$dir/chat-meta.json" ] || {
        printf 'missing'
        return 0
    }
    awk '
        { text = text $0 }
        END {
            sub(/^[[:space:]]+/, "", text)
            sub(/[[:space:]]+$/, "", text)
            if (text !~ /^\{.*\}$/) { print "bad"; exit }
            if (text !~ /"messagesMtimeMs"[[:space:]]*:/ ||
                text !~ /"messageCount"[[:space:]]*:/) { print "bad"; exit }
            print "ok"
        }
    ' "$dir/chat-meta.json"
}

export_doctor() {
    # export_doctor [NAME] -> the store probe (#38). Three answers, three exit
    # codes, so a store that moved is never reported as a chat that is empty:
    # 0 the store matches, 5 the store or the chat layout is missing, 7 the
    # layout is there and does not match. NAME is optional and picks the
    # project; the probe never refuses a name whose worktree is gone, since
    # that is one of the things it is asked to explain.
    local name=${1-} config projects dir chats d shape meta count=0
    local chat_n=0 ok_n=0 layout=ok rows=''
    config=$(freebuff_config_dir)
    projects=$(chat_store_dir)
    printf 'config_root=%s\n' "$config"
    printf 'projects_dir=%s\n' "$projects"
    if [ ! -d "$projects" ]; then
        printf 'store=missing layout=missing expected=projects/<name>/chats/<timestamp>/chat-messages.json\n'
        return 5
    fi
    for d in "$projects"/*/; do
        [ -d "$d" ] && count=$((count + 1))
    done
    printf 'store=ok projects=%s\n' "${count:-0}"
    if [ -z "$name" ]; then
        printf 'layout=unknown reason=no-name\n'
        return 0
    fi
    dir=$(chat_project_dir "$name")
    printf 'project=%s\n' "$name"
    if [ -d "$ROOT/.worktrees/$name" ]; then
        printf 'worktree=yes\n'
    else
        printf 'worktree=no\n'
    fi
    printf 'project_dir=%s\n' "$dir"
    chats=$(chat_chats_dir "$name")
    if [ ! -d "$chats" ]; then
        printf 'chats_dir=%s layout=missing expected=chats/<timestamp>/chat-messages.json\n' "$chats"
        return 5
    fi
    printf 'chats_dir=%s\n' "$chats"
    for d in "$chats"/*/; do
        [ -d "$d" ] || continue
        chat_n=$((chat_n + 1))
        shape=$(chat_json_shape "$d/chat-messages.json")
        meta=$(chat_meta_state "$d")
        count=$(chat_message_count "$d")
        rows+="$(printf 'chat=%s messages=%s meta=%s count=%s' \
            "$(basename -- "$d")" "$shape" "$meta" "$count")"$'\n'
        case $shape in
            list|wrapped) ok_n=$((ok_n + 1)) ;;
            *) layout=changed ;;
        esac
        [ "$meta" != bad ] || layout=changed
    done
    if [ "$chat_n" -eq 0 ]; then
        printf 'chats=0 layout=missing expected=chats/<timestamp>/chat-messages.json\n'
        return 5
    fi
    printf 'chats=%s ok=%s\n' "$chat_n" "$ok_n"
    printf '%s' "$rows"
    printf 'layout=%s expected=list-of-messages\n' "$layout"
    [ "$layout" = ok ] || return 7
    return 0
}

export_fail() {
    # export_fail CODE MESSAGE -> the exit codes the issue documents, one
    # meaning each, so a script can tell a missing chat from a missing store.
    printf 'spawn-freebuff-agent: %s\n' "$2" >&2
    exit "$1"
}

export_raw() {
    # export_raw NAME FILE OUT -> copy the vendor's chat-messages.json
    # untouched. No python3 is needed because nothing is parsed, which is the
    # point of --raw: the caller gets the exact bytes the client wrote.
    local name=$1 file=$2 out=$3 dir bytes count
    dir=$(dirname -- "$file")
    bytes=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
    is_num "${bytes:-}" || bytes=0
    count=$(chat_message_count "$dir")
    if [ -n "$out" ]; then
        (umask 077 && cat -- "$file" >"$out") ||
            die "export: cannot write $out"
        chmod 600 "$out" 2>/dev/null || true
        printf 'path=%s messages=%s bytes=%s chat=%s\n' \
            "$out" "$count" "$bytes" "$name"
    else
        cat -- "$file" || die "export: cannot read $file"
        printf 'path=stdout messages=%s bytes=%s chat=%s\n' \
            "$count" "$bytes" "$name" >&2
    fi
}

export_from_record() {
    # export_from_record NAME STRIP OUT -> render the cast `start --record`
    # piped from the pane (#36). The vendor's store is authoritative but it
    # belongs to the vendor: it can be pruned, renamed or absent on another
    # Freebuff build, while the bytes we recorded ourselves are ours. The raw
    # cast is never rewritten, so stripping is a rendering concern, not a
    # storage one; WITHOUT strip every redraw frame keeps its own line, and
    # with it a carriage return replaces its line and a repeated frame prints
    # once. The marker a --record-max-bytes cap writes comes through as the
    # transcript's `# truncated at N bytes` line.
    local name=${1-} strip=${2:-0} out=${3-} wt file text bytes lines end=0
    wt="$ROOT/.worktrees/$name"
    file=$(record_cast_file "$wt" 2>/dev/null || true)
    [ -n "$file" ] ||
        export_fail 3 "export: no recording for $name at $wt/$RECORD_FILE (start it with --record)"
    # The whole cast is the range, so the upper bound is the last event's own
    # time: a zero would cut every event but the first, and the bound is a
    # decimal, which is not what is_num counts.
    record_cast_meta "$file" || true
    end=${CAST_END:-0}
    text=$(record_cast_transcript "$file" 0 "$end" "$strip")
    if [ -z "$text" ]; then
        export_fail 3 "export: the recording for $name holds no output yet"
    fi
    bytes=$(printf '%s\n' "$text" | wc -c | tr -d ' ' || true)
    is_num "$bytes" || bytes=0
    lines=$(printf '%s\n' "$text" | wc -l | tr -d ' ' || true)
    is_num "$lines" || lines=0
    if [ -n "$out" ]; then
        (umask 077 && printf '%s\n' "$text" >"$out") ||
            die "export: cannot write $out"
        chmod 600 "$out" 2>/dev/null || true
    else
        printf '%s\n' "$text" || die 'export: cannot write the transcript'
    fi
    printf 'path=%s lines=%s bytes=%s cast=%s name=%s strip=%s\n' \
        "${out:-stdout}" "$lines" "$bytes" "$(basename -- "$file")" "$name" \
        "$([ "$strip" = 1 ] && printf yes || printf no)" >&2
    return 0
}

export_scrollback() {
    # export_scrollback NAME STRIP LINES FORMAT OUT -> the transcript tmux
    # still holds (#37). This is the last resort: a session that ended before
    # any record existed, or a Freebuff build whose store layout differs,
    # leaves only its pane, and the pane lives inside the tmux server drawing
    # it. capture-pane returns the screen and as much history as the pane kept,
    # so no store is read and nothing is invented: the header names the source,
    # the loss and the history-limit, and a request for more lines than the
    # pane can hold says so on stderr instead of returning a short transcript
    # quietly. The bytes go through redraw_engine, the same stripper
    # record_cast_transcript uses (#36), so a TUI redraw collapses the same way
    # in both readers. No python3.
    local name=${1-} strip=${2:-0} lines=${3-} format=${4:-md} out=${5-}
    local tmux session start='-' limit requested='' trunc=0
    local pane text doc bytes count note_source note_lossy note_raise note_redraw
    local note_note
    session="fb-$name"
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] ||
        export_fail 3 "export: tmux not found; --scrollback reads the pane only a live tmux can capture"
    # A stopped session has no pane: tmux destroyed it with the session, so
    # there is nothing to capture and the error says that instead of leaving
    # an empty file behind.
    "$tmux" has-session -t "$session" 2>/dev/null ||
        export_fail 3 "export: $name is not running (no tmux session $session): a stopped session has no pane to capture"
    # tmux's own default is 2000 lines per pane, and a tmux that cannot answer
    # still exports; only the figure in the warning is that default then.
    limit=$("$tmux" show-options -gv history-limit 2>/dev/null | head -n 1 || true)
    is_num "$limit" || limit=2000
    if [ -n "$lines" ]; then
        start="-$lines"
        requested=$lines
        if [ "$lines" -gt "$limit" ]; then
            trunc=$((lines - limit))
            printf 'export: --lines %s is more than history-limit %s: tmux keeps only the last %s lines of a pane, so the transcript is %s lines short\n' \
                "$lines" "$limit" "$limit" "$trunc" >&2
            printf 'export: raise it with: tmux set-option -g history-limit %s, then start a new session (a pane keeps the size it started with)\n' \
                "$lines" >&2
        fi
    fi
    # `-S -` is the start of the history, which is every line the pane kept
    # without asking for a count that could be larger than the pane holds.
    pane=$("$tmux" capture-pane -p -t "$session" -S "$start" 2>/dev/null || true)
    [ -n "$pane" ] ||
        export_fail 3 "export: the pane of $name is empty: there is no scrollback to write"
    text=$(printf '%s\n' "$pane" | awk -v strip="$strip" "$(redraw_engine)"'
        {
            for (i = 1; i <= length($0); i++) feed(substr($0, i, 1))
            feed("\n")
        }
        END { emit(buf) }
    ' 2>/dev/null || true)
    [ -n "$text" ] ||
        export_fail 3 "export: the pane of $name holds no readable lines: there is no scrollback to write"

    note_source="Source: tmux capture-pane, the pane's own scrollback. The chat store was not used."
    note_lossy="Lossy: TUI redraws repeat lines, and anything scrolled past history-limit ($limit lines) is gone."
    note_raise="Raise it with: tmux set-option -g history-limit N, before the session starts."
    if [ "$strip" = 1 ]; then
        note_redraw="Redraws are collapsed: a carriage return replaced its line and a repeated frame printed once."
    else
        note_redraw="Every redraw frame keeps its own line; --strip collapses them."
    fi
    note_note="pane scrollback from tmux capture-pane; the chat store was not used; lossy: TUI redraws repeat lines and anything scrolled past history-limit ($limit lines) is gone"

    if [ "$format" = json ]; then
        doc=$(printf '{\n  "source": "scrollback",\n  "session": %s,\n  "store": "unused",\n  "lossy": true,\n  "pane": %s,\n  "history_limit": %s,\n  "requested_lines": %s,\n  "truncated": %s,\n  "strip": %s,\n  "note": %s,\n  "text": %s\n}' \
            "$(json_str "$name")" "$(json_str "$session")" "$limit" \
            "$(json_nullable_num "$requested")" \
            "$([ "$trunc" -gt 0 ] && printf true || printf false)" \
            "$([ "$strip" = 1 ] && printf true || printf false)" \
            "$(json_str "$note_note")" "$(json_str "$text")")
    elif [ "$format" = txt ]; then
        doc=$(printf '# Transcript %s from pane scrollback\n# %s\n# %s\n# %s\n# %s\n\n%s' \
            "$name" "$note_source" "$note_lossy" "$note_raise" "$note_redraw" "$text")
    else
        doc=$(printf '# Transcript %s from pane scrollback\n\n> %s\n> %s\n> %s\n> %s\n\n%s' \
            "$name" "$note_source" "$note_lossy" "$note_raise" "$note_redraw" "$text")
    fi
    bytes=$(printf '%s\n' "$doc" | wc -c | tr -d ' ' || true)
    is_num "$bytes" || bytes=0
    count=$(printf '%s\n' "$doc" | wc -l | tr -d ' ' || true)
    is_num "$count" || count=0
    if [ -n "$out" ]; then
        (umask 077 && printf '%s\n' "$doc" >"$out") ||
            die "export: cannot write $out"
        chmod 600 "$out" 2>/dev/null || true
    else
        printf '%s\n' "$doc" || die 'export: cannot write the transcript'
    fi
    printf 'path=%s lines=%s bytes=%s pane=%s name=%s strip=%s history_limit=%s%s\n' \
        "${out:-stdout}" "$count" "$bytes" "$session" "$name" \
        "$([ "$strip" = 1 ] && printf yes || printf no)" "$limit" \
        "$([ "$trunc" -gt 0 ] && printf ' truncated=%s' "$trunc")" >&2
    return 0
}

export_chat() {
    local name='' chat='' latest=0 all=0 format=md format_set=0 out='' raw=0
    local from_record=0 scrollback=0 strip=0 lines='' doctor=0
    local tool_lines=40 projects chats d n attempt rc=0 partial=''
    local -a chat_names=() py_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --chat)
                [ $# -ge 2 ] && [ -n "$2" ] || die 'export: --chat needs a timestamp'
                chat=$2
                shift 2
                ;;
            --latest) latest=1; shift ;;
            --all) all=1; shift ;;
            --format)
                [ $# -ge 2 ] && [ -n "$2" ] || die 'export: --format needs a value'
                format=$2
                format_set=1
                shift 2
                ;;
            --out)
                [ $# -ge 2 ] && [ -n "$2" ] || die 'export: --out needs a file'
                out=$2
                shift 2
                ;;
            --raw) raw=1; shift ;;
            --from-record) from_record=1; shift ;;
            --scrollback) scrollback=1; shift ;;
            --lines)
                [ $# -ge 2 ] && [ -n "$2" ] || die 'export: --lines needs a number'
                lines=$2
                shift 2
                ;;
            --strip) strip=1; shift ;;
            --doctor) doctor=1; shift ;;
            --tool-output-lines)
                [ $# -ge 2 ] && [ -n "$2" ] || die 'export: --tool-output-lines needs a number'
                tool_lines=$2
                shift 2
                ;;
            -h|--help) usage_for export; exit 0 ;;
            -*) die "export: unknown option: $1" ;;
            *)
                [ -z "$name" ] || die 'export: one NAME'
                name=$1
                shift
                ;;
        esac
    done

    if [ -n "$name" ]; then
        valid_name "$name" || die 'export: invalid name'
    elif [ "$doctor" != 1 ]; then
        die 'export: NAME is required'
    fi
    is_num "$tool_lines" || die 'export: --tool-output-lines must be a number'
    if [ -n "$lines" ] && { ! is_num "$lines" || [ "$lines" -le 0 ]; }; then
        die 'export: --lines must be a positive number'
    fi
    case "$format" in
        md|json|txt) ;;
        *) die 'export: --format must be md, json or txt' ;;
    esac
    if [ "$raw" = 1 ] && [ "$format_set" = 1 ] && [ "$format" != json ]; then
        die 'export: --raw cannot be combined with --format md or txt'
    fi
    if [ "$all" = 1 ] && { [ -n "$chat" ] || [ "$latest" = 1 ]; }; then
        die 'export: --all cannot be combined with --chat or --latest'
    fi
    if [ -n "$chat" ] && [ "$latest" = 1 ]; then
        die 'export: --chat cannot be combined with --latest'
    fi
    if [ "$raw" = 1 ] && [ "$all" = 1 ]; then
        die 'export: --raw cannot be combined with --all'
    fi
    if [ "$strip" = 1 ] && [ "$from_record" = 0 ] && [ "$scrollback" = 0 ]; then
        die 'export: --strip needs --from-record or --scrollback'
    fi
    if [ -n "$lines" ] && [ "$scrollback" = 0 ]; then
        die 'export: --lines needs --scrollback'
    fi
    if [ "$from_record" = 1 ] &&
        { [ -n "$chat" ] || [ "$latest" = 1 ] || [ "$all" = 1 ] ||
            [ "$raw" = 1 ] || [ "$format_set" = 1 ]; }; then
        die 'export: --from-record cannot be combined with --chat, --latest, --all, --raw or --format'
    fi
    if [ "$doctor" = 1 ] &&
        { [ -n "$chat" ] || [ "$latest" = 1 ] || [ "$all" = 1 ] ||
            [ "$raw" = 1 ] || [ "$format_set" = 1 ] || [ -n "$out" ] ||
            [ "$from_record" = 1 ] || [ "$scrollback" = 1 ]; }; then
        die 'export: --doctor cannot be combined with --chat, --latest, --all, --raw, --format, --out, --from-record or --scrollback'
    fi

    if [ "$doctor" = 1 ]; then
        export_doctor "$name" || return $?
        return 0
    fi

    if [ "$scrollback" = 1 ] &&
        { [ -n "$chat" ] || [ "$latest" = 1 ] || [ "$all" = 1 ] ||
            [ "$raw" = 1 ] || [ "$from_record" = 1 ]; }; then
        die 'export: --scrollback cannot be combined with --chat, --latest, --all, --raw or --from-record'
    fi

    chat_known "$name" ||
        export_fail 4 "export: unknown session: $name (no worktree at $ROOT/.worktrees/$name)"

    # The pane and the recording are read before the store is looked for, so a
    # machine with no vendor store at all still exports a live or a recorded
    # session.
    if [ "$scrollback" = 1 ]; then
        export_scrollback "$name" "$strip" "$lines" "$format" "$out"
        return 0
    fi
    if [ "$from_record" = 1 ]; then
        export_from_record "$name" "$strip" "$out"
        return 0
    fi

    projects=$(chat_store_dir)
    [ -d "$projects" ] ||
        export_fail 5 "export: no chat store at $projects (expected projects/<name>/chats/<timestamp>)"
    chats=$(chat_chats_dir "$name")
    [ -d "$chats" ] ||
        export_fail 5 "export: no chat layout at $chats (expected chat-messages.json per chat)"

    if [ -n "$chat" ]; then
        case "$chat" in
            */*|.*|'') die "export: invalid chat: $chat" ;;
        esac
        d="$chats/$chat"
        [ -d "$d" ] ||
            export_fail 3 "export: no chat $chat for $name at $d"
        [ -f "$d/chat-messages.json" ] ||
            export_fail 5 "export: chat layout missing $d/chat-messages.json"
        chat_names=("$chat")
    else
        local -a dirs=()
        for d in "$chats"/*/; do
            [ -d "$d" ] || continue
            dirs+=("$(basename -- "$d")")
        done
        if [ "$all" = 1 ]; then
            for n in ${dirs[@]+"${dirs[@]}"}; do
                [ -f "$chats/$n/chat-messages.json" ] || continue
                chat_names+=("$n")
            done
        else
            n=$(chat_latest "$chats")
            if [ -n "$n" ]; then
                chat_names=("$n")
            fi
        fi
        if [ ${#chat_names[@]} -eq 0 ]; then
            if [ ${#dirs[@]} -gt 0 ]; then
                export_fail 5 "export: chat layout missing under $chats (expected chat-messages.json)"
            fi
            export_fail 3 "export: no chat for $name at $chats"
        fi
    fi

    if [ "$raw" = 1 ]; then
        export_raw "$name" "$chats/${chat_names[0]}/chat-messages.json" "$out"
        return 0
    fi

    command -v python3 >/dev/null 2>&1 ||
        die 'export: python3 is required to read the chat store'

    py_args=(--format "$format" --tool-output-lines "$tool_lines")
    [ -n "$out" ] && py_args+=(--out "$out")
    [ "$all" = 1 ] && py_args+=(--all)
    for n in "${chat_names[@]}"; do
        py_args+=(--chat "$n" --file "$chats/$n/chat-messages.json")
    done

    # A chat the agent is still writing can be read mid-write. Read once, and
    # on a parse failure retry briefly; a file that never parses is reported
    # as state=partial and leaves no half-written document behind.
    for attempt in 1 2 3 4 5; do
        rc=0
        python3 - "${py_args[@]}" <<'PY' || rc=$?
import json
import os
import sys


def usage_error(message):
    print('export: ' + message, file=sys.stderr)
    sys.exit(2)


def parse_args(argv):
    opts = {
        'format': 'md',
        'tool_output_lines': 40,
        'out': None,
        'all': False,
        'chats': [],
    }
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ('--format', '--tool-output-lines', '--out', '--chat', '--file'):
            if i + 1 >= len(argv):
                usage_error(arg + ' needs a value')
            value = argv[i + 1]
            if arg == '--format':
                opts['format'] = value
            elif arg == '--tool-output-lines':
                try:
                    opts['tool_output_lines'] = int(value)
                except ValueError:
                    usage_error('--tool-output-lines must be a number')
            elif arg == '--out':
                opts['out'] = value
            elif arg == '--chat':
                opts['chats'].append([value, None])
            else:
                if not opts['chats'] or opts['chats'][-1][1] is not None:
                    usage_error('--file without --chat')
                opts['chats'][-1][1] = value
            i += 2
            continue
        if arg == '--all':
            opts['all'] = True
            i += 1
            continue
        usage_error('unexpected argument: ' + arg)
    if not opts['chats'] or any(path is None for _, path in opts['chats']):
        usage_error('no chat file')
    return opts


def read_json(path):
    # One read of the file this attempt renders: the caller retries a parse
    # failure rather than merging two reads of a file that is still changing.
    with open(path, 'rb') as handle:
        raw = handle.read()
    return raw, json.loads(raw.decode('utf-8'))


def normalise_block(block):
    if not isinstance(block, dict):
        return {'type': 'json', 'value': block}
    kind = block.get('type')
    if kind == 'text':
        content = block.get('content')
        return {'type': 'text', 'text': content if isinstance(content, str) else ''}
    if kind == 'tool':
        name = block.get('toolName')
        if not isinstance(name, str) or not name:
            name = block.get('toolCallId') or 'tool'
        return {
            'type': 'tool',
            'name': name,
            'input': block.get('input'),
            'output': block.get('output'),
        }
    if kind == 'mode-divider':
        return {'type': 'mode-divider', 'mode': block.get('mode')}
    # ask-user and any later vendor block: kept whole rather than dropped.
    return {'type': 'json', 'value': block}


ROLES = {'user': 'user', 'ai': 'assistant', 'assistant': 'assistant', 'error': 'error'}


def normalise_message(message):
    if not isinstance(message, dict):
        return {
            'role': 'unknown',
            'variant': None,
            'timestamp': None,
            'content': '',
            'blocks': [{'type': 'json', 'value': message}],
        }
    variant = message.get('variant')
    role = ROLES.get(variant, 'unknown')
    content = message.get('content')
    if not isinstance(content, str):
        content = '' if content is None else str(content)
    blocks = []
    raw_blocks = message.get('blocks')
    if isinstance(raw_blocks, list):
        blocks = [normalise_block(block) for block in raw_blocks]
    if not blocks and content:
        blocks = [{'type': 'text', 'text': content}]
    out = {
        'role': role,
        'variant': variant,
        'timestamp': message.get('timestamp'),
        'content': content,
        'blocks': blocks,
    }
    if role == 'unknown':
        # An unknown variant is preserved whole, so a newer vendor shape is
        # visible to the caller instead of silently becoming empty prose.
        out['raw'] = message
    return out


def normalise_document(document):
    if isinstance(document, list):
        messages = document
    elif isinstance(document, dict) and isinstance(document.get('messages'), list):
        messages = document['messages']
    else:
        raise ValueError('not a message array')
    return [normalise_message(message) for message in messages]


def tool_output(output, limit):
    if output is None:
        return None, 0
    if not isinstance(output, str):
        output = json.dumps(output, ensure_ascii=False, indent=2)
    lines = output.splitlines()
    if len(lines) <= limit:
        return output, 0
    return '\n'.join(lines[:limit]), len(lines) - limit


def md_block(block, limit):
    kind = block.get('type')
    if kind == 'text':
        text = block.get('text') or ''
        return text + '\n' if text else ''
    if kind == 'mode-divider':
        return '*mode: %s*\n' % (block.get('mode') or '?')
    if kind == 'tool':
        out = '**tool `%s`**\n\n```json\n%s\n```\n' % (
            block.get('name'),
            json.dumps(block.get('input'), ensure_ascii=False, indent=2),
        )
        body, more = tool_output(block.get('output'), limit)
        if body is not None:
            if more:
                body += ('\n' if body else '') + '… (%d more lines)' % more
            out += '\n```text\n%s\n```\n' % body
        return out
    return '```json\n%s\n```\n' % json.dumps(
        block.get('value'), ensure_ascii=False, indent=2
    )


def render_md(messages, limit):
    parts = []
    for message in messages:
        role = message.get('role') or 'unknown'
        stamp = message.get('timestamp') or '-'
        parts.append('\n## %s · %s\n\n' % (role, stamp))
        for block in message.get('blocks') or []:
            parts.append(md_block(block, limit))
        if role == 'unknown':
            parts.append('\n```json\n%s\n```\n' % json.dumps(
                message.get('raw'), ensure_ascii=False, indent=2
            ))
    return ''.join(parts)


def txt_block(block, limit):
    kind = block.get('type')
    if kind == 'text':
        return (block.get('text') or '') + '\n'
    if kind == 'mode-divider':
        return 'mode: %s\n' % (block.get('mode') or '?')
    if kind == 'tool':
        out = 'tool: %s\n' % block.get('name')
        out += 'input: %s\n' % json.dumps(
            block.get('input'), ensure_ascii=False
        )
        body, more = tool_output(block.get('output'), limit)
        if body is not None:
            if more:
                body += ('\n' if body else '') + '… (%d more lines)' % more
            out += 'output:\n%s\n' % body
        return out
    return 'unknown block: %s\n' % json.dumps(
        block.get('value'), ensure_ascii=False
    )


def render_txt(messages, limit):
    parts = []
    for message in messages:
        role = message.get('role') or 'unknown'
        stamp = message.get('timestamp') or '-'
        parts.append('\n[%s] %s\n' % (stamp, role))
        for block in message.get('blocks') or []:
            parts.append(txt_block(block, limit))
        if role == 'unknown':
            parts.append('raw: %s\n' % json.dumps(
                message.get('raw'), ensure_ascii=False
            ))
    return ''.join(parts)


def render_chat(name, messages, fmt, limit):
    if fmt == 'md':
        return '# Conversation %s\n' % name + render_md(messages, limit)
    if fmt == 'txt':
        return '# %s\n' % name + render_txt(messages, limit)
    return json.dumps(messages, ensure_ascii=False, indent=2) + '\n'


def write_atomically(path, data):
    directory = os.path.dirname(os.path.abspath(path)) or '.'
    tmp = os.path.join(directory, '.%s.tmp.%d' % (os.path.basename(path), os.getpid()))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, 'wb') as handle:
            handle.write(data)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main():
    opts = parse_args(sys.argv[1:])
    chats = []
    for name, path in opts['chats']:
        try:
            _, document = read_json(path)
            messages = normalise_document(document)
        except (OSError, ValueError, UnicodeDecodeError):
            # The caller retries this exit; it must not see a partial document.
            return 6
        chats.append((name, messages))

    fmt = opts['format']
    limit = opts['tool_output_lines']
    out = opts['out']
    rendered = []
    for name, messages in chats:
        rendered.append(render_chat(name, messages, fmt, limit))

    if fmt == 'json' and (opts['all'] or len(chats) > 1):
        body = json.dumps(
            [{'chat': name, 'messages': messages} for name, messages in chats],
            ensure_ascii=False,
            indent=2,
        ) + '\n'
    else:
        body = ''.join(rendered)
    data = body.encode('utf-8')

    if out is not None:
        try:
            write_atomically(out, data)
        except OSError as exc:
            print('export: cannot write %s: %s' % (out, exc), file=sys.stderr)
            return 1
    else:
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()

    stream = sys.stdout if out is not None else sys.stderr
    target = out if out is not None else 'stdout'
    for index, (name, messages) in enumerate(chats):
        print(
            'path=%s messages=%d bytes=%d chat=%s'
            % (target, len(messages), len(rendered[index].encode('utf-8')), name),
            file=stream,
        )
    if opts['all'] or len(chats) > 1:
        print('path=%s bytes=%d chats=%d' % (target, len(data), len(chats)), file=stream)
    return 0


sys.exit(main())
PY
        [ "$rc" -eq 6 ] || break
        [ "$attempt" -lt 5 ] || break
        sleep 0.2
    done
    if [ "$rc" -eq 6 ]; then
        for n in "${chat_names[@]}"; do
            partial+="${partial:+,}${n}"
        done
        printf 'state=partial chat=%s path=%s messages=0\n' \
            "$partial" "${out:-stdout}" >&2
        return 6
    fi
    if [ "$rc" -ne 0 ]; then
        die "export: renderer failed (exit $rc)"
    fi
    return 0
}
