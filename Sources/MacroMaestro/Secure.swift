import AppKit
import Security
import CryptoKit

/// Keychain items are bound to this app's signature, so other programs cannot read or silently change them.
@MainActor
enum Vault {
    private static let service = "com.tryidoit.macromaestro.secure"
    static func read(_ account: String) -> (Data?, OSStatus) {
        SecKeychainSetUserInteractionAllowed(false)   // a tampered item reads as absent instead of prompting
        defer { SecKeychainSetUserInteractionAllowed(true) }
        var out: CFTypeRef?
        let st = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true] as CFDictionary, &out)
        return (out as? Data, st)
    }
    @discardableResult static func write(_ account: String, _ data: Data) -> Bool {
        let q = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as [CFString: Any]
        SecItemDelete(q as CFDictionary)
        var add = q; add[kSecValueData] = data
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// The AI on/off switch and the hashes of the tokens handed to connected clients.
@MainActor
final class AIAuth: ObservableObject {
    static let shared = AIAuth()
    struct State: Codable { var enabled = false; var clips = false; var tokens: [String: String] = [:] }
    @Published private(set) var state = State()
    private init() {
        if let d = Vault.read("ai").0, let s = try? JSONDecoder().decode(State.self, from: d) { state = s }
    }
    private func save() { if let d = try? JSONEncoder().encode(state) { Vault.write("ai", d) } }
    var enabled: Bool { get { state.enabled } set { state.enabled = newValue; save() } }
    var clipsAllowed: Bool { get { state.clips } set { state.clips = newValue; save() } }
    nonisolated static func hash(_ t: String) -> String { SHA256.hash(data: Data(t.utf8)).map { String(format: "%02x", $0) }.joined() }
    func issue(_ client: String) -> String {
        var b = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        let t = b.map { String(format: "%02x", $0) }.joined()
        state.tokens[client] = AIAuth.hash(t); save()
        return t
    }
    func revoke(_ client: String) { state.tokens[client] = nil; save() }
    func valid(_ token: String) -> Bool { !token.isEmpty && state.tokens.values.contains(AIAuth.hash(token)) }
}

enum ClipCrypto {
    static func seal(_ data: Data, _ key: SymmetricKey) -> Data? { try? AES.GCM.seal(data, using: key).combined }
    static func open(_ data: Data, _ key: SymmetricKey) -> Data? { (try? AES.GCM.SealedBox(combined: data)).flatMap { try? AES.GCM.open($0, using: key) } }
    /// nil when the keychain cannot be used; history then stays in memory and files are left alone.
    @MainActor static func key() -> SymmetricKey? {
        let (d, st) = Vault.read("clipkey")
        if let d, d.count == 32 { return SymmetricKey(data: d) }
        guard st == errSecItemNotFound else { return nil }
        let k = SymmetricKey(size: .bits256)
        return Vault.write("clipkey", k.withUnsafeBytes { Data($0) }) ? k : nil
    }
}

extension Store {
    static var testing: Bool { CommandLine.arguments.contains("--self-test") }

    func loadClips() {
        if Store.testing { return }
        let enc = Store.dir.appendingPathComponent("clips.enc"), plain = Store.dir.appendingPathComponent("clips.json")
        clipKey = ClipCrypto.key()
        if FileManager.default.fileExists(atPath: enc.path) {
            if let k = clipKey, let d = try? Data(contentsOf: enc), let o = ClipCrypto.open(d, k), let c = try? JSONDecoder().decode([ClipItem].self, from: o) { clips = c }
            else { Store.backupBad(Store.dir, "clips.enc") }
        } else if let d = try? Data(contentsOf: plain) {
            guard let c = try? JSONDecoder().decode([ClipItem].self, from: d) else { Store.backupBad(Store.dir, "clips.json"); return }
            clips = c
            saveClips()
        }
    }
    /// Encrypted on disk. The old plain file is removed only after the new one reads back.
    func saveClips() {
        guard !Store.testing, let k = clipKey, let d = try? JSONEncoder().encode(clips), let s = ClipCrypto.seal(d, k) else { return }
        let enc = Store.dir.appendingPathComponent("clips.enc")
        guard (try? s.write(to: enc, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: enc.path)
        if let back = try? Data(contentsOf: enc), ClipCrypto.open(back, k) == d { try? FileManager.default.removeItem(at: Store.dir.appendingPathComponent("clips.json")) }
    }

    // MARK: backups
    static var backupDir: URL { dir.appendingPathComponent("backups") }
    static func backups() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("macros-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    /// Keeps the previous macros.json, at most every 10 minutes unless forced, 20 copies.
    func rotateBackup(force: Bool = false) {
        if !force && Date().timeIntervalSince(lastBackup) < 600 { return }
        let fm = FileManager.default
        let src = Store.dir.appendingPathComponent("macros.json")
        guard fm.fileExists(atPath: src.path) else { return }
        lastBackup = Date()
        try? fm.createDirectory(at: Store.backupDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        try? fm.copyItem(at: src, to: Store.backupDir.appendingPathComponent("macros-" + f.string(from: Date()) + ".json"))
        for old in Store.backups().dropFirst(20) { try? fm.removeItem(at: old) }
    }
    func restore(_ url: URL) {
        guard let d = try? Data(contentsOf: url), let g = try? JSONDecoder().decode([MacroGroup].self, from: d) else { return }
        rotateBackup(force: true)
        groups = g
    }

    // MARK: undo
    /// Edits closer together than a second count as one step.
    func noteChange(_ old: [MacroGroup]) {
        guard !undoing, !old.isEmpty, old != groups else { return }
        if Date().timeIntervalSince(lastChange) > 1 { undoStack.append(old); if undoStack.count > 100 { undoStack.removeFirst() } }
        lastChange = Date(); redoStack.removeAll()
    }
    func undo() {
        guard let g = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(groups); undoing = true; groups = g; undoing = false; lastChange = .distantPast
    }
    func redo() {
        guard let g = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(groups); undoing = true; groups = g; undoing = false; lastChange = .distantPast
    }

    // MARK: import review
    /// Shows what each imported macro would run. Imported macros always arrive disabled.
    func review(_ incoming: [MacroGroup], note: String = "") -> [MacroGroup]? {
        func walk(_ a: Action, _ depth: Int, _ out: inout String) {
            let s = Catalog.actionSpec[a.type]
            out += String(repeating: "  ", count: depth) + "• " + (s?.title ?? a.type)
            for (k, v) in a.p.sorted(by: { $0.key < $1.key }) where !v.isEmpty && ["script", "url", "path", "dest", "src", "text", "app", "name", "headers", "body"].contains(k) { out += "\n" + String(repeating: "  ", count: depth + 1) + k + ": " + v }
            for c in a.conds where c.type == "script" { out += "\n" + String(repeating: "  ", count: depth + 1) + "condition script: " + (c.p["script"] ?? "") }
            out += "\n"
            for k in a.kids + a.elseKids { walk(k, depth + 1, &out) }
        }
        var text = note.isEmpty ? "" : note + "\n\n"
        var result = incoming
        for gi in result.indices {
            for mi in result[gi].macros.indices {
                result[gi].macros[mi].enabled = false
                let m = result[gi].macros[mi]
                text += result[gi].name + " / " + m.name + "\n  triggers: " + m.triggers.map { $0.type }.joined(separator: ", ") + "\n"
                for c in m.conds where c.type == "script" { text += "  condition script: " + (c.p["script"] ?? "") + "\n" }
                for a in m.actions { walk(a, 1, &text) }
                text += "\n"
            }
        }
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        if let tv = scroll.documentView as? NSTextView { tv.string = text; tv.isEditable = false; tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular) }
        let al = NSAlert(); al.messageText = "Review before importing"
        al.informativeText = "Check what these macros run. They are imported disabled."
        al.accessoryView = scroll; al.addButton(withTitle: "Import Disabled"); al.addButton(withTitle: "Cancel")
        return al.runModal() == .alertFirstButtonReturn ? result : nil
    }
}
