#!/usr/bin/env bash
# Area: the runner's area selection (#183) — `--areas` and `--changed` run only
# the files a change touches, through the same runner, lock, header and summary
# line. The src-part -> area table lives in test/lib.sh and is mirrored in
# docs/development.md.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# ---- the selection table, on a fixture repo ----
# The helper is the runner's own selection, so a plain repo with the right
# filenames is enough; nothing here executes a suite.
areas_repo="$TMP/areas-repo"
mkdir -p "$areas_repo"
git -C "$areas_repo" init -q
git -C "$areas_repo" config user.email test@example.invalid
git -C "$areas_repo" config user.name Test
git -C "$areas_repo" config commit.gpgsign false
printf 'fixture\n' >"$areas_repo/README.md"
git -C "$areas_repo" add README.md
git -C "$areas_repo" commit -qm init
git -C "$areas_repo" branch -M main

# A clean tree falls back to the pair, so --changed never reports a run that
# checked nothing because the base was wrong.
check test "$(suite_changed_areas "$areas_repo" main)" = pair

# A working-tree edit to one area file selects that area, and the chosen list
# is the runner's own readable form.
mkdir -p "$areas_repo/test"
printf '#!/usr/bin/env bash\n' >"$areas_repo/test/monitor.sh"
check test "$(suite_changed_areas "$areas_repo" main)" = monitor
rm -f "$areas_repo/test/monitor.sh"

# An untracked file is part of the change too.
printf '#!/usr/bin/env bash\n' >"$areas_repo/test/reuse.sh"
check test "$(suite_changed_areas "$areas_repo" main)" = reuse
rm -f "$areas_repo/test/reuse.sh"

# A commit on a branch is read from BASE...HEAD, and a part maps to every area
# its behaviour is tested in.
git -C "$areas_repo" checkout -qb parted
mkdir -p "$areas_repo/src"
printf '# gui part\n' >"$areas_repo/src/92-gui.sh"
git -C "$areas_repo" add src/92-gui.sh
git -C "$areas_repo" commit -qm 'test: part'
check test "$(suite_changed_areas "$areas_repo" main | tr '\n' ' ')" = \
    'snapshot-gui wait-actions '
git -C "$areas_repo" checkout -q main

# The three parts that sat behind the pairing fallback select their own areas:
# 87-sessions-output.sh shares src/87-sessions.sh's row, and export and pool
# have one area each (#511).
git -C "$areas_repo" checkout -qb named
mkdir -p "$areas_repo/src"
for part in 87-sessions-output 90-export 97-pool; do
    printf '# part\n' >"$areas_repo/src/$part.sh"
    git -C "$areas_repo" add "src/$part.sh"
done
git -C "$areas_repo" commit -qm 'test: named parts'
check test "$(suite_changed_areas "$areas_repo" main | tr '\n' ' ')" = \
    'export hours launch-gap lifecycle-sessions pool state-evidence '
git -C "$areas_repo" checkout -q main

# ---- every part is mapped, and docs/development.md says the same (#511) ----
# The fallback to `pair` is deliberate for shared code, but it has to be a
# reviewed choice: three parts with a named area of their own sat behind it and
# ran both suites on every diff that touched them (#511). Every part build.sh
# lists therefore has a row, except 00-head.sh, which every area reads. The
# parts come from PARTS, the one place a new part is added.
parts=$(sed -n '/^PARTS=(/,/^)/p' "$ROOT/build.sh" |
    sed -n 's/^ *\([0-9][0-9a-z._-]*\.sh\)$/\1/p')
check test "$(printf '%s\n' "$parts" | grep -c '\.sh$')" -gt 20
unmapped=''
while IFS= read -r part; do
    [ -n "$part" ] || continue
    if [ "$part" = 00-head.sh ]; then
        continue
    fi
    if [ "$(suite_area_src "src/$part")" = pair ]; then
        unmapped+=" src/$part"
    fi
done <<<"$parts"
check test -z "$unmapped"

# The docs table is not generated the way the map block above it is, so it is
# compared: one row per part, naming the areas the function answers, with a
# `pair` row written as `pair` and its explanation in parentheses after it.
# The map block near the top of the page names a part too, with a description
# of its areas rather than the selection, so the rows are read from the table
# under its own heading.
docs_table=$(sed -n '/^### The src part -> area table/,$p' "$ROOT/docs/development.md")
docs_mismatch=''
while IFS= read -r part; do
    [ -n "$part" ] || continue
    want=$(suite_area_src "src/$part")
    row=$(grep -F -- "| \`$part\` |" <<<"$docs_table" 2>/dev/null || true)
    got=$(printf '%s' "$row" | sed -e 's/^[^|]*|[^|]*|//' -e 's/| *$//' \
        -e 's/ *(.*$//' -e 's/`//g' -e 's/^ *//' -e 's/ *$//')
    if [ "$got" != "$want" ]; then
        docs_mismatch+=" $part(got|$got want|$want)"
    fi
done <<<"$parts"
check test -z "$docs_mismatch"

# The generated map's two sources are the build's business (#139): a change to
# the generator or to the docs table it writes selects build-sync, not nothing.
mkdir -p "$areas_repo/scripts"
printf '#!/usr/bin/env bash\n' >"$areas_repo/scripts/map.sh"
check test "$(suite_changed_areas "$areas_repo" main)" = build-sync
rm -f "$areas_repo/scripts/map.sh"
mkdir -p "$areas_repo/docs"
printf '# Development\n' >"$areas_repo/docs/development.md"
check test "$(suite_changed_areas "$areas_repo" main)" = build-sync
rm -f "$areas_repo/docs/development.md"

# The changelog is a generated region too (#534): a fragment and the file it
# renders both select build-sync. A PR that adds an entry used to rewrite the
# one block every other PR also edited; a fragment is a path of its own, so it
# has to run the render it can make stale instead of reading as an untouched
# docs file and naming no area at all.
mkdir -p "$areas_repo/changelog.d"
printf '### Added\n\n- one entry (#528)\n' >"$areas_repo/changelog.d/528.md"
check test "$(suite_changed_areas "$areas_repo" main)" = build-sync
rm -f "$areas_repo/changelog.d/528.md"
printf '# Changelog\n' >"$areas_repo/CHANGELOG.md"
check test "$(suite_changed_areas "$areas_repo" main)" = build-sync
rm -f "$areas_repo/CHANGELOG.md"

# Shared code has no single area: 00-head.sh, the harness and the gui suite
# all select the pair.
mkdir -p "$areas_repo/src"
printf '# head\n' >"$areas_repo/src/00-head.sh"
check test "$(suite_changed_areas "$areas_repo" main)" = pair
rm -f "$areas_repo/src/00-head.sh"
printf '# harness\n' >"$areas_repo/test/lib.sh"
check test "$(suite_changed_areas "$areas_repo" main)" = pair
rm -f "$areas_repo/test/lib.sh"

# `pair` hands both suites to whatever $TOOL is, and the gui suite wraps that
# tool by copying it and swapping one command: a candidate binary cannot be
# wrapped, so a go-port run of a shared diff said `syntax error` and failed
# checks that had nothing to do with the diff (#480). The line the runner prints
# instead is asserted here; go-port's own run on a shared diff is the behaviour.
check contains "$(cat "$ROOT/spawn-freebuff-agent-test.sh")" \
    'gui=skipped reason=FB_TOOL'

# A docs-only change names no area (docs/development.md is the generated
# exception above); the runner prints areas=none instead of inventing one.
printf 'more\n' >>"$areas_repo/README.md"
check test -z "$(suite_changed_areas "$areas_repo" main)"

# ---- --areas and --changed through the real runner ----
# A scratch copy of the runner and harness, plus two known-outcome areas, so a
# failure is attributable to the runner's argument handling and never to this
# suite recursing into itself.
areas_suite="$TMP/areas-suite"
mkdir -p "$areas_suite/test"
cp "$ROOT/spawn-freebuff-agent-test.sh" "$areas_suite/"
# The fixture suites below are copies of this one, so they need the file an
# area sources and the three it reads (#141); a missing one fails the fixture
# before the check it was built for runs.
copy_harness() {
    cp "$ROOT/test/lib.sh" "$ROOT/test/harness.sh" "$ROOT/test/panes.sh" \
        "$ROOT/test/fake-tools.sh" "$1/test/"
}

copy_harness "$areas_suite"
printf 'check true\ncheck true\ncheck true\n' >"$areas_suite/test/passfixture.sh"
printf 'check test 1 -eq 2\n' >"$areas_suite/test/failfixture.sh"
# An area that starts the way a real one does, by sourcing the harness, so the
# CI-only gate can be met with and without the runners (#319).
cat >"$areas_suite/test/gatedfixture.sh" <<'EOF'
#!/usr/bin/env bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
check true
EOF

run_areas_suite() {
    # run_areas_suite [ARGS...] -> sets $areas_out (stdout) and $areas_err
    # (stderr); the exit status is the caller's `$?`.
    local rc=0
    # A lock directory of its own unless the caller picked one, so a child run
    # never waits on the suite it is running inside.
    FB_SUITE_LOCK_DIR="${FB_SUITE_LOCK_DIR:-$TMP/areas-lock-$RANDOM}" \
        FREEBUFF_SUITE_CI_ONLY=0 \
        bash "$areas_suite/spawn-freebuff-agent-test.sh" "$@" \
        >"$TMP/areas.out" 2>"$TMP/areas.err" || rc=$?
    areas_out=$(cat "$TMP/areas.out")
    areas_err=$(cat "$TMP/areas.err")
    return "$rc"
}

# One named area runs alone, through the same runner: same summary line, same
# exit code, and a first line that says why it ran. The count is the fixture's
# three checks, not the whole suite's.
if run_areas_suite --no-wait --areas passfixture; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_out" 'ok 3 checks'
check contains "$areas_err" 'areas=passfixture source=areas'

# ---- the CI-only suite policy (#311) ----
# A session launched with --no-local-suite carries FREEBUFF_SUITE_CI_ONLY=1, and
# the runner refuses instead of spending the phone's cores on a suite CI runs.
# The refusal names the loop and the escape hatch, and runs no area at all.
if FREEBUFF_SUITE_CI_ONLY=1 FB_SUITE_LOCK_DIR="$TMP/ci-only-lock" \
    bash "$areas_suite/spawn-freebuff-agent-test.sh" --no-wait \
    --areas passfixture >"$TMP/ci.out" 2>"$TMP/ci.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$(cat "$TMP/ci.err")" 'local suites are off for this agent session'
check contains "$(cat "$TMP/ci.err")" 'gh pr checks NAME --watch'
check test -z "$(cat "$TMP/ci.out")"
# --local-ok is the documented way past it for a check CI cannot answer.
if FREEBUFF_SUITE_CI_ONLY=1 FB_SUITE_LOCK_DIR="$TMP/ci-only-lock" \
    bash "$areas_suite/spawn-freebuff-agent-test.sh" --no-wait --local-ok \
    --areas passfixture >"$TMP/ci.out" 2>"$TMP/ci.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$(cat "$TMP/ci.out")" 'ok 3 checks'

# The gate is where an area starts, so a direct `bash test/<area>.sh` meets the
# same refusal instead of walking past the runner (#319).
if FREEBUFF_SUITE_CI_ONLY=1 bash "$areas_suite/test/gatedfixture.sh" \
    >"$TMP/ci.out" 2>"$TMP/ci.err"; then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$(cat "$TMP/ci.err")" 'local suites are off for this agent session'
check contains "$(cat "$TMP/ci.err")" '--local-ok'
check test -z "$(cat "$TMP/ci.out")"
# The export the runner makes for a --local-ok run is the opt-in it accepts.
if FREEBUFF_SUITE_CI_ONLY=1 FREEBUFF_LOCAL_OK=1 \
    bash "$areas_suite/test/gatedfixture.sh" >"$TMP/ci.out" 2>"$TMP/ci.err"; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check test -z "$(cat "$TMP/ci.err")"

# #218: the area run says what it cost on stderr, and stdout is untouched: one
# `area=` line carrying the fixture's own count, one `suite=` line for the run.
check test "$(printf '%s\n' "$areas_out" | tail -n 1)" = 'ok 3 checks'
check test "$(printf '%s\n' "$areas_err" |
    grep -cE '^area=passfixture checks=3 seconds=[0-9]+$')" -eq 1
check contains "$areas_err" 'suite=cli areas=1 checks=3 seconds='

# ---- FB_TOOL runs the suite against another executable (#352) ----
# Every area starts the artifact itself, so which executable that is became a
# question a branch can answer: the harness reads it from FB_TOOL, and a
# worker keeps it, so a port runs these same areas against its own binary
# (#354) instead of growing a second suite.
stub_tool="$TMP/stub-tool"
printf '%s\n' '#!/usr/bin/env bash' 'printf "tool=stub\n"' >"$stub_tool"
chmod +x "$stub_tool"
cat >"$areas_suite/test/toolfixture.sh" <<'TOOLFIX'
out=$("$TOOL" --help 2>&1)
check contains "$out" 'tool=stub'
TOOLFIX
if FB_TOOL="$stub_tool" run_areas_suite --no-wait --areas toolfixture; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 0
check contains "$areas_out" 'ok 1 checks'
check contains "$areas_err" 'areas=toolfixture source=areas'
# The interpreter prefix is what FB_TOOL exists to remove: it ignored the
# executable bit every install ships and would have to be repeated in a port's
# copy of every area. One search keeps it out; the pattern is assembled from
# pieces so this check does not match itself.
interp=$(printf 'bash %s' '"$TOOL"')
check test -z "$(grep -rlF -- "$interp" "$ROOT/test" "$ROOT/gui-test.sh" || true)"

# A failing area still fails the runner: failed=0 is a promise of the area run,
# not a summary that always says ok.
if run_areas_suite --no-wait --areas failfixture; then rc=0; else rc=$?; fi
check test "$rc" -eq 1
check contains "$areas_err" 'FAIL failfixture.sh:'
check contains "$areas_err" '1/1 checks failed'

# An unknown area is refused by name before anything runs.
if run_areas_suite --no-wait --areas nope; then rc=0; else rc=$?; fi
check test "$rc" -eq 2
check contains "$areas_err" 'unknown area: nope'

# `--areas suite-lock` is a real area, run on its own through the real
# runner: the area-only count, not the suite's. The area does not have to be
# `monitor`: the proof is "more checks than the three-check fixture", so this
# costs one area instead of a second monitor run (#219). It needs no python3,
# unlike export, and it uses a lock of its own so it does not wait on this
# suite. It is not `build-sync` any more (#452): that area's first check is
# the manual's render, run by `./build.sh --check`, so nesting it made one
# failed render fail two areas of one job -- the nested run failed on one CI
# attempt and passed on the next while the same tree passed -- and it ran a
# whole build inside a test. A render belongs to the run that owns it.
#
# The nested run is told the artifact check this run already answered, the way
# a --jobs child is: it is the same tree, checked before the first area here.
# Without that it would repeat the render the line above removes.
nested_rc=0
FB_ARTIFACT_CHECKED=1 FB_SUITE_LOCK_DIR="$TMP/areas-nested-lock" \
    bash "$ROOT/spawn-freebuff-agent-test.sh" --no-wait --areas suite-lock \
    >"$TMP/areas-nested.out" 2>"$TMP/areas-nested.err" || nested_rc=$?
nested_out=$(cat "$TMP/areas-nested.out")
nested_err=$(cat "$TMP/areas-nested.err")
check test "$nested_rc" -eq 0
check contains "$nested_err" 'areas=suite-lock source=areas'
check test "$(printf '%s' "$nested_out" | grep -c '^ok [0-9][0-9]* checks$')" -eq 1
# suite-lock has 39 checks today, more than the three-check fixture, so this is
# neither the whole suite nor the fixture. A two-check area would fail here.
check test "$(printf '%s' "$nested_out" | sed -n 's/^ok \([0-9][0-9]*\) checks$/\1/p')" \
    -gt 3

# ---- a stale artifact is refused before an area can pass on old code (#283) ----

# The suite calls the shipped artifact, so a copy of the runner with a build
# that disagrees stands in for the contributor who edited src/ and forgot
# ./build.sh: the run has to say so and run nothing.
stale_suite="$TMP/stale-suite"
mkdir -p "$stale_suite/test"
cp "$ROOT/spawn-freebuff-agent-test.sh" "$stale_suite/"
copy_harness "$stale_suite"
printf 'check true\n' >"$stale_suite/test/passfixture.sh"
printf '%s\n' '#!/usr/bin/env bash' \
    'printf "build=stale artifact=spawn-freebuff-agent\\n"' \
    'exit 1' >"$stale_suite/build.sh"
chmod +x "$stale_suite/build.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$stale_suite/spawn-freebuff-agent"
chmod +x "$stale_suite/spawn-freebuff-agent"
stale_rc=0
FB_SUITE_LOCK_DIR="$TMP/stale-lock" \
    bash "$stale_suite/spawn-freebuff-agent-test.sh" --no-wait --areas passfixture \
    >"$TMP/stale.out" 2>"$TMP/stale.err" || stale_rc=$?
check test "$stale_rc" -eq 2
check contains "$(cat "$TMP/stale.err")" 'build: spawn-freebuff-agent is not what src/ builds'
check contains "$(cat "$TMP/stale.err")" 'build=stale artifact=spawn-freebuff-agent'
check contains "$(cat "$TMP/stale.err")" 'run ./build.sh, commit the result'
# The refusal is the whole run: no area was sourced and nothing said ok.
check test ! -s "$TMP/stale.out"
check test -z "$(grep '^area=' "$TMP/stale.err" || true)"

# The same tree with a build that agrees runs the fixture's one check, so the
# guard refuses a stale artifact and not the fixture itself.
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$stale_suite/build.sh"
fresh_rc=0
FB_SUITE_LOCK_DIR="$TMP/fresh-lock" \
    bash "$stale_suite/spawn-freebuff-agent-test.sh" --no-wait --areas passfixture \
    >"$TMP/fresh.out" 2>"$TMP/fresh.err" || fresh_rc=$?
check test "$fresh_rc" -eq 0
check contains "$(cat "$TMP/fresh.out")" 'ok 1 checks'
check contains "$(cat "$TMP/fresh.err")" 'area=passfixture checks=1'

# ---- --jobs: one process per area (#222) ----
# Two fixture areas, each writing down the $TMP it was given. Different paths
# are the point: one process per area is one temp repo per area, which is what
# makes a fixture one area leaves behind invisible to the next (#200).
cat >"$areas_suite/test/tmpone.sh" <<JOBS
printf '%s\n' "\$TMP" >"$TMP/jobs-tmp.one"
check true
JOBS
cat >"$areas_suite/test/tmptwo.sh" <<JOBS
printf '%s\n' "\$TMP" >"$TMP/jobs-tmp.two"
check true
JOBS
# A --jobs child gets FB_ARTIFACT_CHECKED on its command line, so it is in that
# child's environment (#291). It must be cleared before the area runs: a suite
# the area launches (the stale fixture above) has to meet its own check, not
# inherit a pass for a tree nobody looked at.
cat >"$areas_suite/test/flagfixture.sh" <<'FLAGS'
check test -z "${FB_ARTIFACT_CHECKED:-}"
FLAGS
if run_areas_suite --no-wait --jobs 2 --areas flagfixture,tmpone; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_out" 'ok 2 checks'

if run_areas_suite --no-wait --jobs 2 --areas tmpone,tmptwo; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check test "$(printf '%s\n' "$areas_out" | tail -n 1)" = 'ok 2 checks'
check contains "$areas_err" 'jobs=2 areas=2'
check test -s "$TMP/jobs-tmp.one"
check test -s "$TMP/jobs-tmp.two"
check test "$(cat "$TMP/jobs-tmp.one")" != "$(cat "$TMP/jobs-tmp.two")"

# One failing area still fails the run: its FAIL line is printed as it is, and
# the summary counts both areas' checks, not just the one that failed.
if run_areas_suite --no-wait --jobs 2 --areas passfixture,failfixture; then
    rc=0
else
    rc=$?
fi
check test "$rc" -eq 1
check contains "$areas_err" 'FAIL failfixture.sh:'
check contains "$areas_err" '1/4 checks failed'

# ---- serial: the same one process per area (#200) ----
# A plain run is a pool of one, so the default path gives each area the same
# isolation `--jobs` does: two areas never share the temp tree they are given.
if run_areas_suite --no-wait --areas tmpone,tmptwo; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_out" 'ok 2 checks'
check test -s "$TMP/jobs-tmp.one"
check test -s "$TMP/jobs-tmp.two"
check test "$(cat "$TMP/jobs-tmp.one")" != "$(cat "$TMP/jobs-tmp.two")"

# The concrete failure from #200: an area that makes a worktree, then an area
# that counts worktrees. Against one shared repo the count was 2 and the second
# area failed; each area's own repo makes it 1, which is what the count means.
cat >"$areas_suite/test/wtone.sh" <<'WTONE'
git -C "$REPO" worktree add -q -b fixture-wt "$REPO/.worktrees/fixture-wt" main
check true
WTONE
cat >"$areas_suite/test/wttwo.sh" <<'WTTWO'
check test "$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree ')" \
    -eq 1
WTTWO
if run_areas_suite --no-wait --areas wtone,wttwo; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_out" 'ok 2 checks'

# --changed end to end: a working-tree edit in the scratch tree selects its
# area, runs it and says so.
git -C "$areas_suite" init -q
git -C "$areas_suite" config user.email test@example.invalid
git -C "$areas_suite" config user.name Test
git -C "$areas_suite" config commit.gpgsign false
git -C "$areas_suite" add -A
git -C "$areas_suite" commit -qm init
git -C "$areas_suite" branch -M main
printf 'check true\ncheck true\n' >"$areas_suite/test/passfixture.sh"
if run_areas_suite --no-wait --changed main; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_err" 'areas=passfixture source=changed'
check contains "$areas_out" 'ok 2 checks'

# The lock is still taken for an area run, and --no-wait is still passed
# through: a fixture holder stands in for another suite.
areas_lockdir="$TMP/areas-holder"
mkdir -p "$areas_lockdir/fb-supervisor-suite.lock"
"$REAL_SLEEP" 60 &
areas_holder=$!
printf '%s\n' "$areas_holder" >"$areas_lockdir/fb-supervisor-suite.lock/pid"
if FB_SUITE_LOCK_DIR="$areas_lockdir" FB_SUITE_LOCK_WAIT=0 \
    run_areas_suite --areas passfixture; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_err" "waiting for another suite (pid $areas_holder)"
check contains "$areas_err" 'after 0s; running anyway'
if FB_SUITE_LOCK_DIR="$areas_lockdir" \
    run_areas_suite --no-wait --areas passfixture; then rc=0; else rc=$?; fi
check test "$rc" -eq 0
check contains "$areas_err" "another suite is running (pid $areas_holder); not waiting"
kill "$areas_holder" 2>/dev/null || true
wait "$areas_holder" 2>/dev/null || true
