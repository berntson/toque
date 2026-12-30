import Foundation

// Shared ground for the app and `toque`: the name, where things live, arguments, replies, errors.

public enum Brand {
    public static let name = "Toque"
    public static let cli = "toque"
    /// Kept from the first name, Agent Browser: WebKit keeps cookies and site data under it, and the
    /// keychain and macOS permissions know the app by it. Renaming the app leaves it alone.
    public static let bundleID = "net.berntson.agent-browser"
    public static let env = "TOQUE"
    /// Earlier names, newest first. Their data folders are moved to the current name on first use.
    static let formerNames = ["Agent Browser"]
}

public enum Paths {
    private static let env = ProcessInfo.processInfo.environment
    private static let fm = FileManager.default

    /// The user's home folder; on iPhone, the app's own.
    static var userHome: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }

    /// Moves Application Support and Caches folders kept under an earlier name, once.
    private static let renamed: Void = {
        let lib = userHome.appendingPathComponent("Library")
        for base in ["Application Support", "Caches"] {
            let now = lib.appendingPathComponent(base).appendingPathComponent(Brand.name)
            guard !fm.fileExists(atPath: now.path) else { continue }
            for old in Brand.formerNames {
                let then = lib.appendingPathComponent(base).appendingPathComponent(old)
                if fm.fileExists(atPath: then.path) { try? fm.moveItem(at: then, to: now); break }
            }
        }
    }()

    /// Data: database, session, sites, control socket. `TOQUE_HOME` overrides.
    public static var home: URL {
        if let h = env["\(Brand.env)_HOME"], !h.isEmpty { return URL(fileURLWithPath: h) }
        _ = renamed
        return userHome.appendingPathComponent("Library/Application Support/\(Brand.name)")
    }
    /// `settings.json`. `TOQUE_SETTINGS_DIR` overrides.
    public static var settingsDir: URL {
        if let h = env["\(Brand.env)_SETTINGS_DIR"], !h.isEmpty { return URL(fileURLWithPath: h) }
        return home
    }
    /// An instance with a home of its own (`TOQUE_HOME`), for trying a build: what it does to the lists
    /// must not reach the user's.
    public static var isScratch: Bool { !(env["\(Brand.env)_HOME"] ?? "").isEmpty }
    /// Its cache, begun with a copy of the user's lists (a clone, so no space or time), to save a download.
    private static let scratchCache: URL = {
        let to = home.appendingPathComponent("cache")
        let from = userHome.appendingPathComponent("Library/Caches/\(Brand.name)")
        if !fm.fileExists(atPath: to.path), let names = try? fm.contentsOfDirectory(atPath: from.path) {
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            for n in names where n == "lists" {
                try? fm.copyItem(at: from.appendingPathComponent(n), to: to.appendingPathComponent(n))
            }
        }
        return to
    }()
    /// Downloaded and converted filter lists. `TOQUE_CACHE` overrides; a scratch home has its own.
    public static var cache: URL {
        if let h = env["\(Brand.env)_CACHE"], !h.isEmpty { return URL(fileURLWithPath: h) }
        if isScratch { return scratchCache }
        #if os(iOS)
        // Shared with the Safari extensions, which read the converted lists. The database is not: iOS ends
        // an app that holds a lock in a shared folder when it goes to sleep.
        if let shared { return shared.appendingPathComponent("Library/Caches/\(Brand.name)") }
        #endif
        _ = renamed
        return userHome.appendingPathComponent("Library/Caches/\(Brand.name)")
    }
    #if os(iOS)
    /// The folder the app and its Safari extensions share (the app group in Info.plist's `ToqueGroup`).
    public static let shared: URL? = (Bundle.main.object(forInfoDictionaryKey: "ToqueGroup") as? String)
        .flatMap { fm.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    #endif
    public static var database: URL { home.appendingPathComponent("browser.sqlite") }
    public static var settings: URL { settingsDir.appendingPathComponent("settings.json") }
    public static var session: URL { home.appendingPathComponent("session.json") }
    public static var sites: URL { home.appendingPathComponent("sites") }
    /// The control socket. A Unix socket path holds at most 103 bytes; under a long TOQUE_HOME it
    /// goes in the user's temporary folder instead, named after the home folder.
    public static var socket: String {
        let p = home.appendingPathComponent("control.sock").path
        guard p.utf8.count > 100 else { return p }
        let tag = String(UInt32(truncatingIfNeeded: home.path.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }), radix: 16)
        return "/tmp/\(Brand.cli)-\(getuid())-\(tag).sock"
    }

    /// The Resources folder beside `bin/`, for `toque` itself (the app has its own copy).
    static var sourceResources: URL? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
    }

    public static func ensure() {
        for dir in [home, settingsDir, sites, cache] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
}

/// The person this copy of the browser belongs to, as its records name them: tabs, bookmarks and
/// changes are theirs or Claude's. A new database says "user"; one made with another word keeps it
/// (the word is in its tables' own rules), so records and the tools that read them never change.
/// `--as user` and `--for user` mean this word whichever it is.
public enum Person {
    public static let id: String = word(in: Paths.database.path) ?? "user"

    public static func canonical(_ who: String) -> String { who == "user" ? id : who }

    static func word(in path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path), let db = try? Database(path: path),
              let rows = try? db.rows("SELECT sql FROM sqlite_master WHERE type = 'table' AND name IN ('bookmarks', 'visits') ORDER BY name") else { return nil }
        for case let sql as String in rows.map({ $0["sql"] }) {
            if let r = sql.range(of: #"(owner|added_by|actor) TEXT NOT NULL DEFAULT '[a-z]+'"#, options: .regularExpression) {
                return sql[r].split(separator: "'").last.map(String.init)
            }
        }
        return nil
    }
}

public struct CoreError: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// What a command returns: JSON for `--json` and pages, text for people.
public struct Reply {
    public var json: Any
    public var text: String
    public init(_ json: Any, _ text: String) { self.json = json; self.text = text }
    public static func text(_ s: String) -> Reply { Reply(["ok": true, "message": s], s) }
}

/// Parsed arguments: positionals, `--flag value` options and boolean `--flags`.
public struct Args {
    public var positional: [String] = []
    public var options: [String: String] = [:]
    public var flags: Set<String> = []

    /// Options that take a value; every other `--name` is a boolean flag, and so is a valued name
    /// followed by another option (`new --window --note X`).
    public static let valued: Set<String> = ["as", "rules", "hide", "field", "tab", "limit", "folder", "title", "since", "older-than", "host", "to", "text", "file", "note", "move", "resize", "timeout", "brightness", "contrast", "sepia", "base", "tag", "tags", "summary",
                                              "frame", "nth", "state", "url", "js", "for", "viewport", "ua", "appearance", "media", "scale",
                                              "profile", "match", "world", "run-at", "frames", "mods", "steps", "from", "at", "days", "path",
                                              "delay", "filter", "el", "session", "out", "within", "only", "name", "har", "press", "adapter", "downloads",
                                              "signed-out", "every", "hours", "also", "weight", "rounds", "look",
                                              "when", "bookmark", "size", "fields", "section", "context", "source"]

    public init(_ argv: [String]) {
        var i = 0
        while i < argv.count {
            let a = argv[i]
            if a == "--" { positional += argv[(i + 1)...]; break }
            if a.hasPrefix("--"), a.count > 2 {
                let body = String(a.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    options[String(body[..<eq])] = String(body[body.index(after: eq)...])
                } else if Args.valued.contains(body), i + 1 < argv.count, !argv[i + 1].hasPrefix("--") {
                    options[body] = argv[i + 1]; i += 1
                } else {
                    flags.insert(body)
                }
            } else {
                positional.append(a)
            }
            i += 1
        }
    }

    public init(positional: [String], options: [String: String] = [:], flags: Set<String> = []) {
        self.positional = positional; self.options = options; self.flags = flags
    }

    public var actor: String { options["as"].map(Person.canonical) ?? "claude" }
    /// Whose a tab becomes (`--for`): "user" is whoever this copy belongs to.
    public var owner: String? { options["for"].map(Person.canonical) }

    /// Options every command takes, or that `toque` adds by itself.
    public static let everywhere: Set<String> = ["as", "tab", "session", "out", "json"]

    /// Refuses a flag or option `command` does not know, so a mistyped or misplaced one (`--help`
    /// after others, a flag from another command) never runs a command that cannot be undone as
    /// if it were absent (hopper#2044).
    public func refuseUnknown(_ command: String, flags known: Set<String>, options valued: Set<String> = []) throws {
        let bad = flags.subtracting(known).subtracting(Args.everywhere).map { "--" + $0 }
            + options.keys.filter { !valued.contains($0) && !Args.everywhere.contains($0) }.map { "--" + $0 }
        guard bad.isEmpty else {
            throw CoreError("\(command) does not take \(bad.sorted().joined(separator: ", ")); nothing done. `\(Brand.cli) help \(command)`")
        }
    }
    public var json: Bool { flags.contains("json") }
    /// A count or a size: never negative, nor so large that sums on it overflow.
    public func int(_ key: String, _ fallback: Int) -> Int { min(1_000_000, max(0, options[key].flatMap(Int.init) ?? fallback)) }
    public subscript(_ i: Int) -> String? { i < positional.count ? positional[i] : nil }

    /// For sending over the socket or a page bridge.
    public var dictionary: [String: Any] { ["args": positional, "options": options, "flags": Array(flags)] }
    public init(dictionary d: [String: Any]) {
        positional = d["args"] as? [String] ?? []
        options = d["options"] as? [String: String] ?? [:]
        flags = Set(d["flags"] as? [String] ?? [])
    }
}

public enum JSON {
    public static func string(_ v: Any, pretty: Bool = true) -> String {
        var opts: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        if pretty { opts.insert(.prettyPrinted) }
        return (try? JSONSerialization.data(withJSONObject: v, options: opts)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    /// Parses JSON with `//` and `/* */` comments and trailing commas, which JSON5 has. Its Infinity
    /// and NaN are refused: they cannot be written back.
    public static func parseC(_ text: String) throws -> Any {
        let v = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.json5Allowed, .fragmentsAllowed])
        func finite(_ v: Any) -> Bool {
            if let a = v as? [Any] { return a.allSatisfy(finite) }
            if let o = v as? [String: Any] { return o.values.allSatisfy(finite) }
            return (v as? NSNumber)?.doubleValue.isFinite ?? true
        }
        guard finite(v) else { throw CoreError("a number is not finite") }
        return v
    }
}

extension JSON {
    /// The text of a JSONC object with KEY (at its top level) set to VALUE, or taken out for nil,
    /// and everything else as it was. Nil when the text is not laid out as an object it can follow.
    static func edit(_ text: String, key: String, to value: Any?) -> String? {
        let s = Array(text.utf8)
        func skip(_ from: Int) -> Int {   // past spaces and comments
            var i = from
            while i < s.count {
                if [0x20, 0x09, 0x0A, 0x0D].contains(s[i]) { i += 1 }
                else if s[i] == 0x2F, i + 1 < s.count, s[i + 1] == 0x2F { while i < s.count, s[i] != 0x0A { i += 1 } }
                else if s[i] == 0x2F, i + 1 < s.count, s[i + 1] == 0x2A {
                    i += 2
                    while i + 1 < s.count, !(s[i] == 0x2A && s[i + 1] == 0x2F) { i += 1 }
                    i += 2
                } else { break }
            }
            return min(i, s.count)
        }
        func past(_ from: Int) -> Int? {   // past one value
            var i = from, depth = 0
            while i < s.count {
                switch s[i] {
                case 0x22, 0x27:
                    let quote = s[i]
                    i += 1
                    while i < s.count, s[i] != quote { i += s[i] == 0x5C ? 2 : 1 }
                    guard i < s.count else { return nil }
                    if depth == 0 { return i + 1 }
                case 0x7B, 0x5B: depth += 1
                case 0x7D, 0x5D:
                    if depth == 0 { return i }
                    depth -= 1
                    if depth == 0 { return i + 1 }
                case 0x2C, 0x20, 0x09, 0x0A, 0x0D: if depth == 0 { return i }
                case 0x2F:
                    if depth == 0 { return i }
                    let j = skip(i)
                    if j > i { i = j; continue }
                default: break
                }
                i += 1
            }
            return nil
        }
        func cut(_ a: Int, _ b: Int, _ with: String) -> String { String(decoding: s[..<a], as: UTF8.self) + with + String(decoding: s[b...], as: UTF8.self) }
        let shown = value.map { string($0).replacingOccurrences(of: "\n", with: "\n  ") }
        var i = skip(0)
        guard i < s.count, s[i] == 0x7B else { return nil }
        i += 1
        var end = i, comma = true   // after the last entry, and whether one may follow it as it is
        while true {
            let start = skip(i)
            guard start < s.count else { return nil }
            if s[start] == 0x7D { break }
            guard let nameEnd = past(start) else { return nil }
            let raw = String(decoding: s[start..<nameEnd], as: UTF8.self)
            let colon = skip(nameEnd)
            guard colon < s.count, s[colon] == 0x3A else { return nil }
            let v = skip(colon + 1)
            guard let vEnd = past(v), vEnd > v else { return nil }
            let after = skip(vEnd), more = after < s.count && s[after] == 0x2C
            if raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) == key {
                if let shown { return cut(v, vEnd, shown) }
                // Out with its comma, its line too when it had one to itself.
                var a = start, b = more ? after + 1 : vEnd
                while a > 0, s[a - 1] == 0x20 || s[a - 1] == 0x09 { a -= 1 }
                if a > 0, s[a - 1] == 0x0A, b < s.count, s[b] == 0x0A { b += 1 } else { a = start }
                return cut(a, b, "")
            }
            end = more ? after + 1 : vEnd
            comma = more
            i = end
        }
        guard let shown else { return text }
        return cut(end, end, (comma ? "" : ",") + "\n  " + string(key) + ": " + shown + (skip(end) < s.count && s[end] == 0x7D ? "\n" : ""))
    }
}

/// A small file read and parsed once, then again only when it changes on disk (another inode, size or
/// time: writes are atomic), so a value asked for many times a page load costs a stat.
public final class FileCache<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (path: String, inode: UInt64, size: Int64, sec: Int, nsec: Int, value: T)?
    public init() {}

    public func value(_ url: URL, parse: (Data?) throws -> T) rethrows -> T {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return try parse(nil) }
        lock.lock()
        let hit = last
        lock.unlock()
        if let l = hit, l.path == url.path, l.inode == s.st_ino, l.size == s.st_size,
           l.sec == s.st_mtimespec.tv_sec, l.nsec == s.st_mtimespec.tv_nsec { return l.value }
        let v = try parse(try? Data(contentsOf: url))
        lock.lock()
        last = (url.path, s.st_ino, s.st_size, s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec, v)
        lock.unlock()
        return v
    }
}

public func now() -> Double { Date().timeIntervalSince1970 }

public func hostOf(_ url: String) -> String { URL(string: url)?.host()?.lowercased() ?? "" }

public func ago(_ t: Double) -> String {
    let s = now() - t
    if s < 60 { return "just now" }
    if s < 3600 { return "\(Int(s / 60)) min ago" }
    if s < 86400 { return "\(Int(s / 3600)) h ago" }
    return "\(Int(s / 86400)) d ago"
}
