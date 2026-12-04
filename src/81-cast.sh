# ---- the session cast ----
# A timed asciicast v2 file beside the worktree (#180). The pane is otherwise
# only ever sampled, so a turn that died leaves no view of what the TUI drew in
# the minutes before. `start --record` runs the vendor recorder when it is
# installed and otherwise pipes the pane through this file's own writer, the
# `record-writer` subcommand, which appends one event per line the pane writes
# with a monotonic time from `date +%s%N`, and flushes a partial line when the
# pane has been quiet for 200 ms (#207): a full-screen TUI redraws with
# carriage returns and escapes and may go minutes without `\n`, so a plain line
# read held every redraw in bash's buffer until EOF and left the cast as its
# header. `read -t 0.2` is still only bash's own `read`, so no new runtime
# dependency is spent on a cast. A writer that cannot write closes the pipe and
# logs the reason; recording never fails a launch.
asciinema_bin() {
    # asciinema_bin -> the vendor recorder, or nothing. FREEBUFF_ASCIINEMA
    # names it like FREEBUFF_TMUX names tmux, so a test can point at a stub; a
    # value that does not execute is the builtin fallback, not an error.
    if [ -n "${FREEBUFF_ASCIINEMA:-}" ]; then
        command -v -- "$FREEBUFF_ASCIINEMA" 2>/dev/null || true
        return 0
    fi
    command -v asciinema 2>/dev/null || true
}

record_ns_now() {
    # record_ns_now -> the clock in nanoseconds. `date +%s%N` is what gives a
    # cast its intra-second event times; a date without %N prints the
    # directive literally, so whole seconds are scaled instead of writing a
    # time that would not parse.
    local now
    now=$(date +%s%N 2>/dev/null || true)
    case "$now" in
        ''|*[!0-9]*) now=$(($(date +%s 2>/dev/null || printf 0) * 1000000000)) ;;
    esac
    printf '%s' "$now"
}

record_time() {
    # record_time NS -> seconds with milliseconds, the asciicast event time
    local ns=${1:-0} ms
    case "$ns" in
        ''|*[!0-9]*) ns=0 ;;
    esac
    [ "$ns" -ge 0 ] || ns=0
    ms=$((ns / 1000000))
    printf '%d.%03d' "$((ms / 1000))" "$((ms % 1000))"
}

asciinema_v2() {
    # asciinema_v2 BIN -> 0 when BIN records a cast this file's readers replay.
    # The recorder is wrapped around the client, so a recorder that rejects its
    # own flags exits before the TUI is drawn and the launch reads as "the
    # session disappeared": asciinema 3 refuses --overwrite with --append, and
    # 3 also writes an asciicast v3 header that `replay` does not read. The
    # exact invocation is probed once, before a worktree is spent, against a
    # throwaway file, and v2 is required so `auto` never records something the
    # tool cannot replay.
    local bin=${1-} dir probe rc=0 header
    [ -n "$bin" ] || return 1
    dir=$(mktemp -d "${TMPDIR:-/tmp}/fb-asciinema.XXXXXX" 2>/dev/null) || return 1
    probe="$dir/probe.cast"
    "$bin" rec --append "$probe" -c true </dev/null >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
        header=$(head -c 40 "$probe" 2>/dev/null || true)
        case "$header" in
            *'"version": 2'*|*'"version":2'*) rc=0 ;;
            *) rc=1 ;;
        esac
    else
        rc=1
    fi
    rm -rf "$dir" 2>/dev/null || true
    return "$rc"
}

record_mode_resolve() {
    # record_mode_resolve MODE -> builtin, asciinema or off. `auto` prefers
    # the vendor recorder only when it is installed and writes the v2 cast this
    # tool replays, so a bare phone and an asciinema 3 both record through the
    # builtin writer instead of a wrapper that dies at launch.
    case "${1:-auto}" in
        off) printf 'off' ;;
        builtin) printf 'builtin' ;;
        asciinema|*)
            if asciinema_v2 "$(asciinema_bin)"; then
                printf 'asciinema'
            else
                printf 'builtin'
            fi
            ;;
    esac
}

record_geometry() {
    # record_geometry TMUX SESSION -> RECORD_WIDTH/RECORD_HEIGHT from the
    # pane's own tty, so a replay has the geometry the TUI drew. Every step is
    # optional: a tmux that names no tty, or a stty without `size`, falls back
    # to the size start asked tmux for.
    local tmux=${1-} session=${2-} tty stty out
    RECORD_WIDTH=$COLS
    RECORD_HEIGHT=$ROWS
    [ -n "$tmux" ] && [ -n "$session" ] || return 0
    tty=$("$tmux" display-message -p -t "$session" '#{pane_tty}' 2>/dev/null || true)
    [ -n "$tty" ] || return 0
    stty=$(stty_bin 2>/dev/null || true)
    [ -n "$stty" ] || return 0
    out=$("$stty" -F "$tty" size 2>/dev/null || true)
    case "$out" in
        *' '*) ;;
        *) return 0 ;;
    esac
    is_num "${out%% *}" || return 0
    is_num "${out#* }" || return 0
    [ "${out%% *}" -gt 0 ] && [ "${out#* }" -gt 0 ] || return 0
    RECORD_HEIGHT=${out%% *}
    RECORD_WIDTH=${out#* }
    return 0
}

record_header() {
    # record_header FILE WIDTH HEIGHT -> the asciicast v2 header, one line,
    # with the geometry, the epoch and the environment a replay reads back,
    # plus the tool that wrote it.
    local file=${1-} width=${2:-$COLS} height=${3:-$ROWS} ts term shell shell_version
    [ -n "$file" ] || return 1
    ts=$(date +%s 2>/dev/null || true)
    is_num "$ts" || ts=0
    term=${TERM:-xterm-256color}
    shell=${SHELL:-}
    shell_version=${BASH_VERSION:-}
    printf '{"version": 2, "width": %s, "height": %s, "timestamp": %s, "env": {"TERM": %s, "SHELL": %s, "SHELL_VERSION": %s}, "tool": {"name": "spawn-freebuff-agent", "version": %s}}\n' \
        "$width" "$height" "$ts" "$(json_str "$term")" "$(json_str "$shell")" \
        "$(json_str "$shell_version")" "$(json_str "$(state_issue_version)")" \
        >>"$file" 2>/dev/null || return 1
    return 0
}

record_write_state() {
    # record_write_state WT MODE FILE START_NS START_AT [DURATION BYTES CLOSED_AT EMPTY PARTS]
    # -> the sidecar status reads. Written whole then renamed, so a reader
    # never sees half of it and a second stop cannot leave two records.
    # EMPTY=1 marks a cast that holds nothing but its header: it is named, but
    # no duration or size is ever reported for it (#199). PARTS is how many
    # files the cast occupies after a rotation, written only when it is more
    # than one (#538).
    local wt=${1-} mode=${2-} file=${3-} started_ns=${4-} started_at=${5-}
    local duration=${6-} bytes=${7-} closed_at=${8-} empty=${9-} parts=${10-} tmp
    [ -n "$wt" ] && [ -d "$wt" ] || return 1
    tmp="$wt/$RECORD_STATE.tmp"
    {
        printf 'mode=%s\nfile=%s\nstarted_at=%s\nstarted_ns=%s\n' \
            "${mode:-builtin}" "${file:-$RECORD_FILE}" \
            "${started_at:--}" "${started_ns:--}"
        [ -z "$duration" ] || printf 'duration=%s\n' "$duration"
        [ -z "$bytes" ] || printf 'bytes=%s\n' "$bytes"
        [ -z "$closed_at" ] || printf 'closed_at=%s\n' "$closed_at"
        [ "$empty" != 1 ] || printf 'empty=1\n'
        { ! is_num "$parts" || [ "$parts" -le 1 ]; } ||
            printf 'parts=%s\n' "$parts"
    } >"$tmp" 2>/dev/null || {
        rm -f "$tmp" 2>/dev/null || true
        return 1
    }
    mv -f "$tmp" "$wt/$RECORD_STATE" 2>/dev/null || {
        rm -f "$tmp" 2>/dev/null || true
        return 1
    }
    return 0
}

record_cast_parts() {
    # record_cast_parts FILE -> every part of the cast FILE belongs to, one
    # path per line, in order. A session long enough to reach the byte cap
    # rotates into `session.cast.2`, `.3` ... instead of ending (#538), and
    # stop gzips each one, so a part's name is its own number with the gzip
    # suffix the stop left. The loop ends at the first missing part: the
    # writer only ever adds the next one, so a gap is the end of the set.
    local file=${1-} dir base i part
    [ -n "$file" ] || return 1
    dir=$(dirname -- "$file" 2>/dev/null) || return 1
    base=$dir/$RECORD_FILE
    i=1
    while [ "$i" -le "$RECORD_MAX_PARTS" ]; do
        if [ "$i" = 1 ]; then
            part=$base
        else
            part=$base.$i
        fi
        if [ -f "$part.gz" ]; then
            printf '%s\n' "$part.gz"
        elif [ -f "$part" ]; then
            printf '%s\n' "$part"
        else
            break
        fi
        i=$((i + 1))
    done
    return 0
}

record_cast_bytes() {
    # record_cast_bytes FILE -> the bytes the whole cast occupies on disk, one
    # `wc -c` over every part. Empty when there is no part to measure.
    local file=${1-} p total
    local -a files=()
    [ -n "$file" ] || return 0
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ -f "$p" ] || continue
        files+=("$p")
    done < <(record_cast_parts "$file" 2>/dev/null || true)
    [ "${#files[@]}" -gt 0 ] || return 0
    # `wc -c` sums its arguments on a last `total` line and prints the size
    # alone for a single file; the last line's first field is the answer.
    total=$(wc -c -- "${files[@]}" 2>/dev/null | awk 'END { print $1 }' || true)
    is_num "$total" || return 0
    printf '%s' "$total"
}

record_state() {
    # record_state WORKTREE -> RECORD_NAME, RECORD_DURATION, RECORD_BYTES and
    # RECORD_PARTS, empty when the run recorded nothing. The sidecar start
    # wrote answers after the cast is closed; while the session is live the
    # file itself answers, with the age of its start as the duration.
    # RECORD_PARTS is the number of files a rotated cast occupies and stays
    # empty for a single one, so a caller prints it only when the turn needed
    # more than one part (#538).
    local wt=${1-} state file='' duration='' bytes='' started_ns='' now_ns diff empty=''
    local parts=''
    RECORD_NAME=''
    RECORD_DURATION=''
    RECORD_BYTES=''
    RECORD_PARTS=''
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    state="$wt/$RECORD_STATE"
    if [ -f "$state" ]; then
        file=$(sed -n 's/^file=//p' "$state" 2>/dev/null | head -n 1 || true)
        started_ns=$(sed -n 's/^started_ns=//p' "$state" 2>/dev/null | head -n 1 || true)
        duration=$(sed -n 's/^duration=//p' "$state" 2>/dev/null | head -n 1 || true)
        bytes=$(sed -n 's/^bytes=//p' "$state" 2>/dev/null | head -n 1 || true)
        empty=$(sed -n 's/^empty=//p' "$state" 2>/dev/null | head -n 1 || true)
        parts=$(sed -n 's/^parts=//p' "$state" 2>/dev/null | head -n 1 || true)
    fi
    case "$file" in
        ''|-) file='' ;;
    esac
    [ -z "$file" ] || [ -f "$wt/$file" ] || file=''
    # The gzip that ends a session renames the file, so prefer the copy that
    # survived when the sidecar still names the bare one.
    if [ -f "$wt/$RECORD_FILE.gz" ]; then
        file="$RECORD_FILE.gz"
    elif [ -z "$file" ] && [ -f "$wt/$RECORD_FILE" ]; then
        file="$RECORD_FILE"
    fi
    [ -n "$file" ] || return 0
    RECORD_NAME=$file
    # A header-only cast is named, never given numbers: the duration and the
    # size would read as evidence a run that captured nothing did not leave.
    if [ "$empty" = 1 ]; then
        RECORD_DURATION=''
        RECORD_BYTES=''
        return 0
    fi
    is_num "$started_ns" || started_ns=''
    is_num "$duration" || duration=''
    # A live session's sidecar has no number yet, so the parts on disk are
    # counted instead; a sidecar a rotation wrote names the count itself.
    is_num "$parts" || parts=''
    if [ -z "$parts" ]; then
        parts=$(record_cast_parts "$wt/$file" 2>/dev/null | grep -c . || true)
        is_num "$parts" || parts=''
    fi
    [ -z "$parts" ] || [ "$parts" -gt 1 ] || parts=''
    if [ -z "$duration" ] && [ -n "$started_ns" ]; then
        now_ns=$(record_ns_now)
        diff=$((now_ns - started_ns))
        [ "$diff" -ge 0 ] || diff=0
        duration=$((diff / 1000000000))
    fi
    is_num "$bytes" || bytes=''
    if [ -z "$bytes" ]; then
        bytes=$(record_cast_bytes "$wt/$file")
        is_num "$bytes" || bytes=''
    fi
    RECORD_DURATION=$duration
    RECORD_BYTES=$bytes
    RECORD_PARTS=$parts
    return 0
}

record_log() {
    # record_log WORKTREE MESSAGE -> one line in .supervisor.log. The writer
    # runs outside start's stdout, so the reason it stopped belongs where the
    # rest of a run's evidence already is. Best effort: a log that cannot be
    # written never takes the pane with it.
    local wt=${1-} stamp
    shift
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    stamp=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    printf '%s record=%s\n' "$stamp" "$*" \
        >>"$wt/.supervisor.log" 2>/dev/null || true
    return 0
}

record_detach() {
    # record_detach TMUX SESSION -> close the pane pipe with no command, which
    # flushes the last chunk and makes the writer exit before the session is
    # killed. A session with no pipe is fine and exits 0. The status is
    # returned, so start can name a close it could not do (#199).
    local tmux=${1-} session=${2-}
    [ -n "$tmux" ] && [ -n "$session" ] || return 0
    "$tmux" pipe-pane -t "$session" 2>/dev/null
}

record_annotate_result() {
    # record_annotate_result WORKTREE -> the cast's name, duration and size in
    # .agent-result, so a reviewer who reads the result finds the recording.
    # Rewritten rather than appended, because stop can run more than once.
    local wt=${1-} file tmp
    [ -n "$wt" ] || return 0
    file="$wt/$RESULT_FILE"
    [ -f "$file" ] || return 0
    record_state "$wt"
    [ -n "$RECORD_NAME" ] || return 0
    tmp="$file.record.tmp"
    if awk '!/^(record|duration|bytes|parts)=/' "$file" >"$tmp" 2>/dev/null; then
        {
            printf 'record=%s\n' "$RECORD_NAME"
            [ -z "$RECORD_DURATION" ] || printf 'duration=%s\n' "$RECORD_DURATION"
            [ -z "$RECORD_BYTES" ] || printf 'bytes=%s\n' "$RECORD_BYTES"
            # A rotated cast is several files, so the result names the count
            # beside the name: a reviewer reads how much of the turn is there
            # without opening them (#538).
            [ -z "$RECORD_PARTS" ] || printf 'parts=%s\n' "$RECORD_PARTS"
        } >>"$tmp" 2>/dev/null && mv -f "$tmp" "$file" 2>/dev/null || true
    fi
    rm -f "$tmp" 2>/dev/null || true
    return 0
}

record_cast_lines() {
    # record_cast_lines FILE -> the number of lines in a cast, gzipped or not.
    # One line is a header and nothing else: the cast a writer that never read
    # a byte leaves (#199).
    local file=${1-} n=''
    [ -f "$file" ] || return 0
    case "$file" in
        *.gz)
            command -v gzip >/dev/null 2>&1 || return 0
            n=$(gzip -dc "$file" 2>/dev/null | wc -l | tr -d ' ' || true)
            ;;
        *) n=$(wc -l <"$file" 2>/dev/null | tr -d ' ' || true) ;;
    esac
    is_num "$n" || n=''
    printf '%s\n' "$n"
    return 0
}

record_finish() {
    # record_finish WORKTREE -> settle the cast a session left. The writer is
    # ended first, so nothing appends to the file this is about to gzip. Every
    # part a long session rotated into is gzipped when gzip is there, the
    # duration and the size of the whole cast are written beside the worktree,
    # and the fields are put into .agent-result. A cast that holds only its
    # header is named as empty instead, with neither number. Without gzip the
    # bare files stay and are still readable, and no cookbook installs a
    # dependency for this.
    local wt=${1-} state='' file mode='' started_ns='' started_at='' now_ns diff
    local duration='' bytes='' closed_at='' old_duration='' old_closed_at=''
    local empty=0 lines='' lines_n='' part parts=0
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    [ -f "$wt/$RECORD_FILE" ] || [ -f "$wt/$RECORD_FILE.gz" ] ||
        [ -f "$wt/$RECORD_STATE" ] || return 0
    record_writer_stop "$wt"
    state="$wt/$RECORD_STATE"
    if [ -f "$state" ]; then
        mode=$(sed -n 's/^mode=//p' "$state" 2>/dev/null | head -n 1 || true)
        started_ns=$(sed -n 's/^started_ns=//p' "$state" 2>/dev/null | head -n 1 || true)
        started_at=$(sed -n 's/^started_at=//p' "$state" 2>/dev/null | head -n 1 || true)
        # A second stop must not move the boundary: the duration is the run's
        # own, and only the first close knows when the session ended.
        old_duration=$(sed -n 's/^duration=//p' "$state" 2>/dev/null | head -n 1 || true)
        old_closed_at=$(sed -n 's/^closed_at=//p' "$state" 2>/dev/null | head -n 1 || true)
    fi
    is_num "$old_duration" || old_duration=''
    is_num "$old_closed_at" || old_closed_at=''
    # Every part is gzipped on its own, so a rotated cast is as readable after
    # the stop as a single one and the parts are named alike.
    while IFS= read -r part; do
        [ -n "$part" ] || continue
        case "$part" in
            *.gz) continue ;;
        esac
        if command -v gzip >/dev/null 2>&1; then
            gzip -n -f "$part" 2>/dev/null || true
        fi
    done < <(record_cast_parts "$wt/$RECORD_FILE")
    if [ -f "$wt/$RECORD_FILE.gz" ]; then
        file="$RECORD_FILE.gz"
    elif [ -f "$wt/$RECORD_FILE" ]; then
        file="$RECORD_FILE"
    else
        return 0
    fi
    is_num "$started_ns" || started_ns=''
    if [ -z "$started_ns" ] && is_num "$started_at"; then
        started_ns=$((started_at * 1000000000))
    fi
    duration=$old_duration
    closed_at=$old_closed_at
    if [ -z "$duration" ] && [ -n "$started_ns" ]; then
        now_ns=$(record_ns_now)
        diff=$((now_ns - started_ns))
        [ "$diff" -ge 0 ] || diff=0
        duration=$((diff / 1000000000))
    fi
    bytes=$(record_cast_bytes "$wt/$file")
    is_num "$bytes" || bytes=''
    # A header and no event is not a recording. The file is still named so a
    # reviewer can see there is one, but the duration and size would read as
    # evidence a run that captured nothing never left (#199). One part is the
    # empty case; a rotation only happens after an event was written.
    parts=0
    lines=''
    while IFS= read -r part; do
        parts=$((parts + 1))
        lines_n=$(record_cast_lines "$part")
        is_num "$lines_n" || continue
        lines=$(( ${lines:-0} + lines_n ))
    done < <(record_cast_parts "$wt/$file")
    if is_num "$lines" && [ "$lines" -le 1 ] && [ "$parts" -le 1 ]; then
        empty=1
        duration=''
    fi
    if [ -z "$closed_at" ]; then
        closed_at=$(date +%s 2>/dev/null || true)
        is_num "$closed_at" || closed_at=''
    fi
    record_write_state "$wt" "${mode:-builtin}" "$file" \
        "$started_ns" "$started_at" "$duration" "$bytes" "$closed_at" \
        "$empty" "$parts" || true
    record_annotate_result "$wt"
    if [ "$empty" = 1 ]; then
        ready_note "$wt" "record=empty bytes=$bytes"
        return 0
    fi
    ready_note "$wt" "record=closed file=$file${duration:+ duration=${duration}s}${bytes:+ bytes=$bytes}$([ "$parts" -le 1 ] || printf ' parts=%s' "$parts")"
    return 0
}
record_marker() {
    # record_marker WORKTREE TEXT -> one asciicast marker event in the open
    # cast. `reuse` writes one per generation, so the second task is visible
    # in the same file instead of in a second one. Silent when the run records
    # nothing, and never a reason to fail the send.
    local wt=${1-} text=${2-} state file started_ns now_ns diff
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    state="$wt/$RECORD_STATE"
    [ -f "$state" ] || return 0
    # The marker goes into the part the writer is on, which is the last one,
    # so a generation's boundary lands where the turn it names continues.
    file=$(record_cast_parts "$wt/$RECORD_FILE" 2>/dev/null | tail -n 1 || true)
    [ -n "$file" ] || return 0
    case "$file" in
        *.gz) return 0 ;;
    esac
    [ -f "$file" ] || return 0
    started_ns=$(sed -n 's/^started_ns=//p' "$state" 2>/dev/null | head -n 1 || true)
    is_num "$started_ns" || return 0
    now_ns=$(record_ns_now)
    diff=$((now_ns - started_ns))
    [ "$diff" -ge 0 ] || diff=0
    printf '[%s, "m", %s]\n' "$(record_time "$diff")" "$(json_str "$text")" \
        >>"$file" 2>/dev/null || true
    return 0
}

record_writer_args() {
    # record_writer_args PID -> the command line of PID, empty when it is
    # gone. The writer's pid is checked against this before it is signalled,
    # so a pid recycled between the launch and the stop is never killed.
    local pid=${1-}
    case "$pid" in ''|0|*[!0-9]*) return 0 ;; esac
    if [ -r "/proc/$pid/cmdline" ]; then
        tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null || true
    else
        ps -p "$pid" -o args= 2>/dev/null || true
    fi
}

record_writer_pid_set() {
    # record_writer_pid_set WORKTREE PID -> the writer's own pid beside the
    # cast, so stop can end the process it started. tmux names nothing that
    # can find the pipe command afterwards, and a `pgrep` on the command line
    # is not something a phone reliably has.
    local wt=${1-} pid=${2-} file
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    case "$pid" in ''|0|*[!0-9]*) return 0 ;; esac
    file="$wt/$RECORD_WRITER_PID"
    printf '%s\n' "$pid" >"$file" 2>/dev/null || true
    return 0
}

record_writer_pid_clear() {
    # record_writer_pid_clear WORKTREE PID -> drop the pid file when it is
    # still this writer's. A newer writer's pid is left alone.
    local wt=${1-} pid=${2-} file
    [ -n "$wt" ] || return 0
    file="$wt/$RECORD_WRITER_PID"
    [ "$(sed -n '1p' "$file" 2>/dev/null | tr -d ' ')" = "$pid" ] || return 0
    rm -f "$file" 2>/dev/null || true
    return 0
}

record_writer_stop() {
    # record_writer_stop WORKTREE -> end the pane writer the launch started,
    # so no `record-writer` outlives the stop that closed its pipe (#199).
    # Polite first, because the writer normally leaves on EOF a moment after
    # the pipe is closed; a writer that ignores it is killed, and the pid is
    # checked against its command line so a recycled pid is left alone.
    local wt=${1-} file pid i
    # Whether this call ended a writer, so a caller like gc can say what it
    # reaped instead of printing a line for every worktree it looked at.
    RECORD_WRITER_STOPPED=no
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    file="$wt/$RECORD_WRITER_PID"
    [ -f "$file" ] || return 0
    pid=$(sed -n '1p' "$file" 2>/dev/null | tr -d ' ')
    rm -f "$file" 2>/dev/null || true
    case "$pid" in ''|0|1|*[!0-9]*) return 0 ;; esac
    [ "$pid" != "$$" ] || return 0
    case "$(record_writer_args "$pid")" in
        *record-writer*) ;;
        *) return 0 ;;
    esac
    kill "$pid" 2>/dev/null || return 0
    RECORD_WRITER_STOPPED=yes
    i=0
    while [ "$i" -lt 20 ] && kill -0 "$pid" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
    done
    kill -9 "$pid" 2>/dev/null || true
    return 0
}

record_part_name() {
    # record_part_name FILE N -> the path of part N beside FILE. The writer's
    # continuations are named after the file it was started with, which is
    # always the constant, so `session.cast` grows `session.cast.2`.
    local file=${1-} n=${2-}
    case "$file" in
        *.gz) file=${file%.gz} ;;
    esac
    printf '%s.%s' "$file" "$n"
}

record_part_open() {
    # record_part_open FROM TO -> a new part opened with FROM's own header, so
    # every part of a rotated cast carries the same geometry, session clock and
    # tool version and replays on its own. FROM is the part being closed, whose
    # header is already complete.
    local from=${1-} to=${2-} header
    [ -n "$from" ] && [ -n "$to" ] || return 1
    [ -f "$from" ] || return 1
    header=$(sed -n '1p' "$from" 2>/dev/null || true)
    case "$header" in
        '{'*) ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$header" >"$to" 2>/dev/null || return 1
    return 0
}

record_writer() {
    # record_writer --file CAST --start-ns NS --max-bytes N --worktree WT ->
    # the pane's stdout becomes asciicast events, one per line read, until EOF
    # or a failed write. tmux runs it as the pipe-pane command and closes the
    # pipe when it exits; a TUI that keeps running never notices.
    # -t 0.2 bounds the wait for a newline, so a redraw that never writes one
    # is still on disk within 200 ms without a subprocess per poll. A timeout
    # is a quiet pane, not a close: the writer stays. EOF, EAGAIN on a pipe that
    # cannot be read yet and a closed socket all end it, and exiting is what
    # closes the pipe; looping over a fd that will not answer is what spun a
    # core after stop (#199).
    # Reaching the cap does not end the cast (#538): the part is closed with a
    # marker naming its continuation and the writer goes on into
    # `session.cast.2`, `.3` ..., each opened with part 1's header, so the whole
    # turn is on disk and every part replays alone. The cap is per part, and
    # RECORD_MAX_PARTS bounds a writer that would otherwise fill the mount;
    # only past that bound does a part get the truncation marker again.
    local file='' start_ns='' max='' wt='' chunk='' rc=0 now_ns diff t line total=0
    local part=1 next=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --file) file=${2:-}; shift 2 ;;
            --start-ns) start_ns=${2:-}; shift 2 ;;
            --max-bytes) max=${2:-}; shift 2 ;;
            --worktree) wt=${2:-}; shift 2 ;;
            *) shift ;;
        esac
    done
    [ -n "$file" ] || return 0
    is_num "$start_ns" || start_ns=$(record_ns_now)
    is_num "$max" || max=$RECORD_MAX_BYTES
    [ "$max" -gt 0 ] || max=$RECORD_MAX_BYTES
    local LC_ALL=C
    total=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
    is_num "$total" || total=0
    record_writer_pid_set "$wt" "$$"
    while :; do
        chunk=''
        rc=0
        # stderr is dropped: a read that cannot happen prints its own error on
        # every attempt, and the reason below is the one that gets logged.
        IFS= read -r -t 0.2 chunk 2>/dev/null || rc=$?
        if [ "$rc" -gt 128 ]; then
            # The timeout expired, which is a quiet pane and not a close: a
            # TUI redraw ends in escapes and carriage returns, not a newline,
            # so the bytes that did arrive are flushed as one event instead of
            # waiting in bash's buffer for an EOF that may be hours away.
            [ -n "$chunk" ] || continue
        elif [ "$rc" -ne 0 ] && [ -z "$chunk" ]; then
            record_log "$wt" 'stopped reason=read'
            break
        fi
        # A refused read that still delivered a tail is written once, then the
        # loop's next read sees EOF: retrying a read the fd already refused is
        # the spin.
        if [ "$rc" -eq 0 ]; then
            chunk+=$'\n'
        fi
        # json_str's chained substitutions are quadratic in the chunk's
        # length, and one TUI repaint arrives as one newline-free chunk: 348 KiB
        # cost 110 s of a core (#596). Bounded pieces keep the escape at
        # milliseconds; they are byte ranges of the same stream, so a replay
        # concatenates them back unchanged and no escape is altered.
        while [ -n "$chunk" ]; do
            piece=${chunk:0:$RECORD_EVENT_MAX}
            chunk=${chunk:$RECORD_EVENT_MAX}
            now_ns=$(record_ns_now)
            diff=$((now_ns - start_ns))
            [ "$diff" -ge 0 ] || diff=0
            t=$(record_time "$diff")
            # One event per line, so a redraw split by the 200 ms flush across
            # two events still replays in order. The whole line is written or
            # none of it is: a line that does not fit in the part opens the next
            # one whole, which keeps every line of every part parseable.
            line=$(printf '[%s, "o", %s]' "$t" "$(json_str "$piece")")
            if [ $((total + ${#line} + 1)) -gt "$max" ]; then
                next=$(record_part_name "$file" $((part + 1)))
                if [ "$part" -lt "$RECORD_MAX_PARTS" ] &&
                    record_part_open "$file" "$next"; then
                    # The part that filled up says where the turn continues, and
                    # the event that did not fit opens the new part whole: a cut
                    # inside an escape sequence would leave a line no reader can
                    # parse (#207).
                    printf '[%s, "m", %s]\n' "$t" \
                        "$(json_str "continued in ${next##*/}")" \
                        >>"$file" 2>/dev/null || true
                    file=$next
                    part=$((part + 1))
                    total=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
                    is_num "$total" || total=0
                    record_log "$wt" "rotated part=$part file=${file##*/} max_bytes=$max"
                else
                    record_log "$wt" "stopped reason=max-bytes bytes=$total part=$part"
                    line=$(printf '[%s, "m", %s]' "$t" "$(json_str "truncated at $max bytes")")
                    printf '%s\n' "$line" >>"$file" 2>/dev/null || true
                    break 2
                fi
            fi
            if ! printf '%s\n' "$line" >>"$file" 2>/dev/null; then
                record_log "$wt" "stopped reason=write bytes=$total"
                break 2
            fi
            total=$((total + ${#line} + 1))
        done
    done
    record_writer_pid_clear "$wt" "$$"
    return 0
}

record_cast_read() {
    # record_cast_read FILE -> the cast's raw bytes, decompressing the gzip
    # copy stop leaves. gzip is optional everywhere else, so a machine that
    # cannot decompress says why instead of replaying a binary file. A cast a
    # long session rotated is one stream here: its parts are the writer's own
    # continuation and a reader that saw only the first would replay a third
    # of the turn (#538).
    local file=${1-} parts p
    [ -n "$file" ] && [ -f "$file" ] || return 1
    parts=$(record_cast_parts "$file" 2>/dev/null || true)
    [ -n "$parts" ] || parts=$file
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in
            *.gz)
                command -v gzip >/dev/null 2>&1 || {
                    printf 'gzip is required to read %s\n' "$p" >&2
                    return 1
                }
                gzip -dc -- "$p" || return 1
                ;;
            *) cat -- "$p" || return 1 ;;
        esac
    done <<<"$parts"
    return 0
}

record_cast_text() {
    # record_cast_text FILE [LINES] -> the output bytes the cast recorded, in
    # event order, with json_str's escapes decoded. Marker events and the
    # header carry no output and are skipped. LINES keeps the last LINES lines
    # for an excerpt. This is a reader, never a writer: the cast on disk stays
    # exactly as the pane wrote it.
    local file=${1-} lines=${2-} text
    text=$(record_cast_read "$file") || return 1
    text=$(printf '%s\n' "$text" | awk '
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
        /^\[[0-9]+\.[0-9]+, "o", / {
            s = $0
            sub(/^\[[0-9]+\.[0-9]+, "o", /, "", s)
            sub(/\]$/, "", s)
            s = substr(s, 2, length(s) - 2)
            out = ""
            while (length(s) > 0) {
                c = substr(s, 1, 1)
                if (c != "\\") { out = out c; s = substr(s, 2); continue }
                e = substr(s, 2, 1)
                s = substr(s, 3)
                if (e == "n") out = out "\n"
                else if (e == "t") out = out "\t"
                else if (e == "r") out = out "\r"
                else if (e == "b") out = out sprintf("%c", 8)
                else if (e == "f") out = out sprintf("%c", 12)
                else if (e == "u") {
                    out = out sprintf("%c", hex(substr(s, 1, 4)))
                    s = substr(s, 5)
                }
                else out = out e
            }
            printf "%s", out
        }
    ')
    if is_num "$lines" && [ "$lines" -gt 0 ]; then
        printf '%s\n' "$text" | tail -n "$lines"
    else
        printf '%s' "$text"
    fi
}

record_disk_bytes() {
    # record_disk_bytes -> RECORD_DISK_BYTES, the bytes every worktree's cast
    # occupies, on stdout too. One cast per worktree: the gzip copy is what
    # stop leaves, and the bare one is a session that is still live or a stop
    # without gzip. The walk is the most load-sensitive part of a read — 1.1 s
    # when quiet and 4.7 s under load on a hundred casts (#450) — so the answer
    # is kept for the rest of the process and one `wc -c` reads every file:
    # a fork per cast is what made it cost seconds. A caller in a loop reads
    # RECORD_DISK_BYTES after the call instead of `$(record_disk_bytes)`, since
    # a command substitution is a subshell and would forget the answer.
    [ -z "${RECORD_DISK_BYTES:-}" ] || {
        printf '%s' "$RECORD_DISK_BYTES"
        return 0
    }
    local wt total=0 p files=()
    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        # Every part counts: a rotated cast occupies more than one file, and
        # the disk report is what a phone filling up is read against (#538).
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            files+=("$p")
        done < <(record_cast_parts "$wt/$RECORD_FILE" 2>/dev/null || true)
    done
    if [ ${#files[@]} -gt 0 ]; then
        # `wc -c` sums its arguments on a last `total` line, and prints the
        # size alone for a single file; the last line's first field is the
        # answer either way.
        total=$(wc -c -- "${files[@]}" 2>/dev/null | awk 'END { print $1 }' || true)
        is_num "$total" || total=0
    fi
    RECORD_DISK_BYTES=$total
    printf '%s' "$total"
}

record_mtime() {
    # record_mtime FILE -> the file's modification time in epoch seconds. The
    # stat and date spellings differ across a phone and a laptop, so both are
    # tried; nothing is guessed when neither answers.
    local file=${1-} ts
    ts=$(stat -c %Y -- "$file" 2>/dev/null || true)
    is_num "$ts" || ts=$(date -r "$file" +%s 2>/dev/null || true)
    is_num "$ts" || return 1
    printf '%s' "$ts"
}

