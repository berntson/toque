import CryptoKit
import Foundation
#if os(macOS)
import IOKit
#endif

// Keeping one person's devices the same (24 December 2026; docs/SYNC.md): bookmarks, choices about sites
// and searching, blocking rules, history and open tabs. This half knows nothing of iCloud: it says what is
// to be sent and takes in what came. CloudSync (Sources/CloudSync) carries it; FolderCloud below does in tests.
//
// It compares rather than listens. `sync_items` holds, for each thing kept in step, its merged state (`body`)
// and how this device last saw it (`seen`); `scan` finds what is different here now, whoever changed it (the
// window, `toque`, a hand in settings.json). A bookmark, a site, the settings and the rules are fields, each with
// the time it was changed, and the later change of a field wins. Visits go in batches that only the device
// they were made on writes; forgetting is a record of its own, which every device obeys.

public final class Sync: @unchecked Sendable {
    public struct Incoming: Sendable {
        public let name: String, payload: Data, record: Data
        public init(name: String, payload: Data, record: Data) { self.name = name; self.payload = payload; self.record = record }
    }
    public struct Outgoing: Sendable { public let name: String, payload: Data?, record: Data?, mark: Int }   // no payload: delete it
    public struct Device: Sendable { public let id: String, name: String, kind: String, at: Double, tabs: [(url: String, title: String)] }

    typealias Fields = [String: [Any]]   // name: [value or NSNull, when it was changed]

    static let actor = "icloud"
    static let batch = 200              // visits in one record
    static let longest = 2000           // characters of an address; a longer one stays here
    static let year = 400 * 86400.0     // how long a deletion is remembered for a device that was away

    public let store: Store
    private var db: Database { store.db }
    private let lock = NSRecursiveLock()

    public init(_ store: Store) throws {
        self.store = store
        let machine = Sync.machine
        if try meta("device") == nil || meta("machine") != machine {   // a database copied to another Mac is another device
            try setMeta("device", String(UUID().uuidString.lowercased().prefix(13)))
            try setMeta("machine", machine)
            try setMeta("full", "1")
            try db.run("DELETE FROM sync_items WHERE kind = 'tabs'")
        }
    }

    static let tables = """
        CREATE TABLE IF NOT EXISTS sync_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT;
        CREATE TABLE IF NOT EXISTS sync_items(
          kind TEXT NOT NULL, key TEXT NOT NULL, body TEXT NOT NULL, seen TEXT NOT NULL DEFAULT '{}',
          name TEXT UNIQUE, record BLOB, dirty INTEGER NOT NULL DEFAULT 0, mark INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY(kind, key)) STRICT;
        CREATE TABLE IF NOT EXISTS sync_visits(
          visit_id INTEGER PRIMARY KEY REFERENCES visits(id) ON DELETE CASCADE,
          device TEXT NOT NULL, remote INTEGER NOT NULL, UNIQUE(device, remote)) STRICT;
        """

    // MARK: Whether, and where

    /// The iCloud container this copy may use (Info.plist's `ToqueCloud`); a copy signed without one has no syncing.
    public static var container: String? { (Bundle.main.object(forInfoDictionaryKey: "ToqueCloud") as? String).flatMap { $0.isEmpty ? nil : $0 } }
    /// A folder in place of iCloud, for a scratch instance (`TOQUE_SYNC_FOLDER`). A scratch instance never meets iCloud.
    public static var folder: URL? {
        guard Paths.isScratch, let f = ProcessInfo.processInfo.environment["\(Brand.env)_SYNC_FOLDER"], !f.isEmpty else { return nil }
        return URL(fileURLWithPath: f)
    }
    public static var isAvailable: Bool { folder != nil || (!Paths.isScratch && container != nil) }

    private static var machine: String {
        #if os(macOS)
        let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(e) }
        let id = IORegistryEntryCreateCFProperty(e, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? "mac"
        #else
        let id = "phone"   // an app's data does not leave its iPhone but in a backup, which replaces the phone
        #endif
        return SHA256.hash(data: Data(id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public var device: String { (try? meta("device")) ?? "" }
    public func meta(_ k: String) throws -> String? { try db.value("SELECT value FROM sync_meta WHERE key=?", [k]) as? String }
    public func setMeta(_ k: String, _ v: String?) throws {
        if let v { try db.run("INSERT INTO sync_meta(key, value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE value != excluded.value", [k, v]) }
        else { try db.run("DELETE FROM sync_meta WHERE key=?", [k]) }
    }
    /// Whether what iCloud held has been taken in once. Until then nothing here is changed or sent.
    public var joined: Bool { (try? meta("joined")) == "1" }

    /// Forgets all about syncing, and leaves the bookmarks, history and the rest as they are: another
    /// account, or what iCloud held was deleted.
    public func reset() throws {
        lock.lock(); defer { lock.unlock() }
        try db.transaction {
            try db.run("DELETE FROM sync_items"); try db.run("DELETE FROM sync_visits")
            try db.run("DELETE FROM sync_meta WHERE key IN ('joined', 'engine', 'token', 'secret', 'last', 'top', 'forgets')")
            // Visits that came from elsewhere are this device's own from here on.
            try setMeta("device", String(UUID().uuidString.lowercased().prefix(13)))
            try setMeta("full", "1")
        }
    }

    // MARK: Items

    private struct Item { var kind: String, key: String, body: [String: Any], seen: [String: Any], dirty: Int }

    private static func parse(_ s: Any?) -> [String: Any] {
        (s as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    }
    private static func text(_ v: Any) -> String { JSON.string(v, pretty: false) }

    private func items(_ kind: String) throws -> [String: Item] {
        Dictionary(uniqueKeysWithValues: try db.rows("SELECT key, body, seen, dirty FROM sync_items WHERE kind=?", [kind]).map { r in
            let k = r["key"] as! String
            return (k, Item(kind: kind, key: k, body: Sync.parse(r["body"]), seen: Sync.parse(r["seen"]), dirty: r["dirty"] as? Int ?? 0))
        })
    }
    private func item(_ kind: String, _ key: String) throws -> Item? {
        try db.rows("SELECT body, seen, dirty FROM sync_items WHERE kind=? AND key=?", [kind, key]).first.map {
            Item(kind: kind, key: key, body: Sync.parse($0["body"]), seen: Sync.parse($0["seen"]), dirty: $0["dirty"] as? Int ?? 0)
        }
    }
    /// `dirty`: 1 to send, 2 to delete there, 0 in step, nil as it was.
    private func put(_ kind: String, _ key: String, _ body: [String: Any], seen: [String: Any] = [:], dirty: Int?) throws {
        try db.run("""
            INSERT INTO sync_items(kind, key, body, seen, dirty, mark) VALUES(?1,?2,?3,?4,coalesce(?5,0),1)
            ON CONFLICT(kind, key) DO UPDATE SET body=?3, seen=?4, dirty=coalesce(?5,dirty), mark=mark+(body != ?3 OR coalesce(?5,dirty) != dirty)
            """, [kind, key, Sync.text(body), Sync.text(seen), dirty])
    }

    // MARK: Fields

    /// Times travel as whole microseconds: a fraction does not come back from JSON quite as it went.
    static func stamp(_ t: Double) -> Int { Int((t * 1e6).rounded()) }
    static func same(_ a: Any?, _ b: Any?) -> Bool { text(a ?? NSNull()) == text(b ?? NSNull()) }
    static func time(_ f: [Any]?) -> Int { (f?.last as? NSNumber)?.intValue ?? 0 }
    static func value(_ f: [Any]?) -> Any? { f?.first.flatMap { $0 is NSNull ? nil : $0 } }
    static func fields(_ body: [String: Any]) -> Fields { (body["f"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? [Any]).flatMap { $0.count == 2 ? $0 : nil } } }
    static func gone(_ body: [String: Any]) -> Int { (body["gone"] as? NSNumber)?.intValue ?? 0 }
    static func isGone(_ body: [String: Any]) -> Bool { gone(body) > 0 && fields(body).isEmpty }

    /// Two states of one thing as one, the same whichever comes first: of each field the later change (of two at
    /// the same moment, the greater), and gone only if nothing was changed after it was taken away.
    static func merge(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        var f = fields(a)
        for (k, v) in fields(b) {
            guard let old = f[k] else { f[k] = v; continue }
            if time(v) > time(old) || (time(v) == time(old) && text(v[0]) > text(old[0])) { f[k] = v }
        }
        let g = max(gone(a), gone(b))
        if g > 0, f.values.allSatisfy({ time($0) <= g }) { f = [:] }   // nothing of a deleted thing is kept
        return g > 0 ? ["f": f, "gone": g] : ["f": f]
    }

    private static let fieldKinds = ["bookmark", "site", "settings", "rules"]
    private static let bookmarkText = ["title", "folder", "note", "note_by", "summary", "summary_by", "added_by"]

    /// The person's word for themselves differs between databases ("user", or an older one's own).
    private static func out(_ who: Any?) -> Any { (who as? String) == Person.id ? "user" : who ?? "" }
    private static func home(_ who: Any?) -> String { (who as? String).map(Person.canonical) ?? "" }

    /// Everything of one kind as it stands here: key, its fields' values, and when it was last changed if known.
    private func here(_ kind: String, only: String? = nil) throws -> [String: (values: [String: Any], at: Double?)] {
        switch kind {
        case "bookmark":
            var out: [String: (values: [String: Any], at: Double?)] = [:]
            let tags = Dictionary(grouping: try db.rows("SELECT bookmark_id, tag FROM bookmark_tags")) { $0["bookmark_id"] as! Int }
            for r in try db.rows("SELECT b.*, p.url FROM bookmarks b JOIN pages p ON p.id = b.page_id WHERE b.owner = '\(Person.id)'" + (only == nil ? "" : " AND p.url = ?"), only.map { [$0] } ?? []) {
                guard let url = r["url"] as? String, url.count <= Sync.longest else { continue }
                var v: [String: Any] = ["position": r["position"] ?? 0, "added_at": Sync.stamp(r["added_at"] as? Double ?? 0)]
                for k in Sync.bookmarkText { v[k] = k.hasSuffix("_by") ? Sync.out(r[k]) : r[k] }
                for t in tags[r["id"] as! Int] ?? [] { v["tag:\(t["tag"]!)"] = true }
                out[url] = (v, r["updated_at"] as? Double ?? r["added_at"] as? Double)
            }
            return out
        case "site":
            var out: [String: (values: [String: Any], at: Double?)] = [:]
            for r in try store.sites() {
                let v = (r["settings"] as? [String: Any] ?? [:]).filter { Carry.siteKeys.contains($0.key) }
                if !v.isEmpty { out[r["host"] as! String] = (v, r["updated_at"] as? Double) }
            }
            return out
        case "settings": return ["settings": (try Settings.overrides().filter { Carry.settingKeys.contains($0.key) }, nil)]
        case "rules": return ["rules": (Dictionary(Blocklists.numberedRules().map(\.1).filter { Carry.plain($0) && $0.count <= Sync.longest }.map { ($0, true) }, uniquingKeysWith: { a, _ in a }), nil)]
        default: return [:]
        }
    }

    // MARK: What changed here

    /// Finds what is different here since last time and marks it to be sent. Nothing until `join`.
    public func scan() throws {
        lock.lock(); defer { lock.unlock() }
        guard joined else { return }
        let t = now()
        for kind in Sync.fieldKinds {
            guard let mine = try? here(kind) else { continue }   // settings.json that does not parse says nothing
            var known = try items(kind)
            for (key, h) in mine {
                let i = known.removeValue(forKey: key)
                var f = Sync.fields(i?.body ?? [:]), changed = false
                // When it was changed, if that is on record since the last look; else now.
                let last = Double(try meta("last") ?? "") ?? 0
                let when = Sync.stamp(h.at.flatMap { $0 > last && $0 <= t ? $0 : nil } ?? t)
                func set(_ k: String, _ v: Any) { f[k] = [v, max(when, Sync.time(f[k]) + 1, Sync.gone(i?.body ?? [:]) + 1)]; changed = true }
                for (k, v) in h.values where !Sync.same(v, i?.seen[k]) { set(k, v) }
                for k in (i?.seen ?? [:]).keys where h.values[k] == nil { set(k, NSNull()) }
                guard changed else { continue }
                // Back after it was deleted: all of it is new.
                if let b = i?.body, Sync.isGone(b) { for (k, v) in h.values { set(k, v) } }
                try put(kind, key, Sync.merge(i?.body ?? [:], ["f": f]), seen: h.values, dirty: 1)
            }
            for (key, i) in known where !i.seen.isEmpty {   // was here, and is not now
                if kind == "bookmark" {
                    let latest = Sync.fields(i.body).values.map { Sync.time($0) }.max() ?? 0
                    try put(kind, key, ["f": [String: Any](), "gone": max(Sync.stamp(t), latest + 1)], dirty: 1)
                } else {
                    var f = Sync.fields(i.body)
                    for k in i.seen.keys { f[k] = [NSNull(), max(Sync.stamp(t), Sync.time(f[k]) + 1)] }
                    try put(kind, key, ["f": f], dirty: 1)
                }
            }
        }
        try scanVisits(t)
        // What was deleted long ago need not be remembered, there or here.
        for kind in ["bookmark", "forget"] {
            for (key, i) in try items(kind) where i.dirty != 2 {
                let at = kind == "forget" ? (i.body["at"] as? NSNumber)?.intValue ?? 0 : Sync.isGone(i.body) ? Sync.gone(i.body) : Sync.stamp(t)
                if at < Sync.stamp(t - Sync.year) { try put(kind, key, i.body, dirty: 2) }
            }
        }
        for (key, i) in try items("page") where i.dirty != 2 && Sync.sentAt(i.body) < t - Sync.waits { try put("page", key, i.body, dirty: 2) }
        try setMeta("last", "\(t)")
    }

    // MARK: Visits

    /// The batches holding visits made here that are new or changed: all of them after something was forgotten.
    private func scanVisits(_ t: Double) throws {
        let all = try meta("full") != nil
        let top = Int(try meta("top") ?? "") ?? 0, last = Double(try meta("last") ?? "") ?? 0
        // A title comes a moment after the visit it belongs to, so the last few minutes are looked at again.
        let own = "v.actor != 'claude' AND v.id NOT IN (SELECT visit_id FROM sync_visits)"
        let some = all ? "1" : "v.id / \(Sync.batch) IN (SELECT id / \(Sync.batch) FROM visits WHERE at > \(last - 300) OR id > \(top))"
        var batches: [Int: [String: Any]] = [:]
        for r in try db.rows("SELECT v.id, v.at, v.count, v.actor, p.url, p.title FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(own) AND \(some)") {
            guard let id = r["id"] as? Int, let url = r["url"] as? String, url.count <= Sync.longest else { continue }
            batches[id / Sync.batch, default: [:]]["\(id)"] = [url, String((r["title"] as? String ?? "").prefix(300)), Sync.stamp(r["at"] as! Double), r["count"]!, Sync.out(r["actor"])] as [Any]
        }
        let me = device
        for (n, v) in batches {
            let key = "\(me)/\(n)", old = try item("history", key)
            if old == nil || old!.dirty == 2 || !Sync.same(old!.body["v"], v) { try put("history", key, ["v": v], dirty: 1) }
        }
        if all {
            for (key, i) in try items("history") where key.hasPrefix(me + "/") && i.dirty != 2 && batches[Int(key.split(separator: "/").last ?? "") ?? -1] == nil {
                try put("history", key, ["v": [String: Any]()], dirty: 2)
            }
            try setMeta("full", nil)
        }
        try setMeta("top", "\((try db.value("SELECT max(id) FROM visits") as? Int) ?? 0)")
    }

    /// What was forgotten, told to the other devices without naming it: a page or site as a hash of its own salt.
    private struct Forget {
        let salt: String, url: String?, host: String?, after: Int, before: Int, at: Int
        init(_ b: [String: Any]) {
            func n(_ k: String, _ d: Int) -> Int { (b[k] as? NSNumber)?.intValue ?? d }
            salt = b["salt"] as? String ?? ""; url = b["url"] as? String; host = b["host"] as? String
            after = n("after", 0); before = n("before", .max); at = n("at", 0)
        }
        static func hash(_ s: String, _ salt: String) -> String { SHA256.hash(data: Data((salt + "\n" + s).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
        func covers(_ u: String, _ t: Int) -> Bool {
            guard t <= at, t >= after, t < before else { return false }
            if let url, Forget.hash(u, salt) != url { return false }
            if let host {
                var h = Store.siteHost(hostOf(u)), hit = false
                while !h.isEmpty, !hit {
                    hit = Forget.hash(h, salt) == host
                    guard let dot = h.firstIndex(of: ".") else { break }
                    h = String(h[h.index(after: dot)...])
                }
                if !hit { return false }
            }
            return true
        }
    }

    /// Called by `Store.forgetHistory` as it forgets, in its transaction.
    static func forgotten(_ store: Store, url: String?, host: String?, after: Double?, before: Double?, expired: Bool) throws {
        guard try store.db.value("SELECT value FROM sync_meta WHERE key='joined'") as? String == "1" else { return }
        let s = try Sync(store)
        try s.setMeta("full", "1")
        guard !expired else { return }   // too old for this device is not too old for another
        let salt = UUID().uuidString
        var b: [String: Any] = ["salt": salt, "at": Sync.stamp(now())]
        if let url { b["url"] = Forget.hash(url, salt) }
        if let host { b["host"] = Forget.hash(Store.siteHost(host), salt) }
        if let after { b["after"] = Sync.stamp(after) }
        if let before { b["before"] = Sync.stamp(before) }
        try s.put("forget", UUID().uuidString.lowercased(), b, dirty: 1)
        try s.scrub([Forget(b)])
    }

    /// Takes what was forgotten out of the other devices' batches, there too, whether or not they are ever on again.
    private func scrub(_ forgets: [Forget]) throws {
        let me = device
        for (key, i) in try items("history") where !key.hasPrefix(me + "/") && i.dirty != 2 {
            let v = i.body["v"] as? [String: Any] ?? [:]
            let left = Sync.without(v, forgets)
            if left.count < v.count { try put("history", key, ["v": left], dirty: left.isEmpty ? 2 : 1) }
        }
    }
    private static func without(_ v: [String: Any], _ forgets: [Forget]) -> [String: Any] {
        forgets.isEmpty ? v : v.filter { _, x in
            guard let x = x as? [Any], x.count >= 5, let u = x[0] as? String, let t = (x[2] as? NSNumber)?.intValue else { return false }
            return !forgets.contains { $0.covers(u, t) }
        }
    }

    /// Another device's visits, put with the ones here.
    private func takeVisits(_ from: String, _ v: [String: Any]) throws -> Bool {
        let oldest = Settings.historyDays.map { now() - $0 * 86400 } ?? 0
        var changed = false
        try db.transaction {
            for (id, x) in v {
                guard let id = Int(id), let x = x as? [Any], x.count >= 5, let url = x[0] as? String, url.hasPrefix("http"),
                      let title = x[1] as? String, let at = (x[2] as? NSNumber).map({ $0.doubleValue / 1e6 }), let count = (x[3] as? NSNumber)?.intValue,
                      let who = x[4] as? String, who != "claude", at >= oldest, at < now() + 86400 else { continue }
                if let r = try db.rows("SELECT s.visit_id, v.at, v.count, p.url FROM sync_visits s JOIN visits v ON v.id = s.visit_id JOIN pages p ON p.id = v.page_id WHERE s.device=? AND s.remote=?", [from, id]).first {
                    if r["url"] as? String == url {
                        if Sync.stamp(r["at"] as? Double ?? 0) != Sync.stamp(at) || r["count"] as? Int != count {
                            try db.run("UPDATE visits SET at=?, count=? WHERE id=?", [at, count, r["visit_id"]]); changed = true
                        }
                        _ = try store.pageID(url: url, title: title)
                        continue
                    }
                    // Its number was given to another visit (a database put back from a backup): the one here stays.
                    try db.run("DELETE FROM sync_visits WHERE device=? AND remote=?", [from, id])
                }
                let page = try store.pageID(url: url, title: title)
                // The same visit by another way: a database copied between Macs, or both imported from one browser.
                if try db.value("SELECT 1 FROM visits WHERE page_id=? AND abs(at - ?) < 0.000002 AND actor != 'claude'", [page, at]) != nil { continue }
                try db.run("INSERT INTO visits(page_id, at, count, actor) VALUES(?,?,?,?)", [page, at, max(1, count), Sync.home(who)])
                try db.run("INSERT INTO sync_visits(visit_id, device, remote) VALUES(?,?,?)", [db.lastID, from, id])
                changed = true
            }
        }
        return changed
    }

    private func obey(_ f: Forget) throws -> Bool {
        let hit = try db.rows("SELECT v.id, v.at, p.url FROM visits v JOIN pages p ON p.id = v.page_id WHERE v.actor != 'claude' AND v.at <= ? AND v.at >= ?",
                              [Double(f.at) / 1e6 + 1, Double(f.after) / 1e6 - 1]).filter { f.covers($0["url"] as! String, Sync.stamp($0["at"] as! Double)) }.compactMap { $0["id"] as? Int }
        guard !hit.isEmpty else { return false }
        try store.dropVisits(hit)
        try setMeta("full", "1")
        return true
    }

    // MARK: Open tabs

    /// This device's tabs, for the others to see. Only web pages; the caller leaves private ones out.
    public func setTabs(name: String, kind: String, _ tabs: [(url: String, title: String)]) throws {
        lock.lock(); defer { lock.unlock() }
        guard joined else { return }
        let list = tabs.filter { $0.url.hasPrefix("http") && $0.url.count <= Sync.longest }.prefix(500).map { [$0.url, String($0.title.prefix(300))] }
        let was = try item("tabs", device), old = was?.body ?? [:]
        guard !Sync.same(old["tabs"], Array(list)) || old["name"] as? String != name || was?.dirty == 2 || now() - ((old["at"] as? NSNumber)?.doubleValue ?? 0) > 86400 else { return }
        try put("tabs", device, ["name": name, "kind": kind, "at": now().rounded(), "tabs": Array(list)], dirty: 1)
    }

    public func dropTabs() throws { try db.run("UPDATE sync_items SET dirty=2, mark=mark+1 WHERE kind='tabs' AND key=?", [device]) }

    /// The other devices seen this month, the latest first.
    public func devices() throws -> [Device] {
        try items("tabs").compactMap { key, i in
            guard key != device, i.dirty != 2, let at = (i.body["at"] as? NSNumber)?.doubleValue, at > now() - 31 * 86400 else { return nil }
            let tabs = (i.body["tabs"] as? [[String]] ?? []).filter { $0.count == 2 && ["http", "https"].contains(URL(string: $0[0])?.scheme?.lowercased() ?? "") }
            return Device(id: key, name: i.body["name"] as? String ?? "Another device", kind: i.body["kind"] as? String ?? "", at: at, tabs: tabs.map { ($0[0], $0[1]) })
        }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    // MARK: Pages sent to one device

    /// A page somebody sent to this device, until it is opened.
    public struct Page: Sendable { public let id: String, url: URL, title: String, from: String }
    static let waits = 30 * 86400.0      // a page nobody opened is given up after a month
    private static func sentAt(_ b: [String: Any]) -> Double { (b["at"] as? NSNumber)?.doubleValue ?? 0 }

    /// Puts a page on its way to one of `devices()`.
    public func send(_ url: String, title: String, to id: String, from name: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let u = URL(string: url), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), url.count <= Sync.longest else { throw CoreError("only a web page can be sent") }
        guard try devices().contains(where: { $0.id == id }) else { throw CoreError("no such device") }
        try put("page", "\(id)/\(UUID().uuidString.lowercased())", ["url": url, "title": String(title.prefix(300)), "from": name, "at": now().rounded()], dirty: 1)
    }

    /// The pages waiting for this device, oldest first.
    public func pages() throws -> [Page] {
        let me = device + "/"
        return try items("page").filter { $0.key.hasPrefix(me) && $0.value.dirty != 2 }.sorted { (Sync.sentAt($0.value.body), $0.key) < (Sync.sentAt($1.value.body), $1.key) }.compactMap { key, i in
            guard let u = (i.body["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
            return Page(id: key, url: u, title: i.body["title"] as? String ?? "", from: i.body["from"] as? String ?? "another device")
        }
    }
    /// It was opened: gone here, and there at the next exchange.
    public func opened(_ p: Page) throws { try db.run("UPDATE sync_items SET dirty=2, mark=mark+1 WHERE kind='page' AND key=?", [p.id]) }

    // MARK: Sending

    private static let keyRecord = "key"

    /// The account's own secret, which record names are made with, so that they say nothing of what is in them.
    private func name(_ kind: String, _ key: String, _ secret: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: Data((kind + "\n" + key).utf8), using: secret).prefix(20).map { String(format: "%02x", $0) }.joined()
    }

    static func pack(_ kind: String, _ key: String, _ body: [String: Any]) throws -> Data {
        try (Data(text(["v": 1, "kind": kind, "key": key, "body": body]).utf8) as NSData).compressed(using: .zlib) as Data
    }
    static func unpack(_ d: Data) -> (kind: String, key: String, body: [String: Any])? {
        guard let raw = try? (d as NSData).decompressed(using: .zlib) as Data, let o = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              (o["v"] as? Int ?? 99) == 1, let k = o["kind"] as? String, let key = o["key"] as? String, let b = o["body"] as? [String: Any] else { return nil }
        return (k, key, b)
    }

    /// What is to go: only the secret until iCloud has one.
    public func pending() throws -> [Outgoing] {
        lock.lock(); defer { lock.unlock() }
        guard joined else { return [] }
        if try db.value("SELECT 1 FROM sync_items WHERE kind='secret'") == nil {
            let s = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            try put("secret", "secret", ["secret": s], dirty: 1)
            try db.run("UPDATE sync_items SET name=? WHERE kind='secret'", [Sync.keyRecord])
        }
        if try db.value("SELECT 1 FROM sync_items WHERE kind='secret' AND record IS NOT NULL") == nil { return try outgoing("kind='secret'") }
        guard let s = try item("secret", "secret")?.body["secret"] as? String, let d = Data(base64Encoded: s) else { throw CoreError("the syncing key is damaged") }
        for r in try db.rows("SELECT kind, key FROM sync_items WHERE name IS NULL AND dirty != 0") {
            let k = r["kind"] as! String, key = r["key"] as! String
            try db.run("UPDATE sync_items SET name=? WHERE kind=? AND key=?", [name(k, key, SymmetricKey(data: d)), k, key])
        }
        // What was never there need not be deleted there.
        try db.run("DELETE FROM sync_items WHERE dirty=2 AND record IS NULL")
        return try outgoing("dirty != 0")
    }
    private func outgoing(_ sql: String) throws -> [Outgoing] {
        try db.rows("SELECT kind, key, body, name, record, dirty, mark FROM sync_items WHERE \(sql) ORDER BY kind = 'history', kind, key").map { r in
            Outgoing(name: r["name"] as! String, payload: r["dirty"] as? Int == 2 ? nil : try Sync.pack(r["kind"] as! String, r["key"] as! String, Sync.parse(r["body"])),
                     record: r["record"] as? Data, mark: r["mark"] as! Int)
        }
    }
    public func outgoing(name: String) throws -> Outgoing? {
        lock.lock(); defer { lock.unlock() }
        return try db.value("SELECT 1 FROM sync_items WHERE name=? AND dirty != 0", [name]) == nil ? nil : try outgoing("name = '\(name.filter(\.isLetterOrDigit))'").first
    }

    /// It arrived, as the version `record` describes. Changed again since (`mark`), it still has to go.
    public func sent(_ name: String, record: Data, mark: Int?) throws {
        lock.lock(); defer { lock.unlock() }
        try db.run("UPDATE sync_items SET record=?2, dirty=CASE WHEN mark=?3 AND dirty=1 THEN 0 ELSE dirty END WHERE name=?1", [name, record, mark ?? -1])
    }
    public func removed(_ name: String) throws {
        lock.lock(); defer { lock.unlock() }
        try db.run("DELETE FROM sync_items WHERE name=? AND dirty=2", [name])
        try db.run("UPDATE sync_items SET record=NULL WHERE name=?", [name])
    }

    /// It is not there any more, though nobody here deleted it: the next time it goes as new.
    public func lost(_ name: String) throws { try db.run("UPDATE sync_items SET record=NULL WHERE name=?", [name]) }

    // MARK: Taking in

    /// What came from the other devices, merged and put in place. Says what changed here (the topics of
    /// `CoreCommands.topics`), "tabs" for other devices' tabs. Before `join` it is only kept.
    @discardableResult
    public func receive(_ list: [Incoming], deleted: [String] = []) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        try scan()   // so that nothing changed here and not yet noticed is written over
        var topics = Set<String>(), late: [(String, String, [String: Any])] = []
        for x in list {
            guard let (kind, key, body) = Sync.unpack(x.payload) else { continue }   // a newer Toque's
            let old = try item(kind, key)
            switch kind {
            case "secret":
                if let old, !Sync.same(old.body["secret"], body["secret"]) { try db.run("UPDATE sync_items SET name=NULL, record=NULL, dirty=CASE dirty WHEN 0 THEN 1 ELSE dirty END WHERE kind != 'secret'") }
                try put(kind, key, body, dirty: 0)
            case let k where Sync.fieldKinds.contains(k):
                let merged = Sync.merge(old?.body ?? [:], body)
                var seen = old?.seen ?? [:]
                if joined { topics.formUnion(try apply(kind, key, from: old?.body ?? [:], to: merged, seen: &seen)) }
                try put(kind, key, merged, seen: seen, dirty: Sync.same(merged, body) ? 0 : 1)
            case "history":
                guard let from = key.split(separator: "/").first.map(String.init) else { continue }
                if from == device {   // only this device says what is in its batches
                    if let old { try put(kind, key, old.body, dirty: Sync.same(old.body, body) && old.dirty != 2 ? 0 : max(1, old.dirty)) }
                    else { try put(kind, key, body, dirty: 0); try setMeta("full", "1") }
                } else { try put(kind, key, body, dirty: 0); late.append((from, key, body)) }
            case "forget":
                try put(kind, key, body, dirty: 0)
                if old == nil, joined {
                    let f = Forget(body)
                    if try obey(f) { topics.insert("history") }
                    try scrub([f])
                }
            case "tabs":
                if key == device { if let old, !Sync.same(old.body, body) { try put(kind, key, old.body, dirty: 1) } else { try put(kind, key, body, dirty: 0) } }
                else { try put(kind, key, body, dirty: 0); topics.insert("tabs") }
            case "page":
                try put(kind, key, body, dirty: old?.dirty == 2 ? 2 : 0)   // opened already, though iCloud has not heard
                if key.hasPrefix(device + "/"), old == nil { topics.insert("page") }
            default: try put(kind, key, body, dirty: 0)   // kept for a Toque that knows it
            }
            try db.run("UPDATE sync_items SET name=?, record=? WHERE kind=? AND key=?", [x.name, x.record, kind, key])
        }
        if joined, !late.isEmpty { if try takeBatches(late) { topics.insert("history") } }
        for n in deleted {
            guard let r = try db.rows("SELECT kind, key, dirty FROM sync_items WHERE name=?", [n]).first else { continue }
            if r["dirty"] as? Int == 1 { try db.run("UPDATE sync_items SET record=NULL WHERE name=?", [n]); continue }   // changed here meanwhile: sent anew
            try db.run("DELETE FROM sync_items WHERE name=?", [n])
            if r["kind"] as? String == "tabs" { topics.insert("tabs") }
            if r["kind"] as? String == "history", (r["key"] as! String).hasPrefix(device + "/") { try setMeta("full", "1") }
        }
        return topics
    }

    private func takeBatches(_ list: [(from: String, key: String, body: [String: Any])]) throws -> Bool {
        let forgets = try items("forget").values.map { Forget($0.body) }
        var changed = false
        for (from, key, body) in list {
            let v = body["v"] as? [String: Any] ?? [:], left = Sync.without(v, forgets)
            if left.count < v.count { try put("history", key, ["v": left], dirty: left.isEmpty ? 2 : 1) }
            if try takeVisits(from, left) { changed = true }
        }
        return changed
    }

    /// The first meeting, once all that iCloud holds has been received. Nothing here or there is deleted by it:
    /// bookmarks, rules and visits are put together, and where a choice differs, the one in iCloud holds.
    @discardableResult
    public func join() throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        guard !joined else { return [] }
        var topics = Set<String>()
        let t = now()
        for kind in Sync.fieldKinds {
            let mine = try here(kind)
            for key in Set(mine.keys).union(try items(kind).keys) {
                let there = try item(kind, key)?.body ?? [:], h = mine[key]
                let known = Sync.fields(there)
                var f: Fields = [:]
                for (k, v) in h?.values ?? [:] {
                    let theirs = Sync.value(known[k])
                    if kind == "bookmark", !Sync.isGone(there), let theirs {
                        // The later of the two; an empty note never takes the place of a note.
                        if !Sync.same(v, ""), Sync.same(theirs, "") { f[k] = [v, max(Sync.stamp(t), Sync.time(known[k]) + 1)] } else if !Sync.same(v, "") { f[k] = [v, Sync.stamp(h?.at ?? 0)] }
                    } else if theirs == nil { f[k] = [v, max(Sync.stamp(t), Sync.time(known[k]) + 1, Sync.gone(there) + 1)] }
                }
                let merged = Sync.merge(there, ["f": f])
                var seen = h?.values ?? [:]
                topics.formUnion(try apply(kind, key, from: ["f": seen.mapValues { [$0, 0] as [Any] }], to: merged, seen: &seen))
                if merged.isEmpty || (Sync.fields(merged).isEmpty && Sync.gone(merged) == 0) { continue }
                try put(kind, key, merged, seen: seen, dirty: Sync.same(merged, there) ? 0 : 1)
            }
        }
        try db.run("INSERT OR REPLACE INTO sync_meta(key, value) VALUES('joined', '1')")
        for i in try items("forget").values { if try obey(Forget(i.body)) { topics.insert("history") } }
        let me = device
        if try takeBatches(try items("history").compactMap { k, i in k.hasPrefix(me + "/") ? nil : (String(k.split(separator: "/")[0]), k, i.body) }) { topics.insert("history") }
        try setMeta("full", "1")
        try scan()
        topics.insert("tabs")
        return topics
    }

    /// Makes this device's own records say what `to` says, where it differs from `from`; `seen` follows what
    /// then stands here, so a value this Toque refuses is neither tried again nor sent back.
    private func apply(_ kind: String, _ key: String, from: [String: Any], to: [String: Any], seen: inout [String: Any]) throws -> Set<String> {
        let a = Sync.fields(from), b = Sync.fields(to)
        if kind == "bookmark", Sync.isGone(to) {
            seen = [:]
            return try store.removeBookmarks(url: key, actor: Sync.actor) > 0 ? ["bookmarks"] : []
        }
        let changed = b.filter { !Sync.same(Sync.value($0.value), Sync.value(a[$0.key])) }
        guard !changed.isEmpty else { return [] }
        switch kind {
        case "bookmark":
            guard ["http", "https"].contains(URL(string: key)?.scheme?.lowercased() ?? "") || seen.isEmpty == false else { return [] }
            try store.placeBookmark(url: key, b.mapValues { Sync.value($0) as Any? }, who: Sync.home, actor: Sync.actor)
        case "site":
            for (k, f) in changed where Carry.siteKeys.contains(k) {
                if let v = Sync.value(f) { if let ok = try? SiteSettings.validate(k, "\(v)") { _ = try store.setSite(key, key: k, value: ok, actor: Sync.actor) } }
                else { _ = try store.setSite(key, key: k, value: nil, actor: Sync.actor) }
            }
        case "settings":
            for (k, f) in changed where Carry.settingKeys.contains(k) {
                _ = try? Settings.set(k, Sync.value(f).map { $0 as? String ?? Sync.text($0) })
            }
        case "rules":
            for (r, f) in changed where Carry.plain(r) {
                let n = Blocklists.numberedRules().first { $0.1 == r }?.0
                if Sync.value(f) != nil { if n == nil { try Blocklists.addRule(r, note: "from another device", actor: Sync.actor) } }
                else if let n { _ = try Blocklists.removeRule(n) }
            }
        default: break
        }
        let after = try here(kind, only: key)[key]?.values ?? [:]
        for k in changed.keys { seen[k] = after[k] }
        return [["bookmark": "bookmarks", "site": "sites", "settings": "settings", "rules": "blocking"][kind]!]
    }

    // MARK: How it stands

    public func setStatus(_ s: String) { try? setMeta("status", s); if s == Sync.good { try? setMeta("synced", "\(now())") } }
    public static let good = "ok"

    /// In words: "Synced 2 min ago", or what is in the way.
    public var status: String {
        guard Settings.bool("sync.icloud") else { return "Off" }
        let s = (try? meta("status")) ?? "", at = Double((try? meta("synced")) ?? "")
        return s == Sync.good || s.isEmpty ? at.map { "Synced " + ago($0) } ?? "Starting" : s
    }
}

private extension Character { var isLetterOrDigit: Bool { isASCII && (isLetter || isNumber) } }

/// A folder in place of iCloud, for trying two scratch instances against each other: a file a record, and
/// one written since it was last read refuses to be replaced, as iCloud's records do.
public enum FolderCloud {
    private static func version(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

    /// One whole exchange. Says what changed here.
    @discardableResult
    public static func exchange(_ sync: Sync, _ dir: URL) throws -> Set<String> {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var topics = Set<String>()
        for _ in 0..<6 {
            // A file cut short is one being written: read whole at the next exchange.
            let files = Dictionary(uniqueKeysWithValues: try fm.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") }.compactMap { n in
                (try? Data(contentsOf: dir.appendingPathComponent(n))).map { (n, $0) } })
            let known = try sync.versions()
            let new = files.filter { known[$0.key] != version($0.value) }.map { Sync.Incoming(name: $0.key, payload: $0.value, record: version($0.value)) }
            topics.formUnion(try sync.receive(new, deleted: known.keys.filter { files[$0] == nil }))
            if !sync.joined { topics.formUnion(try sync.join()) }
            try sync.scan()
            var refused = false
            for o in try sync.pending() {
                let f = dir.appendingPathComponent(o.name), there = try? Data(contentsOf: f)
                guard there.map(version) == o.record else { refused = true; continue }
                if let p = o.payload { try p.write(to: f, options: .atomic); try sync.sent(o.name, record: version(p), mark: o.mark) }
                else { try? fm.removeItem(at: f); try sync.removed(o.name) }
            }
            if !refused, try sync.pending().isEmpty { break }
        }
        sync.setStatus(Sync.good)
        return topics
    }
}

extension Sync {
    /// The records iCloud is known to have, and which version of each.
    func versions() throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try store.db.rows("SELECT name, record FROM sync_items WHERE record IS NOT NULL AND name IS NOT NULL").map { ($0["name"] as! String, $0["record"] as! Data) })
    }
}
