import Foundation
import SQLite3

// A small SQLite wrapper. WAL mode and a busy timeout, so the app and `toque` can share the file.

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class Database: @unchecked Sendable {
    private let db: OpaquePointer
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw CoreError("cannot open \(path)")
        }
        db = handle
        sqlite3_busy_timeout(db, 4000)
        // has_text(column, words in lower case): LIKE for letters beyond A to Z, å and a kept apart.
        sqlite3_create_function_v2(db, "has_text", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { ctx, _, args in
            guard let args, let text = sqlite3_value_text(args[0]), let word = sqlite3_value_text(args[1]) else { sqlite3_result_int(ctx, 0); return }
            sqlite3_result_int(ctx, String(cString: text).lowercased().contains(String(cString: word)) ? 1 : 0)
        }, nil, nil, nil)
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
    }

    deinit { sqlite3_close_v2(db) }

    private var message: String { String(cString: sqlite3_errmsg(db)) }

    public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? message
            sqlite3_free(err)
            throw CoreError("sqlite: \(m)")
        }
    }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw CoreError("sqlite: \(message)") }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, transient)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), transient) }
            default: sqlite3_bind_text(stmt, idx, "\(p!)", -1, transient)
            }
        }
        return stmt
    }

    /// Runs a write; returns the number of rows changed.
    @discardableResult
    public func run(_ sql: String, _ params: [Any?] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw CoreError("sqlite: \(message)") }
        return Int(sqlite3_changes(db))
    }

    public var lastID: Int { Int(sqlite3_last_insert_rowid(db)) }

    public func rows(_ sql: String, _ params: [Any?] = []) throws -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var out: [[String: Any]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw CoreError("sqlite: \(message)") }
            var row: [String: Any] = [:]
            for c in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, c)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, c))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, c))
                    row[name] = n > 0 ? Data(bytes: sqlite3_column_blob(stmt, c), count: n) : Data()
                default: row[name] = NSNull()
                }
            }
            out.append(row)
        }
        return out
    }

    public func value(_ sql: String, _ params: [Any?] = []) throws -> Any? {
        try rows(sql, params).first?.values.first
    }

    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }
}
