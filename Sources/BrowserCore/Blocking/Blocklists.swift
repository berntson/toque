import Foundation

// Ad blocking, the data half. Filter lists (uBlock and AdGuard syntax) are downloaded into the cache
// and converted, all together, by FilterCompiler: JSON rule lists for WebKit, and `site.rules`, what
// they say about particular sites. With them go the site lists the user has added (SiteLists) and, last,
// the user's own rules (rules.txt). The app has WebKit compile the JSON, and looks each page up in the site rules.

public enum Blocklists {
    public struct List {
        public let id: String
        public let name: String
        /// Where it is downloaded from; nil for a site list, which never is.
        public let url: String?
        public let group: String   // ads, privacy, annoyances, paywalls, links
    }

    // uBlock's lists from its CDN, where each comes with its `!#include` files folded in (the plain
    // filters.txt is a third of the list without them); its `!#if` sections are kept as Safari would.
    public static let lists: [List] = [
        List(id: "adguard-base", name: "AdGuard Base (includes EasyList)", url: "https://filters.adtidy.org/extension/safari/filters/2.txt", group: "ads"),
        List(id: "ublock", name: "uBlock filters", url: "https://ublockorigin.github.io/uAssetsCDN/filters/filters.min.txt", group: "ads"),
        List(id: "ublock-quick", name: "uBlock quick fixes", url: "https://ublockorigin.github.io/uAssetsCDN/filters/quick-fixes.min.txt", group: "ads"),
        List(id: "ublock-unbreak", name: "uBlock unbreak", url: "https://ublockorigin.github.io/uAssetsCDN/filters/unbreak.min.txt", group: "ads"),
        List(id: "peter-lowe", name: "Peter Lowe's ad and tracking servers", url: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext", group: "ads"),
        List(id: "adguard-tracking", name: "AdGuard Tracking Protection", url: "https://filters.adtidy.org/extension/safari/filters/3.txt", group: "privacy"),
        List(id: "easyprivacy", name: "EasyPrivacy", url: "https://easylist.to/easylist/easyprivacy.txt", group: "privacy"),
        List(id: "ublock-privacy", name: "uBlock privacy", url: "https://ublockorigin.github.io/uAssetsCDN/filters/privacy.min.txt", group: "privacy"),
        List(id: "ublock-badware", name: "uBlock badware risks", url: "https://ublockorigin.github.io/uAssetsCDN/filters/badware.min.txt", group: "privacy"),
        List(id: "urlhaus", name: "Malicious URL blocklist (URLhaus)", url: "https://malware-filter.gitlab.io/urlhaus-filter/urlhaus-filter-ag-online.txt", group: "privacy"),
        List(id: "adguard-annoyances", name: "AdGuard Annoyances (cookie notices, pop-ups, widgets)", url: "https://filters.adtidy.org/extension/safari/filters/14.txt", group: "annoyances"),
        List(id: "adguard-social", name: "AdGuard Social Media (share buttons, trackers)", url: "https://filters.adtidy.org/extension/safari/filters/4.txt", group: "annoyances"),
        List(id: "ublock-cookies", name: "uBlock cookie notices", url: "https://ublockorigin.github.io/uAssetsCDN/filters/annoyances-cookies.txt", group: "annoyances"),
        // Tracking parameters only: read by URLCleaner, not converted into WebKit rules.
        List(id: "adguard-url-tracking", name: "AdGuard URL Tracking (parameters)", url: "https://filters.adtidy.org/windows/filters/17.txt", group: "links"),
    ]

    public static var dir: URL { Paths.cache.appendingPathComponent("lists") }
    /// What the lists say about particular sites.
    public static var siteRules: URL { dir.appendingPathComponent("site.rules") }
    public static var metaFile: URL { dir.appendingPathComponent("meta.json") }
    public static var rulesFile: URL { Paths.home.appendingPathComponent("rules.txt") }

    /// Groups with a setting of their own.
    private static func wanted(_ group: String, _ paywalls: PaywallSites) -> Bool {
        group == "annoyances" ? Settings.bool("blocking.annoyances") : group == "paywalls" ? paywalls.any : true
    }
    /// Lists left out on iPhone: URLhaus is half of all the rules, for downloads an iPhone would not run.
    #if os(iOS)
    static let tooBig: Set<String> = ["urlhaus"]
    #else
    static let tooBig: Set<String> = []
    #endif
    /// Lists in use, given the settings: the downloaded ones, then the site lists.
    public static func active(_ paywalls: PaywallSites = .now) -> [List] {
        (lists.filter { $0.group != "links" && !tooBig.contains($0.id) } + added(paywalls).map(\.list)).filter { wanted($0.group, paywalls) }
    }
    /// What the lists are to be converted from, as words: when it differs from `converted`, they are converted again.
    public static var using: [String] { let p = PaywallSites.now; return active(p).map(\.id) + [p.key] }
    /// The same, of the lists as they are; nil from before this was kept.
    public static var converted: [String]? { meta()["using"] as? [String] }
    private static func added(_ paywalls: PaywallSites) -> [(list: List, read: SiteList)] {
        SiteLists.all.compactMap { l in SiteLists.read(l.file, choice: paywalls).map { (List(id: "site-list-" + l.id, name: $0.name.isEmpty ? l.id : $0.name, url: nil, group: $0.group), $0) } }
    }

    /// The text of the lists that carry `$removeparam` and `$urlskip` rules, for URLCleaner.
    public static func cleanerTexts() -> [String] {
        ["adguard-url-tracking", "ublock-privacy", "adguard-tracking"].compactMap {
            (try? Data(contentsOf: dir.appendingPathComponent("\($0).txt"), options: .mappedIfSafe)).map(cleanerLines)
        }.map(directives) + [(try? String(contentsOf: rulesFile, encoding: .utf8)) ?? "", URLCleaner.builtIn]
    }

    /// The lines of a list URLCleaner can use, and the `!#if` lines around them, in order. A search
    /// through the bytes: the lists have some 150,000 lines, and it wants about 3,000.
    static func cleanerLines(_ list: Data) -> String {
        var kept = Data()
        list.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            guard var at = all.baseAddress else { return }
            let end = at + all.count
            while at < end {
                let stop = memchr(at, 0x0A, end - at).map { UnsafeRawPointer($0) } ?? end
                let n = stop - at
                if (n > 1 && memcmp(at, "!#", 2) == 0) || memmem(at, n, "removeparam", 11) != nil || memmem(at, n, "urlskip", 7) != nil {
                    kept.append(at.assumingMemoryBound(to: UInt8.self), count: n)
                    kept.append(0x0A)
                }
                at = stop + 1
            }
        }
        return String(decoding: kept, as: UTF8.self)
    }

    /// APIs Safari does not have that AdGuard's Tracking Protection list stubs out on every site
    /// (`set-constant navigator.getBattery noopPromiseResolve`, `navigator.privateAttribution
    /// undefined`), meant for Chrome and Firefox. In Safari's engine the stub adds the property, so
    /// `'getBattery' in navigator` turns true and Toque stops looking like Safari, for no privacy
    /// gained (docs/PRIVACY.md). Such rules, their exceptions included, are dropped.
    static let notInSafari = ["navigator.getBattery", "navigator.privateAttribution"]

    /// Whether an `!#if` condition holds here.
    static func truth(_ cond: String) -> Bool {
        let on: Set<String> = ["env_safari", "ext_ublock", "cap_user_stylesheet"]
        return cond.components(separatedBy: "||").contains { part in
            part.components(separatedBy: "&&").allSatisfy { term in
                var t = term.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                var neg = false
                while t.hasPrefix("!") { neg.toggle(); t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
                return on.contains(t) != neg
            }
        }
    }

    /// Keeps the `!#if` sections uBlock would use in Safari and drops the rest (other browsers,
    /// HTML filtering, its Lite edition).
    static func directives(_ text: String) -> String {
        var keep: [Bool] = []   // one per open !#if: whether its current branch is kept
        var out: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("!#if ") { keep.append(truth(String(line.dropFirst(5)))); continue }
            if line.hasPrefix("!#else") { if !keep.isEmpty { keep[keep.count - 1].toggle() }; continue }
            if line.hasPrefix("!#endif") { if !keep.isEmpty { keep.removeLast() }; continue }
            if keep.allSatisfy({ $0 }) { out.append(line) }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Status

    public static func meta() -> [String: Any] {
        guard let d = try? Data(contentsOf: metaFile), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return m
    }

    /// The rule lists for WebKit, each with a stamp that changes only when its rules do, so the app
    /// recompiles just those.
    public static func compiled() -> [(id: String, file: URL, stamp: String)] {
        guard current else { return [] }
        return ((meta()["rules"] as? [[String: Any]]) ?? []).compactMap { m in
            guard let id = m["id"] as? String, m["rules"] as? Int ?? 0 > 0 else { return nil }
            return (id, dir.appendingPathComponent("\(id).json"), m["stamp"] as? String ?? "0")
        }
    }

    // MARK: Update

    /// Downloads lists older than `maxAge` hours (all with force), then converts everything.
    public static func update(force: Bool = false, maxAge: Double = 20, log: (String) -> Void = { _ in }) throws -> [String: Any] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var tried = 0, got = 0
        for list in lists where !tooBig.contains(list.id) {
            guard let url = list.url else { continue }
            let file = dir.appendingPathComponent("\(list.id).txt")
            let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) / 3600 }
            if !force, let age, age < maxAge { continue }
            log("downloading \(list.name)")
            tried += 1
            do {
                let data = try fetch(url)
                // A sign-in page or an empty answer (a hotel's network) never replaces a list.
                guard let first = data.first(where: { !" \n\r\t\u{FEFF}".utf8.contains($0) }), first != UInt8(ascii: "<") else { throw CoreError("not a list") }
                got += 1
                try data.write(to: file, options: .atomic)
            } catch {
                log("could not download \(list.name): \(error)")
            }
        }
        // Offline: nothing new to convert, and the next check tries again.
        if tried > 0, got == 0 { throw CoreError("no list could be downloaded") }
        return try build(downloaded: Int(now()), log: log)
    }

    private static let building = NSLock()

    /// Lists whose rules may run scripts of their own and the scriptlets named `trusted-`: the ones
    /// written by the blockers' own makers, and the user. A site list can't ask for one.
    private static func trusted(_ id: String) -> Bool { ["adguard", "ublock", "mine"].contains { id.hasPrefix($0) } }

    /// Converts the downloaded lists and the user's rules (a few seconds; nothing is fetched).
    @discardableResult
    public static func build(downloaded: Int? = nil, skipped: (([(why: String, rule: String)]) -> Void)? = nil, log: (String) -> Void = { _ in }) throws -> [String: Any] {
        building.lock(); defer { building.unlock() }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let library = Scriptlets.standard
        guard !library.names.isEmpty else { throw CoreError("Resources/blocking/scriptlets.js is missing beside \(Brand.cli)") }
        var names: [(id: String, name: String, group: String)] = [], sources: [FilterCompiler.Source] = []
        let paywalls = PaywallSites.now, use = active(paywalls)
        let siteLists = Dictionary(uniqueKeysWithValues: added(paywalls).map { ($0.list.id, $0.read) })
        for l in use {
            guard let d = siteLists[l.id].map({ Data($0.rules.map(\.rule).joined(separator: "\n").utf8) }) ?? (try? Data(contentsOf: dir.appendingPathComponent("\(l.id).txt"))) else { continue }
            names.append((l.id, l.name, l.group)); sources.append(.init(id: l.id, text: d, trusted: trusted(l.id)))
        }
        names.append(("mine", "Your rules", "mine"))
        sources.append(.init(id: "mine", text: (try? Data(contentsOf: rulesFile)) ?? Data(), trusted: true))
        log("converting \(names.count) lists")
        var compiler = FilterCompiler(scriptlets: library.names)
        compiler.explain = skipped != nil
        let rules = try compiler.run(sources, to: dir)
        skipped?(compiler.skipped)
        // `built` is any conversion; `downloaded` only a fetch, which the daily update goes by.
        let old = Blocklists.meta()
        let meta: [String: Any] = [
            "built": Int(now()), "downloaded": downloaded ?? old["downloaded"] ?? old["built"] ?? 0, "form": form, "library": stamp, "using": use.map(\.id) + [paywalls.key],
            "rules": rules.map { ["id": $0.id, "rules": $0.rules, "stamp": $0.stamp] },
            "lists": names.map { n in
                let c = compiler.counts[n.id] ?? .init()
                return ["id": n.id, "name": n.name, "group": n.group, "sourceRules": c.source, "requestRules": c.network, "pageRules": c.inPage, "skipped": c.skipped + (siteLists[n.id]?.problems.count ?? 0)]
            },
            "unsupported": compiler.unknown,
        ]
        try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]).write(to: metaFile, options: .atomic)
        dropOld()
        return meta
    }

    /// How the converted lists are written: a change here has them converted again.
    private static let form = 3
    /// Changes with what comes with the app: the scriptlets, and any site lists.
    private static let stamp = Scriptlets.standard.stamp + "-" + String(SiteLists.stamp, radix: 36)

    /// Whether the converted lists are this version's.
    public static var current: Bool {
        let m = meta()
        return m["form"] as? Int == form && m["library"] as? String == stamp
    }

    /// The rule lists as Safari's content blockers take them: the same files, each with a last rule that lets
    /// everything through on the sites where blocking is off. Written to `safari/0.json`, `1.json`, …
    public static func writeSafari(off sites: [String]) throws -> Int {
        let to = dir.appendingPathComponent("safari"), fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let quoted = sites.filter { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) } }
            .map { "\"^https?://([^/]*\\\\.)?" + $0.replacingOccurrences(of: ".", with: "\\\\.") + "[:/]\"" }
        let lists = compiled()
        for (i, l) in lists.enumerated() {
            let part = to.appendingPathComponent("\(i).part"), file = to.appendingPathComponent("\(i).json")
            try? fm.removeItem(at: part)
            try fm.copyItem(at: l.file, to: part)   // a clone: no space, no time
            if !quoted.isEmpty {
                let h = try FileHandle(forWritingTo: part)
                try h.truncate(atOffset: try h.seekToEnd() - 1)   // the closing bracket
                try h.write(contentsOf: Data(",{\"trigger\":{\"url-filter\":\".*\",\"if-top-url\":[\(quoted.joined(separator: ","))]},\"action\":{\"type\":\"ignore-previous-rules\"}}]".utf8))
                try h.close()
            }
            _ = try fm.replaceItemAt(file, withItemAt: part)
        }
        for f in try fm.contentsOfDirectory(at: to, includingPropertiesForKeys: nil) where (Int(f.deletingPathExtension().lastPathComponent) ?? -1) >= lists.count { try? fm.removeItem(at: f) }
        return lists.count
    }

    /// Whether any list has been downloaded.
    public static var haveLists: Bool { active().contains { $0.url != nil && FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0.id).txt").path) } }

    /// Whether a list in use has never been converted (the cache was cleared, or a first start offline).
    public static var incomplete: Bool {
        let have = Set(((meta()["lists"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String })
        return active().contains { !have.contains($0.id) }
    }

    /// Converted files of versions before this one.
    private static func dropOld() {
        let fm = FileManager.default
        for l in lists.map(\.id) { for end in ["json", "advanced.txt"] { try? fm.removeItem(at: dir.appendingPathComponent("\(l).\(end)")) } }
        for f in ["mine.advanced.txt", "bypass-paywalls.txt"] { try? fm.removeItem(at: dir.appendingPathComponent(f)) }
        for f in (try? fm.contentsOfDirectory(at: Paths.cache, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent == "engine" || f.lastPathComponent.hasPrefix("engine-") { try? fm.removeItem(at: f) }
    }

    /// uBlock's `$badfilter`: `RULE$badfilter` turns RULE off in every list. uBlock unbreak uses it
    /// on rules other lists get wrong, such as Peter Lowe's `||t.co^`, which broke every link on X
    /// (10 November 2026).
    enum Badfilters {
        static let cosmetic = ["##", "#@#", "#?#", "#@?#", "#$#", "#@$#", "#%#", "#@%#", "$$", "$@$"]

        /// A network rule as `$badfilter` names it: its pattern and options, the options sorted and
        /// without `badfilter`; and whether it is a `$badfilter` rule. Comments and cosmetic rules: nil.
        static func key(_ raw: Substring) -> (key: String, pattern: String, bad: Bool)? {
            let line = Substring(raw.trimmingCharacters(in: .whitespaces))
            guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("["), !cosmetic.contains(where: { line.contains($0) }) else { return nil }
            guard let i = URLCleaner.optionsStart(line) else { return (String(line), String(line), false) }
            let pattern = String(line[..<i])
            var options = URLCleaner.splitOptions(String(line[line.index(after: i)...])).map { $0.trimmingCharacters(in: .whitespaces) }
            let bad = options.contains("badfilter")
            options.removeAll { $0 == "badfilter" }
            return (options.isEmpty ? pattern : pattern + "$" + options.sorted().joined(separator: ","), pattern, bad)
        }
    }

    private static func fetch(_ url: String) throws -> Data {
        guard let u = URL(string: url) else { throw CoreError("bad list URL \(url)") }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<Data, Error> = .failure(CoreError("no response"))
        URLSession.shared.dataTask(with: u) { data, response, error in
            if let error { result = .failure(error) }
            else if let http = response as? HTTPURLResponse, http.statusCode != 200 { result = .failure(CoreError("HTTP \(http.statusCode)")) }
            else { result = .success(data ?? Data()) }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    // MARK: The user's rules

    public static func myRules() -> [String] {
        ((try? String(contentsOf: rulesFile, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Rules only (comments and blanks left out), numbered from 1 as `rules` shows them.
    public static func numberedRules() -> [(Int, String, String)] {
        var out: [(Int, String, String)] = []
        var note = ""
        for line in myRules() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("!") { note = String(t.dropFirst()).trimmingCharacters(in: .whitespaces); continue }
            if t.isEmpty { note = ""; continue }
            out.append((out.count + 1, t, note))
            note = ""
        }
        return out
    }

    public static func addRule(_ rule: String, note: String?, actor: String) throws {
        Paths.ensure()
        var text = (try? String(contentsOf: rulesFile, encoding: .utf8)) ?? "! \(Brand.name): your own rules (uBlock / AdGuard syntax). `\(Brand.cli) rules` lists them.\n"
        if !text.hasSuffix("\n") { text += "\n" }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        text += "\n! \(stamp) \(actor)\(note.map { ": \($0)" } ?? "")\n\(rule)\n"
        try text.write(to: rulesFile, atomically: true, encoding: .utf8)
    }

    /// Rules for one more news site: without `hide`, its scripts' cookies and its saved storage go, where
    /// sites count the articles read (a sign-in is seldom among them: scripts can't see most of those).
    public static func paywallRules(_ host: String, hide: String?) throws -> [String] {
        let h = host.lowercased()
        guard h.contains("."), h.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }) else { throw CoreError("\(host) is not a site, such as example.com") }
        if let hide {
            guard !hide.isEmpty, !hide.hasPrefix("+js("), !hide.contains(where: \.isNewline) else { throw CoreError("--hide takes a CSS selector") }
            return ["\(h)##\(hide)"]
        }
        return ["\(h)##+js(remove-cookie)", "\(h)##+js(set-local-storage-item, /^/, $remove$)", "\(h)##+js(set-session-storage-item, /^/, $remove$)"]
    }

    public static func removeRule(_ n: Int) throws -> String {
        let numbered = numberedRules()
        guard let target = numbered.first(where: { $0.0 == n }) else { throw CoreError("no rule \(n); `\(Brand.cli) rules` lists them") }
        var lines = myRules()
        guard let idx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == target.1 }) else { throw CoreError("rule \(n) not found") }
        lines.remove(at: idx)
        if idx > 0, lines[idx - 1].hasPrefix("!"), idx - 1 > 0 { lines.remove(at: idx - 1) }
        try lines.joined(separator: "\n").write(to: rulesFile, atomically: true, encoding: .utf8)
        return target.1
    }
}
