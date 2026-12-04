# supd — one server per machine owns every session (#552)

On 2026-12-03 three leftover probe sessions held every vendor slot while two
builders waited on a concurrency modal nobody could see. Each caller started
sessions itself, so no caller could know the machine was full. This daemon is
the one process allowed to create one: `start`, `resume` and `stop` reach it
over a socket, and it is what counts the slots.

It is a slice of the [Go migration](../docs/runtime.md), not the shipped tool:
`spawn-freebuff-agent` is still the bash artifact, and this daemon answers for
the verbs below and nothing else.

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

```bash
./supd --root . --max-sessions 3 &
./supd --root . status --json | sed -n 's/.*"http": "\([^"]*\)".*/\1/p'
```

## The state it keeps, all in the root

| Path | What it is |
| --- | --- |
| `.supd.lock` | The `flock` that keeps the daemon one per machine. The kernel drops it when the process dies, so a `kill -9` leaves nothing to clean up by hand. It also carries the holder's pid and socket, so a second daemon started at the same instant names the first even before the pid file exists. |
| `.supd.pid` | `pid=`, `boot=`, `start=` and `socket=`. A second `supd` reads it, prints `already running pid=… socket=…` and exits 0. A lock whose pid is gone or whose boot id differs is taken over, with a line in `.supd.log` saying so. |
| `.supd.sock` | The Unix socket every command goes through (`--socket PATH` moves it). |
| `.supd.sessions` | The store: one `session=` block per name, with the worktree, tmux session, the brief hash `start --brief` was given, the model, the last transition and its time. A plain session adds `kind=plain` and `dir=` and leaves the worktree and brief empty. Written atomically after the worktree and the session exist. |
| `.supd.log` | The daemon's own log: started, the takeover, `recovered=N`, refusals and the stop. |
| `.supd.refusal` | The last refusal: `session=`, `at=` and `sentence=`. |
| `.supd-events.jsonl` | The transition journal behind `GET /events?since=`: one JSON line per transition with a monotonic cursor, capped at 1 MiB with the cursor preserved (#581). |

A session's own worktree still carries the artifact's `.refusal` and
`.supervisor.log`, and a refusal recorded against a session is written there
as well as in the root ledger — the same two places `status` and `refusal_record`
already read.

## The verbs

```bash
supd start NAME [--model NAME] [--branch BRANCH] [--base REF] [--brief HASH]
supd launch --dir DIR --model NAME
supd resume NAME
supd stop NAME
supd sessions [--json]
supd status [--json]
```

- **`start`** counts the live `fb-*` sessions before it spends anything. At
  `--max-sessions N` it records `concurrent-session limit` against the
  session that hit it, prints the sentence and creates nothing — no worktree,
  no tmux pane — so the invisible pane the issue names is never parked. That
  sentence is the daemon's own, not one the vendor gave: the vendor never saw
  the start. Only a sentence already in a worktree's `.refusal`, which a
  later `start` or `resume` reads back, is the vendor's. Below the limit it
  cuts the worktree, starts `tmux new-session -d -s fb-NAME -c WORKTREE`,
  then writes the store; a failure after the worktree or the session exists
  takes both back. `--brief HASH` records the brief hash the caller
  submitted, so the store holds it and `sessions --json` and `status --json`
  return it beside the worktree and the model.
- **`launch`** is the other kind of session (#590): the Freebuff client runs in
  a directory the caller already has, with no worktree, branch, brief, task or
  PR. It validates that `--dir` names an existing directory and that `--model`
  is a model name the client can take, starts `tmux new-session -d -s
  fb-plain-<basename> -c DIR` running `freebuff --cwd DIR`, writes `kind=plain`,
  `dir=` and `model=` to the store, and answers `session=NAME`. The name is
  derived from the directory and numbered until free, because the pane and its
  slot share the `fb-` space with the agent sessions. A refused launch (bad
  directory, a model the client would reject, no tmux or freebuff, a tmux that
  will not start) records the sentence in `.supd.refusal` and the journal and
  creates no row and no pane. The client has no `--model` flag and its picker is
  the only switch, so the daemon records the chosen model as the session's
  metadata; driving the picker is the dashboard slice (#587).
- **`resume`** refuses while the worktree's `.refusal` stands (`stop` is what
  clears a refusal), and relaunches the pane in the worktree the session
  left.
- **`stop`** kills the pane, clears the worktree's `.refusal`, records the
  transition and takes back a refusal this daemon derived from the limit once
  the stop leaves room.
- **`sessions`** is one read: the store in memory plus one `tmux
  list-sessions`, never a process per row.
- **`status`** answers in one object: the daemon's pid and uptime, one row
  per session with `state`, `age` and `reason`, `slots` used and free, the
  last `refusal` and the wave's `next_launch` from `.supervisor-launch`.

A plain row is not an agent row, and the reads say so. `sessions --json` and
`status --json` give it `name`, `kind`, `dir`, `model`, `tmux`, `live`,
`state`, `age` and `reason` — and no `worktree` or `brief` — while an agent row
keeps exactly the shape it had. A plain session has no worktree and no result
file, so the pane is its only evidence: a pane that is gone reads `stopped`
rather than `unknown`, and after a daemon restart the row is rebuilt from the
store and the one `tmux list-sessions`, with the same `dir` and `model`.

`send`, `finish` and `land` are named by the issue and refused by this slice
with exit 2, naming the artifact's command: they type into a session and
land a PR, and neither is answered here yet.

While a daemon is live, the artifact's own `start`, `resume` and `stop` refuse
rather than race it (#585): `.supd.pid` names a process `kill -0` still finds,
and the refusal names the pid and both ways out — mutate through `supd`, or
stop the daemon first. `send` is not gated, because steering a live pane is not
a machine mutation. Routing those verbs through the daemon is #571; this is
the half that stops two owners.

## The protocol

One request per connection, one line per frame:

```text
supd/1 N        N arguments follow, one line each
O <line>        a line for the caller's stdout
X <line>        a line for the caller's stderr
R <exit code>   the verb's answer; the connection ends after it
```

The socket is the only way in, so a command that skipped it could not be a
second process creating a session. `status --json` does not shell out per
session: a read of 262 worktrees is the store plus one tmux call, and
`TestSessionsOver262WorktreesBoundsTheRowRead` bounds that row read — in
process, so the number is the daemon's own and not the spawn of a CLI around
it — at 100 ms warm.

## Tests

```bash
cd go && go test ./...
```

The lock's live, stale and foreign-boot cases, the store's round trip and
hand-written read, and a scripted start/refuse/stop round trip over a
temporary socket, plus the `kill -9` recovery and the 262-worktree read. Two
daemons are also started at the same instant, before either has answered: one
serves and the other exits 0 naming it, which is the acceptance's "started at
once" rather than the second daemon run after the first replied. The tests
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
