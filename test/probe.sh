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

# ---- argument handling ----

check contains "$("$TOOL" --help 2>&1)" 'probe'
check contains "$("$TOOL" --root "$REPO" probe --help 2>&1)" 'probe [--json]'
if out=$("$TOOL" --root "$REPO" probe --bogus 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'probe: unsupported argument: --bogus'
