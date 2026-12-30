import Foundation
import Security

// Real iCloud, with made-up data: two pretend devices, each with a database and a CKSyncEngine of its own, meet in
// the container's Development side, which no installed copy uses (scripts/cloud-check.sh). It ends by erasing it.

struct Wrong: Error, CustomStringConvertible { let description: String }
func rights(_ k: String) -> Any? { SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, k as CFString, nil) } }
let container = (rights("com.apple.developer.icloud-container-identifiers") as? [String])?.first ?? ""
guard rights("com.apple.developer.icloud-container-environment") as? String == "Development", Paths.isScratch, !container.isEmpty else { print("only for the Development side, in a scratch home"); exit(2) }

final class Heard: @unchecked Sendable {
    private let lock = NSLock(); private var all = Set<String>()
    func add(_ t: Set<String>) { lock.withLock { all.formUnion(t) } }
    func has(_ t: String) -> Bool { lock.withLock { all.contains(t) } }
    /// News comes a moment after the call that brought it.
    func hears(_ t: String) async -> Bool { for _ in 0..<50 where !has(t) { try? await Task.sleep(for: .milliseconds(100)) }; return has(t) }
    func take() -> Set<String> { lock.withLock { defer { all = [] }; return all } }
}
final class Reach: @unchecked Sendable { var carrier: CloudCarrier? }
final class Device {
    let name: String, store: Store, sync: Sync, heard = Heard()
    var carrier: CloudCarrier
    init(_ n: String) throws {
        name = n; store = try Store(path: Paths.home.appendingPathComponent("\(n).sqlite").path); sync = try Sync(store)
        carrier = CloudCarrier(sync, container, { [heard] in heard.add($0) })
    }
    /// An app that answers news by sending something itself, which Apple's engine takes for a mistake, and ends
    /// the app for, if it can be traced back to its own telling of the news.
    func answering() async {
        await carrier.stop()
        let reach = Reach()
        carrier = CloudCarrier(sync, container, { [heard] t in heard.add(t); Task { try? await reach.carrier?.send(); heard.add(["answered"]) } })
        reach.carrier = carrier
    }
    /// As the app does it: what is new there, then what is new here.
    func exchange() async throws { try await carrier.fetch(); try sync.scan(); try sync.setTabs(name: name, kind: "mac", [("https://tab.example/\(name)", "Tab")]); try await carrier.send() }
    /// The app quit and opened again.
    func restart() async { await carrier.stop(); carrier = CloudCarrier(sync, container, { [heard] in heard.add($0) }) }
    func marks() throws -> [String] { try store.bookmarks().map { "\($0["url"]!) \($0["title"]!) \(($0["tags"] as! [String]).sorted())" }.sorted() }
    func visits() throws -> [String] { try store.db.rows("SELECT p.url, v.at FROM visits v JOIN pages p ON p.id=v.page_id").map { "\($0["url"]!) \(Sync.stamp($0["at"] as! Double) / 10)" }.sorted() }
    func edit(_ u: String, title: String) throws { _ = try store.editBookmark(id: store.bookmarkID(url: u)!, title: title, actor: "user") }
}
func check(_ what: String, _ ok: Bool, _ why: @autoclosure () throws -> String = "") throws {
    print("\(ok ? "ok   " : "FAIL ") \(what)")
    if !ok { throw Wrong(description: try why()) }
}
func timed(_ what: String, _ work: () async throws -> Void) async throws {
    let t = Date(); try await work(); print(String(format: "      %@: %.1f s", what, Date().timeIntervalSince(t)))
}

func run(_ a: Device, _ b: Device) async throws {
    try await a.carrier.erase(); await a.restart()   // what a stopped run left
    for i in 0..<3 { try a.store.addBookmark(url: "https://a.example/\(i)", title: "A\(i)", actor: "user") }
    for i in 0..<2 { try b.store.addBookmark(url: "https://b.example/\(i)", title: "B\(i)", actor: "user") }
    try b.store.addBookmark(url: "https://a.example/0", title: "A0", actor: "user")
    for i in 0..<450 { try a.store.addVisit(url: "https://old.example/\(i)", title: "v", actor: "user") }
    try b.store.addVisit(url: "https://other.example/", title: "v", actor: "user")
    try await timed("first device joins") { try await a.exchange() }
    try await timed("second device joins") { try await b.exchange() }
    try await a.exchange()
    try check("joining puts both together", try a.marks().count == 5 && a.marks() == b.marks(), "\(try a.marks())\n\(try b.marks())")
    try check("and the history", try a.visits().count == 451 && a.visits() == b.visits(), "\(try a.visits().count) \(try b.visits().count)")

    // The same bookmark changed on both before they speak: iCloud refuses the second, which is merged and sent again.
    try a.edit("https://a.example/1", title: "changed")
    try b.store.tagBookmark(id: b.store.bookmarkID(url: "https://a.example/1")!, add: ["tag"], remove: [], actor: "user")
    try a.sync.scan(); try b.sync.scan()
    await b.answering()
    try await a.carrier.send(); try await b.carrier.send()
    let answered = await b.heard.hears("answered")
    try check("news answered by sending does not end the app", answered)
    try await a.exchange(); try await b.exchange()
    try check("both changes to one bookmark stay", try a.marks() == b.marks() && a.marks().contains { $0.contains("changed") && $0.contains("tag") }, "\(try a.marks())\n\(try b.marks())")

    _ = try b.store.removeBookmarks(url: "https://a.example/2", actor: "user")
    _ = try b.store.forgetHistory(host: "old.example", apply: true)
    try await b.exchange(); await a.restart(); try await a.exchange()
    try check("a deletion arrives, after a restart", try a.marks().count == 4 && a.marks() == b.marks())
    try check("forgotten history goes everywhere", try a.visits() == b.visits() && a.visits().count == 1, "\(try a.visits().count)")

    guard let to = try a.sync.devices().first(where: { $0.name == b.name }) else { throw Wrong(description: "no other device") }
    try check("the other device's tabs", to.tabs.count == 1)
    try a.sync.send("https://sent.example/", title: "Sent", to: to.id, from: a.name)
    _ = b.heard.take()
    try await timed("a page sent") { try await a.carrier.send(); try await b.carrier.fetch() }
    let p = try b.sync.pages()
    let page = await b.heard.hears("page")
    try check("a page sent arrives", p.map { "\($0.url)" } == ["https://sent.example/"] && page)
    try b.sync.opened(p[0]); try await b.exchange(); try await a.exchange()
    try check("and is gone once opened", try a.sync.pending().isEmpty && b.sync.pages().isEmpty)

    try a.sync.scan(); try b.sync.scan()
    try check("nothing left to send", try a.sync.pending().isEmpty && b.sync.pending().isEmpty)
    try await a.carrier.erase()
    try await b.carrier.fetch()
    let erased = await b.heard.hears("erased")
    try check("erasing turns the other off and keeps its bookmarks", erased && !b.sync.joined && (try b.marks().count) == 4)
    try a.sync.reset(); await a.restart(); await b.restart()   // as Worker.erase does, and the switch
    try await a.exchange(); try await b.exchange(); try await a.exchange()
    try check("and turned on again, they meet anew", try a.sync.joined && b.sync.joined && a.marks().count == 4 && a.marks() == b.marks(), "\(a.sync.joined) \(b.sync.joined) \(try a.marks())\n\(try b.marks())")

    // The app's own way of looking, on a timer and with no push: a third device, with the scratch home's database.
    let w = Worker(name: "Three", kind: "mac") { _ in }, here = try Store(), none = Syncer.Tabs([])
    await w.start(none)
    try a.store.addBookmark(url: "https://a.example/late", title: "Late", actor: "user"); try await a.exchange()
    await w.look(none, every: 3600)
    try check("a look before its time asks nothing", try here.bookmarkID(url: "https://a.example/late") == nil)
    try await timed("a timed look") { await w.look(none, every: 0) }
    try check("a timed look brings what changed elsewhere", try here.bookmarkID(url: "https://a.example/late") != nil)
    try here.addBookmark(url: "https://three.example/", title: "Three", actor: "user")
    await w.look(none, every: 3600); try await a.exchange()
    try check("and sends what changed here at once", try a.store.bookmarkID(url: "https://three.example/") != nil)
    await w.leave()
    try await a.carrier.erase()
}

let a = try Device("One"), b = try Device("Two")
let limit = Task { try await Task.sleep(for: .seconds(150)); print("FAIL  too slow: iCloud did not answer in time"); exit(1) }
do { try await run(a, b); print("cloud-check: all passed"); exit(0) } catch {
    print("\(error)"); if !(error is Wrong) { print(Trouble.words(error)) }
    try? await a.carrier.erase()
    exit(1)
}
