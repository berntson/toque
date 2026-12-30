import Foundation

// Site lists: what to do on particular sites, in Toque's own plain format (docs/SITE-LISTS.md). A list is a
// bolt-on, a text file the user adds (`toque lists add FILE`) and takes off; Toque works without any, and none
// is ever downloaded. The filter lists others write (Blocklists) can run scripts; this format can't say
// that. All a line can do is block a request, hide or tidy something on the page, forget cookies or
// storage, stop the page's inline scripts, or set a page's variable to one of a few plain values. Reading
// is strict: a line that isn't one of those is refused, and a file with one is not added.
//
//   name: Example papers
//
//   example.com example.org
//     block script /newsletter/*.js
//     hide div.sign-up
//     forget cookies visits

public struct SiteList {
    public struct Problem { public let line: Int, text: String, why: String }

    public var name = ""
    /// A kind with a switch in Settings (`paywalls`), or "" for a list that is on while it is there.
    public var group = ""
    /// What it says, as the rules FilterCompiler reads, each with the line it came from.
    public private(set) var rules: [(line: Int, rule: String)] = []
    public private(set) var problems: [Problem] = []
    /// How many lines there are of each action, and the sites they are for.
    public private(set) var actions: [String: Int] = [:]
    public private(set) var sites = Set<String>()

    private var on: [String] = [], off: [String] = [], begun = false
    /// For a list of the paywalls group: which sites it is to be used on. Nil: all it names, as when a file is checked.
    private let choice: PaywallSites?

    public init(_ text: String, choice: PaywallSites? = nil) {
        self.choice = choice
        var n = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            n += 1
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            do {
                if raw.first == " " || raw.first == "\t" {
                    guard begun else { throw CoreError("an action before any site") }
                    let made = try action(l)
                    if !unused { for r in made { rules.append((n, r)) } }
                    let verb = String(l.prefix { $0 != " " }); actions[verb, default: 0] += 1
                } else if !begun, let c = l.firstIndex(of: ":") {
                    let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
                    switch l[..<c] { case "name": name = v; case "group": group = v; default: throw CoreError("the lines before the first site are name: and group:") }
                } else { begun = true; (on, off, unused) = ([], ["-"], false); try head(l) }
            } catch { problems.append(.init(line: n, text: l, why: "\(error)")) }
        }
        if name.isEmpty { problems.append(.init(line: 1, text: "", why: "a list needs a name: line")) }
    }

    // MARK: Sites

    /// `a.com b.org`, `everywhere`, either with `except c.com` after.
    private mutating func head(_ l: String) throws {
        let words = l.lowercased().split(separator: " ").map(String.init)
        let cut = words.firstIndex(of: "except") ?? words.count
        let these = words[..<cut], not = words[cut...].dropFirst()
        guard !these.isEmpty, cut == words.count || !not.isEmpty else { throw CoreError("no site") }
        for s in these where these != ["everywhere"] { try Self.site(s) }
        try not.forEach(Self.site)
        on = these == ["everywhere"] ? [] : Array(these); off = Array(not)
        sites.formUnion(on)
        if group == "paywalls", let choice { (on, off, unused) = choice.narrow(on, off) }
    }
    /// The user wants none of these sites' lines.
    private var unused = false

    private static func site(_ s: String) throws {
        if s == "localhost" { return }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let plain = parts.count > 1 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }
        guard plain else { throw CoreError("\(s) is not a site, such as example.com") }
        // `co.uk` would be every site under it.
        guard parts.count > 2 || parts[1].count > 2 || !["co", "com", "net", "org", "gov", "ac", "edu"].contains(parts[0]) else { throw CoreError("\(s) is an ending many sites share") }
    }

    // MARK: Actions

    private static let kinds = ["script": "script", "request": "xmlhttprequest", "style": "stylesheet", "image": "image", "frame": "subdocument", "media": "media", "font": "font"]
    private static let values = ["true": "true", "false": "false", "0": "0", "1": "1", "nothing": "null", "{}": "emptyObj", "[]": "emptyArr"]
    private static let properties: Set<String> = ["display", "visibility", "opacity", "overflow", "overflow-x", "overflow-y", "height", "min-height", "max-height", "width", "max-width",
                                                  "position", "margin", "margin-top", "margin-bottom", "padding", "color", "filter", "pointer-events", "user-select", "-webkit-line-clamp"]

    private func action(_ l: String) throws -> [String] {
        guard off != ["-"] else { throw CoreError("for a site that was refused") }
        let verb = String(l.prefix { $0 != " " }), rest = l.dropFirst(verb.count).trimmingCharacters(in: .whitespaces)
        let names = (on + off.map { "~" + $0 }).joined(separator: ",")
        if verb == "block" { return [try request(rest)] }
        guard !on.isEmpty else { throw CoreError("everywhere, a list can only block") }
        func call(_ a: String...) -> String { names + "#%#//scriptlet(" + a.map { "'" + $0.replacingOccurrences(of: "'", with: "\\'") + "'" }.joined(separator: ", ") + ")" }
        switch verb {
        case "allow": return ["@@" + (try request(rest))]
        case "hide": return [names + "##" + (try Self.selector(rest))]
        case "remove": return [names + "##" + (try Self.selector(rest)) + ":remove()"]
        case "style":
            guard let a = rest.firstIndex(of: "{"), rest.hasSuffix("}") else { throw CoreError("style SELECTOR { property: value }") }
            let css = try rest[rest.index(after: a)...].dropLast().split(separator: ";").map { d -> String in
                let p = d.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p == [""] { return "" }
                guard p.count == 2, Self.properties.contains(p[0]) else { throw CoreError("not a property a list may set: \(d)") }
                // No brackets, so no url() and nothing fetched.
                guard !p[1].isEmpty, p[1].utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || " .%-".utf8.contains($0) }) else { throw CoreError("not a plain value: \(p[1])") }
                return "\(p[0]): \(p[1]) !important;"
            }.filter { !$0.isEmpty }
            guard !css.isEmpty else { throw CoreError("nothing to set") }
            return [names + "##" + (try Self.selector(rest[..<a].trimmingCharacters(in: .whitespaces))) + ":style(\(css.joined(separator: " ")))"]
        case "drop":
            // drop class NAME … from SELECTOR
            guard let f = rest.range(of: " from ") else { throw CoreError("drop class|attribute NAME from SELECTOR") }
            var w = rest[..<f.lowerBound].split(separator: " ").map(String.init)
            guard w.count > 1, let what = ["class": "remove-class", "attribute": "remove-attr"][w.removeFirst()], !w.contains(where: { $0.contains("|") || $0.contains("\\") }) else { throw CoreError("drop class|attribute NAME from SELECTOR") }
            return [call(what, w.joined(separator: "|"), try Self.selector(String(rest[f.upperBound...])), "stay")]
        case "forget":
            var w = rest.split(separator: " ").map(String.init)
            guard let what = w.first, what == "cookies" || what == "storage" else { throw CoreError("forget cookies|storage [NAME …]") }
            w.removeFirst()
            return try (w.isEmpty ? ["*"] : w).flatMap { n -> [String] in
                let p = try Self.pattern(n)
                return what == "cookies" ? [call("remove-cookie", p)] : [call("set-local-storage-item", p, "$remove$"), call("set-session-storage-item", p, "$remove$")]
            }
        case "stop":
            guard rest == "inline scripts" || rest.hasPrefix("inline scripts at ") else { throw CoreError("stop inline scripts [at PATH]") }
            let path = rest.dropFirst(18).trimmingCharacters(in: .whitespaces)
            return [path.isEmpty ? call("stop-inline-scripts") : call("stop-inline-scripts", try Self.pattern(path, open: true))]
        case "set":
            let w = rest.components(separatedBy: " to ")
            guard w.count == 2, let v = Self.values[w[1]], w[0].range(of: #"^[A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)+$"#, options: .regularExpression) != nil,
                  !["location", "navigator", "document"].contains(where: { ("." + w[0] + ".").contains(".\($0).") }) else { throw CoreError("set some.name to " + Self.values.keys.sorted().joined(separator: "|")) }
            return [call("set-constant", w[0], v)]
        default: throw CoreError("no such action")
        }
    }

    /// `[KIND] ADDRESS`. A host with its path, a path on the site itself, or `~` and a regular expression.
    private func request(_ s: String) throws -> String {
        var w = s.split(separator: " ").map(String.init), options: [String] = []
        if w.count == 2 { guard let k = Self.kinds[w.removeFirst()] else { throw CoreError("a request is a \(Self.kinds.keys.sorted().joined(separator: ", "))") }; options = [k] }
        guard w.count == 1, let a = w.first else { throw CoreError("block [KIND] ADDRESS") }
        var pattern = a
        if a.hasPrefix("~") {
            let re = String(a.dropFirst())
            guard !re.contains(","), FilterCompiler.regexes(re) != nil else { throw CoreError("a regular expression WebKit can't take") }
            pattern = "/\(re)/"; options.append("~third-party")
        } else {
            guard a.dropLast(a.hasSuffix("|") ? 1 : 0).utf8.allSatisfy({ (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || "._/*%?=&:+-".utf8.contains($0) }) else { throw CoreError("not an address") }
            if a.hasPrefix("/") {
                guard a.filter({ $0.isLetter || $0.isNumber }).count >= 5 else { throw CoreError("too short: it would match too much") }
                options.append("~third-party")
                if a.hasSuffix("/") { pattern += "*" }   // `/x/` would be read as an expression
            } else {
                let host = a.prefix { !"/?*:|".contains($0) }.lowercased()
                try Self.site(host)
                pattern = "||" + a + (a.count == host.count ? "^" : "")
                // A company whose code sites carry: not on its own site.
                if on.isEmpty { options.append("third-party") }
            }
        }
        if !(on + off).isEmpty { options.append("domain=" + (on + off.map { "~" + $0 }).joined(separator: "|")) }
        // For a site it names, a list has the last word over the exceptions in others' lists.
        if !on.isEmpty { options.append("important") }
        return options.isEmpty ? pattern : pattern + "$" + options.joined(separator: ",")
    }

    /// A selector that only picks things out: PageSelector's and uBlock's actions are not let through in one.
    private static func selector(_ s: String) throws -> String {
        guard !s.isEmpty, !s.hasSuffix("\\"), !["^", "+js(", "//"].contains(where: s.hasPrefix), !["{", "}", ":style(", ":remove", ":matches-path(", "#%#", "##"].contains(where: s.contains) else { throw CoreError("not a plain selector") }
        return s
    }

    /// A name or path with `*` for anything, or `~` and a regular expression, as an expression. `open`: only its start need fit.
    private static func pattern(_ s: String, open: Bool = false) throws -> String {
        let re = s.hasPrefix("~") ? String(s.dropFirst()) : "^" + s.components(separatedBy: "*").map(NSRegularExpression.escapedPattern).joined(separator: ".*") + (open ? "" : "$")
        guard (try? NSRegularExpression(pattern: re)) != nil else { throw CoreError("not a regular expression") }
        return "/\(re)/"
    }

    /// "for 12 sites: 3 block, 2 hide".
    public var summary: String {
        "for \(sites.count) site\(sites.count == 1 ? "" : "s"): " + actions.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
    }
}

/// Where paywalls are blocked: the setting `blocking.paywalls`, and the sites with a choice of their own (`paywalls`).
public struct PaywallSites: Equatable {
    public var all: Bool, on: Set<String>, off: Set<String>
    public init(all: Bool, on: Set<String>, off: Set<String>) { self.all = all; self.on = on; self.off = off }

    public static var now: PaywallSites {
        var p = PaywallSites(all: Settings.bool("blocking.paywalls"), on: [], off: [])
        for s in (try? Store().sites()) ?? [] {
            guard let h = s["host"] as? String, let v = (s["settings"] as? [String: Any])?["paywalls"] as? String else { continue }
            if v == "off" { p.off.insert(h) } else { p.on.insert(h) }
        }
        return p
    }
    public var any: Bool { all || !on.isEmpty }
    /// As words, to see whether it has changed.
    var key: String { "paywalls \(all) +\(on.sorted().joined(separator: ",")) -\(off.sorted().joined(separator: ","))" }

    /// The nearest choice, for the site or one it is under; else the setting.
    func wants(_ site: String) -> Bool {
        var s = Substring(site)
        while true {
            if on.contains(String(s)) { return true }
            if off.contains(String(s)) { return false }
            guard let dot = s.firstIndex(of: ".") else { return all }
            s = s[s.index(after: dot)...]
        }
    }

    /// A list's sites (none: everywhere) cut down to those wanted, and whether that leaves nothing.
    func narrow(_ sites: [String], _ except: [String]) -> (on: [String], off: [String], unused: Bool) {
        func under(_ set: Set<String>) -> [String] { set.filter { s in sites.isEmpty || sites.contains { s.hasSuffix("." + $0) } }.sorted() }
        if sites.isEmpty { return all ? ([], except + under(off), false) : (under(on), except + under(off), on.isEmpty) }
        let kept = sites.filter(wants), more = under(on).filter { !kept.contains($0) }
        return (kept + more, except + under(off), kept.isEmpty && more.isEmpty)
    }
}

public enum SiteLists {
    /// The user's, one file each.
    public static var folder: URL { Paths.home.appendingPathComponent("site-lists") }
    /// Those a build brings with it (the iPhone app's, which has no `toque`).
    private static let brought = files(Bundle.main.resourceURL?.appendingPathComponent("site-lists"))

    private static func files(_ dir: URL?) -> [URL] {
        guard let dir else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Every list there is, by its file's name; the user's own is used over one that came with the build.
    public static var all: [(id: String, file: URL)] {
        let own = files(folder), names = Set(own.map(\.lastPathComponent))
        return (own + brought.filter { !names.contains($0.lastPathComponent) }).map { ($0.deletingPathExtension().lastPathComponent, $0) }
    }

    /// Kept until the file changes: the lists in use are asked for on every change of a setting.
    public static func read(_ file: URL, choice: PaywallSites? = nil) -> SiteList? {
        guard let at = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
        kept.lock(); defer { kept.unlock() }
        if let k = known[file.path], k.at == at, k.choice == choice { return k.list }
        guard let list = (try? String(contentsOf: file, encoding: .utf8)).map({ SiteList($0, choice: choice) }) else { return nil }
        known[file.path] = (at, choice, list)
        return list
    }
    private static let kept = NSLock()
    nonisolated(unsafe) private static var known: [String: (at: Date, choice: PaywallSites?, list: SiteList)] = [:]

    /// Changes with the lists that came with the build, so a new version's are converted.
    static let stamp = brought.map { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "") }.reduce(into: UInt64(0)) { $0 = $0 &* 31 &+ SiteRules.hash($1) }

    /// Reads FILE as a list, strictly: every line one Toque knows and can use.
    public static func check(_ file: String) throws -> (list: SiteList, text: String, from: URL) {
        let from = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        guard from.pathExtension == "txt" else { throw CoreError("a site list is a .txt file (docs/SITE-LISTS.md)") }
        guard let text = try? String(contentsOf: from, encoding: .utf8) else { throw CoreError("cannot read \(from.path)") }
        let list = SiteList(text)
        var bad = list.problems.map { "  line \($0.line): \($0.why)\($0.text.isEmpty ? "" : "\n    \($0.text)")" }
        if bad.isEmpty {
            // And one the converter can turn into something.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("site-list-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            var c = FilterCompiler(scriptlets: Scriptlets.standard.names); c.explain = true
            _ = try c.run([.init(id: "list", text: Data(list.rules.map(\.rule).joined(separator: "\n").utf8), trusted: false)], to: tmp)
            bad = c.skipped.map { s in "  line \(list.rules.first { $0.rule == s.rule }?.line ?? 0): \(s.why)\n    \(s.rule)" }
        }
        guard bad.isEmpty else { throw CoreError("\(from.lastPathComponent) was not added; \(bad.count) line\(bad.count == 1 ? "" : "s") can't be used:\n" + bad.prefix(40).joined(separator: "\n")) }
        return (list, text, from)
    }

    /// Checks FILE and copies it in, under its own name.
    public static func add(_ file: String) throws -> SiteList {
        let (list, text, from) = try check(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try text.write(to: folder.appendingPathComponent(from.lastPathComponent), atomically: true, encoding: .utf8)
        return list
    }

    /// Takes off the list called NAME (its name, or its file's).
    public static func remove(_ name: String) throws {
        guard let hit = files(folder).first(where: { $0.deletingPathExtension().lastPathComponent == name || read($0)?.name == name }) else { throw CoreError("no site list \(name); `\(Brand.cli) lists` shows them") }
        try FileManager.default.removeItem(at: hit)
    }
}
