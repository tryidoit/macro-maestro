import AppKit
import ApplicationServices
import Combine

/// Live Accessibility / Input Monitoring status. Polls once a second so the UI
/// updates the moment access is granted, and starts the typed-string tap by itself.
@MainActor
final class PermState: ObservableObject {
    static let shared = PermState()
    @Published var ax = AXIsProcessTrusted()
    @Published var listen = CGPreflightListenEventAccess()
    private var lastRetry = Date.distantPast

    private init() {
        let t = Timer(timeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in PermState.shared.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    var allGranted: Bool { ax && listen }

    func refresh() {
        let a = AXIsProcessTrusted()
        let active = Store.shared.tapActive
        let l = active || CGPreflightListenEventAccess()
        if a != ax { ax = a }
        if l != listen { listen = l }
        if l && !active && Date().timeIntervalSince(lastRetry) > 5 {
            lastRetry = Date()
            TriggerManager.shared.retryTap()
        }
    }
}

enum Perms {
    static let bundleID = "com.tryidoit.macromaestro"

    @MainActor static func open(_ pane: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) { NSWorkspace.shared.open(u) }
    }

    /// Shows the system permission prompts for whatever is missing, then opens the right Settings pane.
    @MainActor static func requestAll() {
        let s = PermState.shared
        s.refresh()
        if !s.ax {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        if !s.listen { _ = CGRequestListenEventAccess() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let p = PermState.shared
            p.refresh()
            if !p.ax { open("Privacy_Accessibility") } else if !p.listen { open("Privacy_ListenEvent") }
        }
    }

    /// Clears stale grants (left over from older builds of this app) and asks again.
    @MainActor static func resetAndRequest() {
        for svc in ["Accessibility", "ListenEvent", "PostEvent"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", svc, bundleID]
            try? p.run()
            p.waitUntilExit()
        }
        PermState.shared.refresh()
        requestAll()
    }

    /// macOS only applies a new Input Monitoring grant to processes started afterwards.
    @MainActor static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n '" + Bundle.main.bundlePath + "'"]
        try? p.run()
        NSApp.terminate(nil)
    }
}
