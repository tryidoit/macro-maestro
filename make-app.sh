#!/bin/bash
# Build Macro Maestro.app, install to /Applications, add to Dock.
set -e
cd ~/MacroMaestro
swift build -c release
APP="$HOME/MacroMaestro/Macro Maestro.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MacroMaestro "$APP/Contents/MacOS/MacroMaestro"

rm -rf /tmp/mm.iconset; mkdir -p /tmp/mm.iconset
swift icon.swift /tmp/mm.iconset
iconutil -c icns /tmp/mm.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.tryidoit.macromaestro</string>
<key>CFBundleName</key><string>Macro Maestro</string>
<key>CFBundleDisplayName</key><string>Macro Maestro</string>
<key>CFBundleExecutable</key><string>MacroMaestro</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSAppleEventsUsageDescription</key><string>Macro Maestro runs AppleScript actions and controls other apps.</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
</dict></plist>
PLIST

codesign --force --deep -s - -r='designated => identifier "com.tryidoit.macromaestro"' "$APP"

pkill -x MacroMaestro 2>/dev/null || true
rm -rf "/Applications/Macro Maestro.app/Contents" 2>/dev/null || true
mkdir -p "/Applications/Macro Maestro.app"
ditto "$APP" "/Applications/Macro Maestro.app"
rm -rf "$APP"

if ! defaults read com.apple.dock persistent-apps 2>/dev/null | grep -q "Macro Maestro"; then
  defaults write com.apple.dock persistent-apps -array-add '<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>/Applications/Macro Maestro.app</string><key>_CFURLStringType</key><integer>0</integer></dict></dict></dict>'
  killall Dock
fi
open "/Applications/Macro Maestro.app"
echo INSTALLED
