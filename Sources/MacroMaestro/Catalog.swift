import Foundation
import SwiftUI

enum FK { case text, multi, bool, choice([String]), number, app, file, folder, key }

struct F {
    let k: String, label: String, kind: FK, def: String
    init(_ k: String, _ label: String, _ kind: FK = .text, _ def: String = "") {
        self.k = k; self.label = label; self.kind = kind
        if def.isEmpty, case .choice(let c) = kind { self.def = c.first ?? "" } else { self.def = def }
    }
}

struct Spec: Identifiable {
    var id: String { type }
    let type: String, title: String, cat: String, icon: String
    let fields: [F]
    let block: Bool, hasElse: Bool, cond: Bool
    init(_ type: String, _ title: String, _ cat: String, _ icon: String, _ fields: [F] = [], block: Bool = false, els: Bool = false, cond: Bool = false) {
        self.type = type; self.title = title; self.cat = cat; self.icon = icon
        self.fields = fields; self.block = block; self.hasElse = els; self.cond = cond
    }
}

enum Catalog {
    static let cats = ["Text", "Clipboard", "Keyboard & Mouse", "Applications", "Windows", "Files", "System", "Scripting & Web", "Control Flow", "Macro Maestro"]
    static func color(_ c: String) -> Color {
        switch c {
        case "Text": return .blue
        case "Clipboard": return .orange
        case "Keyboard & Mouse": return .purple
        case "Applications": return .green
        case "Windows": return .teal
        case "Files": return .brown
        case "System": return .gray
        case "Scripting & Web": return .pink
        case "Control Flow": return .indigo
        default: return .accentColor
        }
    }

    static let xforms = ["Uppercase", "Lowercase", "Capitalize Words", "Trim Whitespace", "Reverse", "Sort Lines", "Unique Lines", "Reverse Lines", "URL Encode", "URL Decode", "Base64 Encode", "Base64 Decode", "Length", "Remove Line Breaks", "Number Lines"]
    static let outs = ["Discard", "Variable", "Clipboard", "Display", "Notification", "Type", "Paste"]
    static let outF: [F] = [F("out", "Output", .choice(outs)), F("var", "Variable")]
    static let rel = ["Screen", "Window", "Current Position"]
    static let ops = ["is", "contains", "starts with", "ends with", "matches regex", "is greater than", "is less than", "is empty"]
    static let days = ["Every Day", "Weekdays", "Weekends", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let areas = ["Left Half", "Right Half", "Top Half", "Bottom Half", "Top Left", "Top Right", "Bottom Left", "Bottom Right", "Left Third", "Center Third", "Right Third", "Left Two Thirds", "Right Two Thirds", "Maximize", "Center", "Custom"]
    static let engines = ["Google", "DuckDuckGo", "Bing", "Wikipedia", "YouTube", "Apple Maps", "GitHub"]

    static let textA: [Spec] = [
        Spec("typeText", "Insert Text by Typing", "Text", "text.cursor", [F("text", "Text", .multi), F("delay", "Delay per character (ms)", .number, "0"), F("codes", "Interpret key codes", .bool, "0")]),
        Spec("pasteText", "Insert Text by Pasting", "Text", "doc.on.clipboard", [F("text", "Text", .multi)]),
        Spec("setVar", "Set Variable to Text", "Text", "equal.square", [F("name", "Variable"), F("text", "Text", .multi)]),
        Spec("calcVar", "Set Variable to Calculation", "Text", "plus.forwardslash.minus", [F("name", "Variable"), F("expr", "Expression")]),
        Spec("appendVar", "Append Text to Variable", "Text", "text.append", [F("name", "Variable"), F("text", "Text", .multi)]),
        Spec("prependVar", "Prepend Text to Variable", "Text", "text.insert", [F("name", "Variable"), F("text", "Text", .multi)]),
        Spec("dateVar", "Set Variable to Date/Time", "Text", "calendar", [F("name", "Variable"), F("fmt", "Format", .text, "yyyy-MM-dd HH:mm:ss")]),
        Spec("replaceVar", "Search and Replace in Variable", "Text", "magnifyingglass", [F("name", "Variable"), F("find", "Search For"), F("repl", "Replace With"), F("regex", "Regular Expression", .bool, "0"), F("nocase", "Ignore Case", .bool, "0")]),
        Spec("regexVar", "Extract with Regular Expression", "Text", "curlybraces", [F("name", "From Variable"), F("pattern", "Pattern"), F("group", "Group", .number, "0"), F("into", "Into Variable")]),
        Spec("transformVar", "Transform Variable", "Text", "textformat.abc", [F("name", "Variable"), F("op", "Operation", .choice(xforms))]),
        Spec("jsonGet", "Get JSON Value", "Text", "curlybraces.square", [F("name", "From Variable"), F("path", "Path (a.b.0.c)"), F("into", "Into Variable")]),
        Spec("jsonSet", "Set JSON Value", "Text", "curlybraces.square.fill", [F("name", "Variable"), F("path", "Path (a.b.0.c)"), F("value", "Value")]),
        Spec("incVar", "Increment Variable", "Text", "plus.circle", [F("name", "Variable"), F("by", "Amount", .number, "1")]),
        Spec("deleteVar", "Delete Variable", "Text", "trash", [F("name", "Variable")]),
    ]
    static let clipA: [Spec] = [
        Spec("copy", "Copy", "Clipboard", "doc.on.doc"),
        Spec("cut", "Cut", "Clipboard", "scissors"),
        Spec("paste", "Paste", "Clipboard", "doc.on.clipboard.fill"),
        Spec("setClip", "Set Clipboard to Text", "Clipboard", "doc.text", [F("text", "Text", .multi)]),
        Spec("plainClip", "Convert Clipboard to Plain Text", "Clipboard", "textformat"),
        Spec("clipToVar", "Set Variable to Clipboard", "Clipboard", "arrow.down.doc", [F("name", "Variable")]),
        Spec("clearClip", "Clear Clipboard", "Clipboard", "xmark.bin"),
        Spec("clipHistory", "Show Clipboard History", "Clipboard", "clock.arrow.circlepath"),
        Spec("pasteHist", "Paste Past Clipboard", "Clipboard", "clock", [F("n", "How many back", .number, "1")]),
        Spec("saveClip", "Copy to Named Clipboard", "Clipboard", "tray.and.arrow.down", [F("name", "Name")]),
        Spec("pasteNamed", "Paste Named Clipboard", "Clipboard", "tray.and.arrow.up", [F("name", "Name")]),
    ]
    static let kmA: [Spec] = [
        Spec("keystroke", "Type a Keystroke", "Keyboard & Mouse", "keyboard", [F("key", "Keystroke", .key), F("count", "Repeat", .number, "1")]),
        Spec("mouseMove", "Move Mouse", "Keyboard & Mouse", "cursorarrow.motionlines", [F("x", "X", .number), F("y", "Y", .number), F("rel", "Relative To", .choice(rel))]),
        Spec("mouseClick", "Click at Position", "Keyboard & Mouse", "cursorarrow.click", [F("x", "X", .number), F("y", "Y", .number), F("rel", "Relative To", .choice(rel)), F("button", "Button", .choice(["Left", "Right", "Middle"])), F("clicks", "Clicks", .number, "1")]),
        Spec("mouseDrag", "Drag Mouse", "Keyboard & Mouse", "hand.draw", [F("x1", "From X", .number), F("y1", "From Y", .number), F("x2", "To X", .number), F("y2", "To Y", .number)]),
        Spec("scroll", "Scroll Wheel", "Keyboard & Mouse", "computermouse", [F("dx", "Horizontal", .number, "0"), F("dy", "Vertical", .number, "-3")]),
    ]
    static let appA: [Spec] = [
        Spec("activateApp", "Activate or Launch Application", "Applications", "app.badge", [F("app", "Application", .app)]),
        Spec("quitApp", "Quit Application", "Applications", "power", [F("app", "Application", .app)]),
        Spec("forceQuit", "Force Quit Application", "Applications", "exclamationmark.octagon", [F("app", "Application", .app)]),
        Spec("hideApp", "Hide Application", "Applications", "eye.slash", [F("app", "Application (blank = front)", .app)]),
        Spec("hideOthers", "Hide All Other Applications", "Applications", "rectangle.on.rectangle.slash"),
        Spec("prevApp", "Switch to Previous Application", "Applications", "arrow.uturn.backward"),
        Spec("openThing", "Open File, Folder or URL", "Applications", "arrow.up.forward.app", [F("path", "Path or URL"), F("app", "With Application", .app)]),
        Spec("openURL", "Open URL", "Applications", "safari", [F("url", "URL"), F("app", "Browser", .app)]),
        Spec("webSearch", "Search the Web", "Applications", "magnifyingglass.circle", [F("query", "Query"), F("engine", "Engine", .choice(engines))]),
        Spec("selectMenu", "Select a Menu Item", "Applications", "filemenu.and.selection", [F("app", "Application (blank = front)", .app), F("path", "Menu Path (File > Save)")]),
        Spec("pressButton", "Press a Button", "Applications", "button.programmable", [F("button", "Button Title"), F("app", "Application (blank = front)", .app)]),
        Spec("frontApp", "Set Variable to Front Application", "Applications", "macwindow.badge.plus", [F("name", "Variable"), F("kind", "Property", .choice(["Name", "Bundle ID", "Path", "Window Title"]))]),
        Spec("browser", "Get Front Browser URL or Title", "Applications", "network", [F("name", "Variable"), F("kind", "Property", .choice(["URL", "Title"]))]),
    ]
    static let winA: [Spec] = [
        Spec("windowMove", "Move and Resize Window", "Windows", "rectangle.split.2x1", [F("area", "Area", .choice(areas)), F("screen", "Display", .choice(["Current", "Main", "Next", "Previous"])), F("x", "Custom X", .number, "0"), F("y", "Custom Y", .number, "0"), F("w", "Custom Width", .number, "800"), F("h", "Custom Height", .number, "600")]),
        Spec("windowAction", "Manipulate Window", "Windows", "macwindow", [F("op", "Action", .choice(["Minimize", "Close", "Zoom", "Toggle Full Screen", "Raise"]))]),
    ]
    static let fileA: [Spec] = [
        Spec("readFile", "Read File into Variable", "Files", "doc.text.magnifyingglass", [F("path", "Path", .file), F("name", "Variable")]),
        Spec("writeFile", "Write Text to File", "Files", "square.and.pencil", [F("path", "Path", .file), F("text", "Text", .multi), F("append", "Append", .bool, "0")]),
        Spec("copyFile", "Copy File", "Files", "doc.on.doc", [F("src", "From", .file), F("dest", "To", .file)]),
        Spec("moveFile", "Move or Rename File", "Files", "arrow.right.doc.on.clipboard", [F("src", "From", .file), F("dest", "To", .file)]),
        Spec("trashFile", "Move to Trash", "Files", "trash", [F("path", "Path", .file)]),
        Spec("makeFolder", "Create Folder", "Files", "folder.badge.plus", [F("path", "Path", .folder)]),
        Spec("revealFile", "Reveal in Finder", "Files", "folder", [F("path", "Path", .file)]),
        Spec("finderSel", "Set Variable to Finder Selection", "Files", "cursorarrow.rays", [F("name", "Variable")]),
        Spec("chooseFile", "Prompt for File", "Files", "doc.badge.ellipsis", [F("name", "Variable"), F("folder", "Choose Folder", .bool, "0"), F("msg", "Message")]),
        Spec("download", "Download File", "Files", "arrow.down.circle", [F("url", "URL"), F("dest", "Save To", .file)]),
    ]
    static let sysA: [Spec] = [
        Spec("notify", "Display Notification", "System", "bell", [F("title", "Title"), F("text", "Text"), F("sound", "Play Sound", .bool, "0")]),
        Spec("displayText", "Display Text", "System", "text.bubble", [F("text", "Text", .multi), F("mode", "Style", .choice(["Large Type", "Alert", "Notification"]))]),
        Spec("prompt", "Prompt for User Input", "System", "questionmark.bubble", [F("title", "Title"), F("msg", "Message"), F("name", "Variable"), F("def", "Default")]),
        Spec("promptList", "Prompt With List", "System", "list.bullet.rectangle", [F("title", "Title"), F("items", "Items (one per line)", .multi), F("name", "Variable")]),
        Spec("numberMenu", "Number Key Menu", "System", "list.number", [F("title", "Title"), F("items", "Items (one per line, max 9)", .multi), F("modes", "Mode keys (. + * then a label)", .multi), F("name", "Variable")]),
        Spec("confirm", "Confirm (keypad Enter / 0)", "System", "checkmark.circle", [F("title", "Title"), F("msg", "Message"), F("dot", "Keypad . label (restores hidden windows)")]),
        Spec("unhideAll", "Unhide Saved Windows", "System", "eye", []),
        Spec("hideAll", "Hide All Windows (verified)", "System", "eye.slash", []),
        Spec("speak", "Speak Text", "System", "speaker.wave.2", [F("text", "Text", .multi), F("voice", "Voice (optional)")]),
        Spec("playSound", "Play Sound", "System", "music.note", [F("sound", "System sound name or file", .text, "Glass")]),
        Spec("beep", "Beep", "System", "bell.badge"),
        Spec("volume", "Set System Volume", "System", "speaker.wave.3", [F("op", "Action", .choice(["Set Level", "Mute", "Unmute", "Toggle Mute"])), F("level", "Level (0-100)", .number, "50")]),
        Spec("lockScreen", "Lock Screen", "System", "lock"),
        Spec("sleepDisplay", "Sleep Display", "System", "display"),
        Spec("sleepSystem", "Sleep Computer", "System", "moon.zzz"),
        Spec("screensaver", "Start Screen Saver", "System", "sparkles.tv"),
        Spec("power", "Restart, Shut Down or Log Out", "System", "power.circle", [F("op", "Action", .choice(["Restart", "Shut Down", "Log Out"]))]),
        Spec("darkMode", "Set Appearance", "System", "circle.lefthalf.filled", [F("mode", "Mode", .choice(["Toggle", "Dark", "Light"]))]),
        Spec("screenshot", "Capture Screen", "System", "camera.viewfinder", [F("mode", "Area", .choice(["Selection", "Window", "Full Screen"])), F("dest", "Save To", .choice(["Clipboard", "File"])), F("path", "File (blank = Desktop)", .file)]),
        Spec("ocr", "OCR Screen Selection", "System", "text.viewfinder", [F("name", "Variable")]),
        Spec("shortcut", "Run Shortcut", "System", "square.2.layers.3d", [F("name", "Shortcut Name"), F("input", "Input (optional)")]),
    ]
    static let scriptA: [Spec] = [
        Spec("shell", "Execute Shell Script", "Scripting & Web", "terminal", [F("script", "Script", .multi), F("interp", "Interpreter", .choice(["/bin/zsh", "/bin/bash", "/usr/bin/python3", "/bin/sh"]))] + outF),
        Spec("applescript", "Execute AppleScript", "Scripting & Web", "applescript", [F("script", "Script", .multi)] + outF),
        Spec("jxa", "Execute JavaScript for Automation", "Scripting & Web", "curlybraces.square", [F("script", "Script", .multi)] + outF),
        Spec("http", "HTTP Request", "Scripting & Web", "globe", [F("url", "URL"), F("method", "Method", .choice(["GET", "POST", "PUT", "PATCH", "DELETE"])), F("headers", "Headers (Key: Value)", .multi), F("body", "Body", .multi)] + outF),
    ]
    static let ctlA: [Spec] = [
        Spec("ifThen", "If Then Else", "Control Flow", "arrow.triangle.branch", block: true, els: true, cond: true),
        Spec("whileLoop", "While", "Control Flow", "repeat", block: true, cond: true),
        Spec("repeatN", "Repeat", "Control Flow", "repeat.1", [F("count", "Times", .number, "3")], block: true),
        Spec("forEach", "For Each", "Control Flow", "list.number", [F("coll", "Collection", .choice(["Lines of Text", "Split by Delimiter", "Files in Folder", "Numbers in Range", "Running Applications", "Clipboard History"])), F("src", "Source (text, folder or 1-10)", .multi), F("delim", "Delimiter", .text, ","), F("var", "Item Variable", .text, "Local__Item")], block: true),
        Spec("switchCase", "Switch / Case", "Control Flow", "arrow.triangle.swap", [F("value", "Value")], block: true),
        Spec("caseOf", "Case (inside Switch)", "Control Flow", "equal.circle", [F("match", "Matches (blank = default)"), F("regex", "Regular Expression", .bool, "0")], block: true),
        Spec("tryCatch", "Try / Catch", "Control Flow", "exclamationmark.shield", [F("errvar", "Error Variable", .text, "Local__Error")], block: true, els: true),
        Spec("group", "Group of Actions", "Control Flow", "square.stack", [F("name", "Name")], block: true),
        Spec("pause", "Pause", "Control Flow", "pause.circle", [F("secs", "Seconds", .number, "1")]),
        Spec("pauseUntil", "Pause Until", "Control Flow", "hourglass", [F("timeout", "Timeout (seconds)", .number, "30"), F("then", "On Timeout", .choice(["Continue", "Cancel Macro"]))], cond: true),
        Spec("cancel", "Cancel This Macro", "Control Flow", "stop.circle", [F("msg", "Message (optional)")]),
        Spec("cancelAll", "Cancel All Running Macros", "Control Flow", "stop.circle.fill"),
        Spec("breakLoop", "Break from Loop", "Control Flow", "arrow.uturn.right"),
        Spec("continueLoop", "Continue to Next Iteration", "Control Flow", "arrow.turn.down.right"),
        Spec("comment", "Comment", "Control Flow", "text.quote", [F("text", "Comment", .multi)]),
    ]
    static let mmA: [Spec] = [
        Spec("runMacro", "Execute Macro", "Macro Maestro", "play.rectangle", [F("name", "Macro Name")]),
        Spec("enableMacro", "Enable/Disable Macro or Group", "Macro Maestro", "switch.2", [F("name", "Macro or Group Name"), F("op", "Action", .choice(["Enable", "Disable", "Toggle"]))]),
        Spec("showPalette", "Show Macro Launcher", "Macro Maestro", "command.square", [F("group", "Group (blank = all)")]),
    ]
    static let actions: [Spec] = textA + clipA + kmA + appA + winA + fileA + sysA + scriptA + ctlA + mmA
    static let actionSpec: [String: Spec] = Dictionary(uniqueKeysWithValues: actions.map { ($0.type, $0) })

    static let conditions: [Spec] = [
        Spec("app", "Application", "", "app", [F("app", "Application", .app), F("state", "State", .choice(["Is Frontmost", "Is Running"]))]),
        Spec("variable", "Variable", "", "equal.square", [F("name", "Variable"), F("op", "Condition", .choice(ops)), F("value", "Value")]),
        Spec("text", "Text", "", "textformat", [F("text", "Text"), F("op", "Condition", .choice(ops)), F("value", "Value")]),
        Spec("clipboard", "Clipboard", "", "doc.on.clipboard", [F("op", "Condition", .choice(ops)), F("value", "Value")]),
        Spec("file", "File or Folder", "", "doc", [F("path", "Path", .file), F("state", "State", .choice(["Exists", "Is a Folder", "Is a File"]))]),
        Spec("time", "Time of Day", "", "clock", [F("from", "From", .text, "09:00"), F("to", "To", .text, "17:00"), F("days", "Days", .choice(days))]),
        Spec("script", "Script Result", "", "terminal", [F("kind", "Language", .choice(["Shell", "AppleScript"])), F("script", "Script", .multi), F("op", "Condition", .choice(["Succeeds", "Output Equals", "Output Contains"])), F("value", "Value")]),
        Spec("modifier", "Modifier Keys Held", "", "command", [F("cmd", "Command ⌘", .bool, "0"), F("opt", "Option ⌥", .bool, "0"), F("ctrl", "Control ⌃", .bool, "0"), F("shift", "Shift ⇧", .bool, "0")]),
        Spec("displays", "Display Count", "", "display.2", [F("op", "Condition", .choice(["=", "≥", "≤"])), F("n", "Count", .number, "2")]),
        Spec("network", "Network", "", "wifi", [F("state", "State", .choice(["Online", "Offline"]))]),
        Spec("power", "Power Source", "", "bolt.batteryblock", [F("state", "State", .choice(["AC Power", "Battery"]))]),
        Spec("windowTitle", "Front Window Title", "", "macwindow", [F("op", "Condition", .choice(ops)), F("value", "Value")]),
        Spec("appearance", "Appearance", "", "circle.lefthalf.filled", [F("mode", "Mode", .choice(["Dark", "Light"]))]),
    ]
    static let condSpec: [String: Spec] = Dictionary(uniqueKeysWithValues: conditions.map { ($0.type, $0) })

    static let sysEvents = ["Engine Launch", "Wake", "Sleep", "Screen Locked", "Screen Unlocked", "Display Layout Changed", "Volume Mounted", "Volume Unmounted", "Idle For"]
    static let triggers: [Spec] = [
        Spec("hotkey", "Hot Key", "", "keyboard", [F("key", "Key", .key), F("event", "Fires When", .choice(["Pressed", "Released"])), F("then", "Then key (optional)", .key)]),
        Spec("typed", "Typed String", "", "text.cursor", [F("text", "Text"), F("delete", "Delete Typed Text", .bool, "1"), F("nocase", "Ignore Case", .bool, "0")]),
        Spec("app", "Application", "", "app.badge", [F("event", "When App", .choice(["Launches", "Quits", "Activates", "Deactivates"])), F("app", "Application (blank = any)", .app)]),
        Spec("time", "Time of Day", "", "clock", [F("at", "At (HH:mm)", .text, "09:00"), F("days", "Days", .choice(days)), F("missed", "Run after wake if missed", .bool, "0")]),
        Spec("periodic", "Periodically", "", "timer", [F("every", "Every", .number, "60"), F("unit", "Unit", .choice(["Seconds", "Minutes", "Hours"]))]),
        Spec("system", "System Event", "", "macbook", [F("event", "Event", .choice(sysEvents)), F("idle", "Idle Seconds", .number, "300")]),
        Spec("clipboard", "Clipboard Changed", "", "doc.on.clipboard"),
        Spec("folder", "Folder Changes", "", "folder.badge.gearshape", [F("path", "Folder", .folder)]),
        Spec("statusMenu", "Status Menu", "", "menubar.rectangle"),
        Spec("palette", "Launcher Palette", "", "command.square"),
    ]
    static let trigSpec: [String: Spec] = Dictionary(uniqueKeysWithValues: triggers.map { ($0.type, $0) })

    static func params(_ s: Spec) -> [String: String] {
        var p: [String: String] = [:]
        for f in s.fields { p[f.k] = f.def }
        return p
    }
    static func newAction(_ t: String) -> Action { Action(type: t, p: actionSpec[t].map(params) ?? [:]) }
    static func newCond(_ t: String) -> Condition { Condition(type: t, p: condSpec[t].map(params) ?? [:]) }
    static func newTrigger(_ t: String) -> Trigger { Trigger(type: t, p: trigSpec[t].map(params) ?? [:]) }

    static func summary(_ p: [String: String], _ s: Spec) -> String {
        for f in s.fields {
            switch f.kind {
            case .choice, .bool: continue
            case .key: if let v = p[f.k], !v.isEmpty { return v.split(separator: " ").map { Keys.display(String($0)) }.joined(separator: " ") }
            default: if let v = p[f.k], !v.isEmpty { return String(v.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(70)) }
            }
        }
        for f in s.fields { if case .choice = f.kind, let v = p[f.k] { return v } }
        return ""
    }
}
