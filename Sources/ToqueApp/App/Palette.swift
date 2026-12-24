import AppKit
import BrowserCore
import WebKit

// The command palette (⌘K): App Kit's palette part (Resources/vendor/palette, vendored from App
// Kit), run in browser://palette inside a see-through panel laid over the window. Its commands are
// the window's command table (UICommands), so the palette, the menus, the keys and
// `toque ui run` stay one list. It also finds open tabs, bookmarks and history.
//
// The panel and its page are made once and kept, so ⌘K opens at once after the first time. The
// page tells the app when the palette closes; the app then puts the window back in front and runs
// the chosen command on the tab the palette was opened over. Only this panel's page may run
// commands through the bridge (a browser://palette tab cannot).

final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class Palette: NSObject, NSWindowDelegate {
    static let shared = Palette()

    private var panel: PalettePanel?
    private(set) var webView: WKWebView?
    private weak var tab: Tab?
    private var ready = false
    private var queued: [String] = []
    private(set) var isOpen = false

    /// Makes the panel and loads the page ahead of the first ⌘K.
    func prepare() {
        guard panel == nil else { return }
        let config = Tab.makeConfiguration()
        let content = Browser.shared.content
        config.userContentController.addScriptMessageHandler(content, contentWorld: content.pagesWorld, name: "browser")
        config.userContentController.addUserScript(WKUserScript(source: content.pagesRelay, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: content.pagesWorld))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        let p = PalettePanel(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = true
        p.contentView = view
        p.delegate = self
        panel = p
        webView = view
        applyLook(Look.nsAppearance)
        view.load(URLRequest(url: URL(string: "browser://palette")!))
    }

    func toggle(over t: Tab?) {
        if isOpen { close() } else { open(over: t) }
    }

    /// Opens over `t`'s window, with `query` typed or straight into `command`'s question.
    func open(over t: Tab?, query: String? = nil, command: String? = nil) {
        guard let t = t ?? Browser.shared.frontTab else { NSSound.beep(); return }
        prepare()
        guard let panel, let webView else { return }
        tab = t
        isOpen = true
        if !t.window.isShown { Browser.shared.reveal(t) }
        panel.setFrame(t.window.frame, display: false)
        if panel.parent !== t.window {
            panel.parent?.removeChildWindow(panel)
            t.window.addChildWindow(panel, ordered: .above)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
        // What the page shows now (the reader closed with Esc, a video playing), if it says so soon.
        Task {
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await t.askPageState() }
                g.addTask { try? await Task.sleep(for: .milliseconds(60)) }
                await g.next()
                g.cancelAll()
            }
            guard self.isOpen, self.tab === t else { return }
            self.send("window.toque.open(\(JSON.string(self.payload(for: t, query: query, command: command), pretty: false)))")
        }
    }

    /// Closes it from the app (the page closes itself on Esc, ⌘K or a click outside).
    func close() {
        guard isOpen else { return }
        send("window.toque.close()")
        closed()
    }

    /// The palette has closed: hide the panel and give the window back its focus.
    func closed() {
        guard isOpen else { return }
        isOpen = false
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        if NSApp.isActive, let t = tab, t.window.isShown { t.window.makeKeyAndOrderFront(nil) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking another window or app closes it, as a sheet-less overlay should.
        if isOpen { close() }
    }

    // MARK: From the page

    func pageReady() {
        ready = true
        for js in queued { webView?.evaluateJavaScript(js) { _, _ in } }
        queued = []
    }

    /// Runs a chosen command on the tab the palette was opened over, after it has closed.
    func run(_ id: String, value: String?) throws {
        let t = tab
        closed()
        Look.previewing = [:]   // chosen now, no longer a preview, which would win over the setting
        try UICommands.run(id, tab: t, value: value, byUser: true)
    }

    /// Shows a choice on the page while it is being chosen, without saving it: a dark-page level,
    /// or how the start page looks.
    func preview(_ key: String, _ value: String?) {
        guard let t = tab else { return }
        if key.hasPrefix("look.") {
            Look.previewing[key] = value
            Look.apply()
        } else if key.hasPrefix("dark.") {
            Browser.shared.content.previewDark(t, key: key, value: value.flatMap(Double.init))
        } else if t.isStartPage {
            t.webView.evaluateJavaScript("window.toquePreview && toquePreview(...\(JSON.string([key, value ?? ""], pretty: false)))") { _, _ in }
        }
    }

    func endPreview() {
        if !Look.previewing.isEmpty { Look.previewing = [:]; Look.apply() }
        guard let t = tab else { return }
        Browser.shared.content.refresh(t)
        if t.isStartPage { t.webView.evaluateJavaScript("window.toquePreview && toquePreview(null)") { _, _ in } }
    }

    func selectTab(_ id: Int) {
        closed()
        guard let t = Browser.shared.tabs[id] else { return }
        Browser.shared.reveal(t)
    }

    func open(_ url: String) {
        let t = tab
        closed()
        guard let u = Settings.resolve(url) else { return }
        if let t { t.load(u) } else { Browser.shared.newWindow(url: u, show: true) }
    }

    /// The headings on the page the palette is over, for its `@` rows (hopper#480): level and text,
    /// the elements kept in Claude's script world for `goToHeading`.
    func headings() async -> [[String: Any]] {
        guard let t = tab else { return [] }
        let r = try? await t.webView.callAsyncJavaScript("""
            const hs = [...document.querySelectorAll('h1, h2, h3, h4, h5, h6, [role=heading]')]
              .filter((h) => h.getClientRects().length && h.innerText.trim());
            window.__toqueHeadings = hs;
            return hs.map((h, i) => ({ n: i, level: +(/^H\\d$/.test(h.tagName) ? h.tagName[1] : h.getAttribute('aria-level') || 2),
                                       text: h.innerText.trim().replace(/\\s+/g, ' ').slice(0, 120) }));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        return r as? [[String: Any]] ?? []
    }

    /// Scrolls the page to heading `n` of the last `headings()`.
    func goToHeading(_ n: Int) {
        let t = tab
        closed()
        t?.webView.callAsyncJavaScript("const h = (window.__toqueHeadings || [])[n]; if (h && h.isConnected) h.scrollIntoView({ block: 'start' });",
                                       arguments: ["n": n], in: nil, in: .defaultClient) { _ in }
    }

    func applyLook(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
        webView?.appearance = appearance
    }

    /// What the palette lists for a query, without showing it (`toque ui palette QUERY`).
    func list(_ query: String, over t: Tab?) async throws -> [[String: Any]] {
        prepare()
        for _ in 0..<100 where !ready { try await Task.sleep(for: .milliseconds(50)) }
        guard ready, let webView else { throw CoreError("the palette page did not load") }
        if !isOpen { tab = t }   // the tab its @ headings come from
        await t?.askPageState()
        let p = JSON.string(payload(for: t, query: query, command: nil), pretty: false)
        let r = try await webView.callAsyncJavaScript("return await window.toque.list(\(p));", arguments: [:], contentWorld: .page)
        return r as? [[String: Any]] ?? []
    }

    // MARK: Helpers

    private func send(_ js: String) {
        if ready { webView?.evaluateJavaScript(js) { _, _ in } } else { queued.append(js) }
    }

    /// The commands (with their keys and questions) and the tabs, for this tab.
    private func payload(for t: Tab?, query: String?, command: String?) -> [String: Any] {
        let overrides = UICommands.keyOverrides
        let commands: [[String: Any]] = UICommands.all.filter { $0.menu != "Hidden" && $0.id != "palette.show" && $0.applies(t) }.map { c in
            var d: [String: Any] = ["id": c.id, "label": c.title?(t) ?? c.label, "section": c.menu == "App" ? "Toque" : c.menu,
                                    "hint": UICommands.keyLabel(overrides[c.id] ?? c.key), "aliases": c.aliases]
            if let p = c.prompt { d["prompt"] = p(t) }
            return d
        }
        // The user's tabs: the ones in windows on screen (Claude's hidden windows are left out).
        let tabs: [[String: Any]] = Browser.shared.windows.filter { $0.contains { $0.window.isShown } }.flatMap { $0 }
            .map { ["id": $0.id, "title": $0.webView.title ?? "", "url": $0.webView.url?.absoluteString ?? "", "here": $0.id == t?.id] }
        var out: [String: Any] = ["commands": commands, "tabs": tabs, "host": t?.webView.url?.host() ?? ""]
        if let query { out["query"] = query }
        if let command { out["command"] = command }
        return out
    }
}

