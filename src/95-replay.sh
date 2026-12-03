# ---- replay: the cast index and its seek ---- #
# `recordings` lists every worktree with a session cast (#180), and `replay`
# enters the cast at the supervisor event that matters (#181). Both read only
# files the tool already wrote: `.supervisor.log` timestamps are aligned with
# the cast header's `timestamp`, so the index cannot disagree with `status`.
# One row set answers both: the index reads it newest first, and `--prune`
# walks the same casts oldest first by modification time (#182).
record_cast_file() {
    # record_cast_file WORKTREE -> the cast's path, bare or gzipped. The
    # sidecar names the file start opened, but `stop` renames it, so the
    # worktree itself is the final answer.
    local wt=${1-} file=''
    [ -n "$wt" ] && [ -d "$wt" ] || return 1
    # The gzip is what `stop` left, and the sidecar may still name the bare
    # file it replaced. Check it first so replay and status pick one file.
    if [ -f "$wt/$RECORD_FILE.gz" ]; then
        printf '%s' "$wt/$RECORD_FILE.gz"
        return 0
    fi
    [ -f "$wt/$RECORD_STATE" ] || [ -f "$wt/$RECORD_FILE" ] || return 1
    file=$(sed -n 's/^file=//p' "$wt/$RECORD_STATE" 2>/dev/null |
        head -n 1 || true)
    case "$file" in
        ''|-) ;;
        *) [ -f "$wt/$file" ] && { printf '%s' "$wt/$file"; return 0; } ;;
    esac
    if [ -f "$wt/$RECORD_FILE" ]; then
        printf '%s' "$wt/$RECORD_FILE"
    else
        return 1
    fi
}

record_cast_meta() {
    # record_cast_meta FILE -> CAST_START, CAST_END, CAST_END_SEC,
    # CAST_EVENTS and CAST_BYTES. CAST_START is the header's epoch, empty
    # when the header has none. CAST_END is the last event's time as
    # seconds.milliseconds and CAST_END_SEC the same in whole seconds, so a
    # seek compares against the cast's own clock rather than a sidecar.
    local file=${1-} header meta
    CAST_START=''
    CAST_END='0.000'
    CAST_END_SEC=0
    CAST_EVENTS=0
    CAST_BYTES=''
    [ -n "$file" ] && [ -f "$file" ] || return 1
    record_cast_read "$file" >/dev/null 2>&1 || return 1
    # The size of the whole cast, every rotated part included, so the row's
    # bytes are the disk the turn took and not the first part's share (#538).
    CAST_BYTES=$(record_cast_bytes "$file")
    is_num "$CAST_BYTES" || CAST_BYTES=''
    header=$(record_cast_read "$file" 2>/dev/null | head -n 1 || true)
    if [ -n "$header" ]; then
        CAST_START=$(printf '%s' "$header" | sed -n \
            's/.*"timestamp"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' |
            head -n 1 || true)
    fi
    is_num "$CAST_START" || CAST_START=''
    meta=$(record_cast_read "$file" 2>/dev/null | awk '
        /^\[/ {
            t = $0
            sub(/^\[/, "", t)
            sub(/,.*/, "", t)
            if (t !~ /^[0-9]+(\.[0-9]+)?$/) next
            v = t + 0
            n++
            if (n == 1 || v > max) max = v
        }
        END {
            if (n == 0) { print "0.000 0"; exit }
            printf "%.3f %d\n", max, n
        }' 2>/dev/null || true)
    read -r CAST_END CAST_EVENTS <<<"$meta" || true
    CAST_END=${CAST_END:-0.000}
    is_num "$CAST_EVENTS" || CAST_EVENTS=0
    CAST_END_SEC=$(awk -v v="$CAST_END" 'BEGIN { printf "%d", v }')
    is_num "$CAST_END_SEC" || CAST_END_SEC=0
    return 0
}

record_event_stamp() {
    # record_event_stamp LINE -> the epoch on one .supervisor.log line, empty
    # when the line is not one the tool timestamped. The stop header is
    # `=== <stamp> stop ...`, so its second token is the stamp.
    local line=${1-} first stamp
    [ -n "$line" ] || return 1
    first=${line%% *}
    case "$first" in
        ===)
            stamp=${line#* }
            stamp=${stamp%% *}
            ;;
        *) stamp=$first ;;
    esac
    hour_epoch "$stamp"
}

record_event_matches() {
    # record_event_matches LINE WANT -> 0 when every word of WANT appears as
    # a whole token in LINE. The boundary is a space, so `sent=yes` misses
    # `resent=yes`, and `stop reason=done` names a stop header whose fields
    # sit apart.
    local line=${1-} want=${2-} word
    [ -n "$want" ] || return 1
    for word in $want; do
        case " $line " in
            *" $word "*) ;;
            *) return 1 ;;
        esac
    done
    return 0
}

record_seek_event() {
    # record_seek_event WORKTREE FILE WANT -> SEEK_AT, SEEK_LINE and
    # SEEK_SKEW. SEEK_AT is the last .supervisor.log line carrying WANT,
    # as seconds after the cast header; SEEK_LINE is that whole line. A cast
    # with no such event leaves both empty. SEEK_SKEW is the absolute
    # disagreement between the header and the `record=started` line when it
    # is over a minute, empty otherwise.
    local wt=${1-} file=${2-} want=${3-} log line stamp offset started_epoch='' skew
    SEEK_AT=''
    SEEK_LINE=''
    SEEK_SKEW=''
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    [ -n "$file" ] && [ -f "$file" ] || return 0
    log="$wt/.supervisor.log"
    [ -f "$log" ] || return 0
    record_cast_meta "$file"
    if ! is_num "$CAST_START"; then
        # A vendor asciicast may omit the optional header timestamp; the
        # sidecar start wrote is the same clock the log is aligned with.
        CAST_START=$(sed -n 's/^started_at=//p' "$wt/$RECORD_STATE" 2>/dev/null |
            head -n 1 || true)
    fi
    is_num "$CAST_START" || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        # A captured pane is text, not an event: it may quote any token.
        case "$line" in
            *' pane| '*) continue ;;
        esac
        stamp=$(record_event_stamp "$line" 2>/dev/null || true)
        is_num "$stamp" || continue
        if [ -z "$started_epoch" ] &&
            record_event_matches "$line" 'record=started'; then
            started_epoch=$stamp
        fi
        offset=$((stamp - CAST_START))
        [ "$offset" -ge 0 ] || continue
        [ "$offset" -le "$CAST_END_SEC" ] || continue
        record_event_matches "$line" "$want" || continue
        SEEK_AT=$(record_time "$((offset * 1000000000))")
        SEEK_LINE=$line
    done <"$log"
    if [ -n "$started_epoch" ]; then
        skew=$((started_epoch - CAST_START))
        [ "$skew" -ge 0 ] || skew=$((-skew))
        [ "$skew" -gt 60 ] && SEEK_SKEW=$skew
    fi
    return 0
}

redraw_engine() {
    # redraw_engine -> the awk functions that turn terminal bytes into lines:
    # an escape sequence is dropped, a carriage return redraws the current
    # line, a repeated line prints once and every line is trimmed. One stripper
    # for both readers (#36, #37): record_cast_transcript hands it the bytes a
    # cast recorded, and `export --scrollback` hands it a captured pane, so a
    # TUI redraw collapses the same way in both. `strip` is the caller's awk
    # -v; this text holds no policy of its own.
    cat <<'AWK'
function hex(h,   i, n, d) {
    n = 0
    h = tolower(h)
    for (i = 1; i <= length(h); i++) {
        d = index("0123456789abcdef", substr(h, i, 1)) - 1
        if (d < 0) return -1
        n = n * 16 + d
    }
    return n
}
function emit(line) {
    sub(/[ \t]+$/, "", line)
    if (line == "") return
    if (strip + 0 && line == prev) return
    print line
    prev = line
}
function feed(c) {
    if (esc == 1) {
        if (c == "[") esc = 2
        else if (c == "]") esc = 3
        else if (c == "(") esc = 5
        else esc = 0
        return
    }
    if (esc == 2) {
        if (c ~ /[@-~]/) esc = 0
        return
    }
    if (esc == 3) {
        if (c == "\007") esc = 0
        else if (c == "\033") esc = 4
        return
    }
    if (esc == 4) {
        if (c == "\\") esc = 0
        return
    }
    if (esc == 5) { esc = 0; return }
    if (c == "\033") { esc = 1; return }
    # A redraw replaces its line only when it is asked to be collapsed;
    # otherwise the frame the terminal drew stays readable on its own
    # line instead of vanishing into the next one.
    if (c == "\r") {
        if (strip + 0) buf = ""
        else emit(buf)
        buf = ""
        return
    }
    if (c == "\n") { emit(buf); buf = ""; return }
    if (c == "\b") { buf = substr(buf, 1, length(buf) - 1); return }
    if (c == "\t") { buf = buf "\t"; return }
    if (c ~ /[\001-\037\177]/) return
    buf = buf c
}
AWK
}

record_cast_transcript() {
    # record_cast_transcript FILE LO HI [STRIP] -> a stripped transcript of the
    # cast events in [LO,HI]. The asciicast strings are decoded here and the
    # bytes are handed to redraw_engine, the one stripper, so ANSI sequences
    # are dropped here exactly as they are from a pane (`--scrollback`). With
    # STRIP (the default, and what replay prints) a carriage return redraws the
    # current line and repeated lines collapse, so a spinner settles on its
    # last frame; without it every redraw stays on a line of its own, which is
    # what `export --from-record` shows when the caller did not ask for the
    # redraw artifacts to be collapsed (#36). Marker events print as `# text`.
    # No python3 and no jq. This is the replay reader; record_cast_text stays
    # the excerpt reader status and the index use.
    local file=${1-} lo=${2:-0} hi=${3:-0} strip=${4:-1}
    record_cast_read "$file" 2>/dev/null |
        awk -v lo="$lo" -v hi="$hi" -v strip="$strip" "$(redraw_engine)"'
        /^\[/ {
            s = $0
            if (!match(s, /^\[[0-9]+(\.[0-9]+)?,[[:space:]]*"[^"]*",[[:space:]]*"/)) next
            head = substr(s, 1, RLENGTH)
            t = head
            sub(/^\[/, "", t)
            sub(/,.*/, "", t)
            typ = head
            sub(/^\[[0-9.]+,[[:space:]]*"/, "", typ)
            sub(/",[[:space:]]*"$/, "", typ)
            tv = t + 0
            if (tv < lo - 0.000001 || tv > hi + 0.000001) next
            body = substr(s, RLENGTH + 1)
            sub(/"\][[:space:]]*$/, "", body)
            out = ""
            for (i = 1; i <= length(body); i++) {
                c = substr(body, i, 1)
                if (c != "\\") { out = out c; continue }
                i++
                e = substr(body, i, 1)
                if (e == "n") out = out "\n"
                else if (e == "r") out = out "\r"
                else if (e == "t") out = out "\t"
                else if (e == "b") out = out "\b"
                else if (e == "f") out = out "\f"
                else if (e == "u") {
                    n = hex(substr(body, i + 1, 4))
                    i += 4
                    if (n >= 0) out = out sprintf("%c", n)
                }
                else out = out e
            }
            if (typ == "o") {
                for (i = 1; i <= length(out); i++) feed(substr(out, i, 1))
            } else if (typ == "m" && out != "") {
                emit("# " out)
            }
        }
        END { emit(buf) }
    ' 2>/dev/null || true
    return 0
}

record_cast_clip() {
    # record_cast_clip FILE OUT LO HI -> the header and the events in
    # [LO,HI], rebased so the clip starts at zero. The player gets a short
    # cast instead of an option some asciinema builds do not have.
    local file=${1-} out=${2-} lo=${3:-0} hi=${4:-0}
    if ! record_cast_read "$file" 2>/dev/null | awk -v lo="$lo" -v hi="$hi" '
        NR == 1 { print; next }
        /^\[/ {
            t = $0
            sub(/^\[/, "", t)
            sub(/,.*/, "", t)
            if (t !~ /^[0-9]+(\.[0-9]+)?$/) next
            v = t + 0
            if (v < lo - 0.000001 || v > hi + 0.000001) next
            rest = $0
            sub(/^\[[^,]*/, "", rest)
            printf "[%.3f%s\n", v - lo, rest
        }' >"$out"; then
        return 1
    fi
    return 0
}

is_offset() {
    # is_offset VALUE -> 0 for a non-negative number of seconds, including 0
    # and a decimal. A clip may start at the first byte, so unlike a poll the
    # zero is valid.
    local value=${1-}
    case "$value" in
        ''|*[!0-9.]*|*.*.*) return 1 ;;
    esac
    case "$value" in
        *[0-9]*) return 0 ;;
        *) return 1 ;;
    esac
}

recordings_rows() {
    # recordings_rows [NAME] -> one tab-separated row per cast in the index:
    # mtime, name, file, live, start epoch, start ISO, duration, bytes,
    # events, result, branch, issue, cast name, parts. Both the newest-first
    # index and the oldest-first prune read this set, so they cannot disagree
    # about which casts exist (#181, #182). Parts is how many files a rotated
    # cast occupies, 1 for the usual one (#538).
    local filter=${1:-} tmux wt name file live mtime bytes duration events
    local result branch issue start start_iso start_key parts
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -d "$ROOT/.worktrees" ] || return 0
    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        name=$(basename -- "$wt")
        valid_name "$name" || continue
        [ -z "$filter" ] || [ "$filter" = "$name" ] || continue
        file=$(record_cast_file "$wt" 2>/dev/null || true)
        [ -n "$file" ] || continue
        record_cast_meta "$file" || continue
        # The same sidecar status reads, so the views cannot disagree about
        # the file, its duration or its size (#180).
        record_state "$wt"
        duration=$RECORD_DURATION
        is_num "$duration" || duration=$CAST_END_SEC
        bytes=$RECORD_BYTES
        is_num "$bytes" || bytes=$CAST_BYTES
        parts=${RECORD_PARTS:-1}
        is_num "$parts" || parts=1
        events=$CAST_EVENTS
        start=$CAST_START
        if ! is_num "$start"; then
            start=$(sed -n 's/^started_at=//p' "$wt/$RECORD_STATE" 2>/dev/null |
                head -n 1 || true)
        fi
        is_num "$start" || start=''
        start_key=${start:-0}
        start_iso=''
        [ -z "$start" ] || start_iso=$(hour_iso "$start" || true)
        mtime=$(record_mtime "$file" 2>/dev/null || true)
        is_num "$mtime" || mtime=0
        live=no
        if [ -n "$tmux" ] &&
            "$tmux" has-session -t "fb-$name" 2>/dev/null; then
            live=yes
        fi
        branch=$(worktree_branch "$wt")
        issue=$(worktree_issue "$wt")
        result=$(result_state "$wt")
        [ -n "$result" ] || result=-
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$mtime" "$name" "$file" "$live" "$start_key" "${start_iso:--}" \
            "$duration" "$bytes" "$events" "$result" "$branch" \
            "${issue:--}" "$(basename -- "$file")" "$parts"
    done
}

recordings() {
    # recordings [NAME] [--json] [--stale] [--older-than N]
    #            [--prune [--older-than N|--max-bytes N]] -> the cast index,
    # or the retention pass over it. The row is name= branch= issue= start=
    # duration= bytes= events= result=, newest first; --stale keeps only
    # casts started more than N days ago (default 14). `--prune` walks the
    # same casts oldest first by modification time, never deletes a live
    # session's cast or the newest one for a byte cap, and prints
    # pruned= bytes= kept=. The excerpt the JSON carries is always redacted.
    local json=0 stale=0 prune=0 older='' max='' name_filter='' policy=0
    local now cutoff=0 total count=0 pruned=0 freed=0 kept=0 newest_file=''
    local mtime name file live start_key start_iso duration bytes events
    local result branch issue cast_name parts part removed excerpt first=1 row rows=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            --stale) stale=1; shift ;;
            --prune) prune=1; shift ;;
            --older-than) older=${2:-}; shift 2 ;;
            --max-bytes) max=${2:-}; shift 2 ;;
            -h|--help) usage_for recordings; exit 0 ;;
            -*) die "recordings: unsupported argument: $1" ;;
            *)
                [ -z "$name_filter" ] ||
                    die "recordings: unexpected argument: $1"
                name_filter=$1
                shift
                ;;
        esac
    done
    if [ -n "$name_filter" ]; then
        valid_name "$name_filter" || die "recordings: invalid name"
    fi
    if [ -n "$older" ]; then
        is_num "$older" && [ "$older" -gt 0 ] ||
            die "recordings: --older-than must be a positive number of days"
        policy=$((policy + 1))
    fi
    if [ -n "$max" ]; then
        is_num "$max" || die "recordings: --max-bytes must be a number"
        policy=$((policy + 1))
    fi
    if [ "$prune" = 1 ]; then
        [ "$policy" -eq 1 ] ||
            die "recordings: --prune needs --older-than N or --max-bytes N"
    else
        [ -z "$max" ] || die "recordings: --max-bytes needs --prune"
        [ -z "$older" ] || [ "$stale" = 1 ] ||
            die "recordings: --older-than needs --stale or --prune"
    fi
    now=$(date +%s 2>/dev/null || true)
    is_num "$now" || now=0
    [ "$stale" = 0 ] || cutoff=$((now - ${older:-14} * 86400))
    rows=$(recordings_rows "$name_filter")
    if [ "$stale" = 1 ] && [ -n "$rows" ]; then
        local kept_rows=''
        while IFS=$'\t' read -r mtime name file live start_key start_iso \
            duration bytes events result branch issue cast_name parts; do
            [ -n "$name" ] || continue
            # An undated cast cannot be proven old, so it is not listed for
            # review or pruning.
            [ "$start_key" -gt 0 ] || continue
            [ "$start_key" -lt "$cutoff" ] || continue
            kept_rows+="$mtime"$'\t'"$name"$'\t'"$file"$'\t'"$live"$'\t'\
"$start_key"$'\t'"$start_iso"$'\t'"$duration"$'\t'"$bytes"$'\t'\
"$events"$'\t'"$result"$'\t'"$branch"$'\t'"$issue"$'\t'"$cast_name"$'\t'"$parts"$'\n'
        done <<<"$rows"
        rows=$kept_rows
    fi
    count=$(printf '%s\n' "$rows" | grep -c . || true)
    is_num "$count" || count=0
    # The total is read once and kept in RECORD_DISK_BYTES (#450); the call is
    # not a command substitution, because that subshell would lose the memo.
    record_disk_bytes >/dev/null
    total=$RECORD_DISK_BYTES
    is_num "$total" || total=0

    if [ "$prune" = 1 ]; then
        local ordered
        ordered=$(printf '%s\n' "$rows" | grep . |
            LC_ALL=C sort -t $'\t' -k1,1n -k2,2 || true)
        [ -z "$older" ] || cutoff=$((now - older * 86400))
        # The newest cast is never deleted by the byte cap: the newest
        # witness is the one a reviewer is about to read.
        newest_file=$(printf '%s\n' "$ordered" |
            awk -F '\t' 'NF { f = $3 } END { print f }')
        while IFS=$'\t' read -r mtime name file live start_key start_iso \
            duration bytes events result branch issue cast_name parts; do
            [ -n "$file" ] || continue
            if [ "$live" = yes ]; then
                printf 'prune=skipped reason=live name=%s\n' "$name"
                continue
            fi
            if [ -n "$older" ]; then
                is_num "$mtime" || mtime=0
                [ "$mtime" -lt "$cutoff" ] || continue
            else
                [ "$total" -gt "$max" ] || continue
                [ "$file" != "$newest_file" ] || continue
            fi
            # A rotated cast is every part it occupies, so a prune that took
            # only the first would leave the rest of the turn on the mount
            # (#538).
            removed=0
            while IFS= read -r part; do
                [ -n "$part" ] || continue
                rm -f -- "$part" 2>/dev/null || continue
                removed=$((removed + 1))
            done < <(record_cast_parts "$file" 2>/dev/null || true)
            [ "$removed" -gt 0 ] || continue
            printf 'prune=deleted name=%s bytes=%s parts=%s\n' \
                "$name" "$bytes" "$removed"
            pruned=$((pruned + 1))
            freed=$((freed + bytes))
            total=$((total - bytes))
            [ "$total" -ge 0 ] || total=0
        done <<<"$ordered"
        kept=$((count - pruned))
        [ "$kept" -ge 0 ] || kept=0
        if [ "$json" = 1 ]; then
            printf '{"pruned":%s,"bytes":%s,"kept":%s}\n' \
                "$pruned" "$freed" "$kept"
        else
            printf 'pruned=%s bytes=%s kept=%s\n' "$pruned" "$freed" "$kept"
        fi
        return 0
    fi

    local ordered
    ordered=$(printf '%s\n' "$rows" | grep . |
        LC_ALL=C sort -t $'\t' -k5,5nr -k2,2 || true)
    if [ "$json" = 1 ]; then
        printf '{\n  "recordings": [\n'
        while IFS=$'\t' read -r mtime name file live start_key start_iso \
            duration bytes events result branch issue cast_name parts; do
            [ -n "$name" ] || continue
            excerpt=$(record_cast_text "$file" 12 2>/dev/null | redact_text || true)
            [ "$first" = 1 ] || printf ',\n'
            first=0
            printf '  {\n'
            printf '    "name": %s,\n' "$(json_str "$name")"
            printf '    "branch": %s,\n' "$(json_str "$branch")"
            printf '    "issue": %s,\n' "$(json_nullable_num "$issue")"
            printf '    "start": %s,\n' "$(json_nullable_str "$start_iso")"
            printf '    "duration": %s,\n' "$(json_nullable_num "$duration")"
            printf '    "bytes": %s,\n' "$(json_nullable_num "$bytes")"
            printf '    "events": %s,\n' "$events"
            printf '    "parts": %s,\n' "${parts:-1}"
            printf '    "result": %s,\n' \
                "$(json_nullable_str "$([ "$result" = - ] || printf '%s' "$result")")"
            printf '    "cast": %s,\n' "$(json_str "$cast_name")"
            printf '    "record": %s,\n' "$(json_str "$cast_name")"
            printf '    "age_seconds": %s,\n' "$(json_nullable_num "$((now - mtime))")"
            printf '    "live": %s,\n' \
                "$([ "$live" = yes ] && printf true || printf false)"
            printf '    "excerpt": %s\n' "$(json_str "$excerpt")"
            printf '  }'
        done <<<"$ordered"
        printf '\n  ],\n  "count": %s,\n  "total_bytes": %s\n}\n' \
            "$count" "$total"
        return 0
    fi
    while IFS=$'\t' read -r mtime name file live start_key start_iso \
        duration bytes events result branch issue cast_name parts; do
        [ -n "$name" ] || continue
        printf 'name=%s branch=%s issue=%s start=%s duration=%s bytes=%s events=%s result=%s parts=%s\n' \
            "$name" "$branch" "$issue" "$start_iso" "$duration" "$bytes" \
            "$events" "$result" "${parts:-1}"
    done <<<"$ordered"
    printf 'casts=%s total_bytes=%s\n' "$count" "$total"
}

replay() {
    # replay NAME [--at EVENT] [--speed N] [--text] [--from T] [--to T]
    #              [--json] [--unredacted]
    # Play a worktree's cast, optionally entering it at the last supervisor
    # event named by --at. Without asciinema it prints --text with a note
    # instead of failing. --json reports the index point and changes nothing.
    # A cast is a complete terminal recording, so the read is redacted by
    # default (#182): the transcript goes through redact_text, and the raw
    # player is only reached with --unredacted, which warns on stderr. The
    # file on disk is never changed.
    local name='' at='' speed=1 text=0 from='' to='' json=0 unredacted=0
    local at_set=0 from_set=0 to_set=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --at)
                at=${2:-}
                at_set=1
                shift 2
                ;;
            --speed)
                speed=${2:-}
                shift 2
                ;;
            --text) text=1; shift ;;
            --from)
                from=${2:-}
                from_set=1
                shift 2
                ;;
            --to)
                to=${2:-}
                to_set=1
                shift 2
                ;;
            --json) json=1; shift ;;
            --unredacted) unredacted=1; shift ;;
            -h|--help) usage_for replay; exit 0 ;;
            --) shift; break ;;
            -*) die "replay: unknown argument: $1" ;;
            *)
                [ -z "$name" ] || die "replay: unexpected argument: $1"
                name=$1
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name replay
    valid_name "$name" || die "replay: invalid name"
    [ "$at_set" = 0 ] || [ -n "$at" ] || die "replay: --at needs an event"
    [ "$from_set" = 0 ] || [ -n "$from" ] || die "replay: --from needs a number"
    [ "$to_set" = 0 ] || [ -n "$to" ] || die "replay: --to needs a number"
    local wt="$ROOT/.worktrees/$name" file
    [ -d "$wt" ] || die "replay: no worktree at $wt"
    file=$(record_cast_file "$wt" 2>/dev/null || true)
    [ -n "$file" ] || die "replay: no recording for $name"
    is_duration "$speed" || die "replay: --speed must be a positive number"
    local lo=${from:-0} hi=${to:-} seek_at='' seek_line='' skew=''
    is_offset "$lo" || die "replay: --from must be a number of seconds"
    if [ -n "$hi" ]; then
        is_offset "$hi" || die "replay: --to must be a number of seconds"
    fi
    record_cast_meta "$file" || die "replay: cannot read $file"
    [ -n "$hi" ] || hi=$CAST_END
    if ! awk -v a="$lo" -v b="$hi" \
        'BEGIN { exit !(a <= b + 0.000001) }'; then
        die "replay: --from must not be after --to"
    fi
    if [ -n "$at" ]; then
        record_seek_event "$wt" "$file" "$at"
        seek_at=$SEEK_AT
        seek_line=$SEEK_LINE
        skew=$SEEK_SKEW
        [ -n "$seek_at" ] ||
            { printf 'replay: no %s in this recording\n' "$at" >&2; exit 3; }
    fi
    # A seek and a clip both move the start; the later one wins, and --to
    # still ends the range.
    if [ -n "$seek_at" ] && awk -v a="$seek_at" -v b="$lo" \
        'BEGIN { exit !(a > b) }'; then
        lo=$seek_at
    fi
    record_state "$wt"
    local report_duration=$RECORD_DURATION
    is_num "$report_duration" || report_duration=$CAST_END_SEC
    if [ "$json" = 1 ]; then
        printf '{"name": %s, "at": %s, "event": %s, "duration": %s, "cast": %s, "lines": %s}\n' \
            "$(json_str "$name")" "${seek_at:-null}" \
            "$(json_nullable_str "$seek_line")" "$report_duration" \
            "$(json_str "$(basename -- "$file")")" "$CAST_EVENTS"
        return 0
    fi
    if [ -n "$seek_at" ]; then
        [ -z "$skew" ] || printf 'skew=%ss\n' "$skew"
        printf 'at=%s event=%s\n' "$seek_at" "$seek_line"
    fi
    if [ "$unredacted" = 1 ]; then
        printf 'replay=unredacted name=%s file=%s\n' "$name" "$(basename -- "$file")"
        printf 'replay: warning: --unredacted prints the raw cast to this terminal\n' >&2
    else
        printf 'replay=redacted name=%s file=%s\n' "$name" "$(basename -- "$file")"
    fi
    if [ "$text" = 1 ]; then
        if [ "$unredacted" = 1 ]; then
            record_cast_transcript "$file" "$lo" "$hi"
        else
            record_cast_transcript "$file" "$lo" "$hi" | redact_text
        fi
        return 0
    fi
    if [ "$unredacted" = 0 ]; then
        # The player draws the raw bytes, so a redacted replay is the text
        # transcript; naming the flag keeps the choice explicit.
        printf 'replay: redacted transcript; --unredacted plays the raw cast\n' >&2
        record_cast_transcript "$file" "$lo" "$hi" | redact_text
        return 0
    fi
    local player
    player=$(asciinema_bin 2>/dev/null || true)
    if [ -z "$player" ]; then
        printf 'replay: asciinema not found on PATH; using --text\n' >&2
        record_cast_transcript "$file" "$lo" "$hi"
        return 0
    fi
    local tmp='' rc=0 need_clip=0
    if awk -v a="$lo" -v b="$hi" -v e="$CAST_END" \
        'BEGIN { exit !(a > 0.000001 || b + 0.000001 < e) }'; then
        need_clip=1
    fi
    if [ "$need_clip" = 1 ]; then
        tmp="${TMPDIR:-/tmp}/fb-replay.$$"
        record_cast_clip "$file" "$tmp" "$lo" "$hi" ||
            { rm -f "$tmp"; die "replay: cannot read $file"; }
    fi
    local -a pargs=(play)
    [ "$speed" = 1 ] || pargs+=(--speed "$speed")
    pargs+=("${tmp:-$file}")
    "$player" "${pargs[@]}" || rc=$?
    [ -z "$tmp" ] || rm -f "$tmp"
    return "$rc"
}
