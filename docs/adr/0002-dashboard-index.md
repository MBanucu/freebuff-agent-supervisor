# 0002 — The dashboard's index: who reads the worktrees

- **Issue:** [#445](https://github.com/MBanucu/freebuff-agent-supervisor/issues/445)
- **Epic:** [#440](https://github.com/MBanucu/freebuff-agent-supervisor/issues/440)
- **Related:** [#449](https://github.com/MBanucu/freebuff-agent-supervisor/issues/449),
  [#444](https://github.com/MBanucu/freebuff-agent-supervisor/issues/444),
  [#351](https://github.com/MBanucu/freebuff-agent-supervisor/issues/351),
  [#409](https://github.com/MBanucu/freebuff-agent-supervisor/issues/409)
- **Decided:** 2026-12-01
- **Status:** accepted
- **Numbering:** [0001](../runtime.md) is the runtime and distribution decision
  (#355). It keeps its file name because six places link to it; this is the
  second record.

## The decision

**The index belongs to the process that serves the dashboard, and that process
reads the file-only fields itself instead of shelling the CLI per request.
Today that process is `gui/server.py`; at the last slice of #351 it is the Go
binary. Bash stays the owner of every field that is a subprocess read (git,
tmux, `gh`) and of nothing else on the dashboard. Node/TS is rejected.**

The index is the rows the progressive page paints before any slow read: who
exists, what their `.agent-result` says, which slot and task they carry and how
old the hour reading is. It is cached, keyed by `(mtime, size)` of the files it
read, and it is the same cache the SSE feed (#444) mutates.

Three numbers decide it, all from [below](#the-measurements):

- A cold file-only read through bash costs **9.9 s** at 222 worktrees; the same
  files read natively (389 opens, 450 KB) cost **1.5 s**. The 6–8 s difference is
  the shell, not the I/O, and no cache removes it from a cold read.
- A **stat-only** pass over every worktree — the cache's own key — costs
  **1.0 s cold / 0.29 s warm**, and over a 10 s window on a tree with three live
  sessions **0 of 222 rows changed**. So the cache is very effective on the part
  of the work it can skip, and useless on the part it cannot (see
  [why bash cannot own the index](#why-the-cli-cannot-own-the-index)).
- The slow phases are a different kind of cost: `--phases 2,3,4` is **482
  forks** and 41–58 s at the same tree, and those reads are `git`, `tmux`, `gh`
  and `grep` calls that a native reader would only have to re-implement. They
  stay where they are, streamed per row as #453 made them.

So the smallest thing that meets #440's "paint in about a second" is not a new
language and not a new runtime: it is moving the *file* half of the read into
the process that already serves the page and already needs `python3`, with a
stat-keyed cache in front of it, and leaving every subprocess read in the CLI.

## What the index is

`GET /` paints from `sessions --json-lines --phases 1`, one row per worktree,
no `git`, no `gh`, no `tmux`. The row is ten keys, and they come from six
places:

| key | where it comes from | read by |
| --- | --- | --- |
| `name` | the `.worktrees/<name>` directory (plus tmux-only names when a runtime phase runs) | the directory read |
| `source` | the `--source` flag, echoed | nothing |
| `worktree` | `yes` or `missing` from the directory's own existence | the directory read |
| `result`, `checks`, `checks_job` | `.agent-result`, last `state=` wins, first `commit=` wins | one pass per file |
| `slot` | `.supervisor-slot` | one pass |
| `task` | the slot's task, else `.supervisor-gh`'s `issue=`, else the `.task.md` header | one pass each, in that order |
| `generation` | `.task.md`'s `generation=`, a whole number ≥ 1 | the same `.task.md` pass |
| `hours` | the one `.supervisor-hours` tail, read once for the table, aged against the command's clock | one shared file |

`sessions_table` already reads exactly this, once per row, into arrays. The
index is that function's file half, and the migration cost is its parsing
rules — `Branch: \`x\` (based on \`y\`)` on the `Repo:` line, `# Task: issue #N`,
first-wins precedence between slot, gh and brief, the `\r` strip on a result
line — not its I/O. Those rules are the table in
[machine-readable output](../machine-readable-output.md) applying to real
files, and they are what [the drift check](#divergence-one-table-three-renderers)
is for.

### Why the CLI cannot own the index

A cache in front of the CLI, keyed by `(mtime, size)`, is a real improvement
and it is *not* what is rejected here. What is rejected is a cache whose miss
still costs the whole table:

1. **A cold read is the CLI's read.** The first request after a server start,
   and every `gui --snapshot` render, pays 9.9 s at 222 worktrees. A cache has
   nothing to answer with yet. #440's acceptance is about the first visit.
2. **A miss is table-wide.** `sessions` has no per-worktree read: one changed
   `.agent-result` re-runs all 222 rows, re-reading the same 45 MB of unrelated
   files. Cheap invalidation without a per-row read is cache invalidation you
   cannot use.
3. **The cost is the interpreter, not the files.** 9.9 s against a 1.5 s floor
   for the same opens and bytes. The per-worktree slope is **38 ms**, and the
   same read as a stat-only pass is 4.5 ms. A bash reader cannot approach the
   floor however it is cached.

Any one of those alone is tolerable. Together they mean the cache has to sit in
front of a reader that can read one row, and such a reader is not bash.

## The measurements

**How and when.** 2026-12-01, 22:45–23:20 CET, in this session's worktree
rebased on `main` at `ce86dc1` (#453). 4-core Linux, three agents running, load
average **6.4–13.8** while the reads ran. The root is
`/home/michi/phone-termux/projects/freebuff-agent-supervisor`: **221 worktrees**,
184 `.task.md` (414 KB), 184 `.supervisor.log` (209 KB), 89 `.agent-result`
(25 KB), 26 casts (60.4 MB), **3 live tmux sessions**.

**The filesystem matters more than the CPU here.** That root is the phone's
`/home` mounted over **sshfs** (`fuse.sshfs` in `mount`), not the phone's own
ext4, so every open is a network round trip of ~3–4 ms. That is why the floor
below is 1.5 s and not 100 ms; the numbers are valid for the comparisons in
this record, not as an absolute promise for the phone. Where a number was taken
on the phone's own filesystem it is quoted from the PR that took it, with the
tree it was taken on.

One run per read, no averages, in this order:

| read (this tree) | wall | notes |
| --- | --- | --- |
| `status docs-help-json --json --no-gh` | **3.50 s** | one row; its cast is 0.79 MB. #441's PR measured 2.98 s quiet on the same row, and 55 s before it |
| `sessions --json-lines --phases 1` | **9.9 s** | 222 rows. #440 measured 9.6 s at 213 worktrees |
| `sessions --json-lines --phases 2,3 --no-gh` | **41.5 s** | no pane read |
| `sessions --json-lines --phases 2,3,4 --no-gh` | **57.6 s** | adds one `capture-pane` per live row (#443) |
| `sessions --json --no-gh` | **38.9 s** | the whole local read, pretty-printed |
| native read of the same phase-1 files | **1.51 / 1.55 s** | python3, 222 rows, 389 opens, 450 KB — the I/O floor, not a renderer |
| stat-only pass over every worktree | **1.0 s cold / 0.29 s warm** | the cache key itself: one `readdir` + three `stat`s per row |
| the same stat pass 10 s later | **0 of 222 rows changed** | three live sessions, no `.agent-result` written in the window |
| `sessions --json-lines --phases 1`, 20 / 100 / 222 rows | **0.52 / 4.03 / 8.2 s** | symlinked subset of the same worktrees, load 6.7–6.8: linear at **38 ms/row** above a 0.25 s start |

Cited, not re-measured, because they were taken on the phone's own filesystem:

- [#449](https://github.com/MBanucu/freebuff-agent-supervisor/issues/449), on a
  synthetic 216-worktree root on the phone: the phase-1 read **1.1 s**, the
  `--progressive` renderer **27.9 s** at ~20 forks a card. The rows there carry
  no `.task.md` and no launch log, which is why their 216 rows are cheaper than
  this tree's 222; the renderer number is the point that issue makes, not the
  read.
- [#442](https://github.com/MBanucu/freebuff-agent-supervisor/pull/448) and
  [#453](https://github.com/MBanucu/freebuff-agent-supervisor/pull/453): the
  progressive page at `/`, the frozen one at `/full`, and the row-at-a-time
  stream that moved the pane read into phase 4.

## Where the time goes

**Forks.** The fork count is not what makes phase 1 slow, and it is now most of
phases 2–4:

| read | `execve` calls | of which |
| --- | --- | --- |
| `--phases 1` | **12** | 1 shell, 1 artifact, 2 `date`, 2 `awk`, 1 `sort`, 5 `bash` restarts for the executable fallback — no forks in the row loop |
| `--phases 2,3,4` | **482** | 352 `grep`, 53 `sed`, 15 `awk`, 15 `git`, 14 `tmux`, 12 `tail`, 5 `date`, 5 `cut`, 3 `sha256sum` |

482 forks for 222 rows is 2.2 a row, and only 29 of them are `git` or `tmux`:
the fork cost is text utilities in the row loop, which is the same disease #441
fixed in the escaper and #449 fixes in the renderer. It is the CLI's cost, in
the CLI's phase, and the CLI can fix it without an index.

**The cache.** A stat-keyed cache answers "did this row change" in 0.29 s warm
and 1.0 s cold at 222 rows over sshfs, and in this session's 10 s window it
found nothing changed: 222 hits, 0 misses. The row files are written when a run
*ends* (`.agent-result`), when a generation bumps (`.task.md`) and when a slot
moves — not on a tick. So the steady state of an idle dashboard is one stat
pass per tick and no reads, which is what #440's "cost of a second visit
proportional to what changed" asks for. The cost it cannot avoid is the miss:
without a per-row reader, one miss is the whole table.

**One tick.** The heartbeat #444 needs is exactly the stat pass: **0.29 s warm**
at 222 rows over sshfs, with no git, no `gh` and no fork. On the phone's own
filesystem it is a fraction of that. The `gh pr list` refresh is the only
network call in a tick and #440 measured it at 0.6 s.

## The options

### 1. Bash as-is: the server stays a thin shell over the CLI — rejected

`/`, `/full` and `/api/sessions` each run `sessions` and write out what it
says. It is the simplest thing that exists and it is what the tree does today;
it is rejected only because it is the problem: first paint is the CLI's cold
read, 9.9 s at 222 worktrees and up to 22.9 s under the load this session saw,
and a second visit costs the same as the first. Nothing about it is wrong
except that it cannot meet #440's acceptance at any tree size above ~50
worktrees.

### 2. Bash plus a cache in the server — rejected, and it is the closest call

Option 1 of the issue, with `(mtime, size)` keys and the SSE feed mutating the
same cache. It is genuinely good at the third acceptance clause: the stat pass
above is 0.29 s and finds 0 changed rows in 10 s, so a second visit really is
proportional to what changed, with no new runtime, no new dependency and "one
artifact, bash" intact.

It is rejected because it fixes *second* visits and not the *first*:
a cold cache, and every cache miss, is still `sessions` over every worktree,
and `sessions` has no way to read one row. The acceptance the epic leads with —
"opening the dashboard paints cards in about a second" — is the cold read. To
fix it inside this option you would either add a `sessions --name` per-row read
(more bash, and a fork per changed row forever) or keep a serialised index on
disk rebuilt by the CLI (a second writer of state, and still bash's parser
behind it). Both are more work than reading the files natively, and both leave
the 38 ms-per-row interpreter in the path.

### 3. The serving process owns the index — accepted

The file half of the row moves into `gui/server.py`: one `readdir` per
worktree, at most three opens, the shared hours ledger once, folded into a
dict keyed by worktree with `(mtime, size)` per input. `GET /` paints from it,
`/api/sessions` keeps answering `sessions --json` for a caller that wants the
CLI's whole document, and `/api/live` keeps streaming `--phases 2,3,4` from the
CLI unchanged. `python3` is already required by `gui --serve` and is already
optional for every other command, so this adds no runtime to the CLI artifact
and nothing to Termux's package list.

What it buys, against the numbers above: a cold first paint is one 1.5 s read
instead of 9.9 s on this tree, and a native reader is where #449's 1.1 s
phase-1 read becomes the useful part instead of the smaller half of a 29 s
render. What it costs: a second reader of the same files, which is the risk
this record has to answer for and does, below.

### 4. A Node/TypeScript server owning the index and the feed — rejected

It would work: native `http` and `fs.watch`, real async, no fork per row. The
reasons it loses are not preference.

- **It adds the runtime the CLI must not have.** #351's constraint is one
  executable with no runtime; #440's acceptance says the server stays optional.
  Today `gui --serve` needs `python3`, which Termux packages as `pkg install
  python`. Node is a second, larger package on a phone, for a page that is one
  dashboard, and `docs/runtime.md` already removes `python3` at the last slice
  rather than adding a third runtime.
- **It buys nothing python does not already do here.** The work is
  `scandir`, `stat`, `open` and a dict; the server already has
  `ThreadingHTTPServer`, an ndjson stream and a cache-sized problem. `fs.watch`
  is the one thing Node has and python's standard library does not, and it is
  worth 0.29 s a tick at 222 rows — not a runtime.
- **It is a third implementation on the way to one.** #351 already schedules
  "then the Python GUI" as a Go slice, and #409's lesson is that two
  implementations of one meaning drift. Adding Node means writing the reader
  three times: bash, TS, then Go.

### 5. Go, folded into the #351 port — accepted as the destination, not as this step

This is where the index ends up: `docs/runtime.md` makes `gui --serve` the
binary's standard-library HTTP server at the last slice, and that server should
own the index this record defines, with the same field table and the same
drift check. It is not *this* step because the port is in slices and the
dashboard is not first (#370 is), so choosing Go for the index today would
leave first paint at 9.9 s until that slice lands, while a python reader is a
day's work against the code already in `gui/server.py`.

Nothing here weakens #351: the python index is a throwaway with one job — to
make the page usable until the slice that deletes `python3` anyway arrives, and
to leave behind the field table and the drift check that slice must reproduce.

## Cost per worktree

| | per worktree | at 222 rows |
| --- | --- | --- |
| bash read of the file fields (today) | 38 ms | 8.2 s, 12 forks for the table |
| the same files opened natively | 6.8 ms | 1.5 s, 0 forks |
| the cache key alone (stat pass) | 4.5 ms cold, 1.3 ms warm | 1.0 s / 0.29 s |
| a changed row, native | one `readdir`, ≤3 opens | a miss is one row, not 222 |

The migration is cheap per worktree because there is nothing to invent: the
ten keys and their precedence are already written down in
[machine-readable output](../machine-readable-output.md) and implemented once in
`sessions_table`. The expensive part is fidelity — the `.task.md` scan, the
first-wins rules, the `\r` strip, the shared ledger — and that is what makes the
drift check the deliverable, not an extra.

## Constraints it respects

- **`gui --serve` stays optional.** The index is the server's; no CLI command
  reads it, and a host without `python3` gets the same refusal it gets today.
- **No new runtime for the CLI artifact.** The artifact is unchanged, and no
  new package appears on Termux's list (`pkg install python` already covers
  `gui --serve`).
- **Loopback, token and CSP from the threat model are untouched.**
  [The threat model](../threat-model.md) already covers `/`, its one script and
  its cookie rules; an index is memory in the same process, so the attack
  surface is the one that page already has.
- **The CLI's observable behaviour does not change.** No flag, no `key=value`
  line, no `--json` shape, no exit code. `sessions --json` stays verbatim on
  the API route.
- **The phone can afford it.** One `readdir` and one to three opens a row, and
  a 0.29 s warm tick at 222 rows, is less than the tree already pays for a
  single `status`.

## Divergence: one table, three renderers

The risk is named in the issue and it is real: if the dashboard grows its own
reader, it can disagree with `sessions` about what a row means, and the exact
failure #409 solved for help — two implementations, one meaning — returns.

The discipline is the one that record used: **one table, three renderers, one
drift check.**

- The field list in
  [`docs/machine-readable-output.md`](../machine-readable-output.md) is the
  table. It is what `sessions --json-lines` promises, and the index may carry
  no key that is not in it.
- The renderers are `gui --snapshot`, the served page and the CLI's own table.
  The snapshot and the served page already share one renderer; they now share
  one reader too.
- The drift check is the new part: for one fixture tree, the index's phase-1
  row must equal `sessions --json-lines --phases 1`'s row, field by field, in
  the same area that owns the snapshot (`test/wait-actions.sh`, which already
  holds the gui server harness). A disagreement fails the suite instead of
  showing up as a card that says something `status` does not.

A field the index cannot read is absent from the row, as it is in the CLI's
row; it is never guessed, and the page shows an empty cell rather than a
default. `--json` stays the CLI's document: the index feeds the page, not the
API contract.

## What this is contingent on

Two open issues move the numbers this record rests on, and each is named here
with what it would change.

- **[#449](https://github.com/MBanucu/freebuff-agent-supervisor/issues/449),
  the renderer's forks (27.9 s for 216 cards).** It does not change the
  decision. It removes the *renderer* from first paint, which makes the phase-1
  read the largest remaining term — the conclusion above gets stronger, not
  weaker. What it could change is the *urgency*: if #449 plus the existing
  cache gets first paint under 2 s on the phone's own filesystem with a warm
  index, then the native reader is a smaller win than 9.9 s → 1.5 s suggests,
  and the follow-up is a 6.8 ms-per-row read instead of a 38 ms one. The
  recommendation survives either number; the priority is contingent on it.
- **[#444](https://github.com/MBanucu/freebuff-agent-supervisor/issues/444),
  the change feed.** It does not change the decision either, and it is where
  the stat pass above gets used: 0.29 s warm, 0 changed rows in 10 s. What is
  contingent is *where the feed lives*. If #444's tick is implemented as a
  re-run of `sessions` and a diff, the feed costs 9.9 s a tick and the index
  has to be in front of it; if the tick is the stat pass this record measured,
  the feed is cheap and the index is what it reads. Either way the index is the
  server's — the difference is whether the feed is the reason or a customer.

One conclusion is contingent on neither, because it is structural: a cache
whose miss is the whole table cannot be the answer, and `sessions` has no
per-row read.

## What would make us reverse it

- **A native phase-1 read that cannot beat a second at 250 worktrees on the
  phone.** The follow-up carries that as its gate, measured on the phone's own
  filesystem, not over sshfs. If a python reader lands at or above the bash
  read, the I/O floor is the problem and no language fixes it: the answer
  becomes a persisted, stat-invalidated index written once and read by every
  process — closer to option 2 than to this one — and that is a different
  record.
- **A drift check that cannot be trusted.** If the fixture comparison passes
  while the page and `sessions` disagree on the real tree, then the two readers
  cannot be kept in step and the read has to move into the CLI first: the Go
  port becomes the only reader, the server a renderer, and this record's
  ordering (python now, Go later) reverses.
- **#444 delivered inside the CLI.** If the feed turns out to be a long-lived
  `sessions` process that already holds the table, then the CLI is holding the
  index and the server is a pipe. That contradicts this record's premise, and
  the honest response is to re-measure and rewrite it, not to keep two holders.
- **A Node/TS runtime becoming free.** If Termux shipped Node in the base image
  and something else already needed it, the runtime objection to option 4
  weakens to nothing and the choice is then Node versus python on merits. No
  other reason in this record depends on language preference.

## Follow-ups

- [#458](https://github.com/MBanucu/freebuff-agent-supervisor/issues/458) —
  `gui --serve`: own the phase-1 index in `gui/server.py`, with the stat-keyed
  cache, the field table above, the drift check against
  `sessions --json-lines --phases 1`, and the gate this record names (a native
  phase-1 read at 250 worktrees on the phone, measured).
- #351's "then the Python GUI" slice grows by one line: the Go server owns this
  index, with the same field table and the same drift check, and deletes
  `gui/server.py` with it.
- Nothing here changes the CLI: no new flag, no new read, no new output.
