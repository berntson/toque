import AppKit
import BrowserCore
import WebKit

// One tab: an NSWindow (tabbed with its siblings by AppKit) holding a toolbar, a find bar and a
// WKWebView. It records history, applies per-site settings, and answers WebKit's questions about
// pop-ups, dialogs, uploads, downloads and permissions.

/// Toque says it is the Safari that ships with this Mac's WebKit, so what it claims and what its
/// engine can do agree.
let safariUserAgentSuffix: String = {
    let plist = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
    let version = (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? "26.0"
    return "Version/\(version) Safari/605.1.15"
}()

/// What Safari on an iPhone of the same version says, for a site set to its mobile version. Apple froze the rest.
let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) "
    + safariUserAgentSuffix.replacingOccurrences(of: " Safari/605.1.15", with: " Mobile/15E148 Safari/604.1")

/// Under its own name, for a site or a user who wants that (`safari off`, `privacy.looksLike`): Safari's, which sites read the
/// engine from, with Toque's after it, as other browsers made with WebKit do.
@MainActor let ownUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) " + safariUserAgentSuffix + " \(Brand.name)/\(Updates.current)"

@MainActor
final class Tab: NSObject, NSWindowDelegate, NSToolbarDelegate, WKNavigationDelegate, WKUIDelegate {
    private(set) var id = 0
    private var keepsFrame = false
    let window: NSWindow
    let webView: WKWebView
    let address = AddressField()
    lazy var addressBox = AddressBox(field: address)
    /// With `address.bar` off: the floating box the address box moves into on ⌘L (OpenBox.swift).
    var openBox: OpenBox?
    var openBoxShade: NSView?
    var openBoxEndObserver: NSObjectProtocol?
    let findBar = FindBar()
    /// The bar behind the toolbar in the flat and clear looks, and Safari's capsule (WindowLook.swift).
    let lookBar = LookBar()
    /// Where the window was before `toque peek` moved it.
    var peekFrom: NSRect?
    /// The page's top inset is ours, not WebKit's (WindowLook.insetPage).
    var pageInsetSet = false
    let safariField = SafariFieldModel()
    /// Safari's tab strip over AppKit's tab bar in the Safari look (SafariTabs.swift), and what tells it the tabs changed.
    var safariTabs: SafariTabBar?
    var tabGroupWatch: [NSKeyValueObservation] = []
    weak var watchedGroup: NSWindowTabGroup?
    let linkStatus = LinkStatus()
    /// Holds the web view (and the wall's note while the page is on the wall), filling it by autoresizing.
    let pageHolder = NSView()
    /// The link and image under the mouse (for the status line and the right-click menu).
    var hoveredLink: URL?
    var hoveredImage: URL?
    private var suggest: SuggestController!
    var suggestRows: [[String: Any]] { suggest.shownRows }
    /// Waits for the search engine's suggestions for what is in the address bar.
    func suggestionsSettled() async { await suggest.settled() }
    var suggestDrawing: (NSView, NSRect)? { suggest.drawing }
    var browser: Browser { .shared }

    /// Who drove the last navigation, for history: "claude" for a few seconds after an `toque` action.
    var driver = Person.id
    var driverUntil = Date.distantPast
    /// Whose tab this is (`Person.id` or "claude"), why it is open, and the Claude session that
    /// opened it, so leftover tabs can be told apart and closed. Tabs `toque` opens are Claude's
    /// unless `--for user`; `toque tab ID --for NAME --note WHY` changes either later.
    var owner = Person.id
    var note: String?
    /// Claude opened it for the user (`--for user`), and has not picked it again with `toque tab ID`:
    /// Claude's next `open` leaves it alone (hopper#2427).
    var handedOver = false
    /// Processes of this page that stopped answering scripts and when they were last asked (`Drive.call`), so the next
    /// command asks briefly first. One process, unless WebKit gives each site in the page its own.
    var unanswered: [Int32: Date] = [:]
    /// When the page's frames could last not be listed (`Drive.frames`).
    var framesStuckAt: Date?
    var pageState = PageState()
    var session: String?
    /// Where this tab's downloads go instead of the downloads folder (`toque new URL --downloads
    /// DIR`), so a tool can find its own downloads while others download at the same time.
    var downloadFolder: URL?
    /// Files `toque upload` queued for the page's next file chooser.
    var pendingUploads: [URL]? { didSet { uploadsQueued = Date() } }
    private var uploadsQueued = Date.distantPast
    /// How many of them the last file chooser took.
    var uploadsTaken = 0
    /// What an action set off elsewhere, for its report: tabs this one opened, downloads begun.
    var opened: [Int] = []
    var downloadsBegun = 0
    /// The page's waiting alert, confirm or prompt, for `toque dialog`.
    var dialog: PendingDialog?
    /// Script calls waiting on the page (`Drive.call`), told when a dialog stops it running them.
    var dialogWatchers: [UUID: (PendingDialog) -> Void] = [:]
    var signInSheet: SignInSheet?
    /// The note shown in the tab while its page is in the video wall (VideoWall.swift).
    var wallNote: WallNote?
    /// The frame holding the pinned video (nil for the page itself).
    var wallVideoFrame: WKFrameInfo?
    /// In the wall: true for the video with the sound, false for the others.
    private var wallSound: Bool?
    /// Saved logins under the login field the user clicked, and the offer to save one just used (Passwords.swift).
    var loginMenu: LoginMenu?
    var saveSheet: SaveLoginSheet?
    var strongSheet: StrongPasswordSheet?
    var pendingLogin: PendingLogin?
    /// A page's passkey request waiting on the user: a sheet, or a sign-in the login menu offers (Passkeys.swift).
    var passkeyAsk: PasskeyAsk?
    var passkeySheet: PasskeySheet?
    /// The username from an email-first sign-in's first step: (host, user, when).
    var lastLoginUser: (String, String, Date)?
    /// The last login Toque itself filled in (host, user, password): while the password manager is locked, a sign-in
    /// with this password is the saved one, and one typed by hand may not be (Passwords.swift, "submit").
    /// Forgotten after half an hour: it also stops loads whose address holds the password.
    var lastFilledLogin: (host: String, user: String, pass: String)? {
        get {
            if let f = filled, Date().timeIntervalSince(f.at) > 1800 { filled = nil }
            return filled.map { ($0.host, $0.user, $0.pass) }
        }
        set { filled = newValue.map { ($0.host, $0.user, $0.pass, Date()) } }
    }
    private var filled: (host: String, user: String, pass: String, at: Date)?
    /// A pop-up whose first page has not arrived: closed if it turns out to be a download.
    var emptyPopup = false
    /// The cleaned address this load was sent to, until a page arrives: a server that puts the
    /// tracking parameter back each time would otherwise go round for ever.
    private var cleanedTo: URL?
    private var crashes: [Date] = []
    /// The login whose password Toque just filled, for its two-factor code (OneTimeCodes.swift).
    var codeLogin: (host: String, user: String, at: Date)?
    /// The last time a click went straight to Touch ID (logins.oneClick): (host, when).
    var quickFill: (String, Date)?
    /// A username sent on its own (sign-ins that ask for the email first), offered for saving if the
    /// sign-in goes on at another site rather than asking a password here.
    var pendingUser: PendingLogin?
    /// Pages whose site said not to store them (`Cache-Control: no-store`): their text is never kept (PageText.swift).
    var notToKeep: Set<String> = []
    /// Set while a click in a code field waits for a message (MessageCodeMenu.swift); a new value ends the old wait.
    var codeWait = 0
    /// The last real mouse or key event in the page (not `toque click` or `toque key`).
    var lastRealInput = Date.distantPast
    /// The last click or key of Claude's.
    var lastMadeInput = Date.distantPast
    /// When the page that shows arrived, and its host: `host` changes as soon as another is asked for.
    var pageCame = Date.distantPast, pageHost = ""
    /// The question about a page that downloads by itself, and what waits on it (AskToSave.swift).
    var fileQuestion: (site: String, name: String?)?, fileAnswers: [@MainActor (Bool) -> Void] = []
    var askingToSave = false, refusedFiles = false
    /// Whether a click began the load on its way: its server may take any time to answer with a file.
    var loadClicked = false
    /// The login a sign-in page came up with: its password goes in at the user's first click or key (Passwords.swift).
    var firstTouch: (host: String, user: String)?
    /// Requests blocked on this page (counted by WebKit's content rules).
    var blocked: [String] = []
    var host = ""
    private var observers: [NSKeyValueObservation] = []

    var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    static let backID = NSToolbarItem.Identifier("back"), forwardID = NSToolbarItem.Identifier("forward")
    static let reloadID = NSToolbarItem.Identifier("reload"), addressID = NSToolbarItem.Identifier("address")
    static let shieldID = NSToolbarItem.Identifier("shield"), darkID = NSToolbarItem.Identifier("dark")
    static let keyID = NSToolbarItem.Identifier("key"), bookmarkID = NSToolbarItem.Identifier("bookmark")
    /// Downloads: always at the end of the toolbar, shown only while the list has something (Downloads.swift).
    static let downloadsID = NSToolbarItem.Identifier("downloads")
    /// Safari's look: + and the tab overview at the right.
    static let newTabID = NSToolbarItem.Identifier("newTab"), overviewID = NSToolbarItem.Identifier("overview")
    /// Safari's look: back and forward as one item, as Safari has them.
    static let safariNavID = NSToolbarItem.Identifier("safariNav")
    /// More of Safari's items, for the Safari look's Customize Toolbar.
    static let shareID = NSToolbarItem.Identifier("share"), startID = NSToolbarItem.Identifier("start"),
               historyID = NSToolbarItem.Identifier("history"), bookmarksID = NSToolbarItem.Identifier("bookmarks"),
               printID = NSToolbarItem.Identifier("print"), zoomID = NSToolbarItem.Identifier("zoom")

    init(configuration: WKWebViewConfiguration?, frame: NSRect? = nil) {
        let config = configuration ?? Tab.makeConfiguration()
        // Pop-ups arrive with the opener's configuration; give them their own script controller.
        if configuration != nil { config.userContentController = WKUserContentController() }
        let view = BrowserWebView(frame: .zero, configuration: config)
        webView = view
        webView.allowsBackForwardNavigationGestures = true
        // Until the first page commits, show the window's own colour, not WebKit's white.
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        webView.isInspectable = true
        window = TabWindow(contentRect: frame ?? NSRect(x: 0, y: 0, width: 1240, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        view.tab = self
        id = browser.register(self)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        browser.content.attach(self)
        Drive.attach(self)

        window.isReleasedWhenClosed = false
        window.tabbingIdentifier = "browser"
        window.tabbingMode = .preferred
        window.title = "New Tab"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.delegate = self
        keepsFrame = frame == nil && !Paths.isScratch
        if frame == nil, !Paths.isScratch { window.setFrameUsingName(Tab.frameName) }
        if frame == nil, window.frame.origin == .zero { window.center() }
        if let frame { window.setFrame(frame, display: false) }

        // The content runs under the toolbar (the page scrolls beneath it); the find bar must not, so
        // a spacer that ends where the toolbar does comes and goes with it.
        let underBars = NSView()
        // The web view sits in a plain holder that fills it by autoresizing: a page's full screen
        // (YouTube) lifts the web view out and WebKit puts it back as a plain subview with its old
        // frame, which a stack would no longer size (it came back 0px tall, hopper#2085).
        let holder = pageHolder
        webView.frame = holder.bounds
        webView.autoresizingMask = [.width, .height]
        holder.addSubview(webView)
        let stack = NSStackView(views: [underBars, findBar, holder])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.distribution = .fill   // the page takes what the bars leave, never its own idea of a height
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        findBar.isHidden = true
        let flat = underBars.heightAnchor.constraint(equalToConstant: 0)
        flat.priority = .defaultLow
        flat.isActive = true
        findBar.tab = self
        // Frosted desktop behind the web view, as in Safari: it shows through the start page
        // (start.opacity); websites and the other browser:// pages cover it.
        let glass = NSVisualEffectView()
        glass.material = .underWindowBackground
        glass.blendingMode = .behindWindow
        glass.state = .active
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.leadingAnchor), stack.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.topAnchor), stack.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        window.contentView = glass
        if let guide = window.contentLayoutGuide as? NSLayoutGuide {
            findBar.pin = underBars.bottomAnchor.constraint(equalTo: guide.topAnchor)
        }
        stack.addSubview(linkStatus)
        NSLayoutConstraint.activate([
            linkStatus.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 6),
            linkStatus.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -6),
            linkStatus.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, multiplier: 0.6),
        ])
        window.toolbar = Tab.makeToolbar(delegate: self)

        address.target = self
        address.action = #selector(go(_:))
        suggest = SuggestController(field: address, tab: self)

        observers = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.titleChanged() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshChrome() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshChrome() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshChrome() } },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshProgress() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshProgress() } },
        ]
        if webView.responds(to: NSSelectorFromString("_isPlayingAudio")) {
            webView.addObserver(self, forKeyPath: "_isPlayingAudio", options: [.new], context: nil)
            observingAudio = true
        }
        window.appearance = Look.nsAppearance
        webView.appearance = Look.nsAppearance
        if isPrivate {
            window.tabbingIdentifier = "private"
            addressBox.isPrivate = true
            address.placeholder = "Private: search or enter address"
        }
        applySettings()
        applyWindowLook()
        updateSound()
    }

    private var observingAudio = false
    /// A private window's tab: its own cookie jar that disappears with it, and no history.
    var isPrivate: Bool { !webView.configuration.websiteDataStore.isPersistent }
    /// Pinned tabs stay at the left, keep the site's name, open other sites in new tabs, and ⌘W
    /// moves on from them instead of closing.
    var pinned = false { didSet { refreshTabTitle() } }
    var favicon: NSImage? { didSet { refreshTabTitle(); refreshSafariField() } }

    /// `store`: whose cookies the tab uses; the user's own unless it is a profile's or a private window's.
    static func makeConfiguration(store: WKWebsiteDataStore = Stores.main) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.applicationNameForUserAgent = safariUserAgentSuffix
        Privacy.hideUserFonts(c)
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        Self.features(Self.wanted, on: c.preferences)
        // WebKit fixes the autoplay rule when a web view is made, so a change applies to new tabs.
        switch Settings.string("autoplay") {
        case "allow": c.mediaTypesRequiringUserActionForPlayback = []
        case "click": c.mediaTypesRequiringUserActionForPlayback = .all
        default: c.mediaTypesRequiringUserActionForPlayback = .audio
        }
        c.setURLSchemeHandler(Browser.shared.pages, forURLScheme: "browser")
        allowPictureInPicture(c)
        return c
    }

    /// WebKit features this copy of the app turns on, read once: pages with and without Site Isolation should not mix.
    /// `privacy.separateSites`, or in a scratch instance whatever `TOQUE_TEST_FEATURES` names (`None` for none).
    /// A name after `-` is turned off.
    private static let wanted: [String] = {
        if Paths.isScratch, let f = ProcessInfo.processInfo.environment["\(Brand.env)_TEST_FEATURES"] { return f.split(separator: ",").map(String.init) }
        // Animations the old way with it: in the new one a frame's animation can reach the app before its timeline has,
        // and WebKit then ends the app (RemoteLayerTreeNode::setAcceleratedEffectsAndBaseValues, seen in 626.1).
        return Settings.bool("privacy.separateSites") ? ["SiteIsolationEnabled", "-ThreadedTimeBasedAnimationsEnabled", "-ThreadedScrollDrivenAnimationsEnabled"] : []
    }()

    private static func features(_ keys: [String], on p: WKPreferences) {
        guard !keys.isEmpty else { return }
        let all = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: all), p.responds(to: set), let list = WKPreferences.perform(all)?.takeUnretainedValue() as? [NSObject] else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        for f in list {
            let key = f.value(forKey: "key") as? String ?? "", on = keys.contains(key)
            if on || keys.contains("-" + key) { unsafeBitCast(p.method(for: set), to: Fn.self)(p, set, on, f) }
        }
    }

    // MARK: Ghost (experimental)

    /// A ghost window is on screen, so WebKit treats its page as visible (animations run, the
    /// page reports "visible"), but it is fully transparent, lets clicks through, sits behind
    /// everything and stays out of ⌘` and Mission Control. The user never sees it.
    private(set) var ghost = false
    private var modeBeforeGhost: NSWindow.TabbingMode = .preferred

    /// WebKit's own switch: off, the page is not called hidden because other windows cover it
    /// (ghost windows, and the video wall, where a covered video should keep playing).
    func setOcclusionDetection(_ on: Bool) {
        let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if let m = class_getInstanceMethod(WKWebView.self, sel) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method_getImplementation(m), to: Setter.self)(webView, sel, on)
        }
    }

    func setGhost(_ on: Bool) {
        // Off: out of sight before it turns opaque (`reveal` orders it back in when it should show).
        if !on, ghost { window.orderOut(nil) }
        ghost = on
        setOcclusionDetection(!on)
        window.alphaValue = on ? 0 : 1
        window.ignoresMouseEvents = on
        window.hasShadow = !on
        window.sharingType = on ? .none : .readOnly
        if on {
            window.collectionBehavior.formUnion([.transient, .ignoresCycle])
            // Ordered in with tabbing preferred, AppKit would make it a tab of a visible window
            // (the user's): a ghost stays a window of its own.
            if window.tabbingMode != .disallowed { modeBeforeGhost = window.tabbingMode }
            window.tabbingMode = .disallowed
            window.orderBack(nil)
        } else {
            window.collectionBehavior.subtract([.transient, .ignoresCycle])
            window.tabbingMode = modeBeforeGhost
        }
        GhostKeeper.shared.refresh()
    }

    // MARK: Sound

    /// Claude's hidden windows make no sound. A tab is heard once its window has been on screen
    /// (and stays heard when minimized, hidden or behind other windows).
    private(set) var heard = false

    func updateSound() {
        if !heard {
            let group = window.tabbedWindows ?? [window]
            if group.contains(where: { $0.isShown || $0.isMiniaturized }) { heard = true }
        }
        setPageMuted(!heard || userMuted || wallSound == false)
    }

    func setWallSound(_ on: Bool?) {
        wallSound = on
        if on != nil { heard = true }
        updateSound()
    }

    /// Muted from the tab's speaker or "Mute Tab".
    private(set) var userMuted = false
    /// True while the page plays sound (WebKit's `_isPlayingAudio`, which it reports as it changes).
    var playingAudio: Bool { (webView.value(forKey: "_isPlayingAudio") as? Bool) ?? false }
    private lazy var speaker: NSButton = {
        let b = NSButton(image: NSImage(), target: self, action: #selector(toggleMute(_:)))
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.setButtonType(.momentaryChange)
        return b
    }()

    @objc func toggleMute(_ sender: Any?) {
        userMuted.toggle()
        updateSound()
        refreshSpeaker()
    }

    /// The speaker in the tab: shown while the page plays sound or is muted; click to mute.
    func refreshSpeaker() {
        guard playingAudio || userMuted else { window.tab.accessoryView = nil; return }
        speaker.image = NSImage(systemSymbolName: userMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                accessibilityDescription: userMuted ? "Unmute tab" : "Mute tab")
        speaker.toolTip = userMuted ? "Unmute this tab" : "Mute this tab"
        if window.tab.accessoryView !== speaker { window.tab.accessoryView = speaker }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        guard keyPath == "_isPlayingAudio" else { return }
        DispatchQueue.main.async { self.refreshSpeaker() }
    }

    /// WebKit's page mute (the switch Safari's tab speaker uses); not public API, so it is looked up
    /// and skipped if it is missing.
    private func setPageMuted(_ muted: Bool) {
        let sel = NSSelectorFromString("_setPageMuted:")
        guard let method = class_getInstanceMethod(WKWebView.self, sel) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, sel, muted ? 1 : 0)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard window.occlusionState.contains(.visible) else { return }
        for w in window.tabbedWindows ?? [window] { browser.tab(for: w)?.updateSound() }
        showDialogSoon()
    }

    // MARK: Navigation

    /// The navigation `toque` is waiting for; cleared when it finishes or fails.
    var awaited: WKNavigation?
    /// The last navigation whose page arrived, and whether another is on its way (between a
    /// navigation's start and its page's arrival): what `Live.settle` and `react` watch.
    var committed: WKNavigation?
    var leaving = false

    /// The address `load` last asked for: a failed lookup's error carries no address of its own.
    private var requested: String?

    func load(_ url: URL) {
        requested = url.absoluteString
        loadError = nil
        if url.isFileURL {
            awaited = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            awaited = webView.load(URLRequest(url: url))
        }
        if !url.absoluteString.hasPrefix("browser://start") { address.full = url.absoluteString }
    }

    /// Shows a page again as it was (session restore, relaunch, Reopen Closed Tab): its history if
    /// kept. A page that had failed to load is no part of that history, so it is asked for after.
    func comeBack(url: String?, state: Data?, failed: Bool) {
        let url = url.flatMap(URL.init(string:))
        guard let state else { if let url { load(url) }; return }
        webView.interactionState = state
        guard failed, let url else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.load(url) }
    }

    /// The loading line along the bottom of the address bar.
    func refreshProgress() {
        addressBox.progress = webView.isLoading ? max(0.08, webView.estimatedProgress) : 0
        if safariField.loading != webView.isLoading { safariField.loading = webView.isLoading }
    }

    /// Marks the next few seconds of navigation as Claude's (for history).
    func claudeDriving() {
        driver = "claude"
        driverUntil = Date().addingTimeInterval(8)
    }

    /// A tab of Claude's that nobody can see is Claude's to drive at any time (a page restored by a relaunch).
    var currentDriver: String { Date() < driverUntil ? driver : owner == "claude" && !window.isShown ? "claude" : Person.id }

    /// An agent file this tab was kept from opening, until a command has said so.
    var stoppedAgentFile: String?
    /// Another app this hidden tab's page wanted to open, until a command has said so.
    var stoppedApp: (name: String, scheme: String, site: String)?
    /// The question about another app shows, and the kinds of address refused since the page came (OtherApps.swift).
    var askingApp = false, refusedApps: Set<String> = []
    /// The page WebKit may be asking about, because its site has only http.
    private(set) var asksHTTP: URL?
    /// The warning did show since that page was asked for: without it (a form sent to http) nobody said yes.
    private var askedHTTP = false
    /// The site of the last such warning, until WebKit has said what stopped its https page.
    private var heldHTTP: String?

    /// WebKit's warning came up over the page.
    func warningCame() {
        if let h = asksHTTP?.host()?.lowercased() { askedHTTP = true; heldHTTP = h }
        refreshChrome()
    }

    private func heldFailed(_ h: String) {
        guard warningView == nil, !webView.isLoading else { return }   // an earlier warning's
        heldHTTP = nil
        guard askedHTTP, asksHTTP?.host()?.lowercased() == h else { return }
        // Go Back: the page before is still here, if there was one.
        asksHTTP = nil
        leaving = false
        awaited = nil
        requested = nil
        if webView.url == nil { load(browser.startURL) } else { stayedHere(); refreshChrome() }
    }

    /// Whether this tab may not open `url`, a file for AI agents: Claude's tab, while Claude is the
    /// one using it. The user clicking in a shown tab of Claude's goes where they like.
    func keepsOut(_ url: URL) -> Bool {
        owner == "claude" && (!window.isShown || currentDriver == "claude") && browser.content.ignoresAgentFiles(url.host()?.lowercased() ?? "") && AgentFiles.matches(url)
    }

    /// Set by `toque duplicate` while this tab opens a copy of itself: receives the new tab.
    var duplicateInto: ((Tab) -> Void)?

    /// Records who a tab is for (`--for`, else the actor), why (`--note`) and the calling session.
    func claim(_ a: Args) {
        owner = a.owner ?? a.actor
        handedOver = a.owner == Person.id
        if let n = a.options["note"] { note = n }
        if let s = a.options["session"] { session = s }
        if let d = a.options["downloads"] { downloadFolder = URL(fileURLWithPath: (d as NSString).expandingTildeInPath) }
    }

    @objc func go(_ sender: Any?) {
        if suggest.acceptSelection() { return }
        guard let url = Settings.resolve(address.stringValue) else { return }
        navigateFromAddress(url)
    }

    func focusAddress() {
        if !Settings.bool("address.bar") { showOpenBox(); return }
        window.makeFirstResponder(address)
        address.currentEditor()?.selectAll(nil)
    }

    var isStartPage: Bool { webView.url?.absoluteString.hasPrefix("browser://start") ?? true }

    func refreshChrome() {
        address.full = warnsOfHTTP?.absoluteString ?? (isStartPage ? "" : webView.url?.absoluteString ?? "")
        address.display = addressDisplay
        (items[Tab.backID]?.view as? NSButton)?.isEnabled = webView.canGoBack
        items[Tab.backID]?.isEnabled = webView.canGoBack
        items[Tab.forwardID]?.isEnabled = webView.canGoForward
        if let nav = items[Tab.safariNavID] as? NSToolbarItemGroup, nav.subitems.count == 2 {
            nav.subitems[0].isEnabled = webView.canGoBack
            nav.subitems[1].isEnabled = webView.canGoForward
        }
        refreshSiteButtons()
        refreshBookmarkState()
        refreshSafariField()
    }

    private func titleChanged() {
        let t = webView.title ?? ""
        refreshTabTitle()
        if !isPrivate, !showsError, let url = webView.url?.absoluteString, !t.isEmpty { try? browser.store.retitle(url: url, title: t) }
    }

    /// The tab's title, with the site's icon before it (a pinned tab shows the site's name).
    func refreshTabTitle() {
        let t = webView.title ?? ""
        var host = webView.url?.host() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let title = pinned ? (host.isEmpty ? t : host) : (t.isEmpty ? (host.isEmpty ? "New Tab" : host) : t)
        window.title = title
        defer { refreshSafariTabs() }
        guard favicon != nil || pinned else { window.tab.attributedTitle = nil; return }
        let out = NSMutableAttributedString()
        if pinned { out.append(NSAttributedString(string: "📌 ")) }
        if let icon = favicon {
            let a = NSTextAttachment()
            a.image = icon
            a.bounds = NSRect(x: 0, y: -3, width: 14, height: 14)
            out.append(NSAttributedString(attachment: a))
            out.append(NSAttributedString(string: " "))
        }
        out.append(NSAttributedString(string: title))
        window.tab.attributedTitle = out
    }

    /// Settings that apply to every tab (dark pages, blocking switch).
    func applySettings() {
        applyToolbar()
        applyAddressBar()
        fitAddress()
        refreshSiteButtons()
    }

    /// Per-site settings for the current host: zoom, toolbar state, blocking and styles.
    func applySite() {
        let site = browser.content.siteSettings(host, in: self)
        let own = Pages.names.contains(host) || host.isEmpty   // the browser's own pages keep their size
        let zoom = (site["zoom"] as? NSNumber)?.doubleValue ?? (own ? 100 : Settings.number("page.zoom"))
        if abs(webView.pageZoom - zoom / 100) > 0.001 { webView.pageZoom = zoom / 100 }
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = site["popups"] as? String == "allow"
        refreshSiteButtons()
    }

    func refreshSiteButtons() {
        let blocking = browser.content.blockingOn(host: host, in: self)
        let dark = browser.content.darkOn(host: host, in: self)
        let shield = items[Tab.shieldID]
        shield?.image = NSImage(systemSymbolName: blocking ? "shield.lefthalf.filled" : "shield.slash", accessibilityDescription: "Blocking")
        let darkItem = items[Tab.darkID]
        darkItem?.image = NSImage(systemSymbolName: dark ? "moon.fill" : "moon", accessibilityDescription: "Dark pages")
    }

    func refreshBookmarkState() {
        let on = (webView.url?.absoluteString).map { (try? browser.store.isBookmarked($0)) ?? false } ?? false
        items[Tab.bookmarkID]?.image = NSImage(systemSymbolName: on ? "star.fill" : "star", accessibilityDescription: "Bookmark")
    }

    /// Whether an address holds a secret, as written, percent-encoded or form-encoded. Secrets
    /// under six characters are not looked for: so short a string turns up in addresses by chance.
    static func address(_ url: URL, carries secret: String) -> Bool {
        guard secret.count >= 6 else { return false }
        let raw = url.absoluteString
        let plus = raw.replacingOccurrences(of: "+", with: " ")
        return [raw, raw.removingPercentEncoding, plus.removingPercentEncoding].contains { $0?.contains(secret) == true }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // WebKit says nothing more of a load stopped here, so nobody goes on waiting for it.
        func cancel() {
            if action.targetFrame?.isMainFrame != false { awaited = nil }
            decisionHandler(.cancel, preferences)
        }
        if action.shouldPerformDownload {
            let from = (action.sourceFrame as WKFrameInfo?)?.securityOrigin.host.lowercased() ?? ""
            maySave(nil, site: from.isEmpty ? pageHost : from, opened: false) { ok in
                decisionHandler(ok ? .download : .cancel, preferences)
                if !ok { self.stayedHere() }
            }
            return
        }
        guard let url = action.request.url else { decisionHandler(.allow, preferences); return }
        // A password Toque filled is never part of an address (hopper#2213). The fill script already
        // holds back a sign-in form that would be sent as a GET; this is the second line, for any
        // other way a page might try: the load is stopped before the request leaves or the history
        // hears of it.
        if let filled = lastFilledLogin, Tab.address(url, carries: filled.pass) {
            window.subtitle = "Stopped: this page tried to put your password in its address"
            cancel()
            return
        }
        // A file the site writes for AI agents stays out of Claude's tabs, by link or redirect too (hopper#2456).
        if action.targetFrame?.isMainFrame != false, keepsOut(url) {
            stoppedAgentFile = url.absoluteString
            leaving = false
            cancel()
            return
        }
        // Another app's address is never this tab's page, so it goes before anything that readies
        // the tab for one: blocking and the site's settings stay as they are.
        if let scheme = url.scheme?.lowercased(), !["http", "https", "about", "browser", "file", "data", "blob"].contains(scheme) {
            let asked = awaited != nil && requested == url.absoluteString
            if asked { requested = nil }
            cancel()
            offerApp(url, scheme: scheme, for: action, asked: asked)
            return
        }
        // A tab one of Claude's clicks opens is Claude's, and never comes forward.
        let byClaude = currentDriver == "claude" || hiddenClaude
        func open(select: Bool) {
            let t = browser.newTab(url: url, beside: self, select: select && !byClaude)
            if byClaude { t.claudeDriving(); t.inherit(self) }
            opened.append(t.id)
        }
        // Cmd-click and middle-click (4 in WebKit's count, whatever AppKit calls it) open in a new background tab.
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command) || action.buttonNumber == 4 {
            open(select: action.modifierFlags.contains(.shift))
            cancel()
            return
        }
        if pinned, action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true,
           let h = url.host()?.lowercased(), !host.isEmpty, h != host {
            open(select: true)
            cancel()
            return
        }
        // Prefer https. A site that has only http opens once the user says so on WebKit's own warning, which
        // asks at every page: the answer is kept as the site's `http` setting when the page arrives (hopper#2575).
        // Nobody sees a hidden tab of Claude's, so there it falls back, and the command's reply says so.
        if #available(macOS 15.2, *) {
            let h = url.host()?.lowercased() ?? "", main = action.targetFrame?.isMainFrame != false
            // Allowed: as asked for. WebKit's own try at https first can end in a timeout or a loop there.
            let allowed = main && browser.content.siteValue(h, "http", in: self) == "allow"
            let ask = main && !h.isEmpty && !hiddenClaude && !PlainHTTP.isLocal(h) && !allowed
            preferences.preferredHTTPSNavigationPolicy = allowed || !Settings.bool("links.preferHTTPS") ? .keepAsRequested : ask ? .userMediatedFallbackToHTTP : .automaticFallbackToHTTP
            // Asked more than once for one page: for the http address, the https one WebKit tries first, and http again after Continue.
            if main {
                if asksHTTP?.host() != url.host() { askedHTTP = false }
                if !ask || !Settings.bool("links.preferHTTPS") { asksHTTP = nil } else if url.scheme == "http" || asksHTTP?.host() != url.host() { asksHTTP = url }
            }
        }
        // The site's own switches for the page about to load (hopper#475, hopper#470); a frame
        // follows the page it is in.
        let pageHost = action.targetFrame?.isMainFrame ?? true ? (url.host()?.lowercased() ?? "") : host
        // Global Privacy Control only where the user asks for it; Safari does not send it (hopper#908).
        if #available(macOS 27.0, *) { preferences.globalPrivacyControlEnabled = Privacy.gpc(host: pageHost) }
        applySwitches(preferences, host: pageHost, frame: !(action.targetFrame?.isMainFrame ?? true))
        // What the page can read about this Mac: Safari's, or Private Safari's (docs/PRIVACY.md).
        Privacy.apply(preferences, level: Privacy.level(host: pageHost, isPrivate: isPrivate), fingerprinting: Privacy.fingerprinting(host: pageHost))
        // Tracking parameters out and redirect wrappers skipped (URLCleaner), for new page loads only:
        // not back/forward, not a form's POST.
        // A link that opens a new tab has no frame yet: it is cleaned there, not loaded here.
        let mainFrame = action.targetFrame?.isMainFrame ?? false
        let source = (action.sourceFrame as WKFrameInfo?)?.request.url ?? webView.url
        if action.targetFrame != nil, action.navigationType != .backForward, (action.request.httpMethod ?? "GET") == "GET", ["http", "https"].contains(url.scheme ?? ""),
           let clean = browser.content.clean(url, from: source, subframe: !mainFrame), !mainFrame || clean.url != cleanedTo {
            if mainFrame {
                cleanedTo = clean.url
                cancel()
                awaited = webView.load(URLRequest(url: clean.url))
                return
            }
            if #available(macOS 27.0, *) {
                var r = action.request
                r.url = clean.url
                preferences.alternateRequest = r
            }
        }
        if action.targetFrame?.isMainFrame == true {
            let newHost = url.host()?.lowercased() ?? ""
            // Blocking and in-page fixes for the page about to load go in before it commits.
            browser.content.prepare(self, for: url)
            Drive.install(self, host: newHost)
            preferences.preferredContentMode = browser.content.siteValue(newHost, "version") == "mobile" ? .mobile : .desktop
            if newHost != host { host = newHost; applySite() }
        }
        decisionHandler(.allow, preferences)
    }

    /// Page scripts, user agent and autoplay from the site's settings (`toque site HOST`). The user
    /// agent and autoplay are WebKit's private per-page calls, as Safari's per-site settings use;
    /// without them the site's value is left out.
    func applySwitches(_ p: WKWebpagePreferences, host h: String, frame: Bool) {
        let c = browser.content
        p.allowsContentJavaScript = c.siteValue(h, "javascript") != "off"
        // Never for a frame: WebKit throws, which ends the app; a frame has its page's user agent anyway.
        if !frame, let ua = c.siteValue(h, "useragent") ?? (c.siteValue(h, "version") == "mobile" ? mobileUserAgent : nil)
            ?? ((c.siteValue(h, "safari") ?? SiteSettings.fallback("safari")) == "off" ? ownUserAgent : nil) {
            let sel = NSSelectorFromString("_setCustomUserAgent:")
            if p.responds(to: sel) { p.perform(sel, with: ua) }
        }
        // _WKWebsiteAutoplayPolicy: default, allow, allow without sound, deny (wait for a click).
        if let v = c.siteValue(h, "autoplay"), let policy = ["allow": 1, "no-sound": 2, "click": 3][v] {
            let sel = NSSelectorFromString("_setAutoplayPolicy:")
            if p.responds(to: sel) {
                typealias Fn = @convention(c) (AnyObject, Selector, Int) -> Void
                unsafeBitCast(p.method(for: sel), to: Fn.self)(p, sel, policy)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, let url = http.url?.absoluteString {
            let kept = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased().contains("no-store") != true
            if kept { notToKeep.remove(url) } else { notToKeep.insert(url) }
        }
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        // A download button often loads its file into a hidden frame. An advert's frame does not get
        // to save files by itself: only the page's own site, or after a click or an action of Claude's.
        let asked = response.isForMainFrame || currentDriver == "claude" || Date().timeIntervalSince(lastRealInput) < Tab.askedFor
            || response.response.url?.host().map(Store.siteHost) == Store.siteHost(host)
        if !response.canShowMIMEType || (asked && disposition.lowercased().hasPrefix("attachment")) {
            let opened = response.isForMainFrame && (loadClicked || awaited != nil && committed !== awaited)
            maySave(response.response.suggestedFilename, site: pageHost.isEmpty ? response.response.url?.host()?.lowercased() ?? "" : pageHost, opened: opened) { ok in
                decisionHandler(ok ? .download : .cancel)
            }
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { downloadStarted(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { downloadStarted(download) }

    private func downloadStarted(_ download: WKDownload) {
        browser.downloads.track(download, actor: currentDriver)
        downloadsBegun += 1
        // A link that opened a new tab only to download leaves it empty and see-through: close it, as Safari does.
        if emptyPopup { DispatchQueue.main.async { self.window.close() } } else { stayedHere() }
    }

    /// A navigation that ended without a page (a download, a 204, a cancel): `decidePolicy` had
    /// already put the next site's settings on this one.
    private func stayedHere() {
        guard let url = webView.url, let h = url.host()?.lowercased(), h != host else { return }
        host = h
        browser.content.prepare(self, for: url)
        Drive.install(self, host: h)
        applySite()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { leaving = true; loadClicked = pageClicked }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committed = navigation
        leaving = false
        NetLog.arrived(self)
        pageState = PageState()
        pendingUploads = nil
        // A page that arrived ends the last load error; the error page itself does not.
        showsError = errorPages.contains { $0 === navigation }
        if !showsError {
            errorPages = []
            requested = nil
            loadError = nil
        } else if let next = requested.flatMap(URL.init(string:)) {
            // Asked for before the error page was drawn: WebKit drops that load when it draws it.
            load(next)
        }
        // Websites that set no background expect white; the browser's own pages draw their own.
        let ownPage = webView.url?.scheme == "browser"
        if (webView.value(forKey: "drawsBackground") as? Bool) == ownPage { webView.setValue(!ownPage, forKey: "drawsBackground") }
        blocked = []
        emptyPopup = false
        cleanedTo = nil
        host = webView.url?.host()?.lowercased() ?? ""
        refusedApps = []
        pageCame = Date(); pageHost = host
        refusedFiles = false
        firstTouch = nil
        // It came over http after the warning: the user said Continue.
        if askedHTTP, let h = asksHTTP?.host()?.lowercased(), h == host, webView.url?.scheme == "http" {
            heldHTTP = nil
            browser.content.setSite(self, h, key: "http", value: "allow", actor: Person.id)
        }
        asksHTTP = nil
        closeLoginMenu()
        endPasskeyAsk()
        // A pending login survives the move to another site: single sign-on pages go
        // straight on to the service, so the offer comes on the next page, naming the login's site.
        if let u = pendingUser, u.host != host {
            pendingUser = nil
            if pendingLogin == nil, Date().timeIntervalSince(u.at) < 120 { pendingLogin = u }
        }
        // Going somewhere else in the wall's tab ends the wall.
        if let w = VideoWall.shared, w.host === self, webView.url != VideoWall.address { w.close(closingTab: false) }
        applySite()
        refreshChrome()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === awaited { awaited = nil }
        refreshChrome()
        if !isPrivate, !showsError, let url = webView.url?.absoluteString {
            try? browser.store.addVisit(url: url, title: webView.title ?? "", actor: currentDriver)
        }
        // The user's pages, private ones too; not those Claude opens or drives.
        if !showsError, currentDriver == Person.id {
            PageReports.visited(webView.url, isPrivate: isPrivate, now: { [weak webView] in (webView?.url, webView?.title) }) { [weak self] in
                guard let self, self.window.isShown, let i = try? await self.webView.takeSnapshot(configuration: nil), let t = i.tiffRepresentation else { return nil }
                return NSBitmapImageRep(data: t)?.representation(using: .jpeg, properties: [.compressionFactor: 0.5])
            }
        }
        Task { await self.markLoginForm() }
        Task { await self.keepText() }
        Task { await browser.applyGhostPolicy(self) }
        if pendingLogin != nil, saveSheet == nil { offerToSave() }
        Task { await self.autoSignIn() }
        Task { await self.fillOnLoad() }
        Task { await self.fillCode() }
        Task { await self.followSignInRoute() }
        Task {
            let site = webView.url?.host()
            let icon = await Favicons.shared.icon(for: self)
            if webView.url?.host() == site { self.favicon = icon }
        }
        Task { await self.findSiteSearch() }
    }

    /// The site's own search box, if its page names an OpenSearch description (hopper#482): fetched
    /// without cookies once a month per site and kept in Caches (SiteSearches).
    func findSiteSearch() async {
        guard !isPrivate, let url = webView.url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host(), !SiteSearches.fresh(host) else { return }
        let href = try? await Drive.call(self, "const l = document.querySelector('link[rel~=search][type=\"application/opensearchdescription+xml\"][href]'); return l ? l.href : ''") as? String
        guard let href, let osd = URL(string: href), ["http", "https"].contains(osd.scheme ?? "") else {
            if href != nil { SiteSearches.record(host: host, name: nil, template: nil) }
            return
        }
        var req = URLRequest(url: osd, timeoutInterval: 15)
        req.httpShouldHandleCookies = false
        let found = (try? await URLSession.shared.data(for: req)).flatMap { SiteSearches.parse($0.0, host: host) }
        SiteSearches.record(host: host, name: found?.name, template: found?.template)
    }

    // Sites without a chosen certificate take the default path, so ordinary pages cost nothing here.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
              CertificateChoice.isChosen(trust, host: space.host, port: space.port)
        else { completionHandler(.performDefaultHandling, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError, failed = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        // What stopped the https page behind a warning about http is told only when the warning goes: at Go
        // Back, or up to a second after another page was asked for, whose place it must not take.
        if let held = heldHTTP, failed?.scheme == "https", failed?.host()?.lowercased() == held {
            DispatchQueue.main.async { self.heldFailed(held) }
            return
        }
        // The same without a warning's trace: another page is on its way.
        if e.code != NSURLErrorCancelled, webView.isLoading, let failed, failed != webView.url { return }
        leaving = false
        if navigation === awaited { awaited = nil }
        showError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === awaited { awaited = nil }
        refreshChrome()
    }

    /// The last load that failed: its address and why, while its error page shows. `open` and
    /// `reload` say it (hopper#2299). `lookup` runs for a server that could not be found.
    var loadError: (url: String, message: String, lookup: Task<Lookup.Answer, Never>?)?
    /// Puts back the page's sessionStorage after a relaunch, for its first minute (`Relaunch.putBack`).
    var restoreStorage: WKUserScript?
    /// The navigations that show an error page (a lookup's answer loads a second), and whether one
    /// shows now: it is not a visit, and its title is not the page's.
    private var errorPages: [WKNavigation?] = []
    var showsError = false

    private func showError(_ error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled || e.domain == "WebKitErrorDomain" && e.code == 102 { stayedHere(); return }
        // A failed lookup comes with the address as a URL, or none at all: the error page then
        // showed about:blank (hopper#2299).
        let failing = (e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
            ?? (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? requested ?? ""
        let html = Pages.errorPage(message: e.localizedDescription, url: failing)
        let page = webView.loadHTMLString(html, baseURL: URL(string: failing))
        errorPages.append(page)
        showsError = true
        // A command waits for the error page too, and a load asked for from here on is a new one.
        if awaited == nil { awaited = page }
        requested = nil
        // "A server with the specified hostname could not be found" says nothing of whose fault it
        // is: ask the Mac's own resolver, and put its answer on the page (hopper#2299, hopper#2295).
        var lookup: Task<Lookup.Answer, Never>?
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCannotFindHost, let host = URL(string: failing)?.host() {
            let task = Task { await Lookup.check(host) }
            lookup = task
            Task { @MainActor [weak self] in
                let answer = await task.value
                // Only when the Mac cannot look it up either: a host it finds is retried by `open`.
                guard answer.address == nil, let self, self.loadError?.url == failing, self.webView.url?.absoluteString == failing else { return }
                self.errorPages.append(self.webView.loadHTMLString(Pages.errorPage(message: e.localizedDescription + " " + answer.text, url: failing), baseURL: URL(string: failing)))
            }
        }
        loadError = (failing, e.localizedDescription, lookup)
        refreshChrome()
        if owner == Person.id, window.isVisible, window.attachedSheet == nil, let url = URL(string: failing) {
            CertificateChoice.offer(for: e, url: url, on: window) { [weak self] in self?.webView.load(URLRequest(url: url)) }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Once more is worth trying; a page that ends its process every time is not.
        crashes = crashes.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        guard crashes.count > 3 else { webView.reload(); return }
        crashes = []
        errorPages.append(webView.loadHTMLString(Pages.errorPage(message: "This page keeps stopping.", url: webView.url?.absoluteString ?? ""), baseURL: webView.url))
        showsError = true
    }

    // Counted by WebKit when a content rule acts (WebKit's private delegate method; harmless if absent).
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func contentRule(_ webView: WKWebView, identifier: String, action: NSObject, url: URL) {
        if (action.value(forKey: "blockedLoad") as? Bool) == true {
            if blocked.count < 5000 { blocked.append(url.absoluteString) }   // a page left open for days
        }
    }

    /// The window's place on screen, for the page's outerWidth/outerHeight and screenX/screenY
    /// (WebKit's private delegate call, which Safari answers). Unanswered, pages saw a 0×0 window
    /// at the screen's bottom edge, and one site's sign-in hung.
    /// Plain (the default) tells nothing the page can't already read: its own size plus the
    /// toolbar, at the screen's top-left. The site setting `window real` gives the true frame.
    /// WebKit flips the AppKit frame to the page's top-left coordinates itself.
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func webViewWindowFrame(_ webView: WKWebView, completionHandler: @escaping (CGRect) -> Void) {
        if browser.content.siteValue(webView.url?.host() ?? "", "window") == "real" {
            completionHandler(window.frame); return
        }
        let chrome = max(0, window.frame.height - webView.frame.height)
        let size = CGSize(width: webView.frame.width, height: webView.frame.height + chrome)
        let top = (NSScreen.screens.first?.frame.height ?? size.height)
        completionHandler(CGRect(x: 0, y: top - size.height, width: size.width, height: size.height))
    }

    // MARK: Pop-ups, dialogs, files, permissions

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // `toque duplicate`: the copy this tab was just asked to open goes to a hidden window of Claude's.
        if let take = duplicateInto {
            duplicateInto = nil
            let t = browser.newWindow(url: nil, show: false, configuration: configuration)
            take(t)
            return t.webView
        }
        // Tabs and pop-ups Claude's clicks open stay in the background and count as Claude's browsing.
        // So does anything a hidden or ghost tab of Claude's opens, however long after the click
        // (an LTI launch posts a form first): it never comes forward or takes focus (hopper#49).
        let claudesTab = owner == "claude" || ghost || !window.isShown
        let byClaude = currentDriver == "claude" || claudesTab
        let userFacing = !byClaude && NSApp.isActive && window.isKeyWindow
        // A sized window.open() is a pop-up (sign-ins); anything else is a new tab.
        if let w = windowFeatures.width?.doubleValue, let h = windowFeatures.height?.doubleValue {
            var frame = NSRect(x: 0, y: 0, width: max(w, 420), height: max(h, 360) + 52)
            frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2)
            let t = browser.newWindow(url: nil, show: false, configuration: configuration, frame: frame)
            t.window.tabbingMode = .disallowed
            t.emptyPopup = true
            if pageClicked { t.lastRealInput = lastRealInput }
            opened.append(t.id)
            if byClaude { t.claudeDriving(); t.inherit(self) }
            if userFacing { t.window.makeKeyAndOrderFront(nil) } else if window.isShown && !byClaude { t.window.orderFront(nil) }
            return t.webView
        }
        let t = browser.newTab(url: nil, beside: self, select: userFacing, configuration: configuration)
        t.emptyPopup = true
        if pageClicked { t.lastRealInput = lastRealInput }   // a link that opens a tab for its file
        opened.append(t.id)
        if byClaude { t.claudeDriving(); t.inherit(self) }
        return t.webView
    }

    /// A tab or pop-up Claude's click opened belongs with the tab it came from.
    func inherit(_ opener: Tab) { owner = opener.owner; note = opener.note; session = opener.session; downloadFolder = opener.downloadFolder }

    func webViewDidClose(_ webView: WKWebView) { window.close() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        present(.alert, message, defaultText: nil) { _, _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        present(.confirm, message, defaultText: nil) { ok, _ in completionHandler(ok) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        present(.prompt, prompt, defaultText: defaultText) { ok, text in completionHandler(ok ? text : nil) }
    }

    private func present(_ kind: PendingDialog.Kind, _ message: String, defaultText: String?, done: @escaping (Bool, String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = webView.url?.host() ?? "This page"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if kind != .alert { alert.addButton(withTitle: "Cancel") }
        var input: NSTextField?
        if kind == .prompt {
            let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            f.stringValue = defaultText ?? ""
            alert.accessoryView = f
            input = f
        }
        let pending = PendingDialog(kind: kind, message: message, alert: alert, input: input, done: done)
        dialog = pending
        for tell in dialogWatchers.values { tell(pending) }
        showDialog()
    }

    /// Puts the waiting page dialog on its window as a sheet, once the window is on screen. AppKit
    /// orders a window in to show a sheet, so in a hidden or ghost window (or a tab behind another)
    /// it waits, answered by `toque dialog`, and appears when the window is shown.
    func showDialog() {
        askToSave()
        guard let d = dialog, d.alert.window.sheetParent == nil, window.isShown else { return }
        d.alert.window.preventsApplicationTerminationWhenModal = false   // a page's question never keeps the app from quitting
        d.alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { self?.answerDialog(d, response) }
        }
    }

    /// Once a window or tab has come to the front (3 s at most): a sheet put on it before that may never be drawn, though the
    /// window goes grey and takes no clicks. A window that was a ghost can still lose it (hopper#2607).
    func showDialogSoon() {
        guard dialog != nil || fileQuestion != nil else { return }
        Task {
            for i in 0..<30 where i < 2 || !window.isKeyWindow { try? await Task.sleep(for: .milliseconds(100)) }
            showDialog()
        }
    }

    /// Answers a page dialog, from its sheet or from `toque dialog`.
    func answerDialog(_ d: PendingDialog, _ response: NSApplication.ModalResponse) {
        guard dialog === d else { return }
        dialog = nil
        if d.alert.window.sheetParent != nil { window.endSheet(d.alert.window, returnCode: response) }
        d.done(response == .alertFirstButtonReturn, d.answer ?? d.input?.stringValue)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        // Files queued for this page (`didCommit` drops them), not long ago.
        if let files = pendingUploads, Date().timeIntervalSince(uploadsQueued) < 300 {
            pendingUploads = nil
            let given = parameters.allowsMultipleSelection ? files : Array(files.prefix(1))
            uploadsTaken = given.count
            completionHandler(given)
            return
        }
        guard !hiddenClaude else { completionHandler(nil); return }   // `toque upload` gives it files
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated { completionHandler(r == .OK ? panel.urls : nil) }
        }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let keys: [String] = type == .camera ? ["camera"] : type == .microphone ? ["microphone"] : ["camera", "microphone"]
        askPermission(keys, origin: origin, decisionHandler: decisionHandler)
    }

    /// Location, through WebKit's private delegate call (the public API has none on the Mac).
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webViewRequestGeolocation(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                                   decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        askPermission(["location"], origin: origin, decisionHandler: decisionHandler)
    }

    /// A site's answer for these permissions (its own setting, or its parent domain's), else ask
    /// the user and remember it for that host. `ask` in the settings means ask every time it is unset.
    func askPermission(_ keys: [String], origin: WKSecurityOrigin, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let answers = keys.map { browser.content.siteValue(origin.host, $0, in: self) }
        if answers.allSatisfy({ $0 == "allow" }) { decisionHandler(.grant); return }
        if answers.contains("deny") { decisionHandler(.deny); return }
        guard !hiddenClaude else { decisionHandler(.deny); return }   // not remembered: the user was not asked
        let alert = NSAlert()
        alert.messageText = "Allow \(origin.host) to use your \(keys.joined(separator: " and "))?"
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        alert.window.preventsApplicationTerminationWhenModal = false   // a page's question never keeps the app from quitting
        alert.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated {
                let ok = r == .alertFirstButtonReturn
                for k in keys { self.browser.content.setSite(self, origin.host, key: k, value: ok ? "allow" : "deny", actor: Person.id) }
                decisionHandler(ok ? .grant : .deny)
            }
        }
    }

    /// Claude's tab in a window the user can't see: a sheet would bring that window on screen.
    var hiddenClaude: Bool { owner == "claude" && !window.isShown }

    /// Undoes `toque peek`: the window where it was, taking clicks again.
    func endPeek() {
        guard let f = peekFrom else { return }
        peekFrom = nil
        (window as? TabWindow)?.keyBehindLock = false
        window.ignoresMouseEvents = false
        window.setFrame(f, display: false)
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool { browser.willClose(sender); return true }

    func windowWillClose(_ notification: Notification) {
        if let d = dialog { answerDialog(d, .alertSecondButtonReturn) }   // a held dialog never had a sheet to end
        if !fileAnswers.isEmpty { emptyPopup = false; answerFiles(false) }
        closeOpenBox(refocus: false)
        closeLoginMenu()
        dropPendingLogin()
        if let w = VideoWall.shared {
            if w.host === self { w.close(closingTab: false) } else if w.contains(self) { w.remove(self) }
        }
        observers.removeAll()
        tabGroupWatch.removeAll()
        if observingAudio { webView.removeObserver(self, forKeyPath: "_isPlayingAudio"); observingAudio = false }
        browser.forget(self)
        // A closed tab's page must stop, even if something still holds the web view: a YouTube tab
        // closed after full screen kept playing its sound with no tab left to pause it (hopper#2086).
        // After `forget`, which keeps the page's history for Reopen Closed Tab.
        webView.pauseAllMediaPlayback { }
        webView.closeAllMediaPresentations { }
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    func windowDidResignKey(_ notification: Notification) { closeLoginMenu() }
    func windowDidResize(_ notification: Notification) { closeLoginMenu(); fitAddress(); keepFrame() }
    func windowDidMove(_ notification: Notification) { keepFrame() }

    static let frameName = "BrowserWindow"
    /// Saves where the next new window opens: from a window the user sees, never one of Claude's
    /// hidden ones or a scratch instance's, which shares the user's defaults.
    private func keepFrame() {
        if keepsFrame, window.isShown, !window.styleMask.contains(.fullScreen) { window.saveFrame(usingName: Tab.frameName) }
    }

    /// The address bar keeps its full width until the window is fairly narrow (about 870 pt with
    /// the default toolbar), then eases in with it (a corner rounded over `ease` either side, so
    /// the shrinking starts gently and nothing changes in a wider window) down
    /// to `AddressBox.least`, where the window stops narrowing. Without this the toolbar kept the
    /// bar whole and then pushed it off into its overflow menu.
    func fitAddress() {
        let sides = Tab.toolbarSides
        let button: CGFloat = 38
        // Room kept clear on each side, so the bar stays centred: the traffic lights and buttons
        // on the left, buttons and Downloads on the right.
        let left = 84 + button * CGFloat(sides.left)
        let right = 12 + button * CGFloat(sides.right + (downloadsShown ? 1 : 0))
        let side = max(left, right) + 8
        let room = window.frame.width - 2 * side, natural = AddressBox.natural, ease: CGFloat = 50
        let eased = room >= natural + ease ? natural
            : room <= natural - ease ? room
            : natural - (natural + ease - room) * (natural + ease - room) / (4 * ease)
        let width = max(AddressBox.least, eased.rounded())
        if addressBox.fit.constant != width { addressBox.fit.constant = width }
        let least = NSSize(width: AddressBox.least + 2 * side, height: 240)
        if window.contentMinSize != least { window.contentMinSize = least }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // A ghost answering "key" behind a locked screen (GhostKeeper) is not the user coming to the app.
        if (window as? TabWindow)?.keyBehindLock == true { return }
        refreshSafariTabs()
        if browser.background { browser.background = false; NSApp.setActivationPolicy(.regular) }
    }

    @objc func newWindowForTab(_ sender: Any?) {
        let t = browser.newTab(url: browser.startURL, beside: self, select: true)
        t.focusAddress()
    }

    // MARK: Toolbar

    // The `toolbar` setting is the source of truth: Customize Toolbar… (or ⌘-dragging an item)
    // writes it back to settings.json, and a change there rebuilds every window's toolbar.

    static let toolbarIDs: [String: NSToolbarItem.Identifier] = [
        "back": backID, "forward": forwardID, "reload": reloadID, "address": addressID,
        "bookmark": bookmarkID, "key": keyID, "dark": darkID, "shield": shieldID,
    ]

    /// The `toolbar` setting, with the address bar always in it.
    static var toolbarSetting: [String] {
        var names = Settings.list("toolbar").filter { toolbarIDs[$0] != nil }
        if !names.contains("address") { names.insert("address", at: 0) }
        return names
    }

    /// The Safari look's items: Safari's own (its customization sheet's), with spaces where they
    /// stand, kept in `toolbar.safari`.
    static let safariIDs: [String: NSToolbarItem.Identifier] = toolbarIDs.merging([
        "backforward": safariNavID, "newtab": newTabID, "overview": overviewID, "lock": lockID, "share": shareID, "start": startID,
        "history": historyID, "bookmarks": bookmarksID, "print": printID, "zoom": zoomID, "space": .space, "flexible": .flexibleSpace,
    ]) { a, _ in a }

    static var safariToolbarSetting: [String] {
        var names = Settings.list("toolbar.safari").filter { safariIDs[$0] != nil }
        if !names.contains("address") { names.insert("address", at: min(1, names.count)) }
        return names
    }

    /// A toolbar for the current setting. Its identifier names the items, because AppKit keeps
    /// toolbars with one identifier in step, and those made for an older setting must not win.
    static func makeToolbar(delegate: NSToolbarDelegate) -> NSToolbar {
        let toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.centeredItemIdentifiers = [addressID]
        return toolbar
    }

    /// Names the items and the look, so a toolbar made for another setting or look is replaced.
    static var toolbarIdentifier: String {
        switch WindowLook.current {
        case .safari: "browser-safari-" + safariToolbarSetting.joined(separator: "-")
        case .mac: "browser-" + toolbarSetting.joined(separator: "-")
        case let look: "browser-\(look.rawValue)-" + toolbarSetting.joined(separator: "-")
        }
    }

    /// Buttons left and right of the address bar in the toolbar now (Safari's or the setting's).
    static var toolbarSides: (left: Int, right: Int) {
        let safari = WindowLook.current == .safari
        // Back/forward is one item two buttons wide; spaces take no room the bar needs.
        let names = (safari ? safariToolbarSetting : toolbarSetting).flatMap { $0 == "backforward" || $0 == "zoom" ? [$0, $0] : [$0] }
            .filter { $0 != "space" && $0 != "flexible" }
        let i = names.firstIndex(of: "address") ?? 0
        return (i, names.count - 1 - i)
    }

    /// What a toolbar shows now, as the setting names it (spaces left out).
    static func names(in toolbar: NSToolbar) -> [String] {
        let ids = WindowLook.current == .safari ? safariIDs : toolbarIDs
        return toolbar.items.compactMap { item in ids.first { $0.value == item.itemIdentifier }?.key }
    }

    /// Rebuilds this window's toolbar when the setting has changed.
    func applyToolbar() {
        guard let toolbar = window.toolbar, !toolbar.customizationPaletteIsRunning,
              toolbar.identifier != Tab.toolbarIdentifier else { return }
        window.toolbar = Tab.makeToolbar(delegate: self)
        DispatchQueue.main.async { self.refreshToolbarState() }
    }

    private var toolbarRefreshQueued = false

    /// Back and forward enabled, the star, shield, moon and key showing this page's state.
    func refreshToolbarState() {
        toolbarRefreshQueued = false
        refreshChrome()
        refreshSiteButtons()
        refreshBookmarkState()
        Task { await markLoginForm() }
    }

    private static var pendingToolbarSave: DispatchWorkItem?

    /// The user changed the toolbar: keep it in settings.json once the change settles.
    static func toolbarEdited(_ toolbar: NSToolbar) {
        pendingToolbarSave?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                guard Browser.shared.tabs.values.contains(where: { $0.window.toolbar === toolbar }) else { return }
                let safari = WindowLook.current == .safari
                let now = names(in: toolbar)
                guard now.contains("address"), now != (safari ? safariToolbarSetting : toolbarSetting) else { return }
                _ = try? Settings.set(safari ? "toolbar.safari" : "toolbar", JSON.string(now, pretty: false))
                Browser.shared.changed(["settings"])
            }
        }
        pendingToolbarSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func toolbarWillAddItem(_ notification: Notification) {
        guard let toolbar = notification.object as? NSToolbar else { return }
        Tab.toolbarEdited(toolbar)
        if !toolbarRefreshQueued {
            toolbarRefreshQueued = true
            DispatchQueue.main.async { self.refreshToolbarState() }
        }
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        if let toolbar = notification.object as? NSToolbar { Tab.toolbarEdited(toolbar) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if toolbar.identifier.hasPrefix("browser-safari") {
            return Tab.safariToolbarSetting.compactMap { Tab.safariIDs[$0] } + [Tab.downloadsID]
        }
        let names = Tab.toolbarSetting
        let i = names.firstIndex(of: "address") ?? 0
        let ids = { (part: ArraySlice<String>) in part.compactMap { Tab.toolbarIDs[$0] } }
        return ids(names[..<i]) + [.flexibleSpace, Tab.addressID, .flexibleSpace] + ids(names[(i + 1)...]) + [Tab.lockID, Tab.downloadsID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Tab.backID, Tab.forwardID, Tab.reloadID, Tab.addressID, Tab.bookmarkID, Tab.keyID, Tab.darkID, Tab.shieldID, Tab.lockID, Tab.downloadsID,
         Tab.newTabID, Tab.overviewID, Tab.safariNavID, Tab.shareID, Tab.startID, Tab.historyID, Tab.bookmarksID, Tab.printID, Tab.zoomID,
         .space, .flexibleSpace]
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> { [Tab.addressID] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func button(_ symbol: String, _ label: String, _ command: String) {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.toolTip = UICommands.tooltip(command)
            // The flat looks draw their buttons without the glass behind them.
            item.isBordered = !WindowLook.current.themed
            item.target = NSApp.delegate
            item.action = #selector(AppDelegate.runCommand(_:))
            item.tag = UICommands.tag(command)
        }
        switch id {
        case Tab.backID: button("chevron.left", "Back", "history.back")
        case Tab.forwardID: button("chevron.right", "Forward", "history.forward")
        case Tab.reloadID: button("arrow.clockwise", "Reload", "page.reload")
        case Tab.bookmarkID: button("star", "Bookmark", "bookmark.toggle")
        case Tab.keyID: button("key", "Sign In", "login.signin")
        case Tab.darkID: button("moon", "Dark pages", "dark.toggle")
        case Tab.shieldID: button("shield.lefthalf.filled", "Blocking", "block.toggle")
        case Tab.newTabID: button("plus", "New Tab", "tab.new")
        case Tab.overviewID: button("square.on.square", "Show All Tabs", "tab.overview")
        case Tab.shareID: button("square.and.arrow.up", "Share", "page.share")
        case Tab.startID: button("circle.grid.3x3.fill", "Start Page", "page.home")
        case Tab.historyID: button("clock", "History", "show.history")
        case Tab.bookmarksID: button("book", "Bookmarks", "show.bookmarks")
        case Tab.printID: button("printer", "Print", "page.print")
        case Tab.safariNavID, Tab.zoomID:
            // Two buttons as one item, as Safari's Back/Forward and Zoom are.
            let nav = id == Tab.safariNavID
            let group = NSToolbarItemGroup(itemIdentifier: id,
                                           images: (nav ? ["chevron.left", "chevron.right"] : ["textformat.size.smaller", "textformat.size.larger"]).map { NSImage(systemSymbolName: $0, accessibilityDescription: nil)! },
                                           selectionMode: .momentary, labels: nav ? ["Back", "Forward"] : ["Zoom Out", "Zoom In"],
                                           target: self, action: #selector(pairPressed(_:)))
            group.label = nav ? "Back/Forward" : "Zoom"
            group.autovalidates = false
            for (sub, command) in zip(group.subitems, nav ? ["history.back", "history.forward"] : ["zoom.out", "zoom.in"]) {
                sub.toolTip = UICommands.tooltip(command)
            }
            if flag { items[id] = group }
            return group
        case Tab.downloadsID:
            let b = DownloadsButton()
            b.target = self
            b.action = #selector(showDownloads(_:))
            item.view = b
            item.label = "Downloads"
            item.isHidden = flag && browser.downloads.list.isEmpty
            if flag { downloadsShown = !item.isHidden }
            if flag { b.fraction = browser.downloads.overall }
        case Tab.lockID:
            let lock = makeLockItem()
            if flag { items[id] = lock }
            return lock
        case Tab.addressID:
            // The customization sheet gets a stand-in, so it does not take the real field away.
            item.view = flag && openBox == nil ? addressBox : AddressBox(field: AddressField())
            item.label = "Address"
            item.isBordered = AddressBox.onGlass
        default: return nil
        }
        if flag { items[id] = item }
        return item
    }

    /// One of the two buttons of Back/Forward or Zoom.
    @objc func pairPressed(_ group: NSToolbarItemGroup) {
        let commands = group.itemIdentifier == Tab.safariNavID ? ["history.back", "history.forward"] : ["zoom.out", "zoom.in"]
        guard commands.indices.contains(group.selectedIndex) else { return }
        UICommands.command(tag: UICommands.tag(commands[group.selectedIndex]))?.perform(self, nil)
    }

    // MARK: Find

    func showFind() {
        findBar.isHidden = false
        window.makeFirstResponder(findBar.field)
        findBar.field.currentEditor()?.selectAll(nil)
    }

    @discardableResult
    func find(_ text: String, backwards: Bool = false) async -> Bool {
        guard !text.isEmpty else { return false }
        let c = WKFindConfiguration()
        c.backwards = backwards
        c.wraps = true
        let r = try? await webView.find(text, configuration: c)
        findBar.notFound = !(r?.matchFound ?? false)
        return r?.matchFound ?? false
    }

    // MARK: Sign-in sheet support (SignIn.swift)

    var passwordsItem: NSToolbarItem? { items[Tab.keyID] }

    // MARK: Downloads button (Downloads.swift)

    func refreshDownloadsItem() {
        guard let item = items[Tab.downloadsID] else { return }
        let empty = browser.downloads.list.isEmpty
        if downloadsShown == empty { downloadsShown = !empty; animateDownloadsItem(item, in: !empty) }
        (item.view as? DownloadsButton)?.fraction = browser.downloads.overall
    }

    /// What the downloads button is showing or on its way to (it fades out before it hides).
    private var downloadsShown = false { didSet { if downloadsShown != oldValue { fitAddress() } } }

    /// The downloads button comes and goes with a short fade and scale rather than a jump
    /// (hopper#59); with Reduce Motion it simply appears and goes.
    private func animateDownloadsItem(_ item: NSToolbarItem, in show: Bool) {
        guard let view = item.view else { item.isHidden = !show; return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !window.isShown
        view.wantsLayer = true
        func scale(_ k: CGFloat) {
            guard let layer = view.layer else { return }
            let b = layer.bounds
            layer.transform = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0), CATransform3DMakeScale(k, k, 1)),
                                                  CATransform3DMakeTranslation(b.midX, b.midY, 0))
        }
        if show {
            item.isHidden = false
            guard !still else { view.alphaValue = 1; scale(1); return }
            view.alphaValue = 0; scale(0.6)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ctx.allowsImplicitAnimation = true
                view.animator().alphaValue = 1
                scale(1)
            }
        } else {
            guard !still, !item.isHidden else { item.isHidden = true; view.alphaValue = 1; scale(1); return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                ctx.allowsImplicitAnimation = true
                view.animator().alphaValue = 0
                scale(0.6)
            }, completionHandler: {
                MainActor.assumeIsolated {
                    guard self.browser.downloads.list.isEmpty else { view.alphaValue = 1; scale(1); return }
                    item.isHidden = true; view.alphaValue = 1; scale(1)
                }
            })
        }
    }

    @objc func showDownloads(_ sender: Any?) {
        guard let v = items[Tab.downloadsID]?.view else { return }
        DownloadsList.show(from: v)
    }
}

final class PendingDialog {
    enum Kind: String { case alert, confirm, prompt }
    let kind: Kind
    let message: String
    let alert: NSAlert
    let input: NSTextField?
    let done: (Bool, String?) -> Void
    var answer: String?
    init(kind: Kind, message: String, alert: NSAlert, input: NSTextField?, done: @escaping (Bool, String?) -> Void) {
        self.kind = kind; self.message = message; self.alert = alert; self.input = input; self.done = done
    }
}
