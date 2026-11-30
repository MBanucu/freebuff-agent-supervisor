# ---- status, list and sessions ----
# The three read views and the inventory helpers they share.
launch_branch() {
    # launch_branch WORKTREE -> the branch the launch recorded, or empty.
    # `.supervisor-gh` is written by start when gh sync is on; `.task.md`
    # always names the branch the worktree was created on. A worktree whose
    # HEAD is detached cannot answer from git, so this is the record that keeps
    # `HEAD` out of the inventory after a retry (#121).
    local wt="$1" file branch=''
    file="$wt/$GH_STATE_FILE"
    if [ -f "$file" ]; then
        branch=$(sed -n 's/^branch=//p' "$file" | head -n 1 || true)
    fi
    file="$wt/.task.md"
    if [ -z "$branch" ] && [ -f "$file" ]; then
        branch=$(sed -n 's/^Repo: .*Branch: `\([^`]*\)`.*$/\1/p' "$file" |
            head -n 1 || true)
    fi
    printf '%s' "$branch"
}

launch_base() {
    # launch_base WORKTREE -> the base ref .task.md records the worktree was
    # cut from (`Branch: ... (based on `x`)`), empty when the brief was custom
    # and names none. resume reads it to tell a tree that has work of its own
    # from one that never left its base (#169).
    local file="$1/.task.md" base=''
    if [ -f "$file" ]; then
        base=$(sed -n 's/^Repo: .*(based on `\([^`]*\)`).*$/\1/p' "$file" |
            head -n 1 || true)
    fi
    printf '%s' "$base"
}

launch_pr_base() {
    # launch_pr_base WORKTREE -> the PR base the brief names, so a rewrite of
    # an existing .task.md (reuse after an issue change) keeps the split
    # between the branch point and the PR base. Falls back to the branch point
    # for a brief written before that split existed.
    local file="$1/.task.md" base=''
    if [ -f "$file" ]; then
        base=$(awk '/open a PR against$/ { getline; print; exit }' "$file" 2>/dev/null |
            sed -n 's/^`\([^`]*\)`.*$/\1/p' || true)
    fi
    [ -n "$base" ] || base=$(launch_base "$1")
    printf '%s' "$base"
}

worktree_branch() {
    # worktree_branch WORKTREE -> the branch to report. The worktree's HEAD
    # wins; a detached HEAD (rev-parse answers `HEAD`) or an unreadable one
    # falls back to the launch record, so a retry does not turn the column
    # into `HEAD` while the branch is still the one the work belongs to.
    #
    # The answer is a file, not a process (#230): `.worktrees/<name>/.git`
    # names the gitdir, whose HEAD is `ref: refs/heads/<branch>` while a branch
    # is checked out. A git call per row cost 0.25s each across the table's
    # worktrees, and the table asks once per row; reading the two files costs
    # nothing. A detached HEAD leaves a raw sha in that file, which matches no
    # `ref:` prefix and so falls through to git, exactly as before.
    local branch='' gitdir='' head=''
    if [ -d "${1-}" ]; then
        if [ -f "$1/.git" ]; then
            read -r gitdir <"$1/.git" 2>/dev/null || true
            gitdir=${gitdir#gitdir: }
        elif [ -d "$1/.git" ]; then
            gitdir="$1/.git"
        fi
        if [ -n "$gitdir" ] && [ -f "$gitdir/HEAD" ]; then
            read -r head <"$gitdir/HEAD" 2>/dev/null || true
            case "$head" in
                'ref: refs/heads/'*) branch=${head#'ref: refs/heads/'} ;;
            esac
        fi
    fi
    if [ -z "$branch" ]; then
        branch=$(git -C "$1" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    fi
    case "$branch" in
        ''|HEAD) branch=$(launch_branch "$1") ;;
    esac
    printf '%s' "${branch:-?}"
}

print_explanation() {
    # print_explanation BLOCK -> the classifier's decision as `explain:` lines,
    # including every marker that was checked and the pane it looked at.
    local block="$1" line win='' in_pane=0 rule
    while IFS= read -r line; do
        case "$line" in
            state=*) ;;
            source=*) printf 'explain: source=%s\n' "${line#source=}" ;;
            turn_state=*) printf 'explain: turn_state=%s\n' "${line#turn_state=}" ;;
            turn_outcome=*)
                [ -z "${line#turn_outcome=}" ] ||
                    printf 'explain: turn_outcome=%s\n' "${line#turn_outcome=}"
                ;;
            turn_log=*) printf 'explain: turn_log=%s\n' "${line#turn_log=}" ;;

            concord_status=*)
                [ -z "${line#concord_status=}" ] ||
                    printf 'explain: concord_status=%s\n' \
                        "${line#concord_status=}"
                ;;
            concord_task=*)
                [ -z "${line#concord_task=}" ] ||
                    printf 'explain: concord_task=%s\n' \
                        "${line#concord_task=}"
                ;;
            concord_reason=*)
                case "${line#concord_reason=}" in
                    ''|task) ;;
                    *) printf 'explain: concord=%s\n' "${line#concord_reason=}" ;;
                esac
                ;;
            queue_model=*)
                [ -z "${line#queue_model=}" ] ||
                    printf 'explain: queue_model=%s\n' "${line#queue_model=}"
                ;;
            queue_position=*)
                [ -z "${line#queue_position=}" ] ||
                    printf 'explain: queue_position=%s\n' "${line#queue_position=}"
                ;;
            queue_eta_s=*)
                [ -z "${line#queue_eta_s=}" ] ||
                    printf 'explain: queue_eta_s=%s\n' "${line#queue_eta_s=}"
                ;;
            loser=*) printf 'explain: loser=%s\n' "${line#loser=}" ;;
            loser_state=*) printf 'explain: loser_state=%s\n' "${line#loser_state=}" ;;
            rule=*)
                rule=${line#rule=}
                printf 'explain: rule=%s\n' "$rule"
                [ "$rule" != no-rule-matched ] ||
                    printf 'explain: no rule matched the window\n'
                ;;
            matched=*)
                [ -z "${line#matched=}" ] ||
                    printf 'explain: matched=%s\n' "${line#matched=}"
                ;;
            window_lines=*) win=${line#window_lines=} ;;
            window_sha256=*)
                [ -z "${line#window_sha256=}" ] ||
                    printf 'explain: window=%s lines sha256=%s\n' \
                        "$win" "${line#window_sha256=}"
                ;;
            stable_scans=*) printf 'explain: stable_scans=%s\n' "${line#stable_scans=}" ;;
            check:*) printf 'explain: %s\n' "$line" ;;
            pane_begin) in_pane=1; printf 'explain: pane:\n' ;;
            pane_end) in_pane=0 ;;
            *) [ "$in_pane" = 0 ] || printf '  | %s\n' "$line" ;;
        esac
    done <<<"$block"
}

status() {
    # status NAME -> key=value lines by default, one JSON object with --json.
    # Both views come from the same fields: the JSON is a serialization of the
    # human output, not a second detection path. --explain adds the classifier's
    # decision line by line, from the same evidence block as --json.
    local name="" lines=25 no_gh=0 json=0 explain=0 window="$REFUSAL_WINDOW" source=pane
    while [ $# -gt 0 ]; do
        case "$1" in
            --lines) lines=${2:-}; shift 2 ;;
            --window) window=${2:-}; shift 2 ;;
            --source) source=${2:-}; shift 2 ;;
            --no-gh) no_gh=1; shift ;;
            --json) json=1; shift ;;
            --explain) explain=1; shift ;;
            -h|--help) usage; exit 0 ;;
            -*) die "status: unsupported argument: $1" ;;
            *) name=$1; shift ;;
        esac
    done
    [ -n "$name" ] || die "status: NAME is required"
    valid_name "$name" || die "status: invalid name"
    case "$lines" in
        ''|*[!0-9]*) die "status: --lines must be a number" ;;
    esac
    is_num "$window" || die "status: --window must be a number"
    source_arg status "$source"

    local wt="$ROOT/.worktrees/$name" branch session tmux running=0 tty mode=unknown stty out
    local state rstate="" pane="" idle="" sstate="" last_commit dirty=no watcher=""
    local slot_flag=no task_name task_gen
    local wake_lock="" hours="" model model_name="" model_hours=""
    local result_pr="" result_commit="" result_tests="" result_checks=""
    local result_check_job="" prs="" pr_json=null
    local result_pr="" result_commit="" result_tests="" prs="" pr_json=null
    local check_val="" check_reason=""
    local record_name="" record_duration="" record_bytes="" cast_total=""
    local evidence="" ev_rule="" ev_matched="" ev_lines="" ev_sha="" ev_scans="" ev_source=""
    local ev_loser="" ev_loser_state=""
    local turn_evidence="" tstate="" tout="" turn_log=""
    local conc_block conc_status="" conc_task="" conc_reason=""
    local qmodel='' qposition='' qeta='' qsince='' qseen='' qnow=''
    local tr_phrase='' tr_json='[]'
    [ -d "$wt" ] || die "status: no worktree at $wt"
    branch=$(worktree_branch "$wt")
    session="fb-$name"
    tmux=$(tmux_bin 2>/dev/null || true)
    slot_is "$name" && slot_flag=yes
    task_name=$(slot_task_name "$wt")
    task_gen=$(slot_task_generation "$wt")

    # Both files can be read with or without a session. The human view shows
    # their fields only when a source asks for them; --json always carries the
    # keys, null when there is nothing to read.
    if [ "$source" != pane ] || [ "$json" = 1 ]; then
        turn_evidence=$(turn_log_evidence "$name")
        tstate=$(evidence_field "$turn_evidence" turn_state)
        tout=$(evidence_field "$turn_evidence" turn_outcome)
        turn_log=$(evidence_field "$turn_evidence" turn_log)
        if [ "$json" = 1 ] && [ "$turn_log" != yes ]; then
            tstate=''
            tout=''
        fi
        if [ "$source" != pane ]; then
            # The classifier reads the export again; this copy is what the
            # human view and the JSON fields report, including the reason for
            # a fallback (missing, corrupt, no-task or unknown-status).
            conc_block=$(concord_evidence "$name")
            conc_status=$(evidence_field "$conc_block" concord_status)
            conc_task=$(evidence_field "$conc_block" concord_task)
            conc_reason=$(evidence_field "$conc_block" concord_reason)
        fi
    fi

    if [ "$json" = 0 ]; then
        printf 'name=%s\nbranch=%s\nworktree=%s\nsession=%s\n' \
            "$name" "$branch" "$wt" "$session"
        printf 'slot=%s\n' "$slot_flag"
        [ -z "$task_name" ] ||
            printf 'task=%s generation=%s\n' "$task_name" "$task_gen"
    fi

    state=$(result_state "$wt")
    [ -n "$state" ] || state=unknown
    # A tree the watcher stopped on idle, with no result and uncommitted work,
    # is not done and not merely unknown: it is stalled and resumable (#169).
    if [ "$state" = unknown ] && worktree_stalled "$wt"; then
        state=stalled
    fi
    watcher=$(watcher_state "$wt")
    wake_lock=$(wake_lock_state "$wt")
    # The model is what start recorded at launch, the same evidence the wake
    # lock is: a run that chose none has no line and prints no field (#136).
    model=$(model_state "$wt")
    model_name=${model%%$'\t'*}
    model_hours=${model#*$'\t'}
    if [ "$json" = 0 ]; then
        printf 'state=%s\n' "$state"
        root=$(root_state)
        [ "$root" = clean ] || printf 'root=%s\n' "$root"
        printf 'watcher=%s\n' "$watcher"
        [ -z "$wake_lock" ] || printf 'wake_lock=%s\n' "$wake_lock"
        [ -z "$model_name" ] ||
            printf 'model=%s hours=%s\n' "$model_name" "$model_hours"
    fi
    if [ -f "$wt/$RESULT_FILE" ]; then
        rstate=$state
        result_pr=$(result_key "$wt/$RESULT_FILE" pr)
        result_commit=$(result_key "$wt/$RESULT_FILE" commit)
        result_tests=$(result_key "$wt/$RESULT_FILE" tests)
        # The PR's check verdict (#320): a done run says whether CI agreed,
        # and names the job that did not. No checks= line is every result
        # written before this, and it prints nothing, exactly as it used to.
        result_checks=$(result_checks "$wt")
        if [ "$result_checks" = fail ]; then
            result_check_job=$(result_key "$wt/$RESULT_FILE" checks_job)
        fi
        # A `done` is checked against the branch it claims (#310): the named
        # commit must be one this branch holds and not the point it left its
        # base. The check is additive and never changes `state`.
        result_check "$wt"
        check_val=$RESULT_CHECK
        check_reason=$RESULT_CHECK_REASON
        if [ "$json" = 0 ]; then
            [ -z "$result_pr" ] || printf 'result_pr=%s\n' "$result_pr"
            [ -z "$result_commit" ] || printf 'result_commit=%s\n' "$result_commit"
            [ -z "$result_tests" ] || printf 'result_tests=%s\n' "$result_tests"
            [ -z "$result_checks" ] || printf 'checks=%s\n' "$result_checks"
            [ -z "$result_check_job" ] ||
                printf 'checks_job=%s\n' "$result_check_job"
            if [ -n "$check_val" ]; then
                if [ -n "$check_reason" ]; then
                    printf 'result_check=%s reason=%s\n' \
                        "$check_val" "$check_reason"
                else
                    printf 'result_check=%s\n' "$check_val"
                fi
            fi
        fi
    fi
    # The session cast (#180) is found from the worktree whether the session
    # is live or long gone, so a reviewer can replay what the TUI drew.
    record_state "$wt"
    record_name=$RECORD_NAME
    record_duration=$RECORD_DURATION
    record_bytes=$RECORD_BYTES
    # The disk report: every worktree's cast, not just this one, so a phone
    # filling up is visible before a launch fails on space (#182).
    cast_total=$(record_disk_bytes)
    if [ "$json" = 0 ] && [ -n "$record_name" ]; then
        printf 'record=%s duration=%s bytes=%s\n' \
            "$record_name" "${record_duration:--}" "${record_bytes:--}"
    fi

    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        running=1
        tty=$("$tmux" display-message -p -t "$session" '#{pane_tty}' 2>/dev/null || true)
        # raw/canonical are known only when stty can read the tty. A missing
        # tty, a missing stty or a tty stty cannot open stays unknown instead
        # of claiming canonical input the tool never observed.
        if [ -n "$tty" ]; then
            stty=$(stty_bin 2>/dev/null || true)
            if [ -n "$stty" ] && out=$("$stty" -a -F "$tty" 2>/dev/null); then
                if printf '%s' "$out" | grep -q -- '-icanon'; then
                    mode=raw
                else
                    mode=canonical
                fi
            fi
        fi
        evidence=$(classify_state "$name" "$window" "$source")
        sstate=$(evidence_field "$evidence" state)
        # Only a session that can still be idle has an idle time. The result
        # file outranks every source, so `state` is the terminal answer even
        # while the TUI process stays alive; `session_state` carries the same
        # verdict on a branch that reports blocked and failed distinctly (#32).
        if ! state_is_terminal "$state" && ! state_is_terminal "$sstate"; then
            idle=$(idle_seconds "$name" || true)
        fi
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$lines" 2>/dev/null || true)
        # A parked turn says what it is waiting for and for how long (#266).
        # The model, the position and the ETA come from the queue line; the
        # age comes from the transition ledger's queueing run, because the
        # pane redraws the position but never says when the wait began. This
        # read happens before transition_observe, so the first sighting starts
        # the clock at zero rather than leaving the age empty.
        if [ "$sstate" = queueing ]; then
            qmodel=$(evidence_field "$evidence" queue_model)
            qposition=$(evidence_field "$evidence" queue_position)
            qeta=$(evidence_field "$evidence" queue_eta_s)
            transition_summary "$name"
            qnow=$(date +%s)
            if [ "$TRANSITION_LAST" = queueing ] &&
                is_num "$TRANSITION_SINCE_TS" &&
                [ "$TRANSITION_SINCE_TS" -gt 0 ]; then
                qsince=$TRANSITION_SINCE
                qseen=$((qnow - TRANSITION_SINCE_TS))
            else
                qsince=$(hour_iso "$qnow" 2>/dev/null || true)
                qseen=0
            fi
            [ "$qseen" -ge 0 ] || qseen=0
        fi
        if [ "$json" = 0 ]; then
            printf 'running=yes\ninput=%s\n' "$mode"
            printf 'session_state=%s\n' "$sstate"
            # The rule that claimed the pane is the evidence for the word, and
            # `--explain` prints every check behind it (#257). Printed only
            # when the pane produced the answer: a result file or a recorded
            # refusal has no rule.
            if [ "$source" = pane ]; then
                local ev_rule_plain
                ev_rule_plain=$(evidence_field "$evidence" rule)
                [ -z "$ev_rule_plain" ] ||
                    printf 'evidence=%s\n' "$ev_rule_plain"
            fi
            # A parked turn says what it is waiting for and how long it has
            # been parked, so the queue is readable without --explain (#267,
            # #266).
            if [ "$sstate" = queueing ]; then
                [ -z "$qmodel" ] || printf 'queue_model=%s\n' "$qmodel"
                [ -z "$qposition" ] ||
                    printf 'queue_position=%s\n' "$qposition"
                [ -z "$qeta" ] || printf 'queue_eta_s=%s\n' "$qeta"
                [ -z "$qsince" ] || printf 'queue_since=%s\n' "$qsince"
                printf 'queue_seen_s=%s\n' "$qseen"
            fi
            if [ "$source" != pane ]; then
                [ -z "$tstate" ] && [ -z "$tout" ] ||
                    printf 'turn_state=%s\nturn_outcome=%s\n' "$tstate" "$tout"
                [ -z "$conc_status" ] || printf 'concord_status=%s\n' "$conc_status"
                [ -z "$conc_task" ] || printf 'concord_task=%s\n' "$conc_task"
                [ "$conc_reason" = task ] ||
                    printf 'concord=%s\n' "${conc_reason:-unknown}"
            fi
            [ "$explain" = 0 ] || print_explanation "$evidence"
            [ -z "$idle" ] || printf 'idle_seconds=%s\n' "$idle"
        fi
    else
        local sentence
        if [ "$source" != pane ]; then
            # Both files outlive the TUI, so a stopped session can still
            # name its last turn and the task it was running; auto falls back
            # to `missing` when neither has anything to say.
            evidence=$(classify_state "$name" "$window" "$source")
            sstate=$(evidence_field "$evidence" state)
        else
            sstate=missing
            sentence=$(refusal_recorded "$wt")
            # A recorded refusal outlives the session: start stops a refused
            # launch, but status must keep saying refused until stop clears it.
            if [ -n "$sentence" ]; then
                sstate=refused
                printf -v evidence 'state=%s\nsource=refusal\nrule=recorded-refusal\nmatched=%s\nwindow_lines=0\nwindow_sha256=\nstable_scans=0\ncheck: session (fb-%s): no\ncheck: recorded-refusal (%s): yes\npane_begin\npane_end\n' \
                    "$sstate" "$sentence" "$name" "$REFUSAL_FILE"
            else
                printf -v evidence 'state=missing\nsource=pane\nrule=no-session\nmatched=\nwindow_lines=0\nwindow_sha256=\nstable_scans=0\ncheck: session (fb-%s): no\npane_begin\npane_end\n' \
                    "$name"
            fi
        fi
        if [ "$json" = 0 ]; then
            printf 'running=no\nsession_state=%s\n' "$sstate"
            if [ "$source" != pane ]; then
                [ -z "$tstate" ] && [ -z "$tout" ] ||
                    printf 'turn_state=%s\nturn_outcome=%s\n' "$tstate" "$tout"
                [ -z "$conc_status" ] || printf 'concord_status=%s\n' "$conc_status"
                [ -z "$conc_task" ] || printf 'concord_task=%s\n' "$conc_task"
                [ "$conc_reason" = task ] ||
                    printf 'concord=%s\n' "${conc_reason:-unknown}"
            fi
            [ "$explain" = 0 ] || print_explanation "$evidence"
        fi
    fi

    # One ledger line per transition (#261). Only a live verdict is recorded:
    # a stopped row's `missing` is not a transition of the session, and letting
    # it overwrite `released` would erase the reason the session ended. The
    # phrase is read back from the same ledger, never from a second pane read.
    if [ "$running" = 1 ]; then
        transition_observe "$name" "$session" "$sstate" \
            "$(evidence_field "$evidence" rule)"
    fi
    transition_summary "$name"
    tr_phrase=$(transition_phrase "$sstate")

    # The paid hour behind `reuse` (#129): the account's admittedAt/expiresAt
    # for a live session when the server answers, otherwise the window start
    # recorded at the first proven submission. account_read is bounded by its
    # own timeout and answers `unconfigured` without a token, so it can never
    # hang a status or make one fail.
    if [ "$running" = 1 ] && account_read; then
        hour_window "$name" 1
    else
        hour_window "$name" 0
    fi

    # The hours reading is the live pane when it carries one, otherwise the
    # ledger's last line with its age. A live read is what this run observed;
    # a cached one is never printed without that age (#108).
    if hours_read "$session" "$pane"; then
        if [ "$HOURS_FRESH" = 1 ]; then
            hours="hours=$HOURS_VALUE"
        else
            hours="hours=$HOURS_VALUE age=$(hours_age_label "$HOURS_AGE")"
        fi
    else
        hours='hours=-'
    fi
    if [ "$json" = 0 ]; then
        printf '%s\n' "$hours"
        case "$HOUR_STATE" in
            active)
                printf 'hour=active ends_at=%s remaining=%ss source=%s\n' \
                    "$HOUR_ENDS_AT" "$HOUR_REMAINING" "$HOUR_SOURCE"
                ;;
            expired)
                printf 'hour=expired ends_at=%s source=%s\n' \
                    "$HOUR_ENDS_AT" "$HOUR_SOURCE"
                ;;
            *) printf 'hour=unknown\n' ;;
        esac
        if [ "$HOUR_DISAGREE" = 1 ]; then
            printf 'hour_disagree=yes local_started_at=%s local_ends_at=%s\n' \
                "${HOUR_LOCAL_STARTED_AT:--}" "${HOUR_LOCAL_ENDS_AT:--}"
        fi
        if [ "$running" = 1 ] && [ "$sstate" = released ] &&
            [ "$(evidence_field "$evidence" rule)" != released-retry ]; then
            # The released chooser cannot take a new message however much of
            # the paid hour is left: its model slot is gone, and the next step
            # is the retry, not a /new (#177). The re-admitting frame is a
            # different row: reuse presses its Enter and then sends the /new
            # brief (#258).
            printf 'reuse=no reason=released hint=watch %s --retry-released\n' \
                "$name"
        else
            case "$HOUR_STATE" in
                active) printf 'reuse=yes remaining=%ss\n' "$HOUR_REMAINING" ;;
                expired) printf 'reuse=no reason=expired\n' ;;
                *) printf 'reuse=unknown reason=no-record\n' ;;
            esac
        fi
    fi

    last_commit=$(git -C "$wt" log -1 --oneline 2>/dev/null || true)
    if [ -n "$(git -C "$wt" status --short 2>/dev/null || true)" ]; then
        dirty=yes
    else
        dirty=no
    fi
    if [ "$json" = 0 ]; then
        printf 'commit=%s\n' "$last_commit"
        printf 'dirty=%s\n' "$dirty"
    fi

    if [ "$no_gh" = 0 ]; then
        local slug
        slug=$(repo_slug || true)
        if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            prs=$("${GH_BIN:-gh}" pr list -R "$slug" --head "$branch" --state open \
                --json number,url,title \
                --jq '.[] | "pr=#\(.number) \(.url) \(.title)"' 2>/dev/null || true)
            if [ -n "$prs" ]; then
                if [ "$json" = 0 ]; then
                    printf '%s\n' "$prs"
                else
                    pr_json=$(pr_json_array "$prs")
                fi
            else
                if [ "$json" = 0 ]; then
                    printf 'pr=none\n'
                else
                    pr_json='[]'
                fi
            fi
        fi
    fi

    if [ "$json" = 0 ]; then
        # --explain already dumped the classified window, so the tail is not
        # repeated; without it the human view is unchanged.
        [ "$explain" = 1 ] || [ -z "$pane" ] || printf '%s\n' "$pane"
        return 0
    fi

    # The evidence object is additive: `rule` names the decision, `matched`
    # the line behind it, and the hash names the window, so an unknown pane can
    # be compared across scans. `unknown` remains the `state` placeholder for
    # "no result file" as before; the pane classifier's unknown is
    # `session_state`.
    ev_source=$(evidence_field "$evidence" source)
    ev_rule=$(evidence_field "$evidence" rule)
    ev_matched=$(evidence_field "$evidence" matched)
    ev_loser=$(evidence_field "$evidence" loser)
    ev_loser_state=$(evidence_field "$evidence" loser_state)
    ev_lines=$(evidence_field "$evidence" window_lines)
    ev_sha=$(evidence_field "$evidence" window_sha256)
    ev_scans=$(evidence_field "$evidence" stable_scans)

    # `state` mirrors the human `state=` line, including its `unknown`
    # placeholder; `result_state` is null when there is no result file at all,
    # so a consumer can tell "nothing written yet" from "unusable state".
    printf '{\n'
    printf '  "name": %s,\n' "$(json_str "$name")"
    printf '  "branch": %s,\n' "$(json_str "$branch")"
    printf '  "worktree": %s,\n' "$(json_str "$wt")"
    printf '  "session": %s,\n' "$(json_str "$session")"
    printf '  "slot": %s,\n' "$([ "$slot_flag" = yes ] && printf true || printf false)"
    printf '  "task": %s,\n' "$(json_nullable_str "$task_name")"
    printf '  "generation": %s,\n' "$task_gen"
    printf '  "state": %s,\n' "$(json_str "$state")"
    printf '  "result_state": %s,\n' "$(json_nullable_str "$rstate")"
    printf '  "result_pr": %s,\n' "$(json_nullable_str "$result_pr")"
    printf '  "result_commit": %s,\n' "$(json_nullable_str "$result_commit")"
    printf '  "result_tests": %s,\n' "$(json_nullable_str "$result_tests")"
    printf '  "checks": %s,\n' "$(json_nullable_str "$result_checks")"
    printf '  "checks_job": %s,\n' "$(json_nullable_str "$result_check_job")"
    printf '  "result_check": %s,\n' "$(json_nullable_str "$check_val")"
    printf '  "result_check_reason": %s,\n' "$(json_nullable_str "$check_reason")"
    printf '  "record": %s,\n' "$(json_nullable_str "$record_name")"
    printf '  "duration": %s,\n' "$(json_nullable_num "$record_duration")"
    printf '  "bytes": %s,\n' "$(json_nullable_num "$record_bytes")"
    printf '  "cast_total_bytes": %s,\n' "$(json_nullable_num "$cast_total")"
    printf '  "running": %s,\n' "$([ "$running" = 1 ] && printf true || printf false)"
    printf '  "input": %s,\n' "$(json_str "$mode")"
    printf '  "session_state": %s,\n' "$(json_str "$sstate")"
    printf '  "turn_state": %s,\n' "$(json_nullable_str "$tstate")"
    printf '  "turn_outcome": %s,\n' "$(json_nullable_str "$tout")"
    printf '  "concord_status": %s,\n' "$(json_nullable_str "$conc_status")"
    printf '  "concord_task": %s,\n' "$(json_nullable_str "$conc_task")"
    printf '  "concord_reason": %s,\n' "$(json_nullable_str "$conc_reason")"
    printf '  "idle_seconds": %s,\n' "$(json_nullable_num "$idle")"
    printf '  "watcher": %s,\n' "$(json_nullable_str "$watcher")"
    printf '  "wake_lock": %s,\n' "$(json_nullable_str "$wake_lock")"
    printf '  "model": {\n'
    printf '    "name": %s,\n' "$(json_nullable_str "$model_name")"
    printf '    "hours": %s\n' "$(json_nullable_str "$model_hours")"
    printf '  },\n'
    printf '  "hours": {\n'
    printf '    "value": %s,\n' "$(json_nullable_str "$HOURS_VALUE")"
    printf '    "age_seconds": %s,\n' "$(json_nullable_num "$HOURS_AGE")"
    printf '    "source": %s\n' "$(json_nullable_str "$HOURS_SOURCE")"
    printf '  },\n'
    printf '  "hour": %s,\n' "$(hour_window_json)"
    if [ "$running" = 1 ] && [ "$sstate" = released ] &&
        [ "${ev_rule:-}" != released-retry ]; then
        printf '  "reuse": {"verdict": "no", "reason": "released", "remaining_seconds": null},\n'
    else
        printf '  "reuse": %s,\n' "$(hour_reuse_json)"
    fi
    printf '  "commit": %s,\n' "$(json_nullable_str "$last_commit")"
    printf '  "dirty": %s,\n' "$([ "$dirty" = yes ] && printf true || printf false)"
    printf '  "pr": %s,\n' "$pr_json"
    printf '  "evidence": {\n'
    printf '    "source": %s,\n' "$(json_nullable_str "$ev_source")"
    printf '    "rule": %s,\n' "$(json_nullable_str "$ev_rule")"
    printf '    "matched": %s,\n' "$(json_nullable_str "$ev_matched")"
    printf '    "loser": %s,\n' "$(json_nullable_str "$ev_loser")"
    printf '    "loser_state": %s,\n' "$(json_nullable_str "$ev_loser_state")"
    printf '    "window_lines": %s,\n' "$(json_nullable_num "$ev_lines")"
    printf '    "window_sha256": %s,\n' "$(json_nullable_str "$ev_sha")"
    printf '    "stable_scans": %s\n' "$(json_nullable_num "$ev_scans")"
    printf '  },\n'
    # The queue's own evidence (#266), null unless the pane is queued: the
    # five fields a parked turn is known by, with the age the ledger gives it.
    if [ "$sstate" = queueing ]; then
        printf '  "queue": {"model": %s, "position": %s, "eta_s": %s, "since": %s, "seen_s": %s},\n' \
            "$(json_nullable_str "$qmodel")" \
            "$(json_nullable_str "$qposition")" \
            "$(json_nullable_num "$qeta")" \
            "$(json_nullable_str "$qsince")" "$(json_nullable_num "$qseen")"
    else
        printf '  "queue": null,\n'
    fi
    # The transition ledger's view of the same session (#261), additive: the
    # last state it recorded, when that run began, how many times it entered
    # it, the last three entries and the dashboard's one-line phrase. All are
    # null/[] for a session the ledger has never seen.
    tr_json=$(transition_tail_json "$name" 3)
    printf '  "since": %s,\n' "$(json_nullable_str "$TRANSITION_SINCE")"
    printf '  "attempts": %s,\n' "$(json_nullable_num "$TRANSITION_ATTEMPTS")"
    printf '  "transitions": %s,\n' "$tr_json"
    printf '  "phrase": %s,\n' "$(json_nullable_str "$tr_phrase")"
    printf '  "pane": %s\n' "$(json_nullable_str "$pane")"
    printf '}\n'
}

list_agents() {
    local wt name branch session tmux running state idle activity now idle_secs
    local orphans="" orphan
    # Sessions with no worktree are not in the table below; name them so they
    # cannot be reaped by gc without ever having been seen.
    while IFS= read -r orphan; do
        [ -n "$orphan" ] || continue
        orphan=${orphan#fb-}
        [ -d "$ROOT/.worktrees/$orphan" ] ||
            orphans="${orphans:+$orphans }$orphan"
    done <<<"$(live_sessions)"

    if [ ! -d "$ROOT/.worktrees" ]; then
        note "no worktrees"
        [ -z "$orphans" ] || note "orphans=$orphans (no worktree; see sessions)"
        return 0
    fi
    tmux=$(tmux_bin 2>/dev/null || true)
    now=$(date +%s)
    printf '%-22s %-30s %-26s %-8s %-10s %s\n' \
        NAME BRANCH SESSION RUNNING STATE IDLE
    for wt in "$ROOT"/.worktrees/*; do
        [ -d "$wt" ] || continue
        name=$(basename "$wt")
        branch=$(worktree_branch "$wt")
        session="fb-$name"
        running=no
        state=unknown
        idle=-
        if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
            running=yes
            state=$(session_state "$name")
            if ! state_is_terminal "$state"; then
                activity=$(session_activity "$name" 2>/dev/null || true)
                if is_num "$activity"; then
                    idle_secs=$((now - activity))
                    [ "$idle_secs" -ge 0 ] || idle_secs=0
                    idle="${idle_secs}s"
                fi
            fi
        else
            state=$(result_state "$wt")
            [ -n "$state" ] || state=unknown
            [ -z "$(refusal_recorded "$wt")" ] || state=refused
        fi
        printf '%-22s %-30s %-26s %-8s %-10s %s\n' \
            "$name" "$branch" "$session" "$running" "$state" "$idle"
    done

    [ -z "$orphans" ] || note "orphans=$orphans (no worktree; see sessions)"
}

watcher_state() {
    # watcher_state WORKTREE -> pid:N when the recorded autostop is alive,
    # dead when it was recorded but has gone, - when no watcher ever started
    local wt="$1" pid
    pid=$(grep -o 'autostop=pid:[0-9]*' "$wt/.supervisor.log" 2>/dev/null |
        tail -n 1 | cut -d: -f2 || true)
    [ -n "$pid" ] || {
        printf '%s' '-'
        return 0
    }
    if kill -0 "$pid" 2>/dev/null; then
        printf 'pid:%s' "$pid"
    else
        printf 'dead'
    fi
}

live_sessions() {
    # live_sessions -> fb-* session names, one per line, none when tmux is gone
    local tmux
    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 0
    "$tmux" list-sessions -F '#{session_name}' 2>/dev/null | grep '^fb-' || true
}

live_session_count() {
    # live_session_count -> number of live fb-* sessions (0 when none)
    local count
    count=$(live_sessions | grep -c . || true)
    printf '%s' "${count:-0}"
}

booting_session_count() {
    # booting_session_count -> live fb-* sessions that have not proven their
    # first submission yet, i.e. clients still paying their cold start. Only
    # those race a new launch (#138): a session that submitted its brief long
    # ago already holds its slot and takes no notice of another client coming
    # up. A live session with no log at all counts as booting, because its
    # state is unknown and the delay is cheaper than the race.
    local name count=0 session_log
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        session_log="$ROOT/.worktrees/${name#fb-}/.supervisor.log"
        if [ -f "$session_log" ] &&
            grep -q 'submit=yes' "$session_log" 2>/dev/null; then
            continue
        fi
        count=$((count + 1))
    done <<<"$(live_sessions)"
    printf '%s' "$count"
}

finished_live() {
    # finished_live NAME [TMUX] -> 0 when the TUI is alive but its run is over.
    # The vendor counts live sessions against the concurrent-session limit, not
    # runs, so a done, blocked or failed session holds a slot that buys nothing.
    # `refused` is not in that set: stop is what clears a refusal, and the pane
    # may still be live under it.
    local name=$1 tmux=${2:-} state
    [ -n "$tmux" ] || tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 1
    "$tmux" has-session -t "fb-$name" 2>/dev/null || return 1
    state=$(session_state "$name")
    state_is_terminal "$state"
}

finished_live_names() {
    # finished_live_names [TMUX] -> the names of live sessions that hold a
    # vendor slot for nothing, comma-separated, empty when none. That is a
    # session whose run is terminal, plus any session whose worktree is gone:
    # it has no result file left to read, and only a slot to lose. `sessions`
    # counts them and a refused `start` names them, so the next step is `gc`
    # rather than guessing which session to stop.
    local tmux=${1:-} name out=''
    [ -n "$tmux" ] || tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$tmux" ] || return 0
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        name=${name#fb-}
        if [ -d "$ROOT/.worktrees/$name" ]; then
            finished_live "$name" "$tmux" || continue
        fi
        out="${out:+$out,}$name"
    done <<<"$(live_sessions)"
    printf '%s' "$out"
}

phase_set() {
    # phase_set LIST -> the phases in LIST as digits in 1,2,3 order ("12"),
    # and all three for an empty list. A phase can be selected alone (#240):
    # `1` for the first paint, `2,3` for the fill-in. Anything but 1, 2 or 3
    # is refused, because a typo that silently dropped a phase would ship a
    # page that is missing fields.
    local list=${1-} rest out='' p
    [ -n "$list" ] || list=1,2,3
    rest=${list//,/}
    case "$rest" in
        ''|*[!123]*)
            die "sessions: unknown phase in: $list (expected 1, 2 or 3)"
            ;;
    esac
    for p in 1 2 3; do
        case ",$list," in
            *",$p,"*) out+=$p ;;
        esac
    done
    printf '%s' "$out"
}

# The refs a done row's check reads without git (#229): the common git dir
# and its packed refs, filled by refs_load. A worktree's branch tip and the
# base it left are refs, so the check asks the files, not a git process per
# row.
REF_COMMON=''
declare -A REFS=()

refs_load() {
    # refs_load COMMON -> REFS[] from COMMON/packed-refs. A loose ref is read
    # when it is asked for, because a branch made since the last pack is not in
    # this file yet, and a loose ref wins over its packed copy.
    local line sha ref
    REF_COMMON=${1:?}
    declare -gA REFS=()
    [ -f "$REF_COMMON/packed-refs" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            ''|'#'*|'^'*) continue ;;
        esac
        sha=${line%% *}
        ref=${line#* }
        [ "$sha" != "$ref" ] || continue
        REFS[$ref]=$sha
    done <"$REF_COMMON/packed-refs"
}

ref_sha() {
    # ref_sha REF -> REF's commit, empty when it is not there
    local ref=${1-} value=''
    [ -n "$ref" ] || return 0
    if [ -f "$REF_COMMON/$ref" ]; then
        read -r value <"$REF_COMMON/$ref" 2>/dev/null || true
        printf '%s' "$value"
        return 0
    fi
    printf '%s' "${REFS[$ref]-}"
}

ref_resolve() {
    # ref_resolve NAME -> the commit git's ref lookup would use for NAME:
    # refs/tags, refs/heads, then refs/remotes, in that order. Empty when none
    # of them has it.
    local name=${1-} ref value
    [ -n "$name" ] || return 0
    for ref in "refs/tags/$name" "refs/heads/$name" "refs/remotes/$name"; do
        value=$(ref_sha "$ref")
        if [ -n "$value" ]; then
            printf '%s' "$value"
            return 0
        fi
    done
}

sessions_done_checks() {
    # sessions_done_checks -> fill SESS_CHECK_VERDICT, SESS_CHECK_REASON and
    # SESS_CHECKED for every row whose result claims `done`, from one git pass
    # for the whole table. The row loop used to call result_check per row: a
    # grep and a cut for the state, another pair for the commit, and up to
    # three merge-base calls, which is the cost that still scaled with the
    # worktree count after the table landed (#229). A tip and a base are refs,
    # so they come from the files; `git rev-list --parents` hands the commit
    # graph to one awk, which answers ancestry and the branch point in memory.
    # A row whose refs cannot be read that way is left to result_check, so a
    # detached or unusual worktree answers exactly as it did.
    local name wt gitdir head tip base base_sha commit common line ref
    local status=0 rows='' graph='' sep=$'\x1f'
    local -a revs=()

    declare -gA SESS_CHECK_VERDICT=() SESS_CHECK_REASON=() SESS_CHECKED=()
    common=$ROOT/.git
    if [ -f "$common" ]; then
        # ROOT is itself a linked worktree: its .git is a file naming the
        # gitdir, which names the common dir that holds the refs.
        read -r line <"$common" 2>/dev/null || true
        case "$line" in
            'gitdir: '*) common=${line#gitdir: } ;;
        esac
        if [ -f "$common/commondir" ]; then
            read -r line <"$common/commondir" 2>/dev/null || true
            [ -z "$line" ] || common=$common/$line
        fi
    fi
    [ -d "$common" ] || return 0
    refs_load "$common"

    for name in "${!SESS_RESULT[@]}"; do
        [ "${SESS_RESULT[$name]-}" = done ] || continue
        commit=${SESS_COMMIT[$name]-}
        if [ -z "$commit" ] || [ "$commit" = none ]; then
            SESS_CHECKED[$name]=1
            SESS_CHECK_VERDICT[$name]=no-commit
            SESS_CHECK_REASON[$name]='the result names no commit'
            continue
        fi
        wt="$ROOT/.worktrees/$name"
        gitdir=''
        tip=''
        if [ -f "$wt/.git" ]; then
            read -r gitdir <"$wt/.git" 2>/dev/null || true
            gitdir=${gitdir#gitdir: }
        elif [ -d "$wt/.git" ]; then
            gitdir="$wt/.git"
        fi
        if [ -n "$gitdir" ] && [ -f "$gitdir/HEAD" ]; then
            read -r head <"$gitdir/HEAD" 2>/dev/null || true
            case "$head" in
                'ref: '*) tip=$(ref_sha "${head#ref: }") ;;
                *) tip=$head ;;
            esac
        fi
        tip=${tip%$'\r'}
        case "$tip" in
            ''|*[!0-9a-f]*) tip='' ;;
        esac
        [ ${#tip} -ge 40 ] || tip=''
        [ -n "$tip" ] || continue
        base=${SESS_BASE[$name]-}
        [ -n "$base" ] || base=main
        base_sha=''
        for ref in "origin/$base" "$base"; do
            base_sha=$(ref_resolve "$ref")
            [ -n "$base_sha" ] && break
        done
        rows+="$name$sep$tip$sep$commit$sep$base$sep${base_sha:--}"$'\n'
        revs+=("$tip")
        [ -z "$base_sha" ] || revs+=("$base_sha")
    done
    [ -n "$rows" ] || return 0
    graph=$(git -C "$ROOT" rev-list --parents "${revs[@]}" 2>/dev/null) || status=$?
    if [ "$status" != 0 ] || [ -z "$graph" ]; then
        # No graph, no verdicts: every row keeps the per-row check.
        return 0
    fi
    while IFS=$'\x1f' read -r name verdict reason; do
        [ -n "$name" ] || continue
        SESS_CHECKED[$name]=1
        SESS_CHECK_VERDICT[$name]=$verdict
        SESS_CHECK_REASON[$name]=$reason
    done < <(awk -v sep="$sep" '
        FNR == NR {
            n = split($0, f, sep)
            if (n < 5) next
            rows++
            nm[rows] = f[1]
            tip[rows] = f[2]
            com[rows] = f[3]
            bas[rows] = f[4]
            bsha[rows] = (f[5] == "-" ? "" : f[5])
            next
        }
        {
            c = $1
            if (!(c in known)) {
                known[c] = 1
                all[++nc] = c
            }
            cnt[c] = NF - 1
            for (i = 2; i <= NF; i++) {
                par[c, i - 1] = $i
                kid[$i, ++nk[$i]] = c
            }
        }
        function resolve(pre,    i, hit, hits) {
            pre = tolower(pre)
            if (pre !~ /^[0-9a-f]+$/) return ""
            if (pre in known) return pre
            hits = 0
            for (i = 1; i <= nc; i++) {
                if (index(all[i], pre) == 1) {
                    hit = all[i]
                    if (++hits > 1) return ""
                }
            }
            return (hits == 1 ? hit : "")
        }
        function reach(from, to,    stack, top, seen, c, i, p) {
            if (from == to) return 1
            delete seen
            top = 0
            stack[++top] = from
            while (top > 0) {
                c = stack[top--]
                if (seen[c]) continue
                seen[c] = 1
                if (c == to) return 1
                for (i = 1; i <= cnt[c]; i++) {
                    p = par[c, i]
                    if (!seen[p]) stack[++top] = p
                }
            }
            return 0
        }
        function ancestors(from, set,    stack, top, c, i, p) {
            delete set
            top = 0
            stack[++top] = from
            while (top > 0) {
                c = stack[top--]
                if (set[c]) continue
                set[c] = 1
                for (i = 1; i <= cnt[c]; i++) {
                    p = par[c, i]
                    if (!set[p]) stack[++top] = p
                }
            }
        }
        END {
            for (r = 1; r <= rows; r++) {
                c = resolve(com[r])
                if (c == "" || !reach(tip[r], c)) {
                    printf "%s%s%s%scommit %s is not an ancestor of the branch tip\n", \
                        nm[r], sep, "commit-not-on-branch", sep, com[r]
                    continue
                }
                if (bsha[r] != "") {
                    ancestors(tip[r], atip)
                    ancestors(bsha[r], abase)
                    if ((c in atip) && (c in abase)) {
                        best = 1
                        for (i = 1; i <= nk[c]; i++) {
                            k = kid[c, i]
                            if ((k in atip) && (k in abase)) {
                                best = 0
                                break
                            }
                        }
                        if (best) {
                            printf "%s%s%s%scommit %s is the branch point with %s, not a commit of its own\n", \
                                nm[r], sep, "commit-is-base", sep, com[r], bas[r]
                            continue
                        }
                    }
                }
                printf "%s%s%s%s\n", nm[r], sep, "ok", sep
            }
        }
    ' <(printf '%s' "$rows") - <<<"$graph")
}

sessions_table() {
    # sessions_table -> fill the per-row table from one pass over the files a
    # row reports. `sessions` asks one question per column, and a helper per
    # answer is a process per answer; on a hundred worktrees that is the whole
    # cost of the command (#233). The pass reads the worktree's gitdir HEAD
    # (#230), the result, refusal, slot record, task brief, hour record, log
    # and the shared ledgers once, and the row loop then reads these arrays.
    #
    # The pass calls no git and no tmux, so a phase-1 or phase-2 read keeps its
    # promise (#240). A detached or missing gitdir still answers from the
    # launch record, exactly as worktree_branch falls back to it, and the one
    # `git status` a stalled row needs stays in phase 3, gated by the stop line
    # this pass found.
    local wt name line head gitdir value branch task generation
    local check_value check_job_value commit_value commit_seen
    local model price pid wake stop kind a b c d e
    local task_seen gen_seen started_seen ends_seen
    local started_epoch_seen ends_epoch_seen
    local gh_branch gh_issue task_branch task_issue task_base task_gen root_branch
    local has_gh has_task has_result has_refusal has_slot has_hour has_git
    local logs=()
    local sep=$'\x1f'

    declare -gA SESS_BRANCH=() SESS_RESULT=() SESS_REFUSAL=() SESS_STOP=()
    declare -gA SESS_CHECKS=() SESS_CHECKS_JOB=()
    declare -gA SESS_BASE=() SESS_COMMIT=()
    declare -gA SESS_TASK=() SESS_GEN=() SESS_WATCHER=() SESS_WAKE=()
    declare -gA SESS_MODEL=() SESS_MODEL_HOURS=()
    declare -gA SESS_HOUR_STARTED=() SESS_HOUR_ENDS=()
    declare -gA SESS_HOUR_START_EPOCH=() SESS_HOUR_ENDS_EPOCH=()
    declare -gA SESS_TRANS_LAST=() SESS_TRANS_SINCE=()
    declare -gA SESS_TRANS_ATTEMPTS=() SESS_TRANS_EVIDENCE=()
    declare -gA SESS_TRANS_LINES=()
    SESS_HOURS_TS=''
    SESS_HOURS_VALUE=''
    SESS_HOURS_SOURCE=''

    # One awk over every log (#231's shape): the last value of each field
    # wins, which is what the four `tail -n 1` helpers do, and a missing log
    # leaves the fields empty, which is what they return.
    for wt in "$ROOT"/.worktrees/*/.supervisor.log; do
        if [ -f "$wt" ]; then
            logs+=("$wt")
        fi
    done
    if [ ${#logs[@]} -gt 0 ]; then
        while IFS=$'\x1f' read -r name model price pid wake stop; do
            [ -n "$name" ] || continue
            SESS_MODEL[$name]=$model
            SESS_MODEL_HOURS[$name]=$price
            SESS_WATCHER[$name]=$pid
            SESS_WAKE[$name]=$wake
            SESS_STOP[$name]=$stop
        done < <(awk -v sep="$sep" '
            function lastpos(s, pat,    at, pos) {
                pos = 0
                while ((at = index(substr(s, pos + 1), pat)) > 0)
                    pos += at
                return pos
            }
            FNR == 1 {
                n = split(FILENAME, part, "/")
                name = part[n - 1]
                seen[name] = 1
            }
            {
                m = lastpos($0, " model=")
                if (m > 0) {
                    rest = substr($0, m + 7)
                    p = lastpos(rest, " price=")
                    if (p > 1) {
                        rest = substr(rest, p + 7)
                        if (match(rest, /^[^ ]+/)) {
                            model[name] = substr($0, m + 7, p - 1)
                            price[name] = substr(rest, 1, RLENGTH)
                        }
                    }
                }
                m = lastpos($0, "autostop=pid:")
                if (m > 0) {
                    rest = substr($0, m + 13)
                    match(rest, /^[0-9]*/)
                    pid[name] = substr(rest, 1, RLENGTH)
                }
                m = lastpos($0, "wake_lock=")
                if (m > 0) {
                    rest = substr($0, m + 10)
                    match(rest, /^[a-z]*/)
                    wake[name] = substr(rest, 1, RLENGTH)
                }
                if ($0 ~ /^=== .* stop .* reason=/ || $0 ~ /resume=yes/)
                    stop[name] = $0
            }
            END {
                for (name in seen)
                    printf "%s%s%s%s%s%s%s%s%s%s%s\n", name, sep, \
                        model[name], sep, price[name], sep, pid[name], sep, \
                        wake[name], sep, stop[name]
            }
        ' "${logs[@]}")
    fi

    # One awk over the transition ledger: the summary the row loop used to run
    # per row, plus the last three raw lines so the tail needs no grep per row.
    if [ -f "$ROOT/$STATE_TRANSITIONS" ]; then
        while IFS=$'\x1f' read -r kind a b c d e; do
            case "$kind" in
                T)
                    if [ -n "${SESS_TRANS_LINES[$a]-}" ]; then
                        SESS_TRANS_LINES[$a]+=$'\n'
                    fi
                    SESS_TRANS_LINES[$a]+=$b
                    ;;
                S)
                    SESS_TRANS_LAST[$a]=$b
                    SESS_TRANS_SINCE[$a]=$c
                    SESS_TRANS_ATTEMPTS[$a]=$d
                    SESS_TRANS_EVIDENCE[$a]=$e
                    ;;
            esac
        done < <(awk -v sep="$sep" '
            function str(line, key,    pat, at, v, q) {
                pat = "\"" key "\":\""
                at = index(line, pat)
                if (!at) return ""
                v = substr(line, at + length(pat))
                q = index(v, "\"")
                if (q) v = substr(v, 1, q - 1)
                return v
            }
            {
                name = str($0, "name")
                if (name == "") next
                if (tn[name] < 3) {
                    tail[name, tn[name] + 1] = $0
                    tn[name]++
                } else {
                    tail[name, 1] = tail[name, 2]
                    tail[name, 2] = tail[name, 3]
                    tail[name, 3] = $0
                }
                to = str($0, "to")
                if (to == "" || to == "model-switch") next
                n[name]++
                state[name, n[name]] = to
                at[name, n[name]] = str($0, "at")
                ev[name, n[name]] = str($0, "evidence")
            }
            END {
                for (name in tn)
                    for (i = 1; i <= tn[name]; i++)
                        printf "T%s%s%s%s\n", sep, name, sep, tail[name, i]
                for (name in n) {
                    last = state[name, n[name]]
                    since = at[name, n[name]]
                    for (i = n[name] - 1; i >= 1; i--) {
                        if (state[name, i] != last) break
                        since = at[name, i]
                    }
                    count = 0
                    for (i = 1; i <= n[name]; i++)
                        if (state[name, i] == last) count++
                    printf "S%s%s%s%s%s%s%s%d%s%s\n", sep, name, sep, last, \
                        sep, since, sep, count, sep, ev[name, n[name]]
                }
            }
        ' "$ROOT/$STATE_TRANSITIONS")
    fi

    # The hours ledger is read once for every row that has no pane; its last
    # valid line is the reading, aged against the command's one clock.
    if [ -f "$ROOT/$HOURS_LEDGER" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            if [[ $line =~ ^ts=([0-9]+)\ hours=([^ ]*)\ source=([^ ]*) ]]; then
                SESS_HOURS_TS=${BASH_REMATCH[1]}
                SESS_HOURS_VALUE=${BASH_REMATCH[2]}
                SESS_HOURS_SOURCE=${BASH_REMATCH[3]}
            fi
        done <"$ROOT/$HOURS_LEDGER"
    fi

    # A directory under .worktrees with no .git is not a worktree: git's
    # rev-parse walks up to this repo and answers its branch, which is what
    # worktree_branch's git fallback does. Read it once, not per row.
    root_branch=''
    if [ -d "$ROOT/.git" ] && [ -f "$ROOT/.git/HEAD" ]; then
        read -r head <"$ROOT/.git/HEAD" 2>/dev/null || true
        case "$head" in
            'ref: refs/heads/'*) root_branch=${head#'ref: refs/heads/'} ;;
        esac
    fi

    for wt in "$ROOT"/.worktrees/*; do
        if [ ! -d "$wt" ]; then
            continue
        fi
        name=${wt##*/}

        # Which of the row's files exist, from one directory read. A missing
        # path is a slow lookup on this FUSE mount while an existing one is
        # cached, and most rows have no refusal, slot record or hour record,
        # so probing them one by one costs seconds (#233).
        has_gh=0
        has_task=0
        has_result=0
        has_refusal=0
        has_slot=0
        has_hour=0
        for value in "$wt"/.*; do
            case "${value##*/}" in
                .supervisor-gh) has_gh=1 ;;
                .task.md) has_task=1 ;;
                .agent-result) has_result=1 ;;
                .refusal) has_refusal=1 ;;
                .supervisor-slot) has_slot=1 ;;
                .supervisor-hour) has_hour=1 ;;
            esac
        done

        # Each file is opened once. On this tree the worktree files live on a
        # FUSE mount where an open costs about as much as a whole small read,
        # so a second pass over .task.md is seconds per table (#233).
        branch=''
        gitdir=''
        has_git=0
        if [ -f "$wt/.git" ]; then
            has_git=1
            read -r gitdir <"$wt/.git" 2>/dev/null || true
            gitdir=${gitdir#gitdir: }
        elif [ -d "$wt/.git" ]; then
            has_git=1
            gitdir="$wt/.git"
        fi
        if [ -n "$gitdir" ] && [ -f "$gitdir/HEAD" ]; then
            read -r head <"$gitdir/HEAD" 2>/dev/null || true
            case "$head" in
                'ref: refs/heads/'*) branch=${head#'ref: refs/heads/'} ;;
            esac
        fi

        gh_branch=''
        gh_issue=''
        if [ "$has_gh" = 1 ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    branch=*)
                        [ -n "$gh_branch" ] || gh_branch=${line#branch=}
                        ;;
                    issue=*)
                        [ -n "$gh_issue" ] || gh_issue=${line#issue=}
                        ;;
                esac
            done <"$wt/$GH_STATE_FILE"
        fi

        # The brief's branch, issue and last generation in one pass; slot and
        # gh answers still win for the task, as slot_task_name reads them.
        task_branch=''
        task_base=''
        task_issue=''
        task_gen=''
        if [ "$has_task" = 1 ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    'Repo: '*)
                        if [ -z "$task_branch" ] &&
                            [[ $line == *'Branch: `'* ]]; then
                            line=${line#*'Branch: `'}
                            task_branch=${line%%'`'*}
                            # The brief names the base the branch left
                            # (`(based on `main`)`), which is what the done
                            # check compares against (#310); no second read.
                            case "$line" in
                                *'(based on `'*)
                                    line=${line#*'(based on `'}
                                    task_base=${line%%'`'*}
                                    ;;
                            esac
                        fi
                        ;;
                    '# Task: issue #'*)
                        if [ -z "$task_issue" ]; then
                            # The header carries the title after the number:
                            # `# Task: issue #17 — gui 1/5: ...`.
                            line=${line#'# Task: issue #'}
                            line=${line%%[!0-9]*}
                            [ -z "$line" ] || task_issue=$line
                        fi
                        ;;
                    generation=*)
                        line=${line#generation=}
                        case "$line" in
                            ''|*[!0-9]*) ;;
                            *)
                                if [ "$line" -ge 1 ]; then
                                    task_gen=$line
                                fi
                                ;;
                        esac
                        ;;
                esac
            done <"$wt/.task.md"
        fi

        if [ -z "$branch" ] && [ "$has_git" = 0 ]; then
            branch=$root_branch
        fi
        if [ -z "$branch" ]; then
            branch=$gh_branch
        fi
        if [ -z "$branch" ]; then
            branch=$task_branch
        fi
        SESS_BRANCH[$name]=${branch:-?}

        value=''
        check_value=''
        check_job_value=''
        commit_value=''
        commit_seen=0
        if [ "$has_result" = 1 ]; then
            # The state and the PR's check verdict (#320) in one read: the
            # loop no longer stops at state= because the checks line sits
            # after it. A value the tool does not know reads as no line. The
            # commit is read here too, first line wins like `grep -m1`, so the
            # done check needs no second pass over the file (#229).
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    state=*)
                        value=${line#state=}
                        value=${value%$'\r'}
                        ;;
                    checks=*)
                        check_value=${line#checks=}
                        check_value=${check_value%$'\r'}
                        ;;
                    checks_job=*)
                        check_job_value=${line#checks_job=}
                        check_job_value=${check_job_value%$'\r'}
                        ;;
                    commit=*)
                        if [ "$commit_seen" = 0 ]; then
                            commit_value=${line#commit=}
                            commit_seen=1
                        fi
                        ;;
                esac
            done <"$wt/$RESULT_FILE"
            case "$value" in
                done|blocked|failed) ;;
                *) value=unknown ;;
            esac
            case "$check_value" in
                pass|fail|pending) ;;
                *) check_value='' ;;
            esac
            # The job is named only for a failure, like status reads it.
            [ "$check_value" = fail ] || check_job_value=''
        fi
        SESS_RESULT[$name]=$value
        SESS_CHECKS[$name]=$check_value
        SESS_CHECKS_JOB[$name]=$check_job_value
        SESS_COMMIT[$name]=$commit_value
        SESS_COMMIT[$name]=$commit_value

        value=''
        if [ "$has_refusal" = 1 ]; then
            IFS= read -r value <"$wt/$REFUSAL_FILE" || true
            value=${value//$'\r'/}
        fi
        SESS_REFUSAL[$name]=$value

        # The slot record answers the task and its generation; a slot that was
        # never assigned falls back to the issue, then to the branch, which
        # slot_task_name reads in the same order.
        task=''
        generation=''
        task_seen=0
        gen_seen=0
        if [ "$has_slot" = 1 ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    task=*)
                        if [ "$task_seen" = 0 ]; then
                            task=${line#task=}
                            task_seen=1
                        fi
                        ;;
                    generation=*)
                        if [ "$gen_seen" = 0 ]; then
                            generation=${line#generation=}
                            gen_seen=1
                        fi
                        ;;
                esac
            done <"$wt/$SLOT_RECORD"
        fi
        if [ -z "$task" ]; then
            value=$gh_issue
            if [ -z "$value" ]; then
                value=$task_issue
            fi
            if [ -n "$value" ]; then
                task="issue-$value"
            fi
        fi
        SESS_TASK[$name]=$task
        SESS_BASE[$name]=$task_base
        if [ -z "$generation" ]; then
            generation=1
            if [ -n "$task_gen" ]; then
                generation=$task_gen
            fi
        fi
        SESS_GEN[$name]=$generation

        # The hour record's four fields, first line per key like hour_window's
        # sed; a missing or malformed record leaves them empty and the row
        # reports an unknown window.
        a=''
        b=''
        c=''
        d=''
        started_seen=0
        ends_seen=0
        started_epoch_seen=0
        ends_epoch_seen=0
        if [ "$has_hour" = 1 ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    started_at=*)
                        if [ "$started_seen" = 0 ]; then
                            a=${line#started_at=}
                            started_seen=1
                        fi
                        ;;
                    ends_at=*)
                        if [ "$ends_seen" = 0 ]; then
                            b=${line#ends_at=}
                            ends_seen=1
                        fi
                        ;;
                    started_epoch=*)
                        if [ "$started_epoch_seen" = 0 ]; then
                            c=${line#started_epoch=}
                            started_epoch_seen=1
                        fi
                        ;;
                    ends_epoch=*)
                        if [ "$ends_epoch_seen" = 0 ]; then
                            d=${line#ends_epoch=}
                            ends_epoch_seen=1
                        fi
                        ;;
                esac
            done <"$wt/$HOUR_FILE"
        fi
        SESS_HOUR_STARTED[$name]=$a
        SESS_HOUR_ENDS[$name]=$b
        SESS_HOUR_START_EPOCH[$name]=$c
        SESS_HOUR_ENDS_EPOCH[$name]=$d
    done
}

sessions_hours_ledger() {
    # sessions_hours_ledger NOW -> HOURS_* from the table's single read of the
    # hours ledger, aged against the one clock the command started with. 1
    # when the ledger has no usable reading, which is hours_read's empty
    # answer for the same file.
    local now=${1:-0}
    HOURS_VALUE=''
    HOURS_AGE=''
    HOURS_SOURCE=''
    HOURS_FRESH=0
    [ -n "$SESS_HOURS_VALUE" ] || return 1
    is_num "$SESS_HOURS_TS" || return 1
    HOURS_VALUE=$SESS_HOURS_VALUE
    HOURS_SOURCE=$SESS_HOURS_SOURCE
    HOURS_AGE=$((now - SESS_HOURS_TS))
    [ "$HOURS_AGE" -ge 0 ] || HOURS_AGE=0
    return 0
}

sessions_hours() {
    # sessions_hours NAME PANE NOW -> HOURS_* for one row. A pane is a live
    # observation and hours_read reads it without recording anything (#232);
    # every other row takes the table's ledger reading instead of a grep and
    # a date.
    local name=${1-} pane=${2-} now=${3:-0}
    if [ -n "$pane" ]; then
        hours_read "fb-$name" "$pane"
    else
        sessions_hours_ledger "$now"
    fi
}

sessions_hour_window() {
    # sessions_hour_window NAME NOW -> HOUR_* from the table's hour record, the
    # local-only path of hour_window without a date and four seds per row. The
    # account's window is still hour_window's when a live row has one, because
    # only it can compare the server's stamp with the record.
    local name=${1-} now=${2:-0}
    local started ends start_epoch ends_epoch local_ends=''
    HOUR_STARTED_AT=''
    HOUR_ENDS_AT=''
    HOUR_REMAINING=''
    HOUR_STATE=unknown
    HOUR_SOURCE=''
    HOUR_LOCAL_STARTED_AT=''
    HOUR_LOCAL_ENDS_AT=''
    HOUR_DISAGREE=0
    started=${SESS_HOUR_STARTED[$name]-}
    ends=${SESS_HOUR_ENDS[$name]-}
    start_epoch=${SESS_HOUR_START_EPOCH[$name]-}
    ends_epoch=${SESS_HOUR_ENDS_EPOCH[$name]-}
    is_num "$start_epoch" || start_epoch=$(hour_epoch "$started" || true)
    is_num "$ends_epoch" || ends_epoch=$(hour_epoch "$ends" || true)
    if is_num "$ends_epoch"; then
        local_ends=$ends_epoch
        [ -n "$started" ] ||
            started=$(hour_iso "${start_epoch:-$((ends_epoch - HOUR_SECONDS))}" || true)
        [ -n "$ends" ] || ends=$(hour_iso "$ends_epoch" || true)
        HOUR_LOCAL_STARTED_AT=$started
        HOUR_LOCAL_ENDS_AT=$ends
    fi
    if is_num "$local_ends"; then
        HOUR_SOURCE=local
        HOUR_STARTED_AT=$started
        HOUR_ENDS_AT=$ends
        if [ "$ends_epoch" -gt "$now" ]; then
            HOUR_STATE=active
            HOUR_REMAINING=$((ends_epoch - now))
        else
            HOUR_STATE=expired
            HOUR_REMAINING=0
        fi
    fi
    return 0
}

sessions() {
    # sessions [--json | --json-lines] [--phases 1,2,3] [--no-gh] [--source S]
    # -> one table over every fb-* session and every worktree, so a session
    # with no worktree is visible before gc reaps it. --json is a
    # serialization of the same rows: one array of objects, `[]` when empty.
    # --json-lines is the same read as a stream, one JSON object per line: a
    # `row` per session from the file-only fields, then a `patch` per slow
    # field as it is read, then a `done` summary. printf flushes, so a reader
    # paints the rows before the slow reads finish (#240).
    local no_gh=0 json=0 json_lines=0 want_phases=0 phases='' p1=1 p2=1 p3=1
    local name wt tree worktree running state idle activity now idle_secs pid
    local watcher wake_lock result branch pr prs="" slug="" tmux total=0 live=0 trees=0
    local pane hours model_name model_hours model_show rule block tr_phrase tr_json stop_row
    local check_state check_job
    local finished=no finished_count=0 source=pane acct=0 acct_done=0
    local warm=no warm_show=no warm_count=0
    local slot_row task_row task_p1 gen_row
    local names=() x first=1 started done_checks=0
    local j_name j_source j_worktree j_result j_checks j_job j_task j_gen
    local j_hours j_age j_hsrc j_hour j_branch j_model j_mname j_mhours
    local j_watcher j_wake j_idle j_state j_since j_attempts j_phrase
    local j_verdict j_reason j_pr b
    local -A live_set=()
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
            -h|--help) usage; exit 0 ;;
            *) die "sessions: unsupported argument: $1" ;;
        esac
    done
    if [ "$json" = 1 ] && [ "$json_lines" = 1 ]; then
        die 'sessions: --json and --json-lines are exclusive'
    fi
    if [ "$want_phases" = 1 ] && [ "$json_lines" = 0 ]; then
        die 'sessions: --phases needs --json-lines'
    fi
    if [ "$want_phases" = 1 ]; then
        case "$phases" in *1*) ;; *) p1=0 ;; esac
        case "$phases" in *2*) ;; *) p2=0 ;; esac
        case "$phases" in *3*) ;; *) p3=0 ;; esac
    fi
    source_arg sessions "$source"
    started=$(date +%s)
    now=$started
    # tmux is phase 2's runtime: a phase-1 read must not even look for it.
    tmux=''
    [ "$p2" = 0 ] || tmux=$(tmux_bin 2>/dev/null || true)

    # A session with no worktree is only visible through tmux, so the name
    # list is phase 2's when phase 2 runs and the worktrees alone otherwise.
    if [ "$p2" = 1 ]; then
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

    if [ ${#names[@]} -eq 0 ]; then
        if [ "$json" = 1 ]; then
            printf '[]\n'
        elif [ "$json_lines" = 1 ]; then
            printf '{"type": "done", "sessions": 0, "seconds": %s}\n' \
                "$(($(date +%s) - started))"
        else
            note 'no sessions'
        fi
        return 0
    fi
    mapfile -t names < <(printf '%s\n' "${names[@]}" | LC_ALL=C sort)

    # One pass for the per-row files, before any row is printed: the row loop
    # then reads the table instead of calling a helper per field (#233).
    sessions_table

    # One gh call for every branch, instead of one per row: phase 3, and the
    # only place this command asks the network for the PR column.
    if [ "$p3" = 1 ] && [ "$no_gh" = 0 ]; then
        slug=$(repo_slug || true)
        if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            prs=$("${GH_BIN:-gh}" pr list -R "$slug" --state open \
                --json headRefName,url --jq '.[] | "\(.headRefName) \(.url)"' \
                2>/dev/null || true)
        fi
    fi

    if [ "$json_lines" = 1 ]; then
        :
    elif [ "$json" = 1 ]; then
        printf '[\n'
    elif [ -n "$prs" ]; then
        printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-24s %-40s %-32s %s %-30s %s\n' \
            NAME STATE IDLE WATCHER WORKTREE RESULT CHECK BRANCH PR MODEL WAKE WARM HOURS
    else
        printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-40s %-32s %s %-30s %s\n' \
            NAME STATE IDLE WATCHER WORKTREE RESULT CHECK BRANCH MODEL WAKE WARM HOURS
    fi

    for name in "${names[@]}"; do
        wt="$ROOT/.worktrees/$name"
        total=$((total + 1))
        idle_secs=""
        pr=""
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
            # The ledger reading; a live pane upgrades it in phase 2.
            if sessions_hours "$name" '' "$now"; then
                if [ "$HOURS_FRESH" = 1 ]; then
                    hours=$HOURS_VALUE
                else
                    hours="$HOURS_VALUE age=$(hours_age_label "$HOURS_AGE")"
                fi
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
                printf '{"type": "row", "name": %s, "source": %s, "worktree": %s, "result": %s, "checks": %s, "checks_job": %s, "slot": %s, "task": %s, "generation": %s, "hours": {"value": %s, "age_seconds": %s, "source": %s}}\n' \
                    "$j_name" "$j_source" "$j_worktree" "$j_result" \
                    "$j_checks" "$j_job" "$b" "$j_task" "$j_gen" \
                    "$j_hours" "$j_age" "$j_hsrc"
            fi
        fi

        # Phase 2: the local runtime. tmux for a live row; the branch, watcher,
        # wake lock and model come from the table's one pass (#230, #231).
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
            if [ -n "${live_set[$name]-}" ]; then
                running=yes
                live=$((live + 1))
                # The hold is the marker plus a live session: the marker alone
                # is run evidence, not a slot anyone is keeping.
                if [ "$tree" = yes ] && warm_marked "$wt"; then
                    warm=yes
                    warm_count=$((warm_count + 1))
                fi
                # One classification, read for both the state and the rule:
                # the same capture session_state made before, and the rule is
                # what the transition ledger records as its evidence (#261).
                block=$(classify_state "$name" "$REFUSAL_WINDOW" "$source")
                state=$(evidence_field "$block" state)
                rule=$(evidence_field "$block" rule)
                # A finished run whose TUI is still alive holds a vendor slot.
                # The count is what a refused start points at; gc frees it.
                # A done whose PR checks failed, or are still pending, is a
                # row that needs a look, not a finished one: it is kept out
                # of the finished set (#320). Pending is never pass.
                case "$check_state" in
                    fail|pending) ;;
                    *)
                        if state_is_terminal "$state"; then
                            finished=yes
                            finished_count=$((finished_count + 1))
                        fi
                        ;;
                esac
                # A finished run has no idle time, even while its TUI process
                # is still alive: null in JSON, `-` in the table, no idle on
                # the card.
                if ! state_is_terminal "$state"; then
                    activity=$(session_activity "$name" 2>/dev/null || true)
                    if is_num "$activity"; then
                        idle_secs=$((now - activity))
                        [ "$idle_secs" -ge 0 ] || idle_secs=0
                        idle="${idle_secs}s"
                    fi
                fi
                # The live pane is read for an hours line; a row whose session
                # is not running, or whose pane carries none, falls back to the
                # ledger and says how old that reading is (#108).
                pane=$("$tmux" capture-pane -p -t "fb-$name" -S "-$HOURS_WINDOW" 2>/dev/null || true)
            elif [ "$tree" = yes ]; then
                state=${SESS_RESULT[$name]-}
                [ -n "$state" ] || state=stopped
                [ -z "${SESS_REFUSAL[$name]-}" ] || state=refused
            else
                state=-
            fi
            if sessions_hours "$name" "$pane" "$now"; then
                if [ "$HOURS_FRESH" = 1 ]; then
                    hours=$HOURS_VALUE
                else
                    hours="$HOURS_VALUE age=$(hours_age_label "$HOURS_AGE")"
                fi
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
                json_nullable_str_into j_state "$state"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "state", "value": %s}\n' \
                    "$j_name" "$j_state"
                json_nullable_num_into j_idle "$idle_secs"
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "idle_seconds", "value": %s}\n' \
                    "$j_name" "$j_idle"
                b=false
                [ "$finished" = yes ] && b=true
                printf '{"type": "patch", "name": %s, "phase": 2, "field": "finished", "value": %s}\n' \
                    "$j_name" "$b"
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
        if [ "$p2" = 1 ]; then
            if [ "$running" = yes ]; then
                transition_observe "$name" "fb-$name" "$state" "$rule"
            fi
            # Both JSON shapes print these, so the table path pays one ledger
            # pass per live row (inside transition_observe) and reads nothing
            # back. --json-lines patches them like every other phase-2 field,
            # because its phases have to merge into the --json row.
            if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
                # A live row just observed may have appended a transition, so
                # it reads the ledger back; every other row takes the table's
                # one pass, tail lines included.
                if [ "$running" = yes ]; then
                    transition_summary "$name"
                    transition_tail_json_into tr_json "$name" 3
                else
                    TRANSITION_LAST=${SESS_TRANS_LAST[$name]-}
                    TRANSITION_SINCE=${SESS_TRANS_SINCE[$name]-}
                    TRANSITION_ATTEMPTS=${SESS_TRANS_ATTEMPTS[$name]-}
                    TRANSITION_EVIDENCE=${SESS_TRANS_EVIDENCE[$name]-}
                    transition_tail_json_into tr_json "$name" 3 \
                        "${SESS_TRANS_LINES[$name]-}"
                fi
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

        # Phase 3: the one expensive git call for the stalled overlay, then the
        # network. The branch is a phase-2 read, but a bare `--phases 3` needs
        # it to match a PR, so it is read here when phase 2 did not run.
        if [ "$p3" = 1 ]; then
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
                        if [ -n "$(git -C "$wt" status --short 2>/dev/null || true)" ]; then
                            state=stalled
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
            if [ -n "$prs" ] && [ "$branch" != '-' ]; then
                pr=$(printf '%s\n' "$prs" |
                    awk -v b="$branch" '$1 == b { print $2; exit }')
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_pr "$pr"
                hour_window_json_into j_hour
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr", "value": %s}\n' \
                    "$j_name" "$j_pr"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "hour", "value": %s}\n' \
                    "$j_name" "$j_hour"
            fi
        fi

        # A warm row names the boundary it is kept to. `-` is an unknown
        # window, not an open one: gc --keep-warm skips that row rather than
        # stopping it on a guess.
        if [ "$warm" = yes ]; then
            warm_show="yes until=${HOUR_ENDS_AT:--}"
        else
            warm_show=no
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
            json_nullable_str_into j_hours "$HOURS_VALUE"
            json_nullable_num_into j_age "$HOURS_AGE"
            json_nullable_str_into j_hsrc "$HOURS_SOURCE"
            hour_window_json_into j_hour
            json_nullable_str_into j_since "$TRANSITION_SINCE"
            json_nullable_num_into j_attempts "$TRANSITION_ATTEMPTS"
            json_nullable_str_into j_phrase "$tr_phrase"
            b=false
            [ "$finished" = yes ] && b=true
            printf '  {\n'
            printf '    "name": %s,\n' "$j_name"
            printf '    "state": %s,\n' "$j_state"
            printf '    "source": %s,\n' "$j_source"
            printf '    "idle_seconds": %s,\n' "$j_idle"
            printf '    "finished": %s,\n' "$b"
            b=false
            [ "$warm" = yes ] && b=true
            printf '    "warm": %s,\n' "$b"
            b=false
            [ "$slot_row" = yes ] && b=true
            printf '    "slot": %s,\n' "$b"
            printf '    "task": %s,\n' "$j_task"
            printf '    "generation": %s,\n' "$j_gen"
            printf '    "watcher": %s,\n' "$j_watcher"
            printf '    "wake_lock": %s,\n' "$j_wake"
            printf '    "model": {\n'
            printf '      "name": %s,\n' "$j_mname"
            printf '      "hours": %s\n' "$j_mhours"
            printf '    },\n'
            printf '    "worktree": %s,\n' "$j_worktree"
            printf '    "result": %s,\n' "$j_result"
            printf '    "checks": %s,\n' "$j_checks"
            printf '    "checks_job": %s,\n' "$j_job"
            printf '    "result_check": %s,\n' "$j_verdict"
            printf '    "result_check_reason": %s,\n' "$j_reason"
            printf '    "branch": %s,\n' "$j_branch"
            printf '    "pr": %s,\n' "$j_pr"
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
            printf '    "phrase": %s\n' "$j_phrase"
            printf '  }'
        elif [ "$json_lines" = 0 ]; then
            if [ -n "$prs" ] && [ "$branch" != '-' ]; then
                [ -n "$pr" ] || pr=-
                printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-24s %-40s %-32s %s %-30s %s\n' \
                    "$name" "$state" "$idle" "$watcher" "$worktree" "$result" \
                    "${check_val:--}" "$branch" "$pr" "$model_show" \
                    "${wake_lock:--}" "$warm_show" "$hours"
            else
                printf '%-22s %-9s %-8s %-9s %-9s %-9s %-20s %-40s %-32s %s %-30s %s\n' \
                    "$name" "$state" "$idle" "$watcher" "$worktree" "$result" \
                    "${check_val:--}" "$branch" "$model_show" \
                    "${wake_lock:--}" "$warm_show" "$hours"
            fi
        fi
    done

    if [ "$json" = 1 ]; then
        printf '\n]\n'
    elif [ "$json_lines" = 1 ]; then
        printf '{"type": "done", "sessions": %s, "seconds": %s}\n' \
            "$total" "$(($(date +%s) - started))"
    else
        printf 'sessions=%s running=%s worktrees=%s orphans=%s finished=%s warm=%s\n' \
            "$total" "$live" "$trees" "$((total - trees))" "$finished_count" \
            "$warm_count"
        # A result whose check verdict is not pass is named beside the table:
        # the result column keeps its width, and the line is what says the row
        # needs a look rather than reading as a finished run (#320).
        for name in "${names[@]}"; do
            check_state=${SESS_CHECKS[$name]-}
            case "$check_state" in
                fail|pending) ;;
                *) continue ;;
            esac
            printf 'checks=%s name=%s job=%s\n' "$check_state" "$name" \
                "${SESS_CHECKS_JOB[$name]:--}"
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
    fi
}
hours() {
    # hours [NAME] [--source pane|account] [--json] -> the remaining hour
    # budget. The default source is a live pane and stays the default until
    # the account reader is proven in the field: the welcome panel's
    # `N/M hours remaining` wins over the footer fraction next to the model,
    # and a pane that shows neither (or no live session at all) is unknown
    # with exit 2. --source account asks the account API instead (#124), so
    # the figure is the account's and needs no session.
    local name="" json=0 want=pane tmux="" session="" pane="" value="" source=''
    local age='' agedisp='-' note_account='' extra=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            --source)
                case "${2:-}" in
                    pane|account) want=$2 ;;
                    *) die 'hours: --source must be pane or account' ;;
                esac
                shift 2
                ;;
            -h|--help) usage; exit 0 ;;
            -*) die "hours: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "hours: at most one NAME"
                name=$1; shift
                ;;
        esac
    done
    if [ -n "$name" ]; then
        valid_name "$name" || die "hours: invalid name"
        session="fb-$name"
    fi

    if [ "$want" = account ]; then
        if account_read; then
            if [ "$json" = 1 ]; then
                printf '{"hours":%s,"session":null,"age":null,"source":"account","remaining":%s,"limit":%s,"reset_at":%s}\n' \
                    "$(json_str "$ACCOUNT_HOURS")" "$ACCOUNT_REMAINING" \
                    "$ACCOUNT_LIMIT" "$(json_nullable_str "$ACCOUNT_RESET")"
            else
                note "hours=$ACCOUNT_HOURS reset=${ACCOUNT_RESET:--} session=- source=account"
            fi
            return 0
        fi
        if [ "$ACCOUNT_STATE" = unauthorized ]; then
            # The server answered and said no: the token is expired or
            # revoked, which is a fixable thing rather than an unknown figure.
            if [ "$json" = 1 ]; then
                printf '{"hours":null,"session":null,"age":null,"source":"account","status":"unauthorized","remaining":null,"limit":null,"reset_at":null}\n'
            else
                note 'hours=unknown session=- source=account status=unauthorized'
                note "hint=log in again with the Freebuff client to refresh $(account_credentials_file)"
            fi
            exit 2
        fi
        # No verdict from the server (no token, no curl, a timeout, a body
        # without figures): the pane is still an observation, so name the
        # state and read it as the default source does.
        note_account=$ACCOUNT_STATE
    fi

    tmux=$(tmux_bin 2>/dev/null || true)
    [ -n "$session" ] || session=$(live_sessions | head -n 1)

    if [ -n "$tmux" ] && [ -n "$session" ] &&
        "$tmux" has-session -t "$session" 2>/dev/null; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        value=$(hours_panel "$pane")
        if [ -n "$value" ]; then
            source=panel
        else
            value=$(hours_footer "$pane")
            [ -z "$value" ] || source=footer
        fi
        # The age is the time since tmux last saw activity, the last moment
        # the pane could have changed: the reading is at least that old. A
        # session that cannot report its activity has no age, not a zero.
        age=$(idle_seconds "${session#fb-}" 2>/dev/null || true)
        [ -z "$age" ] || agedisp="${age}s"
        [ -z "$note_account" ] || extra=$(printf ',"account":%s' "$(json_str "$note_account")")
        if [ -z "$value" ]; then
            if [ "$json" = 1 ]; then
                printf '{"hours":null,"session":%s,"age":%s,"source":null,"remaining":null,"limit":null,"reset_at":null%s}\n' \
                    "$(json_nullable_str "$session")" "$(json_nullable_num "$age")" "$extra"
            else
                [ -z "$note_account" ] || note "account=$note_account"
                note "hours=unknown session=$session age=$agedisp source=none"
            fi
            exit 2
        fi
        if [ "$json" = 1 ]; then
            printf '{"hours":%s,"session":%s,"age":%s,"source":%s,"remaining":null,"limit":null,"reset_at":null%s}\n' \
                "$(json_str "$value")" "$(json_str "$session")" \
                "$(json_nullable_num "$age")" "$(json_str "$source")" "$extra"
        else
            [ -z "$note_account" ] || note "account=$note_account"
            note "hours=$value session=$session age=$agedisp source=$source"
        fi
        return 0
    fi

    # No live pane: the tool cannot invent a number it has not read.
    [ -z "$note_account" ] || extra=$(printf ',"account":%s' "$(json_str "$note_account")")
    if [ "$json" = 1 ]; then
        printf '{"hours":null,"session":null,"age":null,"source":null,"remaining":null,"limit":null,"reset_at":null%s}\n' "$extra"
    else
        [ -z "$note_account" ] || note "account=$note_account"
        note 'hours=unknown'
    fi
    exit 2
}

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
            -h|--help) usage; exit 0 ;;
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
        note_account=$ACCOUNT_STATE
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

