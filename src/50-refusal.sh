# ---- state files and refusals ----
# The result file, the recorded refusal and the terminal states: what a run
# says about itself without reading the pane.
result_key() {
    # result_key FILE KEY -> value, empty when absent
    local value
    value=$(grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2- || true)
    printf '%s' "${value%$'\r'}"
}

result_state() {
    # result_state WORKTREE -> done|blocked|failed|unknown, empty without a file
    local file="$1/$RESULT_FILE" state
    [ -f "$file" ] || return 0
    state=$(result_key "$file" state)
    case "$state" in
        done|blocked|failed) printf '%s' "$state" ;;
        *) printf 'unknown' ;;
    esac
}

result_checks() {
    # result_checks WORKTREE -> pass|fail|pending|none, empty when the result
    # has no usable checks= line. The line is the PR's check verdict (#320),
    # read with `gh pr checks` after the PR was opened. `none` says GitHub
    # created no run for the head, which the brief's one re-push path names
    # (#543), so it is kept apart from no line at all: a script can tell "no
    # run" from "not started". A result written before the verdict, or one
    # whose value the tool does not know, reads as no line: a typo must not
    # change what a finished run means.
    local file="$1/$RESULT_FILE" value
    [ -f "$file" ] || return 0
    value=$(result_key "$file" checks)
    case "$value" in
        pass|fail|pending|none) printf '%s' "$value" ;;
    esac
}

result_check() {
    # result_check WORKTREE [BASE] -> ok, no-commit, commit-not-on-branch,
    # commit-is-base, no-own-commits or commit-already-merged in RESULT_CHECK,
    # with RESULT_CHECK_REASON saying why, for
    # a result that claims `done`. Any other state, or no result file, leaves
    # both empty: nothing claimed a finish, so there is nothing to check. The
    # result file is prose the agent wrote and nothing cross-checks it, while
    # the branch tip and the base are facts git already holds, so a `done` that
    # names no commit, a commit another branch owns, or the branch point
    # itself (the run that stayed on `main`) is named instead of trusted
    # (#310). `state` stays the result file's word: a reviewer is told to
    # look, not handed a different lifecycle state. BASE is the brief's base
    # branch, and an empty one is read from the brief, so `sessions` can pass
    # the answer its table already read.
    local wt=${1:?} base=${2:-} commit ref base_sha base_ref='' line plus=0 total=0
    RESULT_CHECK=''
    RESULT_CHECK_REASON=''
    [ "$(result_state "$wt")" = done ] || return 0
    commit=$(result_key "$wt/$RESULT_FILE" commit)
    case "$commit" in
        ''|none)
            RESULT_CHECK=no-commit
            RESULT_CHECK_REASON='the result names no commit'
            return 0
            ;;
    esac
    # Existence and ancestry in one call: a commit this repository cannot
    # resolve fails it exactly as one another branch holds does, and the
    # branch tip is the worktree's HEAD, which is the branch it launched on.
    if ! git -C "$wt" merge-base --is-ancestor "$commit" HEAD 2>/dev/null; then
        RESULT_CHECK=commit-not-on-branch
        RESULT_CHECK_REASON="commit $commit is not an ancestor of the branch tip"
        return 0
    fi
    [ -n "$base" ] || base=$(finish_base_name "$wt")
    # The branch point is where this branch left its base, and resolving the
    # ref and the point is the same merge-base call: origin/<base> first, as
    # finish merges it, then the local branch.
    base_sha=''
    for ref in "origin/$base" "$base"; do
        if base_sha=$(git -C "$wt" merge-base HEAD "$ref" 2>/dev/null); then
            base_ref=$ref
            break
        fi
        base_sha=''
    done
    case "$base_sha" in
        '') ;;
        "$commit"*)
            RESULT_CHECK=commit-is-base
            RESULT_CHECK_REASON="commit $commit is the branch point with $base, not a commit of its own"
            return 0
            ;;
    esac
    # Existing and on the branch is not the same as adding something: a
    # replayed commit whose patch is already upstream, or a branch that never
    # left its base, would merge nothing, and one run reset its branch and
    # amended an already-merged commit while its result read done (#360).
    # `git cherry` answers both in one call: `+` is a commit the base lacks,
    # `-` is a patch the base already has, and no line is no work at all.
    if [ -n "$base_ref" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            total=$((total + 1))
            case "$line" in
                '+ '*) plus=$((plus + 1)) ;;
            esac
        done < <(git -C "$wt" cherry "$base_ref" HEAD 2>/dev/null || true)
        if [ "$total" -eq 0 ]; then
            RESULT_CHECK=no-own-commits
            RESULT_CHECK_REASON="the branch has no commits of its own on top of $base_ref"
            return 0
        fi
        if [ "$plus" -eq 0 ]; then
            RESULT_CHECK=commit-already-merged
            RESULT_CHECK_REASON="$total commit(s) in this branch are already in $base_ref (patch-equivalent); the PR would merge nothing"
            return 0
        fi
    fi
    RESULT_CHECK=ok
}

state_is_terminal() {
    # state_is_terminal STATE -> 0 when the run is over and the session can no
    # longer take a turn. Idle time is meaningless there: a done card reading
    # `idle 5495s` is a contradiction, not a clock (#57). The set is the
    # terminal column of the model's table (src/15-model.sh), so a state that
    # ends a run is one row there and never a second list here. `refused` is
    # not in it: stop clears the refusal and the pane is still live. Neither is
    # `stalled`: that run did not finish, it only stopped being driven.
    case $MODEL_TERMINAL_WORDS in
        *" ${1-} "*) return 0 ;;
    esac
    return 1
}

worktree_stalled() {
    # worktree_stalled WORKTREE -> 0 when the watcher's idle window is the last
    # thing that happened, no .agent-result was written and the tree still has
    # uncommitted work. That run did not finish, it went quiet, so status and
    # sessions call it `stalled` instead of `done` and the table stops
    # claiming a finish the tree does not have (#169). Only a resume that
    # proved its submission supersedes the stop: an attempt that failed leaves
    # the tree exactly as stalled as it found it.
    local wt=$1 last
    if [ -f "$wt/$RESULT_FILE" ]; then
        return 1
    fi
    last=$(grep -E '^=== .* stop .* reason=|resume=yes' \
        "$wt/.supervisor.log" 2>/dev/null | tail -n 1 || true)
    case "$last" in
        *'reason=idle'*) ;;
        *) return 1 ;;
    esac
    [ -n "$(git -C "$wt" status --short 2>/dev/null || true)" ]
}

refusal_recorded() {
    # refusal_recorded WORKTREE -> the recorded refusal sentence, empty when
    # the session has not been refused. This survives the pane: the vendor's
    # answer scrolls away while the account stays penalised.
    local file="$1/$REFUSAL_FILE"
    [ -f "$file" ] || return 0
    head -n 1 "$file" 2>/dev/null | tr -d '\r' || true
}

refusal_sentence() {
    # refusal_sentence TEXT -> every line of TEXT that matches a refusal,
    # joined into one line. The anti-automation answer is wrapped prose, so
    # matching lines are what names the refusal without recording the pane.
    local text=${1-} line out=''
    while IFS= read -r line; do
        printf '%s' "$line" | grep -qiE "$REFUSED_RE" || continue
        line=$(printf '%s' "$line" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')
        [ -n "$line" ] || continue
        out+="${out:+ }$line"
    done <<<"$text"
    printf '%s' "$out"
}

refusal_record() {
    # refusal_record WORKTREE SENTENCE -> persist the state and the evidence.
    # The sentence goes to .supervisor.log (not the pane), and .refusal is
    # what keeps status at refused until stop clears it.
    local wt="$1" sentence="$2"
    [ -d "$wt" ] || return 0
    # The kind is the refusal table's name for the sentence (#482), so the
    # worktree's log says which answer the account gave without the reader
    # matching phrases again. `.refusal` keeps the bare sentence on line one:
    # `refusal_recorded` is its reader and a refusal is its sentence.
    local kind
    kind=$(refusal_kind_in "$sentence" || true)
    printf '%s\n' "$sentence" >"$wt/$REFUSAL_FILE"
    printf 'refused at=%s kind=%s sentence=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "${kind:-unmodelled}" \
        "$sentence" >>"$wt/.supervisor.log"
    # A refusal that names a strike is the account's and outlives this
    # worktree, so the next launch reads it and stops (#388).
    strike_record "$wt" "$sentence" || true
}

clear_refusal() {
    # clear_refusal WORKTREE -> stop is the only thing that clears a refusal
    local wt="$1"
    [ -d "$wt" ] || return 0
    rm -f "$wt/$REFUSAL_FILE"
}

strike_count_in() {
    # strike_count_in TEXT -> the N of the vendor's `counts as strike N today`,
    # empty for a refusal that names no strike. Only the number after the word
    # counts: `Strikes reset at midnight` is the sentence's next line and names
    # no strike of its own. A sentence is read against the refusal table first
    # (src/15-model.sh), and only a row that says the vendor may count a strike
    # can name one: `Automated loop` says it was not counted, so it records no
    # strike even if a number follows it (#481).
    local text=${1-} kind
    kind=$(refusal_kind_in "$text" || true)
    [ -z "$kind" ] || refusal_kind_strike "$kind" || return 0
    printf '%s\n' "$text" | grep -oiE 'strike[s]? [0-9]+' |
        grep -oE '[0-9]+' | head -n 1 || true
}

strike_read() {
    # strike_read -> 0 while the account's strike is in force, with
    # STRIKE_COUNT, STRIKE_RESET and STRIKE_AT set, 1 otherwise. The window is
    # the account's day, not the worktree: the vendor says strikes reset when
    # the daily hours refill, so the account's own reset is the boundary when
    # it was known at the refusal, and the UTC day the refusal named is the
    # boundary when it was not. A record whose window has passed is ignored
    # rather than deleted: a read never writes (#232).
    local file="$ROOT/$STRIKE_FILE" count day reset epoch at now
    STRIKE_COUNT=''
    STRIKE_RESET=''
    STRIKE_AT=''
    [ -f "$file" ] || return 1
    count=$(result_key "$file" count)
    day=$(result_key "$file" day)
    reset=$(result_key "$file" reset)
    epoch=$(result_key "$file" reset_epoch)
    at=$(result_key "$file" at)
    is_num "$count" || return 1
    [ "$count" -gt 0 ] || return 1
    now=$(date +%s 2>/dev/null || printf '0')
    if is_num "$epoch"; then
        [ "$epoch" -gt "$now" ] || return 1
    else
        [ "$day" = "$(date -u '+%Y-%m-%d')" ] || return 1
    fi
    STRIKE_COUNT=$count
    STRIKE_RESET=$reset
    STRIKE_AT=$at
    return 0
}

strike_record() {
    # strike_record WORKTREE SENTENCE -> record the refusal as the account's
    # strike in the root ledger, 1 when the sentence names no strike. The
    # vendor counts the day's strikes itself (`strike 1 today`, then `strike 2`),
    # so the highest count seen today wins and an older, lower one never
    # rewrites it. The worktree's log keeps one line of evidence, and the
    # sentence is kept in the ledger because the pane it came from scrolls
    # away while the account stays penalised (#388).
    local wt=${1-} sentence=${2-} count day now at reset epoch file prev_count prev_day
    count=$(strike_count_in "$sentence")
    [ -n "$count" ] || return 1
    file="$ROOT/$STRIKE_FILE"
    day=$(date -u '+%Y-%m-%d')
    now=$(date +%s 2>/dev/null || printf '0')
    at=$(hour_iso "$now" || true)
    # The account's reset is the window the vendor named; a figure that has
    # already passed, or one that does not parse, leaves the UTC day in charge.
    reset=${ACCOUNT_RESET:-}
    epoch=''
    if [ -n "$reset" ]; then
        epoch=$(hour_epoch "$reset" || true)
        if ! is_num "$epoch" || [ "$epoch" -le "$now" ]; then
            epoch=''
            reset=''
        fi
    fi
    prev_day=$(result_key "$file" day)
    prev_count=$(result_key "$file" count)
    if [ "$prev_day" = "$day" ] && is_num "$prev_count" &&
        [ "$prev_count" -ge "$count" ]; then
        return 0
    fi
    {
        printf 'count=%s\n' "$count"
        printf 'day=%s\n' "$day"
        printf 'at=%s\n' "${at:--}"
        printf 'reset=%s\n' "${reset:--}"
        printf 'reset_epoch=%s\n' "${epoch:--}"
        printf 'sentence=%s\n' "$sentence"
    } >"$file" 2>/dev/null || return 0
    if [ -n "$wt" ] && [ -d "$wt" ]; then
        printf 'strike=%s day=%s reset=%s at=%s\n' \
            "$count" "$day" "${reset:--}" "${at:--}" >>"$wt/.supervisor.log"
    fi
    return 0
}

strike_gate() {
    # strike_gate COMMAND [FORCE] -> die while the account's strike is in
    # force, unless FORCE is 1. Every path that types a brief calls this
    # before its first key, so the day's gate, its count and its reset live in
    # one place and a new send path cannot forget them (#391). `start` was the
    # only caller in #388, which left the delegated forms (`start --slot`,
    # `start --reuse`), `pool assign`, `reuse`, `resume` and `send` typing
    # into the same detector. COMMAND names the refusal so the message says
    # which command stopped.
    local command=${1:-spawn-freebuff-agent} force=${2:-0}
    [ "$force" = 0 ] || return 0
    strike_read || return 0
    die "$command: a vendor strike is in force for this account: strike=$STRIKE_COUNT today reset=${STRIKE_RESET:--} recorded=${STRIKE_AT:--}. Freebuff refused the last send as scripted or automated use, so nothing was typed and the session was left alone; the sentence that earned it is in $ROOT/$STRIKE_FILE. Wait for the reset, change what the next brief looks like, or pass --force to send anyway."
}

supd_owner() {
    # supd_owner -> the pid of a live supd daemon for this root, empty when no
    # daemon owns the machine. The daemon records `pid=` in `.supd.pid` and the
    # kernel answers whether that process still exists; a missing, unreadable
    # or stale file means no owner, so a machine that never ran supd behaves as
    # it always did. A read, so it writes nothing and needs no socket (#585).
    local file="$ROOT/$SUPD_PID_FILE" pid
    [ -f "$file" ] || return 0
    pid=$(result_key "$file" pid)
    is_num "$pid" || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    printf '%s' "$pid"
}

supd_gate() {
    # supd_gate COMMAND -> refuse a machine mutation while a supd daemon owns
    # the sessions. The daemon is the singleton owner (ADR 0004, #552): a pane
    # the CLI creates here is invisible to it, and a session the CLI kills
    # leaves the store saying started, so the bypass is refused before any
    # worktree, key or kill. Routing these verbs through the daemon is #571;
    # this is the half that stops the race (#585). send is not gated: steering
    # a live pane is not a mutation, and the daemon does not own the keys.
    local command=${1:-} pid what
    pid=$(supd_owner)
    [ -n "$pid" ] || return 0
    case "$command" in
        stop) what='Nothing was stopped.' ;;
        *) what='Nothing was created.' ;;
    esac
    die "$command: a supd daemon owns this machine (pid=$pid); mutate through it (supd $command NAME), or stop the daemon (kill $pid) and use the CLI. $what"
}

launch_gap_default() {
    # launch_gap_default -> the gap a caller enforces when it was given no
    # --launch-gap: LAUNCH_GAP, or FREEBUFF_LAUNCH_GAP when that is a number.
    # The suites export it as 0, because an area drives a dozen launches in a
    # row and the wave's spacing is the operator's problem, not the test's
    # (#401).
    if is_num "${FREEBUFF_LAUNCH_GAP:-}"; then
        printf '%s' "$FREEBUFF_LAUNCH_GAP"
    else
        printf '%s' "$LAUNCH_GAP"
    fi
}

launch_gap_read() {
    # launch_gap_read GAP -> 0 while the last proven launch is younger than GAP
    # seconds, with LAUNCH_GAP_WANT/AGE/SECS/AT/NEXT/NAME set, 1 otherwise. The
    # record is the account's wave clock, not the worktree's, so any process
    # launching in this repository reads the same one. Three things stand the
    # gap down: a GAP of 0 (the operator turned the spacing off), a strike in
    # force (the strike gate already refuses the day, and the launch after its
    # reset must never be penalised twice), and a record from another UTC day
    # (the daily reset the vendor names is the boundary). A read never writes
    # (#232).
    local gap=${1-} file="$ROOT/$LAUNCH_FILE" epoch at day now age
    LAUNCH_GAP_WANT=''
    LAUNCH_GAP_AGE=''
    LAUNCH_GAP_SECS=''
    LAUNCH_GAP_AT=''
    LAUNCH_GAP_NEXT=''
    LAUNCH_GAP_NAME=''
    is_num "$gap" || gap=$(launch_gap_default)
    [ "$gap" -gt 0 ] || return 1
    [ -f "$file" ] || return 1
    epoch=$(result_key "$file" epoch)
    is_num "$epoch" || return 1
    now=$(date +%s 2>/dev/null || printf '0')
    is_num "$now" || return 1
    age=$((now - epoch))
    [ "$age" -ge 0 ] || return 1
    if strike_read; then
        return 1
    fi
    at=$(result_key "$file" at)
    day=$(date -u '+%Y-%m-%d' 2>/dev/null || true)
    if [ -n "$at" ] && [ -n "$day" ] && [ "${at%%T*}" != "$day" ]; then
        return 1
    fi
    [ "$age" -lt "$gap" ] || return 1
    LAUNCH_GAP_WANT=$gap
    LAUNCH_GAP_AGE=$age
    LAUNCH_GAP_SECS=$((gap - age))
    LAUNCH_GAP_AT=${at:--}
    LAUNCH_GAP_NEXT=$(hour_iso "$((epoch + gap))" 2>/dev/null || true)
    [ -n "$LAUNCH_GAP_NEXT" ] || LAUNCH_GAP_NEXT='-'
    LAUNCH_GAP_NAME=$(result_key "$file" name)
    return 0
}

launch_gap_line() {
    # launch_gap_line -> the one line a reader prints while the wave's spacing
    # stands, from what the last launch_gap_read set. start's refusal, the
    # `sessions` summary and the launches that refuse print the same words.
    printf 'launch=no reason=launch-gap age=%ss gap=%ss next=%s' \
        "$LAUNCH_GAP_AGE" "$LAUNCH_GAP_WANT" "$LAUNCH_GAP_NEXT"
}

launch_gap_note() {
    # launch_gap_note [GAP] -> print launch_gap_line when the spacing stands and
    # 1 when it does not, so `sessions` can say why the next launch will wait
    # without failing its own read.
    launch_gap_read "${1-}" || return 1
    printf '%s\n' "$(launch_gap_line)"
    return 0
}

launch_gate() {
    # launch_gate COMMAND GAP FORCE -> refuse a launch that would land inside
    # the wave's spacing, before tmux and before a key, unless FORCE is 1. The
    # vendor answers a burst with a strike, so the gap is checked in the one
    # place every send path calls instead of being left to the supervisor's
    # patience (#401). A launch that passes does not record itself: the proven
    # send does, so a refused, unproven or --no-start launch never moves the
    # clock.
    local command=${1:-spawn-freebuff-agent} gap=${2:-} force=${3:-0}
    is_num "$gap" || gap=$(launch_gap_default)
    [ "$force" = 0 ] || return 0
    launch_gap_read "$gap" || return 0
    printf '%s\n' "$(launch_gap_line)"
    die "$command: the last proven launch was ${LAUNCH_GAP_AGE}s ago (${LAUNCH_GAP_NAME:--}) and launches are spaced ${gap}s apart (--launch-gap), as a precaution against a wave's launches reading as one script to the vendor's automated-use detector -- no threshold was measured (#533). Nothing was typed and nothing was created; wait until $LAUNCH_GAP_NEXT, pass --launch-gap 0, or pass --force. A follow-up to a live session is not spaced: send NAME TEXT steers a running agent. A session that is on a refusal cannot be steered at all; stop NAME, then resume NAME in the worktree it left once this spacing has passed (#501)."
}

launch_record() {
    # launch_record WORKTREE NAME -> write the proven launch's time to the root
    # ledger, so the next launch from any process reads it (#401). Only the
    # proven send calls this: a launch that was refused, timed out before the
    # brief or ran --no-start leaves the clock where it was. The write is
    # best-effort, so a read-only root never fails a launch that already
    # succeeded.
    local wt=${1-} name=${2-} now at
    now=$(date +%s 2>/dev/null || printf '0')
    is_num "$now" || return 1
    at=$(hour_iso "$now" 2>/dev/null || true)
    printf 'at=%s\nepoch=%s\nname=%s\n' "${at:--}" "$now" "$name" \
        >"$ROOT/$LAUNCH_FILE" 2>/dev/null || return 0
    if [ -n "$wt" ] && [ -d "$wt" ]; then
        printf 'launch=proven at=%s name=%s\n' "${at:--}" "$name" \
            >>"$wt/.supervisor.log" 2>/dev/null || true
    fi
    return 0
}

refusal_is_hours() {
    # refusal_is_hours SENTENCE -> 0 for the hours overlay, which is a refusal
    # with its own next step instead of the concurrent-session one. It is the
    # `hours` row of the refusal table, so the overlay's sentence is spelled
    # there and not again here (#482).
    [ "$(refusal_kind_in "${1-}" || true)" = hours ]
}

refusal_is_slots() {
    # refusal_is_slots SENTENCE -> 0 for the concurrent-session overlay, a
    # retryable refusal: the account's slots are full, not the brief's text.
    # Such a refusal must never poison the brief ledger (issue #556): the
    # same brief is allowed again once a slot frees. It matches the vendor's
    # concurrency sentence, which is the `concurrent` row of the refusal
    # table (#482).
    printf '%s\n' "${1-}" | grep -qiE "$REFUSAL_OVERLAY_RE"
}


hours_quota() {
    # hours_quota PANE -> the `N/M` usage the hours panel draws when it shows
    # one, empty otherwise. Only a fraction on a line that mentions hours
    # counts: the model line already carries a date-like `10/17`.
    printf '%s\n' "${1-}" | grep -i 'hour' |
        grep -oE '[0-9]+(\.[0-9]+)?/[0-9]+' | tail -n 1 || true
}

hours_panel() {
    # hours_panel PANE -> the `N/M` from the welcome panel's
    # `N/M hours remaining` line, empty otherwise. The phrase is required, so
    # a fraction in a sentence about hours is not read as the budget.
    printf '%s\n' "${1-}" |
        grep -iE '[0-9]+(\.[0-9]+)?/[0-9]+[[:space:]]+hours?[[:space:]]+remaining' |
        grep -oE '[0-9]+(\.[0-9]+)?/[0-9]+' | tail -n 1 || true
}

hours_footer() {
    # hours_footer PANE -> the `N/M` the footer draws next to the model, such
    # as `DeepSeek V4.1 Flash 10/17 • high`; empty otherwise. The fraction has
    # to sit next to the `•` separator, so the date-like fraction elsewhere in
    # the footer's chat title is not read as a budget.
    printf '%s\n' "${1-}" |
        grep -E '[0-9]+(\.[0-9]+)?/[0-9]+[[:space:]]+•' |
        grep -oE '[0-9]+(\.[0-9]+)?/[0-9]+' | tail -n 1 || true
}

hours_source() {
    # hours_source PANE -> `panel` when the reading sits in the hours overlay,
    # `footer` when the TUI drew the usage in its resting chrome instead.
    if printf '%s\n' "${1-}" | grep -qiE "$HOURS_OVERLAY_RE"; then
        printf 'panel'
    else
        printf 'footer'
    fi
}

hours_age_label_into() {
    # hours_age_label_into VAR SECONDS -> VAR gets the label hours_age_label
    # returns, without the subshell that call costs. The cell below embeds it
    # and every row of a large tree asks for one, so the nested `$(...)` was a
    # second fork a card (#463).
    local __dest=${1:?} secs=${2:-0}
    if [ "$secs" -lt 60 ]; then
        printf -v "$__dest" '%ss' "$secs"
    elif [ "$secs" -lt 3600 ]; then
        printf -v "$__dest" '%sm' "$((secs / 60))"
    elif [ "$secs" -lt 86400 ]; then
        printf -v "$__dest" '%sh' "$((secs / 3600))"
    else
        printf -v "$__dest" '%sd' "$((secs / 86400))"
    fi
}

hours_age_label() {
    # hours_age_label SECONDS -> a compact age for a cached reading: 47s, 47m,
    # 3h, 2d. A cached number is only ever shown with this beside it.
    local out
    hours_age_label_into out "${1-}"
    printf '%s' "$out"
}

account_credentials_file() {
    # account_credentials_file -> the client's credentials.json under its
    # config root, the same root the turn log is read from.
    printf '%s/credentials.json' "$(freebuff_config_dir)"
}

account_token() {
    # account_token FILE -> the `default.authToken` the account API accepts,
    # empty when the file is absent, unreadable or carries no token. The file
    # is read once and the text after the `default` key is kept, so another
    # account's token is never used; a file without that key still answers
    # with its only authToken. No jq and no JSON parser: one sed pass.
    local file=${1-} text token
    [ -f "$file" ] && [ -r "$file" ] || return 0
    text=$(sed -e ':a' -e 'N' -e '$!ba' -- "$file" 2>/dev/null || true)
    token=$(printf '%s\n' "$text" |
        sed -e 's/.*"default"[[:space:]]*:[[:space:]]*{//' |
        sed -n 's/.*"authToken"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
        head -n 1)
    case "$token" in
        ''|*[[:space:]]*) return 0 ;;
    esac
    printf '%s' "$token"
}

account_hours_div() {
    # account_hours_div N -> N/5, the unit the TUI draws (105 -> 21, 25 -> 5).
    # A figure that does not divide evenly keeps one decimal rather than being
    # rounded to a number the account does not have.
    awk -v n="${1:-0}" 'BEGIN {
        v = n / 5
        if (v == int(v)) printf "%d", v
        else printf "%.1f", v
    }'
}

account_price_slug() {
    # account_price_slug TEXT -> the words of a model name in lower case, one
    # space between them, so a picker name and a prices key can be compared:
    # `DeepSeek V4.1 Flash` and `fbc/deepseek-v4-flash` both reduce to words.
    printf '%s' "${1-}" | tr '[:upper:]' '[:lower:]' |
        sed -E 's/[^a-z0-9]+/ /g; s/^ +//; s/ +$//'
}

account_slug_same() {
    # account_slug_same KEY MODEL -> 0 when the two name the same model: the
    # non-numeric words on each side are the same set. Version digits are not
    # compared, because the picker draws `V4.1` where the account key says
    # `v4`; a word only one side has (`Fast`, `Slow`, `free`) is a different
    # model and must never match.
    awk -v a="$(account_price_slug "${1-}")" \
        -v b="$(account_price_slug "${2-}")" '
        function words(s, w,   n, i, t) {
            n = split(s, t, " ")
            for (i = 1; i <= n; i++) if (t[i] !~ /^[0-9]+$/) w[t[i]] = 1
        }
        BEGIN {
            if (a == "" || b == "") exit 1
            words(a, x); words(b, y)
            for (k in x) if (!(k in y)) exit 1
            for (k in y) if (!(k in x)) exit 1
            exit 0
        }'
}

account_price() {
    # account_price MODEL -> 0 with ACCOUNT_PRICE set to the units an hour on
    # MODEL costs, 1 with it empty when the prices map names no model for it,
    # or names two. One match is the account's own answer; two is a guess
    # about which price the launch would be billed at, so the picker's own
    # line is left to speak instead (#133).
    local key cost matches=0
    ACCOUNT_PRICE=''
    [ -n "$ACCOUNT_PRICES" ] || return 1
    while IFS='=' read -r key cost; do
        [ -n "$key" ] || continue
        is_num "$cost" || continue
        account_slug_same "${key##*/}" "${1-}" || continue
        matches=$((matches + 1))
        ACCOUNT_PRICE=$cost
    done <<<"$ACCOUNT_PRICES"
    if [ "$matches" -ne 1 ]; then
        ACCOUNT_PRICE=''
        return 1
    fi
    return 0
}

account_read() {
    # account_read -> 0 when the account's own usage was read from
    # ACCOUNT_URL, 1 with ACCOUNT_STATE naming why not. A 401 is its own
    # state, `unauthorized`: an expired token is a fixable thing and must not
    # read as an unknown figure or as a network failure. Everything else is
    # named and left to the caller, which falls back to the pane. The figures
    # are the daily remaining and limit divided by five, the unit the TUI
    # prints, plus the daily reset. The account answers with the whole
    # account on one line, many keys after the daily object carrying a
    # `limit` of their own, so the body is cut down to `"daily":{...}`
    # before a figure is read and a pair with `remaining` over `limit` is
    # `novalue` rather than a reading.
    local file token body rc=0 code flat daily prices
    ACCOUNT_STATE=''
    ACCOUNT_REMAINING=''
    ACCOUNT_LIMIT=''
    ACCOUNT_RESET=''
    ACCOUNT_HOURS=''
    ACCOUNT_PRICES=''
    ACCOUNT_PRICE=''
    ACCOUNT_SESSION_START=''
    ACCOUNT_SESSION_END=''
    file=$(account_credentials_file)
    token=$(account_token "$file")
    if [ -z "$token" ]; then
        ACCOUNT_STATE=unconfigured
        return 1
    fi
    if ! command -v curl >/dev/null 2>&1; then
        ACCOUNT_STATE=nocurl
        return 1
    fi
    # -f makes an HTTP error a non-zero exit, and -w still prints its code, so
    # one request both reads the body and tells 401 from a transport failure.
    if body=$(curl -fsS -m "$ACCOUNT_TIMEOUT" -w '\n%{http_code}' \
        -H "Authorization: Bearer $token" "$ACCOUNT_URL" 2>/dev/null); then
        rc=0
    else
        rc=$?
    fi
    code=$(printf '%s\n' "$body" | tail -n 1)
    body=$(printf '%s\n' "$body" | sed '$d')
    if [ "$rc" -ne 0 ]; then
        case "$code" in
            401) ACCOUNT_STATE=unauthorized ;;
            *) ACCOUNT_STATE=request ;;
        esac
        return 1
    fi
    # The daily object is not always first and the line continues after it
    # with `prices`, wallets and per-model limits: flatten the body and keep
    # only the first `"daily":{...}`, so a later `remaining` (1056 in the
    # live answer) or a per-model `limit` cannot be read as the budget. No
    # daily object means no budget to read.
    flat=$(printf '%s' "$body" | tr -d '\n')
    daily=$(printf '%s\n' "$flat" |
        grep -o '"daily"[[:space:]]*:[[:space:]]*{[^}]*}' | head -n 1 || true)
    ACCOUNT_REMAINING=$(printf '%s\n' "$daily" |
        grep -o '"remaining"[[:space:]]*:[[:space:]]*[0-9][0-9]*' |
        head -n 1 | sed 's/.*:[[:space:]]*//')
    ACCOUNT_LIMIT=$(printf '%s\n' "$daily" |
        grep -o '"limit"[[:space:]]*:[[:space:]]*[0-9][0-9]*' |
        head -n 1 | sed 's/.*:[[:space:]]*//')
    ACCOUNT_RESET=$(printf '%s\n' "$daily" |
        grep -o '"resetAt"[[:space:]]*:[[:space:]]*"[^"]*"' |
        head -n 1 | sed 's/^.*:[[:space:]]*"//; s/"$//')
    # The API spells the reset with milliseconds; the tool prints whole seconds.
    ACCOUNT_RESET=$(printf '%s' "$ACCOUNT_RESET" | sed 's/\.[0-9]*Z$/Z/')
    # A remaining larger than the limit it came from is a mismatched pair,
    # not a reading: it must never reach the display or the start gate.
    if ! is_num "$ACCOUNT_REMAINING" || ! is_num "$ACCOUNT_LIMIT" ||
        [ "$ACCOUNT_REMAINING" -gt "$ACCOUNT_LIMIT" ]; then
        ACCOUNT_STATE=novalue
        ACCOUNT_REMAINING=''
        ACCOUNT_LIMIT=''
        ACCOUNT_RESET=''
        return 1
    fi
    ACCOUNT_HOURS="$(account_hours_div "$ACCOUNT_REMAINING")/$(account_hours_div "$ACCOUNT_LIMIT")"
    # The same answer carries the rate table (#133): one `key:units` pair per
    # model, and units/5 is what an hour on it costs. The values are numbers,
    # so the first `}` closes the map; a body that nests objects in there
    # yields no pair, which leaves the picker's own price line to speak.
    prices=$(printf '%s\n' "$flat" |
        grep -o '"prices"[[:space:]]*:[[:space:]]*{[^}]*}' | head -n 1 || true)
    if [ -n "$prices" ]; then
        ACCOUNT_PRICES=$(printf '%s\n' "$prices" |
            grep -o '"[^"]*"[[:space:]]*:[[:space:]]*[0-9][0-9]*' |
            sed -E 's/^"([^"]*)"[[:space:]]*:[[:space:]]*([0-9]+)$/\1=\2/' || true)
    fi
    # The same answer can carry the live session's paid-hour row, in the CLI's
    # own field names. It is optional: an answer without one still gives the
    # daily figures. The row is the first flat object carrying `admittedAt`, so
    # a later `expiresAt` in another object is never paired with it (the same
    # trap #153 fixed for `remaining`/`limit`). Milliseconds are dropped: the
    # tool reports whole seconds.
    local row
    row=$(printf '%s\n' "$flat" |
        grep -o '{[^{}]*"admittedAt"[^{}]*}' | head -n 1 || true)
    if [ -n "$row" ]; then
        ACCOUNT_SESSION_START=$(printf '%s\n' "$row" |
            grep -o '"admittedAt"[[:space:]]*:[[:space:]]*"[^"]*"' |
            head -n 1 | sed 's/^.*:[[:space:]]*"//; s/"$//')
        ACCOUNT_SESSION_END=$(printf '%s\n' "$row" |
            grep -o '"expiresAt"[[:space:]]*:[[:space:]]*"[^"]*"' |
            head -n 1 | sed 's/^.*:[[:space:]]*"//; s/"$//')
        ACCOUNT_SESSION_START=$(printf '%s' "$ACCOUNT_SESSION_START" |
            sed 's/\.[0-9]*Z$/Z/')
        ACCOUNT_SESSION_END=$(printf '%s' "$ACCOUNT_SESSION_END" |
            sed 's/\.[0-9]*Z$/Z/')
        if [ -z "$ACCOUNT_SESSION_START" ] || [ -z "$ACCOUNT_SESSION_END" ]; then
            ACCOUNT_SESSION_START=''
            ACCOUNT_SESSION_END=''
        fi
    fi
    return 0
}

hours_over_budget() {
    # hours_over_budget COST REMAINING -> 0 when COST is more than REMAINING.
    # Both are hours and either can carry one decimal (a figure that does not
    # divide by five keeps it), so the comparison is arithmetic.
    awk -v c="${1:-0}" -v r="${2:-0}" 'BEGIN { exit !(c > r) }'
}

hours_remaining() {
    # hours_remaining PANE -> 0 with REMAINING_HOURS, REMAINING_SHOWN and
    # REMAINING_SOURCE set, 1 with REMAINING_STATE naming why there is no
    # figure. The account's daily remaining is the reading (#124); an absent
    # token, an absent curl or a server that does not answer falls back to
    # the pane's own usage, which the picker draws as `N/M hours remaining`
    # above its list (#133). A stale ledger is not a budget to refuse a
    # launch on, so it is not consulted here.
    local pane=${1-} fraction
    REMAINING_HOURS=''
    REMAINING_SHOWN=''
    REMAINING_SOURCE=''
    REMAINING_STATE=''
    if account_read; then
        REMAINING_HOURS=$(account_hours_div "$ACCOUNT_REMAINING")
        REMAINING_SHOWN=$ACCOUNT_HOURS
        REMAINING_SOURCE=account
        return 0
    fi
    REMAINING_STATE=$ACCOUNT_STATE
    fraction=$(hours_panel "$pane")
    [ -n "$fraction" ] || fraction=$(hours_footer "$pane")
    if [ -z "$fraction" ]; then
        [ -n "$REMAINING_STATE" ] || REMAINING_STATE=nopane
        return 1
    fi
    REMAINING_HOURS=${fraction%%/*}
    REMAINING_SHOWN=$fraction
    REMAINING_SOURCE=pane
    return 0
}

account_model_values() {
    # account_model_values TEXT ID -> one `s:`, `n:` or `o:` line per value
    # TEXT keys as ID: the string, the number and the flat object after it.
    # awk's index() is a literal search, so a `/` or `.` in a model id is not
    # a pattern, and only an id-keyed value is understood; anything else is
    # absent, never guessed.
    local text=${1-} id=${2-}
    printf '%s' "$text" | awk -v id="$id" '
        {
            s = $0
            key = "\"" id "\""
            from = 1
            while ((i = index(substr(s, from), key)) > 0) {
                i = from + i - 1
                rest = substr(s, i + length(key))
                from = i + length(key)
                sub(/^[[:space:]]*:[[:space:]]*/, "", rest)
                c = substr(rest, 1, 1)
                if (c == "\"") {
                    rest = substr(rest, 2)
                    j = index(rest, "\"")
                    if (j > 0) print "s:" substr(rest, 1, j - 1)
                } else if (c == "{") {
                    rest = substr(rest, 2)
                    j = index(rest, "}")
                    if (j > 0) print "o:" substr(rest, 1, j - 1)
                } else {
                    n = ""
                    for (k = 1; k <= length(rest); k++) {
                        ch = substr(rest, k, 1)
                        if (ch ~ /[0-9.+-]/) n = n ch
                        else break
                    }
                    if (n != "") print "n:" n
                }
            }
        }'
}

account_pool_body() {
    # account_pool_body TEXT ID -> the pool row for ID, from its `model` field
    # to the next `model`, or 1 when the body has no pool for it. The live
    # row nests `entitlementBreakdown` before `limit` (checked 2026-11-28), so
    # the flat-object reader in account_model_values truncates it before the
    # cap; this keeps the whole row so limit/recentCount/resetAt are readable.
    local text=${1-} id=${2-}
    [ -n "$id" ] || return 1
    printf '%s' "$text" | awk -v id="$id" '
        {
            s = $0
            from = 1
            while ((i = index(substr(s, from), "\"model\":\"")) > 0) {
                i = from + i - 1
                rest = substr(s, i + 9)
                q = index(rest, "\"")
                if (q == 0) break
                mid = substr(rest, 1, q - 1)
                body = substr(rest, q + 1)
                n = index(body, "\"model\":\"")
                if (n > 0) body = substr(body, 1, n - 1)
                if (mid == id) { print body; exit 0 }
                from = i + 9
            }
            exit 1
        }'
}

account_price_hours() {
    # account_price_hours PRICE -> the hours an hour on the model costs, in
    # the picker's vocabulary: `free` at zero and `2x` for ten Freebucks. The
    # account prices a session in Freebucks and the daily pool runs five to
    # the hour, the same /5 account_read divides by.
    local price=${1:-0} value
    value=$(awk -v n="$price" 'BEGIN {
        v = n / 5
        if (v == int(v)) printf "%d", v
        else printf "%.1f", v
    }')
    if [ "$value" = 0 ]; then
        printf 'free'
    else
        printf '%sx' "$value"
    fi
}

account_daily_json() {
    # account_daily_json RECENT LIMIT RESET -> the `daily` member models
    # --json emits for one account row: null when the account gave no pool,
    # otherwise its used count, cap and refill.
    local recent=${1-} limit=${2-} reset=${3-}
    if ! is_num "$limit"; then
        printf 'null'
        return 0
    fi
    printf '{"recent_count": %s, "limit": %s, "reset_at": %s}' \
        "$(json_nullable_num "$recent")" "$limit" "$(json_nullable_str "$reset")"
}

account_models() {
    # account_models -> 0 when the account's catalog was read from ACCOUNT_URL,
    # 1 with ACCOUNT_STATE naming why not (#135). ACCOUNT_MODELS carries one
    # `name<TAB>hours<TAB>price<TAB>recent<TAB>limit<TAB>reset` line per model
    # in catalog order, with `-` for a field the account did not give. It is
    # the one GET account_read already makes, with the same token and
    # timeout: `freebucks.prices` prices a model id in Freebucks and
    # `rateLimitsByModel` gives its daily pool. A `catalog` (id -> display
    # name) is used when the body carries one, but the live answer does not
    # (checked 2026-11-28), so there the ids of those two maps are the
    # catalog and the id is the name. A price wins over a pool, so a free model with a
    # pool stays `free`; no price and a pool is the per-day cap the picker
    # calls `daily`; neither is a row that needs a plan, `paid`. The tool
    # ships no JSON parser, so the body is flattened and read with grep, sed
    # and awk string searches, like account_read: a shape it does not know is
    # `novalue` and the pane still answers.
    local file token body rc=0 code flat catalog prices pairs id name price slice
    local recent limit reset hours line
    ACCOUNT_STATE=''
    ACCOUNT_MODELS=''
    ACCOUNT_BODY=''
    file=$(account_credentials_file)
    token=$(account_token "$file")
    if [ -z "$token" ]; then
        ACCOUNT_STATE=unconfigured
        return 1
    fi
    if ! command -v curl >/dev/null 2>&1; then
        ACCOUNT_STATE=nocurl
        return 1
    fi
    if body=$(curl -fsS -m "$ACCOUNT_TIMEOUT" -w '\n%{http_code}' \
        -H "Authorization: Bearer $token" "$ACCOUNT_URL" 2>/dev/null); then
        rc=0
    else
        rc=$?
    fi
    code=$(printf '%s\n' "$body" | tail -n 1)
    body=$(printf '%s\n' "$body" | sed '$d')
    if [ "$rc" -ne 0 ]; then
        case "$code" in
            401) ACCOUNT_STATE=unauthorized ;;
            *) ACCOUNT_STATE=request ;;
        esac
        return 1
    fi
    # The body is kept for a caller that has to report it (#485): the probe
    # files what the account said, not only the word it read out of it.
    ACCOUNT_BODY=$body
    flat=$(printf '%s' "$body" | tr -d '\r\n')
    catalog=$(printf '%s\n' "$flat" |
        grep -o '"catalog"[[:space:]]*:[[:space:]]*{[^{}]*}' | head -n 1 || true)
    prices=$(printf '%s\n' "$flat" |
        grep -o '"prices"[[:space:]]*:[[:space:]]*{[^{}]*}' | head -n 1 || true)
    pairs=$(printf '%s\n' "$catalog" |
        grep -oE '"[^"]*"[[:space:]]*:[[:space:]]*"[^"]*"' |
        sed -E 's/^"([^"]*)"[[:space:]]*:[[:space:]]*"(.*)"$/\1\t\2/' || true)
    # The live answer reports no `catalog` at all (checked 2026-11-28): its
    # model data is the two id-keyed maps, so there the id is the name. The
    # keys of `freebucks.prices` and the `model` of every `rateLimitsByModel`
    # row, in body order and deduped, are the catalog the account gave; a
    # display name is simply not in this answer.
    if [ -z "$pairs" ]; then
        pairs=$(
            {
                printf '%s\n' "$prices" |
                    grep -oE '"[^"]*"[[:space:]]*:[[:space:]]*[0-9]+' |
                    sed -E 's/^"([^"]*)"[[:space:]]*:[[:space:]]*[0-9]+$/\1/' || true
                printf '%s\n' "$flat" |
                    grep -oE '"model"[[:space:]]*:[[:space:]]*"[^"]*"' |
                    sed -E 's/^"model"[[:space:]]*:[[:space:]]*"(.*)"$/\1/' || true
            } | awk 'NF && !seen[$0]++ { printf "%s\t%s\n", $0, $0 }'
        )
    fi
    if [ -z "$pairs" ]; then
        ACCOUNT_STATE=novalue
        return 1
    fi
    while IFS=$'\t' read -r id name; do
        [ -n "$id" ] || continue
        [ -n "$name" ] || name=$id
        price=$(account_model_values "$prices" "$id" |
            sed -n 's/^n://p' | head -n 1 || true)
        # The pool row is the object whose `model` is this id; it is not read
        # with account_model_values because its nested entitlementBreakdown
        # truncates the flat object before `limit`. A body whose pool rows
        # carry no `model` field still has the id as the key, so the flat
        # object is the fallback.
        slice=$(account_pool_body "$flat" "$id" || true)
        if [ -z "$slice" ]; then
            slice=$(account_model_values "$flat" "$id" |
                sed -n 's/^o://p' | head -n 1 || true)
        fi
        recent=$(printf '%s\n' "$slice" |
            grep -o '"recentCount"[[:space:]]*:[[:space:]]*[0-9][0-9]*' |
            head -n 1 | sed 's/^.*:[[:space:]]*//' || true)
        limit=$(printf '%s\n' "$slice" |
            grep -o '"limit"[[:space:]]*:[[:space:]]*[0-9][0-9]*' |
            head -n 1 | sed 's/^.*:[[:space:]]*//' || true)
        reset=$(printf '%s\n' "$slice" |
            grep -o '"resetAt"[[:space:]]*:[[:space:]]*"[^"]*"' |
            head -n 1 | sed 's/^.*:[[:space:]]*"//; s/"$//' || true)
        reset=$(printf '%s' "$reset" | sed 's/\.[0-9]*Z$/Z/')
        if [ -n "$price" ]; then
            hours=$(account_price_hours "$price")
        elif is_num "$limit"; then
            hours=daily
        else
            hours=paid
        fi
        line="$name"$'\t'"$hours"$'\t'"${price:--}"$'\t'"${recent:--}"$'\t'"${limit:--}"$'\t'"${reset:--}"
        if [ -n "$ACCOUNT_MODELS" ]; then
            ACCOUNT_MODELS="$ACCOUNT_MODELS"$'\n'"$line"
        else
            ACCOUNT_MODELS=$line
        fi
    done <<<"$pairs"
    if [ -z "$ACCOUNT_MODELS" ]; then
        ACCOUNT_STATE=novalue
        return 1
    fi
    return 0
}

hours_read() {
    # hours_read SESSION PANE -> 0 when there is an hours reading to show, 1
    # when neither the pane nor the ledger has one. A fraction in the pane is
    # the reading and HOURS_FRESH=1 marks it as current, so the caller does
    # not have to print an age for it. A read never writes (#232): `sessions`
    # and `status` inspect every live row, and an inventory that mutated disk
    # once per row was both a write on a read-only filesystem and a cost the
    # table did not need. hours_note is the one writer, and only the launch
    # path calls it. Otherwise
    # the ledger's last line is used with its age, which is what keeps a
    # stale value from being read as current. HOURS_VALUE/AGE/SOURCE carry
    # the result; AGE is 0 for a live read and empty when nothing was found.
    local session=${1-} pane=${2-} line ts
    HOURS_VALUE=''
    HOURS_AGE=''
    HOURS_SOURCE=''
    HOURS_FRESH=0
    HOURS_STALE=0
    HOURS_VALUE=$(hours_quota "$pane")
    if [ -n "$HOURS_VALUE" ]; then
        HOURS_SOURCE=$(hours_source "$pane")
        HOURS_AGE=0
        HOURS_FRESH=1
        return 0
    fi
    line=$(grep '^ts=[0-9][0-9]* hours=[^ ]* source=[^ ]*' \
        "$ROOT/$HOURS_LEDGER" 2>/dev/null | tail -n 1 || true)
    [ -n "$line" ] || return 1
    ts=$(printf '%s\n' "$line" | sed -n 's/^ts=\([0-9][0-9]*\) .*/\1/p')
    HOURS_VALUE=$(printf '%s\n' "$line" |
        sed -n 's/^ts=[0-9][0-9]* hours=\([^ ]*\) .*/\1/p')
    HOURS_SOURCE=$(printf '%s\n' "$line" |
        sed -n 's/^ts=[0-9][0-9]* hours=[^ ]* source=\([^ ]*\) .*/\1/p')
    if [ -z "$ts" ] || [ -z "$HOURS_VALUE" ]; then
        HOURS_VALUE=''
        HOURS_SOURCE=''
        return 1
    fi
    HOURS_AGE=$(($(date +%s) - ts))
    [ "$HOURS_AGE" -ge 0 ] || HOURS_AGE=0
    # The window can refill while nothing is launched, so an old reading is
    # named stale rather than printed as the budget there is (#384).
    if [ "$HOURS_AGE" -ge "$HOURS_STALE_AFTER" ]; then
        HOURS_STALE=1
    fi
    return 0
}

hours_read_cell_into() {
    # hours_read_cell_into VAR -> VAR gets the one-line reading hours_read_cell
    # prints, without the subshell. `sessions` fills this cell for every row it
    # prints, and a `--json-lines --phases 1` read does it for a page it may
    # never print, so the `$(...)` was one of the two forks a card a
    # progressive render cost on a real tree (#463).
    local __dest=${1:?} label
    printf -v "$__dest" '%s' ''
    [ -n "${HOURS_VALUE:-}" ] || return 0
    if [ "${HOURS_FRESH:-0}" = 1 ]; then
        printf -v "$__dest" '%s' "$HOURS_VALUE"
        return 0
    fi
    hours_age_label_into label "${HOURS_AGE:-0}"
    if [ -n "${HOURS_SOURCE:-}" ]; then
        printf -v "$__dest" '%s age=%s source=%s' \
            "$HOURS_VALUE" "$label" "$HOURS_SOURCE"
    else
        printf -v "$__dest" '%s age=%s' "$HOURS_VALUE" "$label"
    fi
}

hours_read_cell() {
    # hours_read_cell -> the one-line reading a caller prints, from what the
    # last hours_read set. A figure the pane drew this run stands alone, while
    # a ledger line carries its age and the source it was drawn from: one
    # pane's own drawing of a refused launch is not the account's daily pool,
    # and a bare `0/21 age=1d` reads as one (#393). Empty when hours_read found
    # nothing.
    local out
    hours_read_cell_into out
    printf '%s' "$out"
}

hours_note() {
    # hours_note SESSION PANE -> 0 when the pane's own fraction was appended
    # to the ledger, 1 when the pane draws none. The launch path is the one
    # writer: an observation made while a session is being started is worth
    # keeping for the rows a later inventory cannot read a pane for. A pane
    # that draws no fraction records nothing, and the ledger's last line is
    # never rewritten here. The append is best-effort: a read-only root makes
    # it fail, which must not fail the launch (#232).
    local session=${1-} pane=${2-} ts
    hours_read "$session" "$pane" || return 1
    [ "$HOURS_FRESH" = 1 ] || return 1
    ts=$(date +%s)
    printf 'ts=%s hours=%s source=%s session=%s\n' \
        "$ts" "$HOURS_VALUE" "$HOURS_SOURCE" "$session" \
        >>"$ROOT/$HOURS_LEDGER" 2>/dev/null || true
    return 0
}

hours_note_account() {
    # hours_note_account HOURS -> 0 when the account's reading is in the ledger.
    # hours_note records what a launch reads from a pane; a machine that only
    # asks the account kept a pre-refill figure in the ledger every other reader
    # shares (#384). The account's answer is an observation like any other, so
    # it is kept too, at most one line per HOURS_ACCOUNT_NOTE_EVERY seconds, so
    # a polling caller cannot grow the file without bound. Best-effort: a
    # read-only root must not fail the read.
    local value=${1-} last ts now
    case "$value" in ''|unknown) return 1 ;; esac
    now=$(date +%s)
    last=$(grep '^ts=[0-9][0-9]* hours=' "$ROOT/$HOURS_LEDGER" 2>/dev/null |
        tail -n 1 || true)
    ts=$(printf '%s\n' "$last" | sed -n 's/^ts=\([0-9][0-9]*\) .*/\1/p')
    if is_num "$ts" && [ "$ts" -le "$now" ] &&
        [ $((now - ts)) -lt "$HOURS_ACCOUNT_NOTE_EVERY" ]; then
        return 0
    fi
    printf 'ts=%s hours=%s source=account session=-\n' "$now" "$value" \
        >>"$ROOT/$HOURS_LEDGER" 2>/dev/null || true
    return 0
}

hour_iso() {
    # hour_iso EPOCH -> the UTC second-precision stamp the JSON contract uses
    # (`2026-11-27T10:00:00Z`). GNU date first, then BSD date, then awk's
    # strftime: the tool may run under a date with only one of them, and a
    # record is still better than none.
    local epoch=${1-} out=''
    is_num "$epoch" || return 1
    out=$(date -u -d "@$epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    if [ -z "$out" ]; then
        out=$(date -u -r "$epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    fi
    if [ -z "$out" ]; then
        out=$(TZ=UTC awk -v e="$epoch" \
            'BEGIN { printf "%s", strftime("%Y-%m-%dT%H:%M:%SZ", e) }' \
            2>/dev/null || true)
    fi
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

hour_epoch() {
    # hour_epoch ISO -> epoch seconds, or 1 when no date here can parse it.
    # Millisecond spellings are accepted because the account API sends
    # `2026-11-27T11:00:00.000Z`; every path gets the same whole-second form.
    local iso=${1-} out=''
    [ -n "$iso" ] || return 1
    iso=$(printf '%s' "$iso" | sed 's/\.[0-9]*Z$/Z/')
    out=$(date -u -d "$iso" +%s 2>/dev/null || true)
    if [ -z "$out" ]; then
        out=$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$iso" +%s 2>/dev/null || true)
    fi
    if [ -z "$out" ]; then
        out=$(printf '%s\n' "$iso" | TZ=UTC awk -F'[-T:Z]' '
            NF >= 6 {
                t = mktime($1 " " $2 " " $3 " " $4 " " $5 " " $6)
                if (t < 0) exit 1
                printf "%d", t
                exit 0
            }' 2>/dev/null || true)
    fi
    is_num "$out" || return 1
    printf '%s' "$out"
}

hour_record() {
    # hour_record WORKTREE [START_EPOCH] -> write the paid-hour window the
    # first proven submission opened. start is the only writer: the hour
    # begins at admission, not at `tmux new-session`, so this is called after
    # the send is proven and is never estimated from process uptime. The epoch
    # is stored beside the stamp, so a date that can format but not parse still
    # leaves a usable record. Sets HOUR_LOCAL_STARTED_AT/HOUR_LOCAL_ENDS_AT.
    local wt=${1-} now=${2:-} ends
    [ -n "$wt" ] && [ -d "$wt" ] || return 1
    if ! is_num "$now"; then
        now=$(date +%s 2>/dev/null || true)
    fi
    is_num "$now" || return 1
    ends=$((now + HOUR_SECONDS))
    HOUR_LOCAL_STARTED_AT=$(hour_iso "$now" || true)
    HOUR_LOCAL_ENDS_AT=$(hour_iso "$ends" || true)
    printf 'started_at=%s\nends_at=%s\nstarted_epoch=%s\nends_epoch=%s\n' \
        "$HOUR_LOCAL_STARTED_AT" "$HOUR_LOCAL_ENDS_AT" "$now" "$ends" \
        >"$wt/$HOUR_FILE" 2>/dev/null || return 1
    return 0
}

hour_window() {
    # hour_window NAME [ACCOUNT] -> the live session's paid-hour window into
    # HOUR_* (#129). ACCOUNT=1 says account_read already ran and its answer may
    # describe this session; the server's admittedAt/expiresAt is preferred
    # then. Otherwise the tool's own `.supervisor-hour` record is the only
    # source. A session with neither is `unknown`, never `active`: the account
    # balance and the process start say nothing about when the hour began.
    local name=${1-} account=${2:-0}
    local wt="$ROOT/.worktrees/$name" file now
    local started ends start_epoch ends_epoch local_ends
    local server_start='' server_ends='' source=''
    HOUR_STARTED_AT=''
    HOUR_ENDS_AT=''
    HOUR_REMAINING=''
    HOUR_STATE=unknown
    HOUR_SOURCE=''
    HOUR_LOCAL_STARTED_AT=''
    HOUR_LOCAL_ENDS_AT=''
    HOUR_DISAGREE=0

    now=$(date +%s 2>/dev/null || true)
    is_num "$now" || now=0

    file="$wt/$HOUR_FILE"
    local_ends=''
    if [ -f "$file" ]; then
        started=$(sed -n 's/^started_at=//p' "$file" 2>/dev/null |
            head -n 1 || true)
        ends=$(sed -n 's/^ends_at=//p' "$file" 2>/dev/null |
            head -n 1 || true)
        start_epoch=$(sed -n 's/^started_epoch=//p' "$file" 2>/dev/null |
            head -n 1 || true)
        ends_epoch=$(sed -n 's/^ends_epoch=//p' "$file" 2>/dev/null |
            head -n 1 || true)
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
    fi

    if [ "$account" = 1 ] && [ -n "$ACCOUNT_SESSION_END" ] &&
        [ -n "$ACCOUNT_SESSION_START" ]; then
        server_start=$ACCOUNT_SESSION_START
        server_ends=$(hour_epoch "$ACCOUNT_SESSION_END" || true)
    fi

    if is_num "$server_ends"; then
        source=account
        ends_epoch=$server_ends
        start_epoch=$(hour_epoch "$server_start" || true)
        started=$server_start
        ends=$ACCOUNT_SESSION_END
        [ -n "$started" ] ||
            started=$(hour_iso "${start_epoch:-$((ends_epoch - HOUR_SECONDS))}" || true)
        [ -n "$ends" ] || ends=$(hour_iso "$ends_epoch" || true)
    elif is_num "$local_ends"; then
        source=local
        ends_epoch=$local_ends
        started=$HOUR_LOCAL_STARTED_AT
        ends=$HOUR_LOCAL_ENDS_AT
    fi

    if [ -n "$source" ] && is_num "$ends_epoch"; then
        HOUR_SOURCE=$source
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

    # Both sources present: a disagreement is reported, not corrected. The
    # local record is written at the proven send, a moment after admission, so
    # up to HOUR_SKEW seconds of difference is normal; beyond that, or an
    # active/expired conflict, the two windows are both kept.
    if is_num "$server_ends" && is_num "$local_ends"; then
        local diff server_state local_state
        diff=$((server_ends - local_ends))
        [ "$diff" -ge 0 ] || diff=$((-diff))
        [ "$diff" -le "$HOUR_SKEW" ] || HOUR_DISAGREE=1
        if [ "$server_ends" -gt "$now" ]; then
            server_state=active
        else
            server_state=expired
        fi
        if [ "$local_ends" -gt "$now" ]; then
            local_state=active
        else
            local_state=expired
        fi
        [ "$server_state" = "$local_state" ] || HOUR_DISAGREE=1
    fi
    return 0
}

hour_reuse_verdict() {
    # hour_reuse_verdict -> yes|no|unknown for a `/new` into this session. Only
    # the window decides: while it is active the next message is admitted
    # without a charge, after expiresAt it is a new admission and a new charge,
    # and no window is `unknown` rather than an assumption either way.
    case "$HOUR_STATE" in
        active) printf 'yes' ;;
        expired) printf 'no' ;;
        *) printf 'unknown' ;;
    esac
}

hour_reuse_reason() {
    # hour_reuse_reason -> why the reuse verdict is not `yes`, empty for yes
    case "$HOUR_STATE" in
        expired) printf 'expired' ;;
        active) ;;
        *) printf 'no-record' ;;
    esac
}

warm_record() {
    # warm_record WORKTREE -> mark this run's finished slot as deliberately
    # kept (#130). The marker is what sessions reports and what gc --keep-warm
    # and start --evict-warm read; the boundary stays in .supervisor-hour, so
    # a warm hold ends at the same hour reuse already guards.
    local wt=${1-}
    [ -n "$wt" ] && [ -d "$wt" ] || return 1
    printf 'warm=yes\nsince=%s\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >"$wt/$WARM_FILE" 2>/dev/null ||
        return 1
    return 0
}

warm_marked() {
    # warm_marked WORKTREE -> 0 when the run asked to keep its slot warm.
    # The marker alone is not a live hold: callers also check the session.
    local wt=${1-} file
    [ -n "$wt" ] || return 1
    file="$wt/$WARM_FILE"
    [ -f "$file" ] || return 1
    grep -qx 'warm=yes' "$file" 2>/dev/null
}

warm_clear() {
    # warm_clear WORKTREE -> the stop ends the hold with the slot it kept.
    # Called wherever a session is reaped or killed, so a later start --reuse
    # cannot read a warm marker for a session that is no longer running.
    local wt=${1-}
    [ -n "$wt" ] || return 0
    rm -f "$wt/$WARM_FILE" 2>/dev/null || true
}

refusal_notes() {
    # refusal_notes SENTENCE PANE TMUX SESSION -> the refusal lines start
    # prints. Every refusal is `refused=` plus the sentence. The overlays also
    # name the next step: the hours overlay is `refused=hours` with the
    # account's N/M usage when the panel draws it and a hint naming both ways
    # out; the observed usage is also appended to the hours ledger (#108). The
    # concurrent-session overlay names the finished sessions still holding a
    # slot, because their run is already over and stopping them loses nothing.
    local refusal=${1-} pane=${2-} tmux=${3:-} session=${4-} held
    if refusal_is_hours "$refusal"; then
        note 'refused=hours'
        if [ -n "$session" ]; then
            hours_note "$session" "$pane" || true
        fi
        [ -z "$HOURS_VALUE" ] || note "hours=$HOURS_VALUE"
        held=$(finished_live_names "$tmux")
        [ -z "$held" ] || note "holding_slot=$held"
        note "hint=stop finished sessions with: $(basename "$0") gc, or wait for the daily hours to refill"
        return 0
    fi
    note 'refused=yes'
    if printf '%s\n' "$refusal" | grep -qiE "$REFUSAL_OVERLAY_RE"; then
        held=$(finished_live_names "$tmux")
        if [ -n "$held" ]; then
            note "holding_slot=$held"
            note "hint=free them with: $(basename "$0") gc"
        fi
    fi
}

