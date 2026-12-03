# Changelog fragments

One file per change, instead of a line in [`CHANGELOG.md`](../CHANGELOG.md).

`CHANGELOG.md`'s `## [Unreleased]` body is generated from this directory by
[`scripts/changelog.sh`](../scripts/changelog.sh): `./build.sh` rewrites it and
`./build.sh --check` reports a stale render as
`stale=changelog file=CHANGELOG.md`, so a forgotten rebuild fails CI the way a
stale completion fixture does (#507, #534).

## Add one

Name the file for the issue it closes — `changelog.d/534.md`, or
`changelog.d/534-b.md` for a second entry on the same issue — and write the
section, then the bullets:

```markdown
### Changed

- `./build.sh` renders the changelog from `changelog.d/` (#534): a PR adds a
  fragment instead of a line of `CHANGELOG.md`, so two PRs in a wave touch two
  paths and neither needs a replay.
```

The first line is the section and has to be one of Keep a Changelog's six:
`### Added`, `### Changed`, `### Deprecated`, `### Removed`, `### Fixed`,
`### Security`. Everything under it is the entry, in the prose the file already
uses: lowercase where a sentence would not start, the issue in parentheses, and
what a reader can now do rather than what the diff did.

The render never depends on the order the fragments arrived in: each section
prints its fragments by issue number, so the same set always renders the same
bytes. The release commit folds the rendered entries into its version section
and removes the fragments it folded in — see "Making a release" in
[`docs/development.md`](../docs/development.md#making-a-release).
