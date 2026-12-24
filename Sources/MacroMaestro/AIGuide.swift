import Foundation

extension MMTools {
    static let guideHead = #"""
    MACRO MAESTRO AI CONTROL. Tools: mm_guide (this doc), mm_state (read), mm_save (create/update macros), mm_do (run/enable/delete/act/...).
    FORMAT (JSON, unset fields use defaults):
     macro   {id?, name, group?, off?, notes?, on:[trigger], if:[cond], any?, do:[action]}
     trigger {t:type, field:value...}    cond {t:type, not?:true, field:value...}    action {t:type, field:value..., off?:true}
     keystroke key may be a space-separated sequence ("cmd+a delete esc"); also pad0-pad9 pad. pad+ pad- pad* pad/ padenter padclear fwddelete plus. typeText codes:true reads {esc} {cmd+a} {down*3} {wait 200} and {{ for a brace. hotkey then:"k" makes a leader sequence.
     Block actions (marked [block]) hold children in do:[...]; else:[...] where marked; conditions in if:[...] (any:true = OR, default AND).
     Keys: key:"cmd+shift+k" (mods cmd shift opt ctrl; keys a-z 0-9 f1-f20 return tab space esc delete left right up down home end pageup pagedown; a key with no modifier is allowed). Booleans: true/false. Any text field accepts %tokens%.
     mm_save with id updates only the parts you send (e.g. just do:[...]). Without id it creates a macro; groups are created by name.
     mm_do act runs actions now without saving. To read a result store it in a variable named Local* (e.g. out:"Variable", var:"LocalR"); it is returned.
    EXAMPLE {"name":"Sig","group":"Text","on":[{"t":"typed","text":";sig"}],"do":[{"t":"typeText","text":"Best,\nBT"}]}
    EXAMPLE {"name":"Snap left","on":[{"t":"hotkey","key":"ctrl+opt+left"}],"do":[{"t":"windowMove","area":"Left Half"}]}
    EXAMPLE {"name":"Smart paste","on":[{"t":"hotkey","key":"cmd+shift+v"}],"do":[{"t":"ifThen","if":[{"t":"app","app":"Safari","state":"Is Frontmost"}],"do":[{"t":"plainClip"},{"t":"paste"}],"else":[{"t":"paste"}]}]}
    """#
    static let tokens = #"""
    TOKENS (usable in any text field): %Variable%Name% %Calculate%1+2*3% %ICUDateTime%yyyy-MM-dd HH:mm% %Env%HOME% %Random%10% %PastClipboard%1% %SystemClipboard% %Date% %ShortDate% %LongDate% %Time% %FrontApplication% %CurrentMouse% %TriggerValue% %MacroName% %CurrentUser% %FullUserName% %ComputerName% %OSVersion% %RandomUnique%
    Variables: global by default; names starting with Local or Instance are private to one macro run.
    """#

    static func fieldLine(_ f: F) -> String {
        var s = "  \(f.k)"
        switch f.kind {
        case .choice(let c): s += " = " + c.joined(separator: " | ")
        case .bool: s += " (true/false, default \(f.def == "1" ? "true" : "false"))"
        case .number: s += " (number, default \(f.def))"
        case .key: s += " (key combo)"
        case .multi: s += " (multi-line text)"
        case .app: s += " (app name)"
        case .file: s += " (file path)"
        case .folder: s += " (folder path)"
        case .text: if !f.def.isEmpty { s += " (default \(f.def))" }
        }
        return s + "  - \(f.label)"
    }
    static func detail(_ s: Spec, _ kind: String) -> String {
        var h = "\(kind) \(s.type): \(s.title)"
        if s.block { h += " [block: children in do" + (s.hasElse ? ", else" : "") + "]" }
        if s.cond { h += " [conditions in if]" }
        return ([h] + s.fields.map(fieldLine)).joined(separator: "\n")
    }
    static func sig(_ s: Spec) -> String { s.fields.isEmpty ? s.type : "\(s.type)(\(s.fields.map { $0.k }.joined(separator: ",")))" }

    static func guide(_ topic: String) -> String {
        let t = topic.trimmingCharacters(in: .whitespaces)
        let trig = Catalog.triggers.map { detail($0, "trigger") }.joined(separator: "\n")
        let cond = Catalog.conditions.map { detail($0, "cond") }.joined(separator: "\n")
        let acts = Catalog.actions.map { detail($0, "action") }.joined(separator: "\n")
        switch t.lowercased() {
        case "triggers": return trig
        case "conds", "conditions": return cond
        case "actions": return acts
        case "tokens": return tokens
        case "all": return [guideHead, "TRIGGERS", trig, "CONDITIONS", cond, "ACTIONS", acts, tokens].joined(separator: "\n")
        case "":
            var o = [guideHead, "TRIGGERS (full)", trig, "CONDITIONS (full)", cond, "ACTIONS (type(fields); details: mm_guide topic=<type> or topic=actions)"]
            for c in Catalog.cats {
                let l = Catalog.actions.filter { $0.cat == c }.map(sig)
                if !l.isEmpty { o.append(c + ": " + l.joined(separator: " ")) }
            }
            o.append(tokens)
            return o.joined(separator: "\n")
        default:
            var o: [String] = []
            if let s = Catalog.actionSpec[t] { o.append(detail(s, "action")) }
            if let s = Catalog.trigSpec[t] { o.append(detail(s, "trigger")) }
            if let s = Catalog.condSpec[t] { o.append(detail(s, "cond")) }
            return o.isEmpty ? "unknown topic. Try triggers, conds, actions, tokens, all, or a type name. \(suggest(t, Array(Catalog.actionSpec.keys)))" : o.joined(separator: "\n")
        }
    }
}
