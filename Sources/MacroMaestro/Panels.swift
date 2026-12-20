import SwiftUI
import AppKit

final class FloatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct PItem: Identifiable {
    let id: UUID
    let title: String
    let sub: String
    let hint: String
}

@MainActor
enum Panels {
    static var panel: FloatPanel?
    static var obs: NSObjectProtocol?

    static func show<V: View>(_ v: V, size: CGSize) {
        close()
        let p = FloatPanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.nonactivatingPanel, .fullSizeContentView, .titled],
                           backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: v)
        let mouse = NSEvent.mouseLocation
        let scr = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let f = scr?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.62 - size.height / 2))
        }
        p.makeKeyAndOrderFront(nil)
        panel = p
        obs = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { _ in
            MainActor.assumeIsolated { Panels.close() }
        }
    }

    static func close() {
        if let o = obs { NotificationCenter.default.removeObserver(o); obs = nil }
        panel?.orderOut(nil)
        panel = nil
    }

    static func showPalette(group: String) {
        let items = TriggerManager.shared.paletteMacros(group: group).map { e -> PItem in
            let hk = e.m.triggers.first(where: { $0.type == "hotkey" }).map { Keys.display($0.p["key"] ?? "") } ?? ""
            return PItem(id: e.m.id, title: e.m.name, sub: e.g.name, hint: hk)
        }
        show(PaletteView(items: items), size: CGSize(width: 520, height: 400))
    }

    static func showClipboard() {
        let items = Store.shared.clips.map { PItem(id: $0.id, title: $0.text, sub: "", hint: "") }
        show(ClipPanelView(items: items), size: CGSize(width: 520, height: 400))
    }
}

struct PaletteView: View {
    let items: [PItem]
    @State private var q = ""
    @State private var sel = 0
    @FocusState private var focus: Bool

    private var list: [PItem] {
        q.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.sub.localizedCaseInsensitiveContains(q) }
    }

    private func go() {
        let l = list
        guard l.indices.contains(sel), let m = Store.shared.macro(l[sel].id) else { return }
        Panels.close()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            Engine.shared.run(m, trigger: "Launcher", manual: true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Run a macro…", text: $q)
                .textFieldStyle(.plain).font(.title3).padding(14)
                .focused($focus).onSubmit(go)
                .onChange(of: q) { sel = 0 }
            Divider()
            ScrollViewReader { r in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, it in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(it.title).lineLimit(1)
                                    Text(it.sub).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(it.hint).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(i == sel ? Color.accentColor.opacity(0.22) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { sel = i; go() }
                            .id(i)
                        }
                    }
                }
                .onChange(of: sel) { r.scrollTo(sel) }
            }
        }
        .frame(width: 520, height: 400)
        .background(.regularMaterial)
        .onAppear { focus = true }
        .onKeyPress(.upArrow) { sel = max(0, sel - 1); return .handled }
        .onKeyPress(.downArrow) { sel = min(max(0, list.count - 1), sel + 1); return .handled }
        .onKeyPress(.escape) { Panels.close(); return .handled }
    }
}

struct ClipPanelView: View {
    let items: [PItem]
    @State private var q = ""
    @State private var sel = 0
    @FocusState private var focus: Bool

    private var list: [PItem] {
        q.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    private func go() {
        let l = list
        guard l.indices.contains(sel) else { return }
        let text = l[sel].title
        Panels.close()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            await Sys.paste(text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search clipboard history…", text: $q)
                .textFieldStyle(.plain).font(.title3).padding(14)
                .focused($focus).onSubmit(go)
                .onChange(of: q) { sel = 0 }
            Divider()
            if list.isEmpty {
                Spacer(); Text("Nothing here yet").foregroundStyle(.secondary); Spacer()
            } else {
                ScrollViewReader { r in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, it in
                                HStack(alignment: .top) {
                                    Text("\(i + 1)").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                    Text(it.title).lineLimit(2).font(.callout)
                                    Spacer()
                                }
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(i == sel ? Color.accentColor.opacity(0.22) : .clear)
                                .contentShape(Rectangle())
                                .onTapGesture { sel = i; go() }
                                .id(i)
                            }
                        }
                    }
                    .onChange(of: sel) { r.scrollTo(sel) }
                }
            }
        }
        .frame(width: 520, height: 400)
        .background(.regularMaterial)
        .onAppear { focus = true }
        .onKeyPress(.upArrow) { sel = max(0, sel - 1); return .handled }
        .onKeyPress(.downArrow) { sel = min(max(0, list.count - 1), sel + 1); return .handled }
        .onKeyPress(.escape) { Panels.close(); return .handled }
    }
}
