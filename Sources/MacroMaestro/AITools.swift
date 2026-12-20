import Foundation
import AppKit

struct MMErr: Error { let m: String; init(_ m: String) { self.m = m } }

enum KeyName {
    static let alias: [String: String] = ["return": "↩", "enter": "↩", "tab": "⇥", "esc": "⎋", "escape": "⎋", "delete": "⌫", "backspace": "⌫", "fwddelete": "⌦", "forwarddelete": "⌦", "left": "←", "right": "→", "up": "↑", "down": "↓", "pageup": "⇞", "pagedown": "⇟", "space": "Space"]
    static let words: [String: String] = ["↩": "return", "⇥": "tab", "⎋": "esc", "⌫": "delete", "⌦": "fwddelete", "←": "left", "→": "right", "↑": "up", "↓": "down", "⇞": "pageup", "⇟": "pagedown"]
    static func code(_ s: String) -> Int? {
        let t = (alias[s.lowercased()] ?? s).lowercased()
        for (c, n) in Keys.names where n.lowercased() == t { return c }
        return nil
    }
    /// "cmd+shift+k" (or raw "mods|code") -> internal key string
    static func parse(_ s: String) -> String? {
        if Keys.parse(s) != nil { return s }
        var mods = 0
        var key: String?
        for raw in s.components(separatedBy: "+") {
            let p = raw.trimmingCharacters(in: .whitespaces)
            if p.isEmpty { continue }
            switch p.lowercased() {
            case "cmd", "command", "⌘": mods |= Keys.cmd
            case "shift", "⇧": mods |= Keys.shift
            case "opt", "option", "alt", "⌥": mods |= Keys.opt
            case "ctrl", "control", "⌃": mods |= Keys.ctrl
            default: key = p
            }
        }
        guard let k = key, let c = code(k) else { return nil }
        return Keys.make(mods, c)
    }
    static func friendly(_ s: String) -> String {
        guard let mc = Keys.parse(s), let n = Keys.names[mc.1] else { return s }
        var p: [String] = []
        if mc.0 & Keys.ctrl != 0 { p.append("ctrl") }
        if mc.0 & Keys.opt != 0 { p.append("opt") }
        if mc.0 & Keys.shift != 0 { p.append("shift") }
        if mc.0 & Keys.cmd != 0 { p.append("cmd") }
        p.append(words[n] ?? n.lowercased())
        return p.joined(separator: "+")
    }
}

@MainActor
enum MMTools {
    // MARK: entry
    static func call(_ tool: String, _ a: [String: Any]) async -> (Bool, String) {
        guard UserDefaults.standard.bool(forKey: "aiEnabled") else {
            return (false, "AI control is switched off. In Macro Maestro open Settings > AI Assistants and turn on the switch Let AI apps control Macro Maestro.")
        }
        do {
            switch tool {
            case "mm_guide": return (true, guide(sv(a["topic"])))
            case "mm_state": return (true, try state(a))
            case "mm_save": return (true, saveMany(a))
            case "mm_do": return (true, try await doOp(a))
            default: return (false, "unknown tool \(tool)")
            }
        } catch let e as MMErr { return (false, e.m) }
        catch let e as ActionError { return (false, e.msg) }
        catch { return (false, "\(error)") }
    }

    // MARK: helpers
    static func sv(_ v: Any?) -> String {
        guard let v else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "1" : "0" }
            let d = n.doubleValue
            return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        }
        if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]), let s = String(data: d, encoding: .utf8) { return s }
        return ""
    }
    static func truthy(_ v: Any?) -> Bool { ["1", "true", "yes"].contains(sv(v).lowercased()) }
    static func sid(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }
    static func json(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }
    static func suggest(_ t: String, _ keys: [String]) -> String {
        let l = t.lowercased()
        let c = keys.filter { !l.isEmpty && ($0.lowercased().contains(l) || l.contains($0.lowercased())) }.sorted().prefix(6)
        return c.isEmpty ? "See mm_guide for valid types." : "Did you mean: \(c.joined(separator: ", "))?"
    }
    static func resolve(_ key: String) -> Macro? {
        let k = key.trimmingCharacters(in: .whitespaces)
        if k.isEmpty { return nil }
        let all = Store.shared.groups.flatMap { $0.macros }
        if let m = all.first(where: { $0.name.caseInsensitiveCompare(k) == .orderedSame }) { return m }
        if k.count >= 4, let m = all.first(where: { $0.id.uuidString.lowercased().hasPrefix(k.lowercased()) }) { return m }
        return nil
    }
    static func gidx(_ key: String, create: Bool = false) -> Int? {
        let st = Store.shared
        let k = key.trimmingCharacters(in: .whitespaces)
        if !k.isEmpty {
            if let i = st.groups.firstIndex(where: { $0.name.caseInsensitiveCompare(k) == .orderedSame }) { return i }
            if k.count >= 4, let i = st.groups.firstIndex(where: { $0.id.uuidString.lowercased().hasPrefix(k.lowercased()) }) { return i }
            if create { st.groups.append(MacroGroup(name: k)); return st.groups.count - 1 }
        }
        return nil
    }
    static func needMacro(_ a: [String: Any]) throws -> Macro {
        let k = sv(a["id"]).isEmpty ? sv(a["name"]) : sv(a["id"])
        guard let m = resolve(k) else { throw MMErr("macro not found: \(k)") }
        return m
    }
    static func logSince(_ last: UUID?) -> String {
        let l = Store.shared.log
        var slice = l[...]
        if let last, let i = l.lastIndex(where: { $0.id == last }) { slice = l[(i + 1)...] }
        let lines = slice.suffix(15).map { ($0.error ? "ERR " : "") + $0.macro + ": " + $0.text }
        return lines.isEmpty ? "" : "\nlog:\n" + lines.joined(separator: "\n")
    }

    // MARK: build model from JSON
    static func params(_ o: [String: Any], _ spec: Spec, _ reserved: Set<String>, _ w: inout [String]) -> [String: String] {
        var p = Catalog.params(spec)
        for (k, v) in o where !reserved.contains(k) {
            guard let f = spec.fields.first(where: { $0.k == k }) else {
                w.append("\(spec.type): unknown field \(k) (valid: \(spec.fields.map { $0.k }.joined(separator: ",")))")
                continue
            }
            let raw = sv(v)
            switch f.kind {
            case .key:
                if let pk = KeyName.parse(raw) { p[k] = pk } else { w.append("\(spec.type).\(k): cannot read key \(raw)"); p[k] = raw }
            case .choice(let c):
                if let m = c.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) { p[k] = m }
                else { w.append("\(spec.type).\(k): \(raw) not one of \(c.joined(separator: "|"))"); p[k] = raw }
            default: p[k] = raw
            }
        }
        return p
    }
    static func mkCond(_ o: [String: Any], _ w: inout [String]) throws -> Condition {
        let t = sv(o["t"])
        guard let spec = Catalog.condSpec[t] else { throw MMErr("unknown condition type \(t). \(suggest(t, Array(Catalog.condSpec.keys)))") }
        var c = Condition(type: t, p: params(o, spec, ["t", "not"], &w))
        c.negate = truthy(o["not"])
        return c
    }
    static func mkTrigger(_ o: [String: Any], _ w: inout [String]) throws -> Trigger {
        let t = sv(o["t"])
        guard let spec = Catalog.trigSpec[t] else { throw MMErr("unknown trigger type \(t). \(suggest(t, Array(Catalog.trigSpec.keys)))") }
        return Trigger(type: t, p: params(o, spec, ["t"], &w))
    }
    static func mkAction(_ o: [String: Any], _ w: inout [String]) throws -> Action {
        let t = sv(o["t"])
        guard let spec = Catalog.actionSpec[t] else { throw MMErr("unknown action type \(t). \(suggest(t, Array(Catalog.actionSpec.keys)))") }
        var a = Action(type: t, p: params(o, spec, ["t", "do", "else", "if", "any", "off"], &w))
        a.enabled = !truthy(o["off"])
        a.anyCond = truthy(o["any"])
        for c in o["if"] as? [[String: Any]] ?? [] { a.conds.append(try mkCond(c, &w)) }
        for k in o["do"] as? [[String: Any]] ?? [] { a.kids.append(try mkAction(k, &w)) }
        for k in o["else"] as? [[String: Any]] ?? [] { a.elseKids.append(try mkAction(k, &w)) }
        if !a.kids.isEmpty && !spec.block { w.append("\(t) is not a block; its do:[...] children were kept but will be ignored") }
        return a
    }

    // MARK: model to JSON (defaults omitted)
    static func outParams(_ p: [String: String], _ spec: Spec?) -> [String: Any] {
        var d: [String: Any] = [:]
        for (k, v) in p {
            let f = spec?.fields.first(where: { $0.k == k })
            if let f, f.def == v { continue }
            if let f, case .key = f.kind { d[k] = KeyName.friendly(v) } else { d[k] = v }
        }
        return d
    }
    static func dc(_ c: Condition) -> [String: Any] {
        var d = outParams(c.p, Catalog.condSpec[c.type])
        d["t"] = c.type
        if c.negate { d["not"] = true }
        return d
    }
    static func dt(_ t: Trigger) -> [String: Any] {
        var d = outParams(t.p, Catalog.trigSpec[t.type])
        d["t"] = t.type
        return d
    }
    static func da(_ a: Action) -> [String: Any] {
        var d = outParams(a.p, Catalog.actionSpec[a.type])
        d["t"] = a.type
        if !a.enabled { d["off"] = true }
        if a.anyCond { d["any"] = true }
        if !a.conds.isEmpty { d["if"] = a.conds.map(dc) }
        if !a.kids.isEmpty { d["do"] = a.kids.map(da) }
        if !a.elseKids.isEmpty { d["else"] = a.elseKids.map(da) }
        return d
    }
    static func dm(_ m: Macro, _ g: String) -> [String: Any] {
        var d: [String: Any] = ["id": sid(m.id), "name": m.name, "group": g]
        if !m.enabled { d["off"] = true }
        if !m.notes.isEmpty { d["notes"] = m.notes }
        if m.anyCond { d["any"] = true }
        d["on"] = m.triggers.map(dt)
        if !m.conds.isEmpty { d["if"] = m.conds.map(dc) }
        d["do"] = m.actions.map(da)
        return d
    }

    // MARK: mm_state
    static func state(_ a: [String: Any]) throws -> String {
        let st = Store.shared
        let what = sv(a["what"]).isEmpty ? "overview" : sv(a["what"]).lowercased()
        let n = Int(sv(a["n"])) ?? 20
        switch what {
        case "overview":
            var o: [String] = []
            for g in st.groups {
                var h = "# \(g.name) [\(sid(g.id))]"
                if !g.enabled { h += " OFF" }
                if g.mode != "always" { h += " \(g.mode): \(g.apps.joined(separator: ","))" }
                o.append(h)
                for m in g.macros {
                    let tr = m.triggers.map { t -> String in
                        let s = Catalog.trigSpec[t.type].map { Catalog.summary(t.p, $0) } ?? ""
                        return s.isEmpty ? t.type : "\(t.type):\(s)"
                    }.joined(separator: ", ")
                    o.append("  \(sid(m.id)) \(m.name)\(m.enabled ? "" : " (off)") | \(tr.isEmpty ? "no trigger" : tr) | \(m.actions.count) actions")
                }
            }
            return o.isEmpty ? "(no groups)" : o.joined(separator: "\n")
        case "macro":
            let m = try needMacro(a)
            return json(dm(m, st.groupName(of: m.id)))
        case "vars":
            let l = st.variables.sorted { $0.key < $1.key }.map { "\($0.key)=\(String($0.value.prefix(200)))" }
            return l.isEmpty ? "(no variables)" : l.joined(separator: "\n")
        case "log":
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            let l = st.log.suffix(n).map { "\(f.string(from: $0.date)) \($0.error ? "ERR " : "")\($0.macro): \($0.text)" }
            return l.isEmpty ? "(log empty)" : l.joined(separator: "\n")
        case "clips":
            let l = st.clips.suffix(n).reversed().map { String($0.text.prefix(200)).replacingOccurrences(of: "\n", with: " ⏎ ") }
            return l.isEmpty ? "(no clipboard history)" : l.joined(separator: "\n")
        case "status":
            let p = PermState.shared
            let c = st.groups.reduce(0) { $0 + $1.macros.count }
            return json(["paused": st.paused, "running": st.running, "macros": c, "groups": st.groups.count, "accessibility": p.ax, "inputMonitoring": p.listen, "typedTriggersActive": st.tapActive])
        default:
            throw MMErr("what must be overview|macro|vars|log|clips|status")
        }
    }

    // MARK: mm_save
    static func saveMany(_ a: [String: Any]) -> String {
        var list: [[String: Any]] = []
        if let m = a["macro"] as? [String: Any] { list = [m] }
        else if let ms = a["macros"] as? [[String: Any]] { list = ms }
        else if a["name"] != nil || a["id"] != nil { list = [a] }
        if list.isEmpty { return "error: pass macro:{...} or macros:[...]" }
        return list.map { o in
            var w: [String] = []
            do { return try save(o, &w) + (w.isEmpty ? "" : "\nwarnings:\n- " + w.joined(separator: "\n- ")) }
            catch let e as MMErr { return "error (\(sv(o["name"]))): \(e.m)" }
            catch { return "error: \(error)" }
        }.joined(separator: "\n")
    }
    static func save(_ o: [String: Any], _ w: inout [String]) throws -> String {
        let st = Store.shared
        var existing: Macro?
        if !sv(o["id"]).isEmpty {
            guard let m = resolve(sv(o["id"])) else { throw MMErr("no macro with id \(sv(o["id"]))") }
            existing = m
        }
        if existing == nil && sv(o["name"]).isEmpty { throw MMErr("name is required for a new macro") }
        var m = existing ?? Macro()
        if !sv(o["name"]).isEmpty { m.name = sv(o["name"]) }
        if o["off"] != nil { m.enabled = !truthy(o["off"]) }
        if o["notes"] != nil { m.notes = sv(o["notes"]) }
        if o["any"] != nil { m.anyCond = truthy(o["any"]) }
        if let on = o["on"] as? [[String: Any]] { m.triggers = try on.map { try mkTrigger($0, &w) } }
        if let c = o["if"] as? [[String: Any]] { m.conds = try c.map { try mkCond($0, &w) } }
        if let d = o["do"] as? [[String: Any]] { m.actions = try d.map { try mkAction($0, &w) } }
        for t in m.triggers where t.type == "hotkey" {
            for g in st.groups { for x in g.macros where x.id != m.id && x.enabled {
                for xt in x.triggers where xt.type == "hotkey" && xt.p["key"] == t.p["key"] && xt.p["event"] == t.p["event"] {
                    w.append("hotkey \(KeyName.friendly(t.p["key"] ?? "")) is also used by \(x.name)")
                }
            } }
        }
        if let l = st.locate(m.id), existing != nil {
            st.groups[l.0].macros[l.1] = m
            if !sv(o["group"]).isEmpty, let gi = gidx(sv(o["group"]), create: true) { st.move(m.id, toGroup: st.groups[gi].id) }
        } else {
            let gi = gidx(sv(o["group"]), create: true) ?? (st.groups.isEmpty ? { st.addGroup(); return 0 }() : 0)
            st.groups[gi].macros.append(m)
        }
        return "saved \(m.name) id=\(sid(m.id)) group=\(st.groupName(of: m.id)) (\(m.triggers.count) triggers, \(m.actions.count) actions)"
    }

    // MARK: mm_do
    static func doOp(_ a: [String: Any]) async throws -> String {
        let st = Store.shared
        let op = sv(a["op"]).lowercased()
        switch op {
        case "run":
            let m = try needMacro(a)
            let last = st.log.last?.id
            Engine.shared.run(m, trigger: "AI", manual: true)
            let wait = Double(sv(a["wait"])) ?? 0
            if wait > 0 {
                let end = Date().addingTimeInterval(min(wait, 60))
                try? await Task.sleep(nanoseconds: 200_000_000)
                while st.running > 0 && Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            return "started \(m.name)" + logSince(last)
        case "on", "off", "enable", "disable":
            let m = try needMacro(a)
            st.setMacroEnabled(m.id, op == "on" || op == "enable")
            return "ok"
        case "delete":
            let m = try needMacro(a)
            st.deleteMacro(m.id)
            return "deleted \(m.name)"
        case "dup":
            let m = try needMacro(a)
            return st.duplicateMacro(m.id).map { "copy id \(sid($0))" } ?? "failed"
        case "move":
            let m = try needMacro(a)
            guard let gi = gidx(sv(a["group"]), create: true) else { throw MMErr("group is required") }
            st.move(m.id, toGroup: st.groups[gi].id)
            return "ok"
        case "pause": st.paused = true; return "paused"
        case "resume": st.paused = false; return "resumed"
        case "cancel": Engine.shared.cancelAll(); return "cancelled running macros"
        case "clearlog": st.log.removeAll(); return "ok"
        case "setvar":
            let n = sv(a["name"])
            if n.isEmpty { throw MMErr("name required") }
            st.setVar(n, sv(a["value"]), nil)
            return "ok"
        case "delvar":
            st.delVar(sv(a["name"]), nil)
            return "ok"
        case "group":
            let key = sv(a["id"]), nm = sv(a["name"])
            var gi = gidx(key.isEmpty ? nm : key)
            if gi == nil {
                guard !nm.isEmpty else { throw MMErr("group not found; give name to create one") }
                st.groups.append(MacroGroup(name: nm)); gi = st.groups.count - 1
            } else if !key.isEmpty && !nm.isEmpty { st.groups[gi!].name = nm }
            let i = gi!
            if a["off"] != nil { st.groups[i].enabled = !truthy(a["off"]) }
            let mode = sv(a["mode"])
            if !mode.isEmpty {
                guard ["always", "only", "except"].contains(mode) else { throw MMErr("mode must be always|only|except") }
                st.groups[i].mode = mode
            }
            if let apps = a["apps"] as? [Any] { st.groups[i].apps = apps.map { sv($0) } }
            return "group \(st.groups[i].name) [\(sid(st.groups[i].id))]"
        case "delgroup":
            guard let i = gidx(sv(a["id"]).isEmpty ? sv(a["name"]) : sv(a["id"])) else { throw MMErr("group not found") }
            if !st.groups[i].macros.isEmpty && !truthy(a["force"]) { throw MMErr("group has \(st.groups[i].macros.count) macros; pass force:true to delete them too") }
            let n = st.groups[i].name
            st.groups.remove(at: i)
            return "deleted group \(n)"
        case "act":
            var w: [String] = []
            let acts = try (a["do"] as? [[String: Any]] ?? []).map { try mkAction($0, &w) }
            if acts.isEmpty { throw MMErr("act needs do:[actions]") }
            let c = Ctx(macro: "AI", trigger: "AI")
            let last = st.log.last?.id
            var res = "ok"
            do { try await Engine.shared.exec(acts, c) }
            catch let e as ActionError { res = "error: \(e.msg)" }
            catch Flow.cancel(let m) { res = "cancelled\(m.map { ": " + $0 } ?? "")" }
            catch { res = "error: \(error.localizedDescription)" }
            let loc = c.locals.sorted { $0.key < $1.key }.map { "\($0.key)=\(String($0.value.prefix(2000)))" }
            return res + (loc.isEmpty ? "" : "\nvars:\n" + loc.joined(separator: "\n")) + logSince(last) + (w.isEmpty ? "" : "\nwarnings:\n- " + w.joined(separator: "\n- "))
        default:
            throw MMErr("unknown op. Use: run on off delete dup move pause resume cancel clearlog setvar delvar group delgroup act")
        }
    }
}
