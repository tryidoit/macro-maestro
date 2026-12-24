import Foundation
import AppKit

final class SBox: @unchecked Sendable { var v = ""; var ok = true }

enum MMPaths {
    static var sock: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacroMaestro/mm.sock").path
    }
    static var exe: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }
}

enum MMSock {
    static func addr(_ path: String) -> sockaddr_un? {
        guard path.utf8.count < 104 else { return nil }
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &a.sun_path) { $0.withMemoryRebound(to: CChar.self, capacity: 104) { p in _ = path.withCString { strcpy(p, $0) } } }
        return a
    }
    static func connectTo(_ path: String) -> Int32? {
        guard var a = addr(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { close(fd); return nil }
        return fd
    }
    static func readLine(_ fd: Int32, limit: Int = 64 << 20, seconds: Double = 900) -> Data? {
        var acc = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        let end = Date().addingTimeInterval(seconds)
        while true {
            if acc.count > limit || Date() > end { return nil }
            if let i = acc.firstIndex(of: 10) { return Data(acc[acc.startIndex..<i]) }
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return acc.isEmpty ? nil : acc }
            acc.append(buf, count: n)
        }
    }
    static func send(_ fd: Int32, _ data: Data) {
        var d = data
        d.append(10)
        d.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }
}

/// Local-only control socket inside the app. Same-user connections only.
final class MMServer: @unchecked Sendable {
    static let shared = MMServer()
    private var started = false
    func start() {
        if started { return }
        started = true
        signal(SIGPIPE, SIG_IGN)
        let path = MMPaths.sock
        unlink(path)
        guard var a = MMSock.addr(path) else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard r == 0 else { close(fd); return }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); return }
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { if errno == EINTR { continue }; break }
                Thread.detachNewThread { MMServer.handle(c) }
            }
        }
    }
    static func handle(_ c: Int32) {
        defer { close(c) }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { return }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard let line = MMSock.readLine(c, limit: 4 << 20, seconds: 10), line.count <= 4 << 20, let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let tool = o["tool"] as? String ?? ""
        let args = o["args"] as? [String: Any] ?? [:]
        let token = o["token"] as? String ?? ""
        let box = SBox()
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            let r = AIAuth.shared.enabled && !AIAuth.shared.valid(token)
                ? (false, "This client is not authorized. In Macro Maestro open Settings > AI Assistants, press Connect for this app, then restart the app.")
                : await MMTools.call(tool, args)
            box.ok = r.0; box.v = r.1
            sem.signal()
        }
        sem.wait()
        let out = try? JSONSerialization.data(withJSONObject: ["ok": box.ok, "text": box.v] as [String: Any])
        MMSock.send(c, out ?? Data())
    }
}

/// Talks to the running app. Used by --mcp (stdio MCP server) and --call (plain command line).
enum MMBridge {
    static func request(_ tool: String, _ args: [String: Any]) -> (Bool, String) {
        let body = (try? JSONSerialization.data(withJSONObject: ["tool": tool, "args": args, "token": ProcessInfo.processInfo.environment["MACROMAESTRO_TOKEN"] ?? ""] as [String: Any])) ?? Data()
        var fd = MMSock.connectTo(MMPaths.sock)
        if fd == nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-b", "com.tryidoit.macromaestro"]
            try? p.run()
            for _ in 0..<60 {
                Thread.sleep(forTimeInterval: 0.25)
                fd = MMSock.connectTo(MMPaths.sock)
                if fd != nil { break }
            }
        }
        guard let c = fd else { return (false, "Macro Maestro is not running and could not be started. Open /Applications/Macro Maestro.app first.") }
        defer { close(c) }
        MMSock.send(c, body)
        guard let line = MMSock.readLine(c), let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return (false, "No reply from Macro Maestro.") }
        return (o["ok"] as? Bool ?? false, o["text"] as? String ?? "")
    }

    static func handleCLI() {
        let a = CommandLine.arguments
        if a.count > 1, a[1] == "--mcp" { runMCP() }
        if a.count > 2, a[1] == "--call" {
            var args: [String: Any] = [:]
            if a.count > 3, let o = (try? JSONSerialization.jsonObject(with: Data(a[3].utf8))) as? [String: Any] { args = o }
            let r = request(a[2], args)
            print(r.1)
            exit(r.0 ? 0 : 1)
        }
    }

    static func out(_ o: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) { print(s); fflush(stdout) }
    }

    static func runMCP() -> Never {
        while let line = readLine() {
            guard let d = line.data(using: .utf8), let msg = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = msg["id"] else { continue }
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            var result: [String: Any] = [:]
            switch method {
            case "initialize":
                let pv = params["protocolVersion"] as? String ?? "2024-11-05"
                let info: [String: Any] = ["name": "macromaestro", "version": "1.3"]
                let caps: [String: Any] = ["tools": [String: Any]()]
                result = ["protocolVersion": pv, "capabilities": caps, "serverInfo": info, "instructions": "Controls the Macro Maestro Mac app. Call mm_guide first (small), then mm_state, mm_save, mm_do."]
            case "tools/list":
                result = ["tools": defs]
            case "tools/call":
                let r = request(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
                let item: [String: Any] = ["type": "text", "text": r.1]
                result = ["content": [item], "isError": !r.0]
            case "ping":
                result = [:]
            default:
                out(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"] as [String: Any]])
                continue
            }
            out(["jsonrpc": "2.0", "id": id, "result": result])
        }
        exit(0)
    }

    static let defs: [[String: Any]] = ((try? JSONSerialization.jsonObject(with: Data(toolsJSON.utf8))) as? [[String: Any]]) ?? []

    static let toolsJSON = #"""
    [
     {"name":"mm_guide","description":"Docs for building Macro Maestro macros: JSON format, every trigger/condition/action with fields, tokens. Call first. Optional topic: triggers|conds|actions|tokens|all|<type name>.",
      "inputSchema":{"type":"object","properties":{"topic":{"type":"string"}}}},
     {"name":"mm_state","description":"Read Macro Maestro. what: overview (default; groups+macros, short ids), macro (id or name, returns editable JSON), vars, log, clips, status. n = max lines.",
      "inputSchema":{"type":"object","properties":{"what":{"type":"string"},"id":{"type":"string"},"name":{"type":"string"},"n":{"type":"integer"}}}},
     {"name":"mm_save","description":"Create or update macros. Pass macro:{...} or macros:[...]. With id it updates only the parts given. Format: see mm_guide.",
      "inputSchema":{"type":"object","properties":{"macro":{"type":"object"},"macros":{"type":"array","items":{"type":"object"}}}}},
     {"name":"mm_do","description":"Act on Macro Maestro. op: run(id|name, wait=secs) | on | off | delete | dup | move(id, group) | pause | resume | cancel | clearlog | setvar(name,value) | delvar(name) | group(id?, name, off, mode always/only/except, apps[]) | delgroup(id, force) | act(do:[actions]) runs actions now without saving; results stored in Local* variables are returned.",
      "inputSchema":{"type":"object","properties":{"op":{"type":"string"},"id":{"type":"string"},"name":{"type":"string"},"group":{"type":"string"},"value":{"type":"string"},"wait":{"type":"number"},"off":{"type":"boolean"},"force":{"type":"boolean"},"mode":{"type":"string"},"apps":{"type":"array","items":{"type":"string"}},"do":{"type":"array","items":{"type":"object"}}},"required":["op"]}}
    ]
    """#
}
