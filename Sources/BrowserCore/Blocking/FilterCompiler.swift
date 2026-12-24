import Foundation

// Filter lists (uBlock Origin and AdGuard syntax) into the two things that do the blocking:
//
// - **Rule lists for WebKit** (JSON), which stop requests and hide what is hidden on every site.
//   WebKit runs them; none of our code runs for a request.
// - **The site rules** (`SiteRules`): everything meant for named sites, looked up by a page's address.
//   Hiding rules for one site are nine in ten of all hiding rules. In WebKit's lists each page paid
//   for all 55,000 of them; here a page pays for its own few.
//
// All the lists are read together, so an exception or `$badfilter` in one reaches the others, as in
// uBlock, and what two lists share is written once. Lines are read as bytes: there are 700,000.
//
// Written from the published descriptions of the syntax: uBlock's wiki (Static filter syntax),
// AdGuard's knowledge base, and WebKit's own documentation of content rules.

typealias Bytes = UnsafeBufferPointer<UInt8>

extension UnsafeBufferPointer where Element == UInt8 {
    func part(_ r: Range<Int>) -> Bytes { Bytes(rebasing: self[r]) }
    var text: String { String(decoding: self, as: UTF8.self) }
    func starts(_ s: StaticString) -> Bool { count >= s.utf8CodeUnitCount && memcmp(baseAddress!, s.utf8Start, s.utf8CodeUnitCount) == 0 }
    func ends(_ s: StaticString) -> Bool { count >= s.utf8CodeUnitCount && memcmp(baseAddress! + count - s.utf8CodeUnitCount, s.utf8Start, s.utf8CodeUnitCount) == 0 }
    func contains(_ s: StaticString) -> Bool { memmem(baseAddress, count, s.utf8Start, s.utf8CodeUnitCount) != nil }
    var hash64: UInt64 { var h: UInt64 = 0xcbf29ce484222325; for b in self { h = (h ^ UInt64(b)) &* 0x100000001b3 }; return h }
}

/// Characters a host or a plain path is made of.
private let hostByte: [Bool] = (0..<256).map { b in let c = UInt8(b); return (97...122).contains(c) || (48...57).contains(c) || (65...90).contains(c) || c == 46 || c == 45 || c == 95 }

public struct FilterCompiler {
    /// WebKit refuses a list with more rules than this.
    /// Safari on iPhone has the same limit, and there a rule for the sites with blocking off is added to each.
    #if os(iOS)
    static let most = 149_990
    #else
    static let most = 150_000
    #endif

    public struct Source {
        public let id: String, text: Data
        /// Whose scripts may run with powers a page's own could not have (uBlock calls these trusted lists).
        public let trusted: Bool
        public init(id: String, text: Data, trusted: Bool) { self.id = id; self.text = text; self.trusted = trusted }
    }

    public struct Count: Sendable { public var source = 0, network = 0, inPage = 0, skipped = 0 }

    /// A request rule, as read.
    private struct Net {
        var pattern: Bytes
        var allow = false, important = false, third: Bool? = nil, matchCase = false
        /// No types named: every request but the page itself. `whole`: those and the page (`$all`).
        var types: [String] = [], notTypes: [String] = [], whole = false
        var on: [String] = [], off: [String] = []
        /// Hosts of the request that are spared (`denyallow`).
        var spare: [String] = []
        var plain: Bool { third == nil && types.isEmpty && notTypes.isEmpty && on.isEmpty && off.isEmpty && spare.isEmpty && !matchCase }
    }

    private var nets: [Net] = []
    /// Hosts blocked whole, by hash: rules for addresses under them add nothing.
    private var blockedHosts = Set<UInt64>(), blockedPages = Set<UInt64>()
    private var cancelled: [UInt64: Set<String>] = [:]
    private var generic: [String: [String]] = [:], unhide: [String: [String]] = [:]
    private var genericOff: [String] = [], allowedPages: [String] = []
    public private(set) var counts: [String: Count] = [:]
    /// What the lists ask for that Toque cannot do, and how often.
    public private(set) var unknown: [String: Int] = [:]
    private var site = SiteRules.Builder()
    private let scriptletNames: [String: String]
    private var count = Count()
    /// Reading the user's own rules (the last source).
    private var mine = false

    public init(scriptlets: [String: String]) { scriptletNames = scriptlets }

    // MARK: Reading

    /// Reads every list and writes `rules-N.json`, `hide.json` and `site.rules` into `dir`. Returns each
    /// rule list's name, rule count and stamp (which changes only when its rules do).
    public mutating func run(_ sources: [Source], to dir: URL) throws -> [(id: String, rules: Int, stamp: String)] {
        // The texts stay in place while rules point into them.
        let held = sources.map { s in s.text.withUnsafeBytes { raw -> UnsafeMutableBufferPointer<UInt8> in
            let m = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(raw.count, 1)); _ = raw.copyBytes(to: m); return m
        } }
        defer { held.forEach { $0.deallocate() } }
        for (s, m) in zip(sources, held) { findCancelled(Bytes(rebasing: Bytes(m)[0..<s.text.count])) }
        nets.reserveCapacity(700_000)
        var mineFrom = 0
        for (s, m) in zip(sources, held) {
            count = Count()
            mine = s.id == "mine"
            if mine { mineFrom = nets.count }
            Self.eachLine(Bytes(rebasing: Bytes(m)[0..<s.text.count])) { line($0, trusted: s.trusted) }
            counts[s.id] = count
        }
        if sources.last?.id != "mine" { mineFrom = nets.count }
        for n in genericOff { site.add(host: n, .init(kind: .noGeneric)) }
        for h in allowedPages { site.add(host: h, .init(kind: .allowPage)) }
        try site.write(to: dir.appendingPathComponent("site.rules"))
        return try writeRequests(to: dir, mineFrom: mineFrom) + [writeHides(to: dir)]
    }

    private static func eachLine(_ b: Bytes, _ body: (Bytes) -> Void) {
        var at = 0, keep: [Bool] = []   // one per open !#if: whether its present branch is kept
        while at < b.count {
            let end = memchr(b.baseAddress! + at, 10, b.count - at).map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) - b.baseAddress! } ?? b.count
            var from = at, to = end
            while to > from, b[to - 1] <= 32 { to -= 1 }
            while from < to, b[from] <= 32 { from += 1 }
            if to > from {
                let l = b.part(from..<to)
                if l[0] == 33 {
                    // `!#if` sections: those uBlock would use in Safari.
                    if l.starts("!#if ") { keep.append(Blocklists.truth(l.part(5..<l.count).text)) }
                    else if l.starts("!#else") { if let k = keep.popLast() { keep.append(!k) } }
                    else if l.starts("!#endif") { _ = keep.popLast() }
                } else if keep.isEmpty || !keep.contains(false) { body(l) }
            }
            at = end + 1
        }
    }

    /// `RULE$badfilter` turns RULE off wherever it is.
    private mutating func findCancelled(_ b: Bytes) {
        guard b.contains("badfilter") else { return }
        var found: [(UInt64, String)] = []
        Self.eachLine(b) { l in
            guard l.contains("badfilter"), let k = Blocklists.Badfilters.key(Substring(l.text)), k.bad else { return }
            found.append((Self.patternHash(k.pattern), k.key))
        }
        for (h, k) in found { cancelled[h, default: []].insert(k) }
    }

    private static func patternHash(_ s: String) -> UInt64 { var s = s; return s.withUTF8 { $0.hash64 } }

    /// Where a hiding or script rule's marker is: `##`, `#@#`, `#?#`, `#$#`, `#%#` and their mixes.
    private func marker(_ l: Bytes) -> (at: Int, length: Int)? {
        var from = 0
        while let p = memchr(l.baseAddress! + from, 35, l.count - from) {
            let i = UnsafePointer(p.assumingMemoryBound(to: UInt8.self)) - l.baseAddress!
            var j = i + 1
            if j < l.count, l[j] == 64 { j += 1 }
            var marks = 0
            while j < l.count, marks < 2, l[j] == 36 || l[j] == 63 || l[j] == 37 { j += 1; marks += 1 }
            if j < l.count, l[j] == 35 { return (i, j + 1 - i) }
            from = i + 1
            if from >= l.count { return nil }
        }
        return nil
    }

    private mutating func line(_ l: Bytes, trusted: Bool) {
        if l[0] == 91 && !l.starts("[$") { return }
        count.source += 1
        if explain { reading = l }
        if !l.starts("||"), !l.starts("@@"), let m = marker(l) {
            if pageRule(l, m, trusted: trusted) { count.inPage += 1 } else { count.skipped += 1 }
        } else if request(l) { count.network += 1 } else { count.skipped += 1 }
    }

    /// Counts a rule that can't be used, and why.
    @discardableResult
    private mutating func miss(_ what: String, _ rule: Bytes? = nil) -> Bool {
        unknown[what, default: 0] += 1
        if explain { skipped.append((what, (rule ?? reading)?.text ?? "")) }
        return false
    }
    private var reading: Bytes?
    /// Keep the rules that can't be used, with the reason, in `skipped`.
    public var explain = false
    public private(set) var skipped: [(why: String, rule: String)] = []

    // MARK: Request rules

    private static let types: [String: [String]] = [
        "script": ["script"], "image": ["image"], "img": ["image"], "stylesheet": ["style-sheet"], "css": ["style-sheet"],
        "xmlhttprequest": ["fetch"], "xhr": ["fetch"], "subdocument": ["child-document"], "frame": ["child-document"], "media": ["media"],
        "font": ["font"], "ping": ["ping"], "beacon": ["ping"], "websocket": ["websocket"], "other": ["other"], "object": ["other"],
        "document": ["top-document"], "doc": ["top-document"], "popup": ["popup"], "popunder": ["popup"]]
    private static let parts = ["script", "image", "style-sheet", "fetch", "child-document", "media", "font", "ping", "websocket", "other"]

    private mutating func request(_ line: Bytes) -> Bool {
        var l = line
        var n = Net(pattern: l)
        if l.starts("@@") { n.allow = true; l = l.part(2..<l.count); if l.isEmpty { return false } }
        n.pattern = l
        // The common kinds first: an address with no options, or with `$all`.
        if memchr(l.baseAddress!, 36, l.count) == nil {
            if l.contains(" ") { return false }
        } else if l.ends("$all"), memchr(l.baseAddress!, 36, l.count - 4) == nil {
            n.pattern = l.part(0..<l.count - 4); n.whole = true
        } else {
            let t = Substring(l.text)
            guard let i = URLCleaner.optionsStart(t) else { return keep(n, line) }
            n.pattern = l.part(0..<t.utf8.distance(from: t.startIndex, to: i))
            var spares: SiteRules.Kind?, to: [String] = []
            for raw in URLCleaner.splitOptions(String(t[t.index(after: i)...])) {
                var o = Substring(raw.trimmingCharacters(in: .whitespaces))
                let no = o.hasPrefix("~"); if no { o = o.dropFirst() }
                let eq = o.firstIndex(of: "=")
                let name = String(o[..<(eq ?? o.endIndex)]), value = eq.map { o[o.index(after: $0)...] } ?? ""
                switch name {
                case "badfilter": return true
                case "third-party", "3p", "strict3p": n.third = !no
                case "first-party", "1p", "strict1p": n.third = no
                case "important": n.important = true
                case "match-case": n.matchCase = true
                case "all": n.whole = true
                case "domain", "from":
                    for d in value.split(separator: "|") {
                        let off = d.hasPrefix("~"), h = (off ? d.dropFirst() : d).lowercased()
                        guard h.utf8.allSatisfy({ $0 < 128 }), !h.hasPrefix("/") else { continue }
                        if off { n.off.append(h) } else { n.on.append(h) }
                    }
                    // Every site it was for is one we can't name: it must not become a rule for all sites.
                    if n.on.isEmpty, value.split(separator: "|").contains(where: { !$0.hasPrefix("~") }) || n.off.isEmpty { return miss("$domain with a pattern") }
                case "denyallow": n.spare = value.split(separator: "|").map { $0.lowercased() }.filter { $0.utf8.allSatisfy { $0 < 128 } }
                case "generichide", "ghide": spares = .noGeneric
                case "elemhide", "ehide": spares = .noHiding
                case "specifichide", "shide": spares = .noSpecific
                case "jsinject": spares = .noScripts
                case "method": return miss("$method")   // WebKit has `request-method`, but POST never matches it (macOS 27)
                case "to":
                    to = value.split(separator: "|").map { $0.lowercased() }
                    if to.isEmpty || to.contains(where: { $0.hasPrefix("~") || $0.hasPrefix("/") }) { return miss("$to") }
                case "redirect", "rewrite", "empty", "mp4": break   // blocked; the stand-in cannot be served
                case "removeparam", "urlskip", "uritransform": return false   // URLCleaner's
                case "reason", "": break
                case _ where name.allSatisfy({ $0 == "_" }): break
                default:
                    guard let t = Self.types[name] else { return miss(name.allSatisfy { $0.isLetter || $0 == "-" } ? "$" + name : "options we can't read") }
                    if no { n.notTypes += t } else { n.types += t }
                }
            }
            if let spares { return pageException(n, spares) }
            if !to.isEmpty { return keep(n, line, to: to) }
        }
        return keep(n, line)
    }

    /// A rule for requests to some hosts: one for each, where its pattern can follow a host's name.
    private mutating func keep(_ n: Net, _ line: Bytes, to hosts: [String]) -> Bool {
        let p = n.pattern
        if p.count > 2, p[0] == 47, p[p.count - 1] == 47 {
            // Endings such as `to=com|net` that the expression itself asks for add nothing.
            let t = p.text
            return hosts.allSatisfy { !$0.contains(".") && t.contains($0) } ? keep(n, line) : miss("$to")
        }
        guard hosts.allSatisfy({ $0.contains(".") }), p.isEmpty || p[0] == 42 || p[0] == 47 else { return miss("$to") }
        for h in hosts {
            var m = n
            let bare = p.isEmpty || (p.count == 1 && p[0] == 42)
            m.pattern = hold("||" + h + (bare ? "^" : p[0] == 47 ? "*" : "") + (bare ? "" : p.text))
            _ = keep(m, line)
        }
        return true
    }

    /// Patterns made here rather than read from a list.
    private final class Made { var all: [UnsafeMutableBufferPointer<UInt8>] = []; deinit { all.forEach { $0.deallocate() } } }
    private let made = Made()
    private func hold(_ s: String) -> Bytes {
        let b = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: s.utf8.count); _ = b.initialize(from: s.utf8)
        made.all.append(b); return Bytes(b)
    }

    private mutating func keep(_ n: Net, _ line: Bytes) -> Bool {
        if !cancelled.isEmpty, let keys = cancelled[(n.allow ? line.part(0..<n.pattern.count + 2) : n.pattern).hash64],
           let k = Blocklists.Badfilters.key(Substring(line.text)), keys.contains(k.key) { return true }
        if n.allow, n.types.contains("top-document") {
            // `@@||site^$document`: nothing is blocked on that site's pages.
            if let h = host(of: n.pattern) { allowedPages.append(h) }
        }
        if !mine, !n.allow, n.plain || (n.whole && n.on.isEmpty && n.off.isEmpty), let h = bareHost(n.pattern) {
            blockedHosts.insert(h.hash64)
            if n.whole { blockedPages.insert(h.hash64) }
        }
        nets.append(n)
        return true
    }

    /// `@@||site^$generichide` and its like: which hiding stays off on a site.
    private mutating func pageException(_ n: Net, _ kind: SiteRules.Kind) -> Bool {
        guard n.allow else { return miss("$generichide in a block") }
        var hosts = host(of: n.pattern).map { [$0] } ?? []
        if hosts.isEmpty, n.pattern.isEmpty || (n.pattern.count == 1 && n.pattern[0] == 42) { hosts = n.on }
        if hosts.isEmpty, n.pattern.ends(".*^"), n.pattern.starts("||") { hosts = [n.pattern.part(2..<n.pattern.count - 1).text.lowercased()] }
        guard !hosts.isEmpty else { return miss("$generichide with a pattern") }
        for h in hosts {
            if kind == .noGeneric { genericOff.append(h) } else { site.add(host: h, .init(kind: kind)); if kind == .noHiding { genericOff.append(h) } }
        }
        return true
    }

    /// The host of a pattern that names a whole site: `||host^`, `|https://host/`. Not `||host/page`.
    private func host(of p: Bytes) -> String? {
        let from = p.starts("||") ? 2 : p.starts("|https://") ? 9 : p.starts("|http://") ? 8 : p.starts("://") ? 3 : 0
        var e = from; while e < p.count, hostByte[Int(p[e])] { e += 1 }
        guard from > 0, e > from, e == p.count || (e == p.count - 1 && (p[e] == 94 || p[e] == 47)) else { return nil }
        return p.part(from..<e).text.lowercased()
    }
    private func bareHost(_ p: Bytes) -> Bytes? {
        guard p.starts("||"), p.count > 4, p[p.count - 1] == 94 else { return nil }
        let h = p.part(2..<p.count - 1)
        return h.allSatisfy { hostByte[Int($0)] } ? h : nil
    }

    /// Whether another rule already blocks the host this one is under.
    private func covered(_ n: Net) -> Bool {
        guard !n.important, n.types.isEmpty || !n.types.contains(where: { $0 == "top-document" || $0 == "popup" }), n.pattern.starts("||") else { return false }
        let p = n.pattern, hosts = n.whole ? blockedPages : blockedHosts
        var e = 2; while e < p.count, hostByte[Int(p[e])] { e += 1 }
        guard e < p.count, p[e] == 94 || p[e] == 47 || p[e] == 58 || p[e] == 63 else { return false }
        let own = e == p.count - 1 && p[e] == 94 && (n.plain || (n.whole && n.on.isEmpty && n.off.isEmpty))
        var i = 2
        if !own || (!n.whole && blockedPages.contains(p.part(2..<e).hash64)), hosts.contains(p.part(2..<e).hash64) { return true }
        while i < e {
            if p[i] == 46, i + 1 < e, hosts.contains(p.part(i + 1..<e).hash64) { return true }
            i += 1
        }
        return false
    }

    // MARK: Writing request rules

    /// Rules by how they are written, each kind in the order it came.
    private struct Rules {
        /// `plain`: no types named. `guarded`: rules that carry exceptions of their own.
        var plain = Buffer(), typed = Buffer(), guarded = Buffer(), regexes = Buffer()
        var allows = Buffer(), important = Buffer(), importantAllows = Buffer()
    }

    private mutating func gather(_ range: Range<Int>, own: Bool) -> Rules {
        var r = Rules(), seen = Set<UInt64>(minimumCapacity: range.count)
        for n in nets[range] {
            if !own, !n.allow, covered(n) { continue }
            if n.pattern.starts("/"), n.pattern.count > 2, n.pattern.ends("/") {
                guard let rs = Self.regexes(n.pattern.part(1..<n.pattern.count - 1).text), !rs.isEmpty else { miss("a regular expression WebKit can't take", n.pattern); continue }
                for t in rs { rule(n, filter: .text(t), into: n.important ? (n.allow ? \.importantAllows : \.important) : n.allow ? \.allows : \.regexes, &r, &seen) }
                continue
            }
            let kind: WritableKeyPath<Rules, Buffer> = n.allow ? (n.important ? \.importantAllows : \.allows) : n.important ? \.important
                : n.types.isEmpty && n.notTypes.isEmpty && !n.whole ? \.plain : \.typed
            rule(n, filter: .pattern, into: kind, &r, &seen)
            // "A separator or the end" is two rules: as one expression WebKit takes ten times as long to
            // compile it. The 135,000 whole addresses of malware (`$all`) go without: they are matched
            // from their start, whatever follows.
            if !n.whole, Self.mayEnd(n.pattern) { rule(n, filter: .ended, into: kind, &r, &seen) }
        }
        return r
    }

    /// In a list the last rule that matches decides, so each reads: blocks, exceptions, blocks marked
    /// important, their exceptions, and the user's own exceptions. Exceptions count only within their
    /// list, so every list has them all.
    private mutating func writeRequests(to dir: URL, mineFrom: Int) throws -> [(id: String, rules: Int, stamp: String)] {
        var r = gather(0..<mineFrom, own: false)
        for h in Set(allowedPages).sorted() { r.allows.add("{\"trigger\":{\"url-filter\":\".*\",\"if-top-url\":[\(Self.quote(Self.siteRegex(h)))]},\"action\":{\"type\":\"ignore-previous-rules\"}}") }
        let own = gather(mineFrom..<nets.count, own: true)
        // A rule naming no types is written without any, which WebKit takes fastest; this one after them
        // lets pages themselves and pop-ups off again.
        var pages = Buffer(); pages.add("{\"trigger\":{\"url-filter\":\".*\",\"resource-type\":[\"top-document\",\"popup\"]},\"action\":{\"type\":\"ignore-previous-rules\"}}")
        var out: [(id: String, rules: Int, stamp: String)] = []
        func write(_ id: String, _ parts: [(ArraySlice<UInt8>, Int)]) throws {
            var all = [UInt8](); all.reserveCapacity(parts.reduce(2) { $0 + $1.0.count })
            all.append(91)
            for p in parts { all.append(contentsOf: p.0) }
            if all.count > 2 { all.removeLast(2) }
            all.append(93)
            try Self.save(all, to: dir.appendingPathComponent(id + ".json"))
            out.append((id, parts.reduce(0) { $0 + $1.1 }, all.withUnsafeBufferPointer { String($0.hash64, radix: 36) }))
        }
        let last = [r.allows, r.important, r.importantAllows, own.allows, own.importantAllows].map(\.all)
        let room = Self.most - last.reduce(1) { $0 + $1.1 }
        guard room > 10_000 else { throw CoreError("the lists have too many exceptions for WebKit") }
        for p in r.plain.split(room) { try write("rules-\(out.count)", [p, pages.all] + last) }
        for b in [r.typed, r.guarded, r.regexes] { for p in b.split(room) { try write("rules-\(out.count)", [p] + last) } }
        if own.plain.rules + own.typed.rules + own.guarded.rules + own.regexes.rules + own.important.rules > 0 {
            try write("mine", [own.plain, pages, own.typed, own.guarded, own.regexes, own.allows, own.important, own.importantAllows].map(\.all))
        }
        return out
    }

    private enum Filter { case pattern, ended, text(String) }

    /// Whether a pattern's last `^` follows more than a host, where the address may also simply end.
    private static func mayEnd(_ p: Bytes) -> Bool {
        guard p.count > 3, p[p.count - 1] == 94 else { return false }
        return !p.starts("||") || !p.part(2..<p.count - 1).allSatisfy { hostByte[Int($0)] }
    }

    /// Rules being written, one JSON object a line with a comma and newline after each.
    private struct Buffer {
        var bytes: [UInt8] = [], rules = 0
        mutating func add(_ s: String) { bytes.append(contentsOf: s.utf8); end() }
        mutating func end() { bytes.append(44); bytes.append(10); rules += 1 }
        var all: (ArraySlice<UInt8>, Int) { (bytes[...], rules) }
        /// In pieces of at most `most` rules.
        func split(_ most: Int) -> [(ArraySlice<UInt8>, Int)] {
            guard rules > most else { return rules == 0 ? [] : [(bytes[...], rules)] }
            var out: [(ArraySlice<UInt8>, Int)] = [], from = 0, n = 0
            for i in bytes.indices where bytes[i] == 10 { n += 1; if n == most { out.append((bytes[from...i], n)); from = i + 1; n = 0 } }
            if n > 0 { out.append((bytes[from...], n)) }
            return out
        }
    }

    private mutating func rule(_ n: Net, filter: Filter, into kind: WritableKeyPath<Rules, Buffer>, _ r: inout Rules, _ seen: inout Set<UInt64>) {
        let start = r[keyPath: kind].bytes.count
        func undo() { r[keyPath: kind].bytes.removeSubrange(start...) }
        r[keyPath: kind].bytes.append(contentsOf: "{\"trigger\":{\"url-filter\":\"".utf8)
        let at = r[keyPath: kind].bytes.count
        switch filter {
        case .pattern, .ended:
            var ended = false; if case .ended = filter { ended = true }
            guard Self.regex(n.pattern, ended: ended, whole: n.whole, into: &r[keyPath: kind].bytes) else { undo(); miss("not ASCII", n.pattern); return }
        case .text(let t): r[keyPath: kind].bytes.append(contentsOf: Self.quote(t).dropFirst().dropLast().utf8)
        }
        // A rule for every address on every site is a mistake, ours or the list's.
        if !n.allow, n.on.isEmpty, n.types.isEmpty || n.off.isEmpty, r[keyPath: kind].bytes.count - at == 2, r[keyPath: kind].bytes[at] == 46, r[keyPath: kind].bytes[at + 1] == 42, n.third != true || n.types.isEmpty {
            undo(); miss("would block everything", n.pattern); return
        }
        var t = "\""
        if n.matchCase { t += ",\"url-filter-is-case-sensitive\":true" }
        if let third = n.third { t += third ? ",\"load-type\":[\"third-party\"]" : ",\"load-type\":[\"first-party\"]" }
        if !n.whole, !n.types.isEmpty || !n.notTypes.isEmpty {
            let on = (n.types.isEmpty ? Self.parts : n.types).filter { !n.notTypes.contains($0) }
            guard !on.isEmpty else { undo(); return }
            t += ",\"resource-type\":[" + Set(on).sorted().map { "\"\($0)\"" }.joined(separator: ",") + "]"
        } else if !n.whole, !n.allow, kind != \.plain || !n.spare.isEmpty || (!n.on.isEmpty && !n.off.isEmpty) {
            t += ",\"resource-type\":[" + Self.parts.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        }
        let act = n.allow ? "ignore-previous-rules" : "block"
        if !n.spare.isEmpty || (!n.on.isEmpty && !n.off.isEmpty) {
            // Blocked but for some hosts or some sites: the exceptions come right after, in a list where
            // they can undo nothing else.
            let head = String(decoding: r[keyPath: kind].bytes[start...], as: UTF8.self) + t; undo()
            guard !n.allow else { return }
            r.guarded.add(head + Self.sites(on: n.on, off: n.on.isEmpty ? n.off : []) + "},\"action\":{\"type\":\"block\"}}")
            for h in n.spare { r.guarded.add("{\"trigger\":{\"url-filter\":\(Self.quote(Self.siteRegex(h)))\(Self.sites(on: n.on, off: []))},\"action\":{\"type\":\"ignore-previous-rules\"}}") }
            if !n.on.isEmpty, !n.off.isEmpty { r.guarded.add(head + Self.sites(on: n.off, off: []) + "},\"action\":{\"type\":\"ignore-previous-rules\"}}") }
            return
        }
        r[keyPath: kind].bytes.append(contentsOf: t.utf8)
        if !n.on.isEmpty || !n.off.isEmpty { r[keyPath: kind].bytes.append(contentsOf: Self.sites(on: n.on, off: n.off).utf8) }
        r[keyPath: kind].bytes.append(contentsOf: "},\"action\":{\"type\":\"\(act)\"}}".utf8)
        let h = r[keyPath: kind].bytes[start...].withUnsafeBufferPointer { $0.hash64 }
        if seen.insert(h).inserted { r[keyPath: kind].end() } else { undo() }
    }

    /// The sites whose pages a rule holds on. A name such as `google.*` needs a pattern, and WebKit takes
    /// patterns and names only apart.
    static func sites(on: [String], off: [String]) -> String {
        let list = on.isEmpty ? off : on
        guard !list.isEmpty else { return "" }
        let w = on.isEmpty ? "unless" : "if"
        if list.contains(where: { $0.contains("*") }) { return ",\"\(w)-top-url\":[" + list.map { quote(siteRegex($0)) }.joined(separator: ",") + "]" }
        return ",\"\(w)-domain\":[" + list.map { "\"*\($0)\"" }.joined(separator: ",") + "]"
    }

    static func siteRegex(_ host: String) -> String {
        "^[^:]+://+([^:/]+\\.)?" + host.replacingOccurrences(of: ".", with: "\\.").replacingOccurrences(of: "\\.*", with: "\\.[^:/]+").replacingOccurrences(of: "*", with: "[^:/]*") + "[:/]"
    }

    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case _ where u.value < 32: o += " "
            default: o.unicodeScalars.append(u)
            }
        }
        return o + "\""
    }

    /// A list's own pattern (`||host^`, `|start`, `*`, `^`) as WebKit's regular expression, escaped for JSON.
    private static func regex(_ p: Bytes, ended: Bool, whole: Bool, into o: inout [UInt8]) -> Bool {
        var i = 0, end = p.count, tail = false, anchored = false
        if p.starts("||") { o.append(contentsOf: "^[^:]+://+([^:/]+\\\\.)?".utf8); i = 2; anchored = true }
        else if p.starts("|") { o.append(94); i = 1 }
        if end > i, p[end - 1] == 124 { end -= 1; tail = true }
        while end > i, p[end - 1] == 42 { end -= 1; tail = false }
        if !anchored, i == 0 { while i < end, p[i] == 42 { i += 1 } }
        if i == end {
            if o.last == 94 { o.removeLast() }
            if !anchored { o.append(46); o.append(42) }
            return true
        }
        var inHost = anchored
        while i < end {
            let c = p[i]
            switch c {
            case 42: o.append(46); o.append(42); inHost = false
            case 94:
                if inHost { o.append(contentsOf: "[/:?]".utf8); inHost = false }
                else if i == end - 1, ended { o.append(36) }
                else if i == end - 1, whole {}
                else { o.append(contentsOf: "[^a-zA-Z0-9_.%-]".utf8) }
            case 46, 43, 63, 36, 123, 125, 40, 41, 91, 93, 124: o.append(92); o.append(92); o.append(c); if c != 46 { inHost = false }
            case 92: o.append(contentsOf: [92, 92, 92, 92])
            case 34: o.append(92); o.append(34)
            case 0...32, 127...255: return false
            default: o.append(c); if c == 47 { inHost = false }
            }
            i += 1
        }
        if tail { o.append(36) }
        return true
    }

    // MARK: Regular expressions

    /// A list's regular expression as ones WebKit reads: it has no `|`, `\d`, `\w` or `{n}`, so those are
    /// spelled out. Nil when it can't be (look-ahead, word boundaries) or would take too many.
    static func regexes(_ s: String) -> [String]? {
        guard s.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
        var c = Array(s.unicodeScalars.map { Character($0) })[...]
        func alternatives(_ depth: Int) -> [String]? {
            var done: [String] = [], cur = [""]
            while let ch = c.first {
                var atom: [String]
                switch ch {
                case ")": guard depth > 0 else { return nil }; return done + cur
                case "|": c.removeFirst(); done += cur; cur = [""]; continue
                case "(":
                    c.removeFirst()
                    if c.first == "?" { guard c.dropFirst().first == ":" else { return nil }; c.removeFirst(2) }
                    guard let inner = alternatives(depth + 1), c.first == ")" else { return nil }
                    c.removeFirst()
                    // A group that repeats stays one; its choices can't be spelled out.
                    if c.first == "{", inner.count == 1, let close = c.firstIndex(of: "}") {
                        let n = String(c[c.index(after: c.startIndex)..<close]).split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
                        guard let low = n[0], low <= 8, let high = n.count == 2 ? n[1] : low, high >= low, high <= 8 else { return nil }
                        c = c[c.index(after: close)...]
                        let one = "(\(inner[0]))"; atom = [String(repeating: one, count: low) + String(repeating: one + "?", count: high - low)]
                        cur = cur.flatMap { a in atom.map { a + $0 } }
                        continue
                    }
                    if let q = c.first, "?*+{".contains(q) {
                        if q == "?" { c.removeFirst(); atom = [""] + inner; if c.first == "?" { c.removeFirst() } }
                        else { guard inner.count == 1, q != "{" else { return nil }; c.removeFirst(); atom = ["(\(inner[0]))\(q)"] }
                        cur = cur.flatMap { a in atom.map { a + $0 } }
                        if cur.count > 60 { return nil }
                        continue
                    }
                    atom = inner
                case "[":
                    var t = "["; c.removeFirst()
                    if c.first == "^" { t += "^"; c.removeFirst() }
                    while let x = c.first, x != "]" {
                        c.removeFirst()
                        if x == "\\" {
                            guard let e = c.popFirst() else { return nil }
                            switch e { case "d": t += "0-9"; case "w": t += "a-zA-Z0-9_"; case "/", ".", "-", "?", "=", "&", "_", "+", "*", "(", ")", "$", "|", ":", ",", "%": t += e == "-" ? "\\-" : String(e); default: return nil }
                        } else { t.append(x) }
                    }
                    guard c.first == "]" else { return nil }
                    c.removeFirst(); atom = [t + "]"]
                case "\\":
                    c.removeFirst(); guard let e = c.popFirst() else { return nil }
                    switch e {
                    case "d": atom = ["[0-9]"]; case "w": atom = ["[a-zA-Z0-9_]"]; case "D": atom = ["[^0-9]"]; case "W": atom = ["[^a-zA-Z0-9_]"]
                    case "/", "-", "=", "&", "_", ":", ",", "%", "~", "!", "@", ";", "#": atom = [String(e)]
                    case ".", "?", "+", "*", "(", ")", "[", "]", "{", "}", "$", "^", "|", "\\": atom = ["\\\(e)"]
                    default: return nil }
                case "^": guard cur.allSatisfy(\.isEmpty) else { return nil }; c.removeFirst(); atom = ["^"]
                case "$": c.removeFirst(); guard c.isEmpty || c.first == ")" || c.first == "|" else { return nil }; atom = ["$"]
                case "?", "*", "+", "{", "}", "]": return nil
                default: c.removeFirst(); atom = [String(ch)] }
                if let q = c.first, "?*+".contains(q), atom.count == 1, atom[0] != "^", atom[0] != "$" { c.removeFirst(); atom = [atom[0] + String(q)]; if c.first == "?" { c.removeFirst() } }
                else if c.first == "{" {
                    guard atom.count == 1, let close = c.firstIndex(of: "}") else { return nil }
                    let n = String(c[c.index(after: c.startIndex)..<close]).split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
                    c = c[c.index(after: close)...]; if c.first == "?" { c.removeFirst() }
                    guard let low = n[0], low <= 40 else { return nil }
                    var t = String(repeating: atom[0], count: low)
                    if n.count == 2 { if let high = n[1] { guard high >= low, high - low <= 40 else { return nil }; t += String(repeating: atom[0] + "?", count: high - low) } else { t += atom[0] + "*" } }
                    atom = [t]
                }
                cur = cur.flatMap { a in atom.map { a + $0 } }
                if cur.count + done.count > 60 { return nil }
            }
            return depth == 0 ? done + cur : nil
        }
        guard let out = alternatives(0), c.isEmpty, !out.isEmpty else { return nil }
        // One that matches the empty address, or nearly, would block everything.
        guard out.allSatisfy({ $0.filter { $0.isLetter || $0.isNumber || $0 == "/" }.count >= 3 }) else { return nil }
        return Array(Set(out.compactMap(pinned))).sorted()
    }

    /// WebKit makes one machine of all the expressions in a list, and long ones that may start anywhere
    /// multiply each other's size (300 took 23 s and 180 MB). One that begins with a host is tied to the
    /// address's host, which costs nothing; another long one is given up.
    private static func pinned(_ r: String) -> String? {
        if r.hasPrefix("^") { return r }
        if r.hasPrefix("://") { return "^[^:]+" + r }
        if r.range(of: #"^(\\\.)?[a-z0-9-]+(\\\.[a-z0-9-]+)*\\\.[a-z]{2,}/"#, options: .regularExpression) != nil { return "^[^:]+://+([^:/]+\\.)?" + (r.hasPrefix("\\.") ? String(r.dropFirst(2)) : r) }
        return r.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "x", options: .regularExpression).filter { $0 != "\\" }.count <= 30 ? r : nil
    }

    // MARK: Rules for pages

    /// `sites##what`, with its marker found.
    private mutating func pageRule(_ l: Bytes, _ m: (at: Int, length: Int), trusted: Bool) -> Bool {
        let mark = l.part(m.at..<m.at + m.length)
        let allow = mark.count > 2 && mark[1] == 64
        let script = mark.contains("%"), style = mark.contains("$")
        var names = l.part(0..<m.at).text
        var body = l.part(m.at + m.length..<l.count).text
        guard !body.isEmpty || allow else { return false }
        var path = ""
        if names.hasPrefix("[$") {
            // AdGuard's `[$path=/x,domain=a|b]sites##…`.
            guard let close = names.lastIndex(of: "]") else { return false }
            for o in URLCleaner.splitOptions(String(names[names.index(names.startIndex, offsetBy: 2)..<close])) {
                if o == "path" { path = "|/" } else if o.hasPrefix("path=") { path = String(o.dropFirst(5)).replacingOccurrences(of: "\\]", with: "]").replacingOccurrences(of: "\\[", with: "[").replacingOccurrences(of: "\\,", with: ",") }
                else if o.hasPrefix("domain=") { names = names[...close] + o.dropFirst(7).replacingOccurrences(of: "|", with: ",") }
                else { return miss("[$" + (o.split(separator: "=").first.map(String.init) ?? "?") + "]") }
            }
            if let c = names.lastIndex(of: "]") { names = String(names[names.index(after: c)...]) }
        }
        var on: [String] = [], off: [String] = []
        for h in names.split(separator: ",") {
            let h = h.trimmingCharacters(in: .whitespaces)
            if h.hasPrefix("~") { off.append(h.dropFirst().lowercased()) }
            else if h.hasPrefix("/") || h.dropLast(2).contains("*") { continue }
            else if let s = h.firstIndex(of: "/") { on.append(h[..<s].lowercased()); path = String(h[s...]) }
            else { on.append(h.lowercased()) }
        }
        if on.isEmpty, names.split(separator: ",").contains(where: { !$0.hasPrefix("~") }) { return miss("a site given by a pattern") }

        var entry = SiteRules.Entry(kind: .hide, allow: allow, off: off, path: path)
        if script, !body.hasPrefix("//scriptlet(") {
            guard trusted else { return miss("a script from a list that may not run one") }
            entry.kind = .script; entry.body = body
        } else if script || body.hasPrefix("+js(") {
            guard let args = Scriptlets.parse(body) else { return miss("a script call we can't read") }
            guard let name = args.first else { entry.kind = .scriptlet; return allow ? put(entry, on) : false }
            guard let known = Scriptlets.canonical(name, ours: body.hasPrefix("+js("), in: scriptletNames) else { return miss("script " + name) }
            guard trusted || !known.hasPrefix("trusted-") else { return miss("a script from a list that may not run one") }
            if known == "set-constant", args.count > 1, Blocklists.notInSafari.contains(args[1]) { return false }
            entry.kind = .scriptlet; entry.body = Self.json([known] + args.dropFirst())
        } else if body.hasPrefix("^") {
            // uBlock edits the page's HTML before it is read. A script picked out by its text can be
            // stopped as it is added; the rest can't be done here.
            body.removeFirst()
            guard scriptletNames["remove-node-text"] != nil, body.hasPrefix("script:has-text("), body.hasSuffix(")"), !body.dropFirst(16).contains(":has-text(") else { return miss("editing the page's HTML") }
            entry.kind = .scriptlet; entry.body = Self.json(["remove-node-text", "script", String(body.dropFirst(16).dropLast())])
        } else {
            guard let rule = PageSelector.parse(body, braces: style) else { return miss("a selector we can't read") }
            if !rule.path.isEmpty { entry.path = rule.path }
            switch rule.kind {
            case .plain(let sel):
                entry.body = sel
                // For every site: WebKit hides it, unless it is only for some addresses.
                if on.isEmpty, entry.path.isEmpty, !mine { if allow { generic[sel] = ["*"]; return put(entry, on) }; if generic[sel] != ["*"] { generic[sel, default: []] += off }; return true }
                if allow { unhide[sel, default: []] += on }
            case .styled(let css): entry.kind = .css; entry.body = css
            case .smart(let json): entry.kind = .smart; entry.body = json
            }
        }
        return put(entry, on)
    }

    private mutating func put(_ e: SiteRules.Entry, _ on: [String]) -> Bool {
        if on.isEmpty { site.add(host: "", e) } else { site.add(hosts: on, e) }
        return true
    }

    static func json(_ v: Any) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: v, options: [.withoutEscapingSlashes])) ?? Data("[]".utf8), as: UTF8.self) }

    // MARK: What is hidden everywhere

    /// Selectors that hide on every site. WebKit drops a whole rule for one selector it can't read, so
    /// only plain ones (`.name`, `#name`, simple attributes) share a rule.
    private func writeHides(to dir: URL) throws -> (id: String, rules: Int, stamp: String) {
        var b = Buffer(), simple: [String] = [], alone: [String] = []
        for (s, off) in generic where off != ["*"] {
            let except = off + (unhide[s] ?? [])
            if except.isEmpty {
                if s.utf8.allSatisfy({ hostByte[Int($0)] || $0 == 35 || $0 == 62 || $0 == 32 }) && !s.contains("..") && !s.contains("--") { simple.append(s) } else { alone.append(s) }
            } else {
                b.add("{\"trigger\":{\"url-filter\":\".*\",\"load-context\":[\"top-frame\"]\(Self.sites(on: [], off: Array(Set(except)).filter { $0.utf8.allSatisfy { $0 < 128 } }.sorted()))},\"action\":{\"type\":\"css-display-none\",\"selector\":\(Self.quote(s))}}")
            }
        }
        // In the same order every time, so the list is new only when the rules are.
        var lines = b.bytes.split(separator: 10).map { Array($0) + [10] }.sorted { $0.lexicographicallyPrecedes($1) }
        b = Buffer()
        for l in lines { b.bytes.append(contentsOf: l); b.rules += 1 }
        lines = []
        func hide(_ s: String) { b.add("{\"trigger\":{\"url-filter\":\".*\",\"load-context\":[\"top-frame\"]},\"action\":{\"type\":\"css-display-none\",\"selector\":\(Self.quote(s))}}") }
        simple.sort(); alone.sort()
        for i in stride(from: 0, to: simple.count, by: 200) { hide(simple[i..<min(i + 200, simple.count)].joined(separator: ",")) }
        alone.forEach(hide)
        let off = Array(Set(genericOff + allowedPages)).sorted()
        if !off.isEmpty { b.add("{\"trigger\":{\"url-filter\":\".*\"\(Self.sites(on: off, off: []))},\"action\":{\"type\":\"ignore-previous-rules\"}}") }
        let all = [91] + b.bytes.dropLast(2) + [93]
        try Self.save(all, to: dir.appendingPathComponent("hide.json"))
        return ("hide", b.rules, all.withUnsafeBufferPointer { String($0.hash64, radix: 36) })
    }

    static func save(_ b: [UInt8], to f: URL) throws { try Data(b).write(to: f, options: .atomic) }
}
