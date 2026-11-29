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
check test "$(fixture_state released-retry)" = idle
check test "$(fixture_state released-before-start)" = idle
check test "$(fixture_state picker)" = unknown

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

fake_clear
