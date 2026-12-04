#!/usr/bin/env bash
# Area: the session cast (#180) — `start --record` and its asciicast output,
# the vendor recorder and the builtin fallback, the byte cap, stop's gzip and
# the fields status and .agent-result carry.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# The cast's name is the shipped constant; the test spells it once here.
RECORD_FILE='session.cast'

# The cast's event times come from the stub clock, so a replay is byte for
# byte comparable instead of a race with the wall clock.
_record_path_before=$PATH
fake_clock 1000000000000000000 1000000000
PATH="$FAKE_CLOCK_BIN:$TMP/bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
unset FREEBUFF_ASCIINEMA
rm -f "$FAKE_DIR/ready_after" "$FAKE_DIR/pane_after_send"
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
# An accepted launch leaves the pane on a turn in flight, which is the proof
# the send waits for; launch_brief resets it for the next launch.
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
fake_clear

cast_replay() {
    # cast_replay FILE -> the output bytes the cast recorded, in event order.
    # A tiny reader for the one shape record_writer writes: `[t, "o", "..."]`
    # with json_str's escapes. Marker events carry no output, and \u00XX is
    # decoded for the control characters json_str escapes (ESC and friends).
    awk '
        function hex(h,   i, n, d) {
            n = 0
            h = tolower(h)
            for (i = 1; i <= length(h); i++) {
                d = index("0123456789abcdef", substr(h, i, 1)) - 1
                if (d < 0) return -1
                n = n * 16 + d
            }
            return n
        }
        /^\[[0-9]+\.[0-9]+, "o", / {
            s = $0
            sub(/^\[[0-9]+\.[0-9]+, "o", /, "", s)
            sub(/\]$/, "", s)
            s = substr(s, 2, length(s) - 2)
            out = ""
            while (length(s) > 0) {
                c = substr(s, 1, 1)
                if (c != "\\") { out = out c; s = substr(s, 2); continue }
                e = substr(s, 2, 1)
                s = substr(s, 3)
                if (e == "n") out = out "\n"
                else if (e == "t") out = out "\t"
                else if (e == "r") out = out "\r"
                else if (e == "u") {
                    out = out sprintf("%c", hex(substr(s, 1, 4)))
                    s = substr(s, 5)
                }
                else out = out e
            }
            printf "%s", out
        }
    ' "$1"
}

cast_lines_ok() {
    # cast_lines_ok FILE -> 0 when every line of the cast parses as JSON
    local line bad=0
    while IFS= read -r line; do
        json_ok "$line" || bad=$((bad + 1))
    done <"$1"
    [ "$bad" = 0 ]
}

cast_bytes_wait() {
    # cast_bytes_wait FILE EXPECTED -> wait up to 10s for the recorded bytes to
    # equal EXPECTED. Chunk boundaries move with the writer's 200 ms read
    # window, so the bytes are what a streaming assertion can name rather than
    # the number of events they arrived in. The budget covers a busy runner,
    # where the writer itself can take seconds to start before it reads the
    # fifo: at 5s the first event of the test below missed the window.
    local i=0
    while [ "$i" -lt 100 ]; do
        [ "$(cast_replay "$1")" = "$2" ] && return 0
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}

# ---- the builtin writer: one timed event per line, replayed in order ---- #

if launch_brief test-rec 2101 --no-gh --record=builtin >"$TMP/rec-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_REC="$REPO/.worktrees/test-rec"
CAST="$WT_REC/$RECORD_FILE"
check test -f "$CAST"
check contains "$(cat "$TMP/rec-start.out")" \
    'record=started mode=builtin file=session.cast'
check contains "$(cat "$WT_REC/.supervisor-record")" 'mode=builtin'
check contains "$(cat "$FAKE_DIR/pipe")" 'open fb-test-rec'
# The writer is handed to tmux under the shell that is already running, so a
# host without /usr/bin/env (or an artifact without its exec bit) still
# records: the artifact's shebang never decides whether a cast exists (#594).
check test "$(cut -d' ' -f1 <"$FAKE_DIR/pipe_cmd")" = "${BASH:-bash}"
check contains "$(cat "$FAKE_DIR/pipe_cmd")" 'record-writer --file'

header=$(head -n 1 "$CAST")
check json_ok "$header"
check contains "$header" '"version": 2'
check contains "$header" '"width": 180'
check contains "$header" '"height": 55'
check contains "$header" '"TERM":'
check contains "$header" '"SHELL_VERSION":'
check contains "$header" '"tool": {"name": "spawn-freebuff-agent"'

# ANSI escapes, quotes, backslashes, a tab and a final line with no newline:
# the bytes are what a replay must return, in order.
esc=$(printf '\033')
expected=$(printf 'first %s[1;31mred%s[0m\nquote " backslash \\ tab\tend\nno newline' "$esc" "$esc")
fake_pipe_write "$expected"
fake_pipe_write $'second line\n'
printf '%s' "$expected" >"$TMP/rec.expected"
printf '%s' 'second line
' >>"$TMP/rec.expected"
cast_replay "$CAST" >"$TMP/rec.replay"
check cmp -s "$TMP/rec.replay" "$TMP/rec.expected"
check cast_lines_ok "$CAST"
times=$(sed -n 's/^\[\([0-9][0-9]*\.[0-9][0-9]*\), .*/\1/p' "$CAST")
check test -n "$times"
check test "$(printf '%s\n' "$times" | sort -n)" = "$times"

# The cast is runtime evidence, never project content.
check test -z "$(git -C "$WT_REC" status --short)"
check contains "$(cat "$ROOT/.gitignore")" 'session.cast'

# ---- stop flushes, gzips and names the file in both records ---- #

printf 'state=done\npr=https://example.test/pr/9\n' >"$WT_REC/.agent-result"
if "$TOOL" --root "$REPO" stop test-rec >"$TMP/rec-stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$FAKE_DIR/pipe")" 'close fb-test-rec'
if command -v gzip >/dev/null 2>&1; then
    check contains "$(cat "$TMP/rec-stop.out")" 'record=closed file=session.cast.gz'
    check test -f "$WT_REC/session.cast.gz"
    check test ! -e "$WT_REC/session.cast"
    gzip -dc "$WT_REC/session.cast.gz" >"$TMP/rec.gz"
    cast_replay "$TMP/rec.gz" >"$TMP/rec.gz.replay"
    check cmp -s "$TMP/rec.gz.replay" "$TMP/rec.expected"
    OUT_REC='session.cast.gz'
else
    check test -f "$WT_REC/session.cast"
    OUT_REC='session.cast'
fi
check contains "$(cat "$WT_REC/.agent-result")" "record=$OUT_REC"
check contains "$(cat "$WT_REC/.agent-result")" 'duration='
check contains "$(cat "$WT_REC/.agent-result")" 'bytes='
check contains "$(cat "$WT_REC/.agent-result")" 'state=done'

out=$("$TOOL" --root "$REPO" status test-rec --no-gh)
check contains "$out" "record=$OUT_REC duration="
out=$("$TOOL" --root "$REPO" status test-rec --no-gh --json)
check json_ok "$out"
check contains "$out" "\"record\": \"$OUT_REC\""
check contains "$out" '"duration":'
check contains "$out" '"bytes":'

# ---- a pane that writes no newlines records while the pipe is open ---- #

# A full-screen TUI redraws with carriage returns and escapes and may not
# write `\n` for minutes. The writer reads bytes, so an event reaches the cast
# while the pipe is still open; the line reader left the header alone until
# EOF (#207). The test holds the pipe's write end and feeds it through a fifo,
# which `fake_pipe_write` cannot do because it waits for the writer to exit.
if launch_brief test-nl 2112 --no-gh --record=builtin >"$TMP/nl-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_NL="$REPO/.worktrees/test-nl"
CAST_NL="$WT_NL/$RECORD_FILE"
NONL_FIFO="$TMP/nonl.fifo"
rm -f "$NONL_FIFO"
mkfifo "$NONL_FIFO"
eval "$(cat "$FAKE_DIR/pipe_cmd") <\"$NONL_FIFO\"" >/dev/null 2>&1 &
NONL_PID=$!
# Read-write keeps both ends of the fifo open without blocking, so the writer
# never sees EOF until the test closes fd 8 at the end of the section.
exec 8<>"$NONL_FIFO"
printf 'red%s[1;31m' "$esc" >&8
check cast_bytes_wait "$CAST_NL" "red${esc}[1;31m"
printf 'raw%s[0m' "$esc" >&8
check cast_bytes_wait "$CAST_NL" "red${esc}[1;31mraw${esc}[0m"
# What `top` draws: a screen clear and rows ended with CR, split across two
# writes with no line ending to synchronise them.
top_a=$(printf '%s[H%s[2Jtop - 10:44:02 up 2 days\r\ntasks: 3 total, 1 running' "$esc" "$esc")
top_b=$(printf '\r\nCpu(s): 3.1 us')
printf '%s' "$top_a" >&8
printf '%s' "$top_b" >&8
check cast_bytes_wait "$CAST_NL" "red${esc}[1;31mraw${esc}[0m${top_a}${top_b}"
exec 8>&-
wait "$NONL_PID" 2>/dev/null || true
check cast_lines_ok "$CAST_NL"
# replay --text returns the pane's own bytes, in order, across the chunk and
# escape boundaries the writer split them on.
if "$TOOL" --root "$REPO" replay test-nl --text --unredacted \
    >"$TMP/nl-replay.out" 2>"$TMP/nl-replay.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
# --text applies CR the way a terminal does, so the row drawn last is the one
# that remains; that the cast holds the pane's bytes in order is checked on
# the cast itself, above.
check test "$(sed '1d' "$TMP/nl-replay.out")" = 'Cpu(s): 3.1 us'
check contains "$(cat "$TMP/nl-replay.err")" 'warning:'
check contains "$(cat "$TMP/nl-replay.out")" 'replay=unredacted name=test-nl'
if "$TOOL" --root "$REPO" stop test-nl >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- a session killed outside stop still leaves a readable cast ---- #

if launch_brief test-kill 2102 --no-gh --record=builtin >"$TMP/kill-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_KILL="$REPO/.worktrees/test-kill"
fake_pipe_write $'still writing\n'
"$FREEBUFF_TMUX" kill-session -t fb-test-kill
check test -f "$WT_KILL/$RECORD_FILE"
check cast_lines_ok "$WT_KILL/$RECORD_FILE"
check test "$(cast_replay "$WT_KILL/$RECORD_FILE")" = 'still writing'
# stop on the dead session settles what it left instead of forgetting it.
if "$TOOL" --root "$REPO" stop test-kill >"$TMP/kill-stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test -f "$WT_KILL/$RECORD_FILE.gz" -o -f "$WT_KILL/$RECORD_FILE"
check contains "$(cat "$TMP/kill-stop.out")" 'stopped=no (fb-test-kill not running)'

# ---- one large newline-free repaint is split into bounded events (#596) ---- #
# The escape is quadratic in the chunk's length and a TUI repaint arrives as
# one newline-free chunk, so a big frame used to stall the writer for minutes
# while the cast stopped growing. The pieces are byte ranges of the same
# stream, so replay still returns exactly what was fed in.
if launch_brief test-big 2113 --no-gh --record=builtin >"$TMP/big-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_BIG="$REPO/.worktrees/test-big"
CAST_BIG="$WT_BIG/$RECORD_FILE"
big=$(head -c 300000 /dev/zero | tr '\0' 'x')
big+=$(printf '\033[1;31mred\033[0m')
printf '%s' "$big" >"$TMP/big.expected"
fake_pipe_write "$big"
cast_replay "$CAST_BIG" >"$TMP/big.got"
check cmp -s "$TMP/big.got" "$TMP/big.expected"
check test "$(grep -c '^\[[0-9.]*, "o"' "$CAST_BIG" || true)" -gt 1
check cast_lines_ok "$CAST_BIG"
if "$TOOL" --root "$REPO" stop test-big >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- the byte cap rotates into another part and the TUI keeps running ---- #

if launch_brief test-max 2103 --no-gh --record=builtin --record-max-bytes 4096 \
    >"$TMP/max-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_MAX="$REPO/.worktrees/test-max"
CAST_MAX="$WT_MAX/$RECORD_FILE"
big=$(printf '%6000s' '' | tr ' ' x)
fake_pipe_write "$big"$'\n'
# The part that filled up says where the turn continues, and the chunk that
# did not fit opens the next part whole: a cut inside an escape sequence
# would leave a line no reader can parse (#207, #538).
check contains "$(cat "$CAST_MAX")" 'continued in session.cast.2'
check cast_lines_ok "$CAST_MAX"
check test -f "$WT_MAX/$RECORD_FILE.2"
check json_ok "$(head -n 1 "$WT_MAX/$RECORD_FILE.2")"
check contains "$(cat "$WT_MAX/$RECORD_FILE.2")" "$big"
check test "$(wc -c <"$CAST_MAX" | tr -d ' ')" -lt 4500
check contains "$(cat "$WT_MAX/.supervisor.log")" 'record=rotated part=2'
check test "$("$FREEBUFF_TMUX" has-session -t fb-test-max >/dev/null 2>&1; echo $?)" = 0
# A rotated cast is read whole: the index says how many parts the turn took
# and a replay returns the bytes the first part could not hold.
out=$("$TOOL" --root "$REPO" recordings test-max)
check contains "$out" 'parts=2'
out=$("$TOOL" --root "$REPO" recordings test-max --json)
check json_ok "$out"
check contains "$out" '"parts": 2'
out=$("$TOOL" --root "$REPO" replay test-max --text --unredacted 2>/dev/null)
check contains "$out" "$big"
printf 'state=done\npr=https://example.test/pr/11\n' >"$WT_MAX/.agent-result"
if "$TOOL" --root "$REPO" stop test-max >"$TMP/max-stop.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/max-stop.out")" 'parts=2'
if command -v gzip >/dev/null 2>&1; then
    check test -f "$WT_MAX/session.cast.gz"
    check test -f "$WT_MAX/session.cast.2.gz"
    check test ! -e "$WT_MAX/session.cast"
    check test ! -e "$WT_MAX/session.cast.2"
fi
check contains "$(cat "$WT_MAX/.agent-result")" 'parts=2'
check contains "$(cat "$WT_MAX/.supervisor-record")" 'parts=2'
out=$("$TOOL" --root "$REPO" status test-max --no-gh)
check contains "$out" 'parts=2'
out=$("$TOOL" --root "$REPO" status test-max --no-gh --json)
check json_ok "$out"
check contains "$out" '"parts": 2'

# A chunk boundary is not an event boundary, so the cap can fall inside an
# escape sequence a TUI wrote. The chunk that would cross the cap opens the
# next part whole, which leaves every line of both parts parseable (#207).
if launch_brief test-max2 2113 --no-gh --record=builtin --record-max-bytes 4096 \
    >"$TMP/max2-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_MAX2="$REPO/.worktrees/test-max2"
fake_pipe_write "$(printf '\033%.0s' {1..3000})"
check contains "$(cat "$WT_MAX2/$RECORD_FILE")" 'continued in session.cast.2'
check cast_lines_ok "$WT_MAX2/$RECORD_FILE"
check cast_lines_ok "$WT_MAX2/$RECORD_FILE.2"
check test "$(wc -c <"$WT_MAX2/$RECORD_FILE" | tr -d ' ')" -lt 4500
check test -z "$(grep -F 'truncated at' "$WT_MAX2/$RECORD_FILE" || true)"
if "$TOOL" --root "$REPO" stop test-max2 >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- auto: the vendor recorder when installed, the builtin otherwise ---- #

# A recorder that writes the v2 cast this tool replays is wrapped around the
# client, and the probe's own invocation is the one the launch reuses.
cat >"$TMP/bin/asciinema" <<'FAKE'
#!/usr/bin/env bash
# rec --append FILE -c CMD: write the header a v2 cast starts with.
[ "$1" = rec ] || exit 64
printf '%s\n' '{"version": 2, "width": 180, "height": 55}' >"$3"
exit 0
FAKE
chmod +x "$TMP/bin/asciinema"
: >"$FAKE_DIR/pipe"
if launch_brief test-auto 2104 --no-gh --record=auto >"$TMP/auto-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_AUTO="$REPO/.worktrees/test-auto"
check contains "$(cat "$FAKE_DIR/launch")" ' rec --append '
check test -z "$(grep -F ' --overwrite ' "$FAKE_DIR/launch" || true)"
check contains "$(cat "$FAKE_DIR/launch")" "$WT_AUTO/$RECORD_FILE"
check contains "$(cat "$FAKE_DIR/launch")" '-c '
check contains "$(cat "$WT_AUTO/.supervisor-record")" 'mode=asciinema'
check test "$(grep -c '^open' "$FAKE_DIR/pipe" || true)" = 0

# asciinema 3 refuses the launch wrapper's flags and writes a v3 header, so a
# recorder that cannot serve this tool's casts must never be wrapped: the start
# would spend a worktree and die before the pane was drawn.
cat >"$TMP/bin/asciinema" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' '{"version":3,"term":{"cols":80,"rows":24}}' >"$3"
exit 0
FAKE
chmod +x "$TMP/bin/asciinema"
: >"$FAKE_DIR/launch"
: >"$FAKE_DIR/pipe"
if launch_brief test-v3 2110 --no-gh >"$TMP/v3-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_V3="$REPO/.worktrees/test-v3"
check test -z "$(grep -F 'asciinema rec' "$FAKE_DIR/launch" || true)"
check contains "$(cat "$WT_V3/.supervisor-record")" 'mode=builtin'
check contains "$(cat "$WT_V3/.supervisor.log")" 'record=fallback reason=asciinema'
check test -f "$WT_V3/$RECORD_FILE"
if "$TOOL" --root "$REPO" stop test-v3 >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# A recorder that exits at once, the observed symptom of the flag clash, is the
# same fallback: the pane still boots and records through the builtin writer.
cat >"$TMP/bin/asciinema" <<'FAKE'
#!/usr/bin/env bash
echo "error: the argument '--overwrite' cannot be used with '--append'" >&2
exit 2
FAKE
chmod +x "$TMP/bin/asciinema"
: >"$FAKE_DIR/launch"
: >"$FAKE_DIR/pipe"
if launch_brief test-refuse 2111 --no-gh >"$TMP/refuse-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_REFUSE="$REPO/.worktrees/test-refuse"
check test -z "$(grep -F 'asciinema rec' "$FAKE_DIR/launch" || true)"
check contains "$(cat "$FAKE_DIR/pipe")" 'open fb-test-refuse'
check contains "$(cat "$WT_REFUSE/.supervisor-record")" 'mode=builtin'
check contains "$(cat "$WT_REFUSE/.supervisor.log")" 'record=fallback reason=asciinema'
if "$TOOL" --root "$REPO" stop test-refuse >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# The lookup is overrideable like tmux and freebuff, so a machine that has a
# real asciinema still proves the fallback: a value that does not execute.
rm -f "$TMP/bin/asciinema"
: >"$FAKE_DIR/launch"
export FREEBUFF_ASCIINEMA=/nonexistent/asciinema
: >"$FAKE_DIR/pipe"
if launch_brief test-fallback 2105 --no-gh --record=auto >"$TMP/fallback-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_FALLBACK="$REPO/.worktrees/test-fallback"
check test -z "$(grep -F 'asciinema rec' "$FAKE_DIR/launch" || true)"
check contains "$(cat "$FAKE_DIR/pipe")" 'open fb-test-fallback'
check test -f "$WT_FALLBACK/$RECORD_FILE"
check contains "$(cat "$WT_FALLBACK/.supervisor-record")" 'mode=builtin'
unset FREEBUFF_ASCIINEMA
if "$TOOL" --root "$REPO" stop test-fallback >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- off records nothing and the launch is untouched ---- #

: >"$FAKE_DIR/pipe"
if launch_brief test-off 2106 --no-gh --record=off >"$TMP/off-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_OFF="$REPO/.worktrees/test-off"
check test ! -e "$WT_OFF/$RECORD_FILE"
check test ! -e "$WT_OFF/.supervisor-record"
check test ! -s "$FAKE_DIR/pipe"
check contains "$(cat "$TMP/off-start.out")" 'started=yes'
check test -z "$(grep -F 'record=' "$TMP/off-start.out" || true)"
if "$TOOL" --root "$REPO" stop test-off >/dev/null 2>&1; then rc=0; else rc=$?; fi

# The dry-run names the recorder without creating anything.
out=$("$TOOL" --root "$REPO" start --issue 2107 --name test-dry --dry-run \
    --record=builtin 2>&1)
check contains "$out" "record=builtin file=$REPO/.worktrees/test-dry/$RECORD_FILE"
out=$("$TOOL" --root "$REPO" start --issue 2108 --name test-dry-off --dry-run \
    --record=off 2>&1)
check contains "$out" 'record=off'

# ---- reuse appends a marker to the same file, not a second recording ---- #

if launch_brief test-mark 2109 --no-gh --record=builtin >"$TMP/mark-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_MARK="$REPO/.worktrees/test-mark"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/pane_after_send"
if "$TOOL" --root "$REPO" reuse test-mark --submit-timeout 5 --poll 0.5 \
    >"$TMP/mark-reuse.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$WT_MARK/$RECORD_FILE")" '"m", "reuse generation=2"'
check test "$(find "$WT_MARK" -maxdepth 1 -name 'session.cast*' | wc -l | tr -d ' ')" = 1
check cast_lines_ok "$WT_MARK/$RECORD_FILE"
if "$TOOL" --root "$REPO" stop test-mark >/dev/null 2>&1; then rc=0; else rc=$?; fi

# The stub clock is this area's, not the suite's: later areas read real time.
PATH=$_record_path_before
export PATH
unset FREEBUFF_ASCIINEMA

# ---- replay redacts on read and never touches the file (#182) ---- #

# The restored PATH is the suite's, not this area's; the launch path still
# needs the fake stty it was given at the top.
PATH="$TMP/bin:$PATH"
export PATH
fake_clear
: >"$FAKE_DIR/ready"
printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
if launch_brief test-redact 2110 --no-gh --record=builtin >"$TMP/redact-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_REDACT="$REPO/.worktrees/test-redact"
CAST_REDACT="$WT_REDACT/$RECORD_FILE"
SECRET_TOKEN='Bearer abcdef1234567890'
SECRET_SK='sk-live-0123456789abcdef'
SECRET_JSON='{"authToken":"tok-secret-value","accessTier":"full","email":"acct@example.com"}'
SECRET_TERMUX='/data/data/com.termux/files/home/private'
SECRET_MAIL='dev@example.com'
SECRET_TEXT="$SECRET_TOKEN
$SECRET_SK
$SECRET_JSON
home: $HOME/secret/path termux: $SECRET_TERMUX mail: $SECRET_MAIL"
fake_pipe_write "$SECRET_TEXT"$'\n'
raw_before=$(cksum "$CAST_REDACT")

if "$TOOL" --root "$REPO" replay test-redact --text >"$TMP/redact-replay.out" 2>"$TMP/redact-replay.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
redacted=$(cat "$TMP/redact-replay.out")
check contains "$redacted" 'replay=redacted name=test-redact'
check contains "$redacted" 'Bearer <token>'
check contains "$redacted" '"authToken": "<token>"'
check contains "$redacted" '"accessTier": "<redacted>"'
check contains "$redacted" '"email": "<email>"'
check contains "$redacted" '<token>'
check contains "$redacted" '<email>'
check contains "$redacted" '~/secret/path'
check contains "$redacted" 'termux: ~/private'
case "$redacted" in
    *abcdef1234567890*|*sk-live-*|*tok-secret-value*|*acct@example.com*|*dev@example.com*|*"$SECRET_TERMUX"*) check false ;;
    *) check true ;;
esac
check test "$(cksum "$CAST_REDACT")" = "$raw_before"
check test -z "$(cat "$TMP/redact-replay.err")"

# --unredacted is explicit, warns on stderr and says so in the header.
# --text keeps the raw transcript on stdout instead of handing the cast to a
# player that may be installed beside the suite's stub.
if "$TOOL" --root "$REPO" replay test-redact --unredacted --text >"$TMP/raw-replay.out" 2>"$TMP/raw-replay.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/raw-replay.out")" 'replay=unredacted name=test-redact'
check contains "$(cat "$TMP/raw-replay.out")" "$SECRET_TOKEN"
check contains "$(cat "$TMP/raw-replay.out")" "$SECRET_SK"
check contains "$(cat "$TMP/raw-replay.err")" 'warning:'
check test "$(cksum "$CAST_REDACT")" = "$raw_before"

# recordings --json carries the excerpt redacted and the disk total.
out=$("$TOOL" --root "$REPO" recordings --json)
check json_ok "$out"
check contains "$out" '"recordings":'
check contains "$out" '"total_bytes":'
check contains "$out" '"name": "test-redact"'
check contains "$out" '<token>'
# The fused index still carries the event count beside the redacted excerpt.
check contains "$out" '"events":'
out=$("$TOOL" --root "$REPO" recordings test-redact)
check contains "$out" 'name=test-redact branch='
check contains "$out" 'events='
check contains "$out" 'casts=1 total_bytes='
# The project-wide total is one pass of the casts, not one fork per cast (#450).
check test "$(sed -n 's/.*casts=1 total_bytes=\([0-9][0-9]*\).*/\1/p' <<<"$out")" -gt 0
out=$("$TOOL" --root "$REPO" status test-redact --no-gh --json)
check json_ok "$out"
# The one row keeps the key and does not go looking: null is "not read" (#450).
check contains "$out" '"cast_total_bytes": null'
if "$TOOL" --root "$REPO" stop test-redact >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- export --from-record: the pane's own bytes, no vendor store needed ---- #

# The store is authoritative but belongs to the vendor, so a run whose store
# was pruned, renamed or never written still exports from the cast the launch
# piped itself (#36). Without --strip every redraw keeps its own line; with it
# the carriage returns and repeated frames collapse into what the user read.
if launch_brief test-strip 2121 --no-gh --record=builtin \
    >"$TMP/strip-start.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
WT_STRIP="$REPO/.worktrees/test-strip"
esc=$(printf '\033')
fake_pipe_write "$(printf '%s[2KDownloading 10%%\r%s[2KDownloading 20%%\rall done\n' \
    "$esc" "$esc")"
# A tool output that only quotes an escape is text, not a control sequence,
# so it must survive the stripper whole.
fake_pipe_write 'sed -n s/\n// p; printf "\033[31m"'$'\n'
# The writer reads the fifo on its own clock, so wait for the last bytes to
# reach the cast: the read below is what a reviewer runs after the fact, not a
# race with a pipe that is still open.
i=0
while [ "$i" -lt 100 ]; do
    grep -qF '033[31m' "$WT_STRIP/$RECORD_FILE" 2>/dev/null && break
    sleep 0.1
    i=$((i + 1))
done
check test "$i" -lt 100

if "$TOOL" --root "$REPO" export test-strip --from-record \
    >"$TMP/from-record.out" 2>"$TMP/from-record.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/from-record.err")" \
    'cast=session.cast name=test-strip strip=no'
check contains "$(cat "$TMP/from-record.out")" 'Downloading 10%'
check contains "$(cat "$TMP/from-record.out")" 'Downloading 20%'
check contains "$(cat "$TMP/from-record.out")" 'all done'
check contains "$(cat "$TMP/from-record.out")" \
    'sed -n s/\n// p; printf "\033[31m"'
check test -z "$(grep -F "$esc" "$TMP/from-record.out" || true)"

if "$TOOL" --root "$REPO" export test-strip --from-record --strip \
    >"$TMP/from-strip.out" 2>"$TMP/from-strip.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/from-strip.err")" 'strip=yes'
check contains "$(cat "$TMP/from-strip.out")" 'all done'
check test -z "$(grep -F 'Downloading 10%' "$TMP/from-strip.out" || true)"
check test -z "$(grep -F 'Downloading 20%' "$TMP/from-strip.out" || true)"
check test -z "$(grep -F "$esc" "$TMP/from-strip.out" || true)"
check contains "$(cat "$TMP/from-strip.out")" 'printf "\033[31m"'

# --out writes the transcript 0600, because it carries whatever the pane did.
if "$TOOL" --root "$REPO" export test-strip --from-record --out "$TMP/from-record.txt" \
    >"$TMP/from-out.out" 2>"$TMP/from-out.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/from-out.err")" "path=$TMP/from-record.txt"
check contains "$(cat "$TMP/from-record.txt")" 'all done'
check test "$(stat -c %a "$TMP/from-record.txt" 2>/dev/null ||
    stat -f %Lp "$TMP/from-record.txt" 2>/dev/null)" = 600

# A cast the writer rotated is read as one turn: every part, in order, with
# the marker that says where the next one starts.
if "$TOOL" --root "$REPO" export test-max --from-record \
    >"$TMP/from-max.out" 2>/dev/null; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/from-max.out")" "$big"
check contains "$(cat "$TMP/from-max.out")" '# continued in session.cast.2'

# A worktree with no cast is exit 3, and --strip alone is refused rather than
# silently ignored.
mkdir -p "$REPO/.worktrees/test-nocast"
if "$TOOL" --root "$REPO" export test-nocast --from-record \
    >"$TMP/nocast.out" 2>"$TMP/nocast.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 3
check contains "$(cat "$TMP/nocast.err")" 'no recording for test-nocast'
if "$TOOL" --root "$REPO" export test-strip --strip \
    >"$TMP/strip-alone.out" 2>"$TMP/strip-alone.err"; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/strip-alone.err")" '--strip needs --from-record'
if "$TOOL" --root "$REPO" export test-strip --from-record --all \
    >/dev/null 2>"$TMP/from-all.err"; then rc=0; else rc=$?; fi
check test "$rc" -ne 0
check contains "$(cat "$TMP/from-all.err")" \
    '--from-record cannot be combined with'

# ---- recordings --prune: older-than deletes old casts, keeps a live one ---- #

PRUNE_REPO="$TMP/prune-repo"
mkdir -p "$PRUNE_REPO/.worktrees/test-old" "$PRUNE_REPO/.worktrees/test-older" \
    "$PRUNE_REPO/.worktrees/test-new" "$PRUNE_REPO/.worktrees/test-live"
for rec in test-old test-older test-new test-live; do
    head -c 120 /dev/zero | tr '\0' x >"$PRUNE_REPO/.worktrees/$rec/$RECORD_FILE"
done
# A rotated cast is more than one file, and pruning takes all of them (#538).
head -c 120 /dev/zero | tr '\0' x >"$PRUNE_REPO/.worktrees/test-old/$RECORD_FILE.2"
touch -d '8 days ago' "$PRUNE_REPO/.worktrees/test-old/$RECORD_FILE"
touch -d '30 days ago' "$PRUNE_REPO/.worktrees/test-older/$RECORD_FILE"
touch -d '1 day ago' "$PRUNE_REPO/.worktrees/test-new/$RECORD_FILE"
touch -d '1 day ago' "$PRUNE_REPO/.worktrees/test-live/$RECORD_FILE"
fake_session test-live "$IDLE_PANE"
out=$("$TOOL" --root "$PRUNE_REPO" recordings --prune --older-than 7)
check contains "$out" 'pruned=2 bytes='
check contains "$out" 'kept=2'
check test ! -e "$PRUNE_REPO/.worktrees/test-old/$RECORD_FILE"
check test ! -e "$PRUNE_REPO/.worktrees/test-old/$RECORD_FILE.2"
check test ! -e "$PRUNE_REPO/.worktrees/test-older/$RECORD_FILE"
check test -f "$PRUNE_REPO/.worktrees/test-new/$RECORD_FILE"
check test -f "$PRUNE_REPO/.worktrees/test-live/$RECORD_FILE"
check contains "$out" 'prune=skipped reason=live name=test-live'
check test -z "$(grep 'name=test-live$' <<<"$(grep '^prune=deleted' <<<"$out" || true)" || true)"

# ---- recordings --prune --max-bytes stops at the cap and keeps the newest ---- #

CAP_REPO="$TMP/cap-repo"
mkdir -p "$CAP_REPO/.worktrees/test-cap-old" \
    "$CAP_REPO/.worktrees/test-cap-mid" "$CAP_REPO/.worktrees/test-cap-new"
for rec in test-cap-old test-cap-mid test-cap-new; do
    head -c 300 /dev/zero | tr '\0' x >"$CAP_REPO/.worktrees/$rec/$RECORD_FILE"
done
touch -d '3 days ago' "$CAP_REPO/.worktrees/test-cap-old/$RECORD_FILE"
touch -d '2 days ago' "$CAP_REPO/.worktrees/test-cap-mid/$RECORD_FILE"
touch -d '1 day ago' "$CAP_REPO/.worktrees/test-cap-new/$RECORD_FILE"
fake_clear
out=$("$TOOL" --root "$CAP_REPO" recordings --prune --max-bytes 100)
check contains "$out" 'pruned=2 bytes=600 kept=1'
check test ! -e "$CAP_REPO/.worktrees/test-cap-old/$RECORD_FILE"
check test ! -e "$CAP_REPO/.worktrees/test-cap-mid/$RECORD_FILE"
check test -f "$CAP_REPO/.worktrees/test-cap-new/$RECORD_FILE"
check test -z "$(grep 'name=test-cap-new$' <<<"$(grep '^prune=deleted' <<<"$out" || true)" || true)"
# A cap below one cast still leaves the newest witness in place.
mkdir -p "$CAP_REPO/.worktrees/test-cap-only"
head -c 300 /dev/zero | tr '\0' x >"$CAP_REPO/.worktrees/test-cap-only/$RECORD_FILE"
touch -d '1 hour ago' "$CAP_REPO/.worktrees/test-cap-only/$RECORD_FILE"
out=$("$TOOL" --root "$CAP_REPO" recordings --prune --max-bytes 0)
check test -f "$CAP_REPO/.worktrees/test-cap-only/$RECORD_FILE"
check test ! -e "$CAP_REPO/.worktrees/test-cap-new/$RECORD_FILE"
check contains "$out" 'pruned=1 bytes=300 kept=1'

# Leave the suite's PATH as it was for the areas after this one.
PATH="$_record_path_before"
export PATH
