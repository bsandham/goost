#!/bin/sh
# Build (via the in-process backend) and run every test program.
#
#   test/run.sh [path-to-goose]
#
# Each program asserts its own behaviour and prints one line on success.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
GOOSE=${1:-${GOOSE:-$HERE/../../goose/build/goose}}
[ -x "$GOOSE" ] || { echo "goose not found: $GOOSE" >&2; exit 1; }
fail=0
for t in "$HERE"/test_*.goose; do
    name=$(basename "$t" .goose)
    printf '%-16s ' "$name"
    if out=$("$GOOSE" run "$t" 2>&1); then
        echo "$out" | tail -1
    else
        echo "FAIL"
        echo "$out" >&2
        fail=1
    fi
done
exit $fail
