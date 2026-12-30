import BrowserCore
import CryptoKit
import Foundation
import Security

// The seal on the file of session cookies: whoever holds those cookies is signed in as the user, and
// programs that steal sign-ins copy such files (hopper#2578). The file is one AES-GCM box (CryptoKit's
// combined form: nonce, text, tag) around the JSON SessionCookies writes; its key is an item in the
// login keychain, which macOS gives to no app but this one without asking the user. That goes by the
// app's signature, so a copy built without a certificate can't read the last build's key: it, and a Mac
// whose keychain is locked, gets no key, and the caller keeps the plain file (readable only by the user).
//
// A scratch instance keeps its key in its own folder, or each test would leave an item in the
// keychain; TOQUE_TEST_KEYCHAIN=1 has it use the keychain after all.

enum CookieSeal {
    static let service = "\(Brand.name) Cookies"
    private static var account: String { Paths.isScratch ? "scratch:" + Paths.home.standardizedFileURL.path : Brand.bundleID }
    private static var scratchFile: URL? {
        Paths.isScratch && ProcessInfo.processInfo.environment["\(Brand.env)_TEST_KEYCHAIN"] != "1" ? Paths.home.appendingPathComponent("cookies.key") : nil
    }
    /// Looked up once a run; nil inside: there is none to be had.
    private static let key: SymmetricKey? = {
        do { return SymmetricKey(data: try scratchFile.map(fromFile) ?? fromKeychain()) }
        catch { NSLog("Toque: session cookies stay in a plain file: %@", "\(error)"); return nil }
    }()

    static func seal(_ d: Data) -> Data? { key.flatMap { try? AES.GCM.seal(d, using: $0).combined } }
    static func open(_ d: Data) -> Data? {
        guard let key, let box = try? AES.GCM.SealedBox(combined: d) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    private static func fresh() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private static func fromFile(_ f: URL) throws -> Data {
        if let d = try? Data(contentsOf: f), d.count == 32 { return d }
        let d = fresh()
        Paths.ensure()
        guard FileManager.default.createFile(atPath: f.path, contents: d, attributes: [.posixPermissions: 0o600]) else { throw CoreError("no key file") }
        return d
    }

    private static func fromKeychain() throws -> Data {
        // The browser starts hidden for Claude and for the keep-alive job: a question from the keychain
        // then would hold it up with nobody there to answer.
        var could: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&could)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(could.boolValue) }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        var out: CFTypeRef?
        let s = SecItemCopyMatching(item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out)
        if s == errSecSuccess, let d = out as? Data, d.count == 32 { return d }
        guard s == errSecItemNotFound else { throw failed(s) }
        let d = fresh(), a = SecItemAdd(item.merging([kSecValueData as String: d, kSecAttrLabel as String: service]) { $1 } as CFDictionary, nil)
        guard a == errSecSuccess else { throw failed(a) }
        return d
    }

    private static func failed(_ s: OSStatus) -> CoreError {
        CoreError("the keychain said no: \(SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)")")
    }
}
