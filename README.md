# freebuff-agent-supervisor

Run and inspect Freebuff sessions from one daemon. One process per machine owns
every session, counts the account's slots, spaces launches and answers for what
is running.

The tool does not own git. What the agent does with the code is the agent's
work; the supervisor does not run `git`.

## Build

```bash
cd go
CGO_ENABLED=0 go build -o supd ./supd
```

`supd` is one static binary. `go test ./...` is the gate.

## Run

```bash
./supd --root . --max-sessions 3 &      # the daemon
./supd --root . start NAME --dir DIR --model MODEL
./supd --root . status --json
```

Every command reaches the running daemon over a Unix socket in the root
(`--socket PATH` moves it). A second daemon on the same root prints the live
one's pid and exits 0.

| Verb | What it does |
| --- | --- |
| `start NAME --dir DIR --model M` | run the Freebuff client in `DIR` in tmux session `fb-NAME`, record the row |
| `launch --dir DIR --model M [--name NAME]` | the same start with a name derived from the directory |
| `send [--json] NAME TEXT` | type the text into a live pane unchanged; `--json` answers one object |
| `tail NAME [--follow]` | print the pane's recent lines, and with `--follow` the ones it has not printed |
| `wait NAME [--timeout 10m]` | block until a busy pane goes quiet at rest, or answer `timeout=yes` |
| `subscribe [--since N]` | print journal events as they happen on one connection; `--since` replays first |
| `attach NAME` | run `tmux attach` for the pane, refusing one that is gone |
| `dashboard [--addr 127.0.0.1:8766]` | serve a read-only browser view of the sessions and their panes |
| `resume NAME` | bring the pane back in the stored directory, consuming a slot and the launch gap |
| `stop NAME` | kill the pane and record `stopped` |
| `sessions [--json]` | the store plus one `tmux list-sessions` |
| `status [--json]` | the machine in one object: pid, rows, slots, last refusal, next launch |

A session is a name, a directory and a model. A row carries `name`, `dir`,
`model`, `tmux`, `live`, `state`, `age` and `reason`, and no task metadata. A
pane that is gone reads `stopped`.

`--max-sessions N` is the account's concurrent-session limit as the operator
states it (`0`, the default, means it was not stated). At the limit a start is
refused with the sentence in `.supd.refusal`, and nothing is created.
`--launch-gap N` (default 600 s, `FREEBUFF_LAUNCH_GAP`, `0` disables) refuses a
launch too soon after the last proven one.

`--http ADDR` (default `127.0.0.1:0`) serves read-only `GET /status` and
`GET /events?since=CURSOR`; every other path is 404 and every other method 405.

`start`/`launch --text TEXT` and `send [--json] NAME TEXT` pass the string to
the client unchanged: one bracketed paste and Enter once its composer appears,
and a refusal is read back from the pane (#602). `tail NAME [--follow]` reads
the pane when tmux reports it changed and `attach NAME` hands it to your
terminal (#603, #622). `wait NAME [--timeout 10m]` arms on a busy alert and
reads the pane once at the first silence after it, answering `idle=yes` only
if the at-rest composer is there, or `timeout=yes` after `--timeout` (#614,
#622); idle means awaiting input, not finished, and a session that was already
idle times out. Nothing parses a result file, infers a finished turn or keeps a
turn log: `state` is what the daemon recorded and the pane is the evidence.

`dashboard [--addr 127.0.0.1:8766]` serves a read-only page on loopback. It
lists every session with name, directory, model, liveness, state, age and a
`working` / `idle` / `not-live` badge, shows each live pane's text collapsed
and escaped, and then updates the page over Server-Sent Events: a lifecycle
event refreshes the rows and a pane event captures that one pane. It is a
client: it reads the same daemon `status` and `tail` requests and one
subscription, adds no daemon route or state, and writes nothing (#616, #622).

`subscribe [--since N]` keeps one connection open and prints one JSON journal
event per line as it happens (#620). `--since` replays the entries after that
cursor, then the stream continues live — the same schema and order as
`GET /events?since=N`. A reader that stops reading is dropped with a final
error frame instead of blocking the daemon or another subscriber, and the
subscription is held in memory only.

## What is not here yet

The bash CLI (`spawn-freebuff-agent`), its concatenated build, the dashboard
it served and the `fbgo` port it measured were deleted in #606; the current
`dashboard` verb is a read-only view of `supd` sessions, not that board.
Git-based commands (`finish`, `land`, `rebase`, `reuse`, `gc`, `pool`) went
with them.

## Layout

```text
go/supd/          the daemon, the store, the journal, the socket client and the tests
go/supd/README.md the verbs, the state files, the protocol and the HTTP surface
docs/             development notes and vendor context
changelog.d/      one fragment per pull request
```
