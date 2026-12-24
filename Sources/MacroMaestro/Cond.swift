import Foundation
import AppKit
import IOKit.ps

@MainActor
enum Cond {
    static func all(_ cs: [Condition], any: Bool, _ c: Ctx?) async -> Bool {
        if cs.isEmpty { return true }
        for k in cs {
            let r = await one(k, c)
            if any && r { return true }
            if !any && !r { return false }
        }
        return !any
    }
    static func allSync(_ cs: [Condition], any: Bool, _ c: Ctx?) -> Bool {
        if cs.isEmpty { return true }
        for k in cs {
            let r = sync(k, c)
            if any && r { return true }
            if !any && !r { return false }
        }
        return !any
    }
    static func one(_ k: Condition, _ c: Ctx?) async -> Bool {
        // sync() already applies Not; only the script branch needs it here.
        guard k.type == "script" else { return sync(k, c) }
        let r = await script(k, c)
        return k.negate ? !r : r
    }

    static func compare(_ a: String, _ op: String, _ b: String) -> Bool {
        switch op {
        case "is":
            if let x = Double(a.trimmingCharacters(in: .whitespaces)), let y = Double(b.trimmingCharacters(in: .whitespaces)) { return x == y }
            return a.caseInsensitiveCompare(b) == .orderedSame
        case "contains": return a.range(of: b, options: .caseInsensitive) != nil
        case "starts with": return a.lowercased().hasPrefix(b.lowercased())
        case "ends with": return a.lowercased().hasSuffix(b.lowercased())
        case "matches regex": return a.range(of: b, options: .regularExpression) != nil
        case "is greater than": if let x = Double(a.trimmingCharacters(in: .whitespacesAndNewlines)), let y = Double(b.trimmingCharacters(in: .whitespacesAndNewlines)) { return x > y }; return false
        case "is less than": if let x = Double(a.trimmingCharacters(in: .whitespacesAndNewlines)), let y = Double(b.trimmingCharacters(in: .whitespacesAndNewlines)) { return x < y }; return false
        case "is empty": return a.isEmpty
        default: return false
        }
    }

    static func mins(_ s: String) -> Int? {
        let p = s.split(separator: ":")
        guard p.count == 2, let h = Int(p[0].trimmingCharacters(in: .whitespaces)), let m = Int(p[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        return h * 60 + m
    }
    static func dayOK(_ days: String, _ weekday: Int) -> Bool {
        switch days {
        case "Weekdays": return (2...6).contains(weekday)
        case "Weekends": return weekday == 1 || weekday == 7
        case "Sun": return weekday == 1
        case "Mon": return weekday == 2
        case "Tue": return weekday == 3
        case "Wed": return weekday == 4
        case "Thu": return weekday == 5
        case "Fri": return weekday == 6
        case "Sat": return weekday == 7
        default: return true
        }
    }

    static func sync(_ k: Condition, _ c: Ctx?) -> Bool {
        let p = k.p
        func x(_ key: String) -> String { Tok.expand(p[key] ?? "", c) }
        let r: Bool
        switch k.type {
        case "app":
            let n = x("app").trimmingCharacters(in: .whitespaces)
            if (p["state"] ?? "Is Frontmost") == "Is Running" { r = Sys.running(n) != nil }
            else if let f = Sys.frontApp {
                r = Sys.matches(f, n)
            } else { r = false }
        case "variable": r = compare(Store.shared.getVar(x("name"), c), p["op"] ?? "is", x("value"))
        case "text": r = compare(x("text"), p["op"] ?? "is", x("value"))
        case "windowTitle": r = compare(Sys.windowTitle(), p["op"] ?? "contains", x("value"))
        case "clipboard": r = compare(Sys.clip, p["op"] ?? "contains", x("value"))
        case "file":
            var isDir: ObjCBool = false
            let ex = FileManager.default.fileExists(atPath: Sys.expand(x("path")), isDirectory: &isDir)
            switch p["state"] ?? "Exists" {
            case "Is a Folder": r = ex && isDir.boolValue
            case "Is a File": r = ex && !isDir.boolValue
            default: r = ex
            }
        case "time":
            let now = Date(); let cal = Calendar.current
            let cur = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
            let f = mins(p["from"] ?? "") ?? 0, t = mins(p["to"] ?? "") ?? 1439
            let inRange = f <= t ? (cur >= f && cur <= t) : (cur >= f || cur <= t)
            r = inRange && dayOK(p["days"] ?? "Every Day", cal.component(.weekday, from: now))
        case "modifier":
            let f = Int(CGEventSource.flagsState(.combinedSessionState).rawValue)
            func chk(_ key: String, _ bit: Int) -> Bool { p[key] != "1" || f & bit != 0 }
            r = chk("cmd", Keys.cmd) && chk("opt", Keys.opt) && chk("ctrl", Keys.ctrl) && chk("shift", Keys.shift)
        case "displays":
            let n = NSScreen.screens.count, v = Int(x("n")) ?? 1
            switch p["op"] ?? "=" { case "≥": r = n >= v; case "≤": r = n <= v; default: r = n == v }
        case "network": r = (p["state"] ?? "Online") == "Online" ? Sys.online : !Sys.online
        case "power":
            let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
            let t = IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String
            r = (p["state"] ?? "AC Power") == "AC Power" ? t == "AC Power" : t == "Battery Power"
        case "appearance":
            let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
            r = (p["mode"] ?? "Dark") == "Dark" ? dark : !dark
        default: r = true
        }
        return k.negate ? !r : r
    }

    static func script(_ k: Condition, _ c: Ctx?) async -> Bool {
        let shell = (k.p["kind"] ?? "Shell") == "Shell"
        let (s, env) = Safe.expand(k.p["script"] ?? "", shell ? .shell : .applescript, c)
        let (o, _, code) = shell ? await Sys.run("/bin/zsh", ["-c", s], env: env) : await Sys.osa(s, env: env)
        let out = o.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = Tok.expand(k.p["value"] ?? "", c)
        switch k.p["op"] ?? "Succeeds" {
        case "Output Equals": return out == v
        case "Output Contains": return out.contains(v)
        default: return code == 0
        }
    }
}
