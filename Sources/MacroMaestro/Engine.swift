import AppKit
import Foundation
import ApplicationServices

enum Flow: Error { case brk, cont, cancel(String?) }

@MainActor
final class Engine {
    static let shared = Engine()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    // MARK: running macros
    /// Hot key presses that arrived while the macro was still running (one per macro).
    private var queued: [UUID: (Macro, String)] = [:]

    func run(_ m: Macro, trigger: String = "", manual: Bool = false, queue: Bool = false) {
        let s = Store.shared
        if !manual && (s.paused || !m.enabled) { return }
        if tasks[m.id] != nil { if queue { queued[m.id] = (m, trigger) }; return }
        s.running += 1
        let t = Task { [weak self] in
            let c = Ctx(macro: m.name, trigger: trigger)
            var go = true
            if !manual { go = await Cond.all(m.conds, any: m.anyCond, c) }
            if go {
                s.runs[m.id, default: 0] += 1
                do { try await self?.exec(m.actions, c) }
                catch Flow.cancel(let msg) { if let msg, !msg.isEmpty { s.addLog(m.name, msg) } }
                catch Flow.brk {}
                catch Flow.cont {}
                catch is CancellationError { s.addLog(m.name, "Cancelled") }
                catch let e as ActionError { self?.fail(m.name, (c.failed.map { $0 + ": " } ?? "") + e.msg) }
                catch { self?.fail(m.name, (c.failed.map { $0 + ": " } ?? "") + error.localizedDescription) }
            }
            self?.tasks[m.id] = nil
            s.running = max(0, s.running - 1)
            if let next = self?.queued.removeValue(forKey: m.id) { self?.run(next.0, trigger: next.1) }
        }
        tasks[m.id] = t
    }

    private func fail(_ macro: String, _ msg: String) {
        Store.shared.addLog(macro, msg, true)
        if UserDefaults.standard.object(forKey: "notifyErrors") as? Bool ?? true { Sys.notify("Macro failed: \(macro)", msg) }
    }

    func cancelAll() { queued.removeAll(); for t in tasks.values { t.cancel() } }

    /// Runs unsaved actions (AI `act`) as a tracked task so Stop All reaches them.
    func runAdHoc(_ acts: [Action], _ c: Ctx) async throws {
        let id = UUID(), s = Store.shared
        var failure: Error?
        let t = Task { @MainActor in
            do { try await self.exec(acts, c) } catch { failure = error }
        }
        tasks[id] = t; s.running += 1
        await t.value
        tasks[id] = nil; s.running = max(0, s.running - 1)
        if let failure { throw failure }
    }

    func exec(_ list: [Action], _ c: Ctx) async throws {
        for a in list where a.enabled {
            try Task.checkCancellation()
            do { try await one(a, c) }
            catch let f as Flow { throw f }
            catch {
                if c.failed == nil { c.failed = Catalog.actionSpec[a.type]?.title ?? a.type }
                throw error
            }
        }
    }

    // MARK: helpers
    private func deliver(_ s: String, _ a: Action, _ c: Ctx) async {
        switch a.p["out"] ?? "Discard" {
        case "Variable":
            let n = c.x(a.p["var"] ?? "")
            Store.shared.setVar(n.isEmpty ? "Local__Result" : n, s, c)
        case "Clipboard": Sys.setClip(s)
        case "Display": if s.count < 90 { Sys.largeType(s, seconds: 3) } else { await Sys.alertAsync("Result", String(s.prefix(3000))) }
        case "Notification": Sys.notify("Macro Maestro", s)
        case "Type": await Sys.settle(); await Sys.type(s)
        case "Paste": await Sys.paste(s)
        default: break
        }
    }

    private func trimmed(_ s: String) -> String {
        var t = s
        while t.hasSuffix("\n") || t.hasSuffix("\r") { t.removeLast() }
        return t
    }

    func transform(_ op: String, _ s: String) -> String {
        switch op {
        case "Uppercase": return s.uppercased()
        case "Lowercase": return s.lowercased()
        case "Capitalize Words": return s.capitalized
        case "Trim Whitespace": return s.trimmingCharacters(in: .whitespacesAndNewlines)
        case "Reverse": return String(s.reversed())
        case "Sort Lines": return s.components(separatedBy: "\n").sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.joined(separator: "\n")
        case "Unique Lines":
            var seen = Set<String>()
            return s.components(separatedBy: "\n").filter { seen.insert($0).inserted }.joined(separator: "\n")
        case "Reverse Lines": return s.components(separatedBy: "\n").reversed().joined(separator: "\n")
        case "URL Encode":
            var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
            return s.addingPercentEncoding(withAllowedCharacters: ok) ?? s
        case "URL Decode": return s.removingPercentEncoding ?? s
        case "Base64 Encode": return Data(s.utf8).base64EncodedString()
        case "Base64 Decode": return Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)).map { String(decoding: $0, as: UTF8.self) } ?? s
        case "Length": return String(s.count)
        case "Remove Line Breaks": return s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        case "Number Lines": return s.components(separatedBy: "\n").enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        default: return s
        }
    }

    private func jsonString(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        }
        if v is NSNull { return "null" }
        if let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]) { return String(decoding: d, as: UTF8.self) }
        return ""
    }
    private func jsonGet(_ text: String, _ path: String) -> String {
        guard let d = text.data(using: .utf8), var cur = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else { return "" }
        for key in path.split(separator: ".").map(String.init) {
            if let arr = cur as? [Any], let i = Int(key), arr.indices.contains(i) { cur = arr[i] }
            else if let dict = cur as? [String: Any], let v = dict[key] { cur = v }
            else { return "" }
        }
        return jsonString(cur)
    }
    func setPath(_ obj: Any?, _ keys: ArraySlice<String>, _ value: Any) throws -> Any {
        guard let k = keys.first else { return value }
        let rest = keys.dropFirst()
        if var arr = obj as? [Any] {
            guard let i = Int(k), i >= 0, i <= 100_000 else { throw ActionError("Bad array index “\(k)” (0 to 100000)") }
            while arr.count <= i { arr.append(NSNull()) }
            arr[i] = try setPath(arr[i], rest, value)
            return arr
        }
        if let obj, !(obj is NSNull), !(obj is [String: Any]) { throw ActionError("Cannot set “\(k)” inside a plain value") }
        var dict = (obj as? [String: Any]) ?? [:]
        dict[k] = try setPath(dict[k], rest, value)
        return dict
    }

    static func downloadName(_ url: URL) -> String {
        let n = url.lastPathComponent
        return n.isEmpty || n == "." || n == ".." || n.contains("/") ? "download" : n
    }

    /// Puts a downloaded file at `path`. Never removes a folder; replaces a file atomically.
    static func place(_ tmp: URL, at path: String) throws {
        var isDir: ObjCBool = false
        let dest = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            if isDir.boolValue { throw ActionError("Cannot save over a folder: " + path) }
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
        } else { try FileManager.default.moveItem(at: tmp, to: dest) }
    }

    static func numberRange(_ src: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "(-?[0-9]+)\\s*(?:\\.{2,3}|…|-|to|\\s)\\s*(-?[0-9]+)"),
              let m = re.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)),
              let ra = Range(m.range(at: 1), in: src), let rb = Range(m.range(at: 2), in: src),
              let a = Int(src[ra]), let b = Int(src[rb]),
              abs(a) <= 1_000_000_000, abs(b) <= 1_000_000_000, abs(b - a) <= 100_000 else { return [] }
        return (a <= b ? Array(a...b) : Array((b...a).reversed())).map(String.init)
    }

    private func point(_ x: String, _ y: String, _ rel: String) -> CGPoint {
        let dx = Double(x.trimmingCharacters(in: .whitespaces)) ?? 0, dy = Double(y.trimmingCharacters(in: .whitespaces)) ?? 0
        switch rel {
        case "Window":
            if let w = Sys.frontWindow(), let f = Sys.winFrame(w) { return CGPoint(x: f.minX + dx, y: f.minY + dy) }
            return CGPoint(x: dx, y: dy)
        case "Current Position":
            let m = Sys.mouseLoc
            return CGPoint(x: m.x + dx, y: m.y + dy)
        default: return CGPoint(x: dx, y: dy)
        }
    }

    private func menuScript(_ app: String, _ path: String) -> String? {
        let parts = path.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        var expr = "menu bar item \"\(Sys.asq(parts[0]))\" of menu bar 1"
        for p in parts.dropFirst() { expr = "menu item \"\(Sys.asq(p))\" of menu 1 of " + expr }
        let proc = app.isEmpty ? "first application process whose frontmost is true" : "process \"\(Sys.asq(app))\""
        return "tell application \"System Events\" to tell (\(proc)) to click \(expr)"
    }

    private func finish(_ r: (String, String, Int32), _ a: Action, _ c: Ctx) async throws {
        try Task.checkCancellation()
        if r.2 != 0 {
            let e = r.1.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ActionError(e.isEmpty ? "Script exited with status \(r.2)" : e)
        }
        await deliver(trimmed(r.0), a, c)
    }

    private func axPress(_ w: AXUIElement, _ attr: String) {
        var b: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, attr as CFString, &b) == .success, let b { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
    }

    private func browserScript(_ kind: String) -> (String, String)? {
        guard let name = Sys.frontApp?.localizedName else { return nil }
        let isURL = kind == "URL"
        switch name {
        case "Safari": return (name, "tell application \"Safari\" to return \(isURL ? "URL" : "name") of front document")
        case "Google Chrome", "Brave Browser", "Microsoft Edge", "Chromium", "Vivaldi", "Opera":
            return (name, "tell application \"\(name)\" to return \(isURL ? "URL" : "title") of active tab of front window")
        default: return nil
        }
    }

    // MARK: single action
    func one(_ a: Action, _ c: Ctx) async throws {
        let spec = Catalog.actionSpec[a.type]
        func raw(_ k: String) -> String { a.p[k] ?? spec?.fields.first(where: { $0.k == k })?.def ?? "" }
        func v(_ k: String) -> String { c.x(raw(k)) }
        func num(_ k: String) -> Double { Double(v(k).trimmingCharacters(in: .whitespaces)) ?? 0 }
        func ival(_ k: String) -> Int { let d = num(k); return d.isFinite ? Int(max(-1e9, min(1e9, d))) : 0 }
        let st = Store.shared

        switch a.type {
        // ---- text
        case "typeText":
            let delay = min(500, max(0, ival("delay")))
            // Key codes are read from the stored text before tokens expand, so clipboard text can't press keys.
            let steps = try raw("codes") == "1" ? KeyScript.parse(raw("text")) : [.text(raw("text"))]
            await Sys.settle()
            for step in steps {
                try Task.checkCancellation()
                switch step {
                case .text(let t): await Sys.type(c.x(t), delay: delay)
                case .key(let m, let k, let n): for _ in 0..<n { try Task.checkCancellation(); await Sys.tap(k, m) }
                case .wait(let ms): try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                }
            }
        case "pasteText": await Sys.paste(v("text"))
        case "setVar": st.setVar(v("name"), v("text"), c)
        case "calcVar":
            let e = v("expr")
            guard let r = Tok.calc(e, c), r.isFinite else { throw ActionError("Cannot calculate “\(e)” (bad syntax, unknown variable or division by zero)") }
            st.setVar(v("name"), Tok.fmt(r), c)
        case "appendVar": st.setVar(v("name"), st.getVar(v("name"), c) + v("text"), c)
        case "prependVar": st.setVar(v("name"), v("text") + st.getVar(v("name"), c), c)
        case "dateVar":
            let f = DateFormatter(); f.dateFormat = v("fmt")
            st.setVar(v("name"), f.string(from: Date()), c)
        case "replaceVar":
            let src = st.getVar(v("name"), c), find = v("find"), rep = v("repl")
            let nocase = raw("nocase") == "1"
            if raw("regex") == "1" {
                guard let re = try? NSRegularExpression(pattern: find, options: nocase ? [.caseInsensitive] : []) else { throw ActionError("Invalid regular expression") }
                st.setVar(v("name"), re.stringByReplacingMatches(in: src, range: NSRange(src.startIndex..., in: src), withTemplate: rep), c)
            } else {
                st.setVar(v("name"), src.replacingOccurrences(of: find, with: rep, options: nocase ? [.caseInsensitive] : []), c)
            }
        case "regexVar":
            let src = st.getVar(v("name"), c)
            guard let re = try? NSRegularExpression(pattern: v("pattern")) else { throw ActionError("Invalid regular expression") }
            var out = ""
            if let m = re.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)) {
                let g = ival("group")
                if g >= 0 && g < m.numberOfRanges, let r = Range(m.range(at: g), in: src) { out = String(src[r]) }
            }
            let into = v("into")
            st.setVar(into.isEmpty ? v("name") : into, out, c)
        case "transformVar": st.setVar(v("name"), transform(raw("op"), st.getVar(v("name"), c)), c)
        case "jsonGet":
            let into = v("into")
            st.setVar(into.isEmpty ? v("name") : into, jsonGet(st.getVar(v("name"), c), v("path")), c)
        case "jsonSet":
            let text = st.getVar(v("name"), c)
            let root: Any? = text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
            let val = v("value")
            let parsed: Any = val.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) } ?? val
            let keys = v("path").split(separator: ".").map(String.init)
            if root == nil && !keys.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw ActionError("Variable does not hold JSON; left unchanged") }
            let newRoot = try setPath(root, keys[...], parsed)
            if let d = try? JSONSerialization.data(withJSONObject: newRoot, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) {
                st.setVar(v("name"), String(decoding: d, as: UTF8.self), c)
            }
        case "incVar":
            let cur = Double(st.getVar(v("name"), c).trimmingCharacters(in: .whitespaces)) ?? 0
            st.setVar(v("name"), Tok.fmt(cur + num("by")), c)
        case "deleteVar": st.delVar(v("name"), c)

        // ---- clipboard
        case "copy": try await Sys.copyKey(8)
        case "cut": try await Sys.copyKey(7)
        case "paste": await Sys.settle(); await Sys.tap(9, Keys.cmd)
        case "setClip": Sys.setClip(v("text"))
        case "plainClip": Sys.setClip(Sys.clip)
        case "clipToVar": st.setVar(v("name"), Sys.clip, c)
        case "clearClip": NSPasteboard.general.clearContents(); Clip.own()
        case "clipHistory": Panels.showClipboard()
        case "pasteHist":
            let n = ival("n")
            guard n >= 0, st.clips.indices.contains(n) else { throw ActionError("No clipboard history item \(n) back") }
            await Sys.paste(st.clips[n].text)
        case "saveClip":
            try await Sys.copyKey(8)
            st.variables["NamedClipboard__" + v("name")] = Sys.clip
        case "pasteNamed":
            guard let t = st.variables["NamedClipboard__" + v("name")] else { throw ActionError("No clipboard named “\(v("name"))”") }
            await Sys.paste(t)

        // ---- keyboard & mouse
        case "keystroke":
            let keys = raw("key").split(separator: " ").compactMap { Keys.parse(String($0)) }
            guard !keys.isEmpty else { throw ActionError("No keystroke set") }
            await Sys.settle()
            for _ in 0..<min(1000, max(1, ival("count"))) {
                try Task.checkCancellation()
                for k in keys { await Sys.tap(k.1, k.0) }
            }
        case "mouseMove": Sys.post(.mouseMoved, point(v("x"), v("y"), raw("rel")), .left, 0)
        case "mouseClick":
            let b = ["Left": 0, "Right": 1, "Middle": 2][raw("button")] ?? 0
            Sys.click(point(v("x"), v("y"), raw("rel")), button: b, count: min(10, max(1, ival("clicks"))))
        case "mouseDrag": await Sys.drag(CGPoint(x: num("x1"), y: num("y1")), CGPoint(x: num("x2"), y: num("y2")))
        case "scroll": Sys.scroll(ival("dx"), ival("dy"))

        // ---- applications
        case "activateApp": try await Sys.activate(v("app"))
        case "quitApp": Sys.running(v("app"))?.terminate()
        case "forceQuit": Sys.running(v("app"))?.forceTerminate()
        case "hideApp": (v("app").trimmingCharacters(in: .whitespaces).isEmpty ? Sys.frontApp : Sys.running(v("app")))?.hide()
        case "hideOthers":
            let me = NSRunningApplication.current, front = Sys.frontApp
            for r in NSWorkspace.shared.runningApplications where r.activationPolicy == .regular && r != front && r != me { r.hide() }
        case "prevApp": if let p = Sys.prevApp { Sys.focus(p) }
        case "openThing": Sys.open(v("path"), app: v("app"))
        case "openURL": Sys.open(Sys.webURL(v("url")), app: v("app"))
        case "webSearch":
            let bases = ["Google": "https://www.google.com/search?q=", "DuckDuckGo": "https://duckduckgo.com/?q=", "Bing": "https://www.bing.com/search?q=",
                         "Wikipedia": "https://en.wikipedia.org/w/index.php?search=", "YouTube": "https://www.youtube.com/results?search_query=",
                         "Apple Maps": "https://maps.apple.com/?q=", "GitHub": "https://github.com/search?q="]
            var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
            let q = v("query").trimmingCharacters(in: .whitespacesAndNewlines).addingPercentEncoding(withAllowedCharacters: ok) ?? ""
            Sys.open((bases[raw("engine")] ?? bases["Google"]!) + q)
        case "selectMenu":
            guard let s = menuScript(v("app"), v("path")) else { throw ActionError("Menu path needs at least two parts, like File > Save") }
            let r = await Sys.osa(s)
            if r.2 != 0 { throw ActionError(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
        case "pressButton":
            let app = v("app"), b = Sys.asq(v("button"))
            let proc = app.isEmpty ? "first application process whose frontmost is true" : "process \"\(Sys.asq(app))\""
            let s = "tell application \"System Events\" to tell (\(proc))\ntry\nclick button \"\(b)\" of window 1\non error\ntry\nclick button \"\(b)\" of sheet 1 of window 1\non error\nclick button \"\(b)\" of toolbar 1 of window 1\nend try\nend try\nend tell"
            let r = await Sys.osa(s)
            if r.2 != 0 { throw ActionError("Could not press “\(v("button"))”") }
        case "frontApp":
            let f = Sys.frontApp
            switch raw("kind") {
            case "Bundle ID": st.setVar(v("name"), f?.bundleIdentifier ?? "", c)
            case "Path": st.setVar(v("name"), f?.bundleURL?.path ?? "", c)
            case "Window Title": st.setVar(v("name"), Sys.windowTitle(), c)
            default: st.setVar(v("name"), f?.localizedName ?? "", c)
            }
        case "browser":
            guard let (_, s) = browserScript(raw("kind")) else { throw ActionError("The front application is not a supported browser") }
            let r = await Sys.osa(s)
            if r.2 != 0 { throw ActionError(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            st.setVar(v("name"), trimmed(r.0), c)

        // ---- windows
        case "windowMove":
            guard AXIsProcessTrusted() else { throw ActionError("Grant Accessibility access to move windows") }
            guard let w = Sys.frontWindow(), let cur = Sys.winFrame(w) else { throw ActionError("No front window") }
            let scr = Sys.screens()
            guard !scr.isEmpty else { return }
            let center = CGPoint(x: cur.midX, y: cur.midY)
            let ci = scr.firstIndex { $0.full.contains(center) } ?? 0
            var ti = ci
            switch raw("screen") {
            case "Main": ti = 0
            case "Next": ti = (ci + 1) % scr.count
            case "Previous": ti = (ci - 1 + scr.count) % scr.count
            default: break
            }
            let custom = CGRect(x: num("x"), y: num("y"), width: num("w"), height: num("h"))
            Sys.setWinFrame(w, Sys.areaRect(raw("area"), scr[ti].vis, cur, custom))
        case "windowAction":
            guard AXIsProcessTrusted() else { throw ActionError("Grant Accessibility access to control windows") }
            guard let w = Sys.frontWindow() else { throw ActionError("No front window") }
            switch raw("op") {
            case "Minimize": AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            case "Close": axPress(w, kAXCloseButtonAttribute)
            case "Zoom": axPress(w, kAXZoomButtonAttribute)
            case "Toggle Full Screen":
                var cur: CFTypeRef?
                let on = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &cur) == .success && (cur as? Bool ?? false)
                AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (!on) as CFBoolean)
            default: AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }

        // ---- files
        case "readFile":
            let p = Sys.expand(v("path"))
            guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { throw ActionError("Cannot read \(p)") }
            st.setVar(v("name"), t, c)
        case "writeFile":
            let p = Sys.expand(v("path")), t = v("text")
            if raw("append") == "1", let h = FileHandle(forWritingAtPath: p) {
                h.seekToEndOfFile(); h.write(Data(t.utf8)); try? h.close()
            } else {
                do { try t.write(toFile: p, atomically: true, encoding: .utf8) } catch { throw ActionError("Cannot write \(p)") }
            }
        case "copyFile", "moveFile":
            let s = Sys.expand(v("src"))
            var d = Sys.expand(v("dest"))
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { d += "/" + (s as NSString).lastPathComponent }
            do {
                if a.type == "copyFile" { try FileManager.default.copyItem(atPath: s, toPath: d) } else { try FileManager.default.moveItem(atPath: s, toPath: d) }
            } catch { throw ActionError(error.localizedDescription) }
        case "trashFile":
            do { try FileManager.default.trashItem(at: URL(fileURLWithPath: Sys.expand(v("path"))), resultingItemURL: nil) } catch { throw ActionError(error.localizedDescription) }
        case "makeFolder":
            do { try FileManager.default.createDirectory(atPath: Sys.expand(v("path")), withIntermediateDirectories: true) } catch { throw ActionError(error.localizedDescription) }
        case "revealFile": NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Sys.expand(v("path")))])
        case "finderSel":
            let s = "tell application \"Finder\"\nset o to {}\nrepeat with i in (selection as alias list)\nset end of o to POSIX path of i\nend repeat\nset AppleScript's text item delimiters to linefeed\nreturn o as text\nend tell"
            let r = await Sys.osa(s)
            if r.2 != 0 { throw ActionError(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            st.setVar(v("name"), trimmed(r.0), c)
        case "chooseFile":
            let dirOnly = raw("folder") == "1", msg = v("msg")
            let r0: String? = await Sys.modalAsync {
                let p = NSOpenPanel(); p.canChooseFiles = !dirOnly; p.canChooseDirectories = dirOnly; p.message = msg
                return p.runModal() == .OK ? p.url?.path : nil
            }
            guard let path = r0 else { throw Flow.cancel(nil) }
            st.setVar(v("name"), path, c)
        case "download":
            guard let url = URL(string: v("url")) else { throw ActionError("Invalid URL") }
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw ActionError("Download failed: HTTP \(h.statusCode)") }
            var d = Sys.expand(v("dest"))
            if d.isEmpty { throw ActionError("Choose where to save the download") }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { d += "/" + Engine.downloadName(url) }
            try Engine.place(tmp, at: d)

        // ---- system
        case "notify": Sys.notify(v("title").isEmpty ? "Macro Maestro" : v("title"), v("text"), sound: raw("sound") == "1")
        case "displayText":
            switch raw("mode") {
            case "Alert": await Sys.alertAsync("Macro Maestro", v("text"))
            case "Notification": Sys.notify("Macro Maestro", v("text"))
            default: Sys.largeType(v("text"))
            }
        case "prompt":
            let title = v("title"), msg = v("msg"), def = v("def")
            let r: String? = await Sys.modalAsync {
                let al = NSAlert(); al.messageText = title.isEmpty ? "Macro Maestro" : title; al.informativeText = msg
                let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)); tf.stringValue = def
                al.accessoryView = tf; al.addButton(withTitle: "OK"); al.addButton(withTitle: "Cancel"); al.window.initialFirstResponder = tf
                return al.runModal() == .alertFirstButtonReturn ? tf.stringValue : nil
            }
            guard let r else { throw Flow.cancel(nil) }
            st.setVar(v("name"), r, c)
        case "promptList":
            let title = v("title"), items = v("items").components(separatedBy: "\n").filter { !$0.isEmpty }
            let r: String? = await Sys.modalAsync {
                let al = NSAlert(); al.messageText = title.isEmpty ? "Choose" : title
                let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false); pop.addItems(withTitles: items)
                al.accessoryView = pop; al.addButton(withTitle: "OK"); al.addButton(withTitle: "Cancel")
                return al.runModal() == .alertFirstButtonReturn ? pop.titleOfSelectedItem : nil
            }
            guard let r else { throw Flow.cancel(nil) }
            st.setVar(v("name"), r, c)
        case "numberMenu":
            let items = v("items").components(separatedBy: .newlines).filter { !$0.isEmpty }
            guard let r = try await NumberMenu.choose(title: v("title"), items: items, modes: v("modes").components(separatedBy: .newlines)) else { throw Flow.cancel(nil) }
            st.setVar(v("name"), r, c)
        case "confirm":
            let choice = try await ConfirmMenu.ask(title: v("title"), message: v("msg"), extra: v("dot"))
            if choice == .restore { try await exec([Action(type: "unhideAll")], c) }
            if choice != .confirm { throw Flow.cancel(nil) }
            if ConfirmMenu.keyStamp > 0 {
                let ms = Double(DispatchTime.now().uptimeNanoseconds - ConfirmMenu.keyStamp) / 1_000_000
                DispatchQueue.main.async { MainActor.assumeIsolated { Store.shared.addLog("Confirm menu", String(format: "Continued %.1f ms after Enter", ms), false) } }
            }
        case "hideAll":
            let began = ProcessInfo.processInfo.systemUptime
            let left = await HideAll.run()
            let ms = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
            st.addLog("Hide all", left.isEmpty ? "Confirmed hidden in " + String(ms) + " ms" + (HideAll.slow.isEmpty ? "" : " (slow: " + HideAll.slow.sorted().joined(separator: ", ") + ")") : "Still showing: " + left.joined(separator: ", "), !left.isEmpty)
        case "unhideAll":
            let n = await HideAll.restore()
            st.addLog("Unhide", n == 0 ? "Nothing saved to bring back" : "Brought back " + String(n) + " apps", false)
        case "speak":
            var args = ["--", v("text")]
            if !v("voice").isEmpty { args = ["-v", v("voice")] + args }
            _ = await Sys.run("/usr/bin/say", args)
        case "playSound":
            let s = v("sound")
            let snd = NSSound(named: NSSound.Name(s)) ?? NSSound(contentsOfFile: Sys.expand(s), byReference: true)
            snd?.play()
        case "beep": NSSound.beep()
        case "volume":
            switch raw("op") {
            case "Mute": _ = await Sys.osa("set volume output muted true")
            case "Unmute": _ = await Sys.osa("set volume output muted false")
            case "Toggle Mute": _ = await Sys.osa("set volume output muted (not (output muted of (get volume settings)))")
            default: _ = await Sys.osa("set volume output volume \(max(0, min(100, ival("level"))))")
            }
        case "lockScreen":
            if Sys.lockNow() { break }
            let cg = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
            if FileManager.default.fileExists(atPath: cg) { _ = await Sys.run(cg, ["-suspend"]) }
            else { _ = await Sys.osa("tell application \"System Events\" to keystroke \"q\" using {control down, command down}") }
        case "sleepDisplay": _ = await Sys.run("/usr/bin/pmset", ["displaysleepnow"])
        case "sleepSystem": _ = await Sys.run("/usr/bin/pmset", ["sleepnow"])
        case "screensaver": _ = await Sys.run("/usr/bin/open", ["-a", "ScreenSaverEngine"])
        case "power":
            let verb = ["Restart": "restart", "Shut Down": "shut down", "Log Out": "log out"][raw("op")] ?? "log out"
            _ = await Sys.osa("tell application \"System Events\" to \(verb)")
        case "darkMode":
            let s: String
            switch raw("mode") {
            case "Dark": s = "tell application \"System Events\" to tell appearance preferences to set dark mode to true"
            case "Light": s = "tell application \"System Events\" to tell appearance preferences to set dark mode to false"
            default: s = "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
            }
            let r = await Sys.osa(s)
            if r.2 != 0 { throw ActionError(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
        case "screenshot":
            var args: [String] = []
            switch raw("mode") {
            case "Window": args += ["-iw"]
            case "Full Screen": break
            default: args += ["-i"]
            }
            if raw("dest") == "Clipboard" { args.append("-c") }
            else {
                var p = v("path")
                if p.isEmpty { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; p = "~/Desktop/Screenshot \(f.string(from: Date())).png" }
                args.append(Sys.expand(p))
            }
            _ = await Sys.run("/usr/sbin/screencapture", args)
        case "ocr":
            let tmp = NSTemporaryDirectory() + "mm-ocr-\(UUID().uuidString).png"
            _ = await Sys.run("/usr/sbin/screencapture", ["-i", tmp])
            guard let img = NSImage(contentsOfFile: tmp) else { throw Flow.cancel(nil) }
            try? FileManager.default.removeItem(atPath: tmp)
            st.setVar(v("name"), await Sys.ocr(img), c)
        case "shortcut":
            var args = ["run", v("name")]
            if !v("input").isEmpty {
                let tmp = NSTemporaryDirectory() + "mm-in-\(UUID().uuidString).txt"
                FileManager.default.createFile(atPath: tmp, contents: Data(v("input").utf8), attributes: [.posixPermissions: 0o600])
                args += ["-i", tmp]
            }
            defer { if let i = args.firstIndex(of: "-i") { try? FileManager.default.removeItem(atPath: args[i + 1]) } }
            let r = await Sys.run("/usr/bin/shortcuts", args)
            if r.2 != 0 { throw ActionError(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }

        // ---- scripting
        case "shell":
            let interp = raw("interp").isEmpty ? "/bin/zsh" : raw("interp")
            let (s, env) = Safe.expand(raw("script"), interp.contains("python") ? .python : .shell, c)
            try await finish(await Sys.run(interp, ["-c", s], env: env), a, c)
        case "applescript":
            let (s, env) = Safe.expand(raw("script"), .applescript, c)
            try await finish(await Sys.osa(s, env: env), a, c)
        case "jxa":
            let (s, env) = Safe.expand(raw("script"), .javascript, c)
            try await finish(await Sys.osa(s, js: true, env: env), a, c)
        case "http":
            guard let url = URL(string: v("url")) else { throw ActionError("Invalid URL") }
            var req = URLRequest(url: url); req.httpMethod = raw("method").isEmpty ? "GET" : raw("method"); req.timeoutInterval = 60
            for line in v("headers").components(separatedBy: "\n") {
                if let i = line.firstIndex(of: ":") {
                    req.setValue(line[line.index(after: i)...].trimmingCharacters(in: .whitespaces), forHTTPHeaderField: String(line[..<i]).trimmingCharacters(in: .whitespaces))
                }
            }
            let body = v("body")
            if !body.isEmpty { req.httpBody = Data(body.utf8) }
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let h = resp as? HTTPURLResponse { st.setVar("Local__HTTPStatus", String(h.statusCode), c) }
            if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw ActionError("HTTP \(h.statusCode) from \(url.host ?? "server")") }
            await deliver(String(decoding: data, as: UTF8.self), a, c)

        // ---- control flow
        case "ifThen":
            if await Cond.all(a.conds, any: a.anyCond, c) { try await exec(a.kids, c) } else { try await exec(a.elseKids, c) }
        case "whileLoop":
            var n = 0
            while n < 100_000, await Cond.all(a.conds, any: a.anyCond, c) {
                n += 1; try await Task.sleep(nanoseconds: 1_000_000)
                try Task.checkCancellation()
                do { try await exec(a.kids, c) } catch Flow.brk { break } catch Flow.cont { continue }
            }
            if n >= 100_000 { throw ActionError("While loop stopped after 100000 passes") }
        case "repeatN":
            let n = ival("count")
            if n > 0 {
                for i in 1...min(n, 1_000_000) {
                    st.setVar("Local__Index", String(i), c)
                    do { try await exec(a.kids, c) } catch Flow.brk { break } catch Flow.cont { continue }
                }
            }
        case "forEach":
            let src = v("src")
            var items: [String] = []
            switch raw("coll") {
            case "Split by Delimiter": items = src.components(separatedBy: v("delim").isEmpty ? "," : v("delim"))
            case "Files in Folder":
                let d = Sys.expand(src)
                items = ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).sorted().map { d + "/" + $0 }
            case "Numbers in Range":
                items = Engine.numberRange(src)
            case "Running Applications": items = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.localizedName }
            case "Clipboard History": items = st.clips.map { $0.text }
            default: items = src.components(separatedBy: .newlines)
            }
            let name = raw("var").isEmpty ? "Local__Item" : raw("var")
            for (i, it) in items.enumerated() {
                st.setVar(name, it, c); st.setVar("Local__Index", String(i + 1), c)
                do { try await exec(a.kids, c) } catch Flow.brk { break } catch Flow.cont { continue }
            }
        case "switchCase":
            let val = v("value")
            var ran = false, def: Action?
            for k in a.kids where k.enabled && k.type == "caseOf" {
                let m = c.x(k.p["match"] ?? "")
                if m.isEmpty { def = k; continue }
                let hit = k.p["regex"] == "1" ? val.range(of: m, options: .regularExpression) != nil : val.caseInsensitiveCompare(m) == .orderedSame
                if hit { try await exec(k.kids, c); ran = true; break }
            }
            if !ran, let d = def { try await exec(d.kids, c) }
        case "caseOf": break
        case "tryCatch":
            do { try await exec(a.kids, c); c.failed = nil }
            catch let f as Flow { throw f }
            catch let e as CancellationError { throw e }
            catch {
                let msg = (error as? ActionError)?.msg ?? error.localizedDescription
                c.failed = nil
                st.setVar(raw("errvar").isEmpty ? "Local__Error" : raw("errvar"), msg, c)
                try await exec(a.elseKids, c)
            }
        case "group": try await exec(a.kids, c)
        case "pause":
            let secs = num("secs")
            try await Task.sleep(nanoseconds: UInt64(min(max(0, secs.isFinite ? secs : 0), 604_800) * 1_000_000_000))
        case "pauseUntil":
            let timeout = num("timeout")
            let start = Date()
            while !(await Cond.all(a.conds, any: a.anyCond, c)) {
                if timeout > 0 && Date().timeIntervalSince(start) > timeout {
                    if raw("then") == "Cancel Macro" { throw Flow.cancel("Timed out waiting") }
                    break
                }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        case "cancel": throw Flow.cancel(v("msg"))
        case "cancelAll": cancelAll(); throw Flow.cancel(nil)
        case "breakLoop": throw Flow.brk
        case "continueLoop": throw Flow.cont
        case "comment": break

        // ---- macro maestro
        case "runMacro":
            guard let m = st.find(v("name")) else { throw ActionError("Macro not found: \(v("name"))") }
            guard c.depth < 16 else { throw ActionError("Macros are nested too deeply") }
            let sub = Ctx(macro: m.name, trigger: c.trigger, depth: c.depth + 1)
            guard m.enabled else { st.addLog(c.macro, "Skipped disabled macro “" + m.name + "”"); break }
            guard await Cond.all(m.conds, any: m.anyCond, sub) else { break }
            do { try await exec(m.actions, sub) } catch Flow.cancel(_) {} catch Flow.brk {} catch Flow.cont {}
        case "enableMacro":
            let name = v("name")
            func newState(_ cur: Bool) -> Bool { raw("op") == "Enable" ? true : raw("op") == "Disable" ? false : !cur }
            if let m = st.find(name) { st.setMacroEnabled(m.id, newState(m.enabled)) }
            else if let gi = st.groups.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { st.groups[gi].enabled = newState(st.groups[gi].enabled) }
            else { throw ActionError("No macro or group named “\(name)”") }
        case "showPalette": Panels.showPalette(group: v("group"))

        default: throw ActionError("Unknown action: \(a.type)")
        }
    }
}
