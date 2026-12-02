# Static snapshot and the browser GUI

## Static snapshot

`gui --snapshot FILE [--watch N]` writes one self-contained HTML page from
`sessions --json`: one card per session with name, state, idle time (only while
the session can still take a turn), watcher, worktree, result, branch, the
model it was launched with and its cost class (`free`, `2x`, ...), PR, and
— for a session with a worktree — the
commit and the result file's `tests` line. A PR GitHub cannot merge carries a
`conflicting` tag beside its PR link — the same `pr_mergeable=conflicting`
`status` prints (#406, #428) — so a card that needs a rebase does not look
like one waiting for checks that will never be created. A PR whose merge
state GitHub is still computing, or a read without `gh`, prints no tag. A done session is green, a working
one amber, a failed or refused one red, and a session with no worktree carries
a `no worktree` tag. A `done` whose result check failed — it named no commit
of its own branch, or only the branch point (#310) — is amber with a dashed
edge and the verdict as a tag on its result row, so a fabricated finish is not
the green a reviewer trusts without reading the diff. A run that chose no model has no model row, so `free` and
`2x` sessions are told apart at a glance without grepping a log.

```bash
spawn-freebuff-agent gui --snapshot ${TMPDIR:-/tmp}/agents.html
spawn-freebuff-agent gui --snapshot ${TMPDIR:-/tmp}/agents.html --watch 5
spawn-freebuff-agent gui --snapshot ${TMPDIR:-/tmp}/agents.html --source concord
```

`--source pane|log|concord|auto` is forwarded to `sessions`, so the STATE badge on
each card comes from the same source `status` would use (the default remains
the pane).

There is no server, no network and no auth: the file is opened directly or
served by any static host, so it works on a phone and nothing listens to be
attacked. There are no external assets — CSS is inline and there is no
script — so `file://` works offline and a strict CSP cannot break the view
(the page declares `default-src 'none'; style-src 'unsafe-inline'; img-src
data:; connect-src 'self'` — the last one only so Chrome DevTools' own
`/.well-known` probe is not blocked and does not fill the console). That
`<meta>` is all a static file can carry: a `file://` page has no headers.
`gui --serve` keeps it for the same markup and adds the framing, `nosniff` and
referrer headers a meta tag cannot express (see the threat model). `--watch N` rewrites the file every N seconds and adds
`<meta http-equiv="refresh" content="N">`, so an open browser follows along
without JavaScript. Without it, a single snapshot is written and the command
exits.

The header's `generated` stamp is UTC and marks the moment the inventory read
began; `N s ago at render` next to it is how long that read took before the
page was drawn. Neither ticks: without a script there is nothing to tick, and
the wording says when they were taken instead of implying a live count.

An empty repository renders `no sessions` instead of an empty table. Every
rendered value is HTML-escaped, because branch names, PR URLs, commit subjects
and the `tests` line are arbitrary text. The page is read-only: it offers no
buttons that only pretend to act. `gui --snapshot` never receives a form
nonce, so a static file has no forms at all; only `gui --serve` adds them (see
below), because only a server can check the nonce back.

### The phases

`/full` runs one `sessions` read over every worktree, so on a phone it waits
for the slowest field of the last row: 95 s idle and 140.5 s with four agents
running at 86 worktrees, and minutes on a tree with 200 worktrees. That is why
`/`, the page `gui --serve` prints, is the progressive one: it paints from
phase 1 and patches the rest in, and phase 1 is the serving process's own
index rather than a `sessions` subprocess (#458). The phased page splits that
same read by what
a field costs, not by how the card looks (#239): phase 1 is file reads only,
phase 2 is the tmux inventory and the local fields, phase 3 is git and the
network, and phase 4 is the per-row pane capture (#443).

| field | phase | where it comes from | cost measured on the phone |
| --- | --- | --- | --- |
| `name`, `worktree`, `result`, `slot`, `task`, `generation` | 1 | `.worktrees/*`, `.agent-result`, the slot record | file reads, ms |
| `hours` | 1, upgraded in 4 | the `.supervisor-hours` tail, then the live pane | one file read |
| `branch` | 2 | `.git/worktrees/<dir>/HEAD`, in the table's one pass (#230) | 86 heads = 2.5 s total |
| `model`, `watcher`, `wake_lock` | 2 | the launch log and the marker files, in that same pass | a few greps per row |
| `warm` | 2 | the warm marker file | one file read |
| `state`, `idle_seconds`, `finished` | 4 | `tmux list-sessions`, one `capture-pane` per **live** row | has-session 1.4 s, pane per live row |
| `pr`, `pr_mergeable` | 3 | one `gh pr list` for every branch | ~1 s, network |
| `hour` window, account hours | 3 | the account API | network |
| `stalled` | 3 | one `git status --short` per idle stop | 0.94 s each |

`name`, `worktree` and `result` are read from files, and a stopped row's
`state` is its `.agent-result`, so the phase-4 work scales with the running
sessions and not with the 86 worktrees. `sessions --json-lines --phases 1`
runs that first group only and calls no git, `gh` or tmux; `--phases 2,3`
reads the rest except the pane, and `--phases 2,3,4` adds it. Every phase
emits one patch per field, and a row's patches are sent before the next row's,
so a card fills in from the top of the table down (#443). That phase-1 read is
the dashboard's index: which process owns it, what it caches and what a Node or
Go server would have cost instead is recorded in
[ADR 0002](adr/0002-dashboard-index.md). The wire format is in
[machine-readable output](machine-readable-output.md).

The renderer over that stream is one pass per card, not one command per value
(#449): a card's `.agent-result` is read once and every value is escaped into a
variable, so a page costs no fork per field. That is what keeps the time to
first paint proportional to the read instead of to the number of cards times
the fields on them — 217 cards render in 1.5 s where the per-fork renderer
took 16 s, and the markup is byte for byte the same.

The phase-1 read under that renderer costs no fork per row either (#463): a
row's hours cell — the `.supervisor-hours` figure with its age label and the
source it came from — is built into variables, where a `$(...)` around a second
one for the label was two spawns a row on a tree whose rows all carry a
reading. A 60-row tree whose rows carry a brief, a launch log, a result and an
hour record renders in 21 traced clones instead of 141, and the pages, the
`--json-lines` stream and the table are byte for byte the same.

### The progressive card

`gui --snapshot FILE --progressive` renders the same cards from
`sessions --json-lines --phases 1` instead of the full read, and leaves every
slow value as an empty cell so a patch can fill it without a reload: the
`<article>` carries `data-name="NAME"` and each slow cell carries
`data-field="NAME:FIELD"`. The default path is untouched — without the flag
the page is byte for byte the one above, and no snapshot ever carries a
`<script>` or a `script-src` allowance; only the progressive page (see
[the progressive page](#the-progressive-page)) may serve a script.

| cell | field | phase | source |
| --- | --- | --- | --- |
| the header badge | `state` | 4 | the pane read |
| `idle` | `idle` | 4 | the pane's activity stamp |
| the `state` row | `phrase` | 4 | `.supervisor-transitions.jsonl` |
| `watcher` | `watcher` | 2 | the autostop marker's pid |
| `branch` | `branch` | 2 | the worktree's gitdir `HEAD` |
| `model` and its cost-class tag | `model`, `model_hours` | 2 | the launch record |
| `pr` and its merge-state tag | `pr`, `pr_mergeable` | 3 | one `gh pr list` |

`warm`, `wake_lock` and the account `hours` are phase-2/3 patches that today's
card draws no row for, so the skeleton has no cell for them and a patch for one
changes nothing on the page. The phase-1 values (`worktree`, `result`, the
`commit` and `tests` lines) are written as usual, and a card's colour is the
phase-1 `result` guess until the `state` patch arrives and moves the class and
the badge. Rows a live card only gains from the slow read — `idle`, the ledger
`state` row, `model` — are emitted empty even when the full card would leave
them out, so every card has the same cells and a reader can tell "not read
yet" from "no such row". `--progressive` needs `--snapshot`: the flag renders
a file, its bytes carry no `<script>` and no `script-src` allowance, and the
served half is `/` below, which adds the patcher itself.

### The index

The phase-1 rows belong to the process that serves the page
([ADR 0002](adr/0002-dashboard-index.md), #458): `gui
--serve` reads them itself, one `readdir` per worktree, one open per input
that exists — `.agent-result`, the `.supervisor-slot`/`.supervisor-gh`/
`.task.md` trio, and the shared `.supervisor-hours` ledger once — and holds
them in a dict keyed by worktree with `(mtime, size)` per input as the cache
key. The ten keys and their precedence are the CLI's, so the page cannot mean
something the table does not:

| key | where it comes from | read by |
| --- | --- | --- |
| `name` | the `.worktrees/<name>` directory | the directory read |
| `source` | the `--source` flag, echoed | nothing |
| `worktree` | `yes` for that directory, `missing` for a name only tmux has | the directory read |
| `result`, `checks`, `checks_job` | `.agent-result`, the last line wins, `unknown` when it names no state | one open per file |
| `slot` | the name's `slot-` prefix | the name |
| `task` | the slot's task, else `.supervisor-gh`'s `issue=`, else the brief's header | one open each, in that order |
| `generation` | the slot's, else the brief's `generation=` (`1` when neither) | one open each |
| `hours` | the one `.supervisor-hours` tail, read once for the table, aged against the clock | one shared file |

The tick is that stat pass: 1.0 s cold and 0.29 s warm at 222 rows over
sshfs, and 0 of 222 rows changed in a 10 s window with three live sessions,
so an unchanged tree is one bare `readdir` and a miss is one row. `/full` and
`/api/live` still shell out to the CLI, which stays the one owner of git,
`gh` and tmux: the git fallback for a `commit` no `.agent-result` names and
the branch are `/full`'s, and `/api/live` still streams `--phases 2,3,4`
untouched. `gui-test.sh` compares the index's row with `sessions
--json-lines --phases 1` field by field, because two readers of one meaning
is what #409 fixed in help.

## Browser GUI

`gui --serve` serves that page over HTTP from python3's standard library, with
no third-party packages. `GET /` is the progressive page and `GET /full` the
frozen one. `/full` runs the `gui --snapshot` renderer into a temporary file;
`/` paints the same cards from the server's own [index](#the-index), so the two
pages share one stylesheet and one field table instead of a second markup of
nothing; `/api/sessions` is `sessions --json` verbatim — the CLI stays the
only source of git, `gh` and tmux.

```bash
spawn-freebuff-agent gui --serve                    # http://127.0.0.1:7788
spawn-freebuff-agent gui --serve --port 8080 --token "$TOKEN"
spawn-freebuff-agent gui --serve --read-only
spawn-freebuff-agent gui --serve --ttyd             # terminal link per card
spawn-freebuff-agent gui --serve --source auto      # Concord first, pane fallback
```

- `GET /` is the progressive dashboard: one card per worktree from the
  index, which is the file-only half of a `sessions --json-lines --phases 1`
  row, every slow value left as a cell for `/api/live` to fill. It is the page
  `gui --serve` prints and it links to the frozen copy. See
  [the progressive page](#the-progressive-page) and [the index](#the-index).
- `GET /full` is the frozen dashboard: the same cards from one full `sessions`
  read, including `worktree=missing` orphans, with the action forms, the `gc`
  report under `?gc=<key>` and `--refresh`. No script and no `script-src`.
- `GET /live` is the progressive dashboard under its old name, kept as an
  alias so existing links and docs work; it is one of the two routes with a
  script.
- `GET /session/<name>` is the read-only pane view a card's heading opens: one
  `capture-pane`, never `sessions`. Its bounds, refresh and read-only rules are
  in [the live pane view](#the-live-pane-view) below.
- `GET /tty/<name>` redirects to a ttyd viewer for that session, with `--ttyd`.
- `GET /live.js` is that page's patcher, read from `gui/live.js`.
- `GET /api/live` is the one-shot fill: the phase-2, phase-3 and phase-4
  patches as `application/x-ndjson`.
- `GET /api/events` is the change stream an open page follows: the same patch
  shape as `text/event-stream`, plus a `row` that appeared and a `remove` that
  went away. See [the change stream](#the-change-stream-444).
- `GET /api/sessions` returns `sessions --json` verbatim, with the server's
  `--source`.
- `GET /api/session/<name>/pane` returns `status NAME --json` with the same
  `--source` (so its evidence names a disagreement), or 404 when the name has
  no worktree.
- `POST /api/session/<name>/stop[?graceful=1]` runs `stop NAME`, or
  `stop NAME --graceful`. A **cookie-authenticated form POST** is answered
  with a confirmation page and changes nothing; the page's confirm form posts
  `?confirm=1` and runs the stop, then `303` to `/`. The first POST is the
  stray-click guard: clicking a card's Stop cannot end a live session.
- `POST /api/session/<name>/send` runs `send NAME TEXT`, with the text taken
  from a body and never from the URL: a JSON body `{"text": "..."}` for a
  bearer caller, or the page's own form (`text`, `nonce`, `confirm`) for a
  browser. The guards are in [the send form](#the-send-form) below.
- `POST /api/gc[?dry=1]` runs `gc`, or `gc --dry-run`.
- Codes: 401 for a missing or wrong token, 421 for a `Host` this server does
  not answer for (checked before auth), 400 for a name that fails
  `^[A-Za-z0-9_-]+$` or a body that is not JSON, 404 for an unknown session
  (no worktree, the pane route's rule), 403 in read-only mode, for a missing or
  wrong form nonce, or for a foreign `Origin`; 409 when the CLI refuses or the
  session is not live; 413 for a body over 64 KiB or a send text over
  `--send-max`; 429 for a send inside the per-session cooldown; 303 after a
  successful form action.

### The progressive page

`GET /` is the progressive dashboard (#242, #442). One full `sessions` read
over every worktree measured 95 s on a phone with 86 of them, and minutes on a
tree with 200, so the URL `gui --serve` prints paints from the server's own
[index](#the-index) instead: the file-only half of a row, the same ten keys
`sessions --json-lines --phases 1` prints — files only, no git, `gh` or tmux —
with every slow value left as an empty `data-field="NAME:FIELD"` cell in a
`data-name="NAME"` article. The promise
is **first paint from phase 1**: every card is on screen once the file-only
read lands (about 2 s at 86 worktrees on the phone), and each slow field then
appears in its own cell as its patch arrives — no reload, no second page and
no second source of state. The served page is that skeleton plus exactly one
`<script src="/live.js"></script>`, and `/` and its `/live` alias are the only
routes that carry a script: their CSP appends `script-src 'self'`, while
`/full` and every other response keep the policy above, no `script-src` and no
script at all. `/live` is the same page under its old name, so a link or a doc
written before #442 still opens the patched dashboard.

The frozen page is `GET /full` (#442): the page `/` used to serve, one full
`sessions` read with the action forms, the `?gc=<key>` report and `--refresh`.
It is kept because it is what `gui --snapshot` writes and what the curl checks
read, and because a reader may want the whole picture in one body rather than
a skeleton and a stream. Each page names the other in its header — `frozen
copy` from `/`, `live` from `/full` — so the choice is one link away and no
reader has to know the routes in advance. A reload is the frozen page's only:
`/` patches itself, so a meta refresh there would restart the stream.

The page shows no `filled N/M` counter: the skeleton does not know how many
patches are still coming, and a cell that is still empty simply has not been
read yet. The skeleton never reflows, so a reader can still tell "not read
yet" from "no such row". The only line `live.js` adds is a failure note under
the header (`the slow read stopped: ...`, or the reconnect note below) when the
stream ends early; the phase-1 values stay on screen and no painted card is
blanked.

`GET /live.js` serves `gui/live.js`, the patcher next to `gui/server.py`, as
`text/javascript` with `no-store`. The server fills its state map from one
`spawn-freebuff-agent states --json` call at startup — the model table in
`src/15-model.sh` — so the script spells no word or colour of its own and a
state the table does not name is its `unknown` row (#496). It holds no state
and fetches nothing but this server's own `/api/events` (`/api/live` once,
when there is no stream): a patch fills the cell it names, `state` moves the
badge text and the card's colour together from that map,
`pr` becomes a link when its value is one, and `pr_mergeable` fills the tag
beside it — `conflicting` for a PR GitHub cannot build, `-` when the answer is
empty, as the other optional fields show it. A file that cannot be read is a
`500` naming the path, not an empty `200`, because a page whose script did not
load would stay a skeleton with a clean console.

`GET /api/live` runs `sessions --json-lines --phases 2,3,4` and writes each
line to the response as it arrives, flushed: `application/x-ndjson`, no
`Content-Length`, no collect-then-send, and the response ends when the child
exits. A patch for a row always comes after that row exists in the page,
because the page was already served when this call began, and a row's local and
`gh` fields arrive before its pane capture because the CLI emits one row at a
time (#443). Both reads are bounded
by `RENDER_TIMEOUT`, the inventory bound from #237 rather than the 30 s action
cap. A stream that overruns it is killed and ends with one
`{"type": "error", "error": "timed out after Ns"}` line: the headers are
already sent, so the script shows that line instead of the page failing.
Both pages are GETs, so `--read-only` keeps its meaning, and the nonce and
`Origin` rules still apply to any form a page renders.

### The change stream (#444)

A filled page is not a frozen one. `GET /api/events` is a `text/event-stream`
— one connection per open page, no polling loop in the browser — and every
message is the `/api/live` patch shape, so `live.js` reads one format from
both. Two message types are the stream's own: `row` for a session that
appeared and `remove` for one whose worktree is gone, so a new card is added
in name order and a stale one is dropped without renumbering the cards that
are already on screen.

The server watches once for every page, not once per page. One thread, and
only while at least one page is connected, stats the cheap signals a run
writes about itself — each worktree's `.agent-result`, `.supervisor-record`
and `.supervisor-hour`, and its gitdir's `HEAD` (found through the worktree's
`.git` file once, never through a `git` process) — and only a moved signal,
or the gh interval coming round, runs one `sessions --json-lines` read. That
read is bounded by `RENDER_TIMEOUT` like every inventory read; its rows and
patches are diffed against the last values published, and only the ones that
changed go out. A read that fails or overruns sends nothing, so the page
keeps what it has. With no page open the thread stats nothing and reads
nothing.

Measured here, on this phone, with one open page and the same tree for every
run (the `sessions` read itself alternated with the idle window, and the
number below is the stream's own cost):

| tree | idle CPU, one page | `sessions` reads while idle | first fill | a stop or a merge to the page |
| --- | --- | --- | --- | --- |
| 50 worktrees | 0.02–0.03 s per 5 s (0.4–0.6 % of one core) | 0 | 1.0–1.8 s | 2.2–2.4 s |
| 200 worktrees | 0.06 s per 5 s (1.2 % of one core) | 0 | 4.5 s | 5.2 s |

The idle figure is the stat tick alone: a guarded `sessions` recorded no call
between two changes. The latency is one tick (1 s) plus one read, and the
read is the same one `/api/live` pays — the 50-worktree fill is 1.0–1.8 s
depending on the page cache, and the ~1 s first-paint target is #442's file
pass, not this stream's wait. With no
page open the server cost 0.00–0.01 s over 5 s.

`--events-gh N` (default 60) is the interval of the one signal with no file to
stat: the PR column's `gh pr list`. `0` keeps the reading the stream opened
with, so a machine that must not reach the network still gets a live page. A
`: keep-alive` comment every 15 s is what notices a connection whose browser
went away: the write raises instead of the stream merely looking quiet. The
route carries the page's own CSP and none of the action rules — it is a GET,
so `--read-only` keeps its meaning.

`live.js` reconnects by itself with a doubling delay (1 s up to 30 s, reset
by a stream that delivers something) and names the wait in the one note under
the header — `live updates stopped: … — retrying in Ns` — instead of leaving a
page that looks complete but is stale. The note goes when the stream is back.
A server with no event stream at all gets one fallback to `/api/live`, the
one-shot ndjson fill, so an older server still paints its slow values; every
later retry is `/api/events` again. `--refresh N` stays as the no-script
fallback — a browser without `/live.js` gets the whole read on a timer —
which is why the progressive page never carries that tag.

### Forms, the nonce and Origin

`GET /full` renders the actions as plain `<form method="post">` elements, so
the page works with JavaScript disabled and is testable with curl:

- a `gc --dry-run` form above the cards, only when something is live;
- `Stop` and `Stop (graceful)` on a running session's card, but not on one
  whose state is already terminal (`done`, `stopped`, `failed`, `blocked`);
- a collapsed `Send` form on the same cards, described below.

Every form carries a hidden `nonce` field holding a per-server random
`form_nonce` generated at startup. A POST that authenticated with the cookie
must present it, compared with `hmac.compare_digest`; a missing or wrong value
is `403`, not a silent no-op. A POST whose `Origin` header is present and does
not match the request's `Host` is also `403`, because two services on
`127.0.0.1` are same-site for a cookie (the port is not part of the site) and
`SameSite=Strict` therefore does not separate them.

A **bearer-token POST without a nonce still works**: a caller that already
read the secret keeps the `202` behavior from #22, which is what curl and the
CLI tests use. The nonce and Origin checks are for the cookie path only.

A successful form action **redirects, never re-renders**: `303 See Other` to
`/`, so a refresh is a GET and cannot replay the stop. The gc report cannot fit
in a redirect body, so `gc --dry-run` stashes its output under a one-shot key
and redirects to `/full?gc=<key>`; that GET shows it once, and a refresh shows
the plain frozen page. `--read-only` renders a page with zero `<form>` elements and
still answers every POST `403`, so a reader is never offered a button whose
only outcome is a refusal.

### Staleness and refresh

`/full` is one render per request, so it is fresh when it loads and frozen
afterwards; `/` follows [the change stream](#the-change-stream-444) and only
freezes if the stream stops, which its note then says. Both headers carry the
UTC time their data was captured and how old that data was at render, plus a
`Refresh` link that reloads the page it is on — `/` for the progressive page,
`/full` for the frozen one. The page sets
the `fb_token` cookie when it is first reached with `?token=`, and the cookie's
path is `/`, so the link carries the auth without putting the token back in the
URL — with an explicit `--token` and with a generated one alike.

`gui --serve --refresh N` (default `0`, off) additionally emits
`<meta http-equiv="refresh" content="N">` on `/full`, the frozen page — the
one with the forms and the full read — so a kiosk tab reloads itself with no
script. `/` never carries the tag: it patches itself in place, and a reload
would restart its stream, so the server prints `refresh_page=/full` at startup
instead of the flag being quietly ignored. `N` under 5 is refused with exit 2:
every reload shells out to `sessions`, and polling a phone faster than that is
self-inflicted load. When the page has forms, it warns above the cards that a
reload discards unsaved form text (#53, #54). In `--read-only` mode the tag is
emitted too and there is no warning: that page has no form, so a reload costs
only the `sessions` read.

### The send form

`send` is the one action that types into a running agent, so its form asks
twice. It lives in a collapsed `<details>` per live card — a card is not a
composer by accident — and it carries a textarea, an explicit `Send` button and
a "I understand this types into the agent" checkbox. There is no script, so
there is no auto-submit and Enter inside the textarea is a newline.

- **The server requires the checkbox too**, not just the markup: a form POST
  without it is `400` and nothing is typed. A mis-click cannot fire it.
- **A length cap.** `--send-max N` (default 2000) is the longest text a send
  accepts; a longer one is `413`, so pasting a whole log into an agent's
  composer is refused rather than typed. The page's `maxlength` is only the
  matching hint.
- **Live only.** The text goes to a session that is running: a POST to one that
  is not is `409` with the state `status` reports, and no session is started.
- **One send per session per 5 s.** A double-click or a reload inside that
  window is `429` with `Retry-After`, so one follow-up cannot be typed twice.
- **Length, never text.** The server logs `send name=... length=...`; the text
  itself is never written to a log or echoed back into the page. The redirect
  target renders the session's state, and the textarea comes back empty.
- **Refused by `--read-only` before the body is read**: the read-only check runs
  ahead of form parsing, so a read-only server answers the field `403` even
  when it is present, and its page carries no form at all.

The bearer path keeps the `{"text": "..."}` JSON body and needs no checkbox:
reading the token was already deliberate. The cap, the live check and the
cooldown apply to it the same way, and the text is still one argv element for
`send`, never a shell.

### The live pane view

A card's heading links to `GET /session/<name>`, so clicking a tile opens the
session without leaving the dashboard. The link exists only where the route
does: a `gui --snapshot` file has no server, so its cards keep a plain heading
and its bytes stay what other checks compare. The page is one `tmux capture-pane` — 64
to 131 ms measured on the phone — and never `sessions`: that read is the
dashboard's, it can take two minutes with several agents running, and a tile
click must not wait for it. The header carries the worktree path, its branch
(read from the worktree's gitdir, not from a `git` process), and the state and
idle seconds from one `status NAME --json` bounded by the same timeout as the
capture; a field whose read fails is left out rather than guessed.

- **`?lines=N` is how much tail the page shows**: default 55, and a value is
  clamped to 300 so a URL cannot ask for the whole scrollback. A value that is
  not a whole number, or is below 1, is `400`: a capture from line 0 is the
  scrollback, not a tail, and answering it with something plausible would hide
  the mistake. The browser wraps or truncates the text with CSS; the server
  sends at most the lines it captured.
- **`--session-refresh N` reloads this page every N seconds** (default `2`, `0`
  turns it off). Each reload is exactly one `capture-pane`, which is why the
  interval is a startup decision rather than a query parameter: it is a promise
  about how much load one tab puts on the phone. A value that is neither `0`
  nor at least 1 is refused at startup with exit 2. The dashboard's reload is a
  separate flag, `--refresh N`, off by default and refusing anything under 5,
  because a dashboard render shells out to `sessions` and a pane view does not.
- **A session that ends while the page is open keeps the frame it has.** The
  server remembers the last capture it rendered for each name. A name that
  exists but is no longer running answers `200` with that frame, a
  `session ended` banner naming the state and when the result was written, and
  no refresh tag: a dead session never changes again. A server that never
  rendered the session falls back to the `.agent-result` evidence as the page
  text. A name with no worktree is still `404`, and a pane that vanishes
  between the running check and the capture renders the stop as a note. Stop
  and Send are not offered for a run that is already over.
- **The page itself types nothing.** It carries the card's Stop, graceful Stop
  and Send forms — the same routes, nonce, length cap and cooldown — but has no
  terminal input: typing into an agent stays the ttyd path only (`--ttyd
  --interactive`). Those three forms are dropped on a session that is already
  in a terminal state, and a `--read-only` server drops them from this page as
  it does from every card while answering their routes `403`.

### Live terminal through ttyd

`gui --serve --ttyd` adds a `terminal` link to every session card that has a
worktree. Following it is `GET /tty/<name>`, which starts one ttyd for that
session on demand and redirects the browser to it:

```
ttyd -p PORT -i 127.0.0.1 -c fb:TOKEN -o tmux attach -t fb-<name>
```

- **Read-only by default.** ttyd is read-only unless `-W` is passed, so a
  default viewer carries no write flag at all. ttyd 1.7.x has no `-R`: it was
  removed when read-only became the default, which is why the issue that asked
  for `-R` is implemented as "no `-W`". `--interactive` adds `-W` and is the
  only way to type into an agent from a browser.
- **Loopback and authenticated.** `-i 127.0.0.1` keeps the viewer on this host
  and `-c fb:<token>` derives basic auth from the server token, so the redirect
  never points at an unauthenticated port. The browser asks once for the
  credential: user `fb`, password the GUI token.
- **One viewer per session.** A second click reuses the running ttyd instead of
  starting another, `-o` makes ttyd exit when its tab disconnects, and the
  server terminates any viewer still running when it stops (including on
  `SIGTERM`).
- **`--read-only` refuses `--interactive`** at startup with exit 2 rather than
  silently downgrading it.
- **Codes:** `302` to the viewer, `409` when `fb-<name>` is not running, `404`
  for a name with no worktree, `400` for a name that fails the same validation
  as every other route, and `503` when ttyd is missing.
- **The page says which state it is in.** A served dashboard always carries
  one status line: `terminal links: on (/path/to/ttyd)` names the binary the
  server found (from `FREEBUFF_TTYD` or PATH), `terminal links: off (started
  without --ttyd)` says the feature was not asked for, and the missing case
  is the same text the `/tty/<name>` 503 body carries. Without ttyd the
  server still starts instead of returning a 500.
- **ttyd is probed per render, not once at startup.** Installing it while the
  server runs turns the links on at the next reload, and removing it turns
  them off again. A `gui --snapshot` file has no status line: the note
  belongs to serving, so a snapshot's bytes do not change.

`FREEBUFF_TTYD` names the binary. When it is set, PATH is not consulted, so
pointing it at a path that does not exist means "no ttyd" — useful on a
machine that has one installed but should not offer it.

Maintenance caveat: ttyd's last tag is 1.7.7 (March 2024). The repository still
receives commits, but distro packages lag, so check `ttyd --version` before
relying on a packaged build. The integration is optional for exactly that
reason: without ttyd everything else behaves as before.

An action is one CLI call and nothing else: a non-form caller gets `202` with
the CLI's own `key=value` lines, a form submission gets `303` to the dashboard
(on success; the gc report travels under the one-shot key above), so there is
no second result vocabulary to keep in step. On failure it returns the CLI's
exit status and message instead — `409` for exit 1, which is a session in the
wrong state, `500` otherwise — as a page for a form caller and as text for the
API. That is what lets a
browser tell "stopped" from "still busy" after a graceful stop, rather than
reading a refusal as success. The name is validated before it reaches a path or
a subprocess, the `send` text is passed as a single argv element and never
through a shell, and the token is still required on every POST even on loopback,
so a page in another tab cannot stop an agent. `--read-only` answers these
routes `403` rather than hiding them, so a caller learns why.

The token is compared in constant time and accepted as
`Authorization: Bearer T`, as an `fb_token` cookie, or as `?token=T` on a GET
that then sets the cookie. Without `--token`, one is generated and printed
once to stderr; it is never written to a log file. The server binds
`127.0.0.1` by default and refuses a non-loopback `--host` unless `--token`
was given explicitly. Binding to `0.0.0.0` exposes the pane of every agent to
the LAN, so use it only behind a reverse proxy (Caddy, Tailscale Serve) that
terminates TLS — this server does not.
