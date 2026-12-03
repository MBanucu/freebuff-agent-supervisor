# ---- probe ----
# The read-only half of the model: ask the vendor what the account answers and
# compare it with what the table says the answer will be (#484, phase 2 of
# #481). It sends no brief, takes no slot and spends no hours -- a probe that
# costs a slot is not a probe -- so a schedule can run it against a real
# account without touching the day's budget.
#
# Three outcomes, and the exit code is the verdict: `probe=ok` (0),
# `probe=drift` (2, at least one probe saw the world move) and
# `probe=skipped` (0, with a reason). A fork without the secret must not go
# red, so `skipped` is a pass; the red scheduled run is the signal that the
# model is out of date, and the report is the evidence.
#
# What a probe compares is the account half of the machine,
# `MODEL_ACCOUNT_STATES`: a configured token is expected to read a catalog, and
# a catalog is expected to carry a daily pool for at least one model. The pane
# half -- the states and the refusal sentences -- has no remote oracle: its
# measurement is the captured corpus (#483), not a request.
#
# `match` is never a second decision: expected and observed being equal is the
# whole rule, so the report cannot disagree with itself. Every answer the
# account gives is already a word the table names (`model_account_state`), so
# what drifts is that a token stopped producing a catalog, and the reason
# column says which answer it got instead.
#
# `--file-issues` (phase 3, #485) turns a divergence into the artifact a
# maintainer works from: one issue per fingerprint, the account's answer
# inside it, deduped against the ledger `monitor --file-issues` already keeps.
PROBE_RESULT=''
PROBE_REASON=''
PROBE_AT=''
PROBE_ROWS=''
PROBE_COUNT=0
PROBE_DRIFT=0

probe_reset() {
    # probe_reset -> the empty report, so a function that runs twice in one
    # process cannot inherit a previous verdict.
    PROBE_RESULT=''
    PROBE_REASON=''
    PROBE_AT=''
    PROBE_ROWS=''
    PROBE_COUNT=0
    PROBE_DRIFT=0
    PROBE_VENDOR=''
    PROBE_MODEL_COUNTS=''
    PROBE_ISSUES_OUT=''
    PROBE_ISSUES_JSON=''
}

probe_row() {
    # probe_row NAME EXPECTED OBSERVED EVIDENCE -> record one probe as a
    # tab-separated row and count a drift when the two answers disagree.
    local name=$1 expected=$2 observed=$3 evidence=${4-} match=no
    [ "$expected" = "$observed" ] && match=yes
    PROBE_COUNT=$((PROBE_COUNT + 1))
    [ "$match" = yes ] || PROBE_DRIFT=$((PROBE_DRIFT + 1))
    PROBE_ROWS+="$name"$'\t'"$expected"$'\t'"$observed"$'\t'"$match"$'\t'"${evidence:0:200}"$'\n'
}

probe_model_counts() {
    # probe_model_counts -> `<states>\t<refusals>\t<account states>`, the size
    # of the table the report was compared against. A report carries it so a
    # later run can tell a drift from a different model, and #485's dedup can
    # fingerprint two reports of the same table.
    local word='' states=0 refusals=0 accounts=0 rest=''
    for word in $MODEL_STATE_WORDS; do
        states=$((states + 1))
    done
    for word in $MODEL_ACCOUNT_WORDS; do
        accounts=$((accounts + 1))
    done
    while IFS='~' read -r word rest; do
        [ -n "$word" ] || continue
        refusals=$((refusals + 1))
    done <<<"$MODEL_REFUSALS"
    printf '%s\t%s\t%s' "$states" "$refusals" "$accounts"
}

# The schedule's own health (#544): #481's acceptance is that a vendor change
# is a red scheduled run and a filed issue within a day. The workflow existed
# with a daily cron and had never fired, and nothing said so, because a
# detector that never runs looks exactly like one that runs and finds nothing.
# `status` and `sessions` ask GitHub for the newest run and print its age
# beside the hours, so a quiet schedule is visible where a refusal is.
#
# The answer is read, never written: there is no local record that could go
# stale in its own way, and a machine without gh prints no line rather than
# guessing `fresh`. `never` is a workflow with no run at all (a fork, or the
# first day after the file lands), and `unknown` is a run whose date this
# machine cannot parse, which still names the run.
PROBE_WORKFLOW='vendor-probe.yml'
PROBE_PERIOD_SECONDS=86400
PROBE_RUN_LOADED=0
PROBE_RUN_STATE=''
PROBE_RUN_AT=''
PROBE_RUN_AGE=''
PROBE_RUN_VERDICT=''

probe_age_text() {
    # probe_age_text SECONDS -> `27h` or `2d`: the age an operator compares
    # with the cron's day, not a second-precision number.
    local seconds=${1-}
    is_num "$seconds" || {
        printf '-'
        return 0
    }
    if [ "$seconds" -lt 3600 ]; then
        printf '%dm' "$((seconds / 60))"
    elif [ "$seconds" -lt 172800 ]; then
        printf '%dh' "$((seconds / 3600))"
    else
        printf '%dd' "$((seconds / 86400))"
    fi
}

probe_run_read() {
    # probe_run_read [SLUG] -> PROBE_RUN_STATE (fresh, stale, never or
    # unknown), PROBE_RUN_AT, PROBE_RUN_AGE and PROBE_RUN_VERDICT from the
    # newest run of the probe workflow. An empty state means nothing was read
    # at all: no repo, no gh, or a gh that could not answer. One request, so
    # a status that already asks gh for a PR pays one more and --no-gh pays
    # none.
    local slug=${1-} line at verdict at_epoch now
    PROBE_RUN_LOADED=1
    PROBE_RUN_STATE=''
    PROBE_RUN_AT=''
    PROBE_RUN_AGE=''
    PROBE_RUN_VERDICT=''
    if [ -z "$slug" ]; then
        slug=$(repo_slug || true)
    fi
    [ -n "$slug" ] || return 0
    command -v "${GH_BIN:-gh}" >/dev/null 2>&1 || return 0
    if ! line=$("${GH_BIN:-gh}" run list -R "$slug" \
        --workflow "$PROBE_WORKFLOW" --limit 1 --json createdAt,conclusion \
        --jq '(.[0] // empty) | "\(.createdAt)\t\(.conclusion // "-")"' \
        2>/dev/null); then
        # gh could not answer (missing auth, no network, a rate limit): the
        # line is silence, not `never`, because only an answer says the
        # workflow has no run.
        return 0
    fi
    if [ -z "$line" ]; then
        # gh answered, and the workflow has no run at all.
        PROBE_RUN_STATE=never
        return 0
    fi
    IFS=$'\t' read -r at verdict <<<"$line"
    PROBE_RUN_AT=$at
    PROBE_RUN_VERDICT=$verdict
    at_epoch=$(hour_epoch "$at" 2>/dev/null || true)
    if ! is_num "$at_epoch"; then
        PROBE_RUN_STATE=unknown
        return 0
    fi
    now=$(date +%s 2>/dev/null || true)
    is_num "$now" || now=$at_epoch
    PROBE_RUN_AGE=$((now - at_epoch))
    [ "$PROBE_RUN_AGE" -ge 0 ] || PROBE_RUN_AGE=0
    if [ "$PROBE_RUN_AGE" -ge "$PROBE_PERIOD_SECONDS" ]; then
        PROBE_RUN_STATE=stale
    else
        PROBE_RUN_STATE=fresh
    fi
}

probe_run_lazy() {
    # probe_run_lazy -> probe_run_read once per process, so a table and its
    # summary share one request and one answer.
    [ "$PROBE_RUN_LOADED" = 1 ] || probe_run_read
}

probe_run_note() {
    # probe_run_note -> `probe=fresh age=3h`, `probe=stale age=27h` or
    # `probe=never age=-`, and nothing at all when no answer was read. A
    # stable-looking `fresh` is the line that says the detector is alive.
    case "$PROBE_RUN_STATE" in
        fresh|stale)
            printf 'probe=%s age=%s\n' "$PROBE_RUN_STATE" \
                "$(probe_age_text "$PROBE_RUN_AGE")"
            ;;
        never) printf 'probe=never age=-\n' ;;
    esac
}

probe_run_json_into() {
    # probe_run_json_into VAR -> VAR gets the same answer as one object:
    # `state`, `age_seconds` (null when never run or the date was unreadable),
    # `at` and `conclusion`; and null when no answer was read, so a consumer
    # can tell "gh was not asked" from "the workflow has never run".
    local __dest=${1:?}
    if [ -z "$PROBE_RUN_STATE" ]; then
        printf -v "$__dest" '%s' null
        return 0
    fi
    printf -v "$__dest" '{"state": %s, "age_seconds": %s, "at": %s, "conclusion": %s}' \
        "$(json_str "$PROBE_RUN_STATE")" \
        "$(json_nullable_num "$PROBE_RUN_AGE")" \
        "$(json_nullable_str "$PROBE_RUN_AT")" \
        "$(json_nullable_str "$PROBE_RUN_VERDICT")"
}

probe_run_json() {
    # probe_run_json -> probe_run_json_into's answer, for a caller that has no
    # variable to spare (the status object).
    local out
    probe_run_json_into out
    printf '%s' "$out"
}

# Filing one issue per divergence (#485, phase 3 of #481) is the rest of this
# part; it is not a banner because the map names one area per part, and this is
# still the probe.
#
# A red scheduled run still needs a human to open an issue, so the report is
# also the artifact a maintainer works from: one issue per fingerprint, the
# vendor's own answer inside it, and no second issue while the divergence
# stays. This is `monitor --file-issues`'s machine reused rather than copied:
# `state_issue_note` prints the decision, `state_issue_known` and
# `state_issue_record` are its two dedup layers, and the ledger is the same
# .state-monitor-issues, because "already filed" is a property of this machine
# and not of one command.
#
# The fingerprint is the probe, the word the model expected and the word the
# vendor answered, hashed. The evidence is deliberately outside it: the same
# divergence seen on thirty days is one issue, and a divergence whose answer
# changed is a different one. A closed issue still counts as filed, because
# the marker is read with `--state all`: fixing the model and closing the
# issue is the end of it, not a re-file the next morning.
PROBE_ISSUE_LABEL='vendor-drift'
PROBE_ISSUE_MARKER='freebuff-probe-fp'
PROBE_MAX_ISSUES=1

probe_fingerprint() {
    # probe_fingerprint NAME EXPECTED OBSERVED -> the identity of one
    # divergence, as hex.
    printf 'probe=%s\nexpected=%s\nobserved=%s\n' "$1" "$2" "$3" | sha256_hex
}

probe_model_row() {
    # probe_model_row NAME EXPECTED OBSERVED -> the model line a divergence
    # contradicts, word for word. The observed word's account row is the one
    # the report named, so it is quoted when a row names it; a probe whose
    # words are the table's own claims (`catalog` reads, `hours` pools) has no
    # row of its own, and the entry's two words are then the row.
    local name=$1 expected=$2 observed=$3 state means then
    while IFS='~' read -r state means then; do
        [ -n "$state" ] || continue
        if [ "$state" = "$observed" ]; then
            printf '%s~%s~%s' "$state" "$means" "$then"
            return 0
        fi
    done <<<"$MODEL_ACCOUNT_STATES"
    printf 'probe=%s~expected=%s~observed=%s' "$name" "$expected" "$observed"
}

probe_issue_body() {
    # probe_issue_body FP NAME EXPECTED OBSERVED VENDOR ROW -> the body of one
    # divergence issue: what the model said, what the vendor said, the
    # account's answer verbatim, the date and the one instruction. Self
    # contained on purpose, so the issue reads without this run's log. The
    # marker is the first line so the label query needs no prose.
    printf '%s\n' \
        "<!-- $PROBE_ISSUE_MARKER: $1 -->" \
        '' \
        'The model and the vendor disagree: the table says this probe reads' \
        "\`$3\`, and the account answered \`$4\`." \
        '' \
        'Filed automatically by `spawn-freebuff-agent probe --file-issues`.' \
        'Close it once the model or the reading is fixed: the same divergence' \
        'then stays quiet, and a changed answer files its own issue.' \
        '' \
        "- fingerprint: \`$1\`" \
        "- probe: \`$2\`" \
        "- expected (the model): \`$3\`" \
        "- observed (the vendor): \`$4\`" \
        "- date: $PROBE_AT" \
        "- tool: spawn-freebuff-agent $(state_issue_version)" \
        "- model: $PROBE_MODEL_COUNTS" \
        '' \
        '### The vendor said' \
        '' \
        'The account answer, verbatim and redacted:' \
        '' \
        '```' \
        "$5" \
        '```' \
        '' \
        '### The model row it contradicts' \
        '' \
        '```' \
        "$6" \
        '```' \
        '' \
        'The row is in [`docs/vendor-model.md`](docs/vendor-model.md), which' \
        '`scripts/model.sh` renders from the table in `src/15-model.sh`.' \
        '' \
        '### What to do' \
        '' \
        'Fix whichever is wrong. If the vendor really answers this now, fix the' \
        'model: a row in `src/15-model.sh`, or the capture under' \
        '`testdata/vendor/` that pins the answer. If the answer is unchanged' \
        'and the probe misread it, fix the code that reads the vendor. Then' \
        'close this issue.'
}

probe_issue_note() {
    # probe_issue_note OUTCOME NAME FP [URL [TITLE [BODY]]] -> one filing
    # decision. A human run prints monitor's key=value line under the verdict
    # with the body under the line; --json collects the same one-line objects
    # into the report's `issues` array, so `probe --json` stays one object.
    local line
    if [ "$STATE_ISSUES_JSON" = 1 ]; then
        line=$(state_issue_note 1 "$@") || true
        PROBE_ISSUES_JSON+="$line"$'\n'
        return 0
    fi
    line=$(state_issue_note 0 "$@") || true
    PROBE_ISSUES_OUT+="$line"$'\n'
}

probe_issue_file() {
    # probe_issue_file NAME EXPECTED OBSERVED EVIDENCE -> one decision for one
    # diverging row. Filing needs a fingerprint nobody has filed and room under
    # --max-issues; every other outcome is said out loud instead of dropped.
    # The STATE_ISSUES_* variables come from probe.
    local name=$1 expected=$2 observed=$3 evidence=$4
    local fp title body url row
    fp=$(probe_fingerprint "$name" "$expected" "$observed")
    if state_issue_known "$STATE_ISSUES_KNOWN" "$fp"; then
        probe_issue_note dedup=hit "$name" "$fp"
        return 0
    fi
    if [ "$STATE_ISSUES_COUNT" -ge "$STATE_ISSUES_MAX" ]; then
        probe_issue_note skipped=max-issues "$name" "$fp"
        return 0
    fi
    row=$(probe_model_row "$name" "$expected" "$observed")
    title="vendor-probe: expected $expected, observed $observed"
    body=$(probe_issue_body "$fp" "$name" "$expected" "$observed" \
        "$PROBE_VENDOR" "$row")
    if [ "$STATE_ISSUES_DRY" = 1 ]; then
        probe_issue_note would-file "$name" "$fp" '' "$title" "$body"
        return 0
    fi
    # The label is created on first use and tolerated afterwards, as monitor
    # files it: a failure here must not stop the filing.
    "${GH_BIN:-gh}" label create "$PROBE_ISSUE_LABEL" -R "$STATE_ISSUES_SLUG" \
        --force --color D93F0B \
        --description 'a vendor answer the model disagrees with' \
        >/dev/null 2>&1 || true
    if url=$("${GH_BIN:-gh}" issue create -R "$STATE_ISSUES_SLUG" \
        --label "$PROBE_ISSUE_LABEL" --title "$title" --body "$body" \
        2>/dev/null); then
        url=$(printf '%s\n' "$url" | tail -n 1)
        STATE_ISSUES_COUNT=$((STATE_ISSUES_COUNT + 1))
        # The run's own memory first, so a second row with the same words is
        # already a hit without another API call.
        STATE_ISSUES_KNOWN+=$'\n'"$fp"
        state_issue_record "$STATE_ISSUES_LEDGER" "$fp" "$name"
        probe_issue_note filed "$name" "$fp" "$url"
    else
        probe_issue_note skipped=gh-failed "$name" "$fp"
    fi
}

probe_file_issues() {
    # probe_file_issues -> one filing decision per row that says match=no. A
    # repo, a gh and a label set that answers are all required before anything
    # is filed; each missing one prints why and files nothing, and the drift
    # verdict still controls the exit code. --dry-run calls no gh at all, so
    # the local ledger is the only dedup it reads.
    local slug='' known='' name expected observed match evidence
    slug=$(repo_slug)
    if [ -z "$slug" ]; then
        printf 'probe: no GitHub origin here; --file-issues files nothing\n' >&2
        probe_issue_note skipped=no-repo '' ''
        return 0
    fi
    STATE_ISSUES_SLUG=$slug
    # The ledger is runtime state in the repository root, as it is for the
    # monitor, so a repo that only ever ran the probe still cannot commit it.
    ensure_excludes
    if [ "$STATE_ISSUES_DRY" = 1 ]; then
        STATE_ISSUES_KNOWN=$(state_issue_ledger "$STATE_ISSUES_LEDGER")
    else
        if ! command -v "${GH_BIN:-gh}" >/dev/null 2>&1; then
            printf 'probe: gh not found; --file-issues files nothing\n' >&2
            probe_issue_note skipped=gh-missing '' ''
            return 0
        fi
        if ! known=$(state_issue_known_fps "$slug" "$PROBE_ISSUE_LABEL" \
            "$PROBE_ISSUE_MARKER"); then
            printf 'probe: gh could not list %s issues (not authenticated?); --file-issues files nothing\n' \
                "$slug" >&2
            probe_issue_note skipped=gh-unavailable '' ''
            return 0
        fi
        STATE_ISSUES_KNOWN="$known"$'\n'"$(state_issue_ledger "$STATE_ISSUES_LEDGER")"
    fi
    while IFS=$'\t' read -r name expected observed match evidence; do
        [ -n "$name" ] || continue
        [ "$match" = no ] || continue
        probe_issue_file "$name" "$expected" "$observed" "$evidence"
    done <<<"$PROBE_ROWS"
}

probe() {
    # probe [--json] [--file-issues] [--max-issues N] [--dry-run] -> compare
    # the vendor's account answers with the model: one
    # `<probe> expected=<s> observed=<s> match=yes|no` line each, then the
    # verdict, or the same fields as one JSON object.
    local json=0 file='' token='' rows='' n h pr recent limit reset
    local pool=none pooled=0 states=0 refusals=0 accounts=0 first=1
    local name='' expected='' observed='' match='' evidence='' line=''
    local file_issues=0 max_issues="$PROBE_MAX_ISSUES" dry=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            --file-issues) file_issues=1; shift ;;
            --max-issues) max_issues=${2:-}; shift 2 ;;
            --dry-run) dry=1; shift ;;
            -h|--help) usage_for probe; exit 0 ;;
            *) die "probe: unsupported argument: $1" ;;
        esac
    done
    is_num "$max_issues" || die "probe: --max-issues must be a number"

    # Filing state (#485) is off unless asked for. The variables are monitor's
    # own, so `state_issue_known`, `state_issue_record` and the ledger need no
    # second copy; the count starts at zero per run.
    STATE_ISSUES_SLUG=''
    STATE_ISSUES_KNOWN=''
    STATE_ISSUES_MAX=$max_issues
    STATE_ISSUES_DRY=$dry
    STATE_ISSUES_JSON=$json
    STATE_ISSUES_LEDGER="$ROOT/$STATE_ISSUE_LEDGER"
    STATE_ISSUES_COUNT=0

    probe_reset
    PROBE_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)

    file=$(account_credentials_file)
    token=$(account_token "$file")
    if [ -z "$token" ]; then
        PROBE_RESULT=skipped
        PROBE_REASON=no-token
    elif ! command -v curl >/dev/null 2>&1; then
        PROBE_RESULT=skipped
        PROBE_REASON=nocurl
    else
        if account_models; then
            rows=$ACCOUNT_MODELS
            # The model's claim: a configured token reads a catalog.
            probe_row catalog read read \
                "models=$(printf '%s\n' "$rows" | grep -c . || true)"
            # The model's claim: the answer carries a daily pool, which is
            # what the catalog's `daily` and the hours row read.
            while IFS=$'\t' read -r n h pr recent limit reset; do
                [ -n "$n" ] || continue
                is_num "$limit" || continue
                pool=pool
                pooled=$((pooled + 1))
            done <<<"$rows"
            probe_row hours pool "$pool" "models_with_pool=$pooled"
        else
            # A token was there, so the catalog was the expected answer; the
            # word this got instead is the table's own, and the reason is
            # which one it was.
            probe_row catalog read "$(model_account_state "$ACCOUNT_STATE")" \
                "account_state=${ACCOUNT_STATE:-none} models=0"
        fi
        if [ "$PROBE_DRIFT" -eq 0 ]; then
            PROBE_RESULT=ok
        else
            PROBE_RESULT=drift
        fi
    fi

    # What an issue quotes is the answer itself: the body the account sent,
    # capped and redacted, or the fact that it sent none. It is kept apart
    # from the row's evidence, which is the word the probe parsed out of it.
    PROBE_VENDOR=$(printf '%s' "${ACCOUNT_BODY:0:4000}" | redact_window)
    [ -n "$PROBE_VENDOR" ] ||
        PROBE_VENDOR="(no body: ${ACCOUNT_STATE:-none})"

    # shellcheck disable=SC2046
    IFS=$'\t' read -r states refusals accounts <<<"$(probe_model_counts)"
    PROBE_MODEL_COUNTS="states=$states refusals=$refusals account_states=$accounts"

    if [ "$file_issues" = 1 ] && [ "$PROBE_DRIFT" -gt 0 ]; then
        probe_file_issues
    fi

    if [ "$json" = 1 ]; then
        printf '{\n  "probe": %s,\n' "$(json_str "$PROBE_RESULT")"
        printf '  "reason": %s,\n' "$(json_nullable_str "$PROBE_REASON")"
        printf '  "at": %s,\n' "$(json_nullable_str "$PROBE_AT")"
        printf '  "model": {"states": %s, "refusals": %s, "account_states": %s},\n' \
            "$states" "$refusals" "$accounts"
        printf '  "count": %s,\n  "drift": %s,\n  "probes": [' \
            "$PROBE_COUNT" "$PROBE_DRIFT"
        while IFS=$'\t' read -r name expected observed match evidence; do
            [ -n "$name" ] || continue
            [ "$first" = 1 ] || printf ',\n'
            first=0
            printf '\n    {"name": %s, "expected": %s, "observed": %s, "match": %s, "evidence": %s}' \
                "$(json_str "$name")" "$(json_str "$expected")" \
                "$(json_str "$observed")" "$(json_str "$match")" \
                "$(json_str "$evidence")"
        done <<<"$PROBE_ROWS"
        [ "$first" = 1 ] || printf '\n  '
        printf ']'
        # The filing decisions ride inside the report, so `--json` stays one
        # parseable object rather than one object per decision.
        if [ "$file_issues" = 1 ]; then
            printf ',\n  "issues": ['
            first=1
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                [ "$first" = 1 ] || printf ',\n'
                first=0
                printf '\n    %s' "$line"
            done <<<"$PROBE_ISSUES_JSON"
            [ "$first" = 1 ] || printf '\n  '
            printf ']'
        fi
        printf '\n}\n'
    else
        while IFS=$'\t' read -r name expected observed match evidence; do
            [ -n "$name" ] || continue
            printf 'probe=%s expected=%s observed=%s match=%s' \
                "$name" "$expected" "$observed" "$match"
            [ -z "$evidence" ] || printf ' %s' "$evidence"
            printf '\n'
        done <<<"$PROBE_ROWS"
        if [ "$PROBE_RESULT" = skipped ]; then
            printf 'probe=skipped reason=%s\n' "$PROBE_REASON"
        else
            printf 'probe=%s probes=%s drift=%s\n' \
                "$PROBE_RESULT" "$PROBE_COUNT" "$PROBE_DRIFT"
        fi
        [ -z "$PROBE_ISSUES_OUT" ] || printf '%s' "$PROBE_ISSUES_OUT"
    fi
    [ "$PROBE_RESULT" != drift ] || return 2
    return 0
}
