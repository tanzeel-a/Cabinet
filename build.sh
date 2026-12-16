#!/bin/bash
# Builds Cabinet.app.
#
#   ./build.sh            release build → build/Cabinet.app
#   ./build.sh install    …and copy it to /Applications
#   ./build.sh run        …and launch it
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Cabinet.app"

echo "▸ Compiling (release)…"
swift build -c release --product Cabinet
BIN="$(swift build -c release --show-bin-path)/Cabinet"

echo "▸ Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cabinet"
cp Resources/Info.plist "$APP/Contents/Info.plist"

ICNS="build/AppIcon.icns"
if [ ! -f "$ICNS" ] || [ Scripts/make-icon.swift -nt "$ICNS" ]; then
    echo "▸ Drawing app icon…"
    rm -rf build/AppIcon.iconset
    swift Scripts/make-icon.swift build/AppIcon.iconset >/dev/null
    iconutil -c icns build/AppIcon.iconset -o "$ICNS"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing (ad-hoc)…"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "✓ Built $APP"

case "${1:-}" in
    install)
        rm -rf /Applications/Cabinet.app
        cp -R "$APP" /Applications/
        echo "✓ Installed to /Applications/Cabinet.app"
        ;;
    run)
        open "$APP"
        ;;
esac
