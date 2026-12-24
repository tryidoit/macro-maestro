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

## New in 1.3

Security and data-loss fixes, typed key codes, leader-key shortcuts, undo/redo and backups, import review, encrypted clipboard history.

## AI control

Let Claude, Cursor, Windsurf, VS Code (Copilot), Gemini CLI or Codex CLI create and run macros for you.

**Easiest:** Settings > AI Assistants > turn on *Let AI apps control Macro Maestro*, then press **Connect**. It adds Macro Maestro to the config of every supported AI app found on your Mac (a `.macromaestro-backup` copy is saved next to each file it edits). Restart the AI app afterwards. If Connect fails, the same tab shows manual steps.

**Manual config** (MCP stdio server):

```json
{
  ¤mcpServers¤: {
    ¤macro-maestro¤: {
      ¤command¤: ¤/Applications/Macro Maestro.app/Contents/MacOS/MacroMaestro¤,
      ¤args¤: [¤--mcp¤]
    }
  }
}
```

**Command line** (for AIs that can run commands):

```
¤/Applications/Macro Maestro.app/Contents/MacOS/MacroMaestro¤ --call mm_guide '{}'
¤/Applications/Macro Maestro.app/Contents/MacOS/MacroMaestro¤ --call mm_state '{}'
```

The *Copy prompt* button in the same tab gives an AI with terminal or computer access everything it needs.

**Tools** (compact JSON, built to save tokens):

| Tool | Purpose |
|------|---------|
| `mm_guide` | Documentation of every trigger, condition, action and token |
| `mm_state` | Read overview, one macro, variables, log, clipboard history, status |
| `mm_save` | Create or update macros (partial updates supported) |
| `mm_do` | Run, enable/disable, delete, duplicate, move, pause, variables, groups, or `act` to run actions without saving |

**Security:** every client needs its own token (Connect writes it for you), and the on/off switch is kept in the Keychain. The app listens on a Unix socket (`~/Library/Application Support/MacroMaestro/mm.sock`, mode 0600) and only accepts connections from your own user. AI control is off until you enable it.

**ChatGPT and Gemini web apps** only accept internet-hosted connectors, so they cannot reach a local app. Use the Copy prompt option with a tool that can run commands, or Codex CLI / Gemini CLI.

## 1.4

Settings now has switches to show or hide the menu bar icon and the Dock icon (open the app again to get the window back), plus a Back Up Now button for your macros.
