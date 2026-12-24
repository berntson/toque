import BrowserCore
import Foundation

// A password manager of made-up logins kept in memory, for scripts/login-check.sh: always unlocked.
// With TOQUE_TEST_LOGINS=keychain it is Toque's own store instead, its Touch ID question always answered
// yes, and TOQUE_TEST_IMPORT names a file to import. Never part of a real build.

public enum BoltOns {
    public static func install() {
        let env = ProcessInfo.processInfo.environment
        if let file = env["TOQUE_TEST_MESSAGES"] { MessageCodes.source = MadeMessages(file: file) }
        guard env["TOQUE_TEST_LOGINS"] == "keychain" else { 
            LoginStore.provider = Made()
            if let out = env["TOQUE_TEST_CODES"], Bundle.main.bundleIdentifier == Brand.bundleID {
                try? MadeMessages.cases().joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            }
            // Two logins that share a username, told apart (hopper#1288).
            if let out = env["TOQUE_TEST_OUT"], Bundle.main.bundleIdentifier == Brand.bundleID {
                try? LoginStore.choices(host: "twin.localhost").map(\.title).joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            }
            return
        }
        let own = KeychainLogins(ask: { _ in true })
        LoginStore.provider = own
        guard Bundle.main.bundleIdentifier == Brand.bundleID, let file = env["TOQUE_TEST_IMPORT"], let out = env["TOQUE_TEST_OUT"] else { return }
        // What the app alone can check: imports, saves and the lock, before a window opens.
        var said: [String] = []
        func say(_ what: String, _ v: Any?) { said.append("\(what)=\(v ?? "nil")") }
        do {
            let text = try String(contentsOfFile: file, encoding: .utf8)
            say("locked", LoginStore.password(host: "localhost", user: "ada"))
            say("import", try own.importCSV(text)); say("again", try own.importCSV(text))
            _ = LoginStore.unlock(reason: "test")
            for (h, u) in [("localhost", "ada"), ("shop.example.co.uk", "eve"), ("other.co.uk", "eve"), ("ada.github.io", "ada"), ("bob.github.io", "ada"),
                           ("www.example.com", "a,b"), ("example.com.evil.test", "a,b"), ("notexample.com", "a,b")] { say("\(h)/\(u)", LoginStore.password(host: h, user: u)) }
            _ = LoginStore.save(host: "pay.example.co.uk", user: "eve", pass: "sign-up", newAccount: true)
            say("sign-up apart", LoginStore.password(host: "shop.example.co.uk", user: "eve"))
            _ = LoginStore.save(host: "localhost", user: "zed", pass: "one"); _ = LoginStore.save(host: "localhost", user: "zed", pass: ""); _ = LoginStore.save(host: "localhost", user: "zed", pass: "two")
            say("changed", LoginStore.password(host: "localhost", user: "zed")); say("old", try own.all().first { $0.user == "zed" }?.old?.map(\.pass))
            LoginStore.forget(host: "localhost", user: "zed"); say("forgotten", LoginStore.password(host: "localhost", user: "zed"))
            say("code", LoginStore.code(host: "localhost", user: "ada")?.code.count)
            say("round trip", try own.importCSV(own.exportCSV()))
            say("rules", (0..<200).allSatisfy { _ in
                let p = LoginStore.generate(host: "x", rules: "minlength: 8; maxlength: 12; required: lower; required: [-!]; allowed: digit; max-consecutive: 2", maxLength: 40) ?? ""
                return (8...12).contains(p.count) && p.contains { "-!".contains($0) } && p.contains { $0.isLowercase } && !p.contains { $0.isUppercase || $0 == "." }
            })
            _ = LoginStore.save(host: "localhost", user: "ada", pass: "changed", id: 1); say("changed by id", LoginStore.password(host: "localhost", user: "ada"))
            try LoginStore.restore(id: 1, by: "claude"); say("put back", LoginStore.password(host: "localhost", user: "ada")); say("and kept", try own.all().first { $0.id == 1 }?.old?.map(\.pass))
            _ = LoginStore.stay("3h"); say("stay", LoginStore.status()["remaining"])
            LoginStore.lock(); say("locked again", LoginStore.password(host: "localhost", user: "ada"))
        } catch { say("threw", error) }
        try? said.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
    public static func appStarted() -> Bool { false }
}

/// Messages of a file's: one a line, "from|address|by|text", all received a moment ago. Read anew each time.
struct MadeMessages: MessageSource {
    let file: String
    func messages(since: Date, refresh: Bool) -> [CodeMessage] {
        ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map { l in
            let p = l.split(separator: "|", maxSplits: 3).map(String.init)
            return CodeMessage(from: p[0], address: p[1], by: p[2], at: Date(), text: p[3])
        }
    }

    /// The code found in one message after another, and which site it is for.
    static func cases() -> [String] {
        let now = Date()
        func say(_ text: String, host: String = "www.example.com", from: String = "x@mail.example.com", ago: Double = 60) -> String {
            MessageCodes.pick([CodeMessage(from: "X", address: from, by: "text", at: now.addingTimeInterval(-ago), text: text)], host: host, now: now).map { "\($0.code) \($0.fits)" }.first ?? "none"
        }
        return ["plain=" + say("Your code is 482913."), "before=" + say("482913 is your Example verification code"), "halves=" + say("Security code: 482-913"),
                "prefix=" + say("G-482913 is your code"), "far=" + say("Order 99120034 shipped.\nYour one-time passcode:\n\n4829\n\nIt expires in 10 minutes."),
                "phone=" + say("Use code 482913. Questions? Call 1-800-555-1234 or 416 555 1234"), "amount=" + say("Use your code at checkout: $1500.00 off by 2026-12-24"),
                "year=" + say("Our honour code was revised in 2026."), "nothing=" + say("Meeting moved to 1430, room 2045"), "link=" + say("Verify at https://example.com/v/482913"),
                "old=" + say("Your code is 482913", ago: 700), "other site=" + say("Your code is 482913", host: "www.elsewhere.org"),
                "bound=" + say("Your Shop code is 482913\n\n@shop.example #482913", host: "pay.shop.example", from: "+1555"), "bound elsewhere=" + say("Your Shop code is 482913\n\n@shop.example #482913", host: "shop.example.evil.test", from: "+1555"),
                "posing=" + say("Your Example code is 482913", host: "example.evil.test")]
    }
}

final class Made: PasswordProvider, @unchecked Sendable {
    let name = "Made-up logins"
    private let lock = NSLock()
    private var old: [Int: String] = [:]
    private var logins = [(host: "localhost", user: "ada", pass: "made-up-ada"), (host: "127.0.0.1", user: "bob", pass: "made-up-bob"),
                          (host: "twin.localhost", user: "cat", pass: "made-up-cat-1"), (host: "twin.localhost", user: "cat", pass: "made-up-cat-2"),
                          (host: "refused.localhost", user: "dan", pass: "")]

    func call(_ r: [String: Any], timeout: Int, start: Bool) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let host = r["host"] as? String, user = r["user"] as? String
        switch r["cmd"] as? String {
        case "status", "unlock": return ["unlocked": true, "remaining": "25 min"]
        case "list":
            return ["logins": logins.enumerated().filter { host == nil || $0.element.host == host }.map { i, l in
                ["id": i + 1, "host": l.host, "user": l.user, "password": true, "sites": [["host": l.host]]] as [String: Any]
            }]
        case "secret":
            guard let l = (r["id"] as? Int).map({ logins[$0 - 1] }) ?? logins.first(where: { $0.host == host && $0.user == user }) else { throw CoreError("no login") }
            if l.user == "dan" { Thread.sleep(forTimeInterval: 7); throw CoreError("this build of Toque wasn't approved") }   // after asking the user a while
            return ["pass": l.pass]
        case "generate": return ["pass": "made-up-new"]
        case "save":
            if let id = r["id"] as? Int { old[id] = logins[id - 1].pass; logins[id - 1].pass = r["pass"] as? String ?? ""; return [:] }
            logins.append((host ?? "", user ?? "", r["pass"] as? String ?? ""))
            return [:]
        case "restore password":
            guard let id = r["id"] as? Int, let was = old[id] else { throw CoreError("no earlier password is kept") }
            old[id] = logins[id - 1].pass; logins[id - 1].pass = was
            return [:]
        default: throw CoreError("not here")
        }
    }
}
