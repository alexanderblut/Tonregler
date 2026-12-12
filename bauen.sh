#!/bin/bash
# Baut Tonregler.app und legt sie in ~/Applications ab.
set -e
cd "$(dirname "$0")"
APP="build/Tonregler.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset

swiftc -O -swift-version 5 -target arm64-apple-macosx14.4 Sources/*.swift -o "$APP/Contents/MacOS/Tonregler"

swift symbol.swift build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/Tonregler.icns"

cp Info.plist "$APP/Contents/Info.plist"
# Mit eigenem Zertifikat behält macOS die Erlaubnis über Umbauten hinweg (signatur-einrichten.sh).
SIGNATUR="-"
if security find-identity -p codesigning | grep -q "Tonregler Signatur"; then SIGNATUR="Tonregler Signatur"; fi
codesign --force --sign "$SIGNATUR" --identifier de.alexander.tonregler "$APP"

mkdir -p ~/Applications
rm -rf ~/Applications/Tonregler.app
cp -R "$APP" ~/Applications/
echo "Fertig: ~/Applications/Tonregler.app"
