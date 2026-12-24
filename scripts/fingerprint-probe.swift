// Fingerprinting check (hopper#476): loads test/fingerprint.html (served over http, e.g.
// `python3 -m http.server 8765` in test/) in a plain WKWebView with each value of WebKit's private
// _networkConnectionIntegrityPolicy, and prints what the page can read: canvas pixels changed from
// a solid fill, a canvas hash, an audio render sum, screen size, cores. Noise shows as changed
// pixels and a hash and audio sum that differ from run to run.
//   swiftc -O scripts/fingerprint-probe.swift -o /tmp/fp && /tmp/fp http://localhost:8765/fingerprint.html
// In Toque itself: `toque open http://localhost:8765/fingerprint.html && toque eval "window.fp()"`.
import AppKit
import WebKit

final class D: NSObject, WKNavigationDelegate {
    var policy = 0
    var done: (() -> Void)?
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences p: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let sel = NSSelectorFromString("_setNetworkConnectionIntegrityPolicy:")
        typealias Fn = @convention(c) (AnyObject, Selector, UInt) -> Void
        if p.responds(to: sel) { unsafeBitCast(p.method(for: sel), to: Fn.self)(p, sel, UInt(policy)) }
        decisionHandler(.allow, p)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { done?() }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let policies: [(String, Int)] = [("none", 0), ("enabled", 1), ("bit6 EnhancedTelemetry", 1 | 64), ("bit7 RequestValidation", 1 | 128), ("bit8 Sanitize", 1 | 256), ("bits 0,6,7,8", 1 | 64 | 128 | 256), ("bit6 alone", 64)]
let d = D()
var i = 0
func next() {
    guard i < policies.count else { exit(0) }
    let (name, p) = policies[i]; i += 1
    let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent()
    let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
    let win = NSWindow(contentRect: w.frame, styleMask: [.borderless], backing: .buffered, defer: false); win.contentView = w
    d.policy = p
    w.navigationDelegate = d
    d.done = {
        w.callAsyncJavaScript("return await window.fp()", arguments: [:], in: nil, in: .page) { r in
            switch r { case .success(let v): print("\(name.padding(toLength: 24, withPad: " ", startingAt: 0)) \(v ?? "nil")")
                       case .failure(let e): print("\(name): \(e)") }
            _ = win; next()
        }
    }
    w.load(URLRequest(url: URL(string: CommandLine.arguments[1])!))
}
DispatchQueue.main.async { next() }
app.run()
