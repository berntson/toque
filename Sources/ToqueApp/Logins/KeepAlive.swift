import AppKit
import BrowserCore
import CryptoKit
import Foundation
import WebKit

// Keeps sign-ins that time out when idle from going idle: a library proxy (EZproxy), or any
// site the user adds (`toque keepalive add`). Each address in `session.keepAlive` is asked now and
// then with the user's cookies, and the cookies the site sends back
// (a refreshed session) are kept, as a browser would. It never signs in: an address that lands on a
// sign-in page (Settings.KeepAliveEntry.alive) or a check for a person counts as signed out, and is left
// alone until its cookies change, that is until the user signs in again.
//
// - Each address has its own next-due time, about its interval (`every=`, else session.keepAliveMinutes)
//   after the last. A tick a minute asks only what is due, one address at a time with a pause between.
// - Each check picks one of the entry's pages by weight (`also=`), and waits for waking hours
//   (`hours=`) if it has them.
// - A request carries the headers Toque's own tabs send (`Headers`). `mode=page` loads the address in
//   a hidden page of Toque's own instead (`PageCheck`), scripts and all, then closes it.
//
// While the app is closed, the launchd job net.berntson.toque-keepalive (scripts/toque-keepalive)
// starts it every 15 minutes with --keepalive-once: no Dock icon, no window; it asks what is due and
// quits (`once`). What each run found, and when each address is due, is kept in keepalive.json (no
// cookie values, only a hash of the signed-out ones), so `toque keepalive` shows the job's checks too.

@MainActor
enum KeepAlive {
    struct Check {
        let at: Date; let alive: Bool; let landed: String; var by = "app"
        /// The page asked (one of the entry's pages), how, and whether a check for a person answered.
        var asked = "", page = false, botCheck = false
    }
    static var last: [String: Check] = [:]
    /// A hash of the cookies each address had when it was found signed out.
    private static var signedOut: [String: String] = [:]
    /// When each address is next due.
    private static var due: [String: Date] = [:]
    /// The interval, in minutes, each of those times was chosen for.
    private static var every: [String: Double] = [:]
    private static var file: URL { Paths.home.appendingPathComponent("keepalive.json") }
    private static var loaded = false
    private static var timer: Timer?
    private static var running = false

    /// The usual interval, in minutes, for an address without its own.
    static var minutes: Double { min(120, max(5, Settings.number("session.keepAliveMinutes"))) }

    static func start() {
        guard timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in _ = await KeepAlive.ping() }
        }
        t.tolerance = 20
        timer = t
    }

    /// A wait of about `m` minutes, in seconds: m × a lognormal factor (σ 0.25), kept within 0.6–1.6.
    static func jittered(_ m: Double) -> TimeInterval {
        let u1 = Double.random(in: Double.ulpOfOne..<1), u2 = Double.random(in: 0..<1)
        let z = (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        return m * 60 * min(1.6, max(0.6, exp(0.25 * z)))
    }

    private static func interval(_ e: Settings.KeepAliveEntry) -> Double { e.every ?? minutes }

    /// `date`, or if it falls outside the entry's waking hours, their next start plus 0–90 minutes.
    private static func awake(_ e: Settings.KeepAliveEntry, _ date: Date) -> Date {
        e.awake(date) ? date : e.nextAwake(after: date).addingTimeInterval(.random(in: 0...90 * 60))
    }

    /// When `e` is next due: its saved time, else a varied interval after its last check (or, never
    /// asked, a random moment within the next interval, at most 15 minutes).
    private static func dueDate(_ e: Settings.KeepAliveEntry, now: Date) -> Date {
        let a = e.url.absoluteString
        // A time chosen for another interval is chosen again, except after a check's long wait.
        if let d = due[a], every[a] == nil || every[a] == interval(e) || last[a]?.botCheck == true { return d }
        let d = last[a].map { $0.at.addingTimeInterval(jittered(interval(e))) }
            ?? now.addingTimeInterval(.random(in: 0...min(interval(e), 15) * 60))
        due[a] = awake(e, d)
        every[a] = interval(e)
        return due[a]!
    }

    /// Asks every address that is due (only those with cookies, not known to be signed out), one at a
    /// time with a pause between. `all` asks every address now, waking hours or not.
    static func ping(all: Bool = false, by: String = "app") async -> [String: Check] {
        load()
        if by == "app" { start() }
        while running {   // a tick already asking: `--now` waits for it rather than asking twice
            guard all else { return [:] }
            try? await Task.sleep(for: .seconds(1))
        }
        running = true
        defer { running = false }
        let now = Date()
        let known = due
        let entries = Settings.keepAlive.filter { all || dueDate($0, now: now) <= now }.shuffled()
        guard !entries.isEmpty else {
            if due != known { persist() }   // a time just chosen stands for the next run too
            return [:]
        }
        var done: [String: Check] = [:]
        for entry in entries {
            let address = entry.url.absoluteString
            guard let host = entry.url.host() else { continue }
            if !all, !entry.awake(Date()) { due[address] = awake(entry, Date()); every[address] = interval(entry); continue }
            let jar = await Stores.main.httpCookieStore.ownCookies()
            let mine = jar.filter { host == $0.domain.trimmingCharacters(in: ["."]) || host.hasSuffix("." + $0.domain.trimmingCharacters(in: ["."])) }
            let raw = mine.map { "\($0.name)=\($0.value)" }.sorted().joined(separator: ";")
            let key = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            guard !mine.isEmpty, all || signedOut[address] != key else {
                due[address] = awake(entry, Date().addingTimeInterval(jittered(interval(entry))))
                every[address] = interval(entry)
                continue
            }
            if !done.isEmpty { try? await Task.sleep(for: .seconds(all ? .random(in: 1...4) : .random(in: 8...45))) }
            var c = await check(entry, cookies: jar)
            c.by = by
            if c.alive { signedOut[address] = nil } else { signedOut[address] = key }
            last[address] = c
            done[address] = c
            // A check for a person: leave the site alone for half a day at least.
            let wait = jittered(interval(entry)) + (c.botCheck ? 12 * 3600 : 0)
            due[address] = awake(entry, Date().addingTimeInterval(wait))
            every[address] = interval(entry)
        }
        persist()
        return done
    }

    /// The run launchd starts while the app is closed (--keepalive-once): ask what is due, keep the
    /// session cookies, quit. It stays if the user opened the app or `toque` opened a tab meanwhile.
    static func once() async {
        if Settings.bool("session.keepAliveClosed") {
            try? await Task.sleep(for: .seconds(.random(in: 2...40)))   // the job starts on a beat
            _ = await ping(by: "job")
        }
        await SessionCookies.save()
        let b = Browser.shared
        if b.background, !b.tabs.values.contains(where: { $0 !== b.spare }) { NSApp.terminate(nil) }
    }

    private static func load() {
        guard !loaded else { return }
        loaded = true
        guard let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        signedOut = o["signedOut"] as? [String: String] ?? [:]
        let iso = ISO8601DateFormatter()
        for (a, v) in o["last"] as? [String: [String: Any]] ?? [:] {
            guard let at = (v["at"] as? String).flatMap(iso.date) else { continue }
            last[a] = Check(at: at, alive: v["alive"] as? Bool ?? false, landed: v["landed"] as? String ?? "",
                            by: v["by"] as? String ?? "app", asked: v["asked"] as? String ?? a,
                            page: v["page"] as? Bool ?? false, botCheck: v["botCheck"] as? Bool ?? false)
        }
        for (a, v) in o["due"] as? [String: String] ?? [:] { due[a] = iso.date(from: v) }
        every = o["every"] as? [String: Double] ?? [:]
    }

    private static func persist() {
        let iso = ISO8601DateFormatter()
        let rows = last.mapValues { ["at": iso.string(from: $0.at), "alive": $0.alive, "landed": $0.landed, "by": $0.by,
                                     "asked": $0.asked, "page": $0.page, "botCheck": $0.botCheck] as [String: Any] }
        let listed = Set(Settings.keepAlive.map(\.url.absoluteString))
        let dues = due.filter { listed.contains($0.key) }.mapValues { iso.string(from: $0) }
        guard let d = try? JSONSerialization.data(withJSONObject: ["last": rows, "signedOut": signedOut, "due": dues, "every": every.filter { listed.contains($0.key) }]) else { return }
        try? d.write(to: file, options: .atomic)
    }

    /// One check of one of the entry's pages, picked by weight: as a page (`mode=page`), or one request,
    /// redirects followed, with the jar's cookies and Safari's headers. If still signed in, the
    /// cookies the site set or changed on the way go back into the jar (a page sets them itself).
    private static func check(_ entry: Settings.KeepAliveEntry, cookies: [HTTPCookie]) async -> Check {
        let asked = entry.pick()
        if entry.page { return await PageCheck.run(entry, asked: asked) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpCookieAcceptPolicy = .always
        let storage = config.httpCookieStorage
        for c in cookies { storage?.setCookie(c) }
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let request = await Headers.request(for: asked)
        guard let (_, resp) = try? await session.data(for: request, delegate: Headers.redirects), let http = resp as? HTTPURLResponse,
              let landed = http.url else {
            return Check(at: Date(), alive: false, landed: "no answer", asked: asked.absoluteString)
        }
        let alive = entry.alive(landed: landed, status: http.statusCode, asked: asked)
        if alive {
            let before = Dictionary(cookies.map { ("\($0.domain)|\($0.path)|\($0.name)", $0) }, uniquingKeysWith: { a, _ in a })
            for c in storage?.cookies ?? [] {
                let old = before["\(c.domain)|\(c.path)|\(c.name)"]
                if old?.value != c.value || old?.expiresDate != c.expiresDate { await Stores.main.httpCookieStore.setCookie(c) }
            }
        }
        return Check(at: Date(), alive: alive, landed: landed.absoluteString, asked: asked.absoluteString)
    }

    /// `toque keepalive [--now]`.
    static func reply(now: Bool) async -> Reply {
        load()
        if now { _ = await ping(all: true) }
        let entries = Settings.keepAlive
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        func when(_ d: Date) -> String {
            let s = d.timeIntervalSinceNow
            if Calendar.current.isDateInToday(d) || (0..<18 * 3600).contains(s) { return f.string(from: d) }
            return s < 0 ? "\(max(1, Int(-s / 86400)))d ago" : "in \(max(1, Int(s / 86400)))d"
        }
        let iso = ISO8601DateFormatter()
        var rows: [[String: Any]] = []
        let job = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/net.berntson.toque-keepalive.plist")
        let closed = !Settings.bool("session.keepAliveClosed") ? "not while closed (session.keepAliveClosed is off)."
            : FileManager.default.fileExists(atPath: job.path) ? "while closed, what is due every 15 (net.berntson.toque-keepalive)."
            : "not while closed: the job is not installed (scripts/install-keepalive.sh)."
        var lines = ["About every \(Int(minutes)) minutes per address unless it says otherwise, varied, while open; \(closed)"]
        for e in entries {
            let a = e.url.absoluteString
            var d: [String: Any] = ["address": a, "page": e.page, "pages": e.pages.map(\.absoluteString)]
            if let every = e.every { d["every"] = every }
            if let h = e.hours { d["hours"] = "\(h.from)-\(h.to)" }
            var how: [String] = []
            if let every = e.every { how.append(every >= 60 ? "every \(String(format: every.truncatingRemainder(dividingBy: 60) == 0 ? "%.0f" : "%.1f", every / 60))h" : "every \(Int(every))m") }
            if let h = e.hours { how.append("\(h.from)–\(h.to)h") }
            if e.page { how.append("page") }
            if !e.also.isEmpty { how.append("\(e.pages.count) pages") }
            let tag = how.isEmpty ? "" : "  [\(how.joined(separator: ", "))]"
            let next = due[a].map { "  next \(when($0))" } ?? ""
            if let n = due[a] { d["due"] = iso.string(from: n) }
            if let c = last[a] {
                d["checked"] = iso.string(from: c.at)
                d["alive"] = c.alive
                d["landed"] = c.landed
                d["asked"] = c.asked
                d["by"] = c.by
                d["botCheck"] = c.botCheck
                var line = "\(c.alive ? "signed in " : "signed out")  \(when(c.at))  \(a)\(tag)\(next)\(c.by == "job" ? "  (app closed)" : "")"
                if c.asked != a, !c.asked.isEmpty { line += "\n            asked \(c.asked)" }
                if !c.alive { line += "\n            \(c.botCheck ? "it wants you in person at" : "landed on") \(c.landed)" }
                lines.append(line)
            } else {
                lines.append("not asked   --:--  \(a)\(tag)\(next) (no cookies for it yet)")
            }
            rows.append(d)
        }
        if entries.isEmpty { lines = ["No addresses in session.keepAlive."] }
        return Reply(["minutes": minutes, "closedJob": FileManager.default.fileExists(atPath: job.path), "addresses": rows], lines.joined(separator: "\n"))
    }
}

/// What Toque's own web views send, so a site answers as it would a tab: the
/// User-Agent and Accept-Language (read from a web view), and the Accept, Accept-Encoding,
/// Priority, Sec-Fetch-* and Sec-GPC headers WebKit adds, for a document load or, for an API
/// address, a page's fetch.
@MainActor
enum Headers {
    private static var identity: (agent: String, language: String)?

    /// The web view's User-Agent and Accept-Language ("en-US,en;q=0.9", as WebKit builds it).
    static func ask() async -> (agent: String, language: String) {
        if let identity { return identity }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.applicationNameForUserAgent = safariUserAgentSuffix
        let w = WKWebView(frame: .zero, configuration: c)
        let got = try? await w.evaluateJavaScript("[navigator.userAgent, navigator.language]") as? [String]
        let agent = got?.first ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) \(safariUserAgentSuffix)"
        let lang = got?.last ?? Locale.preferredLanguages.first ?? "en-US"
        let base = String(lang.prefix { $0 != "-" })
        let id = (agent, base == lang ? lang : "\(lang),\(base);q=0.9")
        identity = id
        return id
    }

    /// An API (JSON) address is asked as a page's fetch; anything else as a page load.
    static func isAPI(_ u: URL) -> Bool {
        let p = u.path().lowercased()
        return p.contains("/api/") || p.hasSuffix(".json") || p.contains("/graphql")
    }

    static func request(for url: URL) async -> URLRequest {
        let (agent, language) = await ask()
        var r = URLRequest(url: url, timeoutInterval: 30)
        let api = isAPI(url)
        let root = URL(string: "/", relativeTo: url)?.absoluteString ?? ""
        // A page load half the time comes from a page on the site (a link), else as if typed or bookmarked.
        let referred = api || Bool.random()
        var h: [(String, String)] = [
            ("User-Agent", agent),
            ("Accept", api ? "*/*" : "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"),
            ("Accept-Language", language),
            ("Accept-Encoding", "gzip, deflate, br, zstd"),
            ("Priority", api ? "u=3, i" : "u=0, i"),
            ("Sec-Fetch-Dest", api ? "empty" : "document"),
            ("Sec-Fetch-Mode", api ? "cors" : "navigate"),
            ("Sec-Fetch-Site", referred ? "same-origin" : "none"),
        ]
        if referred { h.append(("Referer", root)) }
        if !api, url.scheme == "http" { h.append(("Upgrade-Insecure-Requests", "1")) }
        if await Privacy.gpc(host: url.host()?.lowercased() ?? "") { h.append(("Sec-GPC", "1")) }
        for (k, v) in h { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// Follows redirects as WebKit does: Sec-Fetch-Site becomes cross-site once the chain leaves the site.
    static let redirects = Redirects()
    final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            var r = request
            let from = task.originalRequest?.url?.host() ?? "", to = request.url?.host() ?? ""
            func site(_ h: String) -> String { h.split(separator: ".").suffix(2).joined(separator: ".") }
            if from != to, r.value(forHTTPHeaderField: "Sec-Fetch-Site") != "none" {
                r.setValue(site(from) == site(to) ? "same-site" : "cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
            }
            return r
        }
    }
}

/// `mode=page`: the address loaded in a hidden web view of Toque's own (the same cookie jar, user
/// agent, privacy signal and blocking as a tab; no window, no history), left a few seconds for the
/// page's scripts, read (where it landed, and whether a check for a person answered), and closed.
@MainActor
final class PageCheck: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var status = 0
    private var finished: CheckedContinuation<Void, Never>?

    private init(host: String) {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = Stores.main
        c.applicationNameForUserAgent = safariUserAgentSuffix
        Privacy.hideUserFonts(c)
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.mediaTypesRequiringUserActionForPlayback = .all
        let content = Browser.shared.content
        if content.blockingOn(host: host) { content.ruleLists.forEach(c.userContentController.add) }
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1240, height: 820), configuration: c)
        super.init()
        webView.navigationDelegate = self
    }

    /// Signs of a check for a person, which is the user's to answer.
    private static let botCheck = """
        (() => {
          const t = (document.title + ' ' + (document.body ? document.body.innerText.slice(0, 3000) : '')).toLowerCase();
          return !!document.querySelector('#px-captcha, #challenge-form, #cf-challenge-running, .g-recaptcha, .h-captcha, iframe[src*="captcha"], iframe[src*="challenge"]')
            || /robot or human|are you a robot|verify you are (a )?human|press (&|and) hold|unusual activity|access denied|just a moment/.test(t)
            || /\\/blocked|captcha|challenge/.test(location.pathname);
        })()
        """

    static func run(_ entry: Settings.KeepAliveEntry, asked: URL) async -> KeepAlive.Check {
        let p = PageCheck(host: asked.host()?.lowercased() ?? "")
        defer { p.webView.stopLoading(); p.webView.navigationDelegate = nil }
        p.webView.load(URLRequest(url: asked))
        await withCheckedContinuation { k in
            p.finished = k
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(45))
                p.finish()
            }
        }
        // The page's scripts run meanwhile.
        try? await Task.sleep(for: .seconds(.random(in: 4...10)))
        guard let landed = p.webView.url, p.status != 0 else {
            return KeepAlive.Check(at: Date(), alive: false, landed: "no answer", asked: asked.absoluteString, page: true)
        }
        let bot = (try? await p.webView.evaluateJavaScript(botCheck, in: nil, contentWorld: .defaultClient)) as? Bool ?? false
        let alive = !bot && entry.alive(landed: landed, status: p.status, asked: asked)
        return KeepAlive.Check(at: Date(), alive: alive, landed: landed.absoluteString, asked: asked.absoluteString, page: true, botCheck: bot)
    }

    private func finish() { finished?.resume(); finished = nil }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let host = action.request.url?.host()?.lowercased() ?? ""
        if #available(macOS 27.0, *) { preferences.globalPrivacyControlEnabled = Privacy.gpc(host: host) }
        Privacy.apply(preferences, level: Privacy.level(host: host, isPrivate: false), fingerprinting: Privacy.fingerprinting(host: host))
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode ?? 200 }
        return response.canShowMIMEType ? .allow : .cancel   // never a download
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
}
