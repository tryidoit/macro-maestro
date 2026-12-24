import AppKit
import CryptoKit

/// `MacroMaestro --self-test`: runs against a temporary data folder, never the real one.
@MainActor
enum SelfTest {
    static var failed = 0, passed = 0
    static func check(_ ok: Bool, _ name: String) { if ok { passed += 1 } else { failed += 1; print("FAIL " + name) } }

    static func run() async {
        let st = Store.shared
        let c = Ctx(macro: "t")
        // 38: Not, for every condition type
        st.variables = ["v": "a"]
        for spec in Catalog.conditions {
            var k = Catalog.newCond(spec.type)
            if spec.type == "script" { k.p["script"] = "true" }
            let plain = await Cond.one(k, c); k.negate = true
            let flipped = await Cond.one(k, c)
            check(plain != flipped, "Not flips " + spec.type)
            if spec.type != "script" { check(Cond.sync(k, c) == flipped, "sync Not " + spec.type) }
        }
        // 1, 39: download names and replacement
        for u in ["https://a.com/x/..", "https://a.com/", "https://a.com/."] { let n = Engine.downloadName(URL(string: u)!); check(n != ".." && n != "." && n != "/" && !n.isEmpty, "download name " + u) }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mmt-" + UUID().uuidString)
        try? fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        func tmp() -> URL { let u = root.appendingPathComponent(UUID().uuidString); try? Data("new".utf8).write(to: u); return u }
        check((try? Engine.place(tmp(), at: root.appendingPathComponent("sub").path)) == nil && fm.fileExists(atPath: root.appendingPathComponent("sub").path), "never replaces a folder")
        let f = root.appendingPathComponent("f"); try? Data("old".utf8).write(to: f)
        try? Engine.place(tmp(), at: f.path)
        check((try? String(contentsOf: f, encoding: .utf8)) == "new", "replaces a file")
        // 8, 9: hostile values are data, not code
        let marker = root.appendingPathComponent("pwned").path
        let evil = "x'\"; touch " + marker + "; $(touch " + marker + ") `touch " + marker + "` \nEOF\n\\"
        st.variables["e"] = evil
        for script in ["printf %s %Variable%e%", "printf %s \"%Variable%e%\"", "printf %s '%Variable%e%'", "printf %s \"$(printf %s \"%Variable%e%\")\"", "cat <<EOF\n%Variable%e%\nEOF", "cat <<'EOF'\n%Variable%e%\nEOF", "# it's %Variable%e%\nprintf ok"] {
            let (s, env) = Safe.expand(script, .shell, c)
            let r = await Sys.run("/bin/zsh", ["-c", s], env: env)
            check(!fm.fileExists(atPath: marker), "shell injection: " + script); try? fm.removeItem(atPath: marker)
            if script.hasPrefix("printf %s") && !script.contains("$(") { check(r.0 == evil, "shell value kept: " + script + " -> " + r.1) }
        }
        for script in ["return \"%Variable%e%\"", "return %Variable%e%", "do shell script \"printf %s %Variable%e%\"", "do shell script \"printf %s '%Variable%e%'\"", "do shell script \"printf %s \\\"%Variable%e%\\\"\"", "-- %Variable%e%\nreturn 1"] {
            let (s, env) = Safe.expand(script, .applescript, c)
            let r = await Sys.osa(s, env: env)
            check(!fm.fileExists(atPath: marker), "applescript injection: " + script); try? fm.removeItem(atPath: marker)
            check(r.2 == 0, "applescript valid: " + script + " " + r.1)
        }
        for (lang, script) in [(Safe.Lang.python, "print(\"%Variable%e%\", end='')"), (.python, "print('''%Variable%e%''', end='')"), (.python, "print(%Variable%e%, end='')")] {
            let (s, env) = Safe.expand(script, lang, c)
            let r = await Sys.run("/usr/bin/python3", ["-c", s], env: env)
            check(r.2 == 0 && r.0 == evil && !fm.fileExists(atPath: marker), "python: " + script + " " + r.1)
        }
        // 3, 5, 57: JSON
        check((try? Engine.shared.setPath([1], ["-1"][...], 2)) == nil, "negative index")
        check((try? Engine.shared.setPath([1], ["999999999"][...], 2)) == nil, "huge index")
        st.variables["j"] = "not json"
        check((try? await Engine.shared.one(Action(type: "jsonSet", p: ["name": "j", "path": "a", "value": "1"]), c)) == nil && st.variables["j"] == "not json", "non-JSON kept")
        // 16, 17
        check(Engine.numberRange("-3-3") == (-3...3).map(String.init), "negative range")
        check(Engine.numberRange("1-3") == ["1", "2", "3"] && Engine.numberRange("3 1") == ["3", "2", "1"], "ranges")
        check(Tok.calc("1/0", c)?.isFinite != true && Tok.calc("nope+1", c) == nil && Tok.calc("2+3", c) == 5, "calc errors")
        // 40
        check(Keys.parse("0|-1") == nil && Keys.parse("-1|0") == nil && Keys.parse("0|53") != nil, "key bounds")
        // 52
        check(Sys.webURL("apple.com") == "https://apple.com" && Sys.webURL("mailto:a") == "mailto:a" && Sys.webURL("localhost:80") == "https://localhost:80", "web url")
        // typing keys
        for n in ["esc", "cmd+delete", "ctrl+opt+pad5", "pad+", "pad-", "cmd+plus", "fwddelete", "f20", "padenter", "shift+pageup", "cmd+,", "padclear", "pad."] {
            check(KeyName.parse(n).flatMap { KeyName.parse(KeyName.friendly($0)) } == KeyName.parse(n) && KeyName.parse(n) != nil, "key " + n)
        }
        check(KeyName.parseSequence("cmd+a delete esc")?.split(separator: " ").count == 3 && KeyName.parse("bogus") == nil, "sequence")
        check((try? KeyScript.parse("a{{b}{down*3}{wait 200}")) == [.text("a{b}"), .key(0, 125, 3), .wait(200)], "key script")
        check((try? KeyScript.parse("{nokey}")) == nil, "key script error")
        // 4, 15, 51
        check((try? MMTools.state(["what": "log", "n": -5])) != nil, "negative n")
        check((try? MMTools.saveMany(["macro": ["name": "x", "do": "nope"] as [String: Any]])) == nil, "bad list is an error")
        // 13
        let key = SymmetricKey(size: .bits256), data = Data("secret".utf8)
        let sealed = ClipCrypto.seal(data, key)
        check(sealed != nil && sealed != data && ClipCrypto.open(sealed!, key) == data, "clip encryption")
        // 50, scope
        var g = MacroGroup(); g.mode = "only"
        check(!TriggerManager.shared.allows(g, NSRunningApplication.current), "only with empty list")
        // old files still load
        let old = "[{\"name\":\"g\",\"macros\":[{\"name\":\"m\",\"actions\":[{\"type\":\"beep\"}]}]}]"
        check((try? JSONDecoder().decode([MacroGroup].self, from: Data(old.utf8)))?.first?.macros.first?.actions.count == 1, "old json")
        if let real = CommandLine.arguments.dropFirst(2).first {
            let groups = (try? Data(contentsOf: URL(fileURLWithPath: real))).flatMap { try? JSONDecoder().decode([MacroGroup].self, from: $0) }
            check(groups != nil, "given macros.json loads")
            if let groups { print("loaded groups " + String(groups.count) + " macros " + String(groups.reduce(0) { $0 + $1.macros.count })) }
        }
        try? fm.removeItem(at: root)
        print("self-test: " + String(passed) + " passed, " + String(failed) + " failed")
        exit(failed == 0 ? 0 : 1)
    }
}
