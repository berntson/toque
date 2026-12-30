import AppKit
import BrowserCore
import WebKit

// What the app adds to pages: ad blocking, dark pages and per-site styles.
//
// Blocking has two halves. WebKit content rules (compiled from the filter lists, FilterCompiler.swift)
// block requests and hide elements inside WebKit. What the lists say about one site (SiteRules) is
// looked up by the page's address: boxes to hide, smart hiding (Resources/blocking/smart.js) and
// scriptlets (scriptlets.js). For the main frame the app installs them as user scripts before the page
// commits; scriptlets go straight into the page's own script world, so a site's Content-Security-Policy
// cannot stop them (a Safari extension has to inject a <script> tag). Subframes ask over the "block"
// message handler and the app runs theirs in that frame.
//
// Dark pages are Dark Reader, run in its own script world, fetching cross-origin style sheets
// through the app (no CORS). Per-site styles are files in the sites folder (Styles in the core).

@MainActor
final class Content: NSObject, WKScriptMessageHandlerWithReply {
    let darkWorld = WKContentWorld.world(name: "dark")
    let blockWorld = WKContentWorld.world(name: "block")
    let stylesWorld = WKContentWorld.world(name: "styles")
    /// The bridge for the browser's own pages lives here, not in the page's world, so websites never
    /// see a `window.webkit.messageHandlers` (which Safari does not have).
    let pagesWorld = WKContentWorld.world(name: "pages")
    /// The login watcher's world (Passwords.swift): neither pages nor `toque eval` can post from it.
    let loginsWorld = WKContentWorld.world(name: "logins")
    /// The passkey relay's world (Passkeys.swift): the page's shim reaches the app only through it.
    let passkeysWorld = WKContentWorld.world(name: "passkeys")

    private var darkReader = ""
    private(set) var ruleLists: [WKContentRuleList] = []
    private var siteRules: SiteRules?
    private var staticScripts: [WKUserScript] = []
    private var listsAttached: Set<Int> = []
    private var updating = false

    // MARK: Start

    func start() {
        let res = Bundle.main.resourceURL!.appendingPathComponent("vendor")
        darkReader = PageScripts.darkLibrary((try? String(contentsOf: res.appendingPathComponent("darkreader.js"), encoding: .utf8)) ?? "")
        buildStatic()
        buildSiteList()
        reloadBlocking()
        convertIfChanged()
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Browser.shared.content.updateListsIfOld() }
        }
    }

    /// Sets up a tab's script controller: message handlers, static scripts, rule lists.
    func attach(_ tab: Tab) {
        let ucc = tab.webView.configuration.userContentController
        if let l = siteList { ucc.add(l) }
        ucc.addScriptMessageHandler(self, contentWorld: pagesWorld, name: "browser")
        ucc.addScriptMessageHandler(self, contentWorld: blockWorld, name: "block")
        ucc.addScriptMessageHandler(self, contentWorld: darkWorld, name: "darkFetch")
        ucc.addScriptMessageHandler(self, contentWorld: loginsWorld, name: "logins")
        ucc.addScriptMessageHandler(self, contentWorld: passkeysWorld, name: "passkeys")
        staticScripts.forEach(ucc.addUserScript)
    }

    /// Before a main-frame navigation commits: rule lists on or off, and the page's in-page fixes.
    func prepare(_ tab: Tab, for url: URL) {
        let ucc = tab.webView.configuration.userContentController
        let host = url.host()?.lowercased() ?? ""
        let web = url.scheme == "http" || url.scheme == "https"
        let on = web && blockingOn(host: host, in: tab)
        setLists(tab, on: on)
        ucc.removeAllUserScripts()
        // First, so that no script comes before it; every frame follows the page's own site.
        if web, mouseStill(host: host, in: tab) { ucc.addUserScript(mouseScript) }
        // Dark Reader (355 KB) goes only into pages that use them: read into every
        // frame, it costs about 5 ms each, 0.2 s on a page with 30 ads. A dark page has Dark Reader
        // from the start, so it never flashes white; a frame that turns out to need it asks (`darkFetch`).
        if web, !darkReader.isEmpty, darkOn(host: host, in: tab) { ucc.addUserScript(darkLibrary) }
        staticScripts.forEach(ucc.addUserScript)
        if web, privateKey(tab).map({ privateSites[$0] != nil }) == true {
            ucc.addUserScript(WKUserScript(source: "window.__abrDark && window.__abrDark(\(JSON.string(darkConfig(in: tab), pretty: false)));",
                                           injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld))
        }
        if let s = tab.restoreStorage { ucc.addUserScript(s) }   // a relaunch's sessionStorage (hopper#611)
        let extras = siteValue(host, "safari", in: tab) ?? SiteSettings.fallback("safari")
        if web, extras != "off" {
            for s in extras == "plain" ? [PageScripts.safari] : [PageScripts.safari, PageScripts.safariNative] {
                ucc.addUserScript(WKUserScript(source: s, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
            }
        }
        guard on, Settings.bool("blocking.cosmetic"), let fixes = siteRules?.page(url, whole: blocksPaywalls(host: host, in: tab)), !fixes.isEmpty else { return }
        for code in PageScripts.page(fixes) { ucc.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)) }
        if let hide = PageScripts.hiding(fixes) { ucc.addUserScript(WKUserScript(source: hide, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: blockWorld)) }
    }

    private func setLists(_ tab: Tab, on: Bool) {
        let ucc = tab.webView.configuration.userContentController
        if on && !listsAttached.contains(tab.id) {
            ruleLists.forEach(ucc.add)
            listsAttached.insert(tab.id)
        } else if !on && listsAttached.contains(tab.id) {
            ucc.removeAllContentRuleLists()
            if let l = siteList { ucc.add(l) }
            listsAttached.remove(tab.id)
        }
    }

    // MARK: Sites with pictures off

    /// A scratch instance shares WebKit's store of compiled lists with the user's Toque, so it has its own name there.
    static let siteListID = "toque-site-images" + (Paths.isScratch ? "-scratch-\(getpid())" : "")
    /// One small rule list that blocks pictures on the pages of sites with `images off` (hopper#475),
    /// on every tab whether blocking is on or not.
    private(set) var siteList: WKContentRuleList?

    func buildSiteList() {
        // Wider sites first, so the nearest one's choice (`on` for a subdomain) comes last and wins.
        let hosts = ((try? Browser.shared.store.sites()) ?? []).compactMap { r -> (host: String, off: Bool)? in
            guard let h = r["host"] as? String, h.utf8.allSatisfy({ $0 < 128 }), let v = (r["settings"] as? [String: Any])?["images"] as? String else { return nil }
            return (h, v == "off")
        }.sorted { $0.host.count < $1.host.count }
        Task {
            guard let store = WKContentRuleListStore.default() else { return }
            var list: WKContentRuleList?
            if hosts.contains(where: \.off) {
                let rules: [[String: Any]] = hosts.map { ["trigger": ["url-filter": ".*", "resource-type": ["image"], "if-domain": ["*" + $0.host]],
                                                          "action": ["type": $0.off ? "block" : "ignore-previous-rules"]] }
                list = try? await store.compileContentRuleList(forIdentifier: Content.siteListID, encodedContentRuleList: JSON.string(rules, pretty: false))
            }
            let old = self.siteList
            self.siteList = list
            for t in Browser.shared.tabs.values {
                let ucc = t.webView.configuration.userContentController
                if let old { ucc.remove(old) }
                if let list { ucc.add(list) }
            }
        }
    }

    // MARK: Static scripts (dark pages, styles, the subframe blocking bootstrap)

    private let mouseScript = WKUserScript(source: PageScripts.mouseStill, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .world(name: "mouse"))
    private lazy var darkLibrary = WKUserScript(source: darkReader, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld)

    func buildStatic() {
        var scripts: [WKUserScript] = [WKUserScript(source: pagesRelay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: pagesWorld),
                                       WKUserScript(source: Tab.mediaSeekJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page),
                                       WKUserScript(source: PageScripts.fullScreenFit, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: stylesWorld)]
        if Settings.bool("privacy.stripTraceHeaders") {
            scripts.append(WKUserScript(source: PageScripts.traceHeaders, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        if LoginStore.provider != nil {
            scripts.append(WKUserScript(source: loginWatchJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: loginsWorld))
        }
        if LoginStore.provider?.keepsPasskeys == true, Settings.bool("logins.passkeys") {
            scripts.append(WKUserScript(source: passkeyShimJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
            scripts.append(WKUserScript(source: passkeyRelayJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: passkeysWorld))
        }
        if !darkReader.isEmpty {
            scripts.append(WKUserScript(source: PageScripts.dark(darkConfig()), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: darkWorld))
        }
        scripts.append(WKUserScript(source: PageScripts.frames, injectionTime: .atDocumentStart,
                                    forMainFrameOnly: false, in: blockWorld))
        let styles = Styles.all()
        if !styles.isEmpty {
            var on: [String: Bool] = [:]
            for s in (try? Browser.shared.store.sites()) ?? [] {
                if let h = s["host"] as? String, let v = (s["settings"] as? [String: Any])?["style"] as? String { on[h] = v != "off" }
            }
            scripts.append(WKUserScript(source: PageScripts.styles(styles, on: on), injectionTime: .atDocumentStart,
                                        forMainFrameOnly: false, in: stylesWorld))
        }
        staticScripts = scripts
    }

    /// Settings or sites changed: new scripts for coming pages, and dark pages redone in open ones.
    func refreshStatic() {
        convertIfChanged()
        buildStatic()
        for t in Browser.shared.tabs.values { refresh(t) }
    }

    /// Cookie banners or paywalls on or off, on a site or everywhere: the lists in use change, so convert them again.
    private var listsInUse = Blocklists.converted
    private func convertIfChanged() {
        let wanted = Blocklists.using
        guard listsInUse != wanted, Blocklists.haveLists else { return }
        listsInUse = wanted
        Task.detached(priority: .utility) {
            if Blocklists.converted != wanted { _ = try? Blocklists.build() }   // else `toque` has just done it
            await MainActor.run { Browser.shared.content.reloadBlocking() }
        }
    }

    func settingsChanged() {
        refreshStatic()
        for t in Browser.shared.tabs.values {
            let host = t.webView.url?.host()?.lowercased() ?? ""
            setLists(t, on: blockingOn(host: host, in: t))
        }
    }

    /// Applies the dark-pages choice to an open page now (main frame).
    func refresh(_ tab: Tab) {
        let cfg = JSON.string(darkConfig(in: tab), pretty: false)
        applyDark(tab, cfg)
    }

    /// In the page and every frame in it.
    private func applyDark(_ tab: Tab, _ cfg: String) {
        let js = "window.__abrDark && window.__abrDark(\(cfg));"
        tab.webView.evaluateJavaScript(js, in: nil, in: darkWorld) { _ in }
        Task {
            for f in ((try? await Drive.frames(tab)) ?? []) where f.parent != nil {
                tab.webView.evaluateJavaScript(js, in: f.info, in: self.darkWorld) { _ in }
            }
        }
    }

    private func darkConfig(in tab: Tab? = nil) -> [String: Any] {
        var sites = PageScripts.darkSites(Browser.shared.store)
        // A private window's own choices over the saved ones; one it cleared falls to the parent domain's.
        for (host, own) in tab.flatMap(privateKey).flatMap({ privateSites[$0] }) ?? [:] {
            for (k, v) in own where PageScripts.darkKeys.contains(k) { sites[host, default: [:]][k] = v is NSNull ? nil : v }
        }
        return PageScripts.darkConfig(sites)
    }

    /// Shows a dark-page level on the page without saving it (the palette's preview); `refresh`
    /// puts the saved one back.
    func previewDark(_ tab: Tab, key: String, value: Double?) {
        let host = tab.webView.url?.host()?.lowercased() ?? ""
        var cfg = darkConfig(in: tab)
        var sites = cfg["sites"] as? [String: [String: Any]] ?? [:]
        sites[host, default: [:]][key] = value ?? Settings.number(key)
        cfg["sites"] = sites
        applyDark(tab, JSON.string(cfg, pretty: false))
    }

    /// What `toque dark` prints: on or off, and the adjustments, marking the ones this site sets.
    func darkStatus(host: String, in tab: Tab? = nil) -> (json: [String: Any], text: String) {
        let on = darkOn(host: host, in: tab)
        let adj = darkAdjustments(host: host, in: tab)
        var json: [String: Any] = ["host": host, "dark": on, "site": siteValue(host, "dark", in: tab) ?? NSNull(), "own": adj.own.sorted()]
        for (k, v) in adj.values { json[k] = v }
        let parts = ["brightness", "contrast", "sepia"].map { k in
            "\(k) \(Int(adj.values[k] ?? 0))\(adj.own.contains(k) ? " (this site)" : "")"
        }
        let text = "Dark pages \(on ? "on" : "off") for \(host)\(siteValue(host, "dark", in: tab) == nil ? " (from the setting)" : ""); "
            + parts.joined(separator: ", ") + "."
        return (json, text)
    }

    /// The dark-page adjustments in force for a host, and which come from the site (or a parent domain).
    func darkAdjustments(host: String, in tab: Tab? = nil) -> (values: [String: Double], own: Set<String>) {
        var values: [String: Double] = [:], own = Set<String>()
        for k in ["brightness", "contrast", "sepia"] {
            if let raw = siteAny(host, "dark.\(k)", in: tab), let n = (raw as? NSNumber)?.doubleValue { values[k] = n; own.insert(k) }
            else { values[k] = Settings.number("dark.\(k)") }
        }
        return (values, own)
    }

    /// Relays calls from browser:// pages (page world) to the app through DOM events.
    let pagesRelay = """
        (() => {
          if (location.protocol !== 'browser:') return;
          document.addEventListener('abr-call', (e) => {
            const { id, cmd, args } = JSON.parse(e.detail);
            const reply = (d) => document.dispatchEvent(new CustomEvent('abr-reply', { detail: JSON.stringify(Object.assign({ id }, d)) }));
            window.webkit.messageHandlers.browser.postMessage({ cmd, args }).then(
              (result) => reply({ ok: true, result }), (error) => reply({ ok: false, error: String(error) }));
          });
        })();
        """

    // MARK: Per-host answers

    func blockingOn(host: String, in tab: Tab? = nil) -> Bool {
        guard !host.isEmpty else { return false }
        if let s = siteValue(host, "block", in: tab) { return s == "on" }
        return Settings.bool("blocking.enabled")
    }

    /// Whether pages on `host` are kept from seeing the mouse move.
    func mouseStill(host: String, in tab: Tab? = nil) -> Bool {
        if let s = siteValue(host, "mousemoves", in: tab) { return s == "block" }
        return Settings.bool("privacy.blockMouseMoves")
    }

    func darkOn(host: String, in tab: Tab? = nil) -> Bool {
        if let s = siteValue(host, "dark", in: tab) { return s == "on" }
        switch Settings.string("dark.mode") {
        case "on": return true
        case "off": return false
        default: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    /// A per-site setting for this host or the nearest parent domain that has one.
    /// Whether an article a page has loaded but hides is shown whole on this site: its own `paywalls`, else the setting.
    func blocksPaywalls(host: String, in tab: Tab? = nil) -> Bool { siteValue(host, "paywalls", in: tab).map { $0 == "on" } ?? Settings.bool("blocking.paywalls") }

        func siteValue(_ host: String, _ key: String, in tab: Tab? = nil) -> String? { siteAny(host, key, in: tab) as? String }

    /// Whether files a site writes for AI agents are kept from Claude: the site's own `agentfiles`, else the setting.
    func ignoresAgentFiles(_ host: String) -> Bool {
        if let v = siteValue(host, "agentfiles") { return v == "block" }
        return Settings.bool("agents.ignoreFiles")
    }

    func siteAny(_ host: String, _ key: String, in tab: Tab? = nil) -> Any? {
        guard let tab, let k = privateKey(tab), privateSites[k] != nil else { return Browser.shared.store.siteValue(host, key) }
        var h = Store.siteHost(host)
        while !h.isEmpty {
            if let v = siteSettings(h, in: tab)[key] { return v }
            guard let dot = h.firstIndex(of: ".") else { return nil }
            h = String(h[h.index(after: dot)...])
        }
        return nil
    }

    // MARK: Private windows' own choices

    /// What was changed for a site in a private window (`privacy.privateSites`), by its cookie jar,
    /// which all its tabs share; never written down. NSNull is a choice put back to usual.
    private var privateSites: [ObjectIdentifier: [String: [String: Any]]] = [:]

    private func privateKey(_ tab: Tab) -> ObjectIdentifier? {
        tab.isPrivate && Settings.string("privacy.privateSites") == "forget" ? ObjectIdentifier(tab.webView.configuration.websiteDataStore) : nil
    }

    /// One site's own settings (not its parent domains'), as `tab` has them.
    func siteSettings(_ host: String, in tab: Tab) -> [String: Any] {
        var s = (try? Browser.shared.store.site(host)) ?? [:]
        for (k, v) in privateKey(tab).flatMap({ privateSites[$0]?[Store.siteHost(host)] }) ?? [:] { s[k] = v is NSNull ? nil : v }
        return s
    }

    /// Saves a choice made in `tab`; in a private window it lasts as long as the window.
    func setSite(_ tab: Tab, _ host: String, key: String, value: Any?, actor: String) {
        if let k = privateKey(tab) { privateSites[k, default: [:]][Store.siteHost(host), default: [:]][key] = value ?? NSNull() }
        else { _ = try? Browser.shared.store.setSite(host, key: key, value: value, actor: actor) }
    }

    /// A private window's last tab closed: its choices go.
    func forgetPrivate(_ tab: Tab) {
        guard tab.isPrivate else { return }
        let store = tab.webView.configuration.websiteDataStore
        if !Browser.shared.tabs.values.contains(where: { $0 !== tab && $0.webView.configuration.websiteDataStore === store }) { privateSites[ObjectIdentifier(store)] = nil }
    }

    // MARK: Cleaning addresses (tracking parameters, redirect wrappers)

    /// The built-in rules until the lists load (a third of a second, off the main thread).
    private(set) var cleaner = URLCleaner(texts: [URLCleaner.builtIn])

    /// What to load instead of URL, if the settings and the lists change anything.
    func clean(_ url: URL, from: URL?, subframe: Bool) -> URLCleaner.Result? {
        let params = Settings.bool("links.stripTracking"), skip = Settings.bool("links.skipRedirects")
        guard params || skip else { return nil }
        return cleaner.clean(url, from: from, subframe: subframe, params: params, skip: skip)
    }

    // MARK: Rule lists

    /// Loads (or compiles) the content rule lists for the current build, and the site rules.
    func reloadBlocking() {
        Task.detached(priority: .userInitiated) {
            let c = URLCleaner(texts: Blocklists.cleanerTexts())
            await MainActor.run { Browser.shared.content.cleaner = c }
        }
        siteRules = SiteRules(file: Blocklists.siteRules) ?? siteRules
        let compiled = Blocklists.compiled()
        if compiled.isEmpty {
            // Lists from an earlier version are converted again, without fetching anything.
            guard Blocklists.haveLists, !Blocklists.current else { updateListsIfOld(force: true); return }
            Task.detached(priority: .userInitiated) {
                if (try? Blocklists.build()) != nil { await MainActor.run { Browser.shared.content.reloadBlocking() } }
            }
            return
        }
        if Blocklists.incomplete { updateListsIfOld(force: Date().timeIntervalSince(lastTry) > 3600) }
        Task {
            guard let store = WKContentRuleListStore.default() else { return }
            // Each is on as soon as it is ready: one that must be compiled takes seconds, and pages
            // loading meanwhile should have the rest.
            let old = Dictionary(self.ruleLists.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
            var lists: [WKContentRuleList] = []
            @MainActor func use(_ l: WKContentRuleList) {
                lists.append(l)
                guard old.isEmpty else { return }
                self.ruleLists = lists
                for t in Browser.shared.tabs.values where self.listsAttached.contains(t.id) { t.webView.configuration.userContentController.add(l) }
            }
            var missing: [(id: String, file: URL, stamp: String)] = []
            for l in compiled {
                if let r = try? await store.contentRuleList(forIdentifier: "\(l.id)-\(l.stamp)") { use(r) } else { missing.append(l) }
            }
            // Three at a time: each takes WebKit some seconds and a few hundred MB.
            await withTaskGroup(of: WKContentRuleList?.self) { group in
                var next = missing.makeIterator()
                func compile() {
                    guard let l = next.next() else { return }
                    group.addTask { @MainActor in
                        guard let json = try? String(contentsOf: l.file, encoding: .utf8) else { return nil }
                        do { return try await store.compileContentRuleList(forIdentifier: "\(l.id)-\(l.stamp)", encodedContentRuleList: json) }
                        catch { NSLog("\(Brand.name): could not compile \(l.id): \(error)"); return nil }
                    }
                }
                for _ in 0..<3 { compile() }
                for await list in group { if let list { use(list) }; compile() }
            }
            self.ruleLists = lists
            // Re-attach to every tab where blocking is on.
            for t in Browser.shared.tabs.values {
                let ucc = t.webView.configuration.userContentController
                ucc.removeAllContentRuleLists()
                if let l = self.siteList { ucc.add(l) }
                self.listsAttached.remove(t.id)
                self.setLists(t, on: self.blockingOn(host: t.webView.url?.host()?.lowercased() ?? "", in: t))
            }
            // Drop compiled lists from older builds, and what WebKit left half-written when a program
            // quit while compiling. The store is one for the user's Toque and scratch instances, which
            // must leave it alone.
            guard !Paths.isScratch else { return }
            Content.dropHalfWritten()
            let current = Set(compiled.map { "\($0.id)-\($0.stamp)" })
            for old in (await store.availableIdentifiers()) ?? [] where !current.contains(old) && old != Content.siteListID {
                try? await store.removeContentRuleList(forIdentifier: old)
            }
        }
    }

    /// `ContentRuleList` and six letters, an hour old or more, in WebKit's store.
    nonisolated static func dropHalfWritten() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/WebKit/\(Bundle.main.bundleIdentifier ?? "")/ContentRuleLists")
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where f.lastPathComponent.range(of: "^ContentRuleList[A-Za-z0-9]{6}$", options: .regularExpression) != nil {
            let made = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if Date().timeIntervalSince(made) > 3600 { try? FileManager.default.removeItem(at: f) }
        }
    }

    private var lastTry = Date.distantPast

    /// Downloads and rebuilds the lists in the background when they are a day old (or missing).
    func updateListsIfOld(force: Bool = false) {
        let meta = Blocklists.meta()
        let built = Double(meta["downloaded"] as? Int ?? meta["built"] as? Int ?? 0)
        guard !updating, force || now() - built > 24 * 3600 else { return }
        updating = true
        lastTry = Date()
        Task.detached(priority: .utility) {
            let ok = (try? Blocklists.update()) != nil
            await MainActor.run {
                Browser.shared.content.updating = false
                if ok { Browser.shared.content.reloadBlocking() }
            }
        }
    }

    var status: [String: Any] {
        ["lists": ruleLists.count, "built": Blocklists.meta()["built"] ?? NSNull(), "siteRules": siteRules != nil, "updating": updating]
    }

    // MARK: Messages from pages

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        switch message.name {
        case "browser":
            Browser.shared.pages.bridge(message, reply: replyHandler)

        case "block":
            replyHandler(nil, nil)
            guard let raw = message.body as? String, let url = URL(string: raw),
                  let webView = message.webView, let tab = Browser.shared.tabs.values.first(where: { $0.webView === webView }),
                  let top = webView.url, blockingOn(host: top.host()?.lowercased() ?? "", in: tab), Settings.bool("blocking.cosmetic"),
                  let fixes = siteRules?.page(url, top: top, whole: blocksPaywalls(host: top.host()?.lowercased() ?? "", in: tab)), !fixes.isEmpty else { return }
            for code in PageScripts.page(fixes) { webView.evaluateJavaScript(code + "\n;undefined", in: message.frameInfo, in: .page) { _ in } }
            if let hide = PageScripts.hiding(fixes) { webView.evaluateJavaScript(hide + ";undefined", in: message.frameInfo, in: blockWorld) { _ in } }

        case "darkFetch":
            // A frame that is to be dark and has no Dark Reader yet.
            if message.body is NSNull, let webView = message.webView {
                webView.evaluateJavaScript(darkReader + "\n;undefined", in: message.frameInfo, in: darkWorld) { _ in replyHandler(true, nil) }
                return
            }
            guard let raw = message.body as? String, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { replyHandler(nil, nil); return }
            URLSession.plain.dataTask(with: url) { data, response, _ in
                let http = response as? HTTPURLResponse
                let ok = http.map { $0.statusCode < 400 } ?? false
                let type = http?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
                let reply: [String: String]? = ok ? data.map { ["data": $0.base64EncodedString(), "type": type] } : nil
                DispatchQueue.main.async { replyHandler(reply, nil) }
            }.resume()

        case "logins":
            // From the page itself, or an embedded frame that shares its logins (Tab.loginMayFill).
            if let body = message.body as? [String: Any], let webView = message.webView,
               let tab = Browser.shared.tabs.values.first(where: { $0.webView === webView }), tab.loginMayFill(message.frameInfo) {
                tab.loginMessage(body, frame: message.frameInfo.isMainFrame ? nil : message.frameInfo,
                                 origin: message.frameInfo.isMainFrame ? message.frameInfo.securityOrigin : nil)
            }
            replyHandler(nil, nil)

        case "passkeys":
            guard let body = message.body as? [String: Any], let webView = message.webView,
                  let tab = Browser.shared.tabs.values.first(where: { $0.webView === webView }) else {
                replyHandler(["error": "NotAllowedError"], nil); return
            }
            tab.passkeyMessage(body, frame: message.frameInfo) { replyHandler($0, nil) }

        default:
            replyHandler(nil, "unknown handler")
        }
    }
}
