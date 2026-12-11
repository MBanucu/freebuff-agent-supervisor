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
| `flake.nix` | the optional Nix package and dev shell, pinned by `flake.lock`; the plain Go build stays the contract. |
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

A host without a C compiler fails `go test ./...` with `cgo: C compiler "gcc"
not found`, because `net` pulls in cgo; `CGO_ENABLED=0 go test ./...` is the
same suite without it. The Nix dev shell below provides gcc, so the commands
above run there unchanged.

## Nix (optional)

Nix is not required: a checkout with Go, gcc, tmux and node runs the build and
the checks above without it. `flake.nix` packages the same tree and pins its
inputs in `flake.lock`:

```bash
nix develop                  # go, gcc, tmux, node; then `cd go` for the checks
nix build                    # ./result/bin/supd
nix run                      # start the daemon
nix flake check              # build the package and run its suite
```

`nix build` compiles with `CGO_ENABLED=0`, so the binary is static, and its
check runs the same suite as the `deviceless` job with a `freebuff` stub on
`PATH`. The dev shell adds that stub only when the host has no client, because
the suite resolves `freebuff` but never launches it; the real client stays an
external prerequisite ([`runtime.md`](runtime.md)). On NixOS that prerequisite
is the one thing the flake cannot supply: the npm launcher downloads a client
linked against glibc, with `/lib64/ld-linux-x86-64.so.2` as its interpreter,
so a host without `programs.nix-ld` cannot exec it even though `supd` itself
is static. `nix run .#freebuff-fhs -- --version` runs the client in an FHS
environment instead: it supplies the `/lib64` loader and node, and leaves
`/home`, `/etc` and the caller's `PATH` in place, so the npm launcher, its
credentials and the agent's own tools keep working. Point `FREEBUFF_BIN` at
`$(nix build --print-out-paths .#freebuff-fhs)/bin/freebuff` when the client
is not on `PATH`; `FREEBUFF_LAUNCHER` names a launcher other than
`~/.local/bin/freebuff`. CI's `nix` job runs
`nix flake check --no-write-lock-file` and the three checks inside
`nix develop`, so a stale lockfile or a shell missing a tool fails a pull
request. `nix flake check` also boots a NixOS VM: `checks.<system>.nixos-module`
starts `services.supd` for a test user with a stub `freebuff`, waits for the
unit and the socket, and reads `status --json` as that user. The same test
enables the dashboard with an `authFile` and checks that the page answers 401
without it and 200 with it, that `/term=?session=missing` is 404 (the route is
on) behind the credentials, that `POST /session` with an empty body reaches
the route as 400, and that `openFirewall` added the port. A second node serves
the same page from a systemd credential, runs the same checks, and asserts the
credential lands 0400, owned by the account, under
`/run/user/1000/credentials` while the password is in neither the unit text
nor the store.

### The NixOS module

`nixosModules.default` runs the daemon as a user unit, not a system one: it
needs the account's tmux server, its `~/.config/manicode` credentials and the
files the sessions work in.

```nix
{
  imports = [ inputs.supd.nixosModules.default ];
  services.supd = {
    enable = true;
    user = "alice";
    root = "/home/alice/projects/freebuff-agent-supervisor";
  };
}
```

The unit carries `ConditionUser=`, so it stays idle for every other account,
and `users.users.alice.linger = true` starts it at boot instead of at the
first login. `FREEBUFF_BIN` defaults to the flake's FHS wrapper and
`FREEBUFF_TMUX` to `pkgs.tmux`; both are options. The unit's `PATH` carries
`/run/current-system` and the user profile, because a user manager's `PATH` is
not a login shell's and the pane inherits it. `Stop` uses `KillMode=process`,
so restarting the daemon leaves the tmux server and its panes alone.

`services.supd.dashboard` starts the read-only page as its own user unit,
`supd-dashboard.service`, `After` and `Wants` the daemon:

```nix
services.supd.dashboard = {
  enable = true;
  addr = "0.0.0.0:8766";
  allowRemote = true;                         # only a non-loopback addr needs it
  credential = "/run/secrets/supd-dashboard"; # USER:PASS, as a systemd credential
  openFirewall = true;                        # add addr's port to the firewall
};
```

It defaults to `127.0.0.1:8766` and no auth, which is read-only. `openFirewall`
adds the port at the end of `addr` to `networking.firewall.allowedTCPPorts`;
without it, opening the port is the operator's rule. The password comes from
one of two mutually exclusive options. `credential` names a file outside the
store that systemd loads with `LoadCredential=`, so the user manager copies it
into its per-unit runtime directory (`/run/user/<uid>/credentials/<unit>`,
0400 and owned by the account) and the unit passes it as
`--auth-file %d/supd-dashboard-auth`; `authFile` instead passes a path the
daemon opens itself. Either one makes every route ask for those credentials,
and that is what switches the terminal and the new-session form on. The dashboard signs its own certificate in the root and
fetches nothing from the network.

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
