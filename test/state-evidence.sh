#!/usr/bin/env bash
# Area: the completion result file, state classification, --explain and the
# terminal-idle rule (#57).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# No session and no result: this area starts from a settled worktree.
[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
rm -f "$WT/.agent-result" "$WT/.refusal"
fake_clear

# ---- completion result file (#2) ----

out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=unknown'

printf 'state=done\npr=https://example.test/pr/1\ncommit=abc1234\ntests=ok 12 checks\n' \
    >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=done'
check contains "$out" 'result_pr=https://example.test/pr/1'
check contains "$out" 'result_commit=abc1234'
check contains "$out" 'result_tests=ok 12 checks'
check test -z "$(git -C "$WT" status --short)"
# A done is checked against the worktree's own branch (#310). abc1234 is no
# commit this repository has, and the empty worktree has made none at all:
# the base commit is the point it left main, which is the fabricated case.
check contains "$out" 'result_check=commit-not-on-branch'
check contains "$out" 'reason=commit abc1234 is not an ancestor of the branch tip'
base_sha=$(git -C "$WT" merge-base HEAD main || true)
printf 'state=done\npr=none\ncommit=%s\n' "${base_sha:0:7}" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=done'
check contains "$out" 'result_check=commit-is-base'
# A commit the branch really made passes, and the JSON carries the verdict.
printf 'own work\n' >"$WT/own.txt"
git -C "$WT" add own.txt
git -C "$WT" commit -qm 'test: own work'
own_sha=$(git -C "$WT" rev-parse --short HEAD)
printf 'state=done\npr=none\ncommit=%s\n' "$own_sha" >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"state": "done"'
check contains "$out" '"result_check": "ok"'
check contains "$out" '"result_check_reason": null'
# A blocked result claims no finish, so nothing is checked and `state` is
# still the result file's word.
printf 'state=blocked\npr=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=blocked'
check test -z "$(printf '%s\n' "$out" | grep -F 'result_check=' || true)"

# ---- the result's check verdict (#320) ----

# no checks= line (every earlier result) keeps its old meaning
printf 'state=done\npr=https://example.test/pr/1\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check test "$(printf '%s\n' "$out" | grep -c '^checks' || true)" = 0
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"checks": null'
check contains "$out" '"checks_job": null'

# a failing check prints the job that failed, in both views
printf 'state=done\npr=https://example.test/pr/1\nchecks=fail\nchecks_job=deviceless\n' \
    >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=done'
check contains "$out" 'checks=fail'
check contains "$out" 'checks_job=deviceless'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"checks": "fail"'
check contains "$out" '"checks_job": "deviceless"'

# pass is the verdict a finished run wants and names no job
printf 'state=done\nchecks=pass\nchecks_job=deviceless\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'checks=pass'
check test "$(printf '%s\n' "$out" | grep -c '^checks_job=' || true)" = 0

# a value the tool does not know is not a verdict: it reads as no line
printf 'state=done\nchecks=maybe\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check test "$(printf '%s\n' "$out" | grep -c '^checks' || true)" = 0

printf 'state=bogus\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'state=unknown'
rm -f "$WT/.agent-result"

fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'running=yes'
check contains "$out" 'session_state=idle'
check contains "$out" 'idle_seconds='

out=$("$TOOL" --root "$REPO" list)
check contains "$out" 'STATE'
check contains "$out" 'test-999'
check contains "$out" 'idle'

# watch: idle pane ends the watch
if "$TOOL" --root "$REPO" watch test-999 --idle-seconds 0 --poll 0 \
    --timeout 10 >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/watch.out")" 'state=idle'

# watch: busy pane runs into the timeout
fake_session test-999 "$BUSY_PANE"
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=working'
# The verdict says the watch was stopped; the state stays what the pane was
# (#260), so a stop is not read as a failed session.
check contains "$(cat "$TMP/watch.out")" 'verdict=timeout'
# The note says what the verdict rests on, so a timeout is answerable (#378):
# a first poll always completes, and rule=/window_lines= separate an empty
# capture from a scan no rule claimed.
check grep -qE 'polls=[1-9][0-9]* rule=[^ ]+ window_lines=[1-9][0-9]*$' "$TMP/watch.out"

# watch: a refused session is not reported as finished
fake_session test-999 "$REFUSED_PANE"
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=refused'

# a refusal in the turn text above the resting prompt is refused, not idle
fake_session test-999 "$STRIKE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=refused'
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=refused'

# the account budget line is refusal vocabulary too
fake_session test-999 "$BUDGET_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=refused'

# ---- the refusal table names each sentence (#482) ----
# `Scripted or automated use` and `Automated loop` are two rows of the model's
# refusal table, not one regex: the first may count a strike, the second says
# the vendor did not count one. The kind is the evidence the classifier prints,
# so the answer is distinguishable without matching the pane again.
fake_session test-999 "$STRIKE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=refused'
check contains "$out" 'explain: refusal_kind=scripted'
fake_session test-999 "$AUTOMATED_LOOP_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=refused'
check contains "$out" 'explain: rule=refusal-prose'
check contains "$out" 'explain: refusal_kind=automated-loop'
check test -z "$(printf '%s\n' "$out" | grep -F 'refusal_kind=scripted' || true)"
check test -z "$(printf '%s\n' "$out" | grep -E '^strike=' || true)"
# A sentence in the vendor's envelope that no row models is `unknown` with the
# reason and the sentence, so the next vendor change is a named gap instead of
# the same bucket as a busy pane.
fake_session test-999 "$UNMODELLED_REFUSAL_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=unknown'
check contains "$out" 'explain: reason=refusal-unmodelled'
check contains "$out" 'explain: matched=Freebuff did not send this message.'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"reason": "refusal-unmodelled"'
# Every other unknown names its own reason, so the state always says why.
fake_session test-999 "$NOMARKER_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=unknown'
check contains "$out" 'explain: reason=no-rule-matched'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"reason": "no-rule-matched"'
fake_clear

# prose quoting the policy while the turn runs is a mention, not the answer:
# the busy marker below it keeps the session working (#63)
fake_session test-999 "$POLICY_PROSE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=working'
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: rule=busy-marker'
check contains "$out" 'explain: check: refusal-prose "The refusal docs mention the concurrent-session limit'
check contains "$out" 'rejected (a turn is in flight below the line)'

# the overlay is still refused: its chrome is the bottom of the pane
fake_session test-999 "$REFUSED_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=refused'
check contains "$out" 'accepted (the line is in the bottom chrome)'

# a pane no rule can classify is unknown, not working
fake_session test-999 "$NOMARKER_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=unknown'

# --explain names the decision, every marker it checked and the pane it read
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=unknown'
check contains "$out" 'explain: rule=no-rule-matched'
check contains "$out" 'explain: no rule matched the window'
check contains "$out" 'explain: check: refusal-prose'
check contains "$out" 'explain: check: busy-marker'
check contains "$out" 'explain: check: resting-prompt'
check contains "$out" 'explain: check: protected-window'
check contains "$out" 'explain: check: stable-window: yes'
check contains "$out" 'explain: stable_scans=2'
check contains "$out" 'explain: window=3 lines sha256='
check contains "$out" 'explain: pane:'
check contains "$out" '⎘ • 6s • △▽'
# a known state names the rule that won and the line it matched
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=idle'
check contains "$out" 'explain: rule=resting-prompt'
check contains "$out" 'explain: matched='
check contains "$out" 'Enter a coding task'
check contains "$out" 'explain: stable_scans=1'
check contains "$out" 'explain: pane:'
fake_session test-999 "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: rule=busy-marker'
check contains "$out" 'thinking...'
check contains "$out" 'explain: check: busy-marker pattern='

# ---- a capacity queue is its own state (#267) ----
# The vendor parks the turn and keeps drawing the busy marker, so the queue
# line, not the marker, is the evidence. The model, the position and the ETA
# come from that line; the pane is the frame observed on 2026-11-29.
fake_session test-999 "$(pane_corpus_fixture queueing)"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=queueing'
check contains "$out" 'queue_model=Beam 1.0'
check contains "$out" 'queue_position=453'
check contains "$out" 'queue_eta_s=300'
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'explain: rule=capacity-queue'
check contains "$out" 'explain: queue_model=Beam 1.0'
check contains "$out" 'explain: queue_position=453'
check contains "$out" 'explain: queue_eta_s=300'
check contains "$out" 'explain: check: queue pattern='

# ---- the queue's age is evidence, not a second pane format (#266) ----
# The queue line says how many places are left but never when the wait began.
# A live read records the sighting in the transition ledger, so `status` can
# date the queue from that run: `queue_since` is the first sighting and
# `queue_seen_s` its age, while the classifier itself stays read-only.
ledger="$REPO/.supervisor-transitions.jsonl"
: >"$ledger"
now=$(date +%s)
printf '{"ts":%s,"at":"%s","name":"test-999","session":"fb-test-999","from":"working","to":"queueing","evidence":"capacity-queue","model":"","position":"","attempt":1,"action":"observe"}\n' \
    "$((now - 150))" "$(date -u -d "@$((now - 150))" '+%Y-%m-%dT%H:%M:%SZ')" \
    >>"$ledger"
fake_session test-999 "$(pane_corpus_fixture queueing)"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'queue_since='
seen=$(printf '%s\n' "$out" | sed -n 's/^queue_seen_s=//p')
check test -n "$seen"
check test "${seen:-0}" -ge 140
# `--json` carries the same five fields as one object, so a script does not
# parse the human lines for the age it could read from the ledger anyway.
out=$("$TOOL" --root "$REPO" status --no-gh --json test-999)
printf '%s\n' "$out" >"$TMP/queue-status.json"
check json_ok "$out"
check grep -qF '"queue": {' "$TMP/queue-status.json"
check grep -qF '"model": "Beam 1.0"' "$TMP/queue-status.json"
check grep -qF '"position": "453"' "$TMP/queue-status.json"
check grep -qF '"eta_s": 300' "$TMP/queue-status.json"
check grep -qE '"seen_s": [1-9][0-9]+' "$TMP/queue-status.json"
# A queue the ledger has not seen yet starts its clock at this read instead of
# reporting an age it cannot know.
: >"$ledger"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'queue_seen_s=0'

# A queue line left in scrollback after the model changed is not this turn: the
# footer names the model the chat is on, so the mismatch keeps `working` and
# emits no queue fields.
fake_session test-999 "$(pane_corpus_fixture queueing |
    sed 's/^ Beam 1.0 • high/ DeepSeek V4.1 Flash • high/')"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=working'
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check test -z "$(printf '%s\n' "$out" | grep -F 'explain: queue_model=' || true)"
check contains "$out" 'explain: check: queue-model "Beam 1.0" vs footer "DeepSeek V4.1 Flash": no'

# A resting prompt under an old queue line is idle, not queueing: with no busy
# marker there is no turn to be parked in a queue.
fake_session test-999 "$(printf '%s\n' "Beam 1.0 is busy — you're #453 in the queue (about 300s)…"; pane_corpus_fixture idle)"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=idle'
check test -z "$(printf '%s\n' "$out" | grep -F 'queue_model=' || true)"

fake_session test-999 "$APPROVAL_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: rule=protected-window'
fake_session test-999 "$STRIKE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=refused'
check contains "$out" 'explain: rule=refusal-prose'
check contains "$out" 'explain: check: refusal-prose "Freebuff did not send this message to the model.'
check contains "$out" 'accepted (the resting prompt follows the line)'
printf 'state=done\npr=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=done'
check contains "$out" 'explain: rule=result-file'
# blocked and failed are the result file's own state, not another done. A
# wait contract reads watch's exit status: 3 for blocked, 4 for failed.
for want in blocked failed; do
    printf 'state=%s\npr=none\n' "$want" >"$WT/.agent-result"
    out=$("$TOOL" --root "$REPO" status --no-gh test-999)
    check contains "$out" "session_state=$want"
    out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
    check contains "$out" "\"session_state\": \"$want\""
    case "$want" in
        blocked) want_rc=3 ;;
        failed) want_rc=4 ;;
    esac
    if "$TOOL" --root "$REPO" watch test-999 --timeout 5 --poll 1 \
        >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
    check test "$rc" -eq "$want_rc"
    check contains "$(cat "$TMP/watch.out")" "state=$want"
done
rm -f "$WT/.agent-result"
fake_clear
out=$("$TOOL" --root "$REPO" status --no-gh --explain test-999)
check contains "$out" 'session_state=missing'
check contains "$out" 'explain: rule=no-session'

# the unknown window survives two scans and a repaint with new spacing/time
fake_session test-999 "$NOMARKER_PANE"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"session_state": "unknown"'
check contains "$out" '"rule": "no-rule-matched"'
check contains "$out" '"stable_scans": 2'
sha1=$(printf '%s\n' "$out" |
    sed -n 's/.*"window_sha256": "\([0-9a-f]*\)".*/\1/p')
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
sha2=$(printf '%s\n' "$out" |
    sed -n 's/.*"window_sha256": "\([0-9a-f]*\)".*/\1/p')
check test -n "$sha1"
check test "$sha1" = "$sha2"
fake_session test-999 '⎘ • 9s • △▽
╭──────────────────╮
│      ▍Add to the current task (/ for commands)'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
sha3=$(printf '%s\n' "$out" |
    sed -n 's/.*"window_sha256": "\([0-9a-f]*\)".*/\1/p')
check contains "$out" '"session_state": "unknown"'
check test "$sha3" = "$sha1"

# an unknown pane is watched, not reaped
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=unknown'
fake_session test-999 "$NOMARKER_PANE"
out=$("$TOOL" --root "$REPO" gc --idle-hours 1 --dry-run)
check contains "$out" 'skip name=test-999 reason=unknown'
check test ! -s "$FAKE_DIR/killed"

# ---- real 0.2.38 captures the rules do not claim (#45) ----
# Each file under testdata/panes/ is served unchanged. A fixture is unknown
# only after the same normalised window is read twice, and the second scan's
# hash has to match the first: the fingerprint is what filing dedups on.
for fixture in startup-announcement login-announcement shutdown-frame; do
    fake_session test-999 "$(pane_fixture "$fixture.pane")"
    out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
    check json_ok "$out"
    check contains "$out" '"session_state": "unknown"'
    check contains "$out" '"rule": "no-rule-matched"'
    sha_a=$(printf '%s\n' "$out" |
        sed -n 's/.*"window_sha256": "\([0-9a-f]*\)".*/\1/p')
    out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
    sha_b=$(printf '%s\n' "$out" |
        sed -n 's/.*"window_sha256": "\([0-9a-f]*\)".*/\1/p')
    check test -n "$sha_a"
    check test "$sha_a" = "$sha_b"
done

# ---- the lifecycle fixture corpus (#256) ----
# One labelled capture per vendor pane state. Each header names the state, the
# marker and the key that cleared it; later classification tests assert against
# these names, so a truncated or unlabelled file has to fail here first.
corpus_names=$(pane_corpus)
while IFS= read -r entry; do
    name=${entry#fixture=}
    check pane_corpus_check "$name"
done < <(printf '%s\n' "$corpus_names")
for name in working idle released-retry released-model released-before-start \
    hours-refused queueing picker concurrent-refused; do
    check contains "$corpus_names" "fixture=$name"
done

# ---- the picker is its own state (#257) ----
# The picker frame draws no composer and no busy marker, so before this rule
# the corpus fixture classified `unknown`. It accepts navigation keys only,
# which is why the enum names it rather than calling the open frame idle.
fake_session test-999 "$(pane_corpus_fixture picker)"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"session_state": "picker"'
check contains "$out" '"rule": "picker"'
check contains "$out" 'choose model'
# status prints the rule as the evidence for the word, without --json.
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=picker'
check contains "$out" 'evidence=picker'
# sessions reports the same word from the same classifier.
out=$("$TOOL" --root "$REPO" sessions --no-gh 2>/dev/null || true)
check contains "$out" 'picker'

# A turn in flight outranks the picker: an agent quoting the aid line is
# working, not waiting for a model to be chosen.
fake_session test-999 "$(printf '%s\n%s' \
    'The frame says Enter select · Esc cancel (choose model · Tab reasoning)' \
    "$BUSY_PANE")"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'evidence=busy-marker'

# watch: an approval prompt is not idle
fake_session test-999 "$APPROVAL_PANE"
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=working'

# a banner above the resting prompt must not pin the session at working
fake_session test-999 "$BANNER_IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=idle'
if "$TOOL" --root "$REPO" watch test-999 --idle-seconds 0 --poll 0 \
    --timeout 10 >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/watch.out")" 'state=idle'

# the same banner with a turn in flight is still working
fake_session test-999 "$BANNER_BUSY_PANE"
if "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=working'

# prose that mentions a permission at the rendered prompt is idle
fake_session test-999 "$PROSE_AT_PROMPT_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=idle'

# watch: the result file wins over a busy pane
printf 'state=done\npr=none\n' >"$WT/.agent-result"
fake_session test-999 "$BUSY_PANE"
if "$TOOL" --root "$REPO" watch test-999 --timeout 5 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/watch.out")" 'state=done'

# watch: a done whose checks failed is a look, not the verdict it wanted
printf 'state=done\npr=none\nchecks=fail\nchecks_job=deviceless\n' \
    >"$WT/.agent-result"
if "$TOOL" --root "$REPO" watch test-999 --timeout 5 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 5
check contains "$(cat "$TMP/watch.out")" \
    'state=done checks=fail job=deviceless'

# a passing verdict is the done the watch wanted
printf 'state=done\npr=none\nchecks=pass\n' >"$WT/.agent-result"
if "$TOOL" --root "$REPO" watch test-999 --timeout 5 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/watch.out")" 'state=done'

# none is a run GitHub never created: there is no red check to fix, so the
# watch ends, names ci=none once, and the session log keeps it (#543)
printf 'state=done\npr=none\nchecks=none\n' >"$WT/.agent-result"
if "$TOOL" --root "$REPO" watch test-999 --timeout 5 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/watch.out")" 'state=done checks=none ci=none'
check contains "$(cat "$WT/.supervisor.log")" \
    'state=done checks=none ci=none'

# pending is never pass: the watch keeps polling and the timeout stops it
printf 'state=done\npr=none\nchecks=pending\n' >"$WT/.agent-result"
if "$TOOL" --root "$REPO" watch test-999 --timeout 2 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/watch.out")" 'state=done checks=pending'
check contains "$(cat "$TMP/watch.out")" 'verdict=timeout'

# sessions: a done whose checks did not pass is not a finished row (#320)
fake_session test-999 "$IDLE_PANE"
printf 'state=done\npr=none\nchecks=fail\nchecks_job=deviceless\n' \
    >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'finished=0'
check contains "$out" 'checks=fail name=test-999 job=deviceless'
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"checks": "fail"'
check contains "$out" '"checks_job": "deviceless"'
check test "$(printf '%s\n' "$out" | grep -c '"finished": true' || true)" = 0

# pending is not pass either, and names no job
printf 'state=done\npr=none\nchecks=pending\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'finished=0'
check contains "$out" 'checks=pending name=test-999 job=-'

# none is a head GitHub never ran: named so a script can tell it from no
# checks= line at all, and no more a finish than pending (#543)
printf 'state=done\npr=none\nchecks=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'checks=none'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"checks": "none"'
check contains "$out" '"checks_job": null'
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'finished=0'
check contains "$out" 'checks=none name=test-999 job=-'
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"checks": "none"'

# pass is finished again, and nothing is named
printf 'state=done\npr=none\nchecks=pass\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --no-gh)
check contains "$out" 'finished=1'
check test "$(printf '%s\n' "$out" | grep -c '^checks' || true)" = 0
rm -f "$WT/.agent-result"

# watch: missing session
fake_clear
if "$TOOL" --root "$REPO" watch test-999 --timeout 2 --poll 1 \
    >"$TMP/watch.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$(cat "$TMP/watch.out")" 'state=missing'

# ---- idle only while a session can be idle (#57) ----

# done, blocked and failed are all terminal: the result file outranks the
# pane, so a live TUI at the resting prompt must not report an idle time.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 5495))"
for result in done blocked failed; do
    printf 'state=%s\n' "$result" >"$WT/.agent-result"
    out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
    check json_ok "$out"
    check contains "$out" "\"state\": \"$result\""
    check contains "$out" '"idle_seconds": null'
    out=$("$TOOL" --root "$REPO" status --no-gh test-999)
    check contains "$out" "state=$result"
    check test "$(printf '%s\n' "$out" | grep -c '^idle_seconds=')" = 0
    out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
    check test "$(printf '%s\n' "$out" | grep -c '"idle_seconds": null')" = 1
    out=$("$TOOL" --root "$REPO" sessions --no-gh)
    check test "$(printf '%s\n' "$out" | awk '$1 == "test-999" { print $3 }')" = -
done

# resuming a session makes it idle again: the same 5495-second activity
# delta is reported once the result file no longer claims the run is over.
rm -f "$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"state": "unknown"'
check contains "$out" '"session_state": "idle"'
check test "$(printf '%s\n' "$out" | grep -c '"idle_seconds": [0-9]')" = 1
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'idle_seconds='
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check test "$(printf '%s\n' "$out" | grep -c '"idle_seconds": null')" = 0

# a session that is gone is running=false with a null pane, not a missing key
fake_clear
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"running": false'
check contains "$out" '"session_state": "missing"'
check contains "$out" '"pane": null'

fake_session test-999 "$IDLE_PANE"
rm -f "$WT/.agent-result"

# ---- the turn-log source (#75) ----
# A fixture chat directory stands in for the client's debug log; the fake
# tmux still supplies the session, so no real Freebuff run is involved.
CHAT_ROOT="$FREEBUFF_CONFIG_DIR/projects/test-999/chats"
chat_log() {
    # chat_log OUTCOME|working|truncated -> one chat directory and log.jsonl.
    # `working` puts the end before the start, so the last event is a start
    # with no end after it; `truncated` leaves the end half-written.
    rm -rf "$FREEBUFF_CONFIG_DIR/projects"
    mkdir -p "$CHAT_ROOT/2026-11-25T10-32-52"
    printf '{"output":{"type":"lastMessage"}}\n' \
        >"$CHAT_ROOT/2026-11-25T10-32-52/run-state.json"
    case "$1" in
        working)
            printf '%s\n' \
                '{"msg":"Main prompt finished","data":{"outputType":"lastMessage"}}' \
                '{"msg":"[send-message] Sending message with sdk run config","data":{}}' \
                >"$CHAT_ROOT/2026-11-25T10-32-52/log.jsonl"
            ;;
        truncated)
            printf '%s\n' \
                '{"msg":"[send-message] Sending message with sdk run config","data":{}}' \
                '{"msg":"Main prompt finished","data":{"outputType":"lastMess' \
                >"$CHAT_ROOT/2026-11-25T10-32-52/log.jsonl"
            ;;
        *)
            printf '%s\n' \
                '{"msg":"[send-message] Sending message with sdk run config","data":{}}' \
                "{\"msg\":\"Main prompt finished\",\"data\":{\"outputType\":\"$1\"}}" \
                >"$CHAT_ROOT/2026-11-25T10-32-52/log.jsonl"
            ;;
    esac
}

# a lastMessage turn is finished; the pane would rest at its prompt, so
# session_state is idle and done stays the result file's word
chat_log lastMessage
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --source log test-999)
check contains "$out" 'session_state=idle'
check contains "$out" 'turn_state=finished'
check contains "$out" 'turn_outcome=lastMessage'

# an error turn is failed, in both vocabularies
chat_log error
out=$("$TOOL" --root "$REPO" status --no-gh --source log test-999)
check contains "$out" 'session_state=failed'
check contains "$out" 'turn_state=failed'
check contains "$out" 'turn_outcome=error'

# a start with no end after it is a turn in flight, with no outcome yet
chat_log working
out=$("$TOOL" --root "$REPO" status --no-gh --source log test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'turn_state=working'
check grep -qxF 'turn_outcome=' <<<"$out"

# a half-written final line is ignored, so the turn is still working
chat_log truncated
out=$("$TOOL" --root "$REPO" status --no-gh --source log test-999)
check contains "$out" 'turn_state=working'

# --explain names the source, the rule and the pair it read
chat_log lastMessage
out=$("$TOOL" --root "$REPO" status --no-gh --source log --explain test-999)
check contains "$out" 'explain: source=log'
check contains "$out" 'explain: rule=turn-finished'
check contains "$out" 'explain: turn_state=finished'
check contains "$out" 'explain: turn_outcome=lastMessage'
check contains "$out" 'explain: check: turn-start (line 1): yes'
check contains "$out" 'explain: check: turn-end (line 2): yes'

# no chat directory is unknown with a reason, never an error
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
if out=$("$TOOL" --root "$REPO" status --no-gh --source log --explain test-999); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'session_state=unknown'
check contains "$out" 'turn_state=unknown'
check contains "$out" 'explain: rule=no-turn-log'
check contains "$out" 'explain: source=log'

# the default stays the pane: a busy pane wins over a finished log
chat_log lastMessage
fake_session test-999 "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=working'
check test -z "$(printf '%s\n' "$out" | grep -F 'turn_state=' || true)"
out=$("$TOOL" --root "$REPO" status --no-gh --source log test-999)
check contains "$out" 'session_state=idle'
check contains "$out" 'turn_state=finished'

# auto prefers the log; with none it falls back to the pane and says so
out=$("$TOOL" --root "$REPO" status --no-gh --source auto test-999)
check contains "$out" 'session_state=idle'
check contains "$out" 'turn_state=finished'
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
out=$("$TOOL" --root "$REPO" status --no-gh --source auto --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: source=pane'
check contains "$out" 'explain: check: log-verdict: unknown'

# --json carries the turn keys additively, null when the log is absent
chat_log lastMessage
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"turn_state": "finished"'
check contains "$out" '"turn_outcome": "lastMessage"'
check contains "$out" '"source": "pane"'
out=$("$TOOL" --root "$REPO" status --json --no-gh --source log test-999)
check json_ok "$out"
check contains "$out" '"source": "log"'
check contains "$out" '"turn_state": "finished"'
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"turn_state": null'
check contains "$out" '"turn_outcome": null'

# ---- the turn-completion event (#74) ----
# notify polls the same chat directory as #75 but keeps a cursor, so each turn
# end is one event and a watcher can poll without re-reading history.
chat_log lastMessage
rm -f "$WT/.turn-log-cursor"
if out=$("$TOOL" --root "$REPO" notify test-999); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'event=none'
check contains "$out" 'reason=armed'
check test -f "$WT/.turn-log-cursor"

TURN_LOG="$CHAT_ROOT/2026-11-25T10-32-52/log.jsonl"
printf '%s\n' \
    '{"msg":"[send-message] Sending message with sdk run config","data":{}}' \
    '{"msg":"Main prompt finished","data":{"outputType":"error"}}' >>"$TURN_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=turn-end'
check contains "$out" 'turn_state=failed'
check contains "$out" 'turn_outcome=error'
check contains "$out" "log=$TURN_LOG"

# re-reading the same file does not fire twice
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'reason=no-new-turn'

# a half-written final line is ignored and picked up once it is finished
printf '%s\n' '{"msg":"[send-message] Sending message with sdk run config","data":{}}' >>"$TURN_LOG"
printf '%s' '{"msg":"Main prompt finished","data":{"outputType":"lastMess' >>"$TURN_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'reason=turn-running'
printf '%s\n' 'age"}}' >>"$TURN_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=turn-end'
check contains "$out" 'turn_state=finished'
check contains "$out" 'turn_outcome=lastMessage'

# a new chat directory is a new log: arm instead of replaying its history
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
mkdir -p "$CHAT_ROOT/2026-11-26T09-00-00"
printf '{"output":{"type":"error"}}\n' \
    >"$CHAT_ROOT/2026-11-26T09-00-00/run-state.json"
printf '%s\n' \
    '{"msg":"[send-message] Sending message with sdk run config","data":{}}' \
    '{"msg":"Main prompt finished","data":{"outputType":"lastMessage"}}' \
    >"$CHAT_ROOT/2026-11-26T09-00-00/log.jsonl"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'reason=armed'

# a missing chat directory, or a chat without log.jsonl, is a reason and exit
# 2, never a stack trace
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
if out=$("$TOOL" --root "$REPO" notify test-999 2>"$TMP/notify.err"); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'event=none'
check contains "$out" 'reason=no-turn-log'
check contains "$out" "chats=$CHAT_ROOT"
check test -z "$(cat "$TMP/notify.err")"
mkdir -p "$CHAT_ROOT/2026-11-26T09-00-00"
printf '{"output":{"type":"error"}}\n' \
    >"$CHAT_ROOT/2026-11-26T09-00-00/run-state.json"
if out=$("$TOOL" --root "$REPO" notify test-999); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'reason=no-turn-log'

# leave the fixture out of the areas that run after this one
rm -rf "$FREEBUFF_CONFIG_DIR/projects"
rm -f "$WT/.turn-log-cursor"

# ---- the Concord event log as a turn end (#70) ----
# The fixture is a real capture (testdata/concord/README.md), not an invented
# shape: `concord work finish` writes one `handoff` line carrying the outcome,
# then one follow-up line for the same call. There is no chat directory here,
# so the client log is the fallback these checks fall through to.
CONCORD_LOG="$WT/.concord/events.jsonl"
mkdir -p "$WT/.concord"
cp "$ROOT/testdata/concord/events.jsonl" "$CONCORD_LOG"
rm -f "$WT/.concord-event-cursor"
if out=$("$TOOL" --root "$REPO" notify test-999); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'event=none'
check contains "$out" 'reason=no-turn-log'
check contains "$out" 'concord_reason=armed'
check contains "$out" 'source=log'
check test -f "$WT/.concord-event-cursor"

# a handoff is a turn end, with the outcome Concord recorded in it
printf '%s\n' \
    '{"task_id":"cap-4","tool":"claim_work","status":"success","detail":null,"created_at":"2026-12-02T12:40:00.000Z"}' \
    '{"task_id":"cap-4","tool":"handoff","status":"success","detail":"review_ready","created_at":"2026-12-02T12:40:05.000Z"}' \
    '{"task_id":"cap-4","tool":"review_ready","status":"success","detail":"0 open question(s)","created_at":"2026-12-02T12:40:05.010Z"}' \
    >>"$CONCORD_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=turn-end'
check contains "$out" 'source=concord'
check contains "$out" 'turn_state=finished'
check contains "$out" 'turn_outcome=review_ready'
check contains "$out" 'turn_task=cap-4'
check contains "$out" "concord=$CONCORD_LOG"
# the follow-up line for the same call is not a second turn
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'concord_reason=no-new-turn'

# a half-written line is not an event, and is picked up once it is finished
printf '%s' \
    '{"task_id":"cap-5","tool":"handoff","status":"success","detail":"complete"' \
    >>"$CONCORD_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'concord_reason=partial-line'
printf '%s\n' ',"created_at":"2026-12-02T12:41:00.000Z"}' >>"$CONCORD_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=turn-end'
check contains "$out" 'turn_outcome=complete'
check contains "$out" 'turn_task=cap-5'

# an absent event log names the fallback and keeps the client log's status
mv "$CONCORD_LOG" "$TMP/concord-events.moved"
if out=$("$TOOL" --root "$REPO" notify test-999); then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$out" 'concord_reason=no-concord-events'
check contains "$out" 'source=log'
mv "$TMP/concord-events.moved" "$CONCORD_LOG"

# a rotated file (shorter than its cursor) arms again instead of guessing
: >"$CONCORD_LOG"
# notify exits 2 when the client log has nothing either; the status is the
# check's subject only where one is named, so a read that is the subject of
# contains is allowed to fail under the harness's `set -e`.
out=$("$TOOL" --root "$REPO" notify test-999) || true
check contains "$out" 'event=none'
check contains "$out" 'concord_reason=armed'
check test "$(sed -n 's/^offset=//p' "$WT/.concord-event-cursor")" = 0

# --source concord asks the event log alone: no chat log, exit 0, and the
# reason is printed rather than a turn
printf '%s\n' \
    '{"task_id":"cap-6","tool":"handoff","status":"success","detail":"complete","created_at":"2026-12-02T12:42:00.000Z"}' \
    >>"$CONCORD_LOG"
if out=$("$TOOL" --root "$REPO" notify test-999 --source concord); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'event=turn-end'
check contains "$out" 'turn_outcome=complete'
out=$("$TOOL" --root "$REPO" notify test-999 --source concord) || true
check contains "$out" 'event=none'
check contains "$out" 'reason=no-new-turn'
check contains "$out" 'source=concord'

# --source log and --source pane never read it
printf '%s\n' \
    '{"task_id":"cap-7","tool":"handoff","status":"success","detail":"complete","created_at":"2026-12-02T12:43:00.000Z"}' \
    >>"$CONCORD_LOG"
for src in log pane; do
    out=$("$TOOL" --root "$REPO" notify test-999 --source "$src") || true
    check contains "$out" 'reason=no-turn-log'
    check contains "$out" 'source=log'
    check test "$(printf '%s\n' "$out" | grep -cF 'turn-end')" = 0
done

# a recorded refusal is not a turn end: the vendor never sent the brief, so a
# handoff on disk belongs to an earlier run
printf 'the vendor declined this launch\n' >"$WT/.refusal"
out=$("$TOOL" --root "$REPO" notify test-999 --source concord) || true
check contains "$out" 'event=none'
check contains "$out" 'reason=refused'
check contains "$out" 'source=concord'
check test "$(printf '%s\n' "$out" | grep -cF 'turn-end')" = 0
rm -f "$WT/.refusal"

# leave the fixture cursor out of the areas that run after this one
rm -f "$WT/.concord-event-cursor"
# ---- the Concord source (#68) ----
# The export is a fixture: no Concord install, MCP client or network is
# involved. It is the shape Concord writes (generated_at, presence, tasks),
# pretty-printed one key per line.
CONCORD="$WT/.concord/WORK_STATE.json"
concord_work_state() {
    # concord_work_state STATUS [BRANCH] -> one task in a WORK_STATE.json
    local status=$1 branch=${2:-test/999}
    mkdir -p "$WT/.concord"
    # Concord's setup writes this, so the export keeps the worktree clean.
    printf '*\n' >"$WT/.concord/.gitignore"
    cat >"$CONCORD" <<EOF
{
  "generated_at": "2026-11-27T10:00:00.000Z",
  "presence": [],
  "tasks": [
    {
      "task_id": "T68",
      "title": "concord source",
      "status": "$status",
      "agent": "codex",
      "agent_id": "codex:t68",
      "assigned_agent_id": null,
      "version": 3,
      "updated_at": "2026-11-27T10:00:00.000Z",
      "lease_expires_at": null,
      "owner": null,
      "branch": "$branch",
      "parent_task_id": null,
      "modules": [],
      "domains": [],
      "expected_files": []
    }
  ]
}
EOF
}

# Every reported status maps to one session_state and is read without a pane:
# no tmux session exists for this loop, so only the file can answer.
fake_clear
for pair in active:working assigned:working handoff_offered:working \
    blocked:blocked review_ready:done handed_off:done complete:done closed:done; do
    cstatus=${pair%%:*}
    want=${pair#*:}
    concord_work_state "$cstatus"
    out=$("$TOOL" --root "$REPO" status --no-gh --source concord test-999)
    check contains "$out" "session_state=$want"
    check contains "$out" "concord_status=$cstatus"
    check contains "$out" "concord_task=T68"
done

# A status that is not a run signal is unknown with the reason, never working.
concord_work_state proposed
out=$("$TOOL" --root "$REPO" status --no-gh --source concord --explain test-999)
check contains "$out" 'session_state=unknown'
check contains "$out" 'explain: rule=concord-unknown-status'
check contains "$out" 'concord=unknown-status'

# A branch selects the worktree's task in the shared workspace: the older
# blocked task on another branch does not win.
mkdir -p "$WT/.concord"
printf '*\n' >"$WT/.concord/.gitignore"
cat >"$CONCORD" <<'EOF'
{
  "generated_at": "2026-11-27T10:00:00.000Z",
  "presence": [],
  "tasks": [
    {
      "task_id": "T-other",
      "status": "blocked",
      "version": 9,
      "updated_at": "2026-11-27T11:00:00.000Z",
      "branch": "feat/other"
    },
    {
      "task_id": "T-mine",
      "status": "active",
      "version": 1,
      "updated_at": "2026-11-27T09:00:00.000Z",
      "branch": "test/999"
    }
  ]
}
EOF
out=$("$TOOL" --root "$REPO" status --no-gh --source concord test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'concord_task=T-mine'

# Both sources present and disagreeing: auto chooses Concord and prints the
# losing pane verdict, while the default pane view ignores Concord entirely.
concord_work_state active
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --source auto --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: source=concord'
check contains "$out" 'explain: loser=pane'
check contains "$out" 'explain: loser_state=idle'
out=$("$TOOL" --root "$REPO" status --no-gh --source concord --explain test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'explain: source=concord'
check contains "$out" 'explain: loser_state=idle'
out=$("$TOOL" --root "$REPO" status --no-gh --source pane test-999)
check contains "$out" 'session_state=idle'
check test -z "$(printf '%s\n' "$out" | grep -F 'concord_status=' || true)"

# Missing and corrupt exports fall back to the pane for auto, with a reason
# line; never an accidental unknown, and no write to the worktree.
rm -rf "$WT/.concord"
out=$("$TOOL" --root "$REPO" status --no-gh --source auto --explain test-999)
check contains "$out" 'session_state=idle'
check contains "$out" 'concord=missing'
check contains "$out" 'explain: source=pane'
check contains "$out" 'explain: check: concord-verdict: missing'
check test ! -e "$WT/.concord"

mkdir -p "$WT/.concord"
printf '{"tasks": [\n' >"$CONCORD"
fake_session test-999 "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" status --no-gh --source auto test-999)
check contains "$out" 'session_state=working'
check contains "$out" 'concord=corrupt'
out=$("$TOOL" --root "$REPO" status --no-gh --source concord --explain test-999)
check contains "$out" 'session_state=unknown'
check contains "$out" 'explain: rule=concord-corrupt'
check contains "$out" 'explain: concord=corrupt'

# With no pane either, auto still reports the pane's missing, not unknown.
fake_clear
rm -rf "$WT/.concord"
out=$("$TOOL" --root "$REPO" status --no-gh --source auto --explain test-999)
check contains "$out" 'session_state=missing'
check contains "$out" 'explain: rule=no-session'
check contains "$out" 'concord=missing'

# The result file outranks every source, Concord included.
fake_session test-999 "$IDLE_PANE"
concord_work_state active
printf 'state=done\npr=none\n' >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" status --no-gh --source concord test-999)
check contains "$out" 'session_state=done'
rm -f "$WT/.agent-result"

# --json carries the source and the Concord fields additively. The evidence
# block names the source and, on a disagreement, the losing pane verdict.
concord_work_state blocked
out=$("$TOOL" --root "$REPO" status --json --no-gh --source concord test-999)
check json_ok "$out"
check contains "$out" '"session_state": "blocked"'
check contains "$out" '"concord_status": "blocked"'
check contains "$out" '"concord_task": "T68"'
check contains "$out" '"concord_reason": "task"'
check contains "$out" '"source": "concord"'
concord_work_state active
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --json --no-gh --source concord test-999)
check json_ok "$out"
check contains "$out" '"loser": "pane"'
check contains "$out" '"loser_state": "idle"'
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"session_state": "idle"'
check contains "$out" '"concord_status": null'
check contains "$out" '"concord_reason": null'
check contains "$out" '"source": "pane"'

# sessions --source drives the inventory the GUI renders; its JSON says which
# source produced STATE.
concord_work_state blocked
out=$("$TOOL" --root "$REPO" sessions --json --no-gh --source concord)
check json_ok "$out"
check contains "$out" '"state": "blocked"'
check contains "$out" '"source": "concord"'
# One validator for the three commands that take --source (#155): each
# refuses a bogus value naming its own command and all four values.
for cmd in status sessions gui; do
    args=()
    [ "$cmd" != status ] || args=(test-999)
    if out=$("$TOOL" --root "$REPO" "$cmd" "${args[@]}" \
        --source bogus 2>&1); then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -ne 0
    check contains "$out" "$cmd: --source must be pane, log, concord or auto"
done

# Leave no Concord fixture for the areas that run after this one.
rm -rf "$WT/.concord"
rm -f "$WT/.agent-result"
fake_session test-999 "$IDLE_PANE"

# ---- the transition ledger (#261) ----
# The ledger is append-only: one whole line per transition, in the order the
# states were observed, and a reader that polls an unchanged session adds
# nothing. The fixture starts from an empty ledger so the attempt counts below
# are the fixture's own, not another check's.
TRANS="$REPO/.supervisor-transitions.jsonl"
rm -f "$TRANS" "$TRANS.1"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
"$TOOL" --root "$REPO" status --json --no-gh test-999 >/dev/null
fake_session test-999 "$BUSY_PANE"
"$TOOL" --root "$REPO" status --json --no-gh test-999 >/dev/null
fake_session test-999 "$IDLE_PANE"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check test -f "$TRANS"
check test "$(wc -l <"$TRANS" | tr -d ' ')" = 3
check contains "$(sed -n 1p "$TRANS")" '"name":"test-999"'
check contains "$(sed -n 1p "$TRANS")" '"from":""'
check contains "$(sed -n 1p "$TRANS")" '"to":"idle"'
check contains "$(sed -n 1p "$TRANS")" '"evidence":"resting-prompt"'
check contains "$(sed -n 1p "$TRANS")" '"attempt":1'
check contains "$(sed -n 1p "$TRANS")" '"action":"observe"'
check contains "$(sed -n 2p "$TRANS")" '"from":"idle"'
check contains "$(sed -n 2p "$TRANS")" '"to":"working"'
check contains "$(sed -n 2p "$TRANS")" '"evidence":"busy-marker"'
check contains "$(sed -n 3p "$TRANS")" '"from":"working"'
check contains "$(sed -n 3p "$TRANS")" '"to":"idle"'
# The second entry into idle is attempt 2, and the lines stayed in order: a
# rewrite or a lost append would change the sequence or its length.
check contains "$(sed -n 3p "$TRANS")" '"attempt":2'
check test "$(sed -E 's/.*"to":"([^"]*)".*/\1/' "$TRANS" | paste -sd, -)" = idle,working,idle
# The ledger and the JSON agree: existing keys are still there, and the new
# fields read the same line the writer appended.
since=$(sed -n 3p "$TRANS" | sed -E 's/.*"at":"([^"]*)".*/\1/')
check json_ok "$out"
check contains "$out" '"state": "unknown"'
check contains "$out" '"session_state": "idle"'
check contains "$out" '"evidence": {'
check contains "$out" '"since": "'"$since"'"'
check contains "$out" '"attempts": 2'
check contains "$out" '"transitions": ['
check test "$(printf '%s' "$out" | grep -o '"at": "' | wc -l | tr -d ' ')" = 3
check contains "$out" '"phrase": "idle, 2 retries, since '"${since:11:5}"'"'
# A poll with no change appends nothing.
"$TOOL" --root "$REPO" status --json --no-gh test-999 >/dev/null
check test "$(wc -l <"$TRANS" | tr -d ' ')" = 3
# sessions exposes the same fields on its row, beside the keys it already had.
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"name": "test-999"'
check contains "$out" '"worktree":'
check contains "$out" '"since": "'"$since"'"'
check contains "$out" '"attempts": 2'
check contains "$out" '"transitions": ['
check contains "$out" '"phrase": "idle, 2 retries, since '"${since:11:5}"'"'
check test "$(wc -l <"$TRANS" | tr -d ' ')" = 3

# Rotation is bounded and keeps a whole line: a ledger at the cap is renamed
# to .1 before the append, so the new file starts with this transition and the
# old file, not a truncated line, holds the history.
{ sed -n 3p "$TRANS"; head -c 1048576 /dev/zero | tr '\0' 'x'; } >"$TRANS.over"
mv -f "$TRANS.over" "$TRANS"
fake_session test-999 "$BUSY_PANE"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check test -f "$TRANS.1"
check test "$(wc -l <"$TRANS" | tr -d ' ')" = 1
check contains "$(cat "$TRANS")" '"from":"idle"'
check contains "$(cat "$TRANS")" '"to":"working"'
check contains "$out" '"attempts": 1'
rm -f "$TRANS" "$TRANS.1"
