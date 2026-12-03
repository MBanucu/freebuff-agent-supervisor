# ---- attach, tail, send and stop ----
# The terminal actions: attach to the pane, read it without a terminal, send a
# follow-up, stop explicitly.

# How often the detach-on-done watcher looks at the run, in seconds (#29).
ATTACH_POLL=1

attach_watcher() {
    # attach_watcher TMUX SESSION NAME TIMEOUT -> the detach-on-done helper:
    # 0 when the run is over and the client was detached, 2 when TIMEOUT ran
    # out (the client is detached there too). It reads the result file and the
    # session, and it ends the view, never the run: no kill-session and no
    # worktree change. A session that is gone ends it without a detach, because
    # there is no client left to detach, and TIMEOUT 0 is no bound. The caller
    # kills it when its own client goes first (Ctrl-b d), so it cannot outlive
    # the attach. STARTED is the epoch the caller began at, so `--timeout` is
    # the command's deadline rather than the watcher's: everything attach does
    # before the fork (and however long the subshell waits to be scheduled)
    # would otherwise be outside the window (#520).
    local tmux=$1 session=$2 name=$3 timeout=$4 started=${5:-} now
    [ -n "$started" ] || started=$(date +%s)
    while :; do
        if state_is_terminal "$(result_state "$ROOT/.worktrees/$name")"; then
            "$tmux" detach-client -s "$session" 2>/dev/null || true
            return 0
        fi
        "$tmux" has-session -t "$session" 2>/dev/null || return 0
        now=$(date +%s)
        if [ "$timeout" -gt 0 ] && [ $((now - started)) -ge "$timeout" ]; then
            "$tmux" detach-client -s "$session" 2>/dev/null || true
            return 2
        fi
        sleep "$ATTACH_POLL"
    done
}

attach() {
    # attach NAME [-r|--read-only] [--detach-on-done] [--timeout N] [--print]
    # The pane in a tmux client, for a human at a keyboard (#29). -r/--read-only
    # attaches with tmux's -r, which renders the session and drops every
    # keystroke, so looking at a working agent cannot type into it.
    # --detach-on-done starts attach_watcher, which detaches the client when the
    # run writes .agent-result or the session is gone; --timeout N detaches and
    # exits 2 or nothing kills the session or its worktree. --print writes the
    # argv it would run and exits, so the construction is readable without a
    # terminal and a caller can compose its own invocation. A session the tool
    # reads as working is named on stderr before the client starts: the warning
    # is advice, and stderr keeps it out of the pane.
    local name='' readonly=0 detach=0 timeout=0 print=0
    local tmux session watcher='' rc wrc state started
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage_for attach; exit 0 ;;
            -r|--read-only) readonly=1; shift ;;
            --detach-on-done) detach=1; shift ;;
            --timeout) timeout=${2:-}; shift 2 ;;
            --print) print=1; shift ;;
            -*) die "attach: unsupported argument: $1" ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                else
                    die "attach: unexpected argument: $1"
                fi
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name attach
    valid_name "$name" || die "attach: invalid name"
    is_num "$timeout" || die "attach: --timeout must be a number"
    if [ "$detach" = 0 ] && [ "$timeout" -gt 0 ]; then
        die "attach: --timeout needs --detach-on-done"
    fi
    # The timeout's clock starts here, before the tmux lookup and the state
    # read: a `--timeout N` is N seconds of the caller's time (#520).
    started=$(date +%s)
    tmux=$(tmux_bin) || die "attach: tmux not found"
    session="fb-$name"
    # The state read happens before any client exists, so the warning is the
    # last thing the terminal shows before the pane takes it: typing into a
    # working agent corrupts its turn.
    state=$(session_state "$name")
    if [ "$state" = working ]; then
        printf 'attach: %s is working; typing corrupts its turn (-r watches read-only)\n' \
            "$name" >&2
    fi
    if [ "$print" = 1 ]; then
        if [ "$readonly" = 1 ]; then
            printf '%s attach -r -t %s\n' "$tmux" "$session"
        else
            printf '%s attach -t %s\n' "$tmux" "$session"
        fi
        exit 0
    fi
    [ -t 0 ] && [ -t 1 ] || die "attach: needs a terminal"
    if [ "$detach" = 0 ]; then
        # Delegation stays exec, so the client is the process and its signals
        # are its own.
        if [ "$readonly" = 1 ]; then
            exec "$tmux" attach -r -t "$session"
        fi
        exec "$tmux" attach -t "$session"
    fi
    # --detach-on-done needs a live parent while the client runs, so this path
    # cannot exec: the watcher is a child and the client runs in the
    # foreground. Its stdin is /dev/null, so the helper cannot take a keystroke.
    attach_watcher "$tmux" "$session" "$name" "$timeout" "$started" \
        </dev/null &
    watcher=$!
    if [ "$readonly" = 1 ]; then
        "$tmux" attach -r -t "$session"
    else
        "$tmux" attach -t "$session"
    fi
    rc=$?
    # The client is gone, by the user or by the watcher: the helper has nothing
    # left to detach, so it must not outlive the attach. Its 2 is the one
    # verdict the caller still needs.
    if kill -0 "$watcher" 2>/dev/null; then
        kill "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
        exit "$rc"
    fi
    wait "$watcher" 2>/dev/null
    wrc=$?
    if [ "$wrc" = 2 ]; then
        exit 2
    fi
    exit "$rc"
}

# The pane tail `tail` prints and polls (default 40), and how far a window may
# have moved in one interval before the overlap scan gives up and the whole
# window is printed: a dump of more lines than this is new either way.
TAIL_LINES=40
TAIL_OVERLAP_MAX=64

tail_session() {
    # tail_session NAME [--lines N] [--follow] [--interval N] [--timeout N]
    #                      [--until done]
    # The pane for a caller that is not a human at a keyboard (#30): plain
    # pane text on stdout, no tmux client and no TTY. Without --follow it
    # prints the last --lines lines and exits. With --follow it prints those
    # once and then only what changed.
    #
    # The new-line rule, written down because a pane scrolls: a full line diff
    # is overkill for 40 lines, so each poll takes the longer of
    # the longest common prefix and the longest overlap where the tail of the
    # previous window is the head of the new one. The overlap is what makes a
    # one-line scroll print one line instead of the whole pane; the prefix is
    # what makes an in-place redraw print from the line that changed. A
    # trailing run that is unchanged at the same index was already shown, so
    # the animated chrome below a change is not repeated every poll.
    local name='' lines=$TAIL_LINES follow=0 interval=1 timeout=0 until=''
    local tmux session text prev_text='' line
    local i j n m limit k found start now state
    local -a prev=() cur=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage_for tail; exit 0 ;;
            --lines) lines=${2:-}; shift 2 ;;
            --follow) follow=1; shift ;;
            --interval) interval=${2:-}; shift 2 ;;
            --timeout) timeout=${2:-}; shift 2 ;;
            --until) until=${2:-}; shift 2 ;;
            -*) die "tail: unsupported argument: $1" ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                else
                    die "tail: unexpected argument: $1"
                fi
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name tail
    valid_name "$name" || die "tail: invalid name"
    is_num "$lines" || die "tail: --lines must be a number"
    [ "$lines" -ge 1 ] || die "tail: --lines must be at least 1"
    is_duration "$interval" ||
        die "tail: --interval must be a positive number of seconds"
    is_num "$timeout" || die "tail: --timeout must be a number"
    case "$until" in
        '') ;;
        done) [ "$follow" = 1 ] || die "tail: --until needs --follow" ;;
        *) die "tail: --until only knows done" ;;
    esac
    tmux=$(tmux_bin) || die "tail: tmux not found"
    session="fb-$name"
    if ! "$tmux" has-session -t "$session" 2>/dev/null; then
        printf 'tail: %s is not running\n' "$session" >&2
        exit 5
    fi

    # One shape for both modes: the last --lines of the pane, which is also the
    # window each poll compares. A cap keeps a phone's follow loop cheap.
    text=$("$tmux" capture-pane -p -t "$session" -S "-$lines" 2>/dev/null || true)
    [ -z "$text" ] || printf '%s\n' "$text"
    [ "$follow" = 1 ] || exit 0
    prev_text=$text
    start=$(date +%s)

    while :; do
        sleep "$interval"
        now=$(date +%s)
        if [ "$timeout" -gt 0 ] && [ $((now - start)) -ge "$timeout" ]; then
            printf 'tail: timeout after %ss\n' "$timeout" >&2
            exit 2
        fi
        text=$("$tmux" capture-pane -p -t "$session" -S "-$lines" 2>/dev/null || true)
        prev=()
        cur=()
        if [ -n "$prev_text" ]; then
            while IFS= read -r line; do
                prev+=("$line")
            done <<<"$prev_text"
        fi
        if [ -n "$text" ]; then
            while IFS= read -r line; do
                cur+=("$line")
            done <<<"$text"
        fi
        n=${#prev[@]}
        m=${#cur[@]}
        k=0
        if [ "$n" -gt 0 ] && [ "$m" -gt 0 ]; then
            limit=$n
            [ "$m" -ge "$limit" ] || limit=$m
            while [ "$k" -lt "$limit" ] &&
                [ "${prev[$k]}" = "${cur[$k]}" ]; do
                k=$((k + 1))
            done
            # No full prefix: the window may have scrolled, where the tail of
            # what was shown is the head of the new capture.
            if [ "$k" -lt "$limit" ]; then
                i=$limit
                found=$((limit - TAIL_OVERLAP_MAX))
                [ "$found" -ge 1 ] || found=1
                while [ "$i" -ge "$found" ]; do
                    j=0
                    while [ "$j" -lt "$i" ] &&
                        [ "${prev[$((n - i + j))]}" = "${cur[$j]}" ]; do
                        j=$((j + 1))
                    done
                    if [ "$j" -eq "$i" ]; then
                        [ "$i" -le "$k" ] || k=$i
                        break
                    fi
                    i=$((i - 1))
                done
            fi
        fi
        # The unchanged tail at the same index was printed before: trim it, so
        # a spinner or a status bar below a change is not reprinted each poll.
        i=$m
        while [ "$i" -gt "$k" ] && [ $((i - 1)) -lt "$n" ] &&
            [ "${cur[$((i - 1))]}" = "${prev[$((i - 1))]}" ]; do
            i=$((i - 1))
        done
        while [ "$k" -lt "$i" ]; do
            printf '%s\n' "${cur[$k]}"
            k=$((k + 1))
        done
        prev_text=$text
        if [ "$until" = done ]; then
            state=$(result_state "$ROOT/.worktrees/$name")
            if state_is_terminal "$state"; then
                exit 0
            fi
            if ! "$tmux" has-session -t "$session" 2>/dev/null; then
                printf 'tail: %s is gone\n' "$session" >&2
                exit 5
            fi
        fi
    done
}

worktree_issue() {
    # worktree_issue WORKTREE -> the issue the worktree was launched for, from
    # the gh record start wrote or, when that is absent, from the task header.
    local wt=${1-} file issue=''
    file="$wt/$GH_STATE_FILE"
    if [ -f "$file" ]; then
        issue=$(sed -n 's/^issue=//p' "$file" 2>/dev/null | head -n 1 || true)
    fi
    file="$wt/.task.md"
    if [ -z "$issue" ] && [ -f "$file" ]; then
        issue=$(sed -n 's/^# Task: issue #\([0-9][0-9]*\).*/\1/p' "$file" 2>/dev/null |
            head -n 1 || true)
    fi
    printf '%s' "$issue"
}

queue_leave() {
    # queue_leave TMUX SESSION NAME TARGET HELD TIMEOUT POLL ->
    # 0 when HELD began a turn on another model, 1 when the transition stopped,
    # 2 when HELD was accepted but queued again (or, with no HELD, when the new
    # model queues too). The vendor parks a queued turn (#267) and the hour is
    # charged at submit, so leaving costs nothing: Escape, /model, the picker
    # walk #125 already trusts, then HELD. HELD comes from the caller and is
    # never read back from scrollback; a step that fails sends no further keys
    # and says where it stopped (#268). TARGET may be empty: the picker then
    # chooses a clean zero-hour model other than the one being left, so the
    # queue policy and `send --model` share this one walk (#269). With an empty
    # HELD the switch is the whole action and nothing is typed after it.
    local tmux=$1 session=$2 name=$3 want=$4 held=$5 timeout=$6 poll=$7
    local wt="$ROOT/.worktrees/$name" pane from steps='esc' polls i=0
    local proof='' rc=0 title_before queue_line position attempt
    pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
    from=$(model_footer "$pane")
    queue_line=$(first_match "$QUEUE_RE" "$pane")
    position=$(printf '%s\n' "$queue_line" |
        grep -oE '#[0-9]+' | head -n 1 | tr -d '#' || true)
    if [ -n "$want" ] &&
        [ "$(model_norm "$from")" = "$(model_norm "$want")" ]; then
        note "queue=left session=$session from=$from to=$want steps=none switched=no sent=no reason=same-model"
        return 1
    fi
    "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
    # Escape abandons the parked turn. It is only safe to type /model once the
    # composer reads `Enter a coding task`: a draft still in the line means the
    # Escape did not settle the pane, and typing would append to that draft.
    polls=$(ready_polls "$READY_TIMEOUT" "$poll")
    while [ "$i" -lt "$polls" ]; do
        pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
        if composer_cleared "$pane" &&
            composer_line "$pane" | grep -qF 'Enter a coding task'; then
            break
        fi
        i=$((i + 1))
        sleep "$poll"
    done
    if [ "$i" -ge "$polls" ]; then
        note "queue=left session=$session from=$from to=$want steps=esc switched=no sent=no reason=draft-dirty"
        return 1
    fi
    if ! model_choose "$tmux" "$session" "$wt" "$want" "$from"; then
        note "queue=left session=$session from=$from to=${want:-auto} steps=esc,model switched=no sent=no reason=no-target detail=$MODEL_ERROR"
        return 1
    fi
    steps='esc,model,walk,select'
    if printf '%s\n' "$MODEL_PRICE" | grep -qi 'paid plan'; then
        note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=no reason=paid-plan"
        return 1
    fi
    # One ledger entry per transition (#261), written by the transition itself
    # so an explicit `send --model` and the policy's automatic choice share it.
    # The policy reads these lines back instead of a counter, so the 2-switch
    # budget spans a send and a later watch of the same session (#269).
    attempt=$(( $(transition_count "$name" model-switch) + 1 ))
    transition_append "$name" "$session" queueing model-switch \
        capacity-queue "$from" "$position" "$attempt" switch
    model_memory_queued "$from" || model_memory_note queued - "$from"
    if [ -z "$held" ]; then
        # watch has no held text: the switch itself is the action, and the
        # parked turn is abandoned by the Escape. Nothing is typed after it.
        if [ "$(evidence_field "$(classify_state "$name" "$REFUSAL_WINDOW" pane)" state)" = queueing ]; then
            note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=no held=none proof=queued"
            return 2
        fi
        note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=no held=none"
        return 0
    fi
    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$held"
    sleep 0.2
    "$tmux" send-keys -t "$session" C-m
    await_submission "$tmux" "$session" "$title_before" "$timeout" "$poll" || rc=$?
    proof=$SUBMIT_PROOF
    steps=$steps',resend'
    case "$rc" in
        1)
            note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=no reason=no-turn elapsed=${SUBMIT_ELAPSED}s"
            return 1
            ;;
        2)
            note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=no reason=refused elapsed=${SUBMIT_ELAPSED}s"
            return 1
            ;;
    esac
    if [ "$proof" != turn-began ]; then
        # The re-send was accepted but the new model queues too. That is the
        # policy's call (#269), not this transition's: report it, do not switch
        # again here.
        note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=yes proof=queued elapsed=${SUBMIT_ELAPSED}s"
        return 2
    fi
    model_memory_success "$MODEL_RESOLVED" "$MODEL_PRICE" || true
    note "queue=left session=$session from=$from to=$MODEL_RESOLVED steps=$steps switched=yes sent=yes proof=turn-began elapsed=${SUBMIT_ELAPSED}s"
    return 0
}

hours_leave() {
    # hours_leave TMUX SESSION NAME HELD [WANT] TIMEOUT POLL ->
    # 0 when HELD began a turn on another model, 1 when the transition stopped,
    # 2 when HELD was accepted but queued. An hours refusal means the model
    # already chosen spends hours: Escape clears the overlay, the picker walk
    # chooses a zero-hour entry (never the refused one, never a Paid plan),
    # and HELD is typed again. The refused name is remembered as costing hours
    # first, so a picker that still calls it free cannot choose it again. This
    # is the observed cost set of #259, kept beside the picker in
    # .supervisor-models rather than in a second cache.
    local tmux=$1 session=$2 name=$3 held=$4 want=${5-} timeout=$6 poll=$7
    local wt="$ROOT/.worktrees/$name" pane from='' steps='esc' polls i=0
    local title_before rc=0 proof attempt
    pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
    from=$(model_refused_names "$pane" | head -n 1)
    [ -n "$from" ] || from=$(model_footer "$pane")
    model_refusal_note "$pane" || true
    if [ -n "$want" ] &&
        [ "$(model_norm "$want")" = "$(model_norm "$from")" ]; then
        # --model named the model that just refused, so there is no point
        # trying it again: fall back to the walk's own zero-hour target.
        want=''
    fi
    "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
    # Escape dismisses the overlay and returns to the draft. Typing /model
    # before the composer reads `Enter a coding task` would append to whatever
    # is still in it, so the recovery waits for the clear line first.
    polls=$(ready_polls "$READY_TIMEOUT" "$poll")
    while [ "$i" -lt "$polls" ]; do
        pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
        if composer_cleared "$pane" &&
            composer_line "$pane" | grep -qF 'Enter a coding task'; then
            break
        fi
        i=$((i + 1))
        sleep "$poll"
    done
    if [ "$i" -ge "$polls" ]; then
        note "hours=left session=$session from=${from:--} model=none steps=esc switched=no sent=no reason=draft-dirty"
        return 1
    fi
    if ! model_choose "$tmux" "$session" "$wt" "$want" "$from"; then
        note "hours=left session=$session from=${from:--} model=none steps=esc switched=no sent=no reason=no-target detail=$MODEL_ERROR"
        return 1
    fi
    steps='esc,model,walk,select'
    attempt=$(( $(transition_count "$name" model-switch) + 1 ))
    transition_append "$name" "$session" hours model-switch hours-refusal \
        "$from" '-' "$attempt" switch
    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$held"
    sleep 0.2
    "$tmux" send-keys -t "$session" C-m
    await_submission "$tmux" "$session" "$title_before" "$timeout" "$poll" || rc=$?
    proof=$SUBMIT_PROOF
    steps=$steps',resend'
    case "$rc" in
        1)
            note "hours=left session=$session from=${from:--} to=$MODEL_RESOLVED steps=$steps switched=yes sent=no reason=no-turn elapsed=${SUBMIT_ELAPSED}s"
            return 1
            ;;
        2)
            note "hours=left session=$session from=${from:--} to=$MODEL_RESOLVED steps=$steps switched=yes sent=no reason=refused elapsed=${SUBMIT_ELAPSED}s"
            return 1
            ;;
    esac
    if [ "$proof" != turn-began ]; then
        note "hours=left session=$session from=${from:--} to=$MODEL_RESOLVED steps=$steps switched=yes sent=yes proof=queued elapsed=${SUBMIT_ELAPSED}s"
        return 2
    fi
    model_memory_success "$MODEL_RESOLVED" "$MODEL_PRICE" || true
    note "hours=left session=$session from=${from:--} to=$MODEL_RESOLVED steps=$steps switched=yes sent=yes proof=turn-began elapsed=${SUBMIT_ELAPSED}s"
    return 0
}

QUEUE_LEFT=0

queue_policy() {
    # queue_policy TMUX SESSION NAME HELD TIMEOUT POLL WAIT ->
    # 0 when the queue cleared or a switch began a turn, 1 when the transition
    # stopped, 2 when the switch budget is exhausted (the verdict is printed).
    # One loop for every caller that can meet the capacity queue: it waits
    # without pressing a key, then leaves the model with queue_leave, and
    # remembers the model it saw queueing. The wait is bounded by WAIT and by
    # the queue's own ETA on the first sighting, so a 300s queue with a 120s
    # budget switches at once instead of waiting out a wait that cannot help.
    # The switch count is the transition ledger's, so the budget is one per
    # session across processes; after QUEUE_SWITCH_MAX it prints the exhausted
    # verdict and sends nothing more (#269). QUEUE_LEFT says a switch was made
    # and a caller's earlier `proof=queued` is stale.
    local tmux=$1 session=$2 name=$3 held=$4 timeout=$5 poll=$6 wait=$7
    local started now block state qmodel qpos qeta deadline deadline_secs
    local rc first=1 waited pane
    QUEUE_LEFT=0
    started=$(date +%s)
    while :; do
        block=$(classify_state "$name" "$REFUSAL_WINDOW" pane)
        state=$(evidence_field "$block" state)
        [ "$state" = queueing ] || return 0
        qmodel=$(evidence_field "$block" queue_model)
        qpos=$(evidence_field "$block" queue_position)
        qeta=$(evidence_field "$block" queue_eta_s)
        model_memory_queued "$qmodel" ||
            model_memory_note queued - "$qmodel"
        if [ "$(transition_count "$name" model-switch)" -ge "$QUEUE_SWITCH_MAX" ]; then
            waited=$(( $(date +%s) - started ))
            note "queue=exhausted model=${qmodel:--} position=${qpos:--} waited=${waited}s switches=$QUEUE_SWITCH_MAX"
            return 2
        fi
        # Wait for the queue to clear before spending a switch. The first
        # sighting trusts the queue's own ETA: when it already exceeds the
        # budget, waiting would only burn the budget and the caller's time.
        if [ "$first" = 1 ] && is_num "$qeta" && [ "$qeta" -gt "$wait" ]; then
            :
        else
            now=$(date +%s)
            deadline=$(( now + wait ))
            while :; do
                deadline_secs=$(( deadline - $(date +%s) ))
                [ "$deadline_secs" -gt 0 ] || break
                sleep "$poll"
                block=$(classify_state "$name" "$REFUSAL_WINDOW" pane)
                [ "$(evidence_field "$block" state)" = queueing ] ||
                    return 0
            done
        fi
        first=0
        rc=0
        queue_leave "$tmux" "$session" "$name" '' "$held" \
            "$timeout" "$poll" || rc=$?
        case "$rc" in
            0) QUEUE_LEFT=1; return 0 ;;
            2)
                QUEUE_LEFT=1
                # The new model queues too: decide again, still bounded by the
                # ledger's count.
                ;;
            *) return 1 ;;
        esac
    done
}

# ---- the queued steer (#537) ----
# `send` to a mid-turn agent is the transport's acceptance, not the agent's: the
# text waits behind the running turn, and a turn that outlives the session's
# hour takes it with it. Nothing in a turn frame can be read as proof that the
# queue is still there — the vendor does not draw it — so the record below is
# what makes "did my steer land?" answerable without a pane capture.

queued_record_file() {
    # queued_record_file NAME -> the record a queued send left in the worktree.
    printf '%s/%s' "$ROOT/.worktrees/$1" "$QUEUED_FILE"
}

queued_first_words() {
    # queued_first_words TEXT -> the record's single-line face: the first
    # non-blank line with its whitespace collapsed, cut to QUEUED_WORDS
    # characters. One awk that reads every line, because an early exit on a
    # long text closes the pipe on the writer and `set -o pipefail` turns that
    # into a failure of the send that is recording itself.
    printf '%s\n' "${1-}" | awk -v max="$QUEUED_WORDS" '
        taken == 0 && $0 ~ /[^[:space:]]/ {
            gsub(/[[:space:]]+/, " ", $0)
            sub(/^ /, "", $0)
            sub(/ $/, "", $0)
            print substr($0, 1, max)
            taken = 1
        }'
}

queued_read() {
    # queued_read NAME -> 0 when a queued send left a record, filling the
    # QUEUED_* fields from it. A read, not a settle: `sessions` prints what the
    # record says without capturing a pane or changing anything.
    local file
    QUEUED_STATE=''
    QUEUED_TEXT=''
    QUEUED_MARKER=''
    QUEUED_SESSION=''
    QUEUED_TS=''
    QUEUED_CHARS=''
    file=$(queued_record_file "$1")
    [ -f "$file" ] || return 1
    QUEUED_STATE=$(sed -n 's/^state=//p' "$file" 2>/dev/null | head -n 1 || true)
    QUEUED_TEXT=$(sed -n 's/^text=//p' "$file" 2>/dev/null | head -n 1 || true)
    QUEUED_MARKER=$(sed -n 's/^marker=//p' "$file" 2>/dev/null | head -n 1 || true)
    QUEUED_SESSION=$(sed -n 's/^session=//p' "$file" 2>/dev/null | head -n 1 || true)
    QUEUED_TS=$(sed -n 's/^ts=//p' "$file" 2>/dev/null | head -n 1 || true)
    QUEUED_CHARS=$(sed -n 's/^chars=//p' "$file" 2>/dev/null | head -n 1 || true)
    [ -n "$QUEUED_STATE" ] || QUEUED_STATE=pending
    return 0
}

queued_log() {
    # queued_log NAME LINE -> one timestamped line in that worktree's
    # .supervisor.log, where the rest of a run's evidence is. Best effort: the
    # send or stop that records it is not failed by a log it cannot write.
    local wt="$ROOT/.worktrees/$1" stamp
    shift
    [ -d "$wt" ] || return 0
    stamp=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    printf '%s %s\n' "$stamp" "$*" >>"$wt/.supervisor.log" 2>/dev/null || true
    return 0
}

queued_forget() {
    # queued_forget NAME -> the record and its text are done with.
    local wt="$ROOT/.worktrees/$1"
    rm -f "$wt/$QUEUED_FILE" "$wt/$QUEUED_TEXT_FILE" 2>/dev/null || true
    return 0
}

queued_write() {
    # queued_write NAME SESSION TEXT -> record the steer a mid-turn send parked.
    # Run evidence, so a worktree that cannot be written is not an error: the
    # send has already reported the proof it had.
    local name=$1 session=$2 text=$3 wt file prior='' prior_text='' marker
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || return 0
    file="$wt/$QUEUED_FILE"
    marker=$(queued_first_words "$text")
    [ -n "$marker" ] || marker='(unreadable text)'
    # A record this one replaces is named first, so a steer is never dropped
    # from the evidence: the record follows the newest queued send.
    if [ -f "$file" ]; then
        prior=$(sed -n 's/^state=//p' "$file" 2>/dev/null | head -n 1 || true)
        prior_text=$(sed -n 's/^text=//p' "$file" 2>/dev/null | head -n 1 || true)
        [ -z "$prior" ] ||
            queued_log "$name" "queued=superseded name=$name state=$prior text=$prior_text"
    fi
    (
        umask 077
        {
            printf 'session=%s\n' "$session"
            printf 'hash=%s\n' "$(brief_hash "$text")"
            printf 'chars=%s\n' "${#text}"
            printf 'ts=%s\n' "$(date +%s)"
            printf 'state=pending\n'
            printf 'marker=%s\n' "$marker"
            printf 'text=%s\n' "$marker"
        } >"$file"
        printf '%s' "$text" >"$wt/$QUEUED_TEXT_FILE"
    ) 2>/dev/null || true
    return 0
}

queued_lost() {
    # queued_lost NAME -> the session ended, or is about to, with the steer
    # still queued. The log names it with its first words and the record is
    # kept as state=lost, whose text is what `resume --resend` types again.
    local wt="$ROOT/.worktrees/$1" file
    wt="$ROOT/.worktrees/$1"
    file="$wt/$QUEUED_FILE"
    [ -f "$file" ] || return 0
    queued_read "$1" || return 0
    if [ "$QUEUED_STATE" != lost ]; then
        queued_log "$1" "queued=lost name=$1 session=$QUEUED_SESSION chars=$QUEUED_CHARS text=$QUEUED_TEXT"
        (
            umask 077
            sed 's/^state=pending$/state=lost/' "$file" >"$file.new" &&
                mv "$file.new" "$file"
        ) 2>/dev/null || true
        QUEUED_STATE=lost
    fi
    QUEUED_VERDICT=lost
    return 0
}

queued_settle() {
    # queued_settle NAME [CLOSING] -> what became of the queued steer, in
    # QUEUED_VERDICT: empty (no record), pending, delivered or lost.
    # The vendor's queue is not drawn in a turn frame, so absence proves
    # nothing and only one sighting clears the record: the text drawn as a
    # submitted turn — in the pane and outside the composer — which is what a
    # later turn does with it. A session that is gone, or a CLOSING caller
    # whose pane is about to be killed, settles the record as lost instead.
    local name=$1 closing=${2:-0} tmux session pane composer
    QUEUED_VERDICT=''
    queued_read "$name" || return 0
    if [ "$QUEUED_STATE" = lost ]; then
        QUEUED_VERDICT=lost
        return 0
    fi
    tmux=$(tmux_bin 2>/dev/null || true)
    session=$QUEUED_SESSION
    [ -n "$session" ] || session="fb-$name"
    if [ -z "$tmux" ] ||
        ! "$tmux" has-session -t "$session" 2>/dev/null; then
        queued_lost "$name"
        return 0
    fi
    if [ -n "$QUEUED_MARKER" ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        composer=$(composer_line "$pane")
        if printf '%s\n' "$composer" | grep -qF -- "$QUEUED_MARKER"; then
            # Still in the input box: the queue has not been consumed.
            :
        elif printf '%s\n' "$pane" | grep -qF -- "$QUEUED_MARKER"; then
            # Drawn as a submitted turn, not in the composer: the client took
            # it, and that is the one proof of delivery there is.
            queued_log "$name" "queued=delivered name=$name session=$session chars=$QUEUED_CHARS"
            queued_forget "$name"
            QUEUED_VERDICT=delivered
            return 0
        fi
    fi
    if [ "$closing" = 1 ]; then
        queued_lost "$name"
        return 0
    fi
    QUEUED_VERDICT=pending
    return 0
}

