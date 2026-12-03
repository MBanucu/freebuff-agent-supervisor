#!/usr/bin/env bash
# Area: the CLI surface, the exclude list, --json and the remaining flags.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# The help text is static, so one launch answers every help check in this
# area (#221): the same block printed again is a launch, not a check. Only the
# ones outside a checkout further down launch again, because their cwd is what
# they prove. The checks span commands, so they read `help all` (#407).
help=$("$TOOL" help all 2>&1)

out=$("$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --dry-run)

check contains "$out" "worktree=$REPO/.worktrees/test-999"
check contains "$out" "-x 180 -y 55"
check contains "$out" "result=$REPO/.worktrees/test-999/.agent-result"
check test ! -e "$REPO/.worktrees/test-999"

# The issue is also the positional (#454): `start 42` and `start issue-42` are
# `start --issue 42`, because the name a caller has in hand is the one
# `sessions` printed.
out=$("$TOOL" --root "$REPO" start 995 --name test-pos \
    --branch test/pos --title T --url U --dry-run)
check contains "$out" "worktree=$REPO/.worktrees/test-pos"
check contains "$out" 'session=fb-test-pos'
out=$("$TOOL" --root "$REPO" start issue-993 --name test-pos2 \
    --branch test/pos2 --title T --url U --dry-run)
check contains "$out" "worktree=$REPO/.worktrees/test-pos2"
if out=$("$TOOL" --root "$REPO" start nonsense --dry-run 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'start: expected an issue number, not: nonsense'
if out=$("$TOOL" --root "$REPO" start --issue 11 12 --dry-run 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'start: --issue 11 conflicts with the positional 12'

# A by-name read with no name answers with the live set (#454, #559).
if out=$("$TOOL" --root "$REPO" status 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'status: no live sessions'

out=$("$TOOL" --root "$REPO" start --issue 997 --name test-dry \
    --branch test/dry --title 'Dry issue' --url 'https://example.test/997' \
    --auto-stop --dry-run)
check contains "$out" 'autostop=yes idle_seconds=120 poll=5'
check test ! -e "$REPO/.worktrees/test-dry"

# start --prompt replaces the default brief; the flag must be accepted
out=$("$TOOL" --root "$REPO" start --issue 996 --name test-prompt \
    --branch test/prompt --title 'Prompt issue' --url 'https://example.test/996' \
    --prompt 'custom brief' --dry-run)
check contains "$out" 'session=fb-test-prompt'
check test ! -e "$REPO/.worktrees/test-prompt"
check contains "$help" '--prompt TEXT'

# ---- the preflight (#98) ----

# A healthy run says so once per check, before the plan, and ends on ok.
out=$("$TOOL" --root "$REPO" start --issue 994 --name test-preflight \
    --branch test/preflight --title T --url U --dry-run)
check contains "$out" 'preflight=tmux ok'
check contains "$out" 'preflight=freebuff ok'
check contains "$out" 'preflight=stty ok'
check contains "$out" 'preflight=git ok'
check contains "$out" 'preflight=gh ok'
check contains "$out" 'preflight=ok'
check test "$(printf '%s\n' "$out" | grep -c '^preflight=')" = 6
check contains "$out" 'worktree='
check contains "$help" '--no-check'

# A Termux-shaped PATH without tmux names the package that installs it, on a
# dry run and on a real start, and neither leaves a worktree or a branch.
mkdir -p "$TMP/termux-bin" "$TMP/nocache"
for cmd in bash git stty sha256sum cut sed sleep; do
    found=$(command -v "$cmd" || true)
    [ -z "$found" ] || ln -sf "$found" "$TMP/termux-bin/$cmd"
done
termux_start() {
    # termux_start ARGS... -> one start on a Termux-shaped PATH: the commands
    # the tool needs, no tmux, PREFIX set and no tmux cache to fall back on.
    env -u FREEBUFF_TMUX PREFIX=/data/data/com.termux/files/usr \
        XDG_CACHE_HOME="$TMP/nocache" PATH="$TMP/termux-bin" \
        FREEBUFF_BIN="$TMP/bin/freebuff" "$TOOL" --root "$REPO" "$@"
}
out=$(termux_start start --issue 89 --name test-termux --branch test/termux \
    --title T --url U --dry-run 2>&1) || true
check contains "$out" 'preflight=tmux missing=tmux hint=pkg install tmux'
check contains "$out" 'preflight=failed'
check test ! -e "$REPO/.worktrees/test-termux"
out=$(termux_start start --issue 89 --name test-termux --branch test/termux \
    --title T --url U 2>&1) || true
check contains "$out" 'hint=pkg install tmux'
check contains "$out" 'start: tmux not found'
check test ! -e "$REPO/.worktrees/test-termux"
check test ! -e "$REPO/.git/refs/heads/test/termux"

# A client that exists but cannot execute is named with its exit status: on
# Termux that is the glibc binary and its missing loader, and the old path
# reported it as a 120s readiness timeout.
printf '#!/usr/bin/env bash\nexit 127\n' >"$TMP/bin/freebuff-127"
printf '#!/usr/bin/env bash\nsleep 30\n' >"$TMP/bin/freebuff-hang"
chmod +x "$TMP/bin/freebuff-127" "$TMP/bin/freebuff-hang"
fake_clear
out=$(FREEBUFF_BIN="$TMP/bin/freebuff-127" "$TOOL" --root "$REPO" start \
    --issue 98 --name test-broken --branch test/broken --title T --url U 2>&1) || true
check contains "$out" 'preflight=freebuff error=exit_127'
check contains "$out" 'exits 127'
check test ! -e "$REPO/.worktrees/test-broken"
check test -z "$(grep -F 'fb-test-broken' "$FAKE_DIR/session" 2>/dev/null || true)"
out=$(FREEBUFF_PREFLIGHT_TIMEOUT=1 FREEBUFF_BIN="$TMP/bin/freebuff-hang" \
    "$TOOL" --root "$REPO" start --issue 97 --name test-hang \
    --branch test/hang --title T --url U 2>&1) || true
check contains "$out" 'preflight=freebuff error=timeout'
# The timeout names the knob that fixes it: a busy machine slows the version
# probe, and pointing FREEBUFF_BIN at the same client cannot help (#327).
check contains "$out" 'FREEBUFF_PREFLIGHT_TIMEOUT'
check test ! -e "$REPO/.worktrees/test-hang"

# gh is optional: a miss is reported, not fatal, because the run can still be
# named and labelled with --title/--url or --no-gh.
out=$(GH_BIN="$TMP/no-gh" "$TOOL" --root "$REPO" start --issue 95 \
    --name test-nogh --branch test/nogh --title T --url U --dry-run)
check contains "$out" 'preflight=gh missing=gh hint=install gh optional=yes'
check contains "$out" 'preflight=ok'
check contains "$out" 'worktree='

# --no-check and FREEBUFF_SKIP_PREFLIGHT=1 keep the old late lookup: no probe,
# no preflight line, and a dry run still prints the plan.
out=$(FREEBUFF_BIN="$TMP/bin/freebuff-127" "$TOOL" --root "$REPO" start \
    --issue 96 --name test-nocheck --branch test/nocheck --title T --url U \
    --dry-run --no-check)
case "$out" in *preflight=*) check false ;; *) check true ;; esac
check contains "$out" 'worktree='
out=$(FREEBUFF_SKIP_PREFLIGHT=1 FREEBUFF_BIN="$TMP/bin/freebuff-127" \
    "$TOOL" --root "$REPO" start --issue 96 --name test-nocheck \
    --branch test/nocheck --title T --url U --dry-run)
case "$out" in *preflight=*) check false ;; *) check true ;; esac

"$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start --sdk-dir "$TMP/sdk" >/dev/null

WT="$REPO/.worktrees/test-999"
check test -d "$WT"
check test -f "$WT/.task.md"
check contains "$(cat "$WT/.task.md")" 'issue #999'
check contains "$(cat "$WT/.task.md")" 'test/999'
check contains "$(cat "$WT/.task.md")" '.agent-result'
check contains "$(cat "$WT/.task.md")" 'state=blocked'
# The closing keyword is what closes the issue on merge (#420): a brief that
# only links the issue leaves it open, and a wave re-dispatches it as undone.
check contains "$(cat "$WT/.task.md")" 'Closes #999'
check test -f "$WT/local.properties"
check contains "$(cat "$WT/local.properties")" "sdk.dir=$TMP/sdk"
check test "$(git -C "$WT" branch --show-current)" = test/999
check test -z "$(git -C "$WT" status --short)"

# The branch point and the PR base are separate flags (#169): a tree cut from
# a feature branch still tells the agent to open its PR against main.
"$TOOL" --root "$REPO" start --issue 998 --name test-prbase \
    --branch test/prbase --base main --pr-base release/x --title T --url U \
    --no-start >/dev/null
check contains "$(cat "$REPO/.worktrees/test-prbase/.task.md")" '(based on `main`)'
check contains "$(grep -A1 'open a PR against' "$REPO/.worktrees/test-prbase/.task.md")" '`release/x`'
out=$("$TOOL" --root "$REPO" start --issue 998 --name test-prbase-dry \
    --branch test/prbase-dry --base main --pr-base release/x --title T --url U \
    --dry-run)
check contains "$out" 'pr_base=release/x'
check contains "$help" '--pr-base REF'
# The fixture is shared with the areas after this one, which count rows: put
# the extra worktree and branch back the way this area found them.
git -C "$REPO" worktree remove --force "$REPO/.worktrees/test-prbase" >/dev/null
check test ! -e "$REPO/.worktrees/test-prbase"

check grep -qxF '.task.md' "$REPO/.git/info/exclude"
check grep -qxF 'local.properties' "$REPO/.git/info/exclude"
check grep -qxF '.worktrees/' "$REPO/.git/info/exclude"
check grep -qxF '.agent-result' "$REPO/.git/info/exclude"
check grep -qxF '.supervisor.log' "$REPO/.git/info/exclude"
check grep -qxF '.supervisor-hours' "$REPO/.git/info/exclude"
# the listing's stalled-probe cache is run evidence in the root, not project
# content
check grep -qxF '.supervisor-stalled' "$REPO/.git/info/exclude"
# Concord's export is local coordination state, excluded the same way (#154)
check grep -qxF '.concord/' "$REPO/.git/info/exclude"

# A worktree that used its work-state tools carries .concord/WORK_STATE.json.
# It must not make the run read as dirty, while a real edit still does.
mkdir -p "$WT/.concord"
printf '{"tasks":[]}\n' >"$WT/.concord/WORK_STATE.json"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"dirty": false'
printf 'x\n' >"$WT/untracked-edit.txt"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"dirty": true'
rm -f "$WT/untracked-edit.txt"

# The JSON section reads the last recorded watcher: seed a dead pid so it
# is deterministic when this area runs alone.
printf 'autostop=pid:999999\n' >>"$WT/.supervisor.log"

# ---- machine-readable output (#17) ----

# zero sessions is an empty array, not an empty line
fake_clear
mkdir -p "$TMP/empty-json"
out=$("$TOOL" --root "$TMP/empty-json" sessions --json --no-gh)
check test "$out" = '[]'
check json_ok "$out"
# --count answers the number an empty filter drops (#570), and cannot be
# mixed with a shape that has no room for it.
out=$("$TOOL" --root "$TMP/empty-json" sessions --count --no-gh)
check test "$out" = 'active=0'
if out=$("$TOOL" --root "$TMP/empty-json" sessions --count --json --no-gh 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$out" 'sessions: --count is exclusive with --json and --json-lines'

# two rows: a live session with a worktree, and an orphan with none
fake_session test-999 "$IDLE_PANE"
fake_add_session ghost
printf 'state=blocked\npr=https://example.test/pr/17\ncommit=def5678\ntests=sessions --json\n' \
    >"$WT/.agent-result"
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"name": "test-999"'
check contains "$out" '"name": "ghost"'
check test "$(printf '%s\n' "$out" | grep -c '^  {')" = 2
check contains "$out" '"worktree": "yes"'
check contains "$out" '"worktree": "missing"'
# the count follows the same live set the rows carry
check test "$("$TOOL" --root "$REPO" sessions --count --no-gh)" = 'active=2'
# the result file outranks the pane for test-999: blocked is not done
check contains "$out" '"state": "blocked"'
check contains "$out" '"state": "idle"'
check contains "$out" '"result": "blocked"'
# a terminal run carries no idle time; the live orphan still has one (#57)
check test "$(printf '%s\n' "$out" | grep -c '"idle_seconds": null')" = 1
check test "$(printf '%s\n' "$out" | grep -c '"idle_seconds": [0-9]')" = 1
# absent values are null, not the table's `-`
check test "$(printf '%s\n' "$out" | grep -c '"result": null')" = 1
check test "$(printf '%s\n' "$out" | grep -c '"branch": null')" = 1
check test "$(printf '%s\n' "$out" | grep -c '"watcher": null')" = 1
check contains "$out" '"watcher": "dead"'
# --no-gh leaves both PR fields null instead of the table's `-`
check test "$(printf '%s\n' "$out" | grep -c '"pr": null')" = 2

# status --json round-trips the result file
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"state": "blocked"'
check contains "$out" '"result_state": "blocked"'
check contains "$out" '"result_pr": "https://example.test/pr/17"'
check contains "$out" '"result_commit": "def5678"'
check contains "$out" '"result_tests": "sessions --json"'
# this area runs with the real stty and a tty fixture that is a plain file,
# so stty cannot read it: the mode is unknown, not a guessed canonical (#100).
check contains "$out" '"running": true'
check contains "$out" '"input": "unknown"'
check contains "$out" '"session_state": "blocked"'
check contains "$out" '"idle_seconds": null'
check contains "$out" '"dirty": false'
check contains "$out" '"pane": "'

# quotes, backslashes, tabs, CR and other control bytes are escaped, never raw
printf 'col1\tcol2\r\nquote " slash \\ esc \001 end\n' >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '\t'
check contains "$out" '\r'
check contains "$out" '\\'
check contains "$out" '\"'
check contains "$out" '\u0001'
check test "$(printf '%s' "$out" | grep -c $'\t')" = 0

# The escaper replaces a whole character class in one pass instead of looping
# per byte (#441), so the bytes it is load-bearing for are the contract: a
# quote, a backslash, a tab, a newline, a CR, a backspace, a form feed, a
# control byte, DEL and a multibyte glyph all escape exactly as they always
# did.
printf 'q" b\\ t\t n\n r\r bs\b ff\f c\001 d\177 g é漢\n' >"$FAKE_DIR/pane"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check test "$(printf '%s\n' "$out" |
    grep -cF '"pane": "q\" b\\ t\t n\n r\r bs\b ff\f c\u0001 d\u007f g é漢"')" = 1
check test "$(printf '%s' "$out" | grep -c $'\001')" = 0

rm -f "$WT/.agent-result"
fake_clear

# ---- the hours ledger (#108) ----

# A live footer reading is current: status shows it without an age and names
# the source in JSON. The read writes nothing (#232): an inventory that
# appended once per live row mutated disk on a read.
rm -f "$REPO/.supervisor-hours"
fake_session test-999 "$HOURS_FOOTER_PANE"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check json_ok "$out"
check contains "$out" '"hours": {'
check contains "$out" '"value": "3/4"'
check contains "$out" '"age_seconds": 0'
check contains "$out" '"source": "footer"'
check test ! -e "$REPO/.supervisor-hours"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'hours=3/4'
check test -z "$(printf '%s\n' "$out" | grep '^hours=.*age=' || true)"
# A live read is not labelled with a source: only a ledger reading is (#393).
check test -z "$(printf '%s\n' "$out" | grep '^hours=.*source=' || true)"
check test ! -e "$REPO/.supervisor-hours"

# Without a live reading the ledger's last line is shown with its age, so
# 47 minutes old can never read as the current number.
printf 'ts=%s hours=1/2 source=panel session=fb-old\n' \
    "$(($(date +%s) - 2820))" >"$REPO/.supervisor-hours"
fake_clear
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'hours=1/2 age=47m'
# The ledger reading names where it came from, so a pane's own drawing of a
# refused launch is not read as the account's budget (#393).
check test "$(printf '%s\n' "$out" | grep '^hours=')" = \
    'hours=1/2 age=47m source=panel'
# 47 minutes is old but not stale, so the reading is not labelled (#384).
check test -z "$(printf '%s\n' "$out" | grep 'stale=yes' || true)"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"value": "1/2"'
check contains "$out" '"source": "panel"'
check test "$(printf '%s\n' "$out" | sed -n 's/.*"age_seconds": \([0-9][0-9]*\).*/\1/p')" -ge 2820
check test "$(printf '%s\n' "$out" | sed -n 's/.*"age_seconds": \([0-9][0-9]*\).*/\1/p')" -le 2880

# A reading from before the window moved is named stale instead of printed as
# the budget there is: the account refills while nothing is launched (#384).
printf 'ts=%s hours=1/2 source=panel session=fb-old\n' \
    "$(($(date +%s) - 7200))" >"$REPO/.supervisor-hours"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'hours=1/2'
check contains "$out" 'source=panel stale=yes'

# An account line in the ledger is the account's own figure and is labelled
# with the source the ledger recorded, exactly when the read came from it.
printf 'ts=%s hours=21/21 source=account session=-\n' \
    "$(($(date +%s) - 120))" >"$REPO/.supervisor-hours"
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check test "$(printf '%s\n' "$out" | grep '^hours=')" = \
    'hours=21/21 age=2m source=account'

# No history at all is `-` and nulls, not `unknown` dressed as a reading.
rm -f "$REPO/.supervisor-hours"
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
check contains "$out" '"value": null'
check test "$(printf '%s\n' "$out" | grep -c '"age_seconds": null')" = 1
check contains "$out" '"source": null'
out=$("$TOOL" --root "$REPO" status --no-gh test-999)
check contains "$out" 'hours=-'

# sessions --json carries the same object per row, and the inventory leaves
# the ledger alone even though the row has a fresh pane reading.
fake_session test-999 "$HOURS_FOOTER_PANE"
out=$("$TOOL" --root "$REPO" sessions --json --no-gh)
check json_ok "$out"
check contains "$out" '"hours": {'
check contains "$out" '"value": "3/4"'
check contains "$out" '"source": "footer"'
check test ! -e "$REPO/.supervisor-hours"

# The account's concurrency as far as this machine can see it, and the cap it
# cannot see: the vendor names a limit only when it refuses (#558).
out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
used=$("$TOOL" --root "$REPO" sessions --count --no-gh)
check test "$used" != 'active=0'
check contains "$out" '"account": {"slots": {"used": '
check contains "$out" "\"used\": ${used#active=}, \"known\": false"
check contains "$out" 'the vendor names the limit only when it refuses'
fake_clear
out=$("$TOOL" --root "$REPO" status --json --no-gh)
check contains "$out" '"used": 0'
check contains "$out" 'a refusal is the only read'
# A machine that never launched anything says exactly that instead of naming a
# cap it could not have measured.
out=$("$TOOL" --root "$TMP/empty-json" status --json --no-gh)
check contains "$out" '"used": 0'
check contains "$out" 'no launch has run on this machine yet'

rm -f "$REPO/.supervisor-hours"

# ---- remaining checks ----

# A worktree nothing ran in is adopted by the same name and branch (#434):
# the launch says so instead of refusing the name that a failed launch left
# behind. A worktree with a result of its own is still refused, so the name
# keeps meaning one session.
if "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --no-start >"$TMP/adopt.out" 2>&1; then
    check contains "$(cat "$TMP/adopt.out")" "adopted=$REPO/.worktrees/test-999"
else
    check false
fi
printf 'state=done\npr=none\n' >"$REPO/.worktrees/test-999/.agent-result"
if "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --no-start >/dev/null 2>&1; then
    check false
else
    check true
fi
rm -f "$REPO/.worktrees/test-999/.agent-result"

out=$("$TOOL" --root "$REPO" stop test-999)
check contains "$out" 'stopped=no'

printf '# Custom brief\n\nDo the thing.\n' >"$TMP/custom.md"
"$TOOL" --root "$REPO" start --issue 998 --name test-custom \
    --branch test/custom --task-file "$TMP/custom.md" --no-start >/dev/null
check contains "$(cat "$REPO/.worktrees/test-custom/.task.md")" 'Do the thing.'
# The next area counts worktrees, so leave the repo as this area found it.
git -C "$REPO" worktree remove --force "$REPO/.worktrees/test-custom" \
    >/dev/null 2>&1 || true

check contains "$help" 'gui --serve'
check contains "$help" '--source pane|log|concord|auto'
# The index names the commands, grouped by task, and the ways into the
# manual (#407, #408).
index=$("$TOOL" --help 2>&1)
check contains "$index" 'start resume reuse send pool'
check contains "$index" 'land stop autostop'
check contains "$index" 'help all'
# The server's argparse choices are the CLI's own four --source values (#155),
# so the API surface cannot accept a value the validator refuses, or the
# reverse.
source_error=$("$TOOL" --root "$REPO" status --source bogus test-999 2>&1 || true)
cli_list=$(printf '%s\n' "$source_error" | sed -n 's/.*must be //p')
cli_list=${cli_list// or /, }
cli_list=${cli_list// /}
server_list=$(sed -n 's/.*choices=(\([^)]*\)).*/\1/p' "$ROOT/gui/server.py" | tr -d '" ')
check test -n "$cli_list"
check test "$cli_list" = "$server_list"
# help is about the tool, not a checkout: the index and a command's own text
# both answer outside a git repository
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" --help 2>&1)
check contains "$out" 'help all'
out=$(CDPATH='' cd -- "$TMP" && "$TOOL" help start 2>&1)
check contains "$out" '--prompt TEXT'
