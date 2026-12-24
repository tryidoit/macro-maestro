import SwiftUI
import AppKit
import ApplicationServices
import Combine
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate?
    var mainWindow: NSWindow?
    private var awake: NSObjectProtocol?
    var settingsWindow: NSWindow?
    var status: NSStatusItem?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        AppDelegate.shared = self
        buildMenu()
        setupStatus()
        applyIconPrefs()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyIconPrefs() }.store(in: &bag)
        UNUserNotificationCenter.current().delegate = NotifDelegate.shared
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        _ = Store.shared
        _ = PermState.shared
        MMServer.shared.start()
        TriggerManager.shared.start()
        // App Nap would delay hot keys and timers while the app sits in the background.
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Hot keys must respond immediately")
        NumberMenu.prewarm()
        ConfirmMenu.prewarm("Lock and hide windows?", "Unhide windows")
        Store.shared.$paused.sink { [weak self] p in
            self?.status?.button?.image = NSImage(systemSymbolName: p ? "pause.circle" : "command.square", accessibilityDescription: "Macro Maestro")
        }.store(in: &bag)
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        if !UserDefaults.standard.bool(forKey: "hideOnLaunch") { showMain() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showMain(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ n: Notification) { Store.shared.flush() }

    // MARK: icons

    /// Opening the app again always shows the main window, so hiding both icons never locks anyone out.
    func applyIconPrefs() {
        let d = UserDefaults.standard
        let menu = d.object(forKey: "showMenuBarIcon") as? Bool ?? true
        if status?.isVisible != menu { status?.isVisible = menu }
        let policy: NSApplication.ActivationPolicy = (d.object(forKey: "showDockIcon") as? Bool ?? true) ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            let key = NSApp.keyWindow
            NSApp.setActivationPolicy(policy)
            if let key { NSApp.activate(ignoringOtherApps: true); key.makeKeyAndOrderFront(nil) }
        }
    }

    // MARK: windows
    func showMain() {
        if mainWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Macro Maestro"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView())
            w.minSize = NSSize(width: 820, height: 520)
            w.setFrameAutosaveName("MMMain")
            w.center()
            mainWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: actions
    @objc func newMacro() {
        let st = Store.shared, ui = UIState.shared
        var gid: UUID?
        if let s = ui.sel, let l = st.locate(s) { gid = st.groups[l.0].id }
        ui.sel = st.addMacro(group: gid)
        ui.pane = .macros
        showMain()
    }
    @objc func newGroup() { Store.shared.addGroup(); showMain() }
    @objc func importM() { showMain(); Store.shared.importFile() }
    @objc func exportM() { Store.shared.exportAll() }
    @objc func importKMM() { showMain(); Store.shared.importKM() }
    @objc func runSelected() {
        if let id = UIState.shared.sel, let m = Store.shared.macro(id) { Engine.shared.run(m, trigger: "Manual", manual: true) }
    }
    @objc func stopAll() { Engine.shared.cancelAll() }
    @objc func togglePause() { Store.shared.paused.toggle() }
    @objc func launcher() { Panels.showPalette(group: "") }
    @objc func clipHistory() { Panels.showClipboard() }
    @objc func openMain() { showMain() }
    @objc func runStatus(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID { TriggerManager.shared.fireMacro(id, "Status Menu") }
    }

    // MARK: status item
    func setupStatus() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "Macro Maestro")
        let m = NSMenu()
        m.delegate = self
        it.menu = m
        status = it
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === status?.menu else { return }
        menu.removeAllItems()
        func add(_ t: String, _ sel: Selector, _ key: String = "") {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            i.target = self
            menu.addItem(i)
        }
        add("Open Macro Maestro", #selector(openMain))
        menu.addItem(.separator())
        let ms = TriggerManager.shared.statusMacros()
        if ms.isEmpty {
            let e = NSMenuItem(title: "No status menu macros", action: nil, keyEquivalent: "")
            e.isEnabled = false
            menu.addItem(e)
        }
        for e in ms {
            let i = NSMenuItem(title: e.m.name, action: #selector(runStatus(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = e.m.id
            menu.addItem(i)
        }
        menu.addItem(.separator())
        add("Macro Launcher…", #selector(launcher))
        add("Clipboard History…", #selector(clipHistory))
        menu.addItem(.separator())
        add(Store.shared.paused ? "Resume Macros" : "Pause Macros", #selector(togglePause))
        if Store.shared.running > 0 { add("Stop Running Macros (\(Store.shared.running))", #selector(stopAll)) }
        add("Settings…", #selector(openSettings), ",")
        menu.addItem(.separator())
        let q = NSMenuItem(title: "Quit Macro Maestro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(q)
    }

    // MARK: main menu
    @objc func requestPerms() { Perms.requestAll() }
    @objc func mmUndo() {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.undo() } else { Store.shared.undo() }
    }
    @objc func mmRedo() {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.redo() } else { Store.shared.redo() }
    }
    func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let host = NSMenuItem()
            main.addItem(host)
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            host.submenu = m
            return m
        }
        func it(_ t: String, _ sel: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, own: Bool = false) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            if own { i.target = self }
            return i
        }
        let sep = { NSMenuItem.separator() }
        _ = sub("Macro Maestro", [
            it("About Macro Maestro", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            sep(),
            it("Settings…", #selector(openSettings), ",", own: true),
            it("Request Permissions…", #selector(requestPerms), own: true),
            sep(),
            it("Hide Macro Maestro", #selector(NSApplication.hide(_:)), "h"),
            it("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            it("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            sep(),
            it("Quit Macro Maestro", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = sub("File", [
            it("New Macro", #selector(newMacro), "n", own: true),
            it("New Group", #selector(newGroup), "n", [.command, .shift], own: true),
            sep(),
            it("Import Macros…", #selector(importM), "", own: true),
            it("Import from Keyboard Maestro…", #selector(importKMM), "", own: true),
            it("Export All Macros…", #selector(exportM), "", own: true),
            sep(),
            it("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = sub("Edit", [
            it("Undo", #selector(mmUndo), "z", own: true),
            it("Redo", #selector(mmRedo), "z", [.command, .shift], own: true),
            sep(),
            it("Cut", #selector(NSText.cut(_:)), "x"),
            it("Copy", #selector(NSText.copy(_:)), "c"),
            it("Paste", #selector(NSText.paste(_:)), "v"),
            it("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        _ = sub("Macros", [
            it("Run Selected Macro", #selector(runSelected), "r", own: true),
            it("Stop All Running Macros", #selector(stopAll), ".", own: true),
            it("Pause / Resume Macros", #selector(togglePause), "p", [.command, .option], own: true),
            sep(),
            it("Macro Launcher…", #selector(launcher), "", own: true),
            it("Clipboard History…", #selector(clipHistory), "", own: true),
        ])
        let win = sub("Window", [
            it("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            it("Zoom", #selector(NSWindow.performZoom(_:))),
            sep(),
            it("Show Main Window", #selector(openMain), "0", own: true),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }
}

MMBridge.handleCLI()
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--km-test" {
    KMImporter.selfTest(CommandLine.arguments[2])
    exit(0)
}
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--self-test" {
    Task { @MainActor in await SelfTest.run() }
    RunLoop.main.run()
}
// A polite kill still saves.
signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
termSource.resume()
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
