import BrowserCore
import SafariServices

// The app's half of the Safari extension: which boxes to hide and which scriptlets to run on a page,
// looked up in the site rules the app converted.

final class Handler: NSObject, NSExtensionRequestHandling {
    private static let rules = SiteRules(file: Blocklists.siteRules)

    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        let reply = NSExtensionItem()
        reply.userInfo = [SFExtensionMessageKey: Self.answer(message ?? [:])]
        context.completeRequest(returningItems: [reply])
    }

    static func answer(_ m: [String: Any]) -> [String: Any] {
        guard let raw = m["url"] as? String, let url = URL(string: raw), let rules else { return [:] }
        let top = (m["top"] as? String).flatMap(URL.init)
        let s = (try? Data(contentsOf: Paths.cache.appendingPathComponent("safari.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        guard s["cosmetic"] as? Bool ?? true else { return [:] }
        // The nearest site with a choice of its own decides, as in the app.
        func chosen(_ sites: String, _ setting: String) -> Bool {
            var host = Store.siteHost((top ?? url).host()?.lowercased() ?? "")
            let own = s[sites] as? [String: String] ?? [:]
            while !host.isEmpty {
                if let v = own[host] { return v == "on" }
                guard let dot = host.firstIndex(of: ".") else { break }
                host = String(host[host.index(after: dot)...])
            }
            return s[setting] as? Bool ?? true
        }
        guard chosen("sites", "enabled") else { return [:] }
        let p = rules.page(url, top: top, whole: chosen("paywallSites", "paywalls"))
        return p.isEmpty ? [:] : ["hide": p.hide, "css": p.css, "smart": p.smart, "gaps": p.gaps, "whole": p.whole, "calls": Scriptlets.standard.calls(p.scriptlets)]
    }
}
