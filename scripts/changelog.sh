#!/usr/bin/env bash
# Render the region CHANGELOG.md's `## [Unreleased]` body holds (#534).
#
# A change adds one file, `changelog.d/<issue>.md`, instead of a line in
# CHANGELOG.md. One block in one file made every merge of a wave a textual
# conflict in a file no build reads: a wave of three PRs meant up to three
# replays and three CI rounds for prose. Two fragments are two paths, so the
# same wave merges without a replay.
#
# A fragment opens with its section — `### Added`, `### Changed`,
# `### Deprecated`, `### Removed`, `### Fixed` or `### Security`, Keep a
# Changelog's six — and carries its bullets below it. build.sh splices this
# script's output between `<!-- changelog:begin -->` and
# `<!-- changelog:end -->`, and `--check` reports a stale render as
# `stale=changelog file=CHANGELOG.md`, the way it reports a stale completion
# fixture (#507).
#
# The render is a function of the fragments alone, never of the order they
# arrived: each section prints its fragments in issue-number order and the
# sections print in Keep a Changelog's order, so the same set always renders
# the same bytes and a second fragment never rewrites the first one's lines.
# Not shipped.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
dir="$here/changelog.d"

die() {
    printf 'changelog.sh: %s\n' "$*" >&2
    exit 1
}

[ -d "$dir" ] || die 'missing changelog.d (the fragment directory)'

# The order a reader expects, and the order the sections print in.
sections=(Added Changed Deprecated Removed Fixed Security)

tmp=$(mktemp) || die 'mktemp failed'
trap 'rm -f "$tmp"' EXIT

# One `number<TAB>name` line per fragment. A fragment is any `*.md` whose name
# starts with its issue number; every other name is either the README or a
# mistake, and a mistake is named rather than skipped, because a silently
# dropped entry is a release note nobody wrote.
for file in "$dir"/*.md; do
    [ -e "$file" ] || continue
    name=${file##*/}
    if [ "$name" = README.md ]; then
        continue
    fi
    case $name in
        [0-9]*) ;;
        *) die "$name: a fragment's name starts with its issue number (changelog.d/<issue>.md)" ;;
    esac
    printf '%s\t%s\n' "${name%%[!0-9]*}" "$name" >>"$tmp"
done

# Issue numbers sort as numbers, so 69.md sorts before 534.md whatever the digit
# count, and the name breaks a tie: two entries for one issue are `<issue>.md`
# and `<issue>-<slug>.md`.
order=$(LC_ALL=C sort -k1,1n -k2,2 "$tmp")

section_of() {
    # section_of FILE -> the fragment's first non-blank line, which is its
    # section heading.
    awk 'NF { print; exit }' "$1"
}

validate_fragment() {
    # A broken fragment fails the build by name before anything is rendered,
    # instead of printing a changelog that quietly lacks its entry.
    local file=$1 name=${1##*/} first section known='' bullet
    first=$(section_of "$file")
    section=${first#'### '}
    if [ "$section" = "$first" ]; then
        die "$name: the first line must be the section, one of: ### ${sections[*]}"
    fi
    for s in "${sections[@]}"; do
        if [ "$section" = "$s" ]; then
            known=$s
        fi
    done
    [ -n "$known" ] || die "$name: unknown section '$section' (one of: ${sections[*]})"
    bullet=$(awk '
        began && /^- / { print; exit }
        !began && NF { began = 1 }
    ' "$file")
    [ -n "$bullet" ] || die "$name: add at least one '- ' entry under the section"
}

print_body() {
    # print_body FILE -> the lines under the heading, verbatim, with the leading
    # and trailing blank lines dropped so the caller owns the spacing between
    # entries. An entry's own blank lines are part of it and stay, which is why
    # the blanks the heading and the first bullet may be separated by are
    # skipped rather than squeezed.
    awk '
        began && !seen && /^[[:space:]]*$/ { next }
        began && /^[[:space:]]*$/ { pending = pending "\n"; next }
        began { printf "%s", pending; pending = ""; print; seen = 1 }
        !began && NF { began = 1 }
    ' "$1"
}

# Blocks — one section heading or one fragment's body — are separated by exactly
# one blank line and the region ends without one.
blocks=0
emit_block() {
    if [ "$blocks" -gt 0 ]; then
        printf '\n'
    fi
    blocks=$((blocks + 1))
}

while IFS=$'\t' read -r num name; do
    [ -n "$name" ] || continue
    validate_fragment "$dir/$name"
done <<<"$order"

printf '%s\n' '<!-- changelog:begin -->'
printf '%s\n' \
    'Generated from the fragments in `changelog.d/` by `scripts/changelog.sh`:' \
    '`./build.sh` rewrites this region and `--check` fails when it is stale.' \
    'Add a fragment, never a line here.'
printf '\n'

for section in "${sections[@]}"; do
    heading=0
    while IFS=$'\t' read -r num name; do
        [ -n "$name" ] || continue
        [ "$(section_of "$dir/$name")" = "### $section" ] || continue
        if [ "$heading" -eq 0 ]; then
            emit_block
            printf '### %s\n' "$section"
            heading=1
        fi
        emit_block
        print_body "$dir/$name"
    done <<<"$order"
done

printf '%s\n' '<!-- changelog:end -->'
