import Foundation

// The text of pages the user has read, for finding one again by what it said (hopper#490; `history.text`).
// A file of its own beside the database, so the daily backups never hold it, and nothing but a search
// reads it. The text follows the history: a page forgotten there is forgotten here, index and all.

public final class PageTexts: @unchecked Sendable {
    public static var file: URL { Paths.home.appendingPathComponent("history-text.sqlite") }
    /// The most characters kept of one page, and how long a page not opened again stays.
    public static let longest = 200_000, days = 366.0
    private let db: Database

    public init() throws {
        Paths.ensure()
        let new = !FileManager.default.fileExists(atPath: Self.file.path)
        db = try Database(path: Self.file.path)
        // The index holds no copy of the text (content=''), so taking a page out of it needs the text it was
        // given: `drop` does that. secure-delete takes the words out of the index at once, not at a later merge.
        try db.exec("""
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS texts(id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL, at REAL NOT NULL, body BLOB NOT NULL);
            CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(title, body, content='', tokenize='unicode61 remove_diacritics 0');
            """)
        if new {
            try db.run("INSERT INTO words(words, rank) VALUES('secure-delete', 1)")
            var url = Self.file, v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? url.setResourceValues(v)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
        }
    }

    public func keep(url: String, title: String, text: String, at: Double = Date().timeIntervalSince1970) throws {
        let body = String(text.prefix(Self.longest)).replacingOccurrences(of: "\0", with: "")
        guard url.hasPrefix("http"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let packed = try (Data(body.utf8) as NSData).compressed(using: .zlib) as Data
        try db.transaction {
            if let old = try db.rows("SELECT id, title, body FROM texts WHERE url=?", [url]).first {
                if old["body"] as? Data == packed, old["title"] as? String == title {
                    try db.run("UPDATE texts SET at=? WHERE url=?", [at, url])
                    return
                }
                try drop(old)
            }
            try db.run("INSERT INTO texts(url, title, at, body) VALUES(?,?,?,?)", [url, title, at, packed])
            try db.run("INSERT INTO words(rowid, title, body) VALUES(?,?,?)", [db.lastID, title, body])
        }
    }

    /// Pages whose title and text have every word (each may be the start of one), newest first, with the passage.
    public func search(_ query: String, limit: Int = 30, sinceDays: Double? = nil) throws -> [[String: Any]] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } }
        guard !words.isEmpty else { return [] }
        let match = words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " ")
        return try db.rows("""
            SELECT id, url, title, at, body FROM texts WHERE id IN (SELECT rowid FROM words WHERE words MATCH ?) AND at >= ?
            ORDER BY at DESC LIMIT ?
            """, [match, sinceDays.map { Date().timeIntervalSince1970 - $0 * 86400 } ?? 0, limit]).map { r in
            ["url": r["url"] ?? "", "title": r["title"] ?? "", "at": r["at"] ?? 0.0, "passage": Self.passage(Self.unpack(r["body"]), words)]
        }
    }

    /// The stretch of text around the first of the words, on one line.
    static func passage(_ text: String, _ words: [String]) -> String {
        let hit = words.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first?.lowerBound ?? text.startIndex
        let from = text.index(hit, offsetBy: -70, limitedBy: text.startIndex) ?? text.startIndex
        let to = text.index(hit, offsetBy: 150, limitedBy: text.endIndex) ?? text.endIndex
        let line = text[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (from > text.startIndex ? "…" : "") + line + (to < text.endIndex ? "…" : "")
    }

    /// Forgets every text the history no longer vouches for: `visits` has the last visit left to each page.
    /// A text was read within moments of a visit, so an older visit alone does not keep it.
    public func follow(_ visits: [String: Double]) throws {
        let oldest = Date().timeIntervalSince1970 - Self.days * 86400
        let gone = try db.rows("SELECT id, url, at FROM texts").filter { r in
            let at = r["at"] as? Double ?? 0
            return at < oldest || (visits[r["url"] as? String ?? ""] ?? 0) < at - 600
        }.compactMap { $0["id"] as? Int }
        guard !gone.isEmpty else { return }
        try db.transaction {
            for id in gone { if let r = try db.rows("SELECT id, title, body FROM texts WHERE id=?", [id]).first { try drop(r) } }
        }
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public func count() -> Int { (try? db.value("SELECT count(*) FROM texts")) as? Int ?? 0 }

    private func drop(_ r: [String: Any]) throws {
        try db.run("INSERT INTO words(words, rowid, title, body) VALUES('delete',?,?,?)", [r["id"], r["title"], Self.unpack(r["body"])])
        try db.run("DELETE FROM texts WHERE id=?", [r["id"]])
    }

    private static func unpack(_ v: Any?) -> String {
        guard let d = v as? Data, let raw = try? (d as NSData).decompressed(using: .zlib) as Data else { return "" }
        return String(decoding: raw, as: UTF8.self)
    }
}
