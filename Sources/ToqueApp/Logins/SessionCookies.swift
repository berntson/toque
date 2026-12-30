import AppKit
import BrowserCore
import WebKit

// Sign-ins that last only for the session. Session cookies (no expiry) live only in WebKit's
// memory, so a quit loses them, and with them sign-ins such as a university's single sign-on and library
// proxy, whose cookies are all session cookies. Toque keeps them as a browser that never quit
// would: a sealed file (CookieSeal.swift), rewritten a moment after the jar changes and when the app
// quits, and set at start before any tab loads (`session.keepSignIns`; a relaunch carries them
// even when that is off). Whether a sign-in still works is the site's call: a server that has
// timed the session out ignores the cookie. `KeepAlive` keeps such sessions from going idle.
//
// Keeping session cookies forever has one cost: state a site sets for a single sign-in in
// progress (Shibboleth's `_opensaml_req_…` and `_shibstate_…`, one per attempt) would never go,
// as it does when an ordinary browser quits. One library proxy collected about sixty, until
// its sign-in page answered every request with 400 and showed blank (hopper#1520). So such
// cookies are never kept across a quit, and while the app runs any older than an hour are deleted.
//
// The same cost comes in a second form: a cookie a site only ever adds to. A Microsoft ADFS
// server appends an entry to `SamlSession` at every sign-in and splits it into
// `SamlSession1`, `SamlSession2`, … as it grows. A quit would have reset it. Kept for weeks it
// reached seven chunks (13 KB), the cookies bound for that host passed the 16 KB that IIS accepts
// in a request, and every Microsoft sign-in ended at "400 Bad Request: header field too long"
// (22 November 2026). So the cookies bound for one host are held to a budget: see `trim`.

@MainActor
enum SessionCookies {
    static var file: URL { Paths.home.appendingPathComponent("session-cookies.sealed") }
    /// The same unsealed: written by builds before the seal, and where there is no key for one.
    private static var plainFile: URL { Paths.home.appendingPathComponent("session-cookies.json") }
    /// Written by builds before session cookies were kept across every quit (relaunch only).
    private static var oldFile: URL { Paths.home.appendingPathComponent("relaunch-cookies.json") }

    /// Set by `relaunch`: the next run gets the cookies whatever the setting says.
    static var carry = false
    private static var keep: Bool { carry || Settings.bool("session.keepSignIns") }

    /// The session cookies of the user's jar and each profile's, as last read.
    private static var snapshot: [[String: Any]] = []
    /// Set once the jars have been read: a quit before then leaves the last run's file alone.
    private static var ready = false
    private static var written = Data()

    /// Cookie names that hold one sign-in in progress: worthless once it is done or abandoned.
    static let signInStatePrefixes = ["_opensaml_req_", "_shibstate_"]
    static func isSignInState(name: String) -> Bool { signInStatePrefixes.contains { name.hasPrefix($0) } }
    /// How long a sign-in in progress may keep its state cookie.
    static let signInStateLifetime: TimeInterval = 3600
    /// When this run first saw each sign-in state cookie (session cookies carry no date of their own).
    private static var firstSeen: [String: Date] = [:]

    // MARK: The header budget

    /// Above this many bytes of cookies for one host, a numbered family of session cookies
    /// (`Name`, `Name1`, `Name2`, …) larger than `familyBudget` is taken to be one that only grows.
    static let hostBudget = 12_000
    static let familyBudget = 8_000
    /// Above this the next request is about to be refused (IIS and ADFS allow 16 KB for the whole
    /// request), so session cookies go, largest family first, until the host is back under `hostBudget`.
    static let hostLimit = 15_000

    /// A cookie's share of a Cookie header: `name=value; `.
    static func bytes(_ c: HTTPCookie) -> Int { c.name.utf8.count + c.value.utf8.count + 3 }
    /// A cookie's family: its name without trailing digits (`SamlSession3` → `SamlSession`).
    static func family(_ name: String) -> String {
        let stem = String(name.reversed().drop { $0.isASCII && $0.isNumber }.reversed())
        return stem.isEmpty ? name : stem
    }
    private static func host(_ c: HTTPCookie) -> String { c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain }
    /// The cookie domains a request to `h` carries (paths ignored: an upper bound): the host itself,
    /// and `.host` and each parent with its dot.
    private static func domains(for h: String) -> [String] {
        var out = [h, "." + h], rest = Substring(h)
        while let dot = rest.firstIndex(of: ".") {
            rest = rest[rest.index(after: dot)...]
            out.append("." + rest)
        }
        return out
    }

    /// The session cookies to delete so that no host's cookies outgrow what a server accepts.
    /// Only a host's own session cookies are chosen (never a parent domain's, never a cookie with
    /// an expiry date), and only families, so a sign-in cookie that is one small cookie stays.
    static func overBudget(_ all: [HTTPCookie]) -> [HTTPCookie] {
        // One pass over the jar, then a few lookups a host: this runs on the main thread after every
        // change to the jar, and asking every cookie about every host held up a full jar for good.
        var size: [String: Int] = [:], session: [String: [HTTPCookie]] = [:]
        for c in all {
            size[c.domain, default: 0] += bytes(c)
            if c.isSessionOnly { session[host(c), default: []].append(c) }
        }
        var drop: [HTTPCookie] = []
        for (h, own) in session {
            var total = domains(for: h).reduce(0) { $0 + (size[$1] ?? 0) }
            guard total > hostBudget else { continue }
            let families = Dictionary(grouping: own) { family($0.name) }
                .map { (cookies: $0.value, size: $0.value.reduce(0) { $0 + bytes($1) }) }
                .sorted { $0.size > $1.size }
            for f in families {
                let grows = f.cookies.count > 1 && f.size > familyBudget
                guard grows || total > hostLimit else { continue }
                drop += f.cookies
                total -= f.size
                if total <= hostBudget { break }
            }
        }
        return drop
    }

    /// Deletes what `overBudget` names from a jar; returns how many went.
    @discardableResult
    static func trim(_ store: WKWebsiteDataStore) async -> Int {
        let drop = overBudget(await store.httpCookieStore.ownCookies())
        for c in drop { await store.httpCookieStore.deleteCookie(c) }
        if !drop.isEmpty {
            let what = Dictionary(grouping: drop) { "\(host($0)) \(family($0.name))" }.map { "\($0.key) ×\($0.value.count)" }.sorted().joined(separator: ", ")
            NSLog("Toque: session cookies over the header budget deleted: %@", what)
        }
        return drop.count
    }

    /// Deletes sign-in state cookies older than `signInStateLifetime` from the jar, and returns
    /// the session cookies left to keep (sign-in state never among them).
    private static func prune(_ name: String, _ store: WKWebsiteDataStore, seen: inout Set<String>) async -> [HTTPCookie] {
        let now = Date()
        var keep: [HTTPCookie] = []
        await trim(store)
        for c in await store.httpCookieStore.allCookies() where c.isSessionOnly {
            guard isSignInState(name: c.name) else { keep.append(c); continue }
            let id = "\(name)|\(c.domain)|\(c.path)|\(c.name)"
            let first = firstSeen[id] ?? now
            if now.timeIntervalSince(first) > signInStateLifetime {
                await store.httpCookieStore.deleteCookie(c)
                firstSeen[id] = nil
            } else {
                firstSeen[id] = first
                seen.insert(id)
            }
        }
        return keep
    }

    /// Reads the jars again and writes them for the next run: the user's, and every profile's made
    /// this run, not only those with a tab open, or a run without one (`--keepalive-once`, a quit
    /// before a profile tab opens) would drop its sign-ins from the file (docket#2052).
    static func save() async {
        var stores: [String: WKWebsiteDataStore] = Stores.loaded
        stores[""] = Stores.main
        for t in Browser.shared.tabs.values where !t.isPrivate {
            let s = t.webView.configuration.websiteDataStore
            if let p = Stores.profileName(s) { stores[p] = s }
        }
        var out: [[String: Any]] = []
        var seen = Set<String>()
        await FramedSignIns.sync(Array(stores.values))
        for (name, s) in stores {
            let session = await prune(name, s, seen: &seen)
            if !session.isEmpty { out.append(["profile": name, "cookies": session.map { Drive.cookieJSON($0, values: true) }]) }
        }
        firstSeen = firstSeen.filter { seen.contains($0.key) }
        snapshot = out
        ready = true
        write()
    }

    /// Writes the last snapshot without waiting: quitting runs inside a main-queue block, where
    /// nothing asynchronous on the main actor can finish.
    static func write() {
        if keep, !ready { return }
        guard keep, !snapshot.isEmpty, let d = try? JSONSerialization.data(withJSONObject: snapshot, options: .sortedKeys) else {
            for f in [file, plainFile] { try? FileManager.default.removeItem(at: f) }
            written = Data()
            return
        }
        let sealed = CookieSeal.seal(d), to = sealed == nil ? plainFile : file
        guard d != written || !FileManager.default.fileExists(atPath: to.path) else { return }
        // Made 0600 before the cookies go in, then moved over the old file in one step.
        let tmp = to.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: tmp.path, contents: sealed ?? d, attributes: [.posixPermissions: 0o600])
        guard rename(tmp.path, to.path) == 0 else { return }
        written = d
        // The plain file goes only once the sealed one on disk is known to open.
        if sealed != nil, FileManager.default.fileExists(atPath: plainFile.path), (try? Data(contentsOf: file)).flatMap(CookieSeal.open) == d {
            try? FileManager.default.removeItem(at: plainFile)
        }
    }

    /// Puts the last run's session cookies back; call before any tab loads.
    static func restore() async {
        // A plain file beside a sealed one is the newer: a run that had no key wrote it.
        for f in [oldFile, file, plainFile] {
            guard let raw = try? Data(contentsOf: f), let d = f == file ? CookieSeal.open(raw) : raw, let o = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { continue }
            for jar in o {
                let name = jar["profile"] as? String ?? ""
                guard let store = name.isEmpty ? Stores.main : try? Stores.profile(name) else { continue }
                for c in jar["cookies"] as? [[String: Any]] ?? [] where !isSignInState(name: c["name"] as? String ?? "") {
                    if let cookie = Drive.cookie(c) { await store.httpCookieStore.setCookie(cookie) }
                }
            }
        }
        // A file written by a build without the header budget may hold a jar that is already over it.
        await trim(Stores.main)
        for s in Stores.loaded.values { await trim(s) }
        try? FileManager.default.removeItem(at: oldFile)
        if !Settings.bool("session.keepSignIns") { for f in [file, plainFile] { try? FileManager.default.removeItem(at: f) } }
    }

    // MARK: Watching the jar

    private static let watcher = Watcher()
    private static var pending = false

    /// Saves a moment after the user's jar or a profile's changes: the snapshot quitting writes, and
    /// the file, so a crash or a forced quit keeps sign-ins too. `Stores.profile` adds each profile.
    static func watch(_ store: WKWebsiteDataStore? = nil) { (store ?? Stores.main).httpCookieStore.add(watcher) }

    static func changed() {
        guard !pending else { return }
        pending = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            pending = false
            await save()
        }
    }

    private final class Watcher: NSObject, WKHTTPCookieStoreObserver {
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in SessionCookies.changed() }
        }
    }
}
