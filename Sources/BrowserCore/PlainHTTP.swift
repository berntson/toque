import Foundation

/// Pages without encryption: which addresses are only this Mac's or the local network's.
public enum PlainHTTP {
    /// This Mac itself: nothing leaves it, so its pages are as good as encrypted.
    public static func isThisMac(_ host: String) -> Bool {
        let h = plain(host)
        return h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || bytes(h)?.first == 127
    }

    /// This Mac or something on the local network (a printer, a router), which seldom has a certificate.
    public static func isLocal(_ host: String) -> Bool {
        let h = plain(host)
        if isThisMac(h) || h.hasSuffix(".local") || h.hasSuffix(".home.arpa") { return true }
        if let b = bytes(h) {
            return b[0] == 10 || (b[0] == 172 && 16...31 ~= b[1]) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
        }
        if h.contains(":") { return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { h.hasPrefix($0) } }
        return !h.isEmpty && !h.contains(".")
    }

    private static func plain(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// The four numbers of an IPv4 address.
    private static func bytes(_ h: String) -> [UInt8]? {
        let p = h.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return p.count == 4 && !p.contains(nil) ? p.compactMap { $0 } : nil
    }
}
