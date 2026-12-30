import BrowserCore
import Foundation

// What the two apps use to keep devices the same (docs/SYNC.md): it is started with a way to ask for the open
// tabs, looks now and then whether anything changed here, and tells the app what came from elsewhere. The
// work is done off the main thread, on a database connection of its own.

@MainActor
public final class Syncer {
    public static let shared = Syncer()

    public struct Tabs: Sendable, Equatable {
        public var list: [[String]]
        public init(_ l: [(url: String, title: String)]) { list = l.map { [$0.url, $0.title] } }
    }

    private var worker: Worker?, store: Store?
    private var tabs: () -> Tabs = { Tabs([]) }
    private var arrived: (Set<String>) -> Void = { _ in }
    private var name = "", kind = ""
    private var timer: Timer?, soon: Task<Void, Never>?
    private var on: Bool { Sync.isAvailable && Settings.bool("sync.icloud") }

    /// `arrived` hears what changed here, as the topics of `CoreCommands.topics`, and "sync" when only its state did.
    /// "page" says that a page sent to this device waits (`pages`).
    public func start(_ store: Store, name: String, kind: String, tabs: @escaping () -> Tabs, arrived: @escaping (Set<String>) -> Void) {
        self.store = store; self.name = name; self.kind = kind; self.tabs = tabs; self.arrived = arrived
        settingsChanged()
    }

    /// The switch may have been turned.
    public func settingsChanged() {
        if on, worker == nil {
            let w = Worker(name: name, kind: kind) { [weak self] t in Task { @MainActor in self?.took(t) } }
            worker = w
            timer = Timer.scheduledTimer(withTimeInterval: Sync.folder == nil ? 20 : 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            let t = tabs()
            Task { await w.start(t) }
        } else if !on, let w = worker {
            worker = nil; timer?.invalidate(); timer = nil
            Task { await w.leave(); arrived(["sync"]) }
        }
    }

    /// Whether the user is looking at the app: then others' changes are looked for more often.
    public var inFront: () -> Bool = { true }
    private func look() { if let w = worker { let t = tabs(), often = inFront(); Task { await w.look(t, every: often ? 30 : 120) } } }

    /// Something changed here: off it goes in a moment, together with what changes meanwhile.
    public func poke() {
        guard worker != nil, soon == nil else { return }
        soon = Task { try? await Task.sleep(for: .seconds(2)); soon = nil; look() }
    }

    /// Sends and fetches now, and says how it stands.
    public func now() async throws -> String {
        guard Sync.isAvailable else { throw CoreError("this copy was built without iCloud (docs/SYNC.md)") }
        guard let w = worker else { throw CoreError("syncing is off: `\(Brand.cli) settings set sync.icloud on`") }
        return await w.now(tabs())
    }

    /// The app is in front again: what happened elsewhere meanwhile.
    public func fetch() { if let w = worker { let t = tabs(); Task { await w.fetchIfOld(t) } } }

    // The window's side, on the app's own connection to the database.
    private var sync: Sync? { on ? store.flatMap { try? Sync($0) } : nil }
    public var status: String { !Sync.isAvailable ? "This copy was built without iCloud" : store.flatMap { try? Sync($0).status } ?? "" }
    /// The other devices and their tabs, the latest first; none while syncing is off.
    public var devices: [Sync.Device] { (try? sync?.devices()) ?? [] }
    /// The pages sent here that nobody has opened yet.
    public var pages: [Sync.Page] { (try? sync?.pages()) ?? [] }

    /// Sends a page to another device, where it opens in a new tab.
    public func send(_ url: String, title: String, to id: String) throws {
        guard let sync else { throw CoreError(Sync.isAvailable ? "syncing is off: `\(Brand.cli) settings set sync.icloud on`" : "this copy was built without iCloud (docs/SYNC.md)") }
        try sync.send(url, title: title, to: id, from: name)
        look()
    }
    public func opened(_ p: Sync.Page) { try? sync?.opened(p); poke() }

    /// Deletes everything Toque keeps in this iCloud account, and turns syncing off, here and on the other
    /// devices. What is on the devices stays there.
    public func erase() async throws {
        guard Sync.isAvailable else { throw CoreError("this copy was built without iCloud (docs/SYNC.md)") }
        let w = worker ?? Worker(name: name, kind: kind) { _ in }
        try await w.erase()
        worker = nil; timer?.invalidate(); timer = nil
        _ = try Settings.set("sync.icloud", "false")
        arrived(["settings", "sync"])
    }

    private func took(_ t: Set<String>) {
        if t.contains("erased") { worker = nil; timer?.invalidate(); timer = nil; _ = try? Settings.set("sync.icloud", "false"); arrived(["settings", "sync"]); return }
        arrived(t)
    }
}

/// What carries records to and fro.
protocol Carrier: Sendable {
    /// Everything new there taken in, and, the first time, joined with what is here.
    func fetch() async throws
    func send() async throws
    func erase() async throws
    func stop() async
}

actor Worker {
    private let name: String, kind: String, tell: @Sendable (Set<String>) -> Void
    private var sync: Sync?, carrier: (any Carrier)?
    private var before = "", tabs = Syncer.Tabs([]), fetched = Date.distantPast, busy = false

    init(name: String, kind: String, tell: @escaping @Sendable (Set<String>) -> Void) { self.name = name; self.kind = kind; self.tell = tell }

    private func open() throws -> (Sync, any Carrier) {
        if let sync, let carrier { return (sync, carrier) }
        let store = try Store(), s = try Sync(store)
        if !s.joined { try store.backup() }   // the way back, should joining ever go wrong
        let c: any Carrier = Sync.folder.map { FolderCarrier(s, $0, tell) } ?? CloudCarrier(s, Sync.container ?? "", tell)
        sync = s; carrier = c
        return (s, c)
    }

    func start(_ t: Syncer.Tabs) async { _ = await now(t) }

    /// Looks for changes here, and sends them; and for others', when that is `every` seconds ago. Cheap when there are
    /// none. iCloud's pushes would make the second needless, but on a Mac they come late or not at all.
    func look(_ t: Syncer.Tabs, every: Double) async {
        guard let (s, c) = try? open(), !busy else { return }
        if Sync.folder != nil || !s.joined { _ = await now(t); return }
        let due = Date().timeIntervalSince(fetched) >= every
        guard due || version(s) != before || t != tabs else { return }
        await exchange {
            if due { self.fetched = Date(); try await c.fetch() }
            if self.version(s) != self.before || t != self.tabs { try self.gather(s, t) }
            if try !s.pending().isEmpty { try await c.send() }
        }
    }

    func fetchIfOld(_ t: Syncer.Tabs) async { if Date().timeIntervalSince(fetched) > 3 { _ = await now(t) } }

    func now(_ t: Syncer.Tabs) async -> String {
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        let s: Sync, c: any Carrier
        do { (s, c) = try open() } catch { return "Couldn’t start: \(error)" }
        await exchange {
            try await c.fetch()
            self.fetched = Date()
            try self.gather(s, t)
            try await c.send()
        }
        return s.status
    }

    private func gather(_ s: Sync, _ t: Syncer.Tabs) throws {
        before = version(s); tabs = t
        try s.scan()
        try s.setTabs(name: name, kind: kind, t.list.map { ($0[0], $0[1]) })
    }

    private func exchange(_ work: () async throws -> Void) async {
        guard !busy, let s = sync else { return }
        busy = true; defer { busy = false }
        let was = s.status
        do { try await work(); s.setStatus(Sync.good) } catch { s.setStatus(Trouble.words(error)) }
        if s.status != was { tell(["sync"]) }
    }

    /// Tells one state of the data here from another: the database as others write it, and the two files.
    private func version(_ s: Sync) -> String {
        let files = [Paths.settings, Blocklists.rulesFile].map { f in
            ((try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        return "\((try? s.store.db.value("PRAGMA data_version")) ?? 0) \(files)"
    }

    /// Syncing was turned off here: the others stop showing this device's tabs. All else stays, there and here.
    func leave() async {
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        guard let (s, c) = try? open() else { return }
        if s.joined, (try? s.dropTabs()) != nil { try? await c.send() }
        await c.stop()
        carrier = nil; sync = nil
    }

    func erase() async throws {
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        let (s, c) = try open()
        busy = true; defer { busy = false }
        do { try await c.erase() } catch { throw CoreError(Trouble.words(error)) }
        await c.stop()
        try s.reset()
        carrier = nil; sync = nil
    }
}

/// The tests' cloud: a folder.
final class FolderCarrier: Carrier, @unchecked Sendable {
    let sync: Sync, dir: URL, tell: @Sendable (Set<String>) -> Void
    init(_ s: Sync, _ d: URL, _ t: @escaping @Sendable (Set<String>) -> Void) { sync = s; dir = d; tell = t }
    private var erased = false
    private var gone: URL { dir.appendingPathComponent(".erased") }

    func fetch() async throws { try exchange() }
    func send() async throws { try exchange() }
    private func exchange() throws {
        guard !erased else { return }
        if !sync.joined { try? FileManager.default.removeItem(at: gone) }
        if FileManager.default.fileExists(atPath: gone.path) { erased = true; try sync.reset(); tell(["erased"]); return }
        var t = try FolderCloud.exchange(sync, dir)
        t = try rebuilt(t)
        if !t.isEmpty { tell(t) }
    }
    func erase() async throws {
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) { try FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
        try Data().write(to: gone)
    }
    func stop() async {}
}

/// New blocking rules are converted before the app is told of them.
func rebuilt(_ t: Set<String>) throws -> Set<String> {
    if t.contains("blocking") { _ = try? Blocklists.build() }
    return t
}
