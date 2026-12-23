#!/bin/bash
# Télécharge MobileVLCKit (moteur de lecture VLC pour iPad) dans Frameworks/, sauf si cette version y est déjà.
# Gardé hors du dépôt : plusieurs centaines de Mo. Les symboles de débogage sont retirés à l'arrivée.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="3.7.5-a213fd11-6de05adc"   # 3.7.5 : la première avec une tranche simulateur arm64
URL="https://download.videolan.org/cocoapods/prod/MobileVLCKit-${VERSION}.tar.xz"
DEST="Frameworks/MobileVLCKit.xcframework"
MARKER="Frameworks/MobileVLCKit.version"
if [ -d "$DEST" ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$VERSION" ]; then echo "▸ MobileVLCKit déjà présent"; exit 0; fi
mkdir -p Frameworks
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
echo "▸ Téléchargement de MobileVLCKit…"
curl -fL --progress-bar -o "$TMP/v.tar.xz" "$URL"
tar -xJf "$TMP/v.tar.xz" -C "$TMP"
SRC="$(find "$TMP" -maxdepth 3 -type d -name 'MobileVLCKit.xcframework' | head -1)"
[ -n "$SRC" ] || { echo "✗ MobileVLCKit.xcframework introuvable"; exit 1; }
rm -rf "$DEST"; mv "$SRC" "$DEST"
rm -rf "$DEST"/*/dSYMs
for i in 0 1 2; do /usr/libexec/PlistBuddy -c "Delete :AvailableLibraries:$i:DebugSymbolsPath" "$DEST/Info.plist" 2>/dev/null || true; done
echo "$VERSION" > "$MARKER"
echo "✓ MobileVLCKit $VERSION"
