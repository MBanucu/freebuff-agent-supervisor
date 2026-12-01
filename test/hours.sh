#!/usr/bin/env bash
# Area: the remaining hour budget read from a live pane (#106).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# A clean inventory: this area reads whichever fb-* session is live, so a
# leftover session from another area would decide the unnamed case.
fake_clear
rm -f "$FAKE_DIR/pane_after_send"

# ---- the welcome panel wins over the footer ----
fake_session test-hours "$HOURS_PANEL_PANE"
if out=$("$TOOL" --root "$REPO" hours); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'hours=0/21'
check contains "$out" 'session=fb-test-hours'
check contains "$out" 'source=panel'
check grep -qE '^hours=0/21 session=fb-test-hours age=[0-9]+s source=panel$' <<<"$out"

# ---- a read never writes the ledger (#232) ----
printf 'ts=%s hours=2/21 source=panel session=fb-seed\n' \
    "$(($(date +%s) - 600))" >"$REPO/.supervisor-hours"
before=$(cksum <"$REPO/.supervisor-hours")
fake_session test-hours "$HOURS_PANEL_PANE"
if out=$("$TOOL" --root "$REPO" sessions --no-gh); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(cksum <"$REPO/.supervisor-hours")" = "$before"
# The live row still shows the pane's own reading, which the ledger lacks.
check contains "$out" '0/21'
rm -f "$REPO/.supervisor-hours"

# ---- the ledger cell is filled without a fork per row (#463) ----
# A real tree carries a ledger line, so every row `sessions` prints built its
# hours cell through a `$(...)` that held a second `$(hours_age_label ...)`:
# two process spawns a card, and the progressive page pays them before its
# first paint. The cell and its label are written into variables now. Where
# strace can trace, the check compares a 12-row read with a 2-row one, so a
# tool's own constant drops out and only a fork per row can fail it; where it
# cannot, the same fixture asks the reading those rows are built from, so the
# check counts on either machine.
for i in $(seq 1 12); do
    mkdir -p "$TMP/many-root/.worktrees/row-$i"
done
for i in 1 2; do
    mkdir -p "$TMP/few-root/.worktrees/row-$i"
done
printf 'ts=%s hours=5/21 source=footer session=fb-row-1\n' \
    "$(($(date +%s) - 120))" >"$TMP/many-root/.supervisor-hours"
cp "$TMP/many-root/.supervisor-hours" "$TMP/few-root/.supervisor-hours"
out=$("$TOOL" --root "$TMP/many-root" sessions --json-lines --phases 1)
if command -v strace >/dev/null 2>&1; then
    for root in many few; do
        strace -f -qq -e trace=clone,clone3,fork,vfork,execve \
            -o "$TMP/$root.trace" \
            "$TOOL" --root "$TMP/$root-root" sessions --json-lines --phases 1 \
            >/dev/null 2>&1 || true
    done
fi
if [ -s "$TMP/many.trace" ] && [ -s "$TMP/few.trace" ]; then
    # The count grows with the rows only when something forks a row, and the
    # cell forked twice: ten rows more were twenty spawns. A tool that spawns
    # more of its own costs the same on both roots, so the difference is what
    # is compared, and only a `clone(...)` line counts — an execve's arguments
    # carry the root's own path, which may spell `fork`.
    many=$(grep -cE '\b(clone|clone3|fork|vfork)\(' "$TMP/many.trace" || true)
    few=$(grep -cE '\b(clone|clone3|fork|vfork)\(' "$TMP/few.trace" || true)
    check test "$(( ${many:-0} - ${few:-0} ))" -lt 6
else
    check contains "$out" '"value": "5/21"'
fi

# ---- the footer fraction next to the model is the fallback ----
fake_session test-hours "$BANNER_IDLE_PANE"
if out=$("$TOOL" --root "$REPO" hours); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'hours=10/17'
check contains "$out" 'source=footer'

# ---- NAME picks that session, not just any live one ----
fake_add_session test-other
if out=$("$TOOL" --root "$REPO" hours test-other); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'session=fb-test-other'
check contains "$out" 'hours=10/17'

# ---- an age is the time since the pane last changed, not a fixed zero ----
fake_session test-hours "$BANNER_IDLE_PANE" "$(($(date +%s) - 600))"
if out=$("$TOOL" --root "$REPO" hours); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check grep -qE '^hours=10/17 session=fb-test-hours age=6[0-9][0-9]s source=footer$' <<<"$out"

# ---- a live pane that shows no fraction is unknown, never a guess ----
fake_session test-hours "$IDLE_PANE"
if out=$("$TOOL" --root "$REPO" hours); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'hours=unknown'
check contains "$out" 'session=fb-test-hours'
check contains "$out" 'source=none'

# ---- no live session: unknown with exit 2, and no session field ----
fake_clear
if out=$("$TOOL" --root "$REPO" hours); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check test "$out" = 'hours=unknown'

# A NAME naming a session that is not live is the same answer.
if out=$("$TOOL" --root "$REPO" hours test-gone); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check test "$out" = 'hours=unknown'

# ---- --json is the same fields as one object ----
fake_session test-hours "$BANNER_IDLE_PANE"
if out=$("$TOOL" --root "$REPO" hours --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"hours":"10/17"'
check contains "$out" '"session":"fb-test-hours"'
check contains "$out" '"source":"footer"'

# Without a live session the object carries nulls, not invented values.
fake_clear
if out=$("$TOOL" --root "$REPO" hours --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"hours":null'
check contains "$out" '"session":null'
check contains "$out" '"source":null'

# ---- argument handling ----
if out=$("$TOOL" --root "$REPO" hours --bogus 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'hours: unsupported argument: --bogus'
if out=$("$TOOL" --root "$REPO" hours a b 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'hours: at most one NAME'

# ---- the pane object keeps the account fields, null when unfetched ----
fake_session test-hours "$BANNER_IDLE_PANE"
if out=$("$TOOL" --root "$REPO" hours --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"remaining":null'
check contains "$out" '"limit":null'
check contains "$out" '"reset_at":null'

# ---- the account source (#124) ----
# The fake curl on PATH answers the API, and the token is read from the
# client's config root, which the harness points at $TMP.
mkdir -p "$FREEBUFF_CONFIG_DIR"
printf '{"default":{"authToken":"tok-abc","email":"dev@example.invalid"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
printf '%s\n' '{"freebucks":{"balance":25,"daily":{"limit":105,"spent":80,"remaining":25,"resetAt":"2026-11-27T23:00:00.000Z","resetTimeZone":"Europe/Berlin"},"wallet":{"balance":0,"monthlyBonus":0},"planId":null}}' \
    >"$FAKE_DIR/curl_body"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '0\n' >"$FAKE_DIR/curl_status"
rm -f "$REPO/.supervisor-hours"
fake_clear
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$out" = 'hours=5/21 reset=2026-11-27T23:00:00Z session=- source=account'
check grep -qF 'Authorization: Bearer tok-abc' "$FAKE_DIR/curl_args"
check grep -qF 'https://freebuff.com/api/web/freebuff-session' "$FAKE_DIR/curl_args"
# The account's answer is an observation like any other, so it enters the shared
# ledger every other reader uses (#384): a machine that has not launched since
# the refill would otherwise keep a pre-refill figure and print it as current.
check test -f "$REPO/.supervisor-hours"
check grep -qE '^ts=[0-9]+ hours=5/21 source=account session=-$' "$REPO/.supervisor-hours"
hours_ledger_before=$(cksum <"$REPO/.supervisor-hours")

if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"hours":"5/21"'
check contains "$out" '"session":null'
check contains "$out" '"remaining":25'
check contains "$out" '"limit":105'
check contains "$out" '"reset_at":"2026-11-27T23:00:00Z"'
check contains "$out" '"source":"account"'
# A second read inside the minute is throttled: reading the account is a network
# call, and polling must not append a line per call (#384).
check test "$(cksum <"$REPO/.supervisor-hours")" = "$hours_ledger_before"

# An empty remaining is exactly the refusal the pane shows as 0/21.
printf '%s\n' '{"freebucks":{"daily":{"limit":105,"spent":105,"remaining":0,"resetAt":"2026-11-28T23:00:00.000Z"}}}' \
    >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$out" = 'hours=0/21 reset=2026-11-28T23:00:00Z session=- source=account'

# The live answer is one line for the whole account (#153): the daily object
# first, then prices, wallets and per-model limits, several carrying a `limit`
# of their own, and a later `remaining`. Only the daily pair is the budget, so
# the last `limit` on the line cannot pair with the daily remaining.
printf '%s' '{"freebucks":{"balance":5,"daily":{"limit":105,"spent":0,"remaining":105,"resetAt":"2026-11-29T08:00:00.000Z","resetTimeZone":"Europe/Berlin"},"prices":{"fast":{"limit":6,"remaining":6},"smart":{"limit":6},"pro":{"limit":6}},"wallet":{"balance":0,"limit":6},"remaining":1056}}' \
    >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$out" = 'hours=21/21 reset=2026-11-29T08:00:00Z session=- source=account'

if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"hours":"21/21"'
check contains "$out" '"remaining":105'
check contains "$out" '"limit":105'

# A pair with remaining over limit is not a reading: the last `limit` on the
# line is not the daily one, so the figure is novalue rather than a mismatched
# pair in the display or start's zero-budget gate.
printf '%s' '{"freebucks":{"daily":{"limit":6,"spent":0,"remaining":105,"resetAt":"2026-11-29T08:00:00.000Z"},"prices":[{"limit":6}],"remaining":1056}}' \
    >"$FAKE_DIR/curl_body"
fake_clear
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check test "$out" = $'account=novalue\nhours=unknown'

if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"account":"novalue"'
check contains "$out" '"remaining":null'

# Without a daily object there is no budget to read: a lone remaining on the
# line is not it, and the whole-line grep this replaces is gone.
printf '%s' '{"freebucks":{"remaining":1056,"wallet":{"limit":6}}}' \
    >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check test "$out" = $'account=novalue\nhours=unknown'

# A rejected token is a named state, not an unknown figure, and a readable
# pane does not mask it.
: >"$FAKE_DIR/curl_body"
printf '401\n' >"$FAKE_DIR/curl_http"
printf '22\n' >"$FAKE_DIR/curl_status"
fake_session test-hours "$BANNER_IDLE_PANE"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'hours=unknown session=- source=account status=unauthorized'
check test -z "$(printf '%s\n' "$out" | grep -F 'source=footer' || true)"
check contains "$out" 'hint=log in again'

if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check json_ok "$out"
check contains "$out" '"status":"unauthorized"'
check contains "$out" '"source":"account"'
check contains "$out" '"remaining":null'

# A file with no default.authToken is said so and the pane is read instead,
# and no request is made at all.
printf '0\n' >"$FAKE_DIR/curl_status"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '{"default":{"email":"dev@example.invalid"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
: >"$FAKE_DIR/curl_args"
fake_session test-hours "$BANNER_IDLE_PANE"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'account=unconfigured'
check contains "$out" 'hours=10/17'
check contains "$out" 'source=footer'
check test -z "$(cat "$FAKE_DIR/curl_args")"

# A credentials path that is not a readable file is the same answer, and no
# live session leaves the budget unknown with the reason beside it.
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json"
mkdir -p "$FREEBUFF_CONFIG_DIR/credentials.json"
fake_clear
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" hours --source account); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check test "$out" = $'account=unconfigured\nhours=unknown'
check test -z "$(cat "$FAKE_DIR/curl_args")"
rmdir "$FREEBUFF_CONFIG_DIR/credentials.json"

# ---- an hours-empty launch leaves for a zero-hour model (#259) ----
# The account has nothing left, but the picker still lists a free promotional
# entry. The launch chooses it before the brief, names the choice, and sends;
# it does not spend a worktree only to stop on the overlay.
printf '{"default":{"authToken":"tok-abc"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
printf '%s\n' '{"freebucks":{"daily":{"limit":105,"spent":105,"remaining":0,"resetAt":"2026-11-28T23:00:00.000Z"}}}' \
    >"$FAKE_DIR/curl_body"
fake_clear
: >"$FAKE_DIR/ready"
printf '%s\n' "$MODEL_PROMO_PICKER_PANE" >"$FAKE_DIR/picker_pane"
printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
rm -f "$REPO/.supervisor-models"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" start --issue 1240 \
    --name test-empty --branch test/empty --title T --url U 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'hours=0/21'
check contains "$out" 'reset=2026-11-28T23:00:00Z'
check contains "$out" 'hours_empty=yes want=zero-hour'
check contains "$out" 'model=Solar Pro 4 price=free'
check contains "$out" 'started=yes'
check test -d "$REPO/.worktrees/test-empty"
check test -s "$FAKE_DIR/launch"
check test ! -e "$REPO/.worktrees/test-empty/.refusal"
rm -f "$REPO/.supervisor-models" "$FAKE_DIR/picker_pane" \
    "$FAKE_DIR/pane_after_model"

# --no-start launches nothing, so an empty account must not refuse it.
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" start --issue 1241 \
    --name test-empty-nostart --branch test/empty-nostart --title T --url U \
    --no-start --no-gh 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" "created=$REPO/.worktrees/test-empty-nostart"
check test -z "$(printf '%s\n' "$out" | grep -F 'refused=hours' || true)"

# --model skips the pre-flight: a free model spends no hours and the picker
# price is the only place that is known.
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" "$TOOL" --root "$REPO" start --issue 1242 \
    --name test-empty-model --branch test/empty-model --title T --url U \
    --model fast --ready-timeout 1 2>&1); then rc=0; else rc=$?; fi
check test -z "$(printf '%s\n' "$out" | grep -F 'refused=hours' || true)"
check test -d "$REPO/.worktrees/test-empty-model"

# ---- the paid-hour window behind reuse (#129) ----
# A session's hour starts at its first message, so the tool records it in
# .supervisor-hour when start proves the submission, and reads the account
# API's admittedAt/expiresAt first for a live session. The fake clock fixes
# "now", so the active/expired boundary is exact instead of a sleep.
REAL_DATE=$(command -v date)
mkdir -p "$TMP/clock-bin"
cat >"$TMP/clock-bin/date" <<FAKE
#!/usr/bin/env bash
if [ "\${1:-}" = '+%s' ]; then printf '%s\n' "\${FAKE_NOW:?}"; exit 0; fi
exec "$REAL_DATE" "\$@"
FAKE
chmod +x "$TMP/clock-bin/date"
iso_time() { date -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ'; }

# No token: the local record is the only source and no request is made.
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json" "$FAKE_DIR/curl_body"
fake_clear
mkdir -p "$REPO/.worktrees/test-hour"
printf 'Repo: owner/repo, Branch: `test/hour`\n' \
    >"$REPO/.worktrees/test-hour/.task.md"
HOUR_START=$(( $(date +%s) - 600 ))
HOUR_END=$((HOUR_START + 3600))
printf 'started_at=%s\nends_at=%s\n' \
    "$(iso_time "$HOUR_START")" "$(iso_time "$HOUR_END")" \
    >"$REPO/.worktrees/test-hour/.supervisor-hour"
fake_session test-hour "$IDLE_PANE"

# Active before the boundary: yes, with the local window.
out=$("$TOOL" --root "$REPO" status --no-gh --json test-hour)
check json_ok "$out"
check contains "$out" '"state": "active"'
check contains "$out" '"source": "local"'
check contains "$out" '"verdict": "yes"'
check grep -qE '"remaining_seconds": (29|30)[0-9][0-9]' <<<"$out"
check contains "$out" '"local": {"started_at": "'"$(iso_time "$HOUR_START")"'"'

out=$("$TOOL" --root "$REPO" status --no-gh test-hour)
check contains "$out" 'hour=active'
check contains "$out" 'source=local'
check contains "$out" 'reuse=yes remaining='

# The fake clock walks the same record across the boundary: still active one
# second before, expired one second after, with the same file.
if out=$(PATH="$TMP/clock-bin:$TMP/bin:$PATH" FAKE_NOW=$((HOUR_END - 1)) \
    "$TOOL" --root "$REPO" status --no-gh --json test-hour); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"state": "active"'
check contains "$out" '"remaining_seconds": 1'
if out=$(PATH="$TMP/clock-bin:$TMP/bin:$PATH" FAKE_NOW=$((HOUR_END + 1)) \
    "$TOOL" --root "$REPO" status --no-gh --json test-hour); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"state": "expired"'
check contains "$out" '"remaining_seconds": 0'
check contains "$out" '"verdict": "no"'
check contains "$out" '"reason": "expired"'
out=$(PATH="$TMP/clock-bin:$TMP/bin:$PATH" FAKE_NOW=$((HOUR_END + 1)) \
    "$TOOL" --root "$REPO" status --no-gh test-hour)
check contains "$out" 'hour=expired'
check contains "$out" 'reuse=no reason=expired'

# A live account answer is preferred: admittedAt/expiresAt, milliseconds
# dropped, the remaining seconds against the same fake clock.
printf '{"default":{"authToken":"tok-abc"}}\n' \
    >"$FREEBUFF_CONFIG_DIR/credentials.json"
printf '%s\n' '{"freebucks":{"daily":{"limit":105,"spent":80,"remaining":25,"resetAt":"2030-01-01T23:00:00.000Z"}},"session":{"status":"active","admittedAt":"2029-12-31T23:00:00.000Z","expiresAt":"2030-01-01T00:00:00.000Z","remainingMs":1234000}}' \
    >"$FAKE_DIR/curl_body"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '0\n' >"$FAKE_DIR/curl_status"
if out=$(PATH="$TMP/clock-bin:$TMP/account-bin:$TMP/bin:$PATH" \
    FAKE_NOW=1893454766 "$TOOL" --root "$REPO" status --no-gh --json test-hour); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"source": "account"'
check contains "$out" '"started_at": "2029-12-31T23:00:00Z"'
check contains "$out" '"ends_at": "2030-01-01T00:00:00Z"'
check contains "$out" '"remaining_seconds": 1234'
check contains "$out" '"state": "active"'
check contains "$out" '"verdict": "yes"'
check grep -qF 'Authorization: Bearer tok-abc' "$FAKE_DIR/curl_args"
# The local record is thousands of days away from the server's window, so both
# are reported instead of one being corrected.
check contains "$out" '"local": {"started_at": "'"$(iso_time "$HOUR_START")"'"'
check contains "$out" '"disagree": true'

# The server's window can also be expired, and then reuse is no.
printf '%s\n' '{"freebucks":{"daily":{"limit":105,"remaining":25}},"session":{"status":"active","admittedAt":"2029-12-31T23:00:00.000Z","expiresAt":"2029-12-31T23:59:00.000Z"}}' \
    >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/clock-bin:$TMP/account-bin:$TMP/bin:$PATH" \
    FAKE_NOW=1893456060 "$TOOL" --root "$REPO" status --no-gh --json test-hour); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$out" '"state": "expired"'
check contains "$out" '"source": "account"'
check contains "$out" '"verdict": "no"'
check contains "$out" '"reason": "expired"'

# A 200 with no session row keeps the local record rather than inventing one.
printf '%s\n' '{"freebucks":{"daily":{"limit":105,"remaining":25}}}' \
    >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" \
    "$TOOL" --root "$REPO" status --no-gh --json test-hour); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"source": "local"'
check contains "$out" '"state": "active"'

# A rejected token is not a window either: the local record still stands.
: >"$FAKE_DIR/curl_body"
printf '401\n' >"$FAKE_DIR/curl_http"
printf '22\n' >"$FAKE_DIR/curl_status"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" \
    "$TOOL" --root "$REPO" status --no-gh --json test-hour); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"source": "local"'
check contains "$out" '"state": "active"'

# Neither source: unknown, never active, and reuse says so.
rm -f "$REPO/.worktrees/test-hour/.supervisor-hour"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '0\n' >"$FAKE_DIR/curl_status"
: >"$FAKE_DIR/curl_body"
if out=$(PATH="$TMP/account-bin:$TMP/bin:$PATH" \
    "$TOOL" --root "$REPO" status --no-gh --json test-hour); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"state": "unknown"'
check contains "$out" '"started_at": null'
check contains "$out" '"ends_at": null'
check contains "$out" '"verdict": "unknown"'
check contains "$out" '"reason": "no-record"'
check contains "$out" '"local": null'
out=$("$TOOL" --root "$REPO" status --no-gh test-hour)
check contains "$out" 'hour=unknown'
check contains "$out" 'reuse=unknown reason=no-record'

# sessions --json carries the same hour object per row; it does not borrow the
# account answer while there is more than one live session.
printf 'started_at=%s\nends_at=%s\n' \
    "$(iso_time "$HOUR_START")" "$(iso_time "$HOUR_END")" \
    >"$REPO/.worktrees/test-hour/.supervisor-hour"
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json"
fake_session test-hour "$IDLE_PANE"
if out=$("$TOOL" --root "$REPO" sessions --no-gh --json); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"name": "test-hour"'
check contains "$out" '"hour": {"started_at": "'"$(iso_time "$HOUR_START")"'"'
check contains "$out" '"state": "active"'
check contains "$out" '"source": "local"'

# start records the window only once the first submission is proven.
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
fake_clear
if PATH="$TMP/bin:$PATH" launch_brief test-hour-start 1301 --no-gh \
    >"$TMP/start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
HOUR_WT="$REPO/.worktrees/test-hour-start"
check test -f "$HOUR_WT/.supervisor-hour"
REC_START=$(sed -n 's/^started_epoch=//p' "$HOUR_WT/.supervisor-hour")
REC_END=$(sed -n 's/^ends_epoch=//p' "$HOUR_WT/.supervisor-hour")
check test "$((REC_END - REC_START))" -eq 3600
check test -n "$(sed -n 's/^started_at=//p' "$HOUR_WT/.supervisor-hour")"
check test -n "$(sed -n 's/^ends_at=//p' "$HOUR_WT/.supervisor-hour")"
check contains "$(cat "$TMP/start.out")" 'hour_started_at='
check contains "$(cat "$HOUR_WT/.supervisor.log")" 'hour=started_at='
# The record is excluded like the other run evidence, so it cannot make the
# worktree dirty.
check contains "$(cat "$REPO/.git/info/exclude")" '.supervisor-hour'
if out=$("$TOOL" --root "$REPO" status --no-gh --json test-hour-start); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" '"source": "local"'
check contains "$out" '"state": "active"'
check contains "$out" '"verdict": "yes"'
check contains "$out" '"dirty": false'

# Leave the later areas with no token and no lying curl answer.
rm -f "$FREEBUFF_CONFIG_DIR/credentials.json" "$FAKE_DIR/curl_body"
printf '200\n' >"$FAKE_DIR/curl_http"
printf '0\n' >"$FAKE_DIR/curl_status"
fake_clear
