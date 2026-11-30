#!/usr/bin/env bash
# Area: `tail` — the pane for a caller with no TTY (#30): the one-shot tail,
# the follow loop's new-line rule, --until done, and the exit codes.
#
# The suite itself runs without a terminal, so every check here is also the
# "no TTY required" evidence: stdout is compared exactly, which a status line
# or a repeated pane would break. The fake tmux serves a frame sequence, so a
# poll that changes the pane needs no sleep race.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

BASE='alpha
beta
gamma
delta'

tail_frames() {
    # tail_frames FRAME... -> the fake capture-pane sequence; the last frame
    # repeats once the sequence runs out, so a follow loop that keeps polling
    # sees an unchanged pane after the interesting ones.
    local frame i=0
    rm -rf "$FAKE_DIR/pane_frames"
    mkdir -p "$FAKE_DIR/pane_frames"
    printf '0\n' >"$FAKE_DIR/pane_frame"
    for frame in "$@"; do
        i=$((i + 1))
        printf '%s\n' "$frame" >"$FAKE_DIR/pane_frames/$i"
    done
}

tail_follow() {
    # tail_follow ARGS... -> the follow loop's stdout; the exit status is the
    # caller's `$?`. stderr goes to $TMP/tail.err so a timeout message can be
    # read without polluting the comparison.
    bash "$TOOL" --root "$REPO" tail "$@" 2>"$TMP/tail.err"
}

tail_done() {
    # tail_done -> a done result file, so a --until done run stops after its
    # first poll: the frame tests then need no timeout and cannot race one.
    mkdir -p "$REPO/.worktrees/test-tail"
    printf 'state=done\npr=none\ncommit=none\ntests=none\n' \
        >"$REPO/.worktrees/test-tail/.agent-result"
}

# ---- without --follow: the pane tail, then exit ----
fake_session test-tail "$BASE"
if out=$(bash "$TOOL" --root "$REPO" tail test-tail); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$out" = "$BASE"

# ---- the follow loop prints the base once and then only new lines ----
# A done result file ends each run after one poll, so the frame sequence is
# consumed without a timeout to race and the run cannot hang.
tail_done
fake_session test-tail "$BASE"
tail_frames "$BASE" "$BASE"$'\n'"epsilon"$'\n'"zeta"
if out=$(tail_follow test-tail --follow --until done --interval 0.05); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test "$out" = "$BASE"$'\n'"epsilon"$'\n'"zeta"
check test -z "$(cat "$TMP/tail.err")"
# The base text is in the output exactly once: a second full print would show
# a second `alpha`.
check test "$(printf '%s\n' "$out" | grep -c '^alpha$')" -eq 1

# ---- a pane that scrolls by one line prints the new line only ----
fake_session test-tail "$BASE"
tail_frames "$BASE" $'beta\ngamma\ndelta\nepsilon'
if out=$(tail_follow test-tail --follow --until done --interval 0.05); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test "$out" = "$BASE"$'\n'"epsilon"
check test "$(printf '%s\n' "$out" | grep -c '^beta$')" -eq 1
check test "$(printf '%s\n' "$out" | grep -c '^delta$')" -eq 1

# ---- an in-place change does not reprint the chrome below it ----
CHROME='header
message
spinner 1
── status ──
❯ '
CHROME_CHANGED='header
message
spinner 2
── status ──
❯ '
fake_session test-tail "$CHROME"
tail_frames "$CHROME" "$CHROME_CHANGED"
if out=$(tail_follow test-tail --follow --until done --interval 0.05); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test "$out" = "$CHROME"$'\n'"spinner 2"
check test "$(printf '%s\n' "$out" | grep -c 'status')" -eq 1

# ---- an unchanging pane prints nothing after the first print ----
fake_session test-tail "$BASE"
tail_frames "$BASE"
if out=$(tail_follow test-tail --follow --until done --interval 0.05); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test "$out" = "$BASE"
# The result file is only for the frame tests; the runs below must not see it.
rm -rf "$REPO/.worktrees/test-tail"

# ---- --timeout 3 exits 2 after about three seconds ----
fake_session test-tail "$BASE"
tail_frames "$BASE"
start=$(date +%s)
if out=$(tail_follow test-tail --follow --timeout 3); then rc=0; else rc=$?; fi
elapsed=$(($(date +%s) - start))
check test "$rc" -eq 2
check test "$elapsed" -ge 3
check test "$elapsed" -le 20
check test "$out" = "$BASE"
check contains "$(cat "$TMP/tail.err")" 'tail: timeout after 3s'

# ---- --until done exits 0 when .agent-result appears ----
fake_session test-tail "$BASE"
tail_frames "$BASE"
rm -rf "$REPO/.worktrees/test-tail"
mkdir -p "$REPO/.worktrees/test-tail"
start=$(date +%s)
bash "$TOOL" --root "$REPO" tail test-tail --follow --until done \
    --interval 0.1 --timeout 10 >"$TMP/tail-until.out" 2>"$TMP/tail-until.err" &
until_pid=$!
sleep 1
printf 'state=done\npr=none\ncommit=none\ntests=none\n' \
    >"$REPO/.worktrees/test-tail/.agent-result"
if wait "$until_pid"; then rc=0; else rc=$?; fi
elapsed=$(($(date +%s) - start))
check test "$rc" -eq 0
check test "$elapsed" -ge 1
check test "$elapsed" -lt 8
check test "$(cat "$TMP/tail-until.out")" = "$BASE"
check test -z "$(cat "$TMP/tail-until.err")"
rm -rf "$REPO/.worktrees/test-tail"

# ---- a missing session is exit 5, not an empty success ----
fake_clear
if out=$(bash "$TOOL" --root "$REPO" tail test-gone 2>"$TMP/tail.err"); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 5
check test -z "$out"
check contains "$(cat "$TMP/tail.err")" 'tail: fb-test-gone is not running'
# --follow refuses at once instead of polling a session that was never there.
if out=$(tail_follow test-gone --follow --timeout 5); then rc=0; else rc=$?; fi
check test "$rc" -eq 5

# ---- the flags are validated before anything is printed ----
fake_session test-tail "$BASE"
if out=$(bash "$TOOL" --root "$REPO" tail 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'tail: NAME is required'
if out=$(bash "$TOOL" --root "$REPO" tail bad/name 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'tail: invalid name'
if out=$(bash "$TOOL" --root "$REPO" tail test-tail --until done 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --until needs --follow'
if out=$(bash "$TOOL" --root "$REPO" tail test-tail --follow --until later 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --until only knows done'
if out=$(bash "$TOOL" --root "$REPO" tail test-tail --lines 0 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --lines must be at least 1'
if out=$(bash "$TOOL" --root "$REPO" tail test-tail --interval 0 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --interval must be a positive number of seconds'
if out=$(bash "$TOOL" --root "$REPO" tail test-tail --bogus 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: unsupported argument: --bogus'

# ---- the command is in the help text ----
# One launch, two checks: the usage text is static (#221).
help=$(bash "$TOOL" --help 2>&1)
check contains "$help" 'tail NAME [--lines N] [--follow]'
check contains "$help" '--until done'

fake_clear
