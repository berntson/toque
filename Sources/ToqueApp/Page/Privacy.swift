import BrowserCore
import WebKit

// What pages can read about the user and this Mac, kept to what Safari tells them (docs/PRIVACY.md).
// Two levels: `safari`, as ordinary Safari on this Mac, and `private-safari`, as Safari's Private
// Browsing, whose protections WebKit keeps behind one private per-page call that Safari itself
// uses. Private windows always get `private-safari`; a site can be set to either.

enum Privacy {
    /// `_WKWebsiteNetworkConnectionIntegrityPolicy` bits (WKWebpagePreferencesPrivate.h) that make
    /// up Safari's Private Browsing set: what WebKit's own `_setNetworkConnectionIntegrityEnabled:`
    /// turns on. Enabled = BaselineProtections (scripts kept from cross-site `document.referrer`,
    /// known fingerprinting scripts kept from long-lived storage), EnhancedTelemetry =
    /// FingerprintingProtections (noise in canvas, audio and WebGL readback, the window's size as
    /// the screen), RequestValidation = EnhancedNetworkPrivacy, SanitizeLookalikeCharacters =
    /// LinkDecorationFiltering (Apple's list of click identifiers, fbclid, gclid…, removed from
    /// page addresses). The HTTPS bits are left to `preferredHTTPSNavigationPolicy`.
    static let privateSafari: UInt = 1 << 0 | 1 << 6 | 1 << 7 | 1 << 8
    /// FingerprintingProtections alone (bit 6): noise in canvas, audio and WebGL readback and the
    /// window's size as the screen, without the rest of Private Browsing's set (hopper#477).
    static let fingerprinting: UInt = 1 << 6

    /// The level for a page about to load on `host`: the site's own setting, else private-safari in
    /// a private window, else `privacy.level`.
    @MainActor
    static func level(host: String, isPrivate: Bool) -> String {
        if let v = Browser.shared.content.siteValue(host, "privacy") { return v }
        return isPrivate ? "private-safari" : Settings.string("privacy.level")
    }

    /// Whether a page on `host` gets WebKit's fingerprinting protection under the `safari` level:
    /// the site's own `fingerprinting`, else unless `privacy.level` is plain `safari`.
    @MainActor
    static func fingerprinting(host: String) -> Bool {
        if let v = Browser.shared.content.siteValue(host, "fingerprinting") { return v == "on" }
        return Settings.string("privacy.level") != "safari"
    }

    /// Whether a page on `host` sends Global Privacy Control: the site's own `gpc`, else the
    /// setting, off by default because Safari does not send it (hopper#908).
    @MainActor
    static func gpc(host: String) -> Bool {
        if let v = Browser.shared.content.siteValue(host, "gpc") { return v == "on" }
        return Settings.bool("privacy.globalPrivacyControl")
    }

    /// Sets the page's protections for `level`, keeping whatever else WebKit has put in the policy.
    static func apply(_ p: WKWebpagePreferences, level: String, fingerprinting fp: Bool = false) {
        let get = NSSelectorFromString("_networkConnectionIntegrityPolicy")
        let set = NSSelectorFromString("_setNetworkConnectionIntegrityPolicy:")
        guard p.responds(to: get), p.responds(to: set) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        let now = unsafeBitCast(p.method(for: get), to: Getter.self)(p, get)
        let want = level == "private-safari" ? now | privateSafari : (now & ~privateSafari) | (fp ? fingerprinting : 0)
        if want != now { unsafeBitCast(p.method(for: set), to: Setter.self)(p, set, want) }
    }

    /// Safari lets pages use only the fonts that come with macOS, never ones installed by the user
    /// (a font list is one of the strongest fingerprints); a WKWebView allows them unless told.
    static func hideUserFonts(_ c: WKWebViewConfiguration) {
        let sel = NSSelectorFromString("_setShouldAllowUserInstalledFonts:")
        guard c.preferences.responds(to: sel) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(c.preferences.method(for: sel), to: Setter.self)(c.preferences, sel, false)
    }
}
