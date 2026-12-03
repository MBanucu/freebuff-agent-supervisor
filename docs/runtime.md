# Runtime and distribution decision

- **Issue:** [#355](https://github.com/MBanucu/freebuff-agent-supervisor/issues/355)
- **Epic:** [#351](https://github.com/MBanucu/freebuff-agent-supervisor/issues/351)
- **Spike:** [#354](https://github.com/MBanucu/freebuff-agent-supervisor/issues/354),
  [PR #368](https://github.com/MBanucu/freebuff-agent-supervisor/pull/368)
- **Decided:** 2026-11-30
- **Status:** accepted. The bash artifact stays the shipped tool until the last
  migration slice. [ADR 0004](adr/0004-one-binary-daemon.md) (2026-12-03)
  supersedes the "until the last slice" clause: the binary is the shipped tool
  now, and `src/` stays only as the oracle it is checked against.

While the daemon is live it is the only owner of sessions: the Bash CLI's
`start`, `resume` and `stop` refuse instead of racing it, reading `.supd.pid`
and naming the pid and the way out (#585). They are otherwise unchanged, so a
machine that never ran `supd` behaves exactly as before; routing them through
the daemon is #571.

## The decision

The target runtime is **one Go multicall binary** named
`spawn-freebuff-agent`, not the current bash file and not a toolbox of several
executables. The migration lands in slices, read paths first, with the bash
artifact kept as the oracle and the shipped tool until the last slice. The
first slice is [#370](https://github.com/MBanucu/freebuff-agent-supervisor/issues/370).

The first slice must prove the one thing the spike could not: the
`CGO_ENABLED=0` arm64 binary starts on Termux and answers a real command there.
If it cannot, the decision falls back to option A (stay bash), the epic closes
with phases 0–2, and the `go/` tree stays as evidence rather than as a
migration.

## The measurements

The spike ported two read paths, `export --format json` and
`recordings --json`, and delegated every other command to the bash artifact
with `exec` (no fork, no copied exit code). Startup, wall clock in seconds,
three runs each, both binaries and the fixture on local ext4:

| command | bash | `fbgo` | result |
| --- | --- | --- | --- |
| `recordings --json` | 0.366 / 0.344 / 0.358 | 0.019 / 0.022 / 0.015 | about 18× faster |
| `export --format json` | 0.361 / 0.141 / 0.135 | 0.004 / 0.002 / 0.002 | about 50× faster |
| `status --json` (delegated) | 0.336 / 0.347 / 0.337 | 0.345 / 0.469 / 0.678 | no gain, no loss |
| `--help` (delegated) | 0.091 / 0.071 / 0.065 | 0.068 / 0.069 / 0.077 | the parse is the same |

- **Size:** `go/fbgo` is 5,012,816 bytes on amd64 and 4,774,509 bytes on arm64.
- **Static:** `ldd` prints `not a dynamic executable` and a `PT_INTERP` scan
  finds none on either build, so there is no runtime to resolve.
- **Cross-compile:** `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath
  -buildvcs=false` takes 15.9 s cold (the arm64 stdlib is compiled the first
  time) and 0.43 s warm; amd64 is 0.68 s cold and 0.44 s warm.
- **Parity:** `go/parity-smoke.sh` compared 18 cases (exit codes, stderr and
  output) and all agreed. `.github/workflows/go.yml` ran the whole deviceless
  suite against `FB_TOOL=go/fbgo`; the `go-port`, `deviceless` and `gui` jobs
  all passed on PR #368.
- **Python removed from the ported path:** `export --format json` no longer
  needs `python3` and produces the same normalised messages, `--all` wrapper,
  `state=partial` retry, `--out` mode 0600 and summary line.

The cost is not the language. It is the bash-only contracts a port has to
reproduce, and the spike found them all:

1. `$0`-relative paths become a packaging decision. The artifact finds
   `gui/page.css` from `$0`; a binary has no `$0`, so it must embed the assets
   or carry a companion file. The final binary embeds them.
2. The clock is a command. The suite shadows `date` on `PATH`, and bash's
   `--stale`/`age_seconds` read it; a port that used `time.Now()` would
   disagree with the fixture. The port runs `date` too, and a migration has to
   change the fixture or keep that indirection.
3. `set -e` streams output. `recordings --json` writes one row at a time; the
   port builds the document in memory, so a failure halfway prints nothing
   instead of a truncated array. The port is the stricter of the two.
4. JSON escaping differs. `json_str` leaves `<`, `>`, `&` alone;
   `encoding/json` escapes them unless HTML escaping is off. The port keeps its
   own escaper for the fields bash escapes.
5. Signals. Delegation is `exec`, so `tail --follow` and `attach` keep the
   terminal's signals; a fork-and-copy wrapper would not.
6. The pane classifier is a set of byte rules, not a serialisation.
   `status --json` was left delegated for that reason, and it is its own
   migration slice.
7. The hybrid needs two files while it lasts. A Go binary that delegates has to
   find the bash artifact (`FREEBUFF_BASH_ARTIFACT`, beside it, above it, then
   `PATH`). That is a migration mechanism, not the final shape.

**Termux is the one measurement the spike could not make.** The arm64 binary
was built, but it was not run on the phone: the ssh host refused the connection
and no adb device was attached. The result is `[unverified]`, not a pass. That
is why the first slice carries the phone run as its acceptance gate.

**Termux constraint (issue #550).** A shipped Go slice may not use
`exec.LookPath`, `Eaccess`, or any `AT_EACCESS` call. On Android's seccomp
policy `faccessat2` (syscall 439) is blocked, so a `linux/arm64` binary that
resolves a command through `exec.LookPath` dies with `SIGSYS` before it answers
anything — verified on this repository's own host on 2026-12-03 (`uname -a` =
`Linux localhost 6.1.99-android14-… aarch64 Android`, `go version` =
`go1.27.4 android/arm64`). Resolve names with `os.Stat` instead, check the
execute bit on the mode, and hand `exec.Command` an absolute path so it never
consults `PATH` itself. `go/lookpath.go` is the only resolver in `go/`. `go/supd/lookpath.go` is the
same resolver for the daemon, which must resolve `git`, `date` and `tmux`
before it runs them (#572); `go/supd/exec_test.go` fails the build if a
production file in that package hands a bare name to `exec.Command` or calls
`exec.LookPath` itself.

## What changes for a user

At the last slice:

- **Install** is a release binary instead of `chmod +x` on a script. The assets
  are named `spawn-freebuff-agent-linux-amd64`,
  `spawn-freebuff-agent-linux-arm64`,
  `spawn-freebuff-agent-darwin-amd64` and
  `spawn-freebuff-agent-darwin-arm64`, with a `SHA256SUMS` file. The binary is
  static (`CGO_ENABLED=0`) and is the whole install; no bootstrap script and no
  companion file remain.
- **Platforms** are linux/amd64, linux/arm64 (Termux), darwin/amd64 and
  darwin/arm64. The spike built and checked the two linux targets; the macOS
  pair is the same cross-compile and is named here so the release set is fixed.
- **`python3` is no longer needed.** `export --format json` is Go, and
  `gui --serve` is served by the binary's standard-library HTTP server, so the
  optional Python dependency goes away. `ttyd` stays optional.
- **Until the last slice nothing changes.** The bash artifact is still the
  shipped tool, install is still copy + `chmod +x`, and `python3` is still
  needed for `gui --serve` and `export --format json`.

## What changes for a contributor

- `build.sh`, `--check` and `--edited` stay the bash artifact's rules until the
  last slice. The Go build is `CGO_ENABLED=0 go build -trimpath
  -buildvcs=false`; `go/` is the spike tree today and becomes the shipped
  packages (`cmd/` and `internal/`) as slices land.
- The suite points at the artifact with `FB_TOOL` (from #352), so every slice
  runs the same areas against the Go binary before it ships:
  `FB_TOOL=$PWD/go/fbgo ./spawn-freebuff-agent-test.sh --no-wait --jobs 4`.
- `gui/page.css` and `gui/live.js` are embedded with `go:embed`; the binary
  does not read them from `$0`. `completion bash` stays a subcommand and prints
  the same script; the completion table moves into Go and keeps the drift check
  against the dispatch.
- A Go slice adds a `go build`/`go vet`/`go test` lane and the cross-compile.
  The `deviceless` and `gui` jobs remain the gate. An `--edited` equivalent for
  Go is added only when the Go binary actually replaces the artifact.
- During migration both runtimes exist: the Go binary implements a slice and
  `exec`s the bash artifact for the rest. That is the migration mechanism, not
  the final shape.

## What does not change

The command names, flags, `key=value` lines, `--json` shapes and exit codes
the README and the 3,000-plus checks already promise. The `.agent-result`
protocol, the state files, the 180x55 rule, the brief ledger, the pane
classifier's contract and the suite's check count stay the contract. A slice
that changes one of them is a bug, not a port.

## Slices

| slice | scope | gate |
| --- | --- | --- |
| 3 (done) | spike: `export --format json` and `recordings --json`, hybrid delegate, suite parity | PR #368 green |
| 4 (this) | ADR and first slice filed | this page |
| 5 ([#370](https://github.com/MBanucu/freebuff-agent-supervisor/issues/370)) | promote `export --format json`; `test/export.sh`; arm64 on Termux | export area green with `FB_TOOL`, same document, phone run |
| next | `recordings --json`, then the Python GUI, which inherits the [dashboard index](adr/0002-dashboard-index.md), then `status --json` and the classifier, then the lifecycle commands | each slice keeps the suite and the count |

The last slice flips the default, embeds the assets, removes the bash artifact
and the Python server, and changes the install to the release binary. Until
then the bash artifact is the oracle: a Go difference is a finding, not a new
contract.
