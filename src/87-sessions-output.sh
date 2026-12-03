# ---- sessions output ----
# The one instrument for a slow read (#509). The phases were built so a reader
# can paint before the slow reads finish (#240, #443), but nothing said which
# phase a slow read was in, so telling a contended host from a regression meant
# profiling by hand. Under FREEBUFF_DEBUG=1 the boundaries are timed and
# reported on stderr -- one `sessions: phase=N ms=... rows=...` line per phase
# that ran, then the read's total -- while stdout, `--json` and the table stay
# byte for byte what they were: an instrument that moves the answer it measures
# is not one.
#
# Wall time alone cannot tell a phase that worked from one that waited, so each
# line carries the CPU time too (#513): on this host one setup pass spent 82 s
# of wall on 3.9 s of CPU with 1.4 s of syscalls and no cgroup throttling,
# which reads as a regression until the two clocks are printed together.
#
# Phase 0 is the setup before the first row (the inventory, the name list and
# the one table pass); phases 1 to 4 are the row phases. Nothing is read unless
# the switch is on, and the counters are reset per call, so two reads in one
# process cannot add up into one number.
SESS_PHASE_MS=(0 0 0 0 0)
SESS_PHASE_CPU=(0 0 0 0 0)
SESS_PHASE_ROWS=(0 0 0 0 0)
SESS_DEBUG_START=0
SESS_DEBUG_CPU=0
SESS_MARK_MS=0
SESS_MARK_CPU=0
SESS_CLK_TCK=''

# The stalled probe's answer, kept per row beside the two things that decide it
# (#528): the last stop line and the worktree directory's mtime, which is what
# moves when a file of the stopped tree is created or removed. `git status` in
# one stopped worktree measured 16 s on this tree's phone mount, and a listing
# pays it once per row an idle stop left with no result — two such rows were
# 32 s of the command's 45 s of git. A row whose line and directory are the
# ones it judged is answered without git; anything else, and any host whose
# stat cannot answer, asks exactly as before.
declare -A STALLED_VERDICT=() STALLED_KEY=()

stalled_key() {
    # stalled_key WORKTREE STOPLINE -> the cache key for a probe: the worktree
    # directory's mtime beside the stop line the answer belongs to. The mtime
    # is nanoseconds where the platform can say so: at whole seconds a tree
    # touched in the second the verdict was read for reused that verdict and a
    # stopped row was listed `stalled` (two captures with one stop line and a
    # different tree failed on exactly that). A platform that can only answer
    # seconds, or cannot answer, leaves the row uncached rather than reusing an
    # answer a change inside the same second would invalidate.
    local wt=${1-} line=${2-} mtime
    [ -n "$wt" ] && [ -n "$line" ] || return 1
    mtime=$(date -r "$wt" +%s%N 2>/dev/null || true)
    case "$mtime" in
        ''|*[!0-9]*) return 1 ;;
    esac
    printf '%s|%s' "$line" "$mtime"
}

stalled_cache_load() {
    # stalled_cache_load -> STALLED_KEY/STALLED_VERDICT from the repository's
    # cache file, one read for the whole table. A line this build did not write
    # leaves nothing behind, so the probe is asked again instead of answered
    # from something it cannot trust.
    local file tag name key verdict
    STALLED_KEY=()
    STALLED_VERDICT=()
    file="$ROOT/$STALLED_CACHE"
    [ -f "$file" ] || return 0
    while IFS=$'\x1f' read -r tag name key verdict || [ -n "$tag" ]; do
        [ "$tag" = v1 ] || continue
        [ -n "$name" ] && [ -n "$key" ] || continue
        case "$verdict" in
            0|1) ;;
            *) continue ;;
        esac
        STALLED_KEY[$name]=$key
        STALLED_VERDICT[$name]=$verdict
    done <"$file"
}

stalled_cache_store() {
    # stalled_cache_store -> rewrite the cache with the verdicts this listing
    # holds: one line per row whose stop line it read one for. A row with no
    # verdict is left out, so the next listing asks git rather than trusting a
    # blank.
    local file tmp name
    file="$ROOT/$STALLED_CACHE"
    tmp="$file.$$"
    {
        for name in "${!STALLED_VERDICT[@]}"; do
            [ -n "${STALLED_KEY[$name]-}" ] || continue
            printf 'v1\x1f%s\x1f%s\x1f%s\n' "$name" \
                "${STALLED_KEY[$name]}" "${STALLED_VERDICT[$name]}"
        done
    } >"$tmp" 2>/dev/null || {
        rm -f "$tmp" 2>/dev/null
        return 0
    }
    mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    return 0
}

sessions_ms_into() {
    # sessions_ms_into VAR -> VAR is the wall clock in milliseconds.
    # EPOCHREALTIME is a builtin, so a boundary costs no fork; the locale may
    # write a decimal comma, so it is normalised before the digits are read. A
    # bash without it falls back to `date`, which costs one fork per boundary --
    # acceptable for a diagnosis, and the reason nothing is timed while the
    # switch is off.
    local t=${EPOCHREALTIME-} s us
    if [ -n "$t" ]; then
        t=${t//,/.}
        s=${t%%.*}
        us=${t#*.}
        us=${us}000
        printf -v "$1" '%s' "$((10#$s * 1000 + 10#${us:0:3}))"
        return 0
    fi
    t=$(date +%s%N 2>/dev/null || true)
    case "$t" in
        ''|*[!0-9]*) t=0 ;;
    esac
    printf -v "$1" '%s' "$((t / 1000000))"
}

sessions_cpu_ms_into() {
    # sessions_cpu_ms_into VAR -> VAR is the CPU time this process and its
    # reaped children have used, in milliseconds. /proc/self/stat is one read a
    # boundary can afford, and its utime/stime/cutime/cstime fields (14 to 17)
    # are the numbers `times` prints, without the process substitution a
    # builtin's output would need.
    local var=$1 line rest hz=${SESS_CLK_TCK:-}
    if [ -z "$hz" ]; then
        hz=$(getconf CLK_TCK 2>/dev/null || true)
        case "$hz" in
            ''|*[!0-9]*|0) hz=100 ;;
        esac
        SESS_CLK_TCK=$hz
    fi
    read -r line < /proc/self/stat 2>/dev/null || line=''
    # The second field is the command name in parentheses and may hold spaces,
    # so the fields after it are counted from the last ')'.
    rest=${line##*) }
    set -- $rest
    printf -v "$var" '%s' \
        "$(( (${12:-0} + ${13:-0} + ${14:-0} + ${15:-0}) * 1000 / hz ))"
}

sessions_phase_close() {
    # sessions_phase_close N RAN -> close phase N at the current clocks: add the
    # wall and CPU milliseconds since the previous boundary, count one row as
    # having run it when RAN is 1, then move both marks. A skipped phase adds
    # nothing and reports no line, so `--phases 1` never claims a phase it left
    # out.
    local now cpu
    sessions_ms_into now
    sessions_cpu_ms_into cpu
    if [ "${2:-1}" = 1 ]; then
        SESS_PHASE_MS[$1]=$(( ${SESS_PHASE_MS[$1]:-0} + now - SESS_MARK_MS ))
        SESS_PHASE_CPU[$1]=$(( ${SESS_PHASE_CPU[$1]:-0} + cpu - SESS_MARK_CPU ))
        SESS_PHASE_ROWS[$1]=$(( ${SESS_PHASE_ROWS[$1]:-0} + 1 ))
    fi
    SESS_MARK_MS=$now
    SESS_MARK_CPU=$cpu
}

sessions_debug_report() {
    # sessions_debug_report ROWS WORKTREES RUNNING -> the instrument's lines on
    # stderr (#509). Each line carries the phase's wall and CPU milliseconds, so
    # a phase that waited is told from one that worked (#513). A phase that did
    # not run prints nothing rather than a zero, so `--phases 1` says what it
    # paid for exactly the phase it asked for.
    local i n ms cpu
    for i in 0 1 2 3 4; do
        n=${SESS_PHASE_ROWS[$i]:-0}
        [ "$n" -gt 0 ] || continue
        printf 'sessions: phase=%s ms=%s cpu=%s rows=%s\n' \
            "$i" "${SESS_PHASE_MS[$i]:-0}" "${SESS_PHASE_CPU[$i]:-0}" "$n" >&2
    done
    sessions_ms_into ms
    sessions_cpu_ms_into cpu
    printf 'sessions: total ms=%s cpu=%s rows=%s worktrees=%s running=%s\n' \
        "$((ms - SESS_DEBUG_START))" "$((cpu - SESS_DEBUG_CPU))" \
        "$1" "$2" "$3" >&2
}

sessions() {
    # sessions [--json | --json-lines] [--phases 1,2,3,4] [--no-gh] [--source S]
    #          [--live] [--limit N] [--count]
    # -> one table over every fb-* session and every worktree, so a session
    # with no worktree is visible before gc reaps it. Rows sort live-first,
    # then newest first, and a live row is marked with `*` so a table of fifty
    # stopped sessions still shows the four that matter (#559). --live keeps
    # only the live set and --limit caps the rows after the sort. --count is
    # the one-line answer to "how many": `active=N`, the same table-wide figure
    # the rows carry, so an empty filter still exposes the count (#570). --json
    # is a serialization of the same rows: one array of objects, `[]` when
    # empty, each carrying the table-wide `active` count. --json-lines is the same
    # read as a stream, one JSON object per line: a
    # `row` per session from the file-only fields, then a `patch` per slow
    # field as it is read, then a `done` summary. printf flushes, so a reader
    # paints the rows before the slow reads finish (#240), and the patches
    # are emitted one row at a time: files, then git, then gh, then the pane
    # of that row, before the next row starts (#443). The table-wide git and
    # gh reads are asked at the first row that needs them for the same
    # reason, so no phase read stands in front of the first patch.
    #
    # `running` is the pane's answer, per row, and the summary's `slots=` is
    # the slot limit's: the rows doing work, not every live pane (#493).
    local no_gh=0 json=0 json_lines=0 want_phases=0 phases='' p1=1 p2=1 p3=1 p4=1
    local live_only=0 limit='' active=0 shown=0 active_row='' count_only=0
    local name wt tree worktree running state idle activity now idle_secs pid
    local watcher wake_lock result branch pr pr_state pr_mergeable mergeable merge_state
    local prs="" slug="" tmux total=0 live=0 trees=0
    local pane hours model_name model_hours model_show rule block tr_phrase tr_json stop_row
    local check_state check_job stalled_key_val probe_loaded=0 j_probe='null'
    local finished=no finished_count=0 slots=0 source=pane acct=0 acct_done=0
    local warm=no warm_show=no warm_count=0
    local slot_row task_row task_p1 gen_row prs_loaded=0
    local names=() x first=1 started done_checks=0
    local j_name j_source j_worktree j_result j_checks j_job j_task j_gen
    local j_hours j_age j_hsrc j_hour j_branch j_model j_mname j_mhours
    local j_watcher j_wake j_idle j_state j_since j_attempts j_phrase
    local j_verdict j_reason j_pr j_prstate j_prmerge j_result b
    local j_strikes j_reset_at
    local strikes=0 reset_at=''
    local state_locked=0 finished_locked=0 pane_state
    local j_root='null' j_root_behind='null'
    local root='' root_word='' root_behind='' root_known=0
    local -A live_set=()
    local dbg=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            --json-lines) json_lines=1; shift ;;
            --phases)
                want_phases=1
                [ $# -ge 2 ] || die 'sessions: --phases needs a value'
                phases=$(phase_set "$2")
                shift 2
                ;;
            --no-gh) no_gh=1; shift ;;
            --source) source=${2:-}; shift 2 ;;
            --live) live_only=1; shift ;;
            --count) count_only=1; shift ;;
            --limit)
                limit=${2:-}
                is_num "$limit" || die 'sessions: --limit must be a number'
                shift 2
                ;;
            -h|--help) usage_for sessions; exit 0 ;;
            *) die "sessions: unsupported argument: $1" ;;
        esac
    done
    if [ "$json" = 1 ] && [ "$json_lines" = 1 ]; then
        die 'sessions: --json and --json-lines are exclusive'
    fi
    if [ "$want_phases" = 1 ] && [ "$json_lines" = 0 ]; then
        die 'sessions: --phases needs --json-lines'
    fi
    if [ "$count_only" = 1 ] && { [ "$json" = 1 ] || [ "$json_lines" = 1 ]; }; then
        die 'sessions: --count is exclusive with --json and --json-lines'
    fi
    if [ "$want_phases" = 1 ]; then
        case "$phases" in *1*) ;; *) p1=0 ;; esac
        case "$phases" in *2*) ;; *) p2=0 ;; esac
        case "$phases" in *3*) ;; *) p3=0 ;; esac
        case "$phases" in *4*) ;; *) p4=0 ;; esac
    fi
    source_arg sessions "$source"
    started=$(date +%s)
    # The account's strike is one number for the whole machine, not per row;
    # read it once so sessions --json can carry it for the account (#563).
    if strike_read; then
        strikes=$STRIKE_COUNT
        reset_at=${STRIKE_RESET:--}
    else
        strikes=0
        reset_at=''
    fi
    now=$started
    # The instrument (#509) is off unless asked for. Its counters are reset
    # here so a second read in one process starts at zero.
    SESS_PHASE_MS=(0 0 0 0 0)
    SESS_PHASE_CPU=(0 0 0 0 0)
    SESS_PHASE_ROWS=(0 0 0 0 0)
    # The stalled probe's answers (#528): loaded once here, consulted per row
    # by phase 3 while the row's stop line is still the one they were read for,
    # and written back at the end instead of being asked again next listing.
    stalled_cache_load
    SESS_DEBUG_START=0
    SESS_DEBUG_CPU=0
    if [ "${FREEBUFF_DEBUG:-}" = 1 ]; then
        dbg=1
        sessions_ms_into SESS_DEBUG_START
        sessions_cpu_ms_into SESS_DEBUG_CPU
        SESS_MARK_MS=$SESS_DEBUG_START
        SESS_MARK_CPU=$SESS_DEBUG_CPU
    fi
    # tmux is the runtime phases' dependency: phase 2 for the inventory and
    # phase 4 for the pane itself. A phase-1 or phase-3 read must not even
    # look for it.
    tmux=''
    if [ "$p2" = 1 ] || [ "$p4" = 1 ]; then
        tmux=$(tmux_bin 2>/dev/null || true)
    fi

    # A phase-1 read never asks tmux, so it cannot know the live count: the
    # row carries null there, exactly as it does for root (#559).
    if [ "$p2" = 0 ] && [ "$p4" = 0 ]; then
        active_row=null
    fi

    # A session with no worktree is only visible through tmux, so the name
    # list is the runtime phases' when one of them runs, and the worktrees
    # alone otherwise.
    if [ "$p2" = 1 ] || [ "$p4" = 1 ]; then
        # One tmux call answers every row's `running`: a has-session client per
        # row is a fork per row, which is most of phase 2 on a hundred rows.
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            names+=("$name")
            live_set[$name]=1
        done <<<"$(live_sessions | sed 's/^fb-//')"
    fi

    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        name=${wt##*/}
        for x in ${names[@]+"${names[@]}"}; do
            [ "$x" = "$name" ] && continue 2
        done
        names+=("$name")
    done

    # The live set is the active count the table-wide `active` carries (#559):
    # a session with a live pane, whether or not a worktree remains.
    for x in ${names[@]+"${names[@]}"}; do
        [ -n "${live_set[$x]-}" ] && active=$((active + 1))
    done
    if [ "$count_only" = 1 ]; then
        printf 'active=%s\n' "$active"
        return 0
    fi
    if [ "$live_only" = 1 ]; then
        local kept=()
        for x in ${names[@]+"${names[@]}"}; do
            [ -n "${live_set[$x]-}" ] && kept+=("$x")
        done
        if [ ${#kept[@]} -gt 0 ]; then names=("${kept[@]}"); else names=(); fi
    fi
    if [ ${#names[@]} -eq 0 ]; then
        if [ "$json" = 1 ]; then
            printf '[]\n'
        elif [ "$json_lines" = 1 ]; then
            if [ "$strikes" -gt 0 ] 2>/dev/null; then j_strikes=$strikes; else j_strikes=null; fi
            if [ -n "$reset_at" ] && [ "$reset_at" != - ]; then json_str_into j_reset_at "$reset_at"; else j_reset_at=null; fi
            printf '{"type": "done", "sessions": 0, "active": 0, "seconds": %s, "root": null, "root_behind": null, "slots": 0, "probe": null, "strikes": %s, "reset_at": %s}\n' \
                "$(($(date +%s) - started))" "$j_strikes" "$j_reset_at"
        else
            note 'no sessions'
        fi
        if [ "$dbg" = 1 ]; then
            sessions_debug_report 0 0 0
        fi
        return 0
    fi
    # Live rows first, then the newest session: a fifty-line table where four
    # rows matter reads from the top instead of from the middle (#559). The
    # age is the log or the worktree, whichever the row has, read in two bulk
    # passes: one `date` per row was a fork per row, which the hours area's
    # fork count catches.
    local -A sort_mtime=()
    while IFS=$'\t' read -r ts p; do
        [ -n "$p" ] || continue
        ts=${ts%%.*}
        is_num "$ts" || ts=0
        p=${p%/*}; p=${p##*/}
        [ -n "${sort_mtime[$p]-}" ] || sort_mtime[$p]=$ts
    done < <(find "$ROOT/.worktrees" -mindepth 2 -maxdepth 2 -name .supervisor.log \
        -printf '%T@\t%p\n' 2>/dev/null || true)
    while IFS=$'\t' read -r ts p; do
        [ -n "$p" ] || continue
        ts=${ts%%.*}
        is_num "$ts" || ts=0
        [ -n "${sort_mtime[$p]-}" ] || sort_mtime[$p]=$ts
    done < <(find "$ROOT/.worktrees" -mindepth 1 -maxdepth 1 -type d \
        -printf '%T@\t%f\n' 2>/dev/null || true)
    mapfile -t names < <(
        for x in "${names[@]}"; do
            if [ -n "${live_set[$x]-}" ]; then
                printf '0\t%s\t%s\n' "${sort_mtime[$x]:-0}" "$x"
            else
                printf '1\t%s\t%s\n' "${sort_mtime[$x]:-0}" "$x"
            fi
        done | LC_ALL=C sort -t "$(printf '\t')" -k1,1n -k2,2nr -k3,3 \
            | cut -f3
    )
    if [ -n "$limit" ]; then
        local capped=()
        for x in "${names[@]}"; do
            [ "$shown" -lt "$limit" ] || break
            capped+=("$x")
            shown=$((shown + 1))
        done
        if [ ${#capped[@]} -gt 0 ]; then names=("${capped[@]}"); else names=(); fi
    fi
    if [ ${#names[@]} -eq 0 ]; then
        if [ "$json" = 1 ]; then
            printf '[]\n'
        elif [ "$json_lines" = 1 ]; then
            printf '{"type": "done", "sessions": 0, "active": %s, "seconds": %s, "root": null, "root_behind": null, "slots": 0}\n' \
                "$active" "$(($(date +%s) - started))"
        else
            note 'no sessions'
        fi
        if [ "$dbg" = 1 ]; then
            sessions_debug_report 0 0 0
        fi
        return 0
    fi

    # One pass for the per-row files, before any row is printed: the row loop
    # then reads the table instead of calling a helper per field (#233).
    sessions_table

    if [ "$json_lines" = 1 ]; then
        :
    elif [ "$json" = 1 ]; then
        printf '[\n'
    elif [ -n "$prs" ]; then
        printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-24s %-40s %-32s %-4s %s %-30s %s\n' \
            NAME STATE IDLE WATCHER WORKTREE RESULT CHECK BRANCH PR MODEL LIVE WAKE WARM HOURS
    else
        printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-40s %-32s %-4s %s %-30s %s\n' \
            NAME STATE IDLE WATCHER WORKTREE RESULT CHECK BRANCH MODEL LIVE WAKE WARM HOURS
    fi

    # The setup is phase 0: the inventory, the names and the one table pass
    # are what a slow start pays before any row is painted, so the instrument
    # names them instead of folding them into the first row.
    if [ "$dbg" = 1 ]; then
        sessions_phase_close 0 1
    fi

    for name in "${names[@]}"; do
        wt="$ROOT/.worktrees/$name"
        total=$((total + 1))
        idle_secs=""
        pr=""
        pr_state=""
        pr_mergeable=""
        mergeable=""
        merge_state=""
        j_prstate=null
        j_prmerge=null
        wake_lock=""
        pane=""
        hours=""
        model_name=""
        model_hours=""
        model_show=-
        slot_row=no
        task_row=''
        task_p1=''
        gen_row=''
        stop_row=${SESS_STOP[$name]-}
        tree=no
        worktree=missing
        branch=-
        result=-
        check_val=''
        check_reason=''
        watcher=-
        running=no
        state=-
        idle=-
        finished=no
        warm=no
        rule=''
        tr_phrase=''
        tr_json='[]'
        [ -d "$wt" ] && tree=yes
        if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
            json_str_into j_name "$name"
        fi
        check_state=''
        check_job=''
        if [ "$tree" = yes ]; then
            check_state=${SESS_CHECKS[$name]-}
            check_job=${SESS_CHECKS_JOB[$name]-}
        fi
        state_locked=0
        finished_locked=0

        # A live row is the inventory's answer, and it is what both runtime
        # phases key on: phase 2 says it is running, phase 4 reads its pane.
        # The hold is the marker plus a live session: the marker alone is run
        # evidence, not a slot anyone is keeping.
        if [ -n "${live_set[$name]-}" ]; then
            running=yes
            live=$((live + 1))
            if [ "$tree" = yes ] && warm_marked "$wt"; then
                warm=yes
                warm_count=$((warm_count + 1))
            fi
        fi

        # Phase 1: files only. No git, gh or tmux, so a reader can paint these
        # rows before the slow reads finish. The table already read the branch
        # without git, but it is still a phase-2 patch: phase 1's row shape is
        # the file-only one, and model stays phase 2 with it (#231).
        if [ "$p1" = 1 ]; then
            if [ "$tree" = yes ]; then
                worktree=yes
                trees=$((trees + 1))
                slot_is "$name" && slot_row=yes
                # The slot record and .task.md were read once for every row;
                # a task that needs the branch is still left to phase 2.
                task_row=${SESS_TASK[$name]-}
                gen_row=${SESS_GEN[$name]-}
                result=${SESS_RESULT[$name]-}
                [ -n "$result" ] || result=-
            fi
            task_p1=$task_row
            # The ledger reading, with its age and source; a live pane
            # upgrades it in phase 4 (#443).
            if sessions_hours "$name" '' "$now"; then
                hours_read_cell_into hours
            else
                hours=-
            fi
            if [ "$json_lines" = 1 ]; then
                json_str_into j_source "$source"
                json_str_into j_worktree "$worktree"
                json_nullable_str_into j_result "$result"
                json_nullable_str_into j_checks "$check_state"
                json_nullable_str_into j_job "$check_job"
                b=false
                [ "$slot_row" = yes ] && b=true
                json_nullable_str_into j_task "$task_row"
                json_nullable_num_into j_gen "$gen_row"
                json_nullable_str_into j_hours "$HOURS_VALUE"
                json_nullable_num_into j_age "$HOURS_AGE"
                json_nullable_str_into j_hsrc "$HOURS_SOURCE"
                if [ "$strikes" -gt 0 ] 2>/dev/null; then j_strikes=$strikes; else j_strikes=null; fi
                if [ -n "$reset_at" ] && [ "$reset_at" != - ]; then json_str_into j_reset_at "$reset_at"; else j_reset_at=null; fi
                printf '{"type": "row", "name": %s, "source": %s, "worktree": %s, "result": %s, "checks": %s, "checks_job": %s, "slot": %s, "task": %s, "generation": %s, "active": %s, "hours": {"value": %s, "age_seconds": %s, "source": %s}, "strikes": %s, "reset_at": %s}\n' \
                    "$j_name" "$j_source" "$j_worktree" "$j_result" \
                    "$j_checks" "$j_job" "$b" "$j_task" "$j_gen" "${active_row:-$active}" \
                    "$j_hours" "$j_age" "$j_hsrc" "$j_strikes" "$j_reset_at"
            fi
        fi

        if [ "$dbg" = 1 ]; then
            sessions_phase_close 1 "$p1"
        fi

        # Phase 2: the local runtime, without a pane read. The branch,
        # watcher, wake lock and model come from the table's one pass (#230,
        # #231), and a live row is named here but read in phase 4 (#443).
        if [ "$p2" = 1 ]; then
            if [ "$tree" = yes ]; then
                branch=${SESS_BRANCH[$name]:-?}
                # The branch is what phase 1 could not use for the task.
                if [ -z "$task_row" ]; then
                    case "$branch" in
                        ''|'?'|HEAD) ;;
                        *) task_row=${branch//\//-} ;;
                    esac
                fi
                # The model start recorded, with its cost class, so a mixed
                # pool can be read straight from the table (#136).
                watcher=-
                pid=${SESS_WATCHER[$name]-}
                if [ -n "$pid" ]; then
                    if kill -0 "$pid" 2>/dev/null; then
                        watcher="pid:$pid"
                    else
                        watcher=dead
                    fi
                fi
                wake_lock=${SESS_WAKE[$name]-}
                model_name=${SESS_MODEL[$name]-}
                model_hours=${SESS_MODEL_HOURS[$name]-}
                [ -z "$model_name" ] || model_show="$model_name ($model_hours)"
            else
                branch=-
                result=-
                watcher=-
            fi
            # A live row's state is the pane read, which phase 4 does last
            # (#443), so phase 2 leaves it unread instead of paying a capture
            # for every live row before the next row's fields are out. The
            # state stays `-` here and the phase-4 patch fills it in.
            if [ "$running" = no ] && [ "$tree" = yes ]; then
                state=${SESS_RESULT[$name]-}
                [ -n "$state" ] || state=stopped
                [ -z "${SESS_REFUSAL[$name]-}" ] || state=refused
            elif [ "$running" = no ]; then
                state=-
            fi
            # A live pane reading stands alone; the ledger fallback carries
            # its age and the source it came from (#393). Phase 2 has no pane
            # to read, so it reports the ledger and phase 4 upgrades the row.
            if sessions_hours "$name" '' "$now"; then
                hours_read_cell_into hours
            else
                hours=-
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_branch "$branch"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "branch", "value": %s}\n' \
                    "$j_name" "$j_branch"
                if [ "$task_row" != "$task_p1" ]; then
                    json_nullable_str_into j_task "$task_row"
                    printf '{"type": "patch", "name": %s, "phase": 2, "field": "task", "value": %s}\n' \
                        "$j_name" "$j_task"
                fi
                json_nullable_str_into j_mname "$model_name"
                json_nullable_str_into j_mhours "$model_hours"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "model", "value": {"name": %s, "hours": %s}}\n' \
                    "$j_name" "$j_mname" "$j_mhours"
                json_nullable_str_into j_watcher "$watcher"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "watcher", "value": %s}\n' \
                    "$j_name" "$j_watcher"
                json_nullable_str_into j_wake "$wake_lock"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "wake_lock", "value": %s}\n' \
                    "$j_name" "$j_wake"
                # The pane's answer, per row: a live session stays `running`
                # even when its run is over, because that is the state `stop`
                # exists for (#493). The slot count is the summary's.
                b=false
                [ "$running" = yes ] && b=true
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "running", "value": %s}\n' \
                    "$j_name" "$b"
                json_nullable_str_into j_state "$state"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "state", "value": %s}\n' \
                    "$j_name" "$j_state"
                json_nullable_num_into j_idle "$idle_secs"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "idle_seconds", "value": %s}\n' \
                    "$j_name" "$j_idle"
                # `finished` is a live row's read: phase 2 leaves it to phase
                # 4 rather than report a `false` it did not measure (#443).
                if [ "$running" = no ]; then
                    b=false
                    [ "$finished" = yes ] && b=true
                    printf '{"type": "patch", "name": %s, "phase": 2, "field": "finished", "value": %s}\n' \
                        "$j_name" "$b"
                fi
                b=false
                [ "$warm" = yes ] && b=true
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "warm", "value": %s}\n' \
                    "$j_name" "$b"
                json_nullable_str_into j_hours "$HOURS_VALUE"
                json_nullable_num_into j_age "$HOURS_AGE"
                json_nullable_str_into j_hsrc "$HOURS_SOURCE"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "hours", "value": {"value": %s, "age_seconds": %s, "source": %s}}\n' \
                    "$j_name" "$j_hours" "$j_age" "$j_hsrc"
            fi
        fi

        # The transition ledger (#261): a live row's verdict is appended when
        # it differs from the last one, so a dashboard read records history
        # instead of only displaying it. A stopped row never appends, and its
        # phrase appears only when the ledger's last state is the one the row
        # shows, so a stale `released` cannot label a stopped session.
        # A stopped row's ledger view is the table's one pass, so it is phase
        # 2's. A live row's needs the state phase 4 read, so it is patched
        # there with the rest of that row's pane fields (#443).
        if [ "$p2" = 1 ] && [ "$running" = no ]; then
            # --json-lines patches these like every other phase-2 field,
            # because its phases have to merge into the --json row.
            if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
                TRANSITION_LAST=${SESS_TRANS_LAST[$name]-}
                TRANSITION_SINCE=${SESS_TRANS_SINCE[$name]-}
                TRANSITION_ATTEMPTS=${SESS_TRANS_ATTEMPTS[$name]-}
                TRANSITION_EVIDENCE=${SESS_TRANS_EVIDENCE[$name]-}
                transition_tail_json_into tr_json "$name" 3 \
                    "${SESS_TRANS_LINES[$name]-}"
                transition_phrase_into tr_phrase "$state"
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_since "$TRANSITION_SINCE"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "since", "value": %s}\n' \
                    "$j_name" "$j_since"
                json_nullable_num_into j_attempts "$TRANSITION_ATTEMPTS"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "attempts", "value": %s}\n' \
                    "$j_name" "$j_attempts"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "transitions", "value": %s}\n' \
                    "$j_name" "$tr_json"
                json_nullable_str_into j_phrase "$tr_phrase"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "phrase", "value": %s}\n' \
                    "$j_name" "$j_phrase"
            fi
        fi

        if [ "$dbg" = 1 ]; then
            sessions_phase_close 2 "$p2"
        fi

        # Phase 3: the one expensive git call for the stalled overlay, then the
        # network. The branch is a phase-2 read, but a bare `--phases 3` needs
        # it to match a PR, so it is read here when phase 2 did not run.
        if [ "$p3" = 1 ]; then
            # The root checkout is the table's one non-worktree row (#402):
            # its distance from its own origin ref is read once, never
            # fetched, and asked at the first row that needs it so the rows
            # before it are not behind one git call (#443). It is phase 3's
            # read because git is phase 3's, so the file and runtime phases
            # stay free of it; only an ancestor checkout is named behind.
            if [ "$root_known" = 0 ]; then
                root=$(root_state)
                root_known=1
                root_word=${root%% *}
                case "$root" in
                    behind*)
                        root_behind=${root#behind n=}
                        root_behind=${root_behind%% *}
                        ;;
                esac
                json_str_into j_root "$root_word"
                json_nullable_num_into j_root_behind "$root_behind"
            fi
            # One account answer for the whole table, and only while there is
            # exactly one live session: the API names the account's active
            # session by its window, not by the tool's session name, so with
            # several live rows the answer cannot be attributed to one of
            # them (#129). Asked here, after the rows are painted, so the
            # network cannot hold the first line back. It needs the phase-2
            # inventory to count the live rows, so `--phases 3` alone reports
            # the local hour window only.
            if [ "$acct_done" = 0 ]; then
                acct_done=1
                if [ "$p2" = 1 ] && [ "$(live_session_count)" = 1 ] &&
                    account_read; then
                    acct=1
                fi
            fi
            if [ "$p2" = 0 ] && [ "$tree" = yes ]; then
                branch=${SESS_BRANCH[$name]:-?}
            fi
            # The done check (#310), in the phase that already pays git: only
            # a row whose result claims done gets an ancestry test against the
            # worktree's HEAD, so the fabrication the issue found is named on
            # the row instead of read as a finish. The base is the brief's own
            # answer from the table pass; a brief that names none leaves it to
            # the worktree's default. The whole table's checks are one git
            # pass (#229), asked here at the first row that needs one so the
            # phase-1 and phase-2 rows are already printed; a row the pass
            # could not answer keeps the per-row check.
            if [ "$done_checks" = 0 ]; then
                done_checks=1
                sessions_done_checks
            fi
            if [ "$tree" = yes ] && [ "${SESS_RESULT[$name]-}" = done ]; then
                if [ "${SESS_CHECKED[$name]-}" = 1 ]; then
                    check_val=${SESS_CHECK_VERDICT[$name]-}
                    check_reason=${SESS_CHECK_REASON[$name]-}
                else
                    result_check "$wt" "${SESS_BASE[$name]-}"
                    check_val=$RESULT_CHECK
                    check_reason=$RESULT_CHECK_REASON
                fi
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_verdict "$check_val"
                    json_nullable_str_into j_reason "$check_reason"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check_reason", "value": %s}\n' \
                        "$j_name" "$j_reason"
                fi
            fi
            # worktree_stalled's stop line is in the table, so only a row it
            # names as an idle stop with no result pays the one confirm -
            # there is no finish a dirty tree could be hiding. A stopped row
            # with a clean tree still reads `stopped`.
            if [ "$p2" = 1 ] && [ "$running" = no ] && [ "$state" = stopped ] &&
                [ -z "${SESS_RESULT[$name]-}" ]; then
                case "$stop_row" in
                    *reason=idle*)
                        # The one git call a stopped row can still cost
                        # (#528): `git status` in a worktree on this mount
                        # measured 16 s, and the row it describes is the one a
                        # listing already answered unless that row moved. The
                        # stop line and the directory's mtime are that
                        # answer's key; anything else asks git again.
                        stalled_key_val=$(stalled_key "$wt" "$stop_row" || true)
                        if [ -n "$stalled_key_val" ] &&
                            [ "${STALLED_KEY[$name]-}" = "$stalled_key_val" ]; then
                            :
                        else
                            if [ -n "$(git -C "$wt" status --short 2>/dev/null || true)" ]; then
                                STALLED_VERDICT[$name]=1
                            else
                                STALLED_VERDICT[$name]=0
                            fi
                            STALLED_KEY[$name]=$stalled_key_val
                        fi
                        if [ "${STALLED_VERDICT[$name]-}" = 1 ]; then
                            state=stalled
                            state_locked=1
                            if [ "$json_lines" = 1 ]; then
                                json_nullable_str_into j_state "$state"
                                printf '{"type": "patch", "name": %s, "phase": 3, "field": "state", "value": %s}\n' \
                                    "$j_name" "$j_state"
                            fi
                        fi
                        ;;
                esac
            fi
            # The paid-hour window: the account's row for a live session when
            # the table could read one, otherwise the record start wrote. A
            # stopped row never borrows the live session's account answer.
            if [ "$running" = yes ] && [ "$acct" = 1 ]; then
                hour_window "$name" 1
            else
                sessions_hour_window "$name" "$now"
            fi
            # One gh call for every branch, instead of one per row: the only
            # place this command asks the network for the PR column, and it is
            # asked at the first row that reaches it rather than before the
            # stream starts, so a row's local fields are never behind the
            # network (#443).
            if [ "$no_gh" = 0 ] && [ "$prs_loaded" = 0 ]; then
                prs_loaded=1
                slug=$(repo_slug || true)
                if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
                    # Every state, not only the open ones (#398): a merged PR
                    # is what says the run is over, and the row already pays
                    # for this one read.
                    # The merge state rides in this same read (#406): a PR
                    # GitHub cannot build a merge commit for never gets a
                    # pull_request run, so the row names the conflict with no
                    # second call.
                    prs=$("${GH_BIN:-gh}" pr list -R "$slug" --state all \
                        --json headRefName,number,url,state,title,mergeable,mergeStateStatus \
                        --jq '.[] | "\(.headRefName)\t\(.number)\t\(.url)\t\(.state)\t\(.title)\t\(.mergeable)\t\(.mergeStateStatus)"' \
                        2>/dev/null || true)
                    # The probe schedule's health (#544) rides on the same
                    # network phase: one run-list read for the table, not one
                    # per row, and none at all under --no-gh.
                    if [ "$probe_loaded" = 0 ]; then
                        probe_loaded=1
                        probe_run_read "$slug"
                        probe_run_json_into j_probe
                    fi
                fi
            fi
            if [ -n "$prs" ] && [ "$branch" != '-' ]; then
                # The state comes back with the same read, so a merged or
                # closed PR names itself on the row (#398), and the merge
                # state says whether GitHub can build it at all (#406). The
                # fields are tab separated: a title carries spaces, so the
                # split cannot be on whitespace.
                read -r pr pr_state mergeable merge_state < <(printf '%s\n' "$prs" |
                    awk -F'\t' -v b="$branch" -v OFS='\t' \
                        '$1 == b { print $3, $4, $6, $7; exit }') || true
            fi
            pr_state=$(pr_state_name "$pr_state")
            pr_mergeable=$(pr_mergeable_name "$mergeable" "$merge_state")
            # A conflicting PR is a row that needs a human, not one to wait
            # on: GitHub creates no pull_request run for a merge commit it
            # cannot build, so `gh pr checks` answers "no checks reported"
            # and exits 0 forever (#406). The CHECK column says so instead of
            # leaving `-` beside a run that will never move.
            if [ "$pr_state" = open ] && [ "$pr_mergeable" = conflicting ]; then
                check_val=conflict
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_verdict "$check_val"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                fi
            fi
            # gh has no PR to read, so the branch tip's place in origin/<base>
            # is the local answer: --no-gh, a merged-and-deleted PR and a
            # branch with no PR at all all read the same way. Only a live row
            # can be wrong about being finished, so only a live one pays it.
            if [ -z "$pr_state" ] && [ "$running" = yes ] && [ "$tree" = yes ] &&
                pr_merged_local "$wt" "${SESS_BASE[$name]:-main}"; then
                pr_state=merged
            fi
            if [ "$tree" = yes ] && [ "$pr_state" = merged ]; then
                # The PR already landed, so this run has nothing left to
                # deliver: it stops reading `working` and the RESULT/CHECK
                # columns say `done`/`merged` instead of a bare `-`, so a
                # batch loop does not count it in flight (#398). A result
                # file the agent wrote keeps its own word and its own check.
                if ! state_is_terminal "$state"; then
                    state=done
                fi
                state_locked=1
                case "$result" in
                    ''|-) result=done ;;
                esac
                [ -n "$check_val" ] || check_val=merged
                if [ "$running" = yes ]; then
                    # A finished run has no idle time, the same rule the
                    # done rows already follow: `-` in the table, null in
                    # JSON, so the IDLE cell keeps its place.
                    idle='-'
                    idle_secs=''
                    if [ "$finished" = no ]; then
                        finished=yes
                        finished_count=$((finished_count + 1))
                    fi
                    finished_locked=1
                fi
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_state "$state"
                    json_nullable_str_into j_result "$result"
                    json_nullable_str_into j_verdict "$check_val"
                    json_nullable_num_into j_idle "$idle_secs"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "state", "value": %s}\n' \
                        "$j_name" "$j_state"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result", "value": %s}\n' \
                        "$j_name" "$j_result"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "idle_seconds", "value": %s}\n' \
                        "$j_name" "$j_idle"
                    b=false
                    [ "$finished" = yes ] && b=true
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "finished", "value": %s}\n' \
                        "$j_name" "$b"
                fi
            elif [ "$tree" = yes ] && [ "$pr_state" = closed ]; then
                # A closed PR is not a landed one: the deliverable was
                # withdrawn, so the row names it and is otherwise left alone.
                [ -n "$check_val" ] || check_val=closed
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_verdict "$check_val"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                fi
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_pr "$pr"
                json_nullable_str_into j_prstate "$pr_state"
                json_nullable_str_into j_prmerge "$pr_mergeable"
                hour_window_json_into j_hour
                # The root checkout is read once for the whole table, but the
                # stream carries --json's fields per row, so it is patched
                # per row with that one value (#402).
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "root", "value": %s}\n' \
                    "$j_name" "$j_root"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "root_behind", "value": %s}\n' \
                    "$j_name" "$j_root_behind"
                # The probe schedule is table-wide like the root, but the
                # stream carries --json's fields per row, so it is patched per
                # row with that one value (#544).
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "probe", "value": %s}\n' \
                    "$j_name" "$j_probe"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr", "value": %s}\n' \
                    "$j_name" "$j_pr"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr_state", "value": %s}\n' \
                    "$j_name" "$j_prstate"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr_mergeable", "value": %s}\n' \
                    "$j_name" "$j_prmerge"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "hour", "value": %s}\n' \
                    "$j_name" "$j_hour"
            fi
        fi

        if [ "$dbg" = 1 ]; then
            sessions_phase_close 3 "$p3"
        fi

        # Phase 4: the pane read (#443). One capture per live row describes
        # its state, its idle time and the hours it draws, so it is the
        # expensive read and it goes last: a row's file, local and network
        # fields are patched before its capture runs. A merged PR already
        # decided the row in phase 3, and the pane cannot overrule it (#398).
        if [ "$p4" = 1 ] && [ "$running" = yes ]; then
            # One classification, read for both the state and the rule: the
            # same capture session_state made before, and the rule is what
            # the transition ledger records as its evidence (#261).
            block=$(classify_state "$name" "$REFUSAL_WINDOW" "$source")
            pane_state=$(evidence_field "$block" state)
            rule=$(evidence_field "$block" rule)
            if [ "$state_locked" = 0 ]; then
                state=$pane_state
            fi
            # A finished run whose TUI is still alive holds a vendor slot.
            # The count is what a refused start points at; gc frees it. A
            # done whose PR checks failed, are still pending, or never ran is
            # a row that needs a look, not a finished one: it is kept out of
            # the finished set (#320, #543). Only pass is the finish;
            # pending has not answered yet and none was never asked.
            if [ "$finished_locked" = 0 ]; then
                case "$check_state" in
                    fail|pending|none) ;;
                    *)
                        if state_is_terminal "$state"; then
                            finished=yes
                            finished_count=$((finished_count + 1))
                            finished_locked=1
                        fi
                        ;;
                esac
            fi
            # A finished run has no idle time, even while its TUI process is
            # still alive: null in JSON, `-` in the table, no idle on the card.
            if ! state_is_terminal "$state"; then
                activity=$(session_activity "$name" 2>/dev/null || true)
                if is_num "$activity"; then
                    idle_secs=$((now - activity))
                    [ "$idle_secs" -ge 0 ] || idle_secs=0
                    idle="${idle_secs}s"
                fi
            fi
            # The live pane is read for an hours line; a row whose pane
            # carries none falls back to the ledger and says how old that
            # reading is (#108).
            pane=$("$tmux" capture-pane -p -t "fb-$name" -S "-$HOURS_WINDOW" 2>/dev/null || true)
            if sessions_hours "$name" "$pane" "$now"; then
                hours_read_cell_into hours
            else
                hours=-
            fi
            # The ledger records a live row's verdict when it differs from
            # the last one, so a dashboard read records history instead of
            # only displaying it. A narrow `--phases 4` read does not: it is
            # an inventory, and phase 2 is the read that observes.
            if [ "$p2" = 1 ]; then
                transition_observe "$name" "fb-$name" "$pane_state" "$rule"
            fi
            # Both JSON shapes print these, so the table path pays one ledger
            # pass per live row (inside transition_observe) and reads nothing
            # back. --json-lines patches them like every other phase field,
            # because its phases have to merge into the --json row.
            if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
                # A live row just observed may have appended a transition, so
                # it reads the ledger back. The phrase is the ledger's word,
                # which is the pane's state even when phase 3 locked the row
                # to `done` for a merged PR.
                transition_summary "$name"
                transition_tail_json_into tr_json "$name" 3
                transition_phrase_into tr_phrase "$pane_state"
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_state "$state"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "state", "value": %s}\n' \
                    "$j_name" "$j_state"
                json_nullable_num_into j_idle "$idle_secs"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "idle_seconds", "value": %s}\n' \
                    "$j_name" "$j_idle"
                b=false
                [ "$finished" = yes ] && b=true
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "finished", "value": %s}\n' \
                    "$j_name" "$b"
                json_nullable_str_into j_hours "$HOURS_VALUE"
                json_nullable_num_into j_age "$HOURS_AGE"
                json_nullable_str_into j_hsrc "$HOURS_SOURCE"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "hours", "value": {"value": %s, "age_seconds": %s, "source": %s}}\n' \
                    "$j_name" "$j_hours" "$j_age" "$j_hsrc"
                json_nullable_str_into j_since "$TRANSITION_SINCE"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "since", "value": %s}\n' \
                    "$j_name" "$j_since"
                json_nullable_num_into j_attempts "$TRANSITION_ATTEMPTS"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "attempts", "value": %s}\n' \
                    "$j_name" "$j_attempts"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "transitions", "value": %s}\n' \
                    "$j_name" "$tr_json"
                json_nullable_str_into j_phrase "$tr_phrase"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "phrase", "value": %s}\n' \
                    "$j_name" "$j_phrase"
            fi
        fi

        if [ "$dbg" = 1 ]; then
            sessions_phase_close 4 "$p4"
        fi

        # The word the table prints is the model's own (src/15-model.sh): a
        # state no row names reads `unknown` instead of reaching a renderer as
        # a word nobody defined (#496). `-` is the no-row placeholder and is
        # not a state.
        if [ "$state" != - ]; then
            state=$(model_state_word "$state")
        fi

        # A warm row names the boundary it is kept to. `-` is an unknown
        # window, not an open one: gc --keep-warm skips that row rather than
        # stopping it on a guess.
        if [ "$warm" = yes ]; then
            warm_show="yes until=${HOUR_ENDS_AT:--}"
        else
            warm_show=no
        fi

        # The slot limit counts sessions doing work, not every live pane
        # (#493): `slots=` is the number a caller subtracts from the limit,
        # while `running=` stays the live panes so a done TUI left open is
        # still visible as one. The count runs after phase 4, because the
        # state it tests is that read's.
        if slot_state "$state"; then
            slots=$((slots + 1))
        fi

        if [ "$json" = 1 ]; then
            [ "$first" = 1 ] || printf ',\n'
            first=0
            # Every value below is emitted in place: a `$(json_str ...)` per
            # field is a subshell per field, which is what made this the
            # slowest read on a hundred worktrees (#229).
            json_nullable_str_into j_state "$state"
            json_str_into j_source "$source"
            json_nullable_num_into j_idle "$idle_secs"
            json_nullable_str_into j_task "$task_row"
            json_nullable_num_into j_gen "$gen_row"
            json_nullable_str_into j_watcher "$watcher"
            json_nullable_str_into j_wake "$wake_lock"
            json_nullable_str_into j_mname "$model_name"
            json_nullable_str_into j_mhours "$model_hours"
            json_str_into j_worktree "$worktree"
            json_nullable_str_into j_result "$result"
            json_nullable_str_into j_checks "$check_state"
            json_nullable_str_into j_job "$check_job"
            json_nullable_str_into j_verdict "$check_val"
            json_nullable_str_into j_reason "$check_reason"
            json_nullable_str_into j_branch "$branch"
            json_nullable_str_into j_pr "$pr"
            json_nullable_str_into j_prstate "$pr_state"
            json_nullable_str_into j_prmerge "$pr_mergeable"
            json_nullable_str_into j_hours "$HOURS_VALUE"
            json_nullable_num_into j_age "$HOURS_AGE"
            json_nullable_str_into j_hsrc "$HOURS_SOURCE"
            hour_window_json_into j_hour
            json_nullable_str_into j_since "$TRANSITION_SINCE"
            json_nullable_num_into j_attempts "$TRANSITION_ATTEMPTS"
            json_nullable_str_into j_phrase "$tr_phrase"
            if [ "$probe_loaded" = 0 ] && [ "$p3" = 1 ]; then
                probe_loaded=1
                probe_run_json_into j_probe
            fi
            printf '  {\n'
            printf '    "name": %s,\n' "$j_name"
            printf '    "state": %s,\n' "$j_state"
            printf '    "source": %s,\n' "$j_source"
            printf '    "idle_seconds": %s,\n' "$j_idle"
            # The pane's answer: a live session stays `running` even when its
            # run is over, because that is the state `stop` exists for (#493).
            b=false
            [ "$running" = yes ] && b=true
            printf '    "running": %s,\n' "$b"
            b=false
            [ "$finished" = yes ] && b=true
            printf '    "finished": %s,\n' "$b"
            b=false
            [ "$warm" = yes ] && b=true
            printf '    "warm": %s,\n' "$b"
            b=false
            [ "$slot_row" = yes ] && b=true
            printf '    "slot": %s,\n' "$b"
            # The table-wide live count (#559): one number a consumer reads
            # instead of recounting the rows, carried by every row like root.
            printf '    "active": %s,\n' "$active"
            printf '    "task": %s,\n' "$j_task"
            printf '    "generation": %s,\n' "$j_gen"
            printf '    "watcher": %s,\n' "$j_watcher"
            printf '    "wake_lock": %s,\n' "$j_wake"
            printf '    "model": {\n'
            printf '      "name": %s,\n' "$j_mname"
            printf '      "hours": %s\n' "$j_mhours"
            printf '    },\n'
            printf '    "worktree": %s,\n' "$j_worktree"
            # The root checkout is table-wide, but an array has no hint line:
            # the value is read once and every row carries it, so a consumer
            # reads it from the same object shape (#402).
            printf '    "root": %s,\n' "$j_root"
            printf '    "root_behind": %s,\n' "$j_root_behind"
            # The probe schedule is table-wide like the root, and an array has
            # no hint line: the value is read once and carried by every row
            # (#544), null when gh was not asked.
            printf '    "probe": %s,\n' "$j_probe"
            printf '    "result": %s,\n' "$j_result"
            printf '    "checks": %s,\n' "$j_checks"
            printf '    "checks_job": %s,\n' "$j_job"
            printf '    "result_check": %s,\n' "$j_verdict"
            printf '    "result_check_reason": %s,\n' "$j_reason"
            printf '    "branch": %s,\n' "$j_branch"
            printf '    "pr": %s,\n' "$j_pr"
            printf '    "pr_state": %s,\n' "$j_prstate"
            printf '    "pr_mergeable": %s,\n' "$j_prmerge"
            printf '    "hours": {\n'
            printf '      "value": %s,\n' "$j_hours"
            printf '      "age_seconds": %s,\n' "$j_age"
            printf '      "source": %s\n' "$j_hsrc"
            printf '    },\n'
            printf '    "hour": %s,\n' "$j_hour"
            # The transition ledger's view (#261), additive like status's:
            # the last state, its start, its attempt count, the last three
            # entries and the dashboard's phrase.
            printf '    "since": %s,\n' "$j_since"
            printf '    "attempts": %s,\n' "$j_attempts"
            printf '    "transitions": %s,\n' "$tr_json"
            printf '    "phrase": %s,\n' "$j_phrase"
            # The account's strike is the same on every row: a refused session
            # names why the machine is quiet, and a clean account reads zero.
            if [ "$strikes" -gt 0 ] 2>/dev/null; then
                j_strikes=$strikes
            else
                j_strikes=null
            fi
            if [ -n "$reset_at" ] && [ "$reset_at" != - ]; then
                json_str_into j_reset_at "$reset_at"
            else
                j_reset_at=null
            fi
            printf '    "strikes": %s,\n' "$j_strikes"
            printf '    "reset_at": %s\n' "$j_reset_at"
            printf '  }'
        elif [ "$json_lines" = 0 ]; then
            # A live row wears a `*` in its own column so the four that
            # matter are visible in a long table (#559); JSON never carries it.
            local live_cell=-
            [ "$running" = yes ] && live_cell='*'
            if [ -n "$prs" ] && [ "$branch" != '-' ]; then
                [ -n "$pr" ] || pr=-
                printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-24s %-40s %-32s %-4s %s %-30s %s\n' \
                    "$name" "$state" "$idle" "$watcher" "$worktree" "$result" \
                    "${check_val:--}" "$branch" "$pr" "$model_show" \
                    "$live_cell" "${wake_lock:--}" "$warm_show" "$hours"
            else
                printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-40s %-32s %-4s %s %-30s %s\n' \
                    "$name" "$state" "$idle" "$watcher" "$worktree" "$result" \
                    "${check_val:--}" "$branch" "$model_show" \
                    "$live_cell" "${wake_lock:--}" "$warm_show" "$hours"
            fi
        fi
    done

    # The cache is written once, after the rows: each verdict belongs to the
    # stop line it was read for, so the write keeps that line beside it (#528).
    # A listing that reached no stalled row writes what it read, unchanged.
    stalled_cache_store

    if [ "$json" = 1 ]; then
        printf '\n]\n'
    elif [ "$json_lines" = 1 ]; then
        # The stream's summary carries the table-wide root reading (#402): a
        # `done` is the one line in the stream that is not a row. `slots` is
        # the count the same read prints as `slots=` (#493); both are added
        # last, so a reader keyed on the fields before them still parses.
        # Phase 3 is the network phase (#443): a stream asked for the files
        # or the pane alone spends no gh on a line it was not asked for.
        if [ "$no_gh" = 0 ] && [ "$p3" = 1 ]; then
            probe_run_lazy
            probe_run_json_into j_probe
        fi
        if [ "$strikes" -gt 0 ] 2>/dev/null; then j_strikes=$strikes; else j_strikes=null; fi
        if [ -n "$reset_at" ] && [ "$reset_at" != - ]; then json_str_into j_reset_at "$reset_at"; else j_reset_at=null; fi
        printf '{"type": "done", "sessions": %s, "active": %s, "seconds": %s, "root": %s, "root_behind": %s, "slots": %s, "probe": %s, "strikes": %s, "reset_at": %s}\n' \
            "$total" "$active" "$(($(date +%s) - started))" "$j_root" "$j_root_behind" "$slots" "$j_probe" "$j_strikes" "$j_reset_at"
    else
        printf 'sessions=%s running=%s worktrees=%s orphans=%s finished=%s warm=%s slots=%s\n' \
            "$total" "$live" "$trees" "$((total - trees))" \
            "$finished_count" "$warm_count" "$slots"
        # The root checkout is named once beside the counts, not per row: a
        # table whose root is behind the merge it runs is read as current
        # otherwise (#402).
        [ "$root" = clean ] || printf 'root=%s\n' "$root"
        # A result whose check verdict is not pass is named beside the table:
        # the result column keeps its width, and the line is what says the row
        # needs a look rather than reading as a finished run (#320). A `none`
        # is named too: it is the head GitHub created no run for, the one
        # state a script could not otherwise tell from no line at all (#543).
        for name in "${names[@]}"; do
            check_state=${SESS_CHECKS[$name]-}
            case "$check_state" in
                fail|pending|none) ;;
                *) continue ;;
            esac
            printf 'checks=%s name=%s job=%s\n' "$check_state" "$name" \
                "${SESS_CHECKS_JOB[$name]:--}"
        done
        # A queued steer's fate beside the table, read from the record alone:
        # settling one needs the pane, so a phase-1 read pays no capture here
        # and `status` is what clears it (#537).
        for name in "${names[@]}"; do
            queued_read "$name" || continue
            printf 'queued=%s name=%s text=%s\n' \
                "$QUEUED_STATE" "$name" "$QUEUED_TEXT"
        done
        # The pool's rows carry their task beside the table, because the table
        # keeps its width: a slot is a live row whose task is not its name.
        for wt in "$ROOT"/.worktrees/"${SLOT_PREFIX}"*; do
            [ -d "$wt" ] || continue
            name=${wt##*/}
            task_row=${SESS_TASK[$name]-}
            if [ -z "$task_row" ]; then
                branch=${SESS_BRANCH[$name]:-?}
                case "$branch" in
                    ''|'?'|HEAD) ;;
                    *) task_row=${branch//\//-} ;;
                esac
            fi
            printf 'slot=%s task=%s generation=%s warm=%s\n' \
                "$name" "$task_row" "${SESS_GEN[$name]:-1}" \
                "$(warm_marked "$wt" && printf yes || printf no)"
        done
        # The wave's spacing is why the next launch would wait, so the hint
        # sits beside the table an operator reads before starting one (#401).
        launch_gap_note || true
        # The day's detector, read once for the table (#544): a schedule that
        # stopped firing is silent otherwise. --no-gh prints no line.
        if [ "$no_gh" = 0 ] && [ "$p3" = 1 ]; then
            probe_run_lazy
            probe_run_note
        fi
    fi

    if [ "$dbg" = 1 ]; then
        sessions_debug_report "$total" "$trees" "$live"
    fi
    return 0
}
