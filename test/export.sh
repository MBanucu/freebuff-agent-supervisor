# Area: export — reading a session's conversation from the local chat store.
# The store is a fixture under $FREEBUFF_CONFIG_DIR, so no Freebuff, account
# slot, network or phone is involved; python3 is the renderer, as in the
# command itself.

EXPORT_WT="$REPO/.worktrees/exp-1"
mkdir -p "$EXPORT_WT"
EXPORT_CHATS="$FREEBUFF_CONFIG_DIR/projects/exp-1/chats"
EXPORT_OLD="$EXPORT_CHATS/2026-11-01T10-00-00.000Z"
EXPORT_NEW="$EXPORT_CHATS/2026-11-02T10-00-00.000Z"
mkdir -p "$EXPORT_OLD" "$EXPORT_NEW"

# Fifty tool-output lines, so the default 40 and a smaller --tool-output-lines
# both truncate and the count in the marker is checkable.
export_tool_lines=''
for i in $(seq 1 50); do
    export_tool_lines+="line $i\\n"
done

cat >"$EXPORT_OLD/chat-messages.json" <<JSON
[
  {"id": "u1", "variant": "user", "content": "Please inspect the store.", "timestamp": "10:00 AM"},
  {"id": "a1", "variant": "ai", "content": "", "timestamp": "10:01 AM", "blocks": [
    {"type": "text", "content": "Reading the file.", "textType": "text"},
    {"type": "tool", "toolCallId": "T1", "toolName": "read_files",
     "input": {"paths": [".task.md"]}, "output": "$export_tool_lines"},
    {"type": "mystery", "payload": "do not drop me"},
    {"type": "ask-user", "questions": [{"question": "Which one?"}]}
  ]},
  {"id": "x1", "variant": "future-variant", "content": "kept whole", "timestamp": "10:02 AM"}
]
JSON
printf '{"messageCount": 3, "messagesMtimeMs": 1000}\n' >"$EXPORT_OLD/chat-meta.json"
cat >"$EXPORT_NEW/chat-messages.json" <<'JSON'
[
  {"id": "u2", "variant": "user", "content": "Newest turn.", "timestamp": "11:00 AM"}
]
JSON
printf '{"messageCount": 1, "messagesMtimeMs": 2000}\n' >"$EXPORT_NEW/chat-meta.json"

export_run() {
    OUT=$(bash "$TOOL" --root "$REPO" export "$@" 2>"$TMP/export.err") && RC=0 || RC=$?
    ERR=$(cat "$TMP/export.err")
}

lacks() {
    ! contains "$1" "$2"
}

# The default is the newest chat, by messagesMtimeMs rather than name.
export_run exp-1
check test "$RC" -eq 0
check contains "$OUT" 'Conversation 2026-11-02T10-00-00.000Z'
check contains "$OUT" 'Newest turn.'
check lacks "$OUT" 'Please inspect the store.'

export_run exp-1 --latest
check test "$RC" -eq 0
check contains "$OUT" 'Newest turn.'

# --chat selects the named directory even though it is older.
export_run exp-1 --chat 2026-11-01T10-00-00.000Z
check test "$RC" -eq 0
check contains "$OUT" 'Please inspect the store.'
check lacks "$OUT" 'Newest turn.'

# --all writes both chats into one document and says how many.
export_run exp-1 --all
check test "$RC" -eq 0
check contains "$OUT" 'Please inspect the store.'
check contains "$OUT" 'Newest turn.'
check contains "$ERR" 'chats=2'

# An unknown block is fenced JSON rather than dropped, and the unknown message
# variant is kept whole.
check contains "$OUT" '"type": "mystery"'
check contains "$OUT" '"payload": "do not drop me"'
check contains "$OUT" '"type": "ask-user"'
check contains "$OUT" 'future-variant'

# Tool calls are fenced and their output is truncated to the default 40 lines.
check contains "$OUT" '**tool `read_files`**'
check contains "$OUT" '```json'
check contains "$OUT" '10 more lines'

export_run exp-1 --chat 2026-11-01T10-00-00.000Z --tool-output-lines 5
check test "$RC" -eq 0
check contains "$OUT" '45 more lines'

# json is the normalised array, with the unknown block preserved as JSON.
export_run exp-1 --chat 2026-11-01T10-00-00.000Z --format json
check test "$RC" -eq 0
check json_ok "$OUT"
check contains "$OUT" '"role": "user"'
check contains "$OUT" '"type": "tool"'
check contains "$OUT" '"type": "json"'
check contains "$OUT" '"variant": "future-variant"'

# --all json wraps each chat, so two transcripts never run into one array.
export_run exp-1 --all --format json
check test "$RC" -eq 0
check json_ok "$OUT"
check contains "$OUT" '"chat": "2026-11-01T10-00-00.000Z"'
check contains "$OUT" '"chat": "2026-11-02T10-00-00.000Z"'

# txt keeps the turns and tool calls without markdown fences.
export_run exp-1 --chat 2026-11-01T10-00-00.000Z --format txt
check test "$RC" -eq 0
check contains "$OUT" '[10:00 AM] user'
check contains "$OUT" 'tool: read_files'
check lacks "$OUT" '```'

# --out writes the document there, mode 0600, and the summary goes to stdout.
EXPORT_FILE="$TMP/export.md"
export_run exp-1 --chat 2026-11-01T10-00-00.000Z --out "$EXPORT_FILE"
check test "$RC" -eq 0
check contains "$OUT" "path=$EXPORT_FILE"
check contains "$OUT" 'messages=3'
check contains "$OUT" 'bytes='
check test "$(ls -ld -- "$EXPORT_FILE" | cut -c1-10)" = '-rw-------'
check contains "$(cat "$EXPORT_FILE")" 'Please inspect the store.'

# --raw copies the vendor's file byte for byte and needs no renderer.
EXPORT_RAW="$TMP/export-raw.json"
export_run exp-1 --raw --out "$EXPORT_RAW"
check test "$RC" -eq 0
check test "$(cmp -s "$EXPORT_RAW" "$EXPORT_NEW/chat-messages.json" && echo same)" = same
check contains "$OUT" 'messages=1'

export_run exp-1 --raw
check test "$RC" -eq 0
check test "$OUT" = "$(cat "$EXPORT_NEW/chat-messages.json")"
check contains "$ERR" 'bytes='

# A half-written chat-messages.json is state=partial, and no target file is
# created: the exporter never emits half a document.
EXPORT_BROKEN="$EXPORT_CHATS/broken"
mkdir -p "$EXPORT_BROKEN"
printf '{"broken": ' >"$EXPORT_BROKEN/chat-messages.json"
EXPORT_PARTIAL="$TMP/partial.md"
export_run exp-1 --chat broken --out "$EXPORT_PARTIAL"
check test "$RC" -eq 6
check contains "$ERR" 'state=partial'
check lacks "$ERR" 'Traceback'
check test ! -e "$EXPORT_PARTIAL"

# The three missing pieces are distinct outcomes that name the path.
mkdir -p "$REPO/.worktrees/exp-empty" "$FREEBUFF_CONFIG_DIR/projects/exp-empty/chats"
export_run exp-empty
check test "$RC" -eq 3
check contains "$ERR" 'chats'

export_run not-a-session
check test "$RC" -eq 4
check contains "$ERR" '.worktrees/not-a-session'

if OUT=$(FREEBUFF_CONFIG_DIR="$TMP/no-store" bash "$TOOL" --root "$REPO" export exp-1 2>"$TMP/export.err"); then
    RC=0
else
    RC=$?
fi
ERR=$(cat "$TMP/export.err")
check test "$RC" -eq 5
check contains "$ERR" 'no chat store'

mkdir -p "$REPO/.worktrees/exp-layout"
export_run exp-layout
check test "$RC" -eq 5
check contains "$ERR" 'no chat layout'

export_run exp-1 --chat missing
check test "$RC" -eq 3

# Bad combinations and values are refused before anything is read.
export_run exp-1 --format yaml
check test "$RC" -eq 1
check contains "$ERR" '--format must be md, json or txt'

export_run exp-1 --raw --all
check test "$RC" -eq 1
check contains "$ERR" '--raw cannot be combined with --all'

export_run exp-1 --chat 2026-11-01T10-00-00.000Z --latest
check test "$RC" -eq 1
check contains "$ERR" '--chat cannot be combined with --latest'

export_run
check test "$RC" -eq 1
check contains "$ERR" 'NAME is required'
