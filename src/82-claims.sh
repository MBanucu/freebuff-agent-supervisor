# ---- claims ----
# Concord is an optional, local workspace that records which task claims which
# files. `concord check <files>` exits 1 when an active task claims one of
# them, so it is the guard against two worktrees editing one file (#69). It is
# never a requirement: without the binary every path here is a named skip and
# the launch behaves as it did before.
concord_identity() {
    # concord_identity NAME WORKTREE -> the two variables a session reports to
    # Concord under, as `KEY=VALUE` words for a command prefix, or 1 when
    # there is no Concord to report to (#104). The id is the session name the
    # rest of the tool already treats as unique, so two worktree sessions in
    # the store they share never report as one agent; the root is the worktree
    # the run owns, so a task and its claims are attributed to that run. No
    # binary and no store means no env at all, never a guess.
    local name=${1-} wt=${2-}
    [ -n "$name" ] && [ -n "$wt" ] || return 1
    [ -n "$(claims_bin)" ] || return 1
    [ -d "$ROOT/.concord" ] || return 1
    printf 'CONCORD_AGENT_ID=%q CONCORD_REPO_ROOT=%q' "freebuff:$name" "$wt"
}

claims_bin() {
    # claims_bin -> the Concord CLI, or nothing. FREEBUFF_CONCORD names it
    # like FREEBUFF_TMUX names tmux, so the suite points at a shim and an
    # override that does not execute means "no Concord", not an error.
    if [ -n "${FREEBUFF_CONCORD:-}" ]; then
        command -v -- "$FREEBUFF_CONCORD" 2>/dev/null || true
        return 0
    fi
    command -v concord 2>/dev/null || true
}

claims_paths_parse() {
    # claims_paths_parse TEXT -> one path per line. A --claims value may be a
    # quoted word list or a comma-separated list, so both reach `concord
    # check` as separate arguments.
    printf '%s\n' "${1-}" | tr ',' ' ' | tr -s '[:space:]' '\n' | sed '/^$/d'
}

claims_claimant() {
    # claims_claimant LINE -> the task and agent a collision line names, e.g.
    # `T1 (agent-a)` for `collide with 1 active task(s): T1 (agent-a): same
    # file(s): src/x`. Naming the claimant is the point of the check, so the
    # task list is kept whole rather than cut to the first id. A line with
    # another shape is passed through instead of dropped.
    local line=${1-} out
    case "$line" in
        *'active task(s): '*)
            out=${line#*active task(s): }
            out=${out%%': same file(s)'*}
            printf '%s' "$out"
            ;;
        *) printf '%s' "$line" ;;
    esac
}

claims_check() {
    # claims_check WORKDIR [--task ID] FILES... -> run `concord check` and
    # print the result: 0 clean, 1 overlap (the collision lines and each
    # claimant are printed), 2 skipped because Concord is absent or the check
    # failed. The caller decides what a skip means: start launches anyway,
    # the claims command exits 0 with the reason so a hook stays optional.
    local dir=${1-} task='' bin out rc=0 line claimant seen=' '
    shift || true
    if [ "${1:-}" = --task ]; then
        task=${2:-}
        shift 2
    fi
    bin=$(claims_bin)
    if [ -z "$bin" ]; then
        printf 'claims=skipped reason=no-concord\n'
        return 2
    fi
    local -a args=(check)
    [ -z "$task" ] || args+=(--task "$task")
    [ $# -eq 0 ] || args+=("$@")
    if out=$(cd "$dir" && "$bin" "${args[@]}" 2>&1); then
        rc=0
    else
        rc=$?
    fi
    case "$rc" in
        0)
            printf 'claims=ok files=%s\n' "$#"
            return 0
            ;;
        1) ;;
        *)
            # A Concord that cannot check is not an overlap and not a reason
            # to stop a launch: name the status and let the caller go on.
            printf 'claims=skipped reason=check-error status=%s\n' "$rc"
            return 2
            ;;
    esac
    printf 'claims=overlap files=%s\n' "$#"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf 'overlap=%s\n' "$line"
        claimant=$(claims_claimant "$line")
        case "$seen" in
            *" $claimant "*) ;;
            *)
                seen+="$claimant "
                printf 'claimant=%s\n' "$claimant"
                ;;
        esac
    done <<<"$out"
    return 1
}

claims_task_note() {
    # claims_task_note TASK_FILE FILES... -> append the paths this launch
    # checked, so the agent claims exactly those after reading the brief. The
    # claim is the agent's (`concord work start`), not this tool's: start can
    # check a path, but only the session that edits it owns it.
    local file=${1-} p
    [ -n "$file" ] && [ -f "$file" ] || return 0
    shift
    {
        printf '\n## Claims\n\n'
        printf 'If Concord is installed, claim these paths when you start your\n'
        printf 'task (`concord work start --files ...`), so a second worktree\n'
        printf 'fails instead of starting on top of your edits:\n\n'
        for p in "$@"; do
            printf -- '- `%s`\n' "$p"
        done
        printf '\n`start` checked them with `concord check` before creating this\n'
        printf 'worktree; a skip there means Concord is not installed.\n'
    } >>"$file"
}

claims_changed_files() {
    # claims_changed_files REPO [BASE] -> the paths a CI step or a pre-push
    # hook should check: the branch's commits against BASE (default
    # origin/main, then main) plus the index, the worktree and untracked
    # files. An empty answer means there is nothing to check, not that a
    # missing ref was clean.
    local repo=$1 base=${2:-} candidate
    if [ -z "$base" ]; then
        for candidate in origin/main main; do
            if git -C "$repo" rev-parse --verify --quiet "$candidate^{commit}" >/dev/null 2>&1; then
                base=$candidate
                break
            fi
        done
    fi
    [ -n "$base" ] || return 0
    {
        git -C "$repo" diff --name-only "$base...HEAD" 2>/dev/null || true
        git -C "$repo" diff --name-only HEAD 2>/dev/null || true
        git -C "$repo" ls-files --others --exclude-standard 2>/dev/null || true
    } | sort -u
}

claims() {
    # claims [--base REF] [--task ID] [FILES...] -> check changed files (or
    # FILES) for an overlap with the active claims in the Concord workspace.
    # This is the CI / pre-push path: exit 1 names the claimant, and a
    # missing Concord is a skip with exit 0, never a broken hook.
    local base='' task='' p
    local -a files=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --base)
                base=${2:-}
                [ -n "$base" ] || die 'claims: --base needs a ref'
                shift 2
                ;;
            --task)
                task=${2:-}
                [ -n "$task" ] || die 'claims: --task needs an id'
                shift 2
                ;;
            -h|--help) usage_for claims; exit 0 ;;
            --)
                shift
                for p in "$@"; do files+=("$p"); done
                break
                ;;
            -*) die "claims: unsupported argument: $1" ;;
            *) files+=("$1"); shift ;;
        esac
    done
    if [ "${#files[@]}" -eq 0 ]; then
        if [ -n "$base" ] &&
            ! git -C "$ROOT" rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1; then
            die "claims: base ref not found: $base"
        fi
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            files+=("$p")
        done < <(claims_changed_files "$ROOT" "$base")
    fi
    if [ "${#files[@]}" -eq 0 ]; then
        note 'claims=skipped reason=no-files'
        return 0
    fi
    local rc=0
    if [ -n "$task" ]; then
        claims_check "$ROOT" --task "$task" "${files[@]}" || rc=$?
    else
        claims_check "$ROOT" "${files[@]}" || rc=$?
    fi
    [ "$rc" -ne 1 ] || return 1
    return 0
}

