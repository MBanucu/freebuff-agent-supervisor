# ADR 0004: one binary, and its `supd` verb owns the sessions

- **Issue:** [#551](https://github.com/MBanucu/freebuff-agent-supervisor/issues/551),
  [#552](https://github.com/MBanucu/freebuff-agent-supervisor/issues/552)
- **Supersedes:** the "one bash file, no daemon" half of
  [VISION.md](../../VISION.md) point 6, and the
  [runtime decision](runtime.md) sentence that keeps the bash artifact as the
  shipped tool until the last slice.
- **Decided:** 2026-12-03 by the repository owner.
- **Status:** accepted.

## The decision

The shipped artifact is **one static `spawn-freebuff-agent` binary**
(`CGO_ENABLED=0`, `linux/arm64` and the other cross targets CI builds), and the
singleton that owns this machine's sessions is a **verb of that binary**,
`spawn-freebuff-agent supd`, not a second program to install.

`supd` holds a `flock` on `$ROOT/.supd.sock`, answers on that socket, and is the
only thing that may start a session. A caller that wants a session asks the
daemon; a caller that cannot reach it reports the machine as unreachable rather
than launching behind the daemon's back.

## Why the one-file contract is dropped

Point 6 protected two things: that installing is a copy, and that there is no
runtime to babysit. One static binary keeps both. What the one-file contract
also did — because a bash file has no shared memory between invocations — was
force every caller to race: three loops on one phone each read the vendor's
refusal state from files, each decided it had a slot, and the second and third
launch burned the slot check and, twice on this machine, poisoned a brief the
vendor had only refused for concurrency. A single owner for the slot decision is
the only place that bug can be fixed; it cannot be fixed per caller.

## What this does not license

- No database and no external state store. The daemon keeps what it knows on the
  filesystem it already owns, and a restart re-reads the worktrees and
  `.agent-result` files.
- No long-lived process that outlives its checkout: if `$ROOT` moves or is
  deleted, the daemon's lock goes with it.
- No new command surface for a person. Every fact the daemon holds is served by
  an existing read (`status`, `sessions`, `recordings`) first; the socket is how
  those reads stop being recomputed from three places.
- The daemon never merges, pushes to a shared branch or kills a session a caller
  did not name. Point 7 of the vision is untouched.

## Migration

The bash artifact stays the oracle and remains runnable from a checkout while
the verbs move into the binary slice by slice
([#553](https://github.com/MBanucu/freebuff-agent-supervisor/issues/553)). The
concatenated `src/` tree is deleted only once its last verb has a Go
implementation with a test that would fail without it.
