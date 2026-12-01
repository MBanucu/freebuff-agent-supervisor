# ---- sessions ----
# The session inventory: watcher state, live and finished sessions, refs and
# the table status, sessions, hours and the GUI read.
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
    # phase_set LIST -> the phases in LIST as digits in 1,2,3,4 order ("123"),
    # and all four for an empty list. A phase can be selected alone (#240):
    # `1` for the first paint, `2,3` for the fill-in without the pane read.
    # Anything but 1, 2, 3 or 4 is refused, because a typo that silently
    # dropped a phase would ship a page that is missing fields. Phase 4 is the
    # per-row pane read (#443): the default set includes it so a bare
    # `--json-lines` still carries every field `--json` does, and a caller
    # that names its phases leaves it out until it asks for it, because one
    # capture per live row is the expensive read.
    local list=${1-} rest out='' p
    [ -n "$list" ] || list=1,2,3,4
    rest=${list//,/}
    case "$rest" in
        ''|*[!1234]*)
            die "sessions: unknown phase in: $list (expected 1, 2, 3 or 4)"
            ;;
    esac
    for p in 1 2 3 4; do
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
    HOURS_STALE=0
    [ -n "$SESS_HOURS_VALUE" ] || return 1
    is_num "$SESS_HOURS_TS" || return 1
    HOURS_VALUE=$SESS_HOURS_VALUE
    HOURS_SOURCE=$SESS_HOURS_SOURCE
    HOURS_AGE=$((now - SESS_HOURS_TS))
    [ "$HOURS_AGE" -ge 0 ] || HOURS_AGE=0
    if [ "$HOURS_AGE" -ge "$HOURS_STALE_AFTER" ]; then
        HOURS_STALE=1
    fi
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

pr_state_name() {
    # pr_state_name STATE -> the lowercase word gh's PR state reads as:
    # open, merged or closed. Anything else is no answer at all, so a stub or
    # a future value cannot label a row.
    case "${1:-}" in
        OPEN|open) printf 'open' ;;
        MERGED|merged) printf 'merged' ;;
        CLOSED|closed) printf 'closed' ;;
    esac
}

pr_mergeable_name() {
    # pr_mergeable_name MERGEABLE MERGE_STATE -> `conflicting` when GitHub
    # cannot build the PR's merge commit, and nothing otherwise (#406). The
    # API says it twice: `mergeable` answers CONFLICTING, and
    # `mergeStateStatus` answers DIRTY for the same PR. UNKNOWN is GitHub
    # still computing the merge, which is not a conflict: a row that named it
    # would refuse a rebase that may not be needed, so it says nothing.
    case "${1:-}" in
        CONFLICTING|conflicting) printf 'conflicting'; return 0 ;;
    esac
    case "${2:-}" in
        DIRTY|dirty) printf 'conflicting' ;;
    esac
}

pr_merged_local() {
    # pr_merged_local WORKTREE BASE -> 0 when the branch tip is already in
    # origin/BASE and the branch has moved past the point the worktree was
    # created at: the branch's own commit landed. It is the local answer for
    # a row gh cannot label (#398), so `--no-gh` and a merged-and-deleted PR
    # still name a finished run.
    #
    # Ancestry alone is not enough. A branch frozen at the commit its worktree
    # was created at has made nothing of its own: once main moves on, its tip
    # is an ancestor of origin/BASE without being the tip, which is every
    # session launched before the last merge, not a finished one. The worktree
    # reflog's first entry is that creation point; a worktree with no reflog
    # gets no local answer rather than a guess that could stop a live run.
    # BASE falls back to the local branch when there is no origin ref, so a
    # repository with no remote still answers.
    local wt=${1-} base=${2:-main} ref tip main_sha='' gitdir='' first second rest
    [ -d "$wt" ] || return 1
    for ref in "refs/remotes/origin/$base" "refs/heads/$base"; do
        main_sha=$(git -C "$wt" rev-parse --verify --quiet "$ref" 2>/dev/null || true)
        [ -n "$main_sha" ] && break
    done
    [ -n "$main_sha" ] || return 1
    if [ -f "$wt/.git" ]; then
        read -r gitdir <"$wt/.git" 2>/dev/null || true
        gitdir=${gitdir#gitdir: }
    elif [ -d "$wt/.git" ]; then
        gitdir="$wt/.git"
    fi
    [ -n "$gitdir" ] && [ -f "$gitdir/logs/HEAD" ] || return 1
    read -r first second rest <"$gitdir/logs/HEAD" 2>/dev/null || true
    [ -n "$second" ] || return 1
    tip=$(git -C "$wt" rev-parse --verify --quiet HEAD 2>/dev/null || true)
    [ -n "$tip" ] || return 1
    [ "$tip" != "$second" ] || return 1
    [ "$tip" != "$main_sha" ] || return 1
    git -C "$wt" merge-base --is-ancestor "$tip" "$main_sha" 2>/dev/null
}

pr_state_gh() {
    # pr_state_gh BRANCH -> PR_STATE (open, merged or closed) for the newest
    # PR whose head is BRANCH, with PR_NUMBER, PR_URL, PR_TITLE and
    # PR_MERGEABLE beside it; all five empty when gh cannot answer or the
    # branch has no PR. One `gh pr list --state all` is the read the row
    # already paid for, and the states `--state open` used to hide are exactly
    # the ones that say a run is over (#398). The merge state rides in that
    # same read (#406), so a conflicting PR costs no second call. A stub that
    # ignores --head answers every branch, so the branch gh filters on is
    # filtered here too: the wrong PR never labels a row.
    local branch=${1-} slug line head number url state title mergeable merge_state
    PR_STATE=''
    PR_NUMBER=''
    PR_URL=''
    PR_TITLE=''
    PR_MERGEABLE=''
    [ -n "$branch" ] || return 0
    case "$branch" in '-'|'?'|HEAD) return 0 ;; esac
    slug=$(repo_slug || true)
    [ -n "$slug" ] || return 0
    command -v "${GH_BIN:-gh}" >/dev/null 2>&1 || return 0
    line=$("${GH_BIN:-gh}" pr list -R "$slug" --head "$branch" --state all \
        --limit 20 --json headRefName,number,url,state,title,mergeable,mergeStateStatus \
        --jq '(.[0] // empty) | "\(.headRefName)\t\(.number)\t\(.url)\t\(.state)\t\(.title)\t\(.mergeable)\t\(.mergeStateStatus)"' \
        2>/dev/null || true)
    while IFS=$'\t' read -r head number url state title mergeable merge_state; do
        [ "$head" = "$branch" ] || continue
        case "$number" in ''|*[!0-9]*) continue ;; esac
        state=$(pr_state_name "$state")
        [ -n "$state" ] || continue
        PR_STATE=$state
        PR_NUMBER=$number
        PR_URL=$url
        PR_TITLE=$title
        PR_MERGEABLE=$(pr_mergeable_name "$mergeable" "$merge_state")
        return 0
    done <<<"$line"
}

sessions() {
    # sessions [--json | --json-lines] [--phases 1,2,3,4] [--no-gh] [--source S]
    # -> one table over every fb-* session and every worktree, so a session
    # with no worktree is visible before gc reaps it. --json is a
    # serialization of the same rows: one array of objects, `[]` when empty.
    # --json-lines is the same read as a stream, one JSON object per line: a
    # `row` per session from the file-only fields, then a `patch` per slow
    # field as it is read, then a `done` summary. printf flushes, so a reader
    # paints the rows before the slow reads finish (#240), and the patches
    # are emitted one row at a time: files, then git, then gh, then the pane
    # of that row, before the next row starts (#443). The table-wide git and
    # gh reads are asked at the first row that needs them for the same
    # reason, so no phase read stands in front of the first patch.
    local no_gh=0 json=0 json_lines=0 want_phases=0 phases='' p1=1 p2=1 p3=1 p4=1
    local name wt tree worktree running state idle activity now idle_secs pid
    local watcher wake_lock result branch pr pr_state pr_mergeable mergeable merge_state
    local prs="" slug="" tmux total=0 live=0 trees=0
    local pane hours model_name model_hours model_show rule block tr_phrase tr_json stop_row
    local check_state check_job
    local finished=no finished_count=0 source=pane acct=0 acct_done=0
    local warm=no warm_show=no warm_count=0
    local slot_row task_row task_p1 gen_row prs_loaded=0
    local names=() x first=1 started done_checks=0
    local j_name j_source j_worktree j_result j_checks j_job j_task j_gen
    local j_hours j_age j_hsrc j_hour j_branch j_model j_mname j_mhours
    local j_watcher j_wake j_idle j_state j_since j_attempts j_phrase
    local j_verdict j_reason j_pr j_prstate j_prmerge j_result b
    local state_locked=0 finished_locked=0 pane_state
    local j_root='null' j_root_behind='null'
    local root='' root_word='' root_behind='' root_known=0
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
            -h|--help) usage_for sessions; exit 0 ;;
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
        case "$phases" in *4*) ;; *) p4=0 ;; esac
    fi
    source_arg sessions "$source"
    started=$(date +%s)
    now=$started
    # tmux is the runtime phases' dependency: phase 2 for the inventory and
    # phase 4 for the pane itself. A phase-1 or phase-3 read must not even
    # look for it.
    tmux=''
    if [ "$p2" = 1 ] || [ "$p4" = 1 ]; then
        tmux=$(tmux_bin 2>/dev/null || true)
    fi

    # A session with no worktree is only visible through tmux, so the name
    # list is the runtime phases' when one of them runs, and the worktrees
    # alone otherwise.
    if [ "$p2" = 1 ] || [ "$p4" = 1 ]; then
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
            printf '{"type": "done", "sessions": 0, "seconds": %s, "root": null, "root_behind": null}\n' \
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
        pr_state=""
        pr_mergeable=""
        mergeable=""
        merge_state=""
        j_prstate=null
        j_prmerge=null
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
        state_locked=0
        finished_locked=0

        # A live row is the inventory's answer, and it is what both runtime
        # phases key on: phase 2 says it is running, phase 4 reads its pane.
        # The hold is the marker plus a live session: the marker alone is run
        # evidence, not a slot anyone is keeping.
        if [ -n "${live_set[$name]-}" ]; then
            running=yes
            live=$((live + 1))
            if [ "$tree" = yes ] && warm_marked "$wt"; then
                warm=yes
                warm_count=$((warm_count + 1))
            fi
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
            # The ledger reading, with its age and source; a live pane
            # upgrades it in phase 4 (#443).
            if sessions_hours "$name" '' "$now"; then
                hours_read_cell_into hours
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

        # Phase 2: the local runtime, without a pane read. The branch,
        # watcher, wake lock and model come from the table's one pass (#230,
        # #231), and a live row is named here but read in phase 4 (#443).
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
            # A live row's state is the pane read, which phase 4 does last
            # (#443), so phase 2 leaves it unread instead of paying a capture
            # for every live row before the next row's fields are out. The
            # state stays `-` here and the phase-4 patch fills it in.
            if [ "$running" = no ] && [ "$tree" = yes ]; then
                state=${SESS_RESULT[$name]-}
                [ -n "$state" ] || state=stopped
                [ -z "${SESS_REFUSAL[$name]-}" ] || state=refused
            elif [ "$running" = no ]; then
                state=-
            fi
            # A live pane reading stands alone; the ledger fallback carries
            # its age and the source it came from (#393). Phase 2 has no pane
            # to read, so it reports the ledger and phase 4 upgrades the row.
            if sessions_hours "$name" '' "$now"; then
                hours_read_cell_into hours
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
                # `finished` is a live row's read: phase 2 leaves it to phase
                # 4 rather than report a `false` it did not measure (#443).
                if [ "$running" = no ]; then
                    b=false
                    [ "$finished" = yes ] && b=true
                    printf '{"type": "patch", "name": %s, "phase": 2, "field": "finished", "value": %s}\n' \
                        "$j_name" "$b"
                fi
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
        # A stopped row's ledger view is the table's one pass, so it is phase
        # 2's. A live row's needs the state phase 4 read, so it is patched
        # there with the rest of that row's pane fields (#443).
        if [ "$p2" = 1 ] && [ "$running" = no ]; then
            # --json-lines patches these like every other phase-2 field,
            # because its phases have to merge into the --json row.
            if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
                TRANSITION_LAST=${SESS_TRANS_LAST[$name]-}
                TRANSITION_SINCE=${SESS_TRANS_SINCE[$name]-}
                TRANSITION_ATTEMPTS=${SESS_TRANS_ATTEMPTS[$name]-}
                TRANSITION_EVIDENCE=${SESS_TRANS_EVIDENCE[$name]-}
                transition_tail_json_into tr_json "$name" 3 \
                    "${SESS_TRANS_LINES[$name]-}"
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
            # The root checkout is the table's one non-worktree row (#402):
            # its distance from its own origin ref is read once, never
            # fetched, and asked at the first row that needs it so the rows
            # before it are not behind one git call (#443). It is phase 3's
            # read because git is phase 3's, so the file and runtime phases
            # stay free of it; only an ancestor checkout is named behind.
            if [ "$root_known" = 0 ]; then
                root=$(root_state)
                root_known=1
                root_word=${root%% *}
                case "$root" in
                    behind*)
                        root_behind=${root#behind n=}
                        root_behind=${root_behind%% *}
                        ;;
                esac
                json_str_into j_root "$root_word"
                json_nullable_num_into j_root_behind "$root_behind"
            fi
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
                            state_locked=1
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
            # One gh call for every branch, instead of one per row: the only
            # place this command asks the network for the PR column, and it is
            # asked at the first row that reaches it rather than before the
            # stream starts, so a row's local fields are never behind the
            # network (#443).
            if [ "$no_gh" = 0 ] && [ "$prs_loaded" = 0 ]; then
                prs_loaded=1
                slug=$(repo_slug || true)
                if [ -n "$slug" ] && command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
                    # Every state, not only the open ones (#398): a merged PR
                    # is what says the run is over, and the row already pays
                    # for this one read.
                    # The merge state rides in this same read (#406): a PR
                    # GitHub cannot build a merge commit for never gets a
                    # pull_request run, so the row names the conflict with no
                    # second call.
                    prs=$("${GH_BIN:-gh}" pr list -R "$slug" --state all \
                        --json headRefName,number,url,state,title,mergeable,mergeStateStatus \
                        --jq '.[] | "\(.headRefName)\t\(.number)\t\(.url)\t\(.state)\t\(.title)\t\(.mergeable)\t\(.mergeStateStatus)"' \
                        2>/dev/null || true)
                fi
            fi
            if [ -n "$prs" ] && [ "$branch" != '-' ]; then
                # The state comes back with the same read, so a merged or
                # closed PR names itself on the row (#398), and the merge
                # state says whether GitHub can build it at all (#406). The
                # fields are tab separated: a title carries spaces, so the
                # split cannot be on whitespace.
                read -r pr pr_state mergeable merge_state < <(printf '%s\n' "$prs" |
                    awk -F'\t' -v b="$branch" -v OFS='\t' \
                        '$1 == b { print $3, $4, $6, $7; exit }') || true
            fi
            pr_state=$(pr_state_name "$pr_state")
            pr_mergeable=$(pr_mergeable_name "$mergeable" "$merge_state")
            # A conflicting PR is a row that needs a human, not one to wait
            # on: GitHub creates no pull_request run for a merge commit it
            # cannot build, so `gh pr checks` answers "no checks reported"
            # and exits 0 forever (#406). The CHECK column says so instead of
            # leaving `-` beside a run that will never move.
            if [ "$pr_state" = open ] && [ "$pr_mergeable" = conflicting ]; then
                check_val=conflict
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_verdict "$check_val"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                fi
            fi
            # gh has no PR to read, so the branch tip's place in origin/<base>
            # is the local answer: --no-gh, a merged-and-deleted PR and a
            # branch with no PR at all all read the same way. Only a live row
            # can be wrong about being finished, so only a live one pays it.
            if [ -z "$pr_state" ] && [ "$running" = yes ] && [ "$tree" = yes ] &&
                pr_merged_local "$wt" "${SESS_BASE[$name]:-main}"; then
                pr_state=merged
            fi
            if [ "$tree" = yes ] && [ "$pr_state" = merged ]; then
                # The PR already landed, so this run has nothing left to
                # deliver: it stops reading `working` and the RESULT/CHECK
                # columns say `done`/`merged` instead of a bare `-`, so a
                # batch loop does not count it in flight (#398). A result
                # file the agent wrote keeps its own word and its own check.
                if ! state_is_terminal "$state"; then
                    state=done
                fi
                state_locked=1
                case "$result" in
                    ''|-) result=done ;;
                esac
                [ -n "$check_val" ] || check_val=merged
                if [ "$running" = yes ]; then
                    # A finished run has no idle time, the same rule the
                    # done rows already follow: `-` in the table, null in
                    # JSON, so the IDLE cell keeps its place.
                    idle='-'
                    idle_secs=''
                    if [ "$finished" = no ]; then
                        finished=yes
                        finished_count=$((finished_count + 1))
                    fi
                    finished_locked=1
                fi
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_state "$state"
                    json_nullable_str_into j_result "$result"
                    json_nullable_str_into j_verdict "$check_val"
                    json_nullable_num_into j_idle "$idle_secs"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "state", "value": %s}\n' \
                        "$j_name" "$j_state"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result", "value": %s}\n' \
                        "$j_name" "$j_result"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "idle_seconds", "value": %s}\n' \
                        "$j_name" "$j_idle"
                    b=false
                    [ "$finished" = yes ] && b=true
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "finished", "value": %s}\n' \
                        "$j_name" "$b"
                fi
            elif [ "$tree" = yes ] && [ "$pr_state" = closed ]; then
                # A closed PR is not a landed one: the deliverable was
                # withdrawn, so the row names it and is otherwise left alone.
                [ -n "$check_val" ] || check_val=closed
                if [ "$json_lines" = 1 ]; then
                    json_nullable_str_into j_verdict "$check_val"
                    printf '{"type": "patch", "name": %s, "phase": 3, "field": "result_check", "value": %s}\n' \
                        "$j_name" "$j_verdict"
                fi
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_pr "$pr"
                json_nullable_str_into j_prstate "$pr_state"
                json_nullable_str_into j_prmerge "$pr_mergeable"
                hour_window_json_into j_hour
                # The root checkout is read once for the whole table, but the
                # stream carries --json's fields per row, so it is patched
                # per row with that one value (#402).
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "root", "value": %s}\n' \
                    "$j_name" "$j_root"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "root_behind", "value": %s}\n' \
                    "$j_name" "$j_root_behind"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr", "value": %s}\n' \
                    "$j_name" "$j_pr"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr_state", "value": %s}\n' \
                    "$j_name" "$j_prstate"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "pr_mergeable", "value": %s}\n' \
                    "$j_name" "$j_prmerge"
                printf '{"type": "patch", "name": %s, "phase": 3, "field": "hour", "value": %s}\n' \
                    "$j_name" "$j_hour"
            fi
        fi

        # Phase 4: the pane read (#443). One capture per live row describes
        # its state, its idle time and the hours it draws, so it is the
        # expensive read and it goes last: a row's file, local and network
        # fields are patched before its capture runs. A merged PR already
        # decided the row in phase 3, and the pane cannot overrule it (#398).
        if [ "$p4" = 1 ] && [ "$running" = yes ]; then
            # One classification, read for both the state and the rule: the
            # same capture session_state made before, and the rule is what
            # the transition ledger records as its evidence (#261).
            block=$(classify_state "$name" "$REFUSAL_WINDOW" "$source")
            pane_state=$(evidence_field "$block" state)
            rule=$(evidence_field "$block" rule)
            if [ "$state_locked" = 0 ]; then
                state=$pane_state
            fi
            # A finished run whose TUI is still alive holds a vendor slot.
            # The count is what a refused start points at; gc frees it. A
            # done whose PR checks failed, or are still pending, is a row
            # that needs a look, not a finished one: it is kept out of the
            # finished set (#320). Pending is never pass.
            if [ "$finished_locked" = 0 ]; then
                case "$check_state" in
                    fail|pending) ;;
                    *)
                        if state_is_terminal "$state"; then
                            finished=yes
                            finished_count=$((finished_count + 1))
                            finished_locked=1
                        fi
                        ;;
                esac
            fi
            # A finished run has no idle time, even while its TUI process is
            # still alive: null in JSON, `-` in the table, no idle on the card.
            if ! state_is_terminal "$state"; then
                activity=$(session_activity "$name" 2>/dev/null || true)
                if is_num "$activity"; then
                    idle_secs=$((now - activity))
                    [ "$idle_secs" -ge 0 ] || idle_secs=0
                    idle="${idle_secs}s"
                fi
            fi
            # The live pane is read for an hours line; a row whose pane
            # carries none falls back to the ledger and says how old that
            # reading is (#108).
            pane=$("$tmux" capture-pane -p -t "fb-$name" -S "-$HOURS_WINDOW" 2>/dev/null || true)
            if sessions_hours "$name" "$pane" "$now"; then
                hours_read_cell_into hours
            else
                hours=-
            fi
            # The ledger records a live row's verdict when it differs from
            # the last one, so a dashboard read records history instead of
            # only displaying it. A narrow `--phases 4` read does not: it is
            # an inventory, and phase 2 is the read that observes.
            if [ "$p2" = 1 ]; then
                transition_observe "$name" "fb-$name" "$pane_state" "$rule"
            fi
            # Both JSON shapes print these, so the table path pays one ledger
            # pass per live row (inside transition_observe) and reads nothing
            # back. --json-lines patches them like every other phase field,
            # because its phases have to merge into the --json row.
            if [ "$json" = 1 ] || [ "$json_lines" = 1 ]; then
                # A live row just observed may have appended a transition, so
                # it reads the ledger back. The phrase is the ledger's word,
                # which is the pane's state even when phase 3 locked the row
                # to `done` for a merged PR.
                transition_summary "$name"
                transition_tail_json_into tr_json "$name" 3
                transition_phrase_into tr_phrase "$pane_state"
            fi
            if [ "$json_lines" = 1 ]; then
                json_nullable_str_into j_state "$state"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "state", "value": %s}\n' \
                    "$j_name" "$j_state"
                json_nullable_num_into j_idle "$idle_secs"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "idle_seconds", "value": %s}\n' \
                    "$j_name" "$j_idle"
                b=false
                [ "$finished" = yes ] && b=true
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "finished", "value": %s}\n' \
                    "$j_name" "$b"
                json_nullable_str_into j_hours "$HOURS_VALUE"
                json_nullable_num_into j_age "$HOURS_AGE"
                json_nullable_str_into j_hsrc "$HOURS_SOURCE"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "hours", "value": {"value": %s, "age_seconds": %s, "source": %s}}\n' \
                    "$j_name" "$j_hours" "$j_age" "$j_hsrc"
                json_nullable_str_into j_since "$TRANSITION_SINCE"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "since", "value": %s}\n' \
                    "$j_name" "$j_since"
                json_nullable_num_into j_attempts "$TRANSITION_ATTEMPTS"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "attempts", "value": %s}\n' \
                    "$j_name" "$j_attempts"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "transitions", "value": %s}\n' \
                    "$j_name" "$tr_json"
                json_nullable_str_into j_phrase "$tr_phrase"
                printf '{"type": "patch", "name": %s, "phase": 4, "field": "phrase", "value": %s}\n' \
                    "$j_name" "$j_phrase"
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
            json_nullable_str_into j_prstate "$pr_state"
            json_nullable_str_into j_prmerge "$pr_mergeable"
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
            # The root checkout is table-wide, but an array has no hint line:
            # the value is read once and every row carries it, so a consumer
            # reads it from the same object shape (#402).
            printf '    "root": %s,\n' "$j_root"
            printf '    "root_behind": %s,\n' "$j_root_behind"
            printf '    "result": %s,\n' "$j_result"
            printf '    "checks": %s,\n' "$j_checks"
            printf '    "checks_job": %s,\n' "$j_job"
            printf '    "result_check": %s,\n' "$j_verdict"
            printf '    "result_check_reason": %s,\n' "$j_reason"
            printf '    "branch": %s,\n' "$j_branch"
            printf '    "pr": %s,\n' "$j_pr"
            printf '    "pr_state": %s,\n' "$j_prstate"
            printf '    "pr_mergeable": %s,\n' "$j_prmerge"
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
        # The stream's summary carries the table-wide root reading (#402): a
        # `done` is the one line in the stream that is not a row.
        printf '{"type": "done", "sessions": %s, "seconds": %s, "root": %s, "root_behind": %s}\n' \
            "$total" "$(($(date +%s) - started))" "$j_root" "$j_root_behind"
    else
        printf 'sessions=%s running=%s worktrees=%s orphans=%s finished=%s warm=%s\n' \
            "$total" "$live" "$trees" "$((total - trees))" "$finished_count" \
            "$warm_count"
        # The root checkout is named once beside the counts, not per row: a
        # table whose root is behind the merge it runs is read as current
        # otherwise (#402).
        [ "$root" = clean ] || printf 'root=%s\n' "$root"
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
        # The wave's spacing is why the next launch would wait, so the hint
        # sits beside the table an operator reads before starting one (#401).
        launch_gap_note || true
    fi
}
