# ---- watch, autostop, notify, reap and gc ----
# The lifecycle: follow a run, stop what has finished or gone quiet, and record
# the evidence the review needs. The state monitor at the end is the same
# follow, across every live session at once, into one ledger.
reap() {
    # reap NAME REASON [EXTRA] -> record evidence under .worktrees, then kill
    local name="$1" reason="$2" extra="${3:-}"
    # Split from the line above: a local list expands every value before any
    # assignment takes effect, so `fb-$name` there read the caller's name (or
    # an empty one when start evicts another session).
    local session="fb-$name"
    local wt="$ROOT/.worktrees/$name" log branch="" tmux pr=unknown slug dirty=no
    local pane="" retries
    tmux=$(tmux_bin 2>/dev/null || true)
    log="$wt/.supervisor.log"
    if [ ! -d "$wt" ]; then
        log="$ROOT/.worktrees/.orphans.log"
    fi
    mkdir -p "$(dirname "$log")"

    # A steer that was still queued when the run ends dies with the session:
    # settle it before the kill below removes the pane and its queue (#537).
    if [ -d "$wt" ]; then
        queued_settle "$name" 1 || true
    fi

    if [ -d "$wt" ]; then
        branch=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    fi
    slug=$(repo_slug || true)
    if [ -n "$branch" ] && [ -n "$slug" ] &&
        command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
        pr=$("${GH_BIN:-gh}" pr list -R "$slug" --head "$branch" --state open \
            --json url --jq '.[0].url // "none"' 2>/dev/null || true)
        [ -n "$pr" ] || pr=unknown
    fi
    if [ -d "$wt" ] && [ -n "$(git -C "$wt" status --short 2>/dev/null || true)" ]; then
        dirty=yes
    fi

    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -120 2>/dev/null || true)
    fi

    {
        printf '\n=== %s stop name=%s reason=%s session=%s ===\n' \
            "$(date -u +%FT%TZ)" "$name" "$reason" "$session"
        [ -z "$branch" ] || printf 'branch=%s\n' "$branch"
        printf 'commit=%s\n' "$(git -C "$wt" log -1 --oneline 2>/dev/null || true)"
        printf 'dirty=%s\n' "$dirty"
        printf 'pr=%s\n' "$pr"
        [ -z "$extra" ] || printf '%s\n' "$extra"
        if [ -n "$pane" ]; then
            printf '%s\n' 'pane:'
            printf '%s\n' "$pane"
        fi
    } >>"$log"

    # A retried run is not a clean first attempt. The retry count lives in the
    # log already; when the agent wrote a result file, it carries the count
    # too, so the salvaged tree says so wherever it is read from.
    retries=$(retries_from_log "$wt")
    result_record_retries "$wt" "$retries"

    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        # Closing the pipe first flushes the last chunk the pane wrote; the
        # writer then exits on EOF, before the kill can take it with the pty.
        record_detach "$tmux" "$session" || true
        "$tmux" kill-session -t "$session"
        note "stopped=$session reason=$reason log=$log"
    else
        note "stopped=no (session already gone) reason=$reason log=$log"
    fi
    # The session is over, so anything blocking on it can look now (#31). The
    # signal is sent after the kill, never before: a waiter woken early would
    # read the pane the kill is still taking down.
    wake_signal "$name"
    # Settle the cast either way: a session that died on its own still leaves
    # a readable recording, and the worktree is where the reviewer looks.
    record_finish "$wt"
    # The stop is what ends a refusal; the sentence stays in the log above.
    clear_refusal "$wt"
    # A warm hold ends with the slot it kept: no later start --reuse may read
    # a marker for a session that is no longer running.
    warm_clear "$wt"

    local gstate
    case "$reason" in
        done) gstate=done ;;
        idle)
            # The idle window ends a run that never wrote a result: a tree
            # still carrying uncommitted work is stalled, not done (#169), and
            # the label is where that word used to lie loudest.
            if worktree_stalled "$wt"; then
                gstate=stalled
            else
                gstate=done
            fi
            ;;
        blocked) gstate=blocked ;;
        failed) gstate=failed ;;
        # The PR landed, so the issue is delivered: `stop --pr-merged` ends the
        # run as a done, not as work someone abandoned (#398).
        pr-merged) gstate=done ;;
        *) gstate=stopped ;;
    esac
    gh_state "$wt" "$gstate" "🤖 **subagent $gstate** — reason \`$reason\`${branch:+, branch \`$branch\`}, pr=${pr}, dirty=${dirty}. Evidence: \`${log#"$ROOT"/}\`${extra:+
$extra}"
}

retries_from_log() {
    # retries_from_log WORKTREE -> the highest retry attempt recorded in its
    # .supervisor.log, 0 when there is none. The log is the run's durable
    # evidence, so a later watch, reap or status can learn that this tree was
    # salvaged instead of a clean first attempt.
    local log="$1/.supervisor.log" count
    [ -f "$log" ] || {
        printf '0'
        return 0
    }
    count=$(sed -n 's/.* retry=\([0-9][0-9]*\)\/[0-9][0-9]*.*/\1/p' "$log" |
        sort -n | tail -n 1)
    printf '%s' "${count:-0}"
}

result_record_retries() {
    # result_record_retries WORKTREE COUNT -> put `retries=N` in .agent-result
    # when the agent wrote one, so a salvaged tree does not read like a clean
    # first attempt. The result file belongs to the agent and is only edited
    # when it is already there; an absent one stays absent.
    local wt="$1" count="${2:-0}" file tmp
    is_num "$count" || return 0
    [ "$count" -gt 0 ] || return 0
    file="$wt/$RESULT_FILE"
    [ -f "$file" ] || return 0
    tmp="$file.tmp.$$"
    awk -v n="$count" '
        /^retries=/ { if (!done) print "retries=" n; done = 1; next }
        { print }
        END { if (!done) print "retries=" n }
    ' "$file" >"$tmp" && mv "$tmp" "$file"
}

watch_note() {
    # watch_note WORKTREE LINE -> one line on stdout and in .supervisor.log,
    # so a verdict is in the session's log after the terminal that printed it
    # is gone. Like ready_note, a worktree that is late or gone is not a
    # failure: the line on stdout is the verdict the caller already has.
    local wt=$1
    shift
    note "$*"
    [ -d "$wt" ] || return 0
    printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" \
        >>"$wt/.supervisor.log" 2>/dev/null || true
}

watch_run() {
    # watch_run NAME IDLE_SECONDS POLL TIMEOUT [RETRY_MAX [BACKOFF [QUEUE_WAIT]]]
    # -> 0 done/idle, 1 timeout, 2 missing, 3 blocked, 4 failed, 5 a done
    # whose PR checks failed. The result file's own state is the contract; a
    # killed watcher's exit is not read as the run's outcome. RETRY_MAX above zero turns on the released-session
    # retry: one Enter per attempt, a bounded proof, and a named outcome in the
    # log. A capacity queue gets the same bounded policy as send, once per run:
    # it switches the model without a held message and never stops anything.
    local name="$1" idle_limit="$2" poll="$3" timeout="$4"
    local retry_max="${5:-0}" retry_backoff="${6:-$RELEASED_RETRY_BACKOFF}"
    local queue_wait="${7:-$QUEUE_WAIT}"
    local tmux session start now state last_state="" last_rule="" last_lines=""
    local polls=0 block="" pane hash last_hash=""
    local idle_since="" elapsed wt retries=0 retry_rc=0 cap=0
    local check_state check_job checks_noted=0
    local queue_done=0 queue_rc=0
    is_num "$retry_max" || retry_max=0
    tmux=$(tmux_bin) || die "watch: tmux not found"
    session="fb-$name"
    wt="$ROOT/.worktrees/$name"
    start=$(date +%s)

    while :; do
        now=$(date +%s)
        if [ "$timeout" -gt 0 ] && [ $((now - start)) -ge "$timeout" ] &&
            [ "$polls" -gt 0 ]; then
            # --timeout means stop watching, not that the session failed. The
            # verdict says why the watch ended and the state says what it saw
            # (#260): a retry that worked used to be reported as a timeout. A
            # poll already running always finishes first, so a 1s budget on a
            # loaded runner cannot expire before the first read and report
            # `unknown` with no scan behind it (#378). polls= says how many
            # reads the state rests on; rule= and window_lines= say what the
            # last one saw, which tells an empty capture (window_lines=0) apart
            # from a full window no rule claimed.
            note "state=${last_state:-unknown} verdict=timeout elapsed=$((now - start))s polls=$polls rule=${last_rule:--} window_lines=${last_lines:--}"
            return 1
        fi
        # session_state throws the evidence block away, and the timeout note
        # needs the rule and the window size, so the block is read here.
        block=$(classify_state "$name" "$REFUSAL_WINDOW" pane)
        state=$(evidence_field "$block" state)
        last_rule=$(evidence_field "$block" rule)
        last_lines=$(evidence_field "$block" window_lines)
        polls=$((polls + 1))
        case "$state" in
            done)
                [ "$retries" -gt 0 ] || retries=$(retries_from_log "$wt")
                result_record_retries "$wt" "$retries"
                # A done is the verdict this watch wanted only when the PR's
                # checks did not fail (#320). A failing check gets its own
                # exit, and `pending` is not pass: CI has not answered, so
                # the loop keeps polling instead of calling the run over.
                check_state=$(result_checks "$wt")
                case "$check_state" in
                    fail)
                        check_job=$(result_key "$wt/$RESULT_FILE" checks_job)
                        note "state=done checks=fail job=${check_job:--}"
                        return 5
                        ;;
                    pending)
                        if [ "$checks_noted" = 0 ]; then
                            note 'state=done checks=pending'
                            checks_noted=1
                        fi
                        ;;
                    none)
                        # GitHub created no run for the head (#543). That is
                        # not a red check to fix, so the run ends here; the
                        # line names why it ended without a green one, and
                        # the session log keeps that after the terminal is
                        # gone.
                        if [ "$checks_noted" = 0 ]; then
                            watch_note "$wt" 'state=done checks=none ci=none'
                            checks_noted=1
                        fi
                        return 0
                        ;;
                    *)
                        note 'state=done'
                        return 0
                        ;;
                esac
                ;;
            blocked)
                [ "$retries" -gt 0 ] || retries=$(retries_from_log "$wt")
                result_record_retries "$wt" "$retries"
                note 'state=blocked'
                gh_state "$wt" blocked \
                    "🤖 **subagent blocked** — session \`fb-$name\` is waiting on input; \`spawn-freebuff-agent status $name\` shows the pane." || true
                return 3
                ;;
            failed)
                [ "$retries" -gt 0 ] || retries=$(retries_from_log "$wt")
                result_record_retries "$wt" "$retries"
                note 'state=failed'
                return 4
                ;;
            missing)
                note 'state=missing'
                return 2
                ;;
        esac
        if [ "$state" != "$last_state" ]; then
            note "state=$state"
            last_state=$state
        fi
        if [ "$state" = queueing ] && [ "$queue_done" = 0 ]; then
            # A queued watcher is not work either (#269). There is no held
            # text here, so the switch is the whole action; one attempt per run
            # and the ledger's budget across runs keep it from looping.
            queue_done=1
            QUEUE_LEFT=0
            queue_rc=0
            queue_policy "$tmux" "$session" "$name" '' "$SUBMIT_TIMEOUT" \
                "$poll" "$queue_wait" || queue_rc=$?
            if [ "$queue_rc" = 0 ] && [ "$QUEUE_LEFT" = 0 ]; then
                note 'queue=clear'
            fi
        fi
        if [ "$state" = released ] && [ "$retry_max" -gt "$retries" ]; then
            # The same actor send and reuse call drives the released frame
            # (#258). The first attempt always happens; the remaining
            # --timeout is its wall-clock cap, and the attempt budget is the
            # run's, not one per sighting. Backoff between attempts is the
            # actor's.
            cap=$PANE_RETRY_CAP
            if [ "$timeout" -gt 0 ]; then
                now=$(date +%s)
                cap=$((timeout - (now - start)))
                [ "$cap" -gt 0 ] || cap=0
            fi
            retry_rc=0
            pane_advance "$tmux" "$session" "$name" "$wt" '' \
                "$((retry_max - retries))" "$retry_backoff" "$cap" "$poll" \
                "$SUBMIT_TIMEOUT" || retry_rc=$?
            [ -z "$PANE_REPORT" ] || note "$PANE_REPORT"
            retries=$((retries + PANE_ATTEMPTS))
            case "$retry_rc" in
                0)
                    result_record_retries "$wt" "$retries"
                    # The actor just read the pane, so report the state it
                    # reached now: a slow first poll must not leave the
                    # verdict naming the released frame the retry already
                    # left.
                    state=$PANE_TO
                    if [ "$state" != "$last_state" ]; then
                        note "state=$state"
                        last_state=$state
                    fi
                    ;;
                2)
                    # The budget is spent and the pane is still released: name
                    # the state it never left and stop once, instead of
                    # polling to the timeout and calling that the outcome.
                    [ -z "$PANE_VERDICT" ] || note "$PANE_VERDICT"
                    return 1
                    ;;
                3)
                    # watch has no message to type, so this cannot be reached;
                    # report it rather than retrying a typed frame.
                    note "state=${PANE_FROM:-released} verdict=unproven"
                    return 1
                    ;;
                *)
                    # The retry reached a state that takes no key (picker,
                    # refusal, unreadable). Keep watching it: the state is the
                    # answer, and pressing Enter again is the failure #258
                    # exists to prevent.
                    ;;
            esac
        fi
        if [ "$state" = idle ]; then
            pane=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
            hash=$(printf '%s' "$pane" | cksum | cut -d' ' -f1)
            if [ "$hash" != "$last_hash" ]; then
                last_hash=$hash
                idle_since=$now
            fi
            [ -n "$idle_since" ] || idle_since=$now
            elapsed=$((now - idle_since))
            note "state=idle idle_seconds=$elapsed"
            if [ "$elapsed" -ge "$idle_limit" ]; then
                return 0
            fi
        else
            idle_since=""
            last_hash=""
        fi
        sleep "$poll"
    done
}

watch() {
    local name="" idle=120 poll=5 timeout=0 queue_wait="$QUEUE_WAIT"
    local retry_released=0 max_retries="$RELEASED_RETRY_MAX" max_set=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --idle-seconds) idle=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
            --timeout) timeout=${2:-}; shift 2 ;;
            --queue-wait) queue_wait=${2:-}; shift 2 ;;
            --retry-released) retry_released=1; shift ;;
            --max-retries) max_retries=${2:-}; max_set=1; shift 2 ;;
            -h|--help) usage_for watch; exit 0 ;;
            -*) die "watch: unsupported argument: $1" ;;
            *) name=$1; shift ;;
        esac
    done
    [ -n "$name" ] || require_name watch
    valid_name "$name" || die "watch: invalid name"
    is_num "$idle" || die "watch: --idle-seconds must be a number"
    is_num "$poll" || die "watch: --poll must be a number"
    is_num "$timeout" || die "watch: --timeout must be a number"
    is_num "$max_retries" || die "watch: --max-retries must be a number"
    is_num "$queue_wait" ||
        die "watch: --queue-wait must be a number of seconds (0 switches at once)"
    [ "$max_retries" -ge 0 ] ||
        die "watch: --max-retries must not be negative"
    if [ "$max_set" = 1 ] && [ "$retry_released" = 0 ]; then
        die "watch: --max-retries needs --retry-released"
    fi
    watch_run "$name" "$idle" "$poll" "$timeout" \
        "$([ "$retry_released" = 1 ] && printf '%s' "$max_retries" || printf 0)" \
        "$RELEASED_RETRY_BACKOFF" "$queue_wait"
}

probe_state() {
    # probe_state NAME -> PROBE_STATE and PROBE_RESULT. The state is the one
    # `status` reports (session_state), so a wait can never disagree with it;
    # the result is what `.agent-result` says, empty when the session wrote
    # none. One read per name per poll, the same pane read status makes.
    local name=$1 wt
    wt="$ROOT/.worktrees/$name"
    PROBE_STATE=$(session_state "$name")
    PROBE_RESULT=$(result_state "$wt")
}

wait_terminal() {
    # wait_terminal STATE -> 0 when a wait may end on it. That is
    # state_is_terminal's set (done, blocked, failed) plus `missing`: a session
    # that is gone can never finish, so waiting on it would only spend the
    # timeout. `idle` is deliberately absent. A resting prompt with no
    # .agent-result is an agent between turns, and calling that finished is
    # the bug this tool exists to fix (#28).
    state_is_terminal "${1:-}" || [ "${1:-}" = missing ]
}

wait_code() {
    # wait_code OUTCOME -> the exit status the wait contract names: 0 done,
    # 3 blocked, 4 failed, 5 missing and 2 timeout. A wait that ends without
    # a terminal state ended on the clock, so anything else is that code.
    case "${1:-}" in
        done) return 0 ;;
        blocked) return 3 ;;
        failed) return 4 ;;
        missing) return 5 ;;
        *) return 2 ;;
    esac
}

wait_worst() {
    # wait_worst STATE... -> the one word an --all wait reports. A definite
    # failure outranks a run waiting on input, which outranks a session that
    # is gone; only an all-done set is `done`. The order is the contract, not
    # the order the sessions were named in, so a mixed set cannot report the
    # last one it happened to look at.
    local state blocked=0 missing=0
    for state in "$@"; do
        case "$state" in
            failed) printf 'failed'; return 0 ;;
            blocked) blocked=1 ;;
            missing) missing=1 ;;
        esac
    done
    if [ "$blocked" = 1 ]; then
        printf 'blocked'
    elif [ "$missing" = 1 ]; then
        printf 'missing'
    else
        printf 'done'
    fi
}

wake_channel() {
    # wake_channel NAME -> the tmux server-wide channel a reap signals when a
    # session is over (#31). One name, one channel; tmux keys them by string.
    printf 'fb-done-%s' "$1"
}

wake_signal() {
    # wake_signal NAME -> unblock whoever is waiting on fb-done-NAME. Best
    # effort by design: a missing server, an older tmux without wait-for and a
    # channel nobody is waiting on are all not errors, and the waiter's own
    # --interval still bounds the wait.
    local tmux
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 0
    "$tmux" wait-for -S "$(wake_channel "$1")" >/dev/null 2>&1 || true
    return 0
}

wake_block() {
    # wake_block NAME SECONDS -> 0 when fb-done-NAME was signalled within the
    # bound, 1 when it was not, when `timeout` is missing, or when tmux cannot
    # be found. 1 always means "the caller sleeps and polls as before", so the
    # wakeup is an optimisation and never the source of truth.
    # `tmux wait-for` has no timeout of its own, so the bound is `timeout`'s:
    # its 124 is the bound expiring, which is a timeout here, not an error.
    local name=${1-} secs=${2-} tmux
    is_num "$secs" && [ "$secs" -gt 0 ] || return 1
    command -v timeout >/dev/null 2>&1 || return 1
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 1
    timeout "$secs" "$tmux" wait-for "$(wake_channel "$name")" >/dev/null 2>&1
    return $?
}

wait_for() {
    # wait_for NAME [NAME...] [--timeout N] [--interval N] [--any] [--all]
    #           [--json] [--quiet] [--verbose] -> block until the named
    # sessions are over. --all is the default: every session must be terminal.
    # --any returns on the first, and the exit status is the state that ended
    # the wait. --timeout bounds the whole wait, not each session (0, the
    # default, waits without a bound).
    #
    # Observation only, on purpose: it creates, sends to and stops nothing,
    # needs no tty and no tmux client, and writes no evidence. A pane is read
    # through probe_state, the same single read watch_run polls with; the two
    # loops differ only where their contracts do (watch's idle window and
    # released-session retry are not part of a wait), and `watch` keeps its own
    # exit codes for existing callers.
    local timeout=0 interval=5 any=0 json=0 quiet=0 verbose=0
    local n i name start now elapsed remaining pending ended=-1 timed_out=0
    local outcome rc=0
    local names=() states=() results=() outcomes=() waited=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --timeout) timeout=${2:-}; shift 2 ;;
            --interval) interval=${2:-}; shift 2 ;;
            --any) any=1; shift ;;
            --all) any=0; shift ;;
            --json) json=1; shift ;;
            --quiet) quiet=1; shift ;;
            --verbose) verbose=1; shift ;;
            -h|--help) usage_for wait; exit 0 ;;
            -*) die "wait: unsupported argument: $1" ;;
            *) names+=("$1"); shift ;;
        esac
    done
    [ ${#names[@]} -gt 0 ] || die "wait: at least one NAME is required"
    for name in "${names[@]}"; do
        valid_name "$name" || die "wait: invalid name: $name"
    done
    is_num "$timeout" || die "wait: --timeout must be a number"
    is_num "$interval" || die "wait: --interval must be a number"

    n=${#names[@]}
    i=0
    while [ "$i" -lt "$n" ]; do
        states[$i]=''
        results[$i]=''
        outcomes[$i]=''
        waited[$i]=''
        i=$((i + 1))
    done

    start=$(date +%s)
    while :; do
        now=$(date +%s)
        pending=0
        i=0
        while [ "$i" -lt "$n" ]; do
            probe_state "${names[$i]}"
            states[$i]=$PROBE_STATE
            results[$i]=$PROBE_RESULT
            if [ -z "${outcomes[$i]}" ] && wait_terminal "$PROBE_STATE"; then
                outcomes[$i]=$PROBE_STATE
                waited[$i]=$((now - start))
            fi
            # A session that is already over keeps the moment it ended; only
            # one that has not is still being waited on.
            [ -n "${outcomes[$i]}" ] || pending=$((pending + 1))
            i=$((i + 1))
        done
        if [ "$verbose" = 1 ] && [ "$json" = 0 ]; then
            i=0
            while [ "$i" -lt "$n" ]; do
                note "name=${names[$i]} state=${states[$i]} elapsed=$((now - start))s result=${results[$i]:--}"
                i=$((i + 1))
            done
        fi
        if [ "$any" = 1 ]; then
            i=0
            while [ "$i" -lt "$n" ]; do
                if [ -n "${outcomes[$i]}" ]; then
                    ended=$i
                    break
                fi
                i=$((i + 1))
            done
            [ "$ended" -lt 0 ] || break
        elif [ "$pending" -eq 0 ]; then
            break
        fi
        if [ "$timeout" -gt 0 ]; then
            elapsed=$((now - start))
            if [ "$elapsed" -ge "$timeout" ]; then
                timed_out=1
                break
            fi
            # The last sleep ends on the deadline rather than after it, so a
            # timeout shorter than --interval still returns on time.
            remaining=$((timeout - elapsed))
            [ "$remaining" -ge "$interval" ] || interval=$remaining
        fi
        if [ "$interval" -gt 0 ]; then
            # One name blocks on the channel a reap signals (#31), so a wait
            # ends when the session does instead of on the next tick. Several
            # names keep the interval: one channel cannot say which of them
            # finished, and the poll is the only honest answer then. A platform
            # without `timeout` (some Termux installs) keeps the sleep, which
            # is exactly what this was before.
            if [ "$n" -eq 1 ]; then
                wake_block "${names[0]}" "$interval" || sleep "$interval"
            else
                sleep "$interval"
            fi
        fi
    done
    elapsed=$(( $(date +%s) - start ))

    if [ "$timed_out" = 1 ]; then
        outcome=timeout
    elif [ "$any" = 1 ]; then
        outcome=${outcomes[$ended]}
    else
        outcome=$(wait_worst ${outcomes[@]+"${outcomes[@]}"})
    fi
    wait_code "$outcome" || rc=$?

    # One report at the end, never one per poll (only --verbose does that): a
    # wait in a log is the answer, not a heartbeat.
    if [ "$quiet" = 0 ] || [ "$rc" -ne 0 ]; then
        if [ "$json" = 1 ]; then
            printf '{\n'
            printf '  "outcome": %s,\n' "$(json_str "$outcome")"
            printf '  "waited_seconds": %s,\n' "$elapsed"
            printf '  "sessions": ['
            i=0
            while [ "$i" -lt "$n" ]; do
                [ "$i" -eq 0 ] || printf ','
                printf '\n    {"name": %s, "state": %s, "result": %s' \
                    "$(json_str "${names[$i]}")" \
                    "$(json_str "${states[$i]}")" \
                    "$(json_nullable_str "${results[$i]}")"
                printf ', "worktree": %s' \
                    "$([ -d "$ROOT/.worktrees/${names[$i]}" ] && printf '"yes"' || printf '"missing"')"
                printf ', "waited_seconds": %s, "outcome": %s}' \
                    "${waited[$i]:-$elapsed}" \
                    "$(json_nullable_str "${outcomes[$i]}")"
                i=$((i + 1))
            done
            printf '\n  ]\n}\n'
        else
            i=0
            while [ "$i" -lt "$n" ]; do
                note "name=${names[$i]} state=${states[$i]} elapsed=${waited[$i]:-$elapsed}s result=${results[$i]:--}"
                i=$((i + 1))
            done
        fi
    fi
    return "$rc"
}



autostop() {
    local name="" idle=120 poll=5 timeout=0 keep_warm=0 rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --idle-seconds) idle=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
            --timeout) timeout=${2:-}; shift 2 ;;
            --keep-warm) keep_warm=1; shift ;;
            -h|--help) usage_for autostop; exit 0 ;;
            -*) die "autostop: unsupported argument: $1" ;;
            *) name=$1; shift ;;
        esac
    done
    [ -n "$name" ] || require_name autostop
    valid_name "$name" || die "autostop: invalid name"
    is_num "$idle" || die "autostop: --idle-seconds must be a number"
    is_num "$poll" || die "autostop: --poll must be a number"
    is_num "$timeout" || die "autostop: --timeout must be a number"

    watch_run "$name" "$idle" "$poll" "$timeout" || rc=$?
    case "$rc" in
        # 0 is done or the idle window; 3 and 4 are the result file's blocked
        # and failed; 5 is a done whose checks failed, where the run is over
        # and the checks need a look. All of them end the run, so the watcher
        # still stops the session; the exit status keeps the outcome
        # distinguishable. With --keep-warm the stop waits for the paid hour.
        0|3|4|5)
            if [ "$keep_warm" = 1 ]; then
                warm_wait "$name" "$poll"
            else
                reap "$name" "$(session_state "$name")"
            fi
            ;;
    esac
    return "$rc"
}

warm_wait() {
    # warm_wait NAME POLL -> keep a finished session alive until the paid hour
    # it bought ends, then stop it (#130). Only autostop --keep-warm waits:
    # start --keep-warm writes the marker and lets gc --keep-warm or the next
    # start --evict-warm free the slot. An hour that is already expired is
    # stopped at once, and an unknown one is left alone (there is no boundary
    # to trust) with the marker so gc can report it.
    local name=${1-} poll=${2:-5} wt deadline now tmux
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || { reap "$name" warm; return 0; }
    warm_record "$wt" || true
    hour_window "$name" 0
    note "warm=kept name=$name hour=$HOUR_STATE until=${HOUR_ENDS_AT:--} remaining=${HOUR_REMAINING:--}"
    case "$HOUR_STATE" in
        expired) reap "$name" warm-expired ; return 0 ;;
        active) ;;
        *) return 0 ;;
    esac
    is_num "$poll" && [ "$poll" -ge 1 ] || poll=1
    deadline=$(( $(date +%s) + HOUR_REMAINING ))
    tmux=$(tmux_bin 2>/dev/null || true)
    while :; do
        now=$(date +%s)
        [ "$now" -lt "$deadline" ] || break
        [ -z "$tmux" ] ||
            "$tmux" has-session -t "fb-$name" 2>/dev/null || break
        sleep "$poll"
    done
    reap "$name" warm-expired
}

notify() {
    # notify NAME [--source auto|concord|log|pane] -> the next turn-end event,
    # one line group per call, for a watcher to poll. Two sources answer: the
    # worktree's .concord/events.jsonl, where a `handoff` line is a finished
    # turn (#70), and the client's per-chat log.jsonl, where a start/end pair
    # is one. Each call advances that source's cursor in the worktree, so a
    # turn fires once; the first call arms at the end of the file, so history
    # is not replayed. It is an earlier signal than .agent-result, not a
    # replacement: done stays the result file's word.
    #
    # A Concord event never outranks a refusal: the vendor did not send the
    # brief, so a handoff already on disk belongs to an earlier run and an
    # explicit --source concord says `reason=refused` instead of firing. auto
    # falls through to the client log there, naming the Concord reason, and
    # `source=` on the last line says which path answered. pane and log are the
    # client log alone.
    # Read-only otherwise: nothing is sent, stopped or written outside the
    # cursors.
    local name="" source=auto block rc note='' reason
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage_for notify; exit 0 ;;
            --source) source=${2:-}; shift 2 ;;
            --source=*) source=${1#--source=}; shift ;;
            -*) die "notify: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "notify: at most one NAME"
                name=$1; shift
                ;;
        esac
    done
    case " $SOURCE_VALUES " in
        *" $source "*) ;;
        *) die "notify: --source must be $SOURCE_LIST" ;;
    esac
    [ -n "$name" ] || require_name notify
    valid_name "$name" || die "notify: invalid name"
    [ -d "$ROOT/.worktrees/$name" ] ||
        die "notify: no worktree at $ROOT/.worktrees/$name"
    if [ "$source" = auto ] || [ "$source" = concord ]; then
        if [ -n "$(refusal_recorded "$ROOT/.worktrees/$name")" ]; then
            if [ "$source" = concord ]; then
                printf 'event=none\nreason=refused\nsource=concord\n'
                return 0
            fi
        else
            # A poll that reports nothing exits non-zero, which the area
            # suites read as a failed command under `set -e`: capture it.
            rc=0
            block=$(turn_concord_poll "$name") || rc=$?
            if [ "$rc" = 0 ]; then
                printf '%s\n' "$block"
                return 0
            fi
            if [ "$source" = concord ]; then
                printf '%s\n' "$block"
                return 0
            fi
            # Name the fallback, so a missing, truncated or rotated file is
            # evidence rather than a silent change of source.
            reason=$(printf '%s\n' "$block" |
                sed -n 's/^reason=//p' | head -n 1 || true)
            note="concord=$(printf '%s\n' "$block" |
                sed -n 's/^concord=//p' | head -n 1 || true) concord_reason=${reason:-none}"
        fi
    fi
    rc=0
    block=$(turn_log_poll "$name") || rc=$?
    printf '%s\n' "$block"
    [ -z "$note" ] || printf '%s\n' "$note"
    printf 'source=log\n'
    return "$rc"
}

warm_evict_one() {
    # warm_evict_one TMUX -> 0 after stopping one warm session for its slot,
    # 1 when none may be evicted (#130). The order is the pool's contract: an
    # expired hour first, then the least remaining time, and an unknown window
    # last (it is not evidence of an expiry). A session is a candidate only
    # when it is live, marked warm and finished; a `working` session is never
    # evicted. The hour record beside the worktree is the source, the same one
    # reuse reads, so eviction cannot invent a boundary from the account's
    # balance. Sets WARM_EVICT_NAME and WARM_EVICT_REASON.
    local tmux=${1:-} name wt state rank remaining take best='' best_rank=9
    local best_remaining=''
    WARM_EVICT_NAME=''
    WARM_EVICT_REASON=''
    [ -n "$tmux" ] || return 1
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        name=${name#fb-}
        wt="$ROOT/.worktrees/$name"
        warm_marked "$wt" || continue
        "$tmux" has-session -t "fb-$name" 2>/dev/null || continue
        state=$(session_state "$name")
        state_is_terminal "$state" || continue
        hour_window "$name" 0
        case "$HOUR_STATE" in
            expired) rank=0; remaining=0 ;;
            active) rank=1; remaining=$HOUR_REMAINING ;;
            *) rank=2; remaining='' ;;
        esac
        take=0
        if [ -z "$best" ] || [ "$rank" -lt "$best_rank" ]; then
            take=1
        elif [ "$rank" -eq "$best_rank" ] && [ "$rank" -eq 1 ] &&
            [ "$remaining" -lt "$best_remaining" ]; then
            take=1
        fi
        if [ "$take" = 1 ]; then
            best=$name
            best_rank=$rank
            best_remaining=$remaining
        fi
    done <<<"$(live_sessions)"
    [ -n "$best" ] || return 1
    WARM_EVICT_NAME=$best
    case "$best_rank" in
        0) WARM_EVICT_REASON=warm-expired ;;
        1) WARM_EVICT_REASON=warm-evict ;;
        *) WARM_EVICT_REASON=warm-unknown ;;
    esac
    reap "$best" "$WARM_EVICT_REASON"
    return 0
}

gc() {
    # Worktree removal is never automatic: --prune-worktrees only prints the
    # cleanup commands. A refused launch is never offered for pruning, because
    # its branch was never pushed and its worktree may hold the only copy of
    # the agent's edits. A session whose worktree is already gone has nothing
    # left to review, so plain gc stops it instead of leaving the vendor slot
    # held behind --all.
    local idle_hours=12 dry=0 prune=0 keep_warm=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --idle-hours) idle_hours=${2:-}; shift 2 ;;
            --dry-run) dry=1; shift ;;
            --prune-worktrees) prune=1; shift ;;
            --keep-warm) keep_warm=1; shift ;;
            --all) shift ;;  # accepted for compatibility; orphans are default
            -h|--help) usage_for gc; exit 0 ;;
            *) die "gc: unsupported argument: $1" ;;
        esac
    done
    is_num "$idle_hours" || die "gc: --idle-hours must be a number"

    local tmux now wt name session state idle_secs branch planned reason
    local names=() orphans=() listed acct=0
    tmux=$(tmux_bin) || die "gc: tmux not found"
    now=$(date +%s)
    # The account's row names the account's one active session, not one of
    # several, so it is only read when the table has exactly one live row —
    # the same rule sessions uses.
    if [ "$keep_warm" = 1 ] && [ "$(live_session_count)" = 1 ] && account_read; then
        acct=1
    fi

    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        names+=("$(basename "$wt")")
    done
    listed=$("$tmux" list-sessions -F '#{session_name}' 2>/dev/null || true)
    while IFS= read -r session; do
        case "$session" in
            fb-*)
                name=${session#fb-}
                [ -d "$ROOT/.worktrees/$name" ] || orphans+=("$name")
                ;;
        esac
    done <<<"$listed"

    for name in ${names[@]+"${names[@]}"}; do
        planned=0
        state=$(session_state "$name")
        case "$state" in
            missing)
                # The session is gone, so there is no pane left to record, but
                # the writer can outlive it (#199): a writer whose session
                # died without `stop` kept a core busy for hours. Only the pid
                # its own file names is touched, and record_writer_stop checks
                # the command line first, so a recycled pid is left alone.
                if [ "$dry" = 1 ]; then
                    [ ! -f "$ROOT/.worktrees/$name/$RECORD_WRITER_PID" ] ||
                        note "would-reap-writer name=$name"
                else
                    record_writer_stop "$ROOT/.worktrees/$name" || true
                    [ "$RECORD_WRITER_STOPPED" != yes ] ||
                        note "reap-writer name=$name"
                fi
                continue
                ;;
            done|blocked|failed)
                # All three are a finished agent: blocked and failed still stop
                # the session, and the reason names the result state. With
                # --keep-warm a marked session whose hour is still open is the
                # one exception; an expired one is stopped, and an unknown
                # window is skipped because it is not evidence of an expiry.
                reason=$state
                if [ "$keep_warm" = 1 ] &&
                    warm_marked "$ROOT/.worktrees/$name"; then
                    hour_window "$name" "$acct"
                    case "$HOUR_STATE" in
                        active)
                            note "skip name=$name reason=warm remaining=${HOUR_REMAINING}s until=${HOUR_ENDS_AT:--}"
                            continue
                            ;;
                        expired) reason=warm-expired ;;
                        *) reason=warm ;;
                    esac
                    if [ "$reason" = warm ]; then
                        note "skip name=$name reason=warm state=unknown"
                        continue
                    fi
                fi
                planned=1
                if [ "$dry" = 1 ]; then
                    note "would-stop name=$name reason=$reason"
                else
                    note "stop name=$name reason=$reason"
                    reap "$name" "$reason"
                fi
                ;;
            refused)
                # The stop is fine (the TUI is dead weight), but the worktree
                # is the evidence: never offer to prune it.
                planned=1
                if [ "$dry" = 1 ]; then
                    note "would-stop name=$name reason=refused"
                else
                    note "stop name=$name reason=refused"
                    reap "$name" refused
                fi
                ;;
            idle)
                idle_secs=$(idle_seconds "$name" 2>/dev/null || true)
                is_num "$idle_secs" || idle_secs=0
                if [ "$idle_secs" -ge $((idle_hours * 3600)) ]; then
                    planned=1
                    if [ "$dry" = 1 ]; then
                        note "would-stop name=$name reason=idle idle_seconds=$idle_secs"
                    else
                        note "stop name=$name reason=idle"
                        reap "$name" idle
                    fi
                else
                    note "skip name=$name reason=idle idle_seconds=$idle_secs"
                fi
                ;;
            unknown)
                # No rule matched, so nothing is known about this pane. Skipping
                # it is the same safe choice as a busy pane: gc never reaps a
                # session it cannot read.
                note "skip name=$name reason=unknown"
                ;;
            *)
                note "skip name=$name reason=busy"
                ;;
        esac
        if [ "$prune" = 1 ] && [ "$planned" = 1 ] && [ "$state" != refused ]; then
            branch=$(git -C "$ROOT/.worktrees/$name" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
            [ -z "$branch" ] || {
                if [ "$dry" = 1 ]; then
                    note "would-prune name=$name cleanup=git worktree remove .worktrees/$name && git branch -d $branch"
                else
                    note "cleanup=git worktree remove .worktrees/$name && git branch -d $branch"
                fi
            }
        fi
    done

    # No worktree means no result file and no branch to review, so the session
    # only holds a vendor slot. Plain gc stops it; --all is no longer needed.
    for name in ${orphans[@]+"${orphans[@]}"}; do
        if [ "$dry" = 1 ]; then
            note "would-stop name=$name reason=orphan"
        else
            note "stop name=$name reason=orphan"
            reap "$name" orphan
        fi
    done
}

monitor_field_into() {
    # monitor_field_into VAR LINE KEY -> VAR gets the value of KEY in one
    # ledger line, no awk and no pipe. The file ships no JSON parser, so this
    # reads back only the shape its own writer produces: a quoted string or a
    # bare number, each key once per line, and values that need no escape
    # because every field is a word or a digit. A caller that reads the same
    # cached line back field by field pays one fork per field through
    # monitor_field, which is a row's transitions on a large inventory (#229).
    local __dest=${1:?} line=${2-} key=${3-} pat value
    printf -v "$__dest" '%s' ''
    pat="\"$key\":"
    [[ $line == *"$pat"* ]] || return 0
    value=${line#*"$pat"}
    if [[ $value == \"* ]]; then
        value=${value:1}
        value=${value%%\"*}
    else
        value=${value%%[!0-9]*}
    fi
    printf -v "$__dest" '%s' "$value"
}

monitor_field() {
    # monitor_field LINE KEY -> the value of KEY in one ledger line
    local out
    monitor_field_into out "${1-}" "${2-}"
    printf '%s' "$out"
}

monitor_history() {
    # monitor_history LEDGER NAME NOW WINDOW -> what one scan needs from a
    # session's recorded past, as key=value lines: `prev`, the state it was
    # last seen in; `run_start`, when the state it holds now began (0 when
    # nothing was recorded); `transitions`, the entries that changed state
    # inside the flap window; and `stuck`, yes when this run already carries a
    # stuck flag. The ledger is the monitor's only memory, so a long loop and
    # a cron `--once` see the same history.
    local ledger="$1" name="$2" now="$3" window="$4"
    [ -f "$ledger" ] || return 0
    awk -v name="$name" -v now="$now" -v window="$window" '
        function str(line, key,    pat, v, at) {
            pat = "\"" key "\":\""
            at = index(line, pat)
            if (!at) return ""
            v = substr(line, at + length(pat))
            q = index(v, "\"")
            if (q) v = substr(v, 1, q - 1)
            return v
        }
        function num(line, key,    pat, v, at) {
            pat = "\"" key "\":"
            at = index(line, pat)
            if (!at) return 0
            v = substr(line, at + length(pat))
            sub(/[^0-9].*/, "", v)
            return v + 0
        }
        str($0, "name") == name {
            n++
            ts[n] = num($0, "ts")
            state[n] = str($0, "state")
            prev[n] = str($0, "prev")
            stucksecs[n] = num($0, "stuck_seconds")
            # A record whose state equals its prev is a flag, not a change.
            if (state[n] != prev[n] && ts[n] >= now - window) flaps++
        }
        END {
            if (n == 0) {
                printf "prev=\nrun_start=0\ntransitions=0\nstuck=no\n"
                exit
            }
            last = state[n]
            start = ts[n]
            flagged = 0
            for (i = n; i >= 1 && state[i] == last; i--) {
                if (state[i] == prev[i]) {
                    # A flag entry carries how long the run had lasted when it
                    # was written, so the run clock survives it instead of
                    # restarting at the flag.
                    flagged = 1
                    start = ts[i] - stucksecs[i]
                } else {
                    start = ts[i]
                }
            }
            printf "prev=%s\nrun_start=%s\ntransitions=%s\nstuck=%s\n", \
                last, start, flaps, (flagged ? "yes" : "no")
        }
    ' "$ledger" 2>/dev/null || true
}

monitor_record() {
    # monitor_record TS NAME STATE PREV RULE FINGERPRINT STUCK_SECONDS -> one
    # ledger line, the object #43 names, in a fixed order. It is built whole
    # before it is written, so the append is one short write.
    printf '{"ts":%s,"name":%s,"state":%s,"prev":%s,"rule":%s,"fingerprint":%s,"stuck_seconds":%s}' \
        "$1" "$(json_str "$2")" "$(json_str "$3")" "$(json_str "$4")" \
        "$(json_str "$5")" "$(json_str "$6")" "$7"
}

monitor_print() {
    # monitor_print RECORD FLAG JSON -> the line for one report. With --json it
    # is the ledger object itself, plus `flag` when there is one; otherwise it
    # is the key=value line, which names the extra fields only when they carry
    # news: stuck_seconds for a stuck run, the threshold for a flap.
    local record="$1" flag="${2:-}" json="${3:-0}" out
    if [ "$json" = 1 ]; then
        if [ -n "$flag" ]; then
            record=$(printf '%s' "$record" | sed "s/}\$/,\"flag\":\"$flag\"}/")
        fi
        note "$record"
        return 0
    fi
    out="ts=$(monitor_field "$record" ts) name=$(monitor_field "$record" name) state=$(monitor_field "$record" state) prev=$(monitor_field "$record" prev) rule=$(monitor_field "$record" rule)"
    case "$flag" in
        stuck)
            out+=" flag=stuck stuck_seconds=$(monitor_field "$record" stuck_seconds)"
            ;;
        flapping)
            out+=" flag=flapping transitions=$((MONITOR_FLAP_LIMIT + 1)) window=${MONITOR_FLAP_WINDOW}s"
            ;;
    esac
    note "$out"
}

monitor_append() {
    # monitor_append LEDGER MAX_BYTES LINE -> rotate at the cap, then append
    # LINE once. A single write to a file opened in append mode is atomic for a
    # short record, so two monitors interleave whole lines and never a
    # truncated one. Rotation renames first: a concurrent writer's fd follows
    # the file it opened, so its line lands in one file, never across both.
    local ledger="$1" max="$2" line="$3" size
    if [ -f "$ledger" ]; then
        size=$(wc -c <"$ledger" 2>/dev/null | tr -d ' ' || true)
        is_num "$size" || size=0
        if [ "$size" -ge "$max" ]; then
            mv -f "$ledger" "$ledger.1" 2>/dev/null || true
        fi
    fi
    (umask 077; printf '%s\n' "$line" >>"$ledger") ||
        die "monitor: cannot write ledger: $ledger"
    chmod 600 "$ledger" 2>/dev/null || true
}

monitor_first_seen() {
    # monitor_first_seen LEDGER FINGERPRINT -> the earliest ts the ledger
    # recorded for that fingerprint, or nothing. A filed issue's first-seen is
    # the monitor's own history, not the run that happened to file it.
    local ledger="$1" fp="$2"
    [ -f "$ledger" ] || return 0
    awk -v fp="$fp" '
        function str(line, key,    pat, v, at, q) {
            pat = "\"" key "\":\""
            at = index(line, pat)
            if (!at) return ""
            v = substr(line, at + length(pat))
            q = index(v, "\"")
            if (q) v = substr(v, 1, q - 1)
            return v
        }
        function num(line, key,    pat, v, at) {
            pat = "\"" key "\":"
            at = index(line, pat)
            if (!at) return 0
            v = substr(line, at + length(pat))
            sub(/[^0-9].*/, "", v)
            return v + 0
        }
        str($0, "fingerprint") == fp {
            ts = num($0, "ts")
            if (!seen || ts < first) { first = ts; seen = 1 }
        }
        END { if (seen) printf "%s", first }
    ' "$ledger" 2>/dev/null || true
}

monitor_window() {
    # monitor_window EVIDENCE -> the last twelve normalised lines of the pane
    # the classifier read. That window is the chrome; the scrollback above it
    # can hold the user's prompt, tool output or file text and is never part
    # of what leaves the machine. A verdict from a file leaves no pane here.
    printf '%s\n' "$1" |
        awk '/^pane_begin$/ { on = 1; next } /^pane_end$/ { on = 0; next } on' |
        normalise_window | tail -n 12
}

monitor_evidence() {
    # monitor_evidence EVIDENCE -> the --explain block minus the pane it
    # quoted. The window above is what travels, so the block's own pane copy
    # (a wider scrollback) and its hash are dropped; the hash is the
    # fingerprint the issue marker carries anyway.
    printf '%s\n' "$1" | awk '
        /^pane_begin$/ { on = 1; next }
        /^pane_end$/ { on = 0; next }
        on { next }
        /^window_sha256=/ { next }
        { print }'
}

redact_escape() {
    # redact_escape TEXT -> TEXT with the regex metacharacters escaped, so a
    # path is matched literally instead of as a pattern. A HOME with a dot or
    # a dash is otherwise a regex, and a worktree name with one matches
    # something else entirely.
    printf '%s' "$1" | sed 's/[][(){}.*+?^$|\\]/\\&/g'
}

redact_text() {
    # redact_text (stdin) -> text fit to leave the machine. This is the one
    # redaction list, shared by the issue-filing window and by every cast read
    # (replay and recordings excerpts), so a pattern added here cannot protect
    # one path only. $HOME becomes ~, a worktree path <worktree>, an email
    # <email>, a bearer token, an authToken value, an sk- key, a long hex or
    # base64 run <token>, and the account's accessTier/email fields are
    # blanked. Paths are replaced by their literal text, so no character in a
    # real path is ever read as a pattern.
    local -a rules=(-e 's/[[:space:]]+$//'
        -e 's/([Bb]earer)[[:space:]]+[A-Za-z0-9._~+/=-]+/\1 <token>/g'
        -e 's/"authToken"[[:space:]]*:[[:space:]]*"[^"]*"/"authToken": "<token>"/g'
        -e 's/"accessTier"[[:space:]]*:[[:space:]]*"[^"]*"/"accessTier": "<redacted>"/g'
        -e 's/"email"[[:space:]]*:[[:space:]]*"[^"]*"/"email": "<email>"/g'
        -e 's/(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{8,}/\1<token>/g'
        -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{2,}/<email>/g'
        -e 's/[0-9a-fA-F]{16,}/<token>/g'
        -e 's|[A-Za-z0-9+/]{32,}={0,2}|<token>|g'
        -e 's|/data/data/com[.]termux/files/home|~|g')
    local home root
    home="${HOME:-}"
    root=$(redact_escape "$ROOT/.worktrees")
    # The worktree rule runs first: a checkout under HOME would otherwise be
    # redacted to a path shaped like ~/... instead of <worktree>.
    #
    # The window is normalised before it is redacted, and the normaliser
    # rewrites a digit run carrying a unit (a scratch suffix ending in "6s",
    # say) to <time>. The literal $ROOT/.worktrees rule then misses a path
    # whose prefix was rewritten and the raw worktree name leaves the machine
    # (#212), so two more rules match a path before /.worktrees/ whatever its
    # prefix: the key= form first (it keeps the key), then a bare path after a
    # space. The second uses # as its delimiter because sed reads an unescaped
    # | as the end of the s command, not as alternation.
    rules=(-e 's|=[^[:space:]]*/[.]worktrees/[^/[:space:]]*|=<worktree>|g' \
        -e 's#(^|[[:space:]])[^[:space:]]*/[.]worktrees/[^/[:space:]]*#\1<worktree>#g' \
        -e "s|($root)/[^/[:space:]]*|<worktree>|g" "${rules[@]}")
    if [ -n "$home" ]; then
        rules=(-e "s|$(redact_escape "$home")|~|g" "${rules[@]}")
    fi
    sed -E "${rules[@]}"
}

redact_window() {
    # redact_window (stdin) -> the issue-filing window. Only the reported
    # window should come through here; the fingerprint travels in the marker.
    redact_text
}

state_issue_note() {
    # state_issue_note JSON OUTCOME NAME FP [URL [TITLE [BODY]]] -> one filing
    # decision. The plain line is key=value, with the body under it; --json is
    # one object, so a consumer that parses every line of --json output keeps
    # working. NAME and FP are empty for a decision about the whole run.
    local json="$1" outcome="$2" name="$3" fp="$4" url="${5:-}"
    local title="${6:-}" body="${7:-}" line
    if [ "$json" = 1 ]; then
        printf '{"file_issue":%s,"name":%s,"fingerprint":%s,"url":%s' \
            "$(json_str "$outcome")" "$(json_nullable_str "$name")" \
            "$(json_nullable_str "$fp")" "$(json_nullable_str "$url")"
        [ -z "$title" ] || printf ',"title":%s' "$(json_str "$title")"
        [ -z "$body" ] || printf ',"body":%s' "$(json_str "$body")"
        printf '}\n'
        return 0
    fi
    line=$outcome
    [ -z "$name" ] || line+=" name=$name"
    [ -z "$fp" ] || line+=" fingerprint=$fp"
    [ -z "$url" ] || line+=" url=$url"
    [ -z "$title" ] || line+=" title=$title"
    note "$line"
    [ -z "$body" ] || note "$body"
}

state_issue_ledger() {
    # state_issue_ledger FILE -> the fingerprints this machine already filed,
    # one per line. GitHub is the shared truth; this is the layer that still
    # answers when the network is down or the issue came from another machine.
    [ -f "$1" ] || return 0
    sed -n 's/^ts=[0-9][0-9]* fp=\([0-9a-fA-F][0-9a-fA-F]*\) .*/\1/p' "$1"
}

state_issue_known() {
    # state_issue_known FPS FP -> 0 when FP is already in the newline list
    printf '%s\n' "$1" | grep -qxF -- "$2"
}

state_issue_record() {
    # state_issue_record FILE FP NAME -> one line per filed fingerprint. A
    # dry run never calls it: it reports what a real run would file, and
    # recording would make that real run answer dedup.
    (umask 077; printf 'ts=%s fp=%s name=%s\n' "$(date +%s)" "$2" "$3" >>"$1") ||
        die "monitor: cannot write issue ledger: $1"
}

state_issue_ignored() {
    # state_issue_ignored FP -> 0 when .state-monitor-ignore silences it. The
    # file is one fingerprint per line, and a `#` comment is allowed so the
    # reason a chrome is benign can live beside it.
    local file="$ROOT/$STATE_IGNORE"
    [ -f "$file" ] || return 1
    sed -e 's/#.*$//' -e 's/[[:space:]]//g' "$file" | grep -qxF -- "$1"
}

state_issue_ignore_add() {
    # state_issue_ignore_add FP -> record FP once, so --ignore-fp is a
    # persistent silence rather than this run's opinion.
    state_issue_ignored "$1" && return 0
    printf '%s\n' "$1" >>"$ROOT/$STATE_IGNORE" ||
        die "monitor: cannot write $ROOT/$STATE_IGNORE"
}

state_issue_known_fps() {
    # state_issue_known_fps SLUG [LABEL [MARKER]] -> the fingerprints already
    # marked on an issue, one per line. One `gh issue list` per run over the
    # label, not a search: the search index lags right after a creation, which
    # is exactly when a repeated scan runs. A failure returns 1, and the
    # caller files nothing rather than guess what is already open. LABEL and
    # MARKER are `monitor --file-issues`'s state-unknown pair unless a caller
    # files a family of its own (#485), so the two share this one query.
    local slug="$1" label="${2:-state-unknown}" marker="${3:-freebuff-state-fp}"
    local bodies
    bodies=$("${GH_BIN:-gh}" issue list -R "$slug" --label "$label" \
        --state all --limit 200 --json body --jq '.[].body' 2>/dev/null) ||
        return 1
    printf '%s\n' "$bodies" |
        sed -n "s/.*<!-- $marker: \([0-9a-fA-F][0-9a-fA-F]*\) -->.*/\1/p"
}

state_issue_version() {
    # state_issue_version -> a short label for the copy that filed the issue:
    # the commit of the checkout it runs from. The shipped file carries no
    # version string, so a copy outside a checkout says so instead of
    # inventing one.
    local dir ref=''
    dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd) || dir=''
    if [ -n "$dir" ]; then
        ref=$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || true)
    fi
    printf '%s' "${ref:-unknown}"
}

state_issue_body() {
    # state_issue_body FP NAME FIRST LAST VERSION WINDOW EVIDENCE -> the body
    # of one state-unknown issue. The marker is the first line so the label
    # query needs no prose, and everything after it is what a reader needs to
    # recognise the chrome. Both the window and the evidence are already
    # redacted; the timestamps are epoch seconds, which needs no date tool.
    printf '%s\n' \
        "<!-- freebuff-state-fp: $1 -->" \
        '' \
        'A live session pane matched no state rule, so `monitor` reports' \
        '`state=unknown`. This issue was filed automatically by' \
        '`spawn-freebuff-agent monitor --file-issues`; close it once the chrome' \
        'is classified, or silence it with `--ignore-fp`.' \
        '' \
        "- fingerprint: \`$1\`" \
        "- session: \`fb-$2\`" \
        "- first seen: $3 (epoch)" \
        "- last seen: $4 (epoch)" \
        "- tool: spawn-freebuff-agent $5" \
        '' \
        '### Window' \
        '' \
        'The last twelve normalised lines of chrome, redacted:' \
        '' \
        '```' \
        "$6" \
        '```' \
        '' \
        '### Evidence' \
        '' \
        '```' \
        "$7" \
        '```'
}

state_issue_file() {
    # state_issue_file NAME FP EVIDENCE NOW -> one decision for one unknown
    # pane, printed as a report. Filing needs a window that survived
    # redaction, no --ignore-fp silence, a fingerprint nobody has filed and
    # room under --max-issues; every other outcome is said out loud instead of
    # being dropped. The STATE_ISSUES_* variables come from monitor.
    local name="$1" fp="$2" block="$3" now="$4"
    local window evidence first title body url
    window=$(monitor_window "$block" | redact_window)
    # An empty report is not evidence: a body with the chrome removed says
    # nothing about the pane and would only be noise in the tracker.
    if [ -z "$(printf '%s' "$window" | tr -d '[:space:]')" ]; then
        state_issue_note "$STATE_ISSUES_JSON" skipped=empty-window "$name" "$fp"
        return 0
    fi
    if state_issue_ignored "$fp"; then
        state_issue_note "$STATE_ISSUES_JSON" skipped=ignored "$name" "$fp"
        return 0
    fi
    if state_issue_known "$STATE_ISSUES_KNOWN" "$fp"; then
        state_issue_note "$STATE_ISSUES_JSON" dedup=hit "$name" "$fp"
        return 0
    fi
    if [ "$STATE_ISSUES_COUNT" -ge "$STATE_ISSUES_MAX" ]; then
        state_issue_note "$STATE_ISSUES_JSON" skipped=max-issues "$name" "$fp"
        return 0
    fi
    first=$(monitor_first_seen "$STATE_ISSUES_LEDGER" "$fp")
    is_num "$first" || first=$now
    evidence=$(monitor_evidence "$block" | redact_window)
    title="monitor: unknown pane state (fp ${fp:0:12})"
    body=$(state_issue_body "$fp" "$name" "$first" "$now" \
        "$(state_issue_version)" "$window" "$evidence")
    if [ "$STATE_ISSUES_DRY" = 1 ]; then
        state_issue_note "$STATE_ISSUES_JSON" would-file "$name" "$fp" \
            '' "$title" "$body"
        return 0
    fi
    # The label is created on first use and tolerated afterwards: --force is
    # an update when it exists, and a failure here must not stop the filing.
    "${GH_BIN:-gh}" label create state-unknown -R "$STATE_ISSUES_SLUG" --force \
        --color B60205 --description 'a pane no state rule could classify' \
        >/dev/null 2>&1 || true
    if url=$("${GH_BIN:-gh}" issue create -R "$STATE_ISSUES_SLUG" \
        --label state-unknown --title "$title" --body "$body" 2>/dev/null); then
        url=$(printf '%s\n' "$url" | tail -n 1)
        STATE_ISSUES_COUNT=$((STATE_ISSUES_COUNT + 1))
        # The run's own memory first, so a second session with the same chrome
        # in this scan is already a hit without another API call.
        STATE_ISSUES_KNOWN+=$'\n'"$fp"
        state_issue_record "$ROOT/$STATE_ISSUE_LEDGER" "$fp" "$name"
        state_issue_note "$STATE_ISSUES_JSON" filed "$name" "$fp" "$url"
    else
        state_issue_note "$STATE_ISSUES_JSON" skipped=gh-failed "$name" "$fp"
    fi
}

monitor_scan() {
    # monitor_scan LEDGER STUCK_AFTER MAX_BYTES FAIL_ON JSON -> one scan of
    # every live session. classify_state reads the pane once per session (and
    # twice only for its own documented unknown rescan; the monitor adds no
    # capture of its own). A transition appends one ledger line, a state held
    # past the deadline appends one stuck flag, and the fourth transition
    # inside the window prints one flapping report. Returns 3 when FAIL_ON is
    # unknown and a session is unclassified, 0 otherwise.
    local ledger="$1" stuck_after="$2" max="$3" fail_on="$4" json="$5"
    local now name state rule fp block history prev run_start transitions
    local was_stuck record stuck flapping unknown=0 rc=0
    now=$(date +%s)

    while IFS= read -r name; do
        [ -n "$name" ] || continue
        # Session names come from tmux, so one is checked before it is used
        # anywhere, as every other reader of one does.
        if ! valid_name "$name"; then
            printf 'monitor: skip invalid session name: fb-%s\n' "$name" >&2
            continue
        fi
        block=$(classify_state "$name" "$REFUSAL_WINDOW" pane)
        state=$(evidence_field "$block" state)
        rule=$(evidence_field "$block" rule)
        fp=$(evidence_field "$block" window_sha256)
        # A verdict from a file has no window to hash, so its fingerprint is
        # its own state and rule: stable while nothing changes, distinct
        # across states.
        [ -n "$fp" ] ||
            fp=$(printf 'state=%s\nrule=%s\n' "$state" "$rule" | sha256_hex)
        [ -n "$state" ] || state=unknown
        [ -n "$rule" ] || rule=no-rule-matched
        [ "$state" != unknown ] || unknown=$((unknown + 1))

        history=$(monitor_history "$ledger" "$name" "$now" "$MONITOR_FLAP_WINDOW")
        prev=$(evidence_field "$history" prev)
        run_start=$(evidence_field "$history" run_start)
        transitions=$(evidence_field "$history" transitions)
        was_stuck=$(evidence_field "$history" stuck)
        is_num "$run_start" || run_start=0
        is_num "$transitions" || transitions=0
        [ -n "$was_stuck" ] || was_stuck=no

        if [ "$state" != "$prev" ]; then
            # Seconds spent in the state that is ending; an empty prev is the
            # first sight of the session and has no earlier clock.
            stuck=0
            if [ -n "$prev" ] && [ "$run_start" -gt 0 ] &&
                [ "$now" -gt "$run_start" ]; then
                stuck=$((now - run_start))
            fi
            record=$(monitor_record "$now" "$name" "$state" "$prev" "$rule" "$fp" "$stuck")
            monitor_append "$ledger" "$max" "$record"
            monitor_print "$record" '' "$json"
            # Filing follows the recorded transition, not every poll: a chrome
            # that stays unknown for an hour is one sighting, and the dedup
            # layers would otherwise print a hit on every scan.
            if [ "$STATE_ISSUES_ON" = 1 ] && [ "$state" = unknown ]; then
                state_issue_file "$name" "$fp" "$block" "$now"
            fi
            # A flap is reported where it is crossed, so one burst of
            # transitions is one report rather than one per further poll.
            [ $((transitions + 1)) -eq $((MONITOR_FLAP_LIMIT + 1)) ] || continue
            flapping=$(monitor_record "$now" "$name" "$state" "$state" "$rule" "$fp" 0)
            monitor_print "$flapping" flapping "$json"
        elif ! state_is_terminal "$state" && [ "$run_start" -gt 0 ] &&
            [ "$now" -gt $((run_start + stuck_after)) ] &&
            [ "$was_stuck" = no ]; then
            stuck=$((now - run_start))
            record=$(monitor_record "$now" "$name" "$state" "$state" "$rule" "$fp" "$stuck")
            monitor_append "$ledger" "$max" "$record"
            monitor_print "$record" stuck "$json"
        fi
    done <<<"$(live_sessions | sed 's/^fb-//' | LC_ALL=C sort)"

    if [ "$fail_on" = unknown ] && [ "$unknown" -gt 0 ]; then
        rc=3
    fi
    return "$rc"
}

monitor() {
    local interval="$MONITOR_INTERVAL" once=0 stuck_after="$MONITOR_STUCK_AFTER"
    local json=0 ledger='' max="$MONITOR_LEDGER_MAX" fail_on='' rc=0 dir
    local file_issues=0 max_issues="$MONITOR_MAX_ISSUES" dry=0 ignore_fp=''
    local slug='' known=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --interval) interval=${2:-}; shift 2 ;;
            --once) once=1; shift ;;
            --stuck-after) stuck_after=${2:-}; shift 2 ;;
            --json) json=1; shift ;;
            --ledger) ledger=${2:-}; shift 2 ;;
            --ledger-max-bytes) max=${2:-}; shift 2 ;;
            --fail-on) fail_on=${2:-}; shift 2 ;;
            --file-issues) file_issues=1; shift ;;
            --max-issues) max_issues=${2:-}; shift 2 ;;
            --dry-run) dry=1; shift ;;
            --ignore-fp) ignore_fp=${2:-}; shift 2 ;;
            -h|--help) usage_for monitor; exit 0 ;;
            *) die "monitor: unsupported argument: $1" ;;
        esac
    done
    is_duration "$interval" ||
        die "monitor: --interval must be a number greater than zero"
    is_num "$stuck_after" || die "monitor: --stuck-after must be a number"
    is_num "$max" || die "monitor: --ledger-max-bytes must be a number"
    [ "$max" -gt 0 ] ||
        die "monitor: --ledger-max-bytes must be greater than zero"
    is_num "$max_issues" || die "monitor: --max-issues must be a number"
    case "$fail_on" in
        ''|unknown) ;;
        *) die "monitor: --fail-on must be unknown" ;;
    esac
    if [ -n "$ignore_fp" ]; then
        case "$ignore_fp" in
            *[!0-9a-fA-F]*) die "monitor: --ignore-fp must be a hex fingerprint" ;;
        esac
    fi
    [ -n "$ledger" ] || ledger="$ROOT/$STATE_LEDGER"
    dir=$(dirname -- "$ledger")
    [ -d "$dir" ] || die "monitor: ledger directory does not exist: $dir"
    # The ledger is runtime state in the repository root like the other two, so
    # a repo that only ever ran the monitor still cannot commit it.
    ensure_excludes

    # Filing state (#44) is off unless asked for, and each layer reads what it
    # can once per run: the label set is shared, the ledger is local, and both
    # are needed before the first scan so the first unknown is deduped too.
    STATE_ISSUES_ON=0
    STATE_ISSUES_SLUG=''
    STATE_ISSUES_KNOWN=''
    STATE_ISSUES_MAX=$max_issues
    STATE_ISSUES_DRY=$dry
    STATE_ISSUES_JSON=$json
    STATE_ISSUES_LEDGER=$ledger
    STATE_ISSUES_COUNT=0
    if [ -n "$ignore_fp" ]; then
        state_issue_ignore_add "$ignore_fp"
    fi
    if [ "$file_issues" = 1 ]; then
        slug=$(repo_slug)
        if [ -z "$slug" ]; then
            printf 'monitor: no GitHub origin here; --file-issues files nothing\n' >&2
            state_issue_note "$json" skipped=no-repo '' ''
        elif ! command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            printf 'monitor: gh not found; --file-issues files nothing\n' >&2
            state_issue_note "$json" skipped=gh-missing '' ''
        elif ! known=$(state_issue_known_fps "$slug"); then
            printf 'monitor: gh could not list %s issues (not authenticated?); --file-issues files nothing\n' \
                "$slug" >&2
            state_issue_note "$json" skipped=gh-unavailable '' ''
        else
            STATE_ISSUES_ON=1
            STATE_ISSUES_SLUG=$slug
            STATE_ISSUES_KNOWN="$known"$'\n'"$(state_issue_ledger "$ROOT/$STATE_ISSUE_LEDGER")"
        fi
    fi

    while :; do
        rc=0
        monitor_scan "$ledger" "$stuck_after" "$max" "$fail_on" "$json" ||
            rc=$?
        [ "$once" = 0 ] || break
        sleep "$interval"
    done
    return "$rc"
}

