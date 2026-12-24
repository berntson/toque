import AppKit
import BrowserCore
import WebKit

// The reader view (⇧⌘R), like Safari's: Mozilla's Readability (Resources/vendor/readability) finds
// the article, shown over the page in a closed shadow root, in a script world of its own. Esc or
// ⇧⌘R again puts the page back. Back and forward are untouched, since the page never changes.

@MainActor
enum Reader {
    static let world = WKContentWorld.world(name: "reader")
    private static let library: String = {
        let url = Bundle.main.resourceURL!.appendingPathComponent("vendor/readability/Readability.js")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    /// Opens or closes the reader on a tab. Returns "open", "closed" or "none" (no article found).
    @discardableResult
    static func toggle(_ t: Tab) async -> String {
        let dark = Browser.shared.content.darkOn(host: t.webView.url?.host()?.lowercased() ?? "", in: t)
        let r = try? await t.webView.callAsyncJavaScript(library + "\n" + PageScripts.reader, arguments: ["dark": dark], in: nil, contentWorld: world)
        let state = r as? String ?? "none"
        t.pageState.reader = state == "open"
        if state == "none" { NSSound.beep() }
        return state
    }

    static func isOpen(_ t: Tab) async -> Bool {
        (try? await t.webView.callAsyncJavaScript("return !!document.getElementById('__toque_reader')", arguments: [:], in: nil, contentWorld: world)) as? Bool == true
    }

    /// The tab's article text as the reader finds it (title first), or nil if it finds none.
    static func text(_ t: Tab) async -> String? {
        let js = "const a = new Readability(document.cloneNode(true), { charThreshold: 300 }).parse();\n"
            + "return a && a.textContent ? (a.title || document.title) + '\\n\\n' + a.textContent : null;"
        let r = try? await t.webView.callAsyncJavaScript(library + "\n" + js, arguments: [:], in: nil, contentWorld: world)
        guard let s = r as? String else { return nil }
        let text = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.count > 200 ? text : nil
    }
}
