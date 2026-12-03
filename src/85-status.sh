# ---- status ----
# The status view: the launch helpers it reads and its own JSON emitter.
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
            refusal_kind=*)
                [ -z "${line#refusal_kind=}" ] ||
                    printf 'explain: refusal_kind=%s\n' "${line#refusal_kind=}"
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
            reason=*) printf 'explain: reason=%s\n' "${line#reason=}" ;;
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
            -h|--help) usage_for status; exit 0 ;;
            -*) die "status: unsupported argument: $1" ;;
            *) name=$1; shift ;;
        esac
    done
    # A bare `status` answers with the live set instead of a usage error
    # (#559): one live session is rendered as its own status, several are
    # named so the caller can pick one, and none says so. The JSON reader
    # gets the same answer as an object.
    if [ -z "$name" ]; then
        local live_names live_count names_json='' jn
        live_names=$(live_sessions | sed 's/^fb-//' | LC_ALL=C sort)
        live_count=$(printf '%s\n' "$live_names" | grep -c . || true)
        if [ "$live_count" = 0 ]; then
            if [ "$json" = 1 ]; then
                printf '{"active": 0, "names": [], "account": {"slots": %s}}\n' \
                    "$(slots_json)"
            else
                note 'status: no live sessions'
            fi
            exit 0
        elif [ "$live_count" = 1 ]; then
            name=$live_names
        else
            if [ "$json" = 1 ]; then
                while IFS= read -r jn; do
                    [ -n "$jn" ] || continue
                    json_str_into jn "$jn"
                    names_json="${names_json:+$names_json, }$jn"
                done <<<"$live_names"
                printf '{"active": %s, "names": [%s], "account": {"slots": %s}}\n' \
                    "$live_count" "$names_json" "$(slots_json)"
            else
                while IFS= read -r jn; do
                    [ -n "$jn" ] || continue
                    printf 'name=%s\n' "$jn"
                done <<<"$live_names"
                printf 'status: NAME is required; choose one of the live sessions above\n' >&2
            fi
            exit 0
        fi
    fi
    valid_name "$name" || die "status: invalid name"
    case "$lines" in
        ''|*[!0-9]*) die "status: --lines must be a number" ;;
    esac
    is_num "$window" || die "status: --window must be a number"
    source_arg status "$source"

    local wt="$ROOT/.worktrees/$name" branch session tmux running=0 tty mode=unknown stty out
    local state rstate="" pane="" idle="" sstate="" last_commit dirty=no watcher=""
    local root="" root_word=clean root_behind=''
    local slot_flag=no task_name task_gen
    local wake_lock="" hours="" model model_name="" model_hours=""
    local result_pr="" result_commit="" result_tests="" result_checks=""
    local result_check_job="" prs="" pr_json=null
    local result_pr="" result_commit="" result_tests="" prs="" pr_json=null
    local pr_state="" pr_asked=0 slug="" pr_mergeable=""
    local check_val="" check_reason=""
    local record_name="" record_duration="" record_bytes="" record_parts=""
    local evidence="" ev_rule="" ev_reason="" ev_matched="" ev_lines="" ev_sha="" ev_scans="" ev_source=""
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
    # The result file's own word, kept before a merged PR can overwrite the
    # state below: `result_state` is what the agent wrote, not what the PR
    # says, and it stays null when nothing was written (#398).
    [ ! -f "$wt/$RESULT_FILE" ] || rstate=$state
    # The branch's newest PR, merged or closed as well as open (#398). It is
    # read here because a merged PR is what ends the run: the state line below
    # says done, the way `sessions` does, so a supervisor polling this row can
    # stop the session instead of waiting out the rest of its hour. --no-gh
    # asks the local ancestry instead and spends no network.
    if [ "$no_gh" = 0 ]; then
        slug=$(repo_slug || true)
        if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            pr_asked=1
            pr_state_gh "$branch"
            pr_state=$PR_STATE
            pr_mergeable=$PR_MERGEABLE
            if [ -n "$PR_NUMBER" ]; then
                prs="pr=#$PR_NUMBER $PR_URL $PR_TITLE"
                pr_json=$(pr_json_array "$prs")
            fi
        fi
    fi
    # The probe schedule's own health (#544) is read from the same account
    # answer: one `gh run list` for the newest vendor-probe run, so a detector
    # that stopped firing is visible where the hours are. A repo with no gh
    # prints no line instead of guessing fresh, and --no-gh spends nothing.
    if [ "$no_gh" = 0 ]; then
        probe_run_read "$slug"
    fi
    if [ -z "$pr_state" ] && ! state_is_terminal "$state" &&
        pr_merged_local "$wt" "$(finish_base_name "$wt")"; then
        pr_state=merged
    fi
    if [ "$pr_state" = merged ] && ! state_is_terminal "$state"; then
        state=done
    fi
    # The word a reader sees is the table's (src/15-model.sh): a state no row
    # names prints as `unknown` instead of a word nobody defined, so this is
    # the one terminal text and no second list here (#496).
    state=$(model_state_word "$state")
    watcher=$(watcher_state "$wt")
    wake_lock=$(wake_lock_state "$wt")
    # What became of a steer that was queued here (#537): this read settles it,
    # so `queued=pending` is the one state that still needs a look elsewhere.
    queued_settle "$name" || true
    # The model is what start recorded at launch, the same evidence the wake
    # lock is: a run that chose none has no line and prints no field (#136).
    model=$(model_state "$wt")
    model_name=${model%%$'\t'*}
    model_hours=${model#*$'\t'}
    # The root checkout (#342, #402): its uncommitted paths and its distance
    # from its own origin ref, read once and shared by both views. A read path
    # never fetches, so a stale ref is reported as the last fetch left it and
    # a checkout that is level says nothing.
    root=$(root_state)
    root_word=${root%% *}
    case "$root" in
        behind*)
            root_behind=${root#behind n=}
            root_behind=${root_behind%% *}
            ;;
    esac
    if [ "$json" = 0 ]; then
        printf 'state=%s\n' "$state"
        [ "$root" = clean ] || printf 'root=%s\n' "$root"
        printf 'watcher=%s\n' "$watcher"
        [ -z "$wake_lock" ] || printf 'wake_lock=%s\n' "$wake_lock"
        [ -z "$QUEUED_VERDICT" ] ||
            printf 'queued=%s text=%s\n' "$QUEUED_VERDICT" "$QUEUED_TEXT"
        [ -z "$model_name" ] ||
            printf 'model=%s hours=%s\n' "$model_name" "$model_hours"
    fi
    if [ -f "$wt/$RESULT_FILE" ]; then
        result_pr=$(result_key "$wt/$RESULT_FILE" pr)
        result_commit=$(result_key "$wt/$RESULT_FILE" commit)
        result_tests=$(result_key "$wt/$RESULT_FILE" tests)
        # The PR's check verdict (#320): a done run says whether CI agreed,
        # and names the job that did not. `checks=none` says GitHub created
        # no run for the head, which the brief names as its own state
        # (#543). No checks= line is every result written before this, and
        # it prints nothing, exactly as it used to.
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
    # A cast a long session rotated is several files; the count is printed
    # only when it is more than one, so the usual line is unchanged (#538).
    record_parts=$RECORD_PARTS
    # The project-wide disk report (#182) is not this row's: walking every
    # worktree's cast was 4.7 s of one `status` on a hundred of them, so this
    # read never pays it (#450). `recordings` is the one read that reports the
    # total, in one pass. The key stays for the shape and says null, which is
    # already the "not read" value these objects use.
    if [ "$json" = 0 ] && [ -n "$record_name" ]; then
        printf 'record=%s duration=%s bytes=%s%s\n' \
            "$record_name" "${record_duration:--}" "${record_bytes:--}" \
            "$( [ -z "$record_parts" ] || printf ' parts=%s' "$record_parts")"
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
            # A row with no session names how long the wave's spacing asks
            # the next launch to wait (#401): the gap is the account's, not
            # this run's, but the row is where an operator looks before
            # starting one.
            if launch_gap_read "$(launch_gap_default)"; then
                printf 'launch_gap=%ss\n' "$LAUNCH_GAP_SECS"
            fi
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
    # ledger's last line with its age and the source it came from. A live read
    # is what this run observed; a cached one is never printed without that
    # age, and a pane's own drawing is never printed as the account's pool
    # (#108, #393).
    if hours_read "$session" "$pane"; then
        hours="hours=$(hours_read_cell)"
        # A figure from before the window moved is named, not printed as
        # the budget there is (#384).
        if [ "${HOURS_FRESH:-0}" != 1 ] && [ "${HOURS_STALE:-0}" = 1 ]; then
            hours+=" stale=yes"
        fi
    else
        hours='hours=-'
    fi
    if [ "$json" = 0 ]; then
        printf '%s\n' "$hours"
        # The strike is the day's risk and the launch path already refuses on
        # it, so it is named where the hours reading is read (#388).
        if strike_read; then
            printf 'strike=%s reset=%s\n' "$STRIKE_COUNT" "${STRIKE_RESET:--}"
        fi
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
        # The day's detector is named beside the hours it does not spend
        # (#544): a schedule that stopped firing is silent otherwise.
        probe_run_note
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
        # The PR was read above, where the state line could use it. --no-gh
        # still names the local answer it found, so a merged row is named with
        # or without gh.
        if [ "$json" = 0 ]; then
            if [ -n "$prs" ]; then
                printf '%s\n' "$prs"
            elif [ "$pr_asked" = 1 ]; then
                printf 'pr=none\n'
            fi
        fi
    fi
    if [ "$json" = 0 ] && [ -n "$pr_state" ]; then
        printf 'pr_state=%s\n' "$pr_state"
    fi
    # A PR GitHub cannot build a merge commit for (#406) prints its merge
    # state beside the PR line: no pull_request run is created for it, so
    # `gh pr checks` would answer "no checks reported" forever. UNKNOWN is
    # GitHub still computing the merge, which is not a conflict and prints
    # nothing, and --no-gh leaves the field empty rather than guessing.
    if [ "$json" = 0 ] && [ -n "$pr_mergeable" ]; then
        printf 'pr_mergeable=%s\n' "$pr_mergeable"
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
    ev_reason=$(evidence_field "$evidence" reason)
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
    printf '  "root": %s,\n' "$(json_str "$root_word")"
    printf '  "root_behind": %s,\n' "$(json_nullable_num "$root_behind")"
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
    printf '  "parts": %s,\n' "$(json_nullable_num "$record_parts")"
    printf '  "cast_total_bytes": null,\n'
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
    printf '  "queued": %s,\n' "$(json_nullable_str "$QUEUED_VERDICT")"
    printf '  "queued_text": %s,\n' "$(json_nullable_str "$QUEUED_TEXT")"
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
    printf '  "probe": %s,\n' "$(probe_run_json)"
    printf '  "account": {"slots": %s},\n' "$(slots_json)"
    printf '  "commit": %s,\n' "$(json_nullable_str "$last_commit")"
    printf '  "dirty": %s,\n' "$([ "$dirty" = yes ] && printf true || printf false)"
    printf '  "pr": %s,\n' "$pr_json"
    printf '  "pr_state": %s,\n' "$(json_nullable_str "$pr_state")"
    printf '  "pr_mergeable": %s,\n' "$(json_nullable_str "$pr_mergeable")"
    printf '  "evidence": {\n'
    printf '    "source": %s,\n' "$(json_nullable_str "$ev_source")"
    printf '    "rule": %s,\n' "$(json_nullable_str "$ev_rule")"
    printf '    "reason": %s,\n' "$(json_nullable_str "$ev_reason")"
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
    return 0
}

# ---- the launch evidence report (#577) ----
# The spacing precaution (#401) needs evidence before anyone can say whether
# the vendor spaces launches, and the machine already keeps it: the root's
# `.supervisor-launch` names the last proven launch, each worktree's
# `.supervisor.log` records every proven send, and a refusal that ended a run
# leaves its sentence in `.refusal`. This report joins those records; it never
# calls the vendor, never writes, and carries no brief text.
launch_report_rows() {
    # launch_report_rows -> one line per proven launch, oldest first:
    # EPOCH<TAB>AT<TAB>NAME<TAB>WORKTREE, with an empty WORKTREE for a launch
    # the root record knows and no worktree log does. A row needs a readable
    # epoch: a record that cannot say when it happened cannot be spaced
    # against anything, so it is skipped rather than guessed.
    local file wt line at name epoch
    {
        for file in "$ROOT"/.worktrees/*/.supervisor.log; do
            [ -f "$file" ] || continue
            wt=${file%/.supervisor.log}
            while IFS= read -r line; do
                case "$line" in
                    'launch=proven '*) ;;
                    *) continue ;;
                esac
                at=$(printf '%s\n' "$line" |
                    sed -n 's/^launch=proven at=\([^ ]*\) .*$/\1/p')
                name=$(printf '%s\n' "$line" |
                    sed -n 's/^launch=proven at=[^ ]* name=\(.*\)$/\1/p')
                [ -n "$at" ] || continue
                epoch=$(hour_epoch "$at" 2>/dev/null || true)
                is_num "$epoch" || continue
                printf '%s\t%s\t%s\t%s\n' "$epoch" "$at" "${name:-${wt##*/}}" "$wt"
            done <"$file"
        done
        # The root ledger is the wave's clock and outlives the worktree, so a
        # launch whose worktree is gone still has a row. Two records of the
        # same launch are one row: the sort below drops the duplicates.
        file="$ROOT/$LAUNCH_FILE"
        if [ -f "$file" ]; then
            epoch=$(result_key "$file" epoch)
            at=$(result_key "$file" at)
            name=$(result_key "$file" name)
            if is_num "$epoch" && [ -n "$at" ]; then
                printf '%s\t%s\t%s\t%s\n' "$epoch" "$at" "${name:--}" ''
            fi
        fi
    } | sort -t$'\t' -k1,1n | awk -F'\t' '
        # One row per (epoch, name): the worktree log is the richer record, so
        # its path wins when the root ledger repeats the launch without one.
        {
            key = $1 "\037" $3
            if (!(key in seen)) {
                seen[key] = 1
                order[++n] = key
            }
            if ($4 != "" || !(key in wt)) wt[key] = $4
            at[key] = $2
            epoch[key] = $1
            name[key] = $3
        }
        END {
            for (i = 1; i <= n; i++) {
                key = order[i]
                printf "%s\t%s\t%s\t%s\n", epoch[key], at[key], name[key], wt[key]
            }
        }'
}

launch_gap() {
    # launch-gap [--json] -> the launch history the machine already recorded:
    # one row per proven launch, oldest first, with the seconds since the
    # previous proven launch and the model and refusal when the records have
    # them. A read-only view (#577): it types nothing, spends no launch, and
    # touches no account. `launches=0` is a machine with no record, not an
    # error, and the JSON is the same rows plus the count.
    local json=0 epochs=() ats=() names=() wts=() prev='' count=0
    local epoch at name wt model refusal interval gap i
    local first=1
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            -h|--help) usage_for launch-gap; exit 0 ;;
            *) die "launch-gap: unsupported argument: $1" ;;
        esac
    done
    while IFS=$'\t' read -r epoch at name wt; do
        [ -n "$epoch" ] || continue
        epochs+=("$epoch")
        ats+=("$at")
        names+=("$name")
        wts+=("$wt")
    done <<<"$(launch_report_rows)"
    count=${#epochs[@]}
    gap=$(launch_gap_default)
    if [ "$json" = 1 ]; then
        printf '{"count": %s, "gap": %s, "launches": [' \
            "$count" "$(json_nullable_num "$gap")"
        for i in "${!epochs[@]}"; do
            epoch=${epochs[$i]}
            at=${ats[$i]}
            name=${names[$i]}
            wt=${wts[$i]}
            interval=''
            if [ -n "$prev" ]; then
                interval=$((epoch - prev))
            fi
            prev=$epoch
            model=''
            refusal=''
            if [ -n "$wt" ] && [ -d "$wt" ]; then
                model=$(model_state "$wt" | cut -f1)
                refusal=$(refusal_recorded "$wt")
            fi
            [ "$first" = 1 ] || printf ', '
            first=0
            printf '{"at": %s, "interval": %s, "name": %s, "model": %s, "refusal": %s}' \
                "$(json_nullable_str "$at")" \
                "$(json_nullable_num "$interval")" \
                "$(json_nullable_str "$name")" \
                "$(json_nullable_str "$model")" \
                "$(json_nullable_str "$refusal")"
        done
        printf ']}\n'
        return 0
    fi
    if [ "$count" -eq 0 ]; then
        printf 'launches=0\n'
        return 0
    fi
    for i in "${!epochs[@]}"; do
        epoch=${epochs[$i]}
        at=${ats[$i]}
        name=${names[$i]}
        wt=${wts[$i]}
        interval='-'
        if [ -n "$prev" ]; then
            interval=$((epoch - prev))
        fi
        prev=$epoch
        model='-'
        refusal='-'
        if [ -n "$wt" ] && [ -d "$wt" ]; then
            model=$(model_state "$wt" | cut -f1)
            refusal=$(refusal_recorded "$wt")
            [ -n "$model" ] || model='-'
            [ -n "$refusal" ] || refusal='-'
        fi
        printf 'launch at=%s interval=%s name=%s model=%s refusal=%s\n' \
            "$at" "$interval" "$name" "$model" "$refusal"
    done
    printf 'launches=%s gap=%ss\n' "$count" "$gap"
    return 0
}
