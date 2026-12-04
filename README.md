# freebuff-agent-supervisor

Run and inspect Freebuff sessions from one daemon. One process per machine owns
every session, counts the account's slots, spaces launches and answers for what
is running.

The tool does not own git. Branches, worktrees, commits and pull requests are
the agent's work: the brief names them, and the agent runs them with the
repository's own tooling. No code here invokes `git`.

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
| `resume NAME` | bring the pane back in the stored directory, consuming a slot and the launch gap |
| `stop NAME` | kill the pane and record `stopped` |
| `sessions [--json]` | the store plus one `tmux list-sessions` |
| `status [--json]` | the machine in one object: pid, rows, slots, last refusal, next launch |

A session is a name, a directory and a model. A row carries `name`, `dir`,
`model`, `tmux`, `live`, `state`, `age` and `reason`; there is no worktree,
branch or brief. A pane that is gone reads `stopped`.

`--max-sessions N` is the account's concurrent-session limit as the operator
states it (`0`, the default, means it was not stated). At the limit a start is
refused with the sentence in `.supd.refusal`, and nothing is created.
`--launch-gap N` (default 600 s, `FREEBUFF_LAUNCH_GAP`, `0` disables) refuses a
launch too soon after the last proven one.

`--http ADDR` (default `127.0.0.1:0`) serves read-only `GET /status` and
`GET /events?since=CURSOR`; every other path is 404 and every other method 405.

## What is not here yet

A start opens the client; it does not type a brief. The brief, readiness and
submission proof, refusals read from the pane, and `send`/`tail`/`attach` are
the next slices (#602, #603). Until they land, this binary starts and steers
sessions through tmux directly.

The bash CLI (`spawn-freebuff-agent`), its concatenated build, the HTML
dashboard and the `fbgo` port it measured were deleted in #606. Git-based
commands (`finish`, `land`, `rebase`, `reuse`, `gc`, `pool`) went with them.

## Layout

```text
go/supd/          the daemon, the store, the journal, the socket client and the tests
go/supd/README.md the verbs, the state files, the protocol and the HTTP surface
docs/             development notes and vendor context
changelog.d/      one fragment per pull request
```
