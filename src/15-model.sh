# ---- the vendor's state model ----
# The one definition of what states a session can be in, what evidence proves
# each one, and which refusal sentence produces which answer (#482). Every
# reader — the pane classifier, `session_state`, `state_is_terminal`,
# `state_class`, the refusal recorder, the strike ledger, `models` and `hours` —
# asks this part instead of spelling a word or a sentence again, and
# `docs/vendor-model.md` is the same table rendered for a human by
# `scripts/model.sh`, so a new state is one row here and one rebuild.
#
# A row is `~`-separated because no field may contain a `~`:
#
#   MODEL_STATES        state~source~css-class~terminal~evidence~leaves on
#   MODEL_REFUSALS      kind~session-state~strike~sentence pattern
#   MODEL_ACCOUNT_STATES state~what it means~then
#
# `strike` is `yes` when the vendor may count the sentence against the
# account; `terminal` is `yes` when the run is over and the session can take no
# more turns. The evidence column is prose for the reader (the page renders
# it); the code that establishes the state is the source column's reader, and
# the refusal patterns are the regexes REFUSED_RE is built from.
MODEL_STATES='
refused~refusal or pane~refused~no~a recorded `.refusal`, or a refusal sentence the pane accepts (see the refusal table)~stop clears `.refusal`; nothing else leaves it
done~result file~done~yes~`.agent-result` says `state=done`~stop
blocked~result file~failed~yes~`.agent-result` says `state=blocked`~stop
failed~result file~failed~yes~`.agent-result` says `state=failed`~stop
queueing~pane~other~no~the capacity-queue line above the busy marker~the queue is left, or the line stops naming this model
working~pane~working~no~a busy marker, or the protected approval window~a queue, a release, or a result written
released~pane~other~no~the released overlay, or the retry frame and its composer~one Enter re-admits it, or stop
picker~pane~other~no~the model picker aid line~Enter selects a model, Esc cancels
idle~pane~idle~no~the resting composer, or a finished turn in the client log~a brief is sent
stopped~log~idle~yes~the watcher stop, with its reason in `.supervisor.log`~a new launch
stalled~log~other~no~the idle stop with the work uncommitted and no `.agent-result`~resume
missing~tmux~other~no~there is no pane to read~a launch
unknown~none~other~no~no rule matched a stable window, or a refusal sentence no row models, which outranks the resting prompt below it but not a busy marker, a queue, a release or a picker above it~a later scan
'

# The refusals, in the order a sentence is matched. The order is the
# precedence: the first matching row names the sentence and sets its strike
# cost, so a sentence-specific row comes before the frame or the closing line
# it shares. `Driven by another agent` says `yes` because the sentence states
# its own cost: `It was not counted as a strike` records none and the same
# sentence ending `It counts as strike 1 today` records one, and both endings
# are captures under `testdata/vendor/` (#522). `Automated loop` sits above
# `scripted` (same "did not send this message" frame, but the vendor says it
# was not counted as a strike, #481),
# and both sit above the budget rows: the scripted answer ends with
# `Strikes reset at midnight, when your daily hours refill`, which is the
# budget vocabulary, and the answer is still the scripted one. The wide
# overlays come last. A sentence no row matches is `unknown` with the sentence
# attached, never silently the same as a busy pane.
MODEL_REFUSALS='
hours~refused~no~Not enough hours
automated-loop~refused~no~Automated loop
driven-by-agent~refused~yes~Driven by another agent
scripted~refused~yes~Scripted or automated use
scripted~refused~yes~sent over and over
scripted~refused~yes~automated account or site farming
scripted~refused~yes~did not send this message to the model
strike~refused~yes~counts as strike [0-9]+
strike~refused~yes~strike [0-9]+ today
concurrent~refused~no~session limit
concurrent~refused~no~Take over to stop another session
concurrent~refused~no~in use elsewhere
concurrent~refused~no~Take over to move it here
budget~refused~no~account budget
budget~refused~no~daily budget
budget~refused~no~budget (is )?(exhausted|exceeded|reached|remaining|left)
budget~refused~no~remaining budget
budget~refused~no~out of (daily )?hours
budget~refused~no~daily hours (refill|reset)
'

# The account's own answers, the second half of the same machine: what the
# API said when it was asked for the day's hours or the model catalog. A state
# the table does not name cannot be reported, so `models` and `hours` fall back
# to `request` rather than printing a word nobody defined.
MODEL_ACCOUNT_STATES='
unconfigured~there is no token in the client file `credentials.json`~hours falls back to the pane
nocurl~`curl` is not installed~hours falls back to the pane
unauthorized~the account answered 401~the token expired; log in again
request~the request itself failed~hours falls back to the pane
novalue~the account answered without a usable figure~hours falls back to the pane
'

# The sentence a pane draws when the vendor refuses a message: the envelope
# the known sentences sit in. A line that matches it and no refusal row is a
# sentence the model does not know yet, which is `unknown` with that reason
# instead of an unclassified pane.
MODEL_REFUSAL_ENVELOPE_RE='breaks the usage policy|usage policy \(|did not send this message to the model|not counted as a strike'

# Derived once at load, from the rows above, so no caller re-spells either the
# refusal vocabulary or the words a state may take:
#   REFUSED_RE              the refusal rows' patterns, joined
#   MODEL_STATE_WORDS       every state, space-wrapped for a membership test
#   MODEL_TERMINAL_WORDS    the states that end the run
#   MODEL_STATE_CLASSES     `state=class` pairs for the markup
#   MODEL_ACCOUNT_WORDS     every account answer
REFUSED_RE=''
MODEL_STATE_WORDS=' '
MODEL_TERMINAL_WORDS=' '
MODEL_STATE_CLASSES=' '
MODEL_ACCOUNT_WORDS=' '
while IFS='~' read -r _model_state _model_source _model_class _model_terminal \
    _model_evidence _model_leaves; do
    [ -n "$_model_state" ] || continue
    MODEL_STATE_WORDS+="$_model_state "
    MODEL_STATE_CLASSES+="$_model_state=$_model_class "
    [ "$_model_terminal" != yes ] || MODEL_TERMINAL_WORDS+="$_model_state "
done <<<"$MODEL_STATES"
while IFS='~' read -r _model_kind _model_state _model_strike _model_re; do
    [ -n "$_model_kind" ] || continue
    REFUSED_RE+="${REFUSED_RE:+|}$_model_re"
done <<<"$MODEL_REFUSALS"
while IFS='~' read -r _model_state _model_means _model_then; do
    [ -n "$_model_state" ] || continue
    MODEL_ACCOUNT_WORDS+="$_model_state "
done <<<"$MODEL_ACCOUNT_STATES"
unset _model_state _model_source _model_class _model_terminal _model_evidence \
    _model_leaves _model_kind _model_strike _model_re _model_means _model_then

refusal_kind_in() {
    # refusal_kind_in TEXT -> the kind of the first refusal row TEXT matches,
    # empty (status 1) when no row does. This is the only place a refusal
    # sentence is recognised: `refusal_verdict`, `refusal_sentence`, the send
    # gate and the strike ledger all read it. The match is case-insensitive
    # like the grep it replaces, and runs on bash's own ERE so a pane read
    # pays no fork per row.
    local text=${1-} kind state strike pattern restore=0
    [ -n "$text" ] || return 1
    if shopt -q nocasematch; then
        restore=1
    else
        shopt -s nocasematch
    fi
    while IFS='~' read -r kind state strike pattern; do
        [ -n "$kind" ] || continue
        if [[ $text =~ $pattern ]]; then
            [ "$restore" = 1 ] || shopt -u nocasematch
            printf '%s' "$kind"
            return 0
        fi
    done <<<"$MODEL_REFUSALS"
    [ "$restore" = 1 ] || shopt -u nocasematch
    return 1
}

refusal_kind_state() {
    # refusal_kind_state KIND -> the session_state the row's refusal produces.
    local kind=${1-} row_title row_state row_strike row_pattern
    while IFS='~' read -r row_title row_state row_strike row_pattern; do
        [ "$row_title" = "$kind" ] || continue
        printf '%s' "$row_state"
        return 0
    done <<<"$MODEL_REFUSALS"
    printf 'refused'
}

refusal_kind_strike() {
    # refusal_kind_strike KIND -> 0 when the row says the vendor may count a
    # strike for that sentence, 1 otherwise. The `Automated loop` answer is a
    # refusal that was not counted, so it records none (#481). A row says `yes`
    # when the sentence itself carries the cost — `Scripted or automated use`
    # always names a number, and `Driven by another agent` names one only in the
    # struck shape (#522) — because `strike_count_in` still needs the number.
    # A sentence's kind is its first matching row, so this is also the
    # sentence's strike cost even when a later row (the reset line) would read
    # differently.
    local kind=${1-} row_title row_state row_strike row_pattern
    while IFS='~' read -r row_title row_state row_strike row_pattern; do
        [ "$row_title" = "$kind" ] || continue
        [ "$row_strike" = yes ]
        return
    done <<<"$MODEL_REFUSALS"
    return 1
}

model_state_word() {
    # model_state_word STATE -> STATE when the table names it, `unknown`
    # otherwise. The words callers see are the table's, not a second list.
    case $MODEL_STATE_WORDS in
        *" ${1-} "*) printf '%s' "${1-}" ;;
        *) printf 'unknown' ;;
    esac
}

model_account_state() {
    # model_account_state STATE -> STATE when the table names it, `request`
    # otherwise, so an account answer nobody modelled cannot be reported.
    local word
    for word in $MODEL_ACCOUNT_WORDS; do
        [ "$word" = "${1-}" ] && {
            printf '%s' "$word"
            return 0
        }
    done
    printf 'request'
}

states() {
    # states [--json] -> the table's states, one
    # `state=<word> class=<css> source=<column> terminal=<yes|no>` line each, or
    # the same rows as one JSON object with a `count`. This is the reader a
    # renderer outside this file gets (#496): `gui/server.py` builds its badge
    # text, its colours and its terminal set from one call at startup, and the
    # `--json` enum the docs name is this object, so a state is one row here
    # and no other file spells a word or a class again.
    local json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            -h|--help) usage_for states; exit 0 ;;
            *) die "states: unsupported argument: $1" ;;
        esac
    done
    local state source class terminal evidence leaves count=0 first=1
    if [ "$json" = 1 ]; then
        printf '{\n  "states": ['
        while IFS='~' read -r state source class terminal evidence leaves; do
            [ -n "$state" ] || continue
            count=$((count + 1))
            [ "$first" = 1 ] || printf ','
            first=0
            printf '\n    {"state": %s, "class": %s, "source": %s, "terminal": %s}' \
                "$(json_str "$state")" "$(json_str "$class")" \
                "$(json_str "$source")" \
                "$([ "$terminal" = yes ] && printf true || printf false)"
        done <<<"$MODEL_STATES"
        [ "$first" = 1 ] || printf '\n  '
        printf '],\n  "count": %s\n}\n' "$count"
        return 0
    fi
    while IFS='~' read -r state source class terminal evidence leaves; do
        [ -n "$state" ] || continue
        printf 'state=%s class=%s source=%s terminal=%s\n' \
            "$state" "$class" "$source" "$terminal"
    done <<<"$MODEL_STATES"
}
