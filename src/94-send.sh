# ---- attach, tail, send and stop ----
# The terminal actions: attach to the pane, read it without a terminal, send a
# follow-up, stop explicitly.
attach() {
    local name=${1:-} tmux
    [ -n "$name" ] || die "attach: NAME is required"
    valid_name "$name" || die "attach: invalid name"
    [ -t 0 ] && [ -t 1 ] || die "attach: needs a terminal"
    tmux=$(tmux_bin) || die "attach: tmux not found"
    exec "$tmux" attach -t "fb-$name"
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
            -h|--help) usage; exit 0 ;;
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
    [ -n "$name" ] || die "tail: NAME is required"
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

# ---- the lifecycle actor (#258) ----
# One transition table for every state the TUI draws, and one actor that drives
# the key that state accepts. `send`, `watch --retry-released` and `reuse` all
# call `pane_advance` instead of each deciding again what Enter means.
#
# The classifier's states stay the public enum (#257): `released` is still one
# row for `session_state` and `status`. This table is keyed by the lifecycle
# row derived from that state plus its rule, so the two released frames get the
# two different actions they accept (#258):
#
#   row                accepts                proof    on failure
#   idle               message                 turn     sent=no reason=no-turn
#   released-retry     Enter, then message     turn     retry, then exhausted
#   released-model     Enter for a recovery    leave    a message waits for a model
#   picker             navigation only         none     escalate to model-choice
#   queueing           nothing                 none     the queue policy waits
#   working            nothing                 none     the agent's own turn
#   hours-refused      nothing                 none     escalate to model-choice
#   concurrent-refused nothing                 none     a human decision
#   refused            nothing                 none     a human decision
#   unknown/missing    nothing                 none     never guessed at
#
# The rule the actor never breaks: it sends no key for `queueing`, `working` or
# `hours-refused`, and it never presses Enter on a picker whose selected entry
# costs hours. A deliberate message to a working turn is not the actor's row:
# send's queue path owns that, and it keeps its own proof.

pane_row_name() {
    # pane_row_name STATE RULE MATCHED -> the transition table's row name. This
    # is the vocabulary #255 uses, and it is what the actor reports; it is not
    # the public `session_state` enum, which keeps `released` for both frames.
    case "${1-}" in
        released)
            if [ "${2-}" = released-retry ]; then
                printf 'released-retry'
            else
                printf 'released-model'
            fi
            ;;
        refused)
            if printf '%s\n' "${3-}" | grep -qiE "$HOURS_OVERLAY_RE"; then
                printf 'hours-refused'
            elif printf '%s\n' "${3-}" | grep -qiE "$REFUSAL_OVERLAY_RE"; then
                printf 'concurrent-refused'
            else
                printf 'refused'
            fi
            ;;
        ''|unknown) printf 'unknown' ;;
        *) printf '%s' "$1" ;;
    esac
}

pane_transition() {
    # pane_transition ROW -> set the row's action. TR_KEYS is the key sequence
    # the state accepts (message, enter, enter,message, nav or empty), TR_PROOF
    # is what a caller must see before it may call the action done, TR_REASON
    # is the word to report when it takes no key, and TR_ESCALATE names the
    # child state that owns the only way out (the model choice).
    TR_KEYS=''
    TR_PROOF=none
    TR_REASON=''
    TR_ESCALATE=''
    case "${1-}" in
        idle)
            TR_KEYS=message
            TR_PROOF=turn
            ;;
        released-retry)
            # The mid-run release puts the composer back: Enter re-admits the
            # session, then the same message starts the turn.
            TR_KEYS=enter,message
            TR_PROOF=turn
            ;;
        released-model)
            # The chooser needs a model; one Enter is a recovery with no text,
            # and a message has to wait for the model choice (#259).
            TR_KEYS=enter
            TR_PROOF=leave
            TR_REASON=model-choice
            TR_ESCALATE=model-choice
            ;;
        picker)
            TR_KEYS=nav
            TR_REASON=model-choice
            TR_ESCALATE=model-choice
            ;;
        queueing)
            TR_REASON=queue
            ;;
        working)
            TR_REASON=agent-turn
            ;;
        hours-refused)
            TR_REASON=hours-refused
            TR_ESCALATE=model-choice
            ;;
        concurrent-refused)
            TR_REASON=concurrent-session
            ;;
        refused)
            TR_REASON=refused
            ;;
        missing)
            TR_REASON=no-session
            ;;
        *)
            # A pane no rule claims is never guessed at: typing there can land
            # in chrome the tool cannot read.
            TR_REASON=unclassified
            ;;
    esac
}

pane_live_state() {
    # pane_live_state TMUX SESSION -> classify the pane alone, setting the
    # PANE_* globals. Deliberately not classify_state: the actor drives what
    # the terminal shows, and a result file that already says done must not
    # hide a released composer or an open picker.
    local tmux="$1" session="$2" pane chrome
    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    chrome=$(printf '%s\n' "$pane" | tail -n 12)
    PANE_PANE=$pane
    classify_chrome "$pane" "$chrome"
}

picker_paid_entry() {
    # picker_paid_entry PANE -> 0 when the marked picker entry costs hours.
    # Enter on this frame would start a paid session, so the actor refuses
    # before any key: the issue's hard rule is checked here, not left to prose.
    local pane="${1-}" name price cost
    picker_frame "$pane" || return 1
    name=$(picker_selected "$pane")
    [ -n "$name" ] || return 1
    price=$(picker_price "$pane" "$name")
    cost=$(model_hours_cost "$price")
    [ "$cost" != free ]
}

pane_released_proof() {
    # pane_released_proof TMUX SESSION BEFORE_TITLE POLL -> 0 left the overlay
    # for a state that accepts the next action, 1 still released (or a frame no
    # rule claims), 2 landed on a refusal. Sets PANE_REACHED and its pane in
    # PANE_REACHED_PANE, plus PANE_PROOF. No key is sent: the caller already
    # pressed the one Enter this attempt is allowed, so a picker that opened is
    # reported and never pressed again.
    local tmux="$1" session="$2" before_title="$3" poll="$4"
    local i=0 pane chrome title state
    PANE_REACHED=''
    PANE_REACHED_PANE=''
    PANE_PROOF=''
    while [ "$i" -lt "$RELEASED_RETRY_POLLS" ]; do
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        chrome=$(printf '%s\n' "$pane" | tail -n 12)
        classify_chrome "$pane" "$chrome"
        state=$PANE_STATE
        case "$state" in
            released)
                ;; # still the overlay: keep the bounded read going
            refused)
                PANE_REACHED=refused
                PANE_REACHED_PANE=$pane
                return 2
                ;;
            idle)
                PANE_REACHED=idle
                PANE_REACHED_PANE=$pane
                PANE_PROOF=idle-prompt
                return 0
                ;;
            working|queueing)
                PANE_REACHED=$state
                PANE_REACHED_PANE=$pane
                PANE_PROOF=turn-began
                return 0
                ;;
            picker)
                PANE_REACHED=picker
                PANE_REACHED_PANE=$pane
                PANE_PROOF=model-choice
                return 0
                ;;
            *)
                # A frame no rule claims is not proven and is not pressed
                # again: retry only a pane the classifier still calls released.
                title=$(chat_title "$chrome")
                if composer_cleared "$pane" && [ -n "$title" ] &&
                    [ "$title" != "$before_title" ]; then
                    PANE_REACHED=unknown
                    PANE_REACHED_PANE=$pane
                    PANE_PROOF=chat-title
                    return 0
                fi
                PANE_REACHED=unknown
                PANE_REACHED_PANE=$pane
                return 1
                ;;
        esac
        i=$((i + 1))
        [ "$i" -ge "$RELEASED_RETRY_POLLS" ] || sleep "$poll"
    done
    PANE_REACHED=released
    return 1
}

pane_type_message() {
    # pane_type_message TMUX SESSION TEXT POLL SUBMIT_TIMEOUT -> type TEXT once,
    # press Enter once, then prove the submission. 0 proven (PANE_PROOF), 1
    # unproven, 2 refused. Nothing is retyped.
    local tmux="$1" session="$2" text="$3" poll="$4" submit_timeout="$5"
    local title rc=0
    title=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$text"
    sleep 0.2
    "$tmux" send-keys -t "$session" C-m
    await_submission "$tmux" "$session" "$title" "$submit_timeout" "$poll" || rc=$?
    PANE_PROOF=$SUBMIT_PROOF
    PANE_ELAPSED=$SUBMIT_ELAPSED
    case "$rc" in
        0) PANE_REASON=ok; return 0 ;;
        2) PANE_REASON=refused; return 2 ;;
        *) PANE_REASON=no-turn; return 1 ;;
    esac
}

pane_advance() {
    # pane_advance TMUX SESSION NAME WORKTREE TEXT MAX BACKOFF CAP POLL SUBMIT_TIMEOUT
    # -> 0 the action was proven, 1 the state takes no key (PANE_REASON and
    # PANE_ESCALATE say which child owns it), 2 the recovery budget is spent
    # (PANE_VERDICT names the state it never left), 3 the message was typed but
    # not proven, 4 the retry re-admitted into a turn and TEXT is still pending.
    #
    # WORKTREE is only for `watch`'s durable log lines; an empty one keeps the
    # actor silent on stdout so `send --json` stays one JSON object.
    local tmux="$1" session="$2" name="$3" wt="$4" text="$5"
    local max="${6:-$PANE_RETRY_MAX}" backoff="${7:-$RELEASED_RETRY_BACKOFF}"
    local cap="${8:-$PANE_RETRY_CAP}" poll="${9:-$READY_POLL}"
    local submit_timeout="${10:-$SUBMIT_TIMEOUT}"
    local started now attempt=0 row before_title rc
    PANE_FROM='' PANE_TO='' PANE_PANE='' PANE_ATTEMPTS=0 PANE_BUDGET="$max"
    PANE_REASON='' PANE_ESCALATE='' PANE_PROOF='' PANE_ELAPSED=0.0
    PANE_REPORT='' PANE_VERDICT='' PANE_QUEUED=0
    is_num "$max" || max=1
    [ "$max" -ge 1 ] || max=1
    is_num "$cap" || cap=0
    started=$(date +%s)

    while :; do
        attempt=$((attempt + 1))
        PANE_ATTEMPTS=$attempt
        pane_live_state "$tmux" "$session"
        row=$(pane_row_name "$PANE_STATE" "$PANE_RULE" "$PANE_MATCHED")
        PANE_FROM=$row
        pane_transition "$row"

        case "$TR_KEYS" in
            message)
                if [ -z "$text" ]; then
                    # A watcher named the state but has no message: the action
                    # is already satisfied at a resting composer.
                    PANE_TO=$row
                    PANE_REASON=ok
                    rc=0
                    break
                fi
                rc=0
                pane_type_message "$tmux" "$session" "$text" "$poll" "$submit_timeout" || rc=$?
                if [ "$rc" -eq 0 ]; then
                    PANE_TO=turn
                    PANE_REASON=ok
                    break
                fi
                PANE_TO=$row
                [ "$rc" -eq 2 ] && PANE_REASON=refused || PANE_REASON=no-turn
                # Typed once and not retyped: report the unproven send as it
                # is instead of looping and typing a second copy.
                rc=3
                break
                ;;
            enter|enter,message)
                if [ -n "$text" ] && [ "$TR_KEYS" = enter ]; then
                    # A message cannot be admitted from the chooser: its Enter
                    # only recovers a session and leaves the model choice.
                    PANE_TO=$row
                    PANE_REASON=$TR_REASON
                    rc=1
                    break
                fi
                [ -z "$wt" ] ||
                    ready_note "$wt" "released=yes retry=$attempt/$max session=$session"
                before_title=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
                "$tmux" send-keys -t "$session" C-m
                rc=0
                pane_released_proof "$tmux" "$session" "$before_title" "$poll" || rc=$?
                if [ "$rc" -eq 0 ]; then
                    if [ -n "$wt" ]; then
                        ready_note "$wt" \
                            "retried=yes proof=$PANE_PROOF retry=$attempt/$max elapsed=$(ready_elapsed $((attempt - 1)) "$poll")s session=$session"
                    fi
                    case "$PANE_REACHED" in
                        idle)
                            if [ -n "$text" ]; then
                                rc=0
                                pane_type_message "$tmux" "$session" "$text" "$poll" "$submit_timeout" || rc=$?
                                if [ "$rc" -eq 0 ]; then
                                    PANE_TO=turn
                                    PANE_REASON=ok
                                    rc=0
                                    break
                                fi
                                PANE_TO=$row
                                [ "$rc" -eq 2 ] && PANE_REASON=refused || PANE_REASON=no-turn
                                rc=3
                                break
                            fi
                            PANE_TO=idle
                            PANE_REASON=ok
                            rc=0
                            break
                            ;;
                        picker)
                            # Never Enter on a selection that costs hours: the
                            # frame is navigation only for this actor.
                            PANE_TO=picker
                            PANE_REASON=model-choice
                            picker_paid_entry "$PANE_REACHED_PANE" &&
                                PANE_REASON=model-choice-paid
                            rc=1
                            break
                            ;;
                        working|queueing)
                            PANE_TO=$PANE_REACHED
                            if [ -n "$text" ]; then
                                # The retry started its own turn; the caller may
                                # queue the text behind it, but the actor does
                                # not type into a working pane.
                                PANE_QUEUED=1
                                PANE_REASON=queued
                                rc=4
                                break
                            fi
                            PANE_REASON=ok
                            rc=0
                            break
                            ;;
                        *)
                            PANE_TO=${PANE_REACHED:-unknown}
                            if [ -n "$text" ]; then
                                PANE_REASON=unreadable
                                rc=1
                                break
                            fi
                            PANE_REASON=ok
                            rc=0
                            break
                            ;;
                    esac
                fi
                if [ "$rc" -eq 2 ]; then
                    # Another overlay took the Enter's place. It is a refusal:
                    # no further key, and the picker's price is not guessed.
                    PANE_TO=refused
                    PANE_REASON=refused
                    [ -z "$wt" ] ||
                        ready_note "$wt" "retried=no reason=refused retry=$attempt/$max session=$session"
                    rc=1
                    break
                fi
                PANE_TO=released
                PANE_REASON=no-turn
                now=$(date +%s)
                if [ "$attempt" -ge "$max" ] || {
                    [ "$cap" -gt 0 ] && [ $((now - started)) -ge "$cap" ]; }; then
                    PANE_REASON=exhausted
                    PANE_ELAPSED=$((now - started))
                    PANE_VERDICT="state=released-retry attempts=$attempt/$max verdict=exhausted elapsed=${PANE_ELAPSED}s"
                    [ -z "$wt" ] ||
                        ready_note "$wt" "retried=no reason=exhausted retry=$attempt/$max sent=no session=$session"
                    rc=2
                    break
                fi
                [ -z "$wt" ] ||
                    ready_note "$wt" "retried=no reason=no-turn retry=$attempt/$max session=$session"
                sleep "$backoff"
                ;;
            *)
                # nav, nothing: no key at queueing, working, a refusal, a
                # picker or an unclassified frame. The picker's price is read
                # here too, so the reason says whether Enter would have spent
                # hours even though the actor never presses it.
                PANE_TO=$row
                PANE_REASON=$TR_REASON
                if [ "$row" = picker ] && picker_paid_entry "$PANE_PANE"; then
                    PANE_REASON=model-choice-paid
                fi
                if [ -n "$TR_ESCALATE" ]; then
                    PANE_ESCALATE=$TR_ESCALATE
                fi
                rc=1
                break
                ;;
        esac
    done

    PANE_ELAPSED=${PANE_ELAPSED:-0.0}
    PANE_REPORT="state=${PANE_FROM:-unknown} -> ${PANE_TO:-${PANE_FROM:-unknown}} attempts=$PANE_ATTEMPTS budget=$max reason=${PANE_REASON:-ok}"
    return "$rc"
}

send() {
    # send NAME TEXT, or send NAME -- TEXT for text that starts with a dash.
    # `--` was previously taken as the text itself, so a message passed that
    # way typed `--` (or landed in an overlay) instead of failing (#121).
    # `send --new ...` is the #128 alias for reuse: a /new and a fresh brief,
    # not a follow-up in the same conversation. `send NAME --resume TEXT` is
    # the #204 follow-up for a stopped session: relaunch the worktree and type
    # the sentence as its first message.
    #
    # The Enter is not proof (#203). Like a launch, send types the text as one
    # literal argv, presses Enter once and then waits for the submission gate:
    # the composer must clear and a turn must begin (or the chat title must
    # change). A swallowed Enter is sent=no reason=no-turn, never retyped, and
    # the pane is left for inspection. A pane already mid-turn queues the text
    # instead of starting a turn; that is accepted as queued=yes, not a
    # failure, because the turn it waits behind is the agent's own.
    local name='' text='' text_set=0 source='' file='' tmux pane arg line
    local session='' json=0 from_stdin=0 queued=0 submit_rc=0 proof='' reason=''
    local title_before sent queued_json refusal queue_rc=0 act_rc=0 delivered=0
    local submit_timeout="$SUBMIT_TIMEOUT" poll="$READY_POLL"
    local queue_wait="$QUEUE_WAIT"
    local -a reuse_args=() reuse_mode=0 resume_mode=0 resume_seen=0
    local new_hour=0 assume_hour=0 max_sessions=0 model_want='' model_mode=0
    for arg in "$@"; do
        [ "$arg" = -- ] && break
        [ "$arg" != --resume ] || resume_seen=1
        if [ "$arg" = --new ]; then
            reuse_mode=1
            break
        fi
    done
    if [ "$reuse_mode" = 1 ] && [ "$resume_seen" = 1 ]; then
        die "send: --new and --resume are different operations; pick one"
    fi
    for arg in "$@"; do
        [ "$arg" = --new ] || reuse_args+=("$arg")
    done
    if [ "$reuse_mode" = 1 ]; then
        reuse "${reuse_args[@]}"
        return 0
    fi
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --json) json=1; shift ;;
            --stdin) from_stdin=1; shift ;;
            --file) file=${2:-}; shift 2 ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
            --queue-wait) queue_wait=${2:-}; shift 2 ;;
            --) shift; text="$*"; text_set=1; break ;;
            --resume) resume_mode=1; shift ;;
            --new-hour) new_hour=1; shift ;;
            --assume-hour) assume_hour=1; shift ;;
            --max-sessions) max_sessions=${2:-}; shift ;;
            --model)
                model_want=${2:-}
                [ -n "$model_want" ] || die "send: --model must name a model"
                model_mode=1
                shift 2
                ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                elif [ "$text_set" = 0 ]; then
                    text=$1
                    text_set=1
                else
                    die "send: unexpected argument: $1 (quote the text as one argument)"
                fi
                shift
                ;;
        esac
    done
    [ -n "$name" ] || die "send: NAME is required"
    valid_name "$name" || die "send: invalid name"
    if [ "$from_stdin" = 1 ] && [ -n "$file" ]; then
        die "send: give --file or --stdin, not both"
    fi
    if [ "$text_set" = 1 ] && { [ -n "$file" ] || [ "$from_stdin" = 1 ]; }; then
        die "send: give TEXT or --file/--stdin, not both"
    fi
    if [ "$from_stdin" = 1 ]; then
        source=stdin
        # Command substitution drops the trailing newlines a shell here-doc or
        # an editor leaves behind, so three stdin lines are three lines and not
        # four; the text is still typed literally, in one keystroke call.
        text=$(cat) || die "send: could not read stdin"
    elif [ -n "$file" ]; then
        source=file
        [ -f "$file" ] || die "send: --file: no such file: $file"
        text=$(cat -- "$file") || die "send: could not read $file"
    fi
    case "$source" in
        stdin) [ -n "$text" ] || die "send: --stdin read no text" ;;
        file) [ -n "$text" ] || die "send: --file $file is empty" ;;
        *) [ -n "$text" ] || die "send: TEXT is required" ;;
    esac
    is_num "$submit_timeout" ||
        die "send: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] ||
        die "send: --submit-timeout must be at least 1 second"
    is_duration "$poll" || die "send: --poll must be a positive number of seconds"
    is_num "$queue_wait" ||
        die "send: --queue-wait must be a number of seconds (0 switches at once)"
    if [ "$resume_mode" = 1 ]; then
        is_num "$max_sessions" || die "send: --max-sessions must be a number"
        tmux=$(tmux_bin) || die "send: tmux not found"
        # The flag is for a stopped session; a live one takes a plain send.
        if "$tmux" has-session -t "fb-$name" 2>/dev/null; then
            note "send=fb-$name resumed=no sent=no reason=running"
            die "send: fb-$name is running; --resume is for a stopped session (use send $name TEXT)"
        fi
        local -a resume_flags=(--prompt "$text")
        [ "$new_hour" = 0 ] || resume_flags+=(--new-hour)
        [ "$assume_hour" = 0 ] || resume_flags+=(--assume-hour)
        [ "$max_sessions" = 0 ] ||
            resume_flags+=(--max-sessions "$max_sessions")
        RESUME_REPORT=send
        resume "$name" "${resume_flags[@]}"
        return 0
    fi
    tmux=$(tmux_bin) || die "send: tmux not found"
    session="fb-$name"
    # A session killed outside `stop` still has a cast to settle: close the
    # record before the refusal, so the file is gzipped and named rather than
    # left as a bare sample nobody looks for.
    "$tmux" has-session -t "$session" 2>/dev/null || {
        record_finish "$ROOT/.worktrees/$name"
        die "send: session $session is not running"
    }
    # The overlay's Enter takes over and stops another live session; never
    # type into that one. The hours overlay's Enter opens the picker instead,
    # and #259 recovers it: an hours-empty model is left for a zero-hour one
    # and the text is typed onto that model. Nothing is ever typed into the
    # overlay itself. The released frames are below: the actor owns both, and
    # its table says which one accepts the message.
    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    if printf '%s\n' "$pane" | grep -qiE "$REFUSAL_OVERLAY_RE"; then
        die "send: $session is on the concurrent-session overlay; no keys were sent (Enter would take over another session; stop it first)"
    fi
    if printf '%s\n' "$pane" | grep -qiE "$HOURS_OVERLAY_RE"; then
        local hours_wt="$ROOT/.worktrees/$name" hours_rc=0
        if ! model_key_ensure "$hours_wt"; then
            note "hours=left session=$session model=none switched=no sent=no reason=key-locked detail=$MODEL_KEY_ERROR"
            die "send: $session is on the hours overlay and the model key could not be guarded ($MODEL_KEY_ERROR); no keys were sent"
        fi
        hours_leave "$tmux" "$session" "$name" "$text" "$model_want" \
            "$submit_timeout" "$poll" || hours_rc=$?
        model_key_put_back "$hours_wt"
        if [ "$hours_rc" = 2 ]; then
            queue_policy "$tmux" "$session" "$name" "$text" \
                "$submit_timeout" "$poll" "$queue_wait" || hours_rc=$?
        fi
        return "$hours_rc"
    fi
    # A pane already drawing a turn is a queue, not a refusal: the text joins
    # the composer behind the agent's own turn. Read it from the pane, not from
    # session_state, because a finished result file would otherwise hide it.
    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    if turn_began "$pane"; then
        queued=1
    fi
    # `send NAME --model TARGET TEXT` leaves a queued model instead of queuing
    # TEXT behind it (#268). It is a transition, not a second sender, so it
    # returns the helper's verdict rather than the plain send's.
    if [ "$model_mode" = 1 ]; then
        [ "$queued" = 1 ] ||
            die "send: --model is for a queued turn; fb-$name is not mid-turn"
        queue_leave "$tmux" "$session" "$name" "$model_want" "$text" \
            "$submit_timeout" "$poll" || queue_rc=$?
        if [ "$queue_rc" = 2 ]; then
            # The chosen model queues too. Continue under the same bounded
            # policy rather than leaving the text parked: the first switch is
            # already in the ledger, so at most QUEUE_SWITCH_MAX-1 remain.
            queue_policy "$tmux" "$session" "$name" "$text" \
                "$submit_timeout" "$poll" "$queue_wait" || queue_rc=$?
        fi
        return "$queue_rc"
    fi
    # Not a turn in flight: the pane is at rest, or on an overlay. One actor
    # reads the transition table and sends only the key that state accepts
    # (#258). It sends none at queueing, working, a refusal or the picker, and
    # a released-model message waits for the model choice instead of typing.
    sent=no
    sent_json=false
    proof=''
    submit_rc=0
    delivered=0
    if [ "$queued" = 0 ]; then
        act_rc=0
        pane_advance "$tmux" "$session" "$name" '' "$text" \
            "$PANE_RETRY_MAX" "$RELEASED_RETRY_BACKOFF" "$PANE_RETRY_CAP" \
            "$poll" "$submit_timeout" || act_rc=$?
        case "$act_rc" in
            0)
                delivered=1
                sent=yes
                sent_json=true
                proof=$PANE_PROOF
                SUBMIT_ELAPSED=$PANE_ELAPSED
                ;;
            1)
                case "$PANE_REASON" in
                    hours-refused)
                        die "send: $session is on the hours overlay; no keys were sent reason=hours-refused (Enter opens the model picker, which spends hours; choose a zero-hour model first)"
                        ;;
                    concurrent-session|refused)
                        die "send: $session is on the concurrent-session overlay or on a refusal; no keys were sent reason=$PANE_REASON (Enter would take over another session; stop it first)"
                        ;;
                    model-choice|model-choice-paid)
                        if [ "$PANE_FROM" = picker ]; then
                            die "send: $session is on the model picker; no keys were sent reason=$PANE_REASON (choose a model in the pane or press Esc, then send again)"
                        fi
                        die "send: $session is on the released-session overlay; no keys were sent reason=released-model (press Enter in the pane, or run watch $name --retry-released, then send again)"
                        ;;
                    *)
                        die "send: $session is $PANE_FROM ($PANE_REASON); no keys were sent (resolve the pane first)"
                        ;;
                esac
                ;;
            2)
                if [ "$json" = 1 ]; then
                    printf '{"name": %s, "sent": false, "proof": null, "queued": false, "reason": "released-retry", "chars": %s}\n' \
                        "$(json_str "$name")" "${#text}"
                else
                    note "$PANE_VERDICT"
                fi
                return 1
                ;;
            3)
                # Typed once and not retyped: the fallback below is only for a
                # pane the actor sent nothing to. The existing dump and die
                # report the pane exactly as a plain send failure does.
                delivered=1
                SUBMIT_ELAPSED=$PANE_ELAPSED
                if [ "$PANE_REASON" = refused ]; then
                    submit_rc=2
                    reason=refused
                else
                    submit_rc=1
                    reason=no-turn
                fi
                if [ "$submit_rc" -eq 2 ]; then
                    # An hours refusal is not the end of the message: leave
                    # the charged model for a zero-hour one and send the same
                    # text again, proving the second turn before reporting it
                    # (#259). The switch is guarded like every other picker
                    # write; if any step fails, the refusal below is reported
                    # unchanged.
                    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
                    if refusal_is_hours "$(refusal_sentence "$pane")"; then
                        local hours_wt="$ROOT/.worktrees/$name" hours_rc=0
                        if model_key_ensure "$hours_wt"; then
                            hours_leave "$tmux" "$session" "$name" "$text" \
                                "$model_want" "$submit_timeout" "$poll" || hours_rc=$?
                            model_key_put_back "$hours_wt"
                            case "$hours_rc" in
                                0)
                                    submit_rc=0
                                    reason=''
                                    sent=yes
                                    sent_json=true
                                    queued=0
                                    proof=$SUBMIT_PROOF
                                    ;;
                                2)
                                    submit_rc=0
                                    reason=''
                                    sent=yes
                                    sent_json=true
                                    queued=1
                                    proof=queued
                                    ;;
                            esac
                        else
                            note "hours=left session=$session model=none switched=no sent=no reason=key-locked detail=$MODEL_KEY_ERROR"
                        fi
                    fi
                fi
                ;;
            4)
                # The retry started a turn of its own; queue behind it below.
                queued=1
                ;;
        esac
    fi
    if [ "$delivered" = 0 ]; then
        # The chat title before the send is the baseline the proof compares
        # against.
        title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
        "$tmux" send-keys -t "$session" -l "$text"
        sleep 0.2
        "$tmux" send-keys -t "$session" C-m

        await_submission "$tmux" "$session" "$title_before" \
            "$submit_timeout" "$poll" || submit_rc=$?
        proof=$SUBMIT_PROOF
        if [ "$submit_rc" -eq 0 ]; then
            sent=yes
            sent_json=true
            # The signal that proved it is the queue, not a turn this send
            # began.
            [ "$queued" = 0 ] || proof=queued
            if [ "$queued" = 1 ]; then
                # A parked turn is not work: apply the bounded queue policy. It
                # waits without typing, leaves the model, and either proves the
                # turn on the next one or prints the exhausted verdict (#269).
                QUEUE_LEFT=0
                queue_policy "$tmux" "$session" "$name" "$text" \
                    "$submit_timeout" "$poll" "$queue_wait" || queue_rc=$?
                if [ "$queue_rc" = 0 ] && [ "$QUEUE_LEFT" = 1 ]; then
                    queued=0
                    proof=turn-began
                fi
            fi
        elif [ "$submit_rc" -eq 2 ]; then
            reason=refused
            proof=''
        else
            reason=no-turn
            proof=''
        fi
    fi
    queued_json=false
    if [ "$sent" = yes ] && [ "$queued" = 1 ]; then
        queued_json=true
    fi
    if [ "$json" = 1 ]; then
        printf '{"name": %s, "sent": %s, "proof": %s, "queued": %s, "reason": %s, "chars": %s}\n' \
            "$(json_str "$name")" "$sent_json" "$(json_nullable_str "$proof")" \
            "$queued_json" "$(json_nullable_str "$reason")" "${#text}"
    else
        line="send=$session sent=$sent"
        if [ "$sent" = yes ]; then
            line+=" proof=$proof elapsed=${SUBMIT_ELAPSED}s"
            [ "$queued" = 0 ] || line+=' queued=yes'
        else
            line+=" proof=none elapsed=${SUBMIT_ELAPSED}s reason=$reason"
        fi
        note "$line"
    fi
    if [ "$submit_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the follow-up'
        if [ "$json" = 1 ]; then
            printf '%s\n' '--- pane lines the check read ---' >&2
            printf '%s\n' "$pane" >&2
        else
            printf '%s\n' '--- pane lines the check read ---'
            printf '%s\n' "$pane"
        fi
        die "send: Freebuff refused the follow-up: $refusal (not resent; the pane is left for inspection)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        # The Enter was swallowed: the composer still holds the text, or the
        # session rested without a turn. Nothing is retyped and the session is
        # not stopped: the pane is left for inspection, exactly as a launch's
        # unproven brief is.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        if [ "$json" = 1 ]; then
            printf '%s\n' '--- pane lines the check read ---' >&2
            printf '%s\n' "$pane" >&2
        else
            printf '%s\n' '--- pane lines the check read ---'
            printf '%s\n' "$pane"
        fi
        die "send: the follow-up did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --poll $poll): the composer still holds the text or no turn began. No keys were retyped and the pane is left for inspection."
    fi
    # A switch budget spent on a queue that never opened is the same verdict
    # as `send --model`'s requeue: exit 2, with the verdict already printed.
    [ "$queue_rc" -ne 2 ] || return 2
}

reuse() {
    # reuse NAME [--issue N] [--prompt TEXT] [--allow-issue-change]
    #            [--new-hour] [--assume-hour] [--submit-timeout N] [--poll N]
    #            [--max-sessions N] [--no-gh] [--json]
    # Send `/new <brief>` into a live session without a new admission, so the
    # paid hour the first message bought is reused instead of charged again.
    # The old conversation is cleared, the previous result is archived and the
    # task gets a new generation, so a finished run cannot make this one look
    # finished (#128).
    local name='' issue='' prompt_text='' allow_issue=0 new_hour=0 assume_hour=0
    local json=0 no_gh=0 poll="$READY_POLL" submit_timeout="$SUBMIT_TIMEOUT"
    local max_sessions=0 queue_wait="$QUEUE_WAIT" queue_rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --allow-issue-change) allow_issue=1; shift ;;
            --new-hour) new_hour=1; shift ;;
            --assume-hour) assume_hour=1; shift ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
            --queue-wait) queue_wait=${2:-}; shift 2 ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --no-gh) no_gh=1; shift ;;
            --json) json=1; shift ;;
            -h|--help) usage; exit 0 ;;
            -*) die "reuse: unsupported argument: $1" ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                else
                    die "reuse: unexpected argument: $1"
                fi
                shift
                ;;
        esac
    done
    [ -n "$name" ] || die "reuse: NAME is required"
    valid_name "$name" || die "reuse: invalid name"
    case "$issue" in
        ''|*[!0-9]*) [ -z "$issue" ] || die "reuse: --issue must be a number" ;;
    esac
    case "$prompt_text" in
        *$'\n'*|*$'\t'*) die "reuse: --prompt must be one line" ;;
    esac
    is_num "$max_sessions" || die "reuse: --max-sessions must be a number"
    is_num "$submit_timeout" ||
        die "reuse: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] ||
        die "reuse: --submit-timeout must be at least 1 second"
    is_duration "$poll" || die "reuse: --poll must be a positive number of seconds"
    is_num "$queue_wait" ||
        die "reuse: --queue-wait must be a number of seconds (0 switches at once)"

    local tmux wt session state pane current_issue generation previous_result
    local branch brief brief_hash_value hour_state reason refusal
    local jitter_max jitter submit_rc slug title url base act_rc=0
    tmux=$(tmux_bin) || die "reuse: tmux not found"
    session="fb-$name"
    "$tmux" has-session -t "$session" 2>/dev/null || {
        record_finish "$ROOT/.worktrees/$name"
        die "reuse: session $session is not running"
    }
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || die "reuse: no worktree at $wt (start launched no run for $name)"

    # Read the pane with the same transition table send and watch use (#258).
    # Only a row whose action is `/new` may pass: an idle composer, or a
    # mid-run release that one Enter re-admits first. The chooser, the picker,
    # a refusal and a working/unknown frame take no key, and the overlay is
    # named before the generic state so the refusal reads as the overlay.
    pane_live_state "$tmux" "$session"
    state=$(pane_row_name "$PANE_STATE" "$PANE_RULE" "$PANE_MATCHED")
    case "$state" in
        idle|released-retry) ;;
        released-model|picker)
            die "reuse: $session is on the released-session overlay; no keys were sent (it has no composer; choose a model first, or start a new session instead)"
            ;;
        hours-refused|concurrent-refused)
            die "reuse: $session is on the concurrent-session overlay or the hours overlay; no keys were sent (Enter would take over another session or open the model picker; stop it first)"
            ;;
        *)
            die "reuse: $session is $state, not idle/done/blocked/failed; no keys were sent (use send for a working turn, and resolve an unknown pane first)"
            ;;
    esac

    # The branch and worktree belong to the first issue. A different issue
    # here would leave a branch name that lies about its task.
    current_issue=$(worktree_issue "$wt")
    if [ -z "$issue" ]; then
        issue=$current_issue
    elif [ -n "$current_issue" ] && [ "$issue" != "$current_issue" ] &&
        [ "$allow_issue" = 0 ]; then
        die "reuse: $session belongs to issue #$current_issue, not #$issue; the branch and worktree are the first issue's. Pass --allow-issue-change to reuse them anyway, or start a new session for #$issue."
    fi

    previous_result=$(result_state "$wt")
    generation=$(( $(task_generation "$wt/.task.md") + 1 ))
    branch=$(worktree_branch "$wt")
    brief=$(compose_brief "$name" "$branch" "$wt" "$issue" "$prompt_text" "$generation")
    brief_hash_value=$(brief_hash "$brief")

    # Guard the hour: reuse is free only while the window is open. No window
    # is not an open window, so an unknown one needs an explicit assumption.
    account_read >/dev/null 2>&1 || true
    hour_window "$name" 1
    hour_state=$HOUR_STATE
    reason=''
    if [ "$hour_state" = expired ] && [ "$new_hour" = 0 ]; then
        reason=needs-new-hour
    elif [ "$hour_state" = unknown ] && [ "$assume_hour" = 0 ] &&
        [ "$new_hour" = 0 ]; then
        reason=needs-assume-hour
    fi
    if [ -n "$reason" ]; then
        if [ "$json" = 1 ]; then
            printf '{"name": %s, "generation": %s, "issue": %s, "hour": %s, "sent": false, "reason": %s, "previous_result": %s}\n' \
                "$(json_str "$name")" "$generation" \
                "$(json_nullable_num "$issue")" "$(json_str "$hour_state")" \
                "$(json_str "$reason")" \
                "$(json_nullable_str "$previous_result")"
        else
            note "reuse=$session generation=$generation issue=${issue:--} hour=$hour_state sent=no reason=$reason"
        fi
        if [ "$reason" = needs-new-hour ]; then
            die "reuse: the paid hour for $session expired; /new is a new admission and a new charge. Pass --new-hour to spend one, or start a new session for the next task."
        fi
        die "reuse: no paid-hour window is recorded for $session, so reuse cannot know whether /new is free. Pass --assume-hour to treat the hour as open, or --new-hour to accept a possible charge."
    fi

    # The text is the brief, not the `/new ` prefix: the ledger guards a
    # repeated message, and `/new ` is the same for every reuse.
    refuse_sent_brief "$brief_hash_value" reuse

    ensure_excludes
    archive_result "$wt" "$((generation - 1))" ||
        die "reuse: could not archive $wt/$RESULT_FILE; nothing was sent"

    # An issue change rewrites the task too, so the file the brief names does
    # not keep describing the previous issue. The same-issue case keeps its
    # task (and any human edit) and only stamps the new generation.
    if [ -n "$current_issue" ] && [ "$issue" != "$current_issue" ] &&
        [ -n "$issue" ]; then
        slug=$(repo_slug || true)
        base=$(sed -n 's/.*(based on `\([^`]*\)`).*/\1/p' "$wt/.task.md" 2>/dev/null |
            head -n 1 || true)
        base=${base:-main}
        title="issue #$issue"
        url="https://github.com/${slug:-owner/repo}/issues/$issue"
        if command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            local meta
            meta=$("${GH_BIN:-gh}" issue view "$issue" -R "${slug:-owner/repo}" \
                --json title,url --jq '[.title,.url]|@tsv' 2>/dev/null || true)
            if [ -n "$meta" ]; then
                title=${meta%%$'\t'*}
                url=${meta#*$'\t'}
            fi
        fi
        write_task "$wt/.task.md" "$slug" "$issue" "$title" "$url" \
            "$branch" "$base" "$(launch_pr_base "$wt")"
    fi
    set_task_generation "$wt/.task.md" "$generation" ||
        die "reuse: could not write generation=$generation to $wt/.task.md; nothing was sent"

    jitter_max=$(brief_jitter_max "$max_sessions")
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        sleep "$jitter"
    fi

    # One actor, the same row table send and watch read (#258). An idle pane
    # takes the /new brief directly; a mid-run release takes one Enter first and
    # the message after it. Anything else was refused above, so this is only the
    # row's own key sequence, never a guess.
    submit_rc=0
    act_rc=0
    pane_advance "$tmux" "$session" "$name" "$wt" "/new $brief" \
        "$PANE_RETRY_MAX" "$RELEASED_RETRY_BACKOFF" "$PANE_RETRY_CAP" \
        "$poll" "$submit_timeout" || act_rc=$?
    case "$act_rc" in
        0) ;;
        3)
            # Typed once; the existing refusal/unproven blocks below report it.
            [ "$PANE_REASON" = refused ] && submit_rc=2 || submit_rc=1
            ;;
        2)
            # The released frame never left: the verdict is the answer and /new
            # was never typed, so the tree is untouched.
            [ "$json" = 1 ] || note "$PANE_VERDICT"
            die "reuse: $session stayed on the released-session overlay for $PANE_ATTEMPTS attempts; /new was not typed (choose a model, then reuse again)"
            ;;
        4)
            die "reuse: the released retry started a turn before /new could be typed; no keys were sent for the brief (use send $name ... instead)"
            ;;
        *)
            die "reuse: $session is $PANE_FROM ($PANE_REASON); /new was not typed (resolve the pane first)"
            ;;
    esac
    if [ "$submit_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        reason=refused
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        refusal_record "$wt" "$refusal"
        brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        if [ "$json" = 1 ]; then
            printf '%s\n' '--- pane lines the check read ---' >&2
            printf '%s\n' "$pane" >&2
        else
            printf '%s\n' '--- pane lines the check read ---'
            printf '%s\n' "$pane"
        fi
        if [ "$json" = 1 ]; then
            printf '{"name": %s, "generation": %s, "issue": %s, "hour": %s, "sent": false, "reason": %s, "previous_result": %s}\n' \
                "$(json_str "$name")" "$generation" \
                "$(json_nullable_num "$issue")" "$(json_str "$hour_state")" \
                "$(json_str "$reason")" "$(json_nullable_str "$previous_result")"
        else
            note "reuse=$session generation=$generation issue=${issue:--} hour=$hour_state sent=no reason=$reason"
        fi
        die "reuse: Freebuff refused the brief: $refusal (not resent; pane kept for inspection at $wt)"
    fi
    if [ "$submit_rc" -eq 0 ]; then
        # `/new` can land on a model at capacity just like a follow-up. The
        # same policy applies, so reuse cannot loop on a queue either: it
        # waits, switches within the shared budget, or prints the verdict.
        queue_policy "$tmux" "$session" "$name" "/new $brief" \
            "$submit_timeout" "$poll" "$queue_wait" || queue_rc=$?
        if [ "$queue_rc" != 0 ] && [ "$json" = 0 ]; then
            [ "$queue_rc" = 2 ] && note "reuse=$session queue=exhausted" ||
                note "reuse=$session queue=stopped"
        fi
    fi
    if [ "$submit_rc" -ne 0 ]; then
        # The Enter was swallowed. Nothing is retyped and the session is not
        # stopped: the pane is left for inspection, the same rule as start.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        reason=submit-unproven
        if [ "$json" = 1 ]; then
            printf '%s\n' '--- pane lines the check read ---' >&2
            printf '%s\n' "$pane" >&2
        else
            printf '%s\n' '--- pane lines the check read ---'
            printf '%s\n' "$pane"
        fi
        if [ "$json" = 1 ]; then
            printf '{"name": %s, "generation": %s, "issue": %s, "hour": %s, "sent": false, "reason": %s, "previous_result": %s}\n' \
                "$(json_str "$name")" "$generation" \
                "$(json_nullable_num "$issue")" "$(json_str "$hour_state")" \
                "$(json_str "$reason")" "$(json_nullable_str "$previous_result")"
        else
            note "reuse=$session generation=$generation issue=${issue:--} hour=$hour_state sent=no reason=$reason"
        fi
        die "reuse: the /new brief did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --poll $poll): the turn never began and the chat title did not change. No keys were retyped and the pane is left for inspection."
    fi

    # The cast stays one file per session: the new generation is a marker
    # event in it, not a second recording to line up with this one.
    record_marker "$wt" "reuse generation=$generation"
    # Recorded only once the send is proven, so a swallowed /new never blocks
    # a deliberate retry. A new hour only starts when this run paid for one.
    brief_ledger_record "$brief_hash_value" "$name" "$branch"
    if [ "$hour_state" = expired ] && [ "$new_hour" = 1 ]; then
        hour_record "$wt" || true
    fi
    if [ "$no_gh" != 1 ] && [ -n "$issue" ]; then
        slug=$(repo_slug || true)
        printf 'issue=%s\nslug=%s\nbranch=%s\nsession=%s\n' \
            "$issue" "$slug" "$branch" "$session" >"$wt/$GH_STATE_FILE"
        gh_state "$wt" working
    fi
    if [ "$json" = 1 ]; then
        printf '{"name": %s, "generation": %s, "issue": %s, "hour": %s, "sent": true, "reason": null, "previous_result": %s}\n' \
            "$(json_str "$name")" "$generation" \
            "$(json_nullable_num "$issue")" "$(json_str "$hour_state")" \
            "$(json_nullable_str "$previous_result")"
    else
        note "reuse=$session generation=$generation issue=${issue:--} hour=$hour_state sent=yes"
    fi
}

stop() {
    local name="" tmux graceful=0 wait=20 initial state deadline interrupted=no
    while [ $# -gt 0 ]; do
        case "$1" in
            --graceful) graceful=1; shift ;;
            --wait) wait=${2:-}; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            -*) die "stop: unsupported argument: $1" ;;
            *) name=$1; shift ;;
        esac
    done
    [ -n "$name" ] || die "stop: NAME is required"
    valid_name "$name" || die "stop: invalid name"
    is_num "$wait" || die "stop: --wait must be a number"
    tmux=$(tmux_bin) || die "stop: tmux not found"

    if ! "$tmux" has-session -t "fb-$name" 2>/dev/null; then
        # The session may already be gone after a refused launch; stop is
        # still the action that clears the recorded refusal and any warm
        # marker for a slot nobody holds. A cast it left is settled here too,
        # so a session killed outside the tool still ends gzipped and named.
        record_finish "$ROOT/.worktrees/$name"
        clear_refusal "$ROOT/.worktrees/$name"
        warm_clear "$ROOT/.worktrees/$name"
        note "stopped=no (fb-$name not running)"
        return 0
    fi

    if [ "$graceful" = 0 ]; then
        record_detach "$tmux" "fb-$name" || true
        "$tmux" kill-session -t "fb-$name"
        record_finish "$ROOT/.worktrees/$name"
        clear_refusal "$ROOT/.worktrees/$name"
        warm_clear "$ROOT/.worktrees/$name"
        note "stopped=fb-$name"
        # A plain stop is a state change too: the issue must not keep saying
        # status:working for a session that is gone.
        gh_state "$ROOT/.worktrees/$name" stopped \
            "🤖 **subagent stopped** — \`stop $name\` killed \`fb-$name\` before it finished; the worktree and branch are kept."
        return 0
    fi

    # Graceful: end the turn with Escape, then wait for the resting prompt, so
    # a kill cannot land between an edit and its commit unnoticed.
    initial=$(session_state "$name")
    case "$initial" in
        working|unknown)
            # An unknown pane is unreadable, not finished: interrupt it like a
            # busy turn and refuse the kill below if it never settles.
            "$tmux" send-keys -t "fb-$name" Escape
            interrupted=yes
            note 'graceful=escape'
            ;;
        *) note "graceful=already-$initial" ;;
    esac
    deadline=$(( $(date +%s) + wait ))
    while :; do
        state=$(session_state "$name")
        case "$state" in
            done|blocked|failed|idle|refused|missing) break ;;
        esac
        if [ "$(date +%s)" -ge "$deadline" ]; then
            break
        fi
        sleep 1
    done
    if [ "$state" = working ] || [ "$state" = unknown ]; then
        note "graceful=no state=$state waited=${wait}s"
        note "still busy: nothing was stopped; use plain 'stop $name' to kill it"
        return 1
    fi
    reap "$name" graceful \
        "pane_state=$state interrupted=$interrupted waited=${wait}s"
}

