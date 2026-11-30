#!/usr/bin/env bash
# Area: the bounded capacity-queue policy (#269). A queued turn is not work,
# so the actor waits without pressing a key, leaves the model within one
# shared budget, or prints the exhausted verdict and types nothing more. Every
# check reads the keys the fake tmux received, so the silence is proved rather
# than assumed; no test sits in a real queue. The watcher replays the same
# corpus fixture: its line names the switch it made (`held=none`) and the
# verdict it reached (#270).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PATH="$TMP/bin:$PATH"
export PATH

# Every wait here is a count, and the count is the evidence: the queue fixture
# says `about 300s`, so a 120s budget polled every 0.5s would be ~240 sleeps
# before the switch. The ETA short-circuit has to keep that near a handful.
cat >"$TMP/bin/sleep" <<FAKE
#!/usr/bin/env bash
printf 'x\n' >>"\${FAKE_TMUX_DIR:?}/sleeps"
exit 0
FAKE
chmod +x "$TMP/bin/sleep"

sleeps() {
    wc -l <"$FAKE_DIR/sleeps" 2>/dev/null | tr -d ' '
}

typed_literals() {
    # typed_literals -> one line per literal text the fake tmux was handed.
    # `send-keys -t S -l TEXT` records TEXT as the fifth tab field, so a held
    # message would show up here and a key press would not.
    awk -F'\t' '$4 == "-l" { print $5 }' "$FAKE_DIR/sent" 2>/dev/null
}

enters() {
    # enters -> how many Enter keys the fake tmux received
    awk -F'\t' '$4 == "C-m"' "$FAKE_DIR/sent" 2>/dev/null | wc -l | tr -d ' '
}

ledger() {
    printf '%s/%s' "$REPO" '.supervisor-transitions.jsonl'
}

reset_ledger() {
    : >"$(ledger)"
    rm -f "$REPO/.supervisor-models"
    : >"$FAKE_DIR/sleeps"
}

seed_switches() {
    # seed_switches N: N switches already spent today by test-999, in the
    # ledger's own shape, so the budget is read back instead of assumed
    local i day ts file
    day=$(date -u '+%Y-%m-%d')
    ts=$(date +%s)
    file=$(ledger)
    : >"$file"
    i=1
    while [ "$i" -le "$1" ]; do
        printf '{"ts":%s,"at":"%sT00:00:00Z","name":"test-999","session":"fb-test-999","from":"Beam 1.0","to":"model-switch","evidence":"capacity-queue","model":"Beam 1.0","position":"453","attempt":%s,"action":"switch"}\n' \
            "$ts" "$day" "$i" >>"$file"
        i=$((i + 1))
    done
}

resting_after_escape() {
    # The pane Escape leaves behind: the parked turn abandoned, still on the
    # model that queued
    printf '%s\n' '╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 Beam 1.0 • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
}

queue_setup() {
    # queue_setup: a session parked in the capacity queue, with the picker and
    # the pane the switch leaves behind. The ledger is deliberately kept: the
    # budget is one per session across runs, which is what these checks read.
    fake_clear
    # classify_state reads the pane's session by name, and the policy's callers
    # expect the worktree the session was launched in to exist.
    mkdir -p "$WT"
    fake_session test-999 "$(pane_corpus_fixture queueing)"
    printf '%s\n' "$(resting_after_escape)" >"$FAKE_DIR/pane_after_escape"
    printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
    printf '%s\n' "$MODEL_PROMO_PICKER_PANE" >"$FAKE_DIR/picker_pane"
    # An Enter taken by a queued model leaves the pane on the queue, not on a
    # running turn: the vendor parks the text behind the turn already in
    # flight, and its row is still the only thing in the window (#267).
    pane_corpus_fixture queueing >"$FAKE_DIR/pane_after_send"
    # The re-send after the switch begins a turn on the new model instead of
    # queueing again, so the policy has one queue to leave, not two.
    printf '%s\n' 'thinking...                                      7s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)
╰──────────────────╯
 Solar Pro 4 • high · /tmp/x/proj · /model to change · Chat: Read .task.md' \
        >"$FAKE_DIR/turn_pane"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/escaped"
    : >"$FAKE_DIR/sleeps"
}

# ---- the ETA short-circuits the wait, and the switch carries the text ----

reset_ledger
queue_setup
rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'continue the fixture work' \
    --queue-wait 120 --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 0
check contains "$out" 'queue=left'
check contains "$out" 'from=Beam 1.0'
check contains "$out" 'to=Solar Pro 4'
check contains "$out" 'switched=yes'
check contains "$out" 'proof=turn-began'
# `about 300s` against a 120s budget: waiting could not help, so it switched
# at once. The old wait loop would have been ~240 sleeps.
check test "$(sleeps)" -lt 40
# The switch's own keys: the Escape went to the queued session, and /model
# plus the held text were typed after it. (send types the text before it
# queues, so the text is not the marker of a switch; the picker is.)
check grep -qxF 'fb-test-999' "$FAKE_DIR/escaped"
check grep -qF '/model' "$FAKE_DIR/sent"
check grep -qF 'continue the fixture work' "$FAKE_DIR/sent"
check test -e "$FAKE_DIR/picker_pane"

# ---- one ledger entry per switch, naming the model and the position it left ----

check test -f "$(ledger)"
# The entry names the state it left, the transition it took, and the model
# and position it left behind.
check contains "$(cat "$(ledger)")" '"from":"queueing"'
check contains "$(cat "$(ledger)")" '"to":"model-switch"'
check contains "$(cat "$(ledger)")" '"model":"Beam 1.0"'
check contains "$(cat "$(ledger)")" '"position":"453"'
check contains "$(cat "$(ledger)")" '"attempt":1'
check test "$(grep -c '"to":"model-switch"' "$(ledger)")" -eq 1
# The model it left queued is remembered for the day, in the one set the
# launch reads, so the next start does not walk into the same wait.
check contains "$(cat "$REPO/.supervisor-models")" \
    "$(date -u '+%Y-%m-%d')$(printf '\t')Beam 1.0$(printf '\t')queued"

# ---- a second switch is the second entry, and the third is the verdict ----

queue_setup
rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'second' --queue-wait 0 \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 0
check contains "$out" 'queue=left'
check contains "$(cat "$(ledger)")" '"attempt":2'
check test "$(grep -c '"to":"model-switch"' "$(ledger)")" -eq 2

queue_setup
rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'third' --queue-wait 0 \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 2
check contains "$out" 'queue=exhausted'
check contains "$out" 'model=Beam 1.0'
check contains "$out" 'position=453'
check contains "$out" 'switches=2'
# At the verdict the pane is left exactly as it was: no Escape, no /model, no
# second switch, however long the turn stays queued (#255's rule).
check test ! -s "$FAKE_DIR/escaped"
check test -z "$(grep -F '/model' "$FAKE_DIR/sent" || true)"
check test "$(grep -c '"to":"model-switch"' "$(ledger)")" -eq 2

# ---- watch replays the queue fixture: the switch and no held text ----

# watch has no message in hand, so the switch is the whole action: it leaves
# the model and says `held=none` instead of naming a re-send that never
# happened. The queued fixture is replayed by the watcher rather than send,
# and the keys prove nothing follows the selection on the composer.
reset_ledger
queue_setup
rc=0
# The idle window is zero so the watch ends on the halted turn the switch
# left, not on the deadline; the timeout is only a backstop against a watcher
# that never sees the pane again.
out=$(bash "$TOOL" --root "$REPO" watch test-999 --queue-wait 120 \
    --idle-seconds 0 --timeout 10 --poll 1 2>&1) || rc=$?
check test "$rc" -eq 0
check contains "$out" 'state=queueing'
check contains "$out" 'queue=left'
check contains "$out" 'from=Beam 1.0'
check contains "$out" 'to=Solar Pro 4'
check contains "$out" 'switched=yes'
# No held text was rebuilt from scrollback: the line says the switch had none.
check contains "$out" 'held=none'
# The switch left the pane on the new model's resting composer, so the watch
# ended on the idle window with that state named.
check contains "$out" 'state=idle idle_seconds=0'
check grep -qxF 'fb-test-999' "$FAKE_DIR/escaped"
# Escape, /model and the picker's open-and-select Enters are the whole
# switch: no literal text after `/model`, and no extra Enter on the composer.
check test "$(typed_literals)" = '/model'
check test "$(enters)" -eq 2
check test "$(grep -c '"to":"model-switch"' "$(ledger)")" -eq 1

# ---- the exhausted verdict reaches watch, and it types nothing ----

# Two switches are already in the ledger, so the pane that is still queued
# gets the verdict instead of a third key: no Escape, no picker, no held text
# and no new ledger entry, however long the watch keeps polling.
reset_ledger
queue_setup
seed_switches 2
rc=0
out=$(bash "$TOOL" --root "$REPO" watch test-999 --queue-wait 120 \
    --timeout 1 --poll 1 2>&1) || rc=$?
check test "$rc" -eq 1
check contains "$out" 'queue=exhausted'
check contains "$out" 'model=Beam 1.0'
check contains "$out" 'position=453'
check contains "$out" 'switches=2'
check contains "$out" 'state=queueing verdict=timeout'
check test ! -s "$FAKE_DIR/escaped"
check test -z "$(typed_literals)"
check test "$(enters)" -eq 0
check test "$(grep -c '"to":"model-switch"' "$(ledger)")" -eq 2

# ---- a working turn is never read as a queue: nothing is typed at it ----

reset_ledger
fake_clear
mkdir -p "$WT"
fake_session test-999 "$BUSY_PANE"
# No queued row here: the Enter leaves the pane on the agent's own slow turn.
rm -f "$FAKE_DIR/pane_after_send"
rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'a follow-up' --queue-wait 120 \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 0
check contains "$out" 'queued=yes'
check contains "$out" 'proof=queued'
# The text queued behind the agent's own turn, which is normal; a slow turn is
# not interrupted, so no Escape and no switch.
check test ! -s "$FAKE_DIR/escaped"
check test -z "$(grep -F '/model' "$FAKE_DIR/sent" || true)"
check test ! -s "$(ledger)"

# ---- a picker with only a Paid-plan entry selects nothing ----

PAID_ONLY_PICKER_PANE=' ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 POWERFUL · Frontier models like GPT-6.1 Sol and more
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › GPT-6 Luna • high · Strong all-around · Images                             │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘'
reset_ledger
queue_setup
printf '%s\n' "$PAID_ONLY_PICKER_PANE" >"$FAKE_DIR/picker_pane"
rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'x' --queue-wait 0 \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check contains "$out" 'reason=no-target'
check contains "$out" 'switched=no'
# A Paid-plan model is not hours, so it is never chosen behind the user: the
# picker walk stops before it selects anything.
check test ! -f "$FAKE_DIR/picker_open"
check test -z "$(grep -E '^(Up|Down)' "$FAKE_DIR/sent" || true)"
check test "$(grep -c '"to":"model-switch"' "$(ledger)" || true)" -eq 0

# ---- the launch prefers a clean zero-hour model, and says so ----

fake_clear
printf '%s\tBeam 1.0\tqueued\t-\t%s\n' "$(date -u '+%Y-%m-%d')" "$(date +%s)" \
    >"$REPO/.supervisor-models"
out=$(bash "$TOOL" --root "$REPO" start --issue 2690 --name test-q \
    --branch test/q --title T --url U --dry-run 2>&1) || true
check contains "$out" 'model=auto prefer=clean-zero-hour'
check contains "$out" 'queue_wait=120s'

rm -f "$REPO/.supervisor-models"
out=$(bash "$TOOL" --root "$REPO" start --issue 2691 --name test-q2 \
    --branch test/q2 --title T --url U --dry-run 2>&1) || true
# With nothing remembered the plan names no preference: the client's own model
# is the launch, and a preference must not become a gate.
check test -z "$(grep -F 'prefer=clean-zero-hour' <<<"$out" || true)"
check contains "$out" 'queue_wait=120s'

# ---- the flag refuses a non-number instead of quietly using the default ----

rc=0
out=$(bash "$TOOL" --root "$REPO" send test-999 'x' --queue-wait nope 2>&1) ||
    rc=$?
check test "$rc" -eq 1
check contains "$out" '--queue-wait must be a number'

rm -f "$FAKE_DIR/picker_pane" "$FAKE_DIR/pane_after_model" \
    "$FAKE_DIR/pane_after_escape" "$FAKE_DIR/sleeps"
fake_clear
