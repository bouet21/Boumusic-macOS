#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build/tests"
mkdir -p "$BUILD_DIR"

echo "=== Compilando y ejecutando tests unitarios de Boumusic macOS ==="
clang -fobjc-arc -O2 \
    -I"$ROOT_DIR/src" \
    "$ROOT_DIR/tests/BMTests.m" \
    "$ROOT_DIR/src/BMModels.m" \
    "$ROOT_DIR/src/BMAudioEngine.m" \
    "$ROOT_DIR/src/BMLibraryManager.m" \
    "$ROOT_DIR/src/BMDownloader.m" \
    "$ROOT_DIR/src/BMServerClient.m" \
    "$ROOT_DIR/src/BMDiscordRPC.m" \
    -framework Foundation \
    -framework Cocoa \
    -framework AVFoundation \
    -framework CoreMedia \
    -framework Accelerate \
    -weak_framework MediaPlayer \
    -o "$BUILD_DIR/BMTests"

"$BUILD_DIR/BMTests"
