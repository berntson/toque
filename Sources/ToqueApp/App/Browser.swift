import AppKit
import BrowserCore
import CloudSync
import WebKit

// The browser as a whole: every tab, which tab Claude is working in, the session, closed tabs,
// settings and content (blocking, dark pages, styles). Each tab is its own NSWindow; windows are
// macOS tab groups, so the tab bar, dragging tabs out and Merge All Windows come from AppKit.
//
// Nothing here brings the app forward unless asked: commands from `toque` work in background tabs
// and windows, and only `show` (or --show) activates the app.

@MainActor
final class Browser: NSObject {
    static let shared = Browser()

    let store: Store
    let pages = Pages()
    let content = Content()
    let downloads = Downloads()
    private(set) var tabs: [Int: Tab] = [:]
    /// Tab ids are never reused, not even across a quit or a relaunch: an agent holding `--tab 12`
    /// from before must not land in some other page that took 12 (hopper#964). The next id is
    /// kept in a small file beside the session.
    private var nextID = Browser.savedNextID()
    /// The id `Relaunch` wants the next tab to keep (its id in the run before); taken if free.
    var wantedID: Int?
    private static var nextIDFile: URL { Paths.home.appendingPathComponent("next-tab-id") }
    private static func savedNextID() -> Int {
        max(1, (try? String(contentsOf: nextIDFile, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 1)
    }
    /// Later tabs get ids above `id`.
    func reserveIDs(through id: Int) {
        guard id >= nextID else { return }
        nextID = id + 1
        try? String(nextID).write(to: Browser.nextIDFile, atomically: true, encoding: .utf8)
    }
    /// The tab each Claude session chose with `tab`/`new`/`open`, by session ID ("" for callers
    /// without one); commands go there unless --tab says otherwise. One per session, so two
    /// sessions driving at once never take each other's target (19 October 2026: one session's
    /// `tab front` put the other's `new` into the user's window).
    var targets: [String: Int] = [:]
    /// The target last chosen by any session (for `ui state`).
    var targetID: Int? { lastTarget.flatMap { targets[$0] } }
    var lastTarget: String?

    func targetID(_ a: Args) -> Int? { targets[a.options["session"] ?? ""] }
    func setTarget(_ id: Int?, _ a: Args) {
        let key = a.options["session"] ?? ""
        targets[key] = id
        lastTarget = key
    }
    /// Started by `toque` with no windows wanted (no Dock icon until the user opens it).
    var background = false
    /// `window`: the window it was closed with, all its tabs at once.
    private struct Closed { var url: String, failed: Bool, state: Data?, profile: String?, pinned: Bool, tab = 0, window: ClosedWindow? = nil }
    private final class ClosedWindow {
        let members: [Int], selected: Int?, frame: NSRect
        init(members: [Int], selected: Int?, frame: NSRect) { self.members = members; self.selected = selected; self.frame = frame }
    }
    /// The window whose tabs are closing now; one that keeps a tab was not closed after all.
    private var closing: ClosedWindow?
    private var closed: [Closed] = []
    private var settingsWatcher: DispatchSourceFileSystemObject?
    private var sessionTimer: Timer?

    override init() {
        Paths.ensure()
        do { store = try Store() } catch { fatalError("\(Brand.name): cannot open its database: \(error)") }
        super.init()
    }

    /// `restore` false: a relaunch puts the windows back itself (Relaunch.swift).
    func start(background: Bool, restore: Bool = true) {
        self.background = background
        scheduleBackups()
        Updates.start()
        content.start()
        watchSettings()
        GhostKeeper.shared.start()
        DisplayAwake.shared.start()
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.shownAtHide = Set(self.windows.filter { $0.contains { $0.window.isShown } }.flatMap { $0.map(\.id) })
                self.saveSession()
            }
        }
        nc.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.shownAtHide = [] }
        }
        if !background {
            everShown = true
            if restore, !(Settings.bool("session.restore") && restoreSession()) {
                newWindow(url: startURL, show: true)
            }
        }
        startSyncing()
        sessionTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { Browser.shared.saveSession() }
        }
    }

    var startURL: URL { URL(string: Settings.string("startPage")) ?? URL(string: "browser://start")! }

    // MARK: Tabs

    func register(_ tab: Tab) -> Int {
        var id = nextID
        if let w = wantedID, w > 0, tabs[w] == nil { id = w }
        wantedID = nil
        tabs[id] = tab
        reserveIDs(through: id)
        return id
    }

    func forget(_ tab: Tab) {
        let had = windows.contains(where: isUsers)
        content.forgetPrivate(tab)
        if !tab.isPrivate, let url = tab.webView.url?.absoluteString, !url.hasPrefix("browser://start") {
            // The user's own, or one in a window of theirs; the hidden tabs Claude closes by the dozen
            // would push those out.
            let group = (tab.window.tabbedWindows ?? [tab.window]).compactMap { self.tab(for: $0) }
            if tab !== spare, tab.owner == Person.id || isUsers(group) {
                let failed = tab.loadError?.url
                closed.append(Closed(url: failed ?? url, failed: failed != nil, state: tab.webView.interactionState as? Data,
                                     profile: Stores.profileName(tab.webView.configuration.websiteDataStore), pinned: tab.pinned, tab: tab.id, window: closing?.members.contains(tab.id) == true ? closing : nil))
            }
            while closed.count > 30, closed[0].window == nil || closed[0].window !== closing { closed.removeFirst() }
        }
        tabs.removeValue(forKey: tab.id)
        Drive.forget(tab)
        targets = targets.filter { $0.value != tab.id }
        GhostKeeper.shared.refresh()
        // While quitting, windows close one by one (full-screen ones do): the session was saved
        // whole when quitting began, and must not shrink with each close.
        if !quitting { saveSession(emptied: had && !windows.contains(where: isUsers)) }
    }

    /// Before a window's tabs close, which take each out of its window first: notes who was in it.
    func willClose(_ window: NSWindow) {
        guard let all = window.tabbedWindows, let t = tab(for: window), closing?.members.contains(t.id) != true else { return }
        let w = ClosedWindow(members: all.compactMap { tab(for: $0)?.id }, selected: tab(for: window.tabGroup?.selectedWindow)?.id, frame: window.frame)
        closing = w
        DispatchQueue.main.async { MainActor.assumeIsolated { self.closed(w) } }
    }

    /// After the closing: tabs that did not go with their whole window are single closed tabs.
    private func closed(_ w: ClosedWindow) {
        if closing === w { closing = nil }
        guard w.members.count < 2 || w.members.contains(where: { tabs[$0] != nil }) else { return }
        for i in closed.indices where closed[i].window === w { closed[i].window = nil }
    }

    /// Set when the app starts to quit (AppDelegate.applicationShouldTerminate).
    var quitting = false

    func tab(for window: NSWindow?) -> Tab? { tabs.values.first { $0.window === window } }

    /// The front tab the user is looking at, if any.
    var frontTab: Tab? {
        for w in NSApp.orderedWindows where w.isShown {
            if let t = tab(for: w) { return t }
        }
        return nil
    }

    enum Use { case navigate, act, read }

    /// Where a command goes: `--tab ID` (or `--tab front`), else Claude's target. Without a target,
    /// navigating opens a hidden window of Claude's own, reading looks at the front tab, and acting
    /// (clicks, typing, scripts) refuses: Claude works in the user's tabs only when told to.
    func target(_ args: Args, _ use: Use = .navigate) throws -> Tab {
        if let raw = args.options["tab"] {
            if raw == "front" {
                guard let t = frontTab else { throw CoreError("no window is showing") }
                return t
            }
            guard let id = Int(raw), let t = tabs[id] else { throw CoreError("no tab \(raw); `\(Brand.cli) tabs` lists them") }
            return t
        }
        if let id = targetID(args), let t = tabs[id] {
            return t
        }
        switch use {
        case .read:
            if let t = frontTab ?? tabs.values.filter({ $0 !== spare }).max(by: { $0.id < $1.id }) { return t }
            throw CoreError("no tabs open")
        case .act:
            throw CoreError("no target tab: `\(Brand.cli) open ADDRESS` opens one, `\(Brand.cli) tab front` works in the front tab")
        case .navigate:
            let t = newWindow(url: startURL, show: false)
            t.claim(args)
            setTarget(t.id, args)
            return t
        }
    }

    /// Claude's hidden windows stay hidden while it clicks, types and runs scripts, unless the
    /// site's `ghost` setting says otherwise (hopper#902): `act` makes the window a ghost for each
    /// action and hides it again after 30 seconds without one; `always` keeps it a ghost while the
    /// site is open (`applyGhostPolicy`, on each page load). A ghost is on screen but invisible, so
    /// the page gets animation frames: pop-ups that draw on the next frame (date pickers, React
    /// and Popper menus) need one. `drive.ghost` on treats every site without a setting as `act`.
    /// `--ghost` on an action is a one-off `act`. Only a window of Claude's own, never the user's.
    func wake(_ t: Tab, force: Bool = false) async {
        let policy = force ? "act" : ghostPolicy(t)
        guard policy != "never", ghostable(t) else { return }
        if !t.ghost {
            guard unhideQuietly() else { return }
            await ghost(t)
            autoGhosts.insert(t.id)
        }
        if policy == "act", autoGhosts.contains(t.id) { scheduleRehide(t) }
    }

    /// The site's ghost policy: never (the default), act or always.
    func ghostPolicy(_ t: Tab) -> String {
        if let host = t.webView.url?.host(), let p = content.siteValue(host, "ghost") { return p }
        return Settings.bool("drive.ghost") ? "act" : "never"
    }

    /// A window of Claude's own that is off screen.
    private func ghostable(_ t: Tab) -> Bool {
        !t.window.isShown && !t.window.isMiniaturized && t.owner != Person.id && (t.window.tabbedWindows?.count ?? 1) == 1 && t !== spare
    }

    /// Ghosts made by a policy (not `toque ghost on`), which the policy may hide again.
    private var autoGhosts = Set<Int>()
    private var rehides: [Int: Task<Void, Never>] = [:]

    /// Hides an `act` ghost again once 30 seconds pass without another action in it.
    private func scheduleRehide(_ t: Tab) {
        rehides[t.id]?.cancel()
        rehides[t.id] = Task { @MainActor [weak self, weak t] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, let t else { return }
            self.rehides[t.id] = nil
            guard t.ghost, self.autoGhosts.contains(t.id), self.ghostPolicy(t) != "always" else { return }
            t.setGhost(false)
            self.autoGhosts.remove(t.id)
        }
    }

    /// On each page load in one of Claude's windows: `always` makes it a ghost; leaving such a
    /// site for one without it hides the window again.
    func applyGhostPolicy(_ t: Tab) async {
        let policy = ghostPolicy(t)
        if policy == "always" {
            rehides[t.id]?.cancel(); rehides[t.id] = nil
            if !t.ghost, ghostable(t), unhideQuietly() { await ghost(t); autoGhosts.insert(t.id) }
        } else if t.ghost, autoGhosts.contains(t.id), rehides[t.id] == nil {
            if policy == "act" { scheduleRehide(t) } else { t.setGhost(false); autoGhosts.remove(t.id) }
        }
    }

    /// The target for clicks, typing and scripts (`target(_, .act)`), woken first by its site's policy (`wake`).
    func actTarget(_ args: Args) async throws -> Tab {
        let t = try target(args, .act)
        await wake(t, force: args.flags.contains("ghost"))
        // The ghost acted in takes the focus behind a locked screen (GhostKeeper).
        if t.ghost { GhostKeeper.shared.lastActed = t.id; GhostKeeper.shared.refresh() }
        return t
    }

    /// Makes `t` a ghost and waits for the page's first frame. A window's first time on screen puts
    /// the page back at the top, so the scroll position is carried across.
    func ghost(_ t: Tab) async {
        let before = try? await Drive.call(t, "return [scrollX, scrollY]") as? [NSNumber]
        t.setGhost(true)
        _ = try? await Drive.call(t, """
            const frame = () => new Promise((r) => { const w = setTimeout(r, 500); requestAnimationFrame(() => { clearTimeout(w); r(); }); });
            await frame(); await frame();
            if (xy && (scrollX !== xy[0] || scrollY !== xy[1])) scrollTo(xy[0], xy[1]);
            return 1
            """, ["xy": before ?? NSNull()])
    }

    /// `toque` starts the app hidden (`open -j`), and a hidden app puts no window on screen, ghosts
    /// included. Unhides it without coming forward, unless that would bring back windows of
    /// the user's (hidden with ⌘H): false then.
    func unhideQuietly() -> Bool {
        guard NSApp.isHidden else { return true }
        if hiddenWithWindows || tabs.values.contains(where: { $0.window.isVisible && !$0.ghost && $0 !== spare }) { return false }
        NSApp.unhideWithoutActivation()
        return true
    }

    /// A copy of the database once a day while the app runs (App Kit DATA rule 4; `toque backup`
    /// makes one by hand). Checked at launch and every hour.
    private var backupTimer: Timer?
    private func scheduleBackups() {
        let check = { [store] in
            DispatchQueue.global(qos: .utility).async {
                // A connection of its own: copying holds its lock, and the window reads through the app's.
                let due = store.lastBackup().map { Date().timeIntervalSince($0) > 86400 } ?? true
                guard due || Settings.historyDays != nil, let own = try? Store() else { return }
                if due { guard (try? own.backup()) != nil else { return } }
                // Old history goes (`history.keep`) only while a copy less than a day old has it, whoever
                // made that copy: every visit old enough to go was in the file by then.
                if let days = Settings.historyDays { _ = try? own.forgetHistory(olderThanDays: days, apply: true, expired: true) }
            }
        }
        check()
        backupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in check() }
    }

    /// The tabs in windows that were on screen when the app was hidden (⌘H): AppKit says such a
    /// window is not visible, but it is the user's and comes back with the app.
    private(set) var shownAtHide: Set<Int> = []
    var hiddenWithWindows: Bool { !shownAtHide.isEmpty }

    /// Whether a window (its tabs) is one the user has: on screen, in the Dock, or hidden with the app.
    func isUsers(_ group: [Tab]) -> Bool {
        group.contains { $0.window.isShown || $0.window.isMiniaturized || shownAtHide.contains($0.id) }
    }

    /// The tabs of each window, in tab-bar order; windows front to back.
    var windows: [[Tab]] {
        var seen = Set<Int>()
        var out: [[Tab]] = []
        let ordered = NSApp.orderedWindows.compactMap { tab(for: $0) } + tabs.values.sorted { $0.id < $1.id }
        for t in ordered where !seen.contains(t.id) && t !== spare {
            let group = (t.window.tabbedWindows ?? [t.window]).compactMap { tab(for: $0) }
            group.forEach { seen.insert($0.id) }
            out.append(group.isEmpty ? [t] : group)
        }
        return out
    }

    // MARK: The spare new tab

    /// A start page loaded ahead of time in a hidden window, so ⌘T and ⌘N show at once: making a
    /// web view starts a page process and loads the page, which is the wait (and the white) the user
    /// saw. Taken by the next new tab, then a fresh one is made in the background.
    private(set) var spare: Tab?

    func prepareSpare() {
        guard spare == nil, everShown else { return }
        let t = Tab(configuration: nil)
        t.load(startURL)
        spare = t
    }

    private func takeSpare(for url: URL?) -> Tab? {
        guard let t = spare, url == startURL, t.webView.url?.absoluteString.hasPrefix(startURL.absoluteString) ?? t.webView.isLoading
        else { return nil }
        spare = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.prepareSpare() }
        return t
    }

    /// The start page setting changed: the spare is remade with the new one.
    func dropSpare() {
        spare?.window.close()
        spare = nil
        prepareSpare()
    }

    /// A new window with one tab. Shown only when asked (the user's ⌘N, or --show).
    @discardableResult
    func newWindow(url: URL?, show: Bool, configuration: WKWebViewConfiguration? = nil, frame: NSRect? = nil) -> Tab {
        if show, configuration == nil, frame == nil, let t = takeSpare(for: url) {
            reveal(t)
            return t
        }
        let t = Tab(configuration: configuration, frame: frame)
        if let url { t.load(url) }
        if show { reveal(t) }
        return t
    }

    /// A private window: a cookie jar of its own that goes when the window closes, no history,
    /// not kept in the session.
    @discardableResult
    func newPrivateWindow() -> Tab {
        let t = Tab(configuration: Tab.makeConfiguration(store: .nonPersistent()))
        t.load(startURL)
        reveal(t)
        t.focusAddress()
        return t
    }

    /// A new tab next to `beside` (or in the front window). Selected only when `select`.
    @discardableResult
    func newTab(url: URL?, beside: Tab? = nil, select: Bool, configuration: WKWebViewConfiguration? = nil) -> Tab {
        // A tab opened from a private window (or a profile) shares that window's cookies.
        var configuration = configuration
        if configuration == nil, let beside, beside.isPrivate || !Stores.isMain(beside.webView.configuration.websiteDataStore) {
            configuration = Tab.makeConfiguration(store: beside.webView.configuration.websiteDataStore)
        }
        let t: Tab
        if configuration == nil, select, let s = takeSpare(for: url) {
            t = s
        } else {
            t = Tab(configuration: configuration)
            if let url { t.load(url) }
        }
        // Beside the given tab or in the user's front window; never into Claude's hidden ones unasked.
        // Nor into a window with other cookies (private, or a profile's): that page would look private and not be.
        let mine = Stores.profileName(t.webView.configuration.websiteDataStore)
        let front = NSApp.orderedWindows.lazy.filter(\.isShown).compactMap { self.tab(for: $0) }
            .first { $0.isPrivate == t.isPrivate && Stores.profileName($0.webView.configuration.websiteDataStore) == mine }
        if let anchor = beside ?? front {
            attach(t, to: anchor, select: select)
        } else if select {
            reveal(t)
        }
        return t
    }

    /// Puts `t` in `anchor`'s window as a tab without changing which tab is showing (unless select).
    func attach(_ t: Tab, to anchor: Tab, select: Bool) {
        let group = anchor.window.tabGroup
        let showing = group?.selectedWindow
        if anchor.window.isShown {
            anchor.window.addTabbedWindow(t.window, ordered: .above)
            if select {
                t.window.makeKeyAndOrderFront(nil)
            } else if let showing, showing !== t.window {
                group?.selectedWindow = showing
            }
        } else if let group {
            group.addWindow(t.window)
        }
        t.updateSound()
    }

    /// Brings a tab and the app to the front.
    func reveal(_ t: Tab) {
        everShown = true
        if spare == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.prepareSpare() } }
        defer { Palette.shared.prepare() }   // ready for the first ⌘K
        if background {
            background = false
            shownFromBackground = true
            NSApp.setActivationPolicy(.regular)
        }
        if t.ghost { t.setGhost(false) }
        t.endPeek()
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        t.window.tabGroup?.selectedWindow = t.window
        t.window.makeKeyAndOrderFront(nil)
        for w in t.window.tabbedWindows ?? [t.window] { tab(for: w)?.updateSound() }
        t.showDialogSoon()
    }

    /// The Window menu lists windows, as Safari's does: each window once, by its front tab. AppKit
    /// would list every tab (each is a window of its own) and Claude's ghosts; Claude's hidden
    /// windows stay out too. Run as the menu opens (`WindowsMenu`).
    func refreshWindowsMenu() {
        for t in tabs.values {
            let w = t.window
            let listed = w === (w.tabGroup?.selectedWindow ?? w) && t !== spare && (w.isShown || w.isMiniaturized)
            if w.isExcludedFromWindowsMenu == listed { w.isExcludedFromWindowsMenu = !listed }
        }
    }

    /// Set when `toque show` brought the app out of the background, so `hide` can send it back.
    private var shownFromBackground = false
    /// The app the user was using when `toque` brought a window forward; `hide` hands the keyboard back.
    private var returnTo: NSRunningApplication?

    /// `toque show` (and `--show`): reveal, remembering which app was in front.
    func show(_ t: Tab) {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() { returnTo = front }
        reveal(t)
    }

    /// Puts a tab back out of sight, in a hidden window of its own (`toque show` brings it back).
    /// With nothing of the app left on screen, the app steps back so the keyboard returns to
    /// whatever the user was using, and to the background if that is where it was.
    func hide(_ t: Tab) {
        if let group = t.window.tabGroup, group.windows.count > 1 { group.removeWindow(t.window) }
        if t.ghost { t.setGhost(false) }
        t.window.orderOut(nil)
        let anyShown = tabs.values.contains { $0.window.isShown || $0.window.isMiniaturized }
        if NSApp.isActive, let app = returnTo, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate()
        } else if NSApp.isActive, !anyShown {
            NSApp.hide(nil)
        }
        returnTo = nil
        if !anyShown, shownFromBackground {
            shownFromBackground = false
            background = true
            NSApp.setActivationPolicy(.accessory)
        }
    }

    var canReopen: Bool { !closed.isEmpty }
    var reopensWindow: Bool { closed.last?.window != nil }

    /// The user's Stop, and its end: what is running fails at its next step (`Drive.call`), pages Claude is loading stop,
    /// and every command is refused until then. Its tabs stay, for the user to look at.
    func stopClaude(_ stop: Bool) {
        AgentStop.set(stop)
        if stop { for t in tabs.values where t.currentDriver == "claude" { t.webView.stopLoading() } }
        pages.notify(["actions"])
    }

    func reopenClosed() {
        guard let last = closed.last else { NSSound.beep(); return }
        if let w = last.window {
            let all = closed.filter { $0.window === w }.sorted { (w.members.firstIndex(of: $0.tab) ?? 0) < (w.members.firstIndex(of: $1.tab) ?? 0) }
            closed.removeAll { $0.window === w }
            openWindow(all, frame: w.frame, selected: all.firstIndex { $0.tab == w.selected } ?? 0)
            return
        }
        closed.removeLast()
        let config = last.profile.flatMap { try? Stores.profile($0) }.map { Tab.makeConfiguration(store: $0) }
        let t = newTab(url: nil, select: true, configuration: config)
        t.comeBack(url: last.url, state: last.state, failed: last.failed)
        t.pinned = last.pinned
    }

    func selectTab(offset: Int, from t: Tab) {
        guard let group = t.window.tabbedWindows, let i = group.firstIndex(of: t.window), group.count > 1 else { return }
        select(group[(i + offset + group.count) % group.count], from: t)
    }

    func selectTab(number n: Int, from t: Tab) {
        guard let group = t.window.tabbedWindows ?? [t.window] as [NSWindow]?, !group.isEmpty else { return }
        if let w = n == 9 ? group.last! : (n - 1 < group.count ? group[n - 1] : nil) { select(w, from: t) }
    }

    /// Brings a tab forward in its window; a hidden window (Claude's) stays hidden.
    func select(_ w: NSWindow, from t: Tab) {
        if t.window.isShown || t.window.isMiniaturized { w.makeKeyAndOrderFront(nil) } else { w.tabGroup?.selectedWindow = w }
    }

    // MARK: Session

    /// Whether a window has been on screen this run. A run that stayed in the background (Claude
    /// only) leaves the user's saved session alone, and Claude's hidden windows are never saved.
    var everShown = false

    private var lastSession = Data()

    /// `emptied`: the user has just closed their last window, so the next start begins fresh. That
    /// no window shows is not enough: the app may be hidden, or only Claude's windows open.
    func saveSession(emptied: Bool = false) {
        guard everShown else { return }
        let wins: [[String: Any]] = windows.filter(isUsers).map { group in
            let selected = group.first?.window.tabGroup?.selectedWindow
            return [
                "frame": NSStringFromRect(group.first?.window.frame ?? .zero),
                "selected": group.firstIndex { $0.window === selected } ?? 0,
                "tabs": group.compactMap { t -> [String: Any]? in
                    guard !t.isPrivate, let url = t.webView.url?.absoluteString else { return nil }
                    var d: [String: Any] = ["url": t.loadError?.url ?? url, "title": t.webView.title ?? ""]
                    if t.loadError != nil { d["failed"] = true }
                    if t.pinned { d["pinned"] = true }
                    if let p = Stores.profileName(t.webView.configuration.websiteDataStore) { d["profile"] = p }
                    if let s = t.webView.interactionState as? Data { d["state"] = s.base64EncodedString() }
                    return d
                },
            ]
        }.filter { !(($0["tabs"] as? [Any]) ?? []).isEmpty }
        guard !wins.isEmpty || emptied || tabs.isEmpty else { return }
        // Every 30 seconds, and mostly nothing has changed.
        guard let same = try? JSONSerialization.data(withJSONObject: wins, options: .sortedKeys), same != lastSession,
              let data = try? JSONSerialization.data(withJSONObject: ["windows": wins, "saved": now()]) else { return }
        if (try? data.write(to: Paths.session, options: .atomic)) != nil { lastSession = same }
    }

    /// A window with these tabs, as they were (the last session's, or a closed one).
    private func openWindow(_ tabs: [Closed], frame: NSRect?, selected: Int) {
        guard !tabs.isEmpty else { return }
        let made = tabs.enumerated().map { i, c in
            let config = c.profile.flatMap { try? Stores.profile($0) }.map { Tab.makeConfiguration(store: $0) }
            let t = i == 0 ? Tab(configuration: config, frame: frame) : Tab(configuration: config)
            t.comeBack(url: c.url, state: c.state, failed: c.failed)
            t.pinned = c.pinned
            return t
        }
        made[0].window.makeKeyAndOrderFront(nil)
        // Each after the one before, so the tabs keep their order.
        for (prev, t) in zip(made, made.dropFirst()) { prev.window.addTabbedWindow(t.window, ordered: .above) }
        made[max(0, min(selected, made.count - 1))].window.makeKeyAndOrderFront(nil)
    }

    /// Reopens the last session. False if there was none.
    func restoreSession() -> Bool {
        everShown = true
        guard let data = try? Data(contentsOf: Paths.session),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let wins = obj["windows"] as? [[String: Any]], !wins.isEmpty else { return false }
        for w in wins.reversed() {
            openWindow(((w["tabs"] as? [[String: Any]]) ?? []).map { d in
                Closed(url: d["url"] as? String ?? "", failed: d["failed"] as? Bool == true, state: (d["state"] as? String).flatMap { Data(base64Encoded: $0) },
                       profile: d["profile"] as? String, pinned: d["pinned"] as? Bool ?? false)
            }, frame: (w["frame"] as? String).map(NSRectFromString), selected: w["selected"] as? Int ?? 0)
        }
        return true
    }

    // MARK: Other devices (docs/SYNC.md)

    /// Bookmarks, history, tabs and choices kept the same through iCloud, when the user has turned it on.
    private func startSyncing() {
        Syncer.shared.inFront = { NSApp.isActive }
        Syncer.shared.start(store, name: Host.current().localizedName ?? "Mac", kind: "mac", tabs: { [weak self] in
            // The user's own windows as they would come back at the next start: no private ones, no Claude's, no profile's.
            let mine = self?.windows.filter { self?.isUsers($0) == true }.flatMap { $0 } ?? []
            return .init(mine.filter { $0.owner == Person.id && !$0.isPrivate && Stores.profileName($0.webView.configuration.websiteDataStore) == nil }
                .compactMap { t in t.webView.url.map { ($0.absoluteString, t.webView.title ?? "") } })
        }, arrived: { [weak self] in
            self?.changed(Array($0.subtracting(["page"])))
            if $0.contains("page") { self?.openSent() }
        })
        if Settings.bool("sync.icloud"), Sync.isAvailable, Sync.folder == nil { NSApp.registerForRemoteNotifications() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Browser.shared.openSent(); Syncer.shared.fetch() }
        }
    }

    /// Pages sent from another device: new tabs beside the user's own, not in front of what they are reading.
    /// With no window of theirs open, they wait for one.
    private func openSent() {
        for p in Syncer.shared.pages {
            guard let beside = windows.first(where: { isUsers($0) && $0.first?.isPrivate == false })?.last else { return }
            newTab(url: p.url, beside: beside, select: false)
            saveSession()   // kept before it is ticked off
            Syncer.shared.opened(p)
        }
    }

    /// Sends a tab's page to another device: the one named, or the only one.
    func send(_ url: String, title: String, to name: String?) throws -> String {
        let all = Syncer.shared.devices
        let hits = name.map { n in all.filter { $0.id == n || $0.name.localizedCaseInsensitiveContains(n) || (n.lowercased() == "phone" && $0.kind == "iphone") } } ?? all
        guard let d = hits.first else { throw CoreError(all.isEmpty ? "no other device yet: turn syncing on there too (`\(Brand.cli) sync`)" : "no device called \(name ?? ""); there are \(all.map(\.name).joined(separator: ", "))") }
        guard hits.count == 1 else { throw CoreError("which one? --to \(hits.map(\.name).joined(separator: ", "))") }
        try Syncer.shared.send(url, title: title, to: d.id)
        return d.name
    }

    // MARK: Settings and outside changes

    private func watchSettings() {
        Paths.ensure()
        let fd = open(Paths.settingsDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { Browser.shared.changed(["settings"]) } }
        src.setCancelHandler { close(fd) }
        src.resume()
        settingsWatcher = src
    }

    private var lastSettings = ""

    /// Something changed outside (from `toque`, or the settings file): bring open tabs up to date.
    func changed(_ topics: [String]) {
        var topics = topics
        if topics.contains("settings") {
            let now = JSON.string(Settings.all(), pretty: false)
            if now == lastSettings {
                topics.removeAll { $0 == "settings" }   // nothing new to tell the pages
            } else {
                if spare != nil, spare?.webView.url?.absoluteString.hasPrefix(startURL.absoluteString) == false { dropSpare() }
                lastSettings = now
                content.settingsChanged()
                if Settings.bool("sync.icloud"), Sync.isAvailable, Sync.folder == nil { NSApp.registerForRemoteNotifications() }
                Syncer.shared.settingsChanged()
                SessionCookies.changed()
                for t in tabs.values { t.applySettings(); t.applySite() }
                GhostKeeper.shared.refresh()
                Look.apply()
                // New keys take effect at once.
                if let target = NSApp.delegate as? AppDelegate { NSApp.mainMenu = Menus.build(target: target) }
            }
        }
        if topics.contains("sites") || topics.contains("styles") { content.refreshStatic(); for t in tabs.values { t.applySite() } }
        if topics.contains("sites") { content.buildSiteList() }
        if topics.contains("blocking") { content.reloadBlocking() }
        if topics.contains("extensions") { Drive.extensionsChanged() }
        if topics.contains("settings"), Settings.bool("developer.network") { for t in tabs.values { NetLog.attach(t) } }
        if topics.contains("bookmarks") || topics.contains("history") { for t in tabs.values { t.refreshBookmarkState() } }
        if !topics.isEmpty { pages.notify(topics) }
        if !Set(topics).isSubset(of: ["sync", "tabs"]) { Syncer.shared.poke() }
    }
}

extension NSWindow {
    /// On screen where the user can see it: visible and not a ghost (`Tab.setGhost`).
    var isShown: Bool { isVisible && alphaValue > 0 }
}
