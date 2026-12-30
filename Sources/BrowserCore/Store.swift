import Foundation

// The browser's own data in one SQLite file, built around the site (schema 4, 31 October 2026):
// a site (a host without www.) holds its settings, its adapter and the notes on using it; a page
// (one address) belongs to a site and holds its title; a visit is someone opening a page, and a
// bookmark is someone keeping one. History is only visits, so forgetting history leaves bookmarks,
// settings and notes alone. Every write of a record (not visits or downloads, which are what
// happened) is logged in `changes` with who made it (`--as`, default claude from `toque`, the
// user from the window, `Person.id`).

public final class Store: @unchecked Sendable {
    public let db: Database
    public static let schemaVersion = 4

    private let path: String

    public init(path: String = Paths.database.path) throws {
        Paths.ensure()
        self.path = path
        db = try Database(path: path)
        try migrate()
    }

    private func migrate() throws {
        func version() throws -> Int { (try db.value("PRAGMA user_version") as? Int) ?? 0 }
        switch try version() {
        case Store.schemaVersion:
            // Databases made on 23 December 2026 lack this table; making it there is all they need.
            if try db.value("SELECT 1 FROM sqlite_master WHERE type='table' AND name='downloads'") == nil { try db.exec(Store.downloadsTable) }
            // And ones made before 25 December 2026 the tables of syncing.
            if try db.value("SELECT 1 FROM sqlite_master WHERE type='table' AND name='sync_visits'") == nil { try db.exec(Sync.tables) }
        case 0:
            // Checked again inside the transaction: the app and `toque` may both be first.
            try db.transaction {
                guard try version() == 0 else { return }
                try db.exec(Store.schema4 + Store.downloadsTable + Sync.tables + "\nPRAGMA user_version = \(Store.schemaVersion);")
            }
        case let v where v < Store.schemaVersion:
            throw CoreError("\(path) is an old database (schema \(v)): a \(Brand.name) from before 23 December 2026 brings it up to schema 4")
        case let v:
            throw CoreError("\(path) is from a newer \(Brand.name) (schema \(v)); update \(Brand.name)")
        }
    }

    static let downloadsTable = """

        CREATE TABLE IF NOT EXISTS downloads(
          id INTEGER PRIMARY KEY, url TEXT NOT NULL, path TEXT NOT NULL DEFAULT '',
          started_at REAL NOT NULL, finished_at REAL, bytes INTEGER NOT NULL DEFAULT 0,
          state TEXT NOT NULL DEFAULT 'running', actor TEXT NOT NULL DEFAULT '\(Person.id)');
        """

    /// The tables of schema 4. STRICT, so a column takes only its type; foreign keys are checked
    /// (`Database` turns them on). Times are Unix seconds, as the pages' contract has them.
    static let schema4 = """
        CREATE TABLE sites(
          id INTEGER PRIMARY KEY,
          host TEXT NOT NULL UNIQUE CHECK (host = lower(host) AND host NOT LIKE 'www.%'),
          settings TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(settings)),
          adapter TEXT NOT NULL DEFAULT '',
          added_at REAL NOT NULL, updated_at REAL, updated_by TEXT) STRICT;
        CREATE TABLE pages(
          id INTEGER PRIMARY KEY, site_id INTEGER NOT NULL REFERENCES sites(id),
          url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '') STRICT;
        CREATE INDEX pages_site ON pages(site_id);
        CREATE TABLE visits(
          id INTEGER PRIMARY KEY, page_id INTEGER NOT NULL REFERENCES pages(id),
          at REAL NOT NULL, count INTEGER NOT NULL DEFAULT 1,
          actor TEXT NOT NULL DEFAULT '\(Person.id)') STRICT;
        CREATE INDEX visits_page ON visits(page_id);
        CREATE INDEX visits_at ON visits(at);
        CREATE TABLE bookmarks(
          id INTEGER PRIMARY KEY, page_id INTEGER NOT NULL UNIQUE REFERENCES pages(id),
          title TEXT NOT NULL DEFAULT '', folder TEXT NOT NULL DEFAULT '', position REAL NOT NULL DEFAULT 0,
          added_at REAL NOT NULL, added_by TEXT NOT NULL DEFAULT '\(Person.id)',
          note TEXT NOT NULL DEFAULT '', note_by TEXT NOT NULL DEFAULT '',
          summary TEXT NOT NULL DEFAULT '', summary_by TEXT NOT NULL DEFAULT '',
          updated_at REAL,
          owner TEXT NOT NULL DEFAULT '\(Person.id)' CHECK (owner IN ('\(Person.id)', 'claude'))) STRICT;
        CREATE TABLE bookmark_tags(
          bookmark_id INTEGER NOT NULL REFERENCES bookmarks(id) ON DELETE CASCADE, tag TEXT NOT NULL,
          added_at REAL NOT NULL, added_by TEXT NOT NULL DEFAULT '\(Person.id)', PRIMARY KEY(bookmark_id, tag)) STRICT;
        CREATE INDEX bookmark_tags_tag ON bookmark_tags(tag);
        CREATE TABLE bookmark_vectors(
          bookmark_id INTEGER PRIMARY KEY REFERENCES bookmarks(id) ON DELETE CASCADE,
          digest TEXT NOT NULL, vector BLOB NOT NULL) STRICT;
        CREATE TABLE site_notes(
          id INTEGER PRIMARY KEY, site_id INTEGER NOT NULL REFERENCES sites(id),
          author TEXT NOT NULL CHECK (author IN ('\(Person.id)', 'agent')),
          text TEXT NOT NULL, updated_at REAL NOT NULL, updated_by TEXT NOT NULL,
          UNIQUE(site_id, author)) STRICT;
        CREATE TABLE changes(
          id INTEGER PRIMARY KEY, at REAL NOT NULL, actor TEXT NOT NULL,
          kind TEXT NOT NULL, row_id INTEGER, field TEXT NOT NULL, before TEXT, after TEXT) STRICT;
        CREATE INDEX changes_row ON changes(kind, row_id);
        """

    /// Records a change to a record: which kind and row, which field, before and after.
    private func log(_ kind: String, _ id: Int?, _ field: String, before: String?, after: String?, actor: String, at: Double = now()) throws {
        try db.run("INSERT INTO changes(at, actor, kind, row_id, field, before, after) VALUES(?,?,?,?,?,?,?)",
                   [at, actor, kind, id, field, before, after])
    }

    /// Changes to records, newest first (a site's, a bookmark's, or all).
    public func changes(kind: String? = nil, id: Int? = nil, limit: Int = 50) throws -> [[String: Any]] {
        var sql = "1", params: [Any?] = []
        if let kind { sql += " AND kind = ?"; params.append(kind) }
        if let id { sql += " AND row_id = ?"; params.append(id) }
        return try db.rows("SELECT id, at, actor, kind, row_id, field, before, after FROM changes WHERE \(sql) ORDER BY id DESC LIMIT ?", params + [limit])
    }

    // MARK: Sites and pages

    /// A site's name: the host, lower case, without www.
    public static func siteHost(_ host: String) -> String { SiteSearches.site(host) }

    /// The host without the label some sites keep their phone pages under: m.example.com and
    /// en.m.example.org are example.com and en.example.org.
    public static func desktopHost(_ host: String) -> String {
        var labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let i = labels.prefix(2).firstIndex(where: { ["m", "mobile"].contains($0.lowercased()) }), labels.count - i > 2 else { return host }
        labels.remove(at: i)
        return labels.joined(separator: ".")
    }

    /// The site's id, made the first time anything refers to the host.
    @discardableResult
    public func siteID(_ host: String) throws -> Int {
        let h = Store.siteHost(host)
        if let id = try db.value("SELECT id FROM sites WHERE host=?", [h]) as? Int { return id }
        try db.run("INSERT INTO sites(host, added_at) VALUES(?,?)", [h, now()])
        return db.lastID
    }

    /// The page's id, made the first time; a non-empty title replaces the one it had.
    @discardableResult
    public func pageID(url: String, title: String = "") throws -> Int {
        if let id = try db.value("SELECT id FROM pages WHERE url=?", [url]) as? Int {
            if !title.isEmpty { try db.run("UPDATE pages SET title=? WHERE id=? AND title != ?", [title, id, title]) }
            return id
        }
        try db.run("INSERT INTO pages(site_id, url, title) VALUES(?,?,?)", [try siteID(hostOf(url)), url, title])
        return db.lastID
    }

    /// Pages nothing points at any more (no visit, no bookmark) go.
    private func prunePages() throws {
        try db.run("DELETE FROM pages WHERE id NOT IN (SELECT page_id FROM visits) AND id NOT IN (SELECT page_id FROM bookmarks)")
        // A site known only from its visits says where someone has been, so it goes too.
        try db.run("""
            DELETE FROM sites WHERE settings = '{}' AND adapter = '' AND id NOT IN (SELECT site_id FROM pages)
            AND id NOT IN (SELECT site_id FROM site_notes) AND id NOT IN (SELECT row_id FROM changes WHERE kind = 'site' AND row_id IS NOT NULL)
            """)
    }

    // MARK: History

    public func addVisit(url: String, title: String, actor: String) throws {
        guard url.hasPrefix("http") else { return }
        let page = try pageID(url: url, title: title)
        // A reload or return within half an hour updates the last visit instead of adding a row (the last
        // one here: a visit on another device is that device's).
        if let id = try db.value("SELECT id FROM visits WHERE page_id=? AND actor=? AND at > ? AND id NOT IN (SELECT visit_id FROM sync_visits) ORDER BY at DESC LIMIT 1",
                                 [page, actor, now() - 1800]) {
            try db.run("UPDATE visits SET at=?, count=count+1 WHERE id=?", [now(), id])
            return
        }
        try db.run("INSERT INTO visits(page_id, at, actor) VALUES(?,?,?)", [page, now(), actor])
    }

    public func retitle(url: String, title: String) throws {
        try db.run("UPDATE pages SET title=? WHERE url=?", [title, url])
    }

    /// Visits, newest first; words must all appear in the URL or title.
    public func history(query: String = "", limit: Int = 50, sinceDays: Double? = nil, includeClaude: Bool = true) throws -> [[String: Any]] {
        var (sql, params) = wordFilter(query, columns: ["p.url", "p.title"])
        if let d = sinceDays { sql += " AND v.at >= ?"; params.append(now() - d * 86400) }
        if !includeClaude { sql += " AND v.actor != 'claude'" }
        return try db.rows("SELECT v.id, p.url, p.title, v.at, v.actor FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(sql) ORDER BY v.at DESC LIMIT ?", params + [limit])
    }

    /// Deletes visits matching a URL, a site (and its subdomains), or a time range (hours back),
    /// then the pages left with neither visits nor a bookmark. Bookmarks, site settings and notes
    /// stay. Returns the number of visits. The other synced devices forget them too, unless they are only
    /// too old to keep here (`expired`: `history.keep`).
    public func forgetHistory(url: String? = nil, host: String? = nil, sinceHours: Double? = nil, olderThanDays: Double? = nil, all: Bool = false, apply: Bool, expired: Bool = false) throws -> Int {
        var clauses: [String] = [], params: [Any?] = []
        if let url { clauses.append("v.page_id = (SELECT id FROM pages WHERE url = ?)"); params.append(url) }
        if let host {
            let h = Store.siteHost(host)
            clauses.append("v.page_id IN (SELECT p.id FROM pages p JOIN sites s ON s.id = p.site_id WHERE s.host = ? OR s.host LIKE ?)")
            params += [h, "%." + h]
        }
        if let h = sinceHours { clauses.append("v.at >= ?"); params.append(now() - h * 3600) }
        if let d = olderThanDays { clauses.append("v.at < ?"); params.append(now() - d * 86400) }
        if clauses.isEmpty && !all { throw CoreError("say what to forget: a URL, --host, --since HOURS, --older-than DAYS or --all") }
        let whereSQL = clauses.isEmpty ? "1" : clauses.joined(separator: " AND ")
        let n = (try db.value("SELECT count(*) FROM visits v WHERE \(whereSQL)", params) as? Int) ?? 0
        if apply {
            try erasing {
                try db.run("DELETE FROM visits WHERE id IN (SELECT v.id FROM visits v WHERE \(whereSQL))", params)
                try prunePages()
                try Sync.forgotten(self, url: url, host: host, after: sinceHours.map { now() - $0 * 3600 }, before: olderThanDays.map { now() - $0 * 86400 }, expired: expired)
            }
        }
        return n
    }

    /// Forgotten means gone from the file too (hopper#2219): deleted rows are overwritten (secure_delete), and
    /// the write-ahead log, which still held the old pages, is written into the database and emptied.
    private func erasing(_ body: () throws -> Void) throws {
        try db.exec("PRAGMA secure_delete=ON")
        defer { try? db.exec("PRAGMA secure_delete=OFF") }
        try db.transaction(body)
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        try forgetTexts()
    }

    /// These visits, forgotten on another device.
    func dropVisits(_ ids: [Int]) throws {
        try erasing {
            for id in ids { try db.run("DELETE FROM visits WHERE id=?", [id]) }
            try prunePages()
        }
    }

    /// The text kept of pages (PageTexts) follows the visits: what they no longer vouch for goes.
    public func forgetTexts() throws {
        guard FileManager.default.fileExists(atPath: PageTexts.file.path) else { return }
        let last = try db.rows("SELECT p.url, max(v.at) AS at FROM visits v JOIN pages p ON p.id = v.page_id WHERE v.actor != 'claude' GROUP BY p.id")
        try PageTexts().follow(Dictionary(last.compactMap { r in (r["url"] as? String).map { ($0, r["at"] as? Double ?? 0) } }, uniquingKeysWith: max))
    }

    // MARK: Suggestions

    /// Address-bar suggestions: bookmarks first, then history by frecency (visits weighted by
    /// recency). Claude's own browsing counts for less.
    /// A search engine's results page or check for a person: kept in history, left out of suggestions.
    public static func isSearchPage(_ raw: String) -> Bool {
        guard let u = URLComponents(string: raw), let host = u.host?.lowercased() else { return false }
        let path = u.path
        if host.contains("google.") { return path == "/search" || path.hasPrefix("/sorry") || path == "/url" }
        if host.hasSuffix("bing.com") || host.hasSuffix("kagi.com") || host.hasSuffix("ecosia.org") { return path == "/search" }
        if host.hasSuffix("duckduckgo.com") { return u.queryItems?.contains { $0.name == "q" } ?? false }
        if host.hasSuffix("startpage.com") { return path.contains("/search") }
        return false
    }

    /// The top hit for what was typed, as Safari picks it: a site you have been to whose name
    /// starts with it ("the" → theverge.com, "x" → x.com), its front page first. Nil for anything else.
    public static func topHit(_ typed: String, in rows: [[String: Any]]) -> [String: Any]? {
        // "the verge" matches theverge.com too.
        let q = typed.lowercased().replacingOccurrences(of: " ", with: "")
        guard !q.isEmpty, !q.contains("/") else { return nil }
        func host(_ r: [String: Any]) -> String {
            var h = (r["url"] as? String).flatMap { URL(string: $0)?.host()?.lowercased() } ?? ""
            if h.hasPrefix("www.") { h.removeFirst(4) }
            return h
        }
        let matches = rows.filter { host($0).hasPrefix(q) }
        let isFront = { (r: [String: Any]) in ["", "/"].contains((r["url"] as? String).flatMap { URL(string: $0)?.path() } ?? "x") }
        // A whole site name ("google.com") with no front page in history is not a top hit: a page
        // deep in that site would take Return away from the site itself.
        let deep = matches.first.flatMap { host($0) == q ? nil : $0 }
        guard var hit = matches.first(where: isFront) ?? deep else { return nil }
        // A front page opens clean (youtube.com, not youtube.com/?themeRefresh=1).
        if isFront(hit), let raw = hit["url"] as? String, var c = URLComponents(string: raw) {
            c.query = nil; c.fragment = nil; c.path = "/"
            hit["url"] = c.string ?? raw
        }
        return hit
    }

    public func suggest(_ text: String, limit: Int = 8) throws -> [[String: Any]] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let (bw, bp) = wordFilter(q, columns: ["p.url", "b.title"])
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for r in try db.rows("SELECT p.url, b.title, (SELECT max(at) FROM visits v WHERE v.page_id = p.id) AS last FROM bookmarks b JOIN pages p ON p.id = b.page_id WHERE b.owner = '\(Person.id)' AND \(bw) ORDER BY b.position LIMIT 4", bp) {
            let url = r["url"] as! String
            guard seen.insert(url).inserted else { continue }
            var row: [String: Any] = ["url": url, "title": r["title"] ?? "", "kind": "bookmark"]
            if let last = r["last"] as? Double { row["visited"] = last }
            out.append(row)
        }
        let (hw, hp) = wordFilter(q, columns: ["p.url", "p.title"])
        // Fetched until enough pass: the results pages of many searches for a word crowd out the rest.
        var titles = Set<String>()
        var offset = 0
        while out.count < limit {
            let rows = try db.rows("""
                SELECT p.url, p.title, sum(CASE v.actor WHEN 'claude' THEN v.count * 0.2 ELSE v.count END) AS n, max(v.at) AS last,
                       (p.url LIKE ? OR p.url LIKE ? OR p.url LIKE ?) AS prefix
                FROM visits v JOIN pages p ON p.id = v.page_id WHERE \(hw) GROUP BY p.id
                ORDER BY prefix DESC, n / (1.0 + (? - last) / 86400.0) DESC, p.id LIMIT 200 OFFSET ?
                """, ["https://\(q)%", "https://www.\(q)%", "http://\(q)%"] + hp + [now(), offset])
            // One row for a page title on a site: sign-in pages and the like differ only in their query.
            for r in rows where out.count < limit {
                let url = r["url"] as! String
                if Store.isSearchPage(url) { continue }
                let title = r["title"] as? String ?? ""
                if !title.isEmpty, !titles.insert((URL(string: url)?.host() ?? "") + "\n" + title).inserted { continue }
                if seen.insert(url).inserted { out.append(["url": url, "title": title, "kind": "history", "visited": r["last"] ?? 0]) }
            }
            if rows.count < 200 { break }
            offset += 200
        }
        return out
    }

    // MARK: Bookmarks

    /// A bookmark's tags, space-separated, as SQL (for listing and word search).
    private static let tagsSQL = "coalesce((SELECT group_concat(tag, ' ') FROM (SELECT tag FROM bookmark_tags t WHERE t.bookmark_id = b.id ORDER BY tag)), '')"
    private static let bookmarkColumns = "b.id, p.url, b.title, b.folder, b.added_at, b.added_by, b.note, b.note_by, b.summary, b.summary_by, b.updated_at, b.owner, s.host AS site, \(tagsSQL) AS tags"
    private static let bookmarkJoin = "bookmarks b JOIN pages p ON p.id = b.page_id JOIN sites s ON s.id = p.site_id"

    /// Whose bookmarks a listing shows: the user's (the user's views), Claude's, or both.
    public enum Owners { case user, claude, all }

    private static func ownerSQL(_ o: Owners) -> String {
        switch o { case .user: "b.owner = '\(Person.id)'"; case .claude: "b.owner = 'claude'"; case .all: "1" }
    }

    /// Bookmarks whose address, title, folder, note, summary or tags contain every word; in one
    /// folder, or carrying every given tag. The user's unless `owners` says otherwise.
    public func bookmarks(query: String = "", folder: String? = nil, tags: [String] = [], owners: Owners = .user) throws -> [[String: Any]] {
        var (sql, params) = wordFilter(query, columns: ["p.url", "b.title", "b.folder", "b.note", "b.summary", Store.tagsSQL])
        sql += " AND " + Store.ownerSQL(owners)
        if let folder { sql += " AND b.folder = ?"; params.append(folder) }
        for tag in tags { sql += " AND EXISTS (SELECT 1 FROM bookmark_tags t WHERE t.bookmark_id = b.id AND t.tag = ?)"; params.append(Store.tagName(tag)) }
        return try db.rows("SELECT \(Store.bookmarkColumns) FROM \(Store.bookmarkJoin) WHERE \(sql) ORDER BY b.folder, b.position, b.id", params).map(Store.withTagList)
    }

    /// The bookmark for a page, whoever's it is (one a page).
    public func bookmarkID(url: String) throws -> Int? {
        try db.value("SELECT b.id FROM bookmarks b JOIN pages p ON p.id = b.page_id WHERE p.url=?", [url]) as? Int
    }

    /// Adds a bookmark, or, when the page has one already, uses it: the user's bookmark of a page
    /// Claude had kept makes it the user's, with the title, note and tags given. `owner` is whose a new one is.
    @discardableResult
    public func addBookmark(url: String, title: String, folder: String = "", tags: [String] = [], note: String = "", actor: String, owner: String = Person.id) throws -> Int {
        if let id = try bookmarkID(url: url) {
            if owner == Person.id {
                if try db.run("UPDATE bookmarks SET owner='\(Person.id)', title=CASE WHEN ?='' THEN title ELSE ? END, updated_at=? WHERE id=? AND owner != '\(Person.id)'", [title, title, now(), id]) > 0 {
                    try log("bookmark", id, "owner", before: "claude", after: Person.id, actor: actor)
                } else if !title.isEmpty {
                    _ = try editBookmark(id: id, title: title, actor: actor)
                }
                if !note.isEmpty { _ = try editBookmark(id: id, note: note, actor: actor) }
            }
            try tagBookmark(id: id, add: tags, remove: [], actor: actor)
            return id
        }
        let page = try pageID(url: url)
        try db.run("UPDATE pages SET title=? WHERE id=? AND title=''", [title, page])
        let pos = ((try db.value("SELECT max(position) FROM bookmarks WHERE folder=?", [folder]) as? Double) ?? 0) + 1
        try db.run("INSERT INTO bookmarks(page_id, title, folder, position, added_at, added_by, note, note_by, owner) VALUES(?,?,?,?,?,?,?,?,?)",
                   [page, title, folder, pos, now(), actor, note, note.isEmpty ? "" : actor, owner])
        let id = db.lastID
        try log("bookmark", id, "added", before: nil, after: url, actor: actor)
        try tagBookmark(id: id, add: tags, remove: [], actor: actor)
        return id
    }

    public func bookmark(id: Int) throws -> [String: Any]? {
        try db.rows("SELECT \(Store.bookmarkColumns) FROM \(Store.bookmarkJoin) WHERE b.id=?", [id]).first.map(Store.withTagList)
    }

    /// Whether the user has bookmarked the page (the star): Claude's bookmarks don't count.
    public func isBookmarked(_ url: String) throws -> Bool {
        ((try db.value("SELECT count(*) FROM bookmarks b JOIN pages p ON p.id = b.page_id WHERE p.url=? AND b.owner='\(Person.id)'", [url]) as? Int) ?? 0) > 0
    }

    /// The user takes a bookmark away. True if there was one. (Claude's notes live on the site, so
    /// nothing of Claude's goes with it.)
    public func removeBookmark(id: Int, actor: String = Person.id) throws -> Bool {
        guard let r = try bookmark(id: id) else { return false }
        try db.transaction {
            try db.run("DELETE FROM bookmarks WHERE id=?", [id])
            try log("bookmark", id, "removed", before: "\(r["url"] ?? "") \(r["title"] ?? "")", after: nil, actor: actor)
            try prunePages()
        }
        return true
    }

    /// The user's bookmarks of a page taken away (the star turned off).
    public func removeBookmarks(url: String, actor: String = Person.id) throws -> Int {
        let ids = try db.rows("SELECT b.id FROM bookmarks b JOIN pages p ON p.id = b.page_id WHERE p.url=? AND b.owner='\(Person.id)'", [url]).compactMap { $0["id"] as? Int }
        for id in ids { _ = try removeBookmark(id: id, actor: actor) }
        return ids.count
    }

    /// Changes what is given; a note or a summary records who wrote it. A new address moves the
    /// bookmark to that page.
    public func editBookmark(id: Int, title: String? = nil, folder: String? = nil, url: String? = nil,
                             note: String? = nil, summary: String? = nil, actor: String = Person.id) throws -> Bool {
        guard let old = try bookmark(id: id) else { return false }
        var sets: [String] = [], params: [Any?] = [], changed: [(String, String?, String?)] = []
        func change(_ field: String, _ value: String?, _ sql: String, _ extra: [Any?] = []) {
            guard let value, value != old[field] as? String else { return }
            sets.append(sql); params += [value] + extra; changed.append((field, old[field] as? String, value))
        }
        change("title", title, "title=?")
        change("folder", folder, "folder=?")
        if let url, url != old["url"] as? String {
            sets.append("page_id=?"); params.append(try pageID(url: url)); changed.append(("url", old["url"] as? String, url))
        }
        change("note", note, "note=?, note_by=?", [note.map { $0.isEmpty ? "" : actor } as Any?])
        change("summary", summary, "summary=?, summary_by=?", [summary.map { $0.isEmpty ? "" : actor } as Any?])
        guard !sets.isEmpty else { return false }
        sets.append("updated_at=?"); params.append(now())
        try db.run("UPDATE bookmarks SET \(sets.joined(separator: ",")) WHERE id=?", params + [id])
        for (field, before, after) in changed { try log("bookmark", id, field, before: before, after: after, actor: actor) }
        if url != nil { try prunePages() }
        return true
    }

    /// Adds and removes tags (lowercase, spaces as hyphens).
    public func tagBookmark(id: Int, add: [String], remove: [String], actor: String) throws {
        for tag in add.map(Store.tagName) where !tag.isEmpty {
            if try db.run("INSERT OR IGNORE INTO bookmark_tags(bookmark_id, tag, added_at, added_by) VALUES(?,?,?,?)", [id, tag, now(), actor]) > 0 {
                try log("bookmark", id, "tag", before: nil, after: tag, actor: actor)
            }
        }
        for tag in remove.map(Store.tagName) {
            if try db.run("DELETE FROM bookmark_tags WHERE bookmark_id=? AND tag=?", [id, tag]) > 0 {
                try log("bookmark", id, "tag", before: tag, after: nil, actor: actor)
            }
        }
        if !add.isEmpty || !remove.isEmpty { try db.run("UPDATE bookmarks SET updated_at=? WHERE id=?", [now(), id]) }
    }

    /// Every tag with how many bookmarks carry it, most used first.
    public func bookmarkTags() throws -> [[String: Any]] {
        try db.rows("SELECT tag, count(*) AS count FROM bookmark_tags t JOIN bookmarks b ON b.id = t.bookmark_id WHERE b.owner = '\(Person.id)' GROUP BY tag ORDER BY count DESC, tag")
    }

    /// "Philosophy of Mind" → "philosophy-of-mind"; a leading # is dropped.
    public static func tagName(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("#") { t.removeFirst() }
        return t.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// Tags as written in a list, split by commas: "reading, philosophy of mind".
    public static func tagList(_ raw: String?) -> [String] {
        (raw ?? "").split(separator: ",").map { tagName(String($0)) }.filter { !$0.isEmpty }
    }

    private static func withTagList(_ row: [String: Any]) -> [String: Any] {
        var r = row
        r["tags"] = (row["tags"] as? String ?? "").split(separator: " ").map(String.init)
        return r
    }

    /// A bookmark as another device has it, made here or brought into line; Claude's of that page becomes the user's.
    func placeBookmark(url: String, _ f: [String: Any?], who: (Any?) -> String, actor: String) throws {
        func text(_ k: String) -> String { (f[k] ?? nil) as? String ?? "" }
        func number(_ k: String) -> Double? { ((f[k] ?? nil) as? NSNumber)?.doubleValue }
        try db.transaction {
            var id = try bookmarkID(url: url)
            if id == nil {
                try db.run("INSERT INTO bookmarks(page_id, added_at) VALUES(?,?)", [try pageID(url: url, title: ""), number("added_at").map { $0 / 1e6 } ?? now()])
                id = db.lastID
                try log("bookmark", id, "added", before: nil, after: url, actor: actor)
            } else {
                let old = try bookmark(id: id!) ?? [:]
                for k in ["title", "folder", "note", "summary"] where old[k] as? String != text(k) { try log("bookmark", id, k, before: old[k] as? String, after: text(k), actor: actor) }
            }
            try db.run("UPDATE pages SET title=? WHERE url=? AND title=''", [text("title"), url])
            try db.run("""
                UPDATE bookmarks SET title=?, folder=?, note=?, note_by=?, summary=?, summary_by=?, added_by=?, position=coalesce(?, position),
                added_at=coalesce(?, added_at), owner='\(Person.id)' WHERE id=?
                """, [text("title"), text("folder"), text("note"), who(text("note_by")), text("summary"), who(text("summary_by")), who(text("added_by")),
                     number("position"), number("added_at").map { $0 / 1e6 }, id])
            let want = Set(f.keys.filter { $0.hasPrefix("tag:") && (f[$0] ?? nil) as? Bool == true }.map { String($0.dropFirst(4)) })
            let have = Set(try db.rows("SELECT tag FROM bookmark_tags WHERE bookmark_id=?", [id]).compactMap { $0["tag"] as? String })
            for t in want.subtracting(have) { try db.run("INSERT INTO bookmark_tags(bookmark_id, tag, added_at, added_by) VALUES(?,?,?,?)", [id, t, now(), actor]) }
            for t in have.subtracting(want) { try db.run("DELETE FROM bookmark_tags WHERE bookmark_id=? AND tag=?", [id, t]) }
        }
    }

    // MARK: Notes on using a site (hopper#483, on the site since hopper#904)

    /// Writes the agent's note on the site: replaced, or added as a paragraph after what is there.
    /// `adapter` names the site adapter that drives the site (empty clears it). Returns the site's id.
    @discardableResult
    public func writeSiteNote(host: String, text: String?, append: Bool, adapter: String?, actor: String) throws -> Int {
        let site = try siteID(host)
        try db.transaction {
            if let text {
                let old = try db.value("SELECT text FROM site_notes WHERE site_id=? AND author='agent'", [site]) as? String
                let new = append && !(old ?? "").isEmpty ? old! + "\n\n" + text : text
                try db.run("""
                    INSERT INTO site_notes(site_id, author, text, updated_at, updated_by) VALUES(?, 'agent', ?, ?, ?)
                    ON CONFLICT(site_id, author) DO UPDATE SET text=excluded.text, updated_at=excluded.updated_at, updated_by=excluded.updated_by
                    """, [site, new, now(), actor])
                try log("site", site, "note", before: old, after: new, actor: actor)
            }
            if let adapter {
                let old = try db.value("SELECT adapter FROM sites WHERE id=?", [site]) as? String ?? ""
                if old != adapter {
                    try db.run("UPDATE sites SET adapter=?, updated_at=?, updated_by=? WHERE id=?", [adapter, now(), actor, site])
                    try log("site", site, "adapter", before: old, after: adapter, actor: actor)
                }
            }
        }
        return site
    }

    /// Takes the agent's note and the adapter off a site. False if it had neither.
    public func clearSiteNote(host: String, actor: String) throws -> Bool {
        let h = Store.siteHost(host)
        guard let site = try db.value("SELECT id FROM sites WHERE host=?", [h]) as? Int else { return false }
        let note = try db.value("SELECT text FROM site_notes WHERE site_id=? AND author='agent'", [site]) as? String
        let adapter = try db.value("SELECT adapter FROM sites WHERE id=?", [site]) as? String ?? ""
        guard note != nil || !adapter.isEmpty else { return false }
        try db.transaction {
            if let note {
                try db.run("DELETE FROM site_notes WHERE site_id=? AND author='agent'", [site])
                try log("site", site, "note", before: note, after: nil, actor: actor)
            }
            if !adapter.isEmpty {
                try db.run("UPDATE sites SET adapter='', updated_at=?, updated_by=? WHERE id=?", [now(), actor, site])
                try log("site", site, "adapter", before: adapter, after: "", actor: actor)
            }
        }
        return true
    }

    /// Sites with the agent's notes or an adapter, for SITE (and the sites above and below it) or all:
    /// `host`, `note`, `adapter`, `updated_at`, `updated_by`.
    public func siteNotes(site: String? = nil) throws -> [[String: Any]] {
        let rows = try db.rows("""
            SELECT s.id, s.host, coalesce(n.text, '') AS note, s.adapter, coalesce(n.updated_at, s.updated_at) AS updated_at,
                   coalesce(n.updated_by, s.updated_by) AS updated_by
            FROM sites s LEFT JOIN site_notes n ON n.site_id = s.id AND n.author = 'agent'
            WHERE n.id IS NOT NULL OR s.adapter != '' ORDER BY s.host
            """)
        guard let site else { return rows }
        let want = Store.siteHost(site)
        return rows.filter { r in
            let h = r["host"] as? String ?? ""
            return h == want || h.hasSuffix("." + want) || want.hasSuffix("." + h)
        }
    }

    // MARK: Site settings

    /// A site's own settings (the host's, www. or not; not its parent domain's).
    public func site(_ host: String) throws -> [String: Any] {
        guard let s = try db.value("SELECT settings FROM sites WHERE host=?", [Store.siteHost(host)]) as? String,
              let obj = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return [:] }
        return obj
    }

    /// Sites with settings of their own.
    public func sites() throws -> [[String: Any]] {
        try db.rows("SELECT host, settings, updated_at, updated_by FROM sites WHERE settings != '{}' ORDER BY host").map { r in
            var r = r
            r["settings"] = (r["settings"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? [:]
            return r
        }
    }

    public func setSite(_ host: String, key: String, value: Any?, actor: String) throws -> [String: Any] {
        var s: [String: Any] = [:]
        // Read and written in one transaction: the app and `toque` may set two keys at once.
        try db.transaction {
            s = try site(host)
            let before = s[key]
            s[key] = value
            if let before, let value, "\(before)" == "\(value)" { return }
            if before == nil, value == nil { return }
            let id = try siteID(host)
            try db.run("UPDATE sites SET settings=?, updated_at=?, updated_by=? WHERE id=?", [JSON.string(s, pretty: false), now(), actor, id])
            try log("site", id, "settings.\(key)", before: before.map { "\($0)" }, after: value.map { "\($0)" }, actor: actor)
        }
        siteLock.withLock { siteCache = nil }
        return s
    }

    /// The value of KEY for a host: its own, or the nearest parent domain's that has one. Asked
    /// several times per page load, so every site's settings are kept until the database changes
    /// (this connection's writes clear them; `data_version` tells of another's).
    public func siteValue(_ host: String, _ key: String) -> Any? {
        let version = (try? db.value("PRAGMA data_version")) as? Int
        let all: [String: [String: Any]] = siteLock.withLock {
            if let c = siteCache, let version, c.version == version { return c.all }
            var m: [String: [String: Any]] = [:]
            for r in (try? sites()) ?? [] { if let h = r["host"] as? String { m[h] = r["settings"] as? [String: Any] } }
            if let version { siteCache = (version, m) }
            return m
        }
        var h = Store.siteHost(host)
        while !h.isEmpty {
            if let v = all[h]?[key] { return v }
            guard let dot = h.firstIndex(of: ".") else { break }
            h = String(h[h.index(after: dot)...])
        }
        return nil
    }
    private let siteLock = NSLock()
    private var siteCache: (version: Int, all: [String: [String: Any]])?

    // MARK: Backups (App Kit DATA rule 4)

    /// A consistent copy of the database in backups/, then the scheduled copies thinned (every
    /// day for 14 days, a week's newest back to 8 weeks, a month's back to 6 months, always the
    /// newest; copies made before migrations are never touched). Returns the copy's path.
    @discardableResult
    public func backup(dir: URL? = nil) throws -> String {
        let dir = dir ?? URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let to = dir.appendingPathComponent("browser-\(f.string(from: Date())).sqlite")
        if FileManager.default.fileExists(atPath: to.path) { return to.path }   // made this very second, for another reason
        try db.exec("VACUUM INTO '\(to.path.replacingOccurrences(of: "'", with: "''"))'")
        try Backups.thin(dir: dir, prefix: "browser-2", now: Date())
        return to.path
    }

    /// When the newest scheduled copy was made, or nil.
    public func lastBackup(dir: URL? = nil) -> Date? {
        let dir = dir ?? URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("backups")
        return Backups.copies(dir: dir, prefix: "browser-2").map(\.date).max()
    }

    // MARK: Downloads

    public func startDownload(url: String, actor: String) throws -> Int {
        try db.run("INSERT INTO downloads(url, started_at, actor) VALUES(?,?,?)", [url, now(), actor])
        return db.lastID
    }

    public func updateDownload(id: Int, path: String? = nil, bytes: Int? = nil, state: String? = nil) throws {
        if let path { try db.run("UPDATE downloads SET path=? WHERE id=?", [path, id]) }
        if let bytes { try db.run("UPDATE downloads SET bytes=? WHERE id=?", [bytes, id]) }
        if let state {
            try db.run("UPDATE downloads SET state=?, finished_at=CASE WHEN ?='running' THEN NULL ELSE ? END WHERE id=?",
                       [state, state, now(), id])
        }
    }

    public func downloads(limit: Int = 30) throws -> [[String: Any]] {
        try db.rows("SELECT id, url, path, started_at, finished_at, bytes, state, actor FROM downloads ORDER BY id DESC LIMIT ?", [limit])
    }

    // MARK: Import from Chrome

    private static var chromeProfile: URL {
        Paths.userHome.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
    }

    /// Chrome's bookmarks (bar and other), as folders "Bar/…" and "Other/…".
    public func importChromeBookmarks(apply: Bool, actor: String) throws -> Int {
        let file = Store.chromeProfile.appendingPathComponent("Bookmarks")
        guard let data = try? Data(contentsOf: file),
              let root = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["roots"] as? [String: Any]
        else { throw CoreError("no Chrome bookmarks at \(file.path)") }
        var found: [(String, String, String)] = []
        func walk(_ node: [String: Any], _ folder: String) {
            if node["type"] as? String == "url", let url = node["url"] as? String, !url.lowercased().hasPrefix("javascript:") {
                found.append((url, node["name"] as? String ?? "", folder))
            }
            for child in node["children"] as? [[String: Any]] ?? [] {
                let name = child["name"] as? String ?? ""
                walk(child, child["type"] as? String == "folder" ? (folder.isEmpty ? name : "\(folder)/\(name)") : folder)
            }
        }
        if let bar = root["bookmark_bar"] as? [String: Any] { walk(bar, "Bar") }
        if let other = root["other"] as? [String: Any] { walk(other, "Other") }
        let existing = Set(try db.rows("SELECT p.url FROM bookmarks b JOIN pages p ON p.id = b.page_id").compactMap { $0["url"] as? String })
        let fresh = found.filter { !existing.contains($0.0) }
        if apply {
            try db.transaction { for (url, title, folder) in fresh { try addBookmark(url: url, title: title, folder: folder, actor: actor) } }
        }
        return fresh.count
    }

    /// Chrome's history (one visit per URL with its visit count), from a copy of the file.
    public func importChromeHistory(apply: Bool) throws -> Int {
        let src = Store.chromeProfile.appendingPathComponent("History")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("abr-chrome-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do { try FileManager.default.copyItem(at: src, to: tmp) } catch { throw CoreError("no Chrome history at \(src.path)") }
        let chrome = try Database(path: tmp.path)
        let rows = try chrome.rows("SELECT url, title, visit_count, last_visit_time FROM urls WHERE hidden=0 AND url LIKE 'http%'")
        if apply {
            try db.transaction {
                for r in rows {
                    let url = r["url"] as? String ?? ""
                    // Chrome counts microseconds since 1601.
                    let at = Double(r["last_visit_time"] as? Int ?? 0) / 1_000_000 - 11_644_473_600
                    let page = try pageID(url: url, title: r["title"] as? String ?? "")
                    // Imported once: a second import adds only what is new since.
                    try db.run("INSERT INTO visits(page_id, at, count, actor) SELECT ?1,?2,?3,'import' WHERE NOT EXISTS (SELECT 1 FROM visits WHERE page_id=?1 AND at=?2 AND actor='import')",
                               [page, at, max(1, r["visit_count"] as? Int ?? 1)])
                }
            }
        }
        return rows.count
    }

    // MARK: Helpers

    /// "AND"-joined LIKE clauses: every word must appear in one of the columns.
    private func wordFilter(_ query: String, columns: [String]) -> (String, [Any?]) {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return ("1", []) }
        var parts: [String] = [], params: [Any?] = []
        for w in words {
            // LIKE folds the case of A to Z only.
            guard w.utf8.allSatisfy({ $0 < 128 }) else {
                parts.append("(" + columns.map { "has_text(\($0), ?)" }.joined(separator: " OR ") + ")")
                params += Array(repeating: w.lowercased(), count: columns.count)
                continue
            }
            parts.append("(" + columns.map { "\($0) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")")
            let literal = w.replacingOccurrences(of: "([\\\\%_])", with: "\\\\$1", options: .regularExpression)
            params += Array(repeating: "%\(literal)%", count: columns.count)
        }
        return (parts.joined(separator: " AND "), params)
    }
}
