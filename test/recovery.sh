#!/usr/bin/env bash
# Area: the state machine against the whole lifecycle corpus (#262). Every
# fixture is classified, then driven by the actor that accepts it, and the
# assertions read the keys the fake tmux recorded: a passive state must prove
# itself passive, and a released state must recover with exactly the keys the
# transition names. No vendor account, no network, no real model.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PATH="$TMP/bin:$PATH"
export PATH

mkdir -p "$WT"

fixture_state() {
    # fixture_state NAME -> the state `status --source pane` reports for it
    fake_session test-999 "$(pane_corpus_fixture "$1")"
    bash "$TOOL" --root "$REPO" status test-999 --source pane 2>&1 |
        sed -n 's/^session_state=//p' | head -n 1
}

typed_text() {
    # typed_text -> the literal text the fake tmux was asked to type, minus the
    # `/model` command: the composer content a passive state must never get.
    grep -F -- '-l' "$FAKE_DIR/sent" 2>/dev/null |
        grep -vF -- '-l	/model' || true
}

enters() {
    # enters -> how many Enter keys the fake tmux received
    grep -c $'\tC-m' "$FAKE_DIR/sent" 2>/dev/null || true
}

drive() {
    # drive NAME [extra watch args]: run the watcher over one fixture for one
    # poll and return its exit code, leaving output in $TMP/watch.out
    fake_session test-999 "$(pane_corpus_fixture "$1")"
    shift
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/escaped"
    bash "$TOOL" --root "$REPO" watch test-999 --timeout 1 --poll 1 "$@" \
        >"$TMP/watch.out" 2>&1
}

# ---- the classifier's table, one row per corpus fixture ----

# The corpus labels the capture, the classifier names the state: a resting pane
# drawn under an informational overlay is idle (a send works there), while the
# released-model overlay is the state that has to be left by changing model.
check test "$(fixture_state concurrent-refused)" = refused
check test "$(fixture_state hours-refused)" = refused
check test "$(fixture_state idle)" = idle
check test "$(fixture_state working)" = working
check test "$(fixture_state queueing)" = queueing
check test "$(fixture_state released-model)" = released
# The mid-run release is not idle: the message cannot be admitted until the
# retry's Enter, so the classifier names it released and the rule names the
# frame (#258).
check test "$(fixture_state released-retry)" = released
check test "$(fixture_state released-before-start)" = idle
check test "$(fixture_state picker)" = picker

# ---- passive states: the actor types nothing at them ----

# working is the agent's own turn and idle is a resting composer; a refused
# overlay takes a human decision, and an unknown frame must not be guessed at.
# A watcher over each of them sends no text and no Enter at all.
for name in working idle picker concurrent-refused hours-refused; do
    rc=0
    drive "$name" || rc=$?
    check test -z "$(typed_text)"
    check test "$(enters)" = 0
    # The deadline, not the state, ends each of these watches (§#260's
    # verdict is what says so); the point here is that nothing was typed.
    check test "$rc" -eq 1
done

# The released-model overlay without --retry-released is passive too: no Enter
# until the caller asks for the retry.
rc=0
drive released-model || rc=$?
check test "$rc" -eq 1
check test "$(enters)" = 0
check contains "$(cat "$TMP/watch.out")" 'state=released'

# status reads the same row for its reuse hint: the chooser is reuse=no, but
# the re-admitting frame takes a /new after its Enter (#258).
fake_session test-999 "$(pane_corpus_fixture released-retry)"
out=$(bash "$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'session_state=released'
check test -z "$(printf '%s\n' "$out" | grep -F 'reuse=no reason=released' || true)"

# ---- a released session recovers on the retry, and the verdict says so ----

rc=0
drive released-model --retry-released --max-retries 1 --timeout 3 || rc=$?
out=$(cat "$TMP/watch.out")
check test "$rc" -eq 1
# Exactly one Enter: the retry is the transition's key, and it is not repeated.
check test "$(enters)" = 1
check contains "$out" 'retried=yes'
check contains "$out" 'proof=turn-began'
# The retry re-admitted the session, so what the watcher reached is the turn it
# started, not a timeout (#260).
check contains "$out" 'state=working'
check contains "$out" 'verdict=timeout'

# ---- a session released forever exhausts once and stops ----

# The pane never leaves the overlay, so the one Enter cannot recover it.
mv "$FAKE_DIR/turn_pane" "$FAKE_DIR/turn_pane.off"
rc=0
drive released-model --retry-released --max-retries 1 --timeout 3 || rc=$?
out=$(cat "$TMP/watch.out")
mv "$FAKE_DIR/turn_pane.off" "$FAKE_DIR/turn_pane"
check test "$rc" -eq 1
check test "$(enters)" = 1
check contains "$out" 'state=released-retry attempts=1/1 verdict=exhausted'

# ---- the actor's key sequence per row ---- #

# send_fixture NAME TEXT -> run send over a corpus fixture, leaving the output
# in $TMP/send.out and the fake's key log for the exact-sequence assertions.
send_fixture() {
    fake_session test-999 "$(pane_corpus_fixture "$1")"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/escaped"
    bash "$TOOL" --root "$REPO" send test-999 "$2" --poll 0.1 \
        --submit-timeout 2 >"$TMP/send.out" 2>&1
}

key_arg() {
    # key_arg N -> the last argument of the Nth send-keys call (the key or the
    # literal text), with the fake's trailing tab removed by NF-1.
    awk -F'\t' -v n="$1" 'NR == n { print $(NF - 1) }' "$FAKE_DIR/sent"
}

# idle accepts the message as it is: one literal argv, then Enter.
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
if send_fixture idle 'continue the task'; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(key_arg 1)" = 'continue the task'
check test "$(key_arg 2)" = C-m
check test "$(grep -c . "$FAKE_DIR/sent")" = 2
check contains "$(cat "$TMP/send.out")" 'sent=yes proof=turn-began'

# The mid-run release accepts Enter first, then the same message: the Enter
# re-admits the session and the second Enter starts the turn. No text is typed
# while the overlay is still drawn.
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane_after_send"
if send_fixture released-retry 'continue the task'; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(key_arg 1)" = C-m
check test "$(key_arg 2)" = 'continue the task'
check test "$(key_arg 3)" = C-m
check test "$(grep -c . "$FAKE_DIR/sent")" = 3
check contains "$(cat "$TMP/send.out")" 'sent=yes proof=turn-began'
rm -f "$FAKE_DIR/pane_after_send"

# The pre-start release is a resting composer under an informational line: it
# accepts the message directly, no Enter first (#262).
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
if send_fixture released-before-start 'try again'; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(key_arg 1)" = 'try again'
check test "$(key_arg 2)" = C-m
check test "$(grep -c . "$FAKE_DIR/sent")" = 2

# ---- the rows that take no key ---- #

# The chooser needs a model; a message there is refused before any key, and
# the reason names the state so the caller knows to retry the session first.
if send_fixture released-model 'continue the task'; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/send.out")" 'reason=released-model'
check contains "$(cat "$TMP/send.out")" 'press Enter in the pane'
check test ! -s "$FAKE_DIR/sent"

# An open picker is navigation only: the actor never presses Enter on a free
# selection, and names the paid one when the marker sits on it.
if send_fixture picker 'continue the task'; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/send.out")" 'reason=model-choice'
check test ! -s "$FAKE_DIR/sent"

fake_session test-999 "$MODEL_PICKER_SCROLLED_PANE"
: >"$FAKE_DIR/sent"
if bash "$TOOL" --root "$REPO" send test-999 'continue the task' \
    --poll 0.1 --submit-timeout 2 >"$TMP/send.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/send.out")" 'reason=model-choice-paid'
check test ! -s "$FAKE_DIR/sent"

# The concurrent-session overlay takes no key: its Enter takes over a sibling,
# which is a human's decision and stops another session. The hours overlay is
# not pressed either, but send leaves it for a zero-hour model and resends the
# message (#259), which test/brief-refusals.sh proves.
for name in concurrent-refused; do
    if send_fixture "$name" 'continue the task'; then rc=0; else rc=$?; fi
    check test "$rc" -eq 1
    check contains "$(cat "$TMP/send.out")" 'no keys were sent'
    check test ! -s "$FAKE_DIR/sent"
done

# ---- an endless release spends exactly its budget ---- #

# The pane never leaves the overlay no matter how many Enters it gets. Two
# attempts, two Enters, then the verdict names the state it never left; no
# text is typed and the actor stops instead of pressing Enter forever.
mv "$FAKE_DIR/turn_pane" "$FAKE_DIR/turn_pane.off"
rc=0
drive released-retry --retry-released --max-retries 2 --timeout 30 || rc=$?
out=$(cat "$TMP/watch.out")
mv "$FAKE_DIR/turn_pane.off" "$FAKE_DIR/turn_pane"
check test "$rc" -eq 1
check test "$(enters)" = 2
check test -z "$(typed_text)"
check contains "$out" 'released=yes retry=1/2'
check contains "$out" 'retried=no reason=no-turn retry=1/2'
check contains "$out" 'retried=no reason=exhausted retry=2/2 sent=no'
check contains "$out" 'state=released-retry attempts=2/2 verdict=exhausted'

fake_clear
