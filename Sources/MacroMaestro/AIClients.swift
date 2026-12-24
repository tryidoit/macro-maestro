import SwiftUI
import AppKit

struct AIClient: Identifiable {
    enum Kind { case json(String), toml }
    let id: String, name: String, path: String, kind: Kind, probes: [String]
    var installed: Bool { probes.contains { FileManager.default.fileExists(atPath: $0) } }
}

enum AIClients {
    static let serverName = "macromaestro"
    static func h(_ s: String) -> String { NSHomeDirectory() + "/" + s }
    static var all: [AIClient] { [
        AIClient(id: "claude-desktop", name: "Claude (desktop app)", path: h("Library/Application Support/Claude/claude_desktop_config.json"), kind: .json("mcpServers"), probes: ["/Applications/Claude.app", h("Library/Application Support/Claude")]),
        AIClient(id: "claude-code", name: "Claude Code", path: h(".claude.json"), kind: .json("mcpServers"), probes: [h(".claude"), h(".claude.json")]),
        AIClient(id: "cursor", name: "Cursor", path: h(".cursor/mcp.json"), kind: .json("mcpServers"), probes: ["/Applications/Cursor.app", h(".cursor")]),
        AIClient(id: "windsurf", name: "Windsurf", path: h(".codeium/windsurf/mcp_config.json"), kind: .json("mcpServers"), probes: ["/Applications/Windsurf.app", h(".codeium/windsurf")]),
        AIClient(id: "vscode", name: "VS Code (Copilot)", path: h("Library/Application Support/Code/User/mcp.json"), kind: .json("servers"), probes: ["/Applications/Visual Studio Code.app", h("Library/Application Support/Code/User")]),
        AIClient(id: "gemini", name: "Gemini CLI", path: h(".gemini/settings.json"), kind: .json("mcpServers"), probes: [h(".gemini")]),
        AIClient(id: "codex", name: "Codex CLI (OpenAI)", path: h(".codex/config.toml"), kind: .toml, probes: [h(".codex"), "/Applications/Codex.app"]),
    ] }

    @MainActor static func connected(_ c: AIClient) -> Bool {
        switch c.kind {
        case .json(let key):
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: c.path)),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let s = o[key] as? [String: Any], let e = s[serverName] as? [String: Any] else { return false }
            let token = (e["env"] as? [String: Any])?["MACROMAESTRO_TOKEN"] as? String ?? ""
            return (e["command"] as? String) == MMPaths.exe && AIAuth.shared.valid(token)
        case .toml:
            guard let t = try? String(contentsOfFile: c.path, encoding: .utf8) else { return false }
            return t.contains("[mcp_servers.macromaestro]") && t.contains(MMPaths.exe) && t.contains("MACROMAESTRO_TOKEN")
        }
    }

    @MainActor static func connect(_ c: AIClient) throws { try edit(c, add: true) }
    @MainActor static func remove(_ c: AIClient) throws { try edit(c, add: false); AIAuth.shared.revoke(c.id) }

    static func secure(_ path: String) { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }

    @MainActor static func edit(_ c: AIClient, add: Bool) throws {
        if add && MMPaths.exe.hasPrefix("/Volumes/") { throw MMErr("Drag Macro Maestro into Applications first, then connect.") }
        let url = URL(fileURLWithPath: c.path)
        let old = try? Data(contentsOf: url)
        // Keep the first (original) backup; configs can hold tokens, so owner-only.
        let backup = c.path + ".macromaestro-backup"
        if let old, !old.isEmpty, !FileManager.default.fileExists(atPath: backup) {
            FileManager.default.createFile(atPath: backup, contents: old, attributes: [.posixPermissions: 0o600])
        }
        switch c.kind {
        case .json(let key):
            var root: [String: Any] = [:]
            if let old, !old.isEmpty {
                guard let o = (try? JSONSerialization.jsonObject(with: old)) as? [String: Any] else { throw MMErr("Existing config is not plain JSON. Use Manual steps below.") }
                root = o
            } else if !add { return }
            var servers = root[key] as? [String: Any] ?? [:]
            if add {
                var e: [String: Any] = ["command": MMPaths.exe, "args": ["--mcp"], "env": ["MACROMAESTRO_TOKEN": AIAuth.shared.issue(c.id)]]
                if key == "servers" { e["type"] = "stdio" }
                servers[serverName] = e
            } else { servers[serverName] = nil }
            root[key] = servers
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try out.write(to: url, options: .atomic)
            secure(c.path)
        case .toml:
            let text = old.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if text.isEmpty && !add { return }
            var keep: [String] = []
            var skipping = false
            for line in text.components(separatedBy: "\n") {
                if line.hasPrefix("[") { skipping = line.trimmingCharacters(in: .whitespaces).hasPrefix("[mcp_servers.macromaestro") }
                if !skipping { keep.append(line) }
            }
            var body = keep.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if add { body += (body.isEmpty ? "" : "\n\n") + "[mcp_servers.macromaestro]\ncommand = \"" + MMPaths.exe + "\"\nargs = [\"--mcp\"]\nenv = { MACROMAESTRO_TOKEN = \"" + AIAuth.shared.issue(c.id) + "\" }\n" }
            else if !body.isEmpty { body += "\n" }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
            secure(c.path)
        }
    }

    static func snippet(_ token: String) -> String {
        "{\n  \"mcpServers\": {\n    \"macromaestro\": {\n      \"command\": \"\(MMPaths.exe)\",\n      \"args\": [\"--mcp\"],\n      \"env\": {\"MACROMAESTRO_TOKEN\": \"\(token)\"}\n    }\n  }\n}"
    }
    static var manual: String {
        var s = "1. Open your AI app MCP / connectors settings (Claude Desktop: Settings > Developer > Edit Config).\n2. Add this server, then fully quit and reopen the AI app:\n\n" + snippet("(filled in by Copy config snippet)") + "\n\nConfig file locations:\n"
        for c in all { s += "- \(c.name): \(c.path)\n" }
        s += "\nVS Code uses the key servers instead of mcpServers, plus type stdio. Codex uses TOML: a [mcp_servers.macromaestro] table with command and args.\nChatGPT and the Gemini website only accept internet-hosted connectors, so they cannot reach a local app. Use the prompt button below with an AI that has computer access."
        return s
    }
    static func prompt(_ token: String) -> String {
        let e = MMPaths.exe
        return """
        You can control the Mac app Macro Maestro (keyboard and automation macros). Do this:
        1. If you already have MCP tools named mm_guide, mm_state, mm_save, mm_do, use them. Start with mm_guide.
        2. Otherwise, if you can run shell commands or AppleScript, call the app directly (it starts itself if needed).
           Set the environment variable MACROMAESTRO_TOKEN=\(token) on every call below, and keep it private:
           "\(e)" --call mm_guide '{}'
           "\(e)" --call mm_state '{"what":"overview"}'
           "\(e)" --call mm_save '{"macro":{"name":"Example","on":[{"t":"hotkey","key":"ctrl+opt+e"}],"do":[{"t":"notify","title":"Hi"}]}}'
           "\(e)" --call mm_do '{"op":"run","id":"Example","wait":5}'
           (In AppleScript, run the same command with do shell script.)
        3. To make it permanent, add an MCP server to your client config: command "\(e)", args ["--mcp"], then restart the client.
        Workflow: mm_guide, then mm_state overview, then mm_save, then test with mm_do run or act, then check mm_state log. The guide lists every trigger, condition and action, so you rarely need more. Ask me before running anything destructive or sending keystrokes into other apps.
        """
    }
}

struct AISettings: View {
    @ObservedObject private var auth = AIAuth.shared
    private var enabled: Binding<Bool> { Binding(get: { auth.enabled }, set: { auth.enabled = $0 }) }
    @State private var tick = 0
    @State private var msg = ""
    @State private var copied = ""

    private func attempt(_ f: () throws -> Void) {
        do { try f(); msg = "" } catch { msg = (error as? MMErr)?.m ?? error.localizedDescription }
        tick += 1
    }
    private func connectAll() {
        var done = 0
        var failed: [String] = []
        for c in AIClients.all where c.installed && !AIClients.connected(c) {
            do { try AIClients.connect(c); done += 1 } catch { failed.append(c.name) }
        }
        if failed.isEmpty { msg = done == 0 ? "Nothing new to connect." : "Connected \(done). " + (auth.enabled ? "" : "Turn on the switch above, then ") + "Fully quit and reopen those apps." }
        else { msg = "Could not edit: \(failed.joined(separator: ", ")). Use Manual steps." }
        tick += 1
    }
    private func copy(_ s: String, _ what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))   // holds a token
        copied = what
    }

    var body: some View {
        let _ = tick
        Form {
            Section {
                Toggle("Let AI apps control Macro Maestro", isOn: enabled)
                Toggle("Let AI apps read clipboard history", isOn: Binding(get: { auth.clipsAllowed }, set: { auth.clipsAllowed = $0 }))
                Button { connectAll() } label: { Label("Connect all my AI apps", systemImage: "sparkles").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                if !msg.isEmpty { Text(msg).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("One-click setup") } footer: { Text("Adds Macro Maestro to the settings of every AI app found on this Mac. Anything connected can create, edit and run your macros.") }

            Section("Detected apps") {
                ForEach(AIClients.all) { c in
                    HStack {
                        let on = AIClients.connected(c)
                        Image(systemName: on ? "checkmark.circle.fill" : (c.installed ? "circle" : "minus.circle")).foregroundStyle(on ? Color.green : Color.secondary)
                        Text(c.name)
                        Spacer()
                        if !c.installed { Text("Not found").font(.caption).foregroundStyle(.secondary) }
                        else if on { Button("Remove") { attempt { try AIClients.remove(c) } } }
                        else { Button("Connect") { attempt { try AIClients.connect(c) } } }
                    }
                }
            }

            Section {
                DisclosureGroup("Manual steps") {
                    Text(AIClients.manual).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Copy config snippet") { copy(AIClients.snippet(auth.issue("manual")), "Config snippet copied.") }
                }
                Button("Copy prompt for an AI with computer or osascript access") { copy(AIClients.prompt(auth.issue("prompt")), "Prompt copied. Paste it into your AI." + (auth.enabled ? "" : " The switch above is still off.")) }
                if !copied.isEmpty { Text(copied).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("If the button does not work") } footer: { Text("ChatGPT and Gemini websites cannot reach local apps. Use the prompt with an AI that can run commands, or Codex CLI / Gemini CLI above.") }
        }
        .formStyle(.grouped)
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AISettings().tabItem { Label("AI Assistants", systemImage: "sparkles") }
        }
        .frame(width: 540, height: 600)
    }
}
