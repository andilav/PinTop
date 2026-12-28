#!/bin/bash
# Build, install into /Applications (so it shows up in Launchpad) and refresh Launchpad.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="/Applications/PinTop.app"
pkill -f "PinTop.app/Contents/MacOS/PinTop" 2>/dev/null || true
sleep 0.5
rm -rf "$DEST"
cp -R "build/PinTop.app" "$DEST"

# Register with LaunchServices and refresh Launchpad.
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREG" ]; then
  "$LSREG" -f "$DEST" >/dev/null 2>&1 || true
fi
killall Dock 2>/dev/null || true

echo "Установлено: $DEST"
echo "Иконка: $DEST/Contents/Resources/AppIcon.icns"
