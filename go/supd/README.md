# supd — one server per machine owns every session (#552)

On 2026-12-03 three leftover probe sessions held every vendor slot while two
builders waited on a concurrency modal nobody could see. Each caller started
sessions itself, so no caller could know the machine was full. This daemon is
the one process allowed to create one: `start`, `resume` and `stop` reach it
over a socket, and it is what counts the slots.

It is the shipped tool: the bash artifact it was measured against was deleted
in #606, and this daemon answers for the verbs below and nothing else.

## Build and run

```bash
./go/build.sh                              # the spike's fbgo, unchanged
cd go && CGO_ENABLED=0 go build -o supd ./supd
./supd --root . --max-sessions 3           # the daemon (the default is 0: unset)
./supd --root . status --json
```

`--max-sessions N` is the account's concurrent-session limit as an operator
states it. `0`, the default, means it was not stated, and then no local
refusal is derived. The figure is not measured by this tree.

`--launch-gap N` is the wave's spacing in seconds (default 600,
`FREEBUFF_LAUNCH_GAP`, `0` disables), enforced by `start` and by a `resume`
that brings a pane back: a launch inside it is refused with a `launch-gap`
sentence and creates nothing.

### The read-only listener

`--http ADDR` starts a read-only HTTP listener, `127.0.0.1:0` by default and
`off` to disable it. It serves two routes: `GET /status` returns exactly the
document `supd status --json` prints, and `GET /events?since=CURSOR` returns
the journal entries after that cursor, so a client on the same device — the
`freebuff-team` board — can read the machine, and what changed, without the
socket or a shell. Every other path is 404 and every other method is 405;
nothing on it mutates anything. The bound address is printed at startup and
carried as `http` in `status --json`, which is how a client finds an ephemeral
port.

The journal is `.supd-events.jsonl`: one JSON line per transition, appended by
`start`, `resume`, `stop` and a refused mutation. Each line is
`{"cursor": 7, "at": "2026-12-03T21:00:00Z", "session": "i42", "from":
"started", "to": "stopped"}` — `from` is absent for a session that did not
exist, and `reason` carries the refusal's sentence when there is one. The
cursor comes from the file's last line, not from memory, so a restarted daemon
continues it and an old reader is never handed an entry twice. The file is
capped at 1 MiB: a rotation keeps the newest half and the cursor, and a
corrupt line is skipped instead of failing the read. `GET /events` answers
`{"cursor": N, "events": [...]}`; `since` is a non-negative cursor and
anything else is 400, and a cursor ahead of the file (a rotation) gets no
events and its own cursor back.

`supd subscribe [--since CURSOR]` keeps one socket connection open and prints
one journal event per line as it happens (#620). `--since` replays the entries
after that cursor first, then the same connection continues live: the schema
and the order are exactly `GET /events?since=CURSOR`'s. The daemon registers
the reader before it replays and pushes each lifecycle event when it is
journaled, so nothing polls the file. Each subscription has a 256-event queue;
a reader that stops draining it is dropped with a final `X` frame naming the
last cursor it can resume from (a 5 s write deadline ends a dead socket too),
while the daemon and every other subscriber keep going. The subscription lives
in process memory only: no daemon state is written for a reader, and a restart
drops it.

```bash
./supd --root . --max-sessions 3 &
./supd --root . status --json | sed -n 's/.*"http": "\([^"]*\)".*/\1/p'
./supd --root . subscribe --since 7
```

`watch [--session NAME]` is the internal stream behind `wait`, `tail --follow`
and the dashboard (#622). It carries the journal's lifecycle frames and, as
`P` frames, the `activity`/`silence` events of the pane watcher (#621,
#629, #633): tmux pipes each pane's output to a FIFO the daemon reads, a
chunk arms one `capture-pane`, and the text it returns is compared with the
capture before, with the block cursor's blink normalised to the space it
blinks to. A changed screen is `activity`; the same screen is a redraw and is
nothing, and `silence` comes once the text has stayed the same for the quiet
interval. The daemon keeps
one watch per pane and shares it: two readers of one session never open two
pipes, and a reader that disconnects releases its share instead of leaving a
pipe behind. The FIFO lives in a temporary directory, not the root, and the
last stop removes it. `--session NAME` narrows the stream to one pane, and
that stream ends with `session is not live` when the pane goes; without it
every live pane and every lifecycle event is carried, which is the
dashboard's one subscription. Nothing is written for a reader.

## The state it keeps, all in the root

| Path | What it is |
| --- | --- |
| `.supd.lock` | The `flock` that keeps the daemon one per machine. The kernel drops it when the process dies, so a `kill -9` leaves nothing to clean up by hand. It also carries the holder's pid and socket, so a second daemon started at the same instant names the first even before the pid file exists. |
| `.supd.pid` | `pid=`, `boot=`, `start=` and `socket=`. A second `supd` reads it, prints `already running pid=… socket=…` and exits 0. A lock whose pid is gone or whose boot id differs is taken over, with a line in `.supd.log` saying so. |
| `.supd.sock` | The Unix socket every command goes through (`--socket PATH` moves it). |
| `.supd.sessions` | The store: one `session=` block per name, with the directory, tmux session, model, the last transition and its time. A file from before #601 that carries `worktree=` is read as the directory. Written atomically after the pane exists. |
| `.supd.log` | The daemon's own log: started, the takeover, `recovered=N`, refusals and the stop. Capped at 1 MiB like the journal: a rotation keeps the newest half, so a long-lived daemon does not grow an unbounded file beside the checkout, and a restart appends to what is there instead of rewriting it (#676). |
| `.supd.refusal` | The last refusal: `session=`, `at=` and `sentence=`. |
| `.supd-casts/` | One recording per run, in asciinema's v3 format: a header with the pane's content geometry, then one `[interval, "o", text]` line per chunk the pane drew, plus an `[interval, "r", "COLSxROWS"]` line whenever the pane was resized (#699). Written by the pane watcher, which is already handed those bytes (#647); the store's `cast=` names the file a row belongs to, and the dashboard plays it back. A recording has no size cap: it stops growing only when the filesystem drops below 10% free, leaving a valid cast up to its last whole line (#649). |
| `.supd-events.jsonl` | The transition journal behind `GET /events?since=` and `subscribe`: one JSON line per transition with a monotonic cursor, capped at 1 MiB with the cursor preserved (#581). |
| `.supd.subscriptions` | The idle-notification pairs (#655): one `{"subscriber": …, "session": …}` line per armed subscription. Written when a pair is armed or removed, and read at daemon start so a live pair is armed again. |

A session's refusal lives in the root ledger `.supd.refusal` and its tmux pane;
there is no per-session file in a checkout, because the tool does not own the
directory it runs in (#600).

## The verbs

```bash
supd start [NAME] --dir DIR [--model NAME]
supd launch --dir DIR [--model NAME] [--name NAME]
supd send [--json] [--now|--queue|--force] NAME TEXT
supd tail NAME [--follow]
supd snapshot NAME [--at SECONDS] [--json]
supd wait NAME [--timeout 10m]
supd subscribe [--since N]
supd notify --as SUBSCRIBER --session SESSION
supd unnotify --as SUBSCRIBER --session SESSION
supd notifications
supd mcp [--as NAME]
supd attach NAME
supd dashboard [--addr 127.0.0.1:8766] [--auth-file FILE] [--allow-remote]
supd adopt SESSION [--name NAME] [--dir DIR] [--model NAME]
supd resume NAME
supd stop NAME
supd sessions [--json] [--all]
supd models [--json]
supd status [--json]
```

- **`models`** reads the picker's catalog from the account, with no session and
  no tmux: the same Bearer token `credentials.json` holds, `GET
  /api/v1/freebuff/models`, and the `freebucks.prices` and daily pools in the
  session body. It prints one `model=NAME price=P free=yes|no|unknown` line per
  row in catalog order and then `models=N free=F source=account`. `P` is the
  account's Freebucks rate (0 is free); a row with a daily pool and no rate is
  `free=yes` with `price=-`, and a row with neither is `free=unknown`. `--json`
  adds each row's key and recommended flag. A missing token or a rejected one
  (401) is named as such instead of printing an empty list.
- **A name is optional** (#653). `start` without a name takes the codename the
  daemon is offering — `status` prints it as `suggested`, and the dashboard's
  new-session form opens with it in the box. A codename is an adjective and an
  animal, `noble-numbat`, `mantic-minotaur`: the words are Ubuntu's own release
  codenames, downloaded once into `go/supd/codenames.txt` and embedded, so a
  phone suggests names with no network. The generator pairs the database's two
  vocabularies freshly, checks the pair against every row in the store and every
  live pane, and numbers a pair rather than repeating a name — the pool is a few
  thousand, so a taken suggestion is a retry. `launch` keeps naming itself after
  the directory (`plain-<basename>`), because that name says where it runs.
- **`start` and `launch`** are one session start (#600): the Freebuff client
  runs in a directory the caller already has, with no task metadata. The
  directory must exist, and a model that is passed must be one the client's
  picker would accept. `--model` itself is optional: left out, the session runs
  `DeepSeek V4.1 Flash Efficient`, so a start is reproducible instead of inheriting
  whatever the picker happened to hold. The daemon counts the live `fb-*`
  sessions first: at
  `--max-sessions N` it records `concurrent-session limit` against the name,
  prints the sentence and creates nothing, so the invisible pane the issue
  names is never parked. It then starts `tmux new-session -d -s fb-NAME -c
  DIR` running `freebuff --cwd DIR`, writes `dir=`, `model=` and `state=` to
  the store, and answers `session=NAME`. `launch` may omit the name; it is
  derived from the directory and numbered until free. A refused start (bad
  directory, a model the client would reject, no tmux or freebuff, a tmux that
  will not start, the launch gap) records the sentence in `.supd.refusal` and
  the journal and leaves no row and no pane. The client has no `--model` flag,
  so the daemon drives the picker itself: once the composer and its status
  line are drawn, it opens `/model`, walks the list until the requested name is
  the selected row, presses Enter, and reads the name back from the status
  line. The picker writes the client's one settings.json, so the daemon
  snapshots `freebuffModelKey` first and puts it back once the switch settles
  (#134). A name the picker does not offer refuses the launch and stops the
  pane, so no row claims a model the client is not running (#599).
- **`adopt`** takes a tmux session this daemon did not start under
  supervision (#643). supd supervises tmux panes, so a Freebuff running inside
  tmux is a session the moment its tmux name is `fb-NAME` and the store has a
  row: `adopt` renames the tmux session if it is called something else, reads
  the working directory from the pane, and writes the row in the running
  daemon, so `send`, `tail`, `wait`, `attach` and the dashboard work on it
  without a restart. The row is marked `adopted`, so `stop` drops it instead of
  leaving a `stopped` session nothing can resume, and a rebuild drops one whose
  pane is gone. A Freebuff running outside tmux cannot be adopted: there is no
  way to take over a process in another terminal, and the verb says so.
- **`resume`** refuses while the session is on a refusal (`stop` clears it) and
  brings the pane back in the stored `dir`, consuming a slot and the launch gap
  exactly as a start does.
- **`stop`** kills the pane, clears the refusal, records the transition and
  takes back a refusal this daemon derived from the limit once the stop leaves
  room.
- **`send`** types the caller's text into a live session unchanged: it pastes
  the exact bytes and presses Enter. Every one of these deliveries reads the
  bottom of the pane as a state. A pane showing `This session was released` is
  repaired first: the daemon presses the retry key that dialog prints (spaced
  by 8s, at most three times) and types the message at the composer that comes
  back (#665). The same dialog can appear only after the paste, because the
  client refuses the turn at that point. Then the client has already saved the
  message, so the daemon presses the dialog's Enter once without pasting the
  text again, waits for the released screen to go away, and answers `sent=yes`
  only after that. A dialog that survives the retry fails the send instead
  (#677). The default (`--now`) otherwise does not wait: a pane in a turn
  answers `session is busy` and nothing is typed. **`--queue`**
  answers at once with `queued=yes session=NAME ahead=N` and the daemon types
  the message when that pane is next at its composer, one message at a time
  and in order, so an instruction to a working agent is not lost to its turn
  or to an MCP client's request timeout (#659). **`--force`** pastes into the
  pane immediately even mid-turn: the caller chooses to interrupt, and the
  text lands in whatever the pane shows (#661). `--json` answers
  `{session, sent, queued, refused, reason}` instead of the line; a vendor
  refusal is recorded against the session and its pane is stopped until
  `stop`, and a name whose pane is gone is `session is not live`.
- **`tail`** prints the pane's recent lines (`tmux capture-pane -p`), and
  `--follow` opens one `watch` stream and captures the pane only when tmux
  reports it changed: an `activity` or `silence` event is the wakeup, and the
  capture after it prints only the lines this process has not printed yet.
- **`snapshot`** answers what a recording's screen was at one second (#695):
  `NAME`'s cast is read through the store, resolved inside `.supd-casts/`, and
  the v3 events up to `--at` (the end of the recording when it is left out)
  are drawn again. The renderer is the daemon's own fixed grid, so the CLI,
  the MCP `snapshot` tool and the dashboard's `/snapshot` route all print   the same rows at the recording's geometry, with trailing blanks trimmed. A
  live session snapshots what has been recorded so far, a half-written last line is
  ignored, and a cast whose header is not `"version": 3` is refused by its
  version instead of read with the wrong clock. A resize event moves the grid,
  so the answer's `cols` and `rows` are the size at the requested second, not
  the size the run began at (#699); a recording made before resize events
  existed still draws at its header's geometry. `--json` carries the session,
  the second drawn, `cols`, `rows` and the rows as `screen`.
- **`notify`** subscribes one session to another's turns (#655). It is an
  edge-triggered `wait`: the watcher's `silence` event buys one capture, a
  screen at the at-rest composer is the end of a turn, and the daemon types
  `2026-12-04 23:34:42.123    agent-603 is idling` into the subscriber's chat
  the way `send --force` types: now, into whatever the subscriber's pane shows,
  without waiting for its composer and without queueing the line. A subscriber
  mid-turn receives it inside that turn, and a released client gets the retry
  key the line's paste brings up (#679). The same screen on a later silence is not a
  second turn. `notifications` lists the pairs; `unnotify` removes one. The
  pairs are state in `.supd.subscriptions` and are rearmed at daemon start for
  the sessions that are still live; `stop` and a dead pane drop the pairs that
  named them.
  There is no period; a quiet pane costs nothing, Ctrl-C ends it, and a pane
  that goes away ends the stream with the daemon's sentence.
- **`wait`** blocks until the session goes from busy to idle, or until
  `--timeout` (default 10m) passes. It subscribes to the pane instead of
  reading it on a timer: an `activity` event arms the wait, the first
  `silence` after it is the wakeup, and that one capture is where the at-rest
  composer (`Enter a coding task`) is read. The pane is also read exactly once
  when `wait` starts — after the stream is open — so a turn whose output began
  while `send` was typing still arms the wait (#626); that first read is the
  only one before an event. Silence is the quiet interval the watcher's
  debounce measures, a capture whose text changed resets that timer, so the
  capture still happens —
  a pane is a screen, not an event — and a screen that is a dialog rather
  than the composer waits for the next silence. A session that was already
  idle never arms, so it times out. It answers `idle=yes session=…
  waited=…` or `timeout=yes …`. Idle is awaiting input, not finished; no
  result is read.
- **`subscribe`** streams the journal on one connection (#620): an `H since=…`
  header, the entries after `--since`, then every journaled lifecycle event —
  `started`, `resumed`, `stopped`, `refused`, `sent` — as it happens, one JSON
  object per line. It is the same journal schema and cursor `GET /events`
  answers, never a second format and never a poll. Ctrl-C closes it and the
  daemon forgets the reader; a slow reader is dropped with a final error frame
  instead of blocking anyone.
- **`dashboard`** serves a page on `127.0.0.1:8766` (`--addr` moves it, and a
  bind beyond loopback needs `--allow-remote` because it exposes the page, the
  terminal and `POST /session` to that network) in the calling process (#616,
  #622), over HTTPS only (#715): the certificate is signed in
  this process and kept in the root as `.supd-tls.crt` / `.supd-tls.key`,
  reused across restarts and re-signed when it expires or stops naming an
  address the machine has. A self-signed certificate is a prompt a browser
  remembers, not an identity; a real name still belongs to a proxy in front.
  A plain `http://` request on the port is answered with a redirect to the
  same URL over https (#717); nothing is served without TLS.
  It is a client, not a route:
  the page is served immediately from one `status` request and one `tail`
  request per live pane, then the browser holds one `EventSource` to
  `/events`, which the dashboard backs with one daemon `watch` subscription.
  A lifecycle event updates the rows — state, liveness, age — without reading
  a pane; a pane event captures exactly that pane and updates its badge. The
  page carries every session's name, dir, model, live, state and age, a
  `working` / `idle` / `not-live` badge from `paneBusy`/`paneIdle` in
  `wait.go`, and each pane's text collapsed and HTML-escaped. A pane a reader
  expands stays open across updates: the page remembers which `<details>` were
  open and reopens them after it applies a frame (#627). There is no refresh
  tag and no per-view `status`: a browser that disconnects closes the stream
  and costs the daemon nothing. Every other path is 404 and every
  other method is 405. The daemon's own `/status` and `/events` routes are
  untouched.

  With `--auth USER:PASS` the whole page asks for those credentials and each
  row grows a `terminal` button (#593). The button opens a panel that attaches
  to that session's tmux window: one WebSocket to `/term?session=NAME` in
  front of a pty this process allocates, `tmux attach-session` as the child,
  and the bytes copied both ways. The page draws it with the xterm.js build
  embedded in the binary (`assets/`, with `assets/vendor.json` naming the
  version, url and sha256 of each file for `vendor_test.go`), so the dashboard
  needs no network. The pty takes the browser's size and the route answers with
  the size the pty really has; closing the panel ends the client and the pty.
  `terminal: ignore size` reconnects with `tmux attach-session -f ignore-size`
  and draws the session at the size it already has, so a browser never
  re-wraps the pane for another viewer (#636); the preference is remembered,
  and while it is on a resize from the page is dropped. The box is on the page
  as well as in the panel (#638), because attaching is what resizes the
  window: a fresh profile has to be able to say no before the first terminal
  opens. Both boxes are one preference, and toggling either while a terminal
  is open reconnects. `fullscreen` asks the Fullscreen API for the panel, so
  the terminal is alone on the display and re-fits when the viewport changes
  (#640); Escape or the button leaves it, and closing the panel leaves it too.
  A `New session` form starts a session (#645) by sending the same `start` the
  CLI sends, so the page inherits the verb's rules — the slot limit, the launch
  gap, the refusal sentence — instead of keeping a second copy of them; it
  needs `--auth` for the same reason the terminal does. Its model box is the
  account catalog the `models` verb reads, one option per row with that row's
  price and free status; the client default stays the first option. A catalog
  that cannot be read falls back to the freeform box and the page says why. A row's directory and
  model follow the session too: on each silence event the daemon rereads the
  pane's working directory (`#{pane_current_path}`) and the model on the
  client's status line, writes the store when either moved and journals the
  change, so a `cd` or a `/model` shows up in the table as it happens and
  `status` stops reporting the model the session was started with. Nothing
  polls: the refresh rides the events the pane watcher already emits.

  Below the table is the archive (#647): every stopped session, with when it
  stopped and a `replay` button. The recordings are the same ones the daemon
  made while the session ran — a stopped pane has no screen left to read, so
  the cast is the only copy of what it showed. `replay` draws that cast in the
  same panel, at the speed it was recorded, with `pause`/`play` and a progress
  bar you can click to seek; the terminal's fullscreen button works there too.
  A row with no recording says so rather than offering a button that would show
  nothing. The replay panel can also snapshot (#695): an optional `at` box
  names the second (empty means the end of the recording), and `snapshot`
  shows the rows the daemon renders with a `save .txt` action. The page
  fetches the daemon's own answer, so it shows exactly what the CLI and the
  MCP tool print, and never a second terminal of its own.

  Without `--auth` the page is read-only and `/term` answers 403. Nothing here
  adds a Go dependency: `websocket.go` is the handshake and frame codec and
  `pty_linux.go` is the pty, so the daemon still builds on the phone with the
  standard library alone.
- **`attach`** refuses an unknown or stopped session and otherwise runs `tmux
  attach -t fb-NAME` in the caller's process: detaching returns to the shell
  and the daemon keeps serving every other session.
- **`sessions`** is one read: the store in memory plus one `tmux
  list-sessions`, never a process per row. It lists the sessions the machine
  has, and `--all` adds the archive: rows whose session is over, kept with
  their directory, model and recording (#647).
- **`status`** answers in one object: the daemon's pid and uptime, one row
  per session with `state`, `age` and `reason`, `slots` used and free, the
  last `refusal` and the wave's `next_launch` from `.supervisor-launch`.

Both reads answer the same row: `name`, `dir`, `model`, `tmux`, `live`,
`state`, `age` and `reason`, and no task fields: a session is exactly those
values (#600). A row also carries `archived` and `cast`: it is archived once
its session stops, and `cast` is the recording it left (#647). `status` keeps
the two apart — `sessions` for what exists, `archived` for what is over — so a
count is a count of the machine, not of its history. The pane is its only evidence: a pane that is gone
reads `stopped` rather than `unknown`, and after a daemon restart the row is
rebuilt from the store and the one `tmux list-sessions`, with the same `dir`
and `model`. `status` also carries `suggested`, the codename a start that names
nothing would take (#653), which is what a client prefills with.

`send` types the text into a live session exactly as given; `tail` reads the
pane and `attach` hands it to your terminal. Nothing here reads a result
file, infers a finished turn or keeps a turn log: `state` is what the daemon
recorded and the pane is the evidence (#603).

While a daemon is live, the artifact's own `start`, `resume` and `stop` refuse
rather than race it (#585): `.supd.pid` names a process `kill -0` still finds,
and the refusal names the pid and both ways out — mutate through `supd`, or
stop the daemon first. `send` goes through the daemon like every other verb. Routing those verbs through the daemon is #571; this is
the half that stops two owners.

## MCP

`supd mcp` is a stdio MCP server: one JSON-RPC 2.0 message per line in and
out, nothing else on stdout. It is a thin client of the daemon, so the tools
work whether or not this process was restarted by the client. The tools are
`spawn` (start a new session in an existing directory, with an optional name,
model and initial message; the answer carries the name it chose), `models`
(the account catalog with price and free status, as JSON, without a session),
`subscribe` (watch a session and receive its idle line in this one),
`unsubscribe`, `subscriptions`, `snapshot` (the screen a session's recording
showed at an optional second, as text rows), and `send` (type a message into
another session;
`mode: "now"` refuses a busy pane, `"queue"` delivers when it idles,
`"force"` types into it mid-turn). Delivery stays in the daemon; the MCP server only arms the pair or
queues the message.

A spawn with `notify: true` also arms the idle line for the caller before it
answers — the same pair `notify --as AS --session NAME` writes, named against
the session the daemon answered with — so a turn that ends as soon as the
child starts is not missed. Without the flag, or with `false`, a spawn arms
nothing. With no resolved subscriber the call refuses before anything is
created; an arming that fails still answers the session's name with
`notify=failed reason=…` and leaves the pane running.

`.agents/mcp.json` is read from the project root, its parent and the home
directory by the Freebuff CLI:

```json
{"mcpServers": {"supd": {"command": "/path/to/supd", "args": ["mcp"]}}}
```

The subscriber is `--as NAME` when given, else `SUPD_SESSION`, else the tmux
session this process was started in (`TMUX_PANE`), else the one live session
the daemon records for this process's working directory. Freebuff strips the
environment from an MCP child, so the directory fallback is what makes one
`~/.agents/mcp.json` entry serve every session; an ambiguous directory (two
live sessions there) is left unidentified rather than guessed. When the
default `.supd.sock` is not in the working directory, the server walks up to
the nearest parent that has one; a home config should pass `--root`, because
the daemon's root is not an ancestor of every session. A tool call that cannot
reach the daemon answers with the daemon's sentence as an MCP error result.

## The protocol

One request per connection, except `subscribe` and `watch`, whose answers are
the connection. Arguments are length-prefixed, so a string with a newline or a
quote reaches the daemon byte for byte:

```text
supd/2 N        N arguments follow
<length>        each argument's byte count, then exactly that many bytes
H ...           subscribe/watch only: the reader is registered
O <line>        a line for the caller's stdout; for subscribe/watch, one JSON journal event
P <json>        watch only: one pane event, {"session", "kind", "at"}
X <line>        a line for the caller's stderr
R <exit code>   the verb's answer; every other verb ends after it
```

A `subscribe` or `watch` connection stays open after `H`: the replayed and live
events arrive as `O` frames (and, for `watch`, pane events as `P` frames), and
only a drop, a pane that is gone or a daemon stop ends the stream. The daemon
still reads `supd/1` (one line per argument), where a newline was impossible to
carry.

The socket is the only way in, so a command that skipped it could not be a
second process creating a session. `status --json` does not shell out per
session: a read of any number of sessions is the store plus one tmux call.

## Tests

```bash
cd go && go test ./...
```

The lock's live, stale and foreign-boot cases, the store's round trip and
hand-written read, and a scripted start/refuse/stop round trip over a
temporary socket, plus the `kill -9` recovery, the gone-pane recovery and the
plain session's refusals. Two subscribers read the same start/refusal/stop in
cursor order, `--since` replays the journal `GET /events` answers and then
continues live, a killed `subscribe` client does not affect the next reader,
and a filled subscriber queue is dropped without stalling the journal. Two
daemons are also started at the same instant, before either has answered: one
serves and the other exits 0 naming it, which is the acceptance's "started at
once" rather than the second daemon run after the first replied. A fake event stream drives `wait` to success on
activity→silence, to a timeout with no events, and keeps the already-idle rule
(no capture, a timeout); `tail --follow` captures once per event and prints
only new lines, over a fake stream and again across the real socket and tmux;
the daemon's `watch` stream carries a pane event and a lifecycle event to its
readers; the dashboard's page has no refresh tag, and an SSE reader sees a
lifecycle frame update the rows and then a pane frame change that pane's badge
and text, in order. `wait`'s start read is driven by the same fake stream: a
busy pane with no activity event behind it arms the wait and the following
silence answers. The pane watcher is driven through the fake tmux and its
FIFO: each chunk arms a capture, a changed capture is one activity event, a
redraw that captures the same text is not (#633), the silence debounce resets
and then fires once, a quiet pane is never captured, stop closes the pipe and
removes the FIFO, and a dead session ends the channel. One source check
rejects a latched alert hook, an alert flag, a control client, a ticker or a
sleep in `panewatch.go`. The
page script
itself runs under node (the test skips when it is absent) to prove an open
pane stays open across an update. One test fails if `tailPoll`, `waitPoll`,
a sleep or a refresh tag comes back to the three readers. The tests
start no Freebuff and need no tmux server: the fake tmux is the test binary
itself, resolved through `FREEBUFF_TMUX`, so the vendor is never reachable
from a test.

### Its files are not the project's

At startup the daemon appends its own names — `.supd.pid`, `.supd.lock`,
`.supd.sessions`, `.supd.log`, `.supd.refusal`, `.supd-events.jsonl` — to the
checkout's `.git/info/exclude` when they are absent (#588). Running `supd`
therefore leaves `git status` clean, and `finish`'s `root=clean|dirty` reading
cannot mistake the machine's state for the agent's work. The socket is left out
because `--socket` may put it outside the root. A root that is not a git
checkout, or a git that cannot answer, starts exactly as before: the exclusion
is a courtesy, not a precondition.
