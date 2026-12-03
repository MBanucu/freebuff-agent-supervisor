# ---- the slot pool ----
# Stable slot worktrees whose checkout changes between tasks (#131). A live
# TUI's cwd is an inode, not a path string, so the slot is never moved or
# replaced: `git checkout` swaps the content under the process while the
# process keeps the directory. The old task's branch is spun out into a review
# worktree at `.worktrees/<task>`, exactly where a normal run would have been.
#
#   pool add --slots N     create `.worktrees/slot-1..N` (detached at --base)
#   pool assign SLOT       seal the old task, switch SLOT in place, spin the
#                          old branch out for review, write the new brief and
#                          send `/new <brief>` to the still-live TUI
#   pool status            list slots and the task each currently holds
slot_record_path() {
    printf '%s/%s' "$1" "$SLOT_RECORD"
}

slot_is() {
    # slot_is NAME -> 0 when NAME lives in the slot namespace, slot-*.
    case "${1:-}" in
        "${SLOT_PREFIX}"*) return 0 ;;
        *) return 1 ;;
    esac
}

slot_field() {
    # slot_field WORKTREE KEY -> the record's value, empty when it has none.
    local wt=${1-} key=${2-} file
    [ -n "$wt" ] && [ -n "$key" ] || return 0
    file=$(slot_record_path "$wt")
    [ -f "$file" ] || return 0
    sed -n "s/^${key}=//p" "$file" 2>/dev/null | head -n 1 || true
}

slot_task_name() {
    # slot_task_name WORKTREE [BRANCH] -> the task the slot currently holds,
    # e.g. `issue-124`. The record is the slot's own memory of an assignment; a
    # slot created by `pool add` and never assigned has none, so the task
    # header and then the branch name are tried. A detached slot answers
    # empty rather than inventing `issue-HEAD`. BRANCH, when passed, is the
    # branch already read for this row: sessions reads it once, and its
    # phase-1 pass may not call git, so it passes an empty one and lets phase
    # 2 fill the branch fallback in (#240).
    local wt=${1-} task issue branch=${2-__read__}
    [ -n "$wt" ] || return 0
    task=$(slot_field "$wt" task)
    if [ -n "$task" ]; then
        printf '%s' "$task"
        return 0
    fi
    issue=$(worktree_issue "$wt")
    if [ -n "$issue" ]; then
        printf 'issue-%s' "$issue"
        return 0
    fi
    [ "$branch" != __read__ ] || branch=$(worktree_branch "$wt")
    case "$branch" in
        ''|'?'|HEAD) ;;
        *) printf '%s' "${branch//\//-}" ;;
    esac
}

slot_task_generation() {
    # slot_task_generation WORKTREE -> the generation of the task it holds.
    # The record wins because `.task.md` is rewritten on each assignment; a
    # task file written before generations existed reads as 1.
    local wt=${1-} generation
    [ -n "$wt" ] || return 0
    generation=$(slot_field "$wt" generation)
    if [ -n "$generation" ]; then
        printf '%s' "$generation"
        return 0
    fi
    task_generation "$wt/.task.md"
}

slot_record_write() {
    # slot_record_write WORKTREE SLOT TASK ISSUE BRANCH GENERATION -> the
    # slot's current assignment, beside the worktree. `sessions --json` and
    # `pool status` read it so `task` and `generation` do not depend on a
    # human-readable brief or on the checkout being readable.
    local wt=$1 slot=$2 task=$3 issue=$4 branch=$5 generation=$6
    [ -d "$wt" ] || return 1
    printf 'slot=%s\ntask=%s\nissue=%s\nbranch=%s\ngeneration=%s\n' \
        "$slot" "$task" "$issue" "$branch" "$generation" \
        >"$(slot_record_path "$wt")"
}

slot_log() {
    # slot_log WORKTREE MESSAGE -> one task boundary in the run evidence. The
    # log is ignored, so it survives the checkout exactly as the evidence does.
    local wt=${1-}
    shift || true
    [ -d "$wt" ] || return 0
    printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" \
        >>"$wt/.supervisor.log"
}

worktree_branch_owner() {
    # worktree_branch_owner BRANCH -> the worktree that has refs/heads/BRANCH
    # checked out, empty when no worktree does. git refuses a second checkout
    # of one branch, so the answer decides between `checkout`, a review
    # worktree to reuse, and a refusal before anything changes.
    local branch=${1-} list path
    [ -n "$branch" ] || return 0
    list=$(git -C "$ROOT" worktree list --porcelain 2>/dev/null || true)
    printf '%s\n' "$list" | awk -v ref="refs/heads/$branch" '
        $1 == "worktree" { path = $0; sub(/^worktree /, "", path) }
        $1 == "branch" && $2 == ref { print path; exit }
    '
}

slot_review_name() {
    # slot_review_name WORKTREE -> the review worktree name the current task
    # would get, i.e. the task name. A slot with no task has no review tree.
    slot_task_name "$1"
}

pool_launch() {
    # pool_launch SLOT WORKTREE -> start the TUI in an existing slot directory
    # and wait for it to take raw input. This is a slot's first assign or the
    # relaunch after `stop SLOT`: no worktree and no branch are created here,
    # and the cwd is the stable slot path the next assignment will keep.
    local slot=$1 wt=$2 tmux fb cmd rc=0
    tmux=$(tmux_bin) || die "pool: tmux not found; install tmux or set FREEBUFF_TMUX"
    fb=$(freebuff_bin) || die "pool: freebuff not found; set FREEBUFF_BIN"
    printf -v cmd 'TERM=xterm-256color %q --cwd %q' "$fb" "$wt"
    "$tmux" new-session -d -s "fb-$slot" -x "$COLS" -y "$ROWS" -c "$wt" "$cmd"
    wait_ready "$tmux" "fb-$slot" "$wt" "$READY_TIMEOUT" "$READY_POLL" ||
        rc=$?
    if [ "$rc" -ne 0 ]; then
        local pane
        pane=$("$tmux" capture-pane -p -t "fb-$slot" -S -15 2>/dev/null || true)
        "$tmux" kill-session -t "fb-$slot" 2>/dev/null || true
        slot_log "$wt" "ready=no reason=${READY_REASON:-unknown} slot=$slot"
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        die "pool: the TUI in $slot did not become ready (reason=${READY_REASON:-unknown}); stopped it, the slot worktree is kept at $wt"
    fi
}

pool_assign() {
    # pool_assign SLOT --issue N [--branch B] [--base REF] [--name TASK]
    #             [--seal=refuse|commit|stash] [--prompt TEXT]
    #             [--submit-timeout N] [--poll N] [--max-sessions N]
    #             [--no-gh] [--dry-run] [--json]
    # The sequence from the issue, in order: finish gate, seal, snapshot,
    # checkout the new branch in place, spin the old branch out as a review
    # worktree, write the new task, send `/new <brief>`, record the slot.
    local slot='' issue='' branch='' base=main pr_base='' name=''
    local prompt_text='' seal=refuse submit_timeout="$SUBMIT_TIMEOUT"
    local poll="$READY_POLL" max_sessions=0 no_gh=0 dry=0 json=0 force=0
    local launch_gap=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --branch) branch=${2:-}; shift 2 ;;
            --base) base=${2:-}; shift 2 ;;
            --pr-base) pr_base=${2:-}; shift 2 ;;
            --name) name=${2:-}; shift 2 ;;
            --seal) seal=${2:-}; shift 2 ;;
            --seal=*) seal=${1#--seal=}; shift ;;
            --prompt) prompt_text=${2:-}; shift 2 ;;
            --submit-timeout) submit_timeout=${2:-}; shift 2 ;;
            --poll) poll=${2:-}; shift 2 ;;
            --max-sessions) max_sessions=${2:-}; shift 2 ;;
            --no-gh) no_gh=1; shift ;;
            --dry-run) dry=1; shift ;;
            --json) json=1; shift ;;
            --force) force=1; shift ;;
            --launch-gap) launch_gap=${2:-}; shift 2 ;;
            -h|--help) usage_for 'pool assign'; exit 0 ;;
            -*) die "pool assign: unsupported argument: $1" ;;
            *)
                if [ -z "$slot" ]; then
                    slot=$1
                else
                    die "pool assign: unexpected argument: $1"
                fi
                shift
                ;;
        esac
    done
    [ -n "$slot" ] || die "pool assign: SLOT is required"
    valid_name "$slot" || die "pool assign: invalid slot name"
    slot_is "$slot" ||
        die "pool assign: $slot is not a slot; slots are named ${SLOT_PREFIX}N"
    case "$issue" in
        ''|*[!0-9]*) die "pool assign: --issue must be a number" ;;
    esac
    case "$prompt_text" in
        *$'\n'*|*$'\t'*) die "pool assign: --prompt must be one line" ;;
    esac
    case "$seal" in
        refuse|commit|stash) ;;
        *) die "pool assign: --seal must be refuse, commit or stash" ;;
    esac
    is_num "$max_sessions" || die "pool assign: --max-sessions must be a number"
    is_num "$submit_timeout" ||
        die "pool assign: --submit-timeout must be a number of seconds"
    [ "$submit_timeout" -ge 1 ] ||
        die "pool assign: --submit-timeout must be at least 1 second"
    is_duration "$poll" ||
        die "pool assign: --poll must be a positive number of seconds"
    [ -n "$launch_gap" ] || launch_gap=$(launch_gap_default)
    is_num "$launch_gap" ||
        die "pool assign: --launch-gap must be a number of seconds (0 disables the spacing)"

    # An assignment types `/new <brief>`, so it is the day's gate, not this
    # slot's: refused before the seal, the checkout or a key, the first
    # refusal ends a batch loop instead of taking the next slot (#391).
    strike_gate 'pool assign' "$force"
    # An assignment sends a brief, so the wave's spacing covers it too: the
    # first refusal stops a batch instead of taking the next slot (#401).
    launch_gate 'pool assign' "$launch_gap" "$force"

    branch=${branch:-"issue/$issue"}
    name=${name:-"issue-$issue"}
    pr_base=${pr_base:-$base}
    valid_name "$name" || die "pool assign: task name may only contain letters, digits, _ and -"
    [ -n "$branch" ] || die "pool assign: branch is empty"

    local wt="$ROOT/.worktrees/$slot" session="fb-$slot" tmux='' live=0 pane=''
    local created=0 old_branch old_task old_gen old_issue old_head
    local generation state sentence refusal brief brief_hash_value
    local jitter_max jitter title_before submit_rc slug title url review_name=''
    local review_wt='' review='' sealed='' dirty snap f owner prefix=''

    ensure_excludes
    mkdir -p "$ROOT/.worktrees"
    if [ ! -d "$wt" ]; then
        git -C "$ROOT" rev-parse --verify "$base^{commit}" >/dev/null 2>&1 ||
            die "pool assign: base ref not found: $base (nothing was created)"
        git -C "$ROOT" worktree add --detach "$wt" "$base" >/dev/null ||
            die "pool assign: could not create the slot worktree at $wt"
        created=1
    fi

    old_branch=$(worktree_branch "$wt")
    old_task=$(slot_task_name "$wt")
    old_gen=$(slot_task_generation "$wt")
    old_issue=$(worktree_issue "$wt")
    if [ "$old_branch" = '?' ] || [ "$old_branch" = 'HEAD' ]; then
        old_branch=''
        old_task=''
    fi

    # The finish gate: a slot may be idle, done, blocked or failed. A working
    # pane is never reassigned, and an overlay is refused before its Enter
    # could take over a sibling or open the model picker. Nothing is typed.
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
        live=1
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        if printf '%s\n' "$pane" | grep -qiE "$REFUSAL_OVERLAY_RE|$HOURS_OVERLAY_RE"; then
            die "pool assign: $session is on the concurrent-session overlay or the hours overlay; no keys were sent (stop it first)"
        fi
        if printf '%s\n' "$pane" | grep -qiE "$RELEASED_OVERLAY_RE"; then
            die "pool assign: $session is on the released-session overlay; no keys were sent (it has no composer; start a new session instead)"
        fi
        state=$(session_state "$slot")
        case "$state" in
            idle|done|blocked|failed) ;;
            *)
                die "pool assign: $session is $state, not idle/done/blocked/failed; no keys were sent (stop it --graceful first, then assign again)"
                ;;
        esac
    fi

    # A retry on the same issue reuses the slot in place: no checkout, no
    # review tree for a branch that is still the one being worked on, only a
    # new generation and a new brief.
    if [ -n "$old_branch" ] && [ "$branch" = "$old_branch" ]; then
        generation=$((old_gen + 1))
    else
        generation=1
    fi

    if [ "$dry" = 1 ]; then
        if [ "$json" = 1 ]; then
            printf '{"slot": %s, "task": %s, "issue": %s, "branch": %s, "base": %s, "generation": %s, "previous": %s, "seal": %s, "review": %s, "sent": false}\n' \
                "$(json_str "$slot")" "$(json_str "$name")" "$(json_nullable_num "$issue")" \
                "$(json_str "$branch")" "$(json_str "$base")" "$generation" \
                "$(json_nullable_str "$old_task")" "$(json_str "$seal")" \
                "$(json_nullable_str "$(slot_review_name "$wt")")"
        else
            review_name=$(slot_review_name "$wt")
            note "assign=$slot task=$name issue=$issue branch=$branch base=$base generation=$generation previous=${old_task:-none} seal=$seal review=${review_name:-none} slot_created=$created sent=no"
        fi
        return 0
    fi

    # Seal the old task. The supervisor files are ignored, so status only
    # shows real work here. Nothing is ever discarded silently: dirty is a
    # refusal by default, and the two opt-in seals record what they did.
    dirty=$(git -C "$wt" status --porcelain 2>/dev/null || true)
    if [ -n "$dirty" ]; then
        case "$seal" in
            refuse)
                die "pool assign: $slot has uncommitted changes; nothing was changed. Commit them, or pass --seal=commit to record a wip commit, or --seal=stash to stash them with a task label."
                ;;
            commit)
                git -C "$wt" add -A >/dev/null 2>&1 ||
                    die "pool assign: could not stage the dirty slot $slot; nothing was changed"
                git -C "$wt" commit -q -m "wip: ${old_task:-$slot} (sealed for slot reuse)" >/dev/null 2>&1 ||
                    die "pool assign: could not create the wip commit in $slot"
                sealed=commit
                ;;
            stash)
                git -C "$wt" stash push -u -q -m "wip: ${old_task:-$slot} (sealed for slot reuse)" >/dev/null 2>&1 ||
                    die "pool assign: could not stash the dirty slot $slot"
                sealed=stash
                ;;
        esac
    fi
    old_head=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || true)

    # Snapshot the evidence before the new task overwrites it. The files are
    # ignored, so the checkout itself leaves them alone; only .task.md and the
    # record are rewritten by this command.
    snap=$(mktemp -d "${TMPDIR:-/tmp}/fb-slot-snap.XXXXXX") ||
        die "pool assign: could not create a snapshot directory"
    trap 'rm -rf "${snap:-}"' EXIT
    for f in .task.md "$RESULT_FILE" "$GH_STATE_FILE" .supervisor.log \
        "$HOUR_FILE" "$SLOT_RECORD" "$REFUSAL_FILE"; do
        [ -f "$wt/$f" ] || continue
        cp "$wt/$f" "$snap/$f" 2>/dev/null || true
    done
    # The archived results of earlier generations belong to the old task too.
    for f in "$wt/$RESULT_FILE".*; do
        [ -e "$f" ] || continue
        cp "$f" "$snap/" 2>/dev/null || true
    done

    # Switch the slot in place. The branch must be free: a second checkout of
    # one branch is what git refuses, and the review worktree is created only
    # after this step has released the old branch.
    if [ "$branch" != "$old_branch" ] || [ -z "$old_branch" ]; then
        owner=$(worktree_branch_owner "$branch")
        if [ -n "$owner" ] && [ "$owner" != "$wt" ]; then
            # A retry of an old issue finds its branch in the review worktree
            # that was spun out for it. That tree keeps the branch; the slot
            # gets a fresh one, issue/N-r2, so neither is moved (#131).
            case "$owner" in
                "$ROOT"/.worktrees/*)
                    local retry=$branch n=2
                    while [ -n "$(worktree_branch_owner "$retry")" ] ||
                        git -C "$ROOT" show-ref --verify --quiet "refs/heads/$retry"; do
                        retry="$branch-r$n"
                        n=$((n + 1))
                    done
                    branch=$retry
                    ;;
                *)
                    die "pool assign: branch $branch is already checked out in $owner; nothing was changed (use another --branch, or stop that worktree first)"
                    ;;
            esac
        fi
        if git -C "$ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
            local attempt ok=0
            for attempt in 1 2 3; do
                if git -C "$wt" checkout -q "$branch" 2>/dev/null; then
                    ok=1
                    break
                fi
                sleep 1
            done
            [ "$ok" = 1 ] ||
                die "pool assign: could not check out $branch in $slot after 3 attempts; the slot was left as it was"
        else
            git -C "$ROOT" rev-parse --verify "$base^{commit}" >/dev/null 2>&1 ||
                die "pool assign: base ref not found: $base"
            git -C "$wt" checkout -q -b "$branch" "$base" >/dev/null 2>&1 ||
                die "pool assign: could not create branch $branch in $slot"
        fi
    fi

    old_result=$(result_state "$wt" 2>/dev/null || true)
    old_pr=$(result_key "$wt/$RESULT_FILE" pr 2>/dev/null || true)

    # Spin the old task out into the review worktree at its old path. If its
    # branch is already checked out there (a retry), that worktree is reused
    # instead of adding a second one.
    if [ -n "$old_branch" ] && [ "$branch" != "$old_branch" ]; then
        review_name=${old_task:-${old_branch//\//-}}
        review_wt="$ROOT/.worktrees/$review_name"
        owner=$(worktree_branch_owner "$old_branch")
        if [ -n "$owner" ]; then
            review_wt=$owner
            review=reused
        else
            if [ "$review_name" = "$slot" ] || [ -e "$review_wt" ]; then
                local n=2
                while [ -e "$ROOT/.worktrees/${review_name}-r$n" ]; do
                    n=$((n + 1))
                done
                review_name="${review_name}-r$n"
                review_wt="$ROOT/.worktrees/$review_name"
            fi
            if git -C "$ROOT" worktree add "$review_wt" "$old_branch" >/dev/null 2>&1; then
                review=created
            else
                die "pool assign: switched $slot to $branch but could not add the review worktree $review_wt for $old_branch; the old branch is still free"
            fi
        fi
        for f in .task.md "$RESULT_FILE" "$GH_STATE_FILE" .supervisor.log \
            "$HOUR_FILE" "$SLOT_RECORD" "$REFUSAL_FILE"; do
            [ -f "$snap/$f" ] || continue
            cp "$snap/$f" "$review_wt/$f" 2>/dev/null || true
        done
        for f in "$snap/$RESULT_FILE".*; do
            [ -e "$f" ] || continue
            cp "$f" "$review_wt/" 2>/dev/null || true
        done
        slot_log "$review_wt" "review task=$review_name branch=$old_branch head=${old_head:-unknown} result=${old_result:-none} pr=${old_pr:-none} sealed=${sealed:-none}"
        # The old result and refusal now belong to the review tree. They are
        # ignored files, so the checkout left them in the slot; the new task
        # must not inherit a `done` or a refused sentence from the old one.
        rm -f "$wt/$RESULT_FILE" "$wt/$RESULT_FILE".* "$wt/$REFUSAL_FILE" \
            "$wt/$GH_STATE_FILE" 2>/dev/null || true
    else
        # A same-branch generation bump: archive the old result so a finished
        # run cannot make the new generation look finished (#128).
        archive_result "$wt" "$((generation - 1))" 2>/dev/null || true
    fi

    # Write the new task and the records that describe it.
    slug=$(repo_slug || true)
    title=''
    url=''
    if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
        local meta
        meta=$("${GH_BIN:-gh}" issue view "$issue" -R "$slug" \
            --json title,url --jq '[.title,.url]|@tsv' 2>/dev/null || true)
        if [ -n "$meta" ]; then
            title=${meta%%$'\t'*}
            url=${meta#*$'\t'}
        fi
    fi
    title=${title:-"issue #$issue"}
    url=${url:-"https://github.com/${slug:-owner/repo}/issues/$issue"}
    write_task "$wt/.task.md" "$slug" "$issue" "$title" "$url" "$branch" \
        "$base" "$pr_base"
    [ "$generation" = 1 ] || set_task_generation "$wt/.task.md" "$generation"
    if [ "$no_gh" = 0 ]; then
        printf 'issue=%s\nslug=%s\nbranch=%s\nsession=%s\n' \
            "$issue" "$slug" "$branch" "$session" >"$wt/$GH_STATE_FILE"
    fi
    slot_record_write "$wt" "$slot" "$name" "$issue" "$branch" "$generation"
    slot_log "$wt" "assign slot=$slot task=$name issue=$issue branch=$branch generation=$generation previous=${old_task:-none} review=${review_name:-none} sealed=${sealed:-none}"

    # The hour belongs to the session, not the task. While it is open `/new`
    # is free; an expired (or unknown) window means this send is a new
    # admission and a new window is recorded after the submission is proven.
    account_read >/dev/null 2>&1 || true
    hour_window "$slot" "$live"

    brief=$(compose_brief "$name" "$branch" "$wt" "$issue" "$prompt_text" "$generation")
    brief_hash_value=$(brief_hash "$brief")
    refuse_sent_brief "$brief_hash_value" pool

    if [ "$live" = 0 ]; then
        pool_launch "$slot" "$wt"
        live=1
        prefix=''
    else
        prefix='/new '
    fi

    jitter_max=$(brief_jitter_max "$max_sessions")
    if [ "$jitter_max" -gt 0 ]; then
        jitter=$((RANDOM % (jitter_max + 1)))
        sleep "$jitter"
    fi

    title_before=$(chat_title "$("$tmux" capture-pane -p -t "$session" -S -12 2>/dev/null || true)")
    "$tmux" send-keys -t "$session" -l "${prefix}${brief}"
    sleep 0.5
    "$tmux" send-keys -t "$session" C-m

    submit_rc=0
    await_submission "$tmux" "$session" "$title_before" \
        "$submit_timeout" "$poll" || submit_rc=$?
    if [ "$submit_rc" -eq 2 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S "-$REFUSAL_WINDOW" 2>/dev/null || true)
        refusal=$(refusal_sentence "$pane")
        [ -n "$refusal" ] || refusal='Freebuff refused the brief'
        refusal_record "$wt" "$refusal"
        if ! refusal_is_slots "$refusal"; then
            brief_ledger_mark_refused "$brief_hash_value" "$slot" "$branch"
        fi
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        note "assign=$slot task=$name generation=$generation hour=$HOUR_STATE sent=no reason=refused"
        die "pool assign: Freebuff refused the brief: $refusal (not resent; slot kept at $wt)"
    fi
    if [ "$submit_rc" -ne 0 ]; then
        pane=$("$tmux" capture-pane -p -t "$session" -S -15 2>/dev/null || true)
        printf '%s\n' '--- pane lines the check read ---'
        printf '%s\n' "$pane"
        note "assign=$slot task=$name generation=$generation hour=$HOUR_STATE sent=no reason=submit-unproven"
        die "pool assign: the brief did not prove submission in $session after ${SUBMIT_ELAPSED}s; no keys were retyped and the slot is left for inspection"
    fi

    brief_ledger_record "$brief_hash_value" "$slot" "$branch"
    # The proven assignment moves the wave's clock, like every proven send.
    launch_record "$wt" "$slot"
    if [ "$live" = 1 ] && [ "$HOUR_STATE" != active ]; then
        hour_record "$wt" || true
    fi
    record_marker "$wt" "slot assign task=$name generation=$generation" 2>/dev/null || true
    if [ "$no_gh" = 0 ] && [ -n "$issue" ]; then
        gh_state "$wt" working "🤖 **subagent working** — slot \`$slot\`, task \`$name\`, branch \`$branch\`. The old task is kept as a review worktree; \`spawn-freebuff-agent status $slot\` is the local view."
    fi

    if [ "$json" = 1 ]; then
        printf '{"slot": %s, "task": %s, "issue": %s, "branch": %s, "generation": %s, "previous": %s, "seal": %s, "review": %s, "hour": %s, "sent": true}\n' \
            "$(json_str "$slot")" "$(json_str "$name")" "$(json_nullable_num "$issue")" \
            "$(json_str "$branch")" "$generation" \
            "$(json_nullable_str "$old_task")" "$(json_str "${sealed:-none}")" \
            "$(json_nullable_str "$review_name")" "$(json_str "$HOUR_STATE")"
    else
        note "assigned=$slot task=$name issue=$issue branch=$branch generation=$generation review=${review_name:-none} review_state=${review:-none} seal=${sealed:-none} hour=$HOUR_STATE sent=yes"
    fi
}

pool_add() {
    # pool_add [--slots N] [--base REF] [--issue N] [--name SLOT]
    #         [--dry-run] [--json]
    # Create the slot worktrees, detached at --base so the first `assign` is
    # free to check out the task's branch. With --issue, the first slot is
    # assigned immediately (what `start --slot N --issue N` delegates to).
    local slots=1 base=main issue='' name='' dry=0 json=0
    local i=1 slot wt created first='' json_rows=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --slots) slots=${2:-}; shift 2 ;;
            --base) base=${2:-}; shift 2 ;;
            --issue) issue=${2:-}; shift 2 ;;
            --name) name=${2:-}; shift 2 ;;
            --dry-run) dry=1; shift ;;
            --json) json=1; shift ;;
            -h|--help) usage_for 'pool add'; exit 0 ;;
            -*) die "pool add: unsupported argument: $1" ;;
            *) die "pool add: unexpected argument: $1" ;;
        esac
    done
    is_num "$slots" || die "pool add: --slots must be a number"
    [ "$slots" -ge 1 ] || die "pool add: --slots must be at least 1"
    if [ -n "$issue" ]; then
        case "$issue" in
            ''|*[!0-9]*) die "pool add: --issue must be a number" ;;
        esac
    fi
    [ -z "$name" ] || [ "$slots" -eq 1 ] ||
        die "pool add: --name needs --slots 1"
    ensure_excludes
    mkdir -p "$ROOT/.worktrees"
    while [ "$i" -le "$slots" ]; do
        slot=${name:-"${SLOT_PREFIX}$i"}
        valid_name "$slot" || die "pool add: invalid slot name: $slot"
        slot_is "$slot" ||
            die "pool add: a slot name must start with ${SLOT_PREFIX}"
        wt="$ROOT/.worktrees/$slot"
        if [ -d "$wt" ]; then
            created=no
        else
            created=yes
            if [ "$dry" = 0 ]; then
                git -C "$ROOT" rev-parse --verify "$base^{commit}" >/dev/null 2>&1 ||
                    die "pool add: base ref not found: $base"
                git -C "$ROOT" worktree add --detach "$wt" "$base" >/dev/null ||
                    die "pool add: could not create $wt"
            fi
        fi
        [ -n "$first" ] || first=$slot
        if [ "$json" = 1 ]; then
            json_rows+="${json_rows:+,} {\"slot\": $(json_str "$slot"), \"worktree\": $(json_str "$wt"), \"created\": $([ "$created" = yes ] && printf true || printf false)}"
        else
            note "slot=$slot worktree=$wt created=$created"
        fi
        i=$((i + 1))
    done
    if [ "$json" = 1 ]; then
        printf '[%s]\n' "$json_rows"
    else
        note "slots=$slots"
    fi
    if [ -n "$issue" ]; then
        if [ "$dry" = 1 ]; then
            note "assign=$first issue=$issue sent=no dry_run=yes"
            return 0
        fi
        if [ -n "$name" ]; then
            pool_assign "$first" --issue "$issue" --name "$name"
        else
            pool_assign "$first" --issue "$issue"
        fi
    fi
}

pool_status() {
    # pool_status [--json] -> every slot and the task it currently holds,
    # live or stopped. The review worktrees are the normal task worktrees and
    # appear in `sessions`; this view is about the reusable slots.
    local json=0 slot wt task generation branch running state hour warm found=0
    local tmux='' first=1 session
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            -h|--help) usage_for 'pool status'; exit 0 ;;
            *) die "pool status: unsupported argument: $1" ;;
        esac
    done
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ "$json" = 1 ]; then
        printf '[\n'
    else
        printf '%-18s %-16s %-28s %-6s %-10s %-8s %-6s %s\n' \
            SLOT TASK BRANCH GEN STATE RUNNING WARM HOUR
    fi
    for wt in "$ROOT"/.worktrees/"${SLOT_PREFIX}"*; do
        [ -d "$wt" ] || continue
        found=$((found + 1))
        slot=$(basename "$wt")
        task=$(slot_task_name "$wt")
        [ -n "$task" ] || task=none
        generation=$(slot_task_generation "$wt")
        branch=$(worktree_branch "$wt")
        session="fb-$slot"
        running=no
        warm=no
        if [ -n "$tmux" ] && "$tmux" has-session -t "$session" 2>/dev/null; then
            running=yes
            state=$(session_state "$slot")
            warm_marked "$wt" && warm=yes
        else
            state=$(result_state "$wt")
            [ -n "$state" ] || state=stopped
        fi
        hour_window "$slot" 0
        hour=$HOUR_STATE
        if [ "$json" = 1 ]; then
            [ "$first" = 1 ] || printf ',\n'
            first=0
            printf '  {"slot": %s, "task": %s, "branch": %s, "generation": %s, "state": %s, "running": %s, "warm": %s, "hour": %s}' \
                "$(json_str "$slot")" \
                "$(json_nullable_str "$([ "$task" = none ] && printf '' || printf '%s' "$task")")" \
                "$(json_str "$branch")" "$generation" "$(json_str "$state")" \
                "$([ "$running" = yes ] && printf true || printf false)" \
                "$([ "$warm" = yes ] && printf true || printf false)" \
                "$(json_str "$hour")"
        else
            printf '%-18s %-16s %-28s %-6s %-10s %-8s %-6s %s\n' \
                "$slot" "$task" "$branch" "$generation" "$state" \
                "$running" "$warm" "$hour"
        fi
    done
    if [ "$json" = 1 ]; then
        printf '\n]\n'
    elif [ "$found" -eq 0 ]; then
        note 'no slots (create them with: pool add --slots N)'
    else
        note "slots=$found"
    fi
}

pool() {
    # pool add|assign|status -> the slot verbs. `pool` with no verb prints its
    # own usage line, and `pool --help` its three manual blocks, rather than
    # the whole help.
    local verb=${1:-}
    if [ $# -gt 0 ]; then
        shift
    fi
    case "$verb" in
        add) pool_add "$@" ;;
        assign) pool_assign "$@" ;;
        status) pool_status "$@" ;;
        -h|--help|help) usage_for pool ;;
        '')
            printf 'usage: %s pool add --slots N | pool assign SLOT --issue N | pool status\n' \
                "$(basename "$0")"
            exit 2
            ;;
        *) die "pool: unsupported verb: $verb (try add, assign or status)" ;;
    esac
}
