#!/bin/bash
# Builds a universal (Apple silicon + Intel) Macro Maestro.dmg in ./dist. Does not install anything.
set -e
cd "$(dirname "$0")"
swift build -c release --triple arm64-apple-macosx14.0
swift build -c release --triple x86_64-apple-macosx14.0
mkdir -p .build/universal
lipo -create .build/arm64-apple-macosx/release/MacroMaestro .build/x86_64-apple-macosx/release/MacroMaestro -output .build/universal/MacroMaestro
BIN=.build/universal/MacroMaestro
OUT=dist
APP="$OUT/Macro Maestro.app"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacroMaestro"
rm -rf /tmp/mm.iconset; mkdir -p /tmp/mm.iconset
swift icon.swift /tmp/mm.iconset
iconutil -c icns /tmp/mm.iconset -o "$APP/Contents/Resources/AppIcon.icns"
sed -n "/<<'PLIST'/,/^PLIST\$/p" make-app.sh | sed '1d;$d' > "$APP/Contents/Info.plist"
codesign --force --deep -s - -r='designated => identifier "com.tryidoit.macromaestro"' "$APP"
VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Macro Maestro" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Macro-Maestro-$VER.dmg"
rm -rf "$STAGE" /tmp/mm.iconset
echo "DMG: $OUT/Macro-Maestro-$VER.dmg"
