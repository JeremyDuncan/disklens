#!/bin/bash
# Builds build/DiskLens.app. Set CODESIGN_IDENTITY to sign with a certificate.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product DiskLens
app="build/DiskLens.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/DiskLens" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
if [[ ! -f build/AppIcon.icns ]]; then
    swift scripts/make-icon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$app"
echo "Built $PWD/$app"
