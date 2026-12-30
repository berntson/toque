import Foundation

// The data commands: everything that works with the app closed. Each returns JSON (for --json and
// the browser's own pages) and text (for people). The app calls these too, so a page, a menu and
// `toque` all take the same path.

public enum CoreCommands {
    /// Topics a write touched, so `toque` can tell a running app what to reload.
    public static func topics(_ name: String) -> [String] {
        switch name {
        case "settings", "hat", "keywords add", "keywords remove", "keepalive add", "keepalive remove": ["settings"]
        case "site": ["sites"]
        case "carry import": ["bookmarks", "sites", "settings", "blocking"]
        case "styles set", "styles remove": ["styles"]
        case "rules add", "rules remove", "paywalls add", "lists add", "lists remove", "lists update", "lists convert": ["blocking"]
        case "ext add", "ext remove", "ext on", "ext off": ["extensions"]
        case let n where n.hasPrefix("bookmarks"): ["bookmarks"]
        case let n where n.hasPrefix("notes"): ["sites"]
        case let n where n.hasPrefix("history"): ["history"]
        default: []
        }
    }

    /// Whether this call changes anything: `settings` and `site` also only read.
    public static func isWrite(_ name: String, _ a: Args) -> Bool {
        switch name {
        case "settings": ["set", "unset", "write"].contains(a.positional.first ?? "")
        case "site": a.positional.count >= 3
        case "bookmarks summarize": a.flags.contains("apply")
        case "changes": false
        case "carry import": a.flags.contains("apply")
        case "doctor": !a.flags.contains("check")
        default: true
        }
    }

    /// One bookmark as `toque bookmarks` prints it: id, [folder], title, #tags, address, and the note's start.
    static func bookmarkLine(_ r: [String: Any]) -> String {
        let id = String(describing: r["id"] ?? "").padding(toLength: 5, withPad: " ", startingAt: 0)
        let folder = (r["folder"] as? String).map { $0.isEmpty ? "" : "[\($0)] " } ?? ""
        let title = (r["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (r["url"] as? String ?? "")
        let tags = (r["tags"] as? [String] ?? []).map { " #" + $0 }.joined()
        let note = (r["note"] as? String).flatMap { $0.isEmpty ? nil : "\n      " + String($0.split(separator: "\n").first ?? "").prefix(100) } ?? ""
        let claudes = r["owner"] as? String == "claude" ? "  (Claude's)" : ""
        return "\(id) \(folder)\(title)\(tags)  \(r["url"] ?? "")\(claudes)\(note)"
    }

    /// Whose bookmarks a listing asks for: the user's, or with --agent Claude's, --all both.
    static func owners(_ a: Args) -> Store.Owners { a.flags.contains("all") ? .all : a.flags.contains("agent") ? .claude : .user }

    /// A page for Claude's notes: an address, or a site (its front page).
    /// The site a note is about: a host, or the host of an address.
    static func noteSite(_ raw: String) throws -> String {
        if raw.contains("://"), let h = URL(string: raw)?.host() { return Store.siteHost(h) }
        guard !raw.contains(" "), let h = URL(string: "https://" + raw)?.host() else {
            throw CoreError("\(raw) is not a site or an address")
        }
        return Store.siteHost(h)
    }

    public static func run(_ name: String, _ a: Args, store: @autoclosure () throws -> Store) throws -> Reply {
        switch name {
        case "help":
            if let n = a[0], let c = Catalogue.commands.first(where: { $0.name == a.positional.joined(separator: " ") || $0.name == n }) {
                return Reply(c.dictionary, "\(Brand.cli) \(c.usage)\n  \(c.summary)\(c.live ? "\n  (live: needs the app, which starts in the background)" : "")")
            }
            return Reply(Catalogue.commands.map(\.dictionary), Catalogue.helpText)

        case "adapters":
            let list = Adapters.all()
            return Reply(list.map(\.dictionary), list.isEmpty ? "No adapters; `\(Brand.cli) adapter add FOLDER` installs one."
                         : list.map { Adapters.line($0) + "\n               \($0.folder)"
                             + (Adapters.dataBytes($0.name).map { "\n               data: \(Adapters.size($0))" } ?? "") }.joined(separator: "\n"))

        case "adapter add":
            guard let f = a[0] else { throw CoreError("adapter add FOLDER") }
            let ad = try Adapters.add(f)
            return Reply(ad.dictionary, "Installed \(ad.name): `\(Brand.cli) \(ad.name) …` runs \(ad.run).")

        case "adapter remove":
            guard let n = a[0] else { throw CoreError("adapter remove NAME") }
            try Adapters.remove(n)
            let dir = Adapters.dataDir(n)
            if a.flags.contains("data") {
                let had = try Adapters.clearData(n)
                return Reply(["removed": n, "data_removed": had], "Removed \(n)\(had ? " and its data" : "").")
            }
            let kept = FileManager.default.fileExists(atPath: dir.path)
            return Reply(["removed": n, "data_kept": kept ? dir.path as Any : NSNull() as Any],
                         "Removed \(n)." + (kept ? " Its data is kept in \(dir.path) (`adapter remove \(n) --data` deletes it)." : ""))

        case "adapter data":
            guard let n = a[0] else { throw CoreError("adapter data NAME [--clear]") }
            let dir = Adapters.dataDir(n)
            if a.flags.contains("clear") {
                let had = try Adapters.clearData(n)
                return Reply(["name": n, "cleared": had], had ? "Cleared \(n)'s data." : "\(n) has no data.")
            }
            let bytes = Adapters.dataBytes(n)
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            return Reply(["name": n, "data": dir.path, "data_bytes": bytes.map { $0 as Any } ?? NSNull(), "files": files],
                         bytes == nil ? "\(n) has no data yet (it would be \(dir.path))."
                         : "\(dir.path) (\(Adapters.size(bytes!)))" + files.map { "\n  \($0)" }.joined())

        case "commands":
            return Reply(Catalogue.commands.map(\.dictionary),
                         Catalogue.commands.map { "\($0.name.padding(toLength: 18, withPad: " ", startingAt: 0)) \($0.live ? "live" : "data")\($0.writes ? " write" : "      ")  \($0.summary)" }.joined(separator: "\n"))

        // MARK: History
        case "history":
            let days = try a.options["since"].map { s in
                guard let d = Double(s) else { throw CoreError("--since is a number of days, not \(s)") }
                return d
            }
            if a.flags.contains("text") || a.options["text"] != nil {   // `history --text WORDS` too
                let words = ([a.options["text"]].compactMap { $0 } + a.positional).joined(separator: " ")
                guard !words.isEmpty else { throw CoreError("history --text needs words to look for") }
                guard FileManager.default.fileExists(atPath: PageTexts.file.path) else {
                    return Reply([[String: Any]](), "No page's text is kept: it is while the history.text setting is on.")
                }
                let found = try PageTexts().search(words, limit: a.int("limit", 30), sinceDays: days)
                return Reply(found, found.isEmpty ? "No page you read says that." : found.map { r in
                    "\(ago(r["at"] as? Double ?? 0).padding(toLength: 11, withPad: " ", startingAt: 0)) \(title(r))\n             \(r["url"] ?? "")\n             \(r["passage"] ?? "")"
                }.joined(separator: "\n"))
            }
            let rows = try store().history(query: a.positional.joined(separator: " "), limit: a.int("limit", 30),
                                           sinceDays: days, includeClaude: !a.flags.contains("mine"))
            return Reply(rows, rows.isEmpty ? "No history." : rows.map { r in
                "\(ago(r["at"] as? Double ?? 0).padding(toLength: 11, withPad: " ", startingAt: 0)) \(r["actor"] as? String == "claude" ? "C " : "  ")\(title(r))\n             \(r["url"] ?? "")"
            }.joined(separator: "\n"))

        case "actions":
            try a.refuseUnknown("actions", flags: [], options: ["since", "limit"])
            let rows = ActionLog.rows(words: a.positional, since: a.options["since"].flatMap(Double.init).map { $0 * 3600 }, limit: a.int("limit", 50))
            let f = DateFormatter(); f.dateFormat = "d MMM HH:mm:ss"
            return Reply(rows.map { $0.merging(["says": ActionLog.says($0)]) { x, _ in x } }, rows.isEmpty ? "Nothing yet." : rows.map { r in
                "\(f.string(from: Date(timeIntervalSince1970: r["at"] as? Double ?? 0)))  \(ActionLog.says(r))\((r["page"] as? String).map { "  → " + $0 } ?? "")\((r["error"] as? String).map { "  ✗ " + $0 } ?? "")"
            }.joined(separator: "\n"))

        case "history forget":
            // A time or option that does not parse is refused, never dropped: without it far more would go.
            try a.refuseUnknown("history forget", flags: ["all", "apply"], options: ["host", "since", "older-than"])
            let apply = a.flags.contains("apply")
            let hours = try a.options["since"].map { s in
                guard let h = Double(s), h.isFinite, h > 0 else { throw CoreError("--since is a number of hours, not \(s); nothing forgotten") }
                return h
            }
            let days = try a.options["older-than"].map { s in
                guard let d = Double(s), d.isFinite, d > 0 else { throw CoreError("--older-than is a number of days, not \(s); nothing forgotten") }
                return d
            }
            let n = try store().forgetHistory(url: a[0], host: a.options["host"], sinceHours: hours, olderThanDays: days,
                                              all: a.flags.contains("all"), apply: apply)
            return Reply(["matched": n, "deleted": apply ? n : 0], apply ? "Deleted \(n) visits (bookmarks, site settings and notes stay)." : "Would delete \(n) visits; add --apply. Bookmarks, site settings and notes stay.")

        case "history import":
            guard a[0] == "chrome" else { throw CoreError("only `history import chrome` so far") }
            let apply = a.flags.contains("apply")
            let n = try store().importChromeHistory(apply: apply)
            return Reply(["pages": n, "imported": apply], apply ? "Imported \(n) pages from Chrome's history." : "Would import \(n) pages from Chrome; add --apply.")

        case "suggest":
            // Safari's order: the top hit (Return opens it), then the search or go row, then the rest.
            let rows = try store().suggest(a.positional.joined(separator: " "), limit: a.int("limit", 8))
            let typed = a.positional.joined(separator: " ")
            var json: [[String: Any]] = []
            // A keyword search ("w kant") comes first, as what Return does.
            let keyword = Settings.keywordSearch(typed) ?? Settings.siteSearch(typed)
            let top = keyword == nil ? Store.topHit(typed, in: rows) : nil
            if var t = top {
                t["top"] = true
                // A top hit whose site has a search box of its own: Tab starts it (hopper#482).
                if let h = (t["url"] as? String).flatMap(URL.init(string:))?.host(), let k = SiteSearches.find(h) { t["tabSearch"] = k.name; t["site"] = k.key }
                json.append(t)
            }
            if let (k, words) = keyword, let u = k.address(for: words) {
                json.append(["url": u.absoluteString, "title": words, "kind": "search", "engine": k.name, "keyword": k.key])
            } else if let s = Settings.resolve(typed) {
                // A search when the text fell through to the engine; "google.com" is a site to go to.
                json.append(["url": s.absoluteString, "title": typed, "kind": s == Settings.searchURL(typed.trimmingCharacters(in: .whitespacesAndNewlines)) ? "search" : "go"])
            }
            json += rows.filter { $0["url"] as? String != top?["url"] as? String }
            return Reply(json, json.map { "\(($0["kind"] as? String ?? "").padding(toLength: 9, withPad: " ", startingAt: 0)) \(title($0))  \($0["url"] ?? "")" }.joined(separator: "\n"))

        // MARK: Keyword searches (search.keywords; hopper#469)
        case "keywords":
            let ks = Settings.keywords
            let found = SiteSearches.all().compactMap { site, e -> [String: String]? in
                guard let n = e["name"] as? String, let u = e["url"] as? String else { return nil }
                return ["site": site, "name": n, "url": u]
            }.sorted { $0["site"]! < $1["site"]! }
            var text = ks.isEmpty ? "No keyword searches; `\(Brand.cli) keywords add KEY URL --name NAME` adds one (URL with %s for the words)."
                                  : ks.map { "\($0.key.padding(toLength: 6, withPad: " ", startingAt: 0)) \($0.name)  \($0.url)" }.joined(separator: "\n")
            if !found.isEmpty {
                text += "\n\nFound on sites (type the site and Tab, or `site.com words`; `keywords add KEY --from SITE`):\n"
                    + found.map { "  \($0["site"]!)  \($0["name"]!)  \($0["url"]!)" }.joined(separator: "\n")
            }
            return Reply(["keywords": ks.map { ["key": $0.key, "name": $0.name, "url": $0.url] }, "sites": found], text)
        case "keywords add":
            let fromSite = a.options["from"].flatMap { SiteSearches.find(URL(string: $0)?.host() ?? $0) }
            if let f = a.options["from"], fromSite == nil { throw CoreError("no search box found on \(f) yet; `\(Brand.cli) keywords` lists the sites with one") }
            guard let key = a[0], let url = a[1] ?? fromSite?.url else { throw CoreError("keywords add KEY URL [--name NAME] (URL with %s where the words go), or keywords add KEY --from SITE") }
            guard !key.contains(" "), !key.contains(".") else { throw CoreError("a keyword is one word without dots (a dot would read as a site)") }
            guard let k = Settings.Keyword("\(key) \(a.options["name"] ?? fromSite?.name ?? "") \(url)") else { throw CoreError("the address must be a web address with %s where the words go") }
            var lines = (Settings.get("search.keywords") as? [String] ?? []).filter { Settings.Keyword($0)?.key != k.key }
            lines.append(k.line)
            _ = try Settings.set("search.keywords", JSON.string(lines, pretty: false))
            return Reply(["key": k.key, "name": k.name, "url": k.url], "Typing “\(k.key) words” in the address bar searches \(k.name).")
        case "keywords remove":
            guard let key = a[0]?.lowercased() else { throw CoreError("keywords remove KEY") }
            let lines = Settings.get("search.keywords") as? [String] ?? []
            let kept = lines.filter { Settings.Keyword($0)?.key != key }
            guard kept.count < lines.count else { throw CoreError("no keyword \(key); `\(Brand.cli) keywords` lists them") }
            _ = try Settings.set("search.keywords", JSON.string(kept, pretty: false))
            return .text("Removed the keyword \(key).")

        case "keepalive add":
            let usage = "keepalive add URL [--signed-out PATTERN] [--every 6h] [--hours 8-22] [--page] [--also \"URL URL\"]"
            guard let raw = a[0] else { throw CoreError(usage) }
            var line = [raw]
            if let p = a.options["signed-out"] { line.append(p) }
            if let v = a.options["every"] { line.append("every=" + v) }
            if let v = a.options["hours"] { line.append("hours=" + v) }
            if a.flags.contains("page") { line.append("mode=page") }
            if let v = a.options["weight"] { line.append("weight=" + v) }
            for u in (a.options["also"] ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }) { line.append("also=" + u) }
            guard let e = Settings.KeepAliveEntry(line.joined(separator: " ")) else {
                throw CoreError("not a web address, --signed-out is not a valid regular expression, or an option is malformed: \(usage)")
            }
            var lines = Settings.list("session.keepAlive").filter { Settings.KeepAliveEntry($0)?.url != e.url }
            lines.append(e.line)
            _ = try Settings.set("session.keepAlive", JSON.string(lines, pretty: false))
            return Reply(["url": e.url.absoluteString, "signedOut": e.pattern as Any? ?? NSNull(), "line": e.line] as [String: Any],
                         "Keeping \(e.url.host() ?? e.url.absoluteString) alive: \(e.line)\n`\(Brand.cli) keepalive --now` asks it now.")
        case "keepalive remove":
            guard let what = a[0] else { throw CoreError("keepalive remove URL|HOST") }
            let lines = Settings.list("session.keepAlive")
            let kept = lines.filter { l in
                guard let u = Settings.KeepAliveEntry(l)?.url else { return true }
                return u.absoluteString != what && u.host() != what
            }
            guard kept.count < lines.count else { throw CoreError("\(what) is not kept alive; `\(Brand.cli) settings get session.keepAlive` lists them") }
            _ = try Settings.set("session.keepAlive", JSON.string(kept, pretty: false))
            return .text("No longer keeping \(what) alive.")

        // MARK: Bookmarks
        case "bookmarks":
            let rows = try store().bookmarks(query: a.positional.joined(separator: " "), folder: a.options["folder"], tags: Store.tagList(a.options["tag"]), owners: owners(a))
            return Reply(rows, rows.isEmpty ? "No bookmarks." : rows.map(bookmarkLine).joined(separator: "\n"))

        case "bookmarks show":
            guard let id = a[0].flatMap(Int.init), let r = try store().bookmark(id: id) else { throw CoreError("bookmarks show ID") }
            var lines = [bookmarkLine(r)]
            if let n = r["note"] as? String, !n.isEmpty { lines.append("note (\(r["note_by"] ?? "")): \(n)") }
            if let m = r["summary"] as? String, !m.isEmpty { lines.append("summary (\(r["summary_by"] ?? "")): \(m)") }
            if let site = r["site"] as? String, let n = try store().siteNotes(site: site).first(where: { $0["host"] as? String == site }) {
                lines.append("Claude's notes on \(site): `\(Brand.cli) notes \(site)`" + ((n["adapter"] as? String).flatMap { $0.isEmpty ? nil : " (adapter \($0))" } ?? ""))
            }
            return Reply(r, lines.joined(separator: "\n"))

        case "bookmarks add":
            guard let raw = a[0], let url = Settings.resolve(raw) else { throw CoreError("bookmarks add URL") }
            // The site's name is a title only for a new one: adding a tag to a bookmark keeps the title it has.
            let known = try store().bookmarkID(url: url.absoluteString) != nil
            let id = try store().addBookmark(url: url.absoluteString, title: a.options["title"] ?? (known ? "" : url.host() ?? raw),
                                             folder: a.options["folder"] ?? "", tags: Store.tagList(a.options["tags"] ?? a.options["tag"]),
                                             note: a.options["note"] ?? "", actor: a.actor)
            let row = try store().bookmark(id: id) ?? [:]
            return Reply(row, "Added bookmark \(bookmarkLine(row))")

        case "bookmarks edit":
            guard let id = a[0].flatMap(Int.init) else { throw CoreError("bookmarks edit ID") }
            // Tags for a missing id would pass to the next bookmark added, which reuses it (docket#2055).
            guard try store().bookmark(id: id) != nil else { throw CoreError("no bookmark \(id)") }
            let tags = Store.tagList(a.options["tags"] ?? a.options["tag"])
            let changed = try store().editBookmark(id: id, title: a.options["title"], folder: a.options["folder"], url: a.options["to"],
                                                   note: a.options["note"], summary: a.options["summary"], actor: a.actor)
            if !tags.isEmpty { try store().tagBookmark(id: id, add: tags, remove: [], actor: a.actor) }
            guard changed || !tags.isEmpty, let row = try store().bookmark(id: id) else { throw CoreError("no bookmark \(id), or nothing to change") }
            return Reply(row, "Bookmark \(bookmarkLine(row))")

        case "bookmarks tag":
            guard let id = a[0].flatMap(Int.init), a.positional.count > 1 else { throw CoreError("bookmarks tag ID TAG... [--remove]") }
            let tags = Array(a.positional.dropFirst())
            let remove = a.flags.contains("remove")
            guard try store().bookmark(id: id) != nil else { throw CoreError("no bookmark \(id)") }
            try store().tagBookmark(id: id, add: remove ? [] : tags, remove: remove ? tags : [], actor: a.actor)
            guard let row = try store().bookmark(id: id) else { throw CoreError("no bookmark \(id)") }
            return Reply(row, "Bookmark \(bookmarkLine(row))")

        case "bookmarks tags":
            let rows = try store().bookmarkTags()
            return Reply(rows, rows.isEmpty ? "No tags yet." : rows.map { "#\($0["tag"] ?? "")  \($0["count"] ?? 0)" }.joined(separator: "\n"))

        case "bookmarks find":
            let q = a.positional.joined(separator: " ")
            guard !q.isEmpty else { throw CoreError("bookmarks find WORDS") }
            let rows = try store().findBookmarks(q, limit: a.int("limit", 10), fast: a.flags.contains("fast"))
            return Reply(rows, rows.isEmpty ? "No bookmarks." : rows.map { r in
                (r["fits"] as? Bool == true ? "fits  " : String(format: "%.2f  ", r["score"] as? Double ?? 0)) + bookmarkLine(r)
            }.joined(separator: "\n"))

        case "bookmarks summarize":
            let apply = a.flags.contains("apply"), replace = a.flags.contains("replace")
            let targets: [[String: Any]]
            if a.flags.contains("missing") {
                targets = try store().bookmarks().filter { ($0["summary"] as? String ?? "").isEmpty }
            } else {
                guard let id = a[0].flatMap(Int.init) else { throw CoreError("bookmarks summarize ID | --missing [--apply]") }
                guard let row = try store().bookmark(id: id) else { throw CoreError("no bookmark \(id)") }
                targets = [row]
            }
            // Text read elsewhere (a tab, for a page that turns scripts away): a file, or - for stdin.
            let given: String? = try a.options["file"].map { f in
                guard targets.count == 1 else { throw CoreError("--file goes with one bookmark ID") }
                return f == "-" ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                                : try String(contentsOfFile: (f as NSString).expandingTildeInPath, encoding: .utf8)
            }
            var out: [[String: Any]] = [], lines: [String] = []
            for r in targets {
                guard let id = r["id"] as? Int else { continue }
                let by = r["summary_by"] as? String ?? ""
                if !(r["summary"] as? String ?? "").isEmpty && by != "toque" && !replace {
                    out.append(["id": id, "error": "has a summary by \(by); --replace to write over it"])
                    lines.append("\(bookmarkLine(r))\n      skipped: has a summary by \(by); --replace to write over it")
                    continue
                }
                do {
                    let summary = try Store.summarize(url: r["url"] as? String ?? "", title: r["title"] as? String ?? "", text: given)
                    if apply { _ = try store().editBookmark(id: id, summary: summary, actor: "toque") }
                    out.append(["id": id, "summary": summary, "written": apply])
                    lines.append("\(bookmarkLine(r))\n      \(summary)")
                } catch {
                    out.append(["id": id, "error": "\(error)"])
                    lines.append("\(bookmarkLine(r))\n      failed: \(error)")
                }
            }
            func summaries(_ n: Int) -> String { n == 1 ? "1 summary" : "\(n) summaries" }
            let tail = targets.isEmpty ? "No bookmarks without a summary."
                : apply ? "Wrote \(summaries(out.filter { $0["written"] as? Bool == true }.count))."
                : "Preview only; add --apply to write \(summaries(out.filter { $0["summary"] != nil }.count))."
            return Reply(out, (lines + [tail]).joined(separator: "\n"))

        case "bookmarks remove":
            guard let id = a[0].flatMap(Int.init) else { throw CoreError("bookmarks remove ID") }
            guard try store().removeBookmark(id: id, actor: a.actor) else { throw CoreError("no bookmark \(id)") }
            return .text("Removed bookmark \(id).")

        // MARK: Claude's site notes (hopper#483): an AGENTS.md for websites, kept on the site (hopper#904)
        case "notes":
            let rows = try store().siteNotes(site: try a[0].map(noteSite))
            func adapterTag(_ r: [String: Any]) -> String { (r["adapter"] as? String).flatMap { $0.isEmpty ? nil : "  [adapter \($0)]" } ?? "" }
            if a[0] == nil {
                return Reply(rows, rows.isEmpty ? "No site notes yet; `\(Brand.cli) notes add SITE TEXT` writes one."
                             : rows.map { r in
                                 let first = (r["note"] as? String ?? "").split(separator: "\n").first.map { "\n   " + $0.prefix(90) } ?? ""
                                 return "\(r["host"] ?? "")\(adapterTag(r))\(first)"
                             }.joined(separator: "\n"))
            }
            return Reply(rows, rows.isEmpty ? "No notes for \(a[0]!)." : rows.map { r in
                var head = "## \(r["host"] ?? "")"
                if let ad = r["adapter"] as? String, !ad.isEmpty { head += "\nadapter: \(ad) (`\(Brand.cli) \(ad) …`)" }
                return head + "\n\n" + (r["note"] as? String ?? "")
            }.joined(separator: "\n\n"))
        case "notes add", "notes set":
            guard let raw = a[0] else { throw CoreError("\(name) SITE|URL TEXT [--file PATH] [--adapter NAME]") }
            let host = try noteSite(raw)
            let text = try a.options["file"].map { f in f == "-" ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : try String(contentsOfFile: (f as NSString).expandingTildeInPath, encoding: .utf8) }
                ?? (a.positional.count > 1 ? a.positional.dropFirst().joined(separator: " ") : nil)
            guard text != nil || a.options["adapter"] != nil else { throw CoreError("give the note (TEXT or --file PATH) or --adapter NAME") }
            try store().writeSiteNote(host: host, text: text?.trimmingCharacters(in: .whitespacesAndNewlines), append: name == "notes add",
                                      adapter: a.options["adapter"], actor: a.actor)
            let row = try store().siteNotes(site: host).first { $0["host"] as? String == host } ?? [:]
            return Reply(row, "\(name == "notes add" ? "Added to" : "Wrote") Claude's notes on \(host).")
        case "notes remove":
            guard let raw = a[0] else { throw CoreError("notes remove SITE|URL") }
            let host = try noteSite(raw)
            guard try store().clearSiteNote(host: host, actor: a.actor) else { throw CoreError("no notes on \(host)") }
            return .text("Took Claude's notes off \(host).")

        case "changes":
            let id: Int?, kind: String?
            if let b = a.options["bookmark"] { kind = "bookmark"; id = Int(b) }
            else if let raw = a[0] { kind = "site"; id = try store().db.value("SELECT id FROM sites WHERE host=?", [Store.siteHost(try noteSite(raw))]) as? Int ?? -1 }
            else { kind = nil; id = nil }
            let rows = try store().changes(kind: kind, id: id, limit: a.int("limit", 50))
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
            return Reply(rows, rows.isEmpty ? "No changes recorded." : rows.map { r in
                let when = f.string(from: Date(timeIntervalSince1970: r["at"] as? Double ?? 0))
                func short(_ v: Any?) -> String { (v as? String).map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.map { $0.count > 60 ? String($0.prefix(57)) + "…" : $0 }.map { "\"\($0)\"" } ?? "–" }
                let row = (r["row_id"] as? Int).map { " \($0)" } ?? ""
                return "\(when)  \(r["actor"] ?? "")  \(r["kind"] ?? "")\(row)  \(r["field"] ?? ""): \(short(r["before"])) → \(short(r["after"]))"
            }.joined(separator: "\n"))

        case "backup":
            let path = try store().backup()
            return Reply(["path": path], "Backed up to \(path).")

        case "doctor":
            let checkOnly = a.flags.contains("check")
            let quick = try store().db.rows("PRAGMA quick_check").compactMap { $0.values.first as? String }
            let v = try store().checkVectors(checkOnly: checkOnly)
            let dbOK = quick == ["ok"], ok = dbOK && v["ok"] as? Bool == true
            let stale = (v["stale"] as? [Int] ?? []).count, orphans = (v["orphans"] as? [Int] ?? []).count
            var lines = [dbOK ? "database: ok" : "database: " + quick.prefix(5).joined(separator: "; ")]
            lines.append("search vectors: \(v["current"] ?? 0) current, \(stale) stale, \(orphans) orphaned, \(v["missing"] ?? 0) not made yet (made at the next search)")
            if !checkOnly, stale + orphans > 0 { lines.append("fixed: \(v["rebuilt"] ?? 0) rebuilt, \(v["removed"] ?? 0) removed") }
            return Reply(["ok": ok, "database": dbOK ? "ok" : quick, "vectors": v], lines.joined(separator: "\n"))

        case "carry export":
            guard let path = a[0] else { throw CoreError("carry export FILE") }
            let d = try Carry.export(try store())
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.createFile(atPath: url.path, contents: Data(JSON.string(d).utf8), attributes: [.posixPermissions: 0o600]) else { throw CoreError("could not write \(url.path)") }
            let n = ["bookmarks": (d["bookmarks"] as? [Any])?.count ?? 0, "sites": (d["sites"] as? [Any])?.count ?? 0,
                     "settings": (d["settings"] as? [String: Any])?.count ?? 0, "rules": (d["rules"] as? [Any])?.count ?? 0]
            return Reply(["path": url.path].merging(n) { a, _ in a } as [String: Any], "Wrote \(Carry.words(n)) to \(url.path).")

        case "carry import":
            guard let path = a[0], let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else { throw CoreError("carry import FILE (from `\(Brand.cli) carry export`)") }
            let apply = a.flags.contains("apply")
            let n = try Carry.bringIn(data, to: try store(), apply: apply, actor: a.actor)
            return Reply(["new": n, "imported": apply], apply ? "Brought in \(Carry.words(n))." : "Would bring in \(Carry.words(n)); add --apply.")

        case "bookmarks import":
            guard a[0] == "chrome" else { throw CoreError("only `bookmarks import chrome` so far") }
            let apply = a.flags.contains("apply")
            let n = try store().importChromeBookmarks(apply: apply, actor: a.actor)
            return Reply(["new": n, "imported": apply], apply ? "Imported \(n) bookmarks from Chrome." : "Would import \(n) new bookmarks from Chrome; add --apply.")

        // MARK: Sites
        case "site":
            guard let raw = a[0]?.lowercased() else { throw CoreError("site HOST [KEY [VALUE|unset]]") }
            let host = raw == "keys" ? raw : Store.siteHost(raw.contains("://") ? hostOf(raw) : raw)
            guard !host.isEmpty else { throw CoreError("\(raw) has no host") }
            if host == "keys" {
                let keys = SiteSettings.keys
                return Reply(keys.map { ["key": $0.0, "values": $0.1, "about": $0.2] },
                             keys.map { "\($0.0.padding(toLength: 16, withPad: " ", startingAt: 0)) \($0.1.isEmpty ? "number" : $0.1 == ["*"] ? "text" : $0.1.joined(separator: "|"))  \($0.2)" }.joined(separator: "\n"))
            }
            if let key = a[1] {
                guard let raw = a[2] else { throw CoreError("site \(host) \(key) VALUE (or unset)") }
                let value: Any? = raw == "unset" ? nil : try SiteSettings.validate(key, raw)
                let s = try store().setSite(host, key: key, value: value, actor: a.actor)
                var said = "\(host): \(describe(s))"
                #if os(macOS)
                // The running app converts the lists by itself, beside what it is doing; the command does it here, so that it is done when it returns.
                if key == "paywalls", Bundle.main.bundleIdentifier != Brand.bundleID, Blocklists.haveLists, Blocklists.converted != Blocklists.using {
                    _ = try Blocklists.build(); said += "\nReload its pages to see it."
                }
                #endif
                return Reply(["host": host, "settings": s], said)
            }
            let s = try store().site(host)
            return Reply(["host": host, "settings": s], "\(host): \(describe(s))")

        case "sites":
            let rows = try store().sites()
            return Reply(rows, rows.isEmpty ? "No sites with their own settings." : rows.map { "\($0["host"] ?? ""): \(describe($0["settings"] as? [String: Any] ?? [:]))" }.joined(separator: "\n"))

        // MARK: Settings
        case "hats":
            let now = Settings.string("look.hat")
            return Reply(HatList.all.map { ["id": $0.id, "label": $0.label, "current": $0.id == now] },
                         HatList.all.map { "\($0.id == now ? "*" : " ") \($0.id.padding(toLength: 14, withPad: " ", startingAt: 0)) \($0.label)" }.joined(separator: "\n"))
        case "hat":
            guard let id = a[0] else { throw CoreError("hat NAME; `\(Brand.cli) hats` lists them") }
            _ = try Settings.set("look.hat", id)
            return .text("The icon wears the \(HatList.all.first { $0.id == id }?.label ?? id) hat.")
        case "hat draw":
            throw CoreError("`\(Brand.cli) hat draw` runs only from the command line")
        case "settings":
            switch a[0] ?? "" {
            case "", "list":
                let all = Settings.all()
                return Reply(all, Settings.defs.map { "\($0.key) = \(JSON.string(all[$0.key] ?? NSNull(), pretty: false))" }.joined(separator: "\n"))
            case "get":
                guard let key = a[1], let v = Settings.get(key) else { throw CoreError("no setting \(a[1] ?? "")") }
                return Reply([key: v], JSON.string(v, pretty: false))
            case "set":
                guard let key = a[1], let raw = a[2] else { throw CoreError("settings set KEY VALUE") }
                let v = try Settings.set(key, raw)
                return Reply([key: v ?? NSNull()], "\(key) = \(JSON.string(v ?? NSNull(), pretty: false))")
            case "unset":
                guard let key = a[1] else { throw CoreError("settings unset KEY") }
                _ = try Settings.set(key, nil)
                return Reply([key: Settings.get(key) ?? NSNull()], "\(key) back to its default: \(JSON.string(Settings.get(key) ?? NSNull(), pretty: false))")
            case "docs":
                return Reply(Settings.defs.map(\.docs), Settings.defs.map {
                    "\($0.key)  (\($0.kindName); default \(JSON.string($0.fallback, pretty: false)))\($0.guiOnly ? " [window only]" : "")\n    \($0.summary)"
                }.joined(separator: "\n"))
            case "schema":
                return Reply(Settings.schema, JSON.string(Settings.schema))
            case "path":
                return Reply(["settings": Paths.settings.path, "home": Paths.home.path, "cache": Paths.cache.path], Paths.settings.path)
            case "file":
                let f = Settings.file()
                return Reply(f, f["text"] as? String ?? "")
            case "write":
                guard let text = a[1] else { throw CoreError("settings write TEXT [--base SHA]") }
                try Settings.writeFile(text, base: a.options["base"], fromGUI: false)
                return Reply(["written": true], "Wrote \(Paths.settings.path).")
            default:
                throw CoreError("settings [get KEY | set KEY VALUE | unset KEY | docs | schema | path | file | write TEXT --base SHA]")
            }

        // MARK: Logins (names only)
        case "logins":
            let auto = Set(Settings.list("logins.autoSignIn"))
            let rows = LoginStore.list(host: a[0]).map { r in r.merging(["auto": auto.contains(r["host"] as? String ?? "")]) { $1 } }
            return Reply(rows, rows.isEmpty ? "No saved logins." : rows.map {
                "\($0["host"] ?? "")  \($0["user"] ?? "")" + (($0["ref"] as? String).map { "  \($0)" } ?? "") + ($0["auto"] as? Bool == true ? "  (signs in automatically)" : "")
            }.joined(separator: "\n"))

        case "logins auto":
            // 26 October 2026: Claude may turn this on when the user asks in chat. The list stays
            // out of `settings set`; Touch ID at sign-in is unchanged.
            guard let host = a[0]?.lowercased(), let state = a[1]?.lowercased(), ["on", "off"].contains(state) else {
                throw CoreError("logins auto HOST on|off")
            }
            let users = LoginStore.accounts(host: host)
            let user = LoginStore.autoAccount(host: host)
            let routeOnly = SignInRoutes.all.contains { $0.signInHost == host && !$0.needsLogin }
            if state == "on" && user == nil && !routeOnly {
                throw CoreError(users.isEmpty ? "no saved login on \(host)" : "\(host) has \(users.count) saved logins; automatic sign-in needs exactly one")
            }
            var hosts = Settings.list("logins.autoSignIn").filter { $0 != host }
            if state == "on" { hosts.append(host) }
            _ = try Settings.set("logins.autoSignIn", hosts.isEmpty ? nil : JSON.string(hosts, pretty: false), fromGUI: true)
            return Reply(["host": host, "auto": state == "on"],
                         state == "on" ? (user.map { "\(host) now signs in automatically as \($0)." } ?? "\(host) now signs in automatically by its sign-in route.") : "\(host) no longer signs in automatically.")

        case "signin routes":
            let routes = SignInRoutes.all
            return Reply(routes.map(\.dictionary), routes.isEmpty ? "No sign-in routes." : routes.map { r in
                "\(r.name)  → \(r.signInHost)  " + (r.active ? "(on)" : "(off: \(r.signInHost) does not sign in automatically)") + "\n"
                    + r.steps.map { "  at \($0.at)  click “\($0.click)”" }.joined(separator: "\n")
            }.joined(separator: "\n"))

        case "signin route add":
            guard let file = a[0] else { throw CoreError("signin route add FILE.json") }
            let r = try SignInRoutes.add(file)
            return Reply(r.dictionary, "Added the sign-in route \(r.name)" + (r.active ? "." : "; it acts once \(r.signInHost) signs in automatically (`\(Brand.cli) logins auto`)."))
        case "signin route remove":
            guard let name = a[0] else { throw CoreError("signin route remove NAME") }
            try SignInRoutes.remove(name)
            return Reply(["removed": name], "Removed the sign-in route \(name).")

        // MARK: Styles
        case "ext", "ext add", "ext remove", "ext on", "ext off":
            return try Extensions.run(name, a)
        case "styles":
            return try Styles.show(host: a[0])
        case "styles set":
            guard let host = a[0], let kind = a[1], ["css", "js"].contains(kind) else { throw CoreError("styles set HOST css|js (TEXT | --file PATH)") }
            let body: String
            if let f = a.options["file"] { body = try String(contentsOfFile: (f as NSString).expandingTildeInPath, encoding: .utf8) }
            else if let t = a[2] { body = a.positional.dropFirst(2).joined(separator: " ") ; _ = t }
            else { throw CoreError("give the \(kind) as text or --file PATH") }
            let file = try Styles.write(host: host, kind: kind, body: body, note: a.options["note"], actor: a.actor)
            return Reply(["host": host, "kind": kind, "file": file.path], "Wrote \(file.path)")
        case "styles remove":
            guard let host = a[0] else { throw CoreError("styles remove HOST [css|js]") }
            let removed = Styles.remove(host: host, kind: a[1])
            return Reply(["removed": removed], removed.isEmpty ? "Nothing to remove for \(host)." : "Removed \(removed.joined(separator: ", ")).")

        // MARK: Blocking data
        case "rules":
            let rows = Blocklists.numberedRules()
            return Reply(rows.map { ["n": $0.0, "rule": $0.1, "note": $0.2] },
                         rows.isEmpty ? "No rules of your own yet (\(Blocklists.rulesFile.path))." : rows.map { "\($0.0). \($0.1)\($0.2.isEmpty ? "" : "   ! \($0.2)")" }.joined(separator: "\n"))
        case "rules add":
            guard let rule = a[0] else { throw CoreError("rules add RULE [--note WHY]") }
            try Blocklists.addRule(a.positional.joined(separator: " "), note: a.options["note"], actor: a.actor)
            _ = rule
            let meta = try Blocklists.build()
            return Reply(meta, "Added. Rebuilt the lists; open tabs pick it up on their next page load.")
        case "paywalls add":
            guard let site = a[0] else { throw CoreError("paywalls add SITE [--hide SELECTOR]") }
            let have = Set(Blocklists.numberedRules().map(\.1)), rules = try Blocklists.paywallRules(site, hide: a.options["hide"]).filter { !have.contains($0) }
            guard !rules.isEmpty else { return .text("Already added.") }
            for r in rules { try Blocklists.addRule(r, note: a.options["note"] ?? "paywall", actor: a.actor) }
            _ = try Blocklists.build()
            return Reply(["rules": rules], "Added, from the next page load:\n" + rules.map { "  " + $0 }.joined(separator: "\n") + "\nTo take one out: `\(Brand.cli) rules`, then `rules remove N`.")
        case "rules remove":
            guard let n = a[0].flatMap(Int.init) else { throw CoreError("rules remove N") }
            let removed = try Blocklists.removeRule(n)
            _ = try Blocklists.build()
            return .text("Removed: \(removed)")
        case "lists":
            let m = Blocklists.meta()
            let built = (m["lists"] as? [[String: Any]]) ?? []
            // What the lists use that Toque does not know, most used first: a new scriptlet's name shows up here.
            let missing = ((m["unsupported"] as? [String: Int]) ?? [:]).sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            let when = (m["built"] as? Int).map { ago(Double($0)) } ?? "never"
            return Reply(m, "Built \(when).\n" + built.map {
                "\(($0["name"] as? String ?? "").padding(toLength: 52, withPad: " ", startingAt: 0)) \($0["requestRules"] ?? 0) for requests, \($0["pageRules"] ?? 0) for pages, \($0["skipped"] ?? 0) skipped"
            }.joined(separator: "\n") + (missing.isEmpty ? "" : "\nNot supported: " + missing.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")))
        case "clean":
            guard let raw = a[0], let url = URL(string: raw), url.scheme != nil else { throw CoreError("clean URL [--from PAGE]") }
            let cleaner = URLCleaner(texts: Blocklists.cleanerTexts())
            let from = a.options["from"].flatMap(URL.init(string:))
            guard let r = cleaner.clean(url, from: from) else {
                return Reply(["url": raw, "changed": false, "rules": cleaner.counts], "unchanged (\(cleaner.counts["removeparam"] ?? 0) parameter rules, \(cleaner.counts["urlskip"] ?? 0) redirect rules)")
            }
            var lines = [r.url.absoluteString]
            if !r.skipped.isEmpty { lines.append("skipped \(r.skipped.count) redirect\(r.skipped.count == 1 ? "" : "s")") }
            if !r.removed.isEmpty { lines.append("removed " + r.removed.joined(separator: ", ")) }
            return Reply(["url": r.url.absoluteString, "changed": true, "removed": r.removed, "skipped": r.skipped], lines.joined(separator: "\n"))
        case "lists for":
            guard let raw = a[0], let url = URL(string: raw), url.host() != nil else { throw CoreError("lists for URL [--code]") }
            guard let rules = SiteRules(file: Blocklists.siteRules) else { throw CoreError("no converted lists; `\(Brand.cli) lists update`") }
            let p = rules.page(url, whole: (try store().siteValue(url.host() ?? "", "paywalls") as? String).map { $0 == "on" } ?? Settings.bool("blocking.paywalls"))
            if a.flags.contains("code") { return .text(Scriptlets.standard.page(p.scriptlets)) }
            let kinds = [("hide", p.hide), ("style", p.css), ("smart", p.smart), ("scriptlet", p.scriptlets), ("script", p.scripts)]
            return Reply(Dictionary(uniqueKeysWithValues: kinds.map { ($0.0, $0.1) }), kinds.flatMap { k in k.1.map { "\(k.0)\t\($0)" } }.joined(separator: "\n"))
        case "lists convert":
            let start = Date()
            if a.flags.contains("skipped") {
                var all: [(why: String, rule: String)] = []
                _ = try Blocklists.build(skipped: { all = $0 })
                return Reply(all.map { ["why": $0.why, "rule": $0.rule] }, all.map { "\($0.why)\t\($0.rule)" }.joined(separator: "\n"))
            }
            let m = try Blocklists.build()
            return Reply(m, String(format: "Converted %d lists in %.1f s.", ((m["lists"] as? [Any]) ?? []).count, Date().timeIntervalSince(start)))
        case "lists add":
            guard let file = a[0] else { throw CoreError("lists add FILE.txt [--check]") }
            if a.flags.contains("check") { let l = try SiteLists.check(file).list; return Reply(["name": l.name, "actions": l.actions, "sites": l.sites.sorted()], "\(l.name) is a list Toque can use, \(l.summary). Not added.") }
            let l = try SiteLists.add(file)
            _ = try Blocklists.build()
            return Reply(["name": l.name, "actions": l.actions, "sites": l.sites.sorted()], "Added \(l.name), \(l.summary). Pages pick it up on their next load.")
        case "lists remove":
            guard let name = a[0] else { throw CoreError("lists remove NAME") }
            try SiteLists.remove(name)
            _ = try Blocklists.build()
            return Reply(["removed": name], "Took off \(name).")
        case "lists update":
            let m = try Blocklists.update(force: a.flags.contains("force"), maxAge: a.flags.contains("force") ? 0 : 20) { FileHandle.standardError.write(Data(("  " + $0 + "\n").utf8)) }
            return Reply(m, "Updated \(((m["lists"] as? [Any]) ?? []).count) lists.")

        default:
            throw CoreError("unknown command \(name); `\(Brand.cli) help`")
        }
    }

    static func title(_ r: [String: Any]) -> String {
        let t = (r["title"] as? String) ?? ""
        return t.isEmpty ? "(untitled)" : t
    }

    static func describe(_ s: [String: Any]) -> String {
        s.isEmpty ? "defaults" : s.keys.sorted().map { "\($0) \(JSON.string(s[$0]!, pretty: false))" }.joined(separator: ", ")
    }
}

/// Per-site CSS and scripts: `sites/HOST.css` (applied as a style sheet) and `sites/HOST.js` (run in
/// the app's own script world, before the page's code, with the DOM shared). A rule for
/// `example.com` also applies to its subdomains.
public enum Styles {
    public static func file(_ host: String, _ kind: String) -> URL { Paths.sites.appendingPathComponent("\(host).\(kind)") }

    public static func all() -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(at: Paths.sites, includingPropertiesForKeys: nil)) ?? [] {
            let kind = f.pathExtension
            guard kind == "css" || kind == "js", let body = try? String(contentsOf: f, encoding: .utf8) else { continue }
            out[f.deletingPathExtension().lastPathComponent, default: [:]][kind] = body
        }
        return out
    }

    static func show(host: String?) throws -> Reply {
        let all = all()
        if let host {
            let s = all[host] ?? [:]
            return Reply(["host": host, "css": s["css"] ?? "", "js": s["js"] ?? ""],
                         s.isEmpty ? "No styles for \(host)." : s.keys.sorted().map { "--- \(host).\($0)\n\(s[$0]!)" }.joined(separator: "\n"))
        }
        return Reply(all.keys.sorted().map { ["host": $0, "kinds": all[$0]!.keys.sorted()] },
                     all.isEmpty ? "No per-site styles (\(Paths.sites.path))." : all.keys.sorted().map { "\($0): \(all[$0]!.keys.sorted().joined(separator: ", "))" }.joined(separator: "\n"))
    }

    static func write(host: String, kind: String, body: String, note: String?, actor: String) throws -> URL {
        Paths.ensure()
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let header = "/* \(host): \(stamp), \(actor)\(note.map { ": \($0)" } ?? "") */\n"
        let f = file(host, kind)
        try (header + body + (body.hasSuffix("\n") ? "" : "\n")).write(to: f, atomically: true, encoding: .utf8)
        return f
    }

    static func remove(host: String, kind: String?) -> [String] {
        (kind.map { [$0] } ?? ["css", "js"]).compactMap { k in
            let f = file(host, k)
            return (try? FileManager.default.removeItem(at: f)) != nil ? f.lastPathComponent : nil
        }
    }
}
