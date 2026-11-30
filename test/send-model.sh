#!/usr/bin/env bash
# Area: `send --model` leaves a queued model (#268). The vendor parks a queued
# turn and keeps drawing the busy marker (#267), so the transition is Escape,
# /model, the picker walk #125 already trusts, then the caller's text. Every
# step is read back, and a step that fails types nothing more: these checks
# read the keys the fake tmux received, not the words in the line.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PATH="$TMP/bin:$PATH"
export PATH

# The real sleeps would only pay for polls: every wait here is a count.
cat >"$TMP/bin/sleep" <<FAKE
#!/usr/bin/env bash
if [ -f "\${FAKE_TMUX_DIR:?}/fast_sleep" ]; then exit 0; fi
exec "$REAL_SLEEP" "\$@"
FAKE
chmod +x "$TMP/bin/sleep"
: >"$FAKE_DIR/fast_sleep"
rm -f "$REPO/.supervisor-models"

resting_after_escape() {
    # resting_after_escape: the pane Escape leaves behind, still on the model
    # the queued turn was parked on
    printf '%s\n' 'Beam 1.0 is busy — you'"'"'re #453 in the queue (about 300s)…
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 Beam 1.0 • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
}

queue_setup() {
    # queue_setup [AFTER_ESCAPE]: a session parked in the capacity queue and
    # what its pane looks like once Escape settles it
    fake_clear
    fake_session test-999 "$(pane_corpus_fixture queueing)"
    printf '%s\n' "${1:-$(resting_after_escape)}" >"$FAKE_DIR/pane_after_escape"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/escaped"
}

# ---- the transition: Escape, /model, walk, select, re-send ----

queue_setup
printf '%s\n' "$MODEL_PROMO_PICKER_PANE" >"$FAKE_DIR/picker_pane"
printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
if bash "$TOOL" --root "$REPO" send test-999 --model 'Solar Pro 4' \
    'continue the fixture work' --submit-timeout 2 --poll 0.5 \
    >"$TMP/send.out" 2>&1; then
    rc=0
else
    rc=$?
fi
out=$(cat "$TMP/send.out")
check test "$rc" -eq 0
check contains "$out" 'queue=left'
check contains "$out" 'from=Beam 1.0'
check contains "$out" 'to=Solar Pro 4'
check contains "$out" 'steps=esc,model,walk,select,resend'
check contains "$out" 'switched=yes'
check contains "$out" 'sent=yes'
check contains "$out" 'proof=turn-began'
# The Escape went to the queued session, and the model command plus the held
# message were typed after it, not instead of it.
check grep -qxF 'fb-test-999' "$FAKE_DIR/escaped"
check grep -qF '/model' "$FAKE_DIR/sent"
check grep -qF 'continue the fixture work' "$FAKE_DIR/sent"
# Nothing was typed before the Escape: /model is the first text key.
check contains "$(sed -n '1p' "$FAKE_DIR/sent")" '/model'

# ---- the target is the model already in the footer: no key is sent ----

queue_setup
out=$(bash "$TOOL" --root "$REPO" send test-999 --model 'Beam 1.0' 'x' 2>&1) ||
    rc=$?
check test "${rc:-0}" -eq 1
check contains "$out" 'reason=same-model'
check test ! -s "$FAKE_DIR/sent"
check test ! -s "$FAKE_DIR/escaped"

# ---- Escape did not settle the pane: a draft is still in the composer ----

rc=0
queue_setup '╭──────────────────╮
│  ▍half a draft the Escape did not clear
╰──────────────────╯
 Beam 1.0 • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
out=$(bash "$TOOL" --root "$REPO" send test-999 --model 'Solar Pro 4' 'x' \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 1
check contains "$out" 'steps=esc'
check contains "$out" 'reason=draft-dirty'
check contains "$out" 'switched=no'
# Typing /model into a live draft would append to the caller's message.
check test ! -s "$FAKE_DIR/sent"

# ---- a target the picker does not list stops before the re-send ----

rc=0
queue_setup
printf '%s\n' "$MODEL_PROMO_PICKER_PANE" >"$FAKE_DIR/picker_pane"
out=$(bash "$TOOL" --root "$REPO" send test-999 --model 'gpt-9' 'x' \
    --submit-timeout 2 --poll 0.5 2>&1) || rc=$?
check test "$rc" -eq 1
check contains "$out" 'reason=no-target'
check contains "$out" 'no model matches'
check test -z "$(grep -F 'x' "$FAKE_DIR/sent" 2>/dev/null || true)"

# ---- an hours refusal after the send leaves for a zero-hour model (#259) ----
# The text was typed and refused, which is the observed cost the picker cannot
# show: its entry still says free. The same text is typed again only after the
# footer proves the zero-hour model, and the refused model is remembered.
fake_clear
fake_session test-259 "$IDLE_PANE"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_escape"
printf '%s\n' "$MODEL_CHARGED_PICKER_PANE" >"$FAKE_DIR/picker_pane"
printf '%s\n' "$MODEL_AFTER_PANE" >"$FAKE_DIR/pane_after_model"
pane_corpus_fixture hours-refused >"$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/escaped"
if bash "$TOOL" --root "$REPO" send test-259 'continue after the refusal' \
    --submit-timeout 2 --poll 0.5 >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
out=$(cat "$TMP/send.out")
check test "$rc" -eq 0
check contains "$out" 'hours=left'
check contains "$out" 'from=DeepSeek V4.1 Flash Efficient'
check contains "$out" 'to=Solar Pro 4'
check contains "$out" 'steps=esc,model,walk,select,resend'
check contains "$out" 'switched=yes sent=yes proof=turn-began'
# The refusal was dismissed first, and the text was typed twice: once refused,
# once on the model that proved free.
check grep -qxF 'fb-test-259' "$FAKE_DIR/escaped"
check test "$(grep -cF 'continue after the refusal' "$FAKE_DIR/sent")" -eq 2
check test "$(awk -F'\t' '$2 == "DeepSeek V4.1 Flash Efficient" && $4 == "costs" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
check test "$(awk -F'\t' '$2 == "Solar Pro 4" && $4 == "free" { n++ } END { print n + 0 }' "$REPO/.supervisor-models")" -eq 1
check contains "$(cat "$REPO/.supervisor-transitions.jsonl")" '"evidence":"hours-refusal"'
# The pane still lists the charged model as free, so the view's filter is the
# observed set, not the picker's line.
fake_session test-259 "$MODEL_CHARGED_PICKER_PANE"
if out=$(bash "$TOOL" --root "$REPO" models test-259 --free); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'model=Solar Pro 4 hours=free'
check test -z "$(printf '%s\n' "$out" | grep -F 'DeepSeek V4.1 Flash Efficient' || true)"
rm -f "$REPO/.supervisor-models" "$REPO/.supervisor-transitions.jsonl"
rm -f "$FAKE_DIR/picker_pane" "$FAKE_DIR/pane_after_model" \
    "$FAKE_DIR/pane_after_escape"
fake_clear
