import AppKit
import BrowserCore
import CloudSync
import WebKit

// The browser's own pages (browser://start, history, bookmarks, downloads, settings, blocking),
// served from Resources/pages. They call the same commands as `toque` through a bridge that only
// answers browser:// pages (Content.pagesRelay carries the calls).

@MainActor
final class Pages: NSObject, WKURLSchemeHandler {
    static let names = ["start", "history", "bookmarks", "downloads", "settings", "blocking", "palette", "wall", "guide", "actions"]
    private var settingsWindow: NSWindow?

    private var root: URL { Bundle.main.resourceURL!.appendingPathComponent("pages") }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        // Only for the browser's own pages: a site that could load one would know the browser by it.
        if let page = task.request.mainDocumentURL, page.scheme != "browser" {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile))
            return
        }
        var name = url.host() ?? "start"
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !path.isEmpty { name = path }   // browser://start/style.css → style.css
        if name == "look.css" {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/css; charset=utf-8", "Cache-Control": "no-store"])!
            task.didReceive(response)
            task.didReceive(Data(Look.css.utf8))
            task.didFinish()
            return
        }
        let file: URL
        if name.contains(".") {
            // Page assets, then App Kit's vendored parts (palette.bundle.js and palette.css; prefs.bundle.js and prefs.css).
            let base = (name as NSString).lastPathComponent
            let vendor = Bundle.main.resourceURL!.appendingPathComponent("vendor")
            file = [root.appendingPathComponent(base), vendor.appendingPathComponent("palette/" + base), vendor.appendingPathComponent("prefs/" + base)]
                .first { FileManager.default.fileExists(atPath: $0.path) } ?? root.appendingPathComponent(base)
        }
        else { file = root.appendingPathComponent("\(Pages.names.contains(name) ? name : "start").html") }
        guard let data = try? Data(contentsOf: file) else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist))
            return
        }
        let mime = ["html": "text/html", "css": "text/css", "js": "text/javascript", "svg": "image/svg+xml", "png": "image/png", "md": "text/markdown"][file.pathExtension] ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "\(mime); charset=utf-8", "Cache-Control": "no-store"])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    /// A call from a browser:// page: data commands, plus a few live ones the pages need.
    func bridge(_ message: WKScriptMessage, reply: @escaping @MainActor (Any?, String?) -> Void) {
        guard message.frameInfo.securityOrigin.protocol == "browser",
              let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else {
            reply(nil, "not allowed")
            return
        }
        var args = Args(dictionary: body["args"] as? [String: Any] ?? [:])
        args.options["as"] = Person.id
        let tab = Browser.shared.tabs.values.first { $0.webView === message.webView }
        switch cmd {
        case "open":
            guard let raw = args[0], let url = Settings.resolve(raw) else { reply(nil, "no address"); return }
            if args.flags.contains("new") { Browser.shared.newTab(url: url, beside: tab, select: true) }
            else if let tab { tab.load(url) } else { Browser.shared.newTab(url: url, select: true) }
            reply(true, nil)
        case "downloads":
            reply((try? Browser.shared.store.downloads(limit: 200)) ?? [], nil)
        case "downloads cancel":
            reply(args[0].flatMap(Int.init).map { Browser.shared.downloads.cancel(id: $0) } ?? false, nil)
        case "reveal":
            if let path = args[0] { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            reply(true, nil)
        case "status":
            reply(["blocking": Browser.shared.content.status, "downloads": Browser.shared.downloads.running], nil)
        case "lists update":
            Task.detached(priority: .utility) {
                let result = Result { try Blocklists.update(force: true, maxAge: 0) }
                await MainActor.run {
                    switch result {
                    case .success(let m): Browser.shared.content.reloadBlocking(); reply(m, nil)
                    case .failure(let e): reply(nil, "\(e)")
                    }
                }
            }
        case let c where c.hasPrefix("palette "):
            // Only the palette panel's own page; a browser://palette tab gets nothing.
            guard message.webView === Palette.shared.webView else { reply(nil, "not allowed"); return }
            let p = Palette.shared
            switch c {
            case "palette ready": p.pageReady()
            case "palette closed": p.closed()
            case "palette preview": if let key = args[0] { p.preview(key, args[1].flatMap { $0.isEmpty ? nil : $0 }) }
            case "palette unpreview": p.endPreview()
            case "palette tab": if let id = args[0].flatMap(Int.init) { p.selectTab(id) }
            case "palette open": if let u = args[0] { p.open(u) }
            case "palette headings": Task { reply(await p.headings(), nil) }; return
            case "palette heading": if let n = args[0].flatMap(Int.init) { p.goToHeading(n) }
            case "palette run":
                guard let id = args[0] else { reply(nil, "no command"); return }
                do { try p.run(id, value: args[1]) } catch { reply(nil, "\(error)"); return }
            default: reply(nil, "unknown \(c)"); return
            }
            reply(true, nil)
        case "commands":
            // The Keyboard category: every command and its default keys, under its menu.
            reply(UICommands.all.map { c in
                ["id": c.id, "label": c.label, "group": c.menu == "Hidden" ? "More" : c.menu == "App" ? "Toque" : c.menu, "keys": c.key.map { [$0] } ?? []]
            }, nil)
        case "websites":
            // The Websites category: the sites open in the user's tabs now, and whether Toque is the Mac's browser.
            let open = Browser.shared.tabs.values.filter { $0.owner == Person.id && !$0.isPrivate }.compactMap { t in
                t.webView.url.flatMap { $0.scheme?.hasPrefix("http") == true ? $0.host() : nil }.map(Store.siteHost)
            }
            let sync: [String: Any] = ["available": Sync.isAvailable, "on": Settings.bool("sync.icloud"), "status": Syncer.shared.status,
                                       "devices": Syncer.shared.devices.map { ["name": $0.name, "tabs": $0.tabs.count] as [String: Any] }]
            reply(["open": Array(Set(open)).sorted(), "default": DefaultBrowser.isToque, "sync": sync], nil)
        case "extensions":
            // The Extensions category: the service the user connected, if this copy has one, then their scripts.
            let service = PageReports.reporter.map { ["name": $0.name, "sees": $0.sees, "status": $0.status, "connected": $0.isConnected, "on": $0.isOn, "service": true] as [String: Any] }
            let scripts = Extensions.all().map { ["name": $0.name, "title": $0.title, "sees": $0.command ? "" : $0.match.contains("*") ? "All websites" : $0.match.joined(separator: ", "), "on": !$0.off] as [String: Any] }
            reply((service.map { [$0] } ?? []) + scripts, nil)
        case "service open", "service on", "service off":   // the user's alone, like the rest of what only the Settings window may do
            guard Paths.isScratch || message.webView === settingsWindow?.contentView else { reply(nil, "only in the Settings window"); return }
            guard let r = PageReports.reporter else { reply(nil, "no service"); return }
            if cmd == "service open" { r.open() } else { r.isOn = cmd == "service on" }
            reply(true, nil)
        case "website data", "website data remove", "default browser", "sync erase":
            // The user's own cookies and the Mac's own setting: only the Settings window, which `toque` cannot
            // reach. A scratch instance has made-up cookies in a store of its own, so there a tab may too (tests).
            let testing = Profiles.scratchIdentifier != nil && cmd != "default browser"
            guard testing || message.webView === settingsWindow?.contentView else { reply(nil, "only in the Settings window"); return }
            if cmd == "default browser" { DefaultBrowser.set { reply(DefaultBrowser.isToque, nil) }; return }
            if cmd == "sync erase" { Task { do { try await Syncer.shared.erase(); reply(true, nil) } catch { reply(nil, "\(error)") } }; return }
            Task {
                if cmd == "website data remove" {
                    guard let site = args[0], !site.isEmpty else { reply(nil, "no site"); return }
                    await WebsiteData.remove(site)
                }
                reply(await WebsiteData.sites(), nil)
            }
        case "settings open":
            NSWorkspace.shared.open(Paths.settings)
            reply(true, nil)
        case "settings write":
            do {
                guard let text = args[0] else { throw CoreError("no text") }
                try Settings.writeFile(text, base: args.options["base"], fromGUI: message.webView === settingsWindow?.contentView)
                Browser.shared.changed(["settings"])
                reply(true, nil)
            } catch { reply(nil, "\(error)") }
        case "update":   // the start page's line; "open" only ever opens the repository's own page
            if args[0] == "open" { Updates.open(beside: tab) }
            reply(["worthSaying": Updates.worthSaying as Any? ?? NSNull()], nil)
        case "claude stop":   // the page's button. Ending it takes the user's own click or key a moment ago: a script Claude left in the page has none.
            if let v = args[0] {
                guard v == "on" || tab.map({ $0.window.isShown && Date().timeIntervalSince($0.lastRealInput) < 1.5 }) == true else { reply(nil, "only the user ends this"); return }
                Browser.shared.stopClaude(v == "on")
            }
            reply(["on": AgentStop.on], nil)
        case "context":
            reply(["settingsWindow": message.webView === settingsWindow?.contentView], nil)
        case "settings set":
            do {
                guard let key = args[0] else { throw CoreError("no key") }
                // Login settings change only in the Settings window, which `toque` cannot reach
                // (it drives tabs), not in a browser://settings tab.
                let v = try Settings.set(key, args[1], fromGUI: message.webView === settingsWindow?.contentView)
                Browser.shared.changed(["settings"])
                reply([key: v ?? NSNull()], nil)
            } catch { reply(nil, "\(error)") }
        case "rules add", "rules remove", "bookmarks find", "bookmarks summarize":
            // Converting rules and asking the on-device model take a moment; keep the window responsive.
            let a = args, write = CoreCommands.isWrite(cmd, args)
            Task.detached(priority: .userInitiated) {
                let result = Result { try CoreCommands.run(cmd, a, store: Store()).json }
                await MainActor.run {
                    switch result {
                    case .success(let j): if write { Browser.shared.changed(CoreCommands.topics(cmd)) }; reply(j, nil)
                    case .failure(let e): reply(nil, "\(e)")
                    }
                }
            }
        default:
            guard let info = Catalogue.commands.first(where: { $0.name == cmd }), !info.live else { reply(nil, "not available to pages: \(cmd)"); return }
            do {
                let r = try CoreCommands.run(cmd, args, store: Browser.shared.store)
                // Only real writes: a page that rereads on a change would otherwise loop.
                if info.writes && CoreCommands.isWrite(cmd, args) { Browser.shared.changed(CoreCommands.topics(cmd)) }
                reply(r.json, nil)
            } catch { reply(nil, "\(error)") }
        }
    }

    /// Reloads browser://look.css in open browser:// pages, the settings window and the palette.
    func refreshLook() {
        let js = "document.querySelectorAll('link[data-look]').forEach((l) => { l.href = 'look.css?' + Date.now(); });"
        var views = Browser.shared.tabs.values.filter { $0.webView.url?.scheme == "browser" }.map(\.webView)
        if let v = settingsWindow?.contentView as? WKWebView { views.append(v) }
        if let v = Palette.shared.webView { views.append(v) }
        for v in views { v.evaluateJavaScript(js) { _, _ in } }
    }

    /// Tells open browser:// pages that data changed, so they redraw.
    func notify(_ topics: [String]) {
        let js = "window.onBrowserChanged && window.onBrowserChanged(\(JSON.string(topics, pretty: false)));"
        for t in Browser.shared.tabs.values where t.webView.url?.scheme == "browser" {
            t.webView.evaluateJavaScript(js) { _, _ in }
        }
        if let w = settingsWindow, let v = w.contentView as? WKWebView { v.evaluateJavaScript(js) { _, _ in } }
    }

    /// Settings in a window of its own (⌘,), like any Mac app.
    /// `category` opens it there ("Keyboard").
    func showSettings(_ category: String? = nil) {
        let page = URL(string: "browser://settings" + (category.map { "#" + $0 } ?? ""))!
        if let w = settingsWindow {
            if category != nil { (w.contentView as? WKWebView)?.load(URLRequest(url: page)) }
            else { (w.contentView as? WKWebView)?.evaluateJavaScript("window.onSettingsShown && window.onSettingsShown()") { _, _ in } }
            w.makeKeyAndOrderFront(nil); NSApp.activate(); return
        }
        let config = Tab.makeConfiguration()
        let view = WKWebView(frame: .zero, configuration: config)
        let ucc = config.userContentController
        ucc.addScriptMessageHandler(Browser.shared.content, contentWorld: Browser.shared.content.pagesWorld, name: "browser")
        ucc.addUserScript(WKUserScript(source: Browser.shared.content.pagesRelay, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: true, in: Browser.shared.content.pagesWorld))
        // App Kit's preferences window: 780×580 (at least 620×420), the page under a see-through title bar.
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Settings"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.contentMinSize = NSSize(width: 620, height: 420)
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.center()
        view.load(URLRequest(url: page))
        settingsWindow = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    static func errorPage(message: String, url: String) -> String {
        let esc = { (s: String) in s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        return """
        <!doctype html><meta charset="utf-8"><title>Can't open page</title>
        <style>
          :root { color-scheme: light dark; }
          body { font: 15px -apple-system, sans-serif; display: grid; place-items: center; height: 90vh; margin: 0; color: #555; }
          @media (prefers-color-scheme: dark) { body { color: #aaa; background: #1c1d20; } }
          div { max-width: 520px; text-align: center; } h1 { font-size: 22px; color: inherit; } code { word-break: break-all; }
        </style>
        <div><h1>Can't open this page</h1><p>\(esc(message))</p><p><code>\(esc(url))</code></p></div>
        """
    }
}
