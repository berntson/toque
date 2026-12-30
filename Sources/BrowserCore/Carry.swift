import Foundation

// Bookmarks, blocking rules, and choices about sites and searching, as one file, to take from one
// Toque to another (the Mac's to the iPhone's, or back). Bringing one in only adds: a bookmark, a site's
// setting or a setting that is already there stays as it is, and nothing is deleted. History,
// cookies and logins are never in it.

public enum Carry {
    /// A site's settings that mean the same on both; zoom, the version asked for and permissions don't.
    static let siteKeys: Set<String> = ["dark", "dark.brightness", "dark.contrast", "dark.sepia", "block", "paywalls", "popups", "autoplay",
                                        "javascript", "images", "privacy", "fingerprinting", "mousemoves", "gpc"]
    static let settingKeys = ["start.name", "search.engine", "search.suggestions", "search.keywords", "dark.mode", "dark.brightness", "dark.contrast",
                              "dark.sepia", "blocking.cosmetic", "blocking.annoyances", "blocking.paywalls", "links.stripTracking",
                              "links.skipRedirects", "links.preferHTTPS", "bookmarks.summarize", "privacy.globalPrivacyControl"]

    public static func export(_ store: Store) throws -> [String: Any] {
        let own = try Settings.overrides()
        return [
            "toque": 1, "made": Int(now()),
            "bookmarks": try store.bookmarks().map { b in
                ["url": b["url"] ?? "", "title": b["title"] ?? "", "folder": b["folder"] ?? "", "tags": b["tags"] ?? [String](),
                 "note": b["note"] ?? "", "summary": b["summary"] ?? ""]
            },
            "sites": try store.sites().compactMap { s -> [String: Any]? in
                let mine = (s["settings"] as? [String: Any] ?? [:]).filter { siteKeys.contains($0.key) }
                return mine.isEmpty ? nil : ["host": s["host"] ?? "", "settings": mine]
            },
            "settings": own.filter { settingKeys.contains($0.key) },
            "rules": Blocklists.numberedRules().map(\.1).filter(plain),
        ]
    }

    /// A rule that only blocks or hides. One that runs a script or rewrites a page is not taken from a file.
    static func plain(_ rule: String) -> Bool {
        !["+js(", "script:inject", "#%#", "#@%#", "#$", "$$", "$@$", "removeparam", "urlskip", "redirect", "replace="].contains { rule.contains($0) }
            && !rule.contains(where: \.isNewline)
    }

    /// What is new in FILE's data here, added if `apply`.
    public static func bringIn(_ data: Data, to store: Store, apply: Bool, actor: String) throws -> [String: Int] {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any], d["toque"] as? Int == 1 else {
            throw CoreError("not a file from `\(Brand.cli) carry export`")
        }
        var n = ["bookmarks": 0, "sites": 0, "settings": 0, "rules": 0]
        for b in d["bookmarks"] as? [[String: Any]] ?? [] {
            guard let url = b["url"] as? String, ["http", "https"].contains(URL(string: url)?.scheme?.lowercased() ?? "") else { continue }
            if let id = try store.bookmarkID(url: url), try store.bookmark(id: id)?["owner"] as? String == Person.id { continue }
            n["bookmarks"]! += 1
            guard apply else { continue }
            let id = try store.addBookmark(url: url, title: b["title"] as? String ?? "", folder: b["folder"] as? String ?? "",
                                           tags: b["tags"] as? [String] ?? [], note: b["note"] as? String ?? "", actor: actor)
            if let s = b["summary"] as? String, !s.isEmpty { _ = try store.editBookmark(id: id, summary: s, actor: actor) }
        }
        for s in d["sites"] as? [[String: Any]] ?? [] {
            guard let host = s["host"] as? String, URL(string: "https://" + host)?.host() != nil else { continue }
            let have = try store.site(host)
            for (k, v) in s["settings"] as? [String: Any] ?? [:] where siteKeys.contains(k) && have[k] == nil {
                guard let ok = try? SiteSettings.validate(k, "\(v)") else { continue }
                n["sites"]! += 1
                if apply { _ = try store.setSite(host, key: k, value: ok, actor: actor) }
            }
        }
        let own = try Settings.overrides()
        for (k, v) in d["settings"] as? [String: Any] ?? [:] where settingKeys.contains(k) && own[k] == nil {
            n["settings"]! += 1
            if apply { _ = try Settings.set(k, v as? String ?? JSON.string(v, pretty: false)) }
        }
        var rules = Set(Blocklists.numberedRules().map(\.1))
        for r in d["rules"] as? [String] ?? [] where plain(r) && rules.insert(r).inserted {
            n["rules"]! += 1
            if apply { try Blocklists.addRule(r, note: "brought in", actor: actor) }
        }
        return n
    }

    public static func words(_ n: [String: Int]) -> String {
        let one = ["bookmarks": "bookmark", "sites": "site setting", "settings": "setting", "rules": "blocking rule"]
        let parts = ["bookmarks", "sites", "settings", "rules"].compactMap { k in n[k].flatMap { $0 == 0 ? nil : "\($0) \(one[k]!)\($0 == 1 ? "" : "s")" } }
        return parts.isEmpty ? "nothing new" : parts.joined(separator: ", ")
    }
}
