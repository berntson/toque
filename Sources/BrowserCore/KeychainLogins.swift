#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Security

// Saved logins in the Mac's keychain: what Toque uses when no password manager is connected
// (docs/BOLT-ONS.md). Every login is in one keychain item, readable only by the app that made it: macOS
// ties an item to the app's signature, and a copy built without a certificate has a new one each
// time, so many items would mean a question for each after every build. `logins.json` in Toque's
// home lists the sites and usernames, never a password, for `toque logins` and the login menu; it is
// written again from the keychain item at every change.
//
// The lock is Toque's own: Touch ID (or the Mac's password) opens it for 30 minutes. It guards every
// fill; the keychain guards the item from other apps. Only the app is answered with a secret.

public final class KeychainLogins: PasswordProvider, @unchecked Sendable {
    public let name = Brand.name
    public let keepsPasskeys = false

    public struct Login: Codable, Sendable {
        public var id: Int
        public var hosts: [String]          // the first is the one it was saved for
        public var user: String
        public var pass: String
        public var title: String?
        public var note: String?
        public var otp: String?             // an otpauth:// address, or its secret alone
        public var used: Date?
        public var old: [Old]?              // replaced passwords, newest first
        public struct Old: Codable, Sendable { public var pass: String; public var until: Date }
    }

    /// A login without its secrets, as `logins.json` keeps it.
    public struct Entry: Codable, Sendable {
        public var id: Int
        public var hosts: [String]
        public var user: String
        public var title: String?
        public var used: Date?
        public var password: Bool
    }

    private let lock = NSLock()
    private var openUntil: Date?
    private let ask: @Sendable (String) -> Bool
    private static let service = "\(Brand.name) Logins"
    /// A scratch instance (`TOQUE_HOME`) has an item of its own and never sees the user's.
    private static var account: String { Paths.isScratch ? "scratch:" + Paths.home.standardizedFileURL.path : Brand.bundleID }
    private static var index: URL { Paths.home.appendingPathComponent("logins.json") }

    /// `ask` puts the question (Touch ID) and blocks for the answer; a test gives its own.
    public init(ask: @escaping @Sendable (String) -> Bool = KeychainLogins.touchID) { self.ask = ask }

    // MARK: Requests (LoginStore.swift lists them)

    public func call(_ r: [String: Any], timeout: Int, start: Bool) throws -> [String: Any] {
        let host = (r["host"] as? String)?.lowercased(), user = r["user"] as? String ?? ""
        switch r["cmd"] as? String {
        case "status": return state()
        case "list":
            return ["logins": entries(on: host).map { e in
                ["id": e.id, "host": e.hosts.first ?? "", "user": e.user, "title": e.title ?? "", "password": e.password,
                 "used": e.used.map { ISO8601DateFormatter().string(from: $0) } ?? "", "sites": e.hosts.map { ["host": $0] }] as [String: Any]
            }]
        case "unlock":
            let reason = r["reason"] as? String ?? "unlock your logins"
            let time = try Self.seconds(r["for"] as? String ?? "30m")
            guard ask(reason) else { throw CoreError("declined") }
            lock.withLock { openUntil = Date().addingTimeInterval(time) }
            return state()
        case "stay":
            let time = try Self.seconds(r["for"] as? String ?? "30m")
            try lock.withLock {
                guard isOpen else { throw CoreError("locked") }
                openUntil = Date().addingTimeInterval(time)
            }
            return state()
        case "lock":
            lock.withLock { openUntil = nil }
            return state()
        case "generate":
            return ["pass": StrongPassword.make(maxLength: r["max_length"] as? Int, rules: r["rules"] as? String)]
        case "secret": return ["pass": try use(id: r["id"] as? Int, host: host, user: user).pass]
        case "code":
            guard let otp = try use(id: nil, host: host, user: user).otp, let c = OneTimeCode(otp) else { throw CoreError("no code") }
            return ["code": c.code(at: Date()), "remaining_seconds": c.remaining(at: Date())]
        case "save":
            if let id = r["id"] as? Int {
                try change { all in
                    guard let i = all.firstIndex(where: { $0.id == id }) else { throw CoreError("no such login") }
                    all[i].replace(r["pass"] as? String ?? "")
                }
                return [:]
            }
            guard let host, !host.isEmpty else { throw CoreError("no site to save it for") }
            try change { try Self.save(&$0, host: host, user: user, pass: r["pass"] as? String ?? "", newAccount: r["generated"] as? Bool == true) }
            return [:]
        case "restore password":
            guard lock.withLock({ isOpen }) else { throw CoreError("locked") }
            try change { all in
                guard let i = all.firstIndex(where: { $0.id == r["id"] as? Int }) else { throw CoreError("no such login") }
                guard let last = all[i].old?.first else { throw CoreError("no earlier password is kept") }
                all[i].old?.removeFirst()
                all[i].replace(last.pass)
            }
            return [:]
        case "forget":
            guard let host else { throw CoreError("which site?") }
            try change { all in
                guard let id = Self.ranked(all, on: host).first(where: { Self.same($0.user, user) })?.id else { throw CoreError("no such login") }
                all.removeAll { $0.id == id }
            }
            return [:]
        default: throw CoreError("not something \(Brand.name)'s own logins can do")
        }
    }

    /// The caller holds `lock`.
    private var isOpen: Bool { openUntil.map { $0 > Date() } ?? false }

    private func state() -> [String: Any] {
        lock.withLock {
            guard isOpen, let until = openUntil else { return ["unlocked": false] }
            let min = max(1, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
            return ["unlocked": true, "remaining": min < 60 ? "\(min) min" : "\(min / 60) h" + (min % 60 > 0 ? " \(min % 60) min" : ""),
                    "until": ISO8601DateFormatter().string(from: until)]
        }
    }

    static func seconds(_ s: String) throws -> TimeInterval {
        guard let n = Double(s.dropLast()), n > 0, let unit = ["m": 60.0, "h": 3600.0][s.suffix(1)], n * unit <= 86400 else {
            throw CoreError("a time such as 30m or 3h, a day at most")
        }
        return n * unit
    }

    /// One login with its secrets, while unlocked; marks it used, once a day at most.
    private func use(id: Int?, host: String?, user: String) throws -> Login {
        guard lock.withLock({ isOpen }) else { throw CoreError("locked") }
        let all = try lock.withLock { try Self.read() }
        guard let l = id.map({ id in all.first { $0.id == id } })
                ?? host.flatMap({ h in Self.ranked(all, on: h).first { Self.same($0.user, user) } }) else { throw CoreError("no such login") }
        if (l.used ?? .distantPast).timeIntervalSinceNow < -86400 {
            try? change { all in if let i = all.firstIndex(where: { $0.id == l.id }) { all[i].used = Date() } }
        }
        return l
    }

    // MARK: Which logins a site gets

    /// The logins offered on `host`, best first; every one, by site, when it is nil.
    public func entries(on host: String? = nil) -> [Entry] {
        let all = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: Self.index))) ?? []
        guard let host else { return all.sorted { ($0.hosts.first ?? "", $0.user) < ($1.hosts.first ?? "", $1.user) } }
        return Self.ranked(all, on: host)
    }

    private static func ranked<T: SavedLogin>(_ all: [T], on host: String) -> [T] {
        let host = host.lowercased()
        func rank(_ l: T) -> Int? { l.hosts.compactMap { closeness($0, host) }.min() }
        return all.compactMap { l in rank(l).map { ($0, l) } }
            .sorted { ($0.0, -($0.1.used ?? .distantPast).timeIntervalSince1970, $0.1.id) < ($1.0, -($1.1.used ?? .distantPast).timeIntervalSince1970, $1.1.id) }
            .map(\.1)
    }

    /// 0 for the same host, 1 with or without `www.`, 2 for another host of the same site, nil for another site.
    static func closeness(_ saved: String, _ host: String) -> Int? {
        if saved == host { return 0 }
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        if bare(saved) == bare(host) { return 1 }
        guard let s = registered(host), s == registered(saved) else { return nil }
        return 2
    }

    /// The part of a host someone registered: example.co.uk for login.example.co.uk, ada.github.io for
    /// itself. From macOS's own list of public suffixes, the one Safari goes by; nil when the list can't
    /// be asked, and then only the very host matches.
    static func registered(_ host: String) -> String? {
        guard let isPublic else { return nil }
        let parts = host.split(separator: ".")
        guard parts.count > 1 else { return nil }
        for i in 0..<(parts.count - 1) {
            let rest = parts[(i + 1)...].joined(separator: ".")
            if isPublic(rest as CFString) {
                let mine = parts[i...].joined(separator: ".")
                return isPublic(mine as CFString) ? nil : mine
            }
        }
        return nil
    }
    private static let isPublic: (@convention(c) (CFString) -> Bool)? = {
        guard let lib = dlopen("/System/Library/Frameworks/CFNetwork.framework/CFNetwork", RTLD_NOW), let f = dlsym(lib, "_CFHostIsDomainTopLevel") else { return nil }
        return unsafeBitCast(f, to: (@convention(c) (CFString) -> Bool).self)
    }()

    private static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    // MARK: Changes

    /// Updates the login for this host and username, or for its site; else adds one. A sign-up's
    /// (`newAccount`) only ever updates this very host's.
    static func save(_ all: inout [Login], host: String, user: String, pass: String, newAccount: Bool) throws {
        let mine = ranked(all, on: host).filter { same($0.user, user) }
        guard let id = mine.first(where: { $0.hosts.contains(host) || !newAccount })?.id, let i = all.firstIndex(where: { $0.id == id }) else {
            all.append(Login(id: (all.map(\.id).max() ?? 0) + 1, hosts: [host], user: user, pass: pass))
            return
        }
        if !all[i].hosts.contains(host) { all[i].hosts.append(host) }
        if !pass.isEmpty { all[i].replace(pass) }   // a username saved alone never empties a password
    }

    public func delete(id: Int) throws { try change { $0.removeAll { $0.id == id } } }

    /// Every login with its secrets, for the Saved Logins window: only while unlocked.
    public func all() throws -> [Login] {
        guard lock.withLock({ isOpen }) else { throw CoreError("locked") }
        return try lock.withLock { try Self.read() }
    }

    private func change(_ edit: (inout [Login]) throws -> Void) throws {
        try lock.withLock {
            var all = try Self.read()
            try edit(&all)
            try Self.write(all)
        }
    }

    // MARK: The keychain item

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Throws whenever the item is there and can't be read, so a refusal is never taken for "no logins".
    private static func read() throws -> [Login] {
        guard Bundle.main.bundleIdentifier == Brand.bundleID else { throw CoreError("only the \(Brand.name) app reads saved logins") }
        var out: CFTypeRef?
        let s = SecItemCopyMatching(item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out)
        if s == errSecItemNotFound { return [] }
        guard s == errSecSuccess, let d = out as? Data else { throw failed(s) }
        return try JSONDecoder().decode([Login].self, from: d)
    }

    private static func write(_ all: [Login]) throws {
        var s: OSStatus
        if all.isEmpty {
            s = SecItemDelete(item as CFDictionary)
            if s == errSecItemNotFound { s = errSecSuccess }
        } else {
            let data = [kSecValueData as String: try JSONEncoder().encode(all)]
            s = SecItemUpdate(item as CFDictionary, data as CFDictionary)
            if s == errSecItemNotFound {
                s = SecItemAdd(item.merging(data) { $1 }.merging([kSecAttrLabel as String: service]) { $1 } as CFDictionary, nil)
            }
        }
        guard s == errSecSuccess else { throw failed(s) }
        Paths.ensure()
        let list = try JSONEncoder().encode(all.map { Entry(id: $0.id, hosts: $0.hosts, user: $0.user, title: $0.title, used: $0.used, password: !$0.pass.isEmpty) })
        let new = index.appendingPathExtension("new")
        guard FileManager.default.createFile(atPath: new.path, contents: list, attributes: [.posixPermissions: 0o600]),
              rename(new.path, index.path) == 0 else { throw CoreError("saved, but the list of logins could not be written") }
    }

    private static func failed(_ s: OSStatus) -> CoreError {
        CoreError("the keychain said no: \(SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)")")
    }

    // MARK: Touch ID

    /// Touch ID, or the Mac's password where there is none.
    public static let touchID: @Sendable (String) -> Bool = { reason in
        let c = LAContext(), done = DispatchSemaphore(value: 0)
        final class Answer: @unchecked Sendable { var yes = false }
        let answer = Answer()
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in answer.yes = ok; done.signal() }
        if done.wait(timeout: .now() + 115) == .timedOut { c.invalidate(); return false }
        return answer.yes
    }

    // MARK: Bringing logins in and out

    public struct Imported: Sendable { public var added = 0, same = 0, differ = 0, skipped = 0 }

    /// Logins from a CSV that Apple Passwords, Chrome or Firefox exported. One already here is left
    /// as it is, even when the passwords differ.
    public func importCSV(_ text: String) throws -> Imported {
        var rows = CSV.rows(text)
        guard !rows.isEmpty else { throw CoreError("the file is empty") }
        let head = rows.removeFirst().map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func column(_ names: String...) -> Int? { names.lazy.compactMap { head.firstIndex(of: $0) }.first }
        guard let url = column("url", "website"), let user = column("username", "user"), let pass = column("password") else {
            throw CoreError("not a password export: it needs the columns URL, Username and Password")
        }
        let title = column("title", "name"), note = column("notes", "note"), otp = column("otpauth", "otp")
        var n = Imported()
        try change { all in
            var next = (all.map(\.id).max() ?? 0) + 1
            for r in rows {
                func at(_ i: Int?) -> String { i.flatMap { $0 < r.count ? r[$0] : nil } ?? "" }
                let address = at(url).contains("://") ? at(url) : "https://" + at(url)
                guard let u = URLComponents(string: address), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
                      let host = u.encodedHost?.lowercased(), !host.isEmpty, !at(pass).isEmpty else { n.skipped += 1; continue }
                if let here = all.first(where: { $0.hosts.contains(host) && Self.same($0.user, at(user)) }) {
                    if here.pass == at(pass) { n.same += 1 } else { n.differ += 1 }
                    continue
                }
                func some(_ s: String) -> String? { s.isEmpty ? nil : s }
                all.append(Login(id: next, hosts: [host], user: at(user), pass: at(pass), title: some(at(title)), note: some(at(note)), otp: some(at(otp))))
                next += 1; n.added += 1
            }
        }
        return n
    }

    /// Every login as a CSV Apple Passwords can import.
    public func exportCSV() throws -> String {
        CSV.text([["Title", "URL", "Username", "Password", "Notes", "OTPAuth"]] + (try all()).flatMap { l in
            l.hosts.map { [l.title ?? $0, "https://\($0)/", l.user, l.pass, l.note ?? "", l.otp ?? ""] }
        })
    }
}

protocol SavedLogin { var id: Int { get }; var hosts: [String] { get }; var user: String { get }; var used: Date? { get } }
extension KeychainLogins.Entry: SavedLogin {}
extension KeychainLogins.Login: SavedLogin {
    /// A new password; the last five it replaced are kept.
    mutating func replace(_ new: String) {
        guard new != pass, !new.isEmpty else { return }
        if !pass.isEmpty { old = Array(([Old(pass: pass, until: Date())] + (old ?? [])).prefix(5)) }
        pass = new
    }
}

/// Comma-separated values, quoted as RFC 4180 has it.
enum CSV {
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        var it = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)[...]
        if it.first == "\u{FEFF}" { it.removeFirst() }
        func end() { row.append(cell); cell = ""; if row != [""] { rows.append(row) }; row = [] }
        while let c = it.popFirst() {
            if quoted {
                if c != "\"" { cell.unicodeScalars.append(c) } else if it.first == "\"" { it.removeFirst(); cell += "\"" } else { quoted = false }
            } else if c == "\"" { quoted = true } else if c == "," { row.append(cell); cell = "" } else if c == "\n" || c == "\r" { end() } else { cell.unicodeScalars.append(c) }
        }
        if !cell.isEmpty || !row.isEmpty { end() }
        return rows
    }

    static func text(_ rows: [[String]]) -> String {
        rows.map { $0.map { c in c.contains(where: { "\",\n\r".contains($0) }) ? "\"" + c.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : c }.joined(separator: ",") }.joined(separator: "\n") + "\n"
    }
}

/// A time-based one-time code (RFC 6238), from an `otpauth://totp/…` address or a bare secret.
struct OneTimeCode {
    private var key = Data(), digits = 6, period = 30, hash = "SHA1"

    init?(_ s: String) {
        var secret = s
        if let u = URLComponents(string: s), u.scheme?.lowercased() == "otpauth" {
            guard u.host?.lowercased() == "totp" else { return nil }
            func q(_ n: String) -> String? { u.queryItems?.first { $0.name.lowercased() == n }?.value }
            secret = q("secret") ?? ""
            digits = q("digits").flatMap(Int.init) ?? 6; period = q("period").flatMap(Int.init) ?? 30; hash = q("algorithm")?.uppercased() ?? "SHA1"
        }
        guard (6...8).contains(digits), period > 0, let k = Self.base32(secret), !k.isEmpty else { return nil }
        key = k
    }

    func remaining(at now: Date) -> Int { period - Int(now.timeIntervalSince1970) % period }

    func code(at now: Date) -> String {
        let counter = withUnsafeBytes(of: UInt64(Int(now.timeIntervalSince1970) / period).bigEndian) { Data($0) }, k = SymmetricKey(data: key)
        let mac: [UInt8]
        switch hash {
        case "SHA256": mac = Array(HMAC<SHA256>.authenticationCode(for: counter, using: k))
        case "SHA512": mac = Array(HMAC<SHA512>.authenticationCode(for: counter, using: k))
        default: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: counter, using: k))
        }
        let at = Int(mac.last! & 0x0F)
        let n = (UInt32(mac[at] & 0x7F) << 24) | (UInt32(mac[at + 1]) << 16) | (UInt32(mac[at + 2]) << 8) | UInt32(mac[at + 3])
        let c = String(Int(n) % Int(pow(10, Double(digits))))
        return String(repeating: "0", count: digits - c.count) + c
    }

    private static func base32(_ s: String) -> Data? {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, held = 0, out = Data()
        for c in s.uppercased() where !" -=".contains(c) {
            guard let v = letters.firstIndex(of: c) else { return nil }
            held = (held << 5 | v) & 0xFFFF; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8(held >> bits & 0xFF)) }
        }
        return out
    }
}
#endif
