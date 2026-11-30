#!/usr/bin/env bash
# Build the spike's fbgo binary (#354). Nothing here is shipped: the tool is
# still the one bash file, and this tree exists to measure a port.
#
#   ./go/build.sh              write go/fbgo, static and CGO-free
#   ./go/build.sh --out FILE   write the binary elsewhere
#   ./go/build.sh --arm64      cross-compile the Linux arm64 binary, timed
#
# CGO_ENABLED=0 is the point of the measurement: the binary must be static so a
# Termux install has nothing to resolve at run time.
set -euo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
out="$here/fbgo"
goos=''
goarch=''
timed=''
while [ $# -gt 0 ]; do
    case "$1" in
        --out)
            out=${2:-}
            [ -n "$out" ] || { printf 'build.sh: --out needs a file\n' >&2; exit 1; }
            shift 2
            ;;
        --arm64) goos=linux; goarch=arm64; timed=1; shift ;;
        -h|--help)
            sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) printf 'build.sh: unsupported argument: %s\n' "$1" >&2; exit 1 ;;
    esac
done

cd "$here"
start=$(date +%s%N 2>/dev/null || date +%s)
# The names go in the environment of the one command, not as a word built by
# an expansion: `CGO_ENABLED=0 ${goos:+GOOS=$goos}` expands to an argument, and
# the shell then tries to run a program called GOOS=linux.
CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" \
    go build -trimpath -buildvcs=false -o "$out" .
end=$(date +%s%N 2>/dev/null || date +%s)
case "$start$end" in
    *[!0-9]*) seconds='?' ;;
    *) seconds=$(( (end - start) / 1000000 )) ;;
esac
printf 'built=%s bytes=%s ms=%s goos=%s goarch=%s cgo=0\n' \
    "$out" "$(wc -c <"$out" | tr -d ' ')" "$seconds" \
    "${goos:-$(go env GOOS)}" "${goarch:-$(go env GOARCH)}"
