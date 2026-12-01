# ---- models ----
# The models the client offers, free or paid.
models() {
    # models [NAME] [--free] [--json] [--source pane|account] -> the models the
    # client offers. The pane source is the default: the client has no catalog
    # command and no --model flag, so the picker is the catalog, opened with
    # /model, walked to the end of the list (the frame draws one page and the
    # arrow keys scroll the rest into view) and closed with Escape, which
    # leaves the session as it was. Nothing is submitted, so the walk spends
    # no hours. Only a resting session is touched: a turn in flight or a
    # refused session gets no keys at all. --source account asks the account
    # API instead (#135), so it needs no session and no tmux; it falls back to
    # the pane when there is no token, no curl, no network or no catalog it can
    # read, and names a rejected token rather than an unknown list.
    local name="" json=0 want=pane tmux="" session="" wt="" pane="" opened=0
    local free_only=0 listed="" rows="" n h pr recent limit reset sel step=0
    local count=0 free_n=0 queued_n=0 costs_n=0 first=1 note_account=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            --free) free_only=1; shift ;;
            --source)
                case "${2:-}" in
                    pane|account) want=$2 ;;
                    *) die 'models: --source must be pane or account' ;;
                esac
                shift 2
                ;;
            -h|--help) usage_for models; exit 0 ;;
            -*) die "models: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "models: at most one NAME"
                name=$1; shift
                ;;
        esac
    done
    if [ "$want" = account ]; then
        [ -z "$name" ] || die 'models: --source account needs no NAME'
        if account_models; then
            rows=$ACCOUNT_MODELS
            if [ "$free_only" = 1 ]; then
                # A model remembered costing hours is not free, even when the
                # account's catalog still says it is: the refusal is the
                # vendor's answer and the observation #259 keeps.
                rows=$(printf '%s\n' "$rows" | while IFS=$'\t' read -r n h pr recent limit reset; do
                    [ -n "$n" ] || continue
                    [ "$h" = free ] || continue
                    model_memory_costs "$n" && continue
                    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
                        "$n" "$h" "$pr" "$recent" "$limit" "$reset"
                done || true)
            fi
            count=$(printf '%s\n' "$rows" | grep -c . || true)
            free_n=$(printf '%s\n' "$rows" | while IFS=$'\t' read -r n h _; do
                [ -n "$n" ] || continue
                [ "$h" = free ] || continue
                model_memory_costs "$n" && continue
                printf '.\n'
            done | grep -c . || true)
            if [ "$json" = 1 ]; then
                printf '{\n  "session": null,\n  "count": %s,\n  "free": %s,\n  "source": "account",\n  "models": [\n' \
                    "$count" "$free_n"
                while IFS=$'\t' read -r n h pr recent limit reset; do
                    [ -n "$n" ] || continue
                    [ "$first" = 1 ] || printf ',\n'
                    first=0
                    local cost_state=''
                    if model_memory_costs "$n"; then
                        cost_state=costs
                        costs_n=$((costs_n + 1))
                    elif model_memory_free "$n"; then
                        cost_state=free
                    fi
                    printf '    {"name": %s, "hours": %s, "price": %s, "cost": %s, "daily": %s}' \
                        "$(json_str "$n")" "$(json_str "$h")" \
                        "$(json_nullable_str "$pr")" \
                        "$(json_nullable_str "$cost_state")" \
                        "$(account_daily_json "$recent" "$limit" "$reset")"
                done <<<"$rows"
                printf '\n  ]\n}\n'
                return 0
            fi
            while IFS=$'\t' read -r n h _; do
                [ -n "$n" ] || continue
                local suffix=''
                if model_memory_costs "$n"; then
                    suffix=' cost=costs'
                    costs_n=$((costs_n + 1))
                fi
                printf 'model=%s hours=%s%s\n' "$n" "$h" "$suffix"
            done <<<"$rows"
            printf 'models=%s free=%s session=- source=account\n' \
                "$count" "$free_n"
            return 0
        fi
        if [ "$ACCOUNT_STATE" = unauthorized ]; then
            # The server answered and said no: a token is a fixable thing,
            # so the list is named as that rather than as an unknown one.
            if [ "$json" = 1 ]; then
                printf '{"session": null, "count": 0, "free": 0, "source": "account", "status": "unauthorized", "models": []}\n'
            else
                note 'model=none session=- source=account status=unauthorized'
                note "hint=log in again with the Freebuff client to refresh $(account_credentials_file)"
            fi
            exit 2
        fi
        # No verdict on the catalog (no token, no curl, a timeout, a body
        # without one): the pane is still an observation, so name the state
        # and read it as the default source does.
        note_account=$(model_account_state "$ACCOUNT_STATE")
    fi
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$name" ]; then
        valid_name "$name" || die "models: invalid name"
        session="fb-$name"
    fi
    if [ -z "$session" ]; then
        session=$(live_sessions | head -n 1)
    fi
    if [ -z "$session" ]; then
        [ -z "$note_account" ] || note "account=$note_account"
        note 'model=none'
        die "models: no live fb-* session to read the picker from; start one first"
    fi
    [ -n "$tmux" ] || die 'models: tmux not found; the picker can only be read from a live pane'
    "$tmux" has-session -t "$session" 2>/dev/null ||
        die "models: session $session is not live"
    [ -n "$name" ] || name=${session#fb-}
    wt="$ROOT/.worktrees/$name"
    pane=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
    if picker_frame "$pane"; then
        opened=0
    else
        if [ -n "$(refusal_recorded "$wt")" ]; then
            die "models: $session is refused; stop it first (no keys were sent)"
        fi
        if printf '%s\n' "$pane" | grep -qiE "$BUSY_RE"; then
            die "models: $session is working; the picker is only read from a resting session (no keys were sent)"
        fi
        "$tmux" send-keys -t "$session" -l '/model' 2>/dev/null || true
        sleep "$MODEL_PICKER_POLL"
        "$tmux" send-keys -t "$session" C-m 2>/dev/null || true
        if ! picker_wait "$tmux" "$session" "$MODEL_PICKER_TIMEOUT" "$MODEL_PICKER_POLL"; then
            die "models: /model did not open the picker in $session after ${PICKER_ELAPSED}s"
        fi
        opened=1
        pane=$MODEL_FRAME
    fi
    # One page at a time: collect what the frame draws, press Down, repeat
    # until the marker stops moving. That is the end of the list; the walk is
    # what makes the entries below the fold reachable.
    while :; do
        while IFS=$'\t' read -r _ n pr; do
            [ -n "$n" ] || continue
            printf '%s\n' "$listed" | grep -qxF -- "$n" && continue
            listed="${listed:+$listed$'\n'}$n"
            rows="${rows:+$rows$'\n'}$n"$'\t'"$pr"
            count=$((count + 1))
        done <<<"$(picker_entries "$pane")"
        [ "$step" -lt "$MODEL_PICKER_STEPS" ] || break
        sel=$(picker_selected "$pane")
        "$tmux" send-keys -t "$session" Down 2>/dev/null || true
        step=$((step + 1))
        sleep "$MODEL_PICKER_POLL"
        pane=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
        picker_frame "$pane" || break
        [ "$(picker_selected "$pane")" != "$sel" ] || break
    done
    # A picker this command opened is closed again, so the session is left
    # exactly as it was found; one that was already open is left open.
    if [ "$opened" = 1 ]; then
        "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
    fi
    # --free is the shortlist a launch picks from when hours are short: the
    # entries whose price line carries no hour multiplier. The count follows
    # the filter, so `models=N` is the number of rows printed.
    if [ "$free_only" = 1 ]; then
        rows=$(printf '%s\n' "$rows" | while IFS=$'\t' read -r n pr; do
            [ -n "$n" ] || continue
            [ "$(model_hours_cost "$pr")" = free ] || continue
            model_memory_costs "$n" && continue
            printf '%s\t%s\n' "$n" "$pr"
        done || true)
        count=$(printf '%s\n' "$rows" | grep -c . || true)
    fi
    free_n=$(printf '%s\n' "$rows" | while IFS=$'\t' read -r n pr; do
        [ -n "$n" ] || continue
        [ "$(model_hours_cost "$pr")" = free ] || continue
        model_memory_costs "$n" && continue
        printf '.\n'
    done | grep -c . || true)
    if [ "$json" = 1 ]; then
        printf '{\n  "session": %s,\n  "count": %s,\n  "free": %s,\n  "source": "pane",\n' \
            "$(json_str "$session")" "$count" "$free_n"
        [ -z "$note_account" ] ||
            printf '  "account": %s,\n' "$(json_str "$note_account")"
        printf '  "models": [\n'
        while IFS=$'\t' read -r n pr; do
            [ -n "$n" ] || continue
            [ "$first" = 1 ] || printf ',\n'
            first=0
            local queue_state=clean cost_state=''
            if model_memory_queued "$n"; then
                queue_state=queued
                queued_n=$((queued_n + 1))
            fi
            if model_memory_costs "$n"; then
                cost_state=costs
                costs_n=$((costs_n + 1))
            elif model_memory_free "$n"; then
                cost_state=free
            fi
            printf '    {"name": %s, "hours": %s, "price": %s, "queue": %s, "cost": %s}' \
                "$(json_str "$n")" "$(json_str "$(model_hours_cost "$pr")")" \
                "$(json_str "$pr")" "$(json_str "$queue_state")" \
                "$(json_nullable_str "$cost_state")"
        done <<<"$rows"
        printf '\n  ],\n  "queued": %s,\n  "costs": %s\n}\n' \
            "$queued_n" "$costs_n"
        return 0
    fi
    [ -z "$note_account" ] || note "account=$note_account"
    while IFS=$'\t' read -r n pr; do
        [ -n "$n" ] || continue
        # A model the set remembers queueing today is marked, not presented as
        # an equal free choice: the launch and the queue policy skip it (#269).
        local suffix=''
        if model_memory_queued "$n"; then
            suffix=' queue=queued'
            queued_n=$((queued_n + 1))
        fi
        if model_memory_costs "$n"; then
            suffix+=' cost=costs'
            costs_n=$((costs_n + 1))
        fi
        printf 'model=%s hours=%s%s\n' "$n" "$(model_hours_cost "$pr")" "$suffix"
    done <<<"$rows"
    printf 'models=%s session=%s queued=%s\n' "$count" "$session" "$queued_n"
}

