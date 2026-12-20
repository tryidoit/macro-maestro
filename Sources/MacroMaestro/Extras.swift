import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UserNotifications

// MARK: - drag to reorder actions
enum DragState { nonisolated(unsafe) static var id: UUID? }

struct ReorderDelegate: DropDelegate {
    let id: UUID
    @Binding var actions: [Action]

    func validateDrop(info: DropInfo) -> Bool {
        guard let d = DragState.id else { return false }
        return actions.contains { $0.id == d }
    }
    func dropEntered(info: DropInfo) {
        guard let from = DragState.id, from != id,
              let i = actions.firstIndex(where: { $0.id == from }),
              let j = actions.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.easeInOut(duration: 0.12)) {
            actions.move(fromOffsets: IndexSet(integer: i), toOffset: j > i ? j + 1 : j)
        }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { DragState.id = nil; return true }
}

// MARK: - token insert menu
struct TokItem: Hashable { let title: String; let text: String }
struct TokGroup: Identifiable { let title: String; let items: [TokItem]; var id: String { title } }

struct TokenMenu: View {
    let insert: (String) -> Void
    @ObservedObject private var store = Store.shared

    static let groups: [TokGroup] = [
        TokGroup(title: "Date & Time", items: [
            TokItem(title: "Short Date", text: "%ShortDate%"),
            TokItem(title: "Long Date", text: "%LongDate%"),
            TokItem(title: "Time", text: "%Time%"),
            TokItem(title: "Custom Format (yyyy-MM-dd HH:mm)", text: "%ICUDateTime%yyyy-MM-dd HH:mm%"),
            TokItem(title: "Custom Format, UTC", text: "%ICUUTCDateTime%yyyy-MM-dd HH:mm%"),
        ]),
        TokGroup(title: "Clipboard", items: [
            TokItem(title: "Current Clipboard", text: "%SystemClipboard%"),
            TokItem(title: "Past Clipboard (1 back)", text: "%PastClipboard%1%"),
        ]),
        TokGroup(title: "System", items: [
            TokItem(title: "Front Application", text: "%FrontApplication%"),
            TokItem(title: "Mouse Position", text: "%CurrentMouse%"),
            TokItem(title: "User Name", text: "%CurrentUser%"),
            TokItem(title: "Full User Name", text: "%FullUserName%"),
            TokItem(title: "Computer Name", text: "%ComputerName%"),
            TokItem(title: "macOS Version", text: "%OSVersion%"),
            TokItem(title: "Environment Variable", text: "%Env%HOME%"),
        ]),
        TokGroup(title: "Macro", items: [
            TokItem(title: "Macro Name", text: "%MacroName%"),
            TokItem(title: "Trigger Value", text: "%TriggerValue%"),
        ]),
        TokGroup(title: "Numbers", items: [
            TokItem(title: "Calculation", text: "%Calculate%1+1%"),
            TokItem(title: "Random Number (0-9)", text: "%Random%10%"),
            TokItem(title: "Unique ID", text: "%RandomUnique%"),
        ]),
    ]

    var body: some View {
        Menu {
            Menu("Variable") {
                ForEach(store.variables.keys.sorted(), id: \.self) { k in
                    Button(k) { insert("%Variable%" + k + "%") }
                }
                if !store.variables.isEmpty { Divider() }
                Button("Local variable…") { insert("%Variable%Local__Name%") }
            }
            ForEach(TokenMenu.groups) { g in
                Menu(g.title) {
                    ForEach(g.items, id: \.self) { t in Button(t.title) { insert(t.text) } }
                }
            }
        } label: { Image(systemName: "curlybraces") }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Insert a token (added at the end)")
    }
}

// MARK: - notifications, confirm, per-macro export, hot key conflicts
final class NotifDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotifDelegate()
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h([.banner, .sound]) }
}

extension Sys {
    static func confirm(_ title: String, _ msg: String) -> Bool {
        modal {
            let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.alertStyle = .warning
            a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
            return a.runModal() == .alertFirstButtonReturn
        }
    }
}

extension Store {
    func hotkeyUsers(_ key: String, except: UUID) -> [String] {
        var out: [String] = []
        for g in groups { for m in g.macros where m.triggers.contains(where: { $0.type == "hotkey" && $0.p["key"] == key && $0.id != except }) { out.append(m.name) } }
        return out
    }
    func exportMacro(_ id: UUID) {
        guard let l = locate(id) else { return }
        let m = groups[l.0].macros[l.1]
        let p = NSSavePanel()
        p.nameFieldStringValue = m.name.replacingOccurrences(of: "/", with: "-") + ".json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(MMExport(groups: [MacroGroup(name: groups[l.0].name, macros: [m])])) { try? d.write(to: u) }
    }
}
