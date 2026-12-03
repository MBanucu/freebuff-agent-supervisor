# ---- finish ----

# ---- merge queue (ADR 0003, #478) ----
# A merge queue tests the head its entry names, so a writer that rewrites or
# extends that head leaves the entry validating history nobody will merge.
# Three writers touch a branch -- finish, rebase and land -- and they all ask
# one question: is this PR in the queue? gh 2.106 has no `isInMergeQueue` in
# `pr view --json` (it answers `Unknown JSON field`) while the API has it, so
# the question is one GraphQL call, flattened into one line because this tool
# has no JSON parser.
#
# Every answer here fails open: no gh, no remote, no PR, no rule answers `no`.
# A guard only removes a break it can prove, and a base without a queue keeps
# the replay-and-retry land already had.

queue_answer() {
    # queue_answer GH SLUG PR -> `<state>\t<in-queue>\t<position>\t<entry
    # state>\t<base-requires-queue>` for one PR, or nothing when gh cannot
    # answer. The PR's own node answers the base's rule as well
    # (`isMergeQueueEnabled`), so `land`'s guard and its queue decision are one
    # round trip rather than two (#488); a caller that reads only the first
    # four columns is unaffected.
    local gh=$1 slug=$2 pr=$3 out=''
    local owner=${2%%/*} repo=${2#*/}
    is_num "$pr" || return 1
    out=$("$gh" api graphql \
        -f query="{ repository(owner: \"$owner\", name: \"$repo\") { pullRequest(number: $pr) { state isInMergeQueue isMergeQueueEnabled mergeQueueEntry { position state } } } }" \
        --jq '"\(.data.repository.pullRequest.state)\t\(.data.repository.pullRequest.isInMergeQueue)\t\(.data.repository.pullRequest.mergeQueueEntry.position // 0)\t\(.data.repository.pullRequest.mergeQueueEntry.state // "-")\t\(.data.repository.pullRequest.isMergeQueueEnabled // "-")"' \
        2>/dev/null || true)
    out=$(printf '%s\n' "$out" | head -n 1)
    [ -n "$out" ] || return 1
    printf '%s\n' "$out"
}

queue_in() {
    # queue_in GH SLUG PR -> 0 when the PR has an entry in the merge queue.
    local line='' state='' inq='' pos='' entry=''
    line=$(queue_answer "$1" "$2" "$3") || return 1
    IFS=$'\t' read -r state inq pos entry <<<"$line"
    [ "$inq" = true ]
}

queue_pr() {
    # queue_pr GH SLUG BRANCH -> the branch's open PR as `<number>\t<url>`, or
    # nothing. rebase asks the queue question about a branch it never needed a
    # PR for before, so the lookup lives here rather than in it.
    local line=''
    line=$("$1" pr list -R "$2" --head "$3" --state open \
        --json number,url --jq '.[0] | "\(.number)\t\(.url)"' 2>/dev/null || true)
    line=$(printf '%s\n' "$line" | head -n 1)
    [ -n "$line" ] || return 1
    printf '%s\n' "$line"
}

queue_required() {
    # queue_required GH SLUG BASE -> yes when a rule on the base branch requires
    # the merge queue, no when none does or gh cannot answer. The rules API
    # answers the base's own rules, which is what decides whether "behind" is
    # land's to resolve or the queue's. land asks it only when the PR's own
    # read carries no queue flag, so a base with a queue is never read as one
    # without (#488).
    local types=''
    [ -n "$2" ] && [ -n "$3" ] || { printf 'no'; return 0; }
    types=$("$1" api "repos/$2/rules/branches/$3" --jq '.[].type' 2>/dev/null || true)
    if printf '%s\n' "$types" | grep -qx 'merge_queue'; then
        printf 'yes'
    else
        printf 'no'
    fi
}

queue_hint() {
    # queue_hint URL -> the one way out of a queue entry: gh cannot dequeue
    # (GitHub's documentation says so), so the operator removes it on the PR
    # page or waits for the entry to finish, and no agent is left retrying.
    printf 'hint=the PR is in the merge queue on %s; gh cannot dequeue it, so remove it there or wait for the entry to finish\n' "$1"
}
# A dead worktree finished without a vendor session (#178): commit what the
# agent left, merge the base, rebuild the artifact, run the area the branch
# touched, then push and open the PR. Every step is plain git and ./build.sh;
# nothing here types into a pane, so no vendor slot and no paid hour is spent.
#
# The result is one line (or one object with --json): finish=pr|no|dry-run
# followed by the fields that answer "where did it get to". A refusal leaves
# the tree alone, except a merge conflict, which is deliberately left in
# place for a reviewer: finish never picks a side with -X ours/-X theirs.
#
# These are set by finish and read by finish_emit; empty values are left out of
# the human line and become null in the object.
FINISH_RESULT=''
FINISH_REASON=''
FINISH_COMMIT=''
FINISH_SUBJECT=''
FINISH_MERGED='no'
FINISH_BUILD='no'
FINISH_CHECKS=''
FINISH_CHECKS_FAILED=''
FINISH_CHECKS_NOTE=''
FINISH_PR=''
FINISH_URL=''
FINISH_FILES=''
FINISH_STEPS=''
FINISH_SESSION=''
FINISH_REBUILT=''

finish_reset() {
    # finish_reset -> the empty result, so a function that runs twice in one
    # process (a test sourcing the tool) cannot inherit a previous verdict.
    FINISH_RESULT=''
    FINISH_REASON=''
    FINISH_COMMIT=''
    FINISH_SUBJECT=''
    FINISH_MERGED=no
    FINISH_BUILD=no
    FINISH_CHECKS=''
    FINISH_CHECKS_FAILED=''
    FINISH_CHECKS_NOTE=''
    FINISH_PR=''
    FINISH_URL=''
    FINISH_FILES=''
    FINISH_STEPS=''
    FINISH_SESSION=''
    FINISH_REBUILT=''
}

finish_task_title() {
    # finish_task_title FILE -> the title the generated brief's first line
    # carries, empty when there is no brief or it is not that shape. The brief
    # is the only record of the issue title that costs no network call.
    local line rest
    if [ -f "${1:-}" ]; then
        line=$(sed -n '1p' "$1" 2>/dev/null || true)
        case "$line" in
            '# Task: issue #'*)
                rest=${line#'# Task: issue #'}
                case "$rest" in
                    *' '*)
                        rest=${rest#* }
                        printf '%s' "${rest#— }"
                        ;;
                esac
                ;;
        esac
    fi
}

finish_base_name() {
    # finish_base_name WORKTREE -> the base the brief names, else main. The
    # `origin/` prefix is dropped: the PR takes a branch name, not a ref.
    local wt=$1 base=''
    if [ -f "$wt/.task.md" ]; then
        base=$(sed -n 's/^Repo: .*Branch: `[^`]*` (based on `\([^`]*\)`).*$/\1/p' \
            "$wt/.task.md" 2>/dev/null | head -n 1 || true)
    fi
    base=${base#origin/}
    printf '%s' "${base:-main}"
}

finish_base_ref() {
    # finish_base_ref WORKTREE BASE -> origin/BASE when it resolves, else BASE,
    # else nothing. finish merges the ref it finds and never fetches: the
    # network is the operator's call, and a merge of a stale ref is visible in
    # the diff rather than hidden by a pull.
    local wt=$1 base=$2 ref
    for ref in "origin/$base" "$base"; do
        if git -C "$wt" rev-parse --verify --quiet "$ref^{commit}" >/dev/null 2>&1; then
            printf '%s' "$ref"
            return 0
        fi
    done
    return 1
}

finish_areas() {
    # finish_areas WORKTREE REF -> the area names the branch touched, one per
    # line, de-duplicated. A deleted test file is not an area to run, and
    # test/lib.sh is the harness every area sources, not a topic.
    local wt=$1 ref=${2:-} f a
    {
        if [ -n "$ref" ]; then
            git -C "$wt" diff --name-only --diff-filter=d "$ref...HEAD" \
                2>/dev/null || true
        else
            git -C "$wt" show --pretty=format: --name-only HEAD 2>/dev/null || true
        fi
    } | while IFS= read -r f; do
        case "$f" in
            test/*.sh)
                a=${f#test/}
                a=${a%.sh}
                [ "$a" = lib ] || printf '%s\n' "$a"
                ;;
        esac
    done | sort -u
}

finish_subject() {
    # finish_subject ISSUE TITLE NAME -> the commit subject this repository
    # uses, `type: sentence (#issue)`. The brief's title already carries the
    # type; only a title with none gets one, and the issue is appended once.
    local issue=$1 title=$2 name=$3 subject
    subject=${title:-finish $name}
    case "$subject" in
        *"(#$issue)"*) ;;
        *) subject="$subject (#$issue)" ;;
    esac
    case "$subject" in
        feat:*|feat\(*|fix:*|fix\(*|docs:*|docs\(*|test:*|test\(*|refactor:*|\
        refactor\(*|chore:*|chore\(*|perf:*|perf\(*|build:*|build\(*|\
        ci:*|ci\(*|style:*|style\(*)
            ;;
        *) subject="feat: $subject" ;;
    esac
    printf '%s' "$subject"
}

finish_pr_body() {
    # finish_pr_body NAME BRANCH BASE ISSUE CHECKS -> the PR body: the issue
    # link, one sentence on what happened, and the checks that ran. The commits
    # are the changelog, so no summary of them is invented here.
    local name=$1 branch=$2 base=$3 issue=$4 checks=$5 row
    printf 'Closes #%s\n\n' "$issue"
    printf 'Finishes `%s` on `%s` without a new vendor session. The agent ended its turn before it committed, merged and opened a PR, so `finish` committed the worktree as it stood, merged `%s`, rebuilt the artifact and ran the area the branch touched.\n\n' \
        "$name" "$branch" "$base"
    printf '## Tests\n\n'
    if [ -z "$checks" ] || [ "$checks" = 'no test area touched' ]; then
        printf '- No test area was touched; the artifact check (`./build.sh --check`) was the gate.\n'
        return 0
    fi
    printf '%s\n' "$checks" | tr ';' $'\n' | while IFS= read -r row; do
        row=${row# }
        [ -z "$row" ] || printf -- '- `%s`\n' "$row"
    done
}

finish_emit() {
    # finish_emit JSON NAME BRANCH BASE -> the result as one key=value line or
    # one JSON object. Both carry the same fields, so a reviewer and a script
    # read the same verdict.
    local json=$1 name=$2 branch=$3 base=$4 files='[]' steps='[]' f line joined
    if [ "$json" = 1 ]; then
        if [ -n "$FINISH_FILES" ]; then
            joined=''
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                joined+="${joined:+, }$(json_str "$f")"
            done <<<"$FINISH_FILES"
            files="[$joined]"
        fi
        if [ -n "$FINISH_STEPS" ]; then
            joined=''
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                joined+="${joined:+, }$(json_str "$line")"
            done <<<"$FINISH_STEPS"
            steps="[$joined]"
        fi
        printf '{\n'
        printf '  "finish": %s,\n' "$(json_str "$FINISH_RESULT")"
        printf '  "name": %s,\n' "$(json_str "$name")"
        printf '  "branch": %s,\n' "$(json_str "$branch")"
        printf '  "base": %s,\n' "$(json_str "$base")"
        printf '  "subject": %s,\n' "$(json_nullable_str "$FINISH_SUBJECT")"
        printf '  "commit": %s,\n' "$(json_nullable_str "$FINISH_COMMIT")"
        printf '  "merged": %s,\n' "$(json_str "$FINISH_MERGED")"
        printf '  "build": %s,\n' "$(json_str "$FINISH_BUILD")"
        printf '  "checks": %s,\n' "$(json_nullable_num "$FINISH_CHECKS")"
        printf '  "checks_failed": %s,\n' \
            "$(json_nullable_num "$FINISH_CHECKS_FAILED")"
        printf '  "checks_line": %s,\n' "$(json_nullable_str "$FINISH_CHECKS_NOTE")"
        printf '  "pr": %s,\n' "$(json_nullable_str "$FINISH_PR")"
        printf '  "url": %s,\n' "$(json_nullable_str "$FINISH_URL")"
        printf '  "reason": %s,\n' "$(json_nullable_str "$FINISH_REASON")"
        printf '  "files": %s,\n' "$files"
        printf '  "steps": %s\n' "$steps"
        printf '}\n'
        return 0
    fi
    # `finish=no reason=... files=...` stays one contiguous shape: it is the
    # line a reviewer greps, and a conflict's files belong beside the reason.
    printf 'finish=%s' "$FINISH_RESULT"
    [ -z "$FINISH_REASON" ] || printf ' reason=%s' "$FINISH_REASON"
    if [ -n "$FINISH_FILES" ]; then
        line=$(printf '%s\n' "$FINISH_FILES" | tr '\n' ',' | sed 's/,$//')
        printf ' files=%s' "$line"
    fi
    printf ' name=%s branch=%s base=%s commit=%s merged=%s build=%s checks=%s' \
        "$name" "$branch" "$base" "${FINISH_COMMIT:--}" "$FINISH_MERGED" \
        "$FINISH_BUILD" "${FINISH_CHECKS:--}"
    [ -z "$FINISH_CHECKS_FAILED" ] || printf ' checks_failed=%s' "$FINISH_CHECKS_FAILED"
    [ -z "$FINISH_PR" ] || printf ' pr=%s' "$FINISH_PR"
    [ -z "$FINISH_URL" ] || printf ' url=%s' "$FINISH_URL"
    [ -z "$FINISH_REBUILT" ] || printf ' rebuilt=%s' "$FINISH_REBUILT"
    [ -z "$FINISH_SESSION" ] || printf ' session=%s' "$FINISH_SESSION"
    [ -z "$FINISH_SUBJECT" ] || printf " subject='%s'" "$FINISH_SUBJECT"
    printf '\n'
    if [ "$FINISH_RESULT" = dry-run ] && [ -n "$FINISH_STEPS" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] || printf 'step=%s\n' "$line"
        done <<<"$FINISH_STEPS"
    fi
}

finish() {
    local name='' issue='' area='' no_merge=0 no_build=0 dry=0 json=0
    local wt branch base_name base_ref slug='' gh tmux out body pr_line title=''
    local clean=1 own=0 brief_issue='' subject='' areas='' a='' line='' summary=''
    local n='' m='' run_rc=0 total_checks=0 total_failed=0 run_failed=0
    local step_merge='' step_build='' areas_label=''
    local -a gh_args=()

    while [ $# -gt 0 ]; do
        case "$1" in
            --issue) issue=${2:-}; shift 2 ;;
            --area) area=${2:-}; shift 2 ;;
            --no-merge) no_merge=1; shift ;;
            --no-build) no_build=1; shift ;;
            --dry-run) dry=1; shift ;;
            --json) json=1; shift ;;
            -h|--help) usage_for finish; exit 0 ;;
            -*) die "finish: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "finish: unexpected argument: $1 (quote a name with spaces)"
                name=$1
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name finish
    valid_name "$name" || die "finish: invalid name"
    if [ -n "$issue" ]; then
        is_num "$issue" || die "finish: --issue must be a number"
    fi
    if [ -n "$area" ]; then
        case "$area" in
            *[!A-Za-z0-9_-]*) die "finish: --area may only contain letters, digits, _ and -" ;;
        esac
    fi

    finish_reset
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || die "finish: no worktree at $wt"
    branch=$(worktree_branch "$wt")
    [ "$branch" != '?' ] || die "finish: cannot read the branch of $wt"
    base_name=$(finish_base_name "$wt")
    base_ref=$(finish_base_ref "$wt" "$base_name" || true)

    # .task.md, .agent-result, local.properties and the rest of the run
    # evidence are never project content, so they are ignored before anything
    # is staged. This is the one write --dry-run shares with the real run: it
    # keeps the "nothing to finish" verdict honest about a clean tree.
    ensure_excludes

    # A live session can still write the tree under us: finishing is for a run
    # whose turn ended. Name the session; send and stop are the way out.
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "fb-$name" 2>/dev/null; then
        FINISH_RESULT=no
        FINISH_REASON=live
        FINISH_SESSION="fb-$name"
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note "hint=use send $name or stop $name first; finish only takes a worktree whose turn ended"
        return 2
    fi

    # Nothing to finish: a clean tree with no commit of its own. The count is
    # against the base the brief names, so the agent's commits are the only
    # thing that can make it non-zero.
    if [ -n "$(git -C "$wt" status --porcelain 2>/dev/null || true)" ]; then
        clean=0
    fi
    if [ -n "$base_ref" ]; then
        own=$(git -C "$wt" rev-list --count "$base_ref..HEAD" 2>/dev/null || printf '0')
    fi
    is_num "$own" || own=0
    if [ "$clean" = 1 ] && [ "$own" = 0 ]; then
        FINISH_RESULT=no
        FINISH_REASON=nothing
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note 'finish: nothing to finish (clean tree, no commits of its own)'
        return 2
    fi

    # The deliverable is a PR, so gh and a remote are required before anything
    # is committed. An open PR on the branch means the worktree was finished
    # already: report where it is instead of pushing again.
    gh=${GH_BIN:-gh}
    if ! command -v "$gh" >/dev/null 2>&1; then
        FINISH_RESULT=no
        FINISH_REASON=no-gh
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note "hint=install gh (or set GH_BIN); finish opens the PR with it"
        return 2
    fi
    slug=$(repo_slug || true)
    if [ -z "$slug" ]; then
        FINISH_RESULT=no
        FINISH_REASON=no-remote
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note "hint=finish pushes to origin and opens the PR there; add a remote first"
        return 2
    fi
    pr_line=$("$gh" pr list -R "$slug" --head "$branch" --state open \
        --json number,url --jq '.[0] | "\(.number)\t\(.url)"' 2>/dev/null || true)
    pr_line=$(printf '%s\n' "$pr_line" | head -n 1)
    if [ -n "$pr_line" ]; then
        FINISH_RESULT=no
        FINISH_PR=${pr_line%%$'\t'*}
        FINISH_URL=${pr_line#*$'\t'}
        # A branch whose PR is in the merge queue is not finished by a push:
        # the queue is already testing that head, and rewriting it would leave
        # the entry validating history nobody merges (ADR 0003, #478). It is
        # refused by name, because the way out is a click on the PR page and
        # not another finish.
        if queue_in "$gh" "$slug" "$FINISH_PR"; then
            FINISH_REASON=queued
            finish_emit "$json" "$name" "$branch" "$base_name"
            [ "$json" = 1 ] || note "$(queue_hint "$FINISH_URL")"
            return 2
        fi
        FINISH_REASON=pr-exists
        finish_emit "$json" "$name" "$branch" "$base_name"
        return 2
    fi

    # The subject names the issue and its title. The brief's title is used only
    # when the resolved issue is the brief's own, so --issue cannot pair one
    # issue's number with another issue's title.
    brief_issue=$(worktree_issue "$wt")
    [ -n "$issue" ] || issue=$brief_issue
    if [ -z "$issue" ]; then
        issue=${branch##*/}
        is_num "$issue" || issue=''
    fi
    if [ -z "$issue" ]; then
        FINISH_RESULT=no
        FINISH_REASON=no-issue
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note "hint=pass --issue N (the brief and the branch name carry none)"
        return 2
    fi
    if [ "$issue" = "$brief_issue" ]; then
        title=$(finish_task_title "$wt/.task.md")
    fi
    subject=$(finish_subject "$issue" "$title" "$name")

    # The area to run: --area, else every test/<area>.sh the branch touched,
    # else the artifact check, which is the one area a rebuild always needs.
    if [ -n "$area" ]; then
        areas=$area
    else
        areas=$(finish_areas "$wt" "$base_ref")
    fi
    if [ -z "$areas" ] && [ -f "$wt/test/build-sync.sh" ]; then
        areas=build-sync
    fi
    if [ -n "$areas" ]; then
        while IFS= read -r a; do
            [ -n "$a" ] || continue
            [ -f "$wt/test/$a.sh" ] || die "finish: no area at test/$a.sh in $wt"
        done <<<"$areas"
    fi

    if [ "$dry" = 1 ]; then
        FINISH_RESULT=dry-run
        FINISH_SUBJECT=$subject
        FINISH_COMMIT=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || true)
        if [ "$no_merge" = 1 ]; then
            FINISH_MERGED=no
            step_merge='2 merge skipped'
        else
            FINISH_MERGED=yes
            step_merge="2 merge ref=${base_ref:-$base_name}"
        fi
        if [ "$no_build" = 1 ]; then
            FINISH_BUILD=skipped
            step_build='3 build skipped'
        else
            FINISH_BUILD=ok
            step_build='3 build cmd=./build.sh && ./build.sh --check'
        fi
        areas_label=$(printf '%s\n' "$areas" | tr '\n' ',' | sed 's/,$//')
        FINISH_STEPS=$(printf '%s\n' \
            "1 commit cmd=git add -A && git commit -m $subject" \
            "$step_merge" \
            "$step_build" \
            "4 checks area=${areas_label:-none}" \
            "5 publish cmd=git push -u origin $branch && gh pr create --base $base_name --head $branch")
        finish_emit "$json" "$name" "$branch" "$base_name"
        return 0
    fi

    # 1. Commit whatever the agent left, with the subject from the issue and
    # its title and a body that says only why the commit exists.
    FINISH_SUBJECT=$subject
    FINISH_COMMIT=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || true)
    if [ "$clean" = 0 ]; then
        body=$(printf 'The agent ended its turn before it wrote a result file or opened a PR, so finish recorded the worktree as it stood.\n\nIssue: #%s\n' \
            "$issue")
        if ! out=$(git -C "$wt" add -A 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            FINISH_RESULT=no
            FINISH_REASON=commit
            finish_emit "$json" "$name" "$branch" "$base_name"
            return 2
        fi
        if ! out=$(git -C "$wt" commit -q -m "$subject" -m "$body" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            FINISH_RESULT=no
            FINISH_REASON=commit
            finish_emit "$json" "$name" "$branch" "$base_name"
            return 2
        fi
        FINISH_COMMIT=$(git -C "$wt" rev-parse --short HEAD)
    fi

    # 2. Merge the base. A conflict stops here, names the files and leaves the
    # conflict in place for a reviewer: picking a side is a review decision.
    if [ "$no_merge" = 1 ]; then
        FINISH_MERGED=no
    elif [ -z "$base_ref" ]; then
        FINISH_RESULT=no
        FINISH_REASON=no-base
        finish_emit "$json" "$name" "$branch" "$base_name"
        [ "$json" = 1 ] || note "hint=fetch the base and merge it yourself, or pass --no-merge"
        return 2
    elif git -C "$wt" merge-base --is-ancestor "$base_ref" HEAD 2>/dev/null; then
        FINISH_MERGED=up-to-date
    else
        if ! out=$(git -C "$wt" merge --no-edit "$base_ref" 2>&1); then
            FINISH_FILES=$(git -C "$wt" diff --name-only --diff-filter=U \
                2>/dev/null || true)
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            FINISH_RESULT=no
            FINISH_REASON=conflict
            finish_emit "$json" "$name" "$branch" "$base_name"
            [ "$json" = 1 ] || note "hint=resolve the conflict in $wt, then run finish again"
            return 2
        fi
        FINISH_MERGED=yes
    fi

    # 3. Rebuild and prove the artifact is what src/ builds. A rebuild that
    # writes the artifact is committed, or the PR would ship a stale one.
    FINISH_BUILD=skipped
    if [ "$no_build" = 0 ]; then
        if [ -f "$wt/build.sh" ]; then
            if ! out=$(cd "$wt" && bash ./build.sh 2>&1); then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                FINISH_BUILD=failed
                FINISH_RESULT=no
                FINISH_REASON=build
                finish_emit "$json" "$name" "$branch" "$base_name"
                return 2
            fi
            if ! out=$(cd "$wt" && bash ./build.sh --check 2>&1); then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                FINISH_BUILD=stale
                FINISH_RESULT=no
                FINISH_REASON=build
                finish_emit "$json" "$name" "$branch" "$base_name"
                return 2
            fi
            FINISH_BUILD=ok
        else
            FINISH_BUILD=absent
        fi
    fi
    if [ "$FINISH_BUILD" = ok ] &&
        [ -n "$(git -C "$wt" status --porcelain 2>/dev/null || true)" ]; then
        if ! out=$(git -C "$wt" add -A 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            FINISH_RESULT=no
            FINISH_REASON=build
            finish_emit "$json" "$name" "$branch" "$base_name"
            return 2
        fi
        if ! out=$(git -C "$wt" commit -q -m "chore: rebuild the artifact (#$issue)" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            FINISH_RESULT=no
            FINISH_REASON=build
            finish_emit "$json" "$name" "$branch" "$base_name"
            return 2
        fi
        FINISH_REBUILT=yes
        FINISH_COMMIT=$(git -C "$wt" rev-parse --short HEAD)
    fi

    # 4. Run the area the way the runner does, in the worktree, and count its
    # checks. A standalone area does not print a summary, so the harness's own
    # counters are read after it finishes; a run that dies part-way leaves no
    # summary and is a failure, never a pass by default.
    if [ -z "$areas" ]; then
        FINISH_CHECKS=skipped
        FINISH_CHECKS_NOTE='no test area touched'
    else
        while IFS= read -r a; do
            [ -n "$a" ] || continue
            run_rc=0
            # set -e first: an area file that cannot be sourced must fail the
            # gate, not report the harness's untouched zero as a pass.
            out=$(cd "$wt" && bash -c '
                set -e
                . test/lib.sh
                . "test/$1.sh"
                printf "finish-area-summary: ok %s checks (%s failed)\n" \
                    "$total" "$failed"
            ' finish-area "$a" 2>&1) || run_rc=$?
            summary=$(printf '%s\n' "$out" |
                sed -n 's/^finish-area-summary: //p' | tail -n 1)
            if [ "$run_rc" -ne 0 ] || [ -z "$summary" ]; then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                FINISH_CHECKS_NOTE+="${FINISH_CHECKS_NOTE:+; }test/$a.sh: no checks ran"
                run_failed=1
                continue
            fi
            n=$(printf '%s' "$summary" |
                sed -n 's/^ok \([0-9][0-9]*\) checks (\([0-9][0-9]*\) failed)$/\1/p')
            m=$(printf '%s' "$summary" |
                sed -n 's/^ok \([0-9][0-9]*\) checks (\([0-9][0-9]*\) failed)$/\2/p')
            if [ -z "$n" ] || [ -z "$m" ]; then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                FINISH_CHECKS_NOTE+="${FINISH_CHECKS_NOTE:+; }test/$a.sh: unreadable summary"
                run_failed=1
                continue
            fi
            total_checks=$((total_checks + n))
            total_failed=$((total_failed + m))
            FINISH_CHECKS_NOTE+="${FINISH_CHECKS_NOTE:+; }test/$a.sh: $summary"
            if [ "$m" -ne 0 ]; then
                # The failure lines go to stderr, so a reviewer sees what to
                # fix without rerunning the area by hand.
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                run_failed=1
            fi
        done <<<"$areas"
        FINISH_CHECKS=$total_checks
        FINISH_CHECKS_FAILED=$total_failed
        if [ "$run_failed" = 1 ]; then
            FINISH_RESULT=no
            FINISH_REASON=checks
            finish_emit "$json" "$name" "$branch" "$base_name"
            [ "$json" = 1 ] || note "hint=fix the failing checks; the worktree and branch are kept"
            return 2
        fi
    fi

    # 5. Publish: push the branch, then open the PR with the count in its body.
    if ! out=$(git -C "$wt" push -u origin "$branch" 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" >&2
        FINISH_RESULT=no
        FINISH_REASON=push
        finish_emit "$json" "$name" "$branch" "$base_name"
        return 2
    fi
    body=$(finish_pr_body "$name" "$branch" "$base_name" "$issue" \
        "$FINISH_CHECKS_NOTE")
    gh_args=(pr create -R "$slug" --base "$base_name" --head "$branch" \
        --title "$subject" --body "$body")
    if ! out=$(cd "$wt" && "$gh" "${gh_args[@]}" 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" >&2
        FINISH_RESULT=no
        FINISH_REASON=pr
        finish_emit "$json" "$name" "$branch" "$base_name"
        return 2
    fi
    FINISH_URL=$(printf '%s\n' "$out" |
        sed -n 's#^\(https\?://[^[:space:]]*\)$#\1#p' | tail -n 1)
    case "$FINISH_URL" in
        http://*|https://*) ;;
        *)
            FINISH_URL=''
            FINISH_RESULT=no
            FINISH_REASON=pr
            finish_emit "$json" "$name" "$branch" "$base_name"
            return 2
            ;;
    esac
    FINISH_PR=${FINISH_URL##*/}

    # The run is finished, so the worktree says so. The recorded refusal is
    # cleared (its sentence stays in .supervisor.log): a worktree that opened a
    # PR is no longer a refused session, and status must not keep saying so.
    clear_refusal "$wt"

    # status reads state=done and the PR from .agent-result, which is excluded
    # and never committed.
    # and the PR from .agent-result, which is excluded and never committed.
    {
        printf 'state=done\n'
        printf 'pr=%s\n' "$FINISH_URL"
        printf 'commit=%s\n' "$FINISH_COMMIT"
        printf 'tests=%s\n' "${FINISH_CHECKS_NOTE:-none}"
    } >"$wt/$RESULT_FILE"

    FINISH_RESULT=pr
    finish_emit "$json" "$name" "$branch" "$base_name"
    return 0
}

# ---- rebase ----
# Updating a worktree's branch onto its base (#325). `git rebase` refuses to
# continue while a tracked file is modified, and the sentence it refuses with
# is "You must edit all merge conflicts and then mark them as resolved", which
# names a conflict that is already resolved. The file in the way is the
# generated artifact a rebuild leaves behind: it is not work, it is what
# src/ builds, so rebase drops it before the replay, rebuilds it afterwards and
# commits it, and names any other dirty path instead of blaming a conflict.
#
# A stopped rebase is continued by running it again, so the one command covers
# both halves of the loop the issue describes: the conflict and the tree that
# is left once the reviewer resolved it. Both halves run git with
# GIT_EDITOR=true: the environment has no $EDITOR and the message needs no
# edit, so a bare `git rebase --continue` stops at `nano` and looks like a
# failed commit over a conflict that is already resolved (#431).
#
# The replay rewrites the head a PR names, so a replay left local leaves
# that PR on the head it no longer has (#525). --push is the force-push the
# operator used to type by hand; without it nothing is pushed, because a
# force-push is not something to do by surprise.
REBASE_ARTIFACT='spawn-freebuff-agent'
REBASE_RESULT=''
REBASE_REASON=''
REBASE_FILES=''
REBASE_BUILD=''
REBASE_ARTIFACT_STATE=''
REBASE_COMMIT=''
REBASE_PUSH=''

rebase_reset() {
    # rebase_reset -> the empty result, so a function that runs twice in one
    # process (a test sourcing the tool) cannot inherit a previous verdict.
    REBASE_RESULT=''
    REBASE_REASON=''
    REBASE_FILES=''
    REBASE_BUILD=''
    REBASE_ARTIFACT_STATE=''
    REBASE_COMMIT=''
    REBASE_PUSH=''
}

rebase_dirty_paths() {
    # rebase_dirty_paths WORKTREE -> every path with a change of any kind, the
    # index included, one per line, porcelain status columns dropped. A fresh
    # `git rebase` refuses a staged change too: it is work outside the commits.
    # A rename keeps the `old -> new` form: the names are what a reviewer
    # needs, not a parsed pair.
    git -C "$1" status --porcelain 2>/dev/null | sed 's/^...//' || true
}

rebase_worktree_paths() {
    # rebase_worktree_paths WORKTREE -> the unstaged changes and untracked
    # files, one per line. This is what `git rebase --continue` refuses over
    # and what the artifact is among: while a rebase is stopped, the staged
    # paths are the resolved conflicts the next commit carries, so they are
    # not in the way (#325).
    git -C "$1" diff --name-only 2>/dev/null || true
    git -C "$1" ls-files --others --exclude-standard 2>/dev/null || true
}

rebase_unmerged() {
    # rebase_unmerged WORKTREE -> the conflicted paths, one per line.
    git -C "$1" diff --name-only --diff-filter=U 2>/dev/null || true
}

rebase_running() {
    # rebase_running WORKTREE -> 0 while a rebase has stopped part-way. The
    # gitdir is a file read, not a process (#230): the same `.git` file
    # worktree_branch reads names the directory git writes rebase-merge/ into.
    local wt=$1 gitdir=''
    if [ -f "$wt/.git" ]; then
        read -r gitdir <"$wt/.git" 2>/dev/null || true
        gitdir=${gitdir#gitdir: }
    elif [ -d "$wt/.git" ]; then
        gitdir="$wt/.git"
    fi
    [ -n "$gitdir" ] || return 1
    case $gitdir in
        /*) ;;
        *) gitdir="$wt/$gitdir" ;;
    esac
    [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]
}

rebase_artifact_path() {
    # rebase_artifact_path WORKTREE -> the generated file a build writes, or
    # nothing when this checkout has no build step. Only with a build.sh is a
    # dirty copy of it a rebuild rather than work, so only then is it dropped.
    if [ -f "${1:-}/build.sh" ]; then
        printf '%s' "$REBASE_ARTIFACT"
    fi
    return 0
}

rebase_clear_artifact() {
    # rebase_clear_artifact WORKTREE [all|worktree] -> 0 when the artifact is
    # the only path in the way, and it is then put back to the commit's copy;
    # 1 with the other paths in $REBASE_FILES. Dropping it costs nothing,
    # because the rebuild after the replay writes it from src/ again; keeping
    # it is what made `git rebase --continue` refuse a tree with no conflict
    # left (#325). The mode picks what "in the way" means: `all` before a
    # replay, staged paths included, or `worktree` while one is stopped.
    local wt=$1 mode=${2:-all} artifact paths path rest='' dirty=''
    artifact=$(rebase_artifact_path "$wt")
    if [ "$mode" = worktree ]; then
        paths=$(rebase_worktree_paths "$wt")
    else
        paths=$(rebase_dirty_paths "$wt")
    fi
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        if [ -n "$artifact" ] && [ "$path" = "$artifact" ]; then
            continue
        fi
        rest+="${rest:+$'\n'}$path"
    done <<<"$paths"
    if [ -n "$rest" ]; then
        REBASE_FILES=$rest
        return 1
    fi
    if [ -z "$artifact" ]; then
        return 0
    fi
    dirty=$(git -C "$wt" status --porcelain -- "$artifact" 2>/dev/null || true)
    [ -n "$dirty" ] || return 0
    if git -C "$wt" ls-files --error-unmatch -- "$artifact" >/dev/null 2>&1; then
        # A staged copy blocks the replay start just as the worktree copy
        # blocks a continue, and both are regenerated from src/ after it.
        if [ "$mode" = all ]; then
            git -C "$wt" reset -q HEAD -- "$artifact" 2>/dev/null || true
        fi
        git -C "$wt" checkout -- "$artifact" 2>/dev/null || true
    else
        rm -f "$wt/$artifact"
    fi
    REBASE_ARTIFACT_STATE=discarded
    return 0
}

rebase_issue() {
    # rebase_issue WORKTREE BRANCH -> the issue the rebuild commit names: the
    # brief's, else the branch's trailing number, else nothing.
    local wt=$1 branch=$2 issue=''
    issue=$(worktree_issue "$wt")
    if [ -z "$issue" ]; then
        issue=${branch##*/}
        is_num "$issue" || issue=''
    fi
    printf '%s' "$issue"
}

rebase_emit() {
    # rebase_emit JSON NAME BRANCH BASE SESSION -> the result as one key=value
    # line or one JSON object. Both carry the same fields, so a reviewer and a
    # script read the same verdict.
    local json=$1 name=$2 branch=$3 base=$4 session=$5
    local files='[]' joined='' f line pushed=false
    # A replay that was not pushed is the issue's stale PR, so the object
    # says which of the two a caller has before it reads the branch.
    [ -z "$REBASE_PUSH" ] || pushed=true
    if [ "$json" = 1 ]; then
        if [ -n "$REBASE_FILES" ]; then
            joined=''
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                joined+="${joined:+, }$(json_str "$f")"
            done <<<"$REBASE_FILES"
            files="[$joined]"
        fi
        printf '{\n'
        printf '  "rebase": %s,\n' "$(json_str "$REBASE_RESULT")"
        printf '  "name": %s,\n' "$(json_str "$name")"
        printf '  "branch": %s,\n' "$(json_str "$branch")"
        printf '  "base": %s,\n' "$(json_str "$base")"
        printf '  "commit": %s,\n' "$(json_nullable_str "$REBASE_COMMIT")"
        printf '  "build": %s,\n' "$(json_nullable_str "$REBASE_BUILD")"
        printf '  "pushed": %s,\n' "$pushed"
        printf '  "artifact": %s,\n' "$(json_str "$REBASE_ARTIFACT_STATE")"
        printf '  "reason": %s,\n' "$(json_nullable_str "$REBASE_REASON")"
        printf '  "files": %s\n' "$files"
        printf '}\n'
        return 0
    fi
    printf 'rebase=%s' "$REBASE_RESULT"
    [ -z "$REBASE_REASON" ] || printf ' reason=%s' "$REBASE_REASON"
    if [ -n "$REBASE_FILES" ]; then
        line=$(printf '%s\n' "$REBASE_FILES" | tr '\n' ',' | sed 's/,$//')
        printf ' files=%s' "$line"
    fi
    printf ' name=%s branch=%s base=%s commit=%s' \
        "$name" "$branch" "$base" "${REBASE_COMMIT:--}"
    [ -z "$REBASE_BUILD" ] || printf ' build=%s' "$REBASE_BUILD"
    [ -z "$REBASE_PUSH" ] || printf ' push=%s' "$REBASE_PUSH"
    [ -z "$REBASE_ARTIFACT_STATE" ] || printf ' artifact=%s' "$REBASE_ARTIFACT_STATE"
    [ -z "$session" ] || printf ' session=%s' "$session"
    printf '\n'
}

rebase() {
    local name='' base_arg='' no_build=0 json=0 push=0
    local wt='' branch='' base_name='' base_ref='' tmux=''
    local out='' files='' running=0 issue='' subject='' artifact=''
    local queued_pr='' qgh='' qslug='' qurl=''

    while [ $# -gt 0 ]; do
        case "$1" in
            --base) base_arg=${2:-}; shift 2 ;;
            --no-build) no_build=1; shift ;;
            --push) push=1; shift ;;
            --json) json=1; shift ;;
            -h|--help) usage_for rebase; exit 0 ;;
            -*) die "rebase: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "rebase: unexpected argument: $1 (quote a name with spaces)"
                name=$1
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name rebase
    valid_name "$name" || die "rebase: invalid name"

    rebase_reset
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || die "rebase: no worktree at $wt"
    # The run evidence (.task.md, .agent-result, ...) is never project
    # content, so it cannot be what the replay calls a dirty path.
    ensure_excludes

    branch=$(worktree_branch "$wt")
    base_name=${base_arg#origin/}
    if [ -z "$base_name" ]; then
        base_name=$(finish_base_name "$wt")
    fi
    base_ref=$(finish_base_ref "$wt" "$base_name" || true)
    if rebase_running "$wt"; then
        running=1
    fi

    # A live session writes the same tree: replaying under it would rewrite
    # the index a turn is still reading. Only a worktree whose turn ended.
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "fb-$name" 2>/dev/null; then
        REBASE_RESULT=no
        REBASE_REASON=live
        rebase_emit "$json" "$name" "$branch" "$base_name" "fb-$name"
        [ "$json" = 1 ] ||
            note "hint=use send $name or stop $name first; rebase only takes a worktree whose turn ended"
        return 2
    fi

    # A replay onto a base needs the branch, and so does a --push: there is
    # no ref to force-push without it.
    if [ "$branch" = '?' ] && { [ "$running" = 0 ] || [ "$push" = 1 ]; }; then
        die "rebase: cannot read the branch of $wt"
    fi
    # A replay of a queued branch is the same break finish and land refuse
    # (#478): the queue tests the head its entry names, so the new commits are
    # a head nobody merges. rebase needs gh for this one question and nothing
    # else, so a machine without gh, without a remote or without a PR answers
    # `no` and replays as before.
    if [ "$branch" != '?' ]; then
        qgh=${GH_BIN:-gh}
        if command -v "$qgh" >/dev/null 2>&1; then
            qslug=$(repo_slug 2>/dev/null || true)
            if [ -n "$qslug" ]; then
                queued_pr=$(queue_pr "$qgh" "$qslug" "$branch" || true)
                if [ -n "$queued_pr" ] &&
                    queue_in "$qgh" "$qslug" "${queued_pr%%$'\t'*}"; then
                    qurl=${queued_pr#*$'\t'}
                    REBASE_RESULT=no
                    REBASE_REASON=queued
                    rebase_emit "$json" "$name" "$branch" "$base_name" ''
                    [ "$json" = 1 ] || note "$(queue_hint "$qurl")"
                    return 2
                fi
            fi
        fi
    fi

    # The base is only needed to start a replay; a stopped one already knows
    # the commit list it is walking.
    if [ "$running" = 0 ] && [ -z "$base_ref" ]; then
        REBASE_RESULT=no
        REBASE_REASON=no-base
        rebase_emit "$json" "$name" "$branch" "$base_name" ''
        [ "$json" = 1 ] || note "hint=fetch the base (git fetch origin), or pass --base REF"
        return 2
    fi

    if [ "$running" = 1 ]; then
        # A stopped rebase is continued, not restarted: the conflicts the
        # reviewer resolved are staged and the remaining commits still wait.
        files=$(rebase_unmerged "$wt")
        if [ -n "$files" ]; then
            REBASE_RESULT=no
            REBASE_REASON=conflict
            REBASE_FILES=$files
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=resolve the conflict in $wt, git add the files, then run rebase $name again"
            return 2
        fi
        if ! rebase_clear_artifact "$wt" worktree; then
            REBASE_RESULT=no
            REBASE_REASON=dirty
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=commit or stash the paths above, then run rebase $name again"
            return 2
        fi
        if ! out=$(cd "$wt" && GIT_EDITOR=true git rebase --continue 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            files=$(rebase_unmerged "$wt")
            REBASE_RESULT=no
            if [ -n "$files" ]; then
                REBASE_REASON=conflict
                REBASE_FILES=$files
            else
                REBASE_REASON=rebase
            fi
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=the rebase is still in progress in $wt; fix it and run rebase $name again"
            return 2
        fi
    else
        # The artifact is the one thing a rebase may drop on its own; anything
        # else dirty is real work and is named rather than overwritten.
        if ! rebase_clear_artifact "$wt" all; then
            REBASE_RESULT=no
            REBASE_REASON=dirty
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] || note "hint=commit or stash the paths above before rebasing"
            return 2
        fi
        # No editor, ever: the environment has no $EDITOR, the message needs
        # no edit, and a prompt here would hang the launch (#431).
        if ! out=$(cd "$wt" && GIT_EDITOR=true git rebase "$base_ref" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            files=$(rebase_unmerged "$wt")
            REBASE_RESULT=no
            if [ -n "$files" ]; then
                REBASE_REASON=conflict
                REBASE_FILES=$files
            else
                REBASE_REASON=rebase
            fi
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=resolve the conflict in $wt, git add the files, then run rebase $name again"
            return 2
        fi
    fi

    # The replay landed, so the artifact is rebuilt from the replayed src/ and
    # `./build.sh --check` is the gate that reports it, not the next CI run.
    if [ "$no_build" = 1 ]; then
        REBASE_BUILD=skipped
    elif [ ! -f "$wt/build.sh" ]; then
        REBASE_BUILD=absent
    else
        if ! out=$(cd "$wt" && bash ./build.sh 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            REBASE_BUILD=failed
            REBASE_RESULT=no
            REBASE_REASON=build
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            return 2
        fi
        if ! out=$(cd "$wt" && bash ./build.sh --check 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            REBASE_BUILD=stale
            REBASE_RESULT=no
            REBASE_REASON=build
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=run ./build.sh in $wt and commit the artifact"
            return 2
        fi
        REBASE_BUILD=ok
    fi

    # A rebuilt artifact is a commit, not a dirty file: CI reads commits, and
    # the branch is pushable as it stands without a manual stash. The build
    # also rewrites the regions it owns (#139) -- src/00-head.sh's map block
    # and the docs part table -- so those ride along: leaving them dirty is
    # exactly the `stale=map` a CI --check reports after a clean local build.
    artifact=$(rebase_artifact_path "$wt")
    local -a rebuilt=()
    if [ "$REBASE_BUILD" = ok ]; then
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            rebuilt+=("$f")
        done < <(git -C "$wt" diff --name-only 2>/dev/null || true)
    fi
    if [ "${#rebuilt[@]}" -gt 0 ]; then
        issue=$(rebase_issue "$wt" "$branch")
        subject='chore: rebuild the artifact'
        [ -z "$issue" ] || subject="$subject (#$issue)"
        if ! out=$(git -C "$wt" add -- "${rebuilt[@]}" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            REBASE_RESULT=no
            REBASE_REASON=build
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            return 2
        fi
        if ! out=$(git -C "$wt" commit -q -m "$subject" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            REBASE_RESULT=no
            REBASE_REASON=build
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            return 2
        fi
        REBASE_ARTIFACT_STATE=committed
    fi

    # The replay rewrote the head its PR names, so landing that head is the
    # force-push the operator typed by hand from memory twice (#512, #523).
    # --force-with-lease keeps a concurrent push safe: the lease names the
    # head the replay just rewrote. Without the flag nothing is pushed, because
    # a force-push is not something to do by surprise.
    if [ "$push" = 1 ]; then
        if ! out=$(git -C "$wt" push --force-with-lease origin "$branch" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            REBASE_RESULT=no
            REBASE_REASON=push
            rebase_emit "$json" "$name" "$branch" "$base_name" ''
            [ "$json" = 1 ] ||
                note "hint=the replay landed and only the push failed, so run rebase $name --push again"
            return 2
        fi
        REBASE_PUSH=ok
    fi

    REBASE_COMMIT=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || true)
    # Whatever a skipped build or a build step left behind is named, so a caller
    # never has to run git status to learn why the branch is not clean.
    files=$(rebase_dirty_paths "$wt")
    if [ -n "$files" ]; then
        REBASE_FILES=$files
    fi
    REBASE_RESULT=ok
    rebase_emit "$json" "$name" "$branch" "$base_name" ''
    # A local replay leaves the PR on the head it no longer has, so the hint
    # names the one command that fixes it instead of letting gh refuse later.
    if [ "$push" = 0 ]; then
        [ "$json" = 1 ] ||
            note "hint=push the replayed branch with: git -C $wt push --force-with-lease origin $branch"
    fi
    return 0
}

# ---- land ----
# Landing a green PR without the seven hand steps (#341): stop a live session
# whose run is over, wait for the checks, squash-merge with the subject
# convention, fast-forward the root checkout and rebuild it, then close the
# issue. A head that is behind or conflicting is replayed and pushed first
# (#542); one GitHub already finds up to date is merged as it stands, because
# a force-push there buys a fresh CI round for work that just passed. Every failure is a named refusal, so a
# supervisor can tell "wait" (checks-pending) from "fix" (conflict,
# checks-failed) without reading git. A base that moves between the checks and
# the merge is the parallel case land exists for, so the replay is retried
# (--retries) instead of refused (#438). A live session is not a finished run: one
# whose `.agent-result` is absent or says working is an agent mid-task, and it
# is refused as `working` instead of being stopped (#425).
#
# The merge subject is `type: sentence (#issue) (#PR)`: the PR's own title
# carries the type and the sentence, so it is reused rather than rebuilt from
# the brief. The issue is closed with `gh issue close` because GitHub does not
# read the number out of a squash subject, and `Closes` may not ride in one.
#
# A merge that happened cannot be undone, so a failure after it is `partial`
# and names the step: the PR is merged and the operator has one step left.
LAND_RESULT=''
LAND_REASON=''
LAND_PR=''
LAND_URL=''
LAND_ISSUE=''
LAND_COMMIT=''
LAND_BUILD=''
LAND_STOPPED=''
LAND_FILES=''
LAND_CHECKS=''
LAND_CHECKS_FAILED=''
LAND_PENDING=''
LAND_SUBJECT=''
LAND_QUEUE=''
LAND_QUEUED=''
LAND_REPLAY=''
LAND_MERGE=''
LAND_REPLAYS=''
LAND_WAITED=''
LAND_VIEW_STATE=''

land_reset() {
    # land_reset -> the empty verdict, the same way finish_reset does: a
    # second call in one process must not inherit a previous merge.
    LAND_RESULT=''
    LAND_REASON=''
    LAND_PR=''
    LAND_URL=''
    LAND_ISSUE=''
    LAND_COMMIT=''
    LAND_BUILD=''
    LAND_STOPPED=''
    LAND_FILES=''
    LAND_CHECKS=''
    LAND_CHECKS_FAILED=''
    LAND_PENDING=''
    LAND_SUBJECT=''
    LAND_QUEUE=''
    LAND_QUEUED=''
    LAND_REPLAY=''
    LAND_MERGE=''
    LAND_REPLAYS=''
    LAND_WAITED=''
    LAND_VIEW_STATE=''
}

land_emit() {
    # land_emit JSON NAME BRANCH -> one `land=merged pr=... commit=... issue=...
    # build=ok` line, or the same fields as one JSON object.
    local json=$1 name=$2 branch=$3 files='[]' joined='' f line
    if [ "$json" = 1 ]; then
        if [ -n "$LAND_FILES" ]; then
            joined=''
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                joined+="${joined:+, }$(json_str "$f")"
            done <<<"$LAND_FILES"
            files="[$joined]"
        fi
        printf '{\n'
        printf '  "land": %s,\n' "$(json_str "$LAND_RESULT")"
        printf '  "name": %s,\n' "$(json_str "$name")"
        printf '  "branch": %s,\n' "$(json_str "$branch")"
        printf '  "reason": %s,\n' "$(json_nullable_str "$LAND_REASON")"
        printf '  "pr": %s,\n' "$(json_nullable_str "$LAND_PR")"
        printf '  "issue": %s,\n' "$(json_nullable_str "$LAND_ISSUE")"
        printf '  "commit": %s,\n' "$(json_nullable_str "$LAND_COMMIT")"
        printf '  "build": %s,\n' "$(json_nullable_str "$LAND_BUILD")"
        printf '  "stopped": %s,\n' "$(json_str "$LAND_STOPPED")"
        printf '  "checks": %s,\n' "$(json_nullable_num "$LAND_CHECKS")"
        printf '  "checks_failed": %s,\n' \
            "$(json_nullable_num "$LAND_CHECKS_FAILED")"
        printf '  "pending": %s,\n' "$(json_nullable_num "$LAND_PENDING")"
        printf '  "url": %s,\n' "$(json_nullable_str "$LAND_URL")"
        printf '  "replay": %s,\n' "$(json_nullable_str "$LAND_REPLAY")"
        printf '  "merge": %s,\n' "$(json_nullable_str "$LAND_MERGE")"
        printf '  "replays": %s,\n' "$(json_nullable_num "$LAND_REPLAYS")"
        printf '  "waited": %s,\n' "$(json_nullable_num "$LAND_WAITED")"
        printf '  "files": %s\n' "$files"
        printf '}\n'
        return 0
    fi
    printf 'land=%s' "$LAND_RESULT"
    [ -z "$LAND_REASON" ] || printf ' reason=%s' "$LAND_REASON"
    if [ -n "$LAND_FILES" ]; then
        line=$(printf '%s\n' "$LAND_FILES" | tr '\n' ',' | sed 's/,$//')
        printf ' files=%s' "$line"
    fi
    [ -z "$LAND_PR" ] || printf ' pr=%s' "$LAND_PR"
    [ -z "$LAND_COMMIT" ] || printf ' commit=%s' "$LAND_COMMIT"
    [ -z "$LAND_ISSUE" ] || printf ' issue=%s' "$LAND_ISSUE"
    [ -z "$LAND_BUILD" ] || printf ' build=%s' "$LAND_BUILD"
    [ -z "$LAND_REPLAY" ] || printf ' replay=%s' "$LAND_REPLAY"
    [ -z "$LAND_MERGE" ] || printf ' merge=%s' "$LAND_MERGE"
    [ -z "$LAND_REPLAYS" ] || printf ' replays=%s' "$LAND_REPLAYS"
    [ -z "$LAND_WAITED" ] || printf ' waited=%ss' "$LAND_WAITED"
    printf ' name=%s branch=%s stopped=%s' "$name" "$branch" "$LAND_STOPPED"
    [ -z "$LAND_CHECKS" ] || printf ' checks=%s' "$LAND_CHECKS"
    [ -z "$LAND_CHECKS_FAILED" ] || printf ' checks_failed=%s' "$LAND_CHECKS_FAILED"
    [ -z "$LAND_PENDING" ] || printf ' pending=%s' "$LAND_PENDING"
    [ -z "$LAND_URL" ] || printf ' url=%s' "$LAND_URL"
    printf '\n'
}

land_stop() {
    # land_stop RESULT REASON NAME BRANCH JSON -> record the verdict and print
    # it. It returns 0 even for a refusal: the artifact runs under `set -e`, so
    # a 2 here would exit before the hint that follows the verdict, which is
    # how every hint= line after a refusal used to be unreachable (#366). Each
    # caller returns land's status itself.
    local result=$1 reason=$2 name=$3 branch=$4 json=$5
    LAND_RESULT=$result
    LAND_REASON=$reason
    land_emit "$json" "$name" "$branch"
}

land_pr_view() {
    # land_pr_view GH SLUG PR -> `draft<TAB>mergeState<TAB>title` in
    # $LAND_VIEW, or nothing when gh could not answer. One call, because the
    # three fields are one object and three calls would be three races.
    LAND_VIEW=$("$1" pr view "$3" -R "$2" \
        --json isDraft,mergeStateStatus,title \
        --jq '"\(.isDraft)\t\(.mergeStateStatus)\t\(.title)"' 2>/dev/null || true)
    LAND_VIEW=$(printf '%s\n' "$LAND_VIEW" | head -n 1)
}

land_subject() {
    # land_subject WT BRANCH PR GH SLUG -> the issue in LAND_ISSUE and the merge
    # subject in $LAND_SUBJECT, with a draft readied on the way. 0, or 1 with
    # LAND_REASON set (pr-view, draft, no-issue) for the caller to refuse by
    # name. Both of land's paths build their subject here, so the
    # `type: sentence (#issue) (#PR)` convention is one place (#488).
    local wt=$1 branch=$2 pr=$3 gh=$4 slug=$5
    local draft='' merge_state='' title='' issue='' out=''
    LAND_REASON=''
    LAND_ISSUE=''
    LAND_SUBJECT=''
    land_pr_view "$gh" "$slug" "$pr"
    IFS=$'\t' read -r draft merge_state title <<<"$LAND_VIEW"
    if [ -z "$title" ]; then
        LAND_REASON=pr-view
        return 1
    fi
    # The state the PR is in decides whether land replays at all (#542): a
    # head GitHub already finds up to date is merged as it stands, so the
    # force-push and the CI round it starts are not paid for nothing.
    LAND_VIEW_STATE=$merge_state
    # Neither path can wait on a draft: the checks never run for one and the
    # queue would enqueue it and never merge it, so it is readied before the
    # wait rather than in the middle of one.
    if [ "$draft" = true ]; then
        if ! out=$("$gh" pr ready "$pr" -R "$slug" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            LAND_REASON=draft
            return 1
        fi
    fi
    # The issue is the brief's, else the branch's: the same two sources finish
    # uses for its subject.
    issue=$(worktree_issue "$wt")
    if [ -z "$issue" ]; then
        issue=${branch##*/}
        is_num "$issue" || issue=''
    fi
    if [ -z "$issue" ]; then
        LAND_REASON=no-issue
        return 1
    fi
    LAND_ISSUE=$issue
    # The title carries the type and the sentence, so it is reused; the issue
    # and the PR number are added once each, and a title that already names its
    # issue is not named twice.
    case "$title" in
        *"(#$issue)"*) ;;
        *) title="$title (#$issue)" ;;
    esac
    LAND_SUBJECT="$title (#$pr)"
    return 0
}

land_subject_hint() {
    # land_subject_hint REASON -> the one hint a refused subject deserves.
    case "$1" in
        pr-view) printf 'hint=read the PR: %s\n' "$LAND_URL" ;;
        draft) printf 'hint=ready the PR by hand: %s\n' "$LAND_URL" ;;
        *) printf 'hint=the brief and the branch name carry no issue number\n' ;;
    esac
}

land_queue_read() {
    # land_queue_read GH SLUG PR BASE -> LAND_QUEUED=yes when the PR has a
    # queue entry and LAND_QUEUE=yes when its base requires the merge queue,
    # from one read. The PR's node answers both questions, so the two round
    # trips #486 made before the loop -- the entry and the base's rules -- are
    # one, which halves what every `land` spends before it can do anything
    # (#488). An answer carrying no queue flag (no gh, no PR, a read that
    # failed, a gh that answered only the entry) falls back to the base's own
    # rules: a read that answered nothing is not a base without a queue.
    local line='' state='' inq='' pos='' entry='' enabled=''
    LAND_QUEUED=no
    LAND_QUEUE=no
    line=$(queue_answer "$1" "$2" "$3" || true)
    IFS=$'\t' read -r state inq pos entry enabled <<<"$line"
    if [ "$inq" = true ]; then
        LAND_QUEUED=yes
    fi
    case "$enabled" in
        true)
            LAND_QUEUE=yes
            return 0
            ;;
        false) return 0 ;;
    esac
    if [ "$(queue_required "$1" "$2" "$4")" = yes ]; then
        LAND_QUEUE=yes
    fi
    return 0
}

land_retry() {
    # land_retry ATTEMPT MAX -> 0 with `rebase=retry n=N` on stderr when
    # another replay is allowed, 1 when --retries is spent. N is the replay
    # that follows, so the second rebase of one `land NAME` reads n=2 (#438):
    # a green run that replayed and force-pushed again must not be mistaken
    # for one that merged the first head. It goes to stderr rather than the
    # verdict line so `--json` stays one object.
    local attempt=$1 max=$2
    [ "$attempt" -lt "$max" ] || return 1
    printf 'rebase=retry n=%s\n' "$((attempt + 1))" >&2
    return 0
}

land() {
    local name='' base_arg='' wait_s=1800 json=0 poll=${FREEBUFF_LAND_POLL:-15}
    local force=0 retries=2 pr_arg='' dry=0
    local attempt=0 max_attempts=0 fetch_base='' replay=no wait_start=''
    local wt='' branch='' gh='' slug='' tmux='' pr_line='' pr='' url='' head=''
    local title='' draft='' merge_state='' out='' rc=0 run_state=''
    local issue='' base='' counts='' p='' f='' ok='' total=''
    local deadline='' reason='' build=''
    local queue='' line='' qstate='' qin='' qpos='' qentry=''
    local -a rebase_args=()

    while [ $# -gt 0 ]; do
        case "$1" in
            --pr) pr_arg=${2:-}; shift 2 ;;
            --wait) wait_s=${2:-}; shift 2 ;;
            --base) base_arg=${2:-}; shift 2 ;;
            --force) force=1; shift ;;
            --retries) retries=${2:-}; shift 2 ;;
            --dry-run) dry=1; shift ;;
            --json) json=1; shift ;;
            -h|--help) usage_for land; exit 0 ;;
            -*) die "land: unsupported argument: $1" ;;
            *)
                [ -z "$name" ] || die "land: unexpected argument: $1 (quote a name with spaces)"
                name=$1
                shift
                ;;
        esac
    done
    [ -n "$name" ] || require_name land
    valid_name "$name" || die "land: invalid name"
    is_num "$wait_s" || die "land: --wait must be a number"
    is_num "$retries" || die "land: --retries must be a number"
    [ -z "$pr_arg" ] || is_num "$pr_arg" || die "land: --pr must be a number"
    is_num "$poll" || poll=15

    land_reset
    LAND_STOPPED=no
    wt="$ROOT/.worktrees/$name"
    [ -d "$wt" ] || die "land: no worktree at $wt"
    branch=$(worktree_branch "$wt")
    [ "$branch" != '?' ] || die "land: cannot read the branch of $wt"

    # gh and a remote are the two things the merge needs, and neither can be
    # worked around: refuse before anything is pushed.
    gh=${GH_BIN:-gh}
    if ! command -v "$gh" >/dev/null 2>&1; then
        land_stop no no-gh "$name" "$branch" "$json"
        [ "$json" = 1 ] || note "hint=install gh (or set GH_BIN); land merges the PR with it"
        return 2
    fi
    slug=$(repo_slug || true)
    if [ -z "$slug" ]; then
        land_stop no no-remote "$name" "$branch" "$json"
        [ "$json" = 1 ] || note "hint=land pushes to origin and merges the PR there; add a remote first"
        return 2
    fi

    # The PR is found from the branch, so a wrong number cannot merge someone
    # else's work; --pr names one when the lookup cannot (#542), and it is
    # checked the same way before anything is pushed.
    if [ -n "$pr_arg" ]; then
        line=$("$gh" pr view "$pr_arg" -R "$slug" \
            --json number,url,headRefName \
            --jq '"\(.number)\t\(.url)\t\(.headRefName)"' 2>/dev/null || true)
        line=$(printf '%s\n' "$line" | head -n 1)
        IFS=$'\t' read -r pr url head <<<"$line"
        if [ -z "$pr" ] || [ -z "$head" ]; then
            land_stop no pr-view "$name" "$branch" "$json"
            [ "$json" = 1 ] || note "hint=read PR $pr_arg: gh could not answer its number and head"
            return 2
        fi
        LAND_PR=$pr
        LAND_URL=$url
        if [ "$head" != "$branch" ]; then
            land_stop no pr-branch "$name" "$branch" "$json"
            [ "$json" = 1 ] ||
                note "hint=PR $pr has head $head, the worktree has $branch; land replays and merges the worktree's branch"
            return 2
        fi
    else
        pr_line=$("$gh" pr list -R "$slug" --head "$branch" --state open \
            --json number,url --jq '.[0] | "\(.number)\t\(.url)"' 2>/dev/null || true)
        pr_line=$(printf '%s\n' "$pr_line" | head -n 1)
        if [ -z "$pr_line" ]; then
            land_stop no no-pr "$name" "$branch" "$json"
            [ "$json" = 1 ] || note "hint=open the PR first (finish NAME), or check the branch is pushed"
            return 2
        fi
        pr=${pr_line%%$'\t'*}
        url=${pr_line#*$'\t'}
        LAND_PR=$pr
        LAND_URL=$url
    fi

    # The base the replay uses, and the one the queue question is asked of.
    [ -z "$base_arg" ] || rebase_args=(--base "$base_arg")
    fetch_base=${base_arg#origin/}
    [ -n "$fetch_base" ] || fetch_base=$(finish_base_name "$wt")

    # 0. --dry-run: the reads and the plan, none of the writes (#542). The
    # session is not stopped, a draft is not readied, and nothing is replayed,
    # pushed, merged or closed. The queue is read because it decides what the
    # plan is: a base with a queue lands by the queue, so its PR never
    # replays, and a PR already queued gets the refusal the real run gives.
    if [ "$dry" = 1 ]; then
        land_queue_read "$gh" "$slug" "$pr" "$fetch_base"
        if [ "$LAND_QUEUED" = yes ]; then
            land_stop no queued "$name" "$branch" "$json"
            [ "$json" = 1 ] || note "$(queue_hint "$LAND_URL")"
            return 2
        fi
        land_pr_view "$gh" "$slug" "$pr"
        IFS=$'\t' read -r draft merge_state title <<<"$LAND_VIEW"
        if [ -z "$title" ]; then
            land_stop no pr-view "$name" "$branch" "$json"
            [ "$json" = 1 ] || note "hint=read the PR: $LAND_URL"
            return 2
        fi
        LAND_REPLAY=no
        if [ "$LAND_QUEUE" != yes ]; then
            case "$merge_state" in
                BEHIND|DIRTY|CONFLICTING) LAND_REPLAY=yes ;;
            esac
        fi
        # The same poll the run would do, one read: green is what decides the
        # merge, and a pending count is the wait the plan cannot forecast.
        counts=$("$gh" pr checks "$pr" -R "$slug" --json bucket \
            --jq '[(map(select(.bucket=="pending"))|length), (map(select(.bucket=="fail"))|length), (map(select(.bucket=="pass"))|length), length] | @tsv' \
            2>/dev/null || true)
        IFS=$'\t' read -r p f ok total <<<"$counts"
        is_num "$p" || p=''
        is_num "$f" || f=''
        is_num "$total" || total=''
        LAND_CHECKS=$total
        LAND_CHECKS_FAILED=$f
        LAND_PENDING=$p
        # merge=yes only when nothing stands between the read and the merge:
        # a CLEAN head, no replay and green checks. A conflict, a red check or
        # a pending one is `merge=no`, which is what the plan is for.
        LAND_MERGE=no
        if [ "$LAND_REPLAY" = no ] && [ "$merge_state" = CLEAN ] &&
            [ -n "$total" ] && [ "$total" -gt 0 ] &&
            { [ -z "$p" ] || [ "$p" -eq 0 ]; } &&
            { [ -z "$f" ] || [ "$f" -eq 0 ]; }; then
            LAND_MERGE=yes
        fi
        LAND_RESULT=dry-run
        land_emit "$json" "$name" "$branch"
        [ "$json" = 1 ] || note "hint=run land $name to replay, wait and merge"
        return 0
    fi

    # 1. A live session writes the worktree the rebase is about to replay, so
    # it is stopped first. stop is also what clears the warm marker and the
    # recorded refusal, which a merged branch must not keep. `has-session` says
    # the session is live, not that the run is over: an agent on its first turn
    # is exactly as live as a finished one, and stopping it kills the run and
    # merges whatever the branch holds right now (#425). So the run's own
    # `.agent-result` decides, and a refusal names both ways on: wait for the
    # run, or stop it anyway when the agent is wedged.
    tmux=$(tmux_bin 2>/dev/null || true)
    if [ -n "$tmux" ] && "$tmux" has-session -t "fb-$name" 2>/dev/null; then
        run_state=$(result_state "$wt")
        if [ "$force" = 1 ] || state_is_terminal "$run_state"; then
            out=$(stop "$name" 2>&1) || true
            LAND_STOPPED=yes
        else
            land_stop no working "$name" "$branch" "$json"
            [ "$json" = 1 ] ||
                note "hint=wait for the run to finish (watch $name), or stop it mid-run with land $name --force"
            return 2
        fi
    fi

    # 2-5. Replay, push, wait and merge -- the block a moving base makes stale.
    # Another PR can merge between the green poll and the merge, and GitHub's
    # "head branch is not up to date" then names a race the rebase lost rather
    # than a broken PR: the replay worked, it just happened before that merge.
    # Refusing there is refusing exactly when work is parallel (#438), so the
    # race is retried -- fetch the base, replay onto the new one, force-push,
    # wait for the new head's checks, merge again -- bounded by --retries, since
    # a base under constant traffic can lose every time. The capped attempt is
    # the `behind` refusal land made before the retry existed.
    # The two questions land asks before the loop are one read (#488): the
    # PR's own node says whether it already has a queue entry and whether its
    # base requires the queue, so the guard and the base's rules are one round
    # trip instead of two. An entry tests the head it names, so a queued PR is
    # refused by name before anything is pushed: a replay here would leave it
    # validating history nobody merges (ADR 0003, #478).
    land_queue_read "$gh" "$slug" "$pr" "$fetch_base"
    if [ "$LAND_QUEUED" = yes ]; then
        land_stop no queued "$name" "$branch" "$json"
        [ "$json" = 1 ] || note "$(queue_hint "$LAND_URL")"
        return 2
    fi

    # A base covered by a merge queue changes what land does, not only what it
    # refuses: the queue is what resolves "behind", so a replay and a
    # force-push are the break there and the enqueue is the work. The same
    # read answered which story this run is.
    queue=$LAND_QUEUE

    # The issue, the subject and a draft readied are one call shared by both
    # paths (#488): none of the three changes between a replay and a retry, so
    # it is read once here rather than inside the loop. The refusal names which
    # of the three failed.
    if ! land_subject "$wt" "$branch" "$pr" "$gh" "$slug"; then
        reason=$LAND_REASON
        land_stop no "$reason" "$name" "$branch" "$json"
        [ "$json" = 1 ] || note "$(land_subject_hint "$reason")"
        return 2
    fi
    issue=$LAND_ISSUE

    # What the head needs decides the replay (#542). BEHIND and the two
    # conflict states are what a moving base makes, and a replay is what fixes
    # them; a head GitHub already finds up to date is merged as it stands. The
    # replay is a repair, not a step: force-pushing a green head starts a fresh
    # CI round (4-6 minutes) for work that just passed.
    case "$LAND_VIEW_STATE" in
        BEHIND|DIRTY|CONFLICTING) replay=yes ;;
        *) replay=no ;;
    esac
    LAND_REPLAYS=0

    max_attempts=$((retries + 1))
    while :; do
        attempt=$((attempt + 1))

        # The queue path, run once: ready a draft, enqueue, then wait for the
        # queue. Everything the replay path does before its merge -- fetch,
        # rebase, force-push -- is exactly what breaks an entry, so none of it
        # runs here.
        if [ "$queue" = yes ]; then
            # The subject both paths merge with is land_subject's (#488).
            if ! out=$("$gh" pr merge "$pr" -R "$slug" --squash \
                --delete-branch=false --subject "$LAND_SUBJECT" 2>&1); then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                land_stop no merge "$name" "$branch" "$json"
                [ "$json" = 1 ] || note "hint=read the PR: $LAND_URL"
                return 2
            fi
            # Enqueued. The merge happens when the queue reaches the entry, so
            # waiting is the whole of the job; an entry the queue puts back is
            # its verdict on the checks or a conflict, named rather than
            # retried.
            deadline=$(( $(date +%s) + wait_s ))
            reason=''
            while :; do
                line=$(queue_answer "$gh" "$slug" "$pr" || true)
                IFS=$'\t' read -r qstate qin qpos qentry <<<"$line"
                if [ -z "$qstate" ]; then
                    # gh answered nothing: the entry is unread, not gone, so it
                    # is polled like a pending count and named only once the
                    # --wait deadline is reached.
                    if [ "$(date +%s)" -ge "$deadline" ]; then
                        reason=queue-timeout
                        break
                    fi
                    sleep "$poll"
                    continue
                fi
                if [ "$qstate" = MERGED ]; then
                    break
                fi
                if [ "$qin" != true ]; then
                    reason=queue
                    break
                fi
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    reason=queue-timeout
                    break
                fi
                sleep "$poll"
            done
            case "$reason" in
                '')
                    break
                    ;;
                queue)
                    land_stop no queue "$name" "$branch" "$json"
                    [ "$json" = 1 ] ||
                        note "hint=the merge queue put the entry back; read its verdict on $LAND_URL"
                    return 2
                    ;;
                *)
                    land_stop no queue-timeout "$name" "$branch" "$json"
                    [ "$json" = 1 ] || note "$(queue_hint "$LAND_URL")"
                    return 2
                    ;;
            esac
        fi

        # 2-3. Replay and push, when the head needs it (#542): a retry always
        # replays, because the race is what moved it.
        if [ "$attempt" -gt 1 ] || [ "$replay" = yes ]; then
            # A retry has to see the base that moved. rebase merges the ref it
            # finds and never fetches, so a stale origin/BASE would replay onto
            # the commit that just made the PR behind and the push would change
            # nothing.
            if [ "$attempt" -gt 1 ]; then
                if ! out=$(git -C "$wt" fetch -q origin "$fetch_base" 2>&1); then
                    [ -z "$out" ] || printf '%s\n' "$out" >&2
                    land_stop no fetch "$name" "$branch" "$json"
                    [ "$json" = 1 ] ||
                        note "hint=the checks passed; fetching $fetch_base failed, run land $name again"
                    return 2
                fi
            fi

            # rebase prints its own line, so it is captured: land's stdout
            # stays one line. A conflict is land's conflict too, and names the
            # same files. No command substitution: rebase reports its verdict
            # in globals, and a subshell would lose the reason and the
            # conflicting files with it.
            rc=0
            rebase "$name" "${rebase_args[@]+"${rebase_args[@]}"}" >/dev/null || rc=$?
            if [ "$rc" -ne 0 ]; then
                LAND_FILES=$REBASE_FILES
                reason=${REBASE_REASON:-rebase}
                land_stop no "$reason" "$name" "$branch" "$json"
                [ "$json" = 1 ] ||
                    note "hint=run rebase $name, fix what it names, then land $name again"
                return 2
            fi

            # --force-with-lease keeps a concurrent push safe: the rebase
            # rewrote the history the lease names.
            if ! out=$(git -C "$wt" push --force-with-lease origin "$branch" 2>&1); then
                [ -z "$out" ] || printf '%s\n' "$out" >&2
                land_stop no push "$name" "$branch" "$json"
                return 2
            fi
            LAND_REPLAYS=$(( ${LAND_REPLAYS:-0} + 1 ))
        fi
        LAND_COMMIT=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || true)

        # 4. Wait for the checks. A draft is readied first, the way the manual
        # loop does; a topology GitHub has not computed yet (UNKNOWN right
        # after a push) is waited out instead of read as behind, or every
        # fresh push would look like a refusal. Each replay gets its own
        # --wait budget, because it has a new head whose run has not registered
        # yet.
        deadline=$(( $(date +%s) + wait_s ))
        [ -n "$wait_start" ] || wait_start=$(date +%s)
        reason=''
        while :; do
            land_pr_view "$gh" "$slug" "$pr"
            IFS=$'\t' read -r draft merge_state title <<<"$LAND_VIEW"
            if [ -z "$title" ]; then
                reason=pr-view
                break
            fi
            # A PR whose merge commit GitHub cannot build never gets a
            # pull_request run at all (#406), so its `gh pr checks` answer is
            # "no checks reported" until --wait expires. The merge state came
            # back with this same `pr view`, so the refusal is named before
            # the checks loop instead of after a deadline the run would never
            # meet.
            case "$merge_state" in
                DIRTY|CONFLICTING)
                    reason=conflict
                    break
                    ;;
            esac
            # A draft was readied by land_subject before this run replayed,
            # so the poll has nothing to ready (#488).
            # gh pr checks exits non-zero for pending and failing checks, so
            # its output is read and its status ignored: the buckets are the
            # verdict.
            counts=$("$gh" pr checks "$pr" -R "$slug" --json bucket \
                --jq '[(map(select(.bucket=="pending"))|length), (map(select(.bucket=="fail"))|length), (map(select(.bucket=="pass"))|length), length] | @tsv' \
                2>/dev/null || true)
            IFS=$'\t' read -r p f ok total <<<"$counts"
            is_num "$p" || p=''
            is_num "$f" || f=''
            is_num "$total" || total=''
            if [ -z "$total" ]; then
                # No bucket at all means gh answered nothing, which is what
                # GitHub does between the push and the workflow run it
                # registers for the new head (#363): that is pending, not
                # unreadable, so it is polled like a pending count and named
                # `checks` only once the --wait deadline is reached. A gh that
                # cannot answer at all was caught by the `pr view` above,
                # which is the call that reads the PR itself.
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    reason=checks
                    break
                fi
                sleep "$poll"
                continue
            fi
            LAND_CHECKS=$total
            LAND_CHECKS_FAILED=$f
            LAND_PENDING=$p
            if [ "$f" -gt 0 ]; then
                reason=checks-failed
                break
            fi
            if [ "$total" -eq 0 ]; then
                reason=no-checks
                break
            fi
            if [ "$p" -gt 0 ] || [ "$merge_state" = UNKNOWN ]; then
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    if [ "$p" -gt 0 ]; then
                        reason=checks-pending
                    else
                        reason=merge-state
                    fi
                    break
                fi
                sleep "$poll"
                continue
            fi
            break
        done
        # The wait is part of the verdict: a replayed head waits out a whole
        # CI round, and that is a number the operator should not have to
        # reconstruct from the log (#542).
        LAND_WAITED=$(( $(date +%s) - wait_start ))
        case "$reason" in
            '')
                case "$merge_state" in
                    BEHIND) reason=behind ;;
                    DIRTY|CONFLICTING|BLOCKED) reason=not-green ;;
                    DRAFT) reason=draft ;;
                esac
                ;;
        esac
        if [ -n "$reason" ]; then
            # BEHIND with green checks is the race, not a broken PR: the next
            # attempt replays onto the base that moved. The capped attempt is
            # the refusal, and it names the race and the way back in. Hints
            # stay off stdout in --json mode, where they would break the
            # object.
            if [ "$reason" = behind ] && land_retry "$attempt" "$max_attempts"; then
                continue
            fi
            land_stop no "$reason" "$name" "$branch" "$json"
            if [ "$json" != 1 ]; then
                case "$reason" in
                    behind)
                        note "hint=the checks passed and the base moved; retries=$retries spent, run land $name again"
                        ;;
                    *)
                        note "hint=read the PR: $LAND_URL"
                        ;;
                esac
            fi
            return 2
        fi

        # 5. Merge with the subject land_subject built: the PR's own title,
        # its issue once and its number once, which is the
        # `type: sentence (#issue) (#PR)` convention.
        if out=$("$gh" pr merge "$pr" -R "$slug" --squash \
            --delete-branch=false --subject "$LAND_SUBJECT" 2>&1); then
            break
        fi
        [ -z "$out" ] || printf '%s\n' "$out" >&2
        # The base can move between the green poll above and this very call,
        # and GitHub refuses it with the same rule. That is the race too, so
        # the next attempt replays onto the base it names; a merge that failed
        # for any other reason is still `merge`.
        if printf '%s' "$out" | grep -qi 'not up to date'; then
            if land_retry "$attempt" "$max_attempts"; then
                continue
            fi
            land_stop no behind "$name" "$branch" "$json"
            [ "$json" = 1 ] ||
                note "hint=the checks passed and the base moved; retries=$retries spent, run land $name again"
            return 2
        fi
        land_stop no merge "$name" "$branch" "$json"
        return 2
    done

    # 6. The root checkout catches up and is rebuilt: the next launch starts
    # from main, and a stale root artifact is what the next branch would build
    # on. fetch + merge --ff-only needs no upstream, unlike pull.
    base=${base_arg#origin/}
    [ -n "$base" ] || base=main
    if ! out=$(git -C "$ROOT" fetch -q origin "$base" 2>&1) ||
        ! out=$(git -C "$ROOT" merge --ff-only FETCH_HEAD 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" >&2
        land_stop partial root "$name" "$branch" "$json"
        if [ "$json" != 1 ]; then
            # The branch, then the two commands. A root checkout sitting on a
            # local feature branch refuses the fast-forward for a reason the
            # flat hint never named, and `git status` was the only way to see
            # which branch it was (#366).
            note "root_branch=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || printf '?')"
            note "hint=the PR is merged; git -C $ROOT checkout $base && git -C $ROOT merge --ff-only origin/$base"
        fi
        return 2
    fi
    if [ -f "$ROOT/build.sh" ]; then
        if out=$(cd "$ROOT" && bash ./build.sh 2>&1) &&
            out=$(cd "$ROOT" && bash ./build.sh --check 2>&1); then
            build=ok
        else
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            build=stale
        fi
        LAND_BUILD=$build
        if [ "$build" != ok ]; then
            land_stop partial build "$name" "$branch" "$json"
            [ "$json" = 1 ] ||
                note "hint=the PR is merged; ./build.sh in $ROOT does not reproduce the artifact"
            return 2
        fi
    fi

    # 7. Close the issue: the squash subject carries the number for a human,
    # not for GitHub, so nothing else closes it.
    if ! out=$("$gh" issue close "$issue" -R "$slug" --reason completed 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" >&2
        land_stop partial close "$name" "$branch" "$json"
        [ "$json" = 1 ] ||
            note "hint=the PR is merged; close issue #$issue by hand"
        return 2
    fi

    land_stop merged '' "$name" "$branch" "$json"
    return 0
}
