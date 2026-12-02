#!/usr/bin/env bash
# Curl-based checks for gui/server.py. test/lib.sh owns the temp repo, the
# fake tmux and the fixtures, so only the server-specific harness lives here.
# Nothing needs Freebuff, an account slot, gh or the network.
#
# The server is started on --port 0 and reports its listening URL; readiness
# is a poll of that port, never a fixed sleep. Every server started here is
# killed by the cleanup hook and each one is checked closed afterwards, so a
# failing check cannot leave a listener behind. A run killed outright never
# reaches the hook, so each server also asks to exit when its launcher is gone
# (FB_GUI_EXIT_WITH_PARENT, #279).
set -euo pipefail

no_wait=''
local_ok=''
while [ $# -gt 0 ]; do
    case $1 in
        --no-wait) no_wait=--no-wait ;;
        --local-ok) local_ok=1 ;;
        -h|--help)
            printf 'usage: %s [--no-wait]\n' "$(basename -- "$0")"
            printf '  --no-wait  do not wait for another suite (CI runs alone)\n'
            exit 0
            ;;
        *)
            printf '%s: unsupported argument: %s\n' "$0" "$1" >&2
            exit 2
            ;;
    esac
    shift
done

# Same gate as the CLI suite (#311): an agent session sends its checks to CI.
if [ "${FREEBUFF_SUITE_CI_ONLY:-}" = 1 ] && [ -z "$local_ok" ]; then
    printf '%s: local suites are off for this agent session\n' "$0" >&2
    printf '  push the branch and read the checks: gh pr checks NAME --watch\n' >&2
    printf '  a last-step check CI cannot answer is: %s --local-ok ...\n' \
        "$(basename -- "$0")" >&2
    exit 2
fi

# The refusal also guards a direct `bash test/<area>.sh`, so the harness it
# sources needs the same opt-in this run was given (#319).
[ -z "$local_ok" ] || export FREEBUFF_LOCAL_OK=1

# The CLI suite keeps working without python3; only the server needs it, so
# this harness skips instead of failing when the pieces are missing.
if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    printf 'skip gui server checks: python3 or curl missing\n' >&2
    exit 0
fi

# The CLI suite keeps working without the shared harness, but the server
# needs the temp repo and fixtures that test/lib.sh provides.
. "$(dirname -- "$0")/test/lib.sh"

# A route that shells out to `sessions` (`/api/sessions`, `/`) gets SLOW_MAX;
# a leaf route keeps 10 s. On a loaded phone one `sessions` read can outlast a
# 10 s wall, and these checks are about the answer, not its latency (#294).
SLOW_MAX=30

# One suite at a time, shared with the CLI runner (#160).
suite_lock_acquire 'gui suite' "${no_wait:-wait}"
suite_header 'gui suite'

TOKEN=s3cret

servers=()
# Optional "VAR=value" assignments for the next start_server, so one check can
# pin a bound the server would otherwise read from its default.
SERVER_ENV=()
cleanup_servers() {
    local pid
    for pid in ${servers[@]+"${servers[@]}"}; do
        kill "$pid" 2>/dev/null || true
    done
    for pid in ${servers[@]+"${servers[@]}"}; do
        wait "$pid" 2>/dev/null || true
    done
}
TEST_CLEANUP_HOOK=cleanup_servers

# The header set every response must carry, errors and redirects included.
# Kept as one string so the check is the wire's exact value, not a guess.
CSP="default-src 'none'; style-src 'unsafe-inline'; img-src data:; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"

header_is() {
    # header_is FILE NAME VALUE
    awk -v name="${2,,}" -v want="${3,,}" '
        { sub(/\r$/, ""); i = index($0, ":")
          if (i && tolower(substr($0, 1, i - 1)) == name) {
              v = tolower(substr($0, i + 1)); sub(/^ /, "", v)
              if (v == want) found = 1 } }
        END { exit found ? 0 : 1 }' "$1"
}

check_security_headers() {
    # check_security_headers FILE: the headers a meta tag cannot express
    local file=$1
    check header_is "$file" Content-Security-Policy "$CSP"
    check header_is "$file" X-Content-Type-Options nosniff
    check header_is "$file" X-Frame-Options DENY
    check header_is "$file" Referrer-Policy no-referrer
}

json_ok() {
    printf '%s' "${1-}" | python3 -m json.tool >/dev/null 2>&1
}

same_stylesheet() {
    # same_stylesheet PAGE DASHBOARD: the action page's inline CSS is the
    # dashboard's own gui/page.css, compared after trimming the <style> tags,
    # and the heading it renders is still there. One stylesheet, one place to
    # change a colour; only the markup differs.
    python3 - "$1" "$2" <<'PY'
import re
import sys


def style(path):
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    found = re.search(r"<style>\s*(.*?)\s*</style>", text, re.S)
    if not found:
        raise SystemExit("no inline <style> in " + path)
    return found.group(1)


with open(sys.argv[1], encoding="utf-8") as handle:
    page = handle.read()
assert "Stop fb-test-999?" in page, "confirmation heading missing"
assert style(sys.argv[1]) == style(sys.argv[2]), \
    "action page CSS differs from the dashboard's"
PY
}

# One inventory row per worktree session and one orphan, compared field by
# field with what the CLI prints. idle_seconds is skipped because the two
# calls land seconds apart by design, not because the shape differs.
same_inventory() {
    python3 - "$1" "$2" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    api = json.load(handle)
with open(sys.argv[2], encoding="utf-8") as handle:
    cli = json.load(handle)
assert isinstance(api, list), "api is not an array"
assert len(api) == len(cli), (len(api), len(cli))
for served, printed in zip(api, cli):
    assert list(served) == list(printed), (list(served), list(printed))
    for key in served:
        if key == "idle_seconds":
            continue
        assert served[key] == printed[key], (key, served[key], printed[key])
PY
}

# The slow fields the progressive card leaves a cell for, one per phase-2/3
# value it shows (#241). A patch fills one; until then the cell is empty.
skeleton_ok() {
    # skeleton_ok PAGE: every card carries exactly one data-field cell per
    # slow field, and every one of those cells is empty. A patch has somewhere
    # to land, and no value the phase-1 read never had is already on the page.
    python3 - "$1" <<'PY'
import re
import sys

SLOW = ("state", "idle", "phrase", "watcher", "branch", "model",
        "model_hours", "pr", "pr_mergeable")

with open(sys.argv[1], encoding="utf-8") as handle:
    page = handle.read()
cards = re.findall(
    r'<article class="card[^"]*" data-name="([^"]*)">(.*?)</article>',
    page, re.S)
assert cards, "the skeleton has no card"
for name, card in cards:
    for field in SLOW:
        pattern = re.compile(
            r'<(\w+)[^>]*\bdata-field="%s:%s"[^>]*>(.*?)</\1>'
            % (re.escape(name), field), re.S)
        cells = pattern.findall(card)
        assert len(cells) == 1, (name, field, len(cells))
        assert cells[0][1] == "", (name, field, cells[0][1])
PY
}

patches_follow() {
    # patches_follow PAGE STREAM: every patch names a row the page already
    # carries, so the fill-in lands on a card the skeleton painted instead of
    # inventing one.
    python3 - "$1" "$2" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    page = handle.read()
cards = set(re.findall(r'<article class="card[^"]*" data-name="([^"]*)"',
                       page))
assert cards, "the skeleton has no card"
with open(sys.argv[2], encoding="utf-8") as handle:
    stream = handle.read()
patches = [json.loads(line) for line in stream.splitlines() if line.strip()]
patches = [message for message in patches
           if message.get("type") == "patch"]
assert patches, "the stream has no patch"
for message in patches:
    assert message.get("name") in cards, message.get("name")
PY
}

patch_value() {
    # patch_value STREAM NAME FIELD: the one patch's value, printed as text.
    # A JSON string comes back bare, so a branch of markup can be compared
    # with the fixture without the string's quoting standing in the way.
    python3 - "$1" "$2" "$3" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    stream = handle.read()
values = [message.get("value")
          for message in map(json.loads,
                             [line for line in stream.splitlines()
                              if line.strip()])
          if message.get("type") == "patch"
          and message.get("name") == sys.argv[2]
          and message.get("field") == sys.argv[3]]
assert len(values) == 1, (sys.argv[2], sys.argv[3], len(values))
value = values[0]
sys.stdout.write(value if isinstance(value, str) else json.dumps(value))
PY
}

# The index (#458): `gui/server.py` owns the file-only half of a row and
# `sessions --json-lines --phases 1` stays the oracle. The comparison is the
# drift check: one row per worktree, the same ten keys in the same order and
# the same value in each, hours' age included within 5 s because the two reads
# land seconds apart by design: the CLI takes its clock before its own read,
# which is 2.5 s at 250 rows. The tick is the stat pass: a second read opens
# no file, and one changed input re-reads one row, not the table.
index_ok() {
    # index_ok CLI_JSONL GUI_DIR REPO
    python3 - "$1" "$2" "$3" <<'PY'
import json
import os
import sys

sys.path.insert(0, sys.argv[2])
import server

with open(sys.argv[1], encoding="utf-8") as handle:
    cli = {}
    for line in handle.read().splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        if row.get("type") == "row":
            cli[row["name"]] = row
index = server.Index(sys.argv[3])
rows, extras = index.read("pane")
assert list(rows) == list(cli), (list(rows), list(cli))
for name, row in rows.items():
    mine = {"type": "row", **row}
    assert list(mine) == list(cli[name]), (list(mine), list(cli[name]))
    for key in mine:
        if key == "hours" and mine[key]["age_seconds"] != \
                cli[name][key]["age_seconds"]:
            assert abs(mine[key]["age_seconds"]
                       - cli[name][key]["age_seconds"]) <= 5, name
        else:
            assert mine[key] == cli[name][key], (name, key, mine[key],
                                                cli[name][key])
assert list(extras) == list(rows), (list(extras), list(rows))
first = index.opened
index.read("pane")
assert index.opened == 0, index.opened
assert first > 0, first
worktree = os.path.join(sys.argv[3], ".worktrees", "test-999")
os.utime(os.path.join(worktree, server.TASK_FILE), None)
index.read("pane")
opened = sum(1 for part in (server.RESULT_FILE, server.SLOT_RECORD,
                            server.GH_STATE_FILE, server.TASK_FILE)
             if os.path.isfile(os.path.join(worktree, part)))
assert index.opened == opened, (index.opened, opened)
PY
}

"$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
WT="$REPO/.worktrees/test-999"

SERVER_PID=''
SERVER_BASE=''

start_server() {
    # start_server TAG [extra gui args]
    local tag=$1
    shift
    local out="$TMP/$tag.out"
    local err="$TMP/$tag.err"
    : >"$out"
    : >"$err"
    # START_TOOL lets one block start a guarded copy of the tool, which is
    # how the live view is proved never to run `sessions`. The copy is
    # executable, so it is started the way the artifact is (#352).
    env FB_GUI_EXIT_WITH_PARENT=1 FB_GUI_PARENT_PID=$$ \
        "${SERVER_ENV[@]+"${SERVER_ENV[@]}"}" \
        "${START_TOOL:-$TOOL}" --root "$REPO" gui --serve --port 0 \
        --token "$TOKEN" "$@" >"$out" 2>"$err" &
    local pid=$!
    servers+=("$pid")
    SERVER_PID=$pid
    SERVER_BASE=''
    local i base code
    for ((i = 0; i < 300; i++)); do
        base=$(sed -n 's/^listening=//p' "$out" 2>/dev/null | head -n 1)
        [ -n "$base" ] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.05
    done
    if [ -z "$base" ]; then
        printf 'gui server did not report a listening URL\n' >&2
        cat "$err" >&2 || true
        return 1
    fi
    # Poll the port instead of sleeping: the server prints its URL before it
    # serves, so only a real request proves it is ready. 401 is that proof.
    for ((i = 0; i < 300; i++)); do
        code=$(curl -sS --max-time 1 -o /dev/null -w '%{http_code}' \
            "$base/api/sessions" 2>/dev/null || true)
        [ "$code" = 401 ] && break
        sleep 0.05
    done
    SERVER_BASE=$base
}

stop_server() {
    # stop_server PID BASE: stop it, then prove the port is closed.
    local pid=$1
    local base=$2
    local i
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    for ((i = 0; i < 100; i++)); do
        if ! curl -sS --max-time 1 -o /dev/null "$base/api/sessions" \
            2>/dev/null; then
            return 0
        fi
        sleep 0.05
    done
    return 1
}

# ---- a live session and an orphan, served with a token ----

fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
fake_add_session ghost

start_server main || true
base=$SERVER_BASE
check test -n "$SERVER_PID"
check test -n "$base"
check test "$(sed -n 's/^read_only=//p' "$TMP/main.out")" = no

# /api/sessions is `sessions --json` verbatim: same rows, same keys, orphan
# included, so a GUI cannot invent a row the CLI does not list.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/api.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/api/sessions" || true)
check test "$code" = 200
check json_ok "$(cat "$TMP/api.json")"
check contains "$(cat "$TMP/api.json")" '"name": "test-999"'
check contains "$(cat "$TMP/api.json")" '"name": "ghost"'
check contains "$(cat "$TMP/api.json")" '"worktree": "yes"'
check contains "$(cat "$TMP/api.json")" '"worktree": "missing"'
"$TOOL" --root "$REPO" sessions --json >"$TMP/cli.json"
check same_inventory "$TMP/api.json" "$TMP/cli.json"

# The pane preview is status --json: a tail, not a screenshot.
code=$(curl -sS --max-time 10 -o "$TMP/pane.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/test-999/pane" || true)
check test "$code" = 200
check json_ok "$(cat "$TMP/pane.json")"
check contains "$(cat "$TMP/pane.json")" '"pane":'
check contains "$(cat "$TMP/pane.json")" 'Enter a coding task'

# ---- /: the skeleton, its patcher, and the one script allowance (#242, #442) ----
# `/` paints from the file-only read and leaves every slow value as a
# data-field cell, so the URL `gui --serve` prints is the page that paints
# first. `/live` is its old name and stays an alias; those two are the only
# routes that carry a script.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/live.html" \
    -D "$TMP/live.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/" || true)
check test "$code" = 200
live_page=$(cat "$TMP/live.html")
check contains "$live_page" 'data-name="test-999"'
check contains "$live_page" 'data-field="test-999:state"'
check contains "$live_page" 'data-field="test-999:idle"'
check contains "$live_page" 'data-field="test-999:branch"'
check contains "$live_page" 'data-field="test-999:pr"'
# The merge state is the cell beside the PR's, so a conflicting PR is not a
# card that looks like it is still waiting for CI (#428).
check contains "$live_page" 'data-field="test-999:pr_mergeable"'
# One script, and it is this server's patcher; the policy allows same-origin
# script and nothing else, and a live page does not add a meta reload that
# would restart the stream.
check test "$(printf '%s' "$live_page" | grep -cF '<script src="/live.js"></script>')" = 1
check test "$(printf '%s' "$live_page" | grep -cF '<script')" = 1
check header_is "$TMP/live.headers" Content-Security-Policy \
    "$CSP; script-src 'self'"
check header_is "$TMP/live.headers" X-Content-Type-Options nosniff
check header_is "$TMP/live.headers" X-Frame-Options DENY
check header_is "$TMP/live.headers" Referrer-Policy no-referrer
check test "$(grep -c 'http-equiv="refresh"' "$TMP/live.html" || true)" = 0
# The header names the frozen copy (#442), so a reader who wants the whole
# read in one body has a link from the page that paints first.
check contains "$live_page" '<a href="/full">frozen copy</a>'

# The GUI's state vocabulary is the table's (#496): /live.js carries the map
# the server read from `states --json` at startup, so the patcher spells no
# word and no colour of its own. The committed fixture is the CLI's object, so
# a state row that moves is a reviewed diff and the served map moves with it.
states_shape() {
    python3 -c 'import json,sys
rows = json.load(sys.stdin)
rows = rows.get("rows") or {r["state"]: r for r in rows["states"]}
print(" ".join("%s=%s:%s" % (w, rows[w]["class"],
      "yes" if rows[w].get("terminal") else "no") for w in sorted(rows)))'
}
code=$(curl -sS --max-time 10 -o "$TMP/live.js" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/live.js" || true)
check test "$code" = 200
served_states=$(sed -n 's|.*/\*fb-states\*/\(.*\);|\1|p' "$TMP/live.js" | head -n 1)
check json_ok "$served_states"
check test -n "$(printf '%s' "$served_states" | states_shape)"
check test "$(printf '%s' "$served_states" | states_shape)" = \
    "$(states_shape <"$ROOT/test/fixtures/gui-states.json")"

# /live is the same page under its old name (#442): a link or a doc written
# before the rename still opens the patched dashboard.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/live-alias.html" \
    -D "$TMP/live-alias.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/live" || true)
check test "$code" = 200
check contains "$(cat "$TMP/live-alias.html")" \
    '<script src="/live.js"></script>'
check header_is "$TMP/live-alias.headers" Content-Security-Policy \
    "$CSP; script-src 'self'"

# /full is the frozen page (#442): one full read, no script and the strict
# policy every page but the progressive one keeps. It is where the orphan is,
# because only the read that asks tmux sees a session with no worktree.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/plain.html" \
    -D "$TMP/plain.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/full" || true)
check test "$code" = 200
plain_page=$(cat "$TMP/plain.html")
check header_is "$TMP/plain.headers" Content-Security-Policy "$CSP"
check test "$(grep -cF 'data-name=' "$TMP/plain.html" || true)" = 0
check test "$(grep -cF 'data-field=' "$TMP/plain.html" || true)" = 0
check test "$(grep -cF '<script' "$TMP/plain.html" || true)" = 0
check contains "$plain_page" '<a href="/">live</a>'
check contains "$plain_page" '<a href="/full">Refresh</a>'
check contains "$plain_page" '<h2>ghost</h2>'
# The frozen page is the whole document a reader can save, not a fragment:
# its first line is the doctype the renderer writes for `--snapshot`.
check test "$(head -n 1 "$TMP/plain.html")" = '<!DOCTYPE html>'
check test "$(tail -n 1 "$TMP/plain.html")" = '</html>'

# The patcher itself: this origin, text/javascript, and no caching surprise.
code=$(curl -sS --max-time 10 -o "$TMP/live.js" -D "$TMP/livejs.headers" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$base/live.js" || true)
check test "$code" = 200
check header_is "$TMP/livejs.headers" Content-Type \
    'text/javascript; charset=utf-8'
check header_is "$TMP/livejs.headers" Cache-Control no-store
check contains "$(cat "$TMP/live.js")" 'data-field'
check contains "$(cat "$TMP/live.js")" 'case "pr_mergeable"'
# It is a GET like every other route, so the token still gates it.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    "$base/live.js" || true)
check test "$code" = 401
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    "$base/live" || true)
check test "$code" = 401

# 401 without a token, and with the wrong one.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    "$base/api/sessions" || true)
check test "$code" = 401
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H 'Authorization: Bearer wrong' "$base/api/sessions" || true)
check test "$code" = 401

# The Chrome DevTools probe is answered without a token so the browser
# console stays quiet; it must stay empty instead of serving a file list.
code=$(curl -sS --max-time 10 -o "$TMP/devtools.json" -w '%{http_code}' \
    "$base/.well-known/appspecific/com.chrome.devtools.json" || true)
check test "$code" = 204
check test ! -s "$TMP/devtools.json"

# 404 for a name the inventory does not know.
code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/h404" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/nope/pane" || true)
check test "$code" = 404

# ---- the phased contract: phase 1 is silent, the cells are empty, and the
# ---- stream only fills rows the page already carries (#242, #245) ----
# `/` is `sessions --json-lines --phases 1` through the skeleton renderer, so
# the read behind the first paint may reach neither tmux nor gh. A full read
# of the same inventory does both, so two empty logs are the contract and not
# a coincidence of this fixture.
: >"$GH_LOG"
: >"$FAKE_DIR/tmux.log"
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/phase1.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$base/" || true)
check test "$code" = 200
check test ! -s "$GH_LOG"
check test ! -s "$FAKE_DIR/tmux.log"
# A session with no worktree is only there for the read that asks tmux, so it
# is absent from the skeleton and present on the full page below.
check test "$(grep -cF 'data-name="ghost"' "$TMP/phase1.html" || true)" = 0
check test "$(grep -c '<article' "$TMP/phase1.html" || true)" = 1
# One empty cell per slow field per card, and a phase-1 card still has its
# worktree value, so the split is the phase and not a missing field.
check skeleton_ok "$TMP/phase1.html"
check contains "$(cat "$TMP/phase1.html")" '<dt>worktree</dt><dd>yes</dd>'

# ---- the index is that row, and the tick is the stat pass (#458) ----
# `/` paints from the server's own read of the worktrees, and the CLI's
# phase-1 read is the oracle it is compared with field by field here, so the
# two readers of one meaning cannot drift apart (#409).
"$TOOL" --root "$REPO" sessions --json-lines --phases 1 \
    >"$TMP/index-cli.jsonl"
check index_ok "$TMP/index-cli.jsonl" "$ROOT/gui" "$REPO"

# With a copy of the tool whose `sessions` exits 1, the page still paints
# every card: no inventory read is on the first-paint path any more, which is
# the 9.9 s the ADR measured at 222 worktrees against a 1.5 s floor for the
# same opens (#445, #458).
index_tool="$TMP/index-tool"
mkdir -p "$index_tool"
ln -sfn "$ROOT/gui" "$index_tool/gui"
: >"$TMP/index-calls.log"
{
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >>"%s"\n' "$TMP/index-calls.log"
    printf 'for arg in "$@"; do\n'
    printf '    case "$arg" in\n'
    printf '        sessions) exit 1 ;;\n'
    printf '    esac\n'
    printf 'done\n'
    tail -n +2 "$TOOL"
} >"$index_tool/spawn-freebuff-agent"
chmod +x "$index_tool/spawn-freebuff-agent"
# The dashboard's own server stays up: it is the one the next block stops
# with `$base`, so its pid is put back after this one is stopped.
main_pid=$SERVER_PID
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
START_TOOL="$index_tool/spawn-freebuff-agent"
start_server index || true
START_TOOL="$TOOL"
index_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/index.html" -D "$TMP/index.headers" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$index_base/" || true)
check test "$code" = 200
check contains "$(cat "$TMP/index.html")" 'data-name="test-999"'
# The page says what it can do about terminal links, as every served page
# does: started without --ttyd it says so instead of dropping the line (#254).
check contains "$(cat "$TMP/index.html")" \
    'terminal links: off (started without --ttyd)'
check skeleton_ok "$TMP/index.html"
check header_is "$TMP/index.headers" Content-Security-Policy \
    "$CSP; script-src 'self'"
check test "$(grep -cE '(^| )sessions( |$)' "$TMP/index-calls.log" || true)" = 0
check stop_server "$SERVER_PID" "$index_base"
SERVER_PID=$main_pid

# The same inventory, fully read at /full: the values are written and no cell
# is left for a patch, because the frozen page is not the one that is patched.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/phase3.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$base/full" || true)
check test "$code" = 200
check test "$(grep -cF 'data-field=' "$TMP/phase3.html" || true)" = 0
check contains "$(cat "$TMP/phase3.html")" \
    '<dt>branch</dt><dd><code>test/999</code></dd>'
check contains "$(cat "$TMP/phase3.html")" '<dt>worktree</dt><dd>yes</dd>'
# A snapshot of the same inventory is a file, not a route: its renderer never
# emits a script and its meta policy never allows one, so `/full` is that page
# and the two progressive routes are the only exception.
if "$TOOL" --root "$REPO" gui --snapshot "$TMP/fence.html" --no-gh \
    >"$TMP/fence.out" 2>&1; then fence_rc=0; else fence_rc=$?; fi
check test "$fence_rc" = 0
check test "$(grep -c '<script' "$TMP/fence.html" || true)" = 0
check test "$(grep -c 'script-src' "$TMP/fence.html" || true)" = 0

# ---- the headers and the Host check, on the wire ----
# The page is interactive now, so the CSP travels as a header (a meta tag
# cannot express frame-ancestors or base-uri) and every response carries it,
# including the ones that exist only to say no.
port=${base##*:}
code=$(curl -sS --max-time "$SLOW_MAX" -o /dev/null -D "$TMP/h200" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/full" || true)
check test "$code" = 200
check_security_headers "$TMP/h200"

# ---- staleness: UTC stamp, age at render, Refresh link (#55) ----
# The default page does not reload itself. Its stamp names UTC, the age is
# drawn from the server's clock at render, and the Refresh link is what lets
# a reader ask for a fresh picture without a script.
code=$(curl -sS --max-time 10 -o "$TMP/stale.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$base/" || true)
check test "$code" = 200
stale_page=$(cat "$TMP/stale.html")
check test "$(printf '%s' "$stale_page" | grep -cE \
    'generated [0-9-]+ [0-9]{2}:[0-9]{2}:[0-9]{2} UTC')" = 1
check test "$(printf '%s' "$stale_page" | grep -cE \
    '[0-9]+ s ago at render')" = 1
check test "$(grep -c 'http-equiv="refresh"' "$TMP/stale.html" || true)" = 0
check contains "$stale_page" '<a href="/">Refresh</a>'

code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/h401" -w '%{http_code}' \
    "$base/api/sessions" || true)
check test "$code" = 401
check_security_headers "$TMP/h401"
check_security_headers "$TMP/h404"

# A page on 127.0.0.1 is same-site with every other loopback port, and DNS
# rebinding can point a public name at 127.0.0.1, so only the names this
# server answers for are served. A foreign Host is 421 even without a token:
# the check runs before auth, so no route is reachable under that name.
code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/h421" -w '%{http_code}' \
    -H 'Host: evil.example' -H "Authorization: Bearer $TOKEN" \
    "$base/api/sessions" || true)
check test "$code" = 421
check_security_headers "$TMP/h421"
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H 'Host: evil.example' "$base/api/sessions" || true)
check test "$code" = 421
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H 'Host: evil.example' -X POST -H "Authorization: Bearer $TOKEN" \
    "$base/api/gc?dry=1" || true)
check test "$code" = 421

# The names that are this server: the bound loopback, localhost, and [::1].
for host in "127.0.0.1:$port" "localhost:$port" "[::1]:$port" "LOCALHOST"; do
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H "Host: $host" -H "Authorization: Bearer $TOKEN" \
        "$base/api/sessions" || true)
    check test "$code" = 200
done

# 400 for a crafted name, before it can reach a path or a subprocess.
code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/../etc/pane" || true)
check test "$code" = 400
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/%2e%2e%2fetc/pane" || true)
check test "$code" = 400
code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
    -X POST -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/../etc/stop" || true)
check test "$code" = 400

# ---- the served page's forms, nonce and Origin checks ----
# A browser gets the cookie from ?token= once and then posts the page's own
# forms. The forms belong to `/full` (#442): the progressive page paints from
# the phase-1 read and offers no button. The nonce is per server, the Origin is
# this server's, and a stop takes two POSTs: the first renders a confirmation
# and changes nothing.
jar="$TMP/jar"
code=$(curl -sS --max-time 10 -c "$jar" -o "$TMP/page.html" \
    -w '%{http_code}' "$base/full?token=$TOKEN" || true)
check test "$code" = 200
page=$(cat "$TMP/page.html")
check contains "$page" '<form method="post"'
check contains "$page" 'action="/api/session/test-999/stop"'
check contains "$page" 'action="/api/session/test-999/stop?graceful=1"'
check contains "$page" 'action="/api/gc?dry=1"'
check contains "$page" 'name="nonce"'
nonce=$(sed -n 's/.*name="nonce" value="\([^"]*\)".*/\1/p' \
    "$TMP/page.html" | head -n 1)
check test -n "$nonce"

# A cookie from an earlier run outlives the server that set it, and a restart
# with a generated token prints a new one: `?token=` has to win over a cookie
# this server never issued and re-set it, or the dashboard answers 401 until
# the browser's cookies are cleared by hand.
code=$(curl -sS --max-time 10 -b 'fb_token=stale-token-from-an-earlier-run' \
    -o /dev/null -D "$TMP/stale.h" -w '%{http_code}' \
    "$base/?token=$TOKEN" || true)
check test "$code" = 200
check grep -qi '^set-cookie: fb_token=s3cret' "$TMP/stale.h"

# The Refresh link goes to `/`, never back through `?token=`: the cookie set
# by that token request carries the auth, so the reload keeps the page and
# the session it shows.
code=$(curl -sS --max-time 10 -b "$jar" -o "$TMP/reload.html" \
    -w '%{http_code}' "$base/" || true)
check test "$code" = 200
# The heading is the door to the live view on the served page (#248); the
# snapshot renderer keeps a plain heading, which test/snapshot-gui.sh pins.
check contains "$(cat "$TMP/reload.html")" \
    '<h2><a href="/session/test-999">test-999</a></h2>'

# A cookie POST with no nonce is refused, not silently a no-op.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -b "$jar" -X POST -H "Origin: $base" --data 'confirm=1' \
    "$base/api/session/test-999/stop?confirm=1" || true)
check test "$code" = 403
check grep -qxF 'fb-test-999' "$FAKE_DIR/session"

# A valid nonce with a foreign Origin is refused too: another service on
# 127.0.0.1 is same-site for the cookie, so the nonce alone is not enough.
code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/h403" -w '%{http_code}' \
    -b "$jar" -X POST -H 'Origin: http://attacker.invalid' \
    --data-urlencode "nonce=$nonce" --data 'confirm=1' \
    "$base/api/session/test-999/stop?confirm=1" || true)
check test "$code" = 403
# The refusal carries the same headers: a 403 is still a page the browser
# will render, and framing it would be exactly the click it refuses.
check_security_headers "$TMP/h403"
check grep -qxF 'fb-test-999' "$FAKE_DIR/session"

# The stray-click guard: first POST renders the confirmation page and runs
# nothing, even with a valid nonce and this server's own Origin.
: >"$FAKE_DIR/killed"
code=$(curl -sS --max-time 30 -o "$TMP/confirm.html" -w '%{http_code}' \
    -b "$jar" -X POST -H "Origin: $base" \
    --data-urlencode "nonce=$nonce" \
    "$base/api/session/test-999/stop" || true)
check test "$code" = 200
# The heading and the shared stylesheet in one check, so the suite keeps its
# count: the page a stray click lands on is styled by the dashboard's CSS.
check same_stylesheet "$TMP/confirm.html" "$TMP/page.html"
check contains "$(cat "$TMP/confirm.html")" '?confirm=1'
check grep -qxF 'fb-test-999' "$FAKE_DIR/session"
check test ! -s "$FAKE_DIR/killed"

# The second click runs the action once and answers 303 to /.
code=$(curl -sS --max-time 30 -o /dev/null -D "$TMP/stop.headers" \
    -w '%{http_code}' -b "$jar" -X POST -H "Origin: $base" \
    --data-urlencode "nonce=$nonce" --data 'confirm=1' \
    "$base/api/session/test-999/stop?confirm=1" || true)
check test "$code" = 303
check test "$(sed -n 's/\r$//; s/^[Ll]ocation: //p' "$TMP/stop.headers" |
    head -n 1)" = /
# form-action 'self' does not break the POST -> 303 flow, and the redirect
# carries the headers too.
check_security_headers "$TMP/stop.headers"
check test "$(grep -cxF 'fb-test-999' "$FAKE_DIR/killed")" = 1
check test "$(grep -cxF 'fb-test-999' "$FAKE_DIR/session" || true)" = 0

# After the redirect the card reads stopped and offers no Stop button.
code=$(curl -sS --max-time 10 -b "$jar" -o "$TMP/after.html" \
    -w '%{http_code}' "$base/full" || true)
check test "$code" = 200
check contains "$(cat "$TMP/after.html")" '<span class="badge">stopped</span>'
check test "$(grep -cF 'action="/api/session/test-999/stop"' \
    "$TMP/after.html" || true)" = 0

# The gc form runs a dry run, redirects to a one-shot report URL, and the
# report is shown once: a refresh is the plain dashboard, not a replay.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
code=$(curl -sS --max-time 10 -H "Authorization: Bearer $TOKEN" \
    -o "$TMP/page2.html" -w '%{http_code}' "$base/full" || true)
check test "$code" = 200
check contains "$(cat "$TMP/page2.html")" 'action="/api/gc?dry=1"'
code=$(curl -sS --max-time 30 -o /dev/null -D "$TMP/gc.headers" \
    -w '%{http_code}' -b "$jar" -X POST -H "Origin: $base" \
    --data-urlencode "nonce=$nonce" "$base/api/gc?dry=1" || true)
check test "$code" = 303
gc_location=$(sed -n 's/\r$//; s/^[Ll]ocation: //p' "$TMP/gc.headers" |
    head -n 1)
check contains "$gc_location" '/full?gc='
code=$(curl -sS --max-time 10 -b "$jar" -o "$TMP/gc.html" \
    -w '%{http_code}' "$base$gc_location" || true)
check test "$code" = 200
check contains "$(cat "$TMP/gc.html")" 'gc --dry-run</h2>'
check contains "$(cat "$TMP/gc.html")" 'skip name=test-999 reason=idle'
code=$(curl -sS --max-time 10 -b "$jar" -o "$TMP/gc2.html" \
    -w '%{http_code}' "$base$gc_location" || true)
check test "$code" = 200
check test "$(grep -cF 'skip name=test-999 reason=idle' \
    "$TMP/gc2.html" || true)" = 0

# A bearer-token POST with no nonce still works: the curl path from #22.
code=$(curl -sS --max-time 30 -o /dev/null -w '%{http_code}' -X POST \
    -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/test-999/stop" || true)
check test "$code" = 202

# A graceful stop of an idle session kills the fake fb-* and records why.
rm -f "$WT/.supervisor.log"
fake_session test-999 "$IDLE_PANE"
code=$(curl -sS --max-time 30 -o "$TMP/stop.out" -w '%{http_code}' \
    -X POST -H "Authorization: Bearer $TOKEN" \
    "$base/api/session/test-999/stop?graceful=1" || true)
check test "$code" = 202
check contains "$(cat "$TMP/stop.out")" 'stopped=fb-test-999'
check grep -qxF 'fb-test-999' "$FAKE_DIR/killed"
check test ! -s "$FAKE_DIR/session"
check contains "$(cat "$WT/.supervisor.log")" 'reason=graceful'
check contains "$(cat "$WT/.supervisor.log")" 'pane_state=idle'

check stop_server "$SERVER_PID" "$base"

# ---- GET /session/NAME: the live pane view (#247) ----
# One capture-pane per render and one status read for the header, so a tile
# click does not inherit the dashboard's two-minute inventory read.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server view --session-refresh 3 || true
view_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test "$(sed -n 's/^session_refresh=//p' "$TMP/view.out")" = 3
code=$(curl -sS --max-time 10 -o "$TMP/view.html" -D "$TMP/view.headers" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$view_base/session/test-999" || true)
check test "$code" = 200
view_page=$(cat "$TMP/view.html")
check contains "$view_page" '<title>fb-test-999</title>'
check contains "$view_page" '<dt>branch</dt><dd><code>test/999</code></dd>'
check contains "$view_page" '<pre class="pane">'
check contains "$view_page" 'Enter a coding task or / for commands'
check contains "$view_page" '<meta http-equiv="refresh" content="3">'
check contains "$view_page" 'This view reloads every 3 s.'
check contains "$view_page" 'action="/api/session/test-999/stop"'
check contains "$view_page" 'action="/api/session/test-999/stop?graceful=1"'
check contains "$view_page" 'action="/api/session/test-999/send"'
check contains "$view_page" '<a href="/">back to the dashboard</a>'
check_security_headers "$TMP/view.headers"

# The capture is text: markup is escaped and an escape sequence never reaches
# the page. The CSS is the shared stylesheet, not anything the pane sent.
printf '\033[31mred\033[0m <script>alert(1)</script> & keep\n' \
    >"$FAKE_DIR/pane"
code=$(curl -sS --max-time 10 -o "$TMP/view-esc.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$view_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/view-esc.html")" \
    'red &lt;script&gt;alert(1)&lt;/script&gt; &amp; keep'
check test "$(LC_ALL=C grep -c $'\033' "$TMP/view-esc.html" || true)" = 0
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"

# Auth and name validation are the routes' own: no token is 401 and a crafted
# name is a 400 from valid_name, never a path.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    "$view_base/session/test-999" || true)
check test "$code" = 401
code=$(curl -sS --max-time 10 --path-as-is -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$view_base/session/../etc" || true)
check test "$code" = 400
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$view_base/session/%2e%2e%2fetc" || true)
check test "$code" = 400

# Unknown worktree 404; ?lines= takes a whole number and a huge value is
# capped instead of asking tmux for the whole scrollback.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$view_base/session/nope" || true)
check test "$code" = 404
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$view_base/session/test-999?lines=abc" || true)
check test "$code" = 400
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$view_base/session/test-999?lines=100000" || true)
check test "$code" = 200

# Nothing running keeps the frame the last render read, with a banner and no
# refresh tag: an ended session is not an empty view (#249).
fake_clear
code=$(curl -sS --max-time 10 -o "$TMP/view-ended.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$view_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/view-ended.html")" 'Enter a coding task or / for commands'
check contains "$(cat "$TMP/view-ended.html")" \
    'session ended: state=stopped; no result file'
check test "$(grep -c 'http-equiv="refresh"' "$TMP/view-ended.html" || true)" = 0
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
check stop_server "$SERVER_PID" "$view_base"

# Missing tmux is a page that says so, never a 500 with a traceback.
FREEBUFF_TMUX="$TMP/no-tmux" start_server notmux || true
notmux_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/notmux.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$notmux_base/session/test-999" || true)
check test "$code" = 503
check contains "$(cat "$TMP/notmux.html")" 'tmux not found; set FREEBUFF_TMUX'
check test "$(grep -cF 'internal error' "$TMP/notmux.html" || true)" = 0
check stop_server "$SERVER_PID" "$notmux_base"

# ---- the view never runs the inventory, and a slow status drops out ----
# A copy of the tool with a guard in front of its dispatch logs every call and
# makes `sessions` sleep for 30 s; the view still answers, so it cannot be on
# that path. When `status` hangs too, the header loses the state instead of
# the page: the capture is the page. A copy, not a wrapper, because the server
# derives the tool it calls from its own path, so only a copy keeps every
# internal call on the guard.
slow_tool="$TMP/slow-tool"
mkdir -p "$slow_tool"
ln -sfn "$ROOT/gui" "$slow_tool/gui"
: >"$TMP/slow.log"
rm -f "$TMP/slow-status"
{
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >>"%s"\n' "$TMP/slow.log"
    printf 'for arg in "$@"; do\n'
    printf '    case "$arg" in\n'
    printf '        sessions) exec sleep 30 ;;\n'
    printf '        status) [ -f "%s" ] && exec sleep 30 ;;\n' \
        "$TMP/slow-status"
    printf '    esac\n'
    printf 'done\n'
    tail -n +2 "$TOOL"
} >"$slow_tool/spawn-freebuff-agent"
chmod +x "$slow_tool/spawn-freebuff-agent"
START_TOOL="$slow_tool/spawn-freebuff-agent"
start_server slowview || true
START_TOOL="$TOOL"
slow_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/slow-view.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$slow_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/slow-view.html")" 'Enter a coding task'
check test "$(grep -cE '(^| )sessions( |$)' "$TMP/slow.log" || true)" = 0
# Nor does it render the dashboard, which is the other path to `sessions`.
check test "$(grep -cF 'gui --snapshot' "$TMP/slow.log" || true)" = 0
# The header does make its one status read; a 30 s status would only hang
# this check if it were on the render path, which the next server proves.
check test "$(grep -cE '(^| )status test-999( |$)' "$TMP/slow.log" || true)" -ge 1
check stop_server "$SERVER_PID" "$slow_base"

: >"$TMP/slow-status"
START_TOOL="$slow_tool/spawn-freebuff-agent"
start_server slowstatus || true
START_TOOL="$TOOL"
slow_status_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/slow-status.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$slow_status_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/slow-status.html")" 'Enter a coding task'
check test "$(grep -cF '<dt>state</dt>' "$TMP/slow-status.html" || true)" = 0
check stop_server "$SERVER_PID" "$slow_status_base"
rm -f "$TMP/slow-status"

# ---- --refresh: opt-in kiosk reload, refused under 5 s (#55) ----

fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server refresh --refresh 10 || true
refresh_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test "$(sed -n 's/^refresh=//p' "$TMP/refresh.out")" = 10
# The flag is the frozen page's reload (#442): `/full` carries the meta
# refresh, warns about the forms a reload would eat, and its Refresh link
# reloads itself instead of jumping to the progressive page.
code=$(curl -sS --max-time 10 -o "$TMP/refresh.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$refresh_base/full" || true)
check test "$code" = 200
refresh_page=$(cat "$TMP/refresh.html")
check contains "$refresh_page" '<meta http-equiv="refresh" content="10">'
# A reload would eat a half-written form, and this page has one, so it says
# so above the cards.
check contains "$refresh_page" 'a reload discards unsaved form text'
check contains "$refresh_page" '<a href="/full">Refresh</a>'
# `/` patches itself and never reloads out from under its stream, so the
# startup line names the page the flag applies to instead of the flag being
# quietly ignored there.
check test "$(sed -n 's/^refresh_page=//p' "$TMP/refresh.out")" = /full
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/refresh-live.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$refresh_base/" || true)
check test "$code" = 200
check test "$(grep -c 'http-equiv="refresh"' \
    "$TMP/refresh-live.html" || true)" = 0
check contains "$(cat "$TMP/refresh-live.html")" \
    '<script src="/live.js"></script>'
check stop_server "$SERVER_PID" "$refresh_base"

# A too-short interval is a startup refusal, not a clamped value.
if "$TOOL" --root "$REPO" gui --serve --port 0 --token "$TOKEN" \
    --refresh 2 >"$TMP/refresh-bad.out" 2>&1; then bad_rc=0; else bad_rc=$?; fi
check test "$bad_rc" = 2
check contains "$(cat "$TMP/refresh-bad.out")" 'at least 5 seconds'

# --session-refresh is the view's own interval: 0 is off, at least 1 s is
# accepted, and a negative value is a startup refusal rather than a clamp.
if "$TOOL" --root "$REPO" gui --serve --port 0 --token "$TOKEN" \
    --session-refresh -1 >"$TMP/session-refresh-bad.out" 2>&1; then
    session_bad_rc=0
else
    session_bad_rc=$?
fi
check test "$session_bad_rc" = 2
check contains "$(cat "$TMP/session-refresh-bad.out")" 'at least 1 second'

# ---- --read-only answers POST with 403 and leaves GET alone ----

fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server ro --read-only --refresh 10 --allow-host agents.test || true
ro_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test -n "$ro_base"
check test "$(sed -n 's/^read_only=//p' "$TMP/ro.out")" = yes
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ro_base/api/sessions" || true)
check test "$code" = 200
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
    -H "Authorization: Bearer $TOKEN" \
    "$ro_base/api/session/test-999/stop" || true)
check test "$code" = 403
# The read-only frozen page carries no form at all, so a reader is never
# offered a button whose only outcome is that 403.
code=$(curl -sS --max-time 10 -o "$TMP/ro-page.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ro_base/full" || true)
check test "$code" = 200
check test "$(grep -cF '<form' "$TMP/ro-page.html" || true)" = 0
# The tag is emitted in read-only mode too: with no form there is nothing a
# reload could lose, so the page does not warn about discarding text.
check contains "$(cat "$TMP/ro-page.html")" \
    '<meta http-equiv="refresh" content="10">'
check test "$(grep -c 'discards unsaved form text' \
    "$TMP/ro-page.html" || true)" = 0
# The live view under --read-only is the same page with no form at all, and
# its default interval is 2 s.
code=$(curl -sS --max-time 10 -o "$TMP/ro-view.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ro_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/ro-view.html")" 'Enter a coding task'
check test "$(grep -cF '<form' "$TMP/ro-view.html" || true)" = 0
check contains "$(cat "$TMP/ro-view.html")" \
    '<meta http-equiv="refresh" content="2">'
# /live is a GET, so --read-only keeps its meaning: the skeleton is served
# unchanged, and it has no form to begin with.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/ro-live.html" \
    -D "$TMP/ro-live.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ro_base/live" || true)
check test "$code" = 200
check contains "$(cat "$TMP/ro-live.html")" '<script src="/live.js"></script>'
check header_is "$TMP/ro-live.headers" Content-Security-Policy \
    "$CSP; script-src 'self'"
check test "$(grep -cF '<form' "$TMP/ro-live.html" || true)" = 0
# --allow-host adds a proxy's own name, and only that name: it is how a
# proxy that keeps its Host keeps working with the 421 check.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H 'Host: agents.test' -H "Authorization: Bearer $TOKEN" \
    "$ro_base/api/sessions" || true)
check test "$code" = 200
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H 'Host: other.test' -H "Authorization: Bearer $TOKEN" \
    "$ro_base/api/sessions" || true)
check test "$code" = 421
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
    -H "Authorization: Bearer $TOKEN" "$ro_base/api/gc?dry=1" || true)
check test "$code" = 403
# auth still comes first: no token is 401 even in read-only mode
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X POST \
    "$ro_base/api/session/test-999/stop" || true)
check test "$code" = 401

check stop_server "$SERVER_PID" "$ro_base"

# ---- --source concord drives the page and both JSON routes ----
# A live pane and a disagreeing Concord export: the page must render the
# chosen source, and the pane route must name the loser instead of hiding it.
mkdir -p "$WT/.concord"
printf '*\n' >"$WT/.concord/.gitignore"
cat >"$WT/.concord/WORK_STATE.json" <<'EOF'
{
  "generated_at": "2026-11-27T10:00:00.000Z",
  "presence": [],
  "tasks": [
    {
      "task_id": "T68",
      "status": "blocked",
      "version": 1,
      "updated_at": "2026-11-27T10:00:00.000Z",
      "branch": "test/999"
    }
  ]
}
EOF
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server concord --source concord || true
check test -n "$SERVER_PID"
check test "$(sed -n 's/^source=//p' "$TMP/concord.out")" = concord
code=$(curl -sS --max-time 10 -o "$TMP/concord.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$SERVER_BASE/api/sessions" || true)
check test "$code" = 200
check contains "$(cat "$TMP/concord.json")" '"state": "blocked"'
check contains "$(cat "$TMP/concord.json")" '"source": "concord"'
code=$(curl -sS --max-time 10 -o "$TMP/concord-pane.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$SERVER_BASE/api/session/test-999/pane" || true)
check test "$code" = 200
check json_ok "$(cat "$TMP/concord-pane.json")"
check contains "$(cat "$TMP/concord-pane.json")" '"session_state": "blocked"'
check contains "$(cat "$TMP/concord-pane.json")" '"source": "concord"'
check contains "$(cat "$TMP/concord-pane.json")" '"concord_status": "blocked"'
check contains "$(cat "$TMP/concord-pane.json")" '"loser_state": "idle"'
code=$(curl -sS --max-time 10 -o "$TMP/concord-page.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$SERVER_BASE/full" || true)
check test "$code" = 200
check contains "$(cat "$TMP/concord-page.html")" '<span class="badge">blocked</span>'
check stop_server "$SERVER_PID" "$SERVER_BASE"
rm -rf "$WT/.concord"

# ---- an inventory read that outruns its bound is a 504, not a crash (#237) ----
# `/full` shells out to `gui --snapshot`, which is one full `sessions` read; on
# a phone that measured 95 s while the cap on an action is 30 s. The read gets
# its own bound, and a read that outruns it must name the cap instead of
# falling through to the blanket 500 with a traceback. The progressive `/`
# pays the same bound over its phase-1 read.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
SERVER_ENV=('FB_GUI_RENDER_TIMEOUT=0.01')
start_server timeout || true
timeout_base=$SERVER_BASE
SERVER_ENV=()
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 30 -o "$TMP/timeout.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$timeout_base/full" || true)
check test "$code" = 504
check json_ok "$(cat "$TMP/timeout.json")"
check contains "$(cat "$TMP/timeout.json")" 'timed out after 0.01s'
# The action bound is separate: one session's status still answers inside it,
# so pinning the render bound cannot shorten the cap on a mutating route.
code=$(curl -sS --max-time 30 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$timeout_base/api/session/test-999/pane" || true)
check test "$code" = 200
check stop_server "$SERVER_PID" "$timeout_base"

# ---- a killed launcher does not leave its server behind (#279) ----
# The EXIT trap cannot run when the harness is killed outright, so the server
# has to notice by itself. This launcher exits at once and leaves the server
# reparented to init, which is exactly what a killed run looks like from
# inside the server.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
watch_out="$TMP/parentwatch.out"
watch_pidfile="$TMP/parentwatch.pid"
: >"$watch_out"
rm -f "$watch_pidfile"
bash -c 'env FB_GUI_EXIT_WITH_PARENT=1 FB_GUI_PARENT_PID=$$ \
    "$1" --root "$2" gui --serve \
    --port 0 --token "$3" >"$4" 2>&1 & printf "%s\n" $! >"$5"' _ \
    "$TOOL" "$REPO" "$TOKEN" "$watch_out" "$watch_pidfile"
watch_pid=''
for ((i = 0; i < 100; i++)); do
    watch_pid=$(cat "$watch_pidfile" 2>/dev/null || true)
    [ -n "$watch_pid" ] && break
    sleep 0.05
done
servers+=("$watch_pid")
watch_base=''
for ((i = 0; i < 200; i++)); do
    watch_base=$(sed -n 's/^listening=//p' "$watch_out" 2>/dev/null | head -n 1)
    [ -n "$watch_base" ] && break
    sleep 0.05
done
check test -n "$watch_base"
# The launcher has exited. The server must follow on its own, without the
# cleanup hook: `kill -0` fails and the port stops answering.
gone=0
for ((i = 0; i < 100; i++)); do
    if ! kill -0 "$watch_pid" 2>/dev/null; then
        gone=1
        break
    fi
    sleep 0.1
done
check test "$gone" -eq 1
if [ -n "$watch_base" ]; then
    closed=1
    curl -sS --max-time 1 -o /dev/null "$watch_base/api/sessions" \
        2>/dev/null && closed=0
    check test "$closed" -eq 1
fi

# ---- the capture is text, and the wrap is the stylesheet's job (#251) ----
# A pane carries escape sequences, markup that looks live and one line far
# wider than the page. The view is text: the escapes never reach the page, the
# markup is escaped, the whole long line arrives (the server does not cut it),
# and the stylesheet wraps it instead of a server-side truncation.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
long_line="LONG-LINE-$(printf 'x%.0s' {1..1200})"
printf '\033[1;31mred\033[0m <script>alert(1)</script> & keep\n%s\n' \
    "$long_line" >"$FAKE_DIR/pane"
start_server paneview --session-refresh 1 || true
paneview_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test "$(sed -n 's/^session_refresh=//p' "$TMP/paneview.out")" = 1
code=$(curl -sS --max-time 10 -o "$TMP/paneview.html" \
    -D "$TMP/paneview.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$paneview_base/session/test-999" || true)
check test "$code" = 200
paneview_page=$(cat "$TMP/paneview.html")
check contains "$paneview_page" \
    'red &lt;script&gt;alert(1)&lt;/script&gt; &amp; keep'
check test "$(LC_ALL=C grep -c $'\033' "$TMP/paneview.html" || true)" = 0
# The line reached the page whole: a cut would be the server enforcing a
# width, and the stylesheet below is where a width belongs.
check contains "$paneview_page" "$long_line"
check contains "$paneview_page" \
    '.action-page pre.pane { overflow-wrap: anywhere'
check contains "$paneview_page" 'white-space: pre-wrap'
check contains "$paneview_page" '<meta http-equiv="refresh" content="1">'
check contains "$paneview_page" 'This view reloads every 1 s.'

# ---- ?lines= is the view's own bound: 55 default, capped at 300 (#251) ----
# The fake tmux records the tails captures ask for, so these are the numbers
# that reached tmux, not an inference from the page's height. The file is
# cleared per request: the view captures first and its header `status` read
# captures after it, so the first line is the view's own bound.
# want|query: no query is the default, the last row is the cap's own case
# (the URL asks for the whole scrollback).
for lines_case in '55|' '7|?lines=7' '300|?lines=100000'; do
    want=${lines_case%%|*}
    rm -f "$FAKE_DIR/capture_s"
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $TOKEN" \
        "$paneview_base/session/test-999${lines_case#*|}" || true)
    check test "$code" = 200
    check test "$(head -n 1 "$FAKE_DIR/capture_s" 2>/dev/null || true)" \
        = "-$want"
done
# Zero is a whole number but not a tail: a capture from line 0 is the
# scrollback, so it is refused like a non-number instead of clamped to 1.
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$paneview_base/session/test-999?lines=0" || true)
check test "$code" = 400

# ---- a card's namesake view route resolves (#248) ----
# The dashboard heading's link lands with #248; the route that link will name
# is checked per card here, so the link cannot be added onto a 404 or a 500.
# A card with a worktree gets a view; an orphan without one does not, which is
# why the renderer leaves that card unlinked.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
fake_add_session ghost
code=$(curl -sS --max-time 60 -o "$TMP/cards.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$paneview_base/full" || true)
check test "$code" = 200
python3 - "$TMP/cards.html" >"$TMP/cards.tsv" <<'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    page = handle.read()
cards = re.findall(r'<article class="card[^"]*">(.*?)</article>', page, re.S)
print(len(cards))
for card in cards:
    name = re.search(r'<h2>(?:<a href="[^"]*">)?([^<]*)(?:</a>)?</h2>', card)
    worktree = re.search(r"<dt>worktree</dt><dd>([^<]*)</dd>", card)
    print(name.group(1), worktree.group(1))
PY
check test "$(head -n 1 "$TMP/cards.tsv")" = 2
while read -r card_name card_worktree; do
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $TOKEN" \
        "$paneview_base/session/$card_name" || true)
    if [ "$card_worktree" = yes ]; then
        check test "$code" = 200
    else
        check test "$code" = 404
    fi
done < <(tail -n +2 "$TMP/cards.tsv")
# And every session link the page does carry is followed: the assertion
# #248's href lands on top of, so a link to a name with no view fails here.
while read -r card_link; do
    code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $TOKEN" "$paneview_base$card_link" || true)
    check test "$code" = 200
done < <(grep -oE 'href="/session/[^"]+"' "$TMP/cards.html" |
    sed 's/^href="//; s/"$//')

# ---- auth and headers on the view route (#251) ----
# The view is a page, but it answers like the API does: no token is 401 with
# the scheme named, and every answer that refuses carries the full header set
# so a refusal cannot be framed as somebody else's page.
code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/view401.headers" \
    -w '%{http_code}' "$paneview_base/session/test-999" || true)
check test "$code" = 401
check grep -qi '^WWW-Authenticate: Bearer realm="freebuff"' \
    "$TMP/view401.headers"
check_security_headers "$TMP/view401.headers"
code=$(curl -sS --max-time 10 -o /dev/null -D "$TMP/view400.headers" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$paneview_base/session/test-999?lines=nope" || true)
check test "$code" = 400
check_security_headers "$TMP/view400.headers"
fake_clear
code=$(curl -sS --max-time 10 -o "$TMP/view-ended.html" \
    -D "$TMP/view-ended.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$paneview_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/view-ended.html")" 'session ended:'
check_security_headers "$TMP/view-ended.headers"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
check stop_server "$SERVER_PID" "$paneview_base"

# ---- a session that ends keeps its last frame, not an empty view (#249) ----
# Alive on the first request and dead on the second: the frame the first
# render read is the evidence, the second answer is a 200 with a banner, and
# the refresh tag is dropped because a dead session never changes again.
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server ended --session-refresh 2 || true
ended_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/ended-live.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ended_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/ended-live.html")" \
    '<meta http-equiv="refresh" content="2">'
fake_clear
code=$(curl -sS --max-time 10 -o "$TMP/ended.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$ended_base/session/test-999" || true)
check test "$code" = 200
ended_page=$(cat "$TMP/ended.html")
check contains "$ended_page" 'Enter a coding task or / for commands'
check contains "$ended_page" 'session ended: state=stopped; no result file'
check test "$(grep -c 'http-equiv="refresh"' "$TMP/ended.html" || true)" = 0
check test "$(grep -cF '<form' "$TMP/ended.html" || true)" = 0
check contains "$ended_page" '<a href="/">back to the dashboard</a>'
check stop_server "$SERVER_PID" "$ended_base"

# A server that never rendered the dead session has no frame to keep, so the
# result file is the last text it can produce: 200, the banner names the state
# and the write time, and Stop/Send are not offered for a run that is over.
# A name with no worktree is still a 404.
printf 'state=done\npr=https://example.test/pr/249\ncommit=abc1234\ntests=gui checks\n' \
    >"$WT/.agent-result"
fake_clear
start_server result --session-refresh 2 || true
result_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/result-view.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$result_base/session/test-999" || true)
check test "$code" = 200
result_page=$(cat "$TMP/result-view.html")
check contains "$result_page" '<pre class="pane">state=done'
check contains "$result_page" 'tests=gui checks'
check contains "$result_page" 'session ended: state=done; result written '
check test "$(grep -c 'http-equiv="refresh"' "$TMP/result-view.html" || true)" = 0
check test "$(grep -cF 'action="/api/session/test-999/stop"' \
    "$TMP/result-view.html" || true)" = 0
code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$result_base/session/nope" || true)
check test "$code" = 404
check stop_server "$SERVER_PID" "$result_base"
rm -f "$WT/.agent-result"

# ---- --session-refresh 0 drops the tag and says so (#251) ----
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server refresh0 --session-refresh 0 || true
refresh0_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test "$(sed -n 's/^session_refresh=//p' "$TMP/refresh0.out")" = 0
code=$(curl -sS --max-time 10 -o "$TMP/refresh0.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    "$refresh0_base/session/test-999" || true)
check test "$code" = 200
check test "$(grep -c 'http-equiv="refresh"' "$TMP/refresh0.html" || true)" = 0
check contains "$(cat "$TMP/refresh0.html")" 'This view does not reload.'
check stop_server "$SERVER_PID" "$refresh0_base"

# A fractional interval is refused at startup, not floored to 1 s: reloading
# twice as often as asked is worse than saying no.
if "$TOOL" --root "$REPO" gui --serve --port 0 --token "$TOKEN" \
    --session-refresh 0.5 >"$TMP/session-refresh-half.out" 2>&1; then
    half_rc=0
else
    half_rc=$?
fi
check test "$half_rc" = 2
check contains "$(cat "$TMP/session-refresh-half.out")" \
    "invalid int value: '0.5'"
check contains "$(cat "$TMP/session-refresh-half.out")" '--session-refresh'

# ---- a failing inventory read never reaches the view (#251) ----
# The slow case above proves the view does not call `sessions` by timing; this
# one proves it from the guard's own log with a `sessions` that exits 1: every
# view answer is still the pane page, and the failing call never ran.
fail_tool="$TMP/fail-tool"
mkdir -p "$fail_tool"
ln -sfn "$ROOT/gui" "$fail_tool/gui"
: >"$TMP/fail.log"
{
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >>"%s"\n' "$TMP/fail.log"
    printf 'for arg in "$@"; do\n'
    printf '    case "$arg" in\n'
    printf '        sessions) exit 1 ;;\n'
    printf '    esac\n'
    printf 'done\n'
    tail -n +2 "$TOOL"
} >"$fail_tool/spawn-freebuff-agent"
chmod +x "$fail_tool/spawn-freebuff-agent"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
START_TOOL="$fail_tool/spawn-freebuff-agent"
start_server failinventory || true
START_TOOL="$TOOL"
fail_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/fail-view.html" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$fail_base/session/test-999" || true)
check test "$code" = 200
check contains "$(cat "$TMP/fail-view.html")" 'Enter a coding task'
# Not one `sessions` call reached the fake, so the failing read is not on this
# path; the header's one `status` read is, and still answers.
check test "$(grep -cE '(^| )sessions( |$)' "$TMP/fail.log" || true)" = 0
check test "$(grep -cE '(^| )status test-999( |$)' "$TMP/fail.log" || true)" \
    -ge 1
check stop_server "$SERVER_PID" "$fail_base"

# ---- /api/live streams: the first line arrives before the child exits ----
# A guarded copy of the tool whose `sessions` prints one line, pauses, prints
# another: a server that collected the read first could not start its answer
# before the pause ended. The copy is what keeps the server's own call on the
# guard, because it derives the tool from its own path.
stream_tool="$TMP/stream-tool"
mkdir -p "$stream_tool"
ln -sfn "$ROOT/gui" "$stream_tool/gui"
cat >"$stream_tool/stream" <<'STREAM'
#!/usr/bin/env bash
printf '%s\n' '{"type": "patch", "name": "test-999", "phase": 2, "field": "branch", "value": "test/999"}'
sleep 1
printf '%s\n' '{"type": "patch", "name": "test-999", "phase": 2, "field": "state", "value": "idle"}'
sleep 1
printf '%s\n' '{"type": "done", "sessions": 1, "seconds": 2}'
STREAM
chmod +x "$stream_tool/stream"
{
    printf '#!/usr/bin/env bash\n'
    printf 'for arg in "$@"; do\n'
    printf '    case "$arg" in\n'
    printf '        sessions) exec "%s" "$@" ;;\n' "$stream_tool/stream"
    printf '    esac\n'
    printf 'done\n'
    tail -n +2 "$TOOL"
} >"$stream_tool/spawn-freebuff-agent"
chmod +x "$stream_tool/spawn-freebuff-agent"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
START_TOOL="$stream_tool/spawn-freebuff-agent"
start_server stream || true
START_TOOL="$TOOL"
stream_base=$SERVER_BASE
check test -n "$SERVER_PID"
# The skeleton is served before the stream starts, and its phase-1 read is
# the real one (the guard only paces `--phases 2,3,4`), so every patch has a
# row to land on rather than a card it would have to invent.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/stream-skeleton.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$stream_base/live" || true)
check test "$code" = 200
check contains "$(cat "$TMP/stream-skeleton.html")" 'data-name="test-999"'
check skeleton_ok "$TMP/stream-skeleton.html"
read -r live_ttfb live_secs <<<"$(curl -sS --max-time 30 \
    -o "$TMP/stream.ndjson" -D "$TMP/stream.headers" \
    -w '%{time_starttransfer} %{time_total}' \
    -H "Authorization: Bearer $TOKEN" "$stream_base/api/live" || true)"
check header_is "$TMP/stream.headers" Content-Type application/x-ndjson
check header_is "$TMP/stream.headers" Cache-Control no-store
# Three lines, in the order the child wrote them: the rows they patch are
# already in the page /live served before this stream began.
check test "$(wc -l <"$TMP/stream.ndjson" | tr -d ' ')" = 3
check contains "$(sed -n '1p' "$TMP/stream.ndjson")" '"field": "branch"'
check contains "$(sed -n '2p' "$TMP/stream.ndjson")" '"field": "state"'
check contains "$(sed -n '3p' "$TMP/stream.ndjson")" '"type": "done"'
check test "$(awk -v first="$live_ttfb" -v all="$live_secs" \
    'BEGIN { print (first + 0.5 < all) ? 1 : 0 }')" = 1
# Every patch names a row the skeleton already carries, and the branch patch
# carries the value phase 1 left out.
check patches_follow "$TMP/stream-skeleton.html" "$TMP/stream.ndjson"
check test "$(patch_value "$TMP/stream.ndjson" test-999 branch)" = test/999
check stop_server "$SERVER_PID" "$stream_base"

# A stream that overruns RENDER_TIMEOUT ends with the error line the page can
# show: the headers are already out, so a status code is not an option, and
# the CLI's action cap is not this read's bound.
SERVER_ENV=('FB_GUI_RENDER_TIMEOUT=0.5')
START_TOOL="$stream_tool/spawn-freebuff-agent"
start_server streamtimeout || true
START_TOOL="$TOOL"
SERVER_ENV=()
timeout_live_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 30 -o "$TMP/stream-timeout.ndjson" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$timeout_live_base/api/live" || true)
check test "$code" = 200
check json_ok "$(tail -n 1 "$TMP/stream-timeout.ndjson")"
check contains "$(tail -n 1 "$TMP/stream-timeout.ndjson")" '"type": "error"'
check contains "$(cat "$TMP/stream-timeout.ndjson")" 'timed out after 0.5s'
check stop_server "$SERVER_PID" "$timeout_live_base"

# A missing patcher is a 500 that names the path, never an empty 200: a page
# whose script silently did not load would stay a skeleton with a clean
# console. A copy of the server without the file is the cheap way to ask.
nolive_tool="$TMP/nolive-tool"
mkdir -p "$nolive_tool/gui"
cp "$ROOT/gui/server.py" "$nolive_tool/gui/server.py"
cp "$ROOT/gui/page.css" "$nolive_tool/gui/page.css"
ln -sfn "$TOOL" "$nolive_tool/spawn-freebuff-agent"
START_TOOL="$nolive_tool/spawn-freebuff-agent"
start_server nolive || true
START_TOOL="$TOOL"
nolive_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time 10 -o "$TMP/nolive.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$nolive_base/live.js" || true)
check test "$code" = 500
check json_ok "$(cat "$TMP/nolive.json")"
check contains "$(cat "$TMP/nolive.json")" "$nolive_tool/gui/live.js"
check stop_server "$SERVER_PID" "$nolive_base"

# ---- a branch of markup is text on every path that carries it (#245) ----
# The branch is read from the worktree's gitdir HEAD file (#230), and a git
# ref name may not carry spaces, so the crafted value goes in through the file
# the read trusts: a branch that would be an <img> tag if anything ever wrote
# it as HTML. Nothing here starts a browser; the proof is the escaped text on
# the full page, the empty cell on the skeleton, and the patcher's own text
# assignment for the stream that fills it.
MARKUP_BRANCH='<img src=x onerror=alert(1)>'
gitdir=$(sed -n 's/^gitdir: //p' "$WT/.git")
check test -f "$gitdir/HEAD"
head_saved=$(cat "$gitdir/HEAD")
printf 'ref: refs/heads/%s\n' "$MARKUP_BRANCH" >"$gitdir/HEAD"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server markup || true
markup_base=$SERVER_BASE
check test -n "$SERVER_PID"
# The skeleton does not carry the slow value at all: the branch is an empty
# code cell, and the tag is nowhere on the page.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/markup-live.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$markup_base/live" || true)
check test "$code" = 200
check contains "$(cat "$TMP/markup-live.html")" \
    '<code data-field="test-999:branch"></code>'
check test "$(grep -cF '<img' "$TMP/markup-live.html" || true)" = 0
# The frozen page writes the same value escaped, so the characters are the
# branch and the page has no tag to run.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/markup-page.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$markup_base/full" || true)
check test "$code" = 200
check contains "$(cat "$TMP/markup-page.html")" \
    '&lt;img src=x onerror=alert(1)&gt;'
check test "$(grep -cF '<img' "$TMP/markup-page.html" || true)" = 0
# The fill-in is data on the wire: the line parses as one JSON object and its
# branch value is the string, which is what live.js sets with textContent.
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/markup.ndjson" \
    -D "$TMP/markup.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$markup_base/api/live" || true)
check test "$code" = 200
check header_is "$TMP/markup.headers" Content-Type application/x-ndjson
check test "$(patch_value "$TMP/markup.ndjson" test-999 branch)" = \
    "$MARKUP_BRANCH"
bad=0
while IFS= read -r line; do
    [ -n "$line" ] || continue
    json_ok "$line" || bad=$((bad + 1))
done <"$TMP/markup.ndjson"
check test "$bad" = 0
check test "$(grep -c 'innerHTML' "$TMP/live.js" || true)" = 0
check contains "$(cat "$TMP/live.js")" 'textContent'
# The crafted HEAD was only the fixture: the checkout is the test branch again
# for whatever reads it next.
printf '%s\n' "$head_saved" >"$gitdir/HEAD"
check test "$(git -C "$WT" rev-parse --abbrev-ref HEAD)" = test/999
check stop_server "$SERVER_PID" "$markup_base"

# ---- a conflicting PR reaches the card and the stream (#428) ----
# #406 reads GitHub's merge state in the `gh pr list` the row already pays
# for; the dashboard had no cell for it, so a PR GitHub cannot build looked
# like one waiting on checks GitHub will never create. The served page writes
# the tag beside the PR and the stream carries the patch `live.js` fills the
# skeleton's cell with, from one read and no second `gh` call.
printf 'test/999\t999\thttps://example.test/pr/999\tOPEN\tfeat: served work\tCONFLICTING\tDIRTY\n' \
    >"$FAKE_GH_PR_LIST"
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
start_server conflict || true
conflict_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/conflict.html" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$conflict_base/full" || true)
check test "$code" = 200
check contains "$(cat "$TMP/conflict.html")" \
    'pr/999</a> <span class="tag">conflicting</span>'
code=$(curl -sS --max-time "$SLOW_MAX" -o "$TMP/conflict.ndjson" \
    -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
    "$conflict_base/api/live" || true)
check test "$code" = 200
check contains "$(cat "$TMP/conflict.ndjson")" '"field": "pr_mergeable"'
check test "$(patch_value "$TMP/conflict.ndjson" test-999 pr_mergeable)" = \
    conflicting
check stop_server "$SERVER_PID" "$conflict_base"
: >"$FAKE_GH_PR_LIST"

# ---- /api/events: an open page follows the changes (#444) ----
# The watcher is stat-only and the stream is what the guarded tool prints, so
# a quiet tick and a change are both exact: the tool counts every `sessions`
# call, and a test rewrites the fixture the read returns.
events_tool="$TMP/events-tool"
mkdir -p "$events_tool"
ln -sfn "$ROOT/gui" "$events_tool/gui"
cat >"$events_tool/events" <<'EVENTS'
#!/usr/bin/env bash
printf 'call\n' >>"$EVENTS_CALLS"
cat "$EVENTS_STREAM"
EVENTS
chmod +x "$events_tool/events"
{
    printf '#!/usr/bin/env bash\n'
    printf 'for arg in "$@"; do\n'
    printf '    case "$arg" in\n'
    printf '        sessions) exec "%s" "$@" ;;\n' "$events_tool/events"
    printf '    esac\n'
    printf 'done\n'
    tail -n +2 "$TOOL"
} >"$events_tool/spawn-freebuff-agent"
chmod +x "$events_tool/spawn-freebuff-agent"
: >"$TMP/events.calls"
write_events() {
    # write_events STATE BRANCH [EXTRA]: the read the guarded `sessions`
    # prints for test-999, plus a row for EXTRA when one is named.
    printf '{"type": "row", "name": "test-999", "source": "pane", "worktree": "yes", "result": "working", "checks": null, "checks_job": null, "slot": false, "task": null, "generation": null, "hours": {"value": null, "age_seconds": null, "source": null}}\n' \
        >"$TMP/events.stream"
    printf '{"type": "patch", "name": "test-999", "phase": 2, "field": "branch", "value": "%s"}\n' \
        "$2" >>"$TMP/events.stream"
    printf '{"type": "patch", "name": "test-999", "phase": 4, "field": "state", "value": "%s"}\n' \
        "$1" >>"$TMP/events.stream"
    if [ -n "${3:-}" ]; then
        printf '{"type": "row", "name": "%s", "source": "pane", "worktree": "yes", "result": "working", "checks": null, "checks_job": null, "slot": false, "task": null, "generation": null, "hours": {"value": null, "age_seconds": null, "source": null}}\n' \
            "$3" >>"$TMP/events.stream"
    fi
    printf '{"type": "done", "sessions": 1, "seconds": 0}\n' \
        >>"$TMP/events.stream"
}
write_events working test/999
fake_session test-999 "$IDLE_PANE" "$(($(date +%s) - 30))"
# A fast tick and heartbeat, so a check never waits fifteen seconds for one.
SERVER_ENV=('FB_GUI_EVENTS_TICK=0.2' 'FB_GUI_EVENTS_HEARTBEAT=1' \
    "EVENTS_STREAM=$TMP/events.stream" "EVENTS_CALLS=$TMP/events.calls")
START_TOOL="$events_tool/spawn-freebuff-agent"
start_server events --events-gh 0 || true
START_TOOL="$TOOL"
events_base=$SERVER_BASE
check test -n "$SERVER_PID"
# The flag reaches the server and says what it is doing.
check test "$(sed -n 's/^events_gh=//p' "$TMP/events.out")" = 0
# The first connection: a GET that opens, sends the snapshot in the patch
# shape, and carries the page's own policy, with no script allowance.
# -N: curl buffers a regular file, and a stream that is killed before it
# flushes would look like a server that sent nothing.
code=$(curl -sS -N --max-time 3 -o "$TMP/events-1.sse" \
    -D "$TMP/events.headers" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$events_base/api/events" || true)
check test "$code" = 200
check header_is "$TMP/events.headers" Content-Type text/event-stream
check header_is "$TMP/events.headers" Cache-Control no-store
check header_is "$TMP/events.headers" Content-Security-Policy "$CSP"
check contains "$(cat "$TMP/events-1.sse")" ': open'
check contains "$(cat "$TMP/events-1.sse")" \
    'data: {"type": "row", "name": "test-999"'
check contains "$(cat "$TMP/events-1.sse")" '"field": "state"'
# A heartbeat is a comment line: the page ignores it and a dead connection
# fails the write.
check contains "$(cat "$TMP/events-1.sse")" ': keep-alive'
# A quiet tick costs no read at all: the stat pass never shells out.
calls_before=$(wc -l <"$TMP/events.calls" | tr -d ' ')
sleep 1
calls_after=$(wc -l <"$TMP/events.calls" | tr -d ' ')
check test "$calls_before" -ge 1
check test "$calls_before" = "$calls_after"
check stop_server "$SERVER_PID" "$events_base"
SERVER_ENV=()

# ---- /api/events: only what changed, and rows that appear and go ----
# One connection kept open across two writes: the snapshot arrives once and
# then only the field that actually moved. The write changes a watched file
# too, because that is the signal the tick reads.
write_events working test/999
: >"$TMP/events.calls"
SERVER_ENV=('FB_GUI_EVENTS_TICK=0.2' 'FB_GUI_EVENTS_HEARTBEAT=1' \
    "EVENTS_STREAM=$TMP/events.stream" "EVENTS_CALLS=$TMP/events.calls")
START_TOOL="$events_tool/spawn-freebuff-agent"
start_server eventschange --events-gh 0 || true
START_TOOL="$TOOL"
change_base=$SERVER_BASE
check test -n "$SERVER_PID"
curl -sS -N --max-time 4 -o "$TMP/events-2.sse" \
    -H "Authorization: Bearer $TOKEN" "$change_base/api/events" &
events_curl=$!
sleep 1
write_events done test/999
printf 'state=done\n' >"$WT/.agent-result"
sleep 2
# Its own max-time ends it, so every byte it read is flushed to the file.
wait "$events_curl" || true
# The branch was in the snapshot once and never changed, so it is sent once;
# the state moved, so it is sent twice: nothing is re-painted for free.
check test "$(grep -c '"field": "branch"' "$TMP/events-2.sse" || true)" = 1
check test "$(grep -c '"field": "state"' "$TMP/events-2.sse" || true)" = 2
check contains "$(cat "$TMP/events-2.sse")" '"value": "done"'
# A worktree appears and goes: a row is added in order and a removed one is
# taken off, so no card is renumbered by a reload.
curl -sS -N --max-time 6 -o "$TMP/events-3.sse" \
    -H "Authorization: Bearer $TOKEN" "$change_base/api/events" &
events_curl=$!
sleep 1
mkdir -p "$REPO/.worktrees/evt-2"
write_events done test/999 evt-2
sleep 1.5
rmdir "$REPO/.worktrees/evt-2"
write_events done test/999
sleep 1.5
wait "$events_curl" || true
check contains "$(cat "$TMP/events-3.sse")" \
    '"type": "row", "name": "evt-2"'
check contains "$(cat "$TMP/events-3.sse")" '"type": "remove", "name": "evt-2"'
check stop_server "$SERVER_PID" "$change_base"
rm -f "$WT/.agent-result"
SERVER_ENV=()

# ---- /api/events: the gh interval is its own tick (#444) ----
# The PR column has no file to stat, so it is the one signal with a clock.
# Nothing on disk moves here; only the read changes, which is exactly the
# path --events-gh opens.
write_events done test/999
: >"$TMP/events.calls"
SERVER_ENV=('FB_GUI_EVENTS_TICK=0.2' 'FB_GUI_EVENTS_HEARTBEAT=1' \
    "EVENTS_STREAM=$TMP/events.stream" "EVENTS_CALLS=$TMP/events.calls")
START_TOOL="$events_tool/spawn-freebuff-agent"
start_server eventsgh --events-gh 1 || true
START_TOOL="$TOOL"
gh_base=$SERVER_BASE
check test -n "$SERVER_PID"
check test "$(sed -n 's/^events_gh=//p' "$TMP/eventsgh.out")" = 1
curl -sS -N --max-time 5 -o "$TMP/events-4.sse" \
    -H "Authorization: Bearer $TOKEN" "$gh_base/api/events" &
events_curl=$!
sleep 1.5
# No stat changes with this write: only the gh interval brings the read.
{
    printf '{"type": "row", "name": "test-999", "source": "pane", "worktree": "yes", "result": "working", "checks": null, "checks_job": null, "slot": false, "task": null, "generation": null, "hours": {"value": null, "age_seconds": null, "source": null}}\n'
    printf '{"type": "patch", "name": "test-999", "phase": 2, "field": "branch", "value": "test/999"}\n'
    printf '{"type": "patch", "name": "test-999", "phase": 3, "field": "pr", "value": "https://example.test/pr/1000"}\n'
} >"$TMP/events.stream"
sleep 1.5
wait "$events_curl" || true
check contains "$(cat "$TMP/events-4.sse")" \
    '"field": "pr", "value": "https://example.test/pr/1000"'
check stop_server "$SERVER_PID" "$gh_base"
SERVER_ENV=()

# ---- /api/events: read-only and a bad interval ----
# A GET changes nothing, so the stream is served in --read-only mode too.
write_events done test/999
SERVER_ENV=('FB_GUI_EVENTS_TICK=0.2' 'FB_GUI_EVENTS_HEARTBEAT=1' \
    "EVENTS_STREAM=$TMP/events.stream" "EVENTS_CALLS=$TMP/events.calls")
START_TOOL="$events_tool/spawn-freebuff-agent"
start_server eventsro --read-only --events-gh 0 || true
START_TOOL="$TOOL"
roevents_base=$SERVER_BASE
check test -n "$SERVER_PID"
code=$(curl -sS -N --max-time 3 -o "$TMP/events-ro.sse" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" "$roevents_base/api/events" || true)
check test "$code" = 200
check contains "$(cat "$TMP/events-ro.sse")" '"type": "row", "name": "test-999"'
check stop_server "$SERVER_PID" "$roevents_base"
SERVER_ENV=()
# A negative interval is a typo, not "off": the server refuses before binding.
events_bad=0
"$TOOL" --root "$REPO" gui --serve --port 0 --token "$TOKEN" \
    --events-gh -1 >"$TMP/events-bad.out" 2>"$TMP/events-bad.err" \
    || events_bad=$?
check test "$events_bad" = 2
check contains "$(cat "$TMP/events-bad.err")" '--events-gh'

# ---- live.js follows the stream and survives its end ----
check contains "$(cat "$TMP/live.js")" '"/api/events"'
check contains "$(cat "$TMP/live.js")" 'message.type === "remove"'
check contains "$(cat "$TMP/live.js")" 'BACKOFF_MAX'
check test "$(grep -c 'innerHTML' "$TMP/live.js" || true)" = 0
check contains "$(cat "$TMP/live.js")" 'live updates stopped'

if [ "$failed" -ne 0 ]; then
    printf '%d/%d gui checks failed\n' "$failed" "$total" >&2
    exit 1
fi
printf 'ok %d gui checks\n' "$total"
