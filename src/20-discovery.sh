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
    # root_state [ROOT] -> `clean`, or `dirty paths=a,b` as one field.
    # A launched agent works in .worktrees/NAME, but nothing stops it writing
    # to the root checkout (#342): that leaves the next `git pull --ff-only`
    # aborting over a path nobody remembers editing, and an edit under src/
    # would ship in every later build. Read-only: the launch and `status`
    # report it, nothing refuses on it, because a person may be rebasing the
    # root checkout on purpose.
    local root=${1:-$ROOT} paths
    paths=$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null |
        sed 's/^...//' | grep -v '^$' || true)
    if [ -z "$paths" ]; then
        printf 'clean'
        return 0
    fi
    # One string, because every caller reads it through a subshell: a variable
    # set in here would not survive the $( ).
    printf 'dirty paths=%s' "$(printf '%s\n' "$paths" | tr '\n' ',' | sed 's/,$//')"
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
        "$STRIKE_FILE" \
        "$STATE_LEDGER" "$MODEL_MEMORY" "$STATE_TRANSITIONS" \
        "$RECORD_FILE" "$RECORD_FILE.gz" "$RECORD_STATE" \
        "$RECORD_WRITER_PID" "$STATE_ISSUE_LEDGER" "$STATE_IGNORE" "$SLOT_RECORD"; do
        grep -qxF "$entry" "$file" 2>/dev/null || printf '%s\n' "$entry" >>"$file"
    done
}

