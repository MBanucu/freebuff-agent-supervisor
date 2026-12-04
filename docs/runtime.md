# Runtime

- **Decision:** [#355](https://github.com/MBanucu/freebuff-agent-supervisor/issues/355),
  [ADR 0004](adr/0004-one-binary-daemon.md)

The shipped tool is one static Go binary, `supd`, built from `go/supd`. There is
no generated artifact and no shell dependency.

## What runs

- `supd` is the daemon: one process per root, held by `.supd.lock`, answering on
  a Unix socket (`.supd.sock`).
- The `supd` client in the same binary forwards a verb to that daemon, so no
  second process creates a session.
- A session is `freebuff --cwd DIR` in tmux session `fb-NAME`. `freebuff` is
  resolved from `FREEBUFF_BIN`, then `PATH`, then `~/.local/bin/freebuff`; tmux
  from `FREEBUFF_TMUX`, then `PATH`.
- `date` is resolved through `lookPath` rather than `exec.LookPath`; Android's
  seccomp policy kills the latter (#572). The same rule applies to every
  external program.

## What it needs

`tmux`, `freebuff`, and a writable root for the daemon's state. `git` is not a
runtime dependency: the tool never runs it.

## Android and Termux

The binary is built `CGO_ENABLED=0` and cross-compiles to `arm64`; the original
constraints that shaped the scheduler and the cast writer are recorded in
[`termux.md`](termux.md) and [`tui-constraints.md`](tui-constraints.md), which
describe the deleted bash tool where they name it.

## Distribution

Copy the binary and run it. `supd --root DIR` creates the state files beside the
checkout; nothing is installed system-wide.
