#!/usr/bin/env bash
# Build the shipped artifact from src/.
#
# `spawn-freebuff-agent` is one file on purpose: Install says copy it and
# `chmod +x`. Editing one 4,000-line file, and resolving a stale branch in it,
# is what src/ is for: this script concatenates the parts, in the order listed
# below, into that one shipped file byte for byte. The artifact keeps its
# one-file contract, and a change touches one small area.
#
# Two regions are generated rather than written (#139): the map block in
# src/00-head.sh and the part table in docs/development.md. scripts/map.sh
# derives both from the `# ---- <area> ----` banners, this script splices them
# between their markers, and --check fails when either is stale.
#
# docs/cli.md is generated too (#410), from the flag spec rather than the
# banners: the artifact this script just built renders `help --markdown`, and
# --check fails when the committed reference drifts from it.
#
# The three completion scripts are the fifth generated region (#507): the
# artifact renders them, normalised the way test/completion.sh normalises them,
# so a flag row that changes a script is a diff in the tree instead of three
# diffs CI reports and no command writes.
#
# docs/vendor-model.md is the third generated region (#482):
# scripts/model.sh renders the state table from src/15-model.sh, so the page a
# human reads and the table the tool classifies by cannot disagree.
#
# CHANGELOG.md's `## [Unreleased]` body is generated from changelog.d/ (#534):
# a change adds a fragment instead of a line, so a wave of pull requests adds
# separate paths and merges without replaying each other. scripts/changelog.sh
# renders it, and --check names a stale render as stale=changelog.
#
#   ./build.sh              rewrite the generated regions, docs/cli.md, the
#                           model page, the changelog and the artifact
#   ./build.sh --check      fail when any of them is not what src/ builds
#   ./build.sh --edited REF fail when the artifact changed but no part did
#   ./build.sh --out FILE   write the build elsewhere (review, tests)
#
# The parts are listed, not globbed: a new part has to be added here, and a
# missing one fails the build instead of being silently skipped.
set -euo pipefail

PARTS=(
    00-head.sh
    10-argv.sh
    11-completion.sh
    12-help.sh
    13-flags.sh
    15-model.sh
    20-discovery.sh
    30-preflight.sh
    40-wakelock.sh
    50-refusal.sh
    60-json.sh
    70-evidence.sh
    75-brief.sh
    78-picker.sh
    79-model-key.sh
    80-mirror.sh
    81-cast.sh
    82-claims.sh
    83-start.sh
    84-resume.sh
    85-status.sh
    86-list.sh
    87-sessions.sh
    87-sessions-output.sh
    88-hours.sh
    89-models.sh
    89b-probe.sh
    90-export.sh
    91-watch.sh
    92-gui.sh
    93-send.sh
    94-lifecycle.sh
    95-replay.sh
    96-finish.sh
    97-pool.sh
    99-dispatch.sh
)

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
artifact="$here/spawn-freebuff-agent"

die() {
    printf 'build.sh: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'USAGE'
Build the one shipped file from src/.

  ./build.sh              rewrite the generated regions, docs/cli.md and the
                          artifact
  ./build.sh --check      compare them with src/ and fail on a difference
                          (warns when this checkout is behind its origin)
  ./build.sh --edited REF fail when the artifact changed against REF but no
                          src/ part did, naming the part the edit belongs in
  ./build.sh --out FILE   write the build to FILE instead
USAGE
}

# A checkout that is behind its own origin builds an artifact that lacks the
# commits it has not pulled (#402): `./spawn-freebuff-agent` then runs code no
# one merged, and nothing said so. This is a warning rather than a failure:
# CI checks out a fresh tree, and a local checkout may be behind on purpose.
# Nothing here fetches, so the answer is only as fresh as the last fetch.
warn_behind() {
    local repo branch head up counts ahead behind
    repo=$(git -C "$here" rev-parse --show-toplevel 2>/dev/null) || return 0
    branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    case "$branch" in
        ''|HEAD) branch=main ;;
    esac
    head=$(git -C "$repo" rev-parse --verify --quiet HEAD 2>/dev/null) || return 0
    up=$(git -C "$repo" rev-parse --verify --quiet "refs/remotes/origin/$branch" 2>/dev/null) || return 0
    [ "$head" != "$up" ] || return 0
    counts=$(git -C "$repo" rev-list --left-right --count "$head...$up" 2>/dev/null) || return 0
    ahead=$(printf '%s' "$counts" | cut -f1)
    behind=$(printf '%s' "$counts" | cut -f2)
    case "$ahead$behind" in
        ''|*[!0-9]*) return 0 ;;
    esac
    [ "$ahead" -eq 0 ] && [ "$behind" -gt 0 ] || return 0
    printf 'build=warn behind n=%s checkout=%s origin/%s=%s\n' \
        "$behind" "${head:0:7}" "$branch" "${up:0:7}" >&2
    return 0
}

mode=build
out=$artifact
edited_ref=''
while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check; shift ;;
        --edited)
            mode=edited
            edited_ref=${2:-}
            [ -n "$edited_ref" ] || die '--edited needs a ref'
            shift 2
            ;;
        --out)
            out=${2:-}
            [ -n "$out" ] || die '--out needs a file'
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) die "unsupported argument: $1" ;;
    esac
done

# A commit may not hand-edit the generated file (#140). `--check` catches a
# stale artifact, but an edit that also skips src/ reads as "run ./build.sh",
# which is not the fix. This mode says which part the edit belongs in. It only
# inspects names and line numbers, so it is cheap and needs no build; a change
# that touches any part passes, and so does one that leaves the artifact alone
# (a rebuild is a mode-only or empty diff there).
if [ "$mode" = edited ]; then
    repo=$(git -C "$here" rev-parse --show-toplevel 2>/dev/null) ||
        die 'not a git checkout: --edited needs history'
    # The merge base is what this branch added, not what main did meanwhile;
    # a shallow clone without it falls back to the ref itself.
    base=$(git -C "$repo" merge-base "$edited_ref" HEAD 2>/dev/null) || base=''
    [ -n "$base" ] || base=$(git -C "$repo" rev-parse --verify --quiet "$edited_ref^{commit}") ||
        die "unknown base: $edited_ref"
    changed=$(git -C "$repo" diff --name-only "$base" 2>/dev/null) || die "cannot diff $base"
    # The list goes in on a here-string, as the manual's render does (#443): a
    # pipe lets `grep -q` exit at the first match, and under `set -o pipefail`
    # a printf still writing fails the pipeline. That read as "the artifact did
    # not change", and 7 of 10 runs missed a hand edit on a long diff (#452).
    if ! grep -qx 'spawn-freebuff-agent' <<<"$changed"; then
        printf 'edited=ok artifact=unchanged\n'
        exit 0
    fi
    if grep -q '^src/.*\.sh$' <<<"$changed"; then
        printf 'edited=ok artifact=spawn-freebuff-agent parts-changed=yes\n'
        exit 0
    fi
    # The edit's new-file line numbers pick the banner above them, and the
    # banner is the first line of its part, so the message names the file.
    starts=$(git -C "$repo" diff -U0 "$base" -- spawn-freebuff-agent 2>/dev/null |
        sed -n 's/^@@ -[0-9]*\(,[0-9]*\)\? +\([0-9]*\).*/\2/p' || true)
    banners=''
    if [ -n "$starts" ]; then
        banners=$(printf '%s\n' "$starts" | awk -v lines="$(printf '%s' "$starts")" '
            BEGIN { n = split(lines, want, "\n") }
            /^# ---- / { banner = $0 }
            { while (k < n && NR >= want[k + 1]) { k++; print banner } }
            END { while (k < n) { k++; print banner } }
        ' "$artifact")
    fi
    parts=''
    while IFS= read -r banner; do
        [ -n "$banner" ] || continue
        for part in "$here"/src/*.sh; do
            if [ "$(head -n 1 "$part")" = "$banner" ]; then
                parts+=" src/$(basename "$part")"
                break
            fi
        done
    done <<<"$banners"
    printf 'build=artifact-edited artifact=%s\n' "$(basename "$artifact")" >&2
    printf 'the artifact is generated: edit a src/ part and run ./build.sh\n' >&2
    if [ -n "$parts" ]; then
        printf 'the change falls in:%s\n' "$parts" >&2
    else
        printf 'the change falls in: src/00-head.sh (before the first banner)\n' >&2
    fi
    exit 1
fi

# ---- the generated regions (#139) ----
# The map and the part table are derived, not maintained: one pass over the
# banners names every part, so a new function or a new area needs no second
# edit. Only the lines between the markers are the generator's.
head_part="$here/src/00-head.sh"
docs_file="$here/docs/development.md"
cli_docs="$here/docs/cli.md"
model_docs="$here/docs/vendor-model.md"
changelog_file="$here/CHANGELOG.md"
changelog_dir="$here/changelog.d"
compl_dir="$here/test/fixtures/completion"
compl_shells=(bash zsh fish)
map_script="$here/scripts/map.sh"
model_script="$here/scripts/model.sh"
changelog_script="$here/scripts/changelog.sh"
[ -f "$map_script" ] || die 'missing scripts/map.sh (the map generator)'
[ -f "$model_script" ] || die 'missing scripts/model.sh (the model renderer)'
[ -f "$changelog_script" ] || die 'missing scripts/changelog.sh (the changelog renderer)'
[ -f "$head_part" ] || die 'missing src/00-head.sh'
[ -f "$docs_file" ] || die 'missing docs/development.md'
[ -f "$model_docs" ] || die 'missing docs/vendor-model.md'
[ -f "$changelog_file" ] || die 'missing CHANGELOG.md'
[ -d "$changelog_dir" ] || die 'missing changelog.d (the changelog fragments)'
[ -d "$compl_dir" ] || die 'missing test/fixtures/completion (the completion fixtures)'

tmp=$(mktemp) || die 'mktemp failed'
head_built=$(mktemp) || die 'mktemp failed'
docs_built=$(mktemp) || die 'mktemp failed'
cli_built=$(mktemp) || die 'mktemp failed'
map_block=$(mktemp) || die 'mktemp failed'
docs_block=$(mktemp) || die 'mktemp failed'
model_built=$(mktemp) || die 'mktemp failed'
model_block=$(mktemp) || die 'mktemp failed'
changelog_built=$(mktemp) || die 'mktemp failed'
changelog_block=$(mktemp) || die 'mktemp failed'
compl_tmp=$(mktemp -d) || die 'mktemp failed'
trap 'rm -f "$tmp" "$head_built" "$docs_built" "$cli_built" "$map_block" "$docs_block" "$model_built" "$model_block" "$changelog_built" "$changelog_block"
    rm -rf "$compl_tmp"' EXIT

bash "$map_script" --block "${PARTS[@]}" >"$map_block" ||
    die 'scripts/map.sh could not derive the function map'
bash "$map_script" --docs "${PARTS[@]}" >"$docs_block" ||
    die 'scripts/map.sh could not derive the part table'

splice() {
    # splice BEGIN END BLOCK FILE OUT -> FILE with the marked region replaced
    # by BLOCK. Both markers must be there: without them the region this build
    # owns is not the one in the file, and appending would drop the index.
    local begin=$1 end=$2 block=$3 file=$4 target=$5
    grep -qxF -- "$begin" "$file" || die "no $begin marker in ${file#"$here"/}"
    grep -qxF -- "$end" "$file" || die "no $end marker in ${file#"$here"/}"
    awk -v begin="$begin" -v end="$end" -v block="$block" '
        $0 == begin {
            while ((getline line < block) > 0) print line
            close(block)
            skip = 1
            next
        }
        skip && $0 == end { skip = 0; next }
        skip { next }
        { print }
    ' "$file" >"$target"
}

splice '# map:begin' '# map:end' "$map_block" "$head_part" "$head_built"
splice '<!-- map:begin -->' '<!-- map:end -->' "$docs_block" "$docs_file" "$docs_built"

# docs/vendor-model.md is the state model's human half (#482): the table lives
# in src/15-model.sh, scripts/model.sh renders it, and this splices the page
# the same way the map is spliced. One table, two readers, no drift.
bash "$model_script" >"$model_block" ||
    die 'scripts/model.sh could not render the model table'
[ -s "$model_block" ] || die 'the model table came out empty'
splice '<!-- model:begin -->' '<!-- model:end -->' "$model_block" "$model_docs" "$model_built"

# CHANGELOG.md's Unreleased body is the sixth generated region (#534). A pull
# request adds changelog.d/<issue>.md instead of a line in the one block every
# other PR was also editing, so a wave merges without a replay; scripts/
# changelog.sh renders the region and this splices it, which makes a forgotten
# rebuild a stale file rather than a hand-edited region nobody owns.
bash "$changelog_script" >"$changelog_block" ||
    die 'scripts/changelog.sh could not render the changelog'
[ -s "$changelog_block" ] || die 'the changelog render came out empty'
splice '<!-- changelog:begin -->' '<!-- changelog:end -->' \
    "$changelog_block" "$changelog_file" "$changelog_built"

# The build always uses the generated head, so --check and --out judge the map
# a build would produce even when the source file has not been rewritten yet.
for part in "${PARTS[@]}"; do
    [ -f "$here/src/$part" ] || die "missing part: src/$part (add it to PARTS in this file)"
    if [ "$part" = 00-head.sh ]; then
        cat "$head_built" >>"$tmp"
    else
        cat "$here/src/$part" >>"$tmp"
    fi
done

# The artifact has to stay runnable, and the shebang is the first byte of it:
# a build that reordered a part ahead of the shebang would ship a file that
# cannot run.
[ "$(head -n 1 "$tmp")" = '#!/usr/bin/env bash' ] ||
    die 'the first part must start with the shebang'
bash -n "$tmp" || die 'the concatenated parts do not parse'

# docs/cli.md comes from the flag spec through the manual's own renderer
# (#410): the artifact that was just built is the one authority, so the
# committed reference cannot describe a flag the parsers reject and a spec
# edit without a rebuild is a stale file rather than a silent drift.
bash "$tmp" help --markdown >"$cli_built" ||
    die 'the manual could not render docs/cli.md'
[ -s "$cli_built" ] || die 'docs/cli.md came out empty'

# The same artifact renders the three completion scripts (#507). Each one
# registers the path it was invoked as, which belongs to the machine rather
# than to the rendering, so it is normalised here exactly as the test
# normalises it: a fixture that recorded /tmp/tmp.abc123 would pass this build
# and fail the suite.
for shell in "${compl_shells[@]}"; do
    if ! bash "$tmp" completion "$shell" >"$compl_tmp/$shell.raw" 2>/dev/null; then
        die "the artifact could not render completion $shell"
    fi
    [ -s "$compl_tmp/$shell.raw" ] || die "completion $shell came out empty"
    sed -e "s|$tmp|<tool>|g" "$compl_tmp/$shell.raw" >"$compl_tmp/$shell.txt"
done

if [ "$mode" = check ]; then
    warn_behind
    # A stale region is reported on its own: a hand-built artifact could match
    # the stale source, and the next build would rewrite the source, so the
    # regions are judged apart from the artifact.
    stale=''
    cmp -s "$head_built" "$head_part" || stale+='stale=map file=src/00-head.sh\n'
    cmp -s "$docs_built" "$docs_file" || stale+='stale=docs file=docs/development.md\n'
    cmp -s "$cli_built" "$cli_docs" || stale+='stale=docs file=docs/cli.md\n'
    cmp -s "$model_built" "$model_docs" || stale+='stale=docs file=docs/vendor-model.md\n'
    cmp -s "$changelog_built" "$changelog_file" ||
        stale+='stale=changelog file=CHANGELOG.md\n'
    for shell in "${compl_shells[@]}"; do
        cmp -s "$compl_tmp/$shell.txt" "$compl_dir/$shell.txt" ||
            stale+="stale=completion file=test/fixtures/completion/$shell.txt\n"
    done
    cmp -s "$tmp" "$artifact" || stale+='stale=artifact file=spawn-freebuff-agent\n'
    if [ -z "$stale" ]; then
        printf 'build=ok artifact=%s parts=%s\n' "$(basename "$artifact")" "${#PARTS[@]}"
        exit 0
    fi
    printf 'build=stale artifact=%s\n' "$(basename "$artifact")" >&2
    printf '%b' "$stale" >&2
    cmp -s "$tmp" "$artifact" || diff -u "$artifact" "$tmp" | head -40 >&2 || true
    printf 'run ./build.sh and commit the result\n' >&2
    exit 1
fi

if [ "$mode" = build ]; then
    # Rewrite the two sources before the artifact, so a tree that ran this has
    # no stale region left behind for the next --check to report.
    if ! cmp -s "$head_built" "$head_part"; then
        cat "$head_built" >"$head_part"
        printf 'map=updated file=src/00-head.sh\n' >&2
    fi
    if ! cmp -s "$docs_built" "$docs_file"; then
        cat "$docs_built" >"$docs_file"
        printf 'map=updated file=docs/development.md\n' >&2
    fi
    if ! cmp -s "$cli_built" "$cli_docs"; then
        cat "$cli_built" >"$cli_docs"
        printf 'docs=updated file=docs/cli.md\n' >&2
    fi
    if ! cmp -s "$model_built" "$model_docs"; then
        cat "$model_built" >"$model_docs"
        printf 'docs=updated file=docs/vendor-model.md\n' >&2
    fi
    if ! cmp -s "$changelog_built" "$changelog_file"; then
        cat "$changelog_built" >"$changelog_file"
        printf 'changelog=updated file=CHANGELOG.md\n' >&2
    fi
    for shell in "${compl_shells[@]}"; do
        if ! cmp -s "$compl_tmp/$shell.txt" "$compl_dir/$shell.txt"; then
            cat "$compl_tmp/$shell.txt" >"$compl_dir/$shell.txt"
            printf 'completion=updated file=test/fixtures/completion/%s.txt\n' \
                "$shell" >&2
        fi
    done
fi

cat "$tmp" >"$out"
chmod +x "$out"
printf 'build=ok out=%s parts=%s\n' "$out" "${#PARTS[@]}"
