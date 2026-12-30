import BrowserCore
import SwiftUI
import WebKit

// One tab: a WKWebView, made when first needed and put away when many others have been used since.

@MainActor @Observable
final class PhoneTab: NSObject, Identifiable {
    let id: UUID
    let isPrivate: Bool
    var url: URL?
    var title = ""
    var progress = 0.0
    var loading = false
    var canGoBack = false
    var canGoForward = false
    var secure = false
    var reader = false
    var picture: UIImage?
    /// When its page was last made again from nothing.
    @ObservationIgnored var woken: Date?
    var failure: (url: URL, text: String)?
    /// The bar shrinks while reading down a page.
    var small = false
    /// Questions a page asks.
    var question: Question?
    var web: WKWebView?
    /// A private tab's own choices for the site it is on; never written down.
    @ObservationIgnored var own: [String: String] = [:]
    @ObservationIgnored var used = Date()
    @ObservationIgnored var opener: UUID?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    @ObservationIgnored private var cleaned: URL?
    /// The site WebKit may be asking about, because it has only http.
    @ObservationIgnored private var asksHTTP: String?
    /// The site of the last such warning, until WebKit has said what stopped its https page (as on the Mac, Tab.swift).
    @ObservationIgnored private var heldHTTP: String?
    func warningCame() { heldHTTP = asksHTTP }
    var notSecure: Bool { url?.scheme == "http" && !PlainHTTP.isThisMac(url?.host() ?? "") }
    @ObservationIgnored private var scrolledFrom = 0.0
    /// The site Screen Time has covered in this web view. Its cover can stay on when the page goes elsewhere, so the
    /// next site gets a web view of its own (`uncover`).
    @ObservationIgnored private var covered: String?

    struct Question: Identifiable {
        enum Kind { case alert, confirm, prompt(String), login, app(URL) }
        let id = UUID(), kind: Kind, from: String, text: String
        let answer: (String?, String) -> Void   // nil for no; the text, or name and password
    }

    init(id: UUID = UUID(), isPrivate: Bool = false) { self.id = id; self.isPrivate = isPrivate }

    var host: String? { url?.host()?.lowercased() }
    /// The site as people say it.
    var site: String { host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "" }
    var busy: Bool { loading || web?.cameraCaptureState != WKMediaCaptureState.none || web?.microphoneCaptureState != WKMediaCaptureState.none }

    // MARK: The web view

    func make(_ given: WKWebViewConfiguration? = nil) {
        guard web == nil else { return }
        assert(UIApplication.value(forKey: "sharedApplication") != nil, "a web view made before the app has started: see Launch")
        let c = given ?? WKWebViewConfiguration()
        if given == nil { c.websiteDataStore = Phone.shared.dataStore(isPrivate: isPrivate) }
        else { c.userContentController = WKUserContentController() }   // a pop-up's is its opener's
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.applicationNameForUserAgent = "Version/\(UIDevice.current.systemVersion) Mobile/15E148 Safari/604.1"
        c.mediaTypesRequiringUserActionForPlayback = ["click": .all, "allow": []][Settings.string("autoplay")] ?? .audio
        c.preferences.isElementFullscreenEnabled = true
        Phone.shared.content.attach(c.userContentController)
        let w = PageWeb(frame: UIScreen.main.bounds, configuration: c)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.isFindInteractionEnabled = true
        w.scrollView.delegate = self
        w.scrollView.keyboardDismissMode = .interactive
        #if DEBUG
        w.isInspectable = true
        #endif
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self, weak pull] _ in self?.reload(); pull?.endRefreshing() }, for: .valueChanged)
        w.scrollView.refreshControl = pull
        web = w
        watching = [
            w.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { if let t = w.title, !t.isEmpty { self?.title = t } } },
            w.observe(\.estimatedProgress) { [weak self] w, _ in MainActor.assumeIsolated { self?.progress = w.estimatedProgress } },
            w.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
            w.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            w.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
            w.observe(\.hasOnlySecureContent) { [weak self] w, _ in MainActor.assumeIsolated { self?.secure = w.hasOnlySecureContent } },
            w.observe(\.isBlockedByScreenTime) { [weak self] w, _ in MainActor.assumeIsolated { if w.isBlockedByScreenTime { self?.covered = w.url?.host() ?? "" } } },
            // Pages that change address without loading (most web apps).
            w.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { if let u = w.url, self?.failure == nil, u.scheme != "about" { self?.url = u } } },
        ]
    }

    /// Makes the page live again: where it was, with its back and forward, if that was kept.
    func wake() {
        guard web == nil, let url else { return }
        make()
        woken = Date()
        let f = Phone.stateFile(id)
        if !isPrivate, let d = try? Data(contentsOf: f) { web!.interactionState = d }
        if web!.url == nil { web!.load(URLRequest(url: url)) }
    }

    func keepState() {
        guard !isPrivate, let d = web?.interactionState as? Data else { return }
        try? d.write(to: Phone.stateFile(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func sleep() { keepState(); end() }

    func end() {
        watching = []
        question?.answer(nil, "")
        question = nil
        web?.stopLoading()
        web?.navigationDelegate = nil; web?.uiDelegate = nil; web?.scrollView.delegate = nil
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.removeFromSuperview()
        web = nil
        covered = nil
        loading = false
    }

    /// A new web view with the same back and forward, if Screen Time has covered this one. Nothing gets round
    /// Screen Time by it: the new one asks about every page itself.
    func uncover() {
        guard covered != nil, let state = web?.interactionState else { return }
        end()
        make()
        web!.interactionState = state
    }

    /// A picture for the tab screen: a copy of what is on the screen. (WebKit's own `takeSnapshot` moves the
    /// live page under the clock for a frame.)
    func snap() {
        // Behind the tab view the page has no room for the clock, and its picture would be that much off.
        guard let web, let window = web.window, !web.isHidden, web.safeAreaInsets.top == window.safeAreaInsets.top, url != nil, web.bounds.width > 0 else { return }
        let f = UIGraphicsImageRendererFormat()
        f.scale = 2; f.opaque = true
        let size = CGSize(width: 400, height: 400 * web.bounds.height / web.bounds.width)
        var drawn = false
        let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in drawn = web.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false) }
        guard drawn, !Self.blank(image) else { return }
        picture = image
        guard !isPrivate else { return }
        let file = URL(fileURLWithPath: Phone.stateFile(id).path + ".jpg")
        Task.detached(priority: .utility) { try? image.jpegData(compressionQuality: 0.6)?.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    /// One colour all over, but for a shade at the top and bottom: a page that has not drawn yet. The tab keeps the picture it had.
    private static func blank(_ image: UIImage) -> Bool {
        var px = [UInt8](repeating: 0, count: 16 * 16 * 4)
        guard let cg = image.cgImage,
              let c = CGContext(data: &px, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        return (0..<3).allSatisfy { ch in
            let v = stride(from: 2 * 64 + ch, to: 14 * 64, by: 4).map { px[$0] }
            return v.max()! - v.min()! < 4
        }
    }

    // MARK: Going places

    func load(_ u: URL) {
        uncover()
        failure = nil; url = u; small = false
        make()
        web!.load(URLRequest(url: u))
    }

    func reload() {
        if let f = failure { load(f.url) } else if web?.url == nil, let url { load(url) } else { web?.reload() }
    }

    func back() { if failure != nil { failure = nil; url = web?.url } else { uncover(); web?.goBack() } }

    // MARK: Reader

    private static let readability = (try? String(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("vendor/readability/Readability.js"), encoding: .utf8)) ?? ""
    private static let readerWorld = WKContentWorld.world(name: "reader")

    func toggleReader() {
        Task {
            let dark = Phone.shared.content.darkOn(self)
            let r = try? await web?.callAsyncJavaScript(Self.readability + "\n" + PageScripts.reader, arguments: ["dark": dark], in: nil, contentWorld: Self.readerWorld) as? String
            reader = r == "open"
            if r == "none" || r == nil { Phone.shared.message = "There is no article to read on this page." }
        }
    }

    func articleText() async -> String? {
        let js = "const a = new Readability(document.cloneNode(true), { charThreshold: 300 }).parse(); return a && a.textContent || null;"
        return try? await web?.callAsyncJavaScript(Self.readability + "\n" + js, arguments: [:], in: nil, contentWorld: Self.readerWorld) as? String
    }

    /// Text size, the site's own.
    func zoom(by step: Double) {
        let now = (Phone.shared.site(host ?? "", "zoom", in: self) as? NSNumber)?.doubleValue ?? own["zoom"].flatMap(Double.init) ?? 100
        let to = step == 0 ? 100 : min(300, max(50, now + step))
        Phone.shared.setSite(self, "zoom", to == 100 ? nil : "\(Int(to))")
        applyZoom()
    }

    var zoomLevel: Int { _ = Phone.shared.changes; return Int(((host.flatMap { Phone.shared.site($0, "zoom", in: self) }).flatMap { ($0 as? NSNumber)?.doubleValue ?? Double("\($0)") }) ?? 100) }
    func applyZoom() { web?.pageZoom = Double(zoomLevel) / 100 }
}

/// The web view, which keeps every page below the clock and beside the camera. WebKit does that by itself but for a page
/// that asks for the whole screen (`viewport-fit=cover`, as Google's results do), which would lie under the clock;
/// Safari keeps that one below it too. It takes both: where the page is laid out, and how far it scrolls.
final class PageWeb: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        scrollView.contentInsetAdjustmentBehavior = .always
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    static func isWarning(_ v: UIView) -> Bool { NSStringFromClass(type(of: v)).contains("WarningView") }
    override func didAddSubview(_ v: UIView) {
        super.didAddSubview(v)
        if PageWeb.isWarning(v) { (navigationDelegate as? PhoneTab)?.warningCame() }
    }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); clearClock() }
    override func didMoveToWindow() { super.didMoveToWindow(); clearClock() }
    private func clearClock() {
        // The window's, because behind the tab view the page's own is nothing for a while.
        guard let s = window?.safeAreaInsets else { return }
        let to = UIEdgeInsets(top: s.top, left: s.left, bottom: 0, right: s.right)
        if obscuredContentInsets != to { obscuredContentInsets = to }
    }
}

// MARK: - Navigation

extension PhoneTab: WKNavigationDelegate {
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, preferences p: WKWebpagePreferences,
                 decisionHandler done: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let phone = Phone.shared
        guard let u = action.request.url, let scheme = u.scheme?.lowercased() else { done(.allow, p); return }
        if action.shouldPerformDownload { done(.download, p); return }
        let main = action.targetFrame?.isMainFrame ?? false
        guard ["http", "https", "about", "data", "blob", "file"].contains(scheme) else {
            // Another app's address: from the page itself or a tap, and asked first.
            done(.cancel, p)
            if main || action.navigationType == .linkActivated { offer(app: u) }
            return
        }
        let pageHost = (main ? u.host() : w.url?.host())?.lowercased() ?? ""
        let site = { (k: String) in phone.site(pageHost, k, in: self) as? String }
        // A site that has only http: WebKit's warning first, and a yes there is kept (as on the Mac, Tab.swift).
        let to = u.host()?.lowercased() ?? ""
        let allowed = main && site("http") == "allow", asks = main && !to.isEmpty && !PlainHTTP.isLocal(to) && !allowed
        p.preferredHTTPSNavigationPolicy = allowed || !Settings.bool("links.preferHTTPS") ? .keepAsRequested : asks ? .userMediatedFallbackToHTTP : .automaticFallbackToHTTP
        if main { asksHTTP = asks && Settings.bool("links.preferHTTPS") ? to : nil }
        p.allowsContentJavaScript = site("javascript") != "off"
        p.preferredContentMode = site("version") == "desktop" ? .desktop : .mobile
        if #available(iOS 27.0, *) { p.globalPrivacyControlEnabled = site("gpc").map { $0 == "on" } ?? Settings.bool("privacy.globalPrivacyControl") }
        if main {
            if action.navigationType != .backForward, (action.request.httpMethod ?? "GET") == "GET", ["http", "https"].contains(scheme),
               let c = phone.content.clean(u, from: action.sourceFrame.request.url), c != cleaned {
                cleaned = c
                done(.cancel, p)
                w.load(URLRequest(url: c))
                return
            }
            if pageHost != host, isPrivate { own = [:] }
            phone.content.prepare(self, w, for: u)
        }
        done(.allow, p)
    }

    private func offer(app u: URL) {
        guard UIApplication.shared.canOpenURL(u) || ["mailto", "tel", "sms", "facetime", "itms-apps", "maps"].contains(u.scheme ?? "") else { return }
        ask(.app(u), "This page wants to open another app.") { yes, _ in if yes != nil { UIApplication.shared.open(u) } }
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler done: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let kind = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        done(!r.canShowMIMEType || (r.isForMainFrame && kind.hasPrefix("attachment")) ? .download : .allow)
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { Phone.shared.downloads.take(d) }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { Phone.shared.downloads.take(d) }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        failure = nil; cleaned = nil; reader = false; small = false
        url = w.url
        if let h = asksHTTP, heldHTTP == h, w.url?.scheme == "http", w.url?.host()?.lowercased() == h { heldHTTP = nil; Phone.shared.setSite(self, "http", "allow") }
        asksHTTP = nil
        title = w.title ?? ""
        applyZoom()
        // Gone from a covered site by a swipe or the page's own doing: once WebKit is done with this.
        if let c = covered, c != w.url?.host() { DispatchQueue.main.async { [weak self] in if self?.web === w { self?.uncover() } } }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if !isPrivate { Phone.shared.saveSoon(); Icons.shared.learn(w) }
        if !isPrivate, let u = w.url, ["http", "https"].contains(u.scheme ?? "") { try? Phone.shared.store.addVisit(url: u.absoluteString, title: w.title ?? "", actor: Person.id) }
        PageReports.visited(w.url, isPrivate: isPrivate, now: { [weak w] in (w?.url, w?.title) }) { [weak w] in
            guard let w, w.window != nil else { return nil }
            return try? await w.takeSnapshot(configuration: nil).jpegData(compressionQuality: 0.5)
        }
        if Phone.shared.selected == id { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.snap() } }
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        let e = e as NSError
        // What stopped the https page behind a warning, told when the warning goes: Go Back, or another page.
        if let h = heldHTTP, let u = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL, u.scheme == "https", u.host()?.lowercased() == h {
            DispatchQueue.main.async {
                guard !w.isLoading, !w.subviews.contains(where: PageWeb.isWarning) else { return }
                self.heldHTTP = nil
                if self.asksHTTP == h { self.asksHTTP = nil; self.url = w.url; self.title = w.title ?? "" }
            }
            return
        }
        // Stopped, or gone on as a download or to another address.
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && [102, 204].contains(e.code)) {
            if w.url != nil { url = w.url }
            return
        }
        guard let u = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url else { return }
        failure = (u, e.localizedDescription); url = u
    }

    /// The page's process ended (iOS takes back memory): shown again when looked at.
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        if Phone.shared.selected == id { w.reload() } else { sleep() }
    }

    func webView(_ w: WKWebView, respondTo c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(c.protectionSpace.authenticationMethod), c.previousFailureCount < 3 else { return (.performDefaultHandling, nil) }
        return await withCheckedContinuation { k in
            ask(.login, "\(c.protectionSpace.host) asks for a name and password.") { name, password in
                k.resume(returning: name.map { (.useCredential, URLCredential(user: $0, password: password, persistence: .forSession)) } ?? (.cancelAuthenticationChallenge, nil))
            }
        }
    }
}

// MARK: - What pages ask of the window

extension PhoneTab: WKUIDelegate {
    func ask(_ kind: Question.Kind, _ text: String, _ answer: @escaping (String?, String) -> Void) {
        question?.answer(nil, "")   // one at a time: WebKit must have an answer to each
        question = Question(kind: kind, from: site, text: text, answer: answer)
    }

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let allowed = a.navigationType == .linkActivated || (host.flatMap { Phone.shared.site($0, "popups", in: self) } as? String) != "block"
        guard allowed else { return nil }
        let t = Phone.shared.newTab(isPrivate: isPrivate, after: self, configuration: c)
        t.url = a.request.url
        if let u = a.request.url { Phone.shared.content.prepare(t, t.web!, for: u) }
        return t.web
    }

    func webViewDidClose(_ w: WKWebView) { Phone.shared.close(self) }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async {
        await withCheckedContinuation { k in ask(.alert, m) { _, _ in k.resume() } }
    }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { k in ask(.confirm, m) { yes, _ in k.resume(returning: yes != nil) } }
    }
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText d: String?, initiatedByFrame f: WKFrameInfo) async -> String? {
        await withCheckedContinuation { k in ask(.prompt(d ?? ""), m) { text, _ in k.resume(returning: text) } }
    }

    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let keys = type == .camera ? ["camera"] : type == .microphone ? ["microphone"] : ["camera", "microphone"]
        let said = keys.map { Phone.shared.site(o.host.lowercased(), $0, in: self) as? String }
        decisionHandler(said.contains("deny") ? .deny : said.allSatisfy { $0 == "allow" } ? .grant : .prompt)
    }

    /// A long press on a link.
    func webView(_ w: WKWebView, contextMenuConfigurationFor e: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let link = e.linkURL, ["http", "https"].contains(link.scheme?.lowercased() ?? "") else { return nil }
        let phone = Phone.shared
        let clean = phone.content.clean(link, from: url) ?? link
        func item(_ t: String, _ s: String, _ f: @escaping () -> Void) -> UIAction { UIAction(title: t, image: UIImage(systemName: s)) { _ in f() } }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: clean.absoluteString, children: [
                item("Open in New Tab", "plus.square.on.square") { phone.newTab(clean, isPrivate: self.isPrivate, after: self) },
                item("Open in Background", "square.on.square.dashed") { phone.newTab(clean, isPrivate: self.isPrivate, select: false, after: self) },
                item("Open in Private Tab", "hand.raised") { phone.newTab(clean, isPrivate: true) },
                item("Add Bookmark", "bookmark") { _ = try? phone.store.addBookmark(url: clean.absoluteString, title: "", actor: Person.id); phone.changes += 1 },
                item("Copy Link", "doc.on.doc") { UIPasteboard.general.url = clean },
                item("Share…", "square.and.arrow.up") { Share.show([clean]) },
            ])
        }
    }
}

extension PhoneTab: UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_ s: UIScrollView) { scrolledFrom = s.contentOffset.y }
    func scrollViewDidScroll(_ s: UIScrollView) {
        guard s.isDragging else { return }
        let y = s.contentOffset.y, top = -s.adjustedContentInset.top
        let want = y <= top + 10 ? false : y - scrolledFrom > 40 ? true : scrolledFrom - y > 40 ? false : small
        if want != small { withAnimation(.snappy(duration: 0.25)) { small = want } }
    }
    func scrollViewShouldScrollToTop(_ s: UIScrollView) -> Bool { small = false; return true }
}

enum Share {
    @MainActor static func show(_ items: [Any]) {
        guard var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        while let p = top.presentedViewController { top = p }
        top.present(UIActivityViewController(activityItems: items, applicationActivities: nil), animated: true)
    }
}
