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

probe() {
    # probe [--json] -> compare the vendor's account answers with the model:
    # one `<probe> expected=<s> observed=<s> match=yes|no` line each, then the
    # verdict, or the same fields as one JSON object.
    local json=0 file='' token='' rows='' n h pr recent limit reset
    local pool=none pooled=0 states=0 refusals=0 accounts=0 first=1
    local name='' expected='' observed='' match='' evidence=''
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json=1; shift ;;
            -h|--help) usage_for probe; exit 0 ;;
            *) die "probe: unsupported argument: $1" ;;
        esac
    done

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

    # shellcheck disable=SC2046
    IFS=$'\t' read -r states refusals accounts <<<"$(probe_model_counts)"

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
        printf ']\n}\n'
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
    fi
    [ "$PROBE_RESULT" != drift ] || return 2
    return 0
}
