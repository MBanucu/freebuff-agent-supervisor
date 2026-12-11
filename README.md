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

`supd` is one static binary. `go test ./...` is the gate. Nix is optional:
`nix build` and `nix run` do the same through the flake, and `nix develop`
provides the toolchain — see [`docs/development.md`](docs/development.md#nix-optional).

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
| `start NAME --dir DIR [--model M \| --model-key K]` | run the Freebuff client in `DIR` in tmux session `fb-NAME`, record the row |
| `launch --dir DIR [--model M \| --model-key K] [--name NAME]` | the same start with a name derived from the directory |
| `send [--json] [--now\|--queue\|--force] NAME TEXT` | type the text into a live pane unchanged; queue it for idle or force it into a busy pane |
| `tail NAME [--follow]` | print the pane's recent lines, and with `--follow` the ones it has not printed |
| `wait NAME [--timeout 10m]` | block until a busy pane goes quiet at rest, or answer `timeout=yes` |
| `subscribe [--since N]` | print journal events as they happen on one connection; `--since` replays first |
| `notify --as SUB --session NAME` | type an idle line into `SUB`'s chat when `NAME` finishes a turn |
| `unnotify --as SUB --session NAME` | stop that subscription |
| `notifications` | list the armed subscriptions |
| `models [--json]` | list the picker's catalog from the account, with price and free status, without a session |
| `mcp [--as NAME]` | serve `spawn`, `models`, `subscribe` and `send` as MCP tools over stdio |
| `attach NAME` | run `tmux attach` for the pane, refusing one that is gone |
| `dashboard [--addr 127.0.0.1:8766] [--auth-file FILE] [--allow-remote]` | serve a read-only browser view of the sessions and their panes over HTTPS |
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
launch too soon after the last proven one. The number is a precaution against a
wave being read as one script, not a measured vendor threshold: no launch-spacing
rule has been observed, and launches 172 s apart have been accepted (#533).

`--http ADDR` (default `127.0.0.1:0`) serves read-only `GET /status` and
`GET /events?since=CURSOR`; every other path is 404 and every other method 405.

`start`/`launch --text TEXT` and `send [--json] NAME TEXT` pass the string to
the client unchanged: one bracketed paste and Enter once its composer appears,
and a refusal is read back from the pane (#602). A pane showing the client's
`This session was released` dialog is not treated as busy: the daemon presses
the `Enter: retry` key the dialog prints (spaced, at most three times) and
types the message at the composer that comes back (#665). `send` does not wait: a pane
in a turn answers `session is busy` and nothing is typed. `send --queue`
answers at once with the queue position and the daemon types the message when
that pane is next at its composer, in order, without holding the daemon lock
while it waits (#659). `send --force` pastes into the pane immediately even
mid-turn, so the caller chooses between refusing, waiting, and interrupting
(#661). `tail NAME [--follow]` reads
the pane when tmux reports it changed and `attach NAME` hands it to your
terminal (#603, #622). `wait NAME [--timeout 10m]` arms on a busy alert and
reads the pane once at the first silence after it, answering `idle=yes` only
if the at-rest composer is there, or `timeout=yes` after `--timeout` (#614,
#622); idle means awaiting input, not finished, and a session that was already
idle times out. Nothing parses a result file, infers a finished turn or keeps a
turn log: `state` is what the daemon recorded and the pane is the evidence.

`dashboard [--addr 127.0.0.1:8766]` serves a read-only page over HTTPS on this
machine; an `--addr` beyond loopback needs `--allow-remote`, because it exposes
the page, the terminal and `POST /session` to everything that can route to it.
Credentials come from `--auth-file FILE` or `SUPD_DASHBOARD_AUTH`, so the
password stays out of argv; `--auth USER:PASS` still works and warns. The
certificate is signed by the
process itself and kept in the root (`.supd-tls.crt`, `.supd-tls.key`): a
browser asks once, and importing that file as a user certificate on the phone
removes the prompt; a real name and a real chain still belong to a proxy in
front. There is no plaintext mode: a plain `http://` request on that port is
answered with a redirect to the same address over https. It lists every session with name, directory,
model, liveness, state, age and a `working` / `idle` / `not-live` badge, shows
each live pane's text collapsed and escaped, and then updates the page over
Server-Sent Events: a lifecycle
event refreshes the rows and a pane event captures that one pane. It is a
client: it reads the same daemon `status` and `tail` requests and one
subscription, adds no daemon route or state, and writes nothing (#616, #622).

`subscribe [--since N]` keeps one connection open and prints one JSON journal
event per line as it happens (#620). `--since` replays the entries after that
cursor, then the stream continues live — the same schema and order as
`GET /events?since=N`. A reader that stops reading is dropped with a final
error frame instead of blocking the daemon or another subscriber, and the
subscription is held in memory only.

`notify --as SUBSCRIBER --session SESSION` subscribes one session to another's
turns: when the watched pane comes back to its at-rest composer, the daemon
types `2026-12-04 23:34:42.123    agent-603 is idling` into the subscriber's
chat, through the same composer wait and paste as `send`. The pairs are state
in the root (`.supd.subscriptions`) and are armed again after a daemon restart,
so a supervisor's watch is not lost to a deploy. `mcp` serves `spawn`,
`subscribe`, `unsubscribe`, `subscriptions` and `send` over stdio to an
agent's MCP client. `spawn` starts a new session in a directory (`dir`), with
an optional `name`, `model` and initial `text`, and answers with the name it
chose; without a name the daemon takes its next codename (#666).
The `send` tool takes `mode: "now"` (default), `"queue"` or `"force"`. A
project-level `.agents/mcp.json` looks like this (for every project at once,
put the same entry in `~/.agents/mcp.json`, with `--root` naming the daemon):

```json
{"mcpServers": {"supd": {"command": "/path/to/supd", "args": ["mcp"]}}}
```

The server takes this session's name from `--as`, `SUPD_SESSION`, the tmux
session it was started in, or the one live session the daemon records for its
working directory; when the default socket is not in the working directory it
walks up to the daemon's root. The same config therefore works in a worktree,
and in `~/.agents/mcp.json` it works for every session: Freebuff strips the
environment from an MCP child, but the session's directory is still its cwd.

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
android/          an optional Android launcher that starts `supd dashboard` in Termux
docs/             development notes and vendor context
changelog.d/      one fragment per pull request
```

## License

freebuff-agent-supervisor is free software: you can redistribute it and/or
modify it under the terms of the GNU General Public License as published by the
Free Software Foundation, either version 3 of the License, or (at your option)
any later version.

It is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with
it. If not, see <https://www.gnu.org/licenses/>; the canonical text is in
[LICENSE](LICENSE).
