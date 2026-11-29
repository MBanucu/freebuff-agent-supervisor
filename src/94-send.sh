# ---- attach, send and stop ----
# The terminal actions: attach to the pane, send a follow-up, stop explicitly.
attach() {
    local name=${1:-} tmux
    [ -n "$name" ] || die "attach: NAME is required"
    valid_name "$name" || die "attach: invalid name"
    [ -t 0 ] && [ -t 1 ] || die "attach: needs a terminal"
    tmux=$(tmux_bin) || die "attach: tmux not found"
    exec "$tmux" attach -t "fb-$name"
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

send() {
    # send NAME TEXT, or send NAME -- TEXT for text that starts with a dash.
    # `--` was previously taken as the text itself, so a message passed that
    # way typed `--` (or landed in an overlay) instead of failing (#121).
    # `send --new ...` is the #128 alias for reuse: a /new and a fresh brief,
    # not a follow-up in the same conversation. `send NAME --resume TEXT` is
    # the #204 follow-up for a stopped session: relaunch the worktree and type
    # the sentence as its first message.
    local name='' text='' tmux pane arg
    local -a reuse_args=() reuse_mode=0 resume_mode=0 resume_seen=0
    local new_hour=0 assume_hour=0 max_sessions=0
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
            --) shift; text="$*"; break ;;
            --resume) resume_mode=1 ;;
            --new-hour) new_hour=1 ;;
            --assume-hour) assume_hour=1 ;;
            --max-sessions) max_sessions=${2:-}; shift ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                elif [ -z "$text" ]; then
                    text=$1
                else
                    die "send: unexpected argument: $1 (quote the text as one argument)"
                fi
                ;;
        esac
        shift
    done
    [ -n "$name" ] || die "send: NAME is required"
    valid_name "$name" || die "send: invalid name"
    [ -n "$text" ] || die "send: TEXT is required"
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
    # A session killed outside `stop` still has a cast to settle: close the
    # record before the refusal, so the file is gzipped and named rather than
    # left as a bare sample nobody looks for.
    "$tmux" has-session -t "fb-$name" 2>/dev/null || {
        record_finish "$ROOT/.worktrees/$name"
        die "send: session fb-$name is not running"
    }
    # The overlay's Enter takes over and stops another live session, and the
    # hours overlay's Enter opens the model picker. Never type into either: a
    # follow-up is not worth killing a sibling agent or losing the text.
    pane=$("$tmux" capture-pane -p -t "fb-$name" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    if printf '%s\n' "$pane" | grep -qiE "$REFUSAL_OVERLAY_RE|$HOURS_OVERLAY_RE"; then
        die "send: fb-$name is on the concurrent-session overlay or the hours overlay; no keys were sent (Enter would take over another session or open the model picker; stop it first)"
    fi
    # A released session draws no composer: Enter retries with the model
    # picker's choice and starts a new session, so the text would be lost.
    if printf '%s\n' "$pane" | grep -qiE "$RELEASED_OVERLAY_RE"; then
        die "send: fb-$name is on the released-session overlay; no keys were sent reason=released (press Enter in the pane, or run watch $name --retry-released, then send again)"
    fi
    "$tmux" send-keys -t "fb-$name" -l "$text"
    sleep 0.2
    "$tmux" send-keys -t "fb-$name" C-m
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
    local max_sessions=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --allow-issue-change) allow_issue=1; shift ;;
            --new-hour) new_hour=1; shift ;;
            --assume-hour) assume_hour=1; shift ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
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

    local tmux wt session state pane current_issue generation previous_result
    local branch brief brief_hash_value hour_state reason refusal
    local jitter_max jitter title_before submit_rc slug title url base
    tmux=$(tmux_bin) || die "reuse: tmux not found"
    session="fb-$name"
    "$tmux" has-session -t "$session" 2>/dev/null || {
        record_finish "$ROOT/.worktrees/$name"
        die "reuse: session $session is not running"
    }
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || die "reuse: no worktree at $wt (start launched no run for $name)"

    # The overlay's Enter takes over a sibling or opens the model picker, and
    # a released session has no composer at all. Nothing is typed into any of
    # them; /new is worth no sibling and no lost text. The overlay is checked
    # before the state so the refusal names the overlay, not just `refused`.
    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    if printf '%s\n' "$pane" | grep -qiE "$REFUSAL_OVERLAY_RE|$HOURS_OVERLAY_RE"; then
        die "reuse: $session is on the concurrent-session overlay or the hours overlay; no keys were sent (Enter would take over another session or open the model picker; stop it first)"
    fi
    if printf '%s\n' "$pane" | grep -qiE "$RELEASED_OVERLAY_RE"; then
        die "reuse: $session is on the released-session overlay; no keys were sent (it has no composer; start a new session instead)"
    fi

    # Only a pane with nothing in flight can take /new. `working` is send's
    # job, and `unknown` is unreadable: typing there could interrupt a turn or
    # land in chrome the tool cannot see. `refused` is left for stop.
    state=$(session_state "$name")
    case "$state" in
        idle|done|blocked|failed) ;;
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

    # The chat title before the send is the baseline the submission proof
    # compares against; the brief is one literal argv with its /new prefix.
    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "/new $brief"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    submit_rc=0
    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$poll" || submit_rc=$?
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

