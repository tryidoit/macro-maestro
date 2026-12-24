import SwiftUI
import AppKit

private func confirmTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ ref: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let swallow = MainActor.assumeIsolated { ConfirmMenu.handle(type, code, repeated) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Yes or no panel. Keypad Enter confirms, keypad 0 cancels. While open, those two keys reach nothing else.
@MainActor
enum ConfirmMenu {
    enum Choice { case confirm, cancel, restore }
    private static let enter = 76, zero = 82, dot = 65, ret = 36, esc = 53
    private static var dotOn = false
    static var isOpen = false
    private static var closedAt: TimeInterval = 0
    /// Also true for a moment after closing, so a hot key on Enter or 0 cannot fire from the same press.
    static var shielding: Bool { isOpen || ProcessInfo.processInfo.systemUptime - closedAt < 0.05 }
    static var keyStamp: UInt64 = 0
    private static var held = Set<Int>()
    private static var tap: CFMachPort?
    private static var panel: NSPanel?
    private static var built = String()
    private static var done: CheckedContinuation<Choice, Never>?
    private static var timeout: Task<Void, Never>?

    private static func ensureTap() -> Bool {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true); return true }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue))
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: confirmTap, userInfo: nil) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    private static func build(_ title: String, _ message: String, _ extra: String) -> NSPanel {
        let key = title + message + extra
        if let p = panel, built == key { return p }
        let view = NSHostingView(rootView: ConfirmView(title: title, message: message, extra: extra))
        let size = view.fittingSize
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.contentView = view
        p.setContentSize(size)
        panel = p
        built = key
        return p
    }

    /// Creates the key tap and draws the panel once, invisibly, so the first press is as fast as later ones.
    static func prewarm(_ title: String, _ extra: String) {
        _ = ensureTap()
        let p = build(title, String(), extra)
        p.alphaValue = 0
        p.orderFrontRegardless()
        p.displayIfNeeded()
        p.orderOut(nil)
        p.alphaValue = 1
    }

    static func ask(title: String, message: String, extra: String) async throws -> Choice {
        guard !isOpen else { return .cancel }
        let start = DispatchTime.now().uptimeNanoseconds
        guard ensureTap() else { throw ActionError("Confirm menu needs Accessibility permission for Macro Maestro") }
        let p = build(title, message, extra)
        dotOn = !extra.isEmpty
        let mouse = NSEvent.mouseLocation
        if let f = (NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.midY - p.frame.height / 2))
        }
        isOpen = true
        lamp("confirm", "confirm")
        keyStamp = 0
        p.orderFrontRegardless()
        p.displayIfNeeded()
        let shown = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        DispatchQueue.main.async { MainActor.assumeIsolated { Store.shared.addLog("Confirm menu", String(format: "Shown in %.1f ms", shown), false) } }
        timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled { finish(.cancel) }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done = $0 }
        } onCancel: {
            Task { @MainActor in finish(.cancel) }
        }
    }

    static func handle(_ type: CGEventType, _ code: Int, _ repeated: Bool) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        // Return and Esc count only while the panel is open (or to swallow their own release).
        let extra = (code == ret || code == esc) && (isOpen || held.contains(code))
        guard code == enter || code == zero || extra || (code == dot && (dotOn || held.contains(dot))) else { return false }
        if type == .keyUp { return held.remove(code) != nil }
        if repeated { return isOpen || held.contains(code) }
        held.remove(code)
        guard isOpen else { return false }
        held.insert(code)
        keyStamp = DispatchTime.now().uptimeNanoseconds
        finish(code == enter || code == ret ? .confirm : code == dot ? .restore : .cancel)   // acts on the press, the release is still swallowed
        return true
    }

    private static func finish(_ choice: Choice) {
        guard isOpen else { return }
        isOpen = false
        lamp("confirm", "")
        closedAt = ProcessInfo.processInfo.systemUptime
        timeout?.cancel()
        panel?.orderOut(nil)
        done?.resume(returning: choice); done = nil
    }
}

struct ConfirmView: View {
    let title: String
    let message: String
    let extra: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 30, weight: .semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 64, height: 64).background(Color.accentColor.opacity(0.15), in: Circle())
            Text(title).font(.title2.bold())
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                button("0", "Cancel", Color.primary.opacity(0.10), Color.primary)
                button("Enter", "Confirm", Color.accentColor, Color.white)
            }
            if !extra.isEmpty { button(".", extra, Color.primary.opacity(0.10), Color.primary) }
        }
        .padding(28)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
        .fixedSize()
    }

    private func button(_ key: String, _ label: String, _ fill: Color, _ text: Color) -> some View {
        HStack(spacing: 8) {
            Text(key).font(.system(size: 11, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(text.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            Text(label).font(.body.weight(.semibold))
        }
        .foregroundStyle(text)
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(fill, in: RoundedRectangle(cornerRadius: 10))
    }
}
