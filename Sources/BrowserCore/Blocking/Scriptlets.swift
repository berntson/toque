import Foundation

// Scriptlets: small scripts a filter rule runs in the page, by name (`##+js(set-constant, ads, false)`,
// `#%#//scriptlet('set-constant', 'ads', 'false')`). Toque's are its own, in Resources/blocking/
// scriptlets.js; this reads the calls, and puts together the code for one page from the pieces it uses.

public final class Scriptlets: Sendable {
    /// Each piece of the library: a scriptlet or a helper, and the helpers it uses.
    private let code: [String: String], uses: [String: [String]], order: [String]
    /// Scriptlet names, with uBlock's and AdGuard's other names for them.
    public let names: [String: String]

    /// The library is cut at lines such as `//# set-constant | set, ubo-set`, each followed by one
    /// function; `//: name` starts a helper.
    public init(library: String) {
        var code: [String: String] = [:], order: [String] = [], names: [String: String] = [:]
        var current: String?, lines: [Substring] = []
        func end() { if let c = current { code[c] = lines.joined(separator: "\n") }; lines = [] }
        for l in library.split(separator: "\n", omittingEmptySubsequences: false) {
            if l.hasPrefix("//# ") || l.hasPrefix("//: ") {
                end()
                let p = l.dropFirst(4).split(separator: "|"), name = p[0].trimmingCharacters(in: .whitespaces)
                current = (l.hasPrefix("//: ") ? ":" : "") + name; order.append(current!)
                if l.hasPrefix("//# ") {
                    names[name] = name
                    for a in p.dropFirst().first?.split(separator: ",") ?? [] { names[a.trimmingCharacters(in: .whitespaces)] = name }
                }
            } else { lines.append(l) }
        }
        end()
        let helpers = Set(order.filter { $0.hasPrefix(":") }.map { String($0.dropFirst()) })
        uses = code.mapValues { c in
            Array(Set(c.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "$") }.map(String.init)).intersection(helpers)).map { ":" + $0 }
        }
        self.code = code; self.order = order; self.names = names
    }

    public static let standard = Scriptlets(library: file("scriptlets.js"))
    /// Changes when a scriptlet is added, so the lists are read again for the rules that use it.
    public var stamp: String { String(SiteRules.hash(names.keys.sorted().joined(separator: ",")), radix: 36) }

    /// A file of ours: beside the app's others, or in the source tree when `toque` runs from there.
    public static func file(_ name: String) -> String {
        for u in [Bundle.main.resourceURL, Paths.sourceResources] {
            if let u = u?.appendingPathComponent("blocking"), let s = try? String(contentsOf: u.appendingPathComponent(name), encoding: .utf8) { return s }
        }
        return ""
    }

    /// Our name for a scriptlet, whichever list-maker's name it goes by. `ours`: called in uBlock's syntax,
    /// where one name means something else than in AdGuard's.
    static func canonical(_ name: String, ours: Bool, in names: [String: String]) -> String? {
        var n = name.hasSuffix(".js") ? String(name.dropLast(3)) : name
        if n.hasPrefix("ubo-") || n.hasPrefix("abp-") { n = String(n.dropFirst(4)) }
        return names[ours && n == "trusted-replace-node-text" ? "trusted-rpnt" : n]
    }

    /// A page's calls as function names in the library and their arguments, for a caller that has the whole
    /// library in the page already (the iPhone's Safari extension, which may not run text as code).
    public func calls(_ calls: [String]) -> [[Any]] {
        calls.compactMap { c in
            guard let a = (try? JSONSerialization.jsonObject(with: Data(c.utf8))) as? [String], let first = a.first, let name = names[first] else { return nil }
            return [Self.function(name), Array(a.dropFirst())]
        }
    }

    /// The code that makes a page's calls, or "" for none. Runs in the page's own world, before its scripts.
    public func page(_ calls: [String]) -> String {
        var need = Set<String>(), out: [String] = []
        func want(_ k: String) { guard need.insert(k).inserted else { return }; uses[k]?.forEach(want) }
        for c in calls {
            guard let a = (try? JSONSerialization.jsonObject(with: Data(c.utf8))) as? [String], let first = a.first, let name = names[first] else { continue }
            want(name)
            out.append("try { \(Self.function(name))(...\(FilterCompiler.json(Array(a.dropFirst())))); } catch (e) {}")
        }
        guard !out.isEmpty else { return "" }
        return "(() => {\n" + order.filter(need.contains).compactMap { code[$0] }.joined(separator: "\n") + "\n" + out.joined(separator: "\n") + "\n})();"
    }

    static func function(_ name: String) -> String { "s_" + name.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined() }

    /// The name and arguments of a call in either syntax; [] for one that names nothing (`#@#+js()`).
    static func parse(_ body: String) -> [String]? {
        if body.hasPrefix("+js(") {
            guard body.hasSuffix(")") else { return nil }
            return commas(Array(body.dropFirst(4).dropLast()))
        }
        guard body.hasPrefix("//scriptlet("), let end = body.lastIndex(of: ")") else { return nil }
        let c = Array(body[body.index(body.startIndex, offsetBy: 12)..<end])
        var out: [String] = [], i = 0
        while i < c.count {
            if c[i] == " " || c[i] == "," { i += 1; continue }
            guard c[i] == "'" || c[i] == "\"" else { return nil }
            let q = c[i]; var s = ""; i += 1
            while i < c.count, c[i] != q { if c[i] == "\\", i + 1 < c.count, c[i + 1] == q { i += 1 }; s.append(c[i]); i += 1 }
            guard i < c.count else { return nil }
            i += 1; out.append(s)
        }
        return out
    }

    /// uBlock's arguments: commas between, `\,` for a comma, quotes only when they hold the whole argument.
    private static func commas(_ c: [Character]) -> [String] {
        var out: [String] = [], i = 0
        while i < c.count {
            while i < c.count, c[i] == " " { i += 1 }
            if i < c.count, c[i] == "'" || c[i] == "\"" || c[i] == "`" {
                var j = i + 1; while j < c.count, c[j] != c[i] { j += c[j] == "\\" ? 2 : 1 }
                var k = j + 1; while k < c.count, c[k] == " " { k += 1 }
                if j < c.count, k >= c.count || c[k] == "," {
                    out.append(String(c[(i + 1)..<j]).replacingOccurrences(of: "\\\(c[i])", with: String(c[i]))); i = k + 1
                    if k < c.count, i >= c.count { out.append("") }
                    continue
                }
            }
            var s = ""
            while i < c.count, c[i] != "," { if c[i] == "\\", i + 1 < c.count, c[i + 1] == "," { s.append(","); i += 2 } else { s.append(c[i]); i += 1 } }
            out.append(s.trimmingCharacters(in: .whitespaces)); i += 1
            if i == c.count, c[i - 1] == "," { out.append("") }
        }
        return out
    }
}
