import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - key recorder
final class RecorderView: NSView {
    var value = "" { didSet { needsDisplay = true } }
    var onChange: (String) -> Void = { _ in }
    var recording = false { didSet {
        needsDisplay = true
        if oldValue != recording { TriggerManager.shared.setRecording(recording) }
    } }
    var hot = false
    private var winObs: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = winObs { NotificationCenter.default.removeObserver(o); winObs = nil }
        if let w = window {
            winObs = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recording = false }
            }
        } else { recording = false }
    }
    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 24) }

    override func mouseDown(with e: NSEvent) { recording = true; window?.makeFirstResponder(self) }
    override func resignFirstResponder() -> Bool { recording = false; return true }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if recording { keyDown(with: e); return true }
        return false
    }
    override func keyDown(with e: NSEvent) {
        guard recording else { super.keyDown(with: e); return }
        let mods = Keys.mods(e.modifierFlags)
        if mods == 0 && e.keyCode == 53 { recording = false; window?.makeFirstResponder(nil); return }
        if mods == 0 && (e.keyCode == 51 || e.keyCode == 117) { value = ""; onChange(""); recording = false; window?.makeFirstResponder(nil); return }
        if hot && !Keys.hotKeyOK(mods, Int(e.keyCode)) { NSSound.beep(); return }
        let s = Keys.make(mods, Int(e.keyCode))
        value = s
        onChange(s)
        recording = false
        window?.makeFirstResponder(nil)
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (recording ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.textBackgroundColor).setFill()
        path.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = 1
        path.stroke()
        let shown = value.split(separator: " ").map { Keys.display(String($0)) }.joined(separator: " ")
        let text = recording ? "Type shortcut…" : (value.isEmpty ? "Click to record" : shown)
        let color: NSColor = (value.isEmpty || recording) ? .secondaryLabelColor : .labelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: 8, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

struct KeyRecorder: NSViewRepresentable {
    var hot = false
    @Binding var value: String
    func makeNSView(context: Context) -> RecorderView {
        let v = RecorderView(); v.hot = hot
        v.value = value
        v.onChange = { self.value = $0 }
        return v
    }
    func updateNSView(_ v: RecorderView, context: Context) {
        v.hot = hot
        v.value = value
        v.onChange = { self.value = $0 }
    }
}

// MARK: - pickers
@MainActor
func pickApp() -> String? {
    let p = NSOpenPanel()
    p.directoryURL = URL(fileURLWithPath: "/Applications")
    p.allowedContentTypes = [.application]
    p.allowsMultipleSelection = false
    guard p.runModal() == .OK, let u = p.url else { return nil }
    return u.deletingPathExtension().lastPathComponent
}

@MainActor
func pickPath(folder: Bool) -> String? {
    let p = NSOpenPanel()
    p.canChooseFiles = !folder
    p.canChooseDirectories = true
    p.allowsMultipleSelection = false
    guard p.runModal() == .OK, let u = p.url else { return nil }
    return u.path
}

// MARK: - fields
struct FieldView: View {
    let f: F
    @Binding var p: [String: String]
    var tokens = true
    private var tokenOK: Bool { tokens && !["name", "var", "into", "errvar", "from", "to", "at", "group"].contains(f.k) }

    private var val: Binding<String> {
        Binding(get: { p[f.k] ?? f.def }, set: { p[f.k] = $0 })
    }

    var body: some View {
        if case .bool = f.kind {
            Toggle(f.label, isOn: Binding(get: { (p[f.k] ?? f.def) == "1" }, set: { p[f.k] = $0 ? "1" : "0" }))
                .padding(.leading, 128)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Text(f.label).foregroundStyle(.secondary).frame(width: 120, alignment: .trailing).padding(.top, 3)
                control
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch f.kind {
        case .text:
            HStack(spacing: 4) {
                TextField("", text: val).textFieldStyle(.roundedBorder)
                if tokenOK { TokenMenu { val.wrappedValue += $0 } }
            }
        case .multi:
            HStack(alignment: .top, spacing: 4) {
            TextEditor(text: val)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 64, maxHeight: 180)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
                .frame(maxWidth: .infinity)
                if tokenOK { TokenMenu { val.wrappedValue += $0 }.padding(.top, 4) }
            }
        case .number:
            TextField("", text: val).textFieldStyle(.roundedBorder).frame(width: 110)
        case .choice(let c):
            Picker("", selection: val) { ForEach(c, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
        case .app:
            HStack {
                TextField("", text: val).textFieldStyle(.roundedBorder)
                Button("Choose…") { if let a = pickApp() { p[f.k] = a } }
            }
        case .file:
            HStack {
                TextField("", text: val).textFieldStyle(.roundedBorder)
                Button("Choose…") { if let a = pickPath(folder: false) { p[f.k] = a } }
            }
        case .folder:
            HStack {
                TextField("", text: val).textFieldStyle(.roundedBorder)
                Button("Choose…") { if let a = pickPath(folder: true) { p[f.k] = a } }
            }
        case .key:
            KeyField(hot: !tokens, sequence: tokens, value: val)
        case .bool:
            EmptyView()
        }
    }
}

struct FieldsForm: View {
    let spec: Spec
    @Binding var p: [String: String]
    var tokens = true
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(spec.fields, id: \.k) { FieldView(f: $0, p: $p, tokens: tokens) }
        }
    }
}

// MARK: - conditions
struct CondRow: View {
    @Binding var c: Condition
    let onDelete: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Not", isOn: $c.negate).toggleStyle(.checkbox)
                Picker("", selection: Binding(get: { c.type }, set: { t in
                    c.type = t
                    c.p = Catalog.params(Catalog.condSpec[t] ?? Catalog.conditions[0])
                })) { ForEach(Catalog.conditions) { Text($0.title).tag($0.type) } }
                .labelsHidden().fixedSize()
                Spacer()
                Button(action: onDelete) { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if let s = Catalog.condSpec[c.type] { FieldsForm(spec: s, p: $c.p) }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct CondEditor: View {
    @Binding var conds: [Condition]
    @Binding var any: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if conds.count > 1 {
                    Picker("", selection: $any) { Text("All of").tag(false); Text("Any of").tag(true) }
                        .labelsHidden().fixedSize()
                } else if conds.isEmpty {
                    Text("No conditions").foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(Catalog.conditions) { s in
                        Button { conds.append(Catalog.newCond(s.type)) } label: { Label(s.title, systemImage: s.icon) }
                    }
                } label: { Label("Add Condition", systemImage: "plus.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            ForEach($conds) { $c in
                let id = c.id
                CondRow(c: $c, onDelete: { conds.removeAll { $0.id == id } })
            }
        }
    }
}

// MARK: - triggers
struct TriggerRow: View {
    @Binding var t: Trigger
    let onDelete: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: Binding(get: { t.type }, set: { n in
                    t.type = n
                    t.p = Catalog.params(Catalog.trigSpec[n] ?? Catalog.triggers[0])
                })) { ForEach(Catalog.triggers) { Label($0.title, systemImage: $0.icon).tag($0.type) } }
                .labelsHidden().fixedSize()
                Spacer()
                Button(action: onDelete) { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if let s = Catalog.trigSpec[t.type] {
                if s.fields.isEmpty {
                    Text(t.type == "statusMenu" ? "Appears in the Macro Maestro menu bar menu." :
                         t.type == "palette" ? "Appears in the Macro Launcher." :
                         "Runs whenever the clipboard changes.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    FieldsForm(spec: s, p: $t.p, tokens: false)
                }
            }
            if t.type == "hotkey", let k = t.p["key"], let mc = Keys.parse(k), Store.shared.hotFailed.contains(Keys.make(mc.0, mc.1)) {
                Label("macOS refused this shortcut (another app is probably using it)", systemImage: "xmark.octagon")
                    .font(.caption).foregroundStyle(.red)
            }
            if t.type == "hotkey", let k = t.p["key"], !k.isEmpty {
                let others = Store.shared.hotkeyUsers(k, except: t.id)
                if !others.isEmpty {
                    Label("Also used by: " + others.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct TriggerEditor: View {
    @Binding var triggers: [Trigger]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($triggers) { $t in
                let id = t.id
                TriggerRow(t: $t, onDelete: { triggers.removeAll { $0.id == id } })
            }
            Menu {
                ForEach(Catalog.triggers) { s in
                    Button { triggers.append(Catalog.newTrigger(s.type)) } label: { Label(s.title, systemImage: s.icon) }
                }
            } label: { Label("Add Trigger", systemImage: "plus.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }
}

// MARK: - actions
struct ActionPicker: View {
    let add: (String) -> Void
    @State private var show = false
    @State private var q = ""
    @FocusState private var focus: Bool

    var body: some View {
        Button { q = ""; show = true } label: { Label("Add Action", systemImage: "plus.circle") }
            .buttonStyle(.borderless)
            .popover(isPresented: $show, arrowEdge: .bottom) { content }
    }

    private var content: some View {
        VStack(spacing: 0) {
            TextField("Search actions", text: $q).textFieldStyle(.roundedBorder).padding(8).focused($focus)
            List {
                ForEach(Catalog.cats, id: \.self) { c in
                    let items = Catalog.actions.filter { $0.cat == c && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q)) }
                    if !items.isEmpty {
                        Section(c) {
                            ForEach(items) { s in
                                Button { add(s.type); show = false } label: {
                                    Label(s.title, systemImage: s.icon).foregroundStyle(.primary)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 330, height: 440)
        .onAppear { focus = true }
    }
}

struct ActionRow: View {
    @Binding var a: Action
    let onDelete: () -> Void
    let onMove: (Int) -> Void
    let onDup: () -> Void
    @State private var open = false

    private func test() {
        let action = a
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)   // time to click into the target app
            var one = action; one.enabled = true
            do { try await Engine.shared.runAdHoc([one], Ctx(macro: "Test")); Store.shared.addLog("Test", (Catalog.actionSpec[one.type]?.title ?? one.type) + " finished") }
            catch { Store.shared.addLog("Test", (error as? ActionError)?.msg ?? "Cancelled", true) }
        }
    }

    private var spec: Spec? { Catalog.actionSpec[a.type] }
    private var tint: Color { Catalog.color(spec?.cat ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary).frame(width: 12)
                    .help("Drag to reorder")
                    .onDrag {
                        DragState.id = a.id
                        return NSItemProvider(object: a.id.uuidString as NSString)
                    } preview: {
                        Label(spec?.title ?? a.type, systemImage: spec?.icon ?? "circle")
                            .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).frame(width: 10).foregroundStyle(.secondary)
                Image(systemName: spec?.icon ?? "questionmark.circle").foregroundStyle(tint).frame(width: 18)
                Text(spec?.title ?? a.type).fontWeight(.medium)
                if !open, let s = spec {
                    Text(Catalog.summary(a.p, s)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: $a.enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Menu {
                    Button("Move Up") { onMove(-1) }
                    Button("Move Down") { onMove(1) }
                    Button("Duplicate", action: onDup)
                    Button("Test This Action (after 1.5 s)", action: test)
                    Divider()
                    Button("Delete", role: .destructive, action: onDelete)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.12)) { open.toggle() } }

            if open, let s = spec {
                VStack(alignment: .leading, spacing: 8) {
                    if s.cond { CondEditor(conds: $a.conds, any: $a.anyCond) }
                    FieldsForm(spec: s, p: $a.p)
                }
                .padding(.leading, 28)
            }
            if let s = spec, s.block {
                ActionList(actions: $a.kids, tint: tint)
                    .padding(.leading, 18)
                if s.hasElse {
                    Text(a.type == "tryCatch" ? "On Error" : "Else")
                        .font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, 18)
                    ActionList(actions: $a.elseKids, tint: tint)
                        .padding(.leading, 18)
                }
            }
        }
        .padding(8)
        .background(tint.opacity(a.enabled ? 0.08 : 0.02), in: RoundedRectangle(cornerRadius: 6))
        .opacity(a.enabled ? 1 : 0.55)
    }
}

struct ActionList: View {
    @Binding var actions: [Action]
    var tint: Color = .accentColor

    private func move(_ id: UUID, _ d: Int) {
        guard let i = actions.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard actions.indices.contains(j) else { return }
        actions.swapAt(i, j)
    }
    private func dup(_ id: UUID) {
        guard let i = actions.firstIndex(where: { $0.id == id }) else { return }
        actions.insert(reid(actions[i]), at: i + 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach($actions) { $a in
                let id = a.id
                ActionRow(a: $a,
                          onDelete: { actions.removeAll { $0.id == id } },
                          onMove: { move(id, $0) },
                          onDup: { dup(id) })
                    .onDrop(of: [.text], delegate: ReorderDelegate(id: id, actions: $actions))
            }
            ActionPicker { actions.append(Catalog.newAction($0)) }
        }
    }
}

// MARK: - macro editor
struct Card<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }
}

struct MacroEditor: View {
    @Binding var m: Macro
    let groupName: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Macro name", text: $m.name).textFieldStyle(.plain).font(.title2.weight(.semibold))
                        Text(groupName + (Store.shared.runs[m.id].map { " · ran " + String($0) + "×" } ?? "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Enabled", isOn: $m.enabled).toggleStyle(.switch)
                    Button { Engine.shared.run(m, trigger: "Manual", manual: true) } label: { Label("Run", systemImage: "play.fill") }
                        .keyboardShortcut("r", modifiers: .command)
                }
                Card(title: "Triggers", icon: "bolt") { TriggerEditor(triggers: $m.triggers) }
                Card(title: "Conditions", icon: "checkmark.shield") { CondEditor(conds: $m.conds, any: $m.anyCond) }
                Card(title: "Actions", icon: "list.bullet.rectangle") { ActionList(actions: $m.actions) }
                Card(title: "Notes", icon: "note.text") {
                    TextEditor(text: $m.notes)
                        .frame(minHeight: 50, maxHeight: 120)
                        .scrollContentBackground(.hidden)
                }
            }
            .padding(20)
        }
    }
}
