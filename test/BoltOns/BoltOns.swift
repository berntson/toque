import BrowserCore
import Foundation

// A password manager of made-up logins kept in memory, for scripts/login-check.sh: always unlocked.
// Never part of a real build.

public enum BoltOns {
    public static func install() { LoginStore.provider = Made() }
    public static func appStarted() -> Bool { false }
}

final class Made: PasswordProvider, @unchecked Sendable {
    let name = "Made-up logins"
    private let lock = NSLock()
    private var logins = [(host: "localhost", user: "ada", pass: "made-up-ada"), (host: "127.0.0.1", user: "bob", pass: "made-up-bob")]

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
            return ["pass": l.pass]
        case "generate": return ["pass": "made-up-new"]
        case "save":
            logins.append((host ?? "", user ?? "", r["pass"] as? String ?? ""))
            return [:]
        default: throw CoreError("not here")
        }
    }
}
