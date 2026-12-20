# Macro Maestro

A lightweight, native macOS macro app inspired by Keyboard Maestro. Build macros from triggers (hot keys, typed strings, timers, app/system events and more), conditions and actions (typing, clicking, windows, clipboard, scripts, notifications, loops, variables and more). Written in Swift/AppKit/SwiftUI, no dependencies.

## Install

1. Download the latest `Macro-Maestro-x.y.dmg` from the [Releases](../../releases) page.
2. Open it and drag **Macro Maestro** into **Applications**.
3. The app is not notarized by Apple, so macOS will block the first launch. Either:
   - open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**, or
   - run `xattr -cr '/Applications/Macro Maestro.app'` in Terminal and open it again.
4. Click **Request Access** in the app and allow **Accessibility** and **Input Monitoring** (needed for typing, clicking, windows and typed-string triggers).

Requires macOS 14 or newer. The DMG is a universal build (Apple silicon and Intel).

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```
./make-app.sh     # build, install to /Applications, add to the Dock
./build-dmg.sh    # universal build, creates dist/Macro-Maestro-<version>.dmg
```

Your macros are stored in `~/Library/Application Support/MacroMaestro`.
