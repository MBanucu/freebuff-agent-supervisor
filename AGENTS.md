# AGENTS.md

Rules for anyone — agent or person — changing this repository.

## One implementation

`go/supd` is the tool. The bash CLI, its `src/` parts, the concatenated
artifact, the HTML dashboard and the `fbgo` spike were deleted in #606. Do not
add a second implementation, a shell wrapper or a generated artifact.

## Git is not a feature

No code in this repository may invoke `git`. Branches, worktrees, commits,
rebases and pull requests belong to the agent's brief or to a person. A change
that needs git belongs in the brief text, not in the tool.

## Checks

Agents run the suite on CI, not on the phone: push the branch, open the pull
request early (a draft is fine), read `gh pr checks NAME --watch` and fix what
it reports. A re-run is another push.

Locally, the gate is:

```bash
cd go
gofmt -l .        # must print nothing
go vet ./...
go test ./...
```

The `deviceless` job runs `go test ./...`; the `gui` job (a required check name
left over from the deleted dashboard) runs `gofmt` and `go vet`. Both answer a
merge-queue build.

## Conventions

- One verb, one file section in `go/supd/verbs.go`; the daemon dispatch is in
  `go/supd/daemon.go`.
- State lives in the root: `.supd.pid`, `.supd.lock`, `.supd.sock`,
  `.supd.sessions`, `.supd.log`, `.supd.refusal`, `.supd-events.jsonl`. Do not
  add a per-session file inside a checkout the tool does not own.
- The client is `freebuff`; tmux is the pane. A verb that starts or stops a
  session goes through the daemon, never around it.
- Tests use the fake tmux in `go/supd/roundtrip_test.go`; a test that needs a
  checkout may create one with `git init` as a fixture, but production code may
  not call git.
- Commit style: `type: sentence (#issue)`. No AI attribution, no
  `Co-Authored-By` trailer.
- A behaviour change carries a `changelog.d/<issue>.md` fragment; render the
  changelog with `scripts/changelog.sh` into `CHANGELOG.md` between the
  markers.

## Vision

`VISION.md` is a person's file. A change to it takes the `vision` label and a
person merges it; a normal pull request does not edit it.
