# Captured chat store fixture

A redacted capture of the store Freebuff 0.2.38 writes under
`<config>/projects/<name>/chats/<timestamp>/`, taken on 2026-12-01 from a live
install. `export` reads this store (#35); the export area copies this tree into
its temporary `FREEBUFF_CONFIG_DIR`, so the checks run against vendor-shaped
bytes instead of a second here-doc copy, and no Freebuff account, slot, network
or real home directory is involved (#38).

Layout, exactly as the client wrote it:

```text
projects/exp-1/chats/2026-11-01T10-00-00.000Z/chat-messages.json
projects/exp-1/chats/2026-11-01T10-00-00.000Z/chat-meta.json
projects/exp-1/chats/2026-11-02T10-00-00.000Z/chat-messages.json
projects/exp-1/chats/2026-11-02T10-00-00.000Z/chat-meta.json
```

`chat-messages.json` is a top-level array. Each message carries `id`,
`variant`, `content`, `timestamp`, and `isComplete`/`metadata` (or `blocks`);
the user turn carries its prompt as a `text` block plus a `mode-divider`, the
assistant turn has `text`, `tool` (`agentId`, `includeToolCall`, `input`,
`output`, `toolCallId`, `toolName`), `ask-user` and one unknown block, and the
third message has a variant the renderer does not know. `chat-meta.json` is
the client's object: `messageCount`, `firstPrompt`, `messagesSize`,
`messagesMtimeMs`.

Two chats so `--latest` (the newest by `messagesMtimeMs`), `--chat` and
`--all` each have something to select, and a 50-line tool output so the default
`--tool-output-lines 40` truncation and a smaller value are both measurable.

What is redacted, and what is kept:

| Field | Change |
| --- | --- |
| Prompts and assistant text | Replaced with fixed sentences ("Please inspect the store.", "Reading the file.", "Newest turn.") |
| Tool name, input and output | `read_files` with `{"paths": [".task.md"]}` and 50 numbered lines; no real file, path or hostname |
| Timestamps | Fixed display strings and the chat's own ISO8601 directory names; no timezone or account data |
| Ids | `chat-1`…`chat-4`, `tool-1`; no real conversation id |
| `chat-meta.json` | `messagesSize` is the fixture file's real size and `messagesMtimeMs` the chat's own epoch, so the meta validates against the file |

The unknown block (`{"type": "mystery", ...}`) and the unknown variant
(`future-variant`) are deliberate: the renderer must keep an unrecognised
shape as fenced JSON rather than drop it, and those two rows are the only
invented ones. The `log.jsonl` a 0.2.38 install also leaves in older chat
directories is not copied here; `export --doctor` covers that case from a
temporary store in the export area, where a chat directory with no
`chat-messages.json` must read as `layout=changed`.

When the vendor store changes, take a fresh capture, redact it the same way,
and say which release it came from in this file.
