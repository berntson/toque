import BrowserCore
import Extras
import CloudSync
import SwiftUI
import UserNotifications
import WebKit

// What the app holds: the open tabs, which one shows, and the core's store.

@MainActor @Observable
final class Phone {
    static let shared = Phone()

    let store: Store
    let content = PhoneContent()
    let downloads = Downloads()
    private(set) var tabs: [PhoneTab] = []
    var selected: PhoneTab.ID?
    /// Which sheet or screen is up.
    var screen: Screen?
    var editing = false
    var appearance = Settings.string("look.appearance")
    /// Counts changes to bookmarks, history, sites and settings, for views that read them.
    var changes = 0
    var message: String?

    enum Screen: String, Identifiable { case tabs, bookmarks, history, downloads, settings, site; var id: String { rawValue } }

    @ObservationIgnored private var privateStore: WKWebsiteDataStore?
    private static let dir = Paths.home.appendingPathComponent("tabs")

    private init() {
        Paths.ensure()
        do { store = try Store() } catch {
            // Kept, never deleted: a new one is started beside it.
            try? FileManager.default.moveItem(at: Paths.database, to: Paths.home.appendingPathComponent("browser-\(Int(now())).sqlite"))
            store = try! Store()
        }
    }

    var tab: PhoneTab? { tabs.first { $0.id == selected } }
    var isPrivate: Bool { tab?.isPrivate ?? false }

    func start() {
        Extras.install()
        content.start()
        restore()
        if tabs.isEmpty { newTab() }
        startSyncing()
        #if DEBUG
        Trial.start()
        #endif
    }

    // MARK: Tabs

    @discardableResult
    func newTab(_ url: URL? = nil, isPrivate: Bool = false, select: Bool = true, after: PhoneTab? = nil, configuration: WKWebViewConfiguration? = nil) -> PhoneTab {
        let t = PhoneTab(isPrivate: isPrivate)
        if let configuration { t.make(configuration) }
        if let i = after.flatMap({ a in tabs.firstIndex { $0 === a } }) { tabs.insert(t, at: i + 1); t.opener = after?.id } else { tabs.append(t) }
        if select { show(t) }
        if let url { t.load(url) }
        return t
    }

    func show(_ t: PhoneTab) {
        if let old = tab, old !== t { old.snap() }
        selected = t.id
        t.used = Date()
        t.wake()
        rest()
        saveSoon()
    }

    func close(_ t: PhoneTab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        tabs.remove(at: i)
        if !t.isPrivate, let u = t.url { closed.append((u, t.title)); if closed.count > 20 { closed.removeFirst() } }
        t.end()
        try? FileManager.default.removeItem(at: Self.dir.appendingPathComponent(t.id.uuidString))
        try? FileManager.default.removeItem(at: Self.dir.appendingPathComponent(t.id.uuidString + ".jpg"))
        // The last private tab takes their cookies with it.
        if !tabs.contains(where: \.isPrivate) { privateStore = nil }
        saveSoon()
        guard selected == t.id else { return }
        let same = tabs.filter { $0.isPrivate == t.isPrivate }
        if let o = tabs.first(where: { $0.id == t.opener }) ?? same.last(where: { x in tabs.firstIndex { $0 === x }! < i }) ?? same.first ?? (t.isPrivate ? tabs.last : nil) { show(o) } else { newTab() }
    }

    func closeAll(isPrivate: Bool) { for t in tabs where t.isPrivate == isPrivate { close(t) } }

    private(set) var closed: [(url: URL, title: String)] = []
    func reopen() { if let c = closed.popLast() { newTab(c.url) } }

    /// The next or previous tab of the same kind.
    func step(_ by: Int) {
        guard let t = tab else { return }
        let same = tabs.filter { $0.isPrivate == t.isPrivate }
        guard let i = same.firstIndex(where: { $0 === t }), same.indices.contains(i + by) else { return }
        show(same[i + by])
    }

    /// Only the last few tabs keep a live page; the others are put away with their place and history.
    private func rest() {
        let live = tabs.filter { $0.web != nil && $0.id != selected && !$0.isPrivate }.sorted { $0.used > $1.used }
        for t in live.dropFirst(7) where !t.busy { t.sleep() }
    }

    func dataStore(isPrivate: Bool) -> WKWebsiteDataStore {
        guard isPrivate || Paths.isScratch else { return .default() }
        if let p = privateStore { return p }
        let p = WKWebsiteDataStore.nonPersistent()
        privateStore = p
        return p
    }

    // MARK: Opening

    /// What was typed: an address or a search.
    func go(_ text: String) {
        guard let url = Settings.resolve(text) else { return }
        go(url)
    }

    func go(_ url: URL) {
        editing = false
        if let t = tab { t.load(url) } else { newTab(url) }
    }

    /// An address from outside: another app, a Shortcut, Handoff, or toque://open?url=….
    func open(external u: URL) {
        var url = u
        if u.scheme?.lowercased() == "toque" {
            let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems
            if let s = q?.first(where: { $0.name == "search" })?.value, let f = Settings.searchURL(s) { url = f }
            else if let s = q?.first(where: { $0.name == "url" })?.value, let f = URL(string: s) { url = f }
            else { return }
        }
        if url.isFileURL { bringIn(url); return }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        screen = nil; editing = false
        if let t = tab, t.url == nil, !t.isPrivate { t.load(url) } else { newTab(url) }
    }

    /// A file from the Mac's `toque carry export`.
    func bringIn(_ file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let n = try Carry.bringIn(try Data(contentsOf: file), to: store, apply: true, actor: Person.id)
            changed(settings: true)
            if n["rules"]! > 0 { content.convert() }
            message = "Brought in \(Carry.words(n))."
        } catch { message = "Couldn’t read that file: \(error)" }
    }

    // MARK: What changed

    func changed(settings: Bool = false) {
        changes += 1
        appearance = Settings.string("look.appearance")
        content.refresh()
        if settings { content.settingsChanged(); Syncer.shared.settingsChanged() }
        Syncer.shared.poke()
    }

    // MARK: Other devices (docs/SYNC.md)

    private func startSyncing() {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        Syncer.shared.start(store, name: UIDevice.current.name, kind: pad ? "ipad" : "iphone", tabs: { [weak self] in
            .init((self?.tabs ?? []).filter { !$0.isPrivate }.compactMap { t in t.url.map { ($0.absoluteString, t.title) } })
        }, arrived: { [weak self] in self?.arrived($0) })
        listen()
    }
    /// iCloud says when there is something new, even while the app is away.
    private func listen() { if Settings.bool("sync.icloud"), Sync.isAvailable, Sync.folder == nil { UIApplication.shared.registerForRemoteNotifications() } }

    private func arrived(_ topics: Set<String>) {
        changes += 1
        if topics.contains("settings") { appearance = Settings.string("look.appearance"); content.settingsChanged(); Syncer.shared.settingsChanged() }
        else if topics.contains("sites") { content.settingsChanged() }   // a site's `paywalls`
        if !topics.isDisjoint(with: ["settings", "sites"]) { content.refresh() }
        if topics.contains("blocking") { content.convert() }
        guard topics.contains("page") else { return }
        if UIApplication.shared.applicationState == .active { openSent(); return }
        for p in Syncer.shared.pages {
            let c = UNMutableNotificationContent()
            c.title = p.title.isEmpty ? p.url.host() ?? "A page" : p.title
            c.body = "Sent from \(p.from)"
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: p.id, content: c, trigger: nil))
        }
    }

    /// Pages sent here from another device, each in a new tab, the last in front.
    func openSent() {
        let waiting = Syncer.shared.pages
        guard let last = waiting.last else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: waiting.map(\.id))
        for p in waiting { open(external: p.url) }
        save()   // kept before they are ticked off: iOS may end the app at any moment
        for p in waiting { Syncer.shared.opened(p) }
        message = "From \(last.from)"
    }

    func send(_ t: PhoneTab, to d: Sync.Device) {
        guard let u = t.url else { return }
        do { try Syncer.shared.send(u.absoluteString, title: t.title, to: d.id); message = "Sent to \(d.name)" } catch { message = "Couldn’t send it: \(error)" }
    }

    func setSyncing(_ on: Bool) {
        set("sync.icloud", on ? "true" : "false")
        guard on else { return }
        listen()
        // For pages sent here while Toque is away.
        if Sync.folder == nil { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    }

    func set(_ key: String, _ value: String?) { _ = try? Settings.set(key, value, fromGUI: true); changed(settings: true) }

    func setSite(_ t: PhoneTab, _ key: String, _ value: String?) {
        guard let h = t.host else { return }
        if t.isPrivate { t.own[key] = value ?? "" } else { _ = try? store.setSite(h, key: key, value: value.flatMap { try? SiteSettings.validate(key, $0) }, actor: Person.id) }
        changed()
        if key == "paywalls" { content.settingsChanged() }
    }

    /// A site's choice: this private tab's own, or the saved one.
    func site(_ host: String, _ key: String, in t: PhoneTab?) -> Any? {
        if let v = t?.own[key] { return v.isEmpty ? nil : v }
        return store.siteValue(host, key)
    }

    // MARK: Bookmarks

    func isBookmarked(_ t: PhoneTab) -> Bool { _ = changes; return t.url.map { (try? store.isBookmarked($0.absoluteString)) == true } ?? false }

    func toggleBookmark(_ t: PhoneTab) {
        guard let url = t.url?.absoluteString else { return }
        if (try? store.isBookmarked(url)) == true { _ = try? store.removeBookmarks(url: url) }
        else if let id = try? store.addBookmark(url: url, title: t.title.isEmpty ? url : t.title, actor: Person.id), Settings.bool("bookmarks.summarize"), !t.isPrivate {
            let title = t.title, store = store
            Task {
                guard let text = await t.articleText() else { return }
                await Task.detached(priority: .utility) {
                    if let s = try? Store.summarize(url: url, title: title, text: text) { _ = try? store.editBookmark(id: id, summary: s, actor: "model") }
                }.value
                self.changes += 1
            }
        }
        changes += 1
        Syncer.shared.poke()
    }

    // MARK: Between runs

    /// Tabs are kept a moment after each change: iOS may end the app without a word.
    func saveSoon() {
        saving?.cancel()
        saving = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { save() } }
    }
    @ObservationIgnored private var saving: Task<Void, Never>?

    func save() {
        guard Settings.bool("session.restore") else { try? FileManager.default.removeItem(at: Self.dir); return }
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        tab?.snap()
        let keep = tabs.filter { !$0.isPrivate && $0.url != nil }
        for t in keep { t.keepState() }
        let list: [[String: Any]] = keep.map { ["id": $0.id.uuidString, "url": $0.url!.absoluteString, "title": $0.title, "used": $0.used.timeIntervalSince1970, "selected": $0.id == selected] }
        try? Data(JSON.string(list).utf8).write(to: Self.dir.appendingPathComponent("tabs.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func stateFile(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString) }

    private func restore() {
        guard Settings.bool("session.restore"), let d = try? Data(contentsOf: Self.dir.appendingPathComponent("tabs.json")),
              let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
        for r in list {
            guard let id = (r["id"] as? String).flatMap(UUID.init), let url = (r["url"] as? String).flatMap(URL.init) else { continue }
            let t = PhoneTab(id: id)
            t.url = url; t.title = r["title"] as? String ?? ""; t.used = Date(timeIntervalSince1970: r["used"] as? Double ?? 0)
            t.picture = UIImage(contentsOfFile: Self.stateFile(id).path + ".jpg")
            tabs.append(t)
            if r["selected"] as? Bool == true { selected = id }
        }
        (tab ?? tabs.last).map(show)
    }
}
