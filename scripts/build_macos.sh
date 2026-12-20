#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Boumusic para macOS — Compilador Universal Binary (x86_64 10.13+ & arm64 11.0+)
# Compatible desde macOS High Sierra 10.13 hasta macOS 27 (Intel & Apple Silicon)
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$ROOT_DIR/src"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
VERSION="${APP_VERSION:-1.0.1}"

rm -rf "$BUILD_DIR/app" "$DIST_DIR"
mkdir -p "$BUILD_DIR/bin" "$BUILD_DIR/app" "$DIST_DIR"

SOURCES=(
    "$SRC_DIR/main.m"
    "$SRC_DIR/BMModels.m"
    "$SRC_DIR/BMAudioEngine.m"
    "$SRC_DIR/BMLibraryManager.m"
    "$SRC_DIR/BMDownloader.m"
    "$SRC_DIR/BMServerClient.m"
    "$SRC_DIR/BMDiscordRPC.m"
    "$SRC_DIR/BMVisualizerView.m"
    "$SRC_DIR/BMMainWindowController.m"
    "$SRC_DIR/BMAppDelegate.m"
)

FRAMEWORKS=(
    -framework Foundation
    -framework Cocoa
    -framework AVFoundation
    -framework CoreMedia
    -framework Accelerate
    -framework QuartzCore
    -weak_framework MediaPlayer
)

COMMON_FLAGS=(
    -fobjc-arc
    -O2
    -Wall
    -Wextra
    -Wno-deprecated-declarations
    -I"$SRC_DIR"
)

echo "=== [1/5] Compilando slice Intel x86_64 (min macOS 10.13 High Sierra, linker clasico + estricta disponibilidad 10.13) ==="
X64_LD_FLAGS=()
if clang -Wl,-ld_classic -x c - -o /dev/null <<<'int main(){return 0;}' 2>/dev/null; then
    X64_LD_FLAGS+=("-Wl,-ld_classic")
    echo "Usando -Wl,-ld_classic para maxima compatibilidad con macOS 10.13 High Sierra"
fi
clang -arch x86_64 -mmacosx-version-min=10.13 \
    -Werror=unguarded-availability-new \
    -Werror=unguarded-availability \
    "${COMMON_FLAGS[@]}" \
    "${X64_LD_FLAGS[@]}" \
    "${SOURCES[@]}" \
    "${FRAMEWORKS[@]}" \
    -o "$BUILD_DIR/bin/Boumusic-x86_64"

echo "--- Comprobando simbolos prohibidos (10.14+) en slice x86_64 ---"
if nm -u "$BUILD_DIR/bin/Boumusic-x86_64" | grep -E "objc_alloc_init|objc_opt_|NSAppearanceNameDarkAqua"; then
    echo "ERROR: Se detectaron simbolos exclusivos de macOS 10.14+ en el slice x86_64!"
    exit 1
fi
echo "OK: Cero simbolos exclusivos de macOS 10.14+ en slice x86_64"

echo "=== [2/5] Compilando slice Apple Silicon arm64 (min macOS 11.0 Big Sur) ==="
clang -arch arm64 -mmacosx-version-min=11.0 \
    "${COMMON_FLAGS[@]}" \
    "${SOURCES[@]}" \
    "${FRAMEWORKS[@]}" \
    -o "$BUILD_DIR/bin/Boumusic-arm64"

echo "=== [3/5] Uniendo en Universal Binary (lipo) ==="
lipo -create \
    "$BUILD_DIR/bin/Boumusic-x86_64" \
    "$BUILD_DIR/bin/Boumusic-arm64" \
    -output "$BUILD_DIR/bin/Boumusic"

file "$BUILD_DIR/bin/Boumusic"
lipo -info "$BUILD_DIR/bin/Boumusic"
echo "--- Verificando minos en slice x86_64 ---"
otool -arch x86_64 -l "$BUILD_DIR/bin/Boumusic" | grep -A 3 -E "LC_VERSION_MIN_MACOSX|LC_BUILD_VERSION" || true
echo "--- Verificando minos en slice arm64 ---"
otool -arch arm64 -l "$BUILD_DIR/bin/Boumusic" | grep -A 3 -E "LC_VERSION_MIN_MACOSX|LC_BUILD_VERSION" || true
echo "--- Verificando librerías enlazadas (x86_64) ---"
otool -arch x86_64 -L "$BUILD_DIR/bin/Boumusic"

echo "=== [4/5] Creando bundle Boumusic.app + icono Boumusic.icns ==="
APP_BUNDLE="$BUILD_DIR/app/Boumusic.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BUILD_DIR/bin/Boumusic" "$APP_BUNDLE/Contents/MacOS/Boumusic"
chmod 755 "$APP_BUNDLE/Contents/MacOS/Boumusic"
cp "$SRC_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

if [ -f "$ROOT_DIR/assets/icon.png" ]; then
    ICONSET="$BUILD_DIR/Boumusic.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    sips -z 16 16     "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_16x16.png" >/dev/null
    sips -z 32 32     "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
    sips -z 32 32     "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_32x32.png" >/dev/null
    sips -z 64 64     "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
    sips -z 128 128   "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_128x128.png" >/dev/null
    sips -z 256 256   "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
    sips -z 256 256   "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_256x256.png" >/dev/null
    sips -z 512 512   "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
    sips -z 512 512   "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$ROOT_DIR/assets/icon.png" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/Boumusic.icns"
fi

# Firma ad-hoc (obligatoria en Apple Silicon macOS 11-27)
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --verbose "$APP_BUNDLE"

echo "=== [5/5] Empaquetando .dmg y .zip Universal ==="
DMG_STAGE="$BUILD_DIR/dmg_stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

hdiutil create \
    -volname "Boumusic $VERSION" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DIST_DIR/Boumusic-macOS-v${VERSION}-Universal.dmg"

ditto -c -k --sequesterRsrc --keepParent \
    "$APP_BUNDLE" \
    "$DIST_DIR/Boumusic-macOS-v${VERSION}-Universal.zip"

(cd "$DIST_DIR" && shasum -a 256 * > SHA256SUMS.txt && cat SHA256SUMS.txt)
ls -lh "$DIST_DIR"
