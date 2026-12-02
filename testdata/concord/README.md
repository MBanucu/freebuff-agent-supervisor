# Concord fixtures

Real captures, never invented states — the same rule `testdata/vendor/` keeps
for the vendor's panes.

## `events.jsonl`

The `.concord/events.jsonl` Concord wrote into a throwaway workspace
(`/tmp/cc-capture`, `concord setup --no-mcp --no-adapters --no-global`) on
2026-12-02, through `concord work start` and `concord work finish` for three
tasks: one `review_ready`, one `complete`, one `closed`. Unedited.

What the capture says, and why #70 was blocked until it existed:

| call | line Concord writes |
| --- | --- |
| `start_work` | `tool:"claim_work"`, `detail` null |
| `finish_work` (any outcome) | `tool:"handoff"`, `detail` = the outcome |
| `finish_work …, outcome=review_ready` | then `tool:"review_ready"`, `detail:"0 open question(s)"` |
| `finish_work …, outcome=complete\|closed` | then `tool:"close_task"`, `detail` = the version bump |

So a finished turn is **one** `handoff` line, carrying its outcome in `detail`;
the follow-up line is the same call, not a second turn. The issue that asked
for this read `finish_work` as the tool name in the log, but the log records
the action (`handoff`), which this capture is what corrected.

`concord export` accepts only `markdown` — `concord export json` is refused —
so `status --source concord` reads the `WORK_STATE.json` Concord writes beside
this file, and `notify` reads this one.
