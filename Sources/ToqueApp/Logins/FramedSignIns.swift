import BrowserCore
import WebKit

// A sign-in service in a frame (`privacy.framedSignIns`, hopper#1988). Web apps such as Microsoft's
// renew their sign-in in a hidden frame of the sign-in service. WebKit, like Safari, sends a frame
// from another site no cookies, so the renewal fails and the person must sign in again, every 24 hours
// with Microsoft. For the pairs the user lists, the service's cookies are copied into the cookie jar
// WebKit keeps for that service under that one site (a partitioned cookie). No other site's frames
// see them, and nothing else about cross-site cookies changes.

extension HTTPCookie {
    static let partitionKey = HTTPCookiePropertyKey("StoragePartition")
    /// The site this cookie is kept apart for (`https://site`), nil for an ordinary one.
    var partition: String? { properties?[HTTPCookie.partitionKey] as? String }
}

extension WKHTTPCookieStore {
    /// The cookies pages themselves get when they are the page: none kept apart for a frame.
    func ownCookies() async -> [HTTPCookie] { await allCookies().filter { $0.partition == nil } }
}

@MainActor
enum FramedSignIns {
    /// "login.example.com under app.example": the service's host, and the site framing it.
    static var pairs: [(service: String, site: String)] {
        Settings.list("privacy.framedSignIns").compactMap { line in
            let w = line.lowercased().split(separator: " ").map(String.init)
            guard w.count == 3, w[1] == "under" else { return nil }
            return (w[0], w[2])
        }
    }

    /// The partitions Toque has copied into, so that a pair taken off the list loses its copies.
    private static let file = KeptSet(Paths.home.appendingPathComponent("framed-sign-ins.json"))
    private static var filled: Set<String> {
        get { file.value }
        set { file.value = newValue }
    }

    /// Makes the copies match the service's own cookies: new and changed ones copied, gone ones deleted.
    /// One at a time: a pass begun before the list changed would otherwise put a copy back after a later
    /// one took it out, with nothing left to say it is there.
    static func sync(_ stores: [WKWebsiteDataStore]) async {
        let before = last
        let mine = Task { await before?.value; await pass(stores) }
        last = mine
        await mine.value
    }
    private static var last: Task<Void, Never>?

    private static func pass(_ stores: [WKWebsiteDataStore]) async {
        let pairs = self.pairs, before = filled
        guard !pairs.isEmpty || !before.isEmpty else { return }
        let now = Set(pairs.map { "\($0.service) \($0.site)" })
        for s in stores { await sync(s, pairs, dropping: before.subtracting(now)) }
        if before != now { filled = now }
    }

    private static func sync(_ store: WKWebsiteDataStore, _ pairs: [(service: String, site: String)], dropping: Set<String>) async {
        let jar = store.httpCookieStore, all = await jar.allCookies()
        func id(_ c: HTTPCookie) -> String { "\(c.domain)|\(c.path)|\(c.name)" }
        func sent(_ c: HTTPCookie, to host: String) -> Bool {
            c.domain.hasPrefix(".") ? host == c.domain.dropFirst() || host.hasSuffix(c.domain) : host == c.domain
        }
        for (service, site) in pairs {
            let partition = "https://" + site
            let have = Dictionary(all.filter { $0.partition == partition }.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
            // Only what a browser that allowed them would send: secure, and not kept to the service's own pages.
            let want = all.filter { $0.partition == nil && $0.isSecure && [nil, "none"].contains($0.sameSitePolicy?.rawValue.lowercased()) && sent($0, to: service) }
            for c in want {
                if let h = have[id(c)], h.value == c.value, abs((h.expiresDate ?? .distantPast).timeIntervalSince(c.expiresDate ?? .distantPast)) < 2 { continue }
                var p = c.properties ?? [:]
                p[HTTPCookie.partitionKey] = partition
                if let copy = HTTPCookie(properties: p) { await jar.setCookie(copy) }
            }
            let wanted = Set(want.map(id))
            for (k, c) in have where sent(c, to: service) && !wanted.contains(k) { await jar.deleteCookie(c) }
        }
        for old in dropping {
            let w = old.split(separator: " ").map(String.init)
            for c in all where w.count == 2 && c.partition == "https://" + w[1] && sent(c, to: w[0]) { await jar.deleteCookie(c) }
        }
    }
}
