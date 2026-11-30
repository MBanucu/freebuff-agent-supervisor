#!/usr/bin/env bash
# Derive the function map and the part table from the src/ banners (#139).
#
#   scripts/map.sh --block PART...   the map block src/00-head.sh carries
#   scripts/map.sh --docs  PART...   the part table docs/development.md carries
#
# A PART is its file name under src/, in the order build.sh's PARTS array lists
# them: build.sh passes that array, so the order has one authority. Each
# `# ---- <area> ----` banner opens a block, and a `name()` line at column 0
# belongs to the block above it, which is also the part that defines it.
# build.sh splices the two blocks between the markers in each file, so neither
# is written by hand and a new function cannot drift out of the index.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd) || exit 1

die() {
    printf 'map.sh: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'USAGE'
Derive the function map and the part table from the src/ banners.

  scripts/map.sh --block PART...  the map block src/00-head.sh carries
  scripts/map.sh --docs  PART...  the part table docs/development.md carries

A PART is a file name under src/, in the order build.sh concatenates them.
USAGE
}

mode=block
while [ $# -gt 0 ]; do
    case $1 in
        --block) mode=block ;;
        --docs) mode=docs ;;
        -h|--help) usage; exit 0 ;;
        -*) die "unsupported argument: $1" ;;
        *) break ;;
    esac
    shift
done
[ $# -gt 0 ] || die 'no parts: name them in build order'

areas=()
parts=()
functions=()

# One pass over the parts in build order. A function before a part's first
# banner would belong to no block and vanish from the index, so it is refused
# instead of being silently left out.
for part in "$@"; do
    file="$here/src/$part"
    [ -f "$file" ] || die "missing part: src/$part"
    # One grep per part, not one read per line: a part is hundreds of lines of
    # code for a few banners and functions, and the build runs this twice.
    cur=''
    while IFS= read -r line; do
        case $line in
            '# ---- '*' ----'*)
                area=${line#\# ---- }
                # Tolerate a stray trailing marker character after the
                # closing ` ----`; the area name is what is between them.
                area=${area%% ----*}
                areas+=("$area")
                parts+=("src/$part")
                functions+=('')
                cur=$((${#areas[@]} - 1))
                continue
                ;;
        esac
        [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)\(\) ]] || continue
        [ -n "$cur" ] || die "src/$part defines ${BASH_REMATCH[1]} before its first banner"
        functions[cur]+="${BASH_REMATCH[1]} "
    done < <(grep -oE '^# ---- .* ----.*|^[A-Za-z_][A-Za-z0-9_]*\(\)' "$file" || true)
done

print_block() {
    # One block per area: the banner that names it, the part that owns it and
    # the functions under it, wrapped so the index stays readable. No line
    # numbers: they rot on the next edit.
    local i=0 line name
    printf '# map:begin\n'
    while [ "$i" -lt "${#areas[@]}" ]; do
        printf '#   %s [%s]\n' "${areas[i]}" "${parts[i]}"
        line=''
        for name in ${functions[i]-}; do
            if [ -z "$line" ]; then
                line="#     $name"
            elif [ $((${#line} + 2 + ${#name})) -gt 78 ]; then
                printf '%s\n' "$line"
                line="#     $name"
            else
                line+=", $name"
            fi
        done
        if [ -n "$line" ]; then
            printf '%s\n' "$line"
        else
            printf '#     no functions\n'
        fi
        i=$((i + 1))
    done
    printf '# map:end\n'
}

print_docs() {
    # The same pass as a table: every part in build order, with the areas its
    # banners open. A part with no banner (the head) is named with a dash so
    # the row still appears.
    local part names i
    printf '<!-- map:begin -->\n'
    printf '| Part | Areas |\n'
    printf '| --- | --- |\n'
    for part in "$@"; do
        names=''
        i=0
        while [ "$i" -lt "${#parts[@]}" ]; do
            if [ "${parts[i]}" = "src/$part" ]; then
                if [ -z "$names" ]; then
                    names=${areas[i]}
                else
                    names+="; ${areas[i]}"
                fi
            fi
            i=$((i + 1))
        done
        printf '| `%s` | %s |\n' "$part" "${names:-—}"
    done
    printf '<!-- map:end -->\n'
}

if [ "$mode" = docs ]; then
    print_docs "$@"
else
    print_block
fi
