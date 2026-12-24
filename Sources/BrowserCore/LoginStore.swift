import Foundation

// Saved logins. Toque keeps none itself: they live in a password manager, reached through a
// `PasswordProvider`, a bolt-on (docs/BOLT-ONS.md). The provider holds the lock: one Touch ID
// unlocks every login for a while. Listing needs no unlock, so `toque` can see which logins exist,
// never a password: a provider must refuse `secret` to anything but the Toque app. With no provider
// there are no saved logins, and everything here answers so.

/// A password manager Toque can use. Each request is a small JSON object whose `cmd` is one of the
/// words below; a reply is one too. A provider that cannot do something throws, and Toque then goes
/// without it. `as` (who asks) is `Person.id` or "claude"; `by` is `Person.id` when the request
/// follows the user's own click.
///
///   status                                   → unlocked, remaining ("25 min"), until, once ("l12")
///   unlock reason [for "3h"]                 → unlocked      (blocks until the user answers)
///   stay for | lock
///   list [host]                              → logins: [id, host, user, name, title, password (Bool), sites: [host], identity]
///   secret (id | host user) [by]             → pass          (the Toque app only)
///   code host user                           → code, remaining_seconds
///   save host user pass as [generated] [id]  | forget host user as     (`id`: this login's password changes)
///   restore password id as                   → the login's previous password is its password again
///   generate host [rules] [max_length]       → pass
///   identities                               → identities: [id, kind, label]
///   identity fill id host                    → number        (its own Touch ID every time)
///   passkeys rp allow                        → passkeys
///   passkey create … as | passkey get …      → what the page needs, base64url
public protocol PasswordProvider: Sendable {
    /// What Toque calls it in its messages ("saved in NAME").
    var name: String { get }
    /// Answers one request. `start`: whether to start the password manager if it is not running.
    func call(_ request: [String: Any], timeout: Int, start: Bool) throws -> [String: Any]
    /// Whether it keeps passkeys; if not, sites are not told that Toque does. True unless it says otherwise.
    var keepsPasskeys: Bool { get }
}

extension PasswordProvider {
    public var keepsPasskeys: Bool { true }
}

public enum LoginStore {
    /// The password manager, set once as the app or `toque` starts, before anything asks for a login:
    /// a bolt-on's, else the Mac's keychain (`useKeychain`).
    nonisolated(unsafe) public static var provider: PasswordProvider?

    #if os(macOS)
    /// Toque's own logins, when no password manager is connected.
    public static var own: KeychainLogins? { provider as? KeychainLogins }
    public static func useKeychain() { if provider == nil { provider = KeychainLogins() } }
    #endif

    /// The password manager's name, for messages.
    public static var name: String { provider?.name ?? "your password manager" }

    static func call(_ request: [String: Any], timeout: Int = 5, start: Bool = true) throws -> [String: Any] {
        guard let provider else { throw CoreError("no password manager is connected (docs/BOLT-ONS.md)") }
        return try provider.call(request, timeout: timeout, start: start)
    }

    /// Every login the password manager lists (for `host`, its matches, best first), PINs included.
    static func rows(host: String? = nil) -> [[String: Any]] {
        var req: [String: Any] = ["cmd": "list"]
        if let host { req["host"] = host }
        return (try? call(req))?["logins"] as? [[String: Any]] ?? []
    }

    /// The logins for signing in: every one but PINs, which only `toque pin` fills.
    static func logins(host: String? = nil) -> [[String: Any]] {
        rows(host: host).filter { !isPIN($0) && $0["identity"] == nil }
    }

    /// Whether a login is a PIN (hopper#2078): its name (the title, else the thing's name)
    /// has the word PIN, any case ("Chat history PIN"). Its password is the PIN. It is never
    /// offered for signing in; `toque pin` fills it on the sites the user linked it to.
    public static func isPIN(_ row: [String: Any]) -> Bool {
        let name = [row["name"], row["title"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
        return name.range(of: #"(?i)(^|[^\p{L}\p{N}])pin($|[^\p{L}\p{N}])"#, options: .regularExpression) != nil
    }

    /// The PINs offered on `host` (the provider's matching, best first): id and name. No secrets.
    public static func pins(host: String) -> [(id: Int, name: String)] {
        rows(host: host).filter(isPIN).compactMap { r in
            (r["id"] as? Int).map { ($0, (r["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? r["title"] as? String ?? "PIN") }
        }
    }

    /// An identity number the provider keeps (hopper#2087): whose and which kind, never the number.
    public struct Identity: Sendable {
        public let id: Int
        public let kind: String
        public let label: String
    }

    /// The password manager's identity numbers ("Ada — SSN"), for the offer under a field that asks for one.
    public static func identities() -> [Identity] {
        let rows = (try? call(["cmd": "identities"]))?["identities"] as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? Int, let label = r["label"] as? String else { return nil }
            return Identity(id: id, kind: r["kind"] as? String ?? "", label: label)
        }
    }

    /// One identity number for one fill the user started in the window. The provider answers only the
    /// installed Toque.app, and only after its own Touch ID dialog naming the number and `host`.
    public static func identityNumber(id: Int, host: String) throws -> String {
        guard let n = try call(["cmd": "identity fill", "id": id, "host": host], timeout: 180)["number"] as? String, !n.isEmpty else {
            throw CoreError("no number")
        }
        return n
    }

    /// Every saved login: host and username. No passwords.
    public static func list(host: String? = nil) -> [[String: Any]] {
        logins(host: host).map { r in
            var row: [String: Any] = ["host": r["host"] ?? "", "user": r["user"] ?? ""]
            if let id = r["id"] as? Int { row["ref"] = "l\(id)" }
            return row
        }
    }

    /// The logins offered on `host` as (id, username, saved-for host), the provider's best first: what
    /// `toque signin` names when several share a username (hopper#2080).
    public static func offered(host: String) -> [(id: Int, user: String, savedFor: String)] {
        logins(host: host).compactMap { r in
            guard let id = r["id"] as? Int, let u = r["user"] as? String else { return nil }
            return (id, u, (r["host"] as? String ?? "").lowercased())
        }
    }

    /// A new password from the provider's generator (its `generate.style`), meeting `rules` (a
    /// `passwordrules` string) and `maxLength`. Nil when the provider can't be asked.
    public static func generate(host: String, rules: String?, maxLength: Int?) -> String? {
        var req: [String: Any] = ["cmd": "generate", "host": host]
        if let rules, !rules.isEmpty { req["rules"] = rules }
        if let maxLength, maxLength > 0 { req["max_length"] = maxLength }
        return (try? call(req))?["pass"] as? String
    }

    /// The saved login for `user` on `host` (no password), or nil.
    public static func login(host: String, user: String) -> [String: Any]? {
        logins(host: host).first { ($0["user"] as? String)?.lowercased() == user.lowercased() }
    }

    /// The ids of the logins offered on `host` for `user` (case ignored), the provider's best first.
    public static func ids(host: String, user: String) -> [Int] {
        logins(host: host).filter { ($0["user"] as? String)?.lowercased() == user.lowercased() }
            .compactMap { $0["id"] as? Int }
    }

    /// The username of login `id` if it is offered on `host`, else nil.
    public static func user(host: String, id: Int) -> String? {
        logins(host: host).first { $0["id"] as? Int == id }?["user"] as? String
    }

    /// One login's password by its id (Toque only). While the provider is locked, only the login
    /// allowed once from the phone answers, once.
    public static func password(id: Int) -> String? {
        (try? call(["cmd": "secret", "id": id]))?["pass"] as? String
    }

    /// A password for a fill someone is waiting on: by `id`, else by host and username. Throws the
    /// provider's own reason ("locked", a new build it wants approved), and waits as long as its
    /// question to the user may take, so never call it on the main thread (hopper#1515, hopper#2289).
    public static func secret(host: String, user: String, id: Int? = nil, byUser: Bool = false) throws -> String {
        var req: [String: Any] = ["cmd": "secret"]
        if let id { req["id"] = id } else { req["host"] = host; req["user"] = user }
        if byUser { req["by"] = Person.id }
        guard let pass = try call(req, timeout: 120)["pass"] as? String else { throw CoreError("no password came back from \(name)") }
        return pass
    }

    /// One saved login to choose. `label` tells logins that share a username apart (hopper#1288).
    public struct Choice: Sendable, Equatable {
        public let id: Int?
        public let user: String
        public let label: String?
        /// For a plain list, where the label has no line of its own.
        public var title: String { label.map { "\(user) (\($0))" } ?? user }
    }

    /// The logins offered on `host`, best first. Ones that share a username say what they are: their
    /// name and the site they were saved for, and their number if even those are the same.
    public static func choices(host: String) -> [Choice] {
        let rows = logins(host: host).filter { $0["user"] is String }
        func key(_ r: [String: Any]) -> String { (r["user"] as? String ?? "").lowercased() }
        func about(_ r: [String: Any]) -> String {
            let name = [r["name"], r["title"]].compactMap { $0 as? String }.first { !$0.isEmpty }
            let site = r["host"] as? String ?? ""
            return [name, name?.lowercased() == site.lowercased() ? nil : site].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return rows.map { r in
            let twins = rows.filter { key($0) == key(r) }, id = r["id"] as? Int
            guard twins.count > 1 else { return Choice(id: id, user: r["user"] as? String ?? "", label: nil) }
            let same = twins.filter { about($0) == about(r) }.count > 1
            return Choice(id: id, user: r["user"] as? String ?? "", label: [about(r), same ? id.map { "l\($0)" } : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }

    /// The login the provider holds allowed once from the phone, while it lasts.
    public static var heldOnce: Int? {
        (status()["once"] as? String).flatMap { Int($0.drop { $0 == "l" }) }
    }

    public static func accounts(host: String) -> [String] {
        logins(host: host).compactMap { $0["user"] as? String }
    }

    /// The one login a host signs in with by itself: its own logins (saved for this exact host) if
    /// they come to one, else every login offered there (the provider matches whole sites). Usernames
    /// differing only in case count as one, the first (the provider's best). Nil when it isn't one. On
    /// multi-tenant platforms (many employers' hiring pages under one host) the provider itself
    /// offers only the host's own logins (hopper#880).
    public static func autoAccount(host: String) -> String? {
        let rows = logins(host: host)
        func one(_ r: [[String: Any]]) -> String? {
            var seen = Set<String>(), users: [String] = []
            for u in r.compactMap({ $0["user"] as? String }) where !u.isEmpty && seen.insert(u.lowercased()).inserted { users.append(u) }
            return users.count == 1 ? users[0] : nil
        }
        return one(rows.filter { ($0["host"] as? String)?.lowercased() == host }) ?? one(rows)
    }

    /// The saved usernames the page itself points to, so the login menu can offer just those: the
    /// one typed in the username field (or the ones it begins), else one held in a hidden or
    /// read-only identifier field, else the ones the page shows (Google's "Verify it's you" names
    /// its account). A pointer that matches every saved login, or none, says nothing, and all of
    /// `users` come back.
    public static func pointedTo(_ users: [String], typed: String, ids: [String], text: String) -> [String] {
        let low = users.map { $0.lowercased() }
        let typed = typed.trimmingCharacters(in: .whitespaces).lowercased()
        let ids = Set(ids.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let text = text.lowercased()
        let tests: [(String) -> Bool] = [
            { !typed.isEmpty && $0 == typed },
            { !typed.isEmpty && $0.hasPrefix(typed) },
            { ids.contains($0) },
            { shows(text, $0) },
        ]
        for test in tests {
            let hits = users.indices.filter { test(low[$0]) }.map { users[$0] }
            if !hits.isEmpty && hits.count < users.count { return hits }
        }
        return users
    }

    /// Whether `text` shows `name` whole: "ann" is not in "joanna", nor "ann@x.io" in "joann@x.io".
    public static func shows(_ text: String, _ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let part = { (c: Character?) in c.map { $0.isLetter || $0.isNumber || "@_+-.".contains($0) } ?? false }
        var from = text.startIndex
        while let r = text.range(of: name, range: from..<text.endIndex) {
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            var after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            // A full stop ending a sentence is not part of the name.
            if after == ".", text.index(after: r.upperBound) == text.endIndex || !part(text[text.index(after: r.upperBound)]) { after = nil }
            if !part(before), !part(after) { return true }
            from = text.index(after: r.lowerBound)
        }
        return false
    }

    /// False for a username saved alone (an email-first sign-in): there is no secret to unlock.
    public static func hasPassword(host: String, user: String) -> Bool {
        logins(host: host).first { $0["user"] as? String == user }?["password"] as? Bool ?? false
    }

    /// `newAccount`: a password made for a sign-up. The provider then updates only a login that already
    /// has this exact host, never one for another host of the same site (hopper#2088).
    public static func save(host: String, user: String, pass: String, by actor: String = Person.id, newAccount: Bool = false, id: Int? = nil) -> Bool {
        var req: [String: Any] = ["cmd": "save", "host": host, "user": user, "pass": pass, "as": actor]
        if let id { req["id"] = id }
        if newAccount { req["generated"] = true }
        return (try? call(req)) != nil
    }

    /// Puts login `id`'s previous password back as its password (a change the site refused, hopper#942).
    /// The one it replaces goes into the login's history. Neither is shown.
    public static func restore(id: Int, by actor: String) throws {
        _ = try call(["cmd": "restore password", "id": id, "as": actor], timeout: 120)
    }

    /// Whether a login (as the provider lists it) has this exact host among its websites.
    public static func hasHost(_ login: [String: Any], _ host: String) -> Bool {
        (login["sites"] as? [[String: Any]] ?? []).contains { ($0["host"] as? String)?.lowercased() == host.lowercased() }
    }

    public static func forget(host: String, user: String) {
        _ = try? call(["cmd": "forget", "host": host, "user": user, "as": Person.id])
    }

    /// The password, or nil while the provider is locked. Only Toque.app gets an answer. `byUser`:
    /// the fill follows the user's own click, so a new build of Toque is asked about even within
    /// ten minutes of a no.
    public static func password(host: String, user: String, byUser: Bool = false) -> String? {
        var req: [String: Any] = ["cmd": "secret", "host": host, "user": user]
        if byUser { req["by"] = Person.id }
        return (try? call(req))?["pass"] as? String
    }

    /// The login's current two-factor code and its seconds left, or nil while locked or when the
    /// login has none. Only Toque.app gets an answer .
    public static func code(host: String, user: String) -> (code: String, remaining: Int)? {
        guard let r = try? call(["cmd": "code", "host": host, "user": user]), let c = r["code"] as? String, !c.isEmpty else { return nil }
        return (c, (r["remaining_seconds"] as? NSNumber)?.intValue ?? 30)
    }

    // MARK: Passkeys

    /// Which accounts have a passkey for a site (relying party id), optionally only those whose
    /// credential ids a page allows. No keys.
    public static func passkeys(rp: String, allow: [String] = []) -> [[String: Any]] {
        (try? call(["cmd": "passkeys", "rp": rp, "allow": allow]))?["passkeys"] as? [[String: Any]] ?? []
    }

    /// Makes a passkey (Toque only, unlocked only); the reply is what the page needs, base64url.
    public static func passkeyCreate(_ fields: [String: Any]) throws -> [String: Any] {
        try call(fields.merging(["cmd": "passkey create", "as": Person.id]) { $1 })
    }

    /// Signs a page's challenge with a saved passkey (Toque only, unlocked only).
    public static func passkeyGet(_ fields: [String: Any]) throws -> [String: Any] {
        try call(fields.merging(["cmd": "passkey get"]) { $1 })
    }

    // MARK: The lock

    /// The provider's state: `unlocked`, and while unlocked `remaining` ("25 min") and `until`.
    public static func status() -> [String: Any] {
        (try? call(["cmd": "status"], timeout: 2)) ?? ["unlocked": false]
    }

    public static var isUnlocked: Bool { status()["unlocked"] as? Bool == true }

    /// Asks for Touch ID unless already unlocked; blocks until the user answers. `duration` like "3h".
    public static func unlock(reason: String, duration: String? = nil) -> Bool {
        var req: [String: Any] = ["cmd": "unlock", "reason": reason]
        if let duration { req["for"] = duration }
        return (try? call(req, timeout: 120))?["unlocked"] as? Bool == true
    }

    /// While unlocked: stay unlocked for `duration` from now.
    public static func stay(_ duration: String) -> Bool {
        (try? call(["cmd": "stay", "for": duration])) != nil
    }

    public static func lock() {
        _ = try? call(["cmd": "lock"], timeout: 2, start: false)
    }
}
