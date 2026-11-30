#!/usr/bin/env bash
# Area: the model picker (#125). `start --model` chooses the model before the
# brief is typed, so a launch cannot quietly land on a model whose hour costs
# two. The fake tmux answers /model with the captured picker, moves the `›`
# marker on an arrow key and shows the pane after the choice; every check
# reads what start did with those keys.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# The usage text is static: one launch answers this area's help checks, and a
# second launch would print the same block (#221).
help=$(bash "$TOOL" --help 2>&1)

PATH="$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
# test/hours.sh leaves a token in the shared config root. A launch that reads
# the account would then reach the real API from this area, so it starts with
# no token; only the account checks below write one back, and only for the
# commands that run with the fake curl on PATH.
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json"
# The observed-cost set is shared through $REPO; another area's leak would
# make an automatic launch pick a different model here.
rm -f "$REPO/.supervisor-models"
rm -f "$FAKE_DIR/ready_after" "$FAKE_DIR/raw_after" "$FAKE_DIR/pane_after_send" \
    "$FAKE_DIR/fast_sleep" "$FAKE_DIR/picker_open" "$FAKE_DIR/picker_pane" \
    "$FAKE_DIR/pane_after_model" "$FAKE_DIR/last_text"
: >"$FAKE_DIR/ready"

# The real sleeps in this area would only pay for polls: a picker that opens
# on the first check and a walk of a few keys are both counted, not timed.
# $REAL_SLEEP comes from test/lib.sh, resolved before this wrapper existed.
cat >"$TMP/bin/sleep" <<FAKE
#!/usr/bin/env bash
if [ -f "\${FAKE_TMUX_DIR:?}/fast_sleep" ]; then exit 0; fi
exec "$REAL_SLEEP" "\$@"
FAKE
chmod +x "$TMP/bin/sleep"
: >"$FAKE_DIR/fast_sleep"

pane_hours() {
    # pane_hours FILE N/M: the account usage a picker frame draws above its
    # list. A launch is gated on it when the account cannot be read (#133).
    sed -E "s|[0-9]+/[0-9]+ hours remaining|$2 hours remaining|" "$1" >"$1.tmp"
    mv "$1.tmp" "$1"
}

picker_on() {
    printf '%s\n' "$MODEL_PICKER_PANE" >"$FAKE_DIR/picker_pane"
    printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
    # The captured frame draws `1/21`, which the priced entries below do not
    # fit; a budget they do fit keeps these checks about the walk and the
    # price, and the refusal section sets the small one on purpose.
    pane_hours "$FAKE_DIR/picker_pane" 5/21
}

picker_off() {
    rm -f "$FAKE_DIR/picker_pane" "$FAKE_DIR/pane_after_model" \
        "$FAKE_DIR/picker_open" "$FAKE_DIR/last_text"
}

picker_select() {
    # picker_select NAME: draw the picker with the `›` marker on NAME, so a
    # check can make the walk start anywhere in the list. The row's closing
    # border is also `│`, so the name is cut from the opening border only.
    printf '%s\n' "$MODEL_PICKER_PANE" | awk -v want="$1" '
        /│/ && /•/ {
            name = $0
            sub(/^[^│]*│[[:space:]]*(›[[:space:]]*)?/, "", name)
            sub(/[[:space:]]*•.*$/, "", name)
            gsub(/^ +| +$/, "", name)
            sub(/│ › /, "│   ")
            if (name == want) sub(/│   /, "│ › ")
        }
        { print }' >"$FAKE_DIR/picker_pane"
}

fresh() {
    # fresh: one launch from the idle pane with nothing recorded
    fake_clear
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/killed"
}

brief_not_sent() {
    ! grep -qF 'Read the file .task.md' "$FAKE_DIR/sent" 2>/dev/null
}

# ---- the flag itself ----

out=$(bash "$TOOL" --root "$REPO" start --issue 1101 --name test-model-dry \
    --branch test/model-dry --title T --url U --model fast --dry-run)
check contains "$out" 'model=fast'
check test ! -e "$REPO/.worktrees/test-model-dry"
check contains "$help" '--model NAME'

if bash "$TOOL" --root "$REPO" start --issue 1101 --name test-model-empty \
    --branch test/model-empty --title T --url U --model '' --dry-run \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" '--model must name a model'
check test ! -e "$REPO/.worktrees/test-model-empty"

# --no-start launches no session, so there is nothing to switch; saying so
# beats a worktree that looks as if a model were already chosen.
out=$(bash "$TOOL" --root "$REPO" start --issue 1102 --name test-model-nostart \
    --branch test/model-nostart --title T --url U --model fast --no-start)
check contains "$out" 'model=fast applied=no'
check test -d "$REPO/.worktrees/test-model-nostart"

# ---- a model the picker prices at no hours ----

picker_on
fresh
if bash "$TOOL" --root "$REPO" start --issue 1103 --name test-model-fast \
    --branch test/model-fast --title T --url U --model fast \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'model=DeepSeek V4.1 Flash Fast price=free'
check contains "$out" 'sent=yes'
check contains "$out" 'started=yes'
check grep -qF '/model' "$FAKE_DIR/sent"
check contains "$(cat "$REPO/.worktrees/test-model-fast/.supervisor.log")" \
    'model=DeepSeek V4.1 Flash Fast price=free'
# Choosing a model is a step before the brief, not a replacement for it.
check grep -qF 'Read the file .task.md' "$FAKE_DIR/sent"

# ---- a promotional entry, which draws no bullet (#271) ----

# The box draws `Solar Pro 4 · Upstage flagship · Promotional`: no `•`, so the
# entry used to be dropped and `--model 'Solar Pro 4'` refused while the marker
# sat on the name. These are the zero-hour models an empty account needs.
printf '%s\n' "$MODEL_PROMO_PICKER_PANE" >"$FAKE_DIR/picker_pane"
printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
pane_hours "$FAKE_DIR/picker_pane" 5/21
fresh
if bash "$TOOL" --root "$REPO" start --issue 1118 --name test-model-promo \
    --branch test/model-promo --title T --url U --model 'Solar Pro 4' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'model=Solar Pro 4 price=free'
check contains "$out" 'sent=yes'
check contains "$(cat "$REPO/.worktrees/test-model-promo/.supervisor.log")" \
    'model=Solar Pro 4 price=free'
# The promotional line is the price the frame draws, not a name.
check test -z "$(printf '%s\n' "$out" | grep -F 'Promotional' || true)"
# Back to the standard frame, which the sections below start from.
picker_on

# ---- a model the picker prices at two hours ----

fresh
if bash "$TOOL" --root "$REPO" start --issue 1104 --name test-model-two \
    --branch test/model-two --title T --url U --model 'DeepSeek V4.1 Flash' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'model=DeepSeek V4.1 Flash price=2x'
# An exact name wins over the longer name that contains it, and the marker
# started on the first entry, so reaching the second took one Down.
check grep -q 'Down' "$FAKE_DIR/sent"

# ---- a model the remaining hours cannot pay for (#133) ----
# The account answers with its rate table: one `key:units` pair per model,
# where an hour on it costs units/5. With one hour left and a model at two,
# the launch refuses before the brief is typed, with the entries that fit,
# instead of spending a submit to be told by the vendor's hours overlay.
account_on() {
    # account_on REMAINING PRICES_JSON: the account's answer for one command
    printf '{"default":{"authToken":"tok-133"}}\n' \
        >"$FREEBUFF_CONFIG_DIR/credentials.json"
    printf '{"freebucks":{"daily":{"limit":105,"spent":100,"remaining":%s,"resetAt":"2026-11-29T08:00:00.000Z"},"prices":%s}}\n' \
        "$1" "$2" >"$FAKE_DIR/curl_body"
    printf '200\n' >"$FAKE_DIR/curl_http"
    printf '0\n' >"$FAKE_DIR/curl_status"
}

account_off() {
    # account_off: back to a machine the account cannot be read from
    rm -f "$FREEBUFF_CONFIG_DIR/credentials.json"
    : >"$FAKE_DIR/curl_body"
}

account_path="$TMP/account-bin:$TMP/bin:$PATH"

picker_on
pane_hours "$FAKE_DIR/picker_pane" 1/21
account_on 5 '{"fbc/deepseek-v4-flash":10,"deepseek/deepseek-v4-flash-free":0}'
fresh
if PATH="$account_path" bash "$TOOL" --root "$REPO" start --issue 1115 \
    --name test-model-hours --branch test/model-hours --title T --url U \
    --model 'DeepSeek V4.1 Flash' >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" 'refused=hours'
check contains "$out" 'hours=1/21'
check contains "$out" 'model_hours=2 remaining=1 source=account'
# The hint is the shortlist the budget can pay for, read from the frame.
check contains "$out" 'hint=launch one of: DeepSeek V4.1 Flash Fast, GPT-6 Luna'
check contains "$out" 'sent=no'
check brief_not_sent
check grep -qxF 'fb-test-model-hours' "$FAKE_DIR/killed"
check test -d "$REPO/.worktrees/test-model-hours"

# A model that spends no hour budget passes the same budget.
fresh
if PATH="$account_path" bash "$TOOL" --root "$REPO" start --issue 1116 \
    --name test-model-hours-free --branch test/model-hours-free --title T --url U \
    --model fast >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'model=DeepSeek V4.1 Flash Fast price=free'
check contains "$out" 'sent=yes'
check test -z "$(printf '%s\n' "$out" | grep -F 'refused=hours' || true)"

# No account to ask: the picker frame carries the account usage itself, so
# the same budget and the same refusal come from the pane.
account_off
fresh
if bash "$TOOL" --root "$REPO" start --issue 1117 \
    --name test-model-hours-pane --branch test/model-hours-pane --title T --url U \
    --model 'DeepSeek V4.1 Flash' >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" 'refused=hours'
check contains "$out" 'hours=1/21'
check contains "$out" 'model_hours=2 remaining=1 source=pane'
check brief_not_sent
check grep -qxF 'fb-test-model-hours-pane' "$FAKE_DIR/killed"

# ---- the walk follows the marker and reverses at an end ----

picker_select 'GPT-6 Luna'
fresh
if bash "$TOOL" --root "$REPO" start --issue 1105 --name test-model-up \
    --branch test/model-up --title T --url U --model fast \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/start.out")" 'model=DeepSeek V4.1 Flash Fast price=free'
check grep -q 'Up' "$FAKE_DIR/sent"

# ---- a name that is ambiguous or unknown sends no brief ----

picker_on
fresh
if bash "$TOOL" --root "$REPO" start --issue 1106 --name test-model-ambig \
    --branch test/model-ambig --title T --url U --model flash \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" 'matches 2 models'
check contains "$out" 'model_want=flash'
check contains "$out" 'sent=no'
check test -d "$REPO/.worktrees/test-model-ambig"
check grep -qxF 'fb-test-model-ambig' "$FAKE_DIR/killed"
check contains "$(cat "$REPO/.worktrees/test-model-ambig/.supervisor.log")" \
    'model=no want=flash reason=resolve'
check brief_not_sent

fresh
if bash "$TOOL" --root "$REPO" start --issue 1107 --name test-model-none \
    --branch test/model-none --title T --url U --model gpt-9 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" "no model matches 'gpt-9'"
# The error lists what the picker did offer, so a typo is fixable from it.
check contains "$out" 'DeepSeek V4.1 Flash Fast'
check brief_not_sent

# ---- a picker that never opens stops the launch ----

picker_off
fresh
if bash "$TOOL" --root "$REPO" start --issue 1108 --name test-model-nopicker \
    --branch test/model-nopicker --title T --url U --model fast \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" '/model did not open the picker'
check grep -qxF 'fb-test-model-nopicker' "$FAKE_DIR/killed"
check contains "$(cat "$REPO/.worktrees/test-model-nopicker/.supervisor.log")" \
    'model=no want=fast reason=picker-timeout'
check brief_not_sent

# ---- a model below the fold is reachable ----

# The frame draws one page, so the name is absent from it: the search has to
# scroll the list before it can say so, and then walk the marker onto it.
picker_on
printf '%s\n' "$MODEL_PICKER_SCROLLED_PANE" >"$FAKE_DIR/picker_next_pane"
fresh
if bash "$TOOL" --root "$REPO" start --issue 1109 --name test-model-scroll \
    --branch test/model-scroll --title T --url U --model gpt-5.5 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'model=GPT-5.5 price=daily'
check contains "$out" 'sent=yes'
rm -f "$FAKE_DIR/picker_next_pane"

# ---- models: the list, from the picker the client already has ----

check contains "$help" 'models [NAME]'
picker_on
fake_session test-999 "$IDLE_PANE"
rm -f "$FAKE_DIR/picker_open" "$FAKE_DIR/picker_next_pane"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
if bash "$TOOL" --root "$REPO" models >"$TMP/models.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/models.out")
check contains "$out" 'model=DeepSeek V4.1 Flash Fast hours=free'
check contains "$out" 'model=DeepSeek V4.1 Flash hours=2x'
check contains "$out" 'models=3 session=fb-test-999'
# The picker is closed again and the session is left standing.
check grep -qxF 'fb-test-999' "$FAKE_DIR/escaped"
check grep -qxF 'fb-test-999' "$FAKE_DIR/session"
check contains "$(cat "$FAKE_DIR/pane")" 'Enter a coding task'

printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
if bash "$TOOL" --root "$REPO" models test-999 --json \
    >"$TMP/models.json" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$(cat "$TMP/models.json")"
check contains "$(cat "$TMP/models.json")" '"count": 3'
check contains "$(cat "$TMP/models.json")" '"hours": "free"'
check contains "$(cat "$TMP/models.json")" '"price": "2x · May use data for AI training"'

# --free is the shortlist a launch picks from when hours are short: only the
# entries whose price line carries no hour multiplier (#136).
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
if bash "$TOOL" --root "$REPO" models test-999 --free >"$TMP/models.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/models.out")
check contains "$out" 'model=DeepSeek V4.1 Flash Fast hours=free'
check test -z "$(printf '%s\n' "$out" | grep 'hours=2x' || true)"
check test -z "$(printf '%s\n' "$out" | grep 'hours=paid' || true)"
check contains "$out" 'models=1 session=fb-test-999'
check contains "$help" '--free'

# A turn in flight, and a session with no picker to read, get no keys at all.
fake_session test-999 "$BUSY_PANE"
if bash "$TOOL" --root "$REPO" models >"$TMP/models.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/models.out")" 'is working'
check test ! -s "$FAKE_DIR/sent"

fake_clear
if bash "$TOOL" --root "$REPO" models >"$TMP/models.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/models.out")" 'no live fb-* session'

# ---- models --source account: the catalog and prices from the API (#135) ----

# The fake curl on PATH answers the account's own body: the catalog maps a
# model id to its display name, `freebucks.prices` prices it in Freebucks
# (five to the hour) and `rateLimitsByModel` carries the per-day pool. The
# pane is not touched at all, so no session is needed.
mkdir -p "$FREEBUFF_CONFIG_DIR"
printf '{"default":{"authToken":"tok-abc","email":"dev@example.invalid"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
ACCOUNT_MODELS_BODY='{"accessTier":"full","catalog":{"deepseek/deepseek-v4-1-flash-fast":"DeepSeek V4.1 Flash Fast","deepseek/deepseek-v4-1-flash":"DeepSeek V4.1 Flash","openai/gpt-6-luna":"GPT-6 Luna","openai/gpt-6-1-terra":"GPT-6.1 Terra"},"freebucks":{"daily":{"limit":105,"spent":0,"remaining":105,"resetAt":"2026-11-29T08:00:00.000Z"},"prices":{"deepseek/deepseek-v4-1-flash-fast":0,"deepseek/deepseek-v4-1-flash":10}},"rateLimitsByModel":{"openai/gpt-6-1-terra":{"limit":2,"recentCount":1,"resetAt":"2026-11-29T08:00:00.000Z","period":"pacific_day"}}}'
account_up() {
    # account_up: the fake curl answers 200 with the catalog body
    printf '%s\n' "$ACCOUNT_MODELS_BODY" >"$FAKE_DIR/curl_body"
    printf '200\n' >"$FAKE_DIR/curl_http"
    printf '0\n' >"$FAKE_DIR/curl_status"
    : >"$FAKE_DIR/curl_args"
}

account_up
fake_clear
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'model=DeepSeek V4.1 Flash Fast hours=free'
check contains "$out" 'model=DeepSeek V4.1 Flash hours=2x'
check contains "$out" 'model=GPT-6 Luna hours=paid'
check contains "$out" 'model=GPT-6.1 Terra hours=daily'
check contains "$out" 'models=4 free=1 session=- source=account'
# One request, with the client's token, to the account's own route.
check grep -qF 'Authorization: Bearer tok-abc' "$FAKE_DIR/curl_args"
check grep -qF 'https://freebuff.com/api/web/freebuff-session' "$FAKE_DIR/curl_args"
check test "$(wc -l <"$FAKE_DIR/curl_args")" -eq 1
check test ! -s "$FAKE_DIR/sent"

# --free is the same shortlist as the pane source, counted after the filter.
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account --free); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$out" = $'model=DeepSeek V4.1 Flash Fast hours=free\nmodels=1 free=1 session=- source=account'

# --json carries the source, the free count and each pool the account gave.
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"session": null'
check contains "$out" '"count": 4'
check contains "$out" '"free": 1'
check contains "$out" '"source": "account"'
check contains "$out" '"daily": {"recent_count": 1, "limit": 2, "reset_at": "2026-11-29T08:00:00Z"}'
check contains "$out" '"daily": null'

# The live answer carries no `catalog` (checked 2026-11-28): the model data is
# `freebucks.prices` and `rateLimitsByModel`, both keyed by id, so there the id
# is the name. This body must answer from the account, not read as `novalue`
# and fall through to a pane it cannot use.
ACCOUNT_MODELS_LIVE='{"accessTier":"full","freebucks":{"prices":{"deepseek/deepseek-v4-flash":0,"google/gemini-4-argon":250}},"rateLimitsByModel":{"google/gemini-4-argon":{"model":"google/gemini-4-argon","limit":2,"recentCount":1,"resetAt":"2026-11-29T08:00:00.000Z"},"openai/gpt-6-luna":{"model":"openai/gpt-6-luna","limit":3,"recentCount":0,"resetAt":"2026-11-29T08:00:00.000Z"}}}'
printf '%s\n' "$ACCOUNT_MODELS_LIVE" >"$FAKE_DIR/curl_body"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '0\n' >"$FAKE_DIR/curl_status"
: >"$FAKE_DIR/sent"
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'model=deepseek/deepseek-v4-flash hours=free'
check contains "$out" 'model=google/gemini-4-argon hours=50x'
check contains "$out" 'model=openai/gpt-6-luna hours=daily'
check contains "$out" 'models=3 free=1 session=- source=account'
# one row per id: the pool repeats an id the price already listed
check test "$(printf '%s\n' "$out" | grep -c '^model=' || true)" -eq 3
# no pane and no session needed, so no key was sent
check test ! -s "$FAKE_DIR/sent"
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"name": "deepseek/deepseek-v4-flash"'
check contains "$out" '"name": "openai/gpt-6-luna"'
check contains "$out" '"daily": {"recent_count": 0, "limit": 3, "reset_at": "2026-11-29T08:00:00Z"}'

# A rejected token is a named state, not an unknown list, and the pane does
# not mask it.
fake_session test-999 "$IDLE_PANE"
: >"$FAKE_DIR/curl_body"
printf '401\n' >"$FAKE_DIR/curl_http"
printf '22\n' >"$FAKE_DIR/curl_status"
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'model=none session=- source=account status=unauthorized'
check contains "$out" 'hint=log in again'
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"status": "unauthorized"'
check contains "$out" '"models": []'

# No verdict from the server (a timeout) names the state and lets the pane
# answer, which is the default source.
account_up
rm -f "$FAKE_DIR/curl_body"
printf '28\n' >"$FAKE_DIR/curl_status"
picker_on
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
fake_session test-999 "$IDLE_PANE"
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'account=request'
check contains "$out" 'model=DeepSeek V4.1 Flash Fast hours=free'
check contains "$out" 'models=3 session=fb-test-999'

# A tokenless credentials file makes no request at all, and the pane answers.
printf '{"default":{"email":"dev@example.invalid"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
: >"$FAKE_DIR/curl_args"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
fake_session test-999 "$IDLE_PANE"
if out=$(PATH="$TMP/account-bin:$PATH" bash "$TOOL" --root "$REPO" \
    models --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'account=unconfigured'
check contains "$out" 'models=3 session=fb-test-999'
check test -z "$(cat "$FAKE_DIR/curl_args")"

# --source account is a whole-account answer: a NAME is a pane argument.
if out=$(bash "$TOOL" --root "$REPO" models test-999 --source account 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'models: --source account needs no NAME'
if out=$(bash "$TOOL" --root "$REPO" models --source bogus 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'models: --source must be pane or account'
check contains "$help" '--source pane|account'
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json" "$FAKE_DIR/curl_body" \
    "$FAKE_DIR/curl_http" "$FAKE_DIR/curl_status"

# ---- an observed cost outranks the picker's own free line (#259) ----

picker_charged() {
    # picker_charged: the frame lists `DeepSeek V4.1 Flash Efficient` as a free
    # promotional entry, though the account refused an hour on it.
    printf '%s\n' "$MODEL_CHARGED_PICKER_PANE" >"$FAKE_DIR/picker_pane"
    printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
    pane_hours "$FAKE_DIR/picker_pane" 5/21
}

picker_charged
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
pane_corpus_fixture hours-refused >"$FAKE_DIR/pane_after_send"
fresh
if bash "$TOOL" --root "$REPO" start --issue 1119 --name test-model-cost \
    --branch test/model-cost --title T --url U --model efficient \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'hours=left'
check contains "$out" 'from=DeepSeek V4.1 Flash Efficient'
check contains "$out" 'to=Solar Pro 4'
check contains "$out" 'switched=yes sent=yes proof=turn-began'
check contains "$out" 'started=yes'
check test ! -e "$REPO/.worktrees/test-model-cost/.refusal"
check test "$(awk -F'\t' '$2 == "DeepSeek V4.1 Flash Efficient" && $4 == "costs" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
check test "$(awk -F'\t' '$2 == "Solar Pro 4" && $4 == "free" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
check contains "$(cat "$REPO/.supervisor-transitions.jsonl")" '"evidence":"hours-refusal"'
check contains "$(cat "$REPO/.supervisor-transitions.jsonl")" '"model":"DeepSeek V4.1 Flash Efficient"'
# The refused brief was typed again on the new model, not abandoned.
check test "$(grep -cF 'Read the file .task.md' "$FAKE_DIR/sent")" -eq 2

# The next launch prefers the model that proved free and skips the one the
# refusal taught the set to distrust, even though its picker line still says
# free.
picker_charged
rm -f "$FAKE_DIR/pane_after_escape" "$FAKE_DIR/pane_after_send"
fresh
if bash "$TOOL" --root "$REPO" start --issue 1120 --name test-model-cost-next \
    --branch test/model-cost-next --title T --url U \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/start.out")
check contains "$out" 'model=Solar Pro 4 price=free'
check contains "$out" 'source=remembered'
check contains "$out" 'started=yes'
check test -z "$(printf '%s\n' "$out" | grep -F 'model=DeepSeek V4.1 Flash Efficient' || true)"

# ---- every walk step is verified, so an overshoot selects nothing ----

picker_on
printf '2\n' >"$FAKE_DIR/picker_skip"
fresh
if bash "$TOOL" --root "$REPO" start --issue 1121 --name test-model-skip \
    --branch test/model-skip --title T --url U --model 'DeepSeek V4.1 Flash' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" 'selection-moved'
check contains "$out" "moved to 'GPT-6 Luna'"
check contains "$(cat "$REPO/.worktrees/test-model-skip/.supervisor.log")" \
    'reason=selection-moved'
# One Enter opened /model; no second Enter selected the overshot entry.
check test "$(grep -cF 'C-m' "$FAKE_DIR/sent")" -eq 1
check brief_not_sent
rm -f "$FAKE_DIR/picker_skip"

# ---- a Paid plan is never selected, even when --model names it ----

picker_on
fresh
if bash "$TOOL" --root "$REPO" start --issue 1122 --name test-model-paid \
    --branch test/model-paid --title T --url U --model 'GPT-6 Luna' \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
out=$(cat "$TMP/start.out")
check contains "$out" 'Paid plan'
check contains "$out" 'could not choose model'
check contains "$(cat "$REPO/.worktrees/test-model-paid/.supervisor.log")" \
    'reason=paid-plan'
check test "$(grep -cF 'C-m' "$FAKE_DIR/sent")" -eq 1
check brief_not_sent
rm -f "$REPO/.supervisor-models"

# ---- the client's model key: switched under a lock, then put back (#134) ----

# The switch is the picker's Enter, which writes freebuffModelKey in the one
# settings.json every launch shares. A launch must not leave it on its own
# choice, or the next session that passes no --model runs — and bills — this
# one's model.
SETTINGS="$FREEBUFF_CONFIG_DIR/settings.json"
seed_key() {
    # seed_key VALUE: the client's config as it stands before a launch
    printf '{\n  "mode": "DEFAULT",\n  "adsEnabled": true,\n  "freebuffModelKey": "%s"\n}\n' \
        "$1" >"$SETTINGS"
}
key_now() {
    # key_now: the model key the config carries right now, empty when none
    sed -nE 's/^[[:space:]]*"freebuffModelKey"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' \
        "$SETTINGS" 2>/dev/null | head -n 1 || true
}

picker_on
seed_key m-keep
fresh
if bash "$TOOL" --root "$REPO" start --issue 1110 --name test-key-keep \
    --branch test/key-keep --title T --url U --model fast \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
key_log="$REPO/.worktrees/test-key-keep/.supervisor.log"
check contains "$(cat "$key_log")" 'model_key=before value=m-keep'
# The picker did move the key during the switch, so putting it back is a real
# write and not a no-op the check could pass by accident.
check contains "$(cat "$key_log")" 'model_key=set value=m-test-deepseek-v4-1-flash-fast'
check test "$(key_now)" = m-keep
check contains "$(cat "$key_log")" 'model_key=restored value=m-keep'

# A launch that switched and then failed before the send was proven must put
# the key back too: no brief ran, so nothing may keep its model.
seed_key m-keep
picker_on
fresh
printf '%s\n' "$SWALLOWED_PANE" >"$FAKE_DIR/pane_after_send"
if bash "$TOOL" --root "$REPO" start --issue 1111 --name test-key-unsent \
    --branch test/key-unsent --title T --url U --model fast --submit-timeout 2 \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/start.out")" 'sent=no'
check test "$(key_now)" = m-keep
check contains "$(cat "$REPO/.worktrees/test-key-unsent/.supervisor.log")" \
    'model_key=restored value=m-keep'
rm -f "$FAKE_DIR/pane_after_send"

# A config with no key gets the line removed again, and the file stays valid
# JSON: the key is the object's last member, so its comma goes with it.
printf '{\n  "mode": "DEFAULT",\n  "adsEnabled": true\n}\n' >"$SETTINGS"
picker_on
fresh
if bash "$TOOL" --root "$REPO" start --issue 1112 --name test-key-none \
    --branch test/key-none --title T --url U --model fast \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$REPO/.worktrees/test-key-none/.supervisor.log")" \
    'model_key=before value=none'
check test -z "$(key_now)"
check json_ok "$(cat "$SETTINGS")"
check contains "$(cat "$SETTINGS")" '"mode": "DEFAULT"'

# ---- two overlapping switches cannot interleave (#134) ----

fake_lane() {
    # fake_lane DIR: a fake tmux of its own, so two launches can run at once
    local d=$1
    printf '%s\n' "$IDLE_PANE" >"$d/pane"
    : >"$d/session"
    : >"$d/killed"
    : >"$d/sent"
    : >"$d/launch"
    : >"$d/tty"
    : >"$d/escaped"
    : >"$d/ready"
    printf '%s\n' "$MODEL_PICKER_PANE" >"$d/picker_pane"
    pane_hours "$d/picker_pane" 5/21
    printf '%s\n' "$MODEL_AFTER_PANE" >"$d/pane_after_model"
    printf '%s\n' "$TURN_PANE" >"$d/turn_pane"
}

seed_key m-keep
mkdir -p "$TMP/fake-a" "$TMP/fake-b"
fake_lane "$TMP/fake-a"
fake_lane "$TMP/fake-b"
# A walks the picker with real polls and its accepted send is held, so its
# window stays open long enough for B to arrive inside it even on a busy
# machine; B is only waiting, so it does not need to pay for the polls.
: >"$TMP/fake-b/fast_sleep"
printf '6\n' >"$TMP/fake-a/send_hold"
FAKE_TMUX_DIR="$TMP/fake-a" bash "$TOOL" --root "$REPO" start --issue 1113 \
    --name test-key-a --branch test/key-a --title T --url U --model fast \
    >"$TMP/a.out" 2>&1 &
a_pid=$!
# B starts only once A's switch is written, so a second snapshot taken here
# would read A's key instead of the one A found if the two interleaved. The
# bound is generous: the assertion is that A wrote the key, not how fast.
i=0
while [ "$i" -lt 600 ] && [ "$(key_now)" = m-keep ]; do
    "$REAL_SLEEP" 0.1
    i=$((i + 1))
done
check test "$(key_now)" != m-keep
if FAKE_TMUX_DIR="$TMP/fake-b" bash "$TOOL" --root "$REPO" start --issue 1114 \
    --name test-key-b --branch test/key-b --title T --url U \
    --model 'DeepSeek V4.1 Flash' >"$TMP/b.out" 2>&1; then rc=0; else rc=$?; fi
check wait "$a_pid"
check test "$rc" -eq 0
check contains "$(cat "$REPO/.worktrees/test-key-b/.supervisor.log")" \
    'model_key=before value=m-keep'
check contains "$(cat "$REPO/.worktrees/test-key-a/.supervisor.log")" \
    'model_key=restored value=m-keep'
check test "$(key_now)" = m-keep
check test ! -d "$FREEBUFF_CONFIG_DIR/.supervisor-model.lock"
