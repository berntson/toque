import Foundation

// Sign-in codes that come by email or text (hopper#1928). Toque reads no mail or messages itself: a
// bolt-on may set `MessageCodes.source`, which hands over the last few minutes' messages, and the code is
// found here. Nothing of a message is kept, logged or shown but its code and who sent it.

public struct CodeMessage: Sendable {
    public var from: String         // who sent it, as the user knows them
    public var address: String      // the sender's address or number
    public var by: String           // "email" or "text"
    public var at: Date
    public var text: String         // the subject and body

    public init(from: String, address: String, by: String, at: Date, text: String) {
        self.from = from; self.address = address; self.by = by; self.at = at; self.text = text
    }
}

public protocol MessageSource: Sendable {
    /// Messages received since `since`, newest first. `refresh`: ask for new ones to be fetched too, without waiting for them.
    func messages(since: Date, refresh: Bool) -> [CodeMessage]
}

public struct MessageCode: Sendable, Equatable {
    public var code: String
    public var from: String
    public var by: String
    public var at: Date
    /// Whether the message is this site's own: it names the site, or its sender does.
    public var fits: Bool
}

public enum MessageCodes {
    nonisolated(unsafe) public static var source: (any MessageSource)?
    public static let window: TimeInterval = 600

    /// Codes that came in the last ten minutes, this site's own first, then the newest.
    public static func recent(host: String, refresh: Bool) -> [MessageCode] {
        guard let source else { return [] }
        return pick(source.messages(since: Date().addingTimeInterval(-window), refresh: refresh), host: host)
    }

    public static func pick(_ messages: [CodeMessage], host: String, now: Date = Date()) -> [MessageCode] {
        var out: [MessageCode] = []
        for m in messages where now.timeIntervalSince(m.at) < window {
            guard let code = code(in: m.text), !out.contains(where: { $0.code == code }) else { continue }
            // "@example.com #123456": the sender says which site the code is for, and no other is offered it.
            if let bound = boundHost(m.text) {
                guard host == bound || host.hasSuffix("." + bound) else { continue }
                out.append(MessageCode(code: code, from: m.from, by: m.by, at: m.at, fits: true))
            } else {
                out.append(MessageCode(code: code, from: m.from, by: m.by, at: m.at, fits: fits(m, host: host)))
            }
        }
        return out.sorted { $0.fits != $1.fits ? $0.fits : $0.at > $1.at }
    }

    /// Whether the site's name is in the sender's address or name, or in the message, as a word.
    static func fits(_ m: CodeMessage, host: String) -> Bool {
        let site = Store.siteHost(host).lowercased(), labels = site.split(separator: ".").map(String.init)
        // The name is the longest label before the ending: example of login.example.co.uk.
        guard let name = labels.dropLast().filter({ !["co", "com", "org", "net", "gov", "ac", "edu"].contains($0) }).last, name.count > 1 else { return false }
        let said = (m.address + " " + m.from + " " + m.text).lowercased()
        return said.range(of: "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: name) + "(?![a-z0-9])", options: .regularExpression) != nil
    }

    static func boundHost(_ text: String) -> String? {
        guard let r = text.range(of: #"(?m)^@[a-z0-9.-]+\.[a-z]{2,} #[A-Za-z0-9]{4,}"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[r].dropFirst().split(separator: " ").first.map { $0.lowercased() }
    }

    private static let about = try! NSRegularExpression(
        pattern: #"\b(code|codes|passcode|one[- ]time|verification|verify|otp|pin|kod|engångskod|code de (vérification|sécurité))\b"#, options: .caseInsensitive)
    // Four to eight digits, or two halves ("123-456", "123 456"), or a letter prefix ("G-123456"); not part of a longer
    // number, an amount, a date, a time or an address.
    private static let digits = try! NSRegularExpression(
        pattern: #"(?<![\d$€£#/=.,:+_-])(?<![\d)] )(?:[A-Z]{1,3}-)?(\d{3}[- ]\d{3}|\d{4,8})(?![\d/%_:]|[.,-]\d| \d)"#)

    /// The one-time code a message gives, or nil. The number nearest a word such as "code" wins, one after it before one ahead of it.
    public static func code(in text: String) -> String? {
        // The last line of a domain-bound message holds the code itself, for machines.
        if let r = text.range(of: #"(?m)^@\S+ #(\d{4,8})\b"#, options: .regularExpression) { return text[r].split(separator: "#").last.map(String.init) }
        let s = String(text.prefix(4000)).replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        let ns = s as NSString, all = NSRange(location: 0, length: ns.length)
        let words = about.matches(in: s, range: all).map(\.range)
        guard !words.isEmpty else { return nil }
        var best: (code: String, far: Int)?
        for m in digits.matches(in: s, range: all) {
            let r = m.range(at: 1), raw = ns.substring(with: r), code = raw.filter(\.isNumber)
            let near = words.map { w in r.location >= NSMaxRange(w) ? r.location - NSMaxRange(w) : w.location - NSMaxRange(r) + 15 }.min() ?? .max
            // A year is a code only right after the word.
            let year = code.count == 4 && (1900...2099).contains(Int(code) ?? 0)
            guard near < (year ? 6 : 160) else { continue }
            if best == nil || near < best!.far { best = (code, near) }
        }
        return best?.code
    }
}
