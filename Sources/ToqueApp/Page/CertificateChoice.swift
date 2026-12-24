import AppKit
import BrowserCore
import CryptoKit
import Security

// A site whose certificate this Mac doesn't trust, such as a printer's own web page, opens only if
// the user chose that exact certificate for that host and port. The sheet is AppKit's, in the user's own
// visible tab, so nothing a page or `toque` does can answer it; the list is a guiOnly setting.
enum CertificateChoice {
    private static let invalid: Set<Int> = [
        NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
    ]

    private static func fingerprint(_ trust: SecTrust) -> String? {
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    private static func entry(host: String, port: Int, fingerprint: String) -> String {
        "\(host.lowercased()):\(port) \(fingerprint)"
    }

    static func isChosen(_ trust: SecTrust, host: String, port: Int) -> Bool {
        let chosen = Settings.list("security.chosenCertificates")
        guard chosen.contains(where: { $0.hasPrefix("\(host.lowercased()):\(port) ") }),
              let print = fingerprint(trust) else { return false }
        return chosen.contains(entry(host: host, port: port, fingerprint: print))
    }

    /// After a page failed for its certificate, asks whether to open it anyway. `open` runs on yes.
    @MainActor static func offer(for error: NSError, url: URL, on window: NSWindow, open: @escaping () -> Void) {
        guard invalid.contains(error.code), let host = url.host, url.scheme == "https",
              let raw = error.userInfo[NSURLErrorFailingURLPeerTrustErrorKey],
              CFGetTypeID(raw as CFTypeRef) == SecTrustGetTypeID(),
              let print = fingerprint(raw as! SecTrust) else { return }
        let port = url.port ?? 443
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "This Mac doesn't trust \(host)'s certificate"
        alert.informativeText = "Someone could be posing as this site.\n\nSHA-256: \(print)"
        alert.addButton(withTitle: "Stay Here")
        alert.addButton(withTitle: "Continue")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertSecondButtonReturn else { return }
            MainActor.assumeIsolated {
                let list = Settings.list("security.chosenCertificates").filter { !$0.hasPrefix("\(host.lowercased()):\(port) ") }
                  + [entry(host: host, port: port, fingerprint: print)]
                _ = try? Settings.set("security.chosenCertificates", JSON.string(list, pretty: false), fromGUI: true)
                open()
            }
        }
    }
}
