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
    # record_write_state WT MODE FILE START_NS START_AT [DURATION BYTES CLOSED_AT EMPTY]
    # -> the sidecar status reads. Written whole then renamed, so a reader
    # never sees half of it and a second stop cannot leave two records.
    # EMPTY=1 marks a cast that holds nothing but its header: it is named, but
    # no duration or size is ever reported for it (#199).
    local wt=${1-} mode=${2-} file=${3-} started_ns=${4-} started_at=${5-}
    local duration=${6-} bytes=${7-} closed_at=${8-} empty=${9-} tmp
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

record_state() {
    # record_state WORKTREE -> RECORD_NAME, RECORD_DURATION and RECORD_BYTES,
    # empty when the run recorded nothing. The sidecar start wrote answers
    # after the cast is closed; while the session is live the file itself
    # answers, with the age of its start as the duration.
    local wt=${1-} state file='' duration='' bytes='' started_ns='' now_ns diff empty=''
    RECORD_NAME=''
    RECORD_DURATION=''
    RECORD_BYTES=''
    [ -n "$wt" ] && [ -d "$wt" ] || return 0
    state="$wt/$RECORD_STATE"
    if [ -f "$state" ]; then
        file=$(sed -n 's/^file=//p' "$state" 2>/dev/null | head -n 1 || true)
        started_ns=$(sed -n 's/^started_ns=//p' "$state" 2>/dev/null | head -n 1 || true)
        duration=$(sed -n 's/^duration=//p' "$state" 2>/dev/null | head -n 1 || true)
        bytes=$(sed -n 's/^bytes=//p' "$state" 2>/dev/null | head -n 1 || true)
        empty=$(sed -n 's/^empty=//p' "$state" 2>/dev/null | head -n 1 || true)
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
    if [ -z "$duration" ] && [ -n "$started_ns" ]; then
        now_ns=$(record_ns_now)
        diff=$((now_ns - started_ns))
        [ "$diff" -ge 0 ] || diff=0
        duration=$((diff / 1000000000))
    fi
    is_num "$bytes" || bytes=''
    if [ -z "$bytes" ]; then
        bytes=$(wc -c <"$wt/$file" 2>/dev/null | tr -d ' ' || true)
        is_num "$bytes" || bytes=''
    fi
    RECORD_DURATION=$duration
    RECORD_BYTES=$bytes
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
    if awk '!/^(record|duration|bytes)=/' "$file" >"$tmp" 2>/dev/null; then
        {
            printf 'record=%s\n' "$RECORD_NAME"
            [ -z "$RECORD_DURATION" ] || printf 'duration=%s\n' "$RECORD_DURATION"
            [ -z "$RECORD_BYTES" ] || printf 'bytes=%s\n' "$RECORD_BYTES"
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
    # ended first, so nothing appends to the file this is about to gzip. The
    # bare file is gzipped when gzip is there, the duration and size are
    # written beside the worktree, and the three fields are put into
    # .agent-result. A cast that holds only its header is named as empty
    # instead, with neither number. Without gzip the bare file stays and is
    # still readable, and no cookbook installs a dependency for this.
    local wt=${1-} state='' file mode='' started_ns='' started_at='' now_ns diff
    local duration='' bytes='' closed_at='' old_duration='' old_closed_at=''
    local empty=0 lines=''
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
    if [ -f "$wt/$RECORD_FILE" ] && command -v gzip >/dev/null 2>&1; then
        gzip -n -f "$wt/$RECORD_FILE" 2>/dev/null || true
    fi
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
    bytes=$(wc -c <"$wt/$file" 2>/dev/null | tr -d ' ' || true)
    is_num "$bytes" || bytes=''
    # A header and no event is not a recording. The file is still named so a
    # reviewer can see there is one, but the duration and size would read as
    # evidence a run that captured nothing never left (#199).
    lines=$(record_cast_lines "$wt/$file")
    if is_num "$lines" && [ "$lines" -le 1 ]; then
        empty=1
        duration=''
    fi
    if [ -z "$closed_at" ]; then
        closed_at=$(date +%s 2>/dev/null || true)
        is_num "$closed_at" || closed_at=''
    fi
    record_write_state "$wt" "${mode:-builtin}" "$file" \
        "$started_ns" "$started_at" "$duration" "$bytes" "$closed_at" \
        "$empty" || true
    record_annotate_result "$wt"
    if [ "$empty" = 1 ]; then
        ready_note "$wt" "record=empty bytes=$bytes"
        return 0
    fi
    ready_note "$wt" "record=closed file=$file${duration:+ duration=${duration}s}${bytes:+ bytes=$bytes}"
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
    file=$(sed -n 's/^file=//p' "$state" 2>/dev/null | head -n 1 || true)
    file=${file:-$RECORD_FILE}
    case "$file" in
        *.gz) return 0 ;;
    esac
    [ -f "$wt/$file" ] || return 0
    started_ns=$(sed -n 's/^started_ns=//p' "$state" 2>/dev/null | head -n 1 || true)
    is_num "$started_ns" || return 0
    now_ns=$(record_ns_now)
    diff=$((now_ns - started_ns))
    [ "$diff" -ge 0 ] || diff=0
    printf '[%s, "m", %s]\n' "$(record_time "$diff")" "$(json_str "$text")" \
        >>"$wt/$file" 2>/dev/null || true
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

record_writer() {
    # record_writer --file CAST --start-ns NS --max-bytes N --worktree WT ->
    # the pane's stdout becomes asciicast events, one per line read, until EOF,
    # the byte cap or a failed write. tmux runs it as the pipe-pane command and
    # closes the pipe when it exits; a TUI that keeps running never notices.
    # -t 0.2 bounds the wait for a newline, so a redraw that never writes one
    # is still on disk within 200 ms without a subprocess per poll. A timeout
    # is a quiet pane, not a close: the writer stays. EOF, EAGAIN on a pipe that
    # cannot be read yet and a closed socket all end it, and exiting is what
    # closes the pipe; looping over a fd that will not answer is what spun a
    # core after stop (#199).
    local file='' start_ns='' max='' wt='' chunk='' rc=0 now_ns diff t line total=0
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
        now_ns=$(record_ns_now)
        diff=$((now_ns - start_ns))
        [ "$diff" -ge 0 ] || diff=0
        t=$(record_time "$diff")
        # One event per line, so a redraw split by the 200 ms flush across two
        # events still replays in order. The whole line is written or none of
        # it is: a line that does not fit becomes the marker event instead,
        # which keeps every line of the file parseable.
        line=$(printf '[%s, "o", %s]' "$t" "$(json_str "$chunk")")
        if [ $((total + ${#line} + 1)) -gt "$max" ]; then
            record_log "$wt" "stopped reason=max-bytes bytes=$total"
            line=$(printf '[%s, "m", %s]' "$t" "$(json_str "truncated at $max bytes")")
            printf '%s\n' "$line" >>"$file" 2>/dev/null || true
            break
        fi
        if ! printf '%s\n' "$line" >>"$file" 2>/dev/null; then
            record_log "$wt" "stopped reason=write bytes=$total"
            break
        fi
        total=$((total + ${#line} + 1))
    done
    record_writer_pid_clear "$wt" "$$"
    return 0
}

record_cast_read() {
    # record_cast_read FILE -> the cast's raw bytes, decompressing the gzip
    # copy stop leaves. gzip is optional everywhere else, so a machine that
    # cannot decompress says why instead of replaying a binary file.
    local file=${1-}
    [ -n "$file" ] && [ -f "$file" ] || return 1
    case "$file" in
        *.gz)
            command -v gzip >/dev/null 2>&1 || {
                printf 'gzip is required to read %s\n' "$file" >&2
                return 1
            }
            gzip -dc -- "$file"
            ;;
        *) cat -- "$file" ;;
    esac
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
    # record_disk_bytes -> the bytes every worktree's cast occupies. One cast
    # per worktree: the gzip copy is what stop leaves, and the bare one is a
    # session that is still live or a stop without gzip.
    local wt file total=0 bytes
    [ -d "$ROOT/.worktrees" ] || {
        printf '0'
        return 0
    }
    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        file=''
        if [ -f "$wt/$RECORD_FILE.gz" ]; then
            file="$wt/$RECORD_FILE.gz"
        elif [ -f "$wt/$RECORD_FILE" ]; then
            file="$wt/$RECORD_FILE"
        fi
        [ -n "$file" ] || continue
        bytes=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
        is_num "$bytes" || continue
        total=$((total + bytes))
    done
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

# ---- claims ----
# Concord is an optional, local workspace that records which task claims which
# files. `concord check <files>` exits 1 when an active task claims one of
# them, so it is the guard against two worktrees editing one file (#69). It is
# never a requirement: without the binary every path here is a named skip and
# the launch behaves as it did before.
claims_bin() {
    # claims_bin -> the Concord CLI, or nothing. FREEBUFF_CONCORD names it
    # like FREEBUFF_TMUX names tmux, so the suite points at a shim and an
    # override that does not execute means "no Concord", not an error.
    if [ -n "${FREEBUFF_CONCORD:-}" ]; then
        command -v -- "$FREEBUFF_CONCORD" 2>/dev/null || true
        return 0
    fi
    command -v concord 2>/dev/null || true
}

claims_paths_parse() {
    # claims_paths_parse TEXT -> one path per line. A --claims value may be a
    # quoted word list or a comma-separated list, so both reach `concord
    # check` as separate arguments.
    printf '%s\n' "${1-}" | tr ',' ' ' | tr -s '[:space:]' '\n' | sed '/^$/d'
}

claims_claimant() {
    # claims_claimant LINE -> the task and agent a collision line names, e.g.
    # `T1 (agent-a)` for `collide with 1 active task(s): T1 (agent-a): same
    # file(s): src/x`. Naming the claimant is the point of the check, so the
    # task list is kept whole rather than cut to the first id. A line with
    # another shape is passed through instead of dropped.
    local line=${1-} out
    case "$line" in
        *'active task(s): '*)
            out=${line#*active task(s): }
            out=${out%%': same file(s)'*}
            printf '%s' "$out"
            ;;
        *) printf '%s' "$line" ;;
    esac
}

claims_check() {
    # claims_check WORKDIR [--task ID] FILES... -> run `concord check` and
    # print the result: 0 clean, 1 overlap (the collision lines and each
    # claimant are printed), 2 skipped because Concord is absent or the check
    # failed. The caller decides what a skip means: start launches anyway,
    # the claims command exits 0 with the reason so a hook stays optional.
    local dir=${1-} task='' bin out rc=0 line claimant seen=' '
    shift || true
    if [ "${1:-}" = --task ]; then
        task=${2:-}
        shift 2
    fi
    bin=$(claims_bin)
    if [ -z "$bin" ]; then
        printf 'claims=skipped reason=no-concord\n'
        return 2
    fi
    local -a args=(check)
    [ -z "$task" ] || args+=(--task "$task")
    [ $# -eq 0 ] || args+=("$@")
    if out=$(cd "$dir" && "$bin" "${args[@]}" 2>&1); then
        rc=0
    else
        rc=$?
    fi
    case "$rc" in
        0)
            printf 'claims=ok files=%s\n' "$#"
            return 0
            ;;
        1) ;;
        *)
            # A Concord that cannot check is not an overlap and not a reason
            # to stop a launch: name the status and let the caller go on.
            printf 'claims=skipped reason=check-error status=%s\n' "$rc"
            return 2
            ;;
    esac
    printf 'claims=overlap files=%s\n' "$#"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf 'overlap=%s\n' "$line"
        claimant=$(claims_claimant "$line")
        case "$seen" in
            *" $claimant "*) ;;
            *)
                seen+="$claimant "
                printf 'claimant=%s\n' "$claimant"
                ;;
        esac
    done <<<"$out"
    return 1
}

claims_task_note() {
    # claims_task_note TASK_FILE FILES... -> append the paths this launch
    # checked, so the agent claims exactly those after reading the brief. The
    # claim is the agent's (`concord work start`), not this tool's: start can
    # check a path, but only the session that edits it owns it.
    local file=${1-} p
    [ -n "$file" ] && [ -f "$file" ] || return 0
    shift
    {
        printf '\n## Claims\n\n'
        printf 'If Concord is installed, claim these paths when you start your\n'
        printf 'task (`concord work start --files ...`), so a second worktree\n'
        printf 'fails instead of starting on top of your edits:\n\n'
        for p in "$@"; do
            printf -- '- `%s`\n' "$p"
        done
        printf '\n`start` checked them with `concord check` before creating this\n'
        printf 'worktree; a skip there means Concord is not installed.\n'
    } >>"$file"
}

claims_changed_files() {
    # claims_changed_files REPO [BASE] -> the paths a CI step or a pre-push
    # hook should check: the branch's commits against BASE (default
    # origin/main, then main) plus the index, the worktree and untracked
    # files. An empty answer means there is nothing to check, not that a
    # missing ref was clean.
    local repo=$1 base=${2:-} candidate
    if [ -z "$base" ]; then
        for candidate in origin/main main; do
            if git -C "$repo" rev-parse --verify --quiet "$candidate^{commit}" >/dev/null 2>&1; then
                base=$candidate
                break
            fi
        done
    fi
    [ -n "$base" ] || return 0
    {
        git -C "$repo" diff --name-only "$base...HEAD" 2>/dev/null || true
        git -C "$repo" diff --name-only HEAD 2>/dev/null || true
        git -C "$repo" ls-files --others --exclude-standard 2>/dev/null || true
    } | sort -u
}

claims() {
    # claims [--base REF] [--task ID] [FILES...] -> check changed files (or
    # FILES) for an overlap with the active claims in the Concord workspace.
    # This is the CI / pre-push path: exit 1 names the claimant, and a
    # missing Concord is a skip with exit 0, never a broken hook.
    local base='' task='' p
    local -a files=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --base)
                base=${2:-}
                [ -n "$base" ] || die 'claims: --base needs a ref'
                shift 2
                ;;
            --task)
                task=${2:-}
                [ -n "$task" ] || die 'claims: --task needs an id'
                shift 2
                ;;
            -h|--help) usage; exit 0 ;;
            --)
                shift
                for p in "$@"; do files+=("$p"); done
                break
                ;;
            -*) die "claims: unsupported argument: $1" ;;
            *) files+=("$1"); shift ;;
        esac
    done
    if [ "${#files[@]}" -eq 0 ]; then
        if [ -n "$base" ] &&
            ! git -C "$ROOT" rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1; then
            die "claims: base ref not found: $base"
        fi
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            files+=("$p")
        done < <(claims_changed_files "$ROOT" "$base")
    fi
    if [ "${#files[@]}" -eq 0 ]; then
        note 'claims=skipped reason=no-files'
        return 0
    fi
    local rc=0
    if [ -n "$task" ]; then
        claims_check "$ROOT" --task "$task" "${files[@]}" || rc=$?
    else
        claims_check "$ROOT" "${files[@]}" || rc=$?
    fi
    [ "$rc" -ne 1 ] || return 1
    return 0
}

# ---- start ----
# The launch: flags, worktree, brief, tmux, readiness and submission.
start() {
    local issue="" name="" branch="" base="main" pr_base="" title="" url="" task_file=""
    local sdk_dir="" dry=0 nostart=0 autostop=0 idle=120 poll=5 no_gh=0 no_check=0
    local wake_lock=0 no_local_suite=0
    local idle_set=0 poll_set=0 max_sessions=0 wait_slot=0 slot_wait=300
    local ready_timeout="$READY_TIMEOUT" ready_poll="$READY_POLL"
    local submit_timeout="$SUBMIT_TIMEOUT" queue_wait="$QUEUE_WAIT"
    local trust_agents=0
    local prompt_text="" sent brief_hash_value jitter_max jitter=0
    local launch_jitter_max=0 launch_jitter=0 live_before=0 launch_slots=0
    local model_want="" model_key_set="" fits=""
    local keep_warm=0 evict_warm=0 reuse_name='' current_branch current_issue wt
    local slot_want='' branch_set=0 base_set=0 name_set=0
    local record_want=auto record_max="$RECORD_MAX_BYTES" record_mode='' pipe_cmd=''
    local claims_want='' claims_rc=0 claim_path
    local -a claims_paths=()
    RECORD_FALLBACK=0
    local ready_rc=0 submit_rc=0 queue_rc=0 pane refusal="" title_before trust_dir
    local hours_empty=0 hours_recover=0 hours_rc=0 hours_from='' hours_polls=0 hours_i=0
    local model_source=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --name) name=${2:-}; name_set=1; shift 2 ;;
            --branch) branch=${2:-}; branch_set=1; shift 2 ;;
            --base) base=${2:-}; base_set=1; shift 2 ;;
            --slot) slot_want=${2:-}; shift 2 ;;
            --pr-base) pr_base=${2:-}; shift 2 ;;
            --task-file) task_file=${2:-}; shift 2 ;;
            --title) title=${2:-}; shift 2 ;;
            --url) url=${2:-}; shift 2 ;;
            --sdk-dir) sdk_dir=${2:-}; shift 2 ;;
            --auto-stop) autostop=1; shift ;;
            --no-gh) no_gh=1; shift ;;
            --no-check) no_check=1; shift ;;
            --no-local-suite) no_local_suite=1; shift ;;
            --wake-lock) wake_lock=1; shift ;;
            --record) record_want=auto; shift ;;
            --record=*) record_want=${1#--record=}; shift ;;
            --record-max-bytes) record_max=${2:-}; shift 2 ;;
            --claims)
                claims_want=${2:-}
                [ -n "$claims_want" ] || die "start: --claims must name at least one path"
                shift 2
                ;;
            --idle-seconds) idle=${2:-}; idle_set=1; shift 2 ;;
            --poll) poll=${2:-}; poll_set=1; shift 2 ;;
            --ready-timeout) ready_timeout=${2:-}; shift 2 ;;
            --ready-poll) ready_poll=${2:-}; shift 2 ;;
            --trust-agents) trust_agents=1; shift ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --queue-wait) queue_wait=${2:-}; shift 2 ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --wait-slot)
                wait_slot=1
                case "${2:-}" in
                    ''|*[!0-9]*) shift ;;
                    *) slot_wait=$2; shift 2 ;;
                esac
                ;;
            --keep-warm) keep_warm=1; shift ;;
            --evict-warm) evict_warm=1; shift ;;
            --reuse)
                reuse_name=${2:-}
                [ -n "$reuse_name" ] || die "start: --reuse must name a session"
                shift 2
                ;;
            --dry-run) dry=1; shift ;;
            --no-start) nostart=1; shift ;;
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --model)
                model_want=${2:-}
                [ -n "$model_want" ] || die "start: --model must name a model"
                shift 2
                ;;
            -h|--help) usage; exit 0 ;;
            *) die "start: unsupported argument: $1" ;;
        esac
    done

    case "$issue" in
        ''|*[!0-9]*) die "start: --issue must be a number" ;;
    esac
    name=${name:-"issue-$issue"}
    branch=${branch:-"issue/$issue"}
    pr_base=${pr_base:-$base}
    valid_name "$name" || die "start: name may only contain letters, digits, _ and -"
    [ -n "$branch" ] || die "start: branch is empty"
    [ -n "$pr_base" ] || die "start: --pr-base is empty"
    is_num "$idle" || die "start: --idle-seconds must be a number"
    is_num "$poll" || die "start: --poll must be a number"
    is_num "$ready_timeout" || die "start: --ready-timeout must be a number of seconds"
    [ "$ready_timeout" -ge 1 ] || die "start: --ready-timeout must be at least 1 second"
    is_duration "$ready_poll" || die "start: --ready-poll must be a positive number of seconds"
    is_num "$submit_timeout" || die "start: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] || die "start: --submit-timeout must be at least 1 second"
    is_num "$queue_wait" ||
        die "start: --queue-wait must be a number of seconds (0 switches at once)"
    case "$model_want" in
        *$'\n'*|*$'\t'*) die "start: --model must be one line" ;;
    esac
    if [ "$autostop" = 0 ] && { [ "$idle_set" = 1 ] || [ "$poll_set" = 1 ]; }; then
        die "start: --idle-seconds and --poll require --auto-stop"
    fi
    is_num "$max_sessions" || die "start: --max-sessions must be a number"
    case "$record_want" in
        auto|builtin|off) ;;
        *) die "start: --record must be auto, builtin or off" ;;
    esac
    is_num "$record_max" || die "start: --record-max-bytes must be a number"
    [ "$record_max" -gt 0 ] ||
        die "start: --record-max-bytes must be greater than zero"
    if [ "$max_sessions" = 0 ] && [ "$wait_slot" = 1 ]; then
        die "start: --wait-slot needs --max-sessions N (nothing to wait for otherwise)"
    fi
    case "$claims_want" in
        *$'\n'*) die "start: --claims must be one line" ;;
    esac
    if [ -n "$claims_want" ]; then
        while IFS= read -r claim_path; do
            [ -n "$claim_path" ] || continue
            case "$claim_path" in
                /*) die "start: --claims paths must be relative to the repository: $claim_path" ;;
            esac
            claims_paths+=("$claim_path")
        done < <(claims_paths_parse "$claims_want")
        [ "${#claims_paths[@]}" -gt 0 ] ||
            die "start: --claims must name at least one path"
    fi
    if [ "${#claims_paths[@]}" -gt 0 ] &&
        { [ -n "$slot_want" ] || [ -n "$reuse_name" ]; }; then
        die "start: --claims is not supported with --slot or --reuse"
    fi
    valid_name "$reuse_name" 2>/dev/null || [ -z "$reuse_name" ] ||
        die "start: --reuse name may only contain letters, digits, _ and -"
    # The environment switch is for a shell that always wants the lock on a
    # phone, so every launch does not have to repeat the flag.
    [ "${FREEBUFF_WAKE_LOCK:-}" != 1 ] || wake_lock=1

    # `start --slot N --issue N` is the pool's one-line form: it creates the
    # slot if it is missing and hands the launch to pool assign, which keeps
    # the session's cwd fixed and swaps the branch in place (#131).
    if [ -n "$slot_want" ]; then
        is_num "$slot_want" || die "start: --slot must be a number"
        [ "$slot_want" -ge 1 ] || die "start: --slot must be at least 1"
        local -a pool_flags=(--issue "$issue")
        [ "$branch_set" = 0 ] || pool_flags+=(--branch "$branch")
        [ "$base_set" = 0 ] || pool_flags+=(--base "$base")
        [ "$name_set" = 0 ] || pool_flags+=(--name "$name")
        [ -z "$prompt_text" ] || pool_flags+=(--prompt "$prompt_text")
        [ -z "$pr_base" ] || pool_flags+=(--pr-base "$pr_base")
        [ "$no_gh" = 0 ] || pool_flags+=(--no-gh)
        [ "$dry" = 0 ] || pool_flags+=(--dry-run)
        [ "$max_sessions" = 0 ] || pool_flags+=(--max-sessions "$max_sessions")
        pool_flags+=(--submit-timeout "$submit_timeout" --poll "$ready_poll")
        pool_assign "${SLOT_PREFIX}${slot_want}" "${pool_flags[@]}"
        return 0
    fi

    # --reuse is the warm pool's consumer: it assigns this brief to the live
    # session instead of spending a worktree and an admission. It is the same
    # contract as the reuse command, so it requires the issue and the branch
    # the worktree was launched with; the handler below sends nothing itself.
    if [ -n "$reuse_name" ]; then
        wt="$ROOT/.worktrees/$reuse_name"
        [ -d "$wt" ] ||
            die "start: --reuse $reuse_name has no worktree ($wt)"
        warm_marked "$wt" ||
            die "start: --reuse $reuse_name is not warm (no $WARM_FILE); launch it with --keep-warm first, or use the reuse command directly"
        current_branch=$(worktree_branch "$wt")
        [ "$current_branch" = "$branch" ] ||
            die "start: --reuse $reuse_name is on branch $current_branch, not $branch; a warm session is reused only on the branch it was launched with"
        current_issue=$(worktree_issue "$wt")
        [ "$current_issue" = "$issue" ] ||
            die "start: --reuse $reuse_name belongs to issue #${current_issue:-unknown}, not #$issue; start a new session for #$issue, or reuse the command with --allow-issue-change"
        if [ "$dry" = 1 ]; then
            note "reuse=$reuse_name"
            note "session=fb-$reuse_name"
            note "issue=$issue"
            note "branch=$current_branch"
            note "task=$wt/.task.md"
            return 0
        fi
        local -a reuse_flags=(--issue "$issue" --submit-timeout "$submit_timeout" \
            --poll "$ready_poll" --max-sessions "$max_sessions" \
            --queue-wait "$queue_wait")
        [ -z "$prompt_text" ] || reuse_flags+=(--prompt "$prompt_text")
        [ "$no_gh" = 0 ] || reuse_flags+=(--no-gh)
        reuse "$reuse_name" "${reuse_flags[@]}"
        return 0
    fi

    # A warm hold without a bound is allowed, but it is the case the budget
    # warns about: the session keeps a slot the next launch may need.
    if [ "$keep_warm" = 1 ] && [ "$max_sessions" = 0 ]; then
        note 'warn=keep-warm-without-max-sessions hint=the next launch can still be refused by the vendor; pass --max-sessions N to bound the pool'
    fi

    # A missing command has to be named before a worktree is spent on it, and a
    # client that exists but cannot execute must not look like a slow launch
    # (#98). The check runs for --dry-run too, so the plan is not printed for a
    # start that cannot work; --no-check and FREEBUFF_SKIP_PREFLIGHT=1 keep the
    # old late discovery for a caller that knows its environment. freebuff is
    # only needed by a launch, gh only when this run mirrors the issue.
    if [ "$no_check" = 0 ] && [ "${FREEBUFF_SKIP_PREFLIGHT:-}" != 1 ]; then
        local -a checks=(tmux stty git)
        [ "$nostart" = 1 ] || checks=(tmux freebuff stty git)
        [ "$no_gh" = 1 ] || checks+=(gh)
        preflight "${checks[@]}"
    fi

    local slug wt session result
    slug=$(repo_slug || true)
    wt="$ROOT/.worktrees/$name"
    session="fb-$name"
    result="$wt/$RESULT_FILE"
    # `auto` is resolved once, before a worktree is spent, so the dry-run plan
    # names the recorder that would actually run.
    record_mode=$(record_mode_resolve "$record_want")
    # An installed recorder this tool cannot use is named, never silently
    # swapped: the line says why the vendor wrapper was not put around the
    # client. It is derived here because the resolver runs in a subshell.
    if [ "$record_mode" = builtin ] && [ "$record_want" != builtin ] &&
        [ -n "$(asciinema_bin)" ]; then
        RECORD_FALLBACK=1
    fi
    # The brief and its identity are known before anything is created, so a
    # duplicate is a hard error rather than a spent worktree and a strike.
    sent=$(compose_brief "$name" "$branch" "$wt" "$issue" "$prompt_text")
    brief_hash_value=$(brief_hash "$sent")
    jitter_max=$(brief_jitter_max "$max_sessions")
    # A launch can race another client's boot, not only a send (#138): two
    # cold clients started in the same second left the second pane drawn and
    # its tty canonical until the readiness gate gave up. The send already
    # jitters by --max-sessions, so the launch gets the same bound, but only
    # while a live session has not proven its own submission yet. A session
    # that has been running for hours is not racing this one and delays
    # nothing.
    live_before=$(booting_session_count)
    launch_slots=$max_sessions
    if [ "$live_before" -gt "$launch_slots" ]; then
        launch_slots=$((live_before + 1))
    fi
    if [ "$live_before" -gt 0 ]; then
        launch_jitter_max=$(brief_jitter_max "$launch_slots")
    fi

    if [ -z "$title" ] || [ -z "$url" ]; then
        if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            local meta
            meta=$("${GH_BIN:-gh}" issue view "$issue" -R "$slug" \
                --json title,url --jq '[.title,.url]|@tsv' 2>/dev/null || true)
            if [ -n "$meta" ]; then
                title=${title:-${meta%%$'\t'*}}
                url=${url:-${meta#*$'\t'}}
            fi
        fi
        title=${title:-"issue #$issue"}
        url=${url:-"https://github.com/${slug:-owner/repo}/issues/$issue"}
    fi

    if [ "$dry" = 1 ]; then
        note "worktree=$wt"
        note "branch=$branch"
        note "base=$base"
        [ "$pr_base" = "$base" ] || note "pr_base=$pr_base"
        note "session=$session"
        note "task=$wt/.task.md"
        note "result=$result"
        root=$(root_state)
        note "root=$root"
        [ "$root" = clean ] ||
            note "hint=a run edits its worktree (.worktrees/$name), not $ROOT"
        if [ "${#claims_paths[@]}" -gt 0 ]; then
            if [ -n "$(claims_bin)" ]; then
                note "claims=check files=${#claims_paths[@]}"
            else
                note 'claims=skipped reason=no-concord'
            fi
        fi
        if [ "$record_mode" = off ]; then
            note 'record=off'
        else
            note "record=$record_mode file=$wt/$RECORD_FILE max_bytes=$record_max"
            [ "$RECORD_FALLBACK" = 0 ] || note 'record=fallback reason=asciinema'
        fi
        note "brief_hash=$brief_hash_value"
        note "brief_chars=${#sent}"
        [ "$jitter_max" = 0 ] || note "jitter_max=${jitter_max}s"
        [ "$launch_jitter_max" = 0 ] ||
            note "launch_jitter_max=${launch_jitter_max}s booting=$live_before"
        note "ready_timeout=${ready_timeout}s ready_poll=${ready_poll}s"
        note "trust_agents=$([ "$trust_agents" = 1 ] && printf yes || printf no)"
        if [ -n "$model_want" ]; then
            note "model=$model_want"
            note "model_key=$(model_settings_path)"
        elif model_memory_free_any; then
            note 'model=auto prefer=remembered-free'
        elif model_memory_any; then
            # The live launch prefers a clean zero-hour entry; the plan can only
            # name the preference, because the picker needs a session.
            note 'model=auto prefer=clean-zero-hour'
        fi
        note "submit_timeout=${submit_timeout}s"
        note "queue_wait=${queue_wait}s"
        [ "$wake_lock" = 0 ] || note 'wake_lock=requested'
        note "tmux=${FREEBUFF_TMUX:-tmux} -x $COLS -y $ROWS -c $wt"
        if [ "$autostop" = 1 ]; then
            note "autostop=yes idle_seconds=$idle poll=$poll"
        fi
        if [ "$max_sessions" -gt 0 ]; then
            note "max_sessions=$max_sessions live=$(live_session_count) wait_slot=$wait_slot"
        fi
        [ "$keep_warm" = 0 ] || note 'keep_warm=yes'
        [ "$evict_warm" = 0 ] || note 'evict_warm=yes'
        return 0
    fi

    # Concord is optional. When --claims names the paths this session means
    # to edit, check them before a worktree is spent: a path an active task
    # already claims fails the launch with that task named, and a missing
    # Concord is one skipped line that changes nothing else (#69). --dry-run
    # returned above, so it only names the check it would run.
    if [ "${#claims_paths[@]}" -gt 0 ]; then
        claims_check "$ROOT" "${claims_paths[@]}" || claims_rc=$?
        if [ "$claims_rc" -eq 1 ]; then
            die "start: an active Concord task already claims one of these paths (see claimant); nothing was created"
        fi
    fi

    # The account's own usage is one GET away (#124), so an empty budget is
    # known before a worktree is spent. That is not a refusal any more (#259):
    # a zero-hour model still takes the brief, so the launch goes ahead and
    # the model choice below is required instead of being a preference. An
    # absent token, an absent curl or a server that does not answer is never a
    # reason to block a launch; those keep the pane-side refusal below.
    if [ "$nostart" = 0 ] && [ -z "$model_want" ] && account_read &&
        [ "$ACCOUNT_REMAINING" = 0 ]; then
        hours_empty=1
        note "hours=$ACCOUNT_HOURS"
        [ -z "$ACCOUNT_RESET" ] || note "reset=$ACCOUNT_RESET"
        note 'hours_empty=yes want=zero-hour'
    fi

    # Every session shares one account, so a launch is pointless while the
    # limit is reached: the pane stops on the overlay and never takes input.
    # Check before spending a worktree, and wait for a slot if asked.
    if [ "$max_sessions" -gt 0 ]; then
        local live deadline capacity_tmux held
        live=$(live_session_count)
        # Eviction is opt-in and only from the pool: a warm session whose hour
        # has expired first, then the one with the least remaining time. A
        # working session is never a candidate, and a plain run that was not
        # marked warm is never touched. --no-start needs no slot, so it never
        # kills anything.
        if [ "$live" -ge "$max_sessions" ] && [ "$evict_warm" = 1 ] &&
            [ "$nostart" = 0 ]; then
            capacity_tmux=$(tmux_bin 2>/dev/null || true)
            while [ "$live" -ge "$max_sessions" ] && [ -n "$capacity_tmux" ]; do
                warm_evict_one "$capacity_tmux" || break
                note "evicted=fb-$WARM_EVICT_NAME reason=$WARM_EVICT_REASON"
                live=$(live_session_count)
            done
        fi
        if [ "$live" -ge "$max_sessions" ]; then
            if [ "$wait_slot" = 0 ]; then
                held=$(finished_live_names "${capacity_tmux:-}")
                [ -z "$held" ] || note "holding_slot=$held"
                die "start: $live fb-* session(s) already live (--max-sessions $max_sessions); stop one, pass --evict-warm to stop a warm one, or pass --wait-slot. Nothing was created."
            fi
            deadline=$(( $(date +%s) + slot_wait ))
            note "waiting-for-slot=yes live=$live max=$max_sessions timeout=${slot_wait}s"
            while [ "$live" -ge "$max_sessions" ]; do
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    die "start: still $live fb-* session(s) after ${slot_wait}s; nothing was created"
                fi
                sleep 5
                live=$(live_session_count)
                note "waiting-for-slot=yes live=$live"
            done
            note "slot-free=yes live=$live"
        fi
    fi

    if [ -e "$wt" ]; then
        die "start: worktree already exists: $wt (try status $name)"
    fi
    if git -C "$ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
        # A leftover branch is a decision, not a dead end: a finished run that
        # was never merged, an abandoned attempt and a worktree still checked
        # out are three different next steps. Name the tip and the worktree
        # that holds it, in one `worktree list` pass.
        tip=$(git -C "$ROOT" rev-parse --short "$branch" 2>/dev/null || true)
        holder=$(git -C "$ROOT" worktree list --porcelain 2>/dev/null |
            awk -v want="refs/heads/$branch" '
                /^worktree / { path = substr($0, 10); next }
                $0 == "branch " want { print path; exit }')
        detail="tip ${tip:-?}"
        [ -z "$holder" ] || detail="$detail, checked out in $holder"
        die "start: branch already exists: $branch ($detail); finish or merge it, or resume the session that holds it. Nothing was created."
    fi
    if ! git -C "$ROOT" rev-parse --verify "$base^{commit}" >/dev/null 2>&1; then
        die "start: base ref not found: $base"
    fi

    # A brief already sent inside the ledger window is a hard error: the
    # vendor reads it as scripted use and answers with a strike. --no-start
    # sends nothing, so it has nothing to refuse.
    [ "$nostart" = 1 ] || refuse_sent_brief "$brief_hash_value"

    ensure_excludes
    mkdir -p "$ROOT/.worktrees"
    git -C "$ROOT" worktree add -b "$branch" "$wt" "$base" >/dev/null

    if [ -n "$sdk_dir" ]; then
        printf 'sdk.dir=%s\n' "$sdk_dir" >"$wt/local.properties"
    elif [ -f "$ROOT/local.properties" ]; then
        cp "$ROOT/local.properties" "$wt/local.properties"
    fi

    if [ -n "$task_file" ]; then
        [ -f "$task_file" ] || die "start: task file not found: $task_file"
        cp "$task_file" "$wt/.task.md"
    else
        write_task "$wt/.task.md" "$slug" "$issue" "$title" "$url" "$branch" "$base" "$pr_base"
    fi
    # The paths were checked above; this is what makes the agent claim the
    # same ones, so the next session's check names this task (#69).
    if [ "${#claims_paths[@]}" -gt 0 ]; then
        claims_task_note "$wt/.task.md" "${claims_paths[@]}"
    fi

    note "created=$wt"
    [ "$RECORD_FALLBACK" = 0 ] ||
        ready_note "$wt" 'record=fallback reason=asciinema'
    note "branch=$branch"
    [ "$pr_base" = "$base" ] || note "pr_base=$pr_base"
    note "task=$wt/.task.md"
    note "result=$result"

    if [ "$nostart" = 1 ]; then
        [ -z "$model_want" ] ||
            note "model=$model_want applied=no (--no-start launches no session)"
        return 0
    fi

    local tmux fb cmd
    tmux=$(tmux_bin) || die "start: tmux not found; install tmux or set FREEBUFF_TMUX"
    fb=$(freebuff_bin) || die "start: freebuff not found; set FREEBUFF_BIN"
    # The lock is asked for after the preflight and before tmux starts, so the
    # server it is meant to protect is never launched without it. The result is
    # recorded for status and sessions; it is never fatal and never released.
    if [ "$wake_lock" = 1 ]; then
        wake_lock_acquire "$wt" || true
    fi
    # Never pass --trust-agents unless asked: it loads repository-supplied
    # agent files and mcp.json with the user's permissions. A worktree that
    # needs it says so through the trust prompt, which start reports below.
    if [ "$trust_agents" = 1 ]; then
        printf -v cmd 'TERM=xterm-256color %q --cwd %q --trust-agents' "$fb" "$wt"
    else
        printf -v cmd 'TERM=xterm-256color %q --cwd %q' "$fb" "$wt"
    fi
    # The client's own stderr is kept in the worktree, not only on the pane: a
    # client that dies at once takes its pane with it, and a refusal that can
    # quote `error: ...` names the cause instead of the elapsed time (#349).
    printf -v cmd '%s 2> %q' "$cmd" "$wt/$CLIENT_ERR_FILE"
    # The vendor recorder wraps the client instead of the pane, so asciinema
    # writes the file itself; the builtin writer is opened on the pane below.
    if [ "$record_mode" = asciinema ]; then
        # --overwrite is refused alongside --append by asciinema 3, and a new
        # worktree has no cast to replace, so the recorder only ever appends.
        printf -v cmd '%q rec --append %q -c %q' \
            "$(asciinema_bin)" "$wt/$RECORD_FILE" "$cmd"
    fi
    # #311/#319: the session inherits the CI-only suite policy, and every
    # test area refuses without --local-ok, not only a run through the
    # runners. Set after the recorder wrapped the client, so the variable
    # reaches Freebuff itself.
    if [ "$no_local_suite" = 1 ]; then
        printf -v cmd 'FREEBUFF_SUITE_CI_ONLY=1 %s' "$cmd"
        ready_note "$wt" 'suite_policy=ci-only'
    fi
    # Stagger the launch itself, not only the send: a second client that
    # reaches tmux in the same second as a booting one is the case #138
    # stopped on, and a retry succeeding seconds later is the proof it is a
    # race. The bound is the one the send uses, and the line is recorded so a
    # launch that then times out shows the delay it already paid.
    if [ "$launch_jitter_max" -gt 0 ]; then
        launch_jitter=$((RANDOM % (launch_jitter_max + 1)))
        ready_note "$wt" "launch_delay=${launch_jitter}s max=${launch_jitter_max}s booting=$live_before"
        sleep "$launch_jitter"
    fi
    "$tmux" new-session -d -s "$session" -x "$COLS" -y "$ROWS" -c "$wt" "$cmd"

    # The cast opens before the TUI is trusted, so the boot frame is part of
    # the evidence. Every failure here is logged and swallowed: a disk that is
    # full or a tmux without pipe-pane must not cost the launch, because the
    # session is still worth running without its recording.
    if [ "$record_mode" != off ]; then
        local record_start_ns record_start_at
        record_start_ns=$(record_ns_now)
        record_start_at=$(date +%s 2>/dev/null || true)
        is_num "$record_start_at" || record_start_at=''
        if record_write_state "$wt" "$record_mode" "$RECORD_FILE" \
            "$record_start_ns" "$record_start_at" '' '' ''; then
            ready_note "$wt" "record=started mode=$record_mode file=$RECORD_FILE max_bytes=$record_max session=$session"
        else
            record_log "$wt" 'stopped reason=state'
        fi
        if [ "$record_mode" = builtin ]; then
            record_geometry "$tmux" "$session"
            if record_header "$wt/$RECORD_FILE" "$RECORD_WIDTH" "$RECORD_HEIGHT"; then
                # tmux keeps a pane's pipe registration for the life of the
                # session and `-o` only opens when none is set, so a session
                # name reused after a crash can still be piped to a command
                # that died. The stale pipe is closed first, and a close that
                # fails is named rather than swallowed (#199).
                record_detach "$tmux" "$session" ||
                    record_log "$wt" 'stopped reason=pipe-stale'
                pipe_cmd=$(printf '%q --root %q record-writer --file %q --start-ns %q --max-bytes %q --worktree %q' \
                    "$(tool_path)" "$ROOT" "$wt/$RECORD_FILE" \
                    "$record_start_ns" "$record_max" "$wt")
                "$tmux" pipe-pane -o -t "$session" "$pipe_cmd" 2>/dev/null ||
                    record_log "$wt" 'stopped reason=pipe-pane'
            else
                record_log "$wt" 'stopped reason=cast'
            fi
        fi
    fi

    wait_ready "$tmux" "$session" "$wt" "$ready_timeout" "$ready_poll" || ready_rc=$?
    if [ "$ready_rc" -eq 2 ]; then
        # The concurrent-session overlay is a refusal, not a slow start. Its
        # Enter key takes over another live session, so no keys are typed at
        # all; the worktree and the sentence are kept so status reports refused
        # until stop. The hours overlay is different (#259): Escape only
        # dismisses it, and the model choice below switches to a zero-hour
        # model before the brief, so the launch can still proceed.
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        # One concurrent session per model (#304). The vendor's "in use
        # elsewhere" overlay is narrower than the account-wide limit and it is
        # not a refusal of the brief: another session already holds this
        # model, and the same text runs on a different one. Its Enter moves
        # the session here and stops the other instance, so nothing is typed
        # and no .refusal is written; both ways out are named instead.
        if printf '%s\n' "$pane" | grep -qiE "$MODEL_BUSY_RE"; then
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note 'refused=yes'
            note "session=$session"
            note 'refusal=model-busy'
            note 'sent=no'
            record_log "$wt" 'refusal=model-busy sent=no'
            die "spawn-freebuff-agent: another session is already on this model: one concurrent session per model is allowed, and that model is in use (no keys typed; the overlay's Enter would move the session here and stop the other one). Stop the session holding it (sessions lists the live ones, stop NAME ends one), or start this launch with --model NAME for a free model. Worktree kept at $wt"
        fi
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the launch'
        if refusal_is_hours "$refusal"; then
            hours_from=$(model_refused_names "$pane" | head -n 1)
            model_refusal_note "$pane" || true
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            hours_polls=$(ready_polls "$ready_timeout" "$ready_poll")
            hours_i=0
            while [ "$hours_i" -lt "$hours_polls" ]; do
                pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
                if composer_cleared "$pane" &&
                    composer_line "$pane" | grep -qF 'Enter a coding task'; then
                    break
                fi
                hours_i=$((hours_i + 1))
                sleep "$ready_poll"
            done
            if [ "$hours_i" -ge "$hours_polls" ]; then
                "$tmux" kill-session -t "$session" 2>/dev/null || true
                note "session=$session"
                note 'hours=left'
                note 'model=none'
                note 'reason=draft-dirty'
                note 'sent=no'
                die "start: the hours overlay in $session did not clear the composer after Escape; stopped it, worktree kept ($wt)."
            fi
            # Escape settled the composer, so readiness is satisfied: the
            # overlay was the refusal, not a slow TUI. Without this reset the
            # generic ready-failure branch below would kill the session the
            # recovery just cleared (#259).
            ready_rc=0
            hours_recover=1
            ready_note "$wt" "hours=left from=${hours_from:--} steps=esc elapsed=$(ready_elapsed "$((hours_i + 1))" "$ready_poll")s session=$session"
        else
            refusal_record "$wt" "$refusal"
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note "session=$session"
            refusal_notes "$refusal" "$pane" "$tmux" "$session"
            note "refusal=$refusal"
            note 'sent=no'
            die "start: Freebuff refused the launch before the brief was sent: $refusal (no keys typed; worktree kept at $wt)"
        fi
    fi
    if [ "$ready_rc" -eq 3 ]; then
        # The trust gate is a user decision about repository-supplied code.
        # Nothing is answered: name the directory and both ways to proceed,
        # then stop the session so it cannot sit on the prompt forever.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        trust_dir="$wt/.agents"
        if [ ! -d "$trust_dir" ] && [ -d "$ROOT/.worktrees/.agents" ]; then
            trust_dir="$ROOT/.worktrees/.agents"
        fi
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=trust-prompt elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session dir=$trust_dir"
        note "session=$session"
        note 'trust_prompt=yes'
        note "trust_dir=$trust_dir"
        note 'sent=no'
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        if [ "$trust_agents" = 1 ]; then
            die "start: Freebuff stopped at its trust prompt for $trust_dir in $session even though --trust-agents was passed; it did not load repository-supplied agent files. No key was typed; stopped it, worktree kept ($wt)."
        fi
        die "start: Freebuff stopped at its trust prompt for $trust_dir in $session: it loads repository-supplied .agents files and mcp.json only after that directory is trusted. Answer y once in an interactive launch in $wt (freebuff --cwd $wt), or rerun start with --trust-agents to load it without asking. No key was typed; stopped it, worktree kept ($wt)."
    fi
    if [ "$ready_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        printf '%s\n' '--- last pane lines ---'
        printf '%s\n' "$pane"
        # The session is stopped below, so this frame is the last evidence of
        # why it never took input. Record it, with the stty reading in the
        # timeout lines, so the next occurrence is diagnosable after the
        # terminal is gone (#138; the first two left nothing in the log).
        ready_pane_dump "$wt" "$pane"
        # A pane that never reached raw input can never accept the brief, so it
        # is dead weight. Kill only the session; the worktree and branch stay.
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        case "$READY_REASON" in
            stty)
                # Name the binary, the tty and its own error: a toybox stty
                # without -F, or a pty this user cannot open, is not a slow
                # cold start and must not read as one.
                ready_note "$wt" "ready=no reason=stty elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=$READY_TTY command=$READY_STTY error=$READY_ERROR"
                die "start: raw-mode check failed in $session after ${READY_ELAPSED}s: tty=$READY_TTY command=$READY_STTY -a -F $READY_TTY error=$READY_ERROR; stopped it, worktree kept ($wt). Set FREEBUFF_STTY to a GNU stty if this one does not support -F."
                ;;
            no-tty)
                ready_note "$wt" "ready=no reason=no-tty elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session"
                die "start: tmux reported no pane tty for $session after ${READY_ELAPSED}s (tmux display-message -p '#{pane_tty}'); stopped it, worktree kept ($wt)."
                ;;
            no-session)
                # A client that dies at once is not a slow one (#349): every
                # launch shares one account and its admission lock, so another
                # live session is the usual cause and is named here instead of
                # left for the operator to find with tmux. The tmux pane died
                # with the client, so the sentence it printed is read from the
                # stderr the launch redirected into the worktree, and a checkout
                # that could not be read is named as the other cause.
                others=$("$tmux" list-sessions -F '#{session_name}' 2>/dev/null |
                    grep '^fb-' | grep -vx "$session" | tr '\n' ',' |
                    sed 's/,$//' || true)
                client=''
                if [ -f "$wt/$CLIENT_ERR_FILE" ]; then
                    client=$(sed -n 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d; p; q' \
                        "$wt/$CLIENT_ERR_FILE" 2>/dev/null || true)
                fi
                cause=''
                hint=''
                case "$client" in
                    *'Transport endpoint is not connected'*|\
                    *'cannot access parent directories'*|*getcwd:*)
                        cause=worktree-unreadable
                        hint="the checkout $wt could not be read at startup (a dropped mount does this); retry once it is back"
                        ;;
                    '')
                        ;;
                    *)
                        cause=client-error
                        ;;
                esac
                if [ -z "$hint" ] && [ -n "$others" ]; then
                    hint="freebuff admits one interactive client per account, so stop $others first (stop ${others%%,*}) or retry"
                fi
                ready_note "$wt" "ready=no reason=no-session elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session${others:+ others=$others}${cause:+ cause=$cause}${client:+ client=$client}"
                die "start: session $session exited before it reached raw input after ${READY_ELAPSED}s${client:+ — the client printed: $client}.${hint:+ ${hint};} stopped it, worktree kept ($wt)."
                ;;
            canonical-drawn)
                # The pane is drawn and its tty never went raw: a brief typed
                # here is line-buffered, not submitted, and the deadline is
                # not the problem. Name the race and the retry instead of
                # sending the operator back to --ready-timeout.
                ready_note "$wt" "ready=timeout reason=canonical-drawn elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=$READY_TTY stty_out=$READY_STTY_OUT retry=safe"
                die "start: the TUI is drawn in $session but its tty never left canonical mode after ${READY_ELAPSED}s (tty=$READY_TTY, stty: $READY_STTY_OUT): the resting prompt is on screen, yet a brief typed there would be line-buffered rather than submitted. A client that came up while another one was booting is the usual cause — every launch shares one account and its admission lock, and a retry seconds later usually clears it — and a larger --ready-timeout cannot fix a pane that is already drawn. Nothing was typed and the worktree is kept ($wt); retry=safe: launch the same issue under another --name, or remove that worktree and branch first."
                ;;
            *)
                ready_note "$wt" "ready=timeout elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=${READY_TTY:-none} stty_out=${READY_STTY_OUT:-none} retry=safe"
                die "start: TUI did not reach raw input in $session after ${READY_ELAPSED}s (--ready-timeout $ready_timeout, --ready-poll $ready_poll); stopped it, worktree kept ($wt). A cold first launch can need a larger --ready-timeout. Nothing was typed, so retry=safe: launch the same issue under another --name, or remove the kept worktree and branch first."
                ;;
        esac
    fi

    # A model the remembered set saw queueing today is not an equal choice at
    # launch time (#269). With no --model the launch prefers a zero-hour entry
    # the set does not remember queueing, using the same picker walk as every
    # other switch. This is a preference, not a gate: a launch that cannot
    # make the switch goes ahead on the client's own model, because losing the
    # worktree over a preference would cost more than the queue it avoids.
    # The set's free entry is preferred (#259), then a clean one (#269). An
    # hours-empty budget or an hours overlay makes the choice required: there
    # is nothing to send on the client's default model. Otherwise it stays a
    # preference, because losing the worktree over a preference costs more
    # than the queue it avoids.
    if [ -z "$model_want" ] && [ "$nostart" = 0 ] &&
        { model_memory_free_any || model_memory_any ||
            [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; }; then
        if ! model_key_take "$wt"; then
            ready_note "$wt" "model=none reason=key-lock detail=$MODEL_KEY_ERROR session=$session"
            if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                "$tmux" kill-session -t "$session" 2>/dev/null || true
                note "session=$session"
                note 'model=none'
                note 'sent=no'
                die "start: no zero-hour model could be chosen because the client's model key is locked ($MODEL_KEY_ERROR); stopped it, worktree kept ($wt)."
            fi
        else
            trap 'model_key_put_back "${wt-}"' EXIT
            if model_choose "$tmux" "$session" "$wt" ''; then
                model_source=picker
                model_memory_free "$MODEL_RESOLVED" && model_source=remembered
                ready_note "$wt" "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE") queue=clean source=$model_source elapsed=${PICKER_ELAPSED}s session=$session"
            elif [ "$MODEL_NO_TARGET" = 1 ]; then
                # Every zero-hour entry is remembered as queued or costing
                # hours. Name that rather than pretending the launch has no
                # model. A preference lets the client's default take the
                # brief; an empty budget cannot.
                ready_note "$wt" "model=none reason=no-zero-hour session=$session"
                if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                    "$tmux" kill-session -t "$session" 2>/dev/null || true
                    note "session=$session"
                    note 'model=none'
                    note "model_error=$MODEL_ERROR"
                    note 'sent=no'
                    die "start: no zero-hour model is available (every free entry is remembered queueing or costing hours); stopped it, worktree kept ($wt)."
                fi
            else
                ready_note "$wt" "model=none reason=picker detail=$MODEL_ERROR session=$session"
                if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                    "$tmux" kill-session -t "$session" 2>/dev/null || true
                    note "session=$session"
                    note 'model=none'
                    note "model_error=$MODEL_ERROR"
                    note 'sent=no'
                    die "start: no zero-hour model could be chosen ($MODEL_ERROR); stopped it, worktree kept ($wt)."
                fi
            fi
        fi
    fi

    # The model is chosen before the brief is typed. A launch that lands on a
    # model whose hour costs two is exactly what #125 exists to stop, and the
    # picker is the only switch the client offers. A choice that cannot be
    # made or confirmed sends no brief: the session is stopped and the
    # worktree kept, like every other failed launch.
    if [ -n "$model_want" ]; then
        # The switch writes the client's one model key, so it runs under a
        # lock every launch shares and the key this launch found is put back
        # afterwards (#134). A lock that cannot be taken switches nothing.
        if ! model_key_take "$wt"; then
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note "session=$session"
            note "model_want=$model_want"
            note "model_key=$MODEL_KEY_ERROR"
            note 'sent=no'
            die "start: could not isolate the client's model key for '$model_want': $MODEL_KEY_ERROR. Nothing was switched or sent; stopped it, worktree kept ($wt)."
        fi
        # Every way out of start from here puts the key back, including the
        # dies below: a launch that fails after the switch must not leave the
        # client's key on a model it never ran.
        trap 'model_key_put_back "${wt-}"' EXIT
        if ! model_choose "$tmux" "$session" "$wt" "$model_want"; then
            pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note "session=$session"
            note "model_want=$model_want"
            note "model_error=$MODEL_ERROR"
            note 'sent=no'
            printf '%s\n' '--- pane lines the check read ---'
            printf '%s\n' "$pane"
            die "start: could not choose model '$model_want' in $session: $MODEL_ERROR. No brief was sent; stopped it, worktree kept ($wt)."
        fi
        # The picker's own price line is the answer to whether this run spends
        # hours: `free` means it printed no multiplier under the entry.
        ready_note "$wt" "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE") elapsed=${PICKER_ELAPSED}s session=$session"
        # What the switch wrote, for the same reason the snapshot is recorded:
        # the pair is what makes a key left behind visible after the fact.
        model_key_set=$(model_key_value "$(model_settings_path)")
        ready_note "$wt" "model_key=set value=${model_key_set:-none}"
        # The rate and the budget are both known now (#133), so a switch onto
        # a model the remaining hours cannot pay for is refused here, before
        # the brief is typed, instead of spending a submit to learn what the
        # account already said. The budget is the account's figure when it
        # answers and the picker's own `N/M hours remaining` line when it
        # does not; the rate is the account's prices map when it names this
        # model and the picker's own price line when it does not. A model
        # that spends none of the budget always passes, and an unknown budget
        # never blocks a launch.
        if hours_remaining "$MODEL_FRAME"; then
            model_cost_hours "$MODEL_RESOLVED" "$MODEL_PRICE" || true
            if [ -n "$MODEL_COST_HOURS" ] &&
                hours_over_budget "$MODEL_COST_HOURS" "$REMAINING_HOURS"; then
                # The entries the budget can pay for, from the frame the
                # switch already read: naming them costs no keys.
                fits=$(model_fit_names "$MODEL_FRAME" "$REMAINING_HOURS" |
                    head -n 5 |
                    awk 'NR > 1 { printf ", " } { printf "%s", $0 }' || true)
                "$tmux" kill-session -t "$session" 2>/dev/null || true
                ready_note "$wt" "refused=hours want=$MODEL_RESOLVED cost=${MODEL_COST_HOURS}h remaining=$REMAINING_HOURS source=$REMAINING_SOURCE"
                note "session=$session"
                note 'refused=hours'
                note "hours=$REMAINING_SHOWN"
                if [ "$REMAINING_SOURCE" = account ] && [ -n "$ACCOUNT_RESET" ]; then
                    note "reset=$ACCOUNT_RESET"
                fi
                note "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE")"
                note "model_hours=$MODEL_COST_HOURS remaining=$REMAINING_HOURS source=$REMAINING_SOURCE"
                if [ -n "$fits" ]; then
                    note "hint=launch one of: $fits"
                else
                    note "hint=$(basename "$0") models --free lists the entries that spend no hours"
                fi
                note 'sent=no'
                die "start: an hour on $MODEL_RESOLVED costs $MODEL_COST_HOURS and only $REMAINING_HOURS are left ($REMAINING_SHOWN, source=$REMAINING_SOURCE); no brief was sent${fits:+ — launch one of: $fits}. Stopped it, worktree kept ($wt)."
            fi
        fi
    fi

    # A brief that is byte-identical across sessions reads as scripted use to
    # the vendor, which refuses the message and counts a strike. `sent` was
    # composed from the session, branch, worktree and issue, and its hash
    # cleared the ledger above, so this exact text has not been sent recently.
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        note "jitter=${jitter}s max=${jitter_max}s"
        sleep "$jitter"
    fi
    # The chat title before the send is the baseline the proof compares
    # against; `Chat: New chat` becoming the task's name is one of the two
    # ways a swallowed Enter is told apart from an accepted one.
    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$sent"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    # The Enter is not proof. A pane that is ready can still swallow it: the
    # composer clears and the session sits at the idle prompt with no turn,
    # which used to print started=yes. Wait for the input line to clear and
    # for the turn to begin (or the title to change), bounded by
    # --submit-timeout. Nothing is retyped: a brief that cannot be proven is
    # reported, not doubled.
    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$ready_poll" || submit_rc=$?
    if [ "$submit_rc" -eq 0 ]; then
        # A queued brief is not a running agent (#267), so the launch gets the
        # same bounded policy as send: wait, leave the model within the shared
        # budget, or print the verdict. The brief is HELD and re-sent by the
        # switch, and the session is kept either way: the message is parked,
        # not lost, so stopping it would be the only worse answer.
        QUEUE_LEFT=0
        queue_rc=0
        queue_policy "$tmux" "$session" "$name" "$sent" \
            "$submit_timeout" "$ready_poll" "$queue_wait" || queue_rc=$?
        case "$queue_rc" in
            0) [ "$QUEUE_LEFT" = 0 ] || SUBMIT_PROOF=turn-began ;;
            *) SUBMIT_PROOF=queued ;;
        esac
    fi
    if [ "$submit_rc" -eq 2 ]; then
        # The vendor's anti-automation answer arrives as a finished turn, not
        # as chrome: the sentence is above the resting prompt and the session
        # looks idle. An hours refusal is recoverable (#259): the charged
        # model is left for a zero-hour one and the same brief is sent again,
        # proven before the launch calls itself started. Any other refusal is
        # recorded and stopped as before.
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        if refusal_is_hours "$refusal"; then
            if model_key_ensure "$wt"; then
                trap 'model_key_put_back "${wt-}"' EXIT
                hours_rc=0
                hours_leave "$tmux" "$session" "$name" "$sent" "$model_want" \
                    "$submit_timeout" "$ready_poll" || hours_rc=$?
                model_key_put_back "$wt"
                case "$hours_rc" in
                    0)
                        submit_rc=0
                        SUBMIT_PROOF=turn-began
                        ;;
                    2)
                        submit_rc=0
                        SUBMIT_PROOF=queued
                        QUEUE_LEFT=0
                        queue_rc=0
                        queue_policy "$tmux" "$session" "$name" "$sent" \
                            "$submit_timeout" "$ready_poll" "$queue_wait" || queue_rc=$?
                        case "$queue_rc" in
                            0) [ "$QUEUE_LEFT" = 0 ] || SUBMIT_PROOF=turn-began ;;
                            *) SUBMIT_PROOF=queued ;;
                        esac
                        ;;
                esac
            else
                note "hours=left session=$session model=none switched=no sent=no reason=key-locked detail=$MODEL_KEY_ERROR"
            fi
        fi
    fi
    if [ "$submit_rc" -eq 2 ]; then
        refusal_record "$wt" "$refusal"
        # Reuse the #48 ledger: this exact text was refused, so it must never
        # be typed again, even after it would have aged out of the window.
        brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        note "session=$session"
        refusal_notes "$refusal" "$pane" "$tmux" "$session"
        note "refusal=$refusal"
        # The overlay was already on screen at the first poll, so the window
        # was not spent: name the elapsed time that proved it.
        note "submit_elapsed=${SUBMIT_ELAPSED}s"
        note 'resent=no'
        die "start: Freebuff refused the brief: $refusal (not resent; worktree kept at $wt)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        # The brief was typed but never submitted. A session that looks alive
        # and does nothing is the failure this tool exists to prevent, so say
        # sent=no, show the pane the check read, stop the session and fail.
        # The worktree and branch stay, like every other failed launch.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        ready_note "$wt" "submit=no elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        note "session=$session"
        note 'sent=no'
        note 'submit_proof=none'
        note "submit_elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s"
        note 'resent=no'
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "start: the brief did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --ready-poll $ready_poll): the turn never began and the chat title did not change. No keys were retyped, stopped it, worktree kept ($wt)."
    fi

    # Recorded only once the send is proven, so a launch that was swallowed
    # (text nobody saw) never blocks a deliberate retry with that text.
    brief_ledger_record "$brief_hash_value" "$name" "$branch"
    # A proven turn on a model whose picker line said free is the observation
    # the next launch prefers. The refusal path above recorded the negative
    # observation; this is the positive one, and it never learns a priced model
    # as free.
    model_memory_success "$MODEL_RESOLVED" "$MODEL_PRICE" || true
    ready_note "$wt" "submit=yes proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
    # The first proven submission opens the paid hour. Record the window it
    # bought next to the worktree, so a later reuse knows when /new stops being
    # free instead of assuming 60 minutes from the process start (#129).
    if hour_record "$wt"; then
        ready_note "$wt" "hour=started_at=${HOUR_LOCAL_STARTED_AT:--} ends_at=${HOUR_LOCAL_ENDS_AT:--}"
        note "hour_started_at=${HOUR_LOCAL_STARTED_AT:--}"
        note "hour_ends_at=${HOUR_LOCAL_ENDS_AT:--}"
    fi
    # The hold is written only now: a run that never proved its submission has
    # no hour to keep and no finished slot to protect. The marker is what
    # sessions, gc --keep-warm and a later start --evict-warm read.
    if [ "$keep_warm" = 1 ]; then
        if warm_record "$wt"; then
            ready_note "$wt" "warm=kept until=${HOUR_LOCAL_ENDS_AT:--}"
            note "warm=yes until=${HOUR_LOCAL_ENDS_AT:--}"
        else
            note 'warm=no reason=marker-failed'
        fi
    fi
    # The switch has done its work: the snapshot goes back now, before any
    # later step can fail with the client's key still on this launch's model.
    model_key_put_back "$wt"
    note "session=$session"
    note 'sent=yes'
    note "submit_proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s"
    note "started=yes"
    "$tmux" capture-pane -p -t "$session" -S -8 2>/dev/null || true

    # The issue number is not recoverable from a live session later (the pane
    # shows a prompt, not flags), so it is written next to the worktree here
    # and every later transition reuses it.
    if [ "$no_gh" != 1 ] && [ -n "$issue" ]; then
        printf 'issue=%s\nslug=%s\nbranch=%s\nsession=%s\n' \
            "$issue" "$slug" "$branch" "$session" >"$wt/$GH_STATE_FILE"
        gh_state "$wt" working "🤖 **subagent working** — session \`$session\`, branch \`$branch\`, worktree \`.worktrees/$name\`. The label moves to \`status:blocked\` / \`status:done\` as it runs; \`spawn-freebuff-agent status $name\` is the local view."
    fi

    if [ "$autostop" = 1 ]; then
        local script log watcher_pid
        local -a watcher_flags=(--idle-seconds "$idle" --poll "$poll")
        [ "$keep_warm" = 0 ] || watcher_flags+=(--keep-warm)
        case "$0" in
            */*) script=$(cd "$(dirname "$0")" && pwd)/$(basename "$0") ;;
            *) script=$(command -v "$0" 2>/dev/null || printf '%s' "$0") ;;
        esac
        log="$wt/.supervisor.log"
        # setsid puts the watcher in its own session, so tearing down the
        # caller's process group (a closed terminal, a finished CI step) no
        # longer takes the watcher with it. It is optional; without it nohup
        # still ignores SIGHUP, but the watcher stays in the caller's group.
        if command -v setsid >/dev/null 2>&1; then
            setsid "$script" --root "$ROOT" autostop "$name" \
                "${watcher_flags[@]}" </dev/null >>"$log" 2>&1 &
        else
            nohup "$script" --root "$ROOT" autostop "$name" \
                "${watcher_flags[@]}" </dev/null >>"$log" 2>&1 &
        fi
        watcher_pid=$!
        # watcher_state greps .supervisor.log; a note on stdout would never be
        # seen by sessions or status.
        printf 'autostop=pid:%s\n' "$watcher_pid" >>"$log"
        note "autostop=pid:$watcher_pid"
        note "log=$log"
    fi
}

# ---- resume ----
# The way back into a tree that was stopped before it finished: the same
# worktree on the same branch, appending to the same .supervisor.log, with no
# new worktree and no new branch (#169).
worktree_has_own_commits() {
    # worktree_has_own_commits WORKTREE -> 0 when HEAD carries a commit the
    # base it was cut from does not. The base is the one .task.md records; a
    # custom brief names none, so main and origin/main are the fallback and a
    # tree with neither is treated as having its own work rather than being
    # called empty on a guess.
    local wt=$1 base count candidate
    base=$(launch_base "$wt")
    if [ -z "$base" ]; then
        for candidate in main origin/main; do
            if git -C "$wt" rev-parse --verify --quiet "$candidate^{commit}" >/dev/null 2>&1; then
                base=$candidate
                break
            fi
        done
    fi
    [ -n "$base" ] || return 0
    count=$(git -C "$wt" rev-list --count "$base..HEAD" 2>/dev/null || true)
    is_num "${count-}" || count=0
    [ "$count" -gt 0 ]
}

resume() {
    # resume NAME [--prompt TEXT] -> relaunch the TUI in the worktree that is
    # already there, on the branch it is already on. The brief a resume types
    # is the missing finish rather than the issue again, and the send goes
    # through the same readiness and submission proofs as a launch, so a
    # failed resume is named the same way (ready=no reason=..., sent=no).
    local name="" prompt_text="" no_check=0 new_hour=0 assume_hour=0
    local ready_timeout="$READY_TIMEOUT" ready_poll="$READY_POLL"
    local submit_timeout="$SUBMIT_TIMEOUT" max_sessions=0
    local no_local_suite=0
    local wt session branch tmux fb cmd sent brief_hash_value
    local ready_rc=0 submit_rc=0 pane refusal="" title_before trust_dir
    local generation hour_state jitter_max jitter
    while [ $# -gt 0 ]; do
        case "$1" in
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --new-hour) new_hour=1; shift ;;
            --assume-hour) assume_hour=1; shift ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --ready-timeout) ready_timeout=${2:-}; shift 2 ;;
            --ready-poll) ready_poll=${2:-}; shift 2 ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --no-check) no_check=1; shift ;;
            --no-local-suite) no_local_suite=1; shift ;;
            -h|--help) usage; exit 0 ;;
            -*) die "resume: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "resume: at most one NAME"
                name=$1; shift
                ;;
        esac
    done
    [ -n "$name" ] || die "resume: NAME is required"
    valid_name "$name" || die "resume: invalid name"
    is_num "$ready_timeout" || die "resume: --ready-timeout must be a number of seconds"
    [ "$ready_timeout" -ge 1 ] || die "resume: --ready-timeout must be at least 1 second"
    is_duration "$ready_poll" || die "resume: --ready-poll must be a positive number of seconds"
    is_num "$submit_timeout" || die "resume: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] || die "resume: --submit-timeout must be at least 1 second"
    is_num "$max_sessions" || die "resume: --max-sessions must be a number"

    wt="$ROOT/.worktrees/$name"
    session="fb-$name"
    [ -d "$wt" ] || die "resume: no worktree at $wt (start the issue first)"
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        die "resume: $session is running; use send"
    fi
    branch=$(worktree_branch "$wt")
    # A tree whose branch never left its base and has nothing uncommitted has
    # nothing to finish: typing the brief again would be a second launch of
    # the issue, which the ledger would refuse anyway.
    if [ -z "$(git -C "$wt" status --short 2>/dev/null || true)" ] &&
        ! worktree_has_own_commits "$wt"; then
        die "resume: nothing to resume in $wt: no commit of its own on $branch and a clean tree (the branch is still at its base)"
    fi

    # A relaunch is a new admission, so it is guarded like reuse: an expired
    # window needs an explicit yes, and no window at all is not an open one.
    # The refusal costs no launch and no keystroke.
    account_read >/dev/null 2>&1 || true
    hour_window "$name" 1
    hour_state=$HOUR_STATE
    if [ "$hour_state" = expired ] && [ "$new_hour" = 0 ]; then
        die "resume: the paid hour for $session expired; resuming is a new admission and a new charge. Pass --new-hour to spend one, or start a new session for the next task."
    fi
    if [ "$hour_state" = unknown ] && [ "$assume_hour" = 0 ] &&
        [ "$new_hour" = 0 ]; then
        die "resume: no paid-hour window is recorded for $session, so resume cannot tell what the relaunch will charge. Pass --assume-hour to resume anyway, or --new-hour to accept a possible charge."
    fi

    # The new run is a new generation: the old result is archived and the task
    # stamp moves on, so a finished generation cannot make this one look
    # finished (#204, the same rule reuse follows).
    generation=$(( $(task_generation "$wt/.task.md") + 1 ))
    ensure_excludes
    archive_result "$wt" "$((generation - 1))" ||
        die "resume: could not archive $wt/$RESULT_FILE; nothing was sent"
    set_task_generation "$wt/.task.md" "$generation" ||
        die "resume: could not write generation=$generation to $wt/.task.md; nothing was sent"

    if [ "$no_check" = 0 ] && [ "${FREEBUFF_SKIP_PREFLIGHT:-}" != 1 ]; then
        preflight tmux freebuff stty git
    fi
    tmux=$(tmux_bin) || die "resume: tmux not found; install tmux or set FREEBUFF_TMUX"
    fb=$(freebuff_bin) || die "resume: freebuff not found; set FREEBUFF_BIN"

    sent=$(compose_resume_brief "$name" "$branch" "$wt" "$prompt_text")
    brief_hash_value=$(brief_hash "$sent")
    refuse_sent_brief "$brief_hash_value" resume

    # The log outlives the session and is where a stopped run is read from, so
    # a resume appends to it instead of starting a new one.
    printf '%s resume=start name=%s branch=%s session=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$name" "$branch" "$session" \
        >>"$wt/.supervisor.log"

    printf -v cmd 'TERM=xterm-256color %q --cwd %q' "$fb" "$wt"
    if [ "$no_local_suite" = 1 ]; then
        # #311: the resumed session keeps the CI-only suite policy.
        printf -v cmd 'FREEBUFF_SUITE_CI_ONLY=1 %s' "$cmd"
        ready_note "$wt" 'suite_policy=ci-only'
    fi
    "$tmux" new-session -d -s "$session" -x "$COLS" -y "$ROWS" -c "$wt" "$cmd"

    wait_ready "$tmux" "$session" "$wt" "$ready_timeout" "$ready_poll" || ready_rc=$?
    if [ "$ready_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        # One concurrent session per model (#304). The vendor's "in use
        # elsewhere" overlay is narrower than the account-wide limit and it is
        # not a refusal of the brief: another session already holds this
        # model, and the same text runs on a different one. Its Enter moves
        # the session here and stops the other instance, so nothing is typed
        # and no .refusal is written; both ways out are named instead.
        if printf '%s\n' "$pane" | grep -qiE "$MODEL_BUSY_RE"; then
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note 'refused=yes'
            note "session=$session"
            note 'refusal=model-busy'
            note 'sent=no'
            record_log "$wt" 'refusal=model-busy sent=no'
            die "spawn-freebuff-agent: another session is already on this model: one concurrent session per model is allowed, and that model is in use (no keys typed; the overlay's Enter would move the session here and stop the other one). Stop the session holding it (sessions lists the live ones, stop NAME ends one), or start this launch with --model NAME for a free model. Worktree kept at $wt"
        fi
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the launch'
        refusal_record "$wt" "$refusal"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=no reason=refused elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session"
        note "session=$session"
        note "refusal=$refusal"
        note 'sent=no'
        die "resume: Freebuff refused the launch before the brief was sent: $refusal (no keys typed; worktree kept at $wt)"
    fi
    if [ "$ready_rc" -eq 3 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        trust_dir="$wt/.agents"
        if [ ! -d "$trust_dir" ] && [ -d "$ROOT/.worktrees/.agents" ]; then
            trust_dir="$ROOT/.worktrees/.agents"
        fi
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=no reason=trust-prompt elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session dir=$trust_dir"
        note "session=$session"
        note 'trust_prompt=yes'
        note "trust_dir=$trust_dir"
        note 'sent=no'
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "resume: Freebuff stopped at its trust prompt for $trust_dir in $session: answer y once in an interactive launch in $wt (freebuff --cwd $wt), or start the session with --trust-agents. No key was typed; stopped it, worktree kept ($wt)."
    fi
    if [ "$ready_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        printf '%s\n' '--- last pane lines ---'
        printf '%s\n' "$pane"
        ready_pane_dump "$wt" "$pane"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=no reason=${READY_REASON:-unknown} elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=${READY_TTY:-none} stty_out=${READY_STTY_OUT:-none}"
        note "session=$session"
        note "ready=no reason=${READY_REASON:-unknown}"
        note 'sent=no'
        die "resume: the TUI did not become ready in $session after ${READY_ELAPSED}s (reason=${READY_REASON:-unknown}, --ready-timeout $ready_timeout, --ready-poll $ready_poll); stopped it, worktree kept ($wt). Nothing was typed."
    fi

    jitter_max=$(brief_jitter_max "$max_sessions")
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        sleep "$jitter"
    fi

    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$sent"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$ready_poll" || submit_rc=$?
    if [ "$submit_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        refusal_record "$wt" "$refusal"
        brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "submit=no reason=refused elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s session=$session"
        note "session=$session"
        note "refusal=$refusal"
        note 'sent=no'
        die "resume: Freebuff refused the brief: $refusal (not resent; worktree kept at $wt)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        ready_note "$wt" "submit=no elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        note "session=$session"
        note 'sent=no'
        note 'submit_proof=none'
        note "submit_elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s"
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "resume: the prompt did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --ready-poll $ready_poll). No keys were retyped, stopped it, worktree kept ($wt)."
    fi

    brief_ledger_record "$brief_hash_value" "$name" "$branch"
    # The proven resume is the event that ends the stall: an attempt that fails
    # above leaves the tree as resumable as it found it.
    printf '%s resume=yes name=%s branch=%s proof=%s elapsed=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$name" "$branch" \
        "$SUBMIT_PROOF" "$SUBMIT_ELAPSED" >>"$wt/.supervisor.log"
    ready_note "$wt" "submit=yes proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
    # The accepted first message opened a new paid hour: the relaunch is a new
    # admission, so the old record (which the guard above just read) is the
    # previous window, not this run's.
    hour_record "$wt" || true
    note "session=$session"
    note 'sent=yes'
    note "submit_proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s"
    note "resumed=yes name=$name branch=$branch worktree=$wt generation=$generation"
    if [ "${RESUME_REPORT:-}" = send ]; then
        note "send=$session resumed=yes generation=$generation sent=yes proof=${SUBMIT_PROOF}"
    fi
    "$tmux" capture-pane -p -t "$session" -S -8 2>/dev/null || true

    # The mirror follows the run, not the launch: a resumed tree is working
    # again, so the issue must stop claiming the stop it was read at.
    gh_state "$wt" working "🤖 **subagent resumed** — session \`$session\` continues branch \`$branch\` in \`.worktrees/$name\`; \`spawn-freebuff-agent status $name\` is the local view."
}

