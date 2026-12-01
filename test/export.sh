# Area: export — reading a session's conversation from the local chat store.
# The store is the committed 0.2.38 capture under testdata/chat (#38), copied
# into this run's FREEBUFF_CONFIG_DIR, so the bytes read are the vendor-shaped
# ones in git and no Freebuff, account slot, network, phone or real home
# directory is involved; python3 is the renderer, as in the command itself.

EXPORT_FIXTURE="$ROOT/testdata/chat/projects/exp-1"
EXPORT_WT="$REPO/.worktrees/exp-1"
mkdir -p "$EXPORT_WT" "$FREEBUFF_CONFIG_DIR/projects"
cp -R "$EXPORT_FIXTURE" "$FREEBUFF_CONFIG_DIR/projects/exp-1"
EXPORT_CHATS="$FREEBUFF_CONFIG_DIR/projects/exp-1/chats"
EXPORT_OLD="$EXPORT_CHATS/2026-11-01T10-00-00.000Z"
EXPORT_NEW="$EXPORT_CHATS/2026-11-02T10-00-00.000Z"

export_run() {
    OUT=$("$TOOL" --root "$REPO" export "$@" 2>"$TMP/export.err") && RC=0 || RC=$?
    ERR=$(cat "$TMP/export.err")
}

lacks() {
    ! contains "$1" "$2"
}

# The store the checks read is the fixture, byte for byte: the layout is a
# vendor capture, not a second copy maintained beside it.
check test -f "$ROOT/testdata/chat/projects/exp-1/chats/2026-11-01T10-00-00.000Z/chat-messages.json"
check test "$(cmp -s "$EXPORT_OLD/chat-messages.json" \
    "$ROOT/testdata/chat/projects/exp-1/chats/2026-11-01T10-00-00.000Z/chat-messages.json" &&
    echo same)" = same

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

# A mode divider is its own rendered line, not a dropped block.
check contains "$OUT" '*mode: agent*'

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
# The broken chat is removed again: the doctor checks below probe the store the
# fixture describes, and a leftover unparseable chat would read as layout=changed
# (#38).
rm -rf "$EXPORT_BROKEN"

# The three missing pieces are distinct outcomes that name the path.
mkdir -p "$REPO/.worktrees/exp-empty" "$FREEBUFF_CONFIG_DIR/projects/exp-empty/chats"
export_run exp-empty
check test "$RC" -eq 3
check contains "$ERR" 'chats'

export_run not-a-session
check test "$RC" -eq 4
check contains "$ERR" '.worktrees/not-a-session'

if OUT=$(FREEBUFF_CONFIG_DIR="$TMP/no-store" "$TOOL" --root "$REPO" export exp-1 2>"$TMP/export.err"); then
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

# ---- export --scrollback: what tmux still holds, honestly labelled (#37) ---- #
# A session that ended before any record existed, or a Freebuff build whose
# store layout differs, leaves only its pane. The fake tmux serves this frame,
# which is what capture-pane would hand back: SGR escapes, a spinner that
# redrew through carriage returns, a frame the TUI drew three times, and a
# prompt line.
export_esc=$(printf '\033')
{
    printf '%s[1;31mfirst line%s[0m\n' "$export_esc" "$export_esc"
    printf 'spinner |\rspinner /\rspinner done\n'
    printf 'a repeated frame\na repeated frame\na repeated frame\n'
    printf '%s[2Kprompt >%s[0m\n' "$export_esc" "$export_esc"
} >"$TMP/scroll.pane"
fake_session exp-1 "$(cat "$TMP/scroll.pane")"

export_scroll() {
    rm -f "$FAKE_DIR/capture_s"
    export_run "$@"
}

# The header names the source and the limitation, ANSI is gone, the spinner
# settles on its last frame and a repeated frame prints once.
export_scroll exp-1 --scrollback --strip
check test "$RC" -eq 0
check contains "$OUT" 'pane scrollback'
check contains "$OUT" 'chat store was not used'
check contains "$OUT" 'history-limit'
check test -z "$(grep -F "$export_esc" <<<"$OUT" || true)"
check test -z "$(grep -F '[1;31m' <<<"$OUT" || true)"
check contains "$OUT" 'first line'
check contains "$OUT" 'spinner done'
check test -z "$(grep -F 'spinner |' <<<"$OUT" || true)"
# A whole-line match: the header's own sentence also says "a repeated frame".
check test "$(grep -cxF 'a repeated frame' <<<"$OUT" || true)" -eq 1
check contains "$OUT" 'prompt >'
check contains "$ERR" 'pane=fb-exp-1 name=exp-1 strip=yes history_limit=2000'

# Without --strip every redraw frame keeps its own line: the artifacts are
# visible rather than collapsed into what the user read.
export_scroll exp-1 --scrollback
check test "$RC" -eq 0
check contains "$OUT" 'spinner |'
check test "$(grep -cxF 'a repeated frame' <<<"$OUT" || true)" -eq 3
check contains "$ERR" 'strip=no'

# The default capture is the whole history, and --lines asks tmux for that
# many lines instead.
export_scroll exp-1 --scrollback --strip
check test "$(head -n 1 "$FAKE_DIR/capture_s")" = '-'
export_scroll exp-1 --scrollback --strip --lines 5
check test "$RC" -eq 0
check test "$(head -n 1 "$FAKE_DIR/capture_s")" = '-5'
check test -z "$(grep -F 'more than history-limit' <<<"$ERR" || true)"

# More lines than the pane can hold is a warning and the way to raise it, not
# a silently short transcript; the limit is read from tmux, not assumed.
export_scroll exp-1 --scrollback --strip --lines 5000
check test "$RC" -eq 0
check contains "$ERR" '--lines 5000 is more than history-limit 2000'
check contains "$ERR" 'transcript is 3000 lines short'
check contains "$ERR" 'tmux set-option -g history-limit 5000'
check contains "$ERR" 'truncated=3000'
printf '300\n' >"$FAKE_DIR/history_limit"
export_scroll exp-1 --scrollback --strip --lines 400
check contains "$ERR" '--lines 400 is more than history-limit 300'
check contains "$ERR" 'tmux set-option -g history-limit 400'
rm -f "$FAKE_DIR/history_limit"

# json and txt carry the same header, and json says structurally where the
# transcript came from.
export_scroll exp-1 --scrollback --strip --format json
check test "$RC" -eq 0
check json_ok "$OUT"
check contains "$OUT" '"source": "scrollback"'
check contains "$OUT" '"store": "unused"'
check contains "$OUT" 'history-limit'
check test -z "$(grep -F "$export_esc" <<<"$OUT" || true)"

export_scroll exp-1 --scrollback --strip --format txt
check test "$RC" -eq 0
check contains "$OUT" 'pane scrollback'
check contains "$OUT" 'history-limit'
check test -z "$(grep -F '```' <<<"$OUT" || true)"

# The store is never the source here: a machine with no vendor store at all
# still exports the pane.
if OUT=$(FREEBUFF_CONFIG_DIR="$TMP/no-store" "$TOOL" --root "$REPO" export \
    exp-1 --scrollback --strip 2>"$TMP/scroll-nostore.err"); then RC=0; else RC=$?; fi
check test "$RC" -eq 0
check contains "$OUT" 'pane scrollback'

# --out writes the transcript 0600, because a pane carries whatever the TUI
# drew.
export_scroll exp-1 --scrollback --strip --out "$TMP/scroll.md"
check test "$RC" -eq 0
check contains "$ERR" "path=$TMP/scroll.md"
check contains "$(cat "$TMP/scroll.md")" 'spinner done'
check test "$(stat -c %a "$TMP/scroll.md" 2>/dev/null ||
    stat -f %Lp "$TMP/scroll.md" 2>/dev/null)" = 600

# A stopped session has no pane: exit 3, a message that says so, and no file.
export_scroll exp-empty --scrollback --out "$TMP/scroll-none.md"
check test "$RC" -eq 3
check contains "$ERR" 'is not running'
check contains "$ERR" 'no pane to capture'
check test ! -e "$TMP/scroll-none.md"

# A name that is not a worktree is the same refusal as every other export.
export_scroll not-a-session --scrollback
check test "$RC" -eq 4
check contains "$ERR" '.worktrees/not-a-session'

# The selectors belong to the store path, and --lines needs its source.
export_scroll exp-1 --lines 5
check test "$RC" -eq 1
check contains "$ERR" '--lines needs --scrollback'

export_scroll exp-1 --scrollback --chat 2026-11-01T10-00-00.000Z
check test "$RC" -eq 1
check contains "$ERR" '--scrollback cannot be combined with'

export_scroll exp-1 --scrollback --raw
check test "$RC" -eq 1
check contains "$ERR" '--scrollback cannot be combined with'

export_scroll exp-1 --scrollback --lines 0
check test "$RC" -eq 1
check contains "$ERR" '--lines must be a positive number'

export_scroll exp-1 --scrollback --lines nope
check test "$RC" -eq 1
check contains "$ERR" '--lines must be a positive number'

fake_clear

# ---- export --doctor: the layout probe (#38) --------------------------------
# Three outcomes, three exit codes: 0 the store matches, 5 the store or the
# chat layout is missing, 7 the layout is there and does not match. The probe
# answers for a store whose worktree is gone, so it is the one export path that
# does not refuse a name, and it needs no python3.
doctor_run() {
    local store=$1
    shift
    if OUT=$(FREEBUFF_CONFIG_DIR="$store" "$TOOL" --root "$REPO" export "$@" \
        2>"$TMP/export.err"); then RC=0; else RC=$?; fi
    ERR=$(cat "$TMP/export.err")
}

doctor_run "$FREEBUFF_CONFIG_DIR" exp-1 --doctor
check test "$RC" -eq 0
check contains "$OUT" "config_root=$FREEBUFF_CONFIG_DIR"
check contains "$OUT" "project_dir=$FREEBUFF_CONFIG_DIR/projects/exp-1"
check contains "$OUT" 'worktree=yes'
check contains "$OUT" 'chats=2 ok=2'
check contains "$OUT" 'chat=2026-11-01T10-00-00.000Z messages=list meta=ok count=3'
check contains "$OUT" 'chat=2026-11-02T10-00-00.000Z messages=list meta=ok count=1'
check contains "$OUT" 'layout=ok expected=list-of-messages'
check lacks "$OUT" 'store=missing'

# Without NAME the probe stops at the store; a name picks the project.
doctor_run "$FREEBUFF_CONFIG_DIR" --doctor
check test "$RC" -eq 0
check contains "$OUT" 'store=ok projects='
check contains "$OUT" 'layout=unknown reason=no-name'

# A store that is not there is exit 5, and names the path it expected.
doctor_run "$TMP/no-doctor-store" --doctor
check test "$RC" -eq 5
check contains "$OUT" 'store=missing'
check contains "$OUT" 'expected=projects/<name>/chats/<timestamp>/chat-messages.json'

# A layout change is exit 7 with the expectation named: a messages file that
# is not a message array, a wrapped array the renderer still reads, and a
# chat-meta.json that is not the vendor's object.
DOCTOR="$TMP/doctor-store"
DOCTOR_CHATS="$DOCTOR/projects/exp-dr/chats"
mkdir -p "$DOCTOR_CHATS/2026-11-03T10-00-00.000Z" \
    "$DOCTOR_CHATS/2026-11-04T10-00-00.000Z" \
    "$DOCTOR_CHATS/2026-11-05T10-00-00.000Z" \
    "$REPO/.worktrees/exp-dr"
printf '{"conversation": []}\n' \
    >"$DOCTOR_CHATS/2026-11-03T10-00-00.000Z/chat-messages.json"
printf '{"messageCount": 0, "messagesSize": 20, "messagesMtimeMs": 1}\n' \
    >"$DOCTOR_CHATS/2026-11-03T10-00-00.000Z/chat-meta.json"
printf '{"messages": [{"id": "w1", "variant": "user", "content": "wrapped"}]}\n' \
    >"$DOCTOR_CHATS/2026-11-04T10-00-00.000Z/chat-messages.json"
printf '{"messageCount": 1, "messagesSize": 61, "messagesMtimeMs": 2}\n' \
    >"$DOCTOR_CHATS/2026-11-04T10-00-00.000Z/chat-meta.json"
printf '[{"id": "m1", "variant": "user", "content": "fine"}]\n' \
    >"$DOCTOR_CHATS/2026-11-05T10-00-00.000Z/chat-messages.json"
printf 'not a meta object\n' >"$DOCTOR_CHATS/2026-11-05T10-00-00.000Z/chat-meta.json"

doctor_run "$DOCTOR" exp-dr --doctor
check test "$RC" -eq 7
check contains "$OUT" 'chat=2026-11-03T10-00-00.000Z messages=invalid'
check contains "$OUT" 'chat=2026-11-04T10-00-00.000Z messages=wrapped meta=ok'
check contains "$OUT" 'chat=2026-11-05T10-00-00.000Z messages=list meta=bad'
check contains "$OUT" 'layout=changed expected=list-of-messages'

# A renamed transcript is the vendor upgrade this probe exists for: a chat
# directory with no chat-messages.json is a changed layout, not an empty chat.
rm -rf "$DOCTOR_CHATS"
mkdir -p "$DOCTOR_CHATS/2026-11-06T10-00-00.000Z"
printf '{"events": []}\n' >"$DOCTOR_CHATS/2026-11-06T10-00-00.000Z/log.jsonl"
doctor_run "$DOCTOR" exp-dr --doctor
check test "$RC" -eq 7
check contains "$OUT" 'chat=2026-11-06T10-00-00.000Z messages=missing'
check contains "$OUT" 'layout=changed'

# No chat directory at all is the missing-layout exit, not a layout change.
rm -rf "$DOCTOR_CHATS"
mkdir -p "$DOCTOR_CHATS"
doctor_run "$DOCTOR" exp-dr --doctor
check test "$RC" -eq 5
check contains "$OUT" 'chats=0 layout=missing'

# The probe reports a gone worktree instead of refusing the name.
doctor_run "$FREEBUFF_CONFIG_DIR" exp-gone --doctor
check test "$RC" -eq 5
check contains "$OUT" 'worktree=no'
check contains "$OUT" 'layout=missing'

# The probe is not a renderer: the chat selectors and the output flags are
# refused rather than silently ignored.
doctor_run "$FREEBUFF_CONFIG_DIR" exp-1 --doctor --all
check test "$RC" -eq 1
check contains "$ERR" '--doctor cannot be combined with'
