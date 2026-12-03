# ---- tmux, freebuff and git discovery ----
# Where tmux, freebuff, the repository slug and the worktree excludes come
# from: the only places that look outside this file for the environment.
repo_slug() {
    local url
    url=$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)
    [ -n "$url" ] || return 0
    printf '%s' "$url" |
        sed -E 's#^git@github\.com:##; s#^https://github\.com/##; s#\.git$##'
}

tmux_bin() {
    local cache path
    if [ -n "${FREEBUFF_TMUX:-}" ]; then
        printf '%s' "$FREEBUFF_TMUX"
        return 0
    fi
    if command -v tmux >/dev/null 2>&1; then
        command -v tmux
        return 0
    fi
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/wireless-adb-keeper/tmux.path"
    if [ -x "$cache" ]; then
        cat "$cache"
        return 0
    fi
    if command -v nix-shell >/dev/null 2>&1; then
        path=$(nix-shell -p tmux --run 'command -v tmux' 2>/dev/null | tail -n 1 || true)
        if [ -n "$path" ] && [ -x "$path" ]; then
            mkdir -p "$(dirname "$cache")" 2>/dev/null || true
            printf '%s' "$path" >"$cache" 2>/dev/null || true
            printf '%s' "$path"
            return 0
        fi
    fi
    return 1
}

root_state() {
    # root_state [ROOT] -> `clean`, `behind n=N` and/or `dirty paths=a,b` as
    # one field: `behind n=4`, `dirty paths=x`, or `behind n=4 dirty paths=x`.
    # A launched agent works in .worktrees/NAME, but nothing stops it writing
    # to the root checkout (#342): that leaves the next `git pull --ff-only`
    # aborting over a path nobody remembers editing, and an edit under src/
    # would ship in every later build. `behind` is the other way the checkout
    # misleads (#402): a PR merged with `gh pr merge` or from the web leaves
    # the root on an older commit, and `./spawn-freebuff-agent` then runs an
    # artifact that lacks the merge, so the distance to the checkout's own
    # origin ref is named instead of reading as clean.
    #
    # Read-only, and no fetch: a poll must not hit the network, so the answer
    # is only as fresh as the last fetch, and an equal tip says nothing at all.
    # Nothing refuses on either field, because a person may be rebasing the
    # root checkout on purpose.
    local root=${1:-$ROOT} paths branch head upstream revs up counts ahead behind=''
    paths=$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null |
        sed 's/^...//' | grep -v '^$' || true)

    # The ref is the checkout's own: the branch its HEAD names, so a root on a
    # release branch is judged against that branch's remote and not against
    # main. A detached HEAD has no branch of its own, so it is judged as the
    # main checkout it was cut from. The branch and the commit are one call:
    # this runs on every status poll, including the GUI's per-card read.
    revs=$(git -C "$root" rev-parse --abbrev-ref HEAD HEAD 2>/dev/null || true)
    branch=''
    head=''
    if [ -n "$revs" ]; then
        branch=${revs%%$'\n'*}
        # No second line means the first is all there was: a repo with no
        # commit has no distance to report.
        [ "${revs#*$'\n'}" != "$revs" ] && head=${revs#*$'\n'}
    fi
    case "$branch" in
        ''|HEAD) branch=main ;;
    esac
    upstream=origin/$branch
    up=$(git -C "$root" rev-parse --verify --quiet "refs/remotes/$upstream" 2>/dev/null || true)
    if [ -n "$head" ] && [ -n "$up" ] && [ "$head" != "$up" ]; then
        # One call for both distances. Only the ancestor case is `behind`: a
        # checkout with commits of its own has diverged, which no fetch or
        # rebuild fixes, and naming it behind would be wrong.
        counts=$(git -C "$root" rev-list --left-right --count "$head...$up" 2>/dev/null || true)
        ahead=$(printf '%s' "$counts" | cut -f1)
        behind=$(printf '%s' "$counts" | cut -f2)
        case "$ahead$behind" in
            ''|*[!0-9]*) behind='' ;;
        esac
        if [ -n "$behind" ] && [ "$ahead" -eq 0 ] && [ "$behind" -gt 0 ]; then
            :
        else
            behind=''
        fi
    fi

    # One string, because every caller reads it through a subshell: a variable
    # set in here would not survive the $( ).
    local out=''
    [ -z "$behind" ] || out="behind n=$behind"
    if [ -n "$paths" ]; then
        out="${out:+$out }dirty paths=$(printf '%s\n' "$paths" | tr '\n' ',' | sed 's/,$//')"
    fi
    [ -n "$out" ] || out=clean
    printf '%s' "$out"
}

freebuff_bin() {
    if [ -n "${FREEBUFF_BIN:-}" ]; then
        printf '%s' "$FREEBUFF_BIN"
        return 0
    fi
    if command -v freebuff >/dev/null 2>&1; then
        command -v freebuff
        return 0
    fi
    if [ -x "$HOME/.local/bin/freebuff" ]; then
        printf '%s' "$HOME/.local/bin/freebuff"
        return 0
    fi
    return 1
}

stty_bin() {
    # The raw-mode check uses GNU stty's -F. Termux ships it in coreutils, but
    # a PATH that prefers /system/bin gives toybox instead, so the binary is
    # overridable like tmux and freebuff rather than assumed.
    if [ -n "${FREEBUFF_STTY:-}" ]; then
        printf '%s' "$FREEBUFF_STTY"
        return 0
    fi
    command -v stty 2>/dev/null
}

tool_path() {
    # tool_path -> this shipped file as an absolute path, so a tmux pipe can
    # run the recorder subcommand after start has returned. $0 is either a
    # path (bash script, ./spawn-freebuff-agent, an installed copy) or a name
    # on PATH; both resolve to something tmux's shell can execute.
    case "$0" in
        */*) printf '%s/%s' "$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)" "$(basename -- "$0")" ;;
        *) command -v -- "$0" 2>/dev/null || printf '%s' "$0" ;;
    esac
}

exclude_path() {
    local common
    common=$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null || true)
    [ -n "$common" ] || common="$ROOT/.git"
    case "$common" in
        /*) ;;
        *) common="$ROOT/$common" ;;
    esac
    printf '%s/info/exclude' "$common"
}

ensure_excludes() {
    local file entry
    file=$(exclude_path)
    mkdir -p "$(dirname "$file")"
    # .concord/ is the work-state export an agent's Concord tools write under
    # its worktree: local coordination state, like the run evidence below, and
    # never project content. Excluded here (the common dir, so every linked
    # worktree inherits it) so a run that used its work-state tools is not
    # reported dirty and cannot commit the export (#154).
    # `.agent-result.<generation>` is the archived result a reuse leaves
    # behind (#128), so the pattern is excluded beside the current file.
    for entry in '.worktrees/' '.task.md' 'local.properties' "$RESULT_FILE" \
        "$RESULT_FILE.*" '.supervisor.log' "$CLIENT_ERR_FILE" \
        "$REFUSAL_FILE" "$GH_STATE_FILE" \
        "$BRIEF_LEDGER" "$HOURS_LEDGER" "$HOUR_FILE" "$WARM_FILE" '.concord/' \
        "$QUEUED_FILE" "$QUEUED_TEXT_FILE" \
        "$STRIKE_FILE" "$LAUNCH_FILE" \
        "$STATE_LEDGER" "$MODEL_MEMORY" "$STATE_TRANSITIONS" \
        "$RECORD_FILE" "$RECORD_FILE.gz" "$RECORD_FILE.*" "$RECORD_STATE" \
        "$RECORD_WRITER_PID" "$STATE_ISSUE_LEDGER" "$STATE_IGNORE" "$SLOT_RECORD" \
        "$STALLED_CACHE"; do
        grep -qxF "$entry" "$file" 2>/dev/null || printf '%s\n' "$entry" >>"$file"
    done
}

tmux_stale_signature() {
    # tmux_stale_signature TEXT -> 0 when TEXT is what a mount that dropped
    # under the tmux server leaves in a pane or in the client's stderr (#396).
    printf '%s\n' "${1-}" | grep -qE "$STALE_TMUX_RE"
}

tmux_server_probe() {
    # tmux_server_probe TMUX WORKTREE -> 0 the server a launch would use can
    # still start a shell in WORKTREE, 1 it cannot, 2 no server is running.
    # `has-session` is not enough: a server that outlived a dropped mount is
    # alive and still lists its sessions, and only a shell spawned into the
    # mount shows the difference. One throwaway session prints its own cwd;
    # the path proves the shell started, the dropped-mount sentence proves the
    # mount did not. The probe never outlives the call: its session is killed
    # on every path, and the sleep in it keeps the pane readable until then.
    local tmux=$1 wt=$2 probe="probe-fb-$$" out i=0
    "$tmux" list-sessions >/dev/null 2>&1 || return 2
    # The pane has to be wider than the path it prints (#530). A detached
    # session defaults to 80 columns, and this repository's worktree paths are
    # already longer than that, so the cwd wrapped onto a second line and the
    # `grep -F` below could never match it: a healthy server read as stale, and
    # the `--restart-tmux` it named would have killed the sessions that were
    # still working on it.
    "$tmux" new-session -d -s "$probe" -x 300 -y 24 -c "$wt" 'pwd; sleep 3' 2>/dev/null ||
        return 1
    while [ "$i" -lt "$TMUX_PROBE_TRIES" ]; do
        out=$("$tmux" capture-pane -p -t "$probe" 2>/dev/null || true)
        if printf '%s\n' "$out" | grep -qF -- "$wt"; then
            "$tmux" kill-session -t "$probe" 2>/dev/null || true
            return 0
        fi
        tmux_stale_signature "$out" && break
        "$tmux" has-session -t "$probe" 2>/dev/null || break
        i=$((i + 1))
        sleep "$TMUX_PROBE_POLL"
    done
    "$tmux" kill-session -t "$probe" 2>/dev/null || true
    return 1
}

tmux_server_guard() {
    # tmux_server_guard TMUX WORKTREE RESTART -> 0 when a launch in WORKTREE
    # can use the running server, 1 when the server is stale and RESTART is 0.
    # RESTART=1 replaces it instead, which is the `--restart-tmux` flag: killing
    # the server is opt-in because the server is shared, and it ends every fb-*
    # session on it, including the ones on mounts that are still readable. A
    # stale server is named on stdout and in the worktree's log either way, so
    # the launch that refuses it says which side of the launch failed (#396).
    local tmux=$1 wt=$2 restart=$3 rc=0
    tmux_server_probe "$tmux" "$wt" || rc=$?
    [ "$rc" = 1 ] || return 0
    [ "$restart" = 1 ] || return 1
    note 'restart=tmux-server reason=stale-tmux'
    note "detail=the server could not start a shell in $wt; every launch in it dies as reason=no-session"
    ready_note "$wt" 'restart=tmux-server reason=stale-tmux'
    "$tmux" kill-server 2>/dev/null || true
    return 0
}

