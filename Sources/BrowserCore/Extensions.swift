import CryptoKit
import Foundation

// Extensions: page scripts and commands Claude (or the user) adds while working, without a rebuild.
// One file per extension in `extensions/` beside the database, a script with a header:
//
//   // @match example.com, *.example.org     (hosts; `*` for every site; default *)
//   // @world isolated | page                           (default isolated: pages cannot see it)
//   // @run-at end | start                              (document end or start; default end)
//   // @frames main | all                               (default main)
//   // @command                                         (not run on pages; `toque ext run NAME`)
//   // @when safari=full|plain                         (only where that site switch has one of these
//                                                       values, an unset one counting as its default)
//   // @off                                             (kept, but not run: `toque ext on NAME`)
//   // @title What Settings calls it                    (default its name)
//   // @note what it is for
//
// Page scripts reach open tabs on their next load (`ext reload` after editing a file by hand);
// a command's body runs as a function with `args` (the words after its name) and may return a value.

public struct Extension {
    public let name: String
    public let match: [String]
    public let world: String
    public let runAt: String
    public let frames: String
    public let command: Bool
    public let note: String
    public let title: String
    /// Site switches this runs under: key → allowed values (`@when safari=full|plain`; hopper#2108).
    public let when: [String: [String]]
    public let off: Bool
    public let body: String
    public let file: URL

    public var dictionary: [String: Any] {
        ["name": name, "match": match, "world": world, "runAt": runAt, "frames": frames, "command": command, "note": note, "title": title, "when": when, "on": !off, "file": file.path]
    }

    /// Whether it runs on a page whose site switches read `value` (nil: unset, so the default).
    public func runs(_ value: (String) -> String?) -> Bool {
        when.allSatisfy { key, allowed in allowed.contains(value(key) ?? SiteSettings.fallback(key) ?? "") }
    }
}

public enum Extensions {
    public static var folder: URL { Paths.home.appendingPathComponent("extensions") }

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
    }

    public static func all() -> [Extension] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "js" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap(parse)
    }

    public static func named(_ name: String) -> Extension? { all().first { $0.name == name } }

    public static func parse(_ file: URL) -> Extension? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var meta: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("//") else { if l.isEmpty { continue } else { break } }
            let rest = l.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("@") else { continue }
            let parts = rest.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
            guard let key = parts.first?.lowercased() else { continue }   // a bare "// @"
            meta[key, default: ""] += (meta[key].map { $0.isEmpty ? "" : ", " } ?? "") + (parts.count > 1 ? parts[1] : "")
        }
        let match = (meta["match"] ?? "*").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return Extension(name: file.deletingPathExtension().lastPathComponent, match: match.isEmpty ? ["*"] : match,
                         world: meta["world"] == "page" ? "page" : "isolated", runAt: meta["run-at"] == "start" ? "start" : "end",
                         frames: meta["frames"] == "all" ? "all" : "main", command: meta["command"] != nil,
                         note: meta["note"] ?? "", title: meta["title"].flatMap { $0.isEmpty ? nil : $0 } ?? file.deletingPathExtension().lastPathComponent, when: parseWhen(meta["when"] ?? ""), off: meta["off"] != nil, body: text, file: file)
    }

    /// `safari=full|plain, other=on` → ["safari": ["full", "plain"], "other": ["on"]].
    static func parseWhen(_ text: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for part in text.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard kv.count == 2, !kv[0].isEmpty else { continue }
            out[kv[0], default: []] += kv[1].split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return out
    }

    /// Writes an extension, header first. Replaces one of the same name.
    public static func write(name: String, body: String, match: String?, world: String?, runAt: String?, frames: String?,
                             command: Bool, note: String?, title: String? = nil, when: String? = nil, actor: String) throws -> URL {
        guard valid(name) else { throw CoreError("an extension name is letters, digits, dots, dashes and underscores") }
        if let w = world, !["page", "isolated"].contains(w) { throw CoreError("--world page|isolated") }
        if let r = runAt, !["start", "end"].contains(r) { throw CoreError("--run-at start|end") }
        if let f = frames, !["main", "all"].contains(f) { throw CoreError("--frames main|all") }
        if let w = when {
            let parsed = parseWhen(w)
            guard !parsed.isEmpty else { throw CoreError("--when KEY=VALUE|VALUE (a site switch, e.g. safari=full|plain)") }
            for (k, vs) in parsed {
                guard let def = SiteSettings.keys.first(where: { $0.0 == k }) else { throw CoreError("--when: no site setting \(k)") }
                if !def.1.isEmpty, !def.1.contains("*"), let bad = vs.first(where: { !def.1.contains($0) }) { throw CoreError("--when: \(k) is one of \(def.1.joined(separator: ", ")), not \(bad)") }
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        var head = ["// \(name): \(stamp), \(actor)"]
        if command { head.append("// @command") } else { head.append("// @match \(match ?? "*")") }
        if let world { head.append("// @world \(world)") }
        if !command, let runAt { head.append("// @run-at \(runAt)") }
        if !command, let frames { head.append("// @frames \(frames)") }
        if !command, let when { head.append("// @when \(when)") }
        if let title { head.append("// @title \(title)") }
        if let note { head.append("// @note \(note)") }
        // A body that brings its own header keeps it; ours goes above.
        let f = folder.appendingPathComponent("\(name).js")
        try (head.joined(separator: "\n") + "\n" + body + (body.hasSuffix("\n") ? "" : "\n")).write(to: f, atomically: true, encoding: .utf8)
        return f
    }

    public static func remove(_ name: String) -> Bool {
        (try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(name).js"))) != nil
    }

    /// The file says it itself: `// @off` in its header.
    static func turn(_ e: Extension, on: Bool) throws {
        guard e.off == on else { return }
        var lines = e.body.components(separatedBy: "\n")
        let header = lines.prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.count
        if on { for i in (0..<header).reversed() where lines[i].range(of: #"^\s*//\s*@off\b"#, options: [.regularExpression, .caseInsensitive]) != nil { lines.remove(at: i) } }
        else { lines.insert("// @off", at: min(1, header)) }
        try lines.joined(separator: "\n").write(to: e.file, atomically: true, encoding: .utf8)
    }

    static func line(_ e: Extension) -> String {
        let where_ = (e.off ? "off · " : "") + (e.command ? "command" : "\(e.match.joined(separator: ", ")) · \(e.world) · \(e.runAt)\(e.frames == "all" ? " · all frames" : "")\(e.when.isEmpty ? "" : " · when " + e.when.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.joined(separator: "|"))" }.joined(separator: ", "))")
        return "\(e.name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(where_)\(e.note.isEmpty ? "" : "  — \(e.note)")"
    }

    static func run(_ name: String, _ a: Args) throws -> Reply {
        switch name {
        case "ext":
            if let n = a[0] {
                guard let e = named(n) else { throw CoreError("no extension \(n); `\(Brand.cli) ext` lists them") }
                return Reply(e.dictionary.merging(["body": e.body]) { $1 }, e.body)
            }
            let all = all()
            return Reply(all.map(\.dictionary), all.isEmpty ? "No extensions yet (\(folder.path))." : all.map(line).joined(separator: "\n"))
        case "ext add":
            guard let n = a[0] else { throw CoreError("ext add NAME (CODE | --file PATH) [--match HOSTS] [--world page|isolated] [--run-at start|end] [--frames all] [--when KEY=V|V] [--command] [--title NAME]") }
            let body: String
            if let f = a.options["file"] { body = try String(contentsOfFile: (f as NSString).expandingTildeInPath, encoding: .utf8) }
            else if a.positional.count > 1 { body = a.positional.dropFirst().joined(separator: " ") }
            else { throw CoreError("give the code as text or --file PATH") }
            let f = try write(name: n, body: body, match: a.options["match"], world: a.options["world"], runAt: a.options["run-at"],
                              frames: a.options["frames"], command: a.flags.contains("command"), note: a.options["note"], title: a.options["title"], when: a.options["when"], actor: a.actor)
            return Reply(["name": n, "file": f.path], "Wrote \(f.path)" + (a.flags.contains("command") ? "; run it with `\(Brand.cli) ext run \(n)`." : "; open pages pick it up on their next load."))
        case "ext remove":
            guard let n = a[0] else { throw CoreError("ext remove NAME") }
            return remove(n) ? Reply(["removed": n], "Removed \(n).") : Reply(["removed": NSNull()], "No extension \(n).")
        case "ext on", "ext off":
            guard let n = a[0], let e = named(n) else { throw CoreError("no extension \(a[0] ?? "named"); `\(Brand.cli) ext` lists them") }
            try turn(e, on: name == "ext on")
            return Reply(["name": n, "on": name == "ext on"], "\(n) is \(name == "ext on" ? "on" : "off"); open pages follow on their next load.")
        default:
            throw CoreError("unknown command \(name)")
        }
    }
}

/// Named data stores ("profiles"): each a cookie jar and site data of its own, kept between runs,
/// made with `WKWebsiteDataStore(forIdentifier:)`. The names and their identifiers are in
/// `profiles.json` beside the database.
public enum Profiles {
    static var file: URL { Paths.home.appendingPathComponent("profiles.json") }

    public static func all() -> [String: String] {
        guard let d = try? Data(contentsOf: file), let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return o
    }

    /// The identifier for a profile, made the first time it is asked for.
    public static func identifier(_ name: String, create: Bool) throws -> UUID? {
        guard Extensions.valid(name) else { throw CoreError("a profile name is letters, digits, dots, dashes and underscores") }
        var all = all()
        if let s = all[name], let u = UUID(uuidString: s) { return u }
        guard create else { return nil }
        let u = UUID()
        all[name] = u.uuidString
        Paths.ensure()
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
        return u
    }

    public static func forget(_ name: String) throws {
        var all = all()
        all.removeValue(forKey: name)
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }

    /// A scratch instance (TOQUE_HOME set) keeps its cookies apart from the user's: a store named
    /// after its folder.
    public static var scratchIdentifier: UUID? {
        guard let h = ProcessInfo.processInfo.environment["\(Brand.env)_HOME"], !h.isEmpty else { return nil }
        var bytes = Array(SHA256.hash(data: Data(("scratch:" + h).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
