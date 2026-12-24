import Foundation
import Security

// Strong passwords for new-password fields (27 October 2026): random from the Mac's secure
// generator, never derived from anything, in a form of our own so they read differently from
// Apple's (three lowercase groups of six joined by hyphens). Ours are four groups of five joined by
// dots, mixing both cases and digits, with look-alike characters left out (0 O o, 1 I l), so one can
// be read aloud or typed from a phone: `Kv7qm.zt3rH.pw9xb.n2fdQ`. Each character is one of 56, so
// twenty carry about 116 bits. Every one holds a lowercase letter, a capital, a digit and a dot,
// which passes the usual "three of four kinds" rules.

public enum StrongPassword {
    static let lower = Array("abcdefghijkmnpqrstuvwxyz")   // no l, o
    static let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")   // no I, O
    static let digits = Array("23456789")                  // no 0, 1
    static let alphabet = lower + upper + digits
    public static let separator: Character = "."

    /// `rules` is the field's `passwordrules`; when the usual form breaks one, the password is a run made to fit.
    public static func make(maxLength: Int? = nil, rules: String?) -> String {
        guard let rules, !rules.isEmpty else { return make(maxLength: maxLength) }
        let r = Rules(rules)
        for _ in 0..<20 { let s = make(maxLength: [maxLength, r.max].compactMap { $0 }.min()); if r.allow(s) { return s } }
        return r.make(maxLength: maxLength)
    }

    /// Apple's `passwordrules`: "minlength: 12; maxlength: 20; required: lower; required: [-!]; allowed: digit; max-consecutive: 2".
    struct Rules {
        var min = 0, max: Int?, run: Int?, required: [Set<Character>] = [], allowed: Set<Character> = []

        init(_ text: String) {
            // Semicolons part the rules, but not inside a [set of characters].
            var parts = [""], inSet = false
            for c in text {
                if c == "[" { inSet = true } else if c == "]" { inSet = false }
                if c == ";", !inSet { parts.append("") } else { parts[parts.count - 1].append(c) }
            }
            for p in parts {
                guard let colon = p.firstIndex(of: ":") else { continue }
                let value = p[p.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch p[..<colon].trimmingCharacters(in: .whitespaces).lowercased() {
                case "minlength": min = Swift.max(min, Int(value) ?? 0)
                case "maxlength": max = [max, Int(value)].compactMap { $0 }.min()
                case "max-consecutive": run = Int(value)
                case "required": let s = Self.characters(value); if !s.isEmpty { required.append(s) }
                case "allowed": allowed.formUnion(Self.characters(value))
                default: break
                }
            }
        }

        static func characters(_ value: String) -> Set<Character> {
            var out: Set<Character> = [], rest = value
            if let a = value.firstIndex(of: "["), let b = value.lastIndex(of: "]"), a < b {
                out = Set(value[value.index(after: a)..<b]); rest.removeSubrange(a...b)
            }
            for w in rest.split(whereSeparator: { ", ".contains($0) }) {
                switch w.lowercased() {
                case "lower": out.formUnion(StrongPassword.lower)
                case "upper": out.formUnion(StrongPassword.upper)
                case "digit": out.formUnion(StrongPassword.digits)
                case "special": out.formUnion("-~!@#$%^&*_+=`|(){}[:;\"'<>,.?]")
                case "ascii-printable", "unicode": out.formUnion(StrongPassword.alphabet + Array("-!@#$%&*_+=.?"))
                default: break
                }
            }
            return out
        }

        /// Every character a password may have. With nothing said, the usual ones.
        var all: Set<Character> { let s = required.reduce(allowed) { $0.union($1) }; return s.isEmpty ? Set(StrongPassword.alphabet) : s }

        func allow(_ s: String) -> Bool {
            var longest = 0, now = 0, last: Character?
            for c in s { now = c == last ? now + 1 : 1; last = c; longest = Swift.max(longest, now) }
            return s.count >= min && s.count <= (max ?? .max) && longest <= (run ?? .max) && required.allSatisfy { !$0.isDisjoint(with: s) }
                && ((required.isEmpty && allowed.isEmpty) || all.isSuperset(of: s))
        }

        func make(maxLength: Int?) -> String {
            let most = [max, maxLength.flatMap { $0 > 0 ? $0 : nil }].compactMap { $0 }.min() ?? Swift.max(min, 20)
            let length = Swift.max(Swift.min(Swift.max(min, 20), most), 1), from = all.sorted()
            var s = ""
            for _ in 0..<10_000 {
                s = String((0..<length).map { _ in from[uniform(from.count)] })
                if allow(s) { return s }
            }
            return s   // rules that contradict each other
        }
    }

    /// A new password: four groups of five, or fewer groups when the field takes fewer characters
    /// (`maxLength`), down to a single unbroken run for fields that take under eleven.
    public static func make(maxLength: Int? = nil) -> String {
        var groups = 4
        if let m = maxLength, m > 0 {
            while groups > 1, groups * 6 - 1 > m { groups -= 1 }
            if groups == 1 { return run(length: min(max(m, 8), 20)) }
        }
        while true {
            let parts = (0..<groups).map { _ in String((0..<5).map { _ in alphabet[uniform(alphabet.count)] }) }
            let s = parts.joined(separator: String(separator))
            if mixed(s) { return s }
        }
    }

    static func run(length: Int) -> String {
        while true {
            let s = String((0..<length).map { _ in alphabet[uniform(alphabet.count)] })
            if mixed(s) { return s }
        }
    }

    static func mixed(_ s: String) -> Bool {
        s.contains(where: lower.contains) && s.contains(where: upper.contains) && s.contains(where: digits.contains)
    }

    /// A uniform index below `n` from SecRandomCopyBytes, rejecting the top of the range so no value is favoured.
    static func uniform(_ n: Int) -> Int {
        let limit = UInt32.max - UInt32.max % UInt32(n)
        while true {
            var r: UInt32 = 0
            let ok = withUnsafeMutableBytes(of: &r) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
            precondition(ok == errSecSuccess, "the secure random generator failed")
            if r < limit { return Int(r % UInt32(n)) }
        }
    }
}
