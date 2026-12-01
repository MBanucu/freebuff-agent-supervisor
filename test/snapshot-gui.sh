#!/usr/bin/env bash
# Area: the static snapshot and its escaping and watch mode (#18).

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null
rm -f "$WT/.agent-result" "$WT/.refusal"

# ---- static snapshot (#18) ----

# an empty root says so instead of emitting an empty table (and no live
# session can leak in from the shared fake tmux)
fake_clear
mkdir -p "$TMP/empty-gui"
"$TOOL" --root "$TMP/empty-gui" gui --snapshot "$TMP/empty.html" \
    --no-gh >/dev/null
check test -f "$TMP/empty.html"
check contains "$(cat "$TMP/empty.html")" 'no sessions'
check test "$(grep -c '<article' "$TMP/empty.html")" = 0

# two sessions and one orphan: one done, the others working, one no worktree
"$TOOL" --root "$REPO" start --issue 996 --name test-two \
    --branch test/two --title T --url U --no-start >/dev/null
# the launch record the card reads for its model and cost class (#136)
printf '2026-01-01T00:00:00Z model=DeepSeek V4.1 Flash price=2x elapsed=1.1s session=fb-test-two\n' \
    >"$REPO/.worktrees/test-two/.supervisor.log"
printf 'state=blocked\npr=https://example.test/pr/18\ncommit=abc1234\ntests=ok <b>&"quoted"</b>\n' \
    >"$WT/.agent-result"
# test-999 is a stopped worktree on purpose: it is the card with no ledger
# entries, so it must render exactly as it did before #261 while the two live
# fixtures below gain their first lines during this snapshot.
rm -f "$REPO/.supervisor-transitions.jsonl"*
fake_session test-two "$BUSY_PANE"
fake_add_session ghost
"$TOOL" --root "$REPO" gui --snapshot "$TMP/snap.html" --no-gh \
    >"$TMP/gui.out"
SNAP=$(cat "$TMP/snap.html")
check contains "$(cat "$TMP/gui.out")" "snapshot=$TMP/snap.html"
check test "$(printf '%s\n' "$SNAP" | grep -c '<article')" = 3
# a static file receives no nonce, so it carries no form at all: the send
# form (#54) belongs to the served page, which can check its nonce back
check test "$(printf '%s\n' "$SNAP" | grep -c '<form' || true)" = 0
check contains "$SNAP" '<h2>test-999</h2>'
check contains "$SNAP" '<h2>test-two</h2>'
check contains "$SNAP" '<h2>ghost</h2>'
check contains "$SNAP" 'no worktree'
# the result file outranks the busy pane: blocked is red, working is amber
check contains "$SNAP" 'card state-failed'
check contains "$SNAP" 'card state-working'
# a done card carries no idle line; a live working card still carries one (#57)
card_of() {
    # A card is found by its heading, which is plain in a snapshot and a link
    # to the live view on the served page (#248).
    awk -v want="<h2>$1</h2>" \
        -v linked="<h2><a href=\"/session/$1\">$1</a></h2>" '
        /<article class="card/ { buf=$0; hit=0; next }
        { buf=buf "\n" $0 }
        index($0, want) || index($0, linked) { hit=1 }
        /<\/article>/ { if (hit) print buf; buf=""; hit=0 }
    '
}
done_card=$(printf '%s\n' "$SNAP" | card_of test-999)
check test -n "$done_card"
check test "$(printf '%s' "$done_card" | grep -c '<dt>idle</dt>')" = 0
live_card=$(printf '%s\n' "$SNAP" | card_of test-two)
check test -n "$live_card"
check test "$(printf '%s' "$live_card" | grep -c '<dt>idle</dt>')" = 1
# the model and its cost class are one row; a run with no model has none
check contains "$live_card" '<dt>model</dt>'
check contains "$live_card" 'DeepSeek V4.1 Flash <span class="tag">2x</span>'
check test "$(printf '%s' "$done_card" | grep -c '<dt>model</dt>')" = 0
# The transition ledger's phrase (#261) is a card row, not a second pane
# read: the snapshot's sessions call records the first transition and the
# phrase comes back from that same ledger.
check contains "$live_card" '<dt>state</dt>'
check contains "$live_card" 'working, since '
# A session the ledger has never seen gets no row, so its card keeps its
# bytes. Moving the live session to another state grows the ledger; the
# stopped card must still compare equal, which is the snapshot equality other
# issues rely on.
check test "$(printf '%s' "$done_card" | grep -c '<dt>state</dt>')" = 0
fake_session test-two "$IDLE_PANE"
fake_add_session ghost
"$TOOL" --root "$REPO" gui --snapshot "$TMP/snap2.html" --no-gh \
    >/dev/null
SNAP2=$(cat "$TMP/snap2.html")
done_after=$(printf '%s\n' "$SNAP2" | card_of test-999)
check test "$done_after" = "$done_card"
check test "$(printf '%s' "$done_after" | grep -c '<dt>state</dt>')" = 0
live_after=$(printf '%s\n' "$SNAP2" | card_of test-two)
check contains "$live_after" 'idle, since '
# The served page is the same renderer with the link prefix (#248): a tile's
# heading opens its live view, and an orphan with no worktree keeps a plain
# heading because it has no session to open.
"$TOOL" --root "$REPO" gui --snapshot "$TMP/served.html" --no-gh \
    --session-links >/dev/null
SERVED=$(cat "$TMP/served.html")
served_live=$(printf '%s\n' "$SERVED" | card_of test-two)
check contains "$served_live" '<h2><a href="/session/test-two">test-two</a></h2>'
served_ghost=$(printf '%s\n' "$SERVED" | card_of ghost)
check contains "$served_ghost" '<h2>ghost</h2>'
check test "$(printf '%s' "$served_ghost" | grep -c '/session/')" = 0
# A file nobody serves stays link-free: a static snapshot has no /session
# route, and its bytes are what other issues compare.
check test "$(printf '%s' "$SNAP" | grep -c '/session/')" = 0
# arbitrary text is escaped, never markup
check contains "$SNAP" 'ok &lt;b&gt;&amp;&quot;quoted&quot;&lt;/b&gt;'
check test "$(printf '%s' "$SNAP" | grep -c '<b>')" = 0
check test "$(printf '%s' "$SNAP" | grep -c '<script')" = 0
# no server, no external assets, and a strict inline-style-only CSP
check contains "$SNAP" "default-src 'none'; style-src 'unsafe-inline'; img-src data:; connect-src 'self'"
# connect-src is same-origin only: no external fetch is permitted
check test "$(printf '%s' "$SNAP" | grep -c "connect-src 'self'")" = 1
check test "$(printf '%s' "$SNAP" | grep -cE '(href|src)="https?://')" = 0
# a one-shot snapshot reloads nothing: it has no server to go back to, so it
# carries neither a meta refresh nor the Refresh link (#55)
check test "$(printf '%s' "$SNAP" | grep -c 'http-equiv="refresh"')" = 0
check test "$(printf '%s' "$SNAP" | grep -c '<a href="/">Refresh</a>')" = 0
# the header stamp names UTC beside a one-line age, not a live counter
check contains "$SNAP" 'generated '
check contains "$SNAP" ' UTC · '
check contains "$SNAP" 's ago at render'

# --watch rewrites the file and asks the browser to reload it
"$TOOL" --root "$REPO" gui --snapshot "$TMP/watch.html" --no-gh \
    --watch 1 >"$TMP/gui-watch.out" 2>&1 &
guipid=$!
# The watcher writes on its first pass. A fixed 1.2 s assumed that pass had
# finished, which raced a loaded machine and failed the three checks below; the
# wait is a bounded poll for the file, not a longer sleep, so the checks still
# run against what the watcher produced.
waited=0
while [ "$waited" -lt 60 ]; do
    [ -s "$TMP/watch.html" ] &&
        grep -q 'http-equiv="refresh"' "$TMP/watch.html" && break
    waited=$((waited + 1))
    sleep 0.1
done
check test -f "$TMP/watch.html"
check contains "$(cat "$TMP/watch.html")" 'http-equiv="refresh" content="1"'
check contains "$(cat "$TMP/gui-watch.out")" 'watch_seconds=1'
kill "$guipid" 2>/dev/null || true
wait "$guipid" 2>/dev/null || true

# ---- the stale-page marker (#55) ----
# A fixed clock: the capture read answers 15:23:40 UTC and every later epoch
# read is 12 s on, so the rendered age is the fixture's arithmetic and not
# whatever the runner happened to spend between two wall-clock reads.
REAL_DATE=$(command -v date)
mkdir -p "$TMP/clock-bin"
cat >"$TMP/clock-bin/date" <<FAKE
#!/usr/bin/env bash
E=1764165820
case "\$*" in
    '-u +%s %Y-%m-%d %H:%M:%S UTC') printf '%s 2026-11-25 15:23:40 UTC\n' "\$E" ;;
    '+%s') printf '%s\n' "\$((E + 12))" ;;
    *) exec "$REAL_DATE" "\$@" ;;
esac
FAKE
chmod +x "$TMP/clock-bin/date"
PATH="$TMP/clock-bin:$PATH" "$TOOL" --root "$REPO" gui \
    --snapshot "$TMP/clock.html" --no-gh >"$TMP/clock.out"
CLOCK=$(cat "$TMP/clock.html")
check contains "$CLOCK" 'generated 2026-11-25 15:23:40 UTC'
check contains "$CLOCK" '12 s ago at render'
check test "$(printf '%s' "$CLOCK" | grep -c 'http-equiv="refresh"')" = 0

# The server's renderer arguments: the tag for a kiosk page and the Refresh
# link; no warning, because a static snapshot has no form a reload could eat.
"$TOOL" --root "$REPO" gui --snapshot "$TMP/page-refresh.html" --no-gh \
    --meta-refresh 10 --refresh-link >/dev/null
check contains "$(cat "$TMP/page-refresh.html")" \
    '<meta http-equiv="refresh" content="10">'
check contains "$(cat "$TMP/page-refresh.html")" '<a href="/">Refresh</a>'
check test "$(grep -c 'discards unsaved form text' \
    "$TMP/page-refresh.html" || true)" = 0

# ---- the progressive card (#241) ----
# The skeleton the phased page patches: every phase-2/3 value is an empty
# data-field cell, and the read behind it is phase 1 only, so no tmux (and no
# gh, which the fail-closed stub would refuse) is reached to draw the page.
tmux_before=$(grep -c . "$FAKE_DIR/tmux.log" 2>/dev/null || true)
"$TOOL" --root "$REPO" gui --snapshot "$TMP/prog.html" --no-gh \
    --progressive >"$TMP/prog.out"
PROG=$(cat "$TMP/prog.html")
tmux_after=$(grep -c . "$FAKE_DIR/tmux.log" 2>/dev/null || true)
check contains "$(cat "$TMP/prog.out")" "snapshot=$TMP/prog.html"
check test "${tmux_after:-0}" -eq "${tmux_before:-0}"
# Two cards, not three: a session with no worktree is only visible through
# tmux, and phase 1 does not read it, so `ghost` is absent until a full read.
check test "$(printf '%s\n' "$PROG" | grep -c '<article')" = 2
# every card names itself, so a patch finds it without a second selector
check test "$(printf '%s\n' "$PROG" | grep -c 'data-name=')" = 2
prog_card=$(printf '%s\n' "$PROG" | card_of test-999)
check test -n "$prog_card"
check contains "$prog_card" '<article class="card state-failed" data-name="test-999">'
# one cell per slow field on every card, and every cell is empty
for field in state idle phrase watcher branch model model_hours pr pr_mergeable; do
    check test "$(printf '%s' "$prog_card" | grep -cF "data-field=\"test-999:$field\"")" = 1
done
check test "$(printf '%s' "$prog_card" |
    grep -oE 'data-field="test-999:[a-z_]+"></' | wc -l)" = 9
# The merge state is a tag beside the PR cell, not a row of its own: the
# patch fills the cell next to the URL link.js writes (#428).
check contains "$prog_card" \
    '<dd><span data-field="test-999:pr"></span> <span class="tag" data-field="test-999:pr_mergeable"></span></dd>'
# the phase-1 values are written as on the full page, and escaped there too
check contains "$prog_card" '<dt>worktree</dt><dd>yes</dd>'
check contains "$prog_card" '<dt>result</dt><dd>blocked</dd>'
check contains "$prog_card" '<dt>tests</dt><dd>ok &lt;b&gt;&amp;&quot;quoted&quot;'
check test "$(printf '%s' "$prog_card" | grep -c '<b>')" = 0
# a slow value is not written, only its cell: the model row and the idle row
# are there for the patch, with nothing in them
live_prog=$(printf '%s\n' "$PROG" | card_of test-two)
check test -n "$live_prog"
check test "$(printf '%s' "$live_prog" | grep -c 'DeepSeek')" = 0
check contains "$live_prog" '<dd><span data-field="test-two:model"></span>'
check test "$(printf '%s' "$PROG" | grep -c 'https://example.test/pr/18')" = 0
# the same fixture without the flag has the values and no cell attributes
"$TOOL" --root "$REPO" gui --snapshot "$TMP/full.html" --no-gh >/dev/null
FULL=$(cat "$TMP/full.html")
full_card=$(printf '%s\n' "$FULL" | card_of test-two)
check contains "$full_card" 'DeepSeek V4.1 Flash <span class="tag">2x</span>'
check contains "$full_card" '<dt>idle</dt><dd>'
check test "$(printf '%s' "$FULL" | grep -c 'data-name\|data-field')" = 0
# the phased page is still a script-free page with the strict meta CSP: it is
# a topology for a patcher the server serves, not a page that runs one
check test "$(printf '%s' "$PROG" | grep -c '<script')" = 0
check test "$(printf '%s' "$PROG" | grep -c 'script-src')" = 0
check contains "$PROG" "default-src 'none'; style-src 'unsafe-inline'; img-src data:; connect-src 'self'"

# ---- a conflicting PR on the card (#428) ----
# #406 reads GitHub's merge state in the `gh pr list` the row already pays
# for, but the card had no cell for it: a PR GitHub cannot build looked like
# one still waiting on checks that will never be created. The tag says so
# beside the PR, and an UNKNOWN merge state (GitHub still computing) is not a
# conflict and leaves the row as it was.
printf 'test/two\t18\thttps://example.test/pr/18\tOPEN\tfeat: live work\tCONFLICTING\tDIRTY\ntest/999\t19\thttps://example.test/pr/19\tOPEN\tfeat: done work\tUNKNOWN\tUNKNOWN\n' \
    >"$FAKE_GH_PR_LIST"
"$TOOL" --root "$REPO" gui --snapshot "$TMP/conflict.html" >/dev/null
CONFLICT=$(cat "$TMP/conflict.html")
conflict_card=$(printf '%s\n' "$CONFLICT" | card_of test-two)
check test -n "$conflict_card"
check contains "$conflict_card" \
    'https://example.test/pr/18</a> <span class="tag">conflicting</span>'
unknown_card=$(printf '%s\n' "$CONFLICT" | card_of test-999)
check test -n "$unknown_card"
check contains "$unknown_card" '<a href="https://example.test/pr/19">'
check test -z "$(printf '%s' "$unknown_card" | grep 'conflicting' || true)"
# `--no-gh` reads no merge state, so it writes no tag either: the card names
# only what was read, as `status` does.
: >"$FAKE_GH_PR_LIST"
"$TOOL" --root "$REPO" gui --snapshot "$TMP/no-gh.html" --no-gh >/dev/null
check test "$(grep -c 'conflicting' "$TMP/no-gh.html" || true)" = 0
# an empty root renders the same sentence from a done-only stream
"$TOOL" --root "$TMP/empty-gui" gui --snapshot "$TMP/empty-prog.html" \
    --no-gh --progressive >/dev/null
check contains "$(cat "$TMP/empty-prog.html")" 'no sessions'
# arbitrary branch text is escaped in both modes: the progressive card has
# only the empty cell, the full card has the text and no markup
check test "$(git -C "$WT" checkout -q -b '<b>x</b>' && echo ok)" = ok
"$TOOL" --root "$REPO" gui --snapshot "$TMP/esc.html" --no-gh >/dev/null
check contains "$(cat "$TMP/esc.html")" '&lt;b&gt;x&lt;/b&gt;'
check test "$(grep -c '<b>x</b>' "$TMP/esc.html" || true)" = 0
git -C "$WT" checkout -q test/999
# the flag is a snapshot flag: the served page keeps its own routes and
# headers, so it is refused there instead of quietly changing them
if "$TOOL" --root "$REPO" gui --serve --progressive --port 0 \
    >"$TMP/prog.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" = 1
check contains "$(cat "$TMP/prog.out")" 'gui: --progressive belongs to --snapshot'
# the other order is the same slip from the writer's side, so the FILE is
# named rather than swallowed: without a value, and with a flag where the
# path belongs (#470)
if "$TOOL" --root "$REPO" gui --snapshot >"$TMP/nofile.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" = 1
check contains "$(cat "$TMP/nofile.out")" 'gui: --snapshot needs a FILE'
if "$TOOL" --root "$REPO" gui --snapshot --progressive >"$TMP/swallow.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" = 1
check contains "$(cat "$TMP/swallow.out")" 'gui: --snapshot needs a FILE, not --progressive'
check test "$(grep -c 'unrecognized option' "$TMP/swallow.out" || true)" = 0

# ---- the done check on the card (#310) ----
# A done that names the branch point it left main is not the green a reviewer
# trusts without reading the diff: the card is amber with a dashed edge and
# the verdict on its result row, while a commit the branch made stays green.
base_sha=$(git -C "$WT" merge-base HEAD main || true)
printf 'state=done\npr=none\ncommit=%s\n' "${base_sha:0:7}" >"$WT/.agent-result"
"$TOOL" --root "$REPO" gui --snapshot "$TMP/check.html" --no-gh >/dev/null
SNAP_CHECK=$(cat "$TMP/check.html")
check contains "$SNAP_CHECK" 'card state-unverified'
check contains "$SNAP_CHECK" '<dt>result</dt><dd>done <span class="tag">commit-is-base</span></dd>'
# no card carries the other class; the inlined CSS names both selectors, so
# this counts the card attribute rather than the word
check test "$(printf '%s\n' "$SNAP_CHECK" | grep -c 'class="card state-done"' || true)" = 0
printf 'own work\n' >"$WT/own.txt"
git -C "$WT" add own.txt
git -C "$WT" commit -qm 'test: own work'
own_sha=$(git -C "$WT" rev-parse --short HEAD)
printf 'state=done\npr=none\ncommit=%s\n' "$own_sha" >"$WT/.agent-result"
"$TOOL" --root "$REPO" gui --snapshot "$TMP/check.html" --no-gh >/dev/null
SNAP_CHECK=$(cat "$TMP/check.html")
check contains "$SNAP_CHECK" 'class="card state-done"'
check test "$(printf '%s\n' "$SNAP_CHECK" | grep -c 'class="card state-unverified"' || true)" = 0

rm -f "$WT/.agent-result"
fake_clear
# The later areas count worktrees and sessions; leave only test-999 behind.
git -C "$REPO" worktree remove --force "$REPO/.worktrees/test-two" \
    >/dev/null 2>&1 || true
