import AppKit
import ApplicationServices

/// Hides every app, then checks the screen and retries until nothing is left (or the time limit passes).
@MainActor
enum HideAll {
    private static func windows(_ app: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func flag(_ el: AXUIElement, _ name: String) -> Bool {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(el, name as CFString, &value)
        return value as? Bool ?? false
    }

    /// Process ids that still own a normal or floating window on screen.
    private static func onScreen() -> Set<pid_t> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var out = Set<pid_t>()
        for w in list {
            let layer = w[kCGWindowLayer as String] as? Int ?? -1
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 0
            let bounds = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            guard layer == 0 || layer == 3, alpha > 0.05, (bounds["Width"] ?? 0) > 60, (bounds["Height"] ?? 0) > 60 else { continue }
            if let p = w[kCGWindowOwnerPID as String] as? Int { out.insert(pid_t(p)) }
        }
        return out
    }

    // What the hide runs have put away since the last restore.
    private static var saved: [pid_t] = []
    private static var minimized: [AXUIElement] = []
    private static var fullScreen: [AXUIElement] = []
    private static var front: pid_t?

    /// Notes every app that is not hidden yet, front to back. Earlier entries stay while still hidden.
    private static func remember(_ me: pid_t) {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = list.compactMap { w -> pid_t? in
            guard (w[kCGWindowLayer as String] as? Int) == 0, let p = w[kCGWindowOwnerPID as String] as? Int else { return nil }
            return pid_t(p)
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
        let fresh = apps.filter { !$0.isHidden }.map { $0.processIdentifier }.sorted { (order.firstIndex(of: $0) ?? Int.max) < (order.firstIndex(of: $1) ?? Int.max) }
        let older = saved.filter { p in !fresh.contains(p) && apps.contains { $0.processIdentifier == p && $0.isHidden } }
        saved = fresh + older
        if let p = NSWorkspace.shared.frontmostApplication?.processIdentifier, order.contains(p) { front = p }
    }

    /// Brings back what was put away, keeping the front-to-back order. Returns the number of apps.
    static func restore() async -> Int {
        var count = 0
        for pid in saved.reversed() {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            app.unhide()
            count += 1
        }
        for w in minimized { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        for w in fullScreen { AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue) }
        for pid in saved.reversed() {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            Sys.focus(app)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        if let p = front, let app = NSRunningApplication(processIdentifier: p) { Sys.focus(app) }
        saved = []; minimized = []; fullScreen = []; front = nil
        return count
    }

    /// Apps that were still showing after 0.3 s on the last run, for the log.
    static var slow = Set<String>()

    /// Returns the names of anything still showing. Empty means everything is confirmed hidden.
    static func run(limit: Double = 1.5) async -> [String] {
        let start = ProcessInfo.processInfo.systemUptime
        let me = ProcessInfo.processInfo.processIdentifier
        remember(me)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        var clean = 0
        slow = []
        while true {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let shown = onScreen()
            var left: [String] = []
            for app in NSWorkspace.shared.runningApplications {
                let pid = app.processIdentifier
                let visible = shown.contains(pid)
                if pid == me {
                    if visible { NSApp.hide(nil); for w in NSApp.windows where w.isVisible && (w.level == .normal || w.level == .floating) { w.orderOut(nil) }; left.append("Macro Maestro") }
                    continue
                }
                guard visible || (app.activationPolicy == .regular && !app.isHidden) else { continue }
                app.hide()
                let el = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(el, 0.2)
                let open = windows(el).filter { !flag($0, kAXMinimizedAttribute) }
                if !visible && open.isEmpty { continue }
                left.append(app.localizedName ?? String(pid))
                // Hiding was not enough: full screen windows leave full screen, the rest get minimized.
                if elapsed > 0.12 {
                    AXUIElementSetAttributeValue(el, kAXHiddenAttribute as CFString, kCFBooleanTrue)
                    for w in open {
                        if flag(w, "AXFullScreen") { fullScreen.append(w); AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanFalse) }
                        else { minimized.append(w); AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
                    }
                }
            }
            if elapsed > 0.3 { slow.formUnion(left) }
            clean = left.isEmpty ? clean + 1 : 0
            if clean >= 2 || elapsed > limit { return left }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}
