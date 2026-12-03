# fbgo — the Go port spike (#354)

A throwaway module, not shipped and not built by anything the tool ships. It
exists to answer one question with a working slice and measured numbers: is a
Go migration of `spawn-freebuff-agent` worth it?

The shipped tool stays the one bash file. Nothing here is on `PATH` for a user,
`build.sh` does not see this tree, and `spawn-freebuff-agent` is not renamed,
moved or edited.

## The hybrid

`fbgo` accepts `--root DIR` before the command like the artifact, resolves the
root the same way (`FREEBUFF_SUPERVISOR_ROOT`, then `--root`, then
`git rev-parse --show-toplevel`), and then:

- implements two read paths in Go (below);
- `exec`s the bash artifact for every other command with the argv it was given,
  stdin/stdout/stderr inherited and no wrapper process, so the exit status,
  the streams and the signals are the artifact's own.

That is what lets the deviceless suite run against this binary before the port
is finished: `FB_TOOL=go/fbgo ./spawn-freebuff-agent-test.sh`.

The artifact is found through `FREEBUFF_BASH_ARTIFACT`, then as
`../spawn-freebuff-agent` next to the binary (a checkout's `go/fbgo` finds it at
the repository root), then as `spawn-freebuff-agent` on `PATH`.

## What is ported

- **`export --format json`** — the `python3` renderer in `src/90-export.sh` with
  no Python: the same normalised messages (`role`, `variant`, `timestamp`,
  `content`, `blocks`, `raw` for an unknown variant), the same `--all` wrapper,
  the same exit codes (3/4/5/6), the same `state=partial` retry, the same
  atomic `--out` write at mode 0600 and the same `path=... messages=... bytes=...
  chat=...` summary. `--format md`, `--format txt`, `--raw`, `--from-record`
  and `--scrollback` are delegated: those read a store, a cast or a pane with
  no Go reader behind them yet.
- **`recordings --json`** — the cast index without bash, awk and sed: one row
  per worktree with a cast, newest first, with the sidecar's duration and size,
  the header's start, the branch from the gitdir's `HEAD`, the issue from
  `.supervisor-gh`/`.task.md`, the result state, `live` from the same `tmux`,
  the redacted excerpt and the disk total. `recordings` without `--json` and
  `--prune` are delegated.

`status --json` was the issue's second pick and is **not** ported. It is the
densest read path in the tool: its JSON is a serialisation of the pane
classifier (`src/70-evidence.sh`), the hour ledger and the account API
(`src/50-refusal.sh`), the transition ledger, `gh`, `stty` and `tmux`, and each
of those has a bash-only contract the suite pins. The issue allows the
substitution — `recordings --json` is a real read path (files, gzip, git, tmux,
regex redaction, JSON) — and the reason is the timebox: the ported
`status --json` would have been a rewrite of the classifier rather than a
measurement of a port.

## Build and compare

```bash
./go/build.sh                    # go/fbgo, CGO_ENABLED=0
./go/build.sh --arm64 --out /tmp/fbgo-arm64
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -o fbgo .

./go/parity-smoke.sh             # artifact vs fbgo, side by side
FB_TOOL=$PWD/go/fbgo ./spawn-freebuff-agent-test.sh --no-wait --jobs 4
```

`parity-smoke.sh` builds a throwaway repository and runs both binaries on the
same argv, comparing exit codes, stderr and output; `.github/workflows/go.yml`
runs the deviceless suite against `fbgo` instead — the whole set when the diff
touches `go/`, `src/`, the artifact or `build.sh`, which is where a delegation
change could hide, and the areas it touches otherwise (#461). `go` is not a
dependency of the project: this tree is ignored by `build.sh`, by the install
and by both suites (except as `FB_TOOL`).

## What was awkward

The bash assumptions the port had to reproduce, in the order they bit:

1. **`$0`-relative paths.** `export` finds the chat store from
   `FREEBUFF_CONFIG_DIR`/`XDG_CONFIG_HOME`/`HOME`, and the artifact finds its
   stylesheet from `$0`. A binary has no `$0` to read, so `fbgo` resolves the
   artifact from `FREEBUFF_BASH_ARTIFACT`, then beside itself, then above
   itself. A review copy of both files in one directory works; a binary moved
   alone does not.
2. **The clock is a command.** The suite's `fake_clock` shadows `date` on
   `PATH`, and bash's `--stale` and `age_seconds` read it. `time.Now()` would
   have made the port disagree with the suite, so the port runs `date` too —
   the fixture, not the code, is what has to change for a migration.
3. **`set -e` and output ordering.** `recordings --json` streams one object at
   a time; the port builds the document in memory, so a failure halfway now
   prints nothing instead of a truncated array. Nothing in the suite depends
   on the partial output, and the port is the stricter of the two.
4. **JSON escaping.** `json_str` escapes only control bytes, `"` and `\` in
   the C locale and leaves `<`, `>` and `&` alone; `encoding/json` escapes
   those three unless the encoder disables HTML escaping. `fbgo` writes its
   own string escaper for the fields bash escapes, byte for byte.
5. **Signal handling.** Delegation is `exec`, so the artifact receives the
   terminal's signals exactly as before; a fork-and-copy-exit-code wrapper
   would have broken `tail --follow` and `attach`.
6. **Pane bytes.** Nothing in the two ported commands touches a pane, but the
   delegated `status` does: the port keeps it out of the Go path rather than
   reimplementing the classifier's byte rules. That is why `status --json` is
   the substitution the issue allows for.
7. **The bug the port exposed.** A first cut of the dispatch read the `--json`
   flag without setting it, so every `recordings --json` was silently
   delegated; the parity script passed for the wrong reason until the two
   commands were compared on a repository where the outputs differ. Byte
   parity against a delegating binary is not evidence, which is why
   `parity-smoke.sh` compares document content and the suite runs the areas.

## supd

`go/supd` is not part of the spike's measurement: it is #552's daemon, the one
process allowed to create a session, with a singleton lock, a store rebuilt
from tmux and the worktrees after a crash, and `status --json` in one read.
It is a command of its own — `cd go && CGO_ENABLED=0 go build -o supd ./supd`
— and it never delegates to the artifact. [`supd/README.md`](supd/README.md)
is its page.

## Differences the port found

- **The suite's clock is a fake `date` on `PATH`.** `recordings --stale` and
  `age_seconds` read `date +%s` in bash, so a Go port that used `time.Now()`
  would disagree with the rows under test. `fbgo` runs `date` for those values,
  which works but says the fixture would have to change for a real migration.
- **`gzip` is optional in bash.** `record_cast_read` needs `gzip` on `PATH` and
  fails without it; Go's `compress/gzip` does not, so a machine without `gzip`
  would list a cast the bash command skips.
- **Float rendering of `input`/`output` values.** `json.loads` turns `1.0`
  into a float and `json.dumps` writes `1.0`; Go keeps the literal number, so a
  JSON document carrying a float renders it as it was written. Integers — every
  value in the fixtures — are identical.
- **`str()` of a list or object.** A non-string `content` goes through Python's
  `repr` in bash and through JSON here; no fixture has one.
- **`NaN`/`Infinity`.** Python's `json.loads` accepts them, Go's decoder does
  not, so such a chat is `state=partial` here.
- **Map key order.** A preserved vendor block (`"type": "json"` and a
  message's `raw`) is written in the file's own key order by Python and in
  sorted key order by Go. The keys and values are identical; only the order
  inside that one object differs.
- **`age_seconds` in a comparison.** Two processes read the clock twice, so two
  runs started around a second boundary report ages one apart. It is a
  measurement artefact, not a field difference; `parity-smoke.sh` drops the
  value before comparing and prints both.

## Termux constraint

A shipped Go slice may not use `exec.LookPath`, `Eaccess`, or any `AT_EACCESS`
call. On Android's seccomp policy `faccessat2` (syscall 439) is blocked, so a
`linux/arm64` binary that resolves a command through `exec.LookPath` dies with
`SIGSYS` before it answers anything (verified on this host, 2026-12-03).
Resolve names with `os.Stat` instead, check the execute bit on the mode, and hand
`exec.Command` an absolute path so it never consults `PATH` itself.
`go/lookpath.go` is the only resolver in `go/`.
