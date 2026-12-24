import SwiftUI
import AppKit
import ApplicationServices
import ServiceManagement
import UniformTypeIdentifiers

enum Pane: String, CaseIterable { case macros = "Macros", variables = "Variables", clipboard = "Clipboard", activity = "Activity" }

@MainActor
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var sel: UUID?
    @Published var pane: Pane = .macros
}

struct GID: Identifiable { let id: UUID }

// MARK: import / export
extension Store {
    func exportAll() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "MacroMaestro.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(MMExport(groups: groups)) { try? d.write(to: u) }
    }
    func importFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) else { return }
        if let e = try? JSONDecoder().decode(MMExport.self, from: d) {
            guard let reviewed = review(e.groups) else { return }
            for var g in reviewed {
                g.id = UUID()
                g.macros = g.macros.map { reid($0) }
                groups.append(g)
            }
        } else {
            Sys.alert("Import failed", "That file is not a Macro Maestro export.")
        }
    }
}

// MARK: group settings
struct GroupSheet: View {
    @Binding var g: MacroGroup
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Group Settings").font(.headline)
            TextField("Name", text: $g.name).textFieldStyle(.roundedBorder)
            Toggle("Enabled", isOn: $g.enabled)
            Picker("Active", selection: $g.mode) {
                Text("In all applications").tag("always")
                Text("Only in these applications").tag("only")
                Text("In all except these applications").tag("except")
            }
            if g.mode != "always" {
                ForEach(Array(g.apps.enumerated()), id: \.offset) { i, a in
                    HStack {
                        Text(a)
                        Spacer()
                        Button { g.apps.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                    }
                }
                Button("Add Application…") { if let a = pickApp() { g.apps.append(a) } }
            }
            HStack {
                Button("Delete Group", role: .destructive) { onDelete(); dismiss() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380)
    }
}

// MARK: main
struct MainView: View {
    @ObservedObject private var st = Store.shared
    @ObservedObject private var ui = UIState.shared
    @State private var query = ""
    @State private var editGroup: GID?
    @ObservedObject private var perms = PermState.shared

    private func matches(_ m: Macro) -> Bool {
        query.isEmpty || m.name.localizedCaseInsensitiveContains(query) || m.notes.localizedCaseInsensitiveContains(query)
            || m.actions.contains { $0.p.values.contains { $0.localizedCaseInsensitiveContains(query) } }
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if !perms.allGranted { banner }
                detail
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $ui.pane) { ForEach(Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 330)
            }
            ToolbarItemGroup {
                Menu {
                    Button("New Macro") { AppDelegate.shared?.newMacro() }
                    Button("New Group") { AppDelegate.shared?.newGroup() }
                } label: { Image(systemName: "plus") }
                Toggle(isOn: $st.paused) { Image(systemName: st.paused ? "play.fill" : "pause.fill") }
                    .help(st.paused ? "Resume all macros" : "Pause all macros")
                if st.running > 0 {
                    Button { Engine.shared.cancelAll() } label: { Label("Stop \(st.running)", systemImage: "stop.circle") }
                }
            }
        }
        .sheet(item: $editGroup) { gid in
            if let b = st.gBinding(gid.id) {
                GroupSheet(g: b, onDelete: { if Sys.confirm("Delete this group and all its macros?", "This can’t be undone.") { st.groups.removeAll { $0.id == gid.id } } })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in perms.refresh() }
    }

    private var banner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Macro Maestro needs access to type, click and detect hot keys and typed text.").font(.callout)
                Text((perms.ax ? "✓" : "✗") + " Accessibility     " + (perms.listen ? "✓" : "✗") + " Input Monitoring").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Request Access") { Perms.requestAll() }.buttonStyle(.borderedProminent)
            Menu("More") {
                Button("Open Accessibility Settings") { Perms.open("Privacy_Accessibility") }
                Button("Open Input Monitoring Settings") { Perms.open("Privacy_ListenEvent") }
                Divider()
                Button("Reset Old Grants & Re-request") { Perms.resetAndRequest() }
                Button("Relaunch Macro Maestro") { Perms.relaunch() }
            }.fixedSize()
        }
        .padding(8).background(Color.orange.opacity(0.15))
    }

    private var sidebar: some View {
        List(selection: $ui.sel) {
            ForEach(st.groups) { g in
                Section {
                    ForEach(g.macros.filter(matches)) { (m: Macro) in
                        HStack {
                            Image(systemName: m.triggers.first.flatMap { Catalog.trigSpec[$0.type]?.icon } ?? "gearshape")
                                .foregroundStyle(.secondary).frame(width: 16)
                            Text(m.name).lineLimit(1)
                            Spacer()
                        }
                        .opacity(m.enabled && g.enabled ? 1 : 0.45)
                        .tag(m.id)
                        .contextMenu {
                            Button("Run") { Engine.shared.run(m, trigger: "Manual", manual: true) }
                            Button(m.enabled ? "Disable" : "Enable") { st.setMacroEnabled(m.id, !m.enabled) }
                            Button("Duplicate") { if let n = st.duplicateMacro(m.id) { ui.sel = n } }
                            Button("Export…") { st.exportMacro(m.id) }
                            Menu("Move to Group") {
                                ForEach(st.groups) { t in Button(t.name) { st.move(m.id, toGroup: t.id) } }
                            }
                            Divider()
                            Button("Delete…", role: .destructive) { if Sys.confirm("Delete “" + m.name + "”?", "Edit > Undo brings it back.") { if ui.sel == m.id { ui.sel = nil }; st.deleteMacro(m.id) } }
                        }
                    }
                    .onMove { from, to in
                        guard query.isEmpty, let gi = st.groups.firstIndex(where: { $0.id == g.id }) else { return }
                        st.groups[gi].macros.move(fromOffsets: from, toOffset: to)
                    }
                } header: {
                    HStack {
                        Text(g.name).foregroundStyle(g.enabled ? .primary : .secondary)
                        if g.mode != "always" { Image(systemName: "app.badge").font(.caption) }
                        Spacer()
                        Button { ui.sel = st.addMacro(group: g.id); ui.pane = .macros } label: { Image(systemName: "plus") }.buttonStyle(.plain)
                        Button { editGroup = GID(id: g.id) } label: { Image(systemName: "gearshape") }.buttonStyle(.plain)
                    }
                    .contextMenu {
                        Button("Move Group Up") { if let i = st.groups.firstIndex(where: { $0.id == g.id }), i > 0 { st.groups.swapAt(i, i - 1) } }
                        Button("Move Group Down") { if let i = st.groups.firstIndex(where: { $0.id == g.id }), i + 1 < st.groups.count { st.groups.swapAt(i, i + 1) } }
                    }
                    .draggable(g.id.uuidString)
                    .dropDestination(for: String.self) { ids, _ in
                        guard let id = ids.first, let a = st.groups.firstIndex(where: { $0.id.uuidString == id }), let b = st.groups.firstIndex(where: { $0.id == g.id }), a != b else { return false }
                        st.groups.move(fromOffsets: IndexSet(integer: a), toOffset: b > a ? b + 1 : b)
                        return true
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar)
        .onChange(of: ui.sel) { if ui.sel != nil { ui.pane = .macros } }
    }

    @ViewBuilder private var detail: some View {
        switch ui.pane {
        case .macros:
            if let id = ui.sel, let b = st.mBinding(id) {
                MacroEditor(m: b, groupName: st.groupName(of: id)).id(id)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "command.square").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("Select a macro, or press ⌘N to create one").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .variables: VariablesView()
        case .clipboard: ClipboardView()
        case .activity: ActivityView()
        }
    }
}


// MARK: variables
struct VariablesView: View {
    @ObservedObject private var st = Store.shared
    @State private var newName = ""
    @State private var newVal = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 180)
                TextField("Value", text: $newVal).textFieldStyle(.roundedBorder)
                Button("Add") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { st.variables[n] = newVal; newName = ""; newVal = "" }
                }
            }.padding(10)
            Divider()
            List {
                ForEach(st.variables.keys.sorted(), id: \.self) { k in
                    HStack {
                        Text(k).font(.system(.body, design: .monospaced)).frame(width: 180, alignment: .leading)
                        TextField("", text: Binding(get: { st.variables[k] ?? "" }, set: { st.variables[k] = $0 })).textFieldStyle(.roundedBorder)
                        Button { st.variables[k] = nil } label: { Image(systemName: "trash") }.buttonStyle(.plain)
                    }
                }
            }
            .overlay { if st.variables.isEmpty { Text("No global variables yet").foregroundStyle(.secondary) } }
        }
    }
}

// MARK: clipboard
struct ClipboardView: View {
    @ObservedObject private var st = Store.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(st.clips.count) items").foregroundStyle(.secondary)
                Spacer()
                Button("Clear All", role: .destructive) { st.clips.removeAll() }.disabled(st.clips.isEmpty)
            }.padding(10)
            Divider()
            List {
                ForEach(st.clips) { c in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.text).lineLimit(3).font(.callout)
                            Text(c.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { Sys.setClip(c.text) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain)
                        Button { st.clips.removeAll { $0.id == c.id } } label: { Image(systemName: "trash") }.buttonStyle(.plain)
                    }
                }
            }
            .overlay { if st.clips.isEmpty { Text("Clipboard history is empty").foregroundStyle(.secondary) } }
        }
    }
}

// MARK: activity
struct ActivityView: View {
    @ObservedObject private var st = Store.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Last \(st.log.count) events").foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { st.log.removeAll() }.disabled(st.log.isEmpty)
            }.padding(10)
            Divider()
            List(st.log.reversed()) { e in
                HStack(alignment: .top, spacing: 8) {
                    Text(e.date.formatted(date: .omitted, time: .standard)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Image(systemName: e.error ? "xmark.octagon.fill" : "info.circle").foregroundStyle(e.error ? .red : .secondary)
                    VStack(alignment: .leading) {
                        Text(e.macro).fontWeight(.medium)
                        Text(e.text).font(.callout).foregroundStyle(e.error ? .red : .secondary)
                    }
                }
            }
            .overlay { if st.log.isEmpty { Text("No activity yet").foregroundStyle(.secondary) } }
        }
    }
}

// MARK: settings
struct GeneralSettings: View {
    @AppStorage("notifyErrors") private var notifyErrors = true
    @AppStorage("historyLimit") private var historyLimit = 100
    @AppStorage("hideOnLaunch") private var hideOnLaunch = false
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("showDockIcon") private var showDockIcon = true
    @State private var login = SMAppService.mainApp.status == .enabled
    @ObservedObject private var perms = PermState.shared
    @ObservedObject private var st = Store.shared

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { login }, set: { v in
                    do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
                    login = SMAppService.mainApp.status == .enabled
                }))
                Toggle("Start hidden (no window at launch)", isOn: $hideOnLaunch)
                Toggle("Show menu bar icon", isOn: $showMenuBarIcon)
                Toggle("Show Dock icon", isOn: $showDockIcon)
                if !showMenuBarIcon {
                    Text("Status Menu macros can’t be picked while the icon is hidden. Open the app again to get this window back.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Notify when a macro fails", isOn: $notifyErrors)
                Stepper("Clipboard history: \(historyLimit) items", value: $historyLimit, in: 10...1000, step: 10)
            }
            Section("Permissions") {
                HStack {
                    Image(systemName: perms.ax ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(perms.ax ? .green : .red)
                    Text("Accessibility (typing, clicking, windows)")
                    Spacer()
                    if !perms.ax { Button("Request Access") { Perms.requestAll() } }
                    Button("Open Settings") { Perms.open("Privacy_Accessibility") }
                }
                HStack {
                    Image(systemName: perms.listen ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(perms.listen ? .green : .red)
                    Text("Input Monitoring (typed-string triggers)")
                    Spacer()
                    if !perms.listen { Button("Request Access") { Perms.requestAll() } }
                    Button("Open Settings") { Perms.open("Privacy_ListenEvent") }
                }
                HStack {
                    Button("Reset Old Grants & Re-request") { Perms.resetAndRequest() }
                    Button("Relaunch Macro Maestro") { Perms.relaunch() }
                }
            }
            Section("Data") {
                HStack {
                    Button("Import Macros…") { st.importFile() }
                    Button("Import from Keyboard Maestro…") { st.importKM() }
                    Button("Export All Macros…") { st.exportAll() }
                    Button("Show Data Folder") { NSWorkspace.shared.open(Store.dir) }
                    Button("Back Up Now") { st.flush(); st.rotateBackup(force: true); st.objectWillChange.send() }
                }
                Menu("Restore a Backup") {
                    ForEach(Store.backups(), id: \.self) { u in Button(u.deletingPathExtension().lastPathComponent) { st.restore(u) } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in perms.refresh() }
    }
}
