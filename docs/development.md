# Development

The map of this repository and the recipes for changing it. Read
[`AGENTS.md`](../AGENTS.md) first for the rules; this file explains where things
live and how a change lands.

Everything is deviceless: the Go suite uses a fake tmux and fixture panes, so no
Freebuff session, account slot, `gh` or network is needed. Nothing starts a real
agent.

## The map

| Path | What lives there |
| --- | --- |
| `go/supd/main.go` | argv, globals (`--root`, `--socket`, `--max-sessions`, `--launch-gap`, `--http`), the state-file names, the socket listener and the client that forwards a verb to the daemon. |
| `go/supd/daemon.go` | the one-daemon lock, recovery (`rebuild`), the dispatch table, discovery of tmux, and the refusal ledger and its journal. |
| `go/supd/verbs.go` | one function per verb — `start`/`launch`, `resume`, `stop`, `sessions`, `status` — plus the JSON row shape and the launch-gap gate. |
| `go/supd/store.go` | the session row (`name`, `dir`, `tmux`, `model`, `state`, `at`, `reason`) and its atomic file. |
| `go/supd/journal.go` | the append-only transition journal behind `GET /events`. |
| `go/supd/lock.go` | the `flock` and its pid/boot record. |
| `go/supd/lookpath.go` | resolution without `exec.LookPath` (Android seccomp, #572). |
| `go/supd/*_test.go` | the store, lock, exec guard and the round-trip suite with the fake tmux. |
| `go/supd/README.md` | the verbs, the state files, the protocol and the HTTP surface. |
| `scripts/changelog.sh` | renders `changelog.d/` into `CHANGELOG.md`'s Unreleased region. |
| `docs/` | this guide, the runtime note, vendor context and ADRs. |
| `changelog.d/` | one fragment per behaviour change, named for its issue. |

There is no shell implementation. `spawn-freebuff-agent`, `src/`, `build.sh`,
the HTML dashboard, `fbgo` and the deviceless shell suite were deleted in
#606; do not reintroduce a second implementation or a generated artifact.

## Checks

```bash
cd go
gofmt -l .
go vet ./...
go test ./...
```

CI runs `go test ./...` in the `deviceless` job and `gofmt`/`go vet` in the
`gui` job (a required check name kept from the deleted dashboard). Both answer
`merge_group`.

## Adding a verb

1. Add the function in `verbs.go` (or its own file if it grows), returning
   `([]string, []string, int)` — stdout lines, stderr lines, exit code.
2. Add the case in `daemon.dispatch`, and to the usage text in `main.go`.
3. If it starts or stops a pane, take `d.mu` and write the row through
   `store.save`; append the transition to the journal.
4. Test it in `roundtrip_test.go` against the fake tmux; a test may build a
   temporary directory, but no test and no production path runs `git`.
5. Add `changelog.d/<issue>.md` with a `### Added`/`### Changed` section.

## State

Everything the daemon keeps lives in the root: `.supd.pid`, `.supd.lock`,
`.supd.sock`, `.supd.sessions`, `.supd.log`, `.supd.refusal`,
`.supd-events.jsonl`. A session's directory belongs to the caller; the tool
writes nothing into it.

## Changelog

`changelog.d/` is rendered between the markers in `CHANGELOG.md`:

```bash
scripts/changelog.sh > /tmp/body
# splice the body between <!-- changelog:begin --> and <!-- changelog:end -->
```

A fragment whose first line is not one of the six Keep a Changelog sections, or
whose filename carries no issue number, is refused by name.

## History

The bash tool and its suite are in git history, not in this tree. The decisions
that shaped them remain in `docs/adr/`; those pages describe the deleted tool
where they say so.
