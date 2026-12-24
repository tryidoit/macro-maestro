import SwiftUI
import AppKit

enum KeyName {
    static let codes: [String: Int] = {
        var d: [String: Int] = ["esc": 53, "escape": 53, "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
            "fwddelete": 117, "forwarddelete": 117, "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "pad.": 65, "pad*": 67, "pad+": 69, "padclear": 71, "pad/": 75, "padenter": 76, "pad-": 78, "pad=": 81]
        for (i, c) in [82, 83, 84, 85, 86, 87, 88, 89, 91, 92].enumerated() { d["pad" + String(i)] = c }
        for (c, n) in Keys.names where d[n.lowercased()] == nil && !n.hasPrefix("Pad") { d[n.lowercased()] = c }
        return d
    }()
    static let words: [Int: String] = {
        var w: [Int: String] = [:]
        for (n, c) in codes where w[c] == nil || n.count < w[c]!.count { w[c] = n }
        w[53] = "esc"; w[36] = "return"; w[51] = "delete"; w[117] = "fwddelete"
        return w
    }()
    static let mods: [(String, Int)] = [("command", Keys.cmd), ("cmd", Keys.cmd), ("⌘", Keys.cmd), ("shift", Keys.shift), ("⇧", Keys.shift),
        ("option", Keys.opt), ("opt", Keys.opt), ("alt", Keys.opt), ("⌥", Keys.opt), ("control", Keys.ctrl), ("ctrl", Keys.ctrl), ("⌃", Keys.ctrl)]

    /// One chord such as "cmd+delete" or "ctrl+opt+pad+". Modifiers are peeled off the front, the rest is the key.
    static func chord(_ s: String) -> (Int, Int)? {
        var rest = s.trimmingCharacters(in: .whitespaces).lowercased()
        var m = 0
        while true {
            guard let hit = mods.first(where: { rest.hasPrefix($0.0 + "+") }) else { break }
            m |= hit.1; rest.removeFirst(hit.0.count + 1)
        }
        if rest == "plus" || rest == "+" { return (m | Keys.shift, 24) }
        guard let c = codes[rest] ?? Keys.names.first(where: { $0.value.lowercased() == rest })?.key else { return nil }
        return (m, c)
    }
    /// "cmd+shift+k" (or raw "mods|code") -> internal key string
    static func parse(_ s: String) -> String? {
        if Keys.parse(s) != nil { return s }
        return chord(s).map { Keys.make($0.0, $0.1) }
    }
    /// Space-separated chords, for keystroke actions.
    static func parseSequence(_ s: String) -> String? {
        let parts = s.split(whereSeparator: { $0.isWhitespace }).map { parse(String($0)) }
        return parts.isEmpty || parts.count > 100 || parts.contains(nil) ? nil : parts.compactMap { $0 }.joined(separator: " ")
    }
    static func friendly(_ s: String) -> String {
        s.split(separator: " ").map { one -> String in
            guard let mc = Keys.parse(String(one)), let w = words[mc.1] else { return String(one) }
            var p: [String] = []
            if mc.0 & Keys.ctrl != 0 { p.append("ctrl") }
            if mc.0 & Keys.opt != 0 { p.append("opt") }
            if mc.0 & Keys.shift != 0 { p.append("shift") }
            if mc.0 & Keys.cmd != 0 { p.append("cmd") }
            p.append(w)
            return p.joined(separator: "+")
        }.joined(separator: " ")
    }

    static let help = """
    Format: modifier+modifier+key
    Modifiers: cmd, shift, opt, ctrl
    Keys: a-z, 0-9, punctuation, plus, f1-f20, esc, return, tab, space, delete, fwddelete,
    left, right, up, down, home, end, pageup, pagedown,
    pad0-pad9, pad., pad+, pad-, pad*, pad/, padenter, padclear
    Keystroke actions accept a sequence separated by spaces.
    Examples: esc    cmd+delete    ctrl+opt+pad5    cmd+a delete esc
    In Insert Text by Typing (Interpret key codes on): {esc} {cmd+a} {down*3} {wait 200}, and {{ for a brace.
    """
}

/// Text with embedded key codes, for Insert Text by Typing.
enum KeyScript {
    enum Step: Equatable { case text(String), key(Int, Int, Int), wait(Int) }
    static func parse(_ s: String) throws -> [Step] {
        var out: [Step] = [], text = ""
        var rest = Substring(s)
        while let c = rest.first {
            rest.removeFirst()
            if c != "{" { text.append(c); continue }
            if rest.first == "{" { rest.removeFirst(); text.append("{"); continue }
            guard let end = rest.firstIndex(of: "}") else { throw ActionError("Missing } after {" + String(rest.prefix(20))) }
            var body = String(rest[..<end]).trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: end)...]
            if !text.isEmpty { out.append(.text(text)); text = "" }
            if body.lowercased().hasPrefix("wait ") {
                guard let ms = Int(body.dropFirst(5).trimmingCharacters(in: .whitespaces)), ms >= 0 else { throw ActionError("Bad wait: {" + body + "}") }
                out.append(.wait(min(ms, 60_000))); continue
            }
            var n = 1
            if let star = body.lastIndex(of: "*"), let v = Int(body[body.index(after: star)...]) { n = max(1, min(v, 1000)); body = String(body[..<star]) }
            guard let k = KeyName.chord(body) else { throw ActionError("Unknown key: {" + body + "}") }
            out.append(.key(k.0, k.1, n))
        }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }
}

/// Recorder plus a "Type it" field for keys that cannot be recorded (Esc, Delete, ...).
struct KeyField: View {
    var hot = false
    var sequence = false
    @Binding var value: String
    @State private var typed = ""
    @State private var help = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                KeyRecorder(hot: hot, value: $value).frame(width: 160, height: 24)
                TextField("Type it", text: $typed).textFieldStyle(.roundedBorder).frame(width: 150)
                    .onChange(of: typed) { if let v = parsed, v != value { value = v } }
                Button { help = true } label: { Image(systemName: "info.circle") }.buttonStyle(.plain)
                    .popover(isPresented: $help) { Text(KeyName.help).font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding(12) }
            }
            if !typed.isEmpty {
                if let v = parsed { Text("Understood: " + Keys.display(v)).font(.caption).foregroundStyle(.secondary) }
                else { Text("Can't read that. Press ⓘ for the syntax.").font(.caption).foregroundStyle(.red) }
            }
        }
    }
    private var parsed: String? { sequence ? KeyName.parseSequence(typed) : KeyName.parse(typed.trimmingCharacters(in: .whitespaces)) }
}
