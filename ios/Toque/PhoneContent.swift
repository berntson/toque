import BrowserCore
import SafariServices
import WebKit

// What the app adds to pages, as Content.swift does on the Mac: WebKit's rule lists, the site rules
// (boxes, smart hiding, scriptlets), dark pages. The scripts are the core's (PageScripts).

@MainActor @Observable
final class PhoneContent: NSObject {
    /// What the blocker is doing, for Settings.
    private(set) var state = "Starting"
    private(set) var ready = 0
    private(set) var working = false

    @ObservationIgnored private let darkWorld = WKContentWorld.world(name: "dark")
    @ObservationIgnored private let blockWorld = WKContentWorld.world(name: "block")
    @ObservationIgnored private var lists: [WKContentRuleList] = []
    @ObservationIgnored private var siteRules: SiteRules?
    @ObservationIgnored private var cleaner = URLCleaner(texts: [URLCleaner.builtIn])
    @ObservationIgnored private var inUse = Blocklists.converted
    @ObservationIgnored private var with = Set<ObjectIdentifier>()   // controllers that have the lists
    @ObservationIgnored private lazy var darkReader = PageScripts.darkLibrary((try? String(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("vendor/darkreader.js"), encoding: .utf8)) ?? "")
    @ObservationIgnored private var fixed: [WKUserScript] = []
    @ObservationIgnored private static let session = URLSession(configuration: .ephemeral)

    private var phone: Phone { Phone.shared }

    func start() {
        // The store is Phone's, which is still being made here.
        Task { self.refresh(); self.reload(); self.updateIfOld() }
    }

    // MARK: Pages

    func attach(_ ucc: WKUserContentController) {
        ucc.addScriptMessageHandler(self, contentWorld: blockWorld, name: "block")
        ucc.addScriptMessageHandler(self, contentWorld: darkWorld, name: "darkFetch")
    }

    /// Before a page commits: the lists on or off, and the scripts its site needs.
    func prepare(_ t: PhoneTab, _ web: WKWebView, for url: URL) {
        let ucc = web.configuration.userContentController, host = url.host()?.lowercased() ?? ""
        let http = ["http", "https"].contains(url.scheme ?? ""), on = http && blockingOn(host, t)
        put(on ? lists : nil, ucc)
        ucc.removeAllUserScripts()
        if http, darkOn(t, host: host) { ucc.addUserScript(WKUserScript(source: darkReader, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld)) }
        if fixed.isEmpty { refresh() }
        fixed.forEach(ucc.addUserScript)
        if !t.own.isEmpty { ucc.addUserScript(WKUserScript(source: "window.__abrDark && window.__abrDark(\(config(t)));", injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld)) }
        guard on, Settings.bool("blocking.cosmetic"), let p = siteRules?.page(url, whole: blocksPaywalls(host, t)), !p.isEmpty else { return }
        for code in PageScripts.page(p) { ucc.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)) }
        if let hide = PageScripts.hiding(p) { ucc.addUserScript(WKUserScript(source: hide, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: blockWorld)) }
    }

    private func put(_ l: [WKContentRuleList]?, _ ucc: WKUserContentController) {
        let k = ObjectIdentifier(ucc)
        if let l { if with.insert(k).inserted { l.forEach(ucc.add) } }
        else if with.remove(k) != nil { ucc.removeAllContentRuleLists() }
    }

    func blockingOn(_ host: String, _ t: PhoneTab?) -> Bool {
        (phone.site(host, "block", in: t) as? String).map { $0 == "on" } ?? Settings.bool("blocking.enabled")
    }

    func blocksPaywalls(_ host: String, _ t: PhoneTab?) -> Bool {
        (phone.site(host, "paywalls", in: t) as? String).map { $0 == "on" } ?? Settings.bool("blocking.paywalls")
    }

    func darkOn(_ t: PhoneTab, host: String? = nil) -> Bool {
        switch phone.site(host ?? t.host ?? "", "dark", in: t) as? String ?? Settings.string("dark.mode") {
        case "on": true
        case "off": false
        default: phone.appearance == "dark" || (phone.appearance != "light" && UITraitCollection.current.userInterfaceStyle == .dark)
        }
    }

    private func config(_ t: PhoneTab? = nil) -> String {
        var sites = PageScripts.darkSites(phone.store)
        if let t, let h = t.host.map(Store.siteHost) { for (k, v) in t.own where PageScripts.darkKeys.contains(k) { sites[h, default: [:]][k] = v.isEmpty ? nil : v } }
        return JSON.string(PageScripts.darkConfig(sites), pretty: false)
    }

    /// Settings or a site's choices changed: the scripts for coming pages, and open pages' darkness.
    func refresh() {
        fixed = [WKUserScript(source: PageScripts.fullScreenFit, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: blockWorld),
                 WKUserScript(source: PageScripts.dark(PageScripts.darkConfig(PageScripts.darkSites(phone.store))), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld),
                 WKUserScript(source: PageScripts.frames, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: blockWorld)]
        if Settings.bool("privacy.stripTraceHeaders") { fixed.append(WKUserScript(source: PageScripts.traceHeaders, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)) }
        for t in phone.tabs { t.web?.evaluateJavaScript("window.__abrDark && window.__abrDark(\(config(t)));", in: nil, in: darkWorld) { _ in } }
        share()
    }

    func clean(_ u: URL, from: URL?) -> URL? {
        let params = Settings.bool("links.stripTracking"), skip = Settings.bool("links.skipRedirects")
        guard params || skip, let r = cleaner.clean(u, from: from, params: params, skip: skip), r.url != u else { return nil }
        return r.url
    }

    // MARK: The lists

    func settingsChanged() {
        let now = Blocklists.using
        if now != inUse { inUse = now; if Blocklists.converted != now { convert() } }
    }

    /// Converts the downloaded lists again, for a change of rules or of which lists are used.
    func convert() { work("Preparing the lists") { _ = try Blocklists.build() } }

    func updateIfOld(force: Bool = false) {
        let m = Blocklists.meta(), at = Double(m["downloaded"] as? Int ?? 0)
        guard force || now() - at > 24 * 3600 || Blocklists.incomplete else { return }
        work("Downloading the lists") { _ = try Blocklists.update(force: force) }
    }

    private func work(_ what: String, _ job: @escaping @Sendable () throws -> Void) {
        guard !working else { return }
        working = true; state = what
        // iOS gives a little longer if the app is put away meanwhile.
        let more = UIApplication.shared.beginBackgroundTask()
        Task.detached(priority: .userInitiated) {
            var problem: String?
            do { try job() } catch { problem = "\(error)" }
            let p = problem
            await MainActor.run {
                self.working = false
                if let p { self.state = "Not updated: \(p)" } else { self.reload() }
                UIApplication.shared.endBackgroundTask(more)
            }
        }
    }

    /// Has WebKit prepare each list (once: it keeps them), one at a time, since each takes a few hundred
    /// MB; pages get each as soon as it is ready.
    private func reload() {
        Task.detached(priority: .utility) {
            let c = URLCleaner(texts: Blocklists.cleanerTexts())
            await MainActor.run { self.cleaner = c }
        }
        siteRules = SiteRules(file: Blocklists.siteRules) ?? siteRules
        let want = Blocklists.compiled()
        guard !want.isEmpty else { return }
        Task {
            guard let store = WKContentRuleListStore.default() else { return }
            var new: [WKContentRuleList] = []
            for l in want {
                let id = "\(l.id)-\(l.stamp)"
                var r = try? await store.contentRuleList(forIdentifier: id)
                if r == nil {
                    state = "Preparing \(new.count + 1) of \(want.count)"
                    if let json = try? String(contentsOf: l.file, encoding: .utf8) {
                        do { r = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) }
                        catch { NSLog("Toque: could not compile \(l.id): \(error)") }
                    }
                }
                guard let r else { continue }
                new.append(r)
                if lists.count < new.count { lists = new; give() }
            }
            lists = new; ready = new.count
            give()
            let rules = ((Blocklists.meta()["rules"] as? [[String: Any]]) ?? []).reduce(0) { $0 + ($1["rules"] as? Int ?? 0) }
            state = new.count == want.count ? "\(rules.formatted()) rules" : "\(new.count) of \(want.count) lists ready"
            let keep = Set(want.map { "\($0.id)-\($0.stamp)" })
            for old in (await store.availableIdentifiers()) ?? [] where !keep.contains(old) { try? await store.removeContentRuleList(forIdentifier: old) }
            await tellSafari()
        }
    }

    /// The lists as they now are, in every open tab that blocks.
    private func give() {
        for t in phone.tabs {
            guard let ucc = t.web?.configuration.userContentController else { continue }
            if with.remove(ObjectIdentifier(ucc)) != nil { ucc.removeAllContentRuleLists() }
            put(blockingOn(t.host ?? "", t) ? lists : nil, ucc)
        }
    }

    // MARK: Safari

    static let blockers = (0..<8).map { "\(Bundle.main.bundleIdentifier!).blocker\($0)" }

    /// What the Safari extensions need besides the lists: where blocking is off.
    private func share() {
        let sites = ((try? phone.store.sites()) ?? []).compactMap { s in (s["settings"] as? [String: Any])?["block"].map { (s["host"] as? String ?? "", "\($0)") } }
        let d: [String: Any] = ["enabled": Settings.bool("blocking.enabled"), "cosmetic": Settings.bool("blocking.cosmetic"), "paywalls": Settings.bool("blocking.paywalls"), "sites": Dictionary(sites, uniquingKeysWith: { a, _ in a }),
                                "paywallSites": Dictionary(((try? phone.store.sites()) ?? []).compactMap { s in ((s["settings"] as? [String: Any])?["paywalls"] as? String).map { (s["host"] as? String ?? "", $0) } }, uniquingKeysWith: { a, _ in a })]
        let data = Data(JSON.string(d).utf8), file = Paths.cache.appendingPathComponent("safari.json")
        guard data != (try? Data(contentsOf: file)) else { return }
        try? data.write(to: file, options: .atomic)
        Task { await tellSafari() }
    }

    private func tellSafari() async {
        safariSaid = nil
        let blocks = Settings.bool("blocking.enabled")
        let off = ((try? phone.store.sites()) ?? []).filter { ($0["settings"] as? [String: Any])?["block"] as? String == "off" }.compactMap { $0["host"] as? String }
        await Task.detached(priority: .utility) {
            if blocks { _ = try? Blocklists.writeSafari(off: off) } else { try? FileManager.default.removeItem(at: Blocklists.dir.appendingPathComponent("safari")) }
        }.value
        var said: [String] = []
        for id in Self.blockers where await Self.isOn(id) {
            do { try await SFContentBlockerManager.reloadContentBlocker(withIdentifier: id); taken.insert(id) } catch { said.append("\(id.suffix(8)): \(error)") }
        }
        safariSaid = said.joined(separator: "\n")
    }
    /// What Safari refused, if anything.
    private(set) var safariSaid: String?
    private(set) var taken: Set<String> = []

    static func isOn(_ id: String) async -> Bool { (try? await SFContentBlockerManager.stateOfContentBlocker(withIdentifier: id))?.isEnabled ?? false }
}

extension PhoneContent: WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive m: WKScriptMessage, replyHandler reply: @escaping @MainActor (Any?, String?) -> Void) {
        guard let web = m.webView, let t = phone.tabs.first(where: { $0.web === web }) else { reply(nil, nil); return }
        switch m.name {
        case "block":
            reply(nil, nil)
            guard let u = (m.body as? String).flatMap(URL.init), let top = web.url, blockingOn(top.host()?.lowercased() ?? "", t), Settings.bool("blocking.cosmetic"),
                  let p = siteRules?.page(u, top: top, whole: blocksPaywalls(top.host()?.lowercased() ?? "", t)), !p.isEmpty else { return }
            for code in PageScripts.page(p) { web.evaluateJavaScript(code + "\n;undefined", in: m.frameInfo, in: .page) { _ in } }
            if let hide = PageScripts.hiding(p) { web.evaluateJavaScript(hide + ";undefined", in: m.frameInfo, in: blockWorld) { _ in } }
        case "darkFetch":
            // A frame that turned out to be dark asks for Dark Reader; Dark Reader asks for style sheets.
            if m.body is NSNull { web.evaluateJavaScript(darkReader + "\n;undefined", in: m.frameInfo, in: darkWorld) { _ in reply(true, nil) }; return }
            guard let u = (m.body as? String).flatMap(URL.init), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { reply(nil, nil); return }
            Task {
                guard let (d, r) = try? await Self.session.data(from: u), let h = r as? HTTPURLResponse, h.statusCode < 400 else { reply(nil, nil); return }
                reply(["data": d.base64EncodedString(), "type": h.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"], nil)
            }
        default: reply(nil, "unknown")
        }
    }
}
