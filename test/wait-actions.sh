#!/usr/bin/env bash
# Area: the read-only server (#19), its POST actions (#22) and the live
# terminal through ttyd (#20).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

wait_listening() {
    # wait_listening OUT ERR PID -> prints the server's URL, or returns 1
    # after naming the reason on stderr. The window is a deadline the suite
    # can scale (FB_WAIT_TIMEOUT seconds, default 60), not a fixed count of
    # sleeps: four agents on a 4-core phone once needed longer than the old
    # 10 s to reach `listening=`, and every later check then failed on a
    # missing body file instead of on the machine (#171). A server that
    # exited is said to have exited, and its own stderr is printed, because
    # a missing python3, an occupied port or a traceback is already there.
    local out=$1 err=$2 pid=$3 wait=${FB_WAIT_TIMEOUT:-60}
    local deadline base
    deadline=$(( $(date +%s) + wait ))
    while :; do
        base=$(sed -n 's/^listening=//p' "$out" 2>/dev/null | head -n 1 || true)
        if [ -n "$base" ]; then
            printf '%s\n' "$base"
            return 0
        fi
        if ! kill -0 "$pid" 2>/dev/null; then
            printf 'gui --serve (pid %s) exited before listening=:\n' "$pid" >&2
            cat "$err" >&2 2>/dev/null || true
            return 1
        fi
        if [ "$(date +%s)" -ge "$deadline" ]; then
            printf 'gui --serve (pid %s) printed no listening= within %ss:\n' \
                "$pid" "$wait" >&2
            cat "$err" >&2 2>/dev/null || true
            return 1
        fi
        sleep 0.1
    done
}

[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
rm -f "$WT/.agent-result" "$WT/.refusal"

# ---- read-only server (#19) ----

# The server shells out to sessions/status, so the same fake tmux is enough:
# two inventory rows, one orphan, and arbitrary branch text to escape.
fake_session test-999 "$IDLE_PANE"
fake_add_session ghost
printf 'state=blocked\npr=https://example.test/pr/19\ncommit=abc1234\ntests=server\n' \
    >"$WT/.agent-result"
git -C "$WT" branch -m 'evil<&"branch'

# ---- the readiness deadline (#171) ----
# A server that exited is reported as exited, with its own stderr, instead of
# leaving the rest of the area to fail on a body file that was never written.
: >"$TMP/dead.out"
printf 'python3: no such file or directory\n' >"$TMP/dead.err"
true &
dead_pid=$!
wait "$dead_pid" 2>/dev/null || true
if dead_reason=$(wait_listening "$TMP/dead.out" "$TMP/dead.err" \
    "$dead_pid" 2>&1); then dead_rc=0; else dead_rc=$?; fi
check test "$dead_rc" -ne 0
check contains "$dead_reason" 'exited before listening='
check contains "$dead_reason" 'python3: no such file or directory'

# And the window is FB_WAIT_TIMEOUT, not a fixed count of sleeps: a live
# server that never prints the line times out, naming the window it gave it.
# This shell is the live pid, so the check owns no process to reap.
if slow_reason=$(FB_WAIT_TIMEOUT=0 wait_listening "$TMP/dead.out" \
    "$TMP/dead.err" "$$" 2>&1); then slow_rc=0; else slow_rc=$?; fi
check test "$slow_rc" -ne 0
check contains "$slow_reason" 'within 0s'
check contains "$slow_reason" 'python3: no such file or directory'

if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    : >"$TMP/gui.out"
    : >"$TMP/gui.err"
    "$TOOL" --root "$REPO" gui --serve --port 0 --token s3cret \
        >"$TMP/gui.out" 2>"$TMP/gui.err" &
    gui_pid=$!
    base=$(wait_listening "$TMP/gui.out" "$TMP/gui.err" "$gui_pid") || base=''
    check test -n "$base"

    # /api/sessions is sessions --json, verbatim: the same rows the CLI lists.
    # Its bound is the slow route's, not a leaf route's 10 s: on a loaded
    # machine `sessions` alone can outlast that, and this check is about the
    # answer, not its latency (#294).
    slow_max=30
    code=$(curl -sS --max-time "$slow_max" -o "$TMP/gui.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$base/api/sessions" || true)
    check test "$code" = 200
    check json_ok "$(cat "$TMP/gui.body")"
    check contains "$(cat "$TMP/gui.body")" '"name": "test-999"'
    check contains "$(cat "$TMP/gui.body")" '"name": "ghost"'
    check contains "$(cat "$TMP/gui.body")" '"worktree": "yes"'
    check contains "$(cat "$TMP/gui.body")" '"worktree": "missing"'
    api_names=$(python3 -c 'import json,sys
print("\n".join(s["name"] for s in json.load(sys.stdin)))' \
        <"$TMP/gui.body")
    cli_names=$("$TOOL" --root "$REPO" sessions --json |
        python3 -c 'import json,sys
print("\n".join(s["name"] for s in json.load(sys.stdin)))')
    check test "$api_names" = "$cli_names"

    # The frozen dashboard is one page, escaped, with the orphan visibly
    # worktree-less: `/` is the progressive page now (#442) and only paints
    # what the file-only read knows, so the whole page lives at `/full`. It
    # shells out to `sessions` too, so it gets the same bound.
    code=$(curl -sS --max-time "$slow_max" -o "$TMP/gui.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$base/full" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/gui.body")" 'freebuff agents'
    check contains "$(cat "$TMP/gui.body")" 'no worktree'
    check contains "$(cat "$TMP/gui.body")" 'test-999'
    check contains "$(cat "$TMP/gui.body")" 'ghost'
    check contains "$(cat "$TMP/gui.body")" 'evil&lt;&amp;&quot;branch'
    case "$(cat "$TMP/gui.body")" in
        *'evil<&"branch'*) check false ;;
        *) check true ;;
    esac

    # the pane tail, and 404 for a name that does not exist
    code=$(curl -sS --max-time 10 -o "$TMP/gui.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' \
        "$base/api/session/test-999/pane" || true)
    check test "$code" = 200
    check json_ok "$(cat "$TMP/gui.body")"
    check contains "$(cat "$TMP/gui.body")" 'Enter a coding task'
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$base/api/session/nope/pane" || true)
    check test "$code" = 404

    # bad auth is 401; a crafted name never reaches a path and is 400
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        "$base/api/sessions" || true)
    check test "$code" = 401
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer wrong' "$base/api/sessions" || true)
    check test "$code" = 401
    code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' \
        "$base/api/session/../etc/pane" || true)
    check test "$code" = 400
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' \
        "$base/api/session/%2e%2e%2fetc/pane" || true)
    check test "$code" = 400

    # the token is accepted as a cookie too, and ?token= sets that cookie
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Cookie: fb_token=s3cret' "$base/api/sessions" || true)
    check test "$code" = 200
    curl -sS --max-time 10 -D "$TMP/gui.headers" -o /dev/null \
        "$base/?token=s3cret" || true
    check grep -qi '^set-cookie: fb_token=s3cret' "$TMP/gui.headers"
    check grep -qi 'httponly' "$TMP/gui.headers"

    # ---- actions (#22) ----
    # Each action is one CLI call, so the fake tmux is the observable: it
    # records kills and the literal send text, and the HTTP layer is checked
    # for its status, its body and the argv it produced.
    rm -f "$WT/.agent-result"

    # a graceful stop of an idle session kills fb-test-999 and records why
    rm -f "$WT/.supervisor.log"
    fake_session test-999 "$IDLE_PANE"
    code=$(curl -sS --max-time 30 -o "$TMP/gui.body" -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        "$base/api/session/test-999/stop?graceful=1" || true)
    check test "$code" = 202
    check contains "$(cat "$TMP/gui.body")" 'stopped=fb-test-999'
    check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
    check contains "$(cat "$WT/.supervisor.log")" 'reason=graceful'
    check contains "$(cat "$WT/.supervisor.log")" 'pane_state=idle'

    # a turn that is still working is a 409 with the CLI's message and the
    # session survives: "stopped" and "still busy" must not both be 202
    rm -f "$FAKE_DIR/pane_after_escape"
    fake_session test-999 "$BUSY_PANE"
    code=$(curl -sS --max-time 60 -o "$TMP/gui.body" -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        "$base/api/session/test-999/stop?graceful=1" || true)
    check test "$code" = 409
    check contains "$(cat "$TMP/gui.body")" 'still busy'
    check test ! -s "$FAKE_DIR/killed"
    check grep -qxF 'fb-test-999' "$FAKE_DIR/session"

    # send passes the text as one argv element: no shell, no word splitting
    fake_session test-999 "$IDLE_PANE"
    pwned="$TMP/pwned-$$"
    send_text="line one; \$(touch $pwned) && echo two"
    payload=$(printf '{"text": "%s"}' "$send_text")
    code=$(curl -sS --max-time 10 -o "$TMP/gui.body" -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        -H 'Content-Type: application/json' -d "$payload" \
        "$base/api/session/test-999/send" || true)
    check test "$code" = 202
    # send now proves the follow-up, so the accepted call answers with its line
    check contains "$(cat "$TMP/gui.body")" 'send=fb-test-999 sent=yes'
    check grep -qF -- "-l"$'\t'"$send_text"$'\t' "$FAKE_DIR/sent"
    check test ! -e "$pwned"

    # the text is body-only: a query string cannot smuggle one in
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        "$base/api/session/test-999/send?text=fromurl" || true)
    check test "$code" = 400
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        -H 'Content-Type: application/json' -d '{"text": ""}' \
        "$base/api/session/test-999/send" || true)
    check test "$code" = 400

    # ---- the page's send form (#54) ----
    # The one action that types into a live agent: a collapsed form, a
    # confirmation checkbox the server also requires, a cap and a cooldown.
    # A server of its own keeps this block clear of the cooldown the bearer
    # send above just started, and --send-max 200 proves the flag, the
    # textarea hint and the 413 together. The cooldown window is pinned to
    # 600 s through the variable the guard reads, because a real 5 s window is
    # wall clock: on a loaded machine the second post arrived after it had
    # expired and the 429 never came (#188). A user still gets the 5 s default.
    : >"$TMP/send.out"
    : >"$TMP/send.err"
    FB_GUI_SEND_INTERVAL=600 "$TOOL" --root "$REPO" gui --serve --port 0 \
        --token s3cret --send-max 200 >"$TMP/send.out" 2>"$TMP/send.err" &
    send_pid=$!
    send_base=$(wait_listening "$TMP/send.out" "$TMP/send.err" "$send_pid") ||
        send_base=''
    check test -n "$send_base"
    send_jar="$TMP/send-jar"
    # the forms are on the frozen page (#442): `/` paints the phase-1 skeleton
    # and carries no button and no nonce
    code=$(curl -sS --max-time 10 -c "$send_jar" -o "$TMP/send-page.html" \
        -w '%{http_code}' "$send_base/full?token=s3cret" || true)
    check test "$code" = 200
    send_page=$(cat "$TMP/send-page.html")
    check contains "$send_page" '<details class="send">'
    check contains "$send_page" 'action="/api/session/test-999/send"'
    check contains "$send_page" 'name="text"'
    check contains "$send_page" 'maxlength="200"'
    check contains "$send_page" 'name="confirm"'
    check contains "$send_page" 'I understand this types into the agent'
    # no script, so nothing auto-submits and Enter in the textarea is a newline
    check test -z "$(grep -i '<script' "$TMP/send-page.html" || true)"
    # an orphan is not a live session, so it gets no send form
    check test "$(grep -cF 'action="/api/session/ghost/send"' \
        "$TMP/send-page.html" || true)" = 0
    send_nonce=$(sed -n 's/.*name="nonce" value="\([^"]*\)".*/\1/p' \
        "$TMP/send-page.html" | head -n 1)
    check test -n "$send_nonce"

    # a valid form post types the text exactly as typed, once
    : >"$FAKE_DIR/sent"
    form_text='</textarea><script>alert(1)</script> & keep this'
    code=$(curl -sS --max-time 30 -o /dev/null -D "$TMP/send.headers" \
        -w '%{http_code}' -b "$send_jar" -X POST -H "Origin: $send_base" \
        --data-urlencode "nonce=$send_nonce" \
        --data-urlencode "text=$form_text" --data 'confirm=yes' \
        "$send_base/api/session/test-999/send" || true)
    check test "$code" = 303
    check test "$(grep -cF -- '-l'$'\t'"$form_text"$'\t' "$FAKE_DIR/sent")" = 1
    # The window is the pinned 600 s, so this post is inside it whatever the
    # machine's load was: the window is wall clock, so the check would
    # otherwise race it (#188).
    : >"$FAKE_DIR/sent"
    code=$(curl -sS --max-time 10 -o "$TMP/send-429.html" -w '%{http_code}' \
        -b "$send_jar" -X POST -H "Origin: $send_base" \
        --data-urlencode "nonce=$send_nonce" --data-urlencode 'text=twice' \
        --data 'confirm=yes' "$send_base/api/session/test-999/send" || true)
    check test "$code" = 429
    check test ! -s "$FAKE_DIR/sent"
    check contains "$(cat "$TMP/send-429.html")" 'one send per 600s per session'
    # the log names the length, never the text
    check contains "$(cat "$TMP/send.err")" 'length='
    check test -z "$(grep -F 'keep this' "$TMP/send.err" || true)"
    # the redirect target renders the state, not the text typed at it
    code=$(curl -sS --max-time 10 -b "$send_jar" -o "$TMP/send-after.html" \
        -w '%{http_code}' "$send_base/" || true)
    check test "$code" = 200
    check test "$(grep -cF "$form_text" "$TMP/send-after.html" || true)" = 0
    check test "$(grep -cF '</textarea><script>' "$TMP/send-after.html" || true)" = 0

    # without the checkbox the server refuses too, not just the markup
    : >"$FAKE_DIR/sent"
    code=$(curl -sS --max-time 10 -o "$TMP/send-confirm.html" \
        -w '%{http_code}' -b "$send_jar" -X POST \
        -H "Origin: $send_base" --data-urlencode "nonce=$send_nonce" \
        --data-urlencode 'text=no confirmation' \
        "$send_base/api/session/test-999/send" || true)
    check test "$code" = 400
    check test ! -s "$FAKE_DIR/sent"
    check contains "$(cat "$TMP/send-confirm.html")" 'confirmation box'

    # empty text is 400, and text over the cap is 413: neither types anything
    : >"$FAKE_DIR/sent"
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -b "$send_jar" -X POST -H "Origin: $send_base" \
        --data-urlencode "nonce=$send_nonce" --data 'text=' \
        --data 'confirm=yes' "$send_base/api/session/test-999/send" || true)
    check test "$code" = 400
    check test ! -s "$FAKE_DIR/sent"
    long_text=$(printf 'x%.0s' {1..201})
    code=$(curl -sS --max-time 10 -o "$TMP/send-413.html" -w '%{http_code}' \
        -b "$send_jar" -X POST -H "Origin: $send_base" \
        --data-urlencode "nonce=$send_nonce" \
        --data-urlencode "text=$long_text" --data 'confirm=yes' \
        "$send_base/api/session/test-999/send" || true)
    check test "$code" = 413
    check test ! -s "$FAKE_DIR/sent"
    check contains "$(cat "$TMP/send-413.html")" 'the limit is 200'

    # a stopped session is a 409 naming its state, never a new session
    fake_clear
    : >"$FAKE_DIR/sent"
    code=$(curl -sS --max-time 30 -o "$TMP/send-409.html" -w '%{http_code}' \
        -b "$send_jar" -X POST -H "Origin: $send_base" \
        --data-urlencode "nonce=$send_nonce" --data-urlencode 'text=late' \
        --data 'confirm=yes' "$send_base/api/session/test-999/send" || true)
    check test "$code" = 409
    check contains "$(cat "$TMP/send-409.html")" 'state=missing'
    check test ! -s "$FAKE_DIR/sent"
    check test ! -s "$FAKE_DIR/launch"
    fake_session test-999 "$IDLE_PANE"
    kill "$send_pid" 2>/dev/null || true
    wait "$send_pid" 2>/dev/null || true

    # every POST needs the token, even on loopback, and a refusal changes nothing
    : >"$FAKE_DIR/killed"
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        "$base/api/session/test-999/stop?graceful=1" || true)
    check test "$code" = 401
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer wrong' \
        "$base/api/session/test-999/stop?graceful=1" || true)
    check test "$code" = 401
    check test ! -s "$FAKE_DIR/killed"
    check grep -qxF 'fb-test-999' "$FAKE_DIR/session"

    # unknown name is 404; a crafted name is 400 before any path or process
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' "$base/api/session/nope/stop" || true)
    check test "$code" = 404
    code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' \
        "$base/api/session/../etc/stop" || true)
    check test "$code" = 400
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' \
        "$base/api/session/%2e%2e%2fetc/stop" || true)
    check test "$code" = 400

    # gc: dry-run reports what it would stop and changes nothing
    printf 'state=done\npr=none\n' >"$WT/.agent-result"
    fake_session test-999 "$IDLE_PANE"
    code=$(curl -sS --max-time 30 -o "$TMP/gui.body" -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' "$base/api/gc?dry=1" || true)
    check test "$code" = 202
    check contains "$(cat "$TMP/gui.body")" 'would-stop name=test-999 reason=done'
    check test ! -s "$FAKE_DIR/killed"

    # and the plain call performs it, with the CLI's own report
    code=$(curl -sS --max-time 30 -o "$TMP/gui.body" -w '%{http_code}' \
        -X POST -H 'Authorization: Bearer s3cret' "$base/api/gc" || true)
    check test "$code" = 202
    check contains "$(cat "$TMP/gui.body")" 'stop name=test-999 reason=done'
    check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
    rm -f "$WT/.agent-result"

    # --read-only answers every POST with 403 and leaves GET alone
    : >"$TMP/gui-ro.out"
    "$TOOL" --root "$REPO" gui --serve --port 0 --token s3cret \
        --read-only >"$TMP/gui-ro.out" 2>"$TMP/gui-ro.err" &
    ro_pid=$!
    ro_base=$(wait_listening "$TMP/gui-ro.out" "$TMP/gui-ro.err" "$ro_pid") ||
        ro_base=''
    check test -n "$ro_base"
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' "$ro_base/api/sessions" || true)
    check test "$code" = 403
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' \
        "$ro_base/api/session/test-999/stop" || true)
    check test "$code" = 403
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' "$ro_base/api/gc?dry=1" || true)
    check test "$code" = 403
    # the send field is refused before it is parsed: a form body past the
    # 64 KiB body cap is still 403, not 413, so it is never looked at
    : >"$FAKE_DIR/sent"
    big_text=$(printf 'x%.0s' {1..70000})
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer s3cret' \
        -H 'Content-Type: application/x-www-form-urlencoded' \
        --data-binary "nonce=x&confirm=yes&text=$big_text" \
        "$ro_base/api/session/test-999/send" || true)
    check test "$code" = 403
    check test ! -s "$FAKE_DIR/sent"
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$ro_base/api/sessions" || true)
    check test "$code" = 200

    # a generated token is printed once on startup and works
    : >"$TMP/gui-gen.out"
    : >"$TMP/gui-gen.err"
    "$TOOL" --root "$REPO" gui --serve --port 0 \
        >"$TMP/gui-gen.out" 2>"$TMP/gui-gen.err" &
    gen_pid=$!
    gen_base=$(wait_listening "$TMP/gui-gen.out" "$TMP/gui-gen.err" "$gen_pid") ||
        gen_base=''
    gen_token=$(sed -n 's/^token=//p' "$TMP/gui-gen.err" | head -n 1)
    check test -n "$gen_base"
    check test -n "$gen_token"
    check test "$(grep -c '^token=' "$TMP/gui-gen.err" || true)" = 1
    check test "$(grep -c '^token=' "$TMP/gui-gen.out" || true)" = 0
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $gen_token" "$gen_base/api/sessions" || true)
    check test "$code" = 200

    # The Refresh link exists without an explicit --token too, and the cookie
    # set by ?token= is what makes the reload work. A generated token is never
    # in the page, so the link can only be `/` (#55).
    code=$(curl -sS --max-time 10 -c "$TMP/gen-jar" -o "$TMP/gen-page.html" \
        -w '%{http_code}' "$gen_base/?token=$gen_token" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/gen-page.html")" '<a href="/">Refresh</a>'
    code=$(curl -sS --max-time 10 -b "$TMP/gen-jar" -o /dev/null \
        -w '%{http_code}' "$gen_base/" || true)
    check test "$code" = 200

    kill "$gui_pid" "$ro_pid" "$gen_pid" 2>/dev/null || true
    wait "$gui_pid" 2>/dev/null || true
    wait "$ro_pid" 2>/dev/null || true
    wait "$gen_pid" 2>/dev/null || true

    # off-loopback without an explicit token is refused before anything binds
    gui_port=$((20000 + $$ % 20000))
    if "$TOOL" --root "$REPO" gui --serve --host 0.0.0.0 \
        --port "$gui_port" >"$TMP/gui.refuse" 2>&1; then refused=0; else refused=$?; fi
    check test "$refused" -ne 0
    check contains "$(cat "$TMP/gui.refuse")" 'refusing to bind'
    if curl -sS --max-time 2 "http://127.0.0.1:$gui_port/api/sessions" \
        >/dev/null 2>&1; then still_listening=yes; else still_listening=no; fi
    check test "$still_listening" = no

    # without python3 the command explains itself and the CLI is untouched.
    # The tool is started directly, as an install does, so a port that is a
    # binary is exercised the same way (#354); bash stays on the stripped PATH
    # because the artifact's shebang needs it, and a port that delegates needs
    # it for the same reason. The check is about python3, not the interpreter.
    nopy="$TMP/nopy"
    mkdir -p "$nopy"
    ln -sf "$(command -v git)" "$nopy/git"
    ln -sf "$(command -v bash)" "$nopy/bash"
    if PATH="$nopy" "$TOOL" --root "$REPO" gui --serve \
        >"$TMP/gui.nopy" 2>&1; then nopy_rc=0; else nopy_rc=$?; fi
    check test "$nopy_rc" -ne 0
    check contains "$(cat "$TMP/gui.nopy")" 'needs python3'

    # ---- live terminal through ttyd (#20) ----
    # A fake ttyd records its argv and holds the port open, so the read-only
    # posture, the credentials, the target and the loopback bind are all
    # checkable without a real ttyd, a browser or a Freebuff session.
    TTYD_DIR="$TMP/ttyd"
    mkdir -p "$TTYD_DIR"
    cat >"$TMP/bin/ttyd" <<'FAKE_TTYD'
#!/usr/bin/env bash
# argv on separate lines, then hold the port so the server's readiness probe
# succeeds and the HTTP redirect can be observed.
d=${FAKE_TTYD_DIR:?}
port=''
for arg in "$@"; do
    printf '%s\n' "$arg" >>"$d/ttyd_argv"
done
while [ $# -gt 0 ]; do
    case "$1" in
        -p) port=$2; shift 2 ;;
        *) shift ;;
    esac
done
printf '%s\n' "$$" >"$d/ttyd_pid"
exec python3 - "$port" <<'HOLD'
import socket, sys, time
sock = socket.socket()
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
sock.bind(("127.0.0.1", int(sys.argv[1])))
sock.listen(8)
time.sleep(120)
HOLD
FAKE_TTYD
    chmod +x "$TMP/bin/ttyd"
    export FREEBUFF_TTYD="$TMP/bin/ttyd"
    export FAKE_TTYD_DIR="$TTYD_DIR"
    : >"$TTYD_DIR/ttyd_argv"
    : >"$TTYD_DIR/ttyd_pid"
    fake_session test-999 "$IDLE_PANE"

    "$TOOL" --root "$REPO" gui --serve --port 0 --token s3cret --ttyd \
        >"$TMP/ttyd.out" 2>"$TMP/ttyd.err" &
    ttyd_gui=$!
    ttyd_base=$(wait_listening "$TMP/ttyd.out" "$TMP/ttyd.err" "$ttyd_gui") ||
        ttyd_base=''
    check test -n "$ttyd_base"
    check contains "$(cat "$TMP/ttyd.out")" 'ttyd=yes'

    # the served dashboard carries one terminal link per session
    code=$(curl -sS --max-time 10 -o "$TMP/ttyd.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$ttyd_base/" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/ttyd.body")" 'href="/tty/test-999"'
    # The page says the feature is on and names the binary, so a reader can
    # check the path instead of inferring the state from the links (#254).
    check contains "$(cat "$TMP/ttyd.body")" \
        "terminal links: on ($TMP/bin/ttyd)"

    # following it starts ttyd: loopback, basic auth, the tmux target, and
    # read-only by default (ttyd is read-only unless -W is given)
    code=$(curl -sS --max-time 10 -D "$TMP/ttyd.headers" -o /dev/null \
        -w '%{http_code}' -H 'Authorization: Bearer s3cret' \
        "$ttyd_base/tty/test-999" || true)
    check test "$code" = 302
    location=$(sed -n 's/^[Ll]ocation: //p' "$TMP/ttyd.headers" |
        tr -d '\r' | head -n 1)
    check contains "$location" 'http://127.0.0.1:'
    check grep -qxF -- '-i' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- '127.0.0.1' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- '-c' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- 'fb:s3cret' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- 'attach' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- '-t' "$TTYD_DIR/ttyd_argv"
    check grep -qxF -- 'fb-test-999' "$TTYD_DIR/ttyd_argv"
    check test "$(grep -cxF -- '-W' "$TTYD_DIR/ttyd_argv" || true)" = 0
    check test "$(grep -cxF -- 'fb:s3cret' "$TTYD_DIR/ttyd_argv" || true)" = 1

    # a second click reuses the running viewer instead of starting another
    spawns=$(wc -l <"$TTYD_DIR/ttyd_argv")
    code=$(curl -sS --max-time 10 -D "$TMP/ttyd.headers2" -o /dev/null \
        -w '%{http_code}' -H 'Authorization: Bearer s3cret' \
        "$ttyd_base/tty/test-999" || true)
    check test "$code" = 302
    check test "$(wc -l <"$TTYD_DIR/ttyd_argv")" = "$spawns"
    check test "$(sed -n 's/^[Ll]ocation: //p' "$TMP/ttyd.headers2" |
        tr -d '\r' | head -n 1)" = "$location"

    # a session that is not running is refused instead of spawning ttyd
    fake_clear
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$ttyd_base/tty/test-999" || true)
    check test "$code" = 409
    fake_session test-999 "$IDLE_PANE"

    # the name goes through the phase 3 validation before any process
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$ttyd_base/tty/nope" || true)
    check test "$code" = 404
    code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' \
        "$ttyd_base/tty/..%2fetc" || true)
    check test "$code" = 400

    # stopping the server reaps the viewer it started
    viewer_pid=$(cat "$TTYD_DIR/ttyd_pid")
    check test -n "$viewer_pid"
    kill "$ttyd_gui" 2>/dev/null || true
    wait "$ttyd_gui" 2>/dev/null || true
    reaped=no
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if kill -0 "$viewer_pid" 2>/dev/null; then sleep 0.2; else reaped=yes; break; fi
    done
    check test "$reaped" = yes

    # --interactive drops ttyd's read-only default and adds -W
    : >"$TTYD_DIR/ttyd_argv"
    fake_session test-999 "$IDLE_PANE"
    "$TOOL" --root "$REPO" gui --serve --port 0 --token s3cret --ttyd \
        --interactive >"$TMP/ttyd-i.out" 2>&1 &
    ttyd_i=$!
    # This server's stdout and stderr are one file, so the reason to print is
    # the same file: an empty base means it wrote nothing useful.
    i_base=$(wait_listening "$TMP/ttyd-i.out" "$TMP/ttyd-i.out" "$ttyd_i") ||
        i_base=''
    check test -n "$i_base"
    check contains "$(cat "$TMP/ttyd-i.out")" 'interactive=yes'
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$i_base/tty/test-999" || true)
    check test "$code" = 302
    check grep -qxF -- '-W' "$TTYD_DIR/ttyd_argv"
    kill "$ttyd_i" 2>/dev/null || true
    wait "$ttyd_i" 2>/dev/null || true

    # --read-only plus --interactive is refused, not silently downgraded
    if FREEBUFF_TTYD="$TMP/bin/ttyd" "$TOOL" --root "$REPO" gui \
        --serve --port 0 --token s3cret --read-only --ttyd --interactive \
        >"$TMP/ttyd-ro.out" 2>&1; then ro_int=0; else ro_int=$?; fi
    check test "$ro_int" -ne 0
    check contains "$(cat "$TMP/ttyd-ro.out")" 'read-only'

    # --interactive alone is a usage error
    if "$TOOL" --root "$REPO" gui --serve --port 0 --interactive \
        >"$TMP/ttyd-need.out" 2>&1; then need_rc=0; else need_rc=$?; fi
    check test "$need_rc" -ne 0
    check contains "$(cat "$TMP/ttyd-need.out")" 'needs --ttyd'

    # without --ttyd the page says the feature is off, so a page with no
    # terminal links cannot read as a broken one (#254). ttyd is installed
    # here on purpose: the flag, not the binary, is what the line reports.
    FREEBUFF_TTYD="$TMP/bin/ttyd" "$TOOL" --root "$REPO" gui \
        --serve --port 0 --token s3cret \
        >"$TMP/ttyd-off.out" 2>"$TMP/ttyd-off.err" &
    ttyd_off=$!
    off_base=$(wait_listening "$TMP/ttyd-off.out" "$TMP/ttyd-off.err" \
        "$ttyd_off") || off_base=''
    check test -n "$off_base"
    code=$(curl -sS --max-time 10 -o "$TMP/ttyd-off.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$off_base/" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/ttyd-off.body")" \
        'terminal links: off (started without --ttyd)'
    check test "$(grep -c 'href="/tty/' "$TMP/ttyd-off.body" || true)" = 0
    kill "$ttyd_off" 2>/dev/null || true
    wait "$ttyd_off" 2>/dev/null || true

    # no ttyd: the server still runs, the dashboard has no links and says why
    FREEBUFF_TTYD="$TMP/not-a-ttyd" "$TOOL" --root "$REPO" gui \
        --serve --port 0 --token s3cret --ttyd \
        >"$TMP/ttyd-miss.out" 2>"$TMP/ttyd-miss.err" &
    ttyd_miss=$!
    m_base=$(wait_listening "$TMP/ttyd-miss.out" "$TMP/ttyd-miss.err" \
        "$ttyd_miss") || m_base=''
    check test -n "$m_base"
    check contains "$(cat "$TMP/ttyd-miss.out")" 'ttyd=missing'
    code=$(curl -sS --max-time 10 -o "$TMP/ttyd-miss.body" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$m_base/" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/ttyd-miss.body")" 'ttyd not found'
    check contains "$(cat "$TMP/ttyd-miss.body")" \
        'terminal links disabled: ttyd not found; install ttyd or set FREEBUFF_TTYD'
    check test "$(grep -c 'href="/tty/' "$TMP/ttyd-miss.body" || true)" = 0
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$m_base/tty/test-999" || true)
    check test "$code" = 503
    kill "$ttyd_miss" 2>/dev/null || true
    wait "$ttyd_miss" 2>/dev/null || true

    # ttyd installed while the server runs shows up at the next reload: the
    # probe is per render, not a verdict taken once at startup (#254).
    late_ttyd="$TMP/bin/ttyd-late"
    rm -f "$late_ttyd"
    FREEBUFF_TTYD="$late_ttyd" "$TOOL" --root "$REPO" gui \
        --serve --port 0 --token s3cret --ttyd \
        >"$TMP/ttyd-late.out" 2>"$TMP/ttyd-late.err" &
    ttyd_late=$!
    late_base=$(wait_listening "$TMP/ttyd-late.out" "$TMP/ttyd-late.err" \
        "$ttyd_late") || late_base=''
    check test -n "$late_base"
    code=$(curl -sS --max-time 10 -o "$TMP/ttyd-late.before" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$late_base/" || true)
    check contains "$(cat "$TMP/ttyd-late.before")" 'ttyd not found'
    ln -s "$TMP/bin/ttyd" "$late_ttyd"
    code=$(curl -sS --max-time 10 -o "$TMP/ttyd-late.after" -w '%{http_code}' \
        -H 'Authorization: Bearer s3cret' "$late_base/" || true)
    check test "$code" = 200
    check contains "$(cat "$TMP/ttyd-late.after")" \
        "terminal links: on ($late_ttyd)"
    check contains "$(cat "$TMP/ttyd-late.after")" 'href="/tty/test-999"'
    kill "$ttyd_late" 2>/dev/null || true
    wait "$ttyd_late" 2>/dev/null || true
    rm -f "$late_ttyd"

    unset FREEBUFF_TTYD FAKE_TTYD_DIR
    fake_clear
else
    printf 'skip gui server checks: python3 or curl missing\n' >&2
fi

git -C "$WT" branch -m 'test/999' 2>/dev/null || true
rm -f "$WT/.agent-result"
