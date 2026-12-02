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
    "$TOOL" --root "$REPO" tail "$@" 2>"$TMP/tail.err"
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
if out=$("$TOOL" --root "$REPO" tail test-tail); then rc=0; else rc=$?; fi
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
"$TOOL" --root "$REPO" tail test-tail --follow --until done \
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
if out=$("$TOOL" --root "$REPO" tail test-gone 2>"$TMP/tail.err"); then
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
if out=$("$TOOL" --root "$REPO" tail 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'tail: NAME is required'
if out=$("$TOOL" --root "$REPO" tail bad/name 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'tail: invalid name'
if out=$("$TOOL" --root "$REPO" tail test-tail --until done 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --until needs --follow'
if out=$("$TOOL" --root "$REPO" tail test-tail --follow --until later 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --until only knows done'
if out=$("$TOOL" --root "$REPO" tail test-tail --lines 0 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --lines must be at least 1'
if out=$("$TOOL" --root "$REPO" tail test-tail --interval 0 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: --interval must be a positive number of seconds'
if out=$("$TOOL" --root "$REPO" tail test-tail --bogus 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'tail: unsupported argument: --bogus'

# ---- attach: the argv, the working warning and detach-on-done (#29) ----
# attach is the one action that needs a terminal, so the construction is read
# through --print and the detach-on-done run is driven on a pty the way a
# human runs it, against the fake tmux only. Nothing here starts a real
# Freebuff or a real tmux client.
fake_session test-attach "$IDLE_PANE"
ATTACH_WT="$REPO/.worktrees/test-attach"
rm -rf "$ATTACH_WT"
: >"$FAKE_DIR/attached"
: >"$FAKE_DIR/detached"
: >"$FAKE_DIR/killed"
rm -f "$FAKE_DIR/attach_hold" "$FAKE_DIR/result_after" "$FAKE_DIR/result_path" \
    "$FAKE_DIR/has_polls"

# the plain form and the read-only one, one line each
if out=$("$TOOL" --root "$REPO" attach test-attach --print 2>"$TMP/attach.err")
then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test "$(printf '%s\n' "$out" | grep -c .)" -eq 1
check contains "$out" 'attach -t fb-test-attach'
check test -z "$(cat "$TMP/attach.err")"
out=$("$TOOL" --root "$REPO" attach test-attach -r --print)
check contains "$out" 'attach -r -t fb-test-attach'
out=$("$TOOL" --root "$REPO" attach test-attach --read-only --print)
check contains "$out" 'attach -r -t fb-test-attach'
# --print builds argv; it never starts the client
check test ! -s "$FAKE_DIR/attached"

# the name is refused before it can reach tmux's argv
if out=$("$TOOL" --root "$REPO" attach ../x --print 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'attach: invalid name'
if out=$("$TOOL" --root "$REPO" attach 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'attach: NAME is required'
if out=$("$TOOL" --root "$REPO" attach test-attach --timeout 5 --print 2>&1)
then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'attach: --timeout needs --detach-on-done'
if out=$("$TOOL" --root "$REPO" attach test-attach --detach-on-done \
    --timeout soon --print 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'attach: --timeout must be a number'
if out=$("$TOOL" --root "$REPO" attach test-attach --bogus 2>&1); then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$out" 'attach: unsupported argument: --bogus'

# a working session is warned about on stderr; an idle one is not
fake_session test-attach "$BUSY_PANE"
"$TOOL" --root "$REPO" attach test-attach --print \
    >"$TMP/attach.out" 2>"$TMP/attach.err"
check contains "$(cat "$TMP/attach.err")" 'attach: test-attach is working'
check contains "$(cat "$TMP/attach.out")" 'attach -t fb-test-attach'
fake_session test-attach "$IDLE_PANE"
"$TOOL" --root "$REPO" attach test-attach --print \
    >"$TMP/attach.out" 2>"$TMP/attach.err"
check test -z "$(cat "$TMP/attach.err")"

if command -v script >/dev/null 2>&1; then
    # detach-on-done: the run's result appears on the second poll, so the
    # watcher detaches the client once, and nothing kills the session or
    # touches its worktree.
    mkdir -p "$ATTACH_WT"
    rm -f "$ATTACH_WT/.agent-result" "$FAKE_DIR/has_polls"
    printf '2\n' >"$FAKE_DIR/result_after"
    printf '%s\n' "$ATTACH_WT/.agent-result" >"$FAKE_DIR/result_path"
    printf '60\n' >"$FAKE_DIR/attach_hold"
    : >"$FAKE_DIR/attached"
    : >"$FAKE_DIR/detached"
    : >"$FAKE_DIR/killed"
    fake_session test-attach "$IDLE_PANE"
    if script -qec "\"$TOOL\" --root \"$REPO\" attach test-attach --detach-on-done" \
        /dev/null >"$TMP/attach-pty.out" 2>"$TMP/attach-pty.err"; then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -eq 0
    check contains "$(cat "$FAKE_DIR/attached")" 'attach -t fb-test-attach'
    check test "$(grep -c . "$FAKE_DIR/detached" || true)" -eq 1
    check contains "$(cat "$FAKE_DIR/detached")" '-s fb-test-attach'
    check test -f "$ATTACH_WT/.agent-result"
    check test ! -s "$FAKE_DIR/killed"
    check test -d "$ATTACH_WT"

    # Ctrl-b d: the client leaves first, so the watcher leaves with it and
    # nothing polls a session nobody is watching
    rm -f "$FAKE_DIR/result_after" "$ATTACH_WT/.agent-result" "$FAKE_DIR/has_polls"
    : >"$FAKE_DIR/attached"
    : >"$FAKE_DIR/detached"
    printf '3\n' >"$FAKE_DIR/attach_hold"
    fake_session test-attach "$IDLE_PANE"
    if script -qec "\"$TOOL\" --root \"$REPO\" attach test-attach --detach-on-done" \
        /dev/null >/dev/null 2>&1; then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -eq 0
    check test ! -s "$FAKE_DIR/detached"
    polls_before=$(wc -l <"$FAKE_DIR/tmux.log" | tr -d ' ')
    sleep 2
    polls_after=$(wc -l <"$FAKE_DIR/tmux.log" | tr -d ' ')
    check test "$polls_before" = "$polls_after"

    # --timeout detaches and exits 2, and kills nothing
    rm -f "$ATTACH_WT/.agent-result" "$FAKE_DIR/has_polls"
    : >"$FAKE_DIR/attached"
    : >"$FAKE_DIR/detached"
    # 60 s of fake client against a one-second timeout: the margin is the
    # check. When the client can end before the watcher has had a chance to
    # run, `attach` reads a plain client-leaves detach and exits 0, which is
    # what the old six-second hold produced once on a loaded runner (#515).
    # The watcher detaches long before this, and one that never fires fails
    # the check after a bounded 60 s instead of hanging the job.
    printf '600\n' >"$FAKE_DIR/attach_hold"
    fake_session test-attach "$IDLE_PANE"
    start=$(date +%s)
    if script -qec "\"$TOOL\" --root \"$REPO\" attach test-attach \
        --detach-on-done --timeout 1" /dev/null >/dev/null 2>&1; then
        rc=0
    else
        rc=$?
    fi
    elapsed=$(($(date +%s) - start))
    # A 0 here means the client left before the one-second timeout, and the
    # check cannot say which path won: `script` losing its pty, a stale result
    # handing --detach-on-done the race, or the timeout firing cleanly. It
    # happened once and cost a six-minute rerun (#515), so what the run left
    # behind is printed before the check instead of being swallowed by it.
    if [ "$rc" -ne 2 ]; then
        printf 'note attach-timeout: rc=%s elapsed=%ss attached=%s result=%s\n' \
            "$rc" "$elapsed" \
            "$(tr '\n' ' ' <"$FAKE_DIR/attached" 2>/dev/null)" \
            "$(tr '\n' ' ' <"$ATTACH_WT/.agent-result" 2>/dev/null)" >&2
    fi
    check test "$rc" -eq 2
    check test "$elapsed" -ge 1
    check test "$elapsed" -le 20
    check test "$(grep -c . "$FAKE_DIR/detached" || true)" -eq 1
    check test ! -s "$FAKE_DIR/killed"

    # --timeout counts from the command's start, not from the moment the
    # watcher is scheduled (#520). The stub clock moves one second per `+%sN`
    # read and every capture asks for 30, so the state read before the fork
    # "takes" half a minute: a watcher that took its own clock would start
    # after this deadline and then wait out the whole ten seconds, while the
    # command's own clock detaches at once. No sleep and no wall-time margin.
    rm -f "$ATTACH_WT/.agent-result" "$FAKE_DIR/has_polls"
    : >"$FAKE_DIR/attached"
    : >"$FAKE_DIR/detached"
    printf '600\n' >"$FAKE_DIR/attach_hold"
    printf '30\n' >"$FAKE_DIR/capture_clock_bumps"
    fake_session test-attach "$IDLE_PANE"
    fake_clock 1000000000 1000000000
    start=$(date +%s)
    if PATH="$FAKE_CLOCK_BIN:$PATH" script -qec "\"$TOOL\" --root \"$REPO\" attach \
        test-attach --detach-on-done --timeout 10" /dev/null >/dev/null 2>&1; then
        rc=0
    else
        rc=$?
    fi
    elapsed=$(($(date +%s) - start))
    rm -f "$FAKE_DIR/capture_clock_bumps"
    check test "$rc" -eq 2
    check test "$elapsed" -le 5
else
    printf 'skip attach detach-on-done: script(1) not found\n' >&2
fi
rm -f "$FAKE_DIR/attach_hold" "$FAKE_DIR/result_after" "$FAKE_DIR/result_path" \
    "$FAKE_DIR/has_polls"
rm -rf "$ATTACH_WT"

# ---- the command is in the help text ----
# One launch per section, the same static text (#221): each command's flags
# are in its own section (#407).
help_tail=$("$TOOL" help tail 2>&1)
help_attach=$("$TOOL" help attach 2>&1)
check contains "$help_tail" 'tail NAME [--lines N] [--follow]'
check contains "$help_tail" '--until done'
check contains "$help_attach" 'attach NAME [-r|--read-only] [--detach-on-done]'
# The option column is the renderer's (the spec's longest usage), so the
# entry and its text are two needles rather than one padding-exact line.
check contains "$help_attach" '--print'
check contains "$help_attach" 'print the tmux argv'

fake_clear
