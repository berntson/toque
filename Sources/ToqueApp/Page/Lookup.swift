import AppKit
import BrowserCore
import WebKit

// Whether the Mac itself can look a host name up, for the "Can't open this page" page.

/// Whether the Mac itself can look a host up, for a page WebKit says has no server (hopper#2299).
enum Lookup {
    struct Answer: Sendable {
        let address: String?
        let host: String
        var text: String {
            if let address {
                return "This Mac's own lookup finds \(host) now (\(address)), so the failure was passing: try again."
            }
            return "This Mac cannot look up \(host) at all right now (its own resolver fails too), so the network or the Mac's DNS is at fault, not the site or the browser. Try again in a minute."
        }
    }

    /// The system resolver's first address for `host`, or none within `timeout` seconds.
    static func check(_ host: String, timeout: Double = 4) async -> Answer {
        let found: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await withCheckedContinuation { c in
                    Thread.detachNewThread { c.resume(returning: resolve(host)) }
                }
            }
            group.addTask { try? await Task.sleep(for: .seconds(timeout)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return Answer(address: found, host: host)
    }

    private static func resolve(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { return "an address" }
        return String(cString: buf)
    }
}
