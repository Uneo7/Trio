#!/bin/sh
# The Tessera path carries no LoopKit. The TesseraKit guard checks this.
# It fails on an import of LoopKit or LoopKitUI.
#
# It also fails on an import of the adapter's LoopKit modules anywhere in the
# app. Those modules link LoopKit, so one import of them puts the pump back on
# the path it left.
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

LOOPKIT_MODULES='(AdapterTrio|AdapterTrioUI|YpsoKit)'
PATTERN="(^|[[:space:]])(@[A-Za-z_][A-Za-z0-9_]*[[:space:]]+)*import[[:space:]]+([a-z]+[[:space:]]+)?$LOOPKIT_MODULES([^A-Za-z0-9_]|\$)"

if grep -rInE "$PATTERN" "$ROOT/Trio" "$ROOT/TrioTests" --include='*.swift'; then
    printf 'tessera-guard: the line above imports a LoopKit module of the adapter\n' >&2
    exit 1
fi

printf 'tessera-guard: ok\n'
