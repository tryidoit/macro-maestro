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
<key>CFBundleShortVersionString</key><string>1.4</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSAppleEventsUsageDescription</key><string>Macro Maestro runs AppleScript actions and controls other apps.</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
</dict></plist>
PLIST

# Sign with a stable certificate so permissions survive rebuilds and only this developer can match them.
IDENTITY="${MM_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development|Macro Maestro/{print $2; exit}')}"
if [ -z "$IDENTITY" ]; then echo "WARNING: no signing certificate; ad-hoc signing, permissions must be re-granted after each build"; IDENTITY=-; fi
codesign --force --options runtime --entitlements entitlements.plist -s "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# Quit normally so it saves. --mcp servers are left alone.
main_pid() { ps -axo pid=,args= | awk '/Macro Maestro\.app\/Contents\/MacOS\/MacroMaestro$/{print $1}'; }
if [ -n "$(main_pid)" ]; then
  osascript -e 'tell application id "com.tryidoit.macromaestro" to quit' || kill -TERM $(main_pid)
  for _ in $(seq 40); do [ -z "$(main_pid)" ] && break; sleep 0.25; done
  [ -z "$(main_pid)" ] || { echo "Macro Maestro did not quit; not installing"; exit 1; }
fi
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
