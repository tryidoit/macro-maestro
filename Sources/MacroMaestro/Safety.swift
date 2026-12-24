import AppKit

/// Token expansion for scripts. Values that came from data (clipboard, variables, file names)
/// must never be read as code, so they travel as environment variables or escaped literals.
@MainActor
enum Safe {
    enum Lang { case shell, applescript, javascript, python }

    static func expand(_ script: String, _ lang: Lang, _ c: Ctx?) -> (String, [String: String]) {
        var env: [String: String] = [:]
        let out = Tok.expand(script, c) { prefix, value in
            if value.range(of: "^-?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil { return value }
            switch lang {
            case .shell:
                if value.range(of: "^[A-Za-z0-9_./][A-Za-z0-9_./:-]*$", options: .regularExpression) != nil { return value }
                let name = "MM_T" + String(env.count + 1)
                env[name] = value
                let ref = "${" + name + "}"
                switch shellState(prefix) {
                case .plain: return "\"" + ref + "\""
                case .double: return ref
                case .single: return "'\"" + ref + "\"'"
                case .ansi: return "'\"" + ref + "\"$'"
                case .comment: return oneLine(value)
                case .heredoc(let d, let quoted):
                    if !quoted { return ref }
                    return value.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces) != d }.joined(separator: "\n")
                }
            case .applescript: return appleScript(prefix, value)
            case .javascript, .python: return scriptLiteral(prefix, value, python: lang == .python)
            }
        }
        return (out, env)
    }

    static func oneLine(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ") }

    enum Sh: Equatable { case plain, single, double, ansi, comment, heredoc(String, Bool) }

    /// Quoting context at the end of `text`.
    static func shellState(_ text: String) -> Sh {
        let a = Array(text)
        var stack: [(Sh, Character)] = [(.plain, " ")]
        var docs: [(String, Bool)] = []
        var i = 0
        while i < a.count {
            let c = a[i], n: Character = i + 1 < a.count ? a[i + 1] : " "
            switch stack[stack.count - 1].0 {
            case .single: if c == "'" { stack.removeLast() }
            case .ansi: if c == "\\" { i += 1 } else if c == "'" { stack.removeLast() }
            case .double:
                if c == "\\" { i += 1 }
                else if c == "\"" { stack.removeLast() }
                else if c == "$" && n == "(" { stack.append((.plain, ")")); i += 1 }
                else if c == "`" { stack.append((.plain, "`")) }
            default:
                if c == stack[stack.count - 1].1 && stack.count > 1 { stack.removeLast() }
                else if c == "\\" { i += 1 }
                else if c == "'" { stack.append((.single, "'")) }
                else if c == "\"" { stack.append((.double, "\"")) }
                else if c == "$" && n == "'" { stack.append((.ansi, "'")); i += 1 }
                else if c == "(" { stack.append((.plain, ")")) }
                else if c == "`" { stack.append((.plain, "`")) }
                else if c == "#" && (i == 0 || a[i - 1].isWhitespace || a[i - 1] == ";") {
                    while i < a.count && a[i] != "\n" { i += 1 }
                    if i >= a.count { return .comment }
                    continue
                }
                else if c == "<" && n == "<" && (i + 2 >= a.count || a[i + 2] != "<") {
                    var j = i + 2
                    while j < a.count && (a[j] == "-" || a[j] == " ") { j += 1 }
                    var quoted = false, word = ""
                    while j < a.count && !a[j].isWhitespace && !";|&<>)".contains(a[j]) {
                        if a[j] == "'" || a[j] == "\"" || a[j] == "\\" { quoted = true } else { word.append(a[j]) }
                        j += 1
                    }
                    if !word.isEmpty { docs.append((word, quoted)) }
                    i = j
                    continue
                }
                else if c == "\n" && !docs.isEmpty {
                    i += 1
                    while !docs.isEmpty {
                        let d = docs.removeFirst()
                        var closed = false
                        while i < a.count && !closed {
                            var line = ""
                            while i < a.count && a[i] != "\n" { line.append(a[i]); i += 1 }
                            if i < a.count { i += 1; closed = line.trimmingCharacters(in: .whitespaces) == d.0 }
                        }
                        if !closed { return .heredoc(d.0, d.1) }
                    }
                    continue
                }
            }
            i += 1
        }
        return stack[stack.count - 1].0
    }

    static func appleScript(_ prefix: String, _ value: String) -> String {
        let a = Array(prefix)
        var inString = false, block = 0, line = false
        var literal = "", code = ""
        var i = 0
        while i < a.count {
            let c = a[i], n: Character = i + 1 < a.count ? a[i + 1] : " "
            if line { if c == "\n" { line = false; code = "" } }
            else if block > 0 { if c == "*" && n == ")" { block -= 1; i += 1 } else if c == "(" && n == "*" { block += 1; i += 1 } }
            else if inString {
                if c == "\\" { literal.append(n); i += 1 }
                else if c == "\"" { inString = false }
                else { literal.append(c) }
            }
            else if c == "\"" { inString = true; literal = "" }
            else if (c == "-" && n == "-") || c == "#" { line = true }
            else if c == "(" && n == "*" { block += 1; i += 1 }
            else if c == "\n" { if !code.hasSuffix("¬") { code = "" } }
            else { code.append(c) }
            i += 1
        }
        if line || block > 0 { return oneLine(value).replacingOccurrences(of: "*)", with: "* )") }
        let esc = Sys.asq(value)
        if !inString { return "\"" + esc + "\"" }
        guard code.contains("do shell script") else { return esc }
        let q = "\" & quoted form of \"" + esc + "\" & \""
        switch shellState(literal) {
        case .single: return "'" + q + "'"
        case .double: return "\\\"" + q + "\\\""
        default: return q
        }
    }

    static func scriptLiteral(_ prefix: String, _ value: String, python: Bool) -> String {
        let a = Array(prefix)
        var quote = "", formatted = false, block = false, line = false
        var i = 0
        func has(_ s: String) -> Bool { let t = Array(s); return i + t.count <= a.count && Array(a[i..<(i + t.count)]) == t }
        while i < a.count {
            if line { if a[i] == "\n" { line = false } }
            else if block { if has("*/") { block = false; i += 1 } }
            else if !quote.isEmpty {
                if a[i] == "\\" { i += 1 }
                else if has(quote) { i += quote.count; quote = ""; continue }
            }
            else if python && a[i] == "#" { line = true }
            else if !python && has("//") { line = true }
            else if !python && has("/*") { block = true; i += 1 }
            else if a[i] == "\"" || a[i] == "'" || (!python && a[i] == "`") {
                formatted = python && i > 0 && (a[i - 1] == "f" || a[i - 1] == "F")
                let triple = String(repeating: String(a[i]), count: 3)
                quote = python && has(triple) ? triple : String(a[i])
                i += quote.count
                continue
            }
            i += 1
        }
        if line || block { return oneLine(value).replacingOccurrences(of: "*/", with: "* /") }
        if quote.isEmpty {
            let d = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
            return String(decoding: d, as: UTF8.self)
        }
        var v = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: String(quote.first!), with: "\\" + String(quote.first!))
        v = v.replacingOccurrences(of: "\r", with: "\\r")
        if quote.count == 1 && quote != "`" { v = v.replacingOccurrences(of: "\n", with: "\\n") }
        if quote == "`" { v = v.replacingOccurrences(of: "${", with: "\\${") }
        if formatted { v = v.replacingOccurrences(of: "{", with: "{{").replacingOccurrences(of: "}", with: "}}") }
        return v
    }
}

extension Sys {
    /// Presses ⌘C / ⌘X and waits for the clipboard to change. No change means nothing was selected,
    /// so the macro stops instead of acting on whatever was there before.
    static func copyKey(_ code: Int) async throws {
        await settle()
        let before = NSPasteboard.general.changeCount
        await tap(code, Keys.cmd)
        for _ in 0..<150 {
            if NSPasteboard.general.changeCount != before { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw Flow.cancel("Nothing selected to copy")
    }
    static func alertAsync(_ title: String, _ msg: String) async {
        let _: Bool = await modalAsync { let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.addButton(withTitle: "OK"); a.runModal(); return true }
    }
    static func webURL(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix("/") || t.hasPrefix("~") || t.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9])", options: .regularExpression) != nil { return t }
        return "https://" + t
    }
    /// Shows a modal panel from the run loop, not from inside a main-queue task, so other macros,
    /// timers and AI requests keep running while it is open.
    static func modalAsync<T: Sendable>(_ f: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { cont in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
                MainActor.assumeIsolated { cont.resume(returning: modal(f)) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}

/// Leader-key sequences: after the first shortcut, waits two seconds for a second key.
private func leaderTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ ref: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let mods = Int(event.flags.rawValue) & Keys.mask
    let mine = event.getIntegerValueField(.eventSourceUserData) == Sys.markerValue
    let swallow = mine ? false : MainActor.assumeIsolated { Leader.handle(type, code, mods) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

@MainActor
enum Leader {
    private static var tap: CFMachPort?
    private static var choices: [(mods: Int, code: Int, run: () -> Void)] = []
    private static var held: Int?
    private static var timeout: Task<Void, Never>?

    static func wait(_ list: [(mods: Int, code: Int, run: () -> Void)]) {
        if tap == nil {
            let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue))
            guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: leaderTap, userInfo: nil) else { return }
            tap = t
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        }
        choices = list; held = nil
        CGEvent.tapEnable(tap: tap!, enable: true)
        timeout?.cancel()
        timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { stop() }
        }
    }
    private static func stop() {
        choices = []; held = nil; timeout?.cancel()
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
    }
    static func handle(_ type: CGEventType, _ code: Int, _ mods: Int) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if !choices.isEmpty, let t = tap { CGEvent.tapEnable(tap: t, enable: true) }; return false }
        if type == .keyUp { if held == code { stop(); return true }; return false }
        if held != nil { return held == code }
        guard !choices.isEmpty else { return false }
        let hits = choices.filter { $0.code == code && ($0.mods == 0 || $0.mods == mods) }
        if hits.isEmpty && code != 53 { stop(); return false }
        held = code; choices = []
        for h in hits { DispatchQueue.main.async { h.run() } }
        return true
    }
}
