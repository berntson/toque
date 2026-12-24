import AppKit
import BrowserCore
import WebKit

// What sites keep on this Mac (cookies, storage, caches), for Settings › Websites, and whether Toque
// is the browser other apps open links in. Both only at the user's click, in the Settings window.

@MainActor
enum WebsiteData {
    /// The sites with data in the user's own store, by name; WebKit groups subdomains under their site.
    static func sites() async -> [String] {
        await Stores.main.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).map(\.displayName)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Removes all of one site's data, and it alone, from the kept session cookies too.
    static func remove(_ site: String) async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let mine = await Stores.main.dataRecords(ofTypes: types).filter { $0.displayName == site }
        await Stores.main.removeData(ofTypes: types, for: mine)
        await SessionCookies.save()
    }
}

@MainActor
enum DefaultBrowser {
    static var isToque: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
            .flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    /// Asks macOS, which asks the user.
    static func set(done: @escaping @MainActor () -> Void = {}) {
        Task {
            for scheme in ["http", "https"] where !isToque {
                try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
            }
            done()
        }
    }
}
