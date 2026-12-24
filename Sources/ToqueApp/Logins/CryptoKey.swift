import Foundation
import Security
import WebKit
import BrowserCore

// The key WebKit uses to wrap the WebCrypto keys sites keep in IndexedDB. Left to itself, WebKit
// keeps it in the login keychain, and the keychain grants access by the exact build (the local
// signing identity has no team ID), so every rebuild asked for the keychain password. Toque keeps
// the key in its data folder instead (owner-only) and hands it over through WebKit's private
// navigation delegate method. The first run moves WebKit's keychain key across, once, so keys
// sites saved earlier still open; a scratch TOQUE_HOME gets a fresh key and never touches it.

enum CryptoKey {
    private static var file: URL { Paths.home.appendingPathComponent("webcrypto.key") }
    private static let size = 16
    private static var cached: Data?

    static var key: Data? {
        if let cached { return cached }
        if let d = try? Data(contentsOf: file), d.count == size { cached = d; return d }
        let isDefaultHome = (ProcessInfo.processInfo.environment["\(Brand.env)_HOME"] ?? "").isEmpty
        guard let d = (isDefaultHome ? fromKeychain() : nil) ?? fresh() else { return nil }
        Paths.ensure()
        guard FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return nil }
        cached = d
        return d
    }

    /// WebKit's own item: base64 of the raw key, account named after the bundle ID.
    private static func fromKeychain() -> Data? {
        var out: CFTypeRef?
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "com.apple.WebKit.WebCrypto.master+\(Brand.bundleID)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let raw = out as? Data else { return nil }
        if let d = Data(base64Encoded: raw), d.count == size { return d }
        return raw.count == size ? raw : nil
    }

    private static func fresh() -> Data? {
        var d = Data(count: size)
        let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, size, $0.baseAddress!) } == errSecSuccess
        return ok ? d : nil
    }
}

extension Tab {
    /// WKNavigationDelegatePrivate. Answering here keeps WebKit away from the keychain.
    @objc(_webCryptoMasterKeyForWebView:completionHandler:)
    func webCryptoMasterKey(_ webView: WKWebView, completionHandler: @escaping (Data?) -> Void) {
        completionHandler(CryptoKey.key)
    }
}
