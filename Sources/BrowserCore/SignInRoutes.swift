import Foundation

// Sign-in routes (26 October 2026): how to get from a site's own pages to its sign-in page
// when signed out. Automatic sign-in (logins.autoSignIn) fills a login form once one is showing;
// many sites first need a click or two to get there (a library: My Account, then "Sign in with your
// university"). A route names those clicks, one per page, and how to tell the site is already
// signed in (a cookie). It only clicks; filling and Touch ID stay with automatic sign-in, and a route
// acts only while its sign-in host is one the user set to sign in automatically, with one saved login.
//
// Routes are bolt-ons, not code: one JSON file per site in `signin-routes/` beside the database, read
// when needed, so a new one works at once. `toque signin route add FILE` checks and installs one:
//
//   {"name": "Example Library", "signInHost": "login.example.edu",
//    "signedInCookie": {"host": "library.example.edu", "name": "session"},
//    "steps": [{"at": "https://library.example.edu/", "click": "My Account"}]}
//
// Each step's `at` is an HTTPS address matched without its query and fragment, exactly, or as a
// prefix when it ends in `*`; `query`, when given, must appear in the address's query (so a step on a
// shared sign-in page, Google's, acts only for this site's client).
// `click` is a link's or button's text or accessible name, matched whole, ignoring case and spaces
// at the ends; several may be given, separated by " | ", the first one on the page wins; an email
// address also matches an account chooser's row for it (Google's data-identifier).
// A route that ends at another site's account chooser rather than a password form (signing in with
// Google) has needsLogin false: it acts while its sign-in host is in logins.autoSignIn, with no saved
// login needed there.

public struct SignInRoute {
    public struct Step {
        public let at: String
        public let click: String
        public var query: String? = nil
    }

    public let name: String
    /// A cookie on this host with this name means signed in: the route does nothing.
    public let signedInCookie: (host: String, name: String)
    /// Where the login form is; the route acts only while this host is in logins.autoSignIn.
    public let signInHost: String
    public let steps: [Step]
    /// False for a route that ends by choosing an account elsewhere (Google), with no password form.
    public var needsLogin = true

    /// The step for this address, if the route has one.
    public func step(at url: URL) -> (index: Int, step: Step)? {
        guard url.scheme == "https", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = c.percentEncodedQuery ?? ""
        c.query = nil
        c.fragment = nil
        guard let here = c.string else { return nil }
        for (i, s) in steps.enumerated() {
            let hit = s.at.hasSuffix("*") ? here.hasPrefix(String(s.at.dropLast())) : here == s.at
            if hit, s.query.map({ query.contains($0) }) ?? true { return (i, s) }
        }
        return nil
    }

    /// Whether the user has the sign-in host signing in automatically, with the one saved login it needs.
    public var active: Bool {
        Settings.list("logins.autoSignIn").contains(signInHost) && (!needsLogin || LoginStore.autoAccount(host: signInHost) != nil)
    }

    public var dictionary: [String: Any] {
        ["name": name, "signInHost": signInHost, "active": active,
         "signedInCookie": ["host": signedInCookie.host, "name": signedInCookie.name],
         "needsLogin": needsLogin,
         "steps": steps.map { ["at": $0.at, "click": $0.click, "query": $0.query ?? ""] }]
    }
}

public enum SignInRoutes {
    static var folder: URL { Paths.home.appendingPathComponent("signin-routes") }

    /// The installed routes, by file name. A file that does not parse is left out.
    public static var all: [SignInRoute] { files().compactMap { try? parse(Data(contentsOf: $0)) } }

    static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// One route from its JSON, or why it is not one.
    static func parse(_ data: Data) throws -> SignInRoute {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CoreError("a sign-in route is a JSON object") }
        func text(_ d: [String: Any], _ key: String) throws -> String {
            guard let s = d[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw CoreError("a sign-in route needs \"\(key)\"") }
            return s
        }
        guard let cookie = j["signedInCookie"] as? [String: Any], let rows = j["steps"] as? [[String: Any]], !rows.isEmpty else {
            throw CoreError("a sign-in route needs \"signedInCookie\" (host, name) and \"steps\"")
        }
        let steps = try rows.map { r in
            let at = try text(r, "at")
            // The host must be whole: a prefix may only leave the path open.
            guard at.hasPrefix("https://"), let u = URL(string: at.replacingOccurrences(of: "*", with: "")), let host = u.host(), !host.isEmpty,
                  at.dropFirst(8).contains("/"), !at.dropLast().contains("*") else {
                throw CoreError("a step's \"at\" is an https address with its path, which may end in *: \(at)")
            }
            return SignInRoute.Step(at: at, click: try text(r, "click"), query: (r["query"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        return SignInRoute(name: try text(j, "name"), signedInCookie: (try text(cookie, "host"), try text(cookie, "name")),
                           signInHost: try text(j, "signInHost").lowercased(), steps: steps, needsLogin: j["needsLogin"] as? Bool ?? true)
    }

    /// Checks FILE and copies it in, under its own name.
    static func add(_ file: String) throws -> SignInRoute {
        let from = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        guard from.pathExtension == "json" else { throw CoreError("a sign-in route is a .json file") }
        guard let data = try? Data(contentsOf: from) else { throw CoreError("cannot read \(from.path)") }
        let route = try parse(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: folder.appendingPathComponent(from.lastPathComponent), options: .atomic)
        return route
    }

    /// Removes the route called NAME (its name, or its file's).
    static func remove(_ name: String) throws {
        let hit = files().first {
            $0.deletingPathExtension().lastPathComponent == name || (try? parse(Data(contentsOf: $0)))?.name == name
        }
        guard let hit else { throw CoreError("no sign-in route \(name); `\(Brand.cli) signin routes` lists them") }
        try FileManager.default.removeItem(at: hit)
    }

    /// The route in use (its sign-in host signs in by itself) with a step at this address, and that step.
    public static func find(_ url: URL) -> (route: SignInRoute, index: Int, step: SignInRoute.Step)? {
        for r in all { if let s = r.step(at: url), r.active { return (r, s.index, s.step) } }
        return nil
    }
}
