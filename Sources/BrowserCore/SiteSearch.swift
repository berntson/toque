import Foundation

// Sites' own search boxes, found as their pages load (OpenSearch: a page's
// <link rel="search" type="application/opensearchdescription+xml">; hopper#482). Derived data, in
// Caches: if the file goes, the searches come back as the sites are visited again. In the address
// bar "site.com words" searches that site, and Tab after a site that has one starts its search;
// `toque keywords add KEY --from SITE` gives one a short key of its own.

public enum SiteSearches {
    public static var file: URL { Paths.cache.appendingPathComponent("site-searches.json") }

    /// Every site looked at: its name and address (with %s for the words), or `none` when it has none.
    public static func all() -> [String: [String: Any]] {
        cache.value(file) { d in d.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: [String: Any]] ?? [:] }
    }
    private static let cache = FileCache<[String: [String: Any]]>()

    /// A host as a site: lower case, without `www.`.
    public static func site(_ host: String) -> String {
        var h = host.lowercased()
        // As pages report it: münchen.de is xn--mnchen-3ya.de.
        if !h.utf8.allSatisfy({ $0 < 128 }), let ascii = URLComponents(string: "https://" + h)?.encodedHost { h = ascii.lowercased() }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    public static func record(host: String, name: String?, template: String?) {
        var a = all()
        var e: [String: Any] = ["found": Date().timeIntervalSince1970]
        if let name, let template { e["name"] = name; e["url"] = template } else { e["none"] = true }
        a[site(host)] = e
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: a, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }

    /// The site's search, as a keyword whose key is the site.
    public static func find(_ host: String) -> Settings.Keyword? {
        let s = site(host)
        guard let e = all()[s], let name = e["name"] as? String, let url = e["url"] as? String else { return nil }
        return Settings.Keyword(key: s, name: name, url: url)
    }

    /// Looked at within the last month (found or not), so a page load need not ask again.
    public static func fresh(_ host: String) -> Bool {
        guard let at = all()[site(host)]?["found"] as? Double else { return false }
        return Date().timeIntervalSince1970 - at < 30 * 86400
    }

    /// The name and address from an OpenSearch description: its text/html Url, with {searchTerms}
    /// as %s and the other parameters filled or dropped. Nil unless the address is on `host`'s site.
    public static func parse(_ xml: Data, host: String) -> (name: String, template: String)? {
        final class P: NSObject, XMLParserDelegate {
            var name = "", template: String?, inName = false
            func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
                let tag = e.split(separator: ":").last.map(String.init) ?? e
                if tag == "ShortName" { inName = true }
                if tag == "Url", template == nil, (a["type"] ?? "text/html") == "text/html", (a["method"] ?? "get").lowercased() == "get", let t = a["template"] { template = t }
            }
            func parser(_ p: XMLParser, foundCharacters s: String) { if inName { name += s } }
            func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) { if e.hasSuffix("ShortName") { inName = false } }
        }
        let p = P(), parser = XMLParser(data: xml)
        parser.delegate = p
        guard parser.parse() || p.template != nil, var t = p.template, t.contains("{searchTerms}") else { return nil }
        t = t.replacingOccurrences(of: "{searchTerms}", with: "%s")
        for (k, v) in ["{inputEncoding}": "UTF-8", "{outputEncoding}": "UTF-8", "{language}": "*", "{count}": "20", "{startIndex}": "1", "{startPage}": "1"] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        t = t.replacingOccurrences(of: #"\{[A-Za-z:]+\?\}"#, with: "", options: .regularExpression)
        guard !t.contains("{"), let u = URL(string: t.replacingOccurrences(of: "%s", with: "x")), let th = u.host(), ["http", "https"].contains(u.scheme ?? "") else { return nil }
        let a = site(th), b = site(host)
        guard a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a) else { return nil }
        let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? b : name, t)
    }
}

extension Settings {
    /// "site.com words" where site.com has a search box of its own: that search and the words.
    public static func siteSearch(_ text: String) -> (Keyword, String)? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = s.firstIndex(of: " ") else { return nil }
        let first = String(s[..<space]), words = s[space...].trimmingCharacters(in: .whitespaces)
        guard first.contains("."), !words.isEmpty, let k = SiteSearches.find(first) else { return nil }
        return (k, words)
    }
}
