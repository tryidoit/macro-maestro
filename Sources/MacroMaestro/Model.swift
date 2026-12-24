import Foundation
import SwiftUI
import AppKit
import CryptoKit

struct Condition: Codable, Identifiable, Hashable {
    var id = UUID()
    var type: String = "variable"
    var p: [String: String] = [:]
    var negate = false
}
struct Action: Codable, Identifiable, Hashable {
    var id = UUID()
    var type: String
    var p: [String: String] = [:]
    var kids: [Action] = []
    var elseKids: [Action] = []
    var conds: [Condition] = []
    var anyCond = false
    var enabled = true
}
struct Trigger: Codable, Identifiable, Hashable {
    var id = UUID()
    var type: String
    var p: [String: String] = [:]
}
struct Macro: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "Untitled Macro"
    var enabled = true
    var triggers: [Trigger] = []
    var conds: [Condition] = []
    var anyCond = false
    var actions: [Action] = []
    var notes = ""
}
struct MacroGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "New Group"
    var enabled = true
    var mode = "always"
    var apps: [String] = []
    var macros: [Macro] = []
}
struct ClipItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var date = Date()
}
struct LogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let macro: String
    let text: String
    let error: Bool
}
struct MMExport: Codable {
    var app = "MacroMaestro"
    var version = 1
    var groups: [MacroGroup]
}

final class Ctx {
    var locals: [String: String] = [:]
    var macro: String
    var trigger: String
    var depth: Int
    var failed: String?
    init(macro: String, trigger: String = "", depth: Int = 0) { self.macro = macro; self.trigger = trigger; self.depth = depth }
    @MainActor func x(_ s: String) -> String { Tok.expand(s, self) }
}

func reid(_ a: Action) -> Action {
    var n = a
    n.id = UUID()
    n.kids = a.kids.map(reid)
    n.elseKids = a.elseKids.map(reid)
    n.conds = a.conds.map { var c = $0; c.id = UUID(); return c }
    return n
}
func reid(_ m: Macro) -> Macro {
    var n = m
    n.id = UUID()
    n.triggers = m.triggers.map { var t = $0; t.id = UUID(); return t }
    n.conds = m.conds.map { var c = $0; c.id = UUID(); return c }
    n.actions = m.actions.map(reid)
    return n
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    static let dir: URL = {
        if Store.testing { return FileManager.default.temporaryDirectory.appendingPathComponent("mm-selftest-" + UUID().uuidString) }
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacroMaestro")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    @Published var groups: [MacroGroup] = [] { didSet { noteChange(oldValue); saveSoon(); TriggerManager.shared.rebuildSoon() } }
    var undoStack: [[MacroGroup]] = [], redoStack: [[MacroGroup]] = []
    var undoing = false, lastChange = Date.distantPast, lastBackup = Date.distantPast
    var clipKey: CryptoKit.SymmetricKey?
    @Published var variables: [String: String] = [:] { didSet { saveVarsSoon() } }
    @Published var clips: [ClipItem] = [] { didSet { saveClipsSoon() } }
    @Published var log: [LogEntry] = []
    @Published var paused = false
    @Published var running = 0
    @Published var tapActive = false
    @Published var hotFailed = Set<String>()
    var runs: [UUID: Int] = [:]
    private var w1: DispatchWorkItem?, w2: DispatchWorkItem?, w3: DispatchWorkItem?

    private init() { undoing = true; load(); undoing = false }
    func flush() { if Store.testing { return }; write(groups, "macros.json"); write(variables, "variables.json"); saveClips() }

    // MARK: persistence
    private func load() {
        let d = Store.dir
        if let data = try? Data(contentsOf: d.appendingPathComponent("macros.json")),
           let g = try? JSONDecoder().decode([MacroGroup].self, from: data) { groups = g } else { Store.backupBad(d, "macros.json"); groups = Samples.groups() }
        if let data = try? Data(contentsOf: d.appendingPathComponent("variables.json")),
           let v = try? JSONDecoder().decode([String: String].self, from: data) { variables = v }
        else { Store.backupBad(d, "variables.json") }
        loadClips()
        rotateBackup(force: true)
    }
    static func backupBad(_ d: URL, _ name: String) {
        let src = d.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let dst = d.appendingPathComponent(name + ".corrupt-" + String(Int(Date().timeIntervalSince1970)))
        try? FileManager.default.copyItem(at: src, to: dst)
    }

    private func write<T: Encodable>(_ v: T, _ name: String) {
        if Store.testing { return }
        if name == "macros.json" { rotateBackup() }
        if let data = try? JSONEncoder().encode(v) { try? data.write(to: Store.dir.appendingPathComponent(name), options: .atomic) }
    }
    private func saveSoon() {
        w1?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let s = self { s.write(s.groups, "macros.json") } } }
        w1 = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    private func saveVarsSoon() {
        w2?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let s = self { s.write(s.variables, "variables.json") } } }
        w2 = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }
    private func saveClipsSoon() {
        w3?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveClips() } }
        w3 = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    // MARK: lookup
    func locate(_ id: UUID) -> (Int, Int)? {
        for (gi, g) in groups.enumerated() { if let mi = g.macros.firstIndex(where: { $0.id == id }) { return (gi, mi) } }
        return nil
    }
    func macro(_ id: UUID) -> Macro? { locate(id).map { groups[$0.0].macros[$0.1] } }
    func find(_ key: String) -> Macro? {
        let k = key.trimmingCharacters(in: .whitespaces)
        for g in groups { for m in g.macros where m.id.uuidString == k || m.name.caseInsensitiveCompare(k) == .orderedSame { return m } }
        return nil
    }
    func gBinding(_ id: UUID) -> Binding<MacroGroup>? {
        guard groups.contains(where: { $0.id == id }) else { return nil }
        return Binding(get: { self.groups.first { $0.id == id } ?? MacroGroup() },
                       set: { v in if let i = self.groups.firstIndex(where: { $0.id == id }) { self.groups[i] = v } })
    }
    func mBinding(_ id: UUID) -> Binding<Macro>? {
        guard let loc = locate(id) else { return nil }
        let mid = id
        _ = loc
        return Binding(get: { self.macro(mid) ?? Macro() },
                       set: { if let l = self.locate(mid) { self.groups[l.0].macros[l.1] = $0 } })
    }

    // MARK: editing
    @discardableResult func addGroup() -> UUID {
        let g = MacroGroup(name: "New Group")
        groups.append(g); return g.id
    }
    @discardableResult func addMacro(group gid: UUID?) -> UUID {
        if groups.isEmpty { addGroup() }
        let gi = groups.firstIndex(where: { $0.id == gid }) ?? 0
        let m = Macro(name: "New Macro")
        groups[gi].macros.append(m)
        return m.id
    }
    func deleteMacro(_ id: UUID) { if let l = locate(id) { groups[l.0].macros.remove(at: l.1) } }
    func duplicateMacro(_ id: UUID) -> UUID? {
        guard let l = locate(id) else { return nil }
        var m = reid(groups[l.0].macros[l.1]); m.name += " Copy"
        groups[l.0].macros.insert(m, at: l.1 + 1)
        return m.id
    }
    func move(_ id: UUID, toGroup gid: UUID) {
        guard let l = locate(id), let gi = groups.firstIndex(where: { $0.id == gid }), gi != l.0 else { return }
        let m = groups[l.0].macros.remove(at: l.1)
        groups[gi].macros.append(m)
    }
    func setMacroEnabled(_ id: UUID, _ v: Bool) { if let l = locate(id) { groups[l.0].macros[l.1].enabled = v } }
    func groupName(of id: UUID) -> String { locate(id).map { groups[$0.0].name } ?? "" }

    // MARK: variables
    static func isLocal(_ n: String) -> Bool { n.hasPrefix("Local") || n.hasPrefix("Instance") }
    func getVar(_ n: String, _ c: Ctx?) -> String {
        let k = n.trimmingCharacters(in: .whitespaces)
        return Store.isLocal(k) ? (c?.locals[k] ?? "") : (variables[k] ?? "")
    }
    func setVar(_ n: String, _ v: String, _ c: Ctx?) {
        let k = n.trimmingCharacters(in: .whitespaces)
        if k.isEmpty { return }
        if Store.isLocal(k) { c?.locals[k] = v } else { variables[k] = v }
    }
    func delVar(_ n: String, _ c: Ctx?) {
        let k = n.trimmingCharacters(in: .whitespaces)
        if Store.isLocal(k) { c?.locals[k] = nil } else { variables[k] = nil }
    }

    func addLog(_ macro: String, _ text: String, _ err: Bool = false) {
        log.append(LogEntry(macro: macro, text: text, error: err))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }
}

enum Samples {
    static func groups() -> [MacroGroup] {
        let hyper = Keys.cmd | Keys.opt | Keys.ctrl
        func hk(_ c: Int) -> Trigger { Trigger(type: "hotkey", p: ["key": Keys.make(hyper, c), "event": "Pressed"]) }
        func A(_ t: String, _ p: [String: String] = [:]) -> Action { Action(type: t, p: p) }
        func snap(_ name: String, _ area: String, _ code: Int) -> Macro {
            Macro(name: name, triggers: [hk(code)], actions: [A("windowMove", ["area": area, "screen": "Current"])])
        }
        var ms: [Macro] = []
        ms.append(Macro(name: "Insert Today's Date", triggers: [Trigger(type: "typed", p: ["text": ";date", "delete": "1", "nocase": "0"])],
                        actions: [A("typeText", ["text": "%ICUDateTime%yyyy-MM-dd%"])]))
        ms.append(Macro(name: "Insert Current Time", triggers: [Trigger(type: "typed", p: ["text": ";time", "delete": "1", "nocase": "0"])],
                        actions: [A("typeText", ["text": "%ICUDateTime%HH:mm%"])]))
        ms.append(snap("Window: Left Half", "Left Half", 123))
        ms.append(snap("Window: Right Half", "Right Half", 124))
        ms.append(snap("Window: Maximize", "Maximize", 36))
        ms.append(snap("Window: Center", "Center", 8))
        ms.append(Macro(name: "Uppercase Selection", triggers: [hk(32)], actions: [
            A("copy"), A("clipToVar", ["name": "Local__Text"]),
            A("transformVar", ["name": "Local__Text", "op": "Uppercase"]),
            A("pasteText", ["text": "%Variable%Local__Text%"])]))
        ms.append(Macro(name: "Search Selection on Google", triggers: [hk(5)], actions: [
            A("copy"), A("webSearch", ["query": "%SystemClipboard%", "engine": "Google"])]))
        ms.append(Macro(name: "Macro Launcher", triggers: [hk(46)], actions: [A("showPalette", ["group": ""])]))
        ms.append(Macro(name: "Clipboard History", triggers: [hk(9)], actions: [A("clipHistory")]))
        ms.append(Macro(name: "Toggle Dark Mode", triggers: [hk(2), Trigger(type: "statusMenu")], actions: [A("darkMode", ["mode": "Toggle"])]))
        ms.append(Macro(name: "Say the Time", triggers: [Trigger(type: "statusMenu")], actions: [A("speak", ["text": "It is %ICUDateTime%h:mm a%"])]))
        return [MacroGroup(name: "Global Macros", macros: ms)]
    }
}

// MARK: tolerant decoding (adding a field later never breaks an old macros.json)
extension Condition {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? type
        p = try c.decodeIfPresent([String: String].self, forKey: .p) ?? p
        negate = try c.decodeIfPresent(Bool.self, forKey: .negate) ?? negate
    }
}
extension Action {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(type: try c.decodeIfPresent(String.self, forKey: .type) ?? "comment")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        p = try c.decodeIfPresent([String: String].self, forKey: .p) ?? p
        kids = try c.decodeIfPresent([Action].self, forKey: .kids) ?? kids
        elseKids = try c.decodeIfPresent([Action].self, forKey: .elseKids) ?? elseKids
        conds = try c.decodeIfPresent([Condition].self, forKey: .conds) ?? conds
        anyCond = try c.decodeIfPresent(Bool.self, forKey: .anyCond) ?? anyCond
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
    }
}
extension Trigger {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(type: try c.decodeIfPresent(String.self, forKey: .type) ?? "hotkey")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        p = try c.decodeIfPresent([String: String].self, forKey: .p) ?? p
    }
}
extension Macro {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        triggers = try c.decodeIfPresent([Trigger].self, forKey: .triggers) ?? triggers
        conds = try c.decodeIfPresent([Condition].self, forKey: .conds) ?? conds
        anyCond = try c.decodeIfPresent(Bool.self, forKey: .anyCond) ?? anyCond
        actions = try c.decodeIfPresent([Action].self, forKey: .actions) ?? actions
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? notes
    }
}
extension MacroGroup {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? mode
        apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? apps
        macros = try c.decodeIfPresent([Macro].self, forKey: .macros) ?? macros
    }
}
extension ClipItem {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(text: try c.decodeIfPresent(String.self, forKey: .text) ?? "")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? date
    }
}
