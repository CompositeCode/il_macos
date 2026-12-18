#!/usr/bin/env bash
# Spike S-1 end-to-end interop: real Yjs/y-prosemirror (Node) <-> ILDocModel (yrs, Swift).
#   1. JS builds the fixture document and the web's concurrent edits (interop.mjs gen)
#   2. Swift loads them, makes its own edits, merges, writes its updates to out/
#   3. JS applies Swift's updates, checks them against the web editor's schema and diffs
#      the merged tree with Swift's (interop.mjs verify)
# Needs Node 18+, and Packages/ILKit/Vendor/CYrs.xcframework (scripts/build-yrs.sh).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"

[ -d "$HERE/node_modules" ] || npm --prefix "$HERE" ci
[ -d "$ROOT/Packages/ILKit/Vendor/CYrs.xcframework" ] || "$ROOT/scripts/build-yrs.sh"
rm -rf "$HERE/out"

node "$HERE/interop.mjs" gen
IL_S1_INTEROP_DIR="$HERE/out" swift test --package-path "$ROOT/Packages/ILKit" --filter "InteropTests|FuzzTests"
node "$HERE/interop.mjs" verify
