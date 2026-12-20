#!/bin/sh
# The Tessera path carries no LoopKit. The TesseraKit guard checks this.
# It fails on an import of LoopKit or LoopKitUI.
#
#   sh scripts/tessera-guard.sh
#
# TESSERAKIT_PATH gives the path to the TesseraKit checkout.

set -eu
cd "$(dirname "$0")/.."

KIT="${TESSERAKIT_PATH:-../open-source-aid/TesseraKit}"
[ -f "$KIT/Scripts/guard.sh" ] || {
    printf 'tessera-guard: no TesseraKit at %s; set TESSERAKIT_PATH\n' "$KIT" >&2
    exit 1
}

# The guard runs from the TesseraKit checkout, so these paths are absolute.
ROOT=$(pwd)
FILES=$(find "$ROOT/Trio/Sources/Tessera" "$ROOT/TrioTests/TesseraTests" -name '*.swift' | sort)
[ -n "$FILES" ] || { printf 'tessera-guard: no files to scan\n' >&2; exit 1; }

# shellcheck disable=SC2086
sh "$KIT/Scripts/guard.sh" --scan $FILES
