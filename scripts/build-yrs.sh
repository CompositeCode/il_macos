#!/usr/bin/env bash
# Builds the y-crdt C FFI (yffi, the Rust "yrs" Yjs port) as a universal static
# library and wraps it in Packages/ILKit/Vendor/CYrs.xcframework for the
# ILDocModel target (spike S-1).
#
# Requires: rustup + cargo, Xcode command line tools. Takes ~1–2 minutes.
# The xcframework is NOT committed (it is ~14 MB). Package.swift only adds the
# ILDocModel targets when it exists, so a fresh clone still builds without it.
# For production, publish the zipped xcframework as a release asset and switch
# Package.swift to `.binaryTarget(url:checksum:)` (what y-crdt/yswift does).
set -euo pipefail

YRS_TAG="${YRS_TAG:-v0.28.2}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Packages/ILKit/Vendor"
WORK="${TMPDIR:-/tmp}/il-yrs-build"

mkdir -p "$WORK" "$OUT"
if [ ! -d "$WORK/y-crdt" ]; then
  git clone --quiet --depth 1 --branch "$YRS_TAG" https://github.com/y-crdt/y-crdt.git "$WORK/y-crdt"
fi

rustup target add aarch64-apple-darwin x86_64-apple-darwin >/dev/null
export MACOSX_DEPLOYMENT_TARGET=15.0
(
  cd "$WORK/y-crdt"
  cargo build -p yffi --release --target aarch64-apple-darwin
  cargo build -p yffi --release --target x86_64-apple-darwin
)

STAGE="$WORK/stage"
rm -rf "$STAGE" && mkdir -p "$STAGE/include"
lipo -create \
  "$WORK/y-crdt/target/aarch64-apple-darwin/release/libyrs.a" \
  "$WORK/y-crdt/target/x86_64-apple-darwin/release/libyrs.a" \
  -output "$STAGE/libyrs.a"
strip -S -x "$STAGE/libyrs.a" 2>/dev/null || true

cp "$WORK/y-crdt/tests-ffi/include/libyrs.h" "$STAGE/include/libyrs.h"
cat > "$STAGE/include/module.modulemap" <<'EOF'
module CYrs {
    header "libyrs.h"
    link "yrs"
    export *
}
EOF

rm -rf "$OUT/CYrs.xcframework"
xcodebuild -create-xcframework \
  -library "$STAGE/libyrs.a" -headers "$STAGE/include" \
  -output "$OUT/CYrs.xcframework" >/dev/null

echo "Built $OUT/CYrs.xcframework from y-crdt $YRS_TAG"
du -sh "$OUT/CYrs.xcframework"
