# ---- list ----
# The inventory: worktrees, their branches and their live sessions.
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

