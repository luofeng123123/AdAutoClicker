#!/usr/bin/env bash
# Builds a self-contained (bare) arm64 + arm64e dylib for TrollFools in-place injection.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
mkdir -p "$BUILD_DIR" "$DIST_DIR"

SOURCES=(src/*.m)
COMMON_FLAGS=(
  -isysroot "$SDK"
  -miphoneos-version-min=14.0
  -dynamiclib
  -fobjc-arc
  -fvisibility=hidden
  -Os
  -Wall
  -Wno-deprecated-declarations
  -Wno-unused-function
  -Wl,-install_name,@rpath/AdAutoClicker.dylib
  -Wl,-dead_strip
  -Wl,-x
  -framework UIKit
  -framework Foundation
  -framework CoreGraphics
  -framework QuartzCore
  -framework Vision
)

for ARCH in arm64 arm64e; do
  echo "==> Building $ARCH"
  xcrun --sdk iphoneos clang -arch "$ARCH" "${COMMON_FLAGS[@]}" "${SOURCES[@]}" \
    -o "$BUILD_DIR/AdAutoClicker-$ARCH.dylib"
  # Drop local symbols left in __LINKEDIT to shrink the binary further.
  xcrun strip -x "$BUILD_DIR/AdAutoClicker-$ARCH.dylib" || true
done

# Fat binary: third-party App Store apps run the arm64 slice, system/arm64e apps the arm64e slice.
xcrun lipo -create \
  "$BUILD_DIR/AdAutoClicker-arm64.dylib" \
  "$BUILD_DIR/AdAutoClicker-arm64e.dylib" \
  -output "$DIST_DIR/AdAutoClicker.dylib"

# Single-architecture arm64 build (~half the size) for injecting ordinary third-party apps only.
cp "$BUILD_DIR/AdAutoClicker-arm64.dylib" "$DIST_DIR/AdAutoClicker-arm64.dylib"

# Ad-hoc signature for safety; TrollFools re-signs the dylib during injection anyway.
for OUT in "$DIST_DIR/AdAutoClicker.dylib" "$DIST_DIR/AdAutoClicker-arm64.dylib"; do
  if ! codesign --force --sign - "$OUT"; then
    echo "warning: ad-hoc codesign failed for $OUT, continuing (TrollFools will sign it)"
  fi
done

echo "==> Done:"
for OUT in "$DIST_DIR/AdAutoClicker.dylib" "$DIST_DIR/AdAutoClicker-arm64.dylib"; do
  ls -l "$OUT"
  lipo -info "$OUT"
done
