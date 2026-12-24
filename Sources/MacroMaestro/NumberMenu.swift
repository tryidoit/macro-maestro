import SwiftUI
import AppKit

private let digitKeys: [Int: Int] = [83:1, 84:2, 85:3, 86:4, 87:5, 88:6, 89:7, 91:8, 92:9,
                                     18:1, 19:2, 20:3, 21:4, 23:5, 22:6, 26:7, 28:8, 25:9]
private let padKeys: Set<Int> = [65, 67, 69, 71, 75, 76, 78, 81, 82]

private let modeKeys: [Int: String] = [65: ".", 69: "+", 67: "*"]

@MainActor
final class MenuState: ObservableObject {
    @Published var mode = String()
}

private func menuTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ ref: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let command = event.flags.contains(.maskCommand)
    let swallow = MainActor.assumeIsolated { NumberMenu.handle(type, code, repeated, command) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// On-screen numbered menu. While it is open, number and keypad keys reach nothing else.
@MainActor
enum NumberMenu {
    static var isOpen = false
    /// Keys whose press the menu swallowed. Only their releases are swallowed too.
    private static var held = Set<Int>()
    private static var modes: [String: String] = [:]
    private static var state = MenuState()
    private static var panel: NSPanel?
    private static var tap: CFMachPort?
    private static var source: CFRunLoopSource?
    private static var done: CheckedContinuation<String?, Never>?
    private static var items: [String] = []
    private static var picked: (code: Int, value: String?)?
    private static var timeout: Task<Void, Never>?

    static func choose(title: String, items list: [String], modes lines: [String] = []) async throws -> String? {
        guard !isOpen else { return nil }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue))
        guard let t = tap ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: menuTap, userInfo: nil) else {
            throw ActionError("Number Menu needs Accessibility permission for Macro Maestro")
        }
        isOpen = true
        held.removeAll()
        items = Array(list.prefix(9))
        picked = nil
        state = MenuState()
        modes = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2 { modes[parts[0]] = parts[1] }
        }
        if tap == nil {
            tap = t
            source = CFMachPortCreateRunLoopSource(nil, t, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: t, enable: true)
        show(title)
        lamp("number", "number:" + String(items.count))
        armTimeout()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done = $0 }
        } onCancel: {
            Task { @MainActor in finish(nil) }
        }
    }

    private static func armTimeout() {
        timeout?.cancel()
        timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled { finish(nil) }
        }
    }

    static func handle(_ type: CGEventType, _ code: Int, _ repeated: Bool, _ command: Bool) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        guard isOpen, !command else { return false }
        let n = digitKeys[code]
        guard n != nil || padKeys.contains(code) || code == 53 || code == 36 else { return false }
        // The key that opened the menu is still down. macOS must see its release, or it treats the
        // next press as the same held key: the hot key does not fire and the number gets typed.
        if type == .keyDown { if !repeated { held.insert(code) } }
        else if held.remove(code) == nil { return false }
        if type == .keyDown, !repeated, picked == nil {
            armTimeout()
            if code == 53 || code == 82 { picked = (code, nil) }
            else if let key = modeKeys[code], modes[key] != nil {
                let double = key + key
                if state.mode == key { state.mode = modes[double] != nil ? double : String() }
                else if state.mode == double { state.mode = String() }
                else { state.mode = key }
            }
            else if code == 36 || code == 76 {
                if state.mode.isEmpty, let row = items.first(where: { $0.hasSuffix("\t" + "best") }) { picked = (code, value(row)) }
            }
            else if let n, n <= items.count {
                let v = value(items[n - 1])
                picked = (code, state.mode.isEmpty ? v : state.mode + "|" + v)
            }
        }
        if type == .keyDown, picked == nil { lamp("number", (state.mode.isEmpty ? "number:" : "number-mode:") + String(items.count)) }
        if picked != nil { panel?.orderOut(nil) }   // vanish on press, not on release
        // close on release, so the held key cannot trigger anything afterwards
        if type == .keyUp, let p = picked, p.code == code {
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(p.value) } }
        }
        return true
    }

    private static func value(_ row: String) -> String { row.components(separatedBy: "\t")[0] }

    private static func finish(_ value: String?) {
        guard isOpen else { return }
        isOpen = false
        lamp("number", "")
        timeout?.cancel()
        // The tap stays in place; handle() passes every key through while the menu is closed.
        panel?.orderOut(nil); panel?.contentView = nil
        TriggerManager.shared.rebuildHotkeys()
        done?.resume(returning: value); done = nil
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        panel = p
        return p
    }

    /// Builds the window and lays out a menu once at launch, so the first key press is not slow.
    static func prewarm() {
        _ = makePanel()
        _ = NSHostingView(rootView: NumberMenuView(title: " ", items: ["a\tOpen\tbest"], modes: [".": "a"], state: state)).fittingSize
    }

    private static func show(_ title: String) {
        let view = NSHostingView(rootView: NumberMenuView(title: title, items: items, modes: modes, state: state))
        let size = view.fittingSize
        let p = panel ?? makePanel()
        p.contentView = view
        p.setContentSize(size)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let f = screen?.visibleFrame { p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2)) }
        p.orderFrontRegardless()
        panel = p
    }
}

struct NumberMenuView: View {
    let title: String
    let items: [String]
    let modes: [String: String]
    @ObservedObject var state: MenuState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(state.mode.isEmpty ? title : (modes[state.mode] ?? title) + ": press a number")
                .font(.headline)
                .foregroundStyle(state.mode.isEmpty ? Color.primary : Color.accentColor)
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in row(i, item.components(separatedBy: "\t")) }
            legend
        }
        .padding(20)
        .frame(minWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .fixedSize()
    }

    @ViewBuilder private var legend: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                hint("1-9", modes.isEmpty ? "Choose" : "Open account")
                if !modes.isEmpty { hint("Enter", "Open best") }
                hint("0", "Cancel")
            }
            if !modes.isEmpty {
                Text("Or press one of these first, then a number:").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    hint(".", "Quit")
                    hint("+", "Open only this")
                    hint("*", "5h limit on/off")
                    hint("**", "Week limit on/off")
                }
            }
        }
        .font(.system(size: 9))
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key).font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 4)
                .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
            Text(label)
        }
    }

    private func row(_ i: Int, _ parts: [String]) -> some View {
        let status = parts.count > 1 ? parts[1] : String()
        let flag = parts.count > 2 ? parts[2] : String()
        let limited = flag == "limited"
        return HStack(spacing: 12) {
            Text(String(i + 1)).font(.title2.bold().monospaced())
                .frame(width: 34, height: 34)
                .background((limited ? Color.gray : Color.accentColor).opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(parts[0]).font(.title3).opacity(limited ? 0.45 : 1)
                if !status.isEmpty {
                    HStack(spacing: 5) {
                        Circle().fill(status.hasPrefix("Open") ? Color.green : Color.gray).frame(width: 7, height: 7)
                        Text(status).font(.caption).foregroundStyle(limited ? Color.red : Color.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            if flag == "best" { Text("⏎").font(.title3).foregroundStyle(Color.accentColor) }
        }
    }
}

// Numpad Lights: report which menu is open
func lamp(_ source: String, _ state: String) {
    DistributedNotificationCenter.default().postNotificationName(.init("numpad.lights"), object: source + "=" + state, userInfo: nil, deliverImmediately: true)
}
