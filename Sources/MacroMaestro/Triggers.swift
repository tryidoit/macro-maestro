import AppKit
import Carbon.HIToolbox
import Combine
import Network

private let kMarker: Int64 = 0x4D4D4D4D

// MARK: global hot keys (Carbon)
@MainActor
final class HotKeys {
    static let shared = HotKeys()
    private var refs: [EventHotKeyRef] = []
    private var pressed: [UInt32: () -> Void] = [:]
    private var released: [UInt32: () -> Void] = [:]
    private var next: UInt32 = 1
    private var installed = false

    private func install() {
        guard !installed else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            let rel = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated { HotKeys.shared.fire(id, rel) }
            return noErr
        }, 2, &specs, nil, nil)
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll(); pressed.removeAll(); released.removeAll()
    }

    @discardableResult
    func register(mods: Int, code: Int, onRelease: Bool, _ handler: @escaping () -> Void) -> Bool {
        install()
        var cm: UInt32 = 0
        if mods & Keys.cmd != 0 { cm |= UInt32(cmdKey) }
        if mods & Keys.shift != 0 { cm |= UInt32(shiftKey) }
        if mods & Keys.opt != 0 { cm |= UInt32(optionKey) }
        if mods & Keys.ctrl != 0 { cm |= UInt32(controlKey) }
        var ref: EventHotKeyRef?
        let id = next; next += 1
        let st = RegisterEventHotKey(UInt32(code), cm, EventHotKeyID(signature: OSType(0x4D4D4D4D), id: id), GetApplicationEventTarget(), 0, &ref)
        guard st == noErr, let ref else { return false }
        refs.append(ref)
        if onRelease { released[id] = handler } else { pressed[id] = handler }
        return true
    }

    func fire(_ id: UInt32, _ rel: Bool) { (rel ? released[id] : pressed[id])?() }
}

// MARK: typed-string event tap
private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ ref: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        DispatchQueue.main.async { MainActor.assumeIsolated { TriggerManager.shared.reenableTap() } }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown, event.getIntegerValueField(.eventSourceUserData) != kMarker else { return Unmanaged.passUnretained(event) }
    var chars = [UniChar](repeating: 0, count: 8)
    var len = 0
    event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &chars)
    let s = String(utf16CodeUnits: chars, count: len)
    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let flags = Int(event.flags.rawValue)
    DispatchQueue.main.async { MainActor.assumeIsolated { TriggerManager.shared.typed(s, code, flags) } }
    return Unmanaged.passUnretained(event)
}

// MARK: trigger manager
@MainActor
final class TriggerManager {
    static let shared = TriggerManager()

    private var timers: [Timer] = []
    private var typedList: [(text: String, del: Bool, nocase: Bool, id: UUID)] = []
    private var buffer = ""
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var rebuildItem: DispatchWorkItem?
    private var started = false
    private var lastClip = NSPasteboard.general.changeCount
    private var firedMinute = ""
    private var folderState: [String: String] = [:]
    private var idleFired = Set<UUID>()
    private var current: NSRunningApplication?
    private var bag = Set<AnyCancellable>()
    private var warned = Set<String>()
    var hotTargets: [String: [UUID]] = [:]

    // MARK: lifecycle
    func start() {
        guard !started else { return }
        started = true
        observe()
        Store.shared.$paused.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }.store(in: &bag)
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { TriggerManager.shared.rebuildSoon() } }
        }
        let mon = NWPathMonitor()
        mon.pathUpdateHandler = { p in DispatchQueue.main.async { MainActor.assumeIsolated { Sys.online = p.status == .satisfied } } }
        mon.start(queue: DispatchQueue.global(qos: .utility))
        let pt = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { TriggerManager.shared.pollClipboard() } }
        RunLoop.main.add(pt, forMode: .common)
        current = Sys.frontApp
        rebuild()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.fire("system", "") { $0.p["event"] == "Engine Launch" } }
    }

    func rebuildSoon() {
        guard started else { return }
        rebuildItem?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rebuild() } }
        rebuildItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    // MARK: scope
    func allows(_ g: MacroGroup, _ app: NSRunningApplication?) -> Bool {
        if g.mode == "always" || g.apps.isEmpty { return true }
        let hit = app.map { a in
            g.apps.contains { $0.caseInsensitiveCompare(a.localizedName ?? "\u{0}") == .orderedSame || $0.caseInsensitiveCompare(a.bundleIdentifier ?? "\u{0}") == .orderedSame }
        } ?? false
        return g.mode == "only" ? hit : !hit
    }

    func paletteMacros(group: String) -> [(g: MacroGroup, m: Macro)] {
        var out: [(MacroGroup, Macro)] = []
        var all: [(MacroGroup, Macro)] = []
        for g in Store.shared.groups where g.enabled {
            if !group.isEmpty && g.name.caseInsensitiveCompare(group) != .orderedSame { continue }
            for m in g.macros where m.enabled {
                all.append((g, m))
                if m.triggers.contains(where: { $0.type == "palette" }) { out.append((g, m)) }
            }
        }
        return (out.isEmpty ? all : out).map { (g: $0.0, m: $0.1) }
    }

    func statusMacros() -> [(g: MacroGroup, m: Macro)] {
        var out: [(g: MacroGroup, m: Macro)] = []
        for g in Store.shared.groups where g.enabled && allows(g, Sys.frontApp) {
            for m in g.macros where m.enabled && m.triggers.contains(where: { $0.type == "statusMenu" }) { out.append((g, m)) }
        }
        return out
    }

    // MARK: firing
    func fireMacro(_ id: UUID, _ value: String, queue: Bool = false) {
        let st = Store.shared
        guard let l = st.locate(id) else { return }
        let g = st.groups[l.0]
        guard g.enabled, allows(g, Sys.frontApp) else { return }
        Engine.shared.run(g.macros[l.1], trigger: value, queue: queue)
    }

    func fire(_ type: String, _ value: String, where match: (Trigger) -> Bool = { _ in true }) {
        let front = Sys.frontApp
        for g in Store.shared.groups where g.enabled && allows(g, front) {
            for m in g.macros where m.enabled {
                if m.triggers.contains(where: { $0.type == type && match($0) }) { Engine.shared.run(m, trigger: value, queue: type == "system") }
            }
        }
    }

    // MARK: rebuild
    /// True only while a text box or shortcut recorder in Macro Maestro has the keyboard. Being the active app
    /// is not enough: it stays active after its window closes, and the key then typed a number elsewhere.
    private var typingHere: Bool {
        guard NSApp.isActive, let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is NSText || (r as? RecorderView)?.recording == true
    }
    private var wasTyping = false

    func rebuildHotkeys() {
        let hk = HotKeys.shared
        var targets: [String: [UUID]] = [:]
        var adds: [(key: String, mods: Int, code: Int, release: Bool, label: String, name: String)] = []
        defer { apply(targets, adds) }
        let st = Store.shared
        guard !st.paused else { return }
        let front = Sys.frontApp
        for g in st.groups where g.enabled && allows(g, front) {
            for m in g.macros where m.enabled {
                for t in m.triggers where t.type == "hotkey" {
                    guard let k = Keys.parse(t.p["key"] ?? "") else { continue }
                    guard Keys.hotKeyOK(k.0, k.1) else {
                        if warned.insert("nomod" + m.name).inserted { st.addLog(m.name, "Hot key " + Keys.display(t.p["key"] ?? "") + " needs Cmd, Ctrl or Option (or a function key), so it was not registered", true) }
                        continue
                    }
                    if !(k.0 & (Keys.cmd | Keys.ctrl | Keys.opt) != 0 || Keys.fnCodes.contains(k.1)) {
                        if typingHere { continue }
                        if warned.insert("bare" + m.name).inserted { st.addLog(m.name, "Hot key " + Keys.display(t.p["key"] ?? "") + " has no modifier, so it works in every app and blocks that key while macros run (use Pause to type it)", false) }
                    }
                    let id = m.id, label = Keys.display(t.p["key"] ?? "")
                    let hkey = String(k.0) + "|" + String(k.1) + "|" + (t.p["event"] ?? "")
                    if targets[hkey] != nil { targets[hkey]?.append(id); continue }
                    targets[hkey] = [id]
                    adds.append((hkey, k.0, k.1, t.p["event"] == "Released", label, m.name))
                }
            }
        }
    }

    private var registered = Set<String>()
    private func apply(_ targets: [String: [UUID]], _ adds: [(key: String, mods: Int, code: Int, release: Bool, label: String, name: String)]) {
        hotTargets = targets
        let wanted = Set(targets.keys)
        if wanted == registered { return }
        let hk = HotKeys.shared
        hk.unregisterAll(); registered = wanted
        for a in adds {
            let hkey = a.key, label = a.label
            let ok = hk.register(mods: a.mods, code: a.code, onRelease: a.release) {
                if NumberMenu.isOpen || ConfirmMenu.shielding { return }
                for i in TriggerManager.shared.hotTargets[hkey] ?? [] { TriggerManager.shared.fireMacro(i, label, queue: true) }
            }
            if !ok, warned.insert(label + a.name).inserted { Store.shared.addLog(a.name, "Hot key " + label + " is already in use by another macro or app", true) }
        }
    }

    func rebuild() {
        let st = Store.shared
        rebuildHotkeys()
        timers.forEach { $0.invalidate() }
        timers.removeAll()
        typedList.removeAll()
        var needTime = false, needFolder = false, needIdle = false
        if !st.paused {
            for g in st.groups where g.enabled {
                for m in g.macros where m.enabled {
                    for t in m.triggers {
                        switch t.type {
                        case "typed":
                            let s = t.p["text"] ?? ""
                            if !s.isEmpty { typedList.append((s, t.p["delete"] == "1", t.p["nocase"] == "1", m.id)) }
                        case "periodic":
                            let units: [String: Double] = ["Seconds": 1, "Minutes": 60, "Hours": 3600]
                            let unit: Double = units[t.p["unit"] ?? "Seconds"] ?? 1; let secs = max(1, (Double(t.p["every"] ?? "60") ?? 60) * unit)
                            let id = m.id
                            timers.append(Timer.scheduledTimer(withTimeInterval: secs, repeats: true) { _ in
                                MainActor.assumeIsolated { TriggerManager.shared.fireMacro(id, "") }
                            })
                        case "time": needTime = true
                        case "folder": needFolder = true
                        case "system": if t.p["event"] == "Idle For" { needIdle = true }
                        default: break
                        }
                    }
                }
            }
        }
        setTap(!typedList.isEmpty)
        if needTime { timers.append(Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in MainActor.assumeIsolated { TriggerManager.shared.checkTime() } }) }
        if needFolder { timers.append(Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in MainActor.assumeIsolated { TriggerManager.shared.checkFolders() } }) }
        if needIdle { timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { TriggerManager.shared.checkIdle() } }) }
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
    }

    // MARK: periodic checks
    private func checkTime() {
        let now = Date(), cal = Calendar.current
        let hm = String(format: "%02d:%02d", cal.component(.hour, from: now), cal.component(.minute, from: now))
        let key = "\(cal.ordinality(of: .day, in: .era, for: now) ?? 0)-\(hm)"
        guard key != firedMinute else { return }
        firedMinute = key
        let wd = cal.component(.weekday, from: now)
        fire("time", hm) { t in
            guard let a = Cond.mins(t.p["at"] ?? ""), let b = Cond.mins(hm) else { return false }
            return a == b && Cond.dayOK(t.p["days"] ?? "Every Day", wd)
        }
    }

    private func checkFolders() {
        let st = Store.shared
        var paths = Set<String>()
        for g in st.groups where g.enabled { for m in g.macros where m.enabled { for t in m.triggers where t.type == "folder" { paths.insert(Sys.expand(t.p["path"] ?? "")) } } }
        for p in paths where !p.isEmpty {
            let fm = FileManager.default
            let mod = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date
            let n = (try? fm.contentsOfDirectory(atPath: p).count) ?? 0
            let state = "\(mod?.timeIntervalSince1970 ?? 0)-\(n)"
            if let old = folderState[p], old != state { fire("folder", p) { Sys.expand($0.p["path"] ?? "") == p } }
            folderState[p] = state
        }
    }

    private func checkIdle() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let st = Store.shared
        for g in st.groups where g.enabled && allows(g, Sys.frontApp) {
            for m in g.macros where m.enabled {
                for t in m.triggers where t.type == "system" && t.p["event"] == "Idle For" {
                    let limit = Double(t.p["idle"] ?? "300") ?? 300
                    if idle >= limit { if !idleFired.contains(t.id) { idleFired.insert(t.id); Engine.shared.run(m, trigger: "\(Int(idle))") } }
                    else { idleFired.remove(t.id) }
                }
            }
        }
    }

    private func pollClipboard() {
        if typingHere != wasTyping { wasTyping = typingHere; rebuildHotkeys() }
        let pb = NSPasteboard.general
        let n = pb.changeCount
        guard n != lastClip else { return }
        lastClip = n
        if n == Clip.skip { return }
        let types = pb.types?.map { $0.rawValue } ?? []
        if types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType") || types.contains("org.nspasteboard.AutoGeneratedType") { return }
        guard let s = pb.string(forType: .string), !s.isEmpty else { return }
        let st = Store.shared
        st.clips.removeAll { $0.text == s }
        st.clips.insert(ClipItem(text: s), at: 0)
        let lim = max(10, UserDefaults.standard.object(forKey: "historyLimit") as? Int ?? 100)
        if st.clips.count > lim { st.clips.removeLast(st.clips.count - lim) }
        fire("clipboard", s)
    }

    // MARK: observers
    private func observe() {
        let ws = NSWorkspace.shared.notificationCenter
        func appEvent(_ name: Notification.Name, _ event: String) {
            ws.addObserver(forName: name, object: nil, queue: .main) { n in
                MainActor.assumeIsolated {
                    let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let tm = TriggerManager.shared
                    if event == "Activates", let app, app != NSRunningApplication.current {
                        if let c = tm.current, c != app { Sys.prevApp = c }
                        tm.current = app
                        tm.rebuildHotkeys()
                    }
                    let nm = app?.localizedName ?? ""
                    tm.fire("app", nm) { t in
                        guard t.p["event"] == event else { return false }
                        let want = (t.p["app"] ?? "").trimmingCharacters(in: .whitespaces)
                        guard !want.isEmpty, let app else { return want.isEmpty }
                        return want.caseInsensitiveCompare(app.localizedName ?? "\u{0}") == .orderedSame || want.caseInsensitiveCompare(app.bundleIdentifier ?? "\u{0}") == .orderedSame
                    }
                }
            }
        }
        appEvent(NSWorkspace.didLaunchApplicationNotification, "Launches")
        appEvent(NSWorkspace.didTerminateApplicationNotification, "Quits")
        appEvent(NSWorkspace.didActivateApplicationNotification, "Activates")
        appEvent(NSWorkspace.didDeactivateApplicationNotification, "Deactivates")

        func sysEvent(_ name: Notification.Name, _ event: String, center: NotificationCenter) {
            center.addObserver(forName: name, object: nil, queue: .main) { n in
                MainActor.assumeIsolated {
                    let v = (n.userInfo?["NSDevicePath"] as? String) ?? ""
                    TriggerManager.shared.fire("system", v) { $0.p["event"] == event }
                }
            }
        }
        sysEvent(NSWorkspace.didWakeNotification, "Wake", center: ws)
        sysEvent(NSWorkspace.willSleepNotification, "Sleep", center: ws)
        sysEvent(NSWorkspace.didMountNotification, "Volume Mounted", center: ws)
        sysEvent(NSWorkspace.didUnmountNotification, "Volume Unmounted", center: ws)
        sysEvent(NSApplication.didChangeScreenParametersNotification, "Display Layout Changed", center: NotificationCenter.default)
        let dc = DistributedNotificationCenter.default()
        sysEvent(Notification.Name("com.apple.screenIsLocked"), "Screen Locked", center: dc)
        sysEvent(Notification.Name("com.apple.screenIsUnlocked"), "Screen Unlocked", center: dc)
    }

    // MARK: typed strings
    private func setTap(_ on: Bool) {
        if !on {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
            if let s = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
            tap = nil; tapSource = nil; Store.shared.tapActive = false
            return
        }
        guard tap == nil else { return }
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: tapCallback, userInfo: nil) else {
            Store.shared.addLog("Typed String Triggers", "Cannot monitor typing. Allow Macro Maestro under Privacy & Security → Input Monitoring, then reopen it.", true)
            Store.shared.tapActive = false
            return
        }
        let s = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t; tapSource = s; Store.shared.tapActive = true
    }

    func reenableTap() { if let t = tap { CGEvent.tapEnable(tap: t, enable: true) } }
    func retryTap() { if tap == nil && !typedList.isEmpty { setTap(true) } }

    func typed(_ s: String, _ code: Int, _ flags: Int) {
        if NumberMenu.isOpen || ConfirmMenu.isOpen { buffer = String(); return }
        if flags & (Keys.cmd | Keys.ctrl) != 0 { buffer = ""; return }
        switch code {
        case 51: if !buffer.isEmpty { buffer.removeLast() }; return
        case 36, 48, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126: buffer = ""; return
        default: break
        }
        guard !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return }
        buffer += s
        if buffer.count > 80 { buffer.removeFirst(buffer.count - 80) }
        for e in typedList {
            let hit = e.nocase ? buffer.lowercased().hasSuffix(e.text.lowercased()) : buffer.hasSuffix(e.text)
            guard hit else { continue }
            buffer = ""
            let st = Store.shared
            guard let l = st.locate(e.id), allows(st.groups[l.0], Sys.frontApp) else { return }
            let m = st.groups[l.0].macros[l.1]
            let n = e.text.count, del = e.del, text = e.text
            Task { @MainActor in
                if del { for _ in 0..<n { await Sys.tap(51) } }
                Engine.shared.run(m, trigger: text)
            }
            return
        }
    }
}
