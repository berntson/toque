import Foundation

// A hiding rule's selector. Most are plain CSS. The smart ones pick out what CSS can't: a box that says
// "Sponsored" (`:has-text`), what is two levels up from it (`:upward(2)`), what is styled some way
// (`:matches-css`). They become a list of steps that smart.js takes in the page.

struct PageSelector {
    enum Kind { case plain(String), styled(String), smart(String) }
    var kind: Kind
    /// Only at addresses like this (`:matches-path`), or, after `!`, unlike it.
    var path = ""

    /// uBlock's and AdGuard's names for the same step.
    static let steps: [String: String] = [
        "has-text": "text", "contains": "text", "-abp-contains": "text", "upward": "up", "nth-ancestor": "up", "xpath": "xpath",
        "matches-css": "css", "matches-css-before": "css-before", "matches-css-after": "css-after", "matches-attr": "attr",
        "matches-property": "prop", "matches-prop": "prop", "matches-media": "media", "min-text-length": "length", "others": "others",
        "watch-attr": "", "watch-attrs": "", "-abp-has": "has", "if": "has", "if-not": "not", "shadow": "shadow", "matches-path": "path"]
    static let actions: Set<String> = ["remove", "style", "remove-attr", "remove-class"]

    /// `braces`: AdGuard's `selector { declarations }`.
    static func parse(_ text: String, braces: Bool) -> PageSelector? {
        var sel = text.trimmingCharacters(in: .whitespaces), action: [String] = []
        if braces, sel.hasPrefix("@media"), let open = firstBrace(sel), sel.hasSuffix("}"), sel[sel.index(after: open)...].contains("{") {
            // `@media (…) { selector { declarations } }`
            guard case .styled(let inner)? = parse(String(sel[sel.index(after: open)...].dropLast()), braces: true)?.kind else { return nil }
            return PageSelector(kind: .styled(sel[..<open] + "{ " + inner + " }"))
        }
        if braces {
            guard let open = firstBrace(sel), sel.hasSuffix("}") else { return nil }
            let decl = sel[sel.index(after: open)...].dropLast().trimmingCharacters(in: .whitespaces)
            sel = sel[..<open].trimmingCharacters(in: .whitespaces)
            guard safe(decl), !sel.isEmpty else { return nil }
            action = decl.hasPrefix("remove:") && decl.contains("true") ? ["remove"] : ["style", decl]
        }
        guard let chars = Optional(Array(sel)), let lists = split(chars) else { return nil }
        var compiled: [[Any]] = [], path = "", plain = true
        for l in lists {
            guard let c = chain(l, top: true) else { return nil }
            if let a = c.action { if !action.isEmpty, action != a { return nil }; action = a }
            if let p = c.path { path = p }
            if c.steps.count != 1 || !(c.steps[0] is String) { plain = false }
            compiled.append(c.steps)
        }
        guard !compiled.isEmpty else { return nil }
        if plain {
            let css = compiled.map { $0[0] as! String }.joined(separator: ", ")
            if action.isEmpty { return PageSelector(kind: .plain(css), path: path) }
            if action[0] == "style" { return safe(action[1]) ? PageSelector(kind: .styled(css + " { " + action[1] + " }"), path: path) : nil }
        }
        return PageSelector(kind: .smart(FilterCompiler.json(["s": compiled, "a": action])), path: path)
    }

    /// A list may set styles, never load anything with them.
    static func safe(_ decl: String) -> Bool {
        let d = decl.lowercased()
        return !d.contains("url(") && !d.contains("image-set(") && !d.contains("@import") && !d.contains("\\") && !d.contains("/*") && !d.contains("{") && !d.contains("}")
    }

    private static func firstBrace(_ s: String) -> String.Index? {
        var quote: Character?
        for i in s.indices { let c = s[i]; if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == "{" { return i } }
        return nil
    }

    /// Splits at the commas between selectors, not those inside brackets or quotes.
    private static func split(_ c: [Character]) -> [[Character]]? {
        var out: [[Character]] = [], cur: [Character] = [], depth = 0, square = 0, quote: Character?, i = 0
        while i < c.count {
            let ch = c[i]
            if ch == "\\", i + 1 < c.count { cur.append(ch); cur.append(c[i + 1]); i += 2; continue }
            if let q = quote { if ch == q { quote = nil } }
            else if (ch == "\"" || ch == "'") && (square > 0 || depth == 0) { quote = ch }
            else if ch == "[" { square += 1 } else if ch == "]" { square = max(0, square - 1) }
            else if square == 0, ch == "(" {
                // A step's argument is taken whole: it may hold any character.
                if let end = close(c, i) { cur += c[i...end]; i = end + 1; continue }
                depth += 1
            } else if square == 0, ch == ")" { depth -= 1; if depth < 0 { return nil } }
            else if ch == ",", depth == 0, square == 0 { out.append(cur); cur = []; i += 1; continue }
            cur.append(ch); i += 1
        }
        guard depth == 0, quote == nil else { return nil }
        out.append(cur)
        let t = out.map { trim($0) }
        return t.contains(where: \.isEmpty) ? nil : t
    }

    private static func trim(_ c: [Character]) -> [Character] { Array(String(c).trimmingCharacters(in: .whitespaces)) }

    /// The bracket that closes the one at `open`. In a regular expression or quotes brackets don't count.
    private static func close(_ c: [Character], _ open: Int) -> Int? {
        var i = open + 1, depth = 1
        while i < c.count, c[i] == " " { i += 1 }
        if i < c.count, c[i] == "/" {
            var j = i + 1, square = false
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "[" { square = true } else if c[j] == "]" { square = false }
                else if c[j] == "/", !square {
                    var k = j + 1; while k < c.count, c[k].isLetter { k += 1 }
                    if k < c.count, c[k] == ")" { return k }
                }
                j += 1
            }
        }
        i = open + 1
        var quote: Character?
        while i < c.count {
            let ch = c[i]
            if ch == "\\" { i += 2; continue }
            if let q = quote { if ch == q { quote = nil } }
            else if ch == "\"" || ch == "'", c[(i + 1)...].contains(ch) { quote = ch }
            else if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return nil
    }

    private static func nested(_ arg: String) -> Bool { steps.keys.contains { arg.contains(":" + $0 + "(") } }

    /// One selector as steps: CSS strings, and [step, argument] pairs.
    private static func chain(_ c: [Character], top: Bool) -> (steps: [Any], action: [String]?, path: String?)? {
        var out: [Any] = [], css: [Character] = [], action: [String]?, path: String?, i = 0, quote: Character?, square = 0
        func flush() { let s = String(css).trimmingCharacters(in: .whitespaces); if !s.isEmpty { out.append(s.hasPrefix(">") || s.hasPrefix("+") || s.hasPrefix("~") ? ":scope " + s : (css.first == " " && !out.isEmpty ? " " + s : s)) }; css = [] }
        while i < c.count {
            let ch = c[i]
            if ch == "\\", i + 1 < c.count { css += c[i...i + 1]; i += 2; continue }
            if let q = quote { if ch == q { quote = nil }; css.append(ch); i += 1; continue }
            if ch == "\"" || ch == "'" { quote = ch }
            if ch == "[" { square += 1 } else if ch == "]" { square = max(0, square - 1) }
            guard ch == ":", square == 0 else { css.append(ch); i += 1; continue }
            var j = i + 1; while j < c.count, c[j].isLetter || c[j] == "-" { j += 1 }
            let name = String(c[(i + 1)..<j])
            guard j < c.count, c[j] == "(" else {
                css += c[i..<j]; i = max(j, i + 1); if j == i { css.append(ch) }
                continue
            }
            guard let end = close(c, j) else { return nil }
            var arg = String(c[(j + 1)..<end]).trimmingCharacters(in: .whitespaces)
            if actions.contains(name) {
                guard top, end == c.count - 1, action == nil else { return nil }
                if name != "remove", arg.isEmpty { return nil }
                if name == "style" { guard safe(arg) else { return nil } }
                action = name == "remove" ? [name] : [name, unquote(arg)]
                i = end + 1; continue
            }
            if let step = steps[name] {
                if name == "matches-path" { path = arg; i = end + 1; continue }
                if step.isEmpty { i = end + 1; continue }
                flush()
                if out.isEmpty, step != "xpath" { out.append("*") }
                if step == "has" || step == "not" { guard let l = lists(arg) else { return nil }; out.append([step, l]) }
                else { if step != "css", step != "css-before", step != "css-after" { arg = unquote(arg) }; out.append([step, arg]) }
                i = end + 1; continue
            }
            if name == "not", arg.hasPrefix(":matches-path("), arg.hasSuffix(")") { path = "!" + arg.dropFirst(14).dropLast(); i = end + 1; continue }
            if ["has", "not", "is"].contains(name), nested(arg) {
                flush(); if out.isEmpty { out.append("*") }
                guard let l = lists(arg) else { return nil }
                out.append([name == "is" ? "is" : name, l]); i = end + 1; continue
            }
            css += c[i...end]; i = end + 1
        }
        flush()
        if out.isEmpty { guard path != nil else { return nil }; out = ["*"] }
        return quote == nil && square == 0 ? (out, action, path) : nil
    }

    private static func lists(_ arg: String) -> [[Any]]? {
        guard let ls = split(Array(arg)) else { return nil }
        var out: [[Any]] = []
        for l in ls { guard let c = chain(l, top: false), c.action == nil, c.path == nil else { return nil }; out.append(c.steps) }
        return out
    }

    private static func unquote(_ s: String) -> String {
        guard s.count > 1, let f = s.first, f == "\"" || f == "'", s.last == f, !s.dropFirst().dropLast().contains(f) else { return s }
        return String(s.dropFirst().dropLast())
    }
}
