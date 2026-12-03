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
    # A machine with zero sessions is the normal resting state: keep the
    # server alive so the query never depends on a live session (#565).
    "$tmux" start-server 2>/dev/null || true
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

slot_state() {
    # slot_state STATE -> 0 when the row is a session doing work, which is the
    # set the vendor's slot limit counts (#493): `working`, `starting` and
    # `queueing`. A live pane alone is not one: a `done` session whose TUI was
    # never stopped holds a slot that buys nothing, and `stop` is what clears
    # it. `starting` is in the set for a boot that has not painted a state
    # yet; the table names no such state today, so the word costs nothing.
    case "${1-}" in
        working|starting|queueing) return 0 ;;
    esac
    return 1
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
                pass|fail|pending|none) ;;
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

