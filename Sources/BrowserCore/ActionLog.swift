import Foundation

/// What Claude did in the browser, one JSON line per command (`toque actions`, browser://actions), so the user can see
/// afterwards what was opened, clicked, typed and sent. Written as each command ends, by the app or by `toque` itself, to a
/// file a month in `actions/`; a file older than a year goes. Nothing here changes or removes a line. (Any program
/// running as the user can still edit the file: it is a record, not a proof.)
public enum ActionLog {
    static var folder: URL { Paths.home.appendingPathComponent("actions") }

    /// Commands that only look round the browser itself, or wait: they would drown the rest.
    private static let quiet: Set<String> = ["actions", "tabs", "where", "url", "wait", "status", "frames", "commands", "help", "ui state", "ui menus", "ui commands", "ui palette",
                                             "settings docs", "settings get", "settings", "settings schema", "suggest", "network", "console", "lists for", "locate", "map", "dialog"]
    /// Commands that read the page: one line for each page, not one for each look.
    private static let looks: Set<String> = ["text", "read", "snapshot", "source", "code", "shot", "pdf", "find"]
    nonisolated(unsafe) private static var lastLook: [String: String] = [:]
    private static let lock = NSLock()

    /// `what`: the name of the control it was for, as the page gives it. `page`: the address it happened on, kept without its query, which can hold a sign-in's code. `hidden`: in a private
    /// window, where neither the address nor what was typed is kept.
    public static func add(_ cmd: String, _ a: Args, page: String? = nil, what: String? = nil, tab: Int? = nil, hidden: Bool = false, error: String? = nil) {
        guard !quiet.contains(cmd) || (cmd == "settings" && ["set", "unset", "write"].contains(a[0] ?? "")), let line = line(cmd, a, page: page, what: what, tab: tab, hidden: hidden, error: error) else { return }
        let fm = FileManager.default, month = String(ISO8601DateFormatter().string(from: Date()).prefix(7)), file = folder.appendingPathComponent(month + ".jsonl")
        if !fm.fileExists(atPath: file.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for old in files().dropLast(11) { try? fm.removeItem(at: old) }
        }
        // One write to a file opened for appending: commands that end together never mix.
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        _ = Array((line + "\n").utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    private static func line(_ cmd: String, _ a: Args, page: String?, what: String?, tab: Int?, hidden: Bool, error: String?) -> String? {
        let session = String((a.options["session"] ?? "").prefix(8)), where_ = hidden ? nil : page.map(plain)
        if looks.contains(cmd) {
            let key = "\(session) \(tab ?? 0)", now = where_ ?? "private"
            lock.lock(); defer { lock.unlock() }
            if lastLook[key] == now { return nil }
            lastLook[key] = now
        }
        var o: [String: Any] = ["at": (Date().timeIntervalSince1970 * 1000).rounded() / 1000, "cmd": cmd]
        if !session.isEmpty { o["session"] = session }
        if a.actor != "claude" { o["by"] = a.actor }
        if let tab { o["tab"] = tab }
        if let where_ { o["page"] = where_ }
        if hidden { o["private"] = true } else {
            if let what, !what.isEmpty { o["what"] = short(what) }
            var words = a.positional.map(short)
            // A cookie's or a stored item's value can be a sign-in: its name is enough.
            if cmd == "cookies set", words.count > 1 { words = [words[0], "(not kept)"] }
            if cmd == "storage", let i = words.firstIndex(of: "set"), words.count > i + 2 { words = Array(words[...(i + 1)]) + ["(not kept)"] }
            let options = a.options.filter { !["session", "tab", "as", "out"].contains($0.key) }.mapValues(short)
            if !words.isEmpty { o["args"] = words }
            if !options.isEmpty { o["options"] = options }
            let flags = a.flags.subtracting(["json"]).sorted()
            if !flags.isEmpty { o["flags"] = flags }
        }
        if let error { o["error"] = short(error) }
        return JSON.string(o, pretty: false)
    }

    private static func short(_ s: String) -> String {
        if s.hasPrefix("http"), let u = URL(string: s), u.host() != nil { return plain(s) }
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    /// An address without its query, fragment, name or password.
    static func plain(_ s: String) -> String {
        guard var c = URLComponents(string: s) else { return String(s.prefix(200)) }
        if c.scheme == "data" || c.scheme == "blob" { return (c.scheme ?? "") + ":" }
        c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
        return String((c.string ?? "").prefix(300))
    }

    static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The newest first. `words` must all be in the line; `since`: seconds back.
    public static func rows(words: [String] = [], since: Double? = nil, limit: Int) -> [[String: Any]] {
        let from = since.map { Date().timeIntervalSince1970 - $0 } ?? 0
        var out: [[String: Any]] = []
        for f in files().reversed() {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for l in text.split(separator: "\n").reversed() {
                guard words.allSatisfy({ l.localizedCaseInsensitiveContains($0) }), let o = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any],
                      let at = o["at"] as? Double else { continue }
                if at < from { return out }
                out.append(o)
                if out.count == limit { return out }
            }
        }
        return out
    }

    /// "typed “hello” in 12", for the page and the terminal.
    public static func says(_ o: [String: Any]) -> String {
        let args = (o["args"] as? [String] ?? []).joined(separator: " "), options = (o["options"] as? [String: String] ?? [:]).sorted { $0.key < $1.key }.map { "--\($0.key) \($0.value)" }
        return ([o["cmd"] as? String ?? "", args] + options + (o["flags"] as? [String] ?? []).map { "--" + $0 }).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The user's Stop: while it is on, no command from `toque` runs, whoever types it. A file, so it outlasts a quit; only the
/// app's own menu, palette and page turn it off, never `toque`.
public enum AgentStop {
    private static var file: URL { Paths.home.appendingPathComponent("claude-stopped") }
    public static var on: Bool { FileManager.default.fileExists(atPath: file.path) }
    public static func set(_ stop: Bool) {
        if stop { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        else { try? FileManager.default.removeItem(at: file) }
    }
    public static let error = CoreError("the user has stopped Claude in \(Brand.name). Do nothing more in the browser, by any route, and ask them; History > Let Claude Continue in the menu bar ends it")
}
