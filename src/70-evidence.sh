# ---- state classification and evidence ----
# The pane rules, the evidence block they produce, and the read-only activity
# clock that says how long a session has been quiet.
sha256_hex() {
    # sha256_hex -> a hex digest of stdin, from the first tool present. Only
    # stability matters (the same window must hash the same twice), so cksum
    # is a last resort on a machine with none of the hash tools.
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | cut -d' ' -f1
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 | sed 's/^.*= //'
    else
        cksum | cut -d' ' -f1
    fi
}

normalise_window() {
    # normalise_window (stdin) -> text a repaint cannot change: no ANSI, no
    # padding, no clocks. Box-drawing rules are dropped because a redraw can
    # reflow them; their content lines stay. Two captures of one unclassified
    # pane hash the same even when the spacing or the elapsed time differs.
    local LC_ALL=C
    sed -E \
        -e $'s/\x1b\\][^\x07]*\x07//g' \
        -e $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' \
        -e 's/\r$//' \
        -e 's/[[:space:]]+/ /g' \
        -e 's/^ //' -e 's/ $//' \
        -e 's/[0-9]+(\.[0-9]+)?(ms|s|m|h)([^0-9A-Za-z]|$)/<time>\3/g' \
        -e 's/(^|[^0-9])[0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?/\1<time>/g' \
        | sed -E '/^[─━═╭╮╰╯│┃├┤┬┴┼╔╗╚╝║╠╣╦╩╬ ]*$/d'
}

first_match() {
    # first_match REGEX TEXT -> the first matching line, trimmed; empty on none
    local line
    line=$(printf '%s\n' "$2" | grep -m1 -iE -- "$1" 2>/dev/null || true)
    line=${line%$'\r'}
    line=$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    printf '%s' "$line"
}

refusal_verdict() {
    # refusal_verdict PANE CHROME -> the first accepted REFUSED_RE line in
    # PANE, or the first rejected one when none is accepted, tab-separated:
    #   LINE<TAB>accepted|rejected<TAB>REASON
    # Empty when no line matches. A refusal is an answer, never a mention:
    # either the resting prompt follows the line (the anti-automation refusal
    # is a finished turn above it) or the line sits in the bottom chrome (the
    # overlay draws itself there), and in both cases no turn is in flight
    # below the line. A paragraph of the agent's thinking that quotes the
    # policy sits above the busy marker and is rejected (#63).
    local pane=${1-} chrome=${2-} line trimmed decision reason n i j
    local prompt=-1 chrome_start=0 busy_below=0 first_rejected=''
    local -a lines=()
    while IFS= read -r line; do
        line=${line%$'\r'}
        lines+=("$line")
        if printf '%s' "$line" | grep -qi 'Enter a coding task'; then
            prompt=$((${#lines[@]} - 1))
        fi
    done <<<"$pane"
    n=${#lines[@]}
    [ "$n" -gt 0 ] || return 0
    chrome_start=$((n - $(printf '%s\n' "$chrome" | awk 'END { print NR }')))
    [ "$chrome_start" -ge 0 ] || chrome_start=0

    for i in "${!lines[@]}"; do
        printf '%s' "${lines[$i]}" | grep -qiE "$REFUSED_RE" || continue
        trimmed=$(printf '%s' "${lines[$i]}" |
            sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
        busy_below=0
        for ((j = i; j < n; j++)); do
            if printf '%s' "${lines[$j]}" | grep -qiE "$BUSY_RE"; then
                busy_below=1
                break
            fi
        done
        if [ "$busy_below" = 1 ]; then
            decision=rejected
            reason='a turn is in flight below the line'
        elif [ "$prompt" -gt "$i" ]; then
            decision=accepted
            reason='the resting prompt follows the line'
        elif [ "$i" -ge "$chrome_start" ]; then
            decision=accepted
            reason='the line is in the bottom chrome'
        else
            decision=rejected
            reason='no resting prompt or overlay chrome follows the line'
        fi
        if [ "$decision" = accepted ]; then
            printf '%s\t%s\t%s\n' "$trimmed" "$decision" "$reason"
            return 0
        fi
        [ -n "$first_rejected" ] ||
            first_rejected=$(printf '%s\t%s\t%s' \
                "$trimmed" "$decision" "$reason")
    done
    [ -z "$first_rejected" ] || printf '%s\n' "$first_rejected"
    return 0
}

evidence_field() {
    # evidence_field BLOCK KEY -> the first KEY= value in an evidence block
    local block="$1" key="$2" line
    while IFS= read -r line; do
        case "$line" in
            "$key"=*) printf '%s' "${line#"$key"=}"; return 0 ;;
        esac
    done <<<"$block"
}

# classify_chrome fills these, so a rescan can reuse one rule table.
PANE_STATE=''
PANE_RULE=''
PANE_MATCHED=''
PANE_CHECKS=''
PANE_REASON=''

queue_names_agree() {
    # queue_names_agree FOOTER QUEUE -> 0 when the footer names the model the
    # queue line does. The footer may carry the account usage after the name
    # (`DeepSeek V4.1 Flash 10/17`), so one name containing the other is the
    # same model.
    local a b
    a=$(model_norm "${1-}")
    b=$(model_norm "${2-}")
    [ -n "$a" ] && [ -n "$b" ] || return 1
    case $a in *"$b"*) return 0 ;; esac
    case $b in *"$a"*) return 0 ;; esac
    return 1
}

classify_chrome() {
    # classify_chrome PANE CHROME -> sets PANE_STATE (empty when nothing
    # matched), PANE_RULE, PANE_MATCHED and the checks that were run. The
    # order is the tool's existing precedence; only the terminal fallback
    # changed.
    #
    # The live-pane enum, in precedence order (#257). Every caller — status,
    # sessions, watch, the GUI — prints the same word, and the rule name is the
    # evidence for why it printed that word:
    #
    #   1. refused   the vendor declined: refusal prose or an overlay
    #   2. queueing  capacity queue, with the model, position and ETA it draws
    #   3. working   a busy marker is on screen
    #   4. released  the vendor released the session; one Enter re-admits it
    #                (the rule names the frame: released-retry has a composer,
    #                released-overlay is the model chooser)
    #   5. picker    the model picker frame is open (navigation keys only)
    #   6. idle      the resting composer: the last turn finished
    #   7. working   the protected approval/rate-limit window
    #   8. unknown   no rule matched, after two identical scans
    #
    # One rule sits between 7 and 8: a refusal sentence in the vendor's
    # envelope that no row of the refusal table models is `unknown` even above
    # the resting prompt (#491), because the prompt rule would otherwise call
    # an answer this tool cannot read a finished turn. A busy marker, a queue,
    # a release or a picker above it still wins, and a frame with no envelope
    # line keeps every rule unchanged.
    #
    # Two names are not pane states: `missing` comes from the tmux inventory
    # (there is no pane to read), and done/blocked/failed come from the result
    # file, which outranks the pane. A released overlay below a live turn is
    # still released because rule 4 sits below 3; one that scrolled above a
    # live turn is not, because only the bottom window is read.
    local pane="$1" chrome="$2" matched
    PANE_STATE=''
    PANE_RULE=''
    PANE_MATCHED=''
    PANE_CHECKS=''
    PANE_REASON=''

    # The refusal can be the turn text above the resting prompt, not just the
    # 12-line chrome window, so scan enough scrollback to see the answer. A
    # match is only the answer when it reads as one: prose quoting the policy
    # has a turn in flight below it and is rejected (#63).
    matched=$(refusal_verdict "$pane" "$chrome")
    if [ -n "$matched" ]; then
        local refusal_line refusal_why refusal_reason refusal_kind
        refusal_line=${matched%%$'\t'*}
        matched=${matched#*$'\t'}
        refusal_why=${matched%%$'\t'*}
        refusal_reason=${matched#*$'\t'}
        PANE_CHECKS+="check: refusal-prose \"$refusal_line\": $refusal_why ($refusal_reason)"
        if [ "$refusal_why" = accepted ]; then
            # Which sentence this is comes from the refusal table (#482), and
            # so does the state it produces: `Scripted or automated use` is the
            # strike refusal, `Automated loop` one that was not counted.
            refusal_kind=$(refusal_kind_in "$refusal_line" || true)
            [ -z "$refusal_kind" ] ||
                PANE_CHECKS+=$'\n'"refusal_kind=$refusal_kind"
            PANE_STATE=$(refusal_kind_state "$refusal_kind")
            PANE_RULE=refusal-prose
            PANE_MATCHED=$refusal_line
            return 0
        fi
    else
        PANE_CHECKS+='check: refusal-prose: no'
    fi

    # A queued pane keeps drawing the busy marker, so this rule has to come
    # before it: the queue line is what says the turn is parked (#267). The
    # line names the model being waited for, and the footer names the model
    # this chat is on, so a queue line from before a model switch is scrollback
    # and stays `working` instead.
    local queue_line queue_model queue_position queue_eta_s footer_model
    queue_line=$(first_match "$QUEUE_RE" "$pane")
    PANE_CHECKS+=$'\n'"check: queue pattern=\"$QUEUE_RE\": $([ -n "$queue_line" ] && printf yes || printf no)"
    if [ -n "$queue_line" ] && first_match "$BUSY_RE" "$chrome" >/dev/null; then
        queue_model=$(printf '%s\n' "$queue_line" |
            sed -E 's/[[:space:]]+(is busy|is rate-limited).*$//')
        queue_position=$(printf '%s\n' "$queue_line" |
            grep -oE '#[0-9]+' | head -n 1 | tr -d '#')
        queue_eta_s=$(printf '%s\n' "$queue_line" |
            grep -oE 'about [0-9]+s' | head -n 1 | grep -oE '[0-9]+' | head -n 1)
        footer_model=$(model_footer "$pane")
        if [ -z "$footer_model" ] ||
            queue_names_agree "$footer_model" "$queue_model"; then
            PANE_STATE=queueing
            PANE_RULE=capacity-queue
            PANE_MATCHED=$queue_line
            PANE_CHECKS+=$'\n'"queue_model=$queue_model"
            [ -z "$queue_position" ] ||
                PANE_CHECKS+=$'\n'"queue_position=$queue_position"
            [ -z "$queue_eta_s" ] ||
                PANE_CHECKS+=$'\n'"queue_eta_s=$queue_eta_s"
            return 0
        fi
        PANE_CHECKS+=$'\n'"check: queue-model \"$queue_model\" vs footer \"$footer_model\": no"
    fi

    matched=$(first_match "$BUSY_RE" "$chrome")
    PANE_CHECKS+=$'\n'"check: busy-marker pattern=\"$BUSY_RE\": $([ -n "$matched" ] && printf yes || printf no)"
    if [ -n "$matched" ]; then
        PANE_STATE=working
        PANE_RULE=busy-marker
        PANE_MATCHED=$matched
        return 0
    fi

    # A released session draws its overlay above a composer that may also look
    # like a resting prompt, so the overlay is named before the prompt rule.
    # This is not a refusal: the session is gone for now, but one Enter can
    # start it again, and the retry is what watch --retry-released exists for.
    matched=$(first_match "$RELEASED_OVERLAY_RE" "$chrome")
    PANE_CHECKS+=$'\n'"check: released-overlay pattern=\"$RELEASED_OVERLAY_RE\": $([ -n "$matched" ] && printf yes || printf no)"
    if [ -n "$matched" ]; then
        PANE_STATE=released
        # The chooser is checked over the whole window, not just the matched
        # line: the released-model frame draws the retry sentence first and the
        # chooser below it, and a message cannot be admitted while the chooser
        # is open (#258).
        if [ -n "$(first_match "$RELEASED_CHOOSER_RE" "$chrome")" ]; then
            PANE_RULE=released-overlay
        else
            PANE_RULE=released-retry
        fi
        PANE_MATCHED=$matched
        return 0
    fi

    # The picker frame replaces the composer, so it is named before the
    # resting-prompt rule: an open picker is a state to leave (arrows navigate,
    # Enter selects, Esc cancels), not an idle session that accepts a brief
    # (#257). A busy marker still outranks it above, which is what keeps an
    # agent's prose about the picker from renaming a working turn.
    # The aid line sits above the model boxes, not in the 12-line chrome
    # window, so this one rule reads the whole captured pane. Its marker is the
    # frame's own arrow legend, which no brief or agent sentence carries.
    matched=$(first_match "$PICKER_RE" "$pane")
    PANE_CHECKS+=$'\n'"check: picker pattern=\"$PICKER_RE\": $([ -n "$matched" ] && printf yes || printf no)"
    if [ -n "$matched" ]; then
        PANE_STATE=picker
        PANE_RULE=picker
        PANE_MATCHED=$matched
        return 0
    fi

    # The envelope is checked before the resting prompt when the frame
    # carries one: a sentence no refusal row models is an answer this tool
    # cannot read, so it is `unknown` with `reason=refusal-unmodelled`, not
    # the `idle` the composer below it would claim (#491). A counted strike
    # returned above as `refused`, and the final fallback below never sees an
    # unmodelled sentence again.
    matched=$(first_match "$MODEL_REFUSAL_ENVELOPE_RE" "$pane")
    if [ -n "$matched" ] && [ -z "$(refusal_kind_in "$matched" || true)" ]; then
        PANE_CHECKS+=$'\n'"check: refusal-envelope pattern=\"$MODEL_REFUSAL_ENVELOPE_RE\": unmodelled"
        PANE_REASON=refusal-unmodelled
        PANE_MATCHED=$matched
        return 0
    fi

    # The resting prompt means no turn is running, so it outranks the
    # protected strings: the startup `Can't reach Freebuff` banner lands in the
    # same 12-line window and would otherwise pin a finished session at
    # `working` forever, which is the leak this tool exists to prevent.
    matched=$(first_match 'Enter a coding task' "$chrome")
    PANE_CHECKS+=$'\n'"check: resting-prompt pattern=\"Enter a coding task\": $([ -n "$matched" ] && printf yes || printf no)"
    if [ -n "$matched" ]; then
        PANE_STATE=idle
        PANE_RULE=resting-prompt
        PANE_MATCHED=$matched
        return 0
    fi

    matched=$(first_match "$PROTECTED_RE" "$chrome")
    PANE_CHECKS+=$'\n'"check: protected-window pattern=\"$PROTECTED_RE\": $([ -n "$matched" ] && printf yes || printf no)"
    if [ -n "$matched" ]; then
        PANE_STATE=working
        PANE_RULE=protected-window
        PANE_MATCHED=$matched
        return 0
    fi

    # Nothing claimed the pane, and the envelope line is one the refusal table
    # models (an unmodelled one returned above, before the resting prompt), so
    # this is a frame no rule reads.
    PANE_REASON=no-rule-matched
    PANE_MATCHED=''
}

freebuff_config_dir() {
    # freebuff_config_dir -> the client's config root. FREEBUFF_CONFIG_DIR
    # wins, as it does in the client; otherwise the client's own default.
    printf '%s' "${FREEBUFF_CONFIG_DIR:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/manicode}"
}

turn_log_path() {
    # turn_log_path NAME -> the newest chat's log.jsonl, or nothing. The
    # client names the project directory basename(cwd), so the worktree name
    # is the project name; worktree names here are unique, which is what keeps
    # two checkouts from sharing one project directory. The newest chat is the
    # one whose run-state.json or chat-messages.json was written last, because
    # the client rewrites those at every message boundary.
    local name="$1" chats newest
    chats="$(freebuff_config_dir)/projects/$(basename -- "$ROOT/.worktrees/$name")/chats"
    [ -d "$chats" ] || return 0
    newest=$(ls -1t "$chats"/*/run-state.json "$chats"/*/chat-messages.json \
        2>/dev/null | head -n 1 || true)
    if [ -n "$newest" ]; then
        newest=$(dirname -- "$newest")
    else
        newest=$(ls -1dt "$chats"/*/ 2>/dev/null | head -n 1 || true)
        newest=${newest%/}
    fi
    [ -n "$newest" ] || return 0
    [ -f "$newest/log.jsonl" ] || return 0
    printf '%s' "$newest/log.jsonl"
}

turn_log_read() {
    # turn_log_read LOG -> tab-separated "start end outcome startline endline".
    # A turn starts at `Sending message with sdk run config` and ends at
    # `Main prompt finished`, whose data.outputType is the outcome. Only a
    # complete JSON line counts, so a half-written final line is ignored and
    # picked up on the next read instead of being guessed at.
    awk '
        /\}[[:space:]]*$/ && index($0, "Main prompt finished") {
            end = NR; endline = $0
            outcome = $0
            sub(/.*"outputType"[[:space:]]*:[[:space:]]*"/, "", outcome)
            if (outcome != $0) { sub(/".*/, "", outcome) } else { outcome = "" }
        }
        /\}[[:space:]]*$/ && index($0, "Sending message with sdk run config") {
            start = NR; startline = $0
        }
        END {
            printf "%d\t%d\t%s\t%s\t%s\n", start + 0, end + 0, outcome, startline, endline
        }
    ' "$1" 2>/dev/null || true
}

turn_log_evidence() {
    # turn_log_evidence NAME [CHECKS] -> the evidence block from the turn log.
    # `turn_state` is the start/end pair's verdict and `turn_outcome` the end's
    # outputType. `state` maps a finished turn to `idle`, because the pane
    # would rest at its prompt; `done` stays the result file's word, so the
    # log cannot claim a run succeeded. A missing chat directory is
    # `unknown`/`no-turn-log`, never an error.
    local name="$1" checks="${2:-}"
    local chats log parsed start end outcome startline endline
    local state rule matched mapped log_checks
    chats="$(freebuff_config_dir)/projects/$(basename -- "$ROOT/.worktrees/$name")/chats"
    log=$(turn_log_path "$name")
    if [ -z "$log" ]; then
        log_checks="check: turn-log ($chats): no"
        [ -z "$checks" ] || log_checks="$checks"$'\n'"$log_checks"
        printf 'state=unknown\nsource=log\nrule=no-turn-log\nmatched=\nturn_state=unknown\nturn_outcome=\nturn_log=no\nwindow_lines=0\nwindow_sha256=\nstable_scans=0\n%s\npane_begin\npane_end\n' \
            "$log_checks"
        return 0
    fi
    parsed=$(turn_log_read "$log")
    IFS=$'\t' read -r start end outcome startline endline <<<"$parsed" || true
    is_num "$start" || start=0
    is_num "$end" || end=0
    if [ "$start" -eq 0 ] && [ "$end" -eq 0 ]; then
        state=unknown
        rule=no-turn-events
        matched=''
    elif [ "$start" -gt "$end" ]; then
        state=working
        rule=turn-started
        matched=$startline
        outcome=''
    elif [ "$outcome" = error ]; then
        state=failed
        rule=turn-failed
        matched=$endline
    else
        state=finished
        rule=turn-finished
        matched=$endline
    fi
    mapped=$state
    [ "$state" != finished ] || mapped=idle
    log_checks="check: turn-log ($log): yes"
    log_checks+=$'\n'"check: turn-start (line $start): $([ "$start" -gt 0 ] && printf yes || printf no)"
    log_checks+=$'\n'"check: turn-end (line $end): $([ "$end" -gt 0 ] && printf yes || printf no)"
    [ -z "$checks" ] || log_checks="$checks"$'\n'"$log_checks"
    printf 'state=%s\nsource=log\nrule=%s\nmatched=%s\nturn_state=%s\nturn_outcome=%s\nturn_log=yes\nwindow_lines=0\nwindow_sha256=\nstable_scans=0\n%s\npane_begin\npane_end\n' \
        "$mapped" "$rule" "${matched:0:200}" "$state" "$outcome" "$log_checks"
}

turn_log_cursor() {
    # turn_log_cursor NAME -> the per-worktree cursor for the turn log. It
    # lives inside .worktrees/, which is ignored and removed with the run
    # evidence, so it is never committed and never outlives its worktree.
    printf '%s' "$ROOT/.worktrees/$1/.turn-log-cursor"
}

turn_log_poll() {
    # turn_log_poll NAME -> one turn-end event since the saved cursor, as
    # key=value lines, and advances that cursor. A turn is a complete
    # `Sending message with sdk run config` line followed by a complete
    # `Main prompt finished` line; outputType picks finished (lastMessage) or
    # failed (error), so the two outcomes stay distinct (#74).
    #
    # The first poll of a log arms the cursor at its current end instead of
    # replaying turns already on disk, so a watcher started mid-session does
    # not report history as news. Only complete lines are read: a half-written
    # final line stays in the file and is picked up once the writer finishes
    # it. There is no chat directory or no log.jsonl -> event=none with
    # reason=no-turn-log and exit 2, never a stack trace and never a hang.
    local name="$1" wt chats log cursor saved_log saved_offset size offset=0
    local ends_nl=1 line i start_idx=-1 end_idx=-1 outcome='' state=''
    local advance=0
    local -a raw=()
    local LC_ALL=C
    wt="$ROOT/.worktrees/$name"
    chats="$(freebuff_config_dir)/projects/$(basename -- "$wt")/chats"
    log=$(turn_log_path "$name")
    if [ -z "$log" ]; then
        printf 'event=none\nreason=no-turn-log\nchats=%s\n' "$chats"
        return 2
    fi
    cursor=$(turn_log_cursor "$name")
    size=$(wc -c <"$log" 2>/dev/null | tr -d ' ' || true)
    is_num "$size" || size=0

    if [ -f "$cursor" ]; then
        saved_log=$(sed -n 's/^log=//p' "$cursor" | tail -n 1)
        saved_offset=$(sed -n 's/^offset=//p' "$cursor" | tail -n 1)
        # A cursor from another chat directory, or one older than the file,
        # says nothing about this log: arm again rather than guess.
        if [ "$saved_log" = "$log" ] && is_num "$saved_offset" &&
            [ "$saved_offset" -le "$size" ]; then
            offset=$saved_offset
        else
            offset=-1
        fi
    else
        offset=-1
    fi
    if [ "$offset" -lt 0 ]; then
        printf 'log=%s\noffset=%s\n' "$log" "$size" >"$cursor"
        printf 'event=none\nreason=armed\nlog=%s\noffset=%s\n' "$log" "$size"
        return 0
    fi

    if [ "$size" -gt "$offset" ]; then
        # wc -l on the last byte says whether the writer finished the line.
        [ "$(tail -c 1 "$log" | wc -l)" -eq 1 ] || ends_nl=0
        # `read` stops before a final line the writer has not terminated, so
        # a half-written record never enters raw at all.
        while IFS= read -r line; do
            raw+=("$line")
        done < <(tail -c +"$((offset + 1))" "$log" 2>/dev/null)
    fi

    for i in "${!raw[@]}"; do
        line=${raw[$i]}
        if [ "$start_idx" -lt 0 ]; then
            case "$line" in
                *"Sending message with sdk run config"*)
                    if [[ $line == *'}' ]]; then
                        start_idx=$i
                    fi
                    ;;
            esac
            continue
        fi
        case "$line" in
            *"Main prompt finished"*)
                [[ $line == *'}' ]] || continue
                end_idx=$i
                if [[ $line =~ \"outputType\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
                    outcome=${BASH_REMATCH[1]}
                fi
                break
                ;;
        esac
    done

    # Consume through the end of the fired turn. An unfinished turn keeps its
    # start line for the next poll; lines before any start are noise to drop.
    if [ "$end_idx" -ge 0 ]; then
        for ((i = 0; i <= end_idx; i++)); do
            advance=$((advance + ${#raw[$i]} + 1))
        done
    elif [ "$start_idx" -gt 0 ]; then
        for ((i = 0; i < start_idx; i++)); do
            advance=$((advance + ${#raw[$i]} + 1))
        done
    elif [ "$start_idx" -lt 0 ]; then
        for ((i = 0; i < ${#raw[@]}; i++)); do
            advance=$((advance + ${#raw[$i]} + 1))
        done
    fi
    if [ "$advance" -gt 0 ]; then
        printf 'log=%s\noffset=%s\n' "$log" "$((offset + advance))" >"$cursor"
    fi

    if [ "$end_idx" -ge 0 ]; then
        case "$outcome" in
            error) state=failed ;;
            lastMessage) state=finished ;;
            *) state=unknown ;;
        esac
        printf 'event=turn-end\nturn_state=%s\nturn_outcome=%s\nlog=%s\n' \
            "$state" "$outcome" "$log"
        return 0
    fi
    if [ "$start_idx" -ge 0 ]; then
        printf 'event=none\nreason=turn-running\nlog=%s\n' "$log"
        return 0
    fi
    if [ "$ends_nl" = 0 ]; then
        printf 'event=none\nreason=partial-line\nlog=%s\n' "$log"
        return 0
    fi
    printf 'event=none\nreason=no-new-turn\nlog=%s\n' "$log"
    return 0
}

concord_events_file() {
    # concord_events_file WORKTREE -> the event log the work-state tools
    # append to, beside the export status reads
    printf '%s/%s' "$1" "$CONCORD_EVENTS"
}

concord_field() {
    # concord_field LINE KEY -> the string value of KEY in one event line,
    # empty when the line has none. An event is one flat object per line with
    # no nesting, so a quote-delimited match is the whole grammar; a null or
    # absent key reads empty rather than `null`.
    local line=${1-} key=${2-}
    printf '%s' "$line" |
        sed -nE "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"([^\"]*)\".*/\\1/p" |
        head -n 1
}

concord_event_cursor() {
    # concord_event_cursor NAME -> the per-worktree cursor for the event log,
    # inside .worktrees/ beside the turn log's cursor, so it is ignored, never
    # committed and removed with the run evidence.
    printf '%s' "$ROOT/.worktrees/$1/.concord-event-cursor"
}

turn_concord_poll() {
    # turn_concord_poll NAME -> one turn-end event since the saved cursor, as
    # key=value lines, and advances that cursor.
    #
    # Concord appends one flat JSON object per line. `concord work finish` (the
    # finish_work tool) writes a `handoff` line whose `detail` is the outcome,
    # then one follow-up line for the same call (`review_ready` or
    # `close_task`); `start_work` writes `claim_work`, and an update writes none
    # of the three. The handoff line is the turn end and the follow-up is not,
    # so a finished task fires once even before the cursor moves. The capture
    # this rule was written from is testdata/concord/events.jsonl.
    #
    # Exit 0 when a turn ended, 1 when none did (the reason names why), and 2
    # when there is no event log at all, so a caller can fall back to the
    # client log. The first call arms the cursor at the end of the existing
    # file, so history is not replayed as news; a cursor past the end means the
    # file was truncated or rotated, which arms again rather than guessing.
    local name=$1 wt file cursor size offset saved_file saved_offset
    local ends_nl=1 advance=0 idx=-1 i line reason=no-new-turn
    local task='' detail='' created=''
    local -a raw=()
    local LC_ALL=C
    wt="$ROOT/.worktrees/$name"
    file=$(concord_events_file "$wt")
    if [ ! -f "$file" ]; then
        printf 'event=none\nsource=concord\nreason=no-concord-events\nconcord=%s\n' \
            "$file"
        return 2
    fi
    cursor=$(concord_event_cursor "$name")
    size=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
    is_num "$size" || size=0
    offset=-1
    if [ -f "$cursor" ]; then
        saved_file=$(sed -n 's/^concord=//p' "$cursor" | tail -n 1)
        saved_offset=$(sed -n 's/^offset=//p' "$cursor" | tail -n 1)
        if [ "$saved_file" = "$file" ] && is_num "$saved_offset" &&
            [ "$saved_offset" -le "$size" ]; then
            offset=$saved_offset
        fi
    fi
    if [ "$offset" -lt 0 ]; then
        printf 'concord=%s\noffset=%s\n' "$file" "$size" >"$cursor"
        printf 'event=none\nsource=concord\nreason=armed\nconcord=%s\noffset=%s\n' \
            "$file" "$size"
        return 1
    fi
    if [ "$size" -gt "$offset" ]; then
        # wc -l on the last byte says whether the writer finished the line;
        # `read` stops before a final line it has not terminated, so a
        # half-written record never enters raw at all.
        [ "$(tail -c 1 "$file" | wc -l)" -eq 1 ] || ends_nl=0
        while IFS= read -r line; do
            raw+=("$line")
        done < <(tail -c +"$((offset + 1))" "$file" 2>/dev/null)
    fi
    for i in "${!raw[@]}"; do
        [ "$idx" -lt 0 ] || break
        line=${raw[$i]}
        case "$line" in
            *'"tool":"handoff"'*|*'"tool": "handoff"'*) ;;
            *) continue ;;
        esac
        case "$line" in
            *'"status":"success"'*|*'"status": "success"'*) ;;
            *) continue ;;
        esac
        idx=$i
        task=$(concord_field "$line" task_id)
        detail=$(concord_field "$line" detail)
        created=$(concord_field "$line" created_at)
    done
    # Consume through the fired line; when nothing fired, drop the lines read
    # rather than re-reading them as news on the next poll.
    if [ "$idx" -ge 0 ]; then
        for ((i = 0; i <= idx; i++)); do
            advance=$((advance + ${#raw[$i]} + 1))
        done
    else
        for ((i = 0; i < ${#raw[@]}; i++)); do
            advance=$((advance + ${#raw[$i]} + 1))
        done
    fi
    if [ "$advance" -gt 0 ]; then
        printf 'concord=%s\noffset=%s\n' "$file" "$((offset + advance))" \
            >"$cursor"
    fi
    if [ "$idx" -ge 0 ]; then
        printf 'event=turn-end\nsource=concord\nturn_state=finished\nturn_outcome=%s\nturn_task=%s\nturn_at=%s\nconcord=%s\n' \
            "${detail:-handoff}" "${task:--}" "${created:--}" "$file"
        return 0
    fi
    if [ "$ends_nl" = 0 ]; then
        reason=partial-line
    else
        reason=no-new-turn
    fi
    printf 'event=none\nsource=concord\nreason=%s\nconcord=%s\n' \
        "$reason" "$file"
    return 1
}

concord_file() {
    # concord_file WORKTREE -> the generated work-state export
    printf '%s/%s' "$1" "$CONCORD_FILE"
}

concord_validate() {
    # concord_validate FILE -> 0 when FILE has the export's outer shape.
    # The tool ships no JSON parser, so this is the strongest check that needs
    # no runtime: a brace-delimited object with a tasks array. A file that
    # fails it is corrupt, never "no tasks", so the caller can name the fault.
    local file=$1 first last
    [ -f "$file" ] && [ -s "$file" ] || return 1
    first=$(grep -m1 -v '^[[:space:]]*$' "$file" 2>/dev/null |
        sed -E 's/^[[:space:]]+//' || true)
    [ "${first:0:1}" = '{' ] || return 1
    last=$(grep -v '^[[:space:]]*$' "$file" 2>/dev/null | tail -n 1 |
        sed -E 's/[[:space:]]+$//' || true)
    [ "${last: -1}" = '}' ] || return 1
    grep -qE '"tasks"[[:space:]]*:[[:space:]]*\[' "$file" || return 1
    return 0
}

concord_task_record() {
    # concord_task_record FILE BRANCH -> status, task_id, branch and
    # updated_at of the task this worktree owns, tab-separated. Concord's
    # workspace is shared by the main checkout and every linked worktree, so
    # the worktree's branch selects its task; with no match a lone task is
    # unambiguous, several are not, and `no-task` lets auto fall back.
    local file=$1 branch=$2
    awk -v branch="$branch" '
        function value(line, key,    pat, v) {
            pat = "\"" key "\"[[:space:]]*:[[:space:]]*\""
            if (!match(line, pat)) return ""
            v = substr(line, RSTART + RLENGTH)
            sub(/".*/, "", v)
            return v
        }
        function number(line, key,    pat, v) {
            pat = "\"" key "\"[[:space:]]*:[[:space:]]*"
            if (!match(line, pat)) return 0
            v = substr(line, RSTART + RLENGTH)
            sub(/[^0-9].*/, "", v)
            return v + 0
        }
        /"tasks"[[:space:]]*:[[:space:]]*\[/ { in_tasks = 1; next }
        in_tasks && /^[[:space:]]*\][[:space:]]*,?[[:space:]]*$/ {
            in_tasks = 0; next
        }
        in_tasks && !in_rec && /^[[:space:]]*\{[[:space:]]*$/ {
            in_rec = 1; status = ""; id = ""; br = ""; updated = ""; version = 0
            next
        }
        in_tasks && in_rec && /^[[:space:]]*\},?[[:space:]]*$/ {
            n++
            t_status[n] = status; t_id[n] = id; t_branch[n] = br
            t_updated[n] = updated; t_version[n] = version
            in_rec = 0
            next
        }
        in_tasks && in_rec {
            key = $0
            sub(/^[[:space:]]*"/, "", key)
            sub(/".*/, "", key)
            if (key == "status") status = value($0, "status")
            else if (key == "task_id") id = value($0, "task_id")
            else if (key == "branch") br = value($0, "branch")
            else if (key == "updated_at") updated = value($0, "updated_at")
            else if (key == "version") version = number($0, "version")
        }
        END {
            best = 0
            for (i = 1; i <= n; i++) {
                if (branch != "" && t_branch[i] == branch) {
                    if (best == 0 || t_updated[i] > t_updated[best] ||
                        (t_updated[i] == t_updated[best] &&
                         t_version[i] > t_version[best])) best = i
                }
            }
            if (best == 0 && n == 1) best = 1
            if (best == 0) {
                printf "no-task\t\t\t\n"
                exit
            }
            printf "%s\t%s\t%s\t%s\n", \
                t_status[best], t_id[best], t_branch[best], t_updated[best]
        }
    ' "$file" 2>/dev/null || true
}

concord_map_state() {
    # concord_map_state STATUS -> session_state, or `unknown` for a status
    # that is not a run signal. The map uses only what an agent reported to
    # Concord: active/assigned/handoff_offered are a turn in flight, blocked
    # is a blocker, and review_ready/handed_off/complete/closed are a finished
    # run. Concord has no failed or refused status, so those stay the result
    # file's and the refusal file's words, never an inference from this file.
    case "${1:-}" in
        active|assigned|handoff_offered) printf 'working' ;;
        blocked) printf 'blocked' ;;
        review_ready|handed_off|complete|closed) printf 'done' ;;
        *) printf 'unknown' ;;
    esac
}

concord_evidence() {
    # concord_evidence NAME [CHECKS] -> the evidence block from the Concord
    # export. `concord_status` is the raw status an agent reported and
    # `concord_reason` says why there is no verdict (missing, corrupt,
    # no-task, unknown-status) or `task` when there is. A missing or corrupt
    # file is `unknown`/concord-missing|concord-corrupt, never a guessed
    # `working`, so auto can name the fallback instead of failing silently.
    local name="$1" checks="${2:-}"
    local wt="$ROOT/.worktrees/$name" file branch record
    local status task tbranch updated state rule matched reason concord_checks
    file=$(concord_file "$wt")
    branch=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    concord_checks=""

    if [ ! -e "$file" ]; then
        state=unknown; rule=concord-missing; matched=''; reason=missing
        concord_checks="check: concord ($file): no"
    elif ! concord_validate "$file"; then
        state=unknown; rule=concord-corrupt; matched=''; reason=corrupt
        concord_checks="check: concord ($file): corrupt"
    else
        concord_checks="check: concord ($file): yes"
        record=$(concord_task_record "$file" "$branch")
        IFS=$'\t' read -r status task tbranch updated <<<"$record" || true
        if [ -z "$status" ] || [ "$status" = no-task ]; then
            state=unknown; rule=concord-no-task; matched=''; reason=no-task
            concord_checks+=$'\n'"check: concord-task (branch ${branch:-?}): no"
        else
            concord_checks+=$'\n'"check: concord-task ($task): status=$status branch=${tbranch:--}"
            state=$(concord_map_state "$status")
            if [ "$state" = unknown ]; then
                rule=concord-unknown-status
                reason=unknown-status
                matched="task $task status=$status"
            else
                rule=concord-task
                reason=task
                matched="task $task status=$status branch=${tbranch:--}"
            fi
        fi
    fi
    [ -z "$checks" ] || concord_checks="$checks"$'\n'"$concord_checks"
    printf 'state=%s\nsource=concord\nrule=%s\nmatched=%s\nconcord_status=%s\nconcord_task=%s\nconcord_reason=%s\nwindow_lines=0\nwindow_sha256=\nstable_scans=0\n%s\n' \
        "$state" "$rule" "${matched:0:200}" "${status:-}" "${task:-}" \
        "$reason" "$concord_checks"
}

# The classifier's window, shared by emit_evidence and the status view.
EV_PANE=''
EV_LINES=0
EV_SHA=''

emit_evidence() {
    # emit_evidence STATE RULE MATCHED SCANS CHECKS [SOURCE] [REASON] -> the
    # evidence block. The first line is `state=...` because session_state reads
    # only that; everything after it is what --explain shows line by line.
    # `source` names what produced the verdict (pane, log, result-file or
    # refusal) and is additive: the keys that were already there keep their
    # meaning. `reason` is set only for `unknown`, where it says which unknown
    # this is (`no-rule-matched`, or the refusal sentence shape nobody models);
    # no other state gained a field, so no caller's word changed (#482).
    local state="$1" rule="$2" matched="$3" scans="$4" checks="$5" \
        source="${6:-pane}" reason="${7-}"
    printf 'state=%s\nsource=%s\nrule=%s\nmatched=%s\n' \
        "$state" "$source" "$rule" "${matched:0:200}"
    [ -z "$reason" ] || printf 'reason=%s\n' "$reason"
    printf 'window_lines=%s\nwindow_sha256=%s\nstable_scans=%s\n' \
        "$EV_LINES" "$EV_SHA" "$scans"
    [ -z "$checks" ] || printf '%s\n' "$checks"
    printf 'pane_begin\n%s\npane_end\n' "$EV_PANE"
}

classify_state() {
    # classify_state NAME [WINDOW] [SOURCE] -> evidence block; line one is
    # `state=done|refused|working|queueing|released|idle|unknown|missing`. SOURCE is
    # pane (the default), log, concord or auto. Read-only: captures and reads files
    # only, never sends, stops or writes. A first pane scan that no rule claims
    # is captured again after a pause, and only the same normalised window
    # twice becomes `unknown`.
    local name="$1" window="${2:-$REFUSAL_WINDOW}" source="${3:-pane}"
    local session="fb-$name" wt="$ROOT/.worktrees/$name" tmux
    local sentence result pane chrome norm norm2 base_checks checks
    local has_session=0 logblock logstate
    local cblock cstate creason pane_block pane_state
    tmux=$(tmux_bin 2>/dev/null || true)

    EV_PANE=''
    EV_LINES=0
    EV_SHA=''

    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        has_session=1
        checks="check: session (fb-$name): yes"
    else
        checks="check: session (fb-$name): no"
    fi

    # Only the pane needs a live session. The turn log and the Concord export
    # are files, so they still answer after the TUI is gone; auto decides
    # after reading them.
    if [ "$source" = pane ] && [ "$has_session" = 0 ]; then
        emit_evidence missing no-session '' 0 "$checks"
        return 0
    fi

    # A refusal recorded by start outranks every source: the turn ends, the
    # sentence scrolls away and the prompt comes back, but the account is
    # still penalised. stop removes the file.
    sentence=$(refusal_recorded "$wt")
    checks+=$'\n'"check: recorded-refusal ($REFUSAL_FILE): $([ -n "$sentence" ] && printf yes || printf no)"
    if [ -n "$sentence" ]; then
        emit_evidence refused recorded-refusal "$sentence" 0 "$checks" refusal
        return 0
    fi
    base_checks=$checks

    result=$(result_state "$wt")
    base_checks+=$'\n'"check: result-file ($RESULT_FILE): ${result:-no}"
    case "$result" in
        done|blocked|failed)
            # The result file names the outcome and stays the authority, so a
            # blocked or failed run must not be reported as done: a wait
            # contract built on `done` would otherwise call failure success.
            emit_evidence "$result" result-file "$result" 0 "$base_checks" result-file
            return 0
            ;;
    esac

    if [ "$source" = log ]; then
        turn_log_evidence "$name" "$base_checks"
        return 0
    fi

    # auto prefers what the client recorded: the turn log first, then the
    # Concord export, and the pane only when neither has a verdict.
    if [ "$source" = auto ]; then
        logblock=$(turn_log_evidence "$name" "$base_checks")
        logstate=$(evidence_field "$logblock" turn_state)
        if [ -n "$logstate" ] && [ "$logstate" != unknown ]; then
            printf '%s\n' "$logblock"
            return 0
        fi
        base_checks+=$'\n'"check: log-verdict: ${logstate:-unknown}"
    fi

    if [ "$source" = concord ] || [ "$source" = auto ]; then
        cblock=$(concord_evidence "$name" "$base_checks")
        cstate=$(evidence_field "$cblock" state)
        creason=$(evidence_field "$cblock" concord_reason)
        if [ "$source" = concord ] || [ "$cstate" != unknown ]; then
            # Concord answered. When a pane is also present and disagrees,
            # name the loser so the disagreement is visible instead of silent;
            # the pane never outranks an explicit --source concord, it is only
            # reported.
            if [ "$has_session" = 1 ]; then
                pane_block=$(classify_state "$name" "$window" pane)
                pane_state=$(evidence_field "$pane_block" state)
                if [ "$pane_state" != "$cstate" ]; then
                    cblock+=$'\n'"loser=pane"$'\n'"loser_state=$pane_state"
                fi
            fi
            printf '%s\n' "$cblock"
            return 0
        fi
        # Neither file has a verdict: fall back to the pane, naming each
        # reason (missing, corrupt, no-task or unknown-status) so the fallback
        # is evidence rather than an accidental `unknown`.
        base_checks+=$'\n'"check: concord-verdict: ${creason:-unknown}"
        if [ "$has_session" = 0 ]; then
            emit_evidence missing no-session '' 0 "$base_checks"
            return 0
        fi
    fi

    EV_PANE=$("$tmux" capture-pane -p -t "$session" -S "-$window" 2>/dev/null || true)
    EV_LINES=$(printf '%s' "$EV_PANE" | awk 'END { print NR }')
    chrome=$(printf '%s\n' "$EV_PANE" | tail -n 12)
    classify_chrome "$EV_PANE" "$chrome"
    if [ -n "$PANE_STATE" ]; then
        EV_SHA=$(printf '%s\n' "$EV_PANE" | normalise_window | sha256_hex)
        emit_evidence "$PANE_STATE" "$PANE_RULE" "$PANE_MATCHED" 1 \
            "$base_checks"$'\n'"$PANE_CHECKS"
        return 0
    fi

    # Nothing claimed the first scan. A boot frame or a mid-repaint must not
    # raise `unknown`: capture again, and let a pane that settled into a known
    # state be classified by that state.
    norm=$(printf '%s\n' "$EV_PANE" | normalise_window)
    sleep "$UNKNOWN_RESCAN_DELAY"
    EV_PANE=$("$tmux" capture-pane -p -t "$session" -S "-$window" 2>/dev/null || true)
    EV_LINES=$(printf '%s' "$EV_PANE" | awk 'END { print NR }')
    chrome=$(printf '%s\n' "$EV_PANE" | tail -n 12)
    norm2=$(printf '%s\n' "$EV_PANE" | normalise_window)
    EV_SHA=$(printf '%s\n' "$norm2" | sha256_hex)
    classify_chrome "$EV_PANE" "$chrome"
    checks="$base_checks"$'\n'"$PANE_CHECKS"$'\n'"check: stable-window: $([ "$norm" = "$norm2" ] && printf yes || printf no)"
    if [ -n "$PANE_STATE" ]; then
        emit_evidence "$PANE_STATE" "$PANE_RULE" "$PANE_MATCHED" 2 "$checks"
    elif [ "$norm" = "$norm2" ]; then
        emit_evidence unknown no-rule-matched "$PANE_MATCHED" 2 "$checks" \
            "" "${PANE_REASON:-no-rule-matched}"
    else
        # Changing but unrecognised: not enough evidence to call it unknown.
        # Keep the old safe failure mode for this scan and look again next poll.
        emit_evidence working unstable-window '' 2 "$checks"
    fi
}

session_state() {
    # session_state NAME [SOURCE] -> done|blocked|failed|refused|working|queueing|released|
    # idle|unknown|missing. SOURCE defaults to pane, so every existing caller keeps
    # its meaning; sessions passes its own --source through. The words are the
    # model's table (src/15-model.sh): a state it does not name reads `unknown`
    # rather than reaching a caller as a word no one defined (#482).
    local block first
    block=$(classify_state "$1" "$REFUSAL_WINDOW" "${2:-pane}")
    first=${block%%$'\n'*}
    model_state_word "${first#state=}"
}

transition_ledger_file() {
    # transition_ledger_file -> the append-only transition ledger (#261) in
    # the repository root. The queue policy (#269) appends one line per model
    # switch to it and reads the same lines back to keep one budget per
    # session, instead of keeping a second log or a counter of its own.
    printf '%s/%s' "$ROOT" "$STATE_TRANSITIONS"
}

transition_day() {
    # transition_day -> today's UTC date, the scope of both the transition
    # ledger's switch count and the remembered queue set.
    date -u '+%Y-%m-%d'
}

transition_append() {
    # transition_append NAME SESSION FROM TO EVIDENCE MODEL POSITION ATTEMPT \
    #                   ACTION -> one ledger line, built whole before the
    # append so a short write interleaves whole lines. Rotation renames first,
    # like the monitor's ledger: a concurrent writer's open fd follows the file
    # it opened, so its line lands in one file and never across both.
    local name=${1-} session=${2-} from=${3-} to=${4-} evidence=${5-}
    local model=${6-} position=${7-} attempt=${8:-0} action=${9-}
    local file line size
    file=$(transition_ledger_file)
    line=$(printf '{"ts":%s,"at":%s,"name":%s,"session":%s,"from":%s,"to":%s,"evidence":%s,"model":%s,"position":%s,"attempt":%s,"action":%s}' \
        "$(date +%s)" "$(json_str "$(date -u '+%Y-%m-%dT%H:%M:%SZ')")" \
        "$(json_str "$name")" "$(json_str "$session")" \
        "$(json_str "$from")" "$(json_str "$to")" \
        "$(json_str "$evidence")" "$(json_str "$model")" \
        "$(json_str "$position")" "$attempt" "$(json_str "$action")")
    mkdir -p "$(dirname -- "$file")" 2>/dev/null || true
    if [ -f "$file" ]; then
        size=$(wc -c <"$file" 2>/dev/null | tr -d ' ' || true)
        is_num "$size" || size=0
        if [ "$size" -ge "$TRANSITION_LEDGER_MAX" ]; then
            mv -f "$file" "$file.1" 2>/dev/null || true
        fi
    fi
    (umask 077; printf '%s\n' "$line" >>"$file") 2>/dev/null || return 1
    chmod 600 "$file" 2>/dev/null || true
    return 0
}

transition_count() {
    # transition_count NAME TO -> today's ledger entries for that name and
    # transition, the number of switches a caller has already spent. Only
    # today counts, so a name reused next week starts with a fresh budget.
    local file day
    file=$(transition_ledger_file)
    day=$(transition_day)
    [ -f "$file" ] || {
        printf '0'
        return 0
    }
    awk -v name="\"name\":\"${1-}\"" -v to="\"to\":\"${2-}\"" \
        -v day="\"at\":\"$day" '
        index($0, name) && index($0, to) && index($0, day) { n++ }
        END { printf "%d", n + 0 }' "$file" 2>/dev/null || printf '0'
}

# Set by transition_summary: what the ledger says the session's last state was,
# when that run began (its ISO stamp and the same moment as an epoch, so a
# caller can date the age of the run without parsing the stamp), how many
# times it entered that state, and the evidence behind the last entry. Empty
# when the session has no state transition yet.
TRANSITION_LAST=''
TRANSITION_SINCE=''
TRANSITION_SINCE_TS=''
TRANSITION_ATTEMPTS=''
TRANSITION_EVIDENCE=''

transition_summary() {
    # transition_summary NAME -> read a session's state history back from the
    # ledger, in one pass so a concurrent append is never half-read. A line to
    # `model-switch` is the queue policy's transition, not a session state, so
    # it is skipped here: the state phrase must name what the pane is doing,
    # not a key the actor pressed.
    local name=${1-} file out
    TRANSITION_LAST=''
    TRANSITION_SINCE=''
    TRANSITION_SINCE_TS=''
    TRANSITION_ATTEMPTS=''
    TRANSITION_EVIDENCE=''
    file=$(transition_ledger_file)
    [ -f "$file" ] || return 0
    out=$(awk -v name="$name" '
        function str(line, key,    pat, at, v, q) {
            pat = "\"" key "\":\""
            at = index(line, pat)
            if (!at) return ""
            v = substr(line, at + length(pat))
            q = index(v, "\"")
            if (q) v = substr(v, 1, q - 1)
            return v
        }
        function num(line, key,    pat, at, v) {
            pat = "\"" key "\":"
            at = index(line, pat)
            if (!at) return 0
            v = substr(line, at + length(pat))
            if (!match(v, /^[0-9]+/)) return 0
            return substr(v, 1, RLENGTH) + 0
        }
        {
            if (str($0, "name") != name) next
            to = str($0, "to")
            if (to == "" || to == "model-switch") next
            n++
            state[n] = to
            at[n] = str($0, "at")
            ts[n] = num($0, "ts")
            evidence[n] = str($0, "evidence")
        }
        END {
            if (n == 0) exit
            last = state[n]
            since = at[n]
            since_ts = ts[n]
            for (i = n - 1; i >= 1; i--) {
                if (state[i] != last) break
                since = at[i]
                since_ts = ts[i]
            }
            count = 0
            for (i = 1; i <= n; i++) if (state[i] == last) count++
            printf "last=%s\nsince=%s\nsince_ts=%d\nattempts=%d\nevidence=%s\n", \
                last, since, since_ts, count, evidence[n]
        }
    ' "$file" 2>/dev/null || true)
    TRANSITION_LAST=$(printf '%s\n' "$out" | sed -n 's/^last=//p')
    TRANSITION_SINCE=$(printf '%s\n' "$out" | sed -n 's/^since=//p')
    TRANSITION_SINCE_TS=$(printf '%s\n' "$out" | sed -n 's/^since_ts=//p')
    TRANSITION_ATTEMPTS=$(printf '%s\n' "$out" | sed -n 's/^attempts=//p')
    TRANSITION_EVIDENCE=$(printf '%s\n' "$out" | sed -n 's/^evidence=//p')
}

transition_observe() {
    # transition_observe NAME SESSION STATE EVIDENCE -> append one line only
    # when the verdict differs from the ledger's last state for that session,
    # so a reader that polls every second records a transition, not a
    # heartbeat. The attempt is the number of times the session has entered
    # this state, which is what `released, 3 retries` counts (#261).
    local name=${1-} session=${2-} state=${3-} evidence=${4-} file attempt
    case "$state" in
        ''|'-'|model-switch) return 0 ;;
    esac
    transition_summary "$name"
    [ "$TRANSITION_LAST" != "$state" ] || return 0
    file=$(transition_ledger_file)
    attempt=0
    if [ -f "$file" ]; then
        attempt=$(awk -v name="$name" -v state="$state" '
            function str(line, key,    pat, at, v, q) {
                pat = "\"" key "\":\""
                at = index(line, pat)
                if (!at) return ""
                v = substr(line, at + length(pat))
                q = index(v, "\"")
                if (q) v = substr(v, 1, q - 1)
                return v
            }
            str($0, "name") == name && str($0, "to") == state { n++ }
            END { printf "%d", n + 0 }' "$file" 2>/dev/null || printf '0')
    fi
    transition_append "$name" "$session" "$TRANSITION_LAST" "$state" \
        "$evidence" '' '' "$((attempt + 1))" observe
}

transition_phrase_into() {
    # transition_phrase_into VAR STATE -> VAR gets the dashboard's short phrase
    # for that state, `released, 3 retries, since 17:31`, or nothing when the
    # ledger's last state is not the one asked for. The clock is the ledger's
    # UTC stamp, so the card needs no second pane read to say what happened.
    # Entering a state for the first time is not a retry, so that run reads
    # `released, since 17:31`: the count starts where the word does, at two.
    # It writes into the caller's variable rather than through `$(...)`, so a
    # row loop pays no fork per row (#229).
    local __dest=${1:?} state=${2-} when
    printf -v "$__dest" '%s' ''
    [ -n "$state" ] && [ "$TRANSITION_LAST" = "$state" ] || return 0
    [ -n "$TRANSITION_SINCE" ] || return 0
    when=${TRANSITION_SINCE:11:5}
    if is_num "$TRANSITION_ATTEMPTS" && [ "$TRANSITION_ATTEMPTS" -gt 1 ]; then
        printf -v "$__dest" '%s, %s retries, since %s' \
            "$state" "$TRANSITION_ATTEMPTS" "$when"
    else
        printf -v "$__dest" '%s, since %s' "$state" "$when"
    fi
}

transition_phrase() {
    # transition_phrase STATE -> the phrase
    local out
    transition_phrase_into out "${1-}"
    printf '%s' "$out"
}

transition_tail_json_into() {
    # transition_tail_json_into VAR NAME [LIMIT] [LINES] -> VAR gets the last
    # LIMIT ledger entries for a session as one JSON array, oldest first. It is
    # the same line the writer appended, read back field by field, so a caller
    # sees the transition, its evidence and the attempt without a JSON parser.
    # LINES, when passed, is the already-read tail (`sessions` keeps it in its
    # table); an empty one means the ledger has no entry for this name. The
    # fields are escaped into variables rather than through `$(json_str ...)`,
    # so a row loop pays no fork per field (#229).
    local __dest=${1:?} name=${2-} limit=${3:-3} lines='' cached=0 file='' line first=1
    local at from to evidence attempt action json='' object=''
    local at_json from_json to_json evidence_json action_json
    if [ $# -ge 4 ]; then
        lines=${4-}
        cached=1
    else
        file=$(transition_ledger_file)
    fi
    json='['
    if [ "$cached" = 0 ] && [ ! -f "$file" ]; then
        printf -v "$__dest" '%s' '[]'
        return 0
    fi
    if [ "$cached" = 0 ]; then
        lines=$(grep -F "\"name\":\"$name\"" "$file" 2>/dev/null |
            tail -n "$limit" || true)
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        monitor_field_into at "$line" at
        monitor_field_into from "$line" from
        monitor_field_into to "$line" to
        monitor_field_into evidence "$line" evidence
        monitor_field_into attempt "$line" attempt
        monitor_field_into action "$line" action
        is_num "$attempt" || attempt=0
        [ "$first" = 1 ] || json+=', '
        first=0
        json_nullable_str_into at_json "$at"
        json_str_into from_json "$from"
        json_str_into to_json "$to"
        json_nullable_str_into evidence_json "$evidence"
        json_str_into action_json "$action"
        printf -v object '{"at": %s, "from": %s, "to": %s, "evidence": %s, "attempt": %s, "action": %s}' \
            "$at_json" "$from_json" "$to_json" "$evidence_json" \
            "$attempt" "$action_json"
        json+=$object
    done <<<"$lines"
    printf -v "$__dest" '%s]' "$json"
}

transition_tail_json() {
    # transition_tail_json NAME [LIMIT] [LINES] -> the JSON array
    local out
    transition_tail_json_into out "$@"
    printf '%s' "$out"
}


session_activity() {
    # session_activity NAME -> epoch of last tmux activity; fails when unknown
    local tmux activity
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 1
    activity=$("$tmux" display-message -p -t "fb-$1" '#{session_activity}' 2>/dev/null || true)
    is_num "$activity" || return 1
    printf '%s' "$activity"
}

idle_seconds() {
    # idle_seconds NAME -> non-negative seconds since tmux activity, or empty
    local activity
    activity=$(session_activity "$1" 2>/dev/null || true)
    is_num "$activity" || return 0
    local now elapsed
    now=$(date +%s)
    elapsed=$((now - activity))
    [ "$elapsed" -ge 0 ] || elapsed=0
    printf '%s' "$elapsed"
}

