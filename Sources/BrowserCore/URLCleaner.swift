import Foundation

// Cleaning addresses before a page loads: tracking parameters out (`$removeparam` rules) and
// redirect wrappers skipped (`$urlskip` rules: google.com/url?q=…, l.facebook.com/l.php?u=…).
// WebKit's content rules cannot rewrite an address, so these rules are read here from the lists
// that carry them: AdGuard URL Tracking, uBlock privacy, the user's rules.txt, and a few built in.
// The app asks before each navigation (Tab.decidePolicyFor); `toque clean URL` shows the result.
//
// The syntax handled is what those lists use: a pattern (`||host^`, `||google.*/url?`, `/regex/`,
// or none for every address), then options: removeparam[=name | =/regex/ | =~name], urlskip=STEPS,
// domain=, to=, doc/document, subdocument, 1p/3p and ~third-party, match-case, important, and @@
// exceptions. Rules limited to other request types (script, image, xhr…) are left out: only
// navigations pass through here.

/// Unchanged after init, so it can be built off the main thread.
public final class URLCleaner: @unchecked Sendable {
    struct Rule {
        enum Value { case all, name(String), regex(NSRegularExpression), except(String), exceptRegex(NSRegularExpression) }
        var pattern: NSRegularExpression?
        var host: String?             // the `||host` of the pattern, for the index
        var value: Value = .all
        var skip: [String]?           // urlskip steps
        var exception = false
        var important = false
        var domains: [String] = [], notDomains: [String] = []
        var to: [String] = [], notTo: [String] = []
        var party: Bool?              // true: first party only, false: third party only
        var subframes = false
    }

    private var byHost: [String: [Rule]] = [:]
    private var others: [Rule] = []
    public private(set) var counts: [String: Int] = ["removeparam": 0, "urlskip": 0, "exceptions": 0]

    /// Rules for the common wrappers and parameters, in case a list is missing.
    public static let builtIn = """
        ||google.*/url?$doc,urlskip=?q
        ||google.*/url?$doc,urlskip=?url
        ||l.facebook.com/l.php?$doc,urlskip=?u
        ||lm.facebook.com/l.php?$doc,urlskip=?u
        ||l.messenger.com/l.php?$doc,urlskip=?u
        ||l.instagram.com/?$doc,urlskip=?u
        ||youtube.com/redirect?$doc,urlskip=?q
        ||out.reddit.com/$doc,urlskip=?url
        ||safelinks.protection.outlook.com/?$doc,urlskip=?url
        ||linkedin.com/redir/redirect?$doc,urlskip=?url
        ||slack-redir.net/link?$doc,urlskip=?url
        ||steamcommunity.com/linkfilter/?$doc,urlskip=?u
        ||away.vk.com/away.php?$doc,urlskip=?to
        $removeparam=/^utm_/
        $removeparam=fbclid
        $removeparam=gclid
        $removeparam=dclid
        $removeparam=gbraid
        $removeparam=wbraid
        $removeparam=msclkid
        $removeparam=mc_cid
        $removeparam=mc_eid
        $removeparam=igshid
        $removeparam=yclid
        $removeparam=_hsenc
        $removeparam=_hsmi
        $removeparam=mkt_tok
        $removeparam=twclid
        $removeparam=ttclid
        """

    public init(texts: [String]) {
        for text in texts {
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("#"), !line.hasPrefix("["),
                      line.contains("removeparam") || line.contains("urlskip"),
                      let rule = URLCleaner.parse(line) else { continue }
                counts[rule.exception ? "exceptions" : rule.skip != nil ? "urlskip" : "removeparam", default: 0] += 1
                if let h = rule.host { byHost[h, default: []].append(rule) } else { others.append(rule) }
            }
        }
    }

    // MARK: Parsing

    static func parse(_ line: String) -> Rule? {
        var r = Rule()
        var text = Substring(line)
        if text.hasPrefix("@@") { r.exception = true; text = text.dropFirst(2) }
        // Options follow the last `$` that is not inside a /regex/ pattern.
        guard let patternEnd = optionsStart(text) else { return nil }
        let pattern = String(text[..<patternEnd])
        var matchCase = false
        var hasParam = false
        for opt in splitOptions(String(text[text.index(after: patternEnd)...])) {
            let (name, value) = opt.split(separator: "=", maxSplits: 1).map(String.init).paired
            switch name {
            case "removeparam":
                hasParam = true
                guard let v = value, !v.isEmpty else { r.value = .all; continue }
                if v.hasPrefix("~") {
                    let rest = String(v.dropFirst())
                    if let re = regex(rest) { r.value = .exceptRegex(re) } else { r.value = .except(rest) }
                } else if let re = regex(v) { r.value = .regex(re) } else { r.value = .name(v) }
            case "urlskip":
                guard let v = value else { return nil }
                let steps = v.split(separator: " ").map(String.init)
                if steps.contains("-blocked") { return nil }   // only for addresses a list blocks: not known here
                r.skip = steps
            case "domain", "from":
                for d in (value ?? "").split(separator: "|").map(String.init) {
                    if d.hasPrefix("~") { r.notDomains.append(String(d.dropFirst())) } else { r.domains.append(d) }
                }
            case "to":
                for d in (value ?? "").split(separator: "|").map(String.init) {
                    if d.hasPrefix("~") { r.notTo.append(String(d.dropFirst())) } else { r.to.append(d) }
                }
            case "1p", "first-party", "~third-party", "~3p": r.party = true
            case "3p", "third-party", "~first-party", "~1p": r.party = false
            case "match-case": matchCase = true
            case "important": r.important = true
            case "doc", "document", "all": break
            case "subdocument", "frame": r.subframes = true
            case "script", "image", "stylesheet", "xmlhttprequest", "xhr", "media", "font", "object", "ping", "other", "websocket":
                return nil   // other request types: not navigations
            case "badfilter", "redirect", "redirect-rule", "replace", "csp", "permissions", "header", "method": return nil
            default: break
            }
        }
        guard hasParam || r.skip != nil else { return nil }
        if pattern.isEmpty || pattern == "*" || pattern == "|" { return r }
        if pattern.hasPrefix("||") {
            let h = pattern.dropFirst(2).prefix { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "*" }
            if !h.isEmpty, !h.contains("*") { r.host = String(h).lowercased() }
        }
        guard let re = patternRegex(pattern, matchCase: matchCase) else { return nil }
        r.pattern = re
        return r
    }

    /// Where the options start: the `$` after the pattern (a /regex/ pattern may hold `$` itself).
    static func optionsStart(_ text: Substring) -> String.Index? {
        if text.hasPrefix("/") {
            var i = text.index(after: text.startIndex), prev: Character = "/"
            while i < text.endIndex {
                let c = text[i]
                let next = text.index(after: i)
                if c == "/", prev != "\\", next < text.endIndex, text[next] == "$",
                   text.index(after: next) < text.endIndex, text[text.index(after: next)].isLetter || text[text.index(after: next)] == "~" {
                    return next
                }
                prev = c
                i = next
            }
        }
        return text.firstIndex(of: "$")
    }

    /// Options are comma-separated, but a /regex/ value (after `=`, `=~` or a space) may hold commas.
    static func splitOptions(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inRegex = false
        var prev: Character = " "
        for c in s {
            if c == "/" {
                if inRegex { if prev != "\\" { inRegex = false } }
                else if cur.hasSuffix("=") || cur.hasSuffix("=~") || cur.hasSuffix(" ") { inRegex = true }
            }
            if c == "," && !inRegex { out.append(cur); cur = ""; prev = c; continue }
            cur.append(c)
            prev = c
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// `/body/flags` as a regex, else nil.
    static func regex(_ s: String) -> NSRegularExpression? {
        guard s.count > 2, s.hasPrefix("/"), let end = s.lastIndex(of: "/"), end > s.startIndex else { return nil }
        let body = String(s[s.index(after: s.startIndex)..<end])
        let flags = s[s.index(after: end)...]
        return try? NSRegularExpression(pattern: body, options: flags.contains("i") ? [.caseInsensitive] : [])
    }

    /// An adblock address pattern as a regex.
    static func patternRegex(_ p: String, matchCase: Bool) -> NSRegularExpression? {
        let opts: NSRegularExpression.Options = matchCase ? [] : [.caseInsensitive]
        if p.count > 2, p.hasPrefix("/"), p.hasSuffix("/") {
            return try? NSRegularExpression(pattern: String(p.dropFirst().dropLast()), options: opts)
        }
        var s = Substring(p), out = ""
        if s.hasPrefix("||") { out = #"^[a-z][a-z0-9+.-]*://(?:[^/?#]*\.)?"#; s = s.dropFirst(2) }
        else if s.hasPrefix("|") { out = "^"; s = s.dropFirst() }
        var tail = ""
        if s.hasSuffix("|") { tail = "$"; s = s.dropLast() }
        for c in s {
            switch c {
            case "*": out += ".*"
            case "^": out += #"(?:[^\w.%-]|$)"#
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return try? NSRegularExpression(pattern: out + tail, options: opts)
    }

    // MARK: Cleaning

    public struct Result {
        public let url: URL
        public let removed: [String]
        public let skipped: [String]   // the wrapper addresses left out
    }

    /// The address to load instead of URL, or nil when nothing changes. FROM is the page the
    /// navigation starts on (nil when typed); SUBFRAME for a frame inside a page.
    public func clean(_ url: URL, from: URL? = nil, subframe: Bool = false, params: Bool = true, skip: Bool = true) -> Result? {
        var current = url
        var skipped: [String] = []
        // Wrappers first (at most a few deep), then parameters.
        if skip && !subframe {
            for _ in 0..<3 {
                guard let next = unwrap(current, from: from) else { break }
                skipped.append(current.absoluteString)
                current = next
            }
        }
        var removed: [String] = []
        if params {
            let (stripped, gone) = removeParams(current, from: skipped.isEmpty ? from : nil, subframe: subframe)
            if let stripped { current = stripped; removed = gone }
        }
        return current == url ? nil : Result(url: current, removed: removed, skipped: skipped)
    }

    private func candidates(_ url: URL) -> [Rule] {
        var out = others
        var host = url.host()?.lowercased() ?? ""
        while !host.isEmpty {
            if let rs = byHost[host] { out += rs }
            guard let dot = host.firstIndex(of: ".") else { break }
            host = String(host[host.index(after: dot)...])
        }
        return out
    }

    private func applies(_ r: Rule, _ url: URL, _ s: String, from: URL?, subframe: Bool) -> Bool {
        if subframe && !r.subframes { return false }
        let target = url.host()?.lowercased() ?? ""
        let context = from?.host()?.lowercased() ?? target
        if let p = r.pattern, p.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil { return false }
        if !r.domains.isEmpty, !r.domains.contains(where: { URLCleaner.within(context, $0) || URLCleaner.within(target, $0) }) { return false }
        if r.notDomains.contains(where: { URLCleaner.within(context, $0) }) { return false }
        if !r.to.isEmpty, !r.to.contains(where: { URLCleaner.within(target, $0) }) { return false }
        if r.notTo.contains(where: { URLCleaner.within(target, $0) }) { return false }
        if let first = r.party {
            let same = URLCleaner.site(context) == URLCleaner.site(target)
            if first != same { return false }
        }
        return true
    }

    /// HOST is DOMAIN or under it; `example.*` matches any ending.
    static func within(_ host: String, _ domain: String) -> Bool {
        let d = domain.lowercased()
        if d.hasSuffix(".*") {
            let base = String(d.dropLast(2))
            return host.range(of: #"(^|\.)"# + NSRegularExpression.escapedPattern(for: base) + #"\.[a-z.]+$"#, options: .regularExpression) != nil
        }
        if !d.contains(".") { return host == d || host.hasSuffix("." + d) }   // a bare TLD (to=com)
        return host == d || host.hasSuffix("." + d)
    }

    /// The last two labels (three for short ones like co.uk): close enough for first party.
    static func site(_ host: String) -> String {
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return host }
        let n = parts[parts.count - 2].count <= 3 && parts.last!.count == 2 ? 3 : 2
        return parts.suffix(n).joined(separator: ".")
    }

    private func unwrap(_ url: URL, from: URL?) -> URL? {
        let s = url.absoluteString
        let rules = candidates(url).filter { $0.skip != nil && applies($0, url, s, from: from, subframe: false) }
        guard !candidates(url).contains(where: { $0.exception && $0.skip != nil && applies($0, url, s, from: from, subframe: false) }) else { return nil }
        for r in rules {
            if let out = URLCleaner.run(r.skip!, on: s), let u = URL(string: out), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host() != nil {
                return u
            }
        }
        return nil
    }

    /// uBlock's urlskip steps: `?name` a parameter's value, `/regex/` its first group, `-base64`,
    /// `-safebase64`, `-uricomponent` decode, `+https` adds the scheme.
    static func run(_ steps: [String], on start: String) -> String? {
        var s = start
        for step in steps {
            if step.hasPrefix("?") {
                let name = String(step.dropFirst())
                guard let v = URLComponents(string: s)?.queryItems?.first(where: { $0.name == name })?.value, !v.isEmpty else { return nil }
                s = v
            } else if step.hasPrefix("/"), let re = regex(step) {
                guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
                      let r = Range(m.range(at: 1), in: s) else { return nil }
                s = String(s[r])
            } else if step == "-base64" || step == "-safebase64" {
                var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while b.count % 4 != 0 { b += "=" }
                guard let d = Data(base64Encoded: b), let t = String(data: d, encoding: .utf8) else { return nil }
                s = t
            } else if step == "-uricomponent" {
                guard let t = s.removingPercentEncoding else { return nil }
                s = t
            } else if step == "+https" {
                if !s.lowercased().hasPrefix("http") { s = "https://" + s }
            } else if step.isEmpty {
                continue
            } else {
                return nil   // a step this does not know
            }
        }
        return s
    }

    private func removeParams(_ url: URL, from: URL?, subframe: Bool) -> (URL?, [String]) {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = c.percentEncodedQueryItems, !items.isEmpty else { return (nil, []) }
        let s = url.absoluteString
        let all = candidates(url).filter { $0.skip == nil && applies($0, url, s, from: from, subframe: subframe) }
        let rules = all.filter { !$0.exception }, exceptions = all.filter(\.exception)
        guard !rules.isEmpty else { return (nil, []) }
        func hits(_ r: Rule, _ item: URLQueryItem) -> Bool {
            let pair = item.name + "=" + (item.value ?? "")
            let match = { (re: NSRegularExpression) in re.firstMatch(in: pair, range: NSRange(pair.startIndex..., in: pair)) != nil }
            switch r.value {
            case .all: return true
            case .name(let n): return item.name == n
            case .regex(let re): return match(re)
            case .except(let n): return item.name != n
            case .exceptRegex(let re): return !match(re)
            }
        }
        var kept: [URLQueryItem] = [], removed: [String] = []
        for item in items {
            let rule = rules.first { hits($0, item) && ($0.important || !exceptions.contains(where: { e in hits(e, item) })) }
            if rule != nil { removed.append(item.name) } else { kept.append(item) }
        }
        guard !removed.isEmpty else { return (nil, []) }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return (c.url, removed)
    }
}

private extension Array where Element == String {
    var paired: (String, String?) { (self.first ?? "", count > 1 ? self[1] : nil) }
}
