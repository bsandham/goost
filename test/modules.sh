#!/bin/sh
# Build every public module front and every example.
#
#   test/modules.sh [path-to-goose]
#
# test/run.sh proves the library behaves; this proves it is *importable* and
# that the examples in the README still build. A front file that points at a
# module which no longer exists, or an example that uses a function that was
# renamed, is a failure here and nowhere else — the tests import their parts
# directly and would not notice.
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

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
fail=0

# Every module the package root exports, taken from the root itself so a new
# one is covered without editing this script. goost.goose is the entry, not a
# module a program imports on its own.
for front in "$ROOT"/*.goose; do
    m=$(basename "$front" .goose)
    [ "$m" = goost ] && continue
    printf 'module %-12s ' "$m"
    cat > "$OUT/use_$m.goose" <<EOF
import goost from "$ROOT";
import goost.$m;
fn main() {}
EOF
    if out=$("$GOOSE" build -o "$OUT/bin_$m" "$OUT/use_$m.goose" 2>&1); then
        echo ok
    else
        echo FAIL
        echo "$out" >&2
        fail=1
    fi
done

# Examples are root files, run by whoever read the README. Building them is the
# only thing that keeps those instructions honest.
for e in "$ROOT"/libs/*/example/*.goose; do
    [ -e "$e" ] || continue
    name=$(basename "$(dirname "$(dirname "$e")")")/$(basename "$e" .goose)
    printf 'example %-24s ' "$name"
    if out=$("$GOOSE" build -o "$OUT/$(echo "$name" | tr / _)" "$e" 2>&1); then
        echo ok
    else
        echo FAIL
        echo "$out" >&2
        fail=1
    fi
done

exit $fail
