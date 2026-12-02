# ---- the model picker ----
# `start --model` switches the model before the brief is typed. The client
# exposes no flag for it, so the picker is driven with the keys it prints and
# every step is read back: the frame, the `›` marker walking to the chosen
# name, and the footer naming that name afterwards.
model_norm() {
    # model_norm TEXT -> lower case with runs of whitespace collapsed, so
    # `--model fast` and `--model "DeepSeek V4.1 Flash Fast"` compare the same
    # way regardless of case or spacing.
    printf '%s' "${1-}" | tr '[:upper:]' '[:lower:]' |
        sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//'
}

model_memory_file() {
    # model_memory_file -> the observed-model set (#259/#269) in the
    # repository root. It is one file for both observations: a model seen
    # queueing and, when #259 lands, a model seen costing hours. Only today's
    # lines are kept, so the daily reset is the set's reset and it cannot grow
    # without bound.
    printf '%s/%s' "$ROOT" "$MODEL_MEMORY"
}

model_memory_note() {
    # model_memory_note QUEUE COST NAME -> append one observation for today.
    # A name with a tab or a newline cannot be represented in the fixed
    # columns, so it is not recorded rather than corrupting the file. An
    # unobserved column (`-`) keeps the model's last value, so noting that a
    # model queued does not erase that it cost hours, and a successful turn
    # does not erase that it was seen queueing.
    local queue=${1:--} cost=${2:--} name=${3-} file tmp day
    [ -n "$name" ] || return 1
    case "$name" in
        *$'\t'*|*$'\n'*) return 1 ;;
    esac
    if [ "$queue" = - ]; then
        queue=$(model_memory_field "$name" 3)
        queue=${queue:--}
    fi
    if [ "$cost" = - ]; then
        cost=$(model_memory_field "$name" 4)
        cost=${cost:--}
    fi
    file=$(model_memory_file)
    day=$(transition_day)
    mkdir -p "$(dirname -- "$file")" 2>/dev/null || true
    if [ -f "$file" ]; then
        tmp="$file.tmp.$$"
        awk -F'\t' -v day="$day" '$1 == day' "$file" >"$tmp" 2>/dev/null ||
            : >"$tmp"
        mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
    fi
    (umask 077; printf '%s\t%s\t%s\t%s\t%s\n' \
        "$day" "$name" "$queue" "$cost" "$(date +%s)" >>"$file") ||
        return 1
    chmod 600 "$file" 2>/dev/null || true
    return 0
}

model_memory_field() {
    # model_memory_field NAME COLUMN -> today's last value in that column of
    # the set, empty when the model was not observed today. The columns are
    # date, model, queue, cost, ts.
    local file name=${1-} column=${2:-3}
    file=$(model_memory_file)
    [ -f "$file" ] || return 0
    awk -F'\t' -v day="$(transition_day)" -v name="$name" -v col="$column" '
        $1 == day && $2 == name { value = $col }
        END { printf "%s", value }' "$file" 2>/dev/null || true
}

model_memory_queued() {
    # model_memory_queued NAME -> 0 when today's set remembers NAME queueing.
    [ "$(model_memory_field "${1-}" 3)" = queued ]
}

model_memory_any() {
    # model_memory_any -> 0 when the set remembers at least one queued model
    # today, which is the launch's reason to prefer another one.
    local file
    file=$(model_memory_file)
    [ -f "$file" ] || return 1
    [ "$(awk -F'\t' -v day="$(transition_day)" \
        '$1 == day && $3 == "queued" { n++ } END { print n + 0 }' \
        "$file" 2>/dev/null || printf 0)" -gt 0 ]
}

model_memory_costs() {
    # model_memory_costs NAME -> 0 when today's set saw NAME cost hours, either
    # because its picker price was not free or because a turn was refused with
    # `Not enough hours for NAME`. A model the picker lists free but the vendor
    # charges is therefore costs-hours here, which is why the set is read from
    # the account's answers and not from the picker alone (#259). One cost
    # observation is enough for the day: a later free-looking success on the
    # same model must not bury the refusal that proved it charged.
    local file
    file=$(model_memory_file)
    [ -f "$file" ] || return 1
    awk -F'\t' -v day="$(transition_day)" -v name="${1-}" '
        $1 == day && $2 == name && $4 == "costs" { found = 1 }
        END { exit(found ? 0 : 1) }' "$file" 2>/dev/null
}

model_memory_free() {
    # model_memory_free NAME -> 0 when today's set saw NAME take a turn and the
    # picker's own price line for it said free. A queued-only entry is not
    # remembered free: the observation is the successful turn. A cost
    # observation wins over a later free one, so a zero-hour turn cannot
    # rehabilitate a model the account refused today.
    model_memory_costs "${1-}" && return 1
    [ "$(model_memory_field "${1-}" 4)" = free ]
}

model_memory_free_any() {
    # model_memory_free_any -> 0 when the set remembers at least one model
    # taking a zero-hour turn today, which is the launch's reason to prefer it.
    # A model that also has a cost observation is not free for this purpose.
    local file
    file=$(model_memory_file)
    [ -f "$file" ] || return 1
    awk -F'\t' -v day="$(transition_day)" '
        $1 == day {
            if ($4 == "costs") costs[$2] = 1
            if ($4 == "free") free[$2] = 1
        }
        END {
            for (name in free) if (!(name in costs)) exit 0
            exit 1
        }' "$file" 2>/dev/null
}

model_memory_success() {
    # model_memory_success NAME PRICE -> remember a turn that began as free.
    # PRICE is the picker's line for NAME; a model the picker already prices
    # above free is not learned as free, so the set only ever grows from an
    # observed zero-hour turn. A second free turn adds nothing, so the day's
    # file keeps one free line per model instead of one per send.
    local name=${1-} cost
    [ -n "$name" ] || return 1
    cost=$(model_hours_cost "${2-}")
    [ "$cost" = free ] || return 1
    model_memory_free "$name" && return 0
    model_memory_note - free "$name"
}

model_refused_names() {
    # model_refused_names PANE -> the model names an hours refusal on the pane
    # names, one per line. The vendor writes `Not enough hours for NAME:` or
    # `... for NAME. You can switch ...`; the name itself may carry a dot
    # (`V4.1`), so only the sentence's own terminator ends it.
    printf '%s\n' "${1-}" | awk '
        /Not enough hours for / {
            sub(/^.*Not enough hours for /, "")
            sub(/:.*$/, "")
            sub(/\. You can switch.*$/, "")
            sub(/\.?[[:space:]]*$/, "")
            if ($0 != "") print
            exit
        }'
}

model_refusal_note() {
    # model_refusal_note PANE -> remember every model the hours refusal names
    # as costing hours today. This is the observation the picker cannot give:
    # the entry may still say free, and the refusal is the account's answer.
    local pane=${1-} name found=1
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        model_memory_note - costs "$name" && found=0
    done <<<"$(model_refused_names "$pane")"
    return "$found"
}

picker_frame() {
    # picker_frame PANE -> 0 when the /model picker is on screen. No other
    # frame draws its aid line, and the hours overlay's `choose another model`
    # does not contain this phrase.
    printf '%s\n' "${1-}" | grep -qF -- "$MODEL_PICKER_AID"
}

picker_entries() {
    # picker_entries PANE -> one `yes|no<TAB>name<TAB>price` line per entry, in
    # the order the list draws them. Inside a box, the line carrying `•` is the
    # model's name and the line under it is its price; `›` marks the
    # selection. A promotional entry draws no `•`, only `·` separators
    # (`Solar Pro 4 · Upstage flagship · Promotional`), so the box's first line
    # names it by the text before its first `·` (#271) — an entry whose name
    # was dropped could not be selected, and the promotional boxes are the
    # zero-hour ones. The hours panel and the section headings are drawn in
    # boxes too, so an entry with no name is still skipped.
    printf '%s\n' "${1-}" | awk '
        function trim(s) { gsub(/^[[:space:]]+/, "", s); gsub(/[[:space:]]+$/, "", s); return s }
        /^[[:space:]]*┌/ { inbox = 1; name = ""; price = ""; sel = "no"; line = 0; next }
        /^[[:space:]]*└/ {
            if (inbox && name != "") printf "%s\t%s\t%s\n", sel, name, price
            inbox = 0; name = ""; price = ""; line = 0
            next
        }
        inbox {
            body = $0
            sub(/^[[:space:]]*│/, "", body)
            sub(/[[:space:]]*│[[:space:]]*$/, "", body)
            body = trim(body)
            if (body == "") next
            line++
            if (body ~ /^›/) { sel = "yes"; sub(/^›[[:space:]]*/, "", body) }
            if (index(body, "•") > 0) {
                n = body
                sub(/[[:space:]]*•.*$/, "", n)
                name = trim(n)
            } else if (line == 1 && index(body, "·") > 0) {
                n = body
                sub(/[[:space:]]*·.*$/, "", n)
                name = trim(n)
            } else if (name != "") {
                price = trim(body)
            }
        }'
}

picker_names() {
    # picker_names PANE -> the entry names, one per line, in picker order
    picker_entries "${1-}" | cut -f2
}

picker_selected() {
    # picker_selected PANE -> the name the `›` marker sits on, empty when the
    # frame carries none (a repaint, or a list that has not drawn yet)
    # The reader runs to the end of the list rather than exiting on the first
    # match: `exit` kills the writer with SIGPIPE, and `set -euo pipefail`
    # turns that into 141 from this substitution (#497).
    picker_entries "${1-}" | awk -F'\t' '$1 == "yes" && !found { print $2; found = 1 }'
}

picker_price() {
    # picker_price PANE NAME -> the line the picker draws under NAME, empty
    # when it draws none. It is the only per-model price the client shows.
    # Whole stream, first match: see picker_selected (#497).
    picker_entries "${1-}" | awk -F'\t' -v n="$2" '$2 == n && !found { print $3; found = 1 }'
}

model_hours_cost() {
    # model_hours_cost PRICE -> what the picker says that model costs: `2x`
    # when an hour on it costs two, `paid` for a Paid plan, `daily` for a
    # per-day session cap, and `free` when its line carries none of those, in
    # which case the session spends none of the hour budget. The line is the
    # client's own words, so the answer is read, not assumed: `2x` and `Paid
    # plan` are different costs and must not both print as free.
    local line=${1-} mult
    mult=$(printf '%s\n' "$line" | grep -oE '[0-9]+(\.[0-9]+)?x' | head -n 1 || true)
    if [ -n "$mult" ]; then
        printf '%s' "$mult"
        return 0
    fi
    if printf '%s\n' "$line" | grep -qi 'paid plan'; then
        printf 'paid'
        return 0
    fi
    if printf '%s\n' "$line" | grep -qiE 'sessions? a day|per day'; then
        printf 'daily'
        return 0
    fi
    printf 'free'
}

model_cost_hours() {
    # model_cost_hours NAME PRICE -> 0 with MODEL_COST_HOURS set to what an
    # hour on NAME costs, 1 when the model spends none of the hour budget at
    # all (a Paid plan or a sessions-per-day cap). The account's prices map is
    # the rate when it names this model; otherwise the picker's own line is,
    # with `free` costing nothing and `2x` costing two. MODEL_COST_SOURCE says
    # which of the two answered.
    local price=${2-} cost
    MODEL_COST_HOURS=''
    MODEL_COST_SOURCE=''
    if account_price "${1-}"; then
        MODEL_COST_HOURS=$(account_hours_div "$ACCOUNT_PRICE")
        MODEL_COST_SOURCE=account
        return 0
    fi
    cost=$(model_hours_cost "$price")
    case "$cost" in
        free) MODEL_COST_HOURS=0 ;;
        *x) MODEL_COST_HOURS=${cost%x} ;;
        *) return 1 ;;
    esac
    MODEL_COST_SOURCE=picker
    return 0
}

model_fit_names() {
    # model_fit_names PANE REMAINING -> the picker entries a budget of
    # REMAINING hours can pay for, one per line. An entry whose price line
    # carries no hour multiplier, and a Paid or daily plan, spend none of the
    # budget and fit; an `Nx` entry fits when N is not more than REMAINING.
    # The list is read from the picker frame the switch already captured, so
    # naming it costs no keys.
    local pane=${1-} remaining=${2:-0} sel name price cost
    picker_entries "$pane" | while IFS=$'\t' read -r sel name price; do
        [ -n "$name" ] || continue
        cost=$(model_hours_cost "$price")
        case "$cost" in
            *x)
                if ! hours_over_budget "${cost%x}" "$remaining"; then
                    printf '%s\n' "$name"
                fi
                ;;
            *) printf '%s\n' "$name" ;;
        esac
    done
}

model_state() {
    # model_state WORKTREE -> `NAME<TAB>HOURS` for the model start recorded in
    # .supervisor.log, empty when the run chose none. The line is the one
    # `--model` writes once the footer named the choice,
    # `model=<name> price=<free|Nx|paid|daily>`; a `model=no want=...` line is
    # a launch that sent no brief, not a choice, so it is not read here. The
    # name itself carries spaces, which is why the two values are separated
    # by a tab instead of by the line's own spaces.
    local wt=$1 line name hours
    line=$(grep -E ' model=.+ price=[^ ]+' "$wt/.supervisor.log" 2>/dev/null |
        tail -n 1 || true)
    [ -n "$line" ] || return 0
    name=$(printf '%s\n' "$line" | sed -E 's/^.* model=(.*) price=[^ ]+.*$/\1/')
    hours=$(printf '%s\n' "$line" | sed -E 's/^.* price=([^ ]+).*$/\1/')
    [ -n "$name" ] || return 0
    printf '%s\t%s' "$name" "$hours"
}

model_footer() {
    # model_footer PANE -> the model name the resting footer draws, such as
    # `DeepSeek V4.1 Flash Fast` in `... • high · /model to change`. The line
    # naming the hint is the footer; the picker's own entries also say
    # `• high`, so the hint is what tells the two apart.
    local line
    line=$(printf '%s\n' "${1-}" | grep -F -- '/model to change' |
        tail -n 1 || true)
    printf '%s' "$line" | sed -E 's/^[[:space:]]*//; s/[[:space:]]*•.*$//'
}

model_resolve() {
    # model_resolve PANE WANT -> 0 with MODEL_RESOLVED and MODEL_PRICE set to
    # the entry WANT names, 1 with MODEL_ERROR saying why not. An exact name
    # wins; after that a unique case-insensitive substring is enough (`fast`).
    # Two candidates is an error that lists them: choosing one of two would
    # spend the account's hours on a guess.
    local pane=${1-} want names exact partial count
    want=$(model_norm "${2-}")
    MODEL_RESOLVED=''
    MODEL_PRICE=''
    MODEL_ERROR=''
    MODEL_AMBIGUOUS=0
    if [ -z "$want" ]; then
        MODEL_ERROR='--model is empty'
        return 1
    fi
    names=$(picker_names "$pane")
    if [ -z "$names" ]; then
        MODEL_ERROR='the picker drew no model names'
        return 1
    fi
    exact=$(printf '%s\n' "$names" | while IFS= read -r n; do
        if [ "$(model_norm "$n")" = "$want" ]; then printf '%s\n' "$n"; fi
    done)
    if [ -n "$exact" ]; then
        MODEL_RESOLVED=$exact
    else
        partial=$(printf '%s\n' "$names" | while IFS= read -r n; do
            case "$(model_norm "$n")" in
                *"$want"*) printf '%s\n' "$n" ;;
            esac
        done)
        if [ -z "$partial" ]; then
            MODEL_ERROR="no model matches '${2-}' (the picker lists: $(printf '%s' "$names" | tr '\n' ' ' | sed -E 's/ $//'))"
            return 1
        fi
        count=$(printf '%s\n' "$partial" | awk 'END { print NR }')
        if [ "$count" -gt 1 ]; then
            MODEL_AMBIGUOUS=1
            MODEL_ERROR="'${2-}' matches $count models: $(printf '%s' "$partial" | tr '\n' ' ' | sed -E 's/ $//')"
            return 1
        fi
        MODEL_RESOLVED=$partial
    fi
    MODEL_PRICE=$(picker_price "$pane" "$MODEL_RESOLVED")
    return 0
}

model_frame_get() {
    # model_frame_get TMUX SESSION -> the pane, kept in MODEL_FRAME so the
    # search and the walk read the same capture without a second one.
    MODEL_FRAME=$("$1" capture-pane -p -t "$2" 2>/dev/null || true)
}

model_search() {
    # model_search TMUX SESSION WANT -> 0 with MODEL_RESOLVED/MODEL_PRICE set
    # and the matching frame in MODEL_FRAME, 1 with MODEL_ERROR set. The frame
    # draws only what fits 55 rows, so a name that is not on screen is not
    # absent: the arrow keys scroll the list, the marker moving is what
    # reveals the entries below the fold, so the search walks down to the end
    # of the list and then back up before calling the name missing. An
    # ambiguous name is not searched for: scrolling cannot tell two apart.
    local tmux=$1 session=$2 want=$3 last='' step=0 dir=Down
    model_frame_get "$tmux" "$session"
    model_resolve "$MODEL_FRAME" "$want" && return 0
    [ "$MODEL_AMBIGUOUS" = 0 ] || return 1
    while [ "$step" -lt "$MODEL_PICKER_STEPS" ]; do
        last=$(picker_selected "$MODEL_FRAME")
        "$tmux" send-keys -t "$session" "$dir" 2>/dev/null || true
        step=$((step + 1))
        sleep "$MODEL_PICKER_POLL"
        model_frame_get "$tmux" "$session"
        model_resolve "$MODEL_FRAME" "$want" && return 0
        [ "$MODEL_AMBIGUOUS" = 0 ] || return 1
        if [ "$(picker_selected "$MODEL_FRAME")" = "$last" ]; then
            # This end of the list is reached, so the rest is above it: walk
            # back up once, then stop.
            if [ "$dir" = Down ]; then
                dir=Up
            else
                break
            fi
        fi
    done
    # Leave MODEL_ERROR naming the entries the last frame drew, so the caller
    # can print what the list did offer.
    model_resolve "$MODEL_FRAME" "$want" || true
    return 1
}

picker_wait() {
    # picker_wait TMUX SESSION TIMEOUT POLL -> 0 when the picker frame is on
    # screen, 1 when it never drew inside TIMEOUT. PICKER_ELAPSED carries the
    # seconds spent, in tenths, for the log either way.
    local tmux=$1 session=$2 timeout=$3 poll=$4 frame='' i=0 polls
    polls=$(ready_polls "$timeout" "$poll")
    while [ "$i" -lt "$polls" ]; do
        frame=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
        if picker_frame "$frame"; then
            PICKER_ELAPSED=$(ready_elapsed "$((i + 1))" "$poll")
            return 0
        fi
        i=$((i + 1))
        sleep "$poll"
    done
    PICKER_ELAPSED=$(ready_elapsed "$i" "$poll")
    return 1
}

model_queue_target() {
    # model_queue_target PANE EXCLUDE -> 0 with MODEL_RESOLVED and MODEL_PRICE
    # naming a zero-hour entry that is not EXCLUDE. A model remembered taking
    # a free turn today is preferred; one remembered costing hours is skipped
    # even if its picker line still says free, and one remembered queueing is
    # skipped as before (#259/#269). Without a remembered free entry the first
    # clean free entry is chosen. Only the picker's own zero-hour entries
    # qualify: Paid and daily caps are not hours, so they are never chosen
    # behind the user's back.
    local pane=${1-} exclude=${2-} sel name price remembered=''
    MODEL_RESOLVED=''
    MODEL_PRICE=''
    local -a clean_names=() clean_prices=()
    while IFS=$'\t' read -r sel name price; do
        [ -n "$name" ] || continue
        [ "$(model_hours_cost "$price")" = free ] || continue
        if [ -n "$exclude" ] &&
            [ "$(model_norm "$name")" = "$(model_norm "$exclude")" ]; then
            continue
        fi
        model_memory_costs "$name" && continue
        model_memory_queued "$name" && continue
        if [ -z "$remembered" ] && model_memory_free "$name"; then
            remembered=$name
            MODEL_RESOLVED=$name
            MODEL_PRICE=$price
        fi
        clean_names+=("$name")
        clean_prices+=("$price")
    done <<<"$(picker_entries "$pane")"
    if [ -n "$remembered" ]; then
        return 0
    fi
    [ "${#clean_names[@]}" -gt 0 ] || return 1
    MODEL_RESOLVED=${clean_names[0]}
    MODEL_PRICE=${clean_prices[0]}
    return 0
}

model_choose() {
    # model_choose TMUX SESSION WORKTREE WANT [EXCLUDE] -> 0 when the footer
    # names the chosen model, 1 when it does not, with MODEL_ERROR saying why.
    # An empty WANT asks the frame for a clean zero-hour entry that is not
    # EXCLUDE, which is how the queue policy and the launch pick a target
    # without a second walker. The keys are the picker's own: `/model`, the
    # arrow keys its aid line prints, and Enter. The selection is read back
    # after every press, so a list that moved, or one that does not wrap, is
    # followed instead of counted, and Enter is pressed only once the `›`
    # marker sits on the wanted name.
    local tmux=$1 session=$2 wt=$3 want=$4 exclude=${5-}
    local frame='' selected target names cur tgt key dir='' step=0 footer
    local moved polls i norm_target price expected verify
    local -a entry_names=()
    MODEL_NO_TARGET=0
    "$tmux" send-keys -t "$session" -l '/model' 2>/dev/null || true
    sleep "$MODEL_PICKER_POLL"
    "$tmux" send-keys -t "$session" C-m 2>/dev/null || true
    if ! picker_wait "$tmux" "$session" "$MODEL_PICKER_TIMEOUT" "$MODEL_PICKER_POLL"; then
        MODEL_ERROR='/model did not open the picker'
        ready_note "$wt" "model=no want=$want reason=picker-timeout elapsed=${PICKER_ELAPSED}s session=$session"
        return 1
    fi
    if [ -z "$want" ]; then
        # picker_wait reads the frame in its own local, so the automatic target
        # is taken from a fresh read: an empty MODEL_FRAME would report every
        # zero-hour model as absent (the #269 switch found no target at all).
        model_frame_get "$tmux" "$session"
        if ! model_queue_target "$MODEL_FRAME" "$exclude"; then
            MODEL_NO_TARGET=1
            MODEL_ERROR='no zero-hour model outside the observed set'
            ready_note "$wt" "model=no want=auto reason=no-zero-hour session=$session"
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            return 1
        fi
        want=$MODEL_RESOLVED
    fi
    # The frame draws only part of the catalog, so the search scrolls the list
    # before it calls a name absent.
    if ! model_search "$tmux" "$session" "$want"; then
        ready_note "$wt" "model=no want=$want reason=resolve elapsed=${PICKER_ELAPSED}s session=$session"
        "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
        return 1
    fi
    target=$MODEL_RESOLVED
    frame=$MODEL_FRAME
    if [ -n "$exclude" ] &&
        [ "$(model_norm "$target")" = "$(model_norm "$exclude")" ]; then
        # --model resolved to the model that just refused. Selecting it again
        # would spend the same hour twice, so fall back to the walk's own
        # zero-hour target and refuse the recovery when the list has none.
        if ! model_queue_target "$frame" "$exclude"; then
            MODEL_NO_TARGET=1
            MODEL_ERROR='no zero-hour model outside the observed set'
            ready_note "$wt" "model=no want=$want reason=no-zero-hour session=$session"
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            return 1
        fi
        target=$MODEL_RESOLVED
    fi
    while :; do
        selected=$(picker_selected "$frame")
        [ "$(model_norm "$selected")" != "$(model_norm "$target")" ] || break
        if [ -z "$selected" ]; then
            # No `›` means the frame does not say which entry has the focus;
            # an arrow key from an unknown position could land on any model,
            # and the price guard would only see it after the move. Stop here
            # instead of guessing (#259).
            MODEL_ERROR="the picker frame has no selected entry, so '$target' cannot be walked to"
            ready_note "$wt" "model=no want=$want reason=no-selection steps=$step session=$session"
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            return 1
        fi
        if [ "$step" -ge "$MODEL_PICKER_STEPS" ]; then
            MODEL_ERROR="the picker never moved the selection to '$target' (it stayed on '${selected:-none}' after $MODEL_PICKER_STEPS keys)"
            ready_note "$wt" "model=no want=$want reason=selection-stuck steps=$step session=$session"
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            return 1
        fi
        names=$(picker_names "$frame")
        mapfile -t entry_names <<<"$names"
        cur=$(printf '%s\n' "$names" | grep -nxF -- "${selected:-}" |
            head -n 1 | cut -d: -f1 || true)
        tgt=$(printf '%s\n' "$names" | grep -nxF -- "$target" |
            head -n 1 | cut -d: -f1 || true)
        if [ -z "$dir" ]; then
            if is_num "$cur" && is_num "$tgt" && [ "$tgt" -lt "$cur" ]; then
                dir=Up
            else
                dir=Down
            fi
        fi
        key=$dir
        # Every step is verified against the frame it moved: the arrow must
        # land on the entry that was next to the old marker, or the marker
        # must not have moved. A picker that skips an entry, wraps, or redraws
        # a different order is stopped rather than allowed to spend a turn on
        # a model nobody chose (#259).
        expected=''
        verify=1
        if is_num "$cur"; then
            if [ "$key" = Up ]; then
                if [ "$cur" -gt 1 ]; then
                    expected=${entry_names[$((cur - 2))]}
                fi
            else
                expected=${entry_names[$cur]}
            fi
        else
            verify=0
        fi
        "$tmux" send-keys -t "$session" "$key" 2>/dev/null || true
        step=$((step + 1))
        sleep "$MODEL_PICKER_POLL"
        frame=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
        moved=$(picker_selected "$frame")
        if [ "$moved" = "$selected" ]; then
            # At an end of the list: it does not wrap, so walk back instead of
            # pressing into the edge until the step guard gives up.
            case "$key" in
                Up) dir=Down ;;
                *) dir=Up ;;
            esac
        elif [ "$verify" = 1 ] && [ "$moved" != "$expected" ]; then
            MODEL_ERROR="the picker moved to '${moved:-nothing}' on $key, not '${expected:-the edge}'"
            ready_note "$wt" "model=no want=$want reason=selection-moved from=$selected to=${moved:-none} key=$key steps=$step session=$session"
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            return 1
        fi
    done
    # Paid is never a zero-hour model, even when --model named it: the guard
    # is the entry's own price line, so a stale name cannot select it.
    price=$(picker_price "$frame" "$target")
    if [ "$(model_hours_cost "$price")" = paid ]; then
        MODEL_ERROR="refusing to select '$target': the picker marks it Paid plan"
        ready_note "$wt" "model=no want=$want reason=paid-plan session=$session"
        "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
        return 1
    fi
    "$tmux" send-keys -t "$session" C-m 2>/dev/null || true
    # The Enter is not proof: the footer is. Read it back until it names the
    # chosen model and the picker frame is gone, bounded like every other wait.
    norm_target=$(model_norm "${target%% · *}")
    polls=$(ready_polls "$MODEL_PICKER_TIMEOUT" "$MODEL_PICKER_POLL")
    i=0
    while [ "$i" -lt "$polls" ]; do
        frame=$("$tmux" capture-pane -p -t "$session" 2>/dev/null || true)
        footer=$(model_footer "$frame")
        if ! picker_frame "$frame" &&
            [ "$(model_norm "${footer%% · *}")" = "$norm_target" ]; then
            PICKER_ELAPSED=$(ready_elapsed "$((i + 1))" "$MODEL_PICKER_POLL")
            return 0
        fi
        i=$((i + 1))
        sleep "$MODEL_PICKER_POLL"
    done
    PICKER_ELAPSED=$(ready_elapsed "$i" "$MODEL_PICKER_POLL")
    MODEL_ERROR="the footer still shows '${footer:-nothing}' after Enter, not '$target'"
    ready_note "$wt" "model=no want=$want reason=footer elapsed=${PICKER_ELAPSED}s session=$session"
    return 1
}

