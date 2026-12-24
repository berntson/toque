import Foundation

// Site adapters: commands that know one website well (a chat, a shop, a course site…) and drive it through
// `toque`. They live outside the browser, each in a folder with an `adapter.json`:
//
//   {"name": "teams", "run": "teams", "site": "teams.cloud.microsoft",
//    "summary": "Microsoft Teams: channels, threads, chats, Planner tasks"}
//
// `toque adapter add FOLDER` installs one; then `toque NAME ARGS…` runs `FOLDER/run ARGS…`.
// The register (adapters.json in Toque's home) keeps only names and folders; each manifest is
// read again when used, so an adapter's own edits apply at once. Built-in commands always win.
//
// Each adapter may keep data of its own, to help it work its site (a map of ids, where it left
// off, short-lived copies): `adapters/NAME/` in Toque's home, handed to the command as
// TOQUE_ADAPTER_DATA. The adapter makes it when it first needs it; everything in it can be deleted
// at any time, and records that matter belong to the app that owns them, not here.

public enum Adapters {
    public struct Adapter {
        public let name: String
        public let folder: String
        public let run: String
        public let site: String
        public let summary: String

        public var dictionary: [String: Any] {
            var d: [String: Any] = ["name": name, "folder": folder, "run": run, "site": site, "summary": summary,
                                    "data": Adapters.dataDir(name).path]
            d["data_bytes"] = Adapters.dataBytes(name)
            return d
        }
    }

    /// The adapter's own data folder (it may not exist yet).
    public static func dataDir(_ name: String) -> URL {
        Paths.home.appendingPathComponent("adapters").appendingPathComponent(name)
    }

    /// The bytes in the adapter's data folder, or nil when it has none.
    public static func dataBytes(_ name: String) -> Int? {
        let dir = dataDir(name)
        guard FileManager.default.fileExists(atPath: dir.path),
              let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return nil }
        var n = 0
        for case let u as URL in e { n += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return n
    }

    /// Deletes the adapter's data folder; returns whether there was one.
    @discardableResult
    public static func clearData(_ name: String) throws -> Bool {
        // A name only, so ".." or "" never names Toque's own folder or every adapter's.
        guard isName(name) else { throw CoreError("no adapter \(name)") }
        let dir = dataDir(name)
        guard FileManager.default.fileExists(atPath: dir.path) else { return false }
        try FileManager.default.removeItem(at: dir)
        return true
    }

    static func isName(_ s: String) -> Bool { s.range(of: "^[a-z][a-z0-9-]*$", options: .regularExpression) != nil }

    static func size(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    static var register: URL { Paths.home.appendingPathComponent("adapters.json") }

    static func folders() -> [String: String] {
        guard let d = try? Data(contentsOf: register),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return j
    }

    static func save(_ m: [String: String]) throws {
        try FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
        let d = try JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: register, options: .atomic)
    }

    /// Reads FOLDER/adapter.json.
    static func manifest(_ folder: String) throws -> Adapter {
        let url = URL(fileURLWithPath: folder).appendingPathComponent("adapter.json")
        guard let d = try? Data(contentsOf: url) else { throw CoreError("no adapter.json in \(folder)") }
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let name = j["name"] as? String, !name.isEmpty, let run = j["run"] as? String, !run.isEmpty else {
            throw CoreError("\(url.path) needs at least \"name\" and \"run\"")
        }
        guard isName(name) else {
            throw CoreError("an adapter's name is lowercase letters, digits and dashes, not \(name)")
        }
        let path = run.hasPrefix("/") ? run : URL(fileURLWithPath: folder).appendingPathComponent(run).path
        return Adapter(name: name, folder: folder, run: path, site: j["site"] as? String ?? "", summary: j["summary"] as? String ?? "")
    }

    public static func all() -> [Adapter] {
        folders().sorted { $0.key < $1.key }.compactMap { try? manifest($0.value) }
    }

    public static func find(_ name: String) -> Adapter? {
        guard let folder = folders()[name] else { return nil }
        return try? manifest(folder)
    }

    @discardableResult
    public static func add(_ folder: String) throws -> Adapter {
        let full = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL.path
        let a = try manifest(full)
        if Catalogue.commands.contains(where: { $0.name == a.name || $0.name.hasPrefix(a.name + " ") }) {
            throw CoreError("\(a.name) is a built-in command; give the adapter another name")
        }
        guard FileManager.default.isExecutableFile(atPath: a.run) else { throw CoreError("\(a.run) is not an executable file") }
        var m = folders()
        m[a.name] = full
        try save(m)
        return a
    }

    public static func remove(_ name: String) throws {
        var m = folders()
        guard m.removeValue(forKey: name) != nil else { throw CoreError("no adapter \(name); `\(Brand.cli) adapters` lists them") }
        try save(m)
    }

    static func line(_ a: Adapter) -> String {
        "  " + a.name.padding(toLength: 12, withPad: " ", startingAt: 0) + " " + a.summary + (a.site.isEmpty ? "" : " (\(a.site))")
    }

    /// The installed adapters, for `toque help`.
    public static var helpLines: [String] {
        let list = all()
        guard !list.isEmpty else { return [] }
        return ["", "Adapters (site commands installed with `adapter add`; `\(Brand.cli) NAME --help` for each):"] + list.map(line)
    }
}
