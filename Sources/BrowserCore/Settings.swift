import Foundation

// settings.json (JSONC) holds only differences from the defaults below. One table drives the
// defaults, `toque settings docs`, the JSON schema and the settings window. Keys marked `guiOnly`
// guard the user's logins and can be changed only in the window, never by `toque`.

public struct SettingDef {
    /// `list(nil)` is any list of strings; `list(names)` a list drawn from those names.
    public enum Kind { case bool, number, text, choice([String]), list([String]?), keys }
    public let key: String
    public let kind: Kind
    public let fallback: Any
    public let summary: String
    public let guiOnly: Bool

    init(_ key: String, _ kind: Kind, _ fallback: Any, _ summary: String, guiOnly: Bool = false) {
        self.key = key; self.kind = kind; self.fallback = fallback; self.summary = summary; self.guiOnly = guiOnly
    }

    public var kindName: String {
        switch kind {
        case .bool: "boolean"
        case .number: "number"
        case .text: "string"
        case .choice(let c): c.joined(separator: " | ")
        case .list(let names): names.map { "list of: " + $0.joined(separator: " | ") } ?? "list of strings"
        case .keys: "object (command id → key, e.g. \"cmd+shift+k\")"
        }
    }

    public var docs: [String: Any] {
        var d: [String: Any] = ["key": key, "type": kindName, "default": fallback, "summary": summary, "guiOnly": guiOnly]
        if case .choice(let c) = kind { d["choices"] = c }
        if case .list(let names) = kind { d["list"] = names ?? [] }
        return d
    }
}

public enum Settings {
    public static let defs: [SettingDef] = [
        .init("startPage", .text, "browser://start", "Page for new windows and tabs: browser://start, about:blank or any address."),
        .init("start.style", .choice(["clock", "blank", "links"]), "clock",
              "What browser://start shows: a clock, the date and a line of text; nothing; or search, links and recent pages."),
        .init("start.background", .choice(["plain", "sky"]), "plain",
              "Behind browser://start: plain, or a quiet sky that follows the time of day."),
        .init("start.text", .choice(["greeting", "quote", "lines", "none"]), "greeting",
              "The line under the clock: a greeting, a short quotation, one of start.lines, or nothing."),
        .init("start.lines", .list(nil), [String](), "Your own lines for the start page; one is picked each time (with start.text lines)."),
        .init("start.name", .text, "", "A name for the greeting (\"Good morning, …\"); empty for none."),
        .init("start.opacity", .number, 70, "How solid browser://start is over the frosted desktop behind the window: 100 is solid, lower lets more show through (0–100)."),
        .init("toolbar", .list(toolbarItems), ["address"],
              "Toolbar items, left to right; those after address sit right of it. View > Customize Toolbar… changes it too."),
        .init("toolbar.safari", .list(safariToolbarItems), ["backforward", "flexible", "address", "flexible", "newtab", "overview", "lock"],
              "Toolbar items in the Safari look, left to right, with space and flexible (space) as Safari has them. View > Customize Toolbar… changes it too."),
        .init("look.style", .choice(["apple", "kanso", "claude", "terminal", "swiss", "book"]), "apple",
              "The look of the browser's own pages and address bar (App Kit's shared Themes). Apple is the closest to Safari."),
        .init("look.theme", .choice(["style", "kanso", "github", "solarized", "gruvbox", "nord", "tokyo-night", "catppuccin", "one",
                                     "claude", "apple", "swiss", "book"]), "style",
              "Colours: the style's own (style) or another theme's."),
        .init("look.window", .choice(["mac", "safari", "flat", "clear"]), "mac",
              "The window around the page: the Mac's own toolbar, Safari's, flat in the style's colours (Claude's when the style is Apple), or flat with Apple's translucency."),
        .init("look.appearance", .choice(["system", "light", "dark"]), "system", "Light, dark, or follow the Mac (the window and its pages)."),
        .init("look.hat", .choice(HatList.all.map(\.id)), "canada", "The hat on the app's icon in the Dock (`toque hats` shows them)."),
        .init("address.bar", .bool, true, "Show the address bar. Off: only the tabs, and ⌘L or ⌘O opens a box to type an address or search."),
        .init("address.full", .bool, false, "Show the whole address in the address bar, not just the site (as Safari's setting)."),
        .init("bookmarks.summarize", .bool, true,
              "Summarize a page when you bookmark it (⌘D), from its reader text, with Apple's on-device model; nothing leaves the Mac."),
        .init("session.restore", .bool, true, "Reopen the last windows and tabs when the app starts."),
        .init("session.keepSignIns", .bool, true,
              "Keep sign-ins that last only for the session (many single sign-on pages and library proxies) when the app quits, as if it never had."),
        .init("session.keepAlive", .list(nil), [String](),
              "Addresses asked now and then with your cookies, so sign-ins that end when idle stay alive (a library proxy, or any site). One per line: an address only signed-in people can open, optionally followed by a pattern that matches where a signed-out visit lands, and by options: every=6h (this site's interval), hours=8-22 (only then), mode=page (load it as a hidden page, scripts and all), also=URL (other pages to pick from). Never signs in."),
        .init("privacy.framedSignIns", .list(nil), [String](),
              "Sign-in services that may use their cookies in a frame inside another site, so web apps can renew a sign-in by themselves. One per line, `SERVICE under SITE` (login.example.com under app.example). WebKit otherwise keeps cookies from such frames, as Safari does; nothing changes for any other site."),
        .init("session.keepAliveMinutes", .number, 15, "Usual minutes between keep-alive requests to a site (5–120); each wait varies around it, and a site may set its own (every=)."),
        .init("session.keepAliveClosed", .bool, true,
              "Keep those sign-ins alive while the app is closed too: a background job (net.berntson.toque-keepalive) opens the app unseen every 15 minutes, asks what is due, and quits."),
        .init("search.engine", .choice(["google", "duckduckgo", "kagi", "bing", "ecosia", "startpage"]), "google",
              "Search engine for the address bar."),
        .init("search.suggestions", .bool, true,
              "Show the search engine's suggestions under the address bar as you type (Google, DuckDuckGo and Bing have them), as Safari does. What you type goes to the engine as you type it."),
        .init("search.keywords", .list(nil), [String](),
              "Keyword searches: \"KEY NAME URL\", one a line, where URL has %s for the words (\"w Wikipedia https://en.wikipedia.org/w/index.php?search=%s\"). Typing the key, a space and words in the address bar searches there. `toque keywords add` writes one."),
        .init("dark.mode", .choice(["system", "on", "off"]), "system",
              "Dark pages: follow the Mac's appearance, always, or never. Per-site overrides with `toque site HOST dark on|off`."),
        .init("dark.brightness", .number, 100, "Dark pages brightness (50–150)."),
        .init("dark.contrast", .number, 100, "Dark pages contrast (50–150)."),
        .init("dark.sepia", .number, 0, "Dark pages sepia (0–100)."),
        .init("blocking.enabled", .bool, true, "Block ads and trackers. Per-site overrides with `toque site HOST block off`."),
        .init("blocking.cosmetic", .bool, true, "Also hide ad boxes and run the in-page fixes (scriptlets)."),
        .init("blocking.annoyances", .bool, true, "Also hide cookie banners and other annoyances."),
        .init("blocking.paywalls", .bool, true, "Show the whole of an article the page has loaded but hides or covers, and use the site lists you have added for news sites' paywalls (`toque lists add`)."),
        .init("agents.ignoreFiles", .bool, true, "Keep files that sites write for AI agents (llms.txt, agents.txt and the like, at a site's top level) out of Claude's tabs; the user's own tabs open them. Per site: `toque site HOST agentfiles allow`."),
        .init("autoplay", .choice(["no-sound", "click", "allow"]), "no-sound",
              "Media autoplay: muted only, nothing until a click, or everything (for tabs opened after a change). Claude's hidden windows are always silent."),
        .init("downloads.folder", .text, "~/Downloads", "Where downloads go."),
        .init("downloads.ask", .bool, false, "Ask where to save each download."),
        .init("downloads.removeFromList", .choice(["day", "finished", "quit"]), "day",
              "When a finished download leaves the toolbar's list (the file stays; browser://downloads keeps the record): after a day, once it finishes, or when the app quits. The list holds at most 20."),
        .init("links.stripTracking", .bool, true, "Remove tracking parameters (utm_*, fbclid, gclid… from AdGuard's URL Tracking list and uBlock's privacy list) from pages you open."),
        .init("links.skipRedirects", .bool, true, "Go straight to the real address behind redirect links (google.com/url?q=…, l.facebook.com, Outlook safe links)."),
        .init("links.preferHTTPS", .bool, true, "Load the secure (https) version of a site when it has one, and ask before opening one that has only http (not for this Mac or the local network). Per site: `toque site HOST http allow`."),
        .init("privacy.separateSites", .bool, false, "Give each site inside a page a process of its own (WebKit's Site Isolation), so one that breaks in cannot read the page around it, and one that is stuck does not stop it. Works from the next start of Toque."),
        .init("privacy.stripTraceHeaders", .bool, true, "Drop error trackers' tracing headers (sentry-trace, baggage) from pages' fetch and XHR requests. They follow you across a site's servers, and on some sites they break the page: a server that refuses the extra check they cause (a CORS preflight) fails the request in every browser, as one site's form did (hopper#1981). From the next page load."),
        .init("privacy.blockMouseMoves", .bool, false, "Keep sites from following the mouse: pages are not told that it moves unless a button is held. Clicks, dragging and menus that open under the pointer still work; maps, charts and players that follow the pointer may not. Allow a site with `toque site HOST mousemoves allow`, or View › Let This Site Follow the Mouse (hopper#2516). From the next page load."),
        .init("privacy.globalPrivacyControl", .bool, false, "Send Global Privacy Control (Sec-GPC): tell sites not to sell or share your data (a legal opt-out in some places). Off, as Safari, which does not send it; on for a site with `toque site HOST gpc on` (hopper#908)."),
        .init("privacy.looksLike", .choice(["safari", "toque"]), "safari", "What Toque tells websites it is. safari: the Safari of this Mac, whose engine it shares, with the extras Safari gives pages. toque: the same engine under its own name, without them; a few sites may then refuse it. Per site: `toque site HOST safari full|plain|off`. The Mac only."),
        .init("privacy.level", .choice(["safari", "protected", "private-safari"]), "protected",
              "Fingerprinting protection: what pages can read about this Mac (docs/PRIVACY.md). safari: as ordinary Safari, none. protected: the same with WebKit's fingerprinting protection (noise in canvas, audio and WebGL readouts, new each session, and the window's size reported as the screen; hopper#477). private-safari: all of Safari's Private Browsing protections (also known trackers' link parameters removed, and scripts kept from cross-site referrers). Private windows always use private-safari. Per site: `toque site HOST privacy safari|private-safari` or `fingerprinting on|off`. From the next page load."),
        .init("privacy.privateSites", .choice(["forget", "remember"]), "forget",
              "What a private window does with page zoom, dark pages, content blocking and camera, microphone or location answers changed in it. forget: they last until the window closes. remember: they are kept for the site, as in other windows."),
        .init("page.zoom", .number, 100, "Page zoom for sites without their own, as a percentage (50–300). ⌘+ and ⌘- set a site's own."),
        .init("history.keep", .choice(["day", "week", "two-weeks", "month", "year", "forever"]), "forever",
              "How long visits stay in the history. Older ones go once a day, just after the daily backup, which still holds them; bookmarks, site settings and notes stay."),
        .init("sync.icloud", .bool, false,
              "Keep bookmarks, history, open tabs, blocking rules, and choices about sites and searching the same on your Macs and iPhones, through your own iCloud (docs/SYNC.md). Never cookies, logins, private windows or Claude's browsing. Only a copy signed for iCloud has it."),
        .init("history.text", .bool, false,
              "Keep the text of pages you read, so history can be searched by what they said. It stays on this Mac, in a file of its own that no backup of Toque's holds, for a year or until the page leaves the history. Never kept: private windows, Claude's browsing, pages with a password field, pages a site marks not to be stored (banks and mail do), and sites set to never (toque site HOST text never)."),
        .init("logins.messageCodes", .bool, true, "When a page asks for a code sent by email or text, clicking the field offers it. Needs a bolt-on that can read your messages (docs/BOLT-ONS.md); without one, nothing happens.", guiOnly: true),
        .init("logins.suggest", .bool, true, "Clicking a login field shows the saved logins for that site; picking one asks Touch ID and fills the form.", guiOnly: true),
        .init("logins.oneClick", .bool, true,
              "One-click sign-in: on a site with one saved login, clicking a login field asks Touch ID at once, then fills and signs in. With several, the login you pick signs in.", guiOnly: true),
        .init("logins.fillOnLoad", .bool, true,
              "Sign-in pages come up filled: an ordinary login page with a saved login shows the username at once, and the password goes in at your first click or key on the page, never sent. Locked, your visible tab asks Touch ID once.", guiOnly: true),
        .init("security.chosenCertificates", .list(nil), [String](),
              "Sites you chose to open despite a certificate this Mac doesn't trust. Each entry holds one exact certificate (host:port, then its SHA-256), so a changed certificate is refused again.", guiOnly: true),
        .init("logins.autoSignIn", .list(nil), [String](),
              "Sites that sign in by themselves: when one of these exact hosts shows its login page, in your tabs or Claude's, its one saved login is filled and sent at once (Touch ID first unless your logins are unlocked).", guiOnly: true),
        .init("logins.strongPasswords", .bool, true, "Clicking a field for a new password (a sign-up) offers a strong password, saved in your password manager before it is filled in.", guiOnly: true),
        .init("logins.passkeys", .bool, true, "Sites that offer passkeys can save one in your password manager and sign in with it: a click to confirm, and Touch ID unless your logins are unlocked. Off, sites see no passkey support.", guiOnly: true),
        .init("logins.offerToSave", .bool, true, "After you sign in with a login the browser does not know (or a new password), offer to save it.", guiOnly: true),
        .init("drive.ghost", .bool, false,
              "Treat every site without its own ghost setting as `ghost act`: before Claude clicks or types in one of its hidden windows, keep that window on screen but invisible, so the page draws its menus and pop-ups. Off (the default), windows stay hidden unless the site's setting says otherwise (`toque site HOST ghost act|always`)."),
        .init("drive.ghostWhileLocked", .bool, true,
              "Claude's ghost windows keep working while the Mac is locked: the app stays out of App Nap while one is on screen (so its timers and animation frames run at full rate), and while the Mac's screen is locked the ghost Claude acted in last also has the focus. Hidden windows stay hidden."),
        .init("drive.human", .bool, false,
              "Claude moves the pointer, scrolls and types gradually instead of all at once (slower). Per command: --human, --no-human."),
        .init("drive.humanSpeed", .number, 1, "The pace of `drive.human`: 2 is twice as fast, 0.5 half as fast (0.25–4)."),
        .init("updates.check", .bool, true, "Once a day, ask GitHub whether there is a newer Toque, and say so on the start page and in the Toque menu. Only a downloaded copy asks; nothing about you is sent, and nothing is installed by itself."),
        .init("developer.network", .bool, false,
              "Keep a log of every request in each tab for `toque network` and `wait --idle` (uses a private WebKit interface; for fixing pages)."),
        .init("keys", .keys, [String: String](), "Key overrides by command id (see `toque commands`)."),
    ]

    /// The toolbar's items (`toolbar`): the address bar is always there.
    public static let toolbarItems = ["back", "forward", "reload", "address", "bookmark", "key", "dark", "shield"]
    /// What the Safari look's toolbar can hold: Safari's own items, ours, and spaces.
    public static let safariToolbarItems = ["backforward", "back", "forward", "reload", "address", "bookmark", "bookmarks", "history", "start", "share",
                                            "print", "zoom", "newtab", "overview", "key", "dark", "shield", "lock", "space", "flexible"]

    public static func def(_ key: String) -> SettingDef? { defs.first { $0.key == key } }
    public static func list(_ key: String) -> [String] { get(key) as? [String] ?? [] }

    /// The differences stored in settings.json.
    public static func overrides() throws -> [String: Any] {
        try cache.value(Paths.settings) { data in
            guard let text = data.map({ String(decoding: $0, as: UTF8.self) }), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return [:] }
            guard let obj = try JSON.parseC(text) as? [String: Any] else { throw CoreError("settings.json is not an object") }
            return obj
        }
    }
    private static let cache = FileCache<[String: Any]>()

    /// Every setting with its effective value.
    public static func all() -> [String: Any] {
        let o = (try? overrides()) ?? [:]
        var out: [String: Any] = [:]
        for d in defs { out[d.key] = o[d.key] ?? d.fallback }
        return out
    }

    public static func get(_ key: String) -> Any? { def(key).map { (try? overrides())?[key] ?? $0.fallback } }
    public static func bool(_ key: String) -> Bool { get(key) as? Bool ?? false }
    public static func string(_ key: String) -> String { get(key) as? String ?? "" }
    public static func number(_ key: String) -> Double { (get(key) as? NSNumber)?.doubleValue ?? 0 }

    /// Validates and stores a value given as text (`true`, `42`, `dark`), or removes it with nil.
    public static func set(_ key: String, _ raw: String?, fromGUI: Bool = false) throws -> Any? {
        guard let d = def(key) else { throw CoreError("no setting \(key); see `\(Brand.cli) settings docs`") }
        if d.guiOnly && !fromGUI { throw CoreError("\(key) can be changed only in the settings window") }
        var o = try overrides()
        guard let raw else {
            o.removeValue(forKey: key)
            try write(o, changed: key)
            return nil
        }
        let value: Any
        switch d.kind {
        case .bool:
            guard let b = ["true": true, "false": false, "on": true, "off": false, "yes": true, "no": false][raw.lowercased()]
            else { throw CoreError("\(key) is true or false") }
            value = b
        case .number:
            guard let n = Double(raw) else { throw CoreError("\(key) is a number") }
            value = n
        case .text, .choice:
            value = raw
        case .list(let names):
            // A JSON array, or plain text: one item per line (names may also be split by commas or spaces).
            var items: [String]
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                guard let arr = try? JSON.parseC(raw) as? [String] else { throw CoreError("\(key) is a JSON array of strings") }
                items = arr
            } else {
                let separators: CharacterSet = names == nil ? .newlines : CharacterSet(charactersIn: ", ").union(.newlines)
                items = raw.components(separatedBy: separators)
            }
            items = items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            value = items
        case .keys:
            guard let obj = try? JSON.parseC(raw) as? [String: Any] else { throw CoreError("keys is a JSON object of id → key") }
            value = obj
        }
        if let problem = check(d, value) { throw CoreError("\(key): \(problem)") }
        if JSON.string(value, pretty: false) == JSON.string(d.fallback, pretty: false) {
            o.removeValue(forKey: key)
        } else {
            o[key] = value
        }
        try write(o, changed: key)
        return value
    }

    /// Writes one changed key into the file's own text, so comments and layout stay; the whole file
    /// when it is new, or when the text can't be edited to say the same.
    private static func write(_ o: [String: Any], changed key: String) throws {
        Paths.ensure()
        if let text = try? String(contentsOf: Paths.settings, encoding: .utf8), let new = JSON.edit(text, key: key, to: o[key]),
           let back = try? JSON.parseC(new) as? [String: Any], JSON.string(back, pretty: false) == JSON.string(o, pretty: false) {
            try new.write(to: Paths.settings, atomically: true, encoding: .utf8)
            return
        }
        let header = "// \(Brand.name) settings: only differences from the defaults. `\(Brand.cli) settings docs` lists them.\n"
        try (header + JSON.string(o) + "\n").write(to: Paths.settings, atomically: true, encoding: .utf8)
    }

    // MARK: The settings window

    /// Where a setting sits in the settings window (App Kit's prefs part, from the schema): its
    /// category and group, a short title, names for its choices and more words that find it.
    struct Place {
        let category: String, group: String, title: String
        var labels: [String]? = nil
        var keywords: [String] = []
        var range: (Double, Double, Double)? = nil   // minimum, maximum, step
    }

    static let places: [String: Place] = [
        "session.restore": .init(category: "General", group: "Starting", title: "Reopen windows and tabs", keywords: ["restore", "session", "launch"]),
        "session.keepSignIns": .init(category: "Privacy", group: "Sign-ins", title: "Keep session sign-ins when quitting", keywords: ["cookies", "login", "session", "library"]),
        "session.keepAlive": .init(category: "Advanced", group: "Sign-ins", title: "Keep these sign-ins from going idle", keywords: ["keep alive", "ezproxy", "library", "proxy", "timeout"]),
        "privacy.framedSignIns": .init(category: "Advanced", group: "Sign-ins", title: "Let these sign-ins renew inside other sites", keywords: ["third-party cookies", "cross-site", "microsoft", "teams", "frame", "iframe"]),
        "session.keepAliveClosed": .init(category: "Advanced", group: "Sign-ins", title: "Keep them alive while the app is closed", keywords: ["keep alive", "background", "launchd", "helper"]),
        "session.keepAliveMinutes": .init(category: "Advanced", group: "Sign-ins", title: "Minutes between keep-alive requests", keywords: ["keep alive", "interval"], range: (5, 120, 5)),
        "search.engine": .init(category: "General", group: "Address bar", title: "Search engine",
                               labels: ["Google", "DuckDuckGo", "Kagi", "Bing", "Ecosia", "Startpage"], keywords: ["search", "query"]),
        "search.suggestions": .init(category: "General", group: "Address bar", title: "Search engine suggestions", keywords: ["suggest", "autocomplete", "google", "complete"]),
        "search.keywords": .init(category: "General", group: "Address bar", title: "Keyword searches", keywords: ["keyword", "shortcut", "search", "bang", "site search"]),
        "address.bar": .init(category: "General", group: "Address bar", title: "Show the address bar", keywords: ["toolbar", "hide", "tabs only", "minimal", "compact"]),
        "address.full": .init(category: "General", group: "Address bar", title: "Show the whole address", keywords: ["url", "full", "domain"]),
        "toolbar": .init(category: "Appearance", group: "Toolbar", title: "Toolbar buttons", keywords: ["buttons", "items", "customize"]),
        "toolbar.safari": .init(category: "Appearance", group: "Toolbar", title: "Toolbar buttons", keywords: ["buttons", "items", "customize", "safari"]),
        "look.style": .init(category: "Appearance", group: "Look", title: "Style",
                            labels: ["Apple", "Kanso", "Claude", "Terminal", "Swiss", "Book"], keywords: ["theme", "design", "font"]),
        "look.theme": .init(category: "Appearance", group: "Look", title: "Colours",
                            labels: ["The style's own", "Kanso", "GitHub", "Solarized", "Gruvbox", "Nord", "Tokyo Night", "Catppuccin", "One",
                                     "Claude", "Apple", "Swiss", "Book"], keywords: ["color", "theme", "palette"]),
        "look.window": .init(category: "Appearance", group: "Look", title: "Window",
                             labels: ["Mac", "Safari", "Flat", "Clear"], keywords: ["toolbar", "chrome", "safari", "flat", "glass", "translucent", "claude"]),
        "look.appearance": .init(category: "Appearance", group: "Look", title: "Light or dark",
                                 labels: ["Follow the Mac", "Light", "Dark"], keywords: ["dark mode", "night", "appearance"]),
        "look.hat": .init(category: "Appearance", group: "Icon", title: "Hat on the app icon",
                          labels: HatList.all.map(\.label), keywords: ["icon", "dock", "toque", "hat", "logo"]),
        "startPage": .init(category: "New Tabs", group: "New tabs", title: "New tab page", keywords: ["home", "homepage", "blank"]),
        "start.style": .init(category: "New Tabs", group: "Start page", title: "The start page shows",
                             labels: ["Clock", "Nothing", "Links"], keywords: ["clock", "blank", "empty"]),
        "start.background": .init(category: "New Tabs", group: "Start page", title: "Background", labels: ["Plain", "Sky"], keywords: ["wallpaper", "zen"]),
        "start.text": .init(category: "New Tabs", group: "Start page", title: "Line under the clock",
                            labels: ["A greeting", "A quotation", "One of my lines", "Nothing"], keywords: ["quote", "greeting", "text"]),
        "start.name": .init(category: "New Tabs", group: "Start page", title: "Name in the greeting", keywords: ["greeting"]),
        "start.lines": .init(category: "New Tabs", group: "Start page", title: "My lines", keywords: ["quotes", "text"]),
        "start.opacity": .init(category: "New Tabs", group: "Start page", title: "Opacity", keywords: ["transparent", "translucent", "see-through", "glass"], range: (0, 100, 5)),
        "dark.mode": .init(category: "Pages", group: "Dark pages", title: "Dark pages",
                           labels: ["Follow the Mac", "Always", "Never"], keywords: ["night", "invert", "dark reader"]),
        "dark.brightness": .init(category: "Pages", group: "Dark pages", title: "Brightness", keywords: ["dark"], range: (50, 150, 5)),
        "dark.contrast": .init(category: "Pages", group: "Dark pages", title: "Contrast", keywords: ["dark"], range: (50, 150, 5)),
        "dark.sepia": .init(category: "Pages", group: "Dark pages", title: "Sepia", keywords: ["dark", "warm"], range: (0, 100, 5)),
        "autoplay": .init(category: "Pages", group: "Media", title: "Autoplay",
                          labels: ["Muted only", "After a click", "Always"], keywords: ["video", "sound", "audio"]),
        "blocking.enabled": .init(category: "Privacy", group: "Blocking", title: "Block ads and trackers", keywords: ["adblock", "ads"]),
        "blocking.cosmetic": .init(category: "Privacy", group: "Blocking", title: "Hide ad boxes and fix pages", keywords: ["cosmetic", "scriptlets"]),
        "blocking.annoyances": .init(category: "Privacy", group: "Blocking", title: "Hide cookie banners and pop-ups", keywords: ["consent", "gdpr", "annoyances"]),
        "blocking.paywalls": .init(category: "Privacy", group: "Blocking", title: "Block paywalls", keywords: ["paywall", "news", "articles"]),
        "links.stripTracking": .init(category: "Privacy", group: "Links", title: "Remove tracking from links", keywords: ["utm", "fbclid", "tracking", "parameters"]),
        "links.skipRedirects": .init(category: "Privacy", group: "Links", title: "Skip redirect links", keywords: ["redirect", "outlook", "safelinks", "google", "wrapper"]),
        "links.preferHTTPS": .init(category: "Privacy", group: "Links", title: "Prefer secure connections (https)", keywords: ["https", "ssl", "secure", "upgrade"]),
        "privacy.separateSites": .init(category: "Privacy", group: "Security", title: "Keep the sites inside a page apart", keywords: ["site isolation", "process", "iframe", "security", "sandbox"]),
        "privacy.stripTraceHeaders": .init(category: "Advanced", group: "Pages", title: "Drop error trackers' tracing headers", keywords: ["sentry", "baggage", "tracing", "cors"]),
        "privacy.blockMouseMoves": .init(category: "Privacy", group: "Tracking", title: "Keep sites from following the mouse", keywords: ["mouse", "movement", "pointer", "session replay", "recording"]),
        "privacy.globalPrivacyControl": .init(category: "Privacy", group: "Tracking", title: "Ask sites not to sell or share your data", keywords: ["gpc", "global privacy control", "do not track", "dnt"]),
        "privacy.level": .init(category: "Privacy", group: "Tracking", title: "Fingerprinting protection",
                               labels: ["Off", "Standard", "Strict"], keywords: ["fingerprint", "canvas", "noise", "private browsing", "advanced tracking", "screen size", "audio"]),
        "privacy.privateSites": .init(category: "Privacy", group: "Private windows", title: "Site settings changed in a private window",
                                      labels: ["Forget when it closes", "Remember"], keywords: ["private browsing", "incognito", "zoom", "dark", "blocking", "permission", "camera", "microphone", "location"]),
        "privacy.looksLike": .init(category: "Websites", group: "All websites", title: "Look to websites like", labels: ["Safari", "Toque"], keywords: ["user agent", "identity", "browser name", "compatibility"]),
        "page.zoom": .init(category: "Websites", group: "All websites", title: "Page zoom", keywords: ["text size", "bigger", "larger", "magnify"], range: (50, 300, 10)),
        "history.keep": .init(category: "General", group: "History", title: "Keep history for",
                              labels: ["A day", "A week", "Two weeks", "A month", "A year", "Forever"], keywords: ["remove", "delete", "clear", "forget", "old"]),
        "sync.icloud": .init(category: "General", group: "iCloud", title: "Sync with your other devices", keywords: ["sync", "icloud", "iphone", "devices", "bookmarks", "history", "tabs"]),
        "history.text": .init(category: "General", group: "History", title: "Search the text of pages you read", keywords: ["full text", "find", "search", "words", "remember", "content"]),
        "logins.messageCodes": .init(category: "Logins", group: "Filling", title: "Offer codes from email and texts", keywords: ["verification", "two-factor", "2fa", "one-time", "sms", "message", "otp"]),
        "bookmarks.summarize": .init(category: "General", group: "Bookmarks", title: "Summarize new bookmarks", keywords: ["summary", "apple intelligence"]),
        "agents.ignoreFiles": .init(category: "Advanced", group: "Claude", title: "Ignore files sites write for AI agents", keywords: ["llms.txt", "agents.txt", "agents.md", "prompt injection", "instructions", "claude", "block"]),
        "drive.human": .init(category: "Advanced", group: "Claude", title: "Claude clicks and types gradually", keywords: ["human", "slow", "mouse", "claude"]),
        "drive.humanSpeed": .init(category: "Advanced", group: "Claude", title: "Pace", keywords: ["human", "speed", "claude"], range: (0.25, 4, 0.25)),
        "downloads.folder": .init(category: "Downloads", group: "Downloads", title: "Download folder", keywords: ["save", "location"]),
        "downloads.ask": .init(category: "Downloads", group: "Downloads", title: "Ask where to save each download", keywords: ["save"]),
        "downloads.removeFromList": .init(category: "Downloads", group: "Downloads", title: "Remove from the list",
                                          labels: ["After a day", "Once finished", "When Toque quits"], keywords: ["clear", "list", "history"]),
        "logins.suggest": .init(category: "Logins", group: "Filling", title: "Suggest saved logins in login fields", keywords: ["password", "autofill", "fill"]),
        "logins.oneClick": .init(category: "Logins", group: "Filling", title: "Sign in with one click", keywords: ["password", "autofill", "submit", "touch id"]),
        "logins.fillOnLoad": .init(category: "Logins", group: "Filling", title: "Fill sign-in pages when they open", keywords: ["password", "autofill", "fill", "touch id"]),
        "security.chosenCertificates": .init(category: "Privacy", group: "Certificates", title: "Certificates you chose to trust", keywords: ["certificate", "self-signed", "tls", "https", "invalid"]),
        "logins.autoSignIn": .init(category: "Logins", group: "Filling", title: "Sign in automatically on these sites", keywords: ["password", "auto", "automatic", "submit", "login"]),
        "logins.strongPasswords": .init(category: "Logins", group: "Filling", title: "Suggest strong passwords for new accounts", keywords: ["password", "generate", "generator", "strong", "sign up", "new"]),
        "logins.passkeys": .init(category: "Logins", group: "Filling", title: "Use passkeys", keywords: ["passkey", "webauthn", "fido", "security key", "sign in"]),
        "logins.offerToSave": .init(category: "Logins", group: "Filling", title: "Offer to save new passwords", keywords: ["password", "save", "remember"]),
        "keys": .init(category: "Keyboard", group: "", title: "Keyboard shortcuts"),
        "drive.ghostWhileLocked": .init(category: "Advanced", group: "Claude", title: "Keep Claude's ghost windows awake and focused while the Mac is locked",
                                        keywords: ["ghost", "locked", "lock", "focus", "app nap", "throttle", "claude", "visible"]),
        "drive.ghost": .init(category: "Advanced", group: "Claude", title: "Let Claude's hidden pages draw while it works in them, on every site",
                             keywords: ["ghost", "hidden", "animation", "claude", "visible"]),
        "updates.check": .init(category: "General", group: "Updates", title: "Say when there is a new version", keywords: ["update", "version", "download", "upgrade"]),
        "developer.network": .init(category: "Advanced", group: "Developer", title: "Keep a network log for Claude",
                                   keywords: ["requests", "network", "debug", "inspector", "developer"]),
    ]

    /// The window's categories, in order (icons: the prefs part's standard ones, else Toque's own).
    /// No descriptions: the window is titles and controls (INTERFACE W6). A setting's summary is for
    /// `toque settings docs` and the JSON schema; the refreshed prefs part does not print it.
    static let categories: [[String: Any]] = [
        ["id": "General"],
        ["id": "Appearance"],
        ["id": "New Tabs", "title": "New Tabs", "icon": "newtab"],
        ["id": "Pages", "icon": "pages"],
        ["id": "Websites", "icon": "websites"],
        ["id": "Privacy", "icon": "privacy"],
        ["id": "Downloads", "icon": "downloads"],
        ["id": "Logins", "icon": "logins"],
        ["id": "Extensions", "icon": "extensions"],
        ["id": "Keyboard"],
        ["id": "Advanced"],
    ]

    /// The toolbar setting the window look in use does not read: left out of the settings window.
    static var otherToolbar: String { string("look.window") == "safari" ? "toolbar" : "toolbar.safari" }

    /// `history.keep` in days; nil for ever.
    public static var historyDays: Double? {
        ["day": 1, "week": 7, "two-weeks": 14, "month": 31, "year": 366][string("history.keep")]
    }

    public static var schema: [String: Any] {
        var props: [String: Any] = ["$schema": ["type": "string", "x-internal": true]]
        for (i, d) in defs.enumerated() {
            var p: [String: Any] = ["description": d.summary, "default": d.fallback, "x-order": i * 10]
            switch d.kind {
            case .bool: p["type"] = "boolean"
            case .number: p["type"] = "number"
            case .text: p["type"] = "string"
            case .choice(let c): p["type"] = "string"; p["enum"] = c
            case .list(let names): p["type"] = "array"; p["items"] = names.map { ["type": "string", "enum": $0] } ?? ["type": "string"]
            case .keys:
                p["type"] = "object"; p["x-control"] = "keys"
                p["additionalProperties"] = ["anyOf": [["type": "string"], ["type": "array", "items": ["type": "string"]]]]
            }
            if d.key == otherToolbar || (d.key == "sync.icloud" && !Sync.isAvailable) { p["x-hidden"] = true }
            if let place = places[d.key] {
                p["title"] = place.title
                p["x-category"] = place.category
                if !place.group.isEmpty { p["x-group"] = place.group }
                if let labels = place.labels { p["x-labels"] = labels }
                if !place.keywords.isEmpty { p["x-keywords"] = place.keywords }
                if let (lo, hi, step) = place.range { p["minimum"] = lo; p["maximum"] = hi; p["x-step"] = step }
            }
            props[d.key] = p
        }
        return ["$schema": "http://json-schema.org/draft-07/schema#", "title": "\(Brand.name) settings",
                "type": "object", "properties": props, "additionalProperties": false, "x-categories": categories]
    }

    /// The schema beside settings.json (its "$schema" points here).
    public static var schemaFile: URL { Paths.settings.deletingLastPathComponent().appendingPathComponent("settings.schema.json") }

    /// settings.json as the window edits it: its text and the text's hash (the base of a write).
    public static func file() -> [String: Any] {
        try? (JSON.string(schema) + "\n").write(to: schemaFile, atomically: true, encoding: .utf8)
        let text = (try? String(contentsOf: Paths.settings, encoding: .utf8)) ?? ""
        return ["path": Paths.settings.path, "text": text, "sha": sha(text), "shared": [String: Any]()]
    }

    /// Writes settings.json's whole text, as the window edited it (comments and layout kept), when
    /// the file is still the one with hash BASE and every value fits. Login settings change only
    /// from the window (fromGUI).
    public static func writeFile(_ text: String, base: String?, fromGUI: Bool) throws {
        let now = (try? String(contentsOf: Paths.settings, encoding: .utf8)) ?? ""
        if let base, base != sha(now) { throw CoreError("settings.json changed meanwhile; read it again") }
        let parsed: [String: Any]
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parsed = [:] }
        else {
            guard let obj = try? JSON.parseC(text) as? [String: Any] else { throw CoreError("settings.json does not parse as a JSON object") }
            parsed = obj
        }
        let old = (try? overrides()) ?? [:]
        for (key, value) in parsed where key != "$schema" {
            guard let d = def(key) else { throw CoreError("no setting \(key)") }
            if let problem = check(d, value) { throw CoreError("\(key): \(problem)") }
        }
        for d in defs where d.guiOnly && !fromGUI {
            if JSON.string(parsed[d.key] ?? NSNull(), pretty: false) != JSON.string(old[d.key] ?? NSNull(), pretty: false) {
                throw CoreError("\(d.key) can be changed only in the settings window")
            }
        }
        Paths.ensure()
        try text.write(to: Paths.settings, atomically: true, encoding: .utf8)
    }

    /// Why VALUE does not fit setting D (nil when it does).
    static func check(_ d: SettingDef, _ value: Any) -> String? {
        let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        switch d.kind {
        case .bool: return isBool ? nil : "true or false"
        case .number:
            guard let n = value as? NSNumber, !isBool, n.doubleValue.isFinite else { return "a number" }
            if let (lo, hi, _) = places[d.key]?.range, n.doubleValue < lo || n.doubleValue > hi { return "from \(lo.formatted()) to \(hi.formatted())" }
            return nil
        case .text: return value is String ? nil : "text"
        case .choice(let c): return (value as? String).map(c.contains) == true ? nil : "one of \(c.joined(separator: ", "))"
        case .list(let names):
            guard let items = value as? [Any], items.allSatisfy({ $0 is String }) else { return "a list of text" }
            if let names, let bad = items.compactMap({ $0 as? String }).first(where: { !names.contains($0) }) { return "no item \(bad); choose from \(names.joined(separator: ", "))" }
            return nil
        case .keys:
            guard let obj = value as? [String: Any] else { return "an object of command id → key" }
            let ok = obj.values.allSatisfy { $0 is String || ($0 as? [Any])?.allSatisfy({ $0 is String }) == true }
            return ok ? nil : "each command's key is text, or a list of them"
        }
    }

    static func sha(_ text: String) -> String {
        // FNV-1a, 64 bits: enough to tell one version of the file from another.
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// One keyword search (`search.keywords`): the key typed before a space, the name shown in the
    /// suggestions, and an address with %s where the words go (hopper#469).
    public struct Keyword {
        public let key: String, name: String, url: String
        public var line: String { "\(key) \(name) \(url)" }
        public init(key: String, name: String, url: String) { self.key = key; self.name = name; self.url = url }
        /// "KEY NAME… URL", the address last; a missing name is the address's site.
        public init?(_ line: String) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2, let last = parts.last, last.contains("%s"), let u = URL(string: last.replacingOccurrences(of: "%s", with: "x")), u.host() != nil else { return nil }
            key = parts[0].lowercased()
            url = last
            name = parts.count > 2 ? parts[1..<(parts.count - 1)].joined(separator: " ") : (u.host()?.replacingOccurrences(of: "www.", with: "") ?? last)
        }
        public func address(for words: String) -> URL? {
            URL(string: url.replacingOccurrences(of: "%s", with: words.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#/"))) ?? words))
        }
    }

    /// A line of session.keepAlive: "URL [PATTERN] [OPTION=VALUE …]". PATTERN (a regular
    /// expression) matches the address a signed-out request lands on. Without one, signed out is
    /// landing on another site or on a sign-in page (a path segment login, signin, sso, saml, oauth,
    /// auth, cas). Options, in any order after the URL (a line with none is the old form):
    ///   every=90m | every=6h   this site's own interval (else session.keepAliveMinutes)
    ///   hours=8-22             ask only between those local hours (22-7 wraps past midnight)
    ///   mode=page              load the address in a hidden page of Toque's own, scripts and all
    ///   also=[N:]URL           another page a signed-in person opens there; one is picked per
    ///                          check, by weight N (default 1; the URL itself has weight=N, default 2)
    public struct KeepAliveEntry {
        public let url: URL, pattern: String?
        public var every: Double?, hours: (from: Int, to: Int)?, page = false, weight = 2.0
        public var also: [(url: URL, weight: Double)] = []
        public var line: String {
            var parts = [url.absoluteString]
            if let pattern { parts.append(pattern) }
            if let every { parts.append("every=" + (every.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(every / 60))h" : "\(Int(every))m")) }
            if let hours { parts.append("hours=\(hours.from)-\(hours.to)") }
            if page { parts.append("mode=page") }
            if weight != 2 { parts.append("weight=\(Self.num(weight))") }
            for a in also { parts.append("also=" + (a.weight == 1 ? "" : Self.num(a.weight) + ":") + a.url.absoluteString) }
            return parts.joined(separator: " ")
        }
        private static func num(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }
        private static let option = try! NSRegularExpression(pattern: "^(every|hours|mode|also|weight)=")

        public init?(_ line: String) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = parts.first, let u = Self.address(first) else { return nil }
            url = u
            var rest: [String] = []
            for p in parts.dropFirst() {
                guard Self.option.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)) != nil,
                      let eq = p.firstIndex(of: "=") else { rest.append(p); continue }
                let v = String(p[p.index(after: eq)...])
                switch p[..<eq] {
                case "every":
                    guard let m = Self.minutes(v) else { return nil }
                    every = m
                case "hours":
                    let h = v.split(separator: "-").compactMap { Int($0) }
                    guard h.count == 2, (0...24).contains(h[0]), (0...24).contains(h[1]), h[0] != h[1] else { return nil }
                    hours = (h[0], h[1])
                case "mode":
                    guard ["page", "request"].contains(v) else { return nil }
                    page = v == "page"
                case "weight":
                    guard let w = Double(v), w > 0 else { return nil }
                    weight = w
                default:   // also
                    var w = 1.0, text = v
                    if let colon = v.firstIndex(of: ":"), let n = Double(v[..<colon]), n > 0 { w = n; text = String(v[v.index(after: colon)...]) }
                    guard let a = Self.address(text, base: u) else { return nil }
                    also.append((a, w))
                }
            }
            if !rest.isEmpty {
                let p = rest.joined(separator: " ")
                guard (try? NSRegularExpression(pattern: p)) != nil else { return nil }
                pattern = p
            } else { pattern = nil }
        }

        /// A web address, "host/path" taken as https; with `base`, a path ("/orders") on its site.
        public static func address(_ text: String, base: URL? = nil) -> URL? {
            if let base, text.hasPrefix("/") { return URL(string: text, relativeTo: base)?.absoluteURL }
            let t = text.contains("://") ? text : "https://" + text
            guard let u = URL(string: t), let scheme = u.scheme, ["http", "https"].contains(scheme), u.host() != nil else { return nil }
            return u
        }
        /// "90", "90m", "6h", "1.5h" in minutes (at least 5).
        public static func minutes(_ v: String) -> Double? {
            let hours = v.hasSuffix("h"), body = v.hasSuffix("h") || v.hasSuffix("m") ? String(v.dropLast()) : v
            guard let n = Double(body), n > 0 else { return nil }
            return max(5, hours ? n * 60 : n)
        }

        /// Every page this entry may ask, the URL first.
        public var pages: [URL] { [url] + also.map(\.url) }
        /// One page for this check, picked by weight.
        public func pick() -> URL {
            let all = [(url, weight)] + also
            var r = Double.random(in: 0..<all.reduce(0) { $0 + $1.1 })
            for (u, w) in all { if r < w { return u }; r -= w }
            return url
        }
        /// Whether `date` falls in the waking hours (always, without hours=).
        public func awake(_ date: Date, calendar: Calendar = .current) -> Bool {
            guard let hours else { return true }
            let h = calendar.component(.hour, from: date)
            return hours.from < hours.to ? (hours.from..<hours.to).contains(h) : (h >= hours.from || h < hours.to)
        }
        /// The next start of the waking hours after `date` (`date` itself while awake).
        public func nextAwake(after date: Date, calendar: Calendar = .current) -> Date {
            guard let hours, !awake(date, calendar: calendar) else { return date }
            return calendar.nextDate(after: date, matching: DateComponents(hour: hours.from % 24, minute: 0), matchingPolicy: .nextTime) ?? date
        }

        /// A sign-in page has one of these as a whole path segment, or before a dot, dash or
        /// underscore ("/login.php", "/signin-oidc"), so "/lessons" or "/authors" is not one (docket#2054).
        private static let signInPath = try! NSRegularExpression(pattern: "(?i)(^|/)(log[-_]?in|sign[-_]?in|signon|sso|saml2?|oauth2?|auth(orize)?|cas)(/|$|[._-])")
        /// Whether a request for `asked` (one of `pages`, the URL by default) that ended at
        /// `landed` with `status` is still signed in.
        public func alive(landed: URL, status: Int, asked: URL? = nil) -> Bool {
            let asked = asked ?? url
            guard (200..<400).contains(status), let home = asked.host(), let h = landed.host() else { return false }
            let s = landed.absoluteString, all = NSRange(s.startIndex..., in: s)
            if let pattern { return (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: s, range: all) == nil }
            guard h == home || h.hasSuffix("." + home) || home == "www." + h else { return false }
            let a = asked.path()
            let askedSignIn = Self.signInPath.firstMatch(in: a, range: NSRange(a.startIndex..., in: a)) != nil
            let path = landed.path()
            return askedSignIn || Self.signInPath.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) == nil
        }
    }

    public static var keepAlive: [KeepAliveEntry] { list("session.keepAlive").compactMap(KeepAliveEntry.init) }

    public static var keywords: [Keyword] { (get("search.keywords") as? [String] ?? []).compactMap(Keyword.init) }

    /// Text that starts with a keyword and a space, and has words after it: the keyword and the words.
    public static func keywordSearch(_ text: String) -> (Keyword, String)? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = s.firstIndex(of: " ") else { return nil }
        let key = s[..<space].lowercased(), words = s[space...].trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, let k = keywords.first(where: { $0.key == key }) else { return nil }
        return (k, words)
    }

    /// Where the chosen engine's suggestions for some text come from, and its name; nil for an
    /// engine without them, or with suggestions off. All three answer in OpenSearch's form,
    /// ["text", ["suggestion", …]].
    public static func suggestionsURL(_ text: String) -> (URL, String)? {
        guard bool("search.suggestions") else { return nil }
        let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
        switch string("search.engine") {
        case "duckduckgo": return URL(string: "https://duckduckgo.com/ac/?type=list&q=" + q).map { ($0, "DuckDuckGo") }
        case "bing": return URL(string: "https://api.bing.com/osjson.aspx?query=" + q).map { ($0, "Bing") }
        case "google", "": return URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&q=" + q).map { ($0, "Google") }
        default: return nil
        }
    }

    /// The search URL for some text, from the chosen engine.
    public static func searchURL(_ text: String) -> URL? {
        let base: String
        switch string("search.engine") {
        case "duckduckgo": base = "https://duckduckgo.com/?q="
        case "kagi": base = "https://kagi.com/search?q="
        case "bing": base = "https://www.bing.com/search?q="
        case "ecosia": base = "https://www.ecosia.org/search?q="
        case "startpage": base = "https://www.startpage.com/do/search?q="
        default: base = "https://www.google.com/search?q="
        }
        return URL(string: base + (text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? text))
    }

    /// An address, a host or a search, as the address bar understands it.
    public static func resolve(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.contains("://") || s.hasPrefix("about:") || s.hasPrefix("browser:") { return URL(string: s) }
        if s.hasPrefix("/") || s.hasPrefix("~/") {
            return URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        }
        if let (k, words) = keywordSearch(s) ?? siteSearch(s) { return k.address(for: words) }
        let looksLikeHost = !s.contains(" ") && (s.contains(".") || s.hasPrefix("localhost"))
        if looksLikeHost {
            let local = s.hasPrefix("localhost") || s.hasPrefix("127.0.0.1")
            return URL(string: (local ? "http://" : "https://") + s)
        }
        return searchURL(s)
    }
}
