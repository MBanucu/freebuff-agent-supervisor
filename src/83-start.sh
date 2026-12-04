# ---- start ----
# The launch: flags, worktree, brief, tmux, readiness and submission.

kill_session_settle() {
    # kill_session_settle SESSION WORKTREE -> stop the session and settle its
    # cast. A launch that dies in `start` never reaches `stop`, which is the
    # only other caller of record_finish; without this the sidecar written at
    # record=started outlives the session and a header-only cast still reads
    # as a recording (#594).
    "$tmux" kill-session -t "$1" 2>/dev/null || true
    record_finish "${2-}" || true
}

launch_show() {
    # launch_show TEXT... -> the pane diagnostics on stdout, or on stderr when
    # `start --json` keeps stdout for its one object (#493). The human output
    # is unchanged; only the stream it lands on moves.
    if [ "${LAUNCH_JSON:-0}" = 1 ]; then
        printf '%s\n' "$@" >&2
    else
        printf '%s\n' "$@"
    fi
}

launch_json_verdict() {
    # launch_json_verdict OK|REFUSED -> the one object `start --json` prints
    # when the launch ends (#493). The identity is the launch's own; sent,
    # ready, model and the refusal word are read back from the note lines it
    # already printed, so a new note needs no second writer and a launch that
    # fails mid-wait still answers with one object instead of prose. A field
    # the launch never reached is null, never a guess.
    local verdict=${1:-refused} line key rest
    local sent=no ready=no submit='' refused='' note_reason='' sentence=''
    local model='' reason=''
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        # `model=` and `refusal=` carry text with spaces, so they are read off
        # the whole line; the single words are read token by token.
        case "$line" in
            model=*)
                rest=${line#model=}
                rest=${rest%% price=*}
                rest=${rest%% applied=*}
                rest=${rest%% prefer=*}
                rest=${rest%% reason=*}
                rest=${rest%% queue=*}
                rest=${rest%% elapsed=*}
                model=$rest
                ;;
            refusal=*) sentence=${line#refusal=} ;;
        esac
        rest=$line
        while [ -n "$rest" ]; do
            key=${rest%% *}
            if [ "$key" = "$rest" ]; then rest=''; else rest=${rest#* }; fi
            case "$key" in
                sent=*) sent=${key#sent=} ;;
                ready=*) ready=${key#ready=} ;;
                submit=*) submit=${key#submit=} ;;
                refused=*) refused=${key#refused=} ;;
                reason=*) note_reason=${key#reason=} ;;
                hours=left) ready=yes ;;
                trust_prompt=yes) note_reason=trust-prompt ;;
            esac
        done
    done <<<"${LAUNCH_NOTES:-}"
    # A proven submission is proof the TUI took raw input, whatever order the
    # lines were collected in.
    [ "$sent" != yes ] || ready=yes
    case "$ready" in yes|timeout) ;; *) ready=no ;; esac
    # `none` is the launch saying it has no model, and `auto` names a choice
    # only the client would have made: neither is a model name.
    case "$model" in none|auto) model='' ;; esac
    if [ "$verdict" = refused ]; then
        if [ -n "$sentence" ]; then
            reason=$(refusal_kind_in "$sentence" || true)
            if [ -z "$reason" ]; then
                # A word this launch minted (`model-busy`) is the reason; a
                # sentence from the vendor that the table does not model is
                # named as such rather than half-quoted.
                case "$sentence" in
                    *' '*) reason=unmodelled ;;
                    *) reason=$sentence ;;
                esac
            fi
        elif [ -n "$refused" ] && [ "$refused" != yes ]; then
            reason=$refused
        elif [ -n "$note_reason" ]; then
            reason=$note_reason
        elif [ "$submit" = no ]; then
            reason=submit-unproven
        else
            reason=refused
        fi
    fi
    printf '{\n'
    printf '  "name": %s,\n' "$(json_nullable_str "$LAUNCH_NAME")"
    printf '  "session": %s,\n' "$(json_nullable_str "$LAUNCH_SESSION")"
    printf '  "worktree": %s,\n' "$(json_nullable_str "$LAUNCH_WORKTREE")"
    printf '  "branch": %s,\n' "$(json_nullable_str "$LAUNCH_BRANCH")"
    printf '  "issue": %s,\n' "$(json_nullable_num "$LAUNCH_ISSUE")"
    printf '  "base_behind": %s,\n' "$(json_nullable_num "${LAUNCH_BASE_BEHIND:-}")"
    printf '  "sent": %s,\n' "$(json_str "$sent")"
    printf '  "ready": %s,\n' "$(json_str "$ready")"
    printf '  "model": %s,\n' "$(json_nullable_str "$model")"
    printf '  "reason": %s\n' "$(json_nullable_str "$reason")"
    printf '}\n'
}

base_behind() {
    # base_behind ROOT BASE -> how many commits origin/BASE is ahead of the
    # local branch BASE, from the last fetch and nothing else (#529). `start`
    # cuts from the local ref, so a checkout left behind by a merge hands out a
    # base that is already behind: the branch is behind before the agent types
    # a key, and the PR comes back unmergeable. Nothing here fetches -- a fetch
    # costs 100-160 s on the phone this is built on, and a launch that silently
    # blocks on the network is worse than a stale branch.
    #
    # Prints the distance, 0 included, only when the refs can be compared. A
    # base that is not a local branch (origin/main, a tag, a sha) names the tip
    # itself and has nothing to compare, and a local branch with commits of its
    # own has diverged, which no fetch fixes: both print nothing.
    local root=$1 base=$2 counts ahead behind
    git -C "$root" rev-parse --verify --quiet "refs/heads/$base^{commit}" >/dev/null 2>&1 ||
        return 1
    git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$base^{commit}" >/dev/null 2>&1 ||
        return 1
    counts=$(git -C "$root" rev-list --left-right --count "$base...origin/$base" 2>/dev/null) ||
        return 1
    ahead=$(printf '%s' "$counts" | cut -f1)
    behind=$(printf '%s' "$counts" | cut -f2)
    case "$ahead$behind" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$ahead" -eq 0 ] || return 1
    printf '%s' "$behind"
}

start() {
    local issue="" name="" branch="" base="main" pr_base="" title="" url="" task_file=""
    local sdk_dir="" dry=0 nostart=0 autostop=0 idle=120 poll=5 no_gh=0 no_check=0 json=0
    local wake_lock=0 no_local_suite=0 force=0 restart_tmux=0
    local idle_set=0 poll_set=0 max_sessions=0 wait_slot=0 slot_wait=300
    local ready_timeout="$READY_TIMEOUT" ready_poll="$READY_POLL"
    local submit_timeout="$SUBMIT_TIMEOUT" queue_wait="$QUEUE_WAIT"
    local trust_agents=0 base_behind_count=''
    local prompt_text="" sent brief_hash_value jitter_max jitter=0
    local launch_jitter_max=0 launch_jitter=0 live_before=0 launch_slots=0
    local model_want="" model_key_set="" fits=""
    local keep_warm=0 evict_warm=0 reuse_name='' current_branch current_issue wt held=''
    local adopt=0
    local launch_gap='' arg_issue=''
    local slot_want='' branch_set=0 base_set=0 name_set=0
    local record_want=auto record_max="$RECORD_MAX_BYTES" record_mode='' pipe_cmd=''
    local claims_want='' claims_rc=0 claim_path
    local -a claims_paths=()
    RECORD_FALLBACK=0
    local ready_rc=0 submit_rc=0 queue_rc=0 pane refusal="" title_before trust_dir
    local reason='' hint='' cause='' client='' others='' probe_rc=0
    local hours_empty=0 hours_recover=0 hours_rc=0 hours_from='' hours_polls=0 hours_i=0
    local model_source=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --name) name=${2:-}; name_set=1; shift 2 ;;
            --branch) branch=${2:-}; branch_set=1; shift 2 ;;
            --base) base=${2:-}; base_set=1; shift 2 ;;
            --slot) slot_want=${2:-}; shift 2 ;;
            --pr-base) pr_base=${2:-}; shift 2 ;;
            --task-file) task_file=${2:-}; shift 2 ;;
            --title) title=${2:-}; shift 2 ;;
            --url) url=${2:-}; shift 2 ;;
            --sdk-dir) sdk_dir=${2:-}; shift 2 ;;
            --auto-stop) autostop=1; shift ;;
            --no-gh) no_gh=1; shift ;;
            --no-check) no_check=1; shift ;;
            --no-local-suite) no_local_suite=1; shift ;;
            --force) force=1; shift ;;
            --launch-gap) launch_gap=${2:-}; shift 2 ;;
            --wake-lock) wake_lock=1; shift ;;
            --restart-tmux) restart_tmux=1; shift ;;
            --record) record_want=auto; shift ;;
            --record=*) record_want=${1#--record=}; shift ;;
            --record-max-bytes) record_max=${2:-}; shift 2 ;;
            --claims)
                claims_want=${2:-}
                [ -n "$claims_want" ] || die "start: --claims must name at least one path"
                shift 2
                ;;
            --idle-seconds) idle=${2:-}; idle_set=1; shift 2 ;;
            --poll) poll=${2:-}; poll_set=1; shift 2 ;;
            --ready-timeout) ready_timeout=${2:-}; shift 2 ;;
            --ready-poll) ready_poll=${2:-}; shift 2 ;;
            --trust-agents) trust_agents=1; shift ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --queue-wait) queue_wait=${2:-}; shift 2 ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --wait-slot)
                wait_slot=1
                case "${2:-}" in
                    ''|*[!0-9]*) shift ;;
                    *) slot_wait=$2; shift 2 ;;
                esac
                ;;
            --keep-warm) keep_warm=1; shift ;;
            --evict-warm) evict_warm=1; shift ;;
            --reuse)
                reuse_name=${2:-}
                [ -n "$reuse_name" ] || die "start: --reuse must name a session"
                shift 2
                ;;
            --dry-run) dry=1; shift ;;
            --json) json=1; shift ;;
            --no-start) nostart=1; shift ;;
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --model)
                model_want=${2:-}
                [ -n "$model_want" ] || die "start: --model must name a model"
                shift 2
                ;;
            -h|--help) usage_for start; exit 0 ;;
            -*) die "start: unsupported argument: $1" ;;
            *)
                # The issue is also the positional (#454): `start 42` and
                # `start issue-42` are the same as `--issue 42`, because the
                # name the caller has in hand is the one `sessions` printed.
                arg_issue=${1#issue-}
                is_num "$arg_issue" ||
                    die "start: expected an issue number, not: $1"
                [ -z "$issue" ] || [ "$issue" = "$arg_issue" ] ||
                    die "start: --issue $issue conflicts with the positional $1"
                issue=$arg_issue
                shift
                ;;
        esac
    done

    case "$issue" in
        ''|*[!0-9]*) die "start: --issue must be a number" ;;
    esac
    name=${name:-"issue-$issue"}
    branch=${branch:-"issue/$issue"}
    pr_base=${pr_base:-$base}
    valid_name "$name" || die "start: name may only contain letters, digits, _ and -"
    [ -n "$branch" ] || die "start: branch is empty"
    [ -n "$pr_base" ] || die "start: --pr-base is empty"
    is_num "$idle" || die "start: --idle-seconds must be a number"
    is_num "$poll" || die "start: --poll must be a number"
    is_num "$ready_timeout" || die "start: --ready-timeout must be a number of seconds"
    [ "$ready_timeout" -ge 1 ] || die "start: --ready-timeout must be at least 1 second"
    is_duration "$ready_poll" || die "start: --ready-poll must be a positive number of seconds"
    is_num "$submit_timeout" || die "start: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] || die "start: --submit-timeout must be at least 1 second"
    is_num "$queue_wait" ||
        die "start: --queue-wait must be a number of seconds (0 switches at once)"
    case "$model_want" in
        *$'\n'*|*$'\t'*) die "start: --model must be one line" ;;
    esac
    if [ "$autostop" = 0 ] && { [ "$idle_set" = 1 ] || [ "$poll_set" = 1 ]; }; then
        die "start: --idle-seconds and --poll require --auto-stop"
    fi
    is_num "$max_sessions" || die "start: --max-sessions must be a number"
    [ -n "$launch_gap" ] || launch_gap=$(launch_gap_default)
    is_num "$launch_gap" ||
        die "start: --launch-gap must be a number of seconds (0 disables the spacing)"
    case "$record_want" in
        auto|builtin|off) ;;
        *) die "start: --record must be auto, builtin or off" ;;
    esac
    is_num "$record_max" || die "start: --record-max-bytes must be a number"
    [ "$record_max" -gt 0 ] ||
        die "start: --record-max-bytes must be greater than zero"
    if [ "$max_sessions" = 0 ] && [ "$wait_slot" = 1 ]; then
        die "start: --wait-slot needs --max-sessions N (nothing to wait for otherwise)"
    fi
    case "$claims_want" in
        *$'\n'*) die "start: --claims must be one line" ;;
    esac
    if [ -n "$claims_want" ]; then
        while IFS= read -r claim_path; do
            [ -n "$claim_path" ] || continue
            case "$claim_path" in
                /*) die "start: --claims paths must be relative to the repository: $claim_path" ;;
            esac
            claims_paths+=("$claim_path")
        done < <(claims_paths_parse "$claims_want")
        [ "${#claims_paths[@]}" -gt 0 ] ||
            die "start: --claims must name at least one path"
    fi
    if [ "${#claims_paths[@]}" -gt 0 ] &&
        { [ -n "$slot_want" ] || [ -n "$reuse_name" ]; }; then
        die "start: --claims is not supported with --slot or --reuse"
    fi
    valid_name "$reuse_name" 2>/dev/null || [ -z "$reuse_name" ] ||
        die "start: --reuse name may only contain letters, digits, _ and -"
    # The environment switch is for a shell that always wants the lock on a
    # phone, so every launch does not have to repeat the flag.
    [ "${FREEBUFF_WAKE_LOCK:-}" != 1 ] || wake_lock=1

    # The verdict `--json` prints (#493) is this launch's own fields, so they
    # are named before any branch below can refuse it or hand it to
    # `pool assign` / `reuse`. Everything else in the object is read back from
    # the note lines, so a launch that ends anywhere still answers with one.
    LAUNCH_JSON=$json
    LAUNCH_NOTES=''
    LAUNCH_NAME=$name
    LAUNCH_SESSION="fb-$name"
    LAUNCH_WORKTREE="$ROOT/.worktrees/$name"
    LAUNCH_BRANCH=$branch
    LAUNCH_ISSUE=$issue
    LAUNCH_BASE_BEHIND=''

    # `start --slot N --issue N` is the pool's one-line form: it creates the
    # slot if it is missing and hands the launch to pool assign, which keeps
    # the session's cwd fixed and swaps the branch in place (#131).
    if [ -n "$slot_want" ]; then
        is_num "$slot_want" || die "start: --slot must be a number"
        [ "$slot_want" -ge 1 ] || die "start: --slot must be at least 1"
        local -a pool_flags=(--issue "$issue")
        [ "$branch_set" = 0 ] || pool_flags+=(--branch "$branch")
        [ "$base_set" = 0 ] || pool_flags+=(--base "$base")
        [ "$name_set" = 0 ] || pool_flags+=(--name "$name")
        [ -z "$prompt_text" ] || pool_flags+=(--prompt "$prompt_text")
        [ -z "$pr_base" ] || pool_flags+=(--pr-base "$pr_base")
        [ "$no_gh" = 0 ] || pool_flags+=(--no-gh)
        [ "$dry" = 0 ] || pool_flags+=(--dry-run)
        [ "$max_sessions" = 0 ] || pool_flags+=(--max-sessions "$max_sessions")
        [ "$force" = 0 ] || pool_flags+=(--force)
        pool_flags+=(--launch-gap "$launch_gap")
        pool_flags+=(--submit-timeout "$submit_timeout" --poll "$ready_poll")
        # The delegated form prints its own object; start adds none on top.
        [ "$json" = 0 ] || pool_flags+=(--json)
        pool_assign "${SLOT_PREFIX}${slot_want}" "${pool_flags[@]}"
        return 0
    fi

    # --reuse is the warm pool's consumer: it assigns this brief to the live
    # session instead of spending a worktree and an admission. It is the same
    # contract as the reuse command, so it requires the issue and the branch
    # the worktree was launched with; the handler below sends nothing itself.
    if [ -n "$reuse_name" ]; then
        wt="$ROOT/.worktrees/$reuse_name"
        [ -d "$wt" ] ||
            die "start: --reuse $reuse_name has no worktree ($wt)"
        warm_marked "$wt" ||
            die "start: --reuse $reuse_name is not warm (no $WARM_FILE); launch it with --keep-warm first, or use the reuse command directly"
        current_branch=$(worktree_branch "$wt")
        [ "$current_branch" = "$branch" ] ||
            die "start: --reuse $reuse_name is on branch $current_branch, not $branch; a warm session is reused only on the branch it was launched with"
        current_issue=$(worktree_issue "$wt")
        [ "$current_issue" = "$issue" ] ||
            die "start: --reuse $reuse_name belongs to issue #${current_issue:-unknown}, not #$issue; start a new session for #$issue, or reuse the command with --allow-issue-change"
        # The verdict names the session the brief is assigned to, not the
        # worktree a plain launch would have created (#493).
        LAUNCH_NAME=$reuse_name
        LAUNCH_SESSION="fb-$reuse_name"
        LAUNCH_WORKTREE=$wt
        LAUNCH_BRANCH=$current_branch
        if [ "$dry" = 1 ]; then
            note "reuse=$reuse_name"
            note "session=fb-$reuse_name"
            note "issue=$issue"
            note "branch=$current_branch"
            note "task=$wt/.task.md"
            [ "$json" = 0 ] || launch_json_verdict ok
            return 0
        fi
        local -a reuse_flags=(--issue "$issue" --submit-timeout "$submit_timeout" \
            --poll "$ready_poll" --max-sessions "$max_sessions" \
            --queue-wait "$queue_wait")
        [ -z "$prompt_text" ] || reuse_flags+=(--prompt "$prompt_text")
        [ "$no_gh" = 0 ] || reuse_flags+=(--no-gh)
        [ "$force" = 0 ] || reuse_flags+=(--force)
        reuse_flags+=(--launch-gap "$launch_gap")
        # The delegated form prints its own object; start adds none on top.
        [ "$json" = 0 ] || reuse_flags+=(--json)
        reuse "$reuse_name" "${reuse_flags[@]}"
        return 0
    fi

    # A strike is the account's and the vendor says strikes reset with the
    # daily hours, so one refusal is a warning about the whole day: the next
    # launch is refused here, before a worktree is spent and before any key is
    # typed, instead of being fed into the same detector (#388). The delegated
    # forms return above and gate in the command they hand the brief to, with
    # --force forwarded; the ledger is the day's, not this worktree's, and
    # --force is the only way past it (#391).
    strike_gate start "$force"

    # A wave launched one issue at a time is a burst (#401), so two launches
    # inside --launch-gap refuse here, before a worktree is spent and before
    # tmux. --no-start types nothing, so it is not a launch to space; the
    # launch that follows it is. --dry-run types nothing either and spends
    # nothing, so a supervisor can still ask what would happen while the
    # spacing stands (#501).
    if [ "$nostart" = 0 ] && [ "$dry" = 0 ]; then
        launch_gate start "$launch_gap" "$force"
    fi
    # A live supd owns every session, so a pane started behind it is invisible
    # to the store and the next `supd stop` cannot see it (#585). The refusal
    # names the daemon before a worktree is spent; a dry run only reads.
    if [ "$dry" = 0 ]; then
        supd_gate start
    fi

    # A warm hold without a bound is allowed, but it is the case the budget
    # warns about: the session keeps a slot the next launch may need.
    if [ "$keep_warm" = 1 ] && [ "$max_sessions" = 0 ]; then
        note 'warn=keep-warm-without-max-sessions hint=the next launch can still be refused by the vendor; pass --max-sessions N to bound the pool'
    fi

    # A missing command has to be named before a worktree is spent on it, and a
    # client that exists but cannot execute must not look like a slow launch
    # (#98). The check runs for --dry-run too, so the plan is not printed for a
    # start that cannot work; --no-check and FREEBUFF_SKIP_PREFLIGHT=1 keep the
    # old late discovery for a caller that knows its environment. freebuff is
    # only needed by a launch, gh only when this run mirrors the issue.
    if [ "$no_check" = 0 ] && [ "${FREEBUFF_SKIP_PREFLIGHT:-}" != 1 ]; then
        local -a checks=(tmux stty git)
        [ "$nostart" = 1 ] || checks=(tmux freebuff stty git)
        [ "$no_gh" = 1 ] || checks+=(gh)
        preflight "${checks[@]}"
    fi

    local slug wt session result
    slug=$(repo_slug || true)
    wt="$ROOT/.worktrees/$name"
    session="fb-$name"
    result="$wt/$RESULT_FILE"
    # The name and the branch are what a launch spends, so the refusals that
    # guard them run before the plan is printed: `start --dry-run` on a name
    # that already has a worktree used to print a plan a real start refuses,
    # then die on stderr, so the dispatch looked like it had worked (#375).
    # The branch the worktree is actually on is named, because "worktree
    # already exists" alone never said that `--branch` had no effect.
    #
    # A launch that died before the client started left its worktree and branch
    # behind, and both commands then refused it: start because the worktree
    # existed, resume because a clean tree with no commit of its own has nothing
    # to finish, so the name was stranded until someone removed the worktree by
    # hand (#434). A worktree no run ever touched is those leftovers, so the
    # launch adopts it; anything a run may have written still refuses, naming
    # resume.
    if [ -e "$wt" ]; then
        if worktree_unused "$wt" "$branch" "$session"; then
            adopt=1
        else
            existing=$(worktree_branch "$wt" 2>/dev/null || true)
            detail=""
            [ -z "$existing" ] || detail=" on branch $existing"
            if [ -n "$existing" ] && [ "$existing" != "$branch" ]; then
                detail="$detail (not the requested $branch)"
            fi
            die "start: worktree already exists: $wt${detail}; resume $name reuses it on its own branch, or pick a new --name. Nothing was created."
        fi
    fi
    if [ "$adopt" = 0 ] && git -C "$ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
        # A leftover branch is a decision, not a dead end: a finished run that
        # was never merged, an abandoned attempt and a worktree still checked
        # out are three different next steps. Name the tip and the worktree
        # that holds it, in one `worktree list` pass.
        #
        # The reader must consume the whole listing: an `exit` on the first
        # match kills `git` with SIGPIPE once a large enough tree outruns the
        # pipe buffer, and under `set -euo pipefail` that returns 141 from this
        # substitution and exits before the refusal below is printed (#497).
        # A `found` flag prints one path without a broken pipe.
        tip=$(git -C "$ROOT" rev-parse --short "$branch" 2>/dev/null || true)
        holder=$(git -C "$ROOT" worktree list --porcelain 2>/dev/null |
            awk -v want="refs/heads/$branch" '
                /^worktree / { path = substr($0, 10); next }
                $0 == "branch " want && !found { print path; found = 1 }')
        detail="tip ${tip:-?}"
        [ -z "$holder" ] || detail="$detail, checked out in $holder"
        die "start: branch already exists: $branch ($detail); finish or merge it, or resume the session that holds it. Nothing was created."
    fi
    if ! git -C "$ROOT" rev-parse --verify "$base^{commit}" >/dev/null 2>&1; then
        die "start: base ref not found: $base"
    fi
    # The branch point is named before a worktree is spent on it: a local main
    # left behind by a merge is already behind origin/main, and the branch cut
    # from it is behind before the agent types a key (#529). The last fetch is
    # the authority because nothing here fetches, and the launch still goes
    # ahead -- a stale base builds and tests, and refusing would block a phone
    # that cannot fetch right now. --base origin/main is the fetched tip.
    base_behind_count=$(base_behind "$ROOT" "$base" || true)
    LAUNCH_BASE_BEHIND=$base_behind_count
    # `auto` is resolved once, before a worktree is spent, so the dry-run plan
    # names the recorder that would actually run.
    record_mode=$(record_mode_resolve "$record_want")
    # An installed recorder this tool cannot use is named, never silently
    # swapped: the line says why the vendor wrapper was not put around the
    # client. It is derived here because the resolver runs in a subshell.
    if [ "$record_mode" = builtin ] && [ "$record_want" != builtin ] &&
        [ -n "$(asciinema_bin)" ]; then
        RECORD_FALLBACK=1
    fi
    # The brief and its identity are known before anything is created, so a
    # duplicate is a hard error rather than a spent worktree and a strike.
    sent=$(compose_brief "$name" "$branch" "$wt" "$issue" "$prompt_text")
    brief_hash_value=$(brief_hash "$sent")
    jitter_max=$(brief_jitter_max "$max_sessions")
    # A launch can race another client's boot, not only a send (#138): two
    # cold clients started in the same second left the second pane drawn and
    # its tty canonical until the readiness gate gave up. The send already
    # jitters by --max-sessions, so the launch gets the same bound, but only
    # while a live session has not proven its own submission yet. A session
    # that has been running for hours is not racing this one and delays
    # nothing.
    live_before=$(booting_session_count)
    launch_slots=$max_sessions
    if [ "$live_before" -gt "$launch_slots" ]; then
        launch_slots=$((live_before + 1))
    fi
    if [ "$live_before" -gt 0 ]; then
        launch_jitter_max=$(brief_jitter_max "$launch_slots")
    fi

    if [ -z "$title" ] || [ -z "$url" ]; then
        if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            local meta
            meta=$("${GH_BIN:-gh}" issue view "$issue" -R "$slug" \
                --json title,url --jq '[.title,.url]|@tsv' 2>/dev/null || true)
            if [ -n "$meta" ]; then
                title=${title:-${meta%%$'\t'*}}
                url=${url:-${meta#*$'\t'}}
            fi
        fi
        title=${title:-"issue #$issue"}
        url=${url:-"https://github.com/${slug:-owner/repo}/issues/$issue"}
    fi

    if [ "$dry" = 1 ]; then
        note "worktree=$wt"
        [ "$adopt" = 0 ] || note 'adopt=yes reason=no-record'
        note "branch=$branch"
        note "base=$base"
        [ -z "$base_behind_count" ] || [ "$base_behind_count" = 0 ] ||
            note "base_behind=$base_behind_count hint=git fetch origin (or pass --base origin/$base)"
        [ "$pr_base" = "$base" ] || note "pr_base=$pr_base"
        note "session=$session"
        note "task=$wt/.task.md"
        note "result=$result"
        root=$(root_state)
        note "root=$root"
        [ "$root" = clean ] ||
            note "hint=a run edits its worktree (.worktrees/$name), not $ROOT"
        if [ "${#claims_paths[@]}" -gt 0 ]; then
            if [ -n "$(claims_bin)" ]; then
                note "claims=check files=${#claims_paths[@]}"
            else
                note 'claims=skipped reason=no-concord'
            fi
        fi
        if concord_env=$(concord_identity "$name" "$wt"); then
            note "concord=identity agent=freebuff:$name root=$wt"
        else
            note 'concord=skipped reason=no-concord'
        fi
        if [ "$record_mode" = off ]; then
            note 'record=off'
        else
            note "record=$record_mode file=$wt/$RECORD_FILE max_bytes=$record_max"
            [ "$RECORD_FALLBACK" = 0 ] || note 'record=fallback reason=asciinema'
        fi
        note "brief_hash=$brief_hash_value"
        note "brief_chars=${#sent}"
        [ "$jitter_max" = 0 ] || note "jitter_max=${jitter_max}s"
        [ "$launch_jitter_max" = 0 ] ||
            note "launch_jitter_max=${launch_jitter_max}s booting=$live_before"
        note "ready_timeout=${ready_timeout}s ready_poll=${ready_poll}s"
        note "trust_agents=$([ "$trust_agents" = 1 ] && printf yes || printf no)"
        if [ -n "$model_want" ]; then
            note "model=$model_want"
            note "model_key=$(model_settings_path)"
        elif model_memory_free_any; then
            note 'model=auto prefer=remembered-free'
        elif model_memory_any; then
            # The live launch prefers a clean zero-hour entry; the plan can only
            # name the preference, because the picker needs a session.
            note 'model=auto prefer=clean-zero-hour'
        fi
        note "submit_timeout=${submit_timeout}s"
        note "queue_wait=${queue_wait}s"
        [ "$wake_lock" = 0 ] || note 'wake_lock=requested'
        note "tmux=${FREEBUFF_TMUX:-tmux} -x $COLS -y $ROWS -c $wt"
        if [ "$autostop" = 1 ]; then
            note "autostop=yes idle_seconds=$idle poll=$poll"
        fi
        if [ "$max_sessions" -gt 0 ]; then
            note "max_sessions=$max_sessions live=$(live_session_count) wait_slot=$wait_slot"
        fi
        [ "$keep_warm" = 0 ] || note 'keep_warm=yes'
        [ "$evict_warm" = 0 ] || note 'evict_warm=yes'
        [ "$json" = 0 ] || launch_json_verdict ok
        return 0
    fi

    # Concord is optional. When --claims names the paths this session means
    # to edit, check them before a worktree is spent: a path an active task
    # already claims fails the launch with that task named, and a missing
    # Concord is one skipped line that changes nothing else (#69). --dry-run
    # returned above, so it only names the check it would run.
    if [ "${#claims_paths[@]}" -gt 0 ]; then
        claims_check "$ROOT" "${claims_paths[@]}" || claims_rc=$?
        if [ "$claims_rc" -eq 1 ]; then
            die "start: an active Concord task already claims one of these paths (see claimant); nothing was created"
        fi
    fi

    # The account's own usage is one GET away (#124), so an empty budget is
    # known before a worktree is spent. That is not a refusal any more (#259):
    # a zero-hour model still takes the brief, so the launch goes ahead and
    # the model choice below is required instead of being a preference. An
    # absent token, an absent curl or a server that does not answer is never a
    # reason to block a launch; those keep the pane-side refusal below.
    if [ "$nostart" = 0 ] && [ -z "$model_want" ] && account_read &&
        [ "$ACCOUNT_REMAINING" = 0 ]; then
        hours_empty=1
        note "hours=$ACCOUNT_HOURS"
        [ -z "$ACCOUNT_RESET" ] || note "reset=$ACCOUNT_RESET"
        note 'hours_empty=yes want=zero-hour'
    fi

    # Every session shares one account, so a launch is pointless while the
    # limit is reached: the pane stops on the overlay and never takes input.
    # Check before spending a worktree, and wait for a slot if asked.
    if [ "$max_sessions" -gt 0 ]; then
        local live deadline capacity_tmux held
        live=$(live_session_count)
        # Eviction is opt-in and only from the pool: a warm session whose hour
        # has expired first, then the one with the least remaining time. A
        # working session is never a candidate, and a plain run that was not
        # marked warm is never touched. --no-start needs no slot, so it never
        # kills anything.
        if [ "$live" -ge "$max_sessions" ] && [ "$evict_warm" = 1 ] &&
            [ "$nostart" = 0 ]; then
            capacity_tmux=$(tmux_bin 2>/dev/null || true)
            while [ "$live" -ge "$max_sessions" ] && [ -n "$capacity_tmux" ]; do
                warm_evict_one "$capacity_tmux" || break
                note "evicted=fb-$WARM_EVICT_NAME reason=$WARM_EVICT_REASON"
                live=$(live_session_count)
            done
        fi
        if [ "$live" -ge "$max_sessions" ]; then
            if [ "$wait_slot" = 0 ]; then
                held=$(finished_live_names "${capacity_tmux:-}")
                [ -z "$held" ] || note "holding_slot=$held"
                die "start: $live fb-* session(s) already live (--max-sessions $max_sessions); stop one, pass --evict-warm to stop a warm one, or pass --wait-slot. Nothing was created."
            fi
            deadline=$(( $(date +%s) + slot_wait ))
            note "waiting-for-slot=yes live=$live max=$max_sessions timeout=${slot_wait}s"
            # The count alone says how many sessions are in the way, never
            # which, so a wave that waited the whole timeout still had to
            # guess what to stop (#423). The finished ones are named here the
            # same way the refusal without --wait-slot names them.
            held=$(finished_live_names "${capacity_tmux:-}")
            [ -z "$held" ] || note "holding_slot=$held"
            while [ "$live" -ge "$max_sessions" ]; do
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    # Re-read at the deadline: a session can finish while it
                    # waits, and the names must be the ones still holding it.
                    held=$(finished_live_names "${capacity_tmux:-}")
                    die "start: still $live fb-* session(s) after ${slot_wait}s${held:+; $held hold a slot with a finished run (gc or stop NAME)}; nothing was created"
                fi
                sleep 5
                live=$(live_session_count)
                note "waiting-for-slot=yes live=$live"
            done
            note "slot-free=yes live=$live"
        fi
    fi

    # A brief already sent inside the ledger window is a hard error: the
    # vendor reads it as scripted use and answers with a strike. --no-start
    # sends nothing, so it has nothing to refuse.
    [ "$nostart" = 1 ] || refuse_sent_brief "$brief_hash_value"

    ensure_excludes
    mkdir -p "$ROOT/.worktrees"
    # An adopted worktree is already on the branch; only a new name spends one.
    if [ "$adopt" = 0 ]; then
        if [ -n "$base_behind_count" ] && [ "$base_behind_count" != 0 ]; then
            note "base=$base base_behind=$base_behind_count hint=git fetch origin (or pass --base origin/$base)"
        fi
        git -C "$ROOT" worktree add -b "$branch" "$wt" "$base" >/dev/null
    fi

    if [ -n "$sdk_dir" ]; then
        printf 'sdk.dir=%s\n' "$sdk_dir" >"$wt/local.properties"
    elif [ -f "$ROOT/local.properties" ]; then
        cp "$ROOT/local.properties" "$wt/local.properties"
    fi

    if [ -n "$task_file" ]; then
        [ -f "$task_file" ] || die "start: task file not found: $task_file"
        cp "$task_file" "$wt/.task.md"
    else
        write_task "$wt/.task.md" "$slug" "$issue" "$title" "$url" "$branch" "$base" "$pr_base"
    fi
    # The paths were checked above; this is what makes the agent claim the
    # same ones, so the next session's check names this task (#69).
    if [ "${#claims_paths[@]}" -gt 0 ]; then
        claims_task_note "$wt/.task.md" "${claims_paths[@]}"
    fi

    if [ "$adopt" = 1 ]; then
        note "adopted=$wt"
    else
        note "created=$wt"
    fi
    [ "$RECORD_FALLBACK" = 0 ] ||
        ready_note "$wt" 'record=fallback reason=asciinema'
    note "branch=$branch"
    [ "$pr_base" = "$base" ] || note "pr_base=$pr_base"
    note "task=$wt/.task.md"
    note "result=$result"

    if [ "$nostart" = 1 ]; then
        [ -z "$model_want" ] ||
            note "model=$model_want applied=no (--no-start launches no session)"
        [ "$json" = 0 ] || launch_json_verdict ok
        return 0
    fi

    local tmux fb cmd
    tmux=$(tmux_bin) || die "start: tmux not found; install tmux or set FREEBUFF_TMUX"
    fb=$(freebuff_bin) || die "start: freebuff not found; set FREEBUFF_BIN"
    # A server that outlived a dropped mount is alive and still lists its
    # sessions, and every shell it starts dies in getcwd before the client
    # runs, so `has-session` cannot see it and the launch reads as a vendor
    # exit (#396). Probe the server this launch would use, before a session is
    # spent on it: the stale one is named, and --restart-tmux replaces it.
    if ! tmux_server_guard "$tmux" "$wt" "$restart_tmux"; then
        die "start: the tmux server cannot start a shell in $wt (reason=stale-tmux): it predates a dropped mount and still holds a dead handle on it, so every launch in it dies before the client runs. Restart it with tmux kill-server (it ends every fb-* session of that server, so check sessions first) and retry, or pass --restart-tmux to have this launch do it. No session was started and no key was typed, so the worktree is kept ($wt) with nothing in it that ran: the name is not stranded, and the next start on --name $name --branch $branch adopts it instead of refusing it."
    fi
    # The lock is asked for after the preflight and before tmux starts, so the
    # server it is meant to protect is never launched without it. The result is
    # recorded for status and sessions; it is never fatal and never released.
    if [ "$wake_lock" = 1 ]; then
        wake_lock_acquire "$wt" || true
    fi
    # Never pass --trust-agents unless asked: it loads repository-supplied
    # agent files and mcp.json with the user's permissions. A worktree that
    # needs it says so through the trust prompt, which start reports below.
    if [ "$trust_agents" = 1 ]; then
        printf -v cmd 'TERM=xterm-256color %q --cwd %q --trust-agents' "$fb" "$wt"
    else
        printf -v cmd 'TERM=xterm-256color %q --cwd %q' "$fb" "$wt"
    fi
    # The client's own stderr is kept in the worktree, not only on the pane: a
    # client that dies at once takes its pane with it, and a refusal that can
    # quote `error: ...` names the cause instead of the elapsed time (#349).
    printf -v cmd '%s 2> %q' "$cmd" "$wt/$CLIENT_ERR_FILE"
    # The vendor recorder wraps the client instead of the pane, so asciinema
    # writes the file itself; the builtin writer is opened on the pane below.
    if [ "$record_mode" = asciinema ]; then
        # --overwrite is refused alongside --append by asciinema 3, and a new
        # worktree has no cast to replace, so the recorder only ever appends.
        printf -v cmd '%q rec --append %q -c %q' \
            "$(asciinema_bin)" "$wt/$RECORD_FILE" "$cmd"
    fi
    # #311/#319: the session inherits the CI-only suite policy, and every
    # test area refuses without --local-ok, not only a run through the
    # runners. Set after the recorder wrapped the client, so the variable
    # reaches Freebuff itself.
    if [ "$no_local_suite" = 1 ]; then
        printf -v cmd 'FREEBUFF_SUITE_CI_ONLY=1 %s' "$cmd"
        ready_note "$wt" 'suite_policy=ci-only'
    fi
    # The session reports to Concord under an identity of its own (#104), set
    # outermost so nothing after it can drop the variables: the client reads
    # its environment, the `.agents/mcp.json` `env` block resolves `$VAR` from
    # that environment, and every child the brief starts inherits both. The id
    # is the session name, so it exists only while the session does; without a
    # Concord to report to, the command is unchanged and one line says so.
    if concord_env=$(concord_identity "$name" "$wt"); then
        printf -v cmd '%s %s' "$concord_env" "$cmd"
        ready_note "$wt" "concord=identity agent=freebuff:$name root=$wt"
    else
        ready_note "$wt" 'concord=skipped reason=no-concord'
    fi
    # Stagger the launch itself, not only the send: a second client that
    # reaches tmux in the same second as a booting one is the case #138
    # stopped on, and a retry succeeding seconds later is the proof it is a
    # race. The bound is the one the send uses, and the line is recorded so a
    # launch that then times out shows the delay it already paid.
    if [ "$launch_jitter_max" -gt 0 ]; then
        launch_jitter=$((RANDOM % (launch_jitter_max + 1)))
        ready_note "$wt" "launch_delay=${launch_jitter}s max=${launch_jitter_max}s booting=$live_before"
        sleep "$launch_jitter"
    fi
    "$tmux" new-session -d -s "$session" -x "$COLS" -y "$ROWS" -c "$wt" "$cmd"

    # The cast opens before the TUI is trusted, so the boot frame is part of
    # the evidence. Every failure here is logged and swallowed: a disk that is
    # full or a tmux without pipe-pane must not cost the launch, because the
    # session is still worth running without its recording.
    if [ "$record_mode" != off ]; then
        local record_start_ns record_start_at
        record_start_ns=$(record_ns_now)
        record_start_at=$(date +%s 2>/dev/null || true)
        is_num "$record_start_at" || record_start_at=''
        if record_write_state "$wt" "$record_mode" "$RECORD_FILE" \
            "$record_start_ns" "$record_start_at" '' '' ''; then
            ready_note "$wt" "record=started mode=$record_mode file=$RECORD_FILE max_bytes=$record_max session=$session"
        else
            record_log "$wt" 'stopped reason=state'
        fi
        if [ "$record_mode" = builtin ]; then
            record_geometry "$tmux" "$session"
            if record_header "$wt/$RECORD_FILE" "$RECORD_WIDTH" "$RECORD_HEIGHT"; then
                # tmux keeps a pane's pipe registration for the life of the
                # session and `-o` only opens when none is set, so a session
                # name reused after a crash can still be piped to a command
                # that died. The stale pipe is closed first, and a close that
                # fails is named rather than swallowed (#199).
                record_detach "$tmux" "$session" ||
                    record_log "$wt" 'stopped reason=pipe-stale'
                # The writer runs under the shell that is already running this
                # file, not through the artifact's shebang: tmux's shell would
                # need the shebang's interpreter to exist on the host, and a
                # missing `/usr/bin/env` or a copy without its exec bit killed
                # the writer before its first frame (#594).
                pipe_cmd=$(printf '%q %q --root %q record-writer --file %q --start-ns %q --max-bytes %q --worktree %q' \
                    "${BASH:-bash}" "$(tool_path)" "$ROOT" "$wt/$RECORD_FILE" \
                    "$record_start_ns" "$record_max" "$wt")
                "$tmux" pipe-pane -o -t "$session" "$pipe_cmd" 2>/dev/null ||
                    record_log "$wt" 'stopped reason=pipe-pane'
            else
                record_log "$wt" 'stopped reason=cast'
            fi
        fi
    fi

    wait_ready "$tmux" "$session" "$wt" "$ready_timeout" "$ready_poll" || ready_rc=$?
    if [ "$ready_rc" -eq 2 ]; then
        # The concurrent-session overlay is a refusal, not a slow start. Its
        # Enter key takes over another live session, so no keys are typed at
        # all; the worktree and the sentence are kept so status reports refused
        # until stop. The hours overlay is different (#259): Escape only
        # dismisses it, and the model choice below switches to a zero-hour
        # model before the brief, so the launch can still proceed.
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        # One concurrent session per model (#304). The vendor's "in use
        # elsewhere" overlay is narrower than the account-wide limit and it is
        # not a refusal of the brief: another session already holds this
        # model, and the same text runs on a different one. Its Enter moves
        # the session here and stops the other instance, so nothing is typed
        # and no .refusal is written; both ways out are named instead.
        if printf '%s\n' "$pane" | grep -qiE "$MODEL_BUSY_RE"; then
            kill_session_settle "$session" "$wt"
            note 'refused=yes'
            note "session=$session"
            note 'refusal=model-busy'
            note 'sent=no'
            record_log "$wt" 'refusal=model-busy sent=no'
            die "spawn-freebuff-agent: another session is already on this model: one concurrent session per model is allowed, and that model is in use (no keys typed; the overlay's Enter would move the session here and stop the other one). Stop the session holding it (sessions lists the live ones, stop NAME ends one), or start this launch with --model NAME for a free model. Worktree kept at $wt"
        fi
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the launch'
        if refusal_is_hours "$refusal"; then
            hours_from=$(model_refused_names "$pane" | head -n 1)
            model_refusal_note "$pane" || true
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            hours_polls=$(ready_polls "$ready_timeout" "$ready_poll")
            hours_i=0
            while [ "$hours_i" -lt "$hours_polls" ]; do
                pane=$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)
                if composer_cleared "$pane" &&
                    composer_line "$pane" | grep -qF 'Enter a coding task'; then
                    break
                fi
                hours_i=$((hours_i + 1))
                sleep "$ready_poll"
            done
            if [ "$hours_i" -ge "$hours_polls" ]; then
                kill_session_settle "$session" "$wt"
                note "session=$session"
                note 'hours=left'
                note 'model=none'
                note 'reason=draft-dirty'
                note 'sent=no'
                die "start: the hours overlay in $session did not clear the composer after Escape; stopped it, worktree kept ($wt)."
            fi
            # Escape settled the composer, so readiness is satisfied: the
            # overlay was the refusal, not a slow TUI. Without this reset the
            # generic ready-failure branch below would kill the session the
            # recovery just cleared (#259).
            ready_rc=0
            hours_recover=1
            ready_note "$wt" "hours=left from=${hours_from:--} steps=esc elapsed=$(ready_elapsed "$((hours_i + 1))" "$ready_poll")s session=$session"
        else
            refusal_record "$wt" "$refusal"
            kill_session_settle "$session" "$wt"
            note "session=$session"
            refusal_notes "$refusal" "$pane" "$tmux" "$session"
            note "refusal=$refusal"
            note 'sent=no'
            die "start: Freebuff refused the launch before the brief was sent: $refusal (no keys typed; worktree kept at $wt)"
        fi
    fi
    if [ "$ready_rc" -eq 3 ]; then
        # The trust gate is a user decision about repository-supplied code.
        # Nothing is answered: name the directory and both ways to proceed,
        # then stop the session so it cannot sit on the prompt forever.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        trust_dir="$wt/.agents"
        if [ ! -d "$trust_dir" ] && [ -d "$ROOT/.worktrees/.agents" ]; then
            trust_dir="$ROOT/.worktrees/.agents"
        fi
        kill_session_settle "$session" "$wt"
        ready_note "$wt" "ready=trust-prompt elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session dir=$trust_dir"
        note "session=$session"
        note 'trust_prompt=yes'
        note "trust_dir=$trust_dir"
        note 'sent=no'
        launch_show '--- pane lines the check read ---' "$pane"
        if [ "$trust_agents" = 1 ]; then
            die "start: Freebuff stopped at its trust prompt for $trust_dir in $session even though --trust-agents was passed; it did not load repository-supplied agent files. No key was typed; stopped it, worktree kept ($wt)."
        fi
        die "start: Freebuff stopped at its trust prompt for $trust_dir in $session: it loads repository-supplied .agents files and mcp.json only after that directory is trusted. Answer y once in an interactive launch in $wt (freebuff --cwd $wt), or rerun start with --trust-agents to load it without asking. No key was typed; stopped it, worktree kept ($wt)."
    fi
    if [ "$ready_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        launch_show '--- last pane lines ---' "$pane"
        # The session is stopped below, so this frame is the last evidence of
        # why it never took input. Record it, with the stty reading in the
        # timeout lines, so the next occurrence is diagnosable after the
        # terminal is gone (#138; the first two left nothing in the log).
        ready_pane_dump "$wt" "$pane"
        # A pane that never reached raw input can never accept the brief, so it
        # is dead weight. Kill only the session; the worktree and branch stay.
        kill_session_settle "$session" "$wt"
        case "$READY_REASON" in
            stty)
                # Name the binary, the tty and its own error: a toybox stty
                # without -F, or a pty this user cannot open, is not a slow
                # cold start and must not read as one.
                ready_note "$wt" "ready=no reason=stty elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=$READY_TTY command=$READY_STTY error=$READY_ERROR"
                die "start: raw-mode check failed in $session after ${READY_ELAPSED}s: tty=$READY_TTY command=$READY_STTY -a -F $READY_TTY error=$READY_ERROR; stopped it, worktree kept ($wt). Set FREEBUFF_STTY to a GNU stty if this one does not support -F."
                ;;
            no-tty)
                ready_note "$wt" "ready=no reason=no-tty elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session"
                die "start: tmux reported no pane tty for $session after ${READY_ELAPSED}s (tmux display-message -p '#{pane_tty}'); stopped it, worktree kept ($wt)."
                ;;
            no-session)
                # A client that dies at once is not a slow one (#349): every
                # launch shares one account and its admission lock, so another
                # live session is the usual cause and is named here instead of
                # left for the operator to find with tmux. The tmux pane died
                # with the client, so the sentence it printed is read from the
                # stderr the launch redirected into the worktree, and a checkout
                # that could not be read is named as the other cause.
                others=$("$tmux" list-sessions -F '#{session_name}' 2>/dev/null |
                    grep '^fb-' | grep -vx "$session" | tr '\n' ',' |
                    sed 's/,$//' || true)
                client=''
                if [ -f "$wt/$CLIENT_ERR_FILE" ]; then
                    client=$(sed -n 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d; p; q' \
                        "$wt/$CLIENT_ERR_FILE" 2>/dev/null || true)
                fi
                cause=''
                hint=''
                reason=no-session
                case "$client" in
                    *'Transport endpoint is not connected'*|\
                    *'cannot access parent directories'*|*getcwd:*)
                        cause=worktree-unreadable
                        hint="the checkout $wt could not be read at startup (a dropped mount does this); retry once it is back"
                        ;;
                    '')
                        ;;
                    *)
                        cause=client-error
                        ;;
                esac
                # The one cause a dropped mount leaves even when the client
                # wrote nothing (#396): the server's shell dies in getcwd
                # before the client starts, so the stderr above stays empty.
                # Probe the server itself and name the command that fixes it,
                # instead of leaving a failure that points at the vendor.
                probe_rc=0
                tmux_server_probe "$tmux" "$wt" || probe_rc=$?
                if [ "$probe_rc" = 1 ]; then
                    reason=stale-tmux
                    cause=stale-tmux
                    hint="the tmux server predates a dropped mount and cannot start a shell in $wt; restart it with tmux kill-server (it ends every fb-* session of that server) and retry, or rerun with --restart-tmux. Nothing ran in the kept worktree, so the retry on $name adopts it"
                elif [ -z "$hint" ] && [ -n "$others" ]; then
                    hint="freebuff admits one interactive client per account, so stop $others first (stop ${others%%,*}) or retry"
                fi
                ready_note "$wt" "ready=no reason=$reason elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session${others:+ others=$others}${cause:+ cause=$cause}${client:+ client=$client}"
                die "start: session $session exited before it reached raw input after ${READY_ELAPSED}s${client:+ — the client printed: $client}.${hint:+ ${hint};} stopped it, worktree kept ($wt)."
                ;;
            canonical-drawn)
                # The pane is drawn and its tty never went raw: a brief typed
                # here is line-buffered, not submitted, and the deadline is
                # not the problem. Name the race and the retry instead of
                # sending the operator back to --ready-timeout.
                ready_note "$wt" "ready=timeout reason=canonical-drawn elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=$READY_TTY stty_out=$READY_STTY_OUT retry=safe"
                die "start: the TUI is drawn in $session but its tty never left canonical mode after ${READY_ELAPSED}s (tty=$READY_TTY, stty: $READY_STTY_OUT): the resting prompt is on screen, yet a brief typed there would be line-buffered rather than submitted. A client that came up while another one was booting is the usual cause — every launch shares one account and its admission lock, and a retry seconds later usually clears it — and a larger --ready-timeout cannot fix a pane that is already drawn. Nothing was typed and the worktree is kept ($wt); retry=safe: launch the same issue under another --name, or remove that worktree and branch first."
                ;;
            *)
                ready_note "$wt" "ready=timeout elapsed=${READY_ELAPSED}s timeout=${ready_timeout}s poll=${ready_poll}s session=$session tty=${READY_TTY:-none} stty_out=${READY_STTY_OUT:-none} retry=safe"
                die "start: TUI did not reach raw input in $session after ${READY_ELAPSED}s (--ready-timeout $ready_timeout, --ready-poll $ready_poll); stopped it, worktree kept ($wt). A cold first launch can need a larger --ready-timeout. Nothing was typed, so retry=safe: launch the same issue under another --name, or remove the kept worktree and branch first."
                ;;
        esac
    fi

    # A model the remembered set saw queueing today is not an equal choice at
    # launch time (#269). With no --model the launch prefers a zero-hour entry
    # the set does not remember queueing, using the same picker walk as every
    # other switch. This is a preference, not a gate: a launch that cannot
    # make the switch goes ahead on the client's own model, because losing the
    # worktree over a preference would cost more than the queue it avoids.
    # The set's free entry is preferred (#259), then a clean one (#269). An
    # hours-empty budget or an hours overlay makes the choice required: there
    # is nothing to send on the client's default model. Otherwise it stays a
    # preference, because losing the worktree over a preference costs more
    # than the queue it avoids.
    if [ -z "$model_want" ] && [ "$nostart" = 0 ] &&
        { model_memory_free_any || model_memory_any ||
            [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; }; then
        if ! model_key_take "$wt"; then
            ready_note "$wt" "model=none reason=key-lock detail=$MODEL_KEY_ERROR session=$session"
            if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                kill_session_settle "$session" "$wt"
                note "session=$session"
                note 'model=none'
                note 'sent=no'
                die "start: no zero-hour model could be chosen because the client's model key is locked ($MODEL_KEY_ERROR); stopped it, worktree kept ($wt)."
            fi
        else
            trap 'model_key_put_back "${wt-}"' EXIT
            if model_choose "$tmux" "$session" "$wt" ''; then
                model_source=picker
                model_memory_free "$MODEL_RESOLVED" && model_source=remembered
                ready_note "$wt" "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE") queue=clean source=$model_source elapsed=${PICKER_ELAPSED}s session=$session"
            elif [ "$MODEL_NO_TARGET" = 1 ]; then
                # Every zero-hour entry is remembered as queued or costing
                # hours. Name that rather than pretending the launch has no
                # model. A preference lets the client's default take the
                # brief; an empty budget cannot.
                ready_note "$wt" "model=none reason=no-zero-hour session=$session"
                if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                    kill_session_settle "$session" "$wt"
                    note "session=$session"
                    note 'model=none'
                    note "model_error=$MODEL_ERROR"
                    note 'sent=no'
                    die "start: no zero-hour model is available (every free entry is remembered queueing or costing hours); stopped it, worktree kept ($wt)."
                fi
            else
                ready_note "$wt" "model=none reason=picker detail=$MODEL_ERROR session=$session"
                if [ "$hours_empty" = 1 ] || [ "$hours_recover" = 1 ]; then
                    kill_session_settle "$session" "$wt"
                    note "session=$session"
                    note 'model=none'
                    note "model_error=$MODEL_ERROR"
                    note 'sent=no'
                    die "start: no zero-hour model could be chosen ($MODEL_ERROR); stopped it, worktree kept ($wt)."
                fi
            fi
        fi
    fi

    # The model is chosen before the brief is typed. A launch that lands on a
    # model whose hour costs two is exactly what #125 exists to stop, and the
    # picker is the only switch the client offers. A choice that cannot be
    # made or confirmed sends no brief: the session is stopped and the
    # worktree kept, like every other failed launch.
    if [ -n "$model_want" ]; then
        # The switch writes the client's one model key, so it runs under a
        # lock every launch shares and the key this launch found is put back
        # afterwards (#134). A lock that cannot be taken switches nothing.
        if ! model_key_take "$wt"; then
            kill_session_settle "$session" "$wt"
            note "session=$session"
            note "model_want=$model_want"
            note "model_key=$MODEL_KEY_ERROR"
            note 'sent=no'
            die "start: could not isolate the client's model key for '$model_want': $MODEL_KEY_ERROR. Nothing was switched or sent; stopped it, worktree kept ($wt)."
        fi
        # Every way out of start from here puts the key back, including the
        # dies below: a launch that fails after the switch must not leave the
        # client's key on a model it never ran.
        trap 'model_key_put_back "${wt-}"' EXIT
        if ! model_choose "$tmux" "$session" "$wt" "$model_want"; then
            pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
            "$tmux" send-keys -t "$session" Escape 2>/dev/null || true
            kill_session_settle "$session" "$wt"
            note "session=$session"
            note "model_want=$model_want"
            note "model_error=$MODEL_ERROR"
            note 'sent=no'
            launch_show '--- pane lines the check read ---' "$pane"
            die "start: could not choose model '$model_want' in $session: $MODEL_ERROR. No brief was sent; stopped it, worktree kept ($wt)."
        fi
        # The picker's own price line is the answer to whether this run spends
        # hours: `free` means it printed no multiplier under the entry.
        ready_note "$wt" "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE") elapsed=${PICKER_ELAPSED}s session=$session"
        # What the switch wrote, for the same reason the snapshot is recorded:
        # the pair is what makes a key left behind visible after the fact.
        model_key_set=$(model_key_value "$(model_settings_path)")
        ready_note "$wt" "model_key=set value=${model_key_set:-none}"
        # The rate and the budget are both known now (#133), so a switch onto
        # a model the remaining hours cannot pay for is refused here, before
        # the brief is typed, instead of spending a submit to learn what the
        # account already said. The budget is the account's figure when it
        # answers and the picker's own `N/M hours remaining` line when it
        # does not; the rate is the account's prices map when it names this
        # model and the picker's own price line when it does not. A model
        # that spends none of the budget always passes, and an unknown budget
        # never blocks a launch.
        if hours_remaining "$MODEL_FRAME"; then
            model_cost_hours "$MODEL_RESOLVED" "$MODEL_PRICE" || true
            if [ -n "$MODEL_COST_HOURS" ] &&
                hours_over_budget "$MODEL_COST_HOURS" "$REMAINING_HOURS"; then
                # The entries the budget can pay for, from the frame the
                # switch already read: naming them costs no keys.
                fits=$(model_fit_names "$MODEL_FRAME" "$REMAINING_HOURS" |
                    head -n 5 |
                    awk 'NR > 1 { printf ", " } { printf "%s", $0 }' || true)
                kill_session_settle "$session" "$wt"
                ready_note "$wt" "refused=hours want=$MODEL_RESOLVED cost=${MODEL_COST_HOURS}h remaining=$REMAINING_HOURS source=$REMAINING_SOURCE"
                note "session=$session"
                note 'refused=hours'
                note "hours=$REMAINING_SHOWN"
                if [ "$REMAINING_SOURCE" = account ] && [ -n "$ACCOUNT_RESET" ]; then
                    note "reset=$ACCOUNT_RESET"
                fi
                note "model=$MODEL_RESOLVED price=$(model_hours_cost "$MODEL_PRICE")"
                note "model_hours=$MODEL_COST_HOURS remaining=$REMAINING_HOURS source=$REMAINING_SOURCE"
                if [ -n "$fits" ]; then
                    note "hint=launch one of: $fits"
                else
                    note "hint=$(basename "$0") models --free lists the entries that spend no hours"
                fi
                note 'sent=no'
                die "start: an hour on $MODEL_RESOLVED costs $MODEL_COST_HOURS and only $REMAINING_HOURS are left ($REMAINING_SHOWN, source=$REMAINING_SOURCE); no brief was sent${fits:+ — launch one of: $fits}. Stopped it, worktree kept ($wt)."
            fi
        fi
    fi

    # A brief that is byte-identical across sessions reads as scripted use to
    # the vendor, which refuses the message and counts a strike. `sent` was
    # composed from the session, branch, worktree and issue, and its hash
    # cleared the ledger above, so this exact text has not been sent recently.
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        note "jitter=${jitter}s max=${jitter_max}s"
        sleep "$jitter"
    fi
    # The chat title before the send is the baseline the proof compares
    # against; `Chat: New chat` becoming the task's name is one of the two
    # ways a swallowed Enter is told apart from an accepted one.
    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "$sent"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    # The Enter is not proof. A pane that is ready can still swallow it: the
    # composer clears and the session sits at the idle prompt with no turn,
    # which used to print started=yes. Wait for the input line to clear and
    # for the turn to begin (or the title to change), bounded by
    # --submit-timeout. Nothing is retyped: a brief that cannot be proven is
    # reported, not doubled.
    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$ready_poll" || submit_rc=$?
    if [ "$submit_rc" -eq 0 ]; then
        # A queued brief is not a running agent (#267), so the launch gets the
        # same bounded policy as send: wait, leave the model within the shared
        # budget, or print the verdict. The brief is HELD and re-sent by the
        # switch, and the session is kept either way: the message is parked,
        # not lost, so stopping it would be the only worse answer.
        QUEUE_LEFT=0
        queue_rc=0
        queue_policy "$tmux" "$session" "$name" "$sent" \
            "$submit_timeout" "$ready_poll" "$queue_wait" || queue_rc=$?
        case "$queue_rc" in
            0) [ "$QUEUE_LEFT" = 0 ] || SUBMIT_PROOF=turn-began ;;
            *) SUBMIT_PROOF=queued ;;
        esac
    fi
    if [ "$submit_rc" -eq 2 ]; then
        # The vendor's anti-automation answer arrives as a finished turn, not
        # as chrome: the sentence is above the resting prompt and the session
        # looks idle. An hours refusal is recoverable (#259): the charged
        # model is left for a zero-hour one and the same brief is sent again,
        # proven before the launch calls itself started. Any other refusal is
        # recorded and stopped as before.
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        if refusal_is_hours "$refusal"; then
            if model_key_ensure "$wt"; then
                trap 'model_key_put_back "${wt-}"' EXIT
                hours_rc=0
                hours_leave "$tmux" "$session" "$name" "$sent" "$model_want" \
                    "$submit_timeout" "$ready_poll" || hours_rc=$?
                model_key_put_back "$wt"
                case "$hours_rc" in
                    0)
                        submit_rc=0
                        SUBMIT_PROOF=turn-began
                        ;;
                    2)
                        submit_rc=0
                        SUBMIT_PROOF=queued
                        QUEUE_LEFT=0
                        queue_rc=0
                        queue_policy "$tmux" "$session" "$name" "$sent" \
                            "$submit_timeout" "$ready_poll" "$queue_wait" || queue_rc=$?
                        case "$queue_rc" in
                            0) [ "$QUEUE_LEFT" = 0 ] || SUBMIT_PROOF=turn-began ;;
                            *) SUBMIT_PROOF=queued ;;
                        esac
                        ;;
                esac
            else
                note "hours=left session=$session model=none switched=no sent=no reason=key-locked detail=$MODEL_KEY_ERROR"
            fi
        fi
    fi
    if [ "$submit_rc" -eq 2 ]; then
        refusal_record "$wt" "$refusal"
        # The ledger honours the anti-automation refusal, not a full queue:
        # a slot refusal is retryable, so it must not poison the brief hash
        # (issue #556). Only a scripted/automated refusal is remembered.
        if ! refusal_is_slots "$refusal"; then
            # Reuse the #48 ledger: this exact text was refused, so it must
            # never be typed again, even after it would have aged out of the
            # window.
            brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        fi
        # A slot refusal leaves nothing to inspect: stop the session so the
        # vendor slot is freed (issue #556).
        if refusal_is_slots "$refusal"; then
            kill_session_settle "$session" "$wt"
        fi
        # A retryable refusal (slot, hours) never took a turn, so the
        # checkout it just made holds nothing: drop it so the next dispatch
        # of the same task does not trip over worktree-exists (#562).
        if { refusal_is_slots "$refusal" || refusal_is_hours "$refusal"; } && \
            worktree_unused "$wt" "$branch" "$session"; then
            git -C "$ROOT" worktree remove --force "$wt" 2>/dev/null || true
            git -C "$ROOT" branch -D "$branch" 2>/dev/null || true
        fi
        note "session=$session"
        refusal_notes "$refusal" "$pane" "$tmux" "$session"
        note "refusal=$refusal"
        # The overlay was already on screen at the first poll, so the window
        # was not spent: name the elapsed time that proved it.
        note "submit_elapsed=${SUBMIT_ELAPSED}s"
        note 'resent=no'
        die "start: Freebuff refused the brief: $refusal (not resent; worktree kept at $wt)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        # The brief was typed but never submitted. A session that looks alive
        # and does nothing is the failure this tool exists to prevent, so say
        # sent=no, show the pane the check read, stop the session and fail.
        # The worktree and branch stay, like every other failed launch.
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        ready_note "$wt" "submit=no elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
        kill_session_settle "$session" "$wt"
        note "session=$session"
        note 'sent=no'
        note 'submit_proof=none'
        note "submit_elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s"
        note 'resent=no'
        launch_show '--- pane lines the check read ---' "$pane"
        die "start: the brief did not prove submission in $session after ${SUBMIT_ELAPSED}s (--submit-timeout $submit_timeout, --ready-poll $ready_poll): the turn never began and the chat title did not change. No keys were retyped, stopped it, worktree kept ($wt)."
    fi

    # A turn that began can still draw a refusal as its reply: the vendor's
    # anti-automation (or slot) box is painted in the same pane after the
    # keystroke, and proof=turn-began reads that change as a turn. Catch it
    # here, before the launch is recorded as proven: record the strike, leave
    # submit unproven, stop the session and fail (issue #563).
    pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
    refusal=$(refusal_sentence "$pane")
    if [ -n "$refusal" ]; then
        refusal_record "$wt" "$refusal"
        if ! refusal_is_slots "$refusal"; then
            brief_ledger_mark_refused "$brief_hash_value" "$name" "$branch"
        fi
        kill_session_settle "$session" "$wt"
        # A retryable refusal (slot, hours) never took a turn: drop the
        # checkout so the next dispatch does not trip over worktree-exists
        # (#562). Scripted refusals keep their worktree for inspection.
        if { refusal_is_slots "$refusal" || refusal_is_hours "$refusal"; } && \
            worktree_unused "$wt" "$branch" "$session"; then
            git -C "$ROOT" worktree remove --force "$wt" 2>/dev/null || true
            git -C "$ROOT" branch -D "$branch" 2>/dev/null || true
        fi
        ready_note "$wt" "submit=no reason=refused elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s session=$session"
        note "session=$session"
        note "refusal=$refusal"
        note 'resent=no'
        if strike_read; then
            die "start: Freebuff refused the brief after submit: $refusal (refused=scripted strikes=$STRIKE_COUNT reset=${STRIKE_RESET:--}; not resent; worktree kept at $wt)"
        else
            die "start: Freebuff refused the brief after submit: $refusal (refused=scripted; not resent; worktree kept at $wt)"
        fi
    fi

    # Recorded only once the send is proven, so a launch that was swallowed
    # (text nobody saw) never blocks a deliberate retry with that text.
    brief_ledger_record "$brief_hash_value" "$name" "$branch"
    # The proven launch is the only one that moves the wave's clock (#401): a
    # refused, unproven or --no-start launch leaves the spacing where it was.
    launch_record "$wt" "$name"
    # A proven turn on a model whose picker line said free is the observation
    # the next launch prefers. The refusal path above recorded the negative
    # observation; this is the positive one, and it never learns a priced model
    # as free.
    model_memory_success "$MODEL_RESOLVED" "$MODEL_PRICE" || true
    ready_note "$wt" "submit=yes proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s timeout=${submit_timeout}s poll=${ready_poll}s session=$session"
    # The first proven submission opens the paid hour. Record the window it
    # bought next to the worktree, so a later reuse knows when /new stops being
    # free instead of assuming 60 minutes from the process start (#129).
    if hour_record "$wt"; then
        ready_note "$wt" "hour=started_at=${HOUR_LOCAL_STARTED_AT:--} ends_at=${HOUR_LOCAL_ENDS_AT:--}"
        note "hour_started_at=${HOUR_LOCAL_STARTED_AT:--}"
        note "hour_ends_at=${HOUR_LOCAL_ENDS_AT:--}"
    fi
    # The hold is written only now: a run that never proved its submission has
    # no hour to keep and no finished slot to protect. The marker is what
    # sessions, gc --keep-warm and a later start --evict-warm read.
    if [ "$keep_warm" = 1 ]; then
        if warm_record "$wt"; then
            ready_note "$wt" "warm=kept until=${HOUR_LOCAL_ENDS_AT:--}"
            note "warm=yes until=${HOUR_LOCAL_ENDS_AT:--}"
        else
            note 'warm=no reason=marker-failed'
        fi
    fi
    # The switch has done its work: the snapshot goes back now, before any
    # later step can fail with the client's key still on this launch's model.
    model_key_put_back "$wt"
    note "session=$session"
    note 'sent=yes'
    note "submit_proof=${SUBMIT_PROOF} elapsed=${SUBMIT_ELAPSED}s"
    note "started=yes"
    launch_show "$("$tmux" capture-pane -p -t "$session" -S -8 2>/dev/null || true)"

    # The issue number is not recoverable from a live session later (the pane
    # shows a prompt, not flags), so it is written next to the worktree here
    # and every later transition reuses it.
    if [ "$no_gh" != 1 ] && [ -n "$issue" ]; then
        printf 'issue=%s\nslug=%s\nbranch=%s\nsession=%s\n' \
            "$issue" "$slug" "$branch" "$session" >"$wt/$GH_STATE_FILE"
        gh_state "$wt" working "🤖 **subagent working** — session \`$session\`, branch \`$branch\`, worktree \`.worktrees/$name\`. The label moves to \`status:blocked\` / \`status:done\` as it runs; \`spawn-freebuff-agent status $name\` is the local view."
    fi

    if [ "$autostop" = 1 ]; then
        local script log watcher_pid
        local -a watcher_flags=(--idle-seconds "$idle" --poll "$poll") watcher_cmd=()
        [ "$keep_warm" = 0 ] || watcher_flags+=(--keep-warm)
        case "$0" in
            */*) script=$(cd "$(dirname "$0")" && pwd)/$(basename "$0") ;;
            *) script=$(command -v "$0" 2>/dev/null || printf '%s' "$0") ;;
        esac
        # Re-exec through the interpreter that is running this file rather than
        # through its shebang. `#!/usr/bin/env bash` is how the artifact is
        # written, and on Termux there is no `/usr/bin/env` at all: the watcher
        # died on launch with `setsid: failed to execute ...: No such file or
        # directory`, so a finished session was never stopped, stayed live, and
        # held its vendor slot until a person noticed. `$BASH` is the running
        # shell, so the watcher starts wherever this file can.
        if [ -n "${BASH:-}" ]; then watcher_cmd=("$BASH" "$script");
        else watcher_cmd=(bash "$script"); fi
        log="$wt/.supervisor.log"
        # setsid puts the watcher in its own session, so tearing down the
        # caller's process group (a closed terminal, a finished CI step) no
        # longer takes the watcher with it. It is optional; without it nohup
        # still ignores SIGHUP, but the watcher stays in the caller's group.
        if command -v setsid >/dev/null 2>&1; then
            setsid "${watcher_cmd[@]}" --root "$ROOT" autostop "$name" \
                "${watcher_flags[@]}" </dev/null >>"$log" 2>&1 &
        else
            nohup "${watcher_cmd[@]}" --root "$ROOT" autostop "$name" \
                "${watcher_flags[@]}" </dev/null >>"$log" 2>&1 &
        fi
        watcher_pid=$!
        # watcher_state greps .supervisor.log; a note on stdout would never be
        # seen by sessions or status.
        printf 'autostop=pid:%s\n' "$watcher_pid" >>"$log"
        note "autostop=pid:$watcher_pid"
        # A watcher that died on launch used to leave one `setsid:` line in a
        # log nobody prints, and the finished session stayed live with its slot
        # (#560). Say it on the output the caller reads.
        sleep 0.2
        if ! kill -0 "$watcher_pid" 2>/dev/null; then
            printf 'autostop=failed pid:%s reason=did-not-start\n' \
                "$watcher_pid" >>"$log"
            note "autostop=failed pid:$watcher_pid reason=did-not-start (the session will not stop itself; stop it by name)"
        fi
        note "log=$log"
    fi
    [ "$json" = 0 ] || launch_json_verdict ok
}

worktree_unused() {
    # worktree_unused WORKTREE BRANCH SESSION -> 0 when a launch may adopt the
    # worktree a failed launch left behind, 1 otherwise. The four things a run
    # leaves are what make it a run: the paid-hour record is written only after
    # a proven submission, `.agent-result` and the warm marker only by a run
    # that got that far, and a live fb-* session is a session that is still
    # here. Their absence, a clean tree and a branch that never left its base
    # are the `reuse=unknown reason=no-record` status already reports (#434),
    # so adopting loses nothing and anything else belongs to resume.
    local wt=$1 branch=$2 session=$3 tmux
    [ -d "$wt" ] || return 1
    [ "$(worktree_branch "$wt" 2>/dev/null || true)" = "$branch" ] || return 1
    [ -z "$(git -C "$wt" status --short 2>/dev/null || true)" ] || return 1
    if worktree_has_own_commits "$wt"; then
        return 1
    fi
    [ ! -e "$wt/$HOUR_FILE" ] || return 1
    [ ! -e "$wt/$RESULT_FILE" ] || return 1
    [ ! -e "$wt/$WARM_FILE" ] || return 1
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        return 1
    fi
    return 0
}

