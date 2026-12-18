#!/usr/bin/env bash
# D-22 gate: a Mac editing session made through the TextKit 2 bridge (ILDocEditor), replayed in
# the real Yjs + y-prosemirror and diffed (replay.mjs). Uses the S-1 fixtures (base.bin, the web's
# concurrent edit). Needs Node 18+ and Packages/ILKit/Vendor/CYrs.xcframework.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"

[ -d "$HERE/node_modules" ] || npm --prefix "$HERE" ci
[ -d "$ROOT/Packages/ILKit/Vendor/CYrs.xcframework" ] || "$ROOT/scripts/build-yrs.sh"
rm -f "$HERE"/out/d22-*

IL_D22_INTEROP_DIR="$HERE/out" swift test --package-path "$ROOT/Packages/ILKit" --filter InteropReplayTests
node "$HERE/replay.mjs"
