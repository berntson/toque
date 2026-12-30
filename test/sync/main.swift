import Foundation

// Three devices, thousands of made-up changes in any order, each device away now and then: at the end all
// hold the same, nothing is lost that nobody deleted, and nothing forgotten is anywhere, the cloud included.
// scripts/sync-check.sh builds and runs it with BrowserCore's own sources.   sync-trial SEED ROUNDS STEPS

struct Dice: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}
struct Wrong: Error, CustomStringConvertible { let description: String }

func snapshot(_ s: Store) throws -> [String: [String]] {
    let marks = try s.bookmarks().map { b in "\(b["url"]!) \(b["title"]!) [\(b["folder"]!)] \(b["note"]!) \(b["summary"]!) \((b["tags"] as! [String]).sorted()) \(Sync.stamp(b["added_at"] as! Double) / 10)" }.sorted()
    let sites = try s.sites().map { "\($0["host"]!) \(JSON.string($0["settings"]!, pretty: false))" }.sorted()
    let visits = try s.db.rows("SELECT p.url, v.at, v.count FROM visits v JOIN pages p ON p.id = v.page_id WHERE v.actor != 'claude'").map { "\($0["url"]!) \(Sync.stamp($0["at"] as! Double) / 10) \($0["count"]!)" }.sorted()
    return ["bookmarks": marks, "sites": sites, "visits": visits]
}

func trial(seed: UInt64, steps: Int) throws -> String {
    var d = Dice(s: seed)
    let dir = Paths.home.appendingPathComponent("trial-\(seed)"), cloud = dir.appendingPathComponent("cloud")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stores = try (0..<3).map { try Store(path: dir.appendingPathComponent("\($0).sqlite").path) }
    let syncs = try stores.map { try Sync($0) }
    let urls = (0..<14).map { "https://\(["a.example", "b.example", "sub.a.example", "www.c.example"][$0 % 4])/p\($0)" }
    // Something on each before they ever meet.
    for s in stores { for u in urls.shuffled(using: &d).prefix(4) { try s.addBookmark(url: u, title: "t\(Int.random(in: 0..<99, using: &d))", tags: ["old"], actor: "user"); try s.addVisit(url: u, title: "v", actor: "user") } }
    let first = Set(try stores.flatMap { try $0.bookmarks().map { $0["url"] as! String } })
    for i in [0, 1, 2, 0, 1] { try FolderCloud.exchange(syncs[i], cloud) }
    guard Set(try stores[0].bookmarks().map { $0["url"] as! String }) == first else { throw Wrong(description: "joining lost a bookmark") }
    let met = try stores.map(snapshot)
    for k in ["bookmarks", "sites", "visits"] { for i in 1..<3 where met[i][k]! != met[0][k]! { throw Wrong(description: "after joining, \(k) differ:\n\(Set(met[0][k]!).symmetricDifference(met[i][k]!).sorted().joined(separator: "\n"))") } }

    var last: [String: (alive: Bool, title: String)] = [:]   // of each bookmark, the last thing done to it anywhere
    var made: [String: (Int, String, Double)] = [:], forgets: [(url: String?, host: String?, at: Double)] = []
    for r in 0..<3 { for v in try stores[r].db.rows("SELECT v.id, v.at, p.url FROM visits v JOIN pages p ON p.id=v.page_id WHERE v.id NOT IN (SELECT visit_id FROM sync_visits)") { made["\(r) \(v["url"]!)"] = (r, v["url"] as! String, v["at"] as! Double) } }
    var away = Set<Int>()
    for _ in 0..<steps {
        let i = Int.random(in: 0..<3, using: &d), s = stores[i], u = urls.randomElement(using: &d)!
        switch Int.random(in: 0..<22, using: &d) {
        case 0...2:
            let t = "t\(Int.random(in: 0..<9999, using: &d))"
            try s.addBookmark(url: u, title: t, actor: "user"); last[u] = (true, t)
        case 3...4:
            if let id = try s.bookmarkID(url: u) { let t = "t\(Int.random(in: 0..<9999, using: &d))"; if try s.editBookmark(id: id, title: t, actor: "user") { last[u] = (true, t) } }
        case 5: if let id = try s.bookmarkID(url: u) { _ = try s.editBookmark(id: id, folder: ["", "F", "G"].randomElement(using: &d), note: "n\(Int.random(in: 0..<99, using: &d))", actor: "user") }
        case 6: if let id = try s.bookmarkID(url: u) { try s.tagBookmark(id: id, add: ["x", "y", "z"].shuffled(using: &d).dropLast(), remove: ["old", "x", "y"].shuffled(using: &d).dropLast(2), actor: "user") }
        case 7...8: if try s.removeBookmarks(url: u, actor: "user") > 0 { last[u] = (false, "") }
        case 9...10: let k = ["dark", "block", "popups"].randomElement(using: &d)!; _ = try s.setSite(hostOf(u), key: k, value: (k == "popups" ? ["allow", "block", nil] : ["on", "off", nil]).randomElement(using: &d)!, actor: "user")
        case 11...15:
            try s.addVisit(url: u, title: "v", actor: "user")
            made["\(i) \(u)"] = (i, u, try s.db.value("SELECT max(v.at) FROM visits v JOIN pages p ON p.id=v.page_id WHERE p.url=? AND v.id NOT IN (SELECT visit_id FROM sync_visits)", [u]) as! Double)
            if Bool.random(using: &d) { try s.addVisit(url: "https://claude.example/\(i)", title: "", actor: "claude") }
        case 16:
            let k = Int.random(in: 0..<8, using: &d)
            if k == 0 { _ = try s.forgetHistory(all: true, apply: true); forgets.append((nil, nil, now())) }
            else if k < 4 { _ = try s.forgetHistory(host: hostOf(u), apply: true); forgets.append((nil, Store.siteHost(hostOf(u)), now())) }
            else { _ = try s.forgetHistory(url: u, apply: true); forgets.append((u, nil, now())) }
        case 17: if away.contains(i) { away.remove(i) } else { away.insert(i) }
        default: if !away.contains(i) { try FolderCloud.exchange(syncs[i], cloud) } else { try syncs[i].scan() }   // an app with no network still looks
        }
        // An app notices a change within seconds, before the next one elsewhere.
        try syncs[i].scan()
    }
    for _ in 0..<3 { for y in syncs { try FolderCloud.exchange(y, cloud) } }
    let ends = try stores.map(snapshot)
    for k in ["bookmarks", "sites", "visits"] { for i in 1..<3 where ends[i][k]! != ends[0][k]! { throw Wrong(description: "\(k) differ:\n\(Set(ends[0][k]!).symmetricDifference(ends[i][k]!).sorted().joined(separator: "\n"))") } }
    // The last thing done to a bookmark is what holds.
    for (u, l) in last {
        let b = try stores[0].bookmarkID(url: u).flatMap { try stores[0].bookmark(id: $0) }
        if l.alive, b?["title"] as? String != l.title { throw Wrong(description: "\(u) should be \(l.title), is \(b?["title"] ?? "gone")") }
    }
    // Every visit nobody forgot, and none that somebody did.
    let left = Set(made.values.filter { m in !forgets.contains { f in m.2 <= f.at && (f.url == nil || f.url == m.1) && (f.host == nil || hostOf(m.1) == f.host || hostOf(m.1).hasSuffix("." + f.host!) || Store.siteHost(hostOf(m.1)) == f.host) } }.map { "\($0.1) \(Sync.stamp($0.2) / 10)" })
    let have = Set(try stores[0].db.rows("SELECT p.url, v.at FROM visits v JOIN pages p ON p.id=v.page_id WHERE v.actor != 'claude'").map { "\($0["url"]!) \(Sync.stamp($0["at"] as! Double) / 10)" })
    guard left == have else { throw Wrong(description: "visits missing \(left.subtracting(have).sorted()) extra \(have.subtracting(left).sorted())") }
    var up = Set<String>()
    for f in try FileManager.default.contentsOfDirectory(atPath: cloud.path) {
        guard let (kind, _, body) = Sync.unpack(try Data(contentsOf: cloud.appendingPathComponent(f))) else { throw Wrong(description: "unreadable \(f)") }
        if kind == "history" { for v in (body["v"] as! [String: Any]).values { let v = v as! [Any]; up.insert("\(v[0]) \((v[2] as! NSNumber).intValue / 10)"); if v[4] as? String == "claude" { throw Wrong(description: "Claude's browsing went up") } } }
        if kind == "bookmark", Sync.isGone(body), JSON.string(body).contains("title") { throw Wrong(description: "a deleted bookmark keeps its text") }
    }
    guard up == left else { throw Wrong(description: "the cloud's visits: missing \(left.subtracting(up).sorted()) extra \(up.subtracting(left).sorted())") }
    // Settled: another look sends nothing.
    for y in syncs { try y.scan(); let p = try y.pending(); if !p.isEmpty { throw Wrong(description: "never settles: \(p.count) to send") } }
    return "\(ends[0]["bookmarks"]!.count) bookmarks, \(have.count) visits"
}

let a = CommandLine.arguments, seed = UInt64(a.dropFirst().first ?? "1") ?? 1, rounds = UInt64(a.dropFirst(2).first ?? "20") ?? 20, steps = Int(a.dropFirst(3).first ?? "300") ?? 300
var bad = 0
for n in seed..<(seed + rounds) {
    do { let r = try trial(seed: n, steps: steps); if rounds < 4 { print("seed \(n): \(r)") } } catch { bad += 1; print("seed \(n): \(error)"); if bad > 3 { break } }
}
print(bad == 0 ? "\(rounds) trials of \(steps) changes on three devices: all the same at the end" : "\(bad) trials failed")
exit(bad == 0 ? 0 : 1)
