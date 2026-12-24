import Foundation
import AppKit

// MARK: - Keyboard Maestro import
private func kStr(_ d: [String: Any], _ k: String) -> String {
    if let s = d[k] as? String { return s }
    if let n = d[k] as? NSNumber { return n.stringValue }
    return ""
}
private func kInt(_ d: [String: Any], _ k: String) -> Int? {
    if let n = d[k] as? NSNumber { return n.intValue }
    if let s = d[k] as? String { return Int(s) }
    return nil
}
private func kBool(_ v: Any?, _ def: Bool) -> Bool { (v as? NSNumber)?.boolValue ?? def }
private func kMods(_ c: Int) -> Int {
    (c & 256 != 0 ? Keys.cmd : 0) | (c & 512 != 0 ? Keys.shift : 0) | (c & 2048 != 0 ? Keys.opt : 0) | (c & 4096 != 0 ? Keys.ctrl : 0)
}
private func kDicts(_ v: Any?) -> [[String: Any]] { (v as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }

final class KMImporter {
    var uidName: [String: String] = [:]
    var unsupported: [String: Int] = [:]
    var macroCount = 0
    var filtersSkipped = 0
    private var notes: [String] = []

    private func skip(_ s: String) { unsupported[s, default: 0] += 1; notes.append(s) }

    private func appName(_ d: [String: Any]) -> String {
        if let a = d["Application"] as? [String: Any] { return kStr(a, "Name") }
        if let a = kDicts(d["Application"]).first { return kStr(a, "Name") }
        if let a = kDicts(d["Applications"]).first { return kStr(a, "Name") }
        return kStr(d, "Application")
    }

    private func A(_ type: String, _ p: [String: String] = [:]) -> Action {
        var x = Catalog.newAction(type)
        for (k, v) in p { x.p[k] = v }
        return x
    }

    // conditions; returns nil if any condition cannot be converted
    private func conds(_ list: [[String: Any]]) -> [Condition]? {
        var out: [Condition] = []
        for c in list {
            let t = kStr(c, "ConditionType")
            switch t {
            case "Variable":
                let kind = kStr(c, "VariableConditionType")
                var cond = Catalog.newCond("variable")
                cond.p["name"] = kStr(c, "Variable")
                cond.p["value"] = kStr(c, "VariableValue")
                switch kind {
                case "Is": cond.p["op"] = "is"
                case "IsNot": cond.p["op"] = "is"; cond.negate = true
                case "Contains": cond.p["op"] = "contains"
                case "DoesNotContain": cond.p["op"] = "contains"; cond.negate = true
                case "IsEmpty", "Empty": cond.p["op"] = "is empty"
                case "IsNotEmpty", "NotEmpty": cond.p["op"] = "is empty"; cond.negate = true
                default: skip("condition Variable/" + kind); return nil
                }
                out.append(cond)
            case "Application":
                let kind = kStr(c, "ApplicationConditionType")
                var cond = Catalog.newCond("app")
                cond.p["app"] = appName(c)
                cond.p["state"] = kind.contains("Running") ? "Is Running" : "Is Frontmost"
                cond.negate = kind.contains("Not")
                out.append(cond)
            default:
                skip("condition " + (t.isEmpty ? "(unknown)" : t)); return nil
            }
        }
        return out
    }

    private func acts(_ v: Any?) -> [Action] { kDicts(v).map(act) }

    private func act(_ d: [String: Any]) -> Action {
        let t = kStr(d, "MacroActionType")
        var a: Action
        switch t {
        case "InsertText":
            let text = kStr(d, "Text")
            switch kStr(d, "Action") {
            case "ByPasting": a = A("pasteText", ["text": text])
            case "DisplayWindow": a = A("displayText", ["text": text, "mode": "Alert"])
            default: a = A("typeText", ["text": text])
            }
        case "SetVariableToText": a = A("setVar", ["name": kStr(d, "Variable"), "text": kStr(d, "Text")])
        case "SetVariableToCalculation": a = A("calcVar", ["name": kStr(d, "Variable"), "expr": kStr(d, "Text")])
        case "Pause": a = A("pause", ["secs": kStr(d, "Time").isEmpty ? "1" : kStr(d, "Time")])
        case "Comment": a = A("comment", ["text": [kStr(d, "Title"), kStr(d, "Text")].filter { !$0.isEmpty }.joined(separator: "\n")])
        case "ActivateApplication": a = A("activateApp", ["app": appName(d)])
        case "QuitSpecificApplication", "QuitApplication": a = A("quitApp", ["app": appName(d)])
        case "Notification": a = A("notify", ["title": kStr(d, "Title"), "text": kStr(d, "Text")])
        case "OpenURL": a = A("openURL", ["url": kStr(d, "URL")])
        case "SwitchToLastApplication": a = A("prevApp")
        case "MouseMoveAndClick":
            if kStr(d, "MouseDrag") != "None" && !kStr(d, "MouseDrag").isEmpty {
                skip("MouseMoveAndClick (drag)"); a = A("comment", ["text": "Keyboard Maestro mouse drag not supported"])
            } else {
                let rel = ["Mouse": "Current Position", "Window": "Window"][kStr(d, "Relative")] ?? "Screen"
                let x = kStr(d, "HorizontalPositionExpression"), y = kStr(d, "VerticalPositionExpression")
                if kStr(d, "Action").contains("Click") {
                    let btn = [0: "Left", 1: "Right", 2: "Middle"][kInt(d, "Button") ?? 0] ?? "Left"
                    a = A("mouseClick", ["x": x, "y": y, "rel": rel, "button": btn, "clicks": String(kInt(d, "ClickCount") ?? 1)])
                } else { a = A("mouseMove", ["x": x, "y": y, "rel": rel]) }
            }
        case "Cancel": a = A("cancel")
        case "CancelAllMacros": a = A("cancelAll")
        case "Beep": a = A("beep")
        case "SimulateKeystroke", "TypeAKeystroke", "Keystroke":
            if let code = kInt(d, "KeyCode"), code != 32767 {
                a = A("keystroke", ["key": Keys.make(kMods(kInt(d, "Modifiers") ?? 0), code), "count": "1"])
            } else { skip(t + " (no key)"); a = A("comment", ["text": "Keyboard Maestro keystroke had no key"]) }
        case "ExecuteShellScript":
            var p: [String: String] = ["script": kStr(d, "Text")]
            let path = kStr(d, "Path")
            p["interp"] = ["/bin/zsh", "/bin/bash", "/usr/bin/python3", "/bin/sh"].contains(path) ? path : "/bin/bash"
            switch kStr(d, "DisplayKind") {
            case "Window", "Briefly": p["out"] = "Display"
            case "Clipboard": p["out"] = "Clipboard"
            case "Variable": p["out"] = "Variable"; p["var"] = kStr(d, "Variable")
            case "Typing": p["out"] = "Type"
            case "Pasting": p["out"] = "Paste"
            default: p["out"] = "Discard"
            }
            a = A("shell", p)
        case "ExecuteAppleScript": a = A("applescript", ["script": kStr(d, "Text")])
        case "ExecuteJavaScriptForAutomation": a = A("jxa", ["script": kStr(d, "Text")])
        case "Group":
            let n = kStr(d, "Title").isEmpty ? kStr(d, "Name") : kStr(d, "Title")
            a = A("group", ["name": n]); a.kids = acts(d["Actions"])
        case "ExecuteMacro":
            if let n = uidName[kStr(d, "MacroUID")] { a = A("runMacro", ["name": n]) }
            else { skip("ExecuteMacro (target not found)"); a = A("comment", ["text": "Keyboard Maestro: Execute Macro target not found"]) }
        case "While":
            a = A("whileLoop"); a.kids = acts(d["Actions"])
            a.anyCond = kStr(d, "ConditionListMatch") == "Any"
            if let c = conds(kDicts(d["ConditionList"])) { a.conds = c } else { a.enabled = false }
        case "If":
            a = A("ifThen")
            a.kids = acts(d["ThenActions"]); a.elseKids = acts(d["ElseActions"])
            a.anyCond = kStr(d, "ConditionListMatch") == "Any"
            if let c = conds(kDicts(d["ConditionList"])) { a.conds = c } else { a.enabled = false }
        default:
            skip(t.isEmpty ? "(unknown action)" : t)
            a = A("comment", ["text": "Keyboard Maestro action not supported: " + t])
        }
        if kBool(d["IsDisabled"], false) { a.enabled = false }
        return a
    }

    private func trig(_ d: [String: Any]) -> Trigger? {
        let t = kStr(d, "MacroTriggerType")
        switch t {
        case "HotKey":
            guard let code = kInt(d, "KeyCode"), code != 32767 else { skip("HotKey (no key)"); return nil }
            var tr = Catalog.newTrigger("hotkey")
            tr.p["key"] = Keys.make(kMods(kInt(d, "Modifiers") ?? 0), code)
            tr.p["event"] = kStr(d, "FireType") == "Released" ? "Released" : "Pressed"
            return tr
        case "TypedString":
            let s = kStr(d, "TypedString")
            guard !s.isEmpty else { skip("TypedString (empty)"); return nil }
            var tr = Catalog.newTrigger("typed")
            tr.p["text"] = s
            return tr
        case "StatusMenu": return Catalog.newTrigger("statusMenu")
        default:
            skip("trigger " + (t.isEmpty ? "(unknown)" : t)); return nil
        }
    }

    private func macro(_ d: [String: Any], status: Bool, palette: Bool) -> Macro {
        notes = []
        let n = kStr(d, "Name")
        var m = Macro(name: n.isEmpty ? "Imported Macro" : n)
        m.enabled = kBool(d["Enabled"], true)
        m.triggers = kDicts(d["Triggers"]).compactMap(trig)
        if n.isEmpty, let k = m.triggers.first?.p["key"] { m.name = "Macro for " + Keys.display(k) }
        if status { m.triggers.append(Catalog.newTrigger("statusMenu")) }
        if palette { m.triggers.append(Catalog.newTrigger("palette")) }
        m.actions = acts(d["Actions"])
        if !notes.isEmpty { m.notes = "Imported from Keyboard Maestro. Not converted: " + Set(notes).sorted().joined(separator: ", ") }
        macroCount += 1
        return m
    }

    func convert(_ root: Any) -> [MacroGroup] {
        var raw: [[String: Any]] = []
        if let d = root as? [String: Any] { raw = kDicts(d["MacroGroups"]) } else { raw = kDicts(root) }
        for g in raw { for m in kDicts(g["Macros"]) { if let u = m["UID"] as? String, let n = m["Name"] as? String { uidName[u] = n } } }
        var out: [MacroGroup] = []
        for g in raw {
            guard g["SearchStrings"] == nil, g["Macros"] != nil else { continue }   // skip smart groups
            var grp = MacroGroup(name: kStr(g, "Name").isEmpty ? "Imported" : kStr(g, "Name"))
            grp.enabled = kBool(g["Enabled"], true)
            let tgd = (g["Targeting"] as? [String: Any]) ?? g
            let tg = kStr(tgd, "Targeting").isEmpty ? kStr(tgd, "TargetingType") : kStr(tgd, "Targeting")
            if tg.contains("Exclu") { grp.mode = "except" } else if tg.contains("Inclu") { grp.mode = "only" }
            if grp.mode != "always" {
                grp.apps = kDicts(tgd["TargetingApps"]).map { kStr($0, "Name") }.filter { !$0.isEmpty }
                if grp.apps.isEmpty { grp.mode = "always" }
            }
            let st = kBool(g["AddToStatusMenu"], false), pal = kBool(g["AddToMacroPalette"], false)
            let all = kDicts(g["Macros"])
            let keep = all.filter { m in
                let ts = kDicts(m["Triggers"])
                return ts.isEmpty || !ts.allSatisfy { kStr($0, "MacroTriggerType") == "ClipboardFilter" }
            }
            filtersSkipped += all.count - keep.count
            grp.macros = keep.map { macro($0, status: st, palette: pal) }
            if !grp.macros.isEmpty { out.append(grp) }
        }
        return out
    }
}

extension Store {
    func importKM() {
        let def = NSHomeDirectory() + "/Library/Application Support/Keyboard Maestro/Keyboard Maestro Macros.plist"
        var url: URL?
        if FileManager.default.fileExists(atPath: def) {
            let a = NSAlert()
            a.messageText = "Import from Keyboard Maestro"
            a.informativeText = "Import the macros from your installed Keyboard Maestro, or choose an exported .kmmacros file."
            a.addButton(withTitle: "Use My Keyboard Maestro")
            a.addButton(withTitle: "Choose File…")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: url = URL(fileURLWithPath: def)
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        if url == nil {
            let p = NSOpenPanel()
            p.message = "Choose a .kmmacros file or Keyboard Maestro Macros.plist"
            guard p.runModal() == .OK, let u = p.url else { return }
            url = u
        }
        guard let u = url, let data = try? Data(contentsOf: u),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            Sys.alert("Import failed", "That file could not be read as a Keyboard Maestro macros file.")
            return
        }
        let imp = KMImporter()
        let gs = imp.convert(root)
        if gs.isEmpty { Sys.alert("Nothing to import", "No Keyboard Maestro macros were found in that file."); return }
        guard let reviewed = review(gs) else { return }
        groups.append(contentsOf: reviewed)
        if let first = gs.first?.macros.first { UIState.shared.pane = .macros; UIState.shared.sel = first.id }
        var msg = "Imported \(imp.macroCount) macros in \(gs.count) groups."
        if imp.filtersSkipped > 0 { msg += " (\(imp.filtersSkipped) built-in clipboard filters skipped.)" }
        if !imp.unsupported.isEmpty {
            let top = imp.unsupported.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
            msg += "\n\nNot converted (kept as comments, see each macro's notes): " + top
        }
        msg += "\n\nIf Keyboard Maestro is still running, quit it or disable duplicates so hot keys don't fire twice."
        Sys.alert("Import complete", msg)
    }
}

extension KMImporter {
    static func selfTest(_ path: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { print("unreadable"); return }
        let imp = KMImporter()
        let gs = imp.convert(root)
        print("groups \(gs.count) macros \(imp.macroCount) unsupported \(imp.unsupported)")
        for g in gs {
            print("G", g.name, g.mode, g.apps)
            for m in g.macros { print("  M", m.name, m.enabled, m.triggers.map { $0.type + ":" + ($0.p["key"].map(Keys.display) ?? ($0.p["text"] ?? "")) }, m.actions.map { $0.type }) }
        }
    }
}
