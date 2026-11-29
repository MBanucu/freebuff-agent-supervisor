#!/usr/bin/env bash
# Area: the cast index and replay (#181) — `recordings` rows, sorting and the
# stale cutoff; `replay`'s seek to a supervisor event, its clipping, stripped
# text, skew and the no-player fallback.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

_replay_path_before=$PATH
fake_clock 1700000000000000000 1000000000
PATH="$FAKE_CLOCK_BIN:$TMP/bin:$PATH"
export PATH
unset FREEBUFF_ASCIINEMA
rm -f "$TMP/bin/asciinema"

cf_iso() {
    # cf_iso EPOCH -> the UTC stamp .supervisor.log writes
    "$REAL_DATE" -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ'
}

finish_sidecar() {
    # finish_sidecar WORKTREE DURATION -> the rest of .supervisor-record, the
    # same two values status reads back.
    local wt=$1 duration=$2 bytes
    bytes=$(wc -c <"$wt/session.cast" | tr -d ' ')
    printf 'duration=%s\nbytes=%s\n' "$duration" "$bytes" \
        >>"$wt/.supervisor-record"
}

replay_fixture() {
    # replay_fixture NAME ISSUE START -> a worktree, its gh record and a cast
    # header with the given epoch. Prints the cast path.
    local name=$1 issue=$2 start=$3
    local wt="$REPO/.worktrees/$name"
    git -C "$REPO" worktree add -q -b "test/$name" "$wt" main
    printf 'artifact\n' >"$wt/README.md"
    printf 'issue=%s\nslug=owner/repo\nbranch=test/%s\nsession=fb-%s\n' \
        "$issue" "$name" "$name" >"$wt/.supervisor-gh"
    printf '{"version": 2, "width": 180, "height": 55, "timestamp": %s, "env": {}}\n' \
        "$start" >"$wt/session.cast"
    printf 'mode=builtin\nfile=session.cast\nstarted_at=%s\nstarted_ns=%s\n' \
        "$start" "$((start * 1000000000))" >"$wt/.supervisor-record"
    printf '%s' "$wt/session.cast"
}

# ---- the index: three casts, one of them empty ---- #

WT_MAIN="$REPO/.worktrees/test-replay"
CAST_MAIN=$(replay_fixture test-replay 2101 1700000000)
# ANSI, a carriage-return spinner and three timed lines.
printf 'first \033[1;31mred\033[0m\nspin 1\rspin 2\rdone\nthird\n' |
    bash "$TOOL" --root "$REPO" record-writer --file "$CAST_MAIN" \
        --start-ns 1700000000000000000 --max-bytes 1000000 --worktree "$WT_MAIN"
MAIN_BYTES=$(wc -c <"$CAST_MAIN" | tr -d ' ')
finish_sidecar "$WT_MAIN" 2
{
    printf '%s record=started mode=builtin file=session.cast session=fb-test-replay\n' \
        "$(cf_iso 1700000000)"
    printf '%s ready=yes elapsed=1.0s session=fb-test-replay\n' \
        "$(cf_iso 1700000001)"
    printf '%s sent=yes proof=turn session=fb-test-replay\n' \
        "$(cf_iso 1700000002)"
    printf '=== %s stop name=test-replay reason=done session=fb-test-replay ===\n' \
        "$(cf_iso 1700000002)"
} >"$WT_MAIN/.supervisor.log"

WT_EMPTY="$REPO/.worktrees/test-replay-new"
replay_fixture test-replay-new 2202 1701200000 >/dev/null
finish_sidecar "$WT_EMPTY" 0

WT_SKEW="$REPO/.worktrees/test-replay-skew"
CAST_SKEW=$(replay_fixture test-replay-skew 2303 1700000000)
# This cast's clock is two minutes ahead of its header, which is what the
# index must name rather than silently seek to the wrong place.
fake_clock 1700000122000000000 1000000000
printf 'skewed\n' |
    bash "$TOOL" --root "$REPO" record-writer --file "$CAST_SKEW" \
        --start-ns 1700000000000000000 --max-bytes 1000000 --worktree "$WT_SKEW"
finish_sidecar "$WT_SKEW" 122
{
    printf '%s record=started mode=builtin file=session.cast session=fb-test-replay-skew\n' \
        "$(cf_iso 1700000120)"
    printf '%s sent=yes proof=turn session=fb-test-replay-skew\n' \
        "$(cf_iso 1700000122)"
} >"$WT_SKEW/.supervisor.log"

out=$(bash "$TOOL" --root "$REPO" recordings)
check contains "$out" \
    'name=test-replay branch=test/test-replay issue=2101 start=2023-11-14T22:13:20Z duration=2 bytes='
check contains "$out" 'events=3 result=-'
check contains "$out" 'name=test-replay-new branch=test/test-replay-new issue=2202'
check contains "$out" 'events=0 result=-'
# Newest first, read among this area's own casts: every area shares lib.sh's
# temp repo, so a cast an earlier area left is listed too and an unfiltered
# first line only holds when this file runs alone.
check test "$(printf '%s\n' "$out" |
    sed -n 's/^name=\(test-replay[^ ]*\).*/\1/p' | head -n 1)" = test-replay-new

out=$(bash "$TOOL" --root "$REPO" recordings --json)
check json_ok "$out"
check contains "$out" '"name": "test-replay-new"'
check contains "$out" '"issue": 2202'
check contains "$out" '"events": 3'
check contains "$out" '"cast": "session.cast"'
check contains "$out" "\"bytes\": $MAIN_BYTES"
check test "$(printf '%s\n' "$out" |
    sed -n 's/^    "name": "\(test-replay[^"]*\)",$/\1/p' | head -n 1)" = test-replay-new
# status reads the same sidecar, so its three cast fields are the index's.
st=$(bash "$TOOL" --root "$REPO" status test-replay --no-gh --json)
check json_ok "$st"
check contains "$st" '"record": "session.cast"'
check contains "$st" '"duration": 2'
check contains "$st" "\"bytes\": $MAIN_BYTES"

# The clock is now fifteen days after the first cast and just over a day after
# the empty one, so only the first is stale at the default cutoff.
fake_clock 1701296000000000000 1000000000
out=$(bash "$TOOL" --root "$REPO" recordings --stale)
check contains "$out" 'name=test-replay branch=test/test-replay'
check test -z "$(grep -F 'name=test-replay-new' <<<"$out" || true)"
out=$(bash "$TOOL" --root "$REPO" recordings --stale --json)
check json_ok "$out"
check contains "$out" '"name": "test-replay"'
check test -z "$(grep -F 'test-replay-new' <<<"$out" || true)"
out=$(bash "$TOOL" --root "$REPO" recordings --stale --older-than 20)
# Nothing of this area's survives the 20-day cutoff. The output may still name
# another area's cast, so the check is about this area's names, not the line.
check test -z "$(grep -F 'test-replay' <<<"$out" || true)"
if bash "$TOOL" --root "$REPO" recordings --older-than 0 >/dev/null 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -ne 0

# ---- replay: seek, clip and strip ---- #

if bash "$TOOL" --root "$REPO" replay test-replay --at sent=yes --text \
    >"$TMP/replay-sent.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
out=$(cat "$TMP/replay-sent.out")
check contains "$out" 'at=2.000 event='
check contains "$out" 'sent=yes'
check contains "$out" 'third'
check test -z "$(grep -F 'first red' <<<"$out" || true)"
check test "$(grep -cx 'third' <<<"$out" || true)" -eq 1
check test -z "$(grep -F 'spin' <<<"$out" || true)"
check test -z "$(grep -F $'\033' "$TMP/replay-sent.out" || true)"

out=$(bash "$TOOL" --root "$REPO" replay test-replay --at ready=yes --text 2>&1)
check contains "$out" 'at=1.000 event='
check contains "$out" 'done'
check contains "$out" 'third'
check test -z "$(grep -F 'first red' <<<"$out" || true)"

# A stop header names two tokens, not one, and the seek still finds it.
out=$(bash "$TOOL" --root "$REPO" replay test-replay \
    --at 'stop reason=done' --text 2>&1)
check contains "$out" 'at=2.000 event='
check contains "$out" 'third'

if bash "$TOOL" --root "$REPO" replay test-replay --at released=yes --text \
    >"$TMP/replay-missing.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 3
check contains "$(cat "$TMP/replay-missing.out")" \
    'replay: no released=yes in this recording'

out=$(bash "$TOOL" --root "$REPO" replay test-replay --from 1 --to 2 --text 2>&1)
check contains "$out" 'done'
check contains "$out" 'third'
check test -z "$(grep -F 'first red' <<<"$out" || true)"

out=$(bash "$TOOL" --root "$REPO" replay test-replay --at sent=yes --json)
check json_ok "$out"
check contains "$out" '"name": "test-replay"'
check contains "$out" '"at": 2.000'
check contains "$out" '"duration": 2'
check contains "$out" '"cast": "session.cast"'
check contains "$out" '"lines": 3'
out=$(bash "$TOOL" --root "$REPO" replay test-replay --json)
check contains "$out" '"at": null'
check contains "$out" '"event": null'

out=$(bash "$TOOL" --root "$REPO" replay test-replay-skew --at sent=yes --text 2>&1)
check contains "$out" 'skew=120s'
check contains "$out" 'at=122.000'
check contains "$out" 'skewed'

# ---- a player gets a clipped cast; no player still replays ---- #

cat >"$TMP/bin/asciinema" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$*" >"$TMP/asciinema-args"
for arg in "\$@"; do last=\$arg; done
cat "\$last" >"$TMP/asciinema-cast" 2>/dev/null || true
exit 0
FAKE
chmod +x "$TMP/bin/asciinema"
out=$(bash "$TOOL" --root "$REPO" replay test-replay --at sent=yes --speed 2 \
    --unredacted 2>&1)
check test "$?" -eq 0
check contains "$out" 'at=2.000 event='
check contains "$(cat "$TMP/asciinema-args")" 'play --speed 2'
check contains "$(cat "$TMP/asciinema-cast")" '"third'
check test -z "$(grep -F 'first red' "$TMP/asciinema-cast" || true)"
rm -f "$TMP/bin/asciinema"

export FREEBUFF_ASCIINEMA=/nonexistent/asciinema
out=$(bash "$TOOL" --root "$REPO" replay test-replay --at sent=yes \
    --unredacted 2>&1)
check test "$?" -eq 0
check contains "$out" 'replay: asciinema not found on PATH; using --text'
check contains "$out" 'third'
check test -z "$(grep -F $'\033' <<<"$out" || true)"
unset FREEBUFF_ASCIINEMA

if bash "$TOOL" --root "$REPO" replay test-replay-new --text \
    >"$TMP/replay-empty.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/replay-empty.out")" \
    'replay=redacted name=test-replay-new file=session.cast'
check test -z "$(grep -v '^replay=' "$TMP/replay-empty.out" || true)"
out=$(bash "$TOOL" --root "$REPO" replay test-replay-new --json)
check json_ok "$out"
check contains "$out" '"lines": 0'
check contains "$out" '"duration": 0'

if command -v gzip >/dev/null 2>&1; then
    gzip -n "$CAST_MAIN"
    out=$(bash "$TOOL" --root "$REPO" recordings --json)
    check contains "$out" '"cast": "session.cast.gz"'
    out=$(bash "$TOOL" --root "$REPO" replay test-replay --at sent=yes --text 2>&1)
    check contains "$out" 'third'
fi

PATH=$_replay_path_before
export PATH
unset FREEBUFF_ASCIINEMA
