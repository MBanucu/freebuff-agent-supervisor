#!/usr/bin/env bash
# Byte- and document-level parity between the artifact and go/fbgo (#354).
#
# This is not a suite and CI does not run it: the deviceless suite with
# FB_TOOL=go/fbgo is the real check (see .github/workflows/go.yml). This script
# is the reviewer's quick comparison — the two ported paths plus a few
# delegated commands, side by side, on a throwaway repository. It exits 0 when
# every comparison agrees.
#
#   ./go/build.sh && ./go/parity-smoke.sh
#
# Comparisons are exact bytes where the output is not JSON. For JSON the
# documents are parsed and compared, because two known differences are not
# fields: the key order of a preserved vendor block (python keeps the file's
# order, Go sorts map keys) and `age_seconds`, which two separate processes
# read one second apart.
set -euo pipefail

PROJ=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
BASH_TOOL=$PROJ/spawn-freebuff-agent
GO_TOOL=${FBGO:-$PROJ/go/fbgo}
[ -x "$GO_TOOL" ] || { printf 'parity-smoke: build it first: ./go/build.sh\n' >&2; exit 2; }
[ -x "$BASH_TOOL" ] || { printf 'parity-smoke: no artifact at %s\n' "$BASH_TOOL" >&2; exit 2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
REPO=$WORK/repo
export FREEBUFF_CONFIG_DIR=$WORK/config

mkdir -p "$REPO" "$FREEBUFF_CONFIG_DIR"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.invalid
git -C "$REPO" config user.name Test
git -C "$REPO" config commit.gpgsign false
printf 'hello\n' >"$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -qm init
git -C "$REPO" branch -M main
git -C "$REPO" remote add origin https://github.com/owner/repo.git
mkdir -p "$REPO/.worktrees/exp-1"

# ---- the chat store the export area builds, in miniature ----
CHATS=$FREEBUFF_CONFIG_DIR/projects/exp-1/chats
OLD=$CHATS/2026-11-01T10-00-00.000Z
NEW=$CHATS/2026-11-02T10-00-00.000Z
mkdir -p "$OLD" "$NEW"
tools=''
for i in $(seq 1 50); do tools+="line $i\\n"; done
cat >"$OLD/chat-messages.json" <<JSON
[
  {"id": "u1", "variant": "user", "content": "Please inspect the store.", "timestamp": "10:00 AM"},
  {"id": "a1", "variant": "ai", "content": "", "timestamp": "10:01 AM", "blocks": [
    {"type": "text", "content": "Reading the file.", "textType": "text"},
    {"type": "tool", "toolCallId": "T1", "toolName": "read_files",
     "input": {"paths": [".task.md"]}, "output": "$tools"},
    {"type": "mystery", "payload": "do not drop me"},
    {"type": "ask-user", "questions": [{"question": "Which one?"}]}
  ]},
  {"id": "x1", "variant": "future-variant", "content": "kept whole", "timestamp": "10:02 AM"}
]
JSON
printf '{"messageCount": 3, "messagesMtimeMs": 1000}\n' >"$OLD/chat-meta.json"
cat >"$NEW/chat-messages.json" <<'JSON'
[
  {"id": "u2", "variant": "user", "content": "Newest turn.", "timestamp": "11:00 AM",
   "blocks": [{"type": "mode-divider", "mode": "plan"}]}
]
JSON
printf '{"messageCount": 1, "messagesMtimeMs": 2000}\n' >"$NEW/chat-meta.json"

# ---- a cast, a sidecar and a launch record, as test/replay.sh makes them ----
WT=$REPO/.worktrees/test-replay
mkdir -p "$WT"
printf '{"version": 2, "width": 180, "height": 55, "timestamp": 1700000000}\n' >"$WT/session.cast"
printf '[0.000, "o", "first red\\r\\n"]\n[1.000, "o", "second\\r\\n"]\n[2.000, "o", "third\\r\\n"]\n' \
    >>"$WT/session.cast"
# A secret, so the redaction rules are compared and not just the shape.
printf '[3.000, "o", "Bearer abc.def-123 mail dev@example.com\\r\\n"]\n' >>"$WT/session.cast"
printf 'started_ns=1700000000000000000\nfile=session.cast\nduration=3\nbytes=%s\nstarted_at=1700000000\n' \
    "$(wc -c <"$WT/session.cast" | tr -d ' ')" >"$WT/.supervisor-record"
printf 'branch=test/test-replay\nissue=2101\n' >"$WT/.supervisor-gh"
printf 'state=done\ntests=suite\n' >"$WT/.agent-result"

# ---- the suite's fake clock, so --stale is compared under a fixed now ---- #
# The real date is resolved once, before the stub, so the stub cannot exec
# itself: the same trap test/lib.sh documents for its fake sleep.
REAL_DATE=$(command -v date)
mkdir -p "$WORK/clock"
cat >"$WORK/clock/date" <<FAKE
#!/usr/bin/env bash
case "\${1:-}" in
    '+%s') printf '%s\\n' 1701296000 ;;
    *) exec "$REAL_DATE" "\$@" ;;
esac
FAKE
chmod +x "$WORK/clock/date"

fail=0
json_equal() {
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys
sys.exit(0 if json.loads(sys.argv[1]) == json.loads(sys.argv[2]) else 1)' "$1" "$2"
        return
    fi
    [ "$1" = "$2" ]
}

# compare MODE LABEL -- ARGV...: run both, compare exit code, stderr and
# stdout. MODE is bytes or json; json drops the age the two runs read apart.
compare() {
    local mode=$1 label=$2
    shift 3
    local b rc_b g rc_g
    b=$("$BASH_TOOL" "$@" 2>"$WORK/b.err") && rc_b=0 || rc_b=$?
    g=$("$GO_TOOL" "$@" 2>"$WORK/g.err") && rc_g=0 || rc_g=$?
    local ok=1
    if [ "$mode" = json ]; then
        # The age is the seconds between two processes reading one clock, not
        # a field the port decides; it is dropped and the rest compared.
        b=$(sed '/"age_seconds":/d' <<<"$b")
        g=$(sed '/"age_seconds":/d' <<<"$g")
        json_equal "$b" "$g" || ok=0
    else
        [ "$b" = "$g" ] || ok=0
    fi
    [ "$rc_b" = "$rc_g" ] || ok=0
    cmp -s "$WORK/b.err" "$WORK/g.err" || ok=0
    if [ "$ok" = 1 ]; then
        printf 'parity ok   %s (rc=%s bytes=%s)\n' "$label" "$rc_b" "${#g}"
        return 0
    fi
    fail=1
    printf 'parity FAIL %s rc_bash=%s rc_go=%s\n' "$label" "$rc_b" "$rc_g"
    diff <(printf '%s' "$b") <(printf '%s' "$g") | head -20 || true
    diff "$WORK/b.err" "$WORK/g.err" | head -20 || true
}

compare bytes 'export default (delegated md)'   -- --root "$REPO" export exp-1
compare bytes 'export --format txt (delegated)' -- --root "$REPO" export exp-1 --chat 2026-11-01T10-00-00.000Z --format txt
compare json 'export --format json (go)'        -- --root "$REPO" export exp-1 --chat 2026-11-01T10-00-00.000Z --format json
compare json 'export --all --format json (go)'  -- --root "$REPO" export exp-1 --all --format json
compare bytes 'export unknown session (4)'      -- --root "$REPO" export nope --format json
compare bytes 'export bad format (1)'           -- --root "$REPO" export exp-1 --format yaml
compare bytes 'export raw+all (1)'              -- --root "$REPO" export exp-1 --raw --all
compare json 'recordings --json (go)'           -- --root "$REPO" recordings --json
compare bytes 'recordings (delegated)'          -- --root "$REPO" recordings
compare bytes 'recordings --stale (delegated)'  -- --root "$REPO" recordings --stale
compare bytes '--help (delegated)'              -- --help
compare bytes 'list (delegated)'                -- --root "$REPO" list
compare bytes 'status --json (delegated)'       -- --root "$REPO" status test-replay --json --no-gh

# The fake clock changes --stale's answer; both readers must follow it.
PATH=$WORK/clock:$PATH compare json 'recordings --stale --json (fake clock)' \
    -- --root "$REPO" recordings --stale --json

# A half-written chat is state=partial and exit 6, and writes no file.
mkdir -p "$CHATS/broken"
printf '{"broken": ' >"$CHATS/broken/chat-messages.json"
compare bytes 'export broken chat (6)' -- --root "$REPO" export exp-1 --chat broken --format json
rm -rf "$CHATS/broken"

# --out: the same document, the same summary and mode 0600.
mkdir -p "$WORK/bdir" "$WORK/gdir"
"$BASH_TOOL" --root "$REPO" export exp-1 --all --format json --out "$WORK/bdir/out.json" >"$WORK/b.out" || true
"$GO_TOOL" --root "$REPO" export exp-1 --all --format json --out "$WORK/gdir/out.json" >"$WORK/g.out" || true
if json_equal "$(cat "$WORK/bdir/out.json")" "$(cat "$WORK/gdir/out.json")" &&
    [ "$(sed "s|$WORK/bdir|DIR|g" "$WORK/b.out")" = "$(sed "s|$WORK/gdir|DIR|g" "$WORK/g.out")" ] &&
    [ "$(stat -c %a "$WORK/bdir/out.json")" = "$(stat -c %a "$WORK/gdir/out.json")" ]; then
    printf 'parity ok   export --all --out (document, summary, mode 0600)\n'
else
    fail=1
    printf 'parity FAIL export --all --out\n'
    diff "$WORK/bdir/out.json" "$WORK/gdir/out.json" | head -20 || true
    diff "$WORK/b.out" "$WORK/g.out" | head -20 || true
fi

# A gzipped cast (what stop leaves) is read the same way.
gzip -n "$WT/session.cast"
compare json 'recordings --json, gzip cast' -- --root "$REPO" recordings --json
rm -f "$WT/session.cast.gz"

# ---- a difference the port found, printed rather than judged ---- #
# bash's cast reader needs gzip on PATH and skips a row it cannot decompress;
# Go's compress/gzip needs nothing. The row count is the difference.
printf '{"version": 2, "timestamp": 1700000000}\n[0.000, "o", "x\\r\\n"]\n' >"$WT/session.cast"
gzip -n -c "$WT/session.cast" >"$WT/session.cast.gz"
mkdir -p "$WORK/nogzip"
for b in date stat sed awk cat wc basename dirname env git tmux; do
    p=$(command -v "$b" 2>/dev/null || true)
    [ -z "$p" ] || ln -sf "$p" "$WORK/nogzip/$b"
done
b=$(PATH=$WORK/nogzip "$BASH_TOOL" --root "$REPO" recordings --json 2>/dev/null |
    grep -c '"test-replay"' || true)
g=$(PATH=$WORK/nogzip "$GO_TOOL" --root "$REPO" recordings --json 2>/dev/null |
    grep -c '"test-replay"' || true)
printf 'difference  gzip off PATH: bash rows=%s go rows=%s (Go reads it, bash skips)\n' "$b" "$g"

exit "$fail"
