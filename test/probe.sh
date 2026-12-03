#!/usr/bin/env bash
# Area: probe (#484) — the scheduled comparison of the vendor's account answers
# with the model (#482's table). The fake curl on PATH answers what the account
# would, so the area needs no token of its own, no network and no session: a
# catalog answers `ok`, a body without a daily pool drifts, a rejected token
# drifts as `unauthorized`, and a machine with no credentials file is `skipped`
# and still exits 0, because a fork's scheduled run must not go red.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

probe_run() {
    # probe_run ARGS... -> the tool's status in $rc and stdout in $out. Only
    # this area puts the fake curl on PATH, so no other area's network-less
    # contract changes.
    if out=$(PATH="$TMP/account-bin:$PATH" "$TOOL" --root "$REPO" probe "$@" \
        2>"$TMP/probe-err"); then
        rc=0
    else
        rc=$?
    fi
}

probe_cred() {
    # probe_cred -> the client's credentials.json carrying a token, the file
    # the client writes and `account_token` reads.
    mkdir -p "$FREEBUFF_CONFIG_DIR"
    printf '{"default":{"authToken":"tok-probe"}}\n' \
        >"$FREEBUFF_CONFIG_DIR/credentials.json"
}

probe_body() {
    # probe_body BODY -> the fake curl answers 200 with BODY.
    printf '%s\n' "$1" >"$FAKE_DIR/curl_body"
    printf '200\n' >"$FAKE_DIR/curl_http"
    printf '0\n' >"$FAKE_DIR/curl_status"
}

# ---- no token: skipped, and exit 0 so a fork's scheduled run is green ----

rm -f "$FREEBUFF_CONFIG_DIR/credentials.json"
probe_run --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"probe": "skipped"'
check contains "$out" '"reason": "no-token"'
check contains "$out" '"probes": []'
# The report still names the table it would have compared against, so a skipped
# run is evidence of which model was live that day.
check contains "$out" '"model": {"states": '

probe_run
check test "$rc" -eq 0
check contains "$out" 'probe=skipped reason=no-token'
check test ! -s "$TMP/probe-err"

# ---- a catalog with a daily pool is the model's expectation: ok ----

# The live answer need not carry a `catalog`: the model data is
# `freebucks.prices` and `rateLimitsByModel`, both keyed by id (checked
# 2026-11-28), and a model with both is a row with a daily pool.
probe_cred
probe_body '{"accessTier":"full","catalog":{"openai/gpt-6-luna":"GPT-6 Luna"},"freebucks":{"prices":{"openai/gpt-6-luna":0}},"rateLimitsByModel":{"openai/gpt-6-luna":{"limit":3,"recentCount":1,"resetAt":"2026-11-29T08:00:00.000Z"}}}'
probe_run
check test "$rc" -eq 0
check contains "$out" 'probe=catalog expected=read observed=read match=yes'
check contains "$out" 'probe=hours expected=pool observed=pool match=yes'
check contains "$out" 'probe=ok probes=2 drift=0'
check test ! -s "$TMP/probe-err"

probe_run --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"probe": "ok"'
check contains "$out" '"reason": null'
check contains "$out" '"count": 2'
check contains "$out" '"drift": 0'
check contains "$out" '{"name": "catalog", "expected": "read", "observed": "read", "match": "yes"'
check contains "$out" '"evidence": "models=1"'

# ---- a catalog without a daily pool is a drift: the hours row moved ----

# The model says the answer carries a per-model pool; a catalog that carries
# none is the world moving under the table, and the run must say so by failing.
probe_cred
probe_body '{"accessTier":"full","catalog":{"openai/gpt-6-luna":"GPT-6 Luna"},"freebucks":{"prices":{"openai/gpt-6-luna":0}}}'
probe_run
check test "$rc" -eq 2
check contains "$out" 'probe=catalog expected=read observed=read match=yes'
check contains "$out" 'probe=hours expected=pool observed=none match=no'
check contains "$out" 'probe=drift probes=2 drift=1'

probe_run --json
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"probe": "drift"'
check contains "$out" '"drift": 1'
check contains "$out" '"match": "no"'

# ---- a rejected token is drift, and named with the table's own word ----

# `unauthorized` is a state the model names, so the report does not invent a
# word for it: what moved is that a token stopped producing a catalog.
probe_cred
printf '401\n' >"$FAKE_DIR/curl_http"
printf '1\n' >"$FAKE_DIR/curl_status"
: >"$FAKE_DIR/curl_body"
probe_run
check test "$rc" -eq 2
check contains "$out" 'probe=catalog expected=read observed=unauthorized match=no'
check contains "$out" 'account_state=unauthorized'
check contains "$out" 'probe=drift probes=1 drift=1'

# ---- --file-issues: one deduped issue per fingerprint (#485) ---------------
#
# The stub gh is first on PATH and GH_BIN names it, so nothing here can reach a
# real GitHub. $FAKE_GH_LIST is what the label query answers and $GH_LOG is
# every call the tool made; a dry run must leave the log empty.

DRIFT_BODY='{"accessTier":"full","catalog":{"openai/gpt-6-luna":"GPT-6 Luna"},"freebucks":{"prices":{"openai/gpt-6-luna":0}}}'
rm -f "$REPO/.state-monitor-issues" "$FAKE_GH_FAIL"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
probe_cred
probe_body "$DRIFT_BODY"

# A dry run prints the exact title and body it would send, calls no gh, and
# records nothing, so a real run afterwards still files it.
probe_run --file-issues --dry-run
check test "$rc" -eq 2
check contains "$out" 'would-file name=hours fingerprint='
check contains "$out" 'title=vendor-probe: expected pool, observed none'
check contains "$out" 'The vendor said'
check contains "$out" 'freebuff-probe-fp: '
check contains "$out" 'docs/vendor-model.md'
check contains "$out" '- date: '
check contains "$out" 'testdata/vendor/'
# The vendor's own answer travels verbatim, not only the word parsed from it.
check contains "$out" 'freebucks'
check contains "$out" 'expected (the model): `pool`'
check contains "$out" 'observed (the vendor): `none`'
check test -z "$(cat "$GH_LOG")"
check test ! -e "$REPO/.state-monitor-issues"
fp1=$(sed -n 's/^would-file name=hours fingerprint=\([0-9a-f][0-9a-f]*\).*/\1/p' \
    <<<"$out" | head -n 1)
check test -n "$fp1"

# A divergence nobody has filed is one issue, marker and all, on the ledger
# `monitor --file-issues` already keeps.
: >"$GH_LOG"
probe_run --file-issues
check test "$rc" -eq 2
check contains "$out" 'filed name=hours fingerprint='
check contains "$out" 'url=https://example.test/issues/1'
check test "$(grep -c '^issue create' "$GH_LOG")" -eq 1
check contains "$(cat "$GH_LOG")" \
    'issue list -R owner/repo --label vendor-drift --state all --limit 200'
check contains "$(cat "$GH_LOG")" 'label create vendor-drift -R owner/repo --force'
check contains "$(cat "$GH_LOG")" \
    'issue create -R owner/repo --label vendor-drift --title vendor-probe: expected pool, observed none'
check contains "$(cat "$GH_LOG")" "freebuff-probe-fp: $fp1"
check grep -q " fp=$fp1 name=hours" "$REPO/.state-monitor-issues"

# The same divergence again files nothing and says why: one issue for a
# divergence that stays, not one per scheduled run.
: >"$GH_LOG"
probe_run --file-issues
check test "$rc" -eq 2
check contains "$out" 'dedup=hit name=hours'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# A closed issue is still filed: the label query reads every state, so the
# marker alone silences it.
rm -f "$REPO/.state-monitor-issues"
printf '<!-- freebuff-probe-fp: %s -->\n\nold body\n' "$fp1" >"$FAKE_GH_LIST"
: >"$GH_LOG"
probe_run --file-issues
check contains "$out" 'dedup=hit name=hours'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# A changed observation is a different fingerprint, so it files its own issue.
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
printf '401\n' >"$FAKE_DIR/curl_http"
printf '1\n' >"$FAKE_DIR/curl_status"
: >"$FAKE_DIR/curl_body"
probe_run --file-issues
check test "$rc" -eq 2
check contains "$out" 'filed name=catalog fingerprint='
check test "$(grep -c '^issue create' "$GH_LOG")" -eq 1
check contains "$(cat "$GH_LOG")" \
    '--title vendor-probe: expected read, observed unauthorized'
# The observed word is a row of the model, so the issue quotes that row.
check contains "$(cat "$GH_LOG")" 'unauthorized~the account answered 401'

# --max-issues caps a run, and 0 is a valid cap.
rm -f "$REPO/.state-monitor-issues"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
probe_run --file-issues --max-issues 0
check test "$rc" -eq 2
check contains "$out" 'skipped=max-issues name=catalog'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# A gh that cannot answer files nothing, says why, and leaves the verdict to
# the probe: the exit code is still 2.
: >"$FAKE_GH_FAIL"
: >"$GH_LOG"
probe_run --file-issues
check test "$rc" -eq 2
check contains "$out" 'skipped=gh-unavailable'
check contains "$(cat "$TMP/probe-err")" 'files nothing'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
rm -f "$FAKE_GH_FAIL"

# --json stays one parseable object, with the decisions in its issues array.
: >"$GH_LOG"
probe_run --json --file-issues --dry-run
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"issues": ['
check contains "$out" '"file_issue":"would-file"'
check test -z "$(cat "$GH_LOG")"

# ---- the schedule is registered, not only written (#544) --------------------
#
# #481's acceptance is a red scheduled run and a filed issue within a day. The
# workflow had a daily cron and produced one manual run, and nothing said so,
# because no check asserted the trigger was there. These read the shipped file,
# so a refactor that drops a trigger fails here instead of in a month.

WF="$TEST_DIR/../.github/workflows/vendor-probe.yml"
check test -f "$WF"
wf_text=$(cat "$WF")
check contains "$wf_text" 'schedule:'
check contains "$wf_text" "cron: '23 4 * * *'"
# The fallback that does not depend on the schedule firing: a green deviceless
# build on main asks for the same probe.
check contains "$wf_text" 'workflow_run:'
check contains "$wf_text" 'workflows: [deviceless]'
check contains "$wf_text" 'types: [completed]'
check contains "$wf_text" 'branches: [main]'
# ... at most once a day, which is the step that reads the newest run and the
# threshold it compares with.
check contains "$wf_text" 'id: daily'
check contains "$wf_text" 'skip=yes'
check contains "$wf_text" '86400'
# Filing is still asked for, never automatic: a schedule run has no inputs.
check contains "$wf_text" 'if: ${{ inputs.file_issues }}'

# ---- the schedule's own health in status and sessions (#544) ---------------
#
# A detector that never runs looks exactly like one that runs and finds
# nothing, so the newest run's age is printed where the hours are. The fake gh
# answers the run list from $FAKE_GH_RUN, one `createdAt<TAB>conclusion` line
# in the `--jq` shape the tool asks for.

mkdir -p "$WT"
probe_iso_ago() {
    # probe_iso_ago SECONDS -> that long ago, in the stamp gh's JSON answers
    # with.
    date -u -d "@$(( $(date +%s) - $1 ))" '+%Y-%m-%dT%H:%M:%SZ'
}

printf '%s\tsuccess\n' "$(probe_iso_ago 3600)" >"$FAKE_GH_RUN"
# --no-gh is the same read without the network, so it prints no line at all.
out=$("$TOOL" --root "$REPO" status --no-gh test-999 2>/dev/null)
check test -z "$(printf '%s\n' "$out" | grep '^probe=' || true)"
out=$("$TOOL" --root "$REPO" status test-999 2>/dev/null)
check contains "$out" 'probe=fresh age=1h'
check contains "$(cat "$GH_LOG")" \
    'run list -R owner/repo --workflow vendor-probe.yml --limit 1'

# A day without a run is the failure the line exists for: stale, with the age
# that says how long the detector has been quiet.
printf '%s\tsuccess\n' "$(probe_iso_ago $((27 * 3600)))" >"$FAKE_GH_RUN"
out=$("$TOOL" --root "$REPO" status test-999 2>/dev/null)
check contains "$out" 'probe=stale age=27h'
out=$("$TOOL" --root "$REPO" status --json test-999 2>/dev/null)
check json_ok "$out"
check contains "$out" '"probe": {"state": "stale", "age_seconds": '
check contains "$out" '"conclusion": "success"'

# Never run is named, not read as fresh and not a crash: there is no run to
# age, so the JSON age is null.
: >"$FAKE_GH_RUN"
out=$("$TOOL" --root "$REPO" status test-999 2>/dev/null)
check contains "$out" 'probe=never age=-'
out=$("$TOOL" --root "$REPO" status --json test-999 2>/dev/null)
check json_ok "$out"
check contains "$out" '"probe": {"state": "never", "age_seconds": null'

# The table says the same beside its counts, and its stream's done object
# carries the same answer; --json carries it on every row, as it does root.
out=$("$TOOL" --root "$REPO" sessions 2>/dev/null)
check contains "$out" 'probe=never age=-'
out=$("$TOOL" --root "$REPO" sessions --json 2>/dev/null)
check json_ok "$out"
check contains "$out" '"probe": {"state": "never"'
out=$("$TOOL" --root "$REPO" sessions --json-lines 2>/dev/null)
check contains "$out" '"probe": {"state": "never"'
# The stream's file-only phases spend no network (#443): no call, and a null
# probe rather than an invented `never`.
: >"$GH_LOG"
out=$("$TOOL" --root "$REPO" sessions --json-lines --phases 1 2>/dev/null)
check test -z "$(cat "$GH_LOG")"
check contains "$out" '"probe": null'

# A gh that cannot answer prints no line and does not fail the read: the
# probe's health enriches the row, it is not required for one.
printf '%s\tsuccess\n' "$(probe_iso_ago 3600)" >"$FAKE_GH_RUN"
touch "$FAKE_GH_FAIL"
if out=$("$TOOL" --root "$REPO" status test-999 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -z "$(printf '%s\n' "$out" | grep '^probe=' || true)"
rm -f "$FAKE_GH_FAIL"

# ---- argument handling ----

check contains "$("$TOOL" --help 2>&1)" 'probe'
check contains "$("$TOOL" --root "$REPO" probe --help 2>&1)" 'probe [--json]'
if out=$("$TOOL" --root "$REPO" probe --bogus 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'probe: unsupported argument: --bogus'
