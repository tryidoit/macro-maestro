import Foundation
import AppKit

struct CalcErr: Error {}

struct Calc {
    private var s: [Character]
    private var i = 0
    private let lookup: (String) -> Double?
    init(_ t: String, lookup: @escaping (String) -> Double?) { s = Array(t); self.lookup = lookup }

    static func eval(_ t: String, lookup: @escaping (String) -> Double?) -> Double? {
        if t.count > 2000 { return nil }
        var c = Calc(t, lookup: lookup)
        guard let v = try? c.expr() else { return nil }
        _ = c.peek()
        return c.i == c.s.count ? v : nil
    }
    private mutating func peek() -> Character? {
        while i < s.count, s[i] == " " || s[i] == "\t" || s[i] == "\n" { i += 1 }
        return i < s.count ? s[i] : nil
    }
    private mutating func expr() throws -> Double {
        var v = try term()
        while let c = peek(), c == "+" || c == "-" {
            i += 1
            let r = try term()
            v = c == "+" ? v + r : v - r
        }
        return v
    }
    private mutating func term() throws -> Double {
        var v = try unary()
        while let c = peek(), c == "*" || c == "/" || c == "%" {
            i += 1
            let r = try unary()
            if c == "*" { v *= r } else if c == "/" { v /= r } else { v = fmod(v, r) }
        }
        return v
    }
    private mutating func unary() throws -> Double {
        if let c = peek(), c == "-" { i += 1; return -(try unary()) }
        if let c = peek(), c == "+" { i += 1; return try unary() }
        return try power()
    }
    private mutating func power() throws -> Double {
        let b = try primary()
        if let c = peek(), c == "^" { i += 1; return Foundation.pow(b, try unary()) }
        return b
    }
    private mutating func primary() throws -> Double {
        guard let c = peek() else { throw CalcErr() }
        if c == "(" {
            i += 1
            let v = try expr()
            guard peek() == ")" else { throw CalcErr() }
            i += 1
            return v
        }
        if c.isNumber || c == "." {
            var t = ""
            while i < s.count, s[i].isNumber || s[i] == "." { t.append(s[i]); i += 1 }
            guard let v = Double(t) else { throw CalcErr() }
            return v
        }
        if c.isLetter || c == "_" {
            var name = ""
            while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "_" { name.append(s[i]); i += 1 }
            if peek() == "(" {
                i += 1
                var args: [Double] = []
                if peek() == ")" { i += 1 } else {
                    while true {
                        args.append(try expr())
                        guard let d = peek() else { throw CalcErr() }
                        i += 1
                        if d == ")" { break }
                        if d != "," { throw CalcErr() }
                    }
                }
                return try call(name.lowercased(), args)
            }
            switch name.lowercased() {
            case "pi": return Double.pi
            case "e": return M_E
            default:
                guard let v = lookup(name) else { throw CalcErr() }
                return v
            }
        }
        throw CalcErr()
    }
    private func call(_ f: String, _ a: [Double]) throws -> Double {
        let x = a.first ?? 0
        switch f {
        case "sqrt": return sqrt(x)
        case "abs": return abs(x)
        case "round": return x.rounded()
        case "floor": return floor(x)
        case "ceil": return ceil(x)
        case "int", "trunc": return trunc(x)
        case "sin": return sin(x)
        case "cos": return cos(x)
        case "tan": return tan(x)
        case "asin": return asin(x)
        case "acos": return acos(x)
        case "atan": return atan(x)
        case "log": return log10(x)
        case "ln": return log(x)
        case "exp": return exp(x)
        case "sign": return x > 0 ? 1 : (x < 0 ? -1 : 0)
        case "min": return a.min() ?? 0
        case "max": return a.max() ?? 0
        case "pow": return a.count > 1 ? Foundation.pow(a[0], a[1]) : x
        case "mod": return a.count > 1 && a[1] != 0 ? fmod(a[0], a[1]) : 0
        case "random": return Double(Int.random(in: 1...(x.isFinite ? Int(max(1, min(x, 1e9))) : 1)))
        default: throw CalcErr()
        }
    }
}

@MainActor
enum Tok {
    static let withArg: Set<String> = ["Variable", "Calculate", "ICUDateTime", "ICUUTCDateTime", "Env", "Random", "PastClipboard"]

    static func fmt(_ v: Double) -> String {
        if v.isNaN || v.isInfinite { return "NaN" }
        if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.10f", v)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }

    static func calc(_ expr: String, _ c: Ctx?) -> Double? {
        // An unknown or non-numeric variable is an error; an existing empty one counts as 0.
        Calc.eval(expr, lookup: { n in
            let known = Store.isLocal(n) ? c?.locals[n] : Store.shared.variables[n]
            guard let t = known?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return t.isEmpty ? 0 : Double(t)
        })
    }

    static func expand(_ s: String, _ c: Ctx?, wrap: ((String, String) -> String)? = nil) -> String {
        guard s.contains("%") else { return s }
        let ch = Array(s)
        var out = ""
        var i = 0
        while i < ch.count {
            if ch[i] != "%" { out.append(ch[i]); i += 1; continue }
            var j = i + 1
            while j < ch.count, ch[j].isLetter || ch[j].isNumber { j += 1 }
            guard j < ch.count, ch[j] == "%", j > i + 1, j - i <= 30 else { out.append("%"); i += 1; continue }
            let name = String(ch[(i + 1)..<j])
            if withArg.contains(name) {
                var k = j + 1
                while k < ch.count, ch[k] != "%" { k += 1 }
                if k < ch.count {
                    let v = argValue(name, String(ch[(j + 1)..<k]), c)
                    out += wrap?(out, v) ?? v
                    i = k + 1
                    continue
                }
                out.append("%"); i += 1; continue
            }
            if let v = simple(name, c) { out += wrap?(out, v) ?? v; i = j + 1; continue }
            out.append("%"); i += 1
        }
        return out
    }

    private static func argValue(_ name: String, _ arg: String, _ c: Ctx?) -> String {
        switch name {
        case "Variable": return Store.shared.getVar(arg, c)
        case "Calculate":
            if let r = calc(arg, c), r.isFinite { return fmt(r) }
            Store.shared.addLog(c?.macro ?? "Token", "Cannot calculate “" + arg + "”", true)
            return ""
        case "ICUDateTime", "ICUUTCDateTime":
            let f = DateFormatter(); f.dateFormat = arg
            if name == "ICUUTCDateTime" { f.timeZone = TimeZone(identifier: "UTC") }
            return f.string(from: Date())
        case "Env": return ProcessInfo.processInfo.environment[arg] ?? ""
        case "Random": return String(Int.random(in: 0..<max(1, Int(arg) ?? 10)))
        case "PastClipboard":
            let n = Int(arg) ?? 1
            let cl = Store.shared.clips
            return cl.indices.contains(n) ? cl[n].text : ""
        default: return ""
        }
    }

    private static func simple(_ name: String, _ c: Ctx?) -> String? {
        func df(_ d: DateFormatter.Style, _ t: DateFormatter.Style) -> String {
            let f = DateFormatter(); f.dateStyle = d; f.timeStyle = t; return f.string(from: Date())
        }
        switch name {
        case "CurrentUser": return NSUserName()
        case "FullUserName": return NSFullUserName()
        case "SystemClipboard", "CurrentClipboard": return Sys.clip
        case "Date": return df(.short, .none)
        case "ShortDate": return df(.short, .none)
        case "LongDate": return df(.long, .none)
        case "Time": return df(.none, .short)
        case "FrontApplication": return Sys.frontApp?.localizedName ?? ""
        case "CurrentMouse": let p = Sys.mouseLoc; return "\(Int(p.x)),\(Int(p.y))"
        case "TriggerValue": return c?.trigger ?? ""
        case "MacroName": return c?.macro ?? ""
        case "ComputerName": return Host.current().localizedName ?? ""
        case "OSVersion": return ProcessInfo.processInfo.operatingSystemVersionString
        case "RandomUnique": return UUID().uuidString
        default: return nil
        }
    }
}
