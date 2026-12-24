import AppKit
import ApplicationServices
import Vision
import UserNotifications
import Network

struct ActionError: Error { let msg: String; init(_ m: String) { msg = m } }

enum Keys {
    static let cmd = 0x100000, shift = 0x20000, opt = 0x80000, ctrl = 0x40000
    static let mask = cmd | shift | opt | ctrl
    static let fnCodes: Set<Int> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    static func hotKeyOK(_ mods: Int, _ code: Int) -> Bool { true }
    static let names: [Int: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"Space",50:"`",51:"⌫",53:"⎋",64:"F17",65:"Pad .",67:"Pad *",69:"Pad +",71:"Pad Clear",75:"Pad /",76:"Pad ↩",78:"Pad -",79:"F18",80:"F19",81:"Pad =",82:"Pad 0",83:"Pad 1",84:"Pad 2",85:"Pad 3",86:"Pad 4",87:"Pad 5",88:"Pad 6",89:"Pad 7",90:"F20",91:"Pad 8",92:"Pad 9",96:"F5",97:"F6",98:"F7",99:"F3",100:"F8",101:"F9",103:"F11",105:"F13",106:"F16",107:"F14",109:"F10",111:"F12",113:"F15",114:"Help",115:"Home",116:"⇞",117:"⌦",118:"F4",119:"End",120:"F2",121:"⇟",122:"F1",123:"←",124:"→",125:"↓",126:"↑"]
    static func make(_ mods: Int, _ code: Int) -> String { "\(mods)|\(code)" }
    static func parse(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: "|")
        // Out-of-range values would trap in CGKeyCode / UInt conversions.
        guard p.count == 2, let m = Int(p[0]), let c = Int(p[1]), m >= 0, m <= 0xFFFFFF, c >= 0, c <= 127 else { return nil }
        return (m, c)
    }
    static func display(_ s: String) -> String {
        guard let mc = parse(s) else { return "" }
        var o = ""
        if mc.0 & ctrl != 0 { o += "⌃" }
        if mc.0 & opt != 0 { o += "⌥" }
        if mc.0 & shift != 0 { o += "⇧" }
        if mc.0 & cmd != 0 { o += "⌘" }
        return o + (names[mc.1] ?? "Key \(mc.1)")
    }
    static func mods(_ f: NSEvent.ModifierFlags) -> Int { Int(f.intersection(.deviceIndependentFlagsMask).rawValue) & mask }
}

@MainActor
enum Clip {
    static var skip = -1
    static func own() { skip = NSPasteboard.general.changeCount }
}

final class Box { var d = Data() }

final class ProcBox: @unchecked Sendable {
    private let lock = NSLock()
    private var proc: Process?
    private var stopped = false
    func attach(_ p: Process) {
        lock.lock(); proc = p; let s = stopped; lock.unlock()
        if s { stop(p) }
    }
    func cancel() {
        lock.lock(); stopped = true; let p = proc; lock.unlock()
        if let p { stop(p) }
    }
    private func stop(_ p: Process) {
        guard p.isRunning else { return }
        let k = Process()
        // Collect the whole tree first: once a parent dies its children are re-parented.
        k.executableURL = URL(fileURLWithPath: "/bin/sh")
        k.arguments = ["-c", "t() { for c in $(/usr/bin/pgrep -P $1); do t $c; echo $c; done; }; kill -TERM $(t $1) $1 2>/dev/null", "sh", String(p.processIdentifier)]
        try? k.run(); k.waitUntilExit()
        p.terminate()
    }
}

@MainActor
enum Sys {
    static let marker: Int64 = 0x4D4D4D4D
    nonisolated static let markerValue: Int64 = 0x4D4D4D4D
    static var prevApp: NSRunningApplication?
    static var online = true
    static var big: NSPanel?
    static var frontApp: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }
    static var mouseLoc: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    static var clip: String { NSPasteboard.general.string(forType: .string) ?? "" }
    static func asq(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }

    // MARK: keyboard
    static func key(_ code: Int, _ mods: Int = 0, down: Bool) {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down) else { return }
        e.flags = CGEventFlags(rawValue: UInt64(mods))
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }
    static func tap(_ code: Int, _ mods: Int = 0) async {
        key(code, mods, down: true)
        try? await Task.sleep(nanoseconds: 2_000_000)
        key(code, mods, down: false)
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    /// Locks at once through the login framework. False if unavailable, so the caller can fall back.
    static func lockNow() -> Bool {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY), let s = dlsym(h, "SACLockScreenImmediate") else { return false }
        typealias Lock = @convention(c) () -> Int32
        return unsafeBitCast(s, to: Lock.self)() == 0
    }
    static func settle() async {
        for _ in 0..<240 {
            let f = CGEventSource.flagsState(.combinedSessionState)
            if Int(f.rawValue) & Keys.mask == 0 { return }
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
    }
    static func type(_ s: String, delay: Int = 0) async {
        let src = CGEventSource(stateID: .hidSystemState)
        var n = 0
        for ch in s {
            if Task.isCancelled { return }
            if ch == "\n" || ch == "\r" { await tap(36); continue }
            if ch == "\t" { await tap(48); continue }
            let u = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                e.flags = CGEventFlags(rawValue: 0)
                e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                e.setIntegerValueField(.eventSourceUserData, value: marker)
                e.post(tap: .cghidEventTap)
            }
            n += 1
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
            else if n % 8 == 0 { try? await Task.sleep(nanoseconds: 3_000_000) }
        }
    }

    // MARK: clipboard
    static func setClip(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(s, forType: .string); Clip.own()
    }
    static func paste(_ s: String) async {
        let pb = NSPasteboard.general
        var saved: [[NSPasteboard.PasteboardType: Data]] = []
        for it in pb.pasteboardItems ?? [] {
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in it.types { if let v = it.data(forType: t) { d[t] = v } }
            saved.append(d)
        }
        setClip(s)
        await settle()
        await tap(9, Keys.cmd)
        try? await Task.sleep(nanoseconds: 450_000_000)
        pb.clearContents()
        for d in saved {
            let it = NSPasteboardItem()
            for (t, v) in d { it.setData(v, forType: t) }
            pb.writeObjects([it])
        }
        Clip.own()
    }

    // MARK: mouse
    static func post(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton, _ n: Int) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: b) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }
    static func click(_ p: CGPoint, button: Int, count: Int) {
        let d: CGEventType = button == 1 ? .rightMouseDown : button == 2 ? .otherMouseDown : .leftMouseDown
        let u: CGEventType = button == 1 ? .rightMouseUp : button == 2 ? .otherMouseUp : .leftMouseUp
        let b: CGMouseButton = button == 1 ? .right : button == 2 ? .center : .left
        post(.mouseMoved, p, b, 0)
        for i in 1...max(1, count) { post(d, p, b, i); post(u, p, b, i) }
    }
    static func drag(_ a: CGPoint, _ b: CGPoint) async {
        post(.mouseMoved, a, .left, 0)
        post(.leftMouseDown, a, .left, 1)
        for i in 1...12 {
            let t = CGFloat(i) / 12
            post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), .left, 1)
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        post(.leftMouseUp, b, .left, 1)
    }
    static func scroll(_ dx: Int, _ dy: Int) {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(clamping: dy), wheel2: Int32(clamping: dx), wheel3: 0)
        e?.post(tap: .cghidEventTap)
    }

    // MARK: windows (Accessibility)
    static func frontWindow() -> AXUIElement? {
        guard let app = frontApp else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &v) == .success, let w = v { return (w as! AXUIElement) }
        if AXUIElementCopyAttributeValue(el, kAXMainWindowAttribute as CFString, &v) == .success, let w = v { return (w as! AXUIElement) }
        return nil
    }
    static func winFrame(_ w: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success,
              let pvv = pv, let svv = sv else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pvv as! AXValue, .cgPoint, &p)
        AXValueGetValue(svv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
    static func setWinFrame(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin, s = r.size
        if let sv = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv) }
        if let pv = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv) }
        if let sv = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv) }
    }
    static func screens() -> [(full: CGRect, vis: CGRect)] {
        let H = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map {
            let f = $0.frame, v = $0.visibleFrame
            return (CGRect(x: f.minX, y: H - f.maxY, width: f.width, height: f.height),
                    CGRect(x: v.minX, y: H - v.maxY, width: v.width, height: v.height))
        }
    }
    static func areaRect(_ name: String, _ v: CGRect, _ cur: CGRect, _ custom: CGRect) -> CGRect {
        let w = v.width, h = v.height, x = v.minX, y = v.minY
        switch name {
        case "Left Half": return CGRect(x: x, y: y, width: w / 2, height: h)
        case "Right Half": return CGRect(x: x + w / 2, y: y, width: w / 2, height: h)
        case "Top Half": return CGRect(x: x, y: y, width: w, height: h / 2)
        case "Bottom Half": return CGRect(x: x, y: y + h / 2, width: w, height: h / 2)
        case "Top Left": return CGRect(x: x, y: y, width: w / 2, height: h / 2)
        case "Top Right": return CGRect(x: x + w / 2, y: y, width: w / 2, height: h / 2)
        case "Bottom Left": return CGRect(x: x, y: y + h / 2, width: w / 2, height: h / 2)
        case "Bottom Right": return CGRect(x: x + w / 2, y: y + h / 2, width: w / 2, height: h / 2)
        case "Left Third": return CGRect(x: x, y: y, width: w / 3, height: h)
        case "Center Third": return CGRect(x: x + w / 3, y: y, width: w / 3, height: h)
        case "Right Third": return CGRect(x: x + 2 * w / 3, y: y, width: w / 3, height: h)
        case "Left Two Thirds": return CGRect(x: x, y: y, width: 2 * w / 3, height: h)
        case "Right Two Thirds": return CGRect(x: x + w / 3, y: y, width: 2 * w / 3, height: h)
        case "Maximize": return v
        case "Center": return CGRect(x: x + (w - cur.width) / 2, y: y + (h - cur.height) / 2, width: cur.width, height: cur.height)
        default: return CGRect(x: x + custom.minX, y: y + custom.minY, width: custom.width, height: custom.height)
        }
    }
    static func windowTitle() -> String {
        guard let w = frontWindow() else { return "" }
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &v) == .success, let s = v as? String { return s }
        return ""
    }

    // MARK: processes
    static func run(_ exe: String, _ args: [String], env: [String: String] = [:], stdin: String? = nil) async -> (String, String, Int32) {
        let box = ProcBox()
        return await withTaskCancellationHandler {
            await runCore(exe, args, env: env, stdin: stdin, box: box)
        } onCancel: { box.cancel() }
    }

    static func runCore(_ exe: String, _ args: [String], env: [String: String], stdin: String?, box: ProcBox) async -> (String, String, Int32) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                let id = UUID().uuidString
                let outP = NSTemporaryDirectory() + "mm-out-" + id, errP = NSTemporaryDirectory() + "mm-err-" + id
                fm.createFile(atPath: outP, contents: nil); fm.createFile(atPath: errP, contents: nil)
                defer { try? fm.removeItem(atPath: outP); try? fm.removeItem(atPath: errP) }
                guard let oh = FileHandle(forWritingAtPath: outP), let eh = FileHandle(forWritingAtPath: errP) else {
                    cont.resume(returning: ("", "Cannot create temporary files", -1)); return
                }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var e = ProcessInfo.processInfo.environment
                e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                for (k, v) in env { e[k] = v }
                p.environment = e
                let inp = Pipe()
                p.standardOutput = oh; p.standardError = eh; p.standardInput = inp
                do { try p.run() } catch { cont.resume(returning: ("", error.localizedDescription, -1)); return }
                box.attach(p)
                if let s = stdin { inp.fileHandleForWriting.write(Data(s.utf8)) }
                try? inp.fileHandleForWriting.close()
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 600, execute: killer)
                p.waitUntilExit()
                killer.cancel()
                try? oh.close(); try? eh.close()
                let od = (try? Data(contentsOf: URL(fileURLWithPath: outP))) ?? Data()
                let ed = (try? Data(contentsOf: URL(fileURLWithPath: errP))) ?? Data()
                cont.resume(returning: (String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self), p.terminationStatus))
            }
        }
    }
    static func osa(_ script: String, js: Bool = false, env: [String: String] = [:]) async -> (String, String, Int32) {
        await run("/usr/bin/osascript", (js ? ["-l", "JavaScript"] : []) + ["-e", script], env: env)
    }
    /// True if `name` is the app's display name, bundle ID or .app file name.
    static func matches(_ a: NSRunningApplication, _ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return [a.localizedName, a.bundleIdentifier, a.bundleURL?.deletingPathExtension().lastPathComponent]
            .contains { $0?.caseInsensitiveCompare(n) == .orderedSame }
    }

    // MARK: apps
    static func running(_ name: String) -> NSRunningApplication? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return nil }
        return NSWorkspace.shared.runningApplications.first { matches($0, n) }
    }
    static func appURL(_ name: String) -> URL? {
        let n = expand(name.trimmingCharacters(in: .whitespaces))
        if n.hasPrefix("/") { return URL(fileURLWithPath: n) }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: n) { return u }
        let nm = n.hasSuffix(".app") ? n : n + ".app"
        for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", expand("~/Applications")] {
            let u = URL(fileURLWithPath: d).appendingPathComponent(nm)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }
    static func focus(_ r: NSRunningApplication) {
        r.activate(options: [.activateAllWindows])
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !r.isActive && !r.isTerminated, let u = r.bundleURL {
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
                NSWorkspace.shared.openApplication(at: u, configuration: cfg) { _, _ in }
            }
        }
    }

    static func activate(_ name: String) async throws {
        if let r = running(name) { focus(r); return }
        guard let u = appURL(name) else { throw ActionError("Application not found: \(name)") }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: cfg)
    }
    static func open(_ t: String, app: String = "") {
        let u: URL = (t.contains("://") || t.hasPrefix("mailto:")) ? (URL(string: t) ?? URL(string: t.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed.union(.urlPathAllowed).union(CharacterSet(charactersIn: "#%"))) ?? "") ?? URL(fileURLWithPath: expand(t))) : URL(fileURLWithPath: expand(t))
        if !app.isEmpty, let a = appURL(app) {
            NSWorkspace.shared.open([u], withApplicationAt: a, configuration: NSWorkspace.OpenConfiguration())
        } else { NSWorkspace.shared.open(u) }
    }

    // MARK: UI helpers
    static func modal<T>(_ f: () -> T) -> T {
        let prev = frontApp
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        let r = f()
        if let p = prev, p != NSRunningApplication.current { focus(p) }
        return r
    }
    static func alert(_ title: String, _ msg: String) {
        modal {
            let a = NSAlert(); a.messageText = title; a.informativeText = msg
            a.addButton(withTitle: "OK"); a.runModal()
        }
    }
    static func notify(_ title: String, _ body: String = "", sound: Bool = false) {
        let c = UNMutableNotificationContent(); c.title = title; c.body = body
        if sound { c.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    static func largeType(_ text: String, seconds: Double = 2.5) {
        big?.close()
        let tf = NSTextField(wrappingLabelWithString: text)
        tf.font = .systemFont(ofSize: 56, weight: .semibold); tf.textColor = .white; tf.alignment = .center
        tf.preferredMaxLayoutWidth = 900
        let size = tf.fittingSize
        let pad: CGFloat = 40
        let rect = NSRect(x: 0, y: 0, width: size.width + pad * 2, height: size.height + pad * 2)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.level = .screenSaver; p.hasShadow = true; p.isReleasedWhenClosed = false
        let v = NSView(frame: rect); v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor; v.layer?.cornerRadius = 18
        tf.frame = NSRect(x: pad, y: pad, width: size.width, height: size.height); v.addSubview(tf)
        p.contentView = v; p.center(); p.orderFrontRegardless(); big = p
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak p] in p?.close() }
    }
    static func ocr(_ img: NSImage) async -> String {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        return await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate
                try? VNImageRequestHandler(cgImage: cg).perform([req])
                let t = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                cont.resume(returning: t)
            }
        }
    }
}
