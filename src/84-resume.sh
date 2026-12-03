# ---- resume ----
# The way back into a tree that was stopped before it finished: the same
# worktree on the same branch, appending to the same .supervisor.log, with no
# new worktree and no new branch (#169).
worktree_has_own_commits() {
    # worktree_has_own_commits WORKTREE -> 0 when HEAD carries a commit the
    # base it was cut from does not. The base is the one .task.md records; a
    # custom brief names none, so main and origin/main are the fallback and a
    # tree with neither is treated as having its own work rather than being
    # called empty on a guess.
    local wt=$1 base count candidate
    base=$(launch_base "$wt")
    if [ -z "$base" ]; then
        for candidate in main origin/main; do
            if git -C "$wt" rev-parse --verify --quiet "$candidate^{commit}" >/dev/null 2>&1; then
                base=$candidate
                break
            fi
        done
    fi
    [ -n "$base" ] || return 0
    count=$(git -C "$wt" rev-list --count "$base..HEAD" 2>/dev/null || true)
    is_num "${count-}" || count=0
    [ "$count" -gt 0 ]
}

resume() {
    # resume NAME [--prompt TEXT] -> relaunch the TUI in the worktree that is
    # already there, on the branch it is already on. The brief a resume types
    # is the missing finish rather than the issue again, and the send goes
    # through the same readiness and submission proofs as a launch, so a
    # failed resume is named the same way (ready=no reason=..., sent=no).
    local name="" prompt_text="" no_check=0 new_hour=0 assume_hour=0
    local ready_timeout="$READY_TIMEOUT" ready_poll="$READY_POLL"
    local submit_timeout="$SUBMIT_TIMEOUT" max_sessions=0
    local no_local_suite=0 force=0 restart_tmux=0 launch_gap=''
    local resend=0 queued_resend=0 resend_word=no
    local wt session branch tmux fb cmd sent brief_hash_value
    local ready_rc=0 submit_rc=0 pane refusal="" title_before trust_dir
    local reason='' hint='' probe_rc=0
    local generation hour_state jitter_max jitter
    while [ $# -gt 0 ]; do
        case "$1" in
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --resend) resend=1; shift ;;
            --new-hour) new_hour=1; shift ;;
            --assume-hour) assume_hour=1; shift ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --ready-timeout) ready_timeout=${2:-}; shift 2 ;;
            --ready-poll) ready_poll=${2:-}; shift 2 ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --no-check) no_check=1; shift ;;
            --no-local-suite) no_local_suite=1; shift ;;
            --force) force=1; shift ;;
            --launch-gap) launch_gap=${2:-}; shift 2 ;;
            --restart-tmux) restart_tmux=1; shift ;;
            -h|--help) usage_for resume; exit 0 ;;
            -*) die "resume: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "resume: at most one NAME"
                name=$1; shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name resume
    valid_name "$name" || die "resume: invalid name"
    is_num "$ready_timeout" || die "resume: --ready-timeout must be a number of seconds"
    [ "$ready_timeout" -ge 1 ] || die "resume: --ready-timeout must be at least 1 second"
    is_duration "$ready_poll" || die "resume: --ready-poll must be a positive number of seconds"
    is_num "$submit_timeout" || die "resume: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] || die "resume: --submit-timeout must be at least 1 second"
    is_num "$max_sessions" || die "resume: --max-sessions must be a number"
    [ -n "$launch_gap" ] || launch_gap=$(launch_gap_default)
    is_num "$launch_gap" ||
        die "resume: --launch-gap must be a number of seconds (0 disables the spacing)"

    # A live supd owns every session, so a pane resumed behind it is invisible
    # to the store (#585); the refusal comes before the worktree is touched.
    supd_gate resume

    # A resume types a brief, so the day's gate covers it too, before the
    # worktree, the hour and the pane are touched (#391).
    strike_gate resume "$force"

    # A resume types a brief, so it is a launch the wave's spacing governs
    # too (#401), before the worktree, the hour and the pane are touched.
    launch_gate resume "$launch_gap" "$force"

    wt="$ROOT/.worktrees/$name"
    session="fb-$name"
    [ -d "$wt" ] || die "resume: no worktree at $wt (start the issue first)"
    # A steer that queued behind a turn which never finished is still the reason
    # it was written (#537): name it here, and --resend types that text again
    # instead of the resume brief. A record with no text beside it is not a
    # message this tool can re-send, so it says so rather than typing a guess.
    if queued_read "$name"; then
        [ "$resend" = 0 ] || resend_word=yes
        note "queued=$QUEUED_STATE name=$name text=$QUEUED_TEXT resend=$resend_word"
        if [ "$resend" = 1 ]; then
            if [ -z "$prompt_text" ]; then
                prompt_text=$(cat "$wt/$QUEUED_TEXT_FILE" 2>/dev/null || true)
                [ -n "$prompt_text" ] ||
                    die "resume: the queued record for $name has no text beside it ($wt/$QUEUED_TEXT_FILE); nothing was sent"
            fi
            queued_resend=1
        else
            note 'queued: resume --resend types that text again instead of the resume brief'
        fi
    elif [ "$resend" = 1 ]; then
        die "resume: --resend needs a queued steer recorded for $name (none at $wt/$QUEUED_FILE); nothing was sent"
    fi
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        die "resume: $session is running; use send"
    fi
    branch=$(worktree_branch "$wt")
    # A tree whose branch never left its base and has nothing uncommitted has
    # nothing to finish: typing the brief again would be a second launch of
    # the issue, which the ledger would refuse anyway.
    if [ -z "$(git -C "$wt" status --short 2>/dev/null || true)" ] &&
        ! worktree_has_own_commits "$wt"; then
        die "resume: nothing to resume in $wt: no commit of its own on $branch and a clean tree (the branch is still at its base)"
    fi
    # A server that outlived a dropped mount is alive, so the running check
    # above cannot see it, and every relaunch in it dies in getcwd before the
    # client runs (#396). Name it before the tree is touched; --restart-tmux
    # replaces it, and without the flag nothing is archived or sent.
    if [ -n "$tmux" ] && ! tmux_server_guard "$tmux" "$wt" "$restart_tmux"; then
        die "resume: the tmux server cannot start a shell in $wt (reason=stale-tmux): it predates a dropped mount and still holds a dead handle on it, so every relaunch in it dies before the client runs. Restart it with tmux kill-server (it ends every fb-* session of that server) and retry, or pass --restart-tmux to have this resume do it. Nothing was written to the worktree and no key was typed."
    fi

    # A relaunch is a new admission, so it is guarded like reuse: an expired
    # window needs an explicit yes, and no window at all is not an open one.
    # The refusal costs no launch and no keystroke.
    account_read >/dev/null 2>&1 || true
    hour_window "$name" 1
    hour_state=$HOUR_STATE
    if [ "$hour_state" = expired ] && [ "$new_hour" = 0 ]; then
        die "resume: the paid hour for $session expired; resuming is a new admission and a new charge. Pass --new-hour to spend one, or start a new session for the next task."
    fi
    if [ "$hour_state" = unknown ] && [ "$assume_hour" = 0 ] &&
        [ "$new_hour" = 0 ]; then
        die "resume: no paid-hour window is recorded for $session, so resume cannot tell what the relaunch will charge. Pass --assume-hour to resume anyway, or --new-hour to accept a possible charge."
    fi

    # The new run is a new generation: the old result is archived and the task
    # stamp moves on, so a finished generation cannot make this one look
    # finished (#204, the same rule reuse follows).
    generation=$(( $(task_generation "$wt/.task.md") + 1 ))
    ensure_excludes
    archive_result "$wt" "$((generation - 1))" ||
        die "resume: could not archive $wt/$RESULT_FILE; nothing was sent"
    set_task_generation "$wt/.task.md" "$generation" ||
        die "resume: could not write generation=$generation to $wt/.task.md; nothing was sent"

    if [ "$no_check" = 0 ] && [ "${FREEBUFF_SKIP_PREFLIGHT:-}" != 1 ]; then
        preflight tmux freebuff stty git
    fi
    tmux=$(tmux_bin) || die "resume: tmux not found; install tmux or set FREEBUFF_TMUX"
    fb=$(freebuff_bin) || die "resume: freebuff not found; set FREEBUFF_BIN"

    sent=$(compose_resume_brief "$name" "$branch" "$wt" "$prompt_text")
    brief_hash_value=$(brief_hash "$sent")
    refuse_sent_brief "$brief_hash_value" resume

    # The log outlives the session and is where a stopped run is read from, so
    # a resume appends to it instead of starting a new one.
    printf '%s resume=start name=%s branch=%s session=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$name" "$branch" "$session" \
        >>"$wt/.supervisor.log"

    printf -v cmd 'TERM=xterm-256color %q --cwd %q' "$fb" "$wt"
    if [ "$no_local_suite" = 1 ]; then
        # #311: the resumed session keeps the CI-only suite policy.
        printf -v cmd 'FREEBUFF_SUITE_CI_ONLY=1 %s' "$cmd"
        ready_note "$wt" 'suite_policy=ci-only'
    fi
    # A resumed session is a fresh TUI, so it needs the identity again or the
    # run it continues reports as an unnamed agent (#104).
    if concord_env=$(concord_identity "$name" "$wt"); then
        printf -v cmd '%s %s' "$concord_env" "$cmd"
        ready_note "$wt" "concord=identity agent=freebuff:$name root=$wt"
    else
        ready_note "$wt" 'concord=skipped reason=no-concord'
    fi
    "$tmux" new-session -d -s "$session" -x "$COLS" -y "$ROWS" -c "$wt" "$cmd"

    wait_ready "$tmux" "$session" "$wt" "$ready_timeout" "$ready_poll" || ready_rc=$?
    if [ "$ready_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        # One concurrent session per model (#304). The vendor's "in use
        # elsewhere" overlay is narrower than the account-wide limit and it is
        # not a refusal of the brief: another session already holds this
        # model, and the same text runs on a different one. Its Enter moves
        # the session here and stops the other instance, so nothing is typed
        # and no .refusal is written; both ways out are named instead.
        if printf '%s\n' "$pane" | grep -qiE "$MODEL_BUSY_RE"; then
            "$tmux" kill-session -t "$session" 2>/dev/null || true
            note 'refused=yes'
            note "session=$session"
            note 'refusal=model-busy'
            note 'sent=no'
            record_log "$wt" 'refusal=model-busy sent=no'
            die "spawn-freebuff-agent: another session is already on this model: one concurrent session per model is allowed, and that model is in use (no keys typed; the overlay's Enter would move the session here and stop the other one). Stop the session holding it (sessions lists the live ones, stop NAME ends one), or start this launch with --model NAME for a free model. Worktree kept at $wt"
        fi
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the launch'
        refusal_record "$wt" "$refusal"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=no reason=refused elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session"
        note "session=$session"
        note "refusal=$refusal"
        note 'sent=no'
        die "resume: Freebuff refused the launch before the brief was sent: $refusal (no keys typed; worktree kept at $wt)"
    fi
    if [ "$ready_rc" -eq 3 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        trust_dir="$wt/.agents"
        if [ ! -d "$trust_dir" ] && [ -d "$ROOT/.worktrees/.agents" ]; then
            trust_dir="$ROOT/.worktrees/.agents"
        fi
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "ready=no reason=trust-prompt elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session dir=$trust_dir"
        note "session=$session"
        note 'trust_prompt=yes'
        note "trust_dir=$trust_dir"
        note 'sent=no'
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "resume: Freebuff stopped at its trust prompt for $trust_dir in $session: answer y once in an interactive launch in $wt (freebuff --cwd $wt), or start the session with --trust-agents. No key was typed; stopped it, worktree kept ($wt)."
    fi
    if [ "$ready_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        printf '%s\n' '--- last pane lines ---'
        printf '%s\n' "$pane"
        ready_pane_dump "$wt" "$pane"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        reason=${READY_REASON:-unknown}
        hint=''
        # A session that vanishes before raw input on a server that cannot
        # start a shell in the worktree is the stale-tmux case, not a vendor
        # exit (#396). The probe names it even when the client wrote nothing.
        if [ "$reason" = no-session ]; then
            probe_rc=0
            tmux_server_probe "$tmux" "$wt" || probe_rc=$?
            if [ "$probe_rc" = 1 ]; then
                reason=stale-tmux
                hint=" The tmux server predates a dropped mount and cannot start a shell in $wt: restart it with tmux kill-server (it ends every fb-* session of that server) and rerun, or pass --restart-tmux."
            fi
        fi
        ready_note "$wt" "ready=no reason=$reason elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=${READY_TTY:-none} stty_out=${READY_STTY_OUT:-none}"
        note "session=$session"
        note "ready=no reason=$reason"
        note 'sent=no'
        die "resume: the TUI did not become ready in $session after ${READY_ELAPSED}s (reason=$reason, --ready-timeout $ready_timeout, --ready-poll $ready_poll); stopped it, worktree kept ($wt). Nothing was typed.${hint}"
    fi

    jitter_max=$(brief_jitter_max "$max_sessions")
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        sleep "$jitter"
    fi

    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$sent"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$ready_poll" || submit_rc=$?
    if [ "$submit_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        refusal_record "$wt" "$refusal"
        if ! refusal_is_slots "$refusal"; then
            brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        fi
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        ready_note "$wt" "submit=no reason=refused elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s session=$session"
        note "session=$session"
        note "refusal=$refusal"
        note 'sent=no'
        die "resume: Freebuff refused the brief: $refusal (not resent; worktree kept at $wt)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        ready_note "$wt" "submit=no elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
        "$tmux" kill-session -t "$session" 2>/dev/null || true
        note "session=$session"
        note 'sent=no'
        note 'submit_proof=none'
        note "submit_elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s"
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "resume: the prompt did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --ready-poll $ready_poll). No keys were retyped, stopped it, worktree kept ($wt)."
    fi

    brief_ledger_record "$brief_hash_value" "$name" "$branch"
    # The proven resume moves the wave's clock, like every proven send (#401).
    launch_record "$wt" "$name"
    # The proven resume is the event that ends the stall: an attempt that fails
    # above leaves the tree as resumable as it found it.
    printf '%s resume=yes name=%s branch=%s proof=%s elapsed=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$name" "$branch" \
        "$SUBMIT_PROOF" "$SUBMIT_ELAPSED" >>"$wt/.supervisor.log"
    if [ "$queued_resend" = 1 ]; then
        # The steer is typed and proven: the record it came from is done with,
        # and the log keeps both halves — it was lost, and it was re-sent.
        printf '%s queued=resent name=%s session=%s chars=%s text=%s\n' \
            "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$name" "$session" \
            "${#prompt_text}" "$(queued_first_words "$prompt_text")" \
            >>"$wt/.supervisor.log"
        queued_forget "$name"
    fi
    ready_note "$wt" "submit=yes proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
    # The accepted first message opened a new paid hour: the relaunch is a new
    # admission, so the old record (which the guard above just read) is the
    # previous window, not this run's.
    hour_record "$wt" || true
    note "session=$session"
    note 'sent=yes'
    note "submit_proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s"
    note "resumed=yes name=$name branch=$branch worktree=$wt generation=$generation"
    if [ "${RESUME_REPORT:-}" = send ]; then
        note "send=$session resumed=yes generation=$generation sent=yes proof=${SUBMIT_PROOF}"
    fi
    "$tmux" capture-pane -p -t "$session" -S -8 2>/dev/null || true

    # The mirror follows the run, not the launch: a resumed tree is working
    # again, so the issue must stop claiming the stop it was read at.
    gh_state "$wt" working "🤖 **subagent resumed** — session \`$session\` continues branch \`$branch\` in \`.worktrees/$name\`; \`spawn-freebuff-agent status $name\` is the local view."
}

