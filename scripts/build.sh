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
  -O2
  -Wall
  -Wno-deprecated-declarations
  -Wno-unused-function
  -Wl,-install_name,@rpath/AdAutoClicker.dylib
  -framework UIKit
  -framework Foundation
  -framework CoreGraphics
  -framework QuartzCore
)

for ARCH in arm64 arm64e; do
  echo "==> Building $ARCH"
  xcrun --sdk iphoneos clang -arch "$ARCH" "${COMMON_FLAGS[@]}" "${SOURCES[@]}" \
    -o "$BUILD_DIR/AdAutoClicker-$ARCH.dylib"
done

xcrun lipo -create \
  "$BUILD_DIR/AdAutoClicker-arm64.dylib" \
  "$BUILD_DIR/AdAutoClicker-arm64e.dylib" \
  -output "$DIST_DIR/AdAutoClicker.dylib"

# Ad-hoc signature for safety; TrollFools re-signs the dylib during injection anyway.
if ! codesign --force --sign - "$DIST_DIR/AdAutoClicker.dylib"; then
  echo "warning: ad-hoc codesign failed, continuing (TrollFools will sign it)"
fi

echo "==> Done: $DIST_DIR/AdAutoClicker.dylib"
lipo -info "$DIST_DIR/AdAutoClicker.dylib"
