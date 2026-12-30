import Foundation

// What the filter lists say about particular sites: boxes to hide, styles, smart hiding (PageSelector)
// and page scripts, found by the page's address. One file, read in place (never parsed whole): sorted
// hashes of site names, each pointing at its rules. Looking a page up takes some microseconds.
//
//   "TQSR" version, counts | site hash, first, count … | rule numbers … | where each rule starts … | rules

public final class SiteRules: @unchecked Sendable {
    public enum Kind: UInt8, Sendable {
        case hide = 1, css, smart, scriptlet, script
        /// Exceptions for whole pages.
        case noGeneric = 10, noSpecific, noHiding, noScripts, allowPage
    }

    struct Entry { var kind: Kind; var allow = false; var off: [String] = []; var path = ""; var body = "" }

    /// What a page gets.
    public struct Page: Sendable {
        public var hide: [String] = []
        public var css: [String] = []
        /// Smart rules, as JSON for smart.js.
        public var smart: [String] = []
        /// Script calls, as JSON: the name, then its arguments.
        public var scriptlets: [String] = []
        public var scripts: [String] = []
        /// Whether to close the empty boxes ads leave (gaps.js): main frames, unless the lists spare the page.
        public var gaps = false
        /// Whether to show the whole of an article the page has loaded but hides (whole.js): main frames, with `blocking.paywalls`.
        public var whole = false
        public var isEmpty: Bool { !gaps && !whole && hide.isEmpty && css.isEmpty && smart.isEmpty && scriptlets.isEmpty && scripts.isEmpty }
    }

    private static let magic: UInt32 = 0x5253_5154, version: UInt32 = 1

    static func hash(_ s: some StringProtocol) -> UInt64 { var h: UInt64 = 0xcbf29ce484222325; for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }; return h }

    // MARK: Writing

    struct Builder {
        private var sites: [UInt64: [UInt32]] = [:]
        private var starts: [UInt32] = [0], blob: [UInt8] = [], known: [UInt64: UInt32] = [:]

        mutating func add(host: String, _ e: Entry) { add(hosts: [host], e) }
        mutating func add(hosts: [String], _ e: Entry) {
            // Fields end in 0x1F, which no rule has.
            var b: [UInt8] = [e.kind.rawValue, e.allow ? 1 : 0]
            for f in [e.off.joined(separator: ","), e.path, e.body] { b.append(contentsOf: f.utf8); b.append(0x1F) }
            let h = b.withUnsafeBufferPointer { $0.hash64 }
            let n: UInt32
            if let k = known[h] { n = k } else {
                n = UInt32(starts.count - 1)
                known[h] = n; blob.append(contentsOf: b); starts.append(UInt32(blob.count))
            }
            for host in hosts { sites[SiteRules.hash(host), default: []].append(n) }
        }

        func write(to file: URL) throws {
            var d = Data()
            func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            let keys = sites.keys.sorted()
            put32(SiteRules.magic); put32(SiteRules.version); put32(UInt32(keys.count)); put32(UInt32(starts.count - 1))
            var refs: [UInt32] = []
            for k in keys {
                withUnsafeBytes(of: k.littleEndian) { d.append(contentsOf: $0) }
                var had = Set<UInt32>(); let mine = sites[k]!.filter { had.insert($0).inserted }
                put32(UInt32(refs.count)); put32(UInt32(mine.count)); refs += mine
            }
            put32(UInt32(refs.count))
            refs.withUnsafeBytes { d.append(contentsOf: $0) }
            starts.withUnsafeBytes { d.append(contentsOf: $0) }
            d.append(contentsOf: blob)
            try d.write(to: file, options: .atomic)
        }
    }

    // MARK: Reading

    private let data: Data
    private let siteCount: Int, ruleCount: Int, refsAt: Int, startsAt: Int, blobAt: Int

    /// Nil when the file is missing, cut short or from another version (the lists are then converted again).
    public init?(file: URL) {
        guard let d = try? Data(contentsOf: file, options: .mappedIfSafe), d.count > 20 else { return nil }
        data = d
        func at(_ i: Int) -> Int { Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt32.self) }) }
        guard at(0) == Int(Self.magic), at(4) == Int(Self.version) else { return nil }
        siteCount = at(8); ruleCount = at(12)
        let count = 16 + siteCount * 16
        guard d.count >= count + 4 else { return nil }
        refsAt = count + 4; startsAt = refsAt + at(count) * 4; blobAt = startsAt + (ruleCount + 1) * 4
        guard d.count >= blobAt, d.count == blobAt + at(blobAt - 4) else { return nil }
    }

    private func rules(_ name: some StringProtocol, _ body: (Entry) -> Void) {
        let want = Self.hash(name)
        data.withUnsafeBytes { p in
            func u32(_ i: Int) -> Int { Int(p.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            var low = 0, high = siteCount
            while low < high {
                let mid = (low + high) / 2, k = p.loadUnaligned(fromByteOffset: 16 + mid * 16, as: UInt64.self)
                if k < want { low = mid + 1 } else { high = mid }
            }
            guard low < siteCount, p.loadUnaligned(fromByteOffset: 16 + low * 16, as: UInt64.self) == want else { return }
            let first = u32(16 + low * 16 + 8), n = u32(16 + low * 16 + 12)
            for i in first..<first + n {
                let r = u32(refsAt + i * 4), a = blobAt + u32(startsAt + r * 4), b = blobAt + u32(startsAt + r * 4 + 4)
                guard b - a > 4, let kind = Kind(rawValue: p[a]) else { continue }
                let f = p[(a + 2)..<b].split(separator: 0x1F, maxSplits: 3, omittingEmptySubsequences: false)
                guard f.count > 2 else { continue }
                body(Entry(kind: kind, allow: p[a + 1] == 1, off: f[0].isEmpty ? [] : String(decoding: f[0], as: UTF8.self).split(separator: ",").map(String.init),
                           path: String(decoding: f[1], as: UTF8.self), body: String(decoding: f[2], as: UTF8.self)))
            }
        }
    }

    /// The names a host's rules may be under: "", itself, each parent, and `name.*` for each.
    static func names(_ host: String) -> [String] {
        let labels = host.split(separator: ".")
        var out = [""]
        for i in labels.indices {
            out.append(labels[i...].joined(separator: "."))
            // `google.*` stands for any ending: one label, or two such as co.uk.
            for tail in [1, 2] where labels.count - i > tail {
                if tail == 2, labels[labels.count - 2].count > 3 { continue }
                out.append(labels[i..<(labels.count - tail)].joined(separator: ".") + ".*")
            }
        }
        return out
    }

    static func under(_ host: String, _ site: String) -> Bool {
        if site.hasSuffix(".*") { return names(host).contains(site) }
        return host == site || host.hasSuffix("." + site)
    }

    /// `top`: the page a frame is in, whose exceptions hold in it too.
    /// `whole`: whether articles are to be shown whole (the setting `blocking.paywalls`).
    public func page(_ url: URL, top: URL? = nil, whole: Bool = false) -> Page {
        guard let host = url.host()?.lowercased() else { return Page() }
        if let top = top?.host()?.lowercased(), top != host {
            var free = false
            for name in Self.names(top) { rules(name) { if $0.kind == .allowPage { free = true } } }
            if free { return Page() }
        }
        var got: [Entry] = [], not: [Kind: Set<String>] = [:], stop = Set<Kind>()
        lazy var path = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
        for name in Self.names(host) {
            rules(name) { e in
                if e.kind.rawValue >= 10 { stop.insert(e.kind); return }
                if !e.path.isEmpty, !Self.matches(path, e.path) { return }
                if e.off.contains(where: { Self.under(host, $0) }) { return }
                if e.allow { not[e.kind, default: []].insert(e.body) } else { got.append(e) }
            }
        }
        var p = Page()
        if stop.contains(.allowPage) { return p }
        p.gaps = (top == nil || top == url) && stop.isDisjoint(with: [.noHiding, .noGeneric])
        p.whole = (top == nil || top == url) && whole
        var had = Set<String>()
        for e in got {
            if let n = not[e.kind], n.contains(e.body) || n.contains("") { continue }
            switch e.kind {
            case .hide, .css, .smart: if stop.contains(.noHiding) || stop.contains(.noSpecific) { continue }
            default: if stop.contains(.noScripts) { continue }
            }
            guard had.insert("\(e.kind.rawValue)" + e.body).inserted else { continue }
            switch e.kind {
            case .hide: p.hide.append(e.body)
            case .css: p.css.append(e.body)
            case .smart: p.smart.append(e.body)
            case .scriptlet: p.scriptlets.append(e.body)
            default: p.scripts.append(e.body)
            }
        }
        return p
    }

    /// A rule's `path`: the start of the address's path, `/a regular expression/`, or `!` and what it must not be.
    static func matches(_ path: String, _ rule: String) -> Bool {
        if rule.hasPrefix("!") { return !matches(path, String(rule.dropFirst())) }
        if rule.count > 2, rule.hasPrefix("/"), rule.hasSuffix("/"), let re = URLCleaner.regex(rule) {
            return re.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
        }
        return rule == "|/" || rule == "/|" ? path == "/" : path.hasPrefix(rule)
    }
}
