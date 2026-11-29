#!/bin/sh
# Run every test program in every library of this package.
#
#   test/run.sh [path-to-goose]
#
# Layout follows Boost: each library under libs/ owns its tests, and each test
# asserts its own behaviour and prints one line on success.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GOOSE=${1:-${GOOSE:-}}
if [ -z "$GOOSE" ]; then
    if command -v goose >/dev/null 2>&1; then
        GOOSE=$(command -v goose)
    elif [ -x "$HOME/python/goose/build/goose" ]; then
        GOOSE="$HOME/python/goose/build/goose"
    elif [ -x "$HOME/goose/build/goose" ]; then
        GOOSE="$HOME/goose/build/goose"
    else
        GOOSE=goose
    fi
fi
[ -x "$GOOSE" ] || { echo "goose not found: $GOOSE" >&2; exit 1; }
fail=0
for t in "$ROOT"/libs/*/test/test_*.goose; do
    [ -e "$t" ] || continue
    name=$(basename "$(dirname "$(dirname "$t")")")/$(basename "$t" .goose)
    printf '%-24s ' "$name"
    if out=$("$GOOSE" run "$t" 2>&1); then
        echo "$out" | tail -1
    else
        echo "FAIL"
        echo "$out" >&2
        fail=1
    fi
done
exit $fail
