#!/usr/bin/env bash
# Area: the shipped artifact is generated from src/ (#139). The tool stays one
# file for the copy-and-chmod install; the parts exist so a change touches one
# area instead of a 4,000-line file. A stale artifact is the failure this area
# exists for: it would ship code the tests in src/ never saw.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

if out=$(bash "$ROOT/build.sh" --check 2>&1); then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$out" 'build=ok'
check test -x "$ROOT/spawn-freebuff-agent"
check test "$(head -n 1 "$ROOT/spawn-freebuff-agent")" = '#!/usr/bin/env bash'

# A build to a separate path is what a reviewer or a test can compare, without
# rewriting the tree: it must be the same bytes the artifact carries.
if bash "$ROOT/build.sh" --out "$TMP/artifact" >"$TMP/build.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/build.out")" 'build=ok out='
check cmp -s "$TMP/artifact" "$ROOT/spawn-freebuff-agent"
# The one deliberately bash-specific check in the suite: the artifact's syntax
# is bash's, and it is worth asking even though every area runs it as an
# executable. A non-bash phase gates this instead of running it (#352).
check bash -n "$TMP/artifact"

# The parts are the source of truth, and the map in the artifact names them.
check test -s "$ROOT/src/00-head.sh"
check contains "$(cat "$ROOT/src/00-head.sh")" 'Map. The file is one unit'
check contains "$(cat "$ROOT/src/10-argv.sh")" '# ---- argv and usage ----'
check test -s "$ROOT/src/81-cast.sh"
check test -s "$ROOT/src/99-dispatch.sh"

# The map block and the docs part table are generated from the banners (#139),
# so a function added to a part shows up in the index with no second edit. The
# artifact carries exactly what scripts/map.sh derives now: a hand-written map
# would drift, which is what the check below refuses.
map_parts=$(sed -n '/^PARTS=(/,/^)/p' "$ROOT/build.sh" |
    sed -n 's/^[[:space:]]*\([^[:space:])]*\.sh\)[[:space:]]*$/\1/p')
# Every part under src/ is in PARTS, so a new one cannot be left unshipped.
check test "$(printf '%s\n' "$map_parts" | grep -c .)" \
    -eq "$(find "$ROOT/src" -name '*.sh' | wc -l)"
if bash "$ROOT/scripts/map.sh" --block $map_parts >"$TMP/map.block" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/map.block")" '# map:begin'
check contains "$(cat "$TMP/map.block")" '#   argv and usage [src/10-argv.sh]'
check contains "$(cat "$TMP/map.block")" \
    'die, require_name, note, is_num, is_duration, valid_name, source_arg'
# `usage` moved with the manual (#407), so the map names the help area too.
check contains "$(cat "$TMP/map.block")" '#   help [src/12-help.sh]'
check contains "$(cat "$TMP/map.block")" 'usage, usage_for, usage_all'
check test "$(sed -n '/^# map:begin$/,/^# map:end$/p' "$ROOT/spawn-freebuff-agent")" = \
    "$(cat "$TMP/map.block")"
# The docs table comes from the same pass, so it names every part as well.
if bash "$ROOT/scripts/map.sh" --docs $map_parts >"$TMP/map.docs" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/map.docs")" '| `81-cast.sh` | the session cast |'
check test "$(sed -n '/^<!-- map:begin -->$/,/^<!-- map:end -->$/p' "$ROOT/docs/development.md")" = \
    "$(cat "$TMP/map.docs")"
check bash -n "$ROOT/scripts/map.sh"

# Every scratch tree below is a build input for input: the parts, the three
# generators, the completion fixtures, the generated docs and the changelog
# fragments (#534). One helper, so a tree that lacks a new input is not a
# different failure in each of the seven.
copy_build_inputs() {
    cp "$ROOT/build.sh" "$ROOT/spawn-freebuff-agent" "$1/"
    cp "$ROOT/src/"*.sh "$1/src/"
    cp -R "$ROOT/scripts" "$1/scripts"
    cp -R "$ROOT/test/fixtures/completion" "$1/test/fixtures/"
    cp "$ROOT/docs/development.md" "$ROOT/docs/cli.md" \
        "$ROOT/docs/vendor-model.md" "$1/docs/"
    cp -R "$ROOT/changelog.d" "$1/changelog.d"
    cp "$ROOT/CHANGELOG.md" "$1/"
}

# A stale artifact is a hard error, so the check must fail when it is stale.
# Copy one part with a trailing edit, point the check at a scratch copy of the
# tree, and prove it refuses: the check is only useful if it can fail.
mkdir -p "$TMP/stale/src" "$TMP/stale/docs" "$TMP/stale/test/fixtures"
copy_build_inputs "$TMP/stale"
printf '\n# stale marker\n' >>"$TMP/stale/src/99-dispatch.sh"
if bash "$TMP/stale/build.sh" --check >"$TMP/stale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/stale.out")" 'build=stale'
check contains "$(cat "$TMP/stale.out")" 'run ./build.sh'

# A new function without a map entry is the failure the generated index exists
# to catch (#139): add one to a part, leave the map alone, and the check names
# the stale region instead of shipping an index that does not list it.
mkdir -p "$TMP/mapstale/src" "$TMP/mapstale/docs" "$TMP/mapstale/test/fixtures"
copy_build_inputs "$TMP/mapstale"
printf '\nmap_new_function() {\n    :\n}\n' >>"$TMP/mapstale/src/50-refusal.sh"
if bash "$TMP/mapstale/build.sh" --check >"$TMP/mapstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/mapstale.out")" 'stale=map file=src/00-head.sh'
check contains "$(cat "$TMP/mapstale.out")" 'build=stale'
check contains "$(cat "$TMP/mapstale.out")" 'run ./build.sh'
# One rebuild names it, and the check passes again: the map is current after a
# build rather than needing an entry of its own.
if bash "$TMP/mapstale/build.sh" >"$TMP/mapstale.build" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/mapstale.build")" 'map=updated file=src/00-head.sh'
check contains "$(cat "$TMP/mapstale/spawn-freebuff-agent")" 'map_new_function'
if bash "$TMP/mapstale/build.sh" --check >"$TMP/mapstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0

# ---- docs/cli.md is generated from the flag spec (#410) --------------------
# The reference is the spec rendered, not a second copy of it: build.sh runs
# `help --markdown` on the artifact it just built, and --check fails when the
# committed file is not what the current spec renders.
check test -s "$ROOT/docs/cli.md"
cli_docs=$(cat "$ROOT/docs/cli.md")
check contains "$cli_docs" 'Generated from the flag spec in `src/13-flags.sh`'
check contains "$cli_docs" '## start'
check contains "$cli_docs" '## pool assign'
check contains "$cli_docs" '| `--issue N` | required |'
# Every manual section is a heading: the sections are the spec's, so a command
# added with a spec row is in the reference with no second edit.
check test "$(printf '%s\n' "$cli_docs" | grep -c '^## ')" -gt 30
check test "$(printf '%s\n' "$cli_docs" | grep -c '^| --- | --- | --- |$')" -gt 30

# A spec edit without a rebuild is a stale reference, and one rebuild writes it
# and the check passes again.
mkdir -p "$TMP/clistale/src" "$TMP/clistale/docs" "$TMP/clistale/test/fixtures"
copy_build_inputs "$TMP/clistale"
if bash "$TMP/clistale/build.sh" --check >"$TMP/clistale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/clistale.out")" 'build=ok'
sed -i 's|GitHub issue number (required)|GitHub issue number, edited|' \
    "$TMP/clistale/src/13-flags.sh"
if bash "$TMP/clistale/build.sh" --check >"$TMP/clistale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/clistale.out")" 'stale=docs file=docs/cli.md'
if bash "$TMP/clistale/build.sh" >"$TMP/clistale.build" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/clistale.build")" 'docs=updated file=docs/cli.md'
check contains "$(cat "$TMP/clistale/docs/cli.md")" 'GitHub issue number, edited'
if bash "$TMP/clistale/build.sh" --check >"$TMP/clistale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/clistale.out")" 'build=ok'

# ---- the completion fixtures are rendered by the build (#507) --------------
# The three committed scripts are generated, so the command that writes them is
# the build that renders them: a flag row in the spec changes a script, and one
# ./build.sh rewrites it in the same normalisation the suite diffs against.
check test -s "$ROOT/test/fixtures/completion/bash.txt"
check contains "$(cat "$ROOT/test/fixtures/completion/bash.txt")" \
    'complete -F _spawn_freebuff_agent_complete <tool>'
mkdir -p "$TMP/complstale/src" "$TMP/complstale/docs" "$TMP/complstale/test/fixtures"
copy_build_inputs "$TMP/complstale"
if bash "$TMP/complstale/build.sh" --check >"$TMP/complstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/complstale.out")" 'build=ok'
printf '# a fixture nobody rendered\n' >>"$TMP/complstale/test/fixtures/completion/zsh.txt"
if bash "$TMP/complstale/build.sh" --check >"$TMP/complstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/complstale.out")" \
    'stale=completion file=test/fixtures/completion/zsh.txt'
check contains "$(cat "$TMP/complstale.out")" 'run ./build.sh'
if bash "$TMP/complstale/build.sh" >"$TMP/complstale.build" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/complstale.build")" \
    'completion=updated file=test/fixtures/completion/zsh.txt'
# The rewrite is the rendering, not the stale copy: the fixture is the one the
# suite diffs against again, and no absolute path from this machine is in it.
check cmp -s "$TMP/complstale/test/fixtures/completion/zsh.txt" \
    "$ROOT/test/fixtures/completion/zsh.txt"
check test -z "$(grep -F "$TMP" "$TMP/complstale/test/fixtures/completion/bash.txt" || true)"
if bash "$TMP/complstale/build.sh" --check >"$TMP/complstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/complstale.out")" 'build=ok'

# ---- docs/vendor-model.md is the model table rendered (#482) --------------
# The page a human reads and the table the tool classifies by are the same
# rows: src/15-model.sh holds them, scripts/model.sh renders them, and --check
# compares the region. A state added to one and not the other is the drift.
check test -s "$ROOT/docs/vendor-model.md"
check test -s "$ROOT/scripts/model.sh"
check contains "$(cat "$ROOT/src/15-model.sh")" \
    '# ---- the vendor'"'"'s state model ----'
model_docs=$(cat "$ROOT/docs/vendor-model.md")
check contains "$model_docs" 'Generated from `src/15-model.sh`'
check contains "$model_docs" '| `automated-loop` | `refused` | no |'
check contains "$model_docs" '| `missing` | tmux |'
check contains "$model_docs" '| `unauthorized` |'

# A row edited without a rebuild is a stale page, and one rebuild writes it.
mkdir -p "$TMP/modelstale/src" "$TMP/modelstale/docs" "$TMP/modelstale/test/fixtures"
copy_build_inputs "$TMP/modelstale"
if bash "$TMP/modelstale/build.sh" --check >"$TMP/modelstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/modelstale.out")" 'build=ok'
sed -i 's/a finished turn in the client log/a finished turn/' \
    "$TMP/modelstale/src/15-model.sh"
if bash "$TMP/modelstale/build.sh" --check >"$TMP/modelstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/modelstale.out")" 'stale=docs file=docs/vendor-model.md'
check contains "$(cat "$TMP/modelstale.out")" 'run ./build.sh'
if bash "$TMP/modelstale/build.sh" >"$TMP/modelstale.build" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/modelstale.build")" \
    'docs=updated file=docs/vendor-model.md'
check contains "$(cat "$TMP/modelstale/docs/vendor-model.md")" \
    'the resting composer, or a finished turn |'
if bash "$TMP/modelstale/build.sh" --check >"$TMP/modelstale.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/modelstale.out")" 'build=ok'

# ---- the changelog is rendered from changelog.d/ (#534) -------------------
# A change adds a fragment instead of a line in the one block every other pull
# request was also editing: two PRs are two paths, so a wave merges without a
# replay, and --check names a forgotten rebuild beside the other regions.
check test -d "$ROOT/changelog.d"
check test -s "$ROOT/changelog.d/README.md"
check contains "$(cat "$ROOT/CHANGELOG.md")" '<!-- changelog:begin -->'
if bash "$ROOT/scripts/changelog.sh" >"$TMP/changelog.render" 2>"$TMP/changelog.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
# The committed region is the fragments rendered, not a second copy of them.
check test "$(sed -n '/^<!-- changelog:begin -->$/,/^<!-- changelog:end -->$/p' \
    "$ROOT/CHANGELOG.md")" = "$(cat "$TMP/changelog.render")"
# An entry is one section's: the render groups by section rather than printing
# a fragment's heading again for every file that names it.
check contains "$(cat "$TMP/changelog.render")" '### Added'
check contains "$(cat "$TMP/changelog.render")" '### Changed'

# The acceptance is the render being a function of the set, never of the order
# the fragments arrived in: the same pair, written in the two orders a wave's
# merges produce, renders the same bytes. The renderer is copied beside its own
# changelog.d/, so this costs one script and no build.
for side in one two; do
    mkdir -p "$TMP/render-$side/scripts" "$TMP/render-$side/changelog.d"
    cp "$ROOT/scripts/changelog.sh" "$TMP/render-$side/scripts/"
done
printf '### Added\n\n- the first entry a wave adds (#528)\n' \
    >"$TMP/render-one/changelog.d/528.md"
printf '### Fixed\n\n- the second entry a wave adds (#901)\n' \
    >"$TMP/render-one/changelog.d/901.md"
printf '### Fixed\n\n- the second entry a wave adds (#901)\n' \
    >"$TMP/render-two/changelog.d/901.md"
printf '### Added\n\n- the first entry a wave adds (#528)\n' \
    >"$TMP/render-two/changelog.d/528.md"
bash "$TMP/render-one/scripts/changelog.sh" >"$TMP/render-one.out" 2>&1 || true
bash "$TMP/render-two/scripts/changelog.sh" >"$TMP/render-two.out" 2>&1 || true
check cmp -s "$TMP/render-one.out" "$TMP/render-two.out"
check contains "$(cat "$TMP/render-one.out")" \
    '- the first entry a wave adds (#528)'
check contains "$(cat "$TMP/render-one.out")" \
    '- the second entry a wave adds (#901)'
# Issue numbers order as numbers, so 69 comes before 534 whatever its digits:
# the order is the issue's, not the string's.
mkdir -p "$TMP/render-order/scripts" "$TMP/render-order/changelog.d"
cp "$ROOT/scripts/changelog.sh" "$TMP/render-order/scripts/"
printf '### Added\n\n- the five-hundredth entry (#534)\n' \
    >"$TMP/render-order/changelog.d/534.md"
printf '### Added\n\n- the sixty-ninth entry (#69)\n' \
    >"$TMP/render-order/changelog.d/69.md"
check test "$(bash "$TMP/render-order/scripts/changelog.sh" 2>&1 |
    grep '^- ' | sed 's/^- //' | tr '\n' '|')" = \
    'the sixty-ninth entry (#69)|the five-hundredth entry (#534)|'

# A fragment added without a rebuild is a stale region, reported the way a
# stale completion fixture is, and one rebuild writes it.
mkdir -p "$TMP/chlogstale/src" "$TMP/chlogstale/docs" \
    "$TMP/chlogstale/test/fixtures"
copy_build_inputs "$TMP/chlogstale"
if bash "$TMP/chlogstale/build.sh" --check >"$TMP/chlogstale.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/chlogstale.out")" 'build=ok'
printf '### Fixed\n\n- a second entry a wave adds (#902)\n' \
    >"$TMP/chlogstale/changelog.d/902.md"
if bash "$TMP/chlogstale/build.sh" --check >"$TMP/chlogstale.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/chlogstale.out")" 'stale=changelog file=CHANGELOG.md'
check contains "$(cat "$TMP/chlogstale.out")" 'run ./build.sh'
if bash "$TMP/chlogstale/build.sh" >"$TMP/chlogstale.build" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/chlogstale.build")" \
    'changelog=updated file=CHANGELOG.md'
check contains "$(cat "$TMP/chlogstale/CHANGELOG.md")" \
    '- a second entry a wave adds (#902)'
# The fragment is still the source file it was: the render reads it and never
# rewrites it, which is what makes a wave's two fragments two paths.
check contains "$(cat "$TMP/chlogstale/changelog.d/902.md")" \
    'a second entry a wave adds (#902)'
# The entry joined its section instead of opening a second heading for it.
check test "$(sed -n '/^<!-- changelog:begin -->$/,/^<!-- changelog:end -->$/p' \
    "$TMP/chlogstale/CHANGELOG.md" | grep -c '^### Fixed$')" -eq 1
# A second build changes nothing, so the render is idempotent rather than
# drifting by a blank line every rebuild.
cp "$TMP/chlogstale/CHANGELOG.md" "$TMP/chlogstale.first"
bash "$TMP/chlogstale/build.sh" >/dev/null 2>&1 || true
check cmp -s "$TMP/chlogstale/CHANGELOG.md" "$TMP/chlogstale.first"
if bash "$TMP/chlogstale/build.sh" --check >"$TMP/chlogstale.out" 2>&1; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/chlogstale.out")" 'build=ok'

# A fragment a reader cannot use is named instead of skipped: a silently
# dropped entry is a release note nobody wrote.
printf 'An entry with no section\n\n- nothing renders this\n' \
    >"$TMP/chlogstale/changelog.d/903.md"
if bash "$TMP/chlogstale/scripts/changelog.sh" >/dev/null 2>"$TMP/chlogstale.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/chlogstale.err")" \
    '903.md: the first line must be the section'
rm -f "$TMP/chlogstale/changelog.d/903.md"
printf '### Added\n\n- an entry named without its issue\n' \
    >"$TMP/chlogstale/changelog.d/note.md"
if bash "$TMP/chlogstale/scripts/changelog.sh" >/dev/null 2>"$TMP/chlogstale.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/chlogstale.err")" \
    "note.md: a fragment's name starts with its issue number"
rm -f "$TMP/chlogstale/changelog.d/note.md"
printf '### Added\n' >"$TMP/chlogstale/changelog.d/904.md"
if bash "$TMP/chlogstale/scripts/changelog.sh" >/dev/null 2>"$TMP/chlogstale.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/chlogstale.err")" '904.md: add at least one'

# A commit may not hand-edit the generated file (#140). `--check` only says the
# artifact is stale, which reads as "run ./build.sh" -- the wrong fix when the
# edit was in the artifact. The rule needs history, so it runs on a scratch
# repo and never touches this tree.
mkdir -p "$TMP/edited/src" "$TMP/edited/docs" "$TMP/edited/test/fixtures"
copy_build_inputs "$TMP/edited"
git init -q "$TMP/edited"
git -C "$TMP/edited" -c user.name=test -c user.email=test@example.com add -A
git -C "$TMP/edited" -c user.name=test -c user.email=test@example.com commit -qm init

# an edit that lands in a middle part names that part, not the last one
banner=$(grep -n '^# ---- argv and usage ----' "$TMP/edited/spawn-freebuff-agent" | cut -d: -f1)
{
    head -n "$banner" "$TMP/edited/spawn-freebuff-agent"
    printf '# hand edit in argv\n'
    tail -n +"$((banner + 1))" "$TMP/edited/spawn-freebuff-agent"
} >"$TMP/edited/artifact.new"
mv "$TMP/edited/artifact.new" "$TMP/edited/spawn-freebuff-agent"
if bash "$TMP/edited/build.sh" --edited HEAD >"$TMP/edited.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/edited.out")" 'build=artifact-edited'
check contains "$(cat "$TMP/edited.out")" 'the change falls in: src/10-argv.sh'

# A long list is the same answer (#452): the names go in on a here-string,
# not a pipe into `grep -q`, which exits at the first match and leaves the
# printf writing into a closed pipe -- under pipefail that failed the
# pipeline, which reads as "the artifact did not change", and 7 of 10 runs
# called this hand edit unchanged. The 300 names sort after the artifact, so
# the match is the list's first line and the rest is still being written.
long=$(printf 'z%.0s' {1..240})
mkdir -p "$TMP/edited/zz-many"
for i in {1..300}; do
    : >"$TMP/edited/zz-many/$long-$i"
done
git -C "$TMP/edited" add zz-many
if bash "$TMP/edited/build.sh" --edited HEAD >"$TMP/edited.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$(cat "$TMP/edited.out")" 'build=artifact-edited'
check contains "$(cat "$TMP/edited.out")" 'the change falls in: src/10-argv.sh'

# the same edit is fine once a part carries it
printf '\n# part edit\n' >>"$TMP/edited/src/10-argv.sh"
out=$(bash "$TMP/edited/build.sh" --edited HEAD 2>&1) || true
check contains "$out" 'edited=ok'

# and a change that leaves the artifact alone is not this rule's business
bash "$TMP/edited/build.sh" >/dev/null
git -C "$TMP/edited" -c user.name=test -c user.email=test@example.com commit -qam rebuilt
printf '\n# build edit\n' >>"$TMP/edited/build.sh"
out=$(bash "$TMP/edited/build.sh" --edited HEAD 2>&1) || true
check contains "$out" 'edited=ok artifact=unchanged'

# A checkout behind its own origin builds an artifact that lacks the commits it
# has not pulled (#402). The check warns and names both commits, but does not
# fail: CI checks out a fresh tree, and a local checkout may be behind on
# purpose. Nothing here fetches either.
mkdir -p "$TMP/behind/src" "$TMP/behind/docs" "$TMP/behind/test/fixtures"
copy_build_inputs "$TMP/behind"
git init -q "$TMP/behind"
git -C "$TMP/behind" -c user.name=test -c user.email=test@example.com add -A
git -C "$TMP/behind" -c user.name=test -c user.email=test@example.com commit -qm init
git clone -q "$TMP/behind" "$TMP/behind-remote"
git -C "$TMP/behind-remote" -c user.name=test -c user.email=test@example.com \
    commit -q --allow-empty -m 'test: ahead one'
git -C "$TMP/behind-remote" -c user.name=test -c user.email=test@example.com \
    commit -q --allow-empty -m 'test: ahead two'
git -C "$TMP/behind" remote add origin "$TMP/behind-remote"
if bash "$TMP/behind/build.sh" --check >"$TMP/behind.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/behind.out")" 'build=ok'
check test -z "$(grep -F 'build=warn' "$TMP/behind.out" || true)"
git -C "$TMP/behind" fetch -q origin
if bash "$TMP/behind/build.sh" --check >"$TMP/behind.out" 2>&1; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/behind.out")" 'build=warn behind n=2'
check contains "$(cat "$TMP/behind.out")" 'build=ok'

# ---- the merge-queue triggers (#477) ----
# ADR 0003 has main taking a merge queue. A queued build is a `merge_group`
# event, and a required workflow that does not listen for it never reports its
# check, so the queue would hold every merge until its timeout drops the entry.
# The two required jobs listen; `go-port` is a measurement, not a gate, and must
# not — a queue entry would otherwise wait on it.
check contains "$(cat "$ROOT/.github/workflows/deviceless.yml")" '  merge_group:'
check contains "$(cat "$ROOT/.github/workflows/gui.yml")" '  merge_group:'
check test "$(grep -c 'merge_group' "$ROOT/.github/workflows/go.yml" || true)" = 0
# The queue's run is the whole suite: `--changed` needs a base branch, and a
# merge-group build has none. The step asks the event as well as the env, so the
# narrowing cannot be read as an accident of an empty variable.
check contains "$(cat "$ROOT/.github/workflows/deviceless.yml")" \
    'GITHUB_EVENT_NAME" = "pull_request'
