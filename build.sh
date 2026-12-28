#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

CERT_CN="PinTop Local Signing"
KC="$HOME/Library/Keychains/pintop-signing.keychain-db"


# Icon: regenerate when the generator is newer than the icns.
if [ ! -f AppIcon.icns ] || [ make-icon.swift -nt AppIcon.icns ]; then
  swift make-icon.swift
fi

swift build -c release
APP="build/PinTop.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PinTop "$APP/Contents/MacOS/PinTop"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Stable self-signed identity keeps Screen Recording grants valid across
# rebuilds. Without it, fall back to ad-hoc so the project builds out of the box.
if security find-certificate -c "$CERT_CN" "$KC" >/dev/null 2>&1; then
  security unlock-keychain -p "pintop-local" "$KC" 2>/dev/null || true
  codesign --force --sign "$CERT_CN" --keychain "$KC" "$APP"
else
  echo "Совет: запустите ./setup-signing.sh один раз — тогда разрешение Screen Recording не слетает при пересборках."
  codesign --force --sign - "$APP"
fi

echo "Собрано: $APP"
codesign -dvvv "$APP" 2>&1 | grep -E "Authority|CDHash" | head -3
echo "Запуск: open \"$APP\""
