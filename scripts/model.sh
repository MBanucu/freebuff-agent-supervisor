#!/usr/bin/env bash
# Render the table that docs/vendor-model.md's marked region holds (#482).
#
# The table itself lives in src/15-model.sh: the artifact reads it at run time,
# and this script reads the same rows to write the page. build.sh splices the
# output between `<!-- model:begin -->` and `<!-- model:end -->` and --check
# fails when the committed page is not what these rows render, so the page and
# the code cannot disagree. Not shipped.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
# shellcheck source=../src/15-model.sh
. "$here/src/15-model.sh"

printf '%s\n' '<!-- model:begin -->'
printf '%s\n' \
    'Generated from `src/15-model.sh` by `scripts/model.sh`: `./build.sh`' \
    'rewrites this region and `--check` fails when the page and the table' \
    'disagree. Do not edit it by hand.'
printf '\n'

printf '## The states\n\n'
printf '| State | Source | Evidence | Leaves on | Ends the run |\n'
printf '| --- | --- | --- | --- | --- |\n'
while IFS='~' read -r state source class terminal evidence leaves; do
    [ -n "$state" ] || continue
    printf '| `%s` | %s | %s | %s | %s |\n' \
        "$state" "$source" "$evidence" "$leaves" "$terminal"
done <<<"$MODEL_STATES"
printf '\n'

printf '## The refusal sentences\n\n'
printf '`REFUSED_RE` is this column joined with `|`, so the classifier, the\n'
printf 'send gate and the strike ledger all read one vocabulary.\n\n'
printf '| Kind | Session state | Strike | Sentence shape |\n'
printf '| --- | --- | --- | --- |\n'
while IFS='~' read -r kind state strike pattern; do
    [ -n "$kind" ] || continue
    printf '| `%s` | `%s` | %s | `%s` |\n' \
        "$kind" "$state" "$strike" "${pattern//|/\\|}"
done <<<"$MODEL_REFUSALS"
printf '\n'

printf "## The account's answers\n\n"
printf '| State | What it means | Then |\n'
printf '| --- | --- | --- |\n'
while IFS='~' read -r state means next; do
    [ -n "$state" ] || continue
    printf '| `%s` | %s | %s |\n' "$state" "$means" "$next"
done <<<"$MODEL_ACCOUNT_STATES"
printf '%s\n' '<!-- model:end -->'
