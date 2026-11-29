#!/usr/bin/env bash
# Area: the state monitor — one ledger line per transition, stuck and flapping
# (#43), and one deduped issue per unclassified chrome (#44).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# A clean inventory and a ledger of its own: the monitor follows every live
# fb-* session, so a leftover one from another area would be recorded too.
fake_clear
LEDGER="$TMP/monitor.jsonl"
ERR="$TMP/monitor-err"
rm -f "$LEDGER" "$LEDGER.1" "$ERR"
MONWT="$REPO/.worktrees/test-mon"
mkdir -p "$MONWT"

mon_once() {
    # mon_once ARGS... -> one `--once` scan on $LEDGER, status in $rc, report
    # in $out and stderr in $ERR.
    if out=$(bash "$TOOL" --root "$REPO" monitor --once --ledger "$LEDGER" \
        "$@" 2>"$ERR"); then
        rc=0
    else
        rc=$?
    fi
}

# ---- a transition is recorded, a steady poll is not ----

fake_session test-mon "$IDLE_PANE"
mon_once
check test "$rc" -eq 0
check grep -qE '^ts=[0-9]+ name=test-mon state=idle prev= rule=resting-prompt$' <<<"$out"
check test "$(wc -l <"$LEDGER")" -eq 1

# Same pane again: the monitor says nothing and appends nothing.
mon_once
check test "$rc" -eq 0
check test -z "$out"
check test "$(wc -l <"$LEDGER")" -eq 1

fake_session test-mon "$BUSY_PANE"
mon_once
check contains "$out" 'state=working prev=idle rule=busy-marker'
check test "$(wc -l <"$LEDGER")" -eq 2

# done is the result file's word, and it is a transition like any other.
printf 'state=done\ncommit=abc1234\ntests=all\n' >"$MONWT/.agent-result"
mon_once
check contains "$out" 'state=done prev=working rule=result-file'
check test "$(wc -l <"$LEDGER")" -eq 3

# A poll after the transition changes nothing, even though it still runs.
mon_once
check test -z "$out"
check test "$(wc -l <"$LEDGER")" -eq 3
rm -f "$MONWT/.agent-result"

# ---- the ledger is the object #43 names, mode 0600 ----

check json_ok "$(sed -n '1p' "$LEDGER")"
check grep -qE '^\{"ts":[0-9]+,"name":"test-mon","state":"idle","prev":"","rule":"resting-prompt","fingerprint":"[^"]+","stuck_seconds":[0-9]+\}$' "$LEDGER"
check test "$(ls -ld "$LEDGER" | cut -c1-10)" = '-rw-------'

# ---- a stuck state is flagged once, not on every poll ----

# The ledger is the monitor's only memory, so seeding it is exactly what a
# monitor that has been watching for half an hour would have written.
: >"$LEDGER"
now=$(date +%s)
printf '{"ts":%s,"name":"test-mon","state":"working","prev":"idle","rule":"busy-marker","fingerprint":"seeded","stuck_seconds":0}\n' \
    "$((now - 2000))" >"$LEDGER"
fake_session test-mon "$BUSY_PANE"
mon_once --stuck-after 60
check test "$rc" -eq 0
check grep -qE 'state=working prev=working .*flag=stuck stuck_seconds=[0-9]+' <<<"$out"
check test "$(wc -l <"$LEDGER")" -eq 2

# The flag is in the ledger now, so the next poll stays quiet.
mon_once --stuck-after 60
check test -z "$out"
check test "$(wc -l <"$LEDGER")" -eq 2

# The flag does not restart the run clock: the transition out of the state
# still reports the whole time spent in it.
fake_session test-mon "$IDLE_PANE"
mon_once --stuck-after 60
check contains "$out" 'state=idle prev=working'
stuck_secs=$(sed -n 's/.*"stuck_seconds":\([0-9]*\)}$/\1/p' <<<"$(tail -n 1 "$LEDGER")")
check test "$stuck_secs" -ge 2000

# ---- four transitions in a burst produce one flapping report ----

: >"$LEDGER"
fake_session test-mon "$IDLE_PANE"
mon_once                        # 1: idle, the baseline
fake_session test-mon "$BUSY_PANE"
mon_once                        # 2: working
fake_session test-mon "$IDLE_PANE"
mon_once                        # 3: idle
fake_session test-mon "$BUSY_PANE"
mon_once --json                 # 4: working, over the threshold
check test "$rc" -eq 0
check contains "$out" '"flag":"flapping"'
check test "$(printf '%s\n' "$out" | grep -c '"flag":"flapping"')" -eq 1
flap=$(printf '%s\n' "$out" | grep '"flag":"flapping"')
check json_ok "$flap"

# A fifth transition is the same burst: it is recorded, not re-reported.
fake_session test-mon "$IDLE_PANE"
mon_once
check contains "$out" 'state=idle prev=working'
case "$out" in
    *flag=flapping*) check false ;;
    *) check true ;;
esac

# ---- --once never sleeps; one scan is one entry per changed session ----

: >"$LEDGER"
started=$(date +%s)
mon_once --interval 120
# Well under the interval, so an `--once` that fell through to the loop would
# show: a single scan is a few classifications, not a 120-second sleep.
check test "$(( $(date +%s) - started ))" -lt 60
check test "$(wc -l <"$LEDGER")" -eq 1

# ---- two monitors on one ledger: whole lines, never truncation ----

: >"$LEDGER"
fake_session test-conc0 "$BUSY_PANE"
for i in 1 2 3 4 5 6 7 8; do
    fake_add_session "test-conc$i"
done
bash "$TOOL" --root "$REPO" monitor --once --ledger "$LEDGER" \
    >/dev/null 2>&1 &
mon_a=$!
bash "$TOOL" --root "$REPO" monitor --once --ledger "$LEDGER" \
    >/dev/null 2>&1 &
mon_b=$!
if wait "$mon_a" "$mon_b"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
bad=0
while IFS= read -r line; do
    [ -n "$line" ] || continue
    json_ok "$line" || bad=$((bad + 1))
    case "$line" in
        *'"name":"test-conc'*'"fingerprint":"'*'","stuck_seconds":'*'}') ;;
        *) bad=$((bad + 1)) ;;
    esac
done <"$LEDGER"
check test "$bad" -eq 0
check test -z "$(grep -v '}$' "$LEDGER" || true)"
check test "$(wc -l <"$LEDGER")" -ge 9

# ---- the ledger rotates at --ledger-max-bytes ----

: >"$LEDGER"
rm -f "$LEDGER.1"
fake_session test-mon "$IDLE_PANE"
mon_once --ledger-max-bytes 1
check test "$(wc -l <"$LEDGER")" -eq 1
fake_session test-mon "$BUSY_PANE"
mon_once --ledger-max-bytes 1
check test -f "$LEDGER.1"
check test "$(wc -l <"$LEDGER")" -eq 1
check test "$(wc -l <"$LEDGER.1")" -eq 1

# ---- a session name from tmux is checked before use ----

printf 'fb-bad name\n' >"$FAKE_DIR/session"
: >"$LEDGER"
mon_once
check test "$rc" -eq 0
check test -z "$out"
check test "$(wc -l <"$LEDGER")" -eq 0
check contains "$(cat "$ERR")" 'invalid session name: fb-bad name'

# ---- --json is the ledger object itself ----

: >"$LEDGER"
fake_session test-mon "$BUSY_PANE"
mon_once --json
check test "$rc" -eq 0
check json_ok "$out"
check contains "$out" '"name":"test-mon"'
check contains "$out" '"state":"working"'
check contains "$out" '"stuck_seconds":0'
check test "$out" = "$(cat "$LEDGER")"

# ---- --fail-on unknown is the CI exit, not the default ----

fake_session test-mon "$NOMARKER_PANE"
: >"$LEDGER"
mon_once --fail-on unknown
check test "$rc" -eq 3
check contains "$out" 'state=unknown'
mon_once
check test "$rc" -eq 0

# ---- --file-issues: redaction, dedup, caps and a gh that cannot answer ----

# The suite never sees the real gh: the stub is first on PATH and GH_BIN names
# it. An unexpected subcommand fails closed, so a call this stub does not know
# is a test failure rather than a silent success (#45).
check test "$(command -v gh)" = "$GH_BIN"
case "$GH_BIN" in
    "$TMP"/gh-bin/gh) check true ;;
    *) check false ;;
esac
: >"$GH_LOG"
if "$GH_BIN" repo view >"$TMP/gh-bad" 2>&1; then bad_rc=0; else bad_rc=$?; fi
check test "$bad_rc" -ne 0
check contains "$(cat "$TMP/gh-bad")" 'unexpected command: repo view'
check contains "$(cat "$GH_LOG")" 'repo view'
: >"$GH_LOG"

# The label query answers from $FAKE_GH_LIST and every call fails when
# $FAKE_GH_FAIL exists; both are opt-in files in the shared harness.
rm -f "$REPO/.state-monitor-issues" "$REPO/.state-monitor-ignore" "$FAKE_GH_FAIL"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"

# A window carrying what redaction has to remove: the home directory, a
# worktree path, a long hex run and an email.
SECRET_PANE="⎘ • 6s • △▽
 home: $HOME worktree: $REPO/.worktrees/test-mon
 token: 0123456789abcdef0123456789abcdef mail: dev@example.com
 auth: Bearer abcdef1234567890 key: sk-live-0123456789abcdef"
fake_session test-mon "$SECRET_PANE"
mon_once --file-issues --dry-run
check test "$rc" -eq 0
check contains "$out" 'would-file name=test-mon'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
check contains "$out" 'home: ~'
check contains "$out" 'worktree: <worktree>'
check contains "$out" 'token: <token>'
check contains "$out" 'mail: <email>'
check contains "$out" 'auth: Bearer <token>'
check contains "$out" 'key: <token>'
case "$out" in
    *0123456789abcdef0123456789abcdef*|*"$HOME"*|*dev@example.com*|*abcdef1234567890*|*sk-live-*) check false ;;
    *) check true ;;
esac
# The marker, both timestamps and the tool label travel with the body.
check contains "$out" 'freebuff-state-fp: '
check contains "$out" 'first seen: '
check contains "$out" 'last seen: '
check contains "$out" 'tool: spawn-freebuff-agent '
fp1=$(sed -n 's/^would-file name=[^ ]* fingerprint=\([0-9a-f][0-9a-f]*\).*/\1/p' \
    <<<"$out" | head -n 1)
check test -n "$fp1"

# A worktree path that is not under this checkout, and one whose digits the
# normaliser already rewrote to <time>, must still come through as <worktree>:
# the literal $ROOT/.worktrees rule alone misses both (#212).
rm -f "$REPO/.state-monitor-issues" "$REPO/.state-monitor-ignore"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
OTHER_PANE="⎘ • 6s • △▽
 worktree: /tmp/tmp.Qj1bNgbB6s/repo/.worktrees/other-co
 build: /srv/build/.worktrees/other-co"
fake_session other-mon "$OTHER_PANE"
mon_once --file-issues --dry-run
check test "$rc" -eq 0
check contains "$out" 'would-file name=other-mon'
check contains "$out" 'worktree: <worktree>'
check contains "$out" 'build: <worktree>'
case "$out" in
    *other-co*|*Qj1bNgbB*|*/srv/build*) check false ;;
    *) check true ;;
esac
# Back to the session and state the sections below were written for.
fake_session test-mon "$SECRET_PANE"
rm -f "$REPO/.state-monitor-issues" "$REPO/.state-monitor-ignore"
: >"$LEDGER"

# An issue that already carries the marker means no create call, and the label
# set is read with the one `issue list` the issue names.
printf '<!-- freebuff-state-fp: %s -->\n\nold body\n' "$fp1" >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues
check test "$rc" -eq 0
check contains "$out" 'dedup=hit name=test-mon'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
check contains "$(cat "$GH_LOG")" \
    'issue list -R owner/repo --label state-unknown --state all --limit 200'

# A fingerprint nobody has filed is one issue, marker included, and the local
# ledger remembers it.
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues
check test "$rc" -eq 0
check contains "$out" 'filed name=test-mon fingerprint='
check contains "$out" 'url=https://example.test/issues/1'
check test "$(grep -c '^issue create' "$GH_LOG")" -eq 1
check contains "$(cat "$GH_LOG")" 'label create state-unknown -R owner/repo --force'
check contains "$(cat "$GH_LOG")" \
    'issue create -R owner/repo --label state-unknown --title monitor: unknown pane state (fp '
check contains "$(cat "$GH_LOG")" '--body'
check contains "$(cat "$GH_LOG")" "freebuff-state-fp: $fp1"
check grep -q " fp=$fp1 " "$REPO/.state-monitor-issues"

# The filing path never reads a cast: a worktree carrying one still files its
# pane issue, and no cast byte reaches the gh argv (#182).
CAST_PANE="⎘ • 6s • △▽
 cast window: cast-only-chrome-not-a-pane"
rm -f "$REPO/.state-monitor-issues"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
mkdir -p "$REPO/.worktrees/test-mon"
printf '%s\n' '{"version": 2}' \
    '[0.1, "o", "CASTMARKER-not-for-github token=Bearer abcdef1234567890"]' \
    >"$REPO/.worktrees/test-mon/session.cast"
fake_session test-mon "$CAST_PANE"
mon_once --file-issues
check test "$rc" -eq 0
check test "$(grep -c '^issue create' "$GH_LOG")" -eq 1
check test -z "$(grep -F 'CASTMARKER' "$GH_LOG" || true)"
check test -z "$(grep -F 'abcdef1234567890' "$GH_LOG" || true)"
rm -f "$REPO/.worktrees/test-mon/session.cast"
rm -f "$REPO/.state-monitor-issues"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
fake_session test-mon "$SECRET_PANE"
mon_once --file-issues
check contains "$out" 'filed name=test-mon'

# The ledger is the second layer: with the label query answering nothing, this
# machine still knows it filed that chrome.
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues
check contains "$out" 'dedup=hit name=test-mon'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# Two sessions with the same chrome are one issue; the second says why.
rm -f "$REPO/.state-monitor-issues"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
fake_session test-mon "$SECRET_PANE"
fake_add_session test-mon2
mon_once --file-issues
check test "$rc" -eq 0
check test "$(grep -c '^issue create' "$GH_LOG")" -eq 1
check contains "$out" 'dedup=hit name=test-mon2'
check test "$(grep -c 'dedup=hit' <<<"$out")" -eq 1

# --max-issues caps a run, and 0 is a valid cap.
rm -f "$REPO/.state-monitor-issues"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues --max-issues 0
check test "$rc" -eq 0
check contains "$out" 'skipped=max-issues name=test-mon'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# --ignore-fp records a persistent silence, so a known benign chrome is never
# filed again without touching code.
: >"$LEDGER"
mon_once --file-issues --ignore-fp "$fp1"
check test "$rc" -eq 0
check contains "$out" 'skipped=ignored name=test-mon'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
check grep -qxF "$fp1" "$REPO/.state-monitor-ignore"
: >"$LEDGER"
mon_once --file-issues
check contains "$out" 'skipped=ignored'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
rm -f "$REPO/.state-monitor-ignore"

# An empty window is not evidence: the chrome is gone, so nothing is filed.
printf '╭──────────╮\n╰──────────╯\n' >"$FAKE_DIR/pane"
printf 'fb-test-mon\n' >"$FAKE_DIR/session"
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues
check contains "$out" 'skipped=empty-window'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"

# A gh that cannot answer files nothing, says why and exits 0: supervision
# must not fail because GitHub does.
: >"$FAKE_GH_FAIL"
: >"$GH_LOG"
fake_session test-mon "$SECRET_PANE"
: >"$LEDGER"
mon_once --file-issues
check test "$rc" -eq 0
check contains "$out" 'skipped=gh-unavailable'
check contains "$(cat "$ERR")" 'files nothing'
check test -z "$(grep '^issue create' "$GH_LOG" || true)"
check test -z "$(grep '^label create' "$GH_LOG" || true)"
rm -f "$FAKE_GH_FAIL"

# --json keeps the stream parseable: a filing decision is one object.
: >"$GH_LOG"
: >"$LEDGER"
mon_once --file-issues --dry-run --json
check test "$rc" -eq 0
check test -z "$(grep -v '^{' <<<"$out" || true)"
check json_ok "$(tail -n 1 <<<"$out")"
check contains "$(tail -n 1 <<<"$out")" '"file_issue":"would-file"'

# The two filing files are runtime state, so the exclude list carries them.
check grep -qxF '.state-monitor-issues' "$REPO/.git/info/exclude"
check grep -qxF '.state-monitor-ignore' "$REPO/.git/info/exclude"
rm -f "$REPO/.state-monitor-issues" "$REPO/.state-monitor-ignore"
: >"$FAKE_GH_LIST"
: >"$GH_LOG"

# ---- the default ledger lives beside the other ledgers and is excluded ----

rm -f "$REPO/.state-monitor.jsonl"
fake_session test-mon "$IDLE_PANE"
if out=$(bash "$TOOL" --root "$REPO" monitor --once 2>"$ERR"); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -f "$REPO/.state-monitor.jsonl"
check contains "$(cat "$REPO/.state-monitor.jsonl")" '"state":"idle"'
check grep -qxF '.state-monitor.jsonl' "$REPO/.git/info/exclude"
rm -f "$REPO/.state-monitor.jsonl"

# ---- the flags are rejected before anything is written ----

if out=$(bash "$TOOL" --root "$REPO" monitor --fail-on nope 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" '--fail-on must be unknown'
if out=$(bash "$TOOL" --root "$REPO" monitor --ledger-max-bytes 0 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" '--ledger-max-bytes must be greater than zero'
if out=$(bash "$TOOL" --root "$REPO" monitor --max-issues x --once 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" '--max-issues must be a number'
if out=$(bash "$TOOL" --root "$REPO" monitor --ignore-fp nope --once 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" '--ignore-fp must be a hex fingerprint'
if out=$(bash "$TOOL" --root "$REPO" monitor --interval 0 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" '--interval must be a number greater than zero'
if out=$(bash "$TOOL" --root "$REPO" monitor --ledger "$TMP/no-dir/l.jsonl" \
    --once 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'ledger directory does not exist'
check contains "$(bash "$TOOL" --help 2>&1)" 'monitor [--interval N]'

fake_clear
rm -f "$LEDGER" "$LEDGER.1"

# probe: a comment-only edit, so the diff touches this area and nothing else
