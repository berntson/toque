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
