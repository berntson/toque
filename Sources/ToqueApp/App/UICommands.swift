import AppKit
import BrowserCore
import CloudSync
import WebKit

// The window's command table (App Kit rule 3): every menu item, toolbar button and palette entry is
// an entry here, with an id, a label, default keys and its menu ("Palette" for palette-only entries,
// "Hidden" for keys with no menu item). `toque ui run ID [VALUE]` runs the same entry. Keys can be
// rebound in settings ("keys": {"tab.new": "cmd+shift+n"}). Entries marked guiOnly (logins) run
// only from the menu, keys or palette, never from `toque`.

struct UICommand {
    let id: String
    let label: String
    let key: String?
    let menu: String
    var guiOnly = false
    /// More words the palette finds it by.
    var aliases: [String] = []
    /// Asks for a value first (in the palette; `toque ui run ID VALUE` gives it). Built per tab, so
    /// it can show the current value.
    var prompt: (@MainActor (Tab?) -> [String: Any])? = nil
    /// What the menu and the palette call it now, when that depends on the tab ("Unpin Tab").
    var title: (@MainActor (Tab?) -> String)? = nil
    /// When false for the tab, the menu dims it, the palette leaves it out and running it does nothing.
    var applies: @MainActor (Tab?) -> Bool = { _ in true }
    let perform: @MainActor (Tab?, String?) -> Void

    init(id: String, label: String, key: String?, menu: String, guiOnly: Bool = false, aliases: [String] = [],
         title: (@MainActor (Tab?) -> String)? = nil,
         applies: @escaping @MainActor (Tab?) -> Bool = { _ in true }, run: @escaping @MainActor (Tab?) -> Void) {
        self.id = id; self.label = label; self.key = key; self.menu = menu; self.guiOnly = guiOnly; self.aliases = aliases
        self.applies = applies; self.title = title
        perform = { t, _ in run(t) }
    }

    init(id: String, label: String, key: String? = nil, menu: String, aliases: [String] = [],
         applies: @escaping @MainActor (Tab?) -> Bool = { _ in true },
         prompt: @escaping @MainActor (Tab?) -> [String: Any], run: @escaping @MainActor (Tab?, String) -> Void) {
        self.id = id; self.label = label; self.key = key; self.menu = menu; self.aliases = aliases
        self.applies = applies; self.prompt = prompt
        perform = { t, v in if let v { run(t, v) } }
    }

    /// From a menu, key or toolbar: a command that needs a value opens the palette to ask for it.
    @MainActor func run(_ t: Tab?) {
        guard applies(t) else { NSSound.beep(); return }
        if prompt != nil { Palette.shared.open(over: t, command: id) } else { perform(t, nil) }
    }
}

@MainActor
enum UICommands {
    private static var b: Browser { .shared }

    /// A tab, or a window of another kind in front (Settings).
    static let canClose: (Tab?) -> Bool = { $0 != nil || NSApp.keyWindow?.styleMask.contains(.closable) == true }

    static let all: [UICommand] = {
        var list: [UICommand] = [
            UICommand(id: "app.settings", label: "Settings…", key: "cmd+,", menu: "App") { _ in b.pages.showSettings() },
            UICommand(id: "app.default", label: "Set as Default Browser…", key: nil, menu: "App", guiOnly: true,
                      applies: { _ in !DefaultBrowser.isToque }) { _ in DefaultBrowser.set() },
            UICommand(id: "app.update", label: "Check for Updates", key: nil, menu: "App", aliases: ["new version", "download"],
                      title: { _ in Updates.worthSaying.map { "Get \(Brand.name) \($0)…" } ?? "Check for Updates" }, applies: { _ in Updates.repository != nil }) { t in
                if Updates.worthSaying != nil { Updates.open(beside: t); return }
                Task {
                    let asked = (try? await Updates.check()) != nil
                    if asked, Updates.newer != nil { Updates.open(beside: t); return }   // a small release too: the user asked
                    t?.window.subtitle = asked ? "\(Brand.name) \(Updates.current) is the latest version" : "Could not check for updates"
                }
            },
            UICommand(id: "app.quit", label: "Quit \(Brand.name)", key: "cmd+q", menu: "App") { _ in NSApp.terminate(nil) },

            UICommand(id: "tab.new", label: "New Tab", key: "cmd+t", menu: "File") { t in
                let n = t.map { b.newTab(url: b.startURL, beside: $0, select: true) } ?? b.newWindow(url: b.startURL, show: true)
                n.focusAddress()
            },
            UICommand(id: "window.new", label: "New Window", key: "cmd+n", menu: "File") { _ in
                b.newWindow(url: b.startURL, show: true).focusAddress()
            },
            UICommand(id: "window.private", label: "New Private Window", key: "cmd+shift+n", menu: "File", aliases: ["incognito"]) { _ in
                b.newPrivateWindow()
            },
            UICommand(id: "address.focus", label: "Open Location…", key: "cmd+l", menu: "File") { t in
                if let t { b.reveal(t); t.focusAddress() } else { b.newWindow(url: b.startURL, show: true).focusAddress() }
            },
            UICommand(id: "address.open", label: "Open Location", key: "cmd+o", menu: "Hidden") { t in
                if let t { b.reveal(t); t.focusAddress() } else { b.newWindow(url: b.startURL, show: true).focusAddress() }
            },
            UICommand(id: "tab.reopen", label: "Reopen Closed Tab", key: "cmd+shift+t", menu: "History",
                      title: { _ in b.reopensWindow ? "Reopen Closed Window" : "Reopen Closed Tab" }, applies: { _ in b.canReopen }) { _ in b.reopenClosed() },
            UICommand(id: "tab.close", label: "Close Tab", key: "cmd+w", menu: "File", applies: canClose) { t in
                // A pinned tab stays: ⌘W moves on to the next tab, as in Safari.
                if let t, t.pinned { if (t.window.tabbedWindows?.count ?? 1) > 1 { b.selectTab(offset: 1, from: t) } else { NSSound.beep() } }
                else { (t?.window ?? NSApp.keyWindow)?.performClose(nil) }
            },
            UICommand(id: "page.share", label: "Share…", key: nil, menu: "File", aliases: ["airdrop", "send link"], applies: onSite) { t in t?.share() },
            UICommand(id: "page.copyAddress", label: "Copy Page Address", key: "cmd+shift+c", menu: "Edit", aliases: ["copy link", "copy url"],
                      applies: { $0?.webView.url != nil }) { t in
                if let u = t?.webView.url { Tab.copy(u) }
            },
            // The File menu has one of these for each device; the palette sends to the only one, or asks.
            UICommand(id: "page.send", label: "Send to Device…", menu: "Palette", aliases: ["send to phone", "iphone", "handoff"],
                      applies: { onSite($0) && !Syncer.shared.devices.isEmpty },
                      prompt: { _ in ["kind": "choice", "placeholder": "Send this page to", "selected": 0,
                                       "choices": Syncer.shared.devices.map { ["label": $0.name, "value": $0.id] }] }) { t, name in
                guard let t, let u = t.webView.url?.absoluteString else { return }
                if (try? b.send(u, title: t.webView.title ?? "", to: name)) == nil { NSSound.beep() }
            },
            UICommand(id: "window.close", label: "Close Window", key: "cmd+shift+w", menu: "File", applies: canClose) { t in
                if t == nil { NSApp.keyWindow?.performClose(nil) }
                if let t { b.willClose(t.window) }
                (t?.window.tabbedWindows ?? t.map { [$0.window] } ?? []).forEach { $0.close() }
            },
            UICommand(id: "page.pdf", label: "Export as PDF…", key: "cmd+alt+p", menu: "File", applies: hasPage) { t in
                guard let t else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = ((t.webView.title?.isEmpty == false ? t.webView.title! : "page") as NSString).replacingOccurrences(of: "/", with: "-") + ".pdf"
                panel.beginSheetModal(for: t.window) { r in
                    guard r == .OK, let url = panel.url else { return }
                    MainActor.assumeIsolated { Task { if let d = try? await t.webView.pdf() { try? d.write(to: url) } } }
                }
            },
            UICommand(id: "page.print", label: "Print…", key: "cmd+p", menu: "File", applies: hasPage) { t in
                guard let t else { return }
                let op = t.webView.printOperation(with: NSPrintInfo.shared)
                op.view?.frame = t.webView.bounds
                op.runModal(for: t.window, delegate: nil, didRun: nil, contextInfo: nil)
            },
            UICommand(id: "login.signin", label: "Sign In…", key: "cmd+alt+a", menu: "File", guiOnly: true,
                      applies: { onSite($0) && LoginStore.provider != nil }) { t in t?.showSignIn(nil) },
            UICommand(id: "login.unlock", label: "Unlock Logins", key: nil, menu: "File", guiOnly: true,
                      applies: { _ in LoginStore.provider != nil && !LockMenu.shared.isUnlocked }) { _ in LockMenu.shared.unlock(nil) },
            UICommand(id: "login.lock", label: "Lock Logins", key: nil, menu: "File", guiOnly: true,
                      applies: { _ in LoginStore.provider != nil && LockMenu.shared.isUnlocked }) { t in t?.lockLogins(nil) },
            UICommand(id: "login.saved", label: "Saved Logins…", key: nil, menu: "File", guiOnly: true, aliases: ["passwords", "import passwords", "export passwords"],
                      applies: { _ in LoginStore.own != nil }) { _ in SavedLogins.shared.open() },

            UICommand(id: "find.show", label: "Find…", key: "cmd+f", menu: "Edit", applies: hasPage) { t in t?.showFind() },
            UICommand(id: "find.next", label: "Find Next", key: "cmd+g", menu: "Edit", applies: searched) { t in
                guard let t else { return }; Task { await t.find(t.findBar.field.stringValue) }
            },
            UICommand(id: "find.previous", label: "Find Previous", key: "cmd+shift+g", menu: "Edit", applies: searched) { t in
                guard let t else { return }; Task { await t.find(t.findBar.field.stringValue, backwards: true) }
            },

            UICommand(id: "page.reload", label: "Reload Page", key: "cmd+r", menu: "View", applies: hasPage) { t in t?.webView.reload() },
            UICommand(id: "page.reader", label: "Show Reader", key: "cmd+shift+r", menu: "View", aliases: ["reader view", "article"],
                      title: { $0?.pageState.reader == true ? "Hide Reader" : "Show Reader" },
                      applies: onSite) { t in if let t { Task { await Reader.toggle(t) } } },
            UICommand(id: "page.translate", label: "Translate Page", key: nil, menu: "View", aliases: ["translation", "english"],
                      title: { $0?.pageState.translated == true ? "Show Original" : "Translate Page" },
                      applies: onSite) { t in
                guard let t else { return }
                Task {
                    let said = await Translator.toggle(t)
                    if !said.hasPrefix("Translated"), !said.hasPrefix("Showing"), t.window.isShown {
                        // One sentence, and what to do or the error's own text below it (INTERFACE K9).
                        let parts = said.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                        let a = NSAlert(); a.messageText = parts[0]; a.informativeText = parts.count > 1 ? parts[1] : ""
                        a.beginSheetModal(for: t.window, completionHandler: nil)
                    }
                }
            },
            UICommand(id: "video.pip", label: "Picture in Picture", key: nil, menu: "View", aliases: ["pip", "video"],
                      title: { $0?.pageState.pip == true ? "Exit Picture in Picture" : "Picture in Picture" },
                      applies: onSite) { t in t?.togglePictureInPicture() },
            UICommand(id: "video.wall.add", label: "Add Video to Wall", key: nil, menu: "View", aliases: ["video wall", "multiview", "tile videos"],
                      applies: { t in onSite(t) && !(VideoWall.shared?.contains(t!) ?? false) }) { t in if let t { try? VideoWall.open(beside: t).add(t) } },
            UICommand(id: "video.wall.remove", label: "Remove from Video Wall", key: nil, menu: "View", aliases: ["video wall"],
                      applies: { t in t.map { VideoWall.shared?.contains($0) ?? false } ?? false }) { t in if let t { VideoWall.shared?.remove(t) } },
            UICommand(id: "page.stop", label: "Stop", key: "cmd+.", menu: "View", applies: { $0?.webView.isLoading == true }) { t in t?.webView.stopLoading() },
            UICommand(id: "zoom.in", label: "Zoom In", key: "cmd+=", menu: "View", applies: { hasPage($0) && $0!.webView.pageZoom < 3 }) { t in t.map { zoom($0, by: 1.1) } },
            UICommand(id: "zoom.out", label: "Zoom Out", key: "cmd+-", menu: "View", applies: { hasPage($0) && $0!.webView.pageZoom > 0.3 }) { t in t.map { zoom($0, by: 1 / 1.1) } },
            UICommand(id: "zoom.reset", label: "Actual Size", key: "cmd+0", menu: "View", applies: { hasPage($0) && $0!.webView.pageZoom != 1 }) { t in t.map { zoom($0, to: 100) } },
            UICommand(id: "palette.show", label: "Search and Commands…", key: "cmd+k", menu: "View", aliases: ["palette", "command"]) { t in
                Palette.shared.toggle(over: t)
            },
            UICommand(id: "dark.toggle", label: "Dark Pages on This Site", key: "cmd+shift+d", menu: "View",
                      aliases: ["dark reader", "night"],
                      title: { (dark($0) ? "Turn Off" : "Turn On") + " Dark Pages on This Site" }, applies: onSite) { t in t.map { toggleDark($0) } },
            UICommand(id: "mouse.toggle", label: "Following the Mouse on This Site", key: nil, menu: "View", aliases: ["mouse", "movement", "pointer", "tracking"],
                      title: { mouseStill($0) ? "Let This Site Follow the Mouse" : "Keep This Site from Following the Mouse" }, applies: onSite) { t in t.map { toggleMouse($0) } },
            UICommand(id: "block.toggle", label: "Blocking on This Site", key: nil, menu: "View", aliases: ["ads", "shield"],
                      title: { (blocking($0) ? "Turn Off" : "Turn On") + " Blocking on This Site" }, applies: onSite) { t in t.map { toggleBlock($0) } },
            UICommand(id: "mobile.toggle", label: "Mobile Version of This Site", key: nil, menu: "View", aliases: ["iphone", "phone", "desktop site"],
                      title: { "Show the \(mobile($0) ? "Desktop" : "Mobile") Version of This Site" }, applies: onSite) { t in t.map { toggleMobile($0) } },
            UICommand(id: "toolbar.customize", label: "Customize Toolbar…", key: nil, menu: "View", aliases: ["buttons"], applies: { $0 != nil }) { t in
                guard let t else { return }
                b.reveal(t)
                t.window.toolbar?.runCustomizationPalette(nil)
            },
            UICommand(id: "show.blocking", label: "Blocking and Lists", key: nil, menu: "View") { t in show("blocking", near: t) },

            UICommand(id: "history.back", label: "Back", key: "cmd+[", menu: "History", applies: { $0?.webView.canGoBack == true }) { t in t?.webView.goBack() },
            UICommand(id: "history.forward", label: "Forward", key: "cmd+]", menu: "History", applies: { $0?.webView.canGoForward == true }) { t in t?.webView.goForward() },
            UICommand(id: "page.home", label: "Start Page", key: "cmd+shift+h", menu: "History") { t in if let t { t.load(b.startURL) } else { b.newWindow(url: b.startURL, show: true) } },
            UICommand(id: "show.history", label: "Show All History", key: "cmd+y", menu: "History") { t in show("history", near: t) },

            UICommand(id: "show.actions", label: "Show What Claude Did", key: nil, menu: "History", aliases: ["log", "actions", "record", "agent"]) { t in show("actions", near: t) },
            UICommand(id: "claude.stop", label: "Stop Claude", key: "ctrl+cmd+.", menu: "History", guiOnly: true, aliases: ["agent", "halt", "pause"],
                      title: { _ in AgentStop.on ? "Let Claude Continue" : "Stop Claude" }) { _ in b.stopClaude(!AgentStop.on) },

            UICommand(id: "bookmark.toggle", label: "Bookmark This Page", key: "cmd+d", menu: "Bookmarks",
                      title: { bookmarked($0) ? "Remove Bookmark" : "Bookmark This Page" }, applies: onSite) { t in t.map { toggleBookmark($0) } },
            UICommand(id: "show.bookmarks", label: "Show Bookmarks", key: "cmd+alt+b", menu: "Bookmarks") { t in show("bookmarks", near: t) },

            UICommand(id: "tab.next", label: "Show Next Tab", key: "cmd+shift+]", menu: "Window", applies: manyTabs) { t in t.map { b.selectTab(offset: 1, from: $0) } },
            UICommand(id: "tab.previous", label: "Show Previous Tab", key: "cmd+shift+[", menu: "Window", applies: manyTabs) { t in t.map { b.selectTab(offset: -1, from: $0) } },
            UICommand(id: "tab.overview", label: "Show All Tabs", key: "cmd+shift+\\", menu: "Window", aliases: ["tab overview"],
                      applies: { $0 != nil }) { t in
                t?.window.toggleTabOverview(nil)
            },
            UICommand(id: "tab.pin", label: "Pin Tab", key: nil, menu: "Window", aliases: ["unpin"],
                      title: { $0?.pinned == true ? "Unpin Tab" : "Pin Tab" }, applies: { $0 != nil }) { t in t?.setPinned(!(t?.pinned ?? true)) },
            UICommand(id: "tab.mute", label: "Mute Tab", key: nil, menu: "Window", aliases: ["unmute", "sound", "audio"],
                      title: { $0?.userMuted == true ? "Unmute Tab" : "Mute Tab" }, applies: { $0 != nil }) { t in t?.toggleMute(nil) },
            UICommand(id: "show.downloads", label: "Downloads", key: "cmd+alt+l", menu: "Window") { t in
                // The toolbar's list when it has something and the button shows, else the page.
                if let t, let item = t.items[Tab.downloadsID], !item.isHidden, item.view?.window != nil { t.showDownloads(nil) }
                else { show("downloads", near: t) }
            },

            UICommand(id: "help.guide", label: "\(Brand.name) Guide", key: nil, menu: "Help", aliases: ["documentation", "manual"]) { t in show("guide", near: t) },
            UICommand(id: "help.keys", label: "Keyboard Shortcuts", key: nil, menu: "Help", aliases: ["keys"]) { _ in b.pages.showSettings("Keyboard") },

            // Palette only: dark pages for this site, with a live preview while choosing.
            UICommand(id: "dark.site.on", label: "Dark Pages: On for This Site", key: nil, menu: "Palette",
                      aliases: ["dark reader", "night"], applies: onSite) { t in t.map { toggleDark($0, to: "on") } },
            UICommand(id: "dark.site.off", label: "Dark Pages: Off for This Site", key: nil, menu: "Palette",
                      aliases: ["dark reader", "light"], applies: onSite) { t in t.map { toggleDark($0, to: "off") } },
            UICommand(id: "dark.site.auto", label: "Dark Pages: Follow the Setting on This Site", key: nil, menu: "Palette",
                      aliases: ["dark reader", "default"], applies: onSite) { t in t.map { toggleDark($0, to: "auto") } },
            darkLevel("brightness", "Brightness", stride(from: 50, through: 150, by: 5)),
            darkLevel("contrast", "Contrast", stride(from: 50, through: 150, by: 5)),
            darkLevel("sepia", "Sepia", stride(from: 0, through: 100, by: 5)),
            UICommand(id: "dark.site.reset", label: "Dark Pages: Reset This Site's Brightness, Contrast and Sepia", key: nil, menu: "Palette",
                      aliases: ["dark reader"], applies: onSite) { t in
                guard let t else { return }
                for k in ["brightness", "contrast", "sepia"] { try? adjustDark(t, k, nil) }
            },

            // Palette only: what a new tab (browser://start) shows, previewed on it while choosing.
            // Palette only: the look (the user's shared Themes), shown everywhere while choosing.
            settingChoice("look.style", "look.style", "Style…", aliases: ["theme", "look", "safari", "appearance"], [
                ("apple", "Apple (closest to Safari)"), ("kanso", "Kanso"), ("claude", "Claude"), ("terminal", "Terminal"),
                ("swiss", "Swiss"), ("book", "Book"),
            ]),
            settingChoice("look.theme", "look.theme", "Colours…", aliases: ["theme", "colors", "palette"], [
                ("style", "The style's own"), ("kanso", "Kanso"), ("github", "GitHub"), ("solarized", "Solarized"),
                ("gruvbox", "Gruvbox"), ("nord", "Nord"), ("tokyo-night", "Tokyo Night"), ("catppuccin", "Catppuccin"), ("one", "One"),
                ("claude", "Claude"), ("apple", "Apple"), ("swiss", "Swiss"), ("book", "Book"),
            ]),
            settingChoice("look.window", "look.window", "Window Look…", aliases: ["toolbar", "chrome", "safari", "flat", "clear", "glass"], [
                ("mac", "Mac"), ("safari", "Safari"), ("flat", "Flat"), ("clear", "Clear"),
            ]),
            settingChoice("look.appearance", "look.appearance", "Light or Dark…", aliases: ["dark mode", "light mode", "appearance"], [
                ("system", "Follow the Mac"), ("light", "Light"), ("dark", "Dark"),
            ]),
            settingChoice("look.hat", "look.hat", "Hat on the Icon…", aliases: ["icon", "dock", "toque", "logo"], HatList.all.map { ($0.id, $0.label) }),
            settingChoice("newtab.style", "start.style", "New Tab Page…", aliases: ["start page", "blank", "clock", "home"], [
                ("clock", "Clock, date and a line of text"), ("blank", "Blank"), ("links", "Search, links and recent pages"),
            ]),
            settingChoice("newtab.background", "start.background", "New Tab Background…", aliases: ["start page", "sky", "zen"], [
                ("plain", "Plain"), ("sky", "Sky (follows the time of day)"),
            ]),
            settingChoice("newtab.text", "start.text", "New Tab Text…", aliases: ["start page", "greeting", "quote", "quotation"], [
                ("greeting", "A greeting"), ("quote", "A short quotation"), ("lines", "One of my own lines (start.lines)"), ("none", "Nothing"),
            ]),
            settingChoice("newtab.opacity", "start.opacity", "New Tab Opacity…", aliases: ["start page", "transparent", "translucent", "see-through", "glass"], [
                ("100", "Solid"), ("85", "85%"), ("70", "70%"), ("55", "55%"), ("40", "40%"), ("25", "25%"),
            ], range: [0, 100]),
        ]
        // Second keys for the next and previous tab (as in Chrome and Firefox).
        list.append(UICommand(id: "tab.next.arrow", label: "Show Next Tab", key: "cmd+alt+right", menu: "Hidden") { t in t.map { b.selectTab(offset: 1, from: $0) } })
        list.append(UICommand(id: "tab.previous.arrow", label: "Show Previous Tab", key: "cmd+alt+left", menu: "Hidden") { t in t.map { b.selectTab(offset: -1, from: $0) } })
        for n in 1...9 {
            list.append(UICommand(id: "tab.\(n)", label: n == 9 ? "Select Last Tab" : "Select Tab \(n)", key: "cmd+\(n)", menu: "Hidden") { t in
                t.map { b.selectTab(number: n, from: $0) }
            })
        }
        return list
    }()

    /// A tab showing a website (not a browser:// page or the start page).
    static func onSite(_ t: Tab?) -> Bool { t?.webView.url?.scheme?.hasPrefix("http") == true }

    static func hasPage(_ t: Tab?) -> Bool { t?.webView.url != nil }
    private static func searched(_ t: Tab?) -> Bool { t?.findBar.field.stringValue.isEmpty == false }
    private static func manyTabs(_ t: Tab?) -> Bool { (t?.window.tabbedWindows?.count ?? 1) > 1 }
    private static func host(_ t: Tab?) -> String { t?.webView.url?.host()?.lowercased() ?? "" }
    private static func dark(_ t: Tab?) -> Bool { b.content.darkOn(host: host(t), in: t) }
    private static func mouseStill(_ t: Tab?) -> Bool { b.content.mouseStill(host: host(t), in: t) }
    private static func blocking(_ t: Tab?) -> Bool { b.content.blockingOn(host: host(t), in: t) }
    private static func bookmarked(_ t: Tab?) -> Bool { (t?.webView.url?.absoluteString).map { (try? b.store.isBookmarked($0)) ?? false } ?? false }

    /// "Dark Pages: Brightness on This Site…": a choice of levels, previewed on the page as you move.
    static func darkLevel(_ key: String, _ name: String, _ levels: StrideThrough<Int>) -> UICommand {
        UICommand(id: "dark.site.\(key)", label: "Dark Pages: \(name) on This Site…", menu: "Palette",
                  aliases: ["dark reader", key == "brightness" ? "dim" : key], applies: onSite, prompt: { t in
            let host = t?.webView.url?.host()?.lowercased() ?? ""
            let adj = b.content.darkAdjustments(host: host, in: t)
            let now = Int(adj.values[key] ?? 0), fallback = Int(Settings.number("dark.\(key)"))
            var choices: [[String: Any]] = [["label": "Default (\(fallback), the setting)", "value": "default"]]
            for n in levels { choices.append(["label": "\(n)\(n == now && adj.own.contains(key) ? "  (now)" : "")", "value": "\(n)"]) }
            let selected = adj.own.contains(key) ? (choices.firstIndex { $0["value"] as? String == "\(now)" } ?? 0) : 0
            return ["kind": "choice", "placeholder": "\(name) on \(host), or type a number", "choices": choices,
                    "selected": selected, "preview": "dark.\(key)",
                    "range": [SiteSettings.ranges["dark.\(key)"]!.lowerBound, SiteSettings.ranges["dark.\(key)"]!.upperBound]]
        }) { t, v in
            guard let t else { return }
            try? adjustDark(t, key, v == "default" ? nil : v)
        }
    }

    /// A palette question for a choice setting; the start page shows each choice while it is active.
    /// With `range`, a number setting: the options are steps and any number in the range may be typed.
    static func settingChoice(_ id: String, _ key: String, _ label: String, aliases: [String], _ options: [(String, String)],
                              range: [Double]? = nil) -> UICommand {
        UICommand(id: id, label: label, menu: "Palette", aliases: aliases, prompt: { _ in
            let now = range == nil ? Settings.string(key) : String(Int(Settings.number(key)))
            let choices = options.map { ["label": $0.1 + ($0.0 == now ? "  (now)" : ""), "value": $0.0] }
            var p: [String: Any] = ["kind": "choice", "placeholder": String(label.dropLast()) + (range == nil ? "" : ", or type a number"),
                                    "choices": choices, "selected": options.firstIndex { $0.0 == now } ?? 0, "preview": key]
            if let range { p["range"] = range }
            return p
        }) { _, v in
            _ = try? Settings.set(key, v)
            b.changed(["settings"])
        }
    }

    static func tag(_ id: String) -> Int { (all.firstIndex { $0.id == id } ?? -1000) + 1000 }
    static func command(tag: Int) -> UICommand? { tag >= 1000 && tag - 1000 < all.count ? all[tag - 1000] : nil }

    /// `toque ui run ID [VALUE]`, and the palette (`byUser`, which may run the login entries).
    static func run(_ id: String, tab: Tab?, value: String? = nil, byUser: Bool = false) throws {
        guard let c = all.first(where: { $0.id == id }) else { throw CoreError("no window command \(id); `\(Brand.cli) ui commands`") }
        if c.guiOnly && !byUser { throw CoreError("\(id) is for the user only") }
        guard c.applies(tab) else { throw CoreError("\(id) does not apply to this tab now") }
        if c.prompt != nil && value == nil { throw CoreError("\(id) needs a value: `\(Brand.cli) ui run \(id) VALUE`") }
        // A choice takes its own values, and one with a range any number in it.
        if let value, let p = c.prompt?(tab), let choices = p["choices"] as? [[String: Any]] {
            let values = choices.compactMap { $0["value"] as? String }
            if let r = (p["range"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), r.count == 2 {
                let n = Double(value)
                if !values.contains(value), !(n.map { $0 >= r[0] && $0 <= r[1] } ?? false) {
                    throw CoreError("\(id) takes a number from \(r[0].formatted()) to \(r[1].formatted())")
                }
            } else if !values.contains(value) { throw CoreError("\(id) takes one of: \(values.joined(separator: ", "))") }
        }
        c.perform(tab, value)
    }

    static var table: [[String: Any]] {
        let overrides = keyOverrides
        return all.map { ["id": $0.id, "label": $0.label, "key": overrides[$0.id] ?? $0.key ?? "", "menu": $0.menu,
                          "guiOnly": $0.guiOnly, "asks": $0.prompt != nil] }
    }

    /// A toolbar button's tooltip: its command's label and key, as the menu shows them ("Back ⌘[").
    static func tooltip(_ id: String) -> String {
        guard let c = all.first(where: { $0.id == id }) else { return id }
        let key = keyLabel(keyOverrides[id] ?? c.key)
        let label = c.label.hasSuffix("…") ? String(c.label.dropLast()) : c.label
        return key.isEmpty ? label : label + " " + key
    }

    /// "cmd+shift+d" → "⇧⌘D", as menus write keys.
    static func keyLabel(_ spec: String?) -> String {
        guard let spec, !spec.isEmpty else { return "" }
        var parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if spec.hasSuffix("++") { parts = parts.filter { !$0.isEmpty } + ["+"] }
        guard let key = parts.popLast() else { return "" }
        let order: [(String, String)] = [("ctrl", "⌃"), ("alt", "⌥"), ("shift", "⇧"), ("cmd", "⌘")]
        let usual = ["command": "cmd", "mod": "cmd", "meta": "cmd", "option": "alt", "opt": "alt", "control": "ctrl"]   // as parseKey
        let held = parts.map { usual[$0] ?? $0 }
        let mods = order.filter { held.contains($0.0) }.map(\.1).joined()
        return mods + (key.count == 1 ? key.uppercased() : key.capitalized)
    }

    // MARK: Actions used by several entries (and by `toque`)

    static func zoom(_ t: Tab, by factor: Double? = nil, to percent: Double? = nil) {
        let next = percent ?? (t.webView.pageZoom * 100 * (factor ?? 1)).rounded()
        let usual = Settings.number("page.zoom")
        let clamped = min(300, max(30, next))
        t.webView.pageZoom = clamped / 100
        if let host = t.webView.url?.host()?.lowercased() {
            b.content.setSite(t, host, key: "zoom", value: clamped == usual ? nil : clamped, actor: Person.id)
            // The site's other tabs, those on its subdomains too.
            let site = Store.siteHost(host)
            for o in b.tabs.values where o !== t {
                let h = Store.siteHost(o.webView.url?.host()?.lowercased() ?? "")
                if h == site || h.hasSuffix("." + site) { o.applySite() }
            }
        }
    }

    static func toggleDark(_ t: Tab, to value: String? = nil, actor: String = Person.id) {
        guard let host = t.webView.url?.host()?.lowercased() else { return }
        let on = value.map { $0 == "on" } ?? !b.content.darkOn(host: host, in: t)
        let setting: String? = value == "auto" ? nil : (on ? "on" : "off")
        b.content.setSite(t, host, key: "dark", value: setting, actor: actor)
        b.changed(["sites"])
    }

    /// Sets (or with nil clears) this site's own dark-page brightness, contrast or sepia.
    static func adjustDark(_ t: Tab, _ key: String, _ raw: String?, actor: String = Person.id) throws {
        guard let host = t.webView.url?.host()?.lowercased(), !host.isEmpty else { throw CoreError("no site in this tab") }
        let value = try raw.map { try SiteSettings.validate("dark.\(key)", $0) }
        b.content.setSite(t, host, key: "dark.\(key)", value: value, actor: actor)
        b.changed(["sites"])
    }

    static func toggleBlock(_ t: Tab, to value: String? = nil, actor: String = Person.id) {
        guard let host = t.webView.url?.host()?.lowercased() else { return }
        let on = value.map { $0 == "on" } ?? !b.content.blockingOn(host: host, in: t)
        let fallback = Settings.bool("blocking.enabled")
        b.content.setSite(t, host, key: "block", value: on == fallback ? nil : (on ? "on" : "off"), actor: actor)
        b.changed(["sites"])
        t.webView.reload()
    }

    static func toggleMouse(_ t: Tab) {
        guard let host = t.webView.url?.host()?.lowercased() else { return }
        let still = !b.content.mouseStill(host: host, in: t)
        b.content.setSite(t, host, key: "mousemoves", value: still == Settings.bool("privacy.blockMouseMoves") ? nil : (still ? "block" : "allow"), actor: Person.id)
        b.changed(["sites"])
        t.webView.reload()
    }

    static func mobile(_ t: Tab?) -> Bool {
        t?.webView.url?.host().map { b.content.siteValue($0.lowercased(), "version") == "mobile" } ?? false
    }

    static func toggleMobile(_ t: Tab) {
        guard let url = t.webView.url, let host = url.host()?.lowercased() else { return }
        // Kept for the site itself, which its m. address follows. Turned off there, the m. address would
        // still show the phone's page, so the same page is opened at the site's own address (hopper#2481).
        let on = mobile(t), plain = Store.desktopHost(host)
        b.content.setSite(t, plain, key: "version", value: on ? nil : "mobile", actor: Person.id)
        if on, plain != host { b.content.setSite(t, host, key: "version", value: nil, actor: Person.id) }
        b.changed(["sites"])
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.host = plain
        if on, plain != host, let there = parts?.url { t.load(there) } else { t.webView.reload() }
    }

    static func toggleBookmark(_ t: Tab) {
        guard let url = t.webView.url?.absoluteString, url.hasPrefix("http") else { return }
        if (try? b.store.isBookmarked(url)) == true {
            _ = try? b.store.removeBookmarks(url: url)
        } else if let id = try? b.store.addBookmark(url: url, title: t.webView.title ?? url, actor: Person.id),
                  Settings.bool("bookmarks.summarize") {
            summarize(id, url: url, title: t.webView.title ?? url, from: t)
        }
        b.changed(["bookmarks"])
    }

    /// Writes a new bookmark's summary in the background (`bookmarks.summarize`): the tab's own
    /// reader text, so signed-in and script-shy pages work, else a fetch; Apple's on-device model.
    static func summarize(_ id: Int, url: String, title: String, from t: Tab) {
        Task {
            let text = await Reader.text(t)
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                guard let summary = try? Store.summarize(url: url, title: title, text: text), let store = try? Store(),
                      (try? store.bookmark(id: id))?["summary"] as? String == "" else { return false }
                return (try? store.editBookmark(id: id, summary: summary, actor: "toque")) == true
            }.value
            if ok { b.changed(["bookmarks"]) }
        }
    }

    /// Shows a browser:// page: an open tab with it, else a new tab next to `near`.
    static func show(_ page: String, near t: Tab?, select: Bool = true) {
        let url = URL(string: "browser://\(page)")!
        if let existing = b.tabs.values.first(where: { $0.owner == Person.id && !$0.isPrivate && !$0.ghost && $0.webView.url?.host() == page && $0.webView.url?.scheme == "browser" }) {
            existing.webView.reload()
            if select { b.reveal(existing) }
            return
        }
        let n = b.newTab(url: url, beside: t, select: select)
        if select { b.reveal(n) }
    }

    /// The `keys` setting: command id → its key (the first, when the settings window gave several;
    /// a menu item has one).
    static var keyOverrides: [String: String] {
        (Settings.get("keys") as? [String: Any] ?? [:]).compactMapValues { $0 as? String ?? ($0 as? [Any])?.first as? String }
    }

    /// "cmd+shift+t" or the settings window's "Mod+Shift+T" → ("t", [.command, .shift]).
    static func parseKey(_ spec: String?) -> (String, NSEvent.ModifierFlags)? {
        guard let spec, !spec.isEmpty else { return nil }
        var parts = spec.lowercased().split(separator: "+").map(String.init)
        // "cmd+=" and "cmd++" style keys
        if spec.hasSuffix("++") { parts = parts.filter { !$0.isEmpty } + ["+"] }
        guard let key = parts.popLast() else { return nil }
        var mods: NSEvent.ModifierFlags = []
        for p in parts {
            switch p {
            case "cmd", "command", "mod", "meta": mods.insert(.command)
            case "shift": mods.insert(.shift)
            case "alt", "option", "opt": mods.insert(.option)
            case "ctrl", "control": mods.insert(.control)
            default: break
            }
        }
        func fn(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        var named: [String: String] = ["tab": "\t", "enter": "\r", "return": "\r", "esc": "\u{1b}", "escape": "\u{1b}", "space": " ", "plus": "+",
                                       "left": fn(NSLeftArrowFunctionKey), "right": fn(NSRightArrowFunctionKey),
                                       "up": fn(NSUpArrowFunctionKey), "down": fn(NSDownArrowFunctionKey),
                                       "backspace": "\u{8}", "delete": fn(NSDeleteFunctionKey), "home": fn(NSHomeFunctionKey),
                                       "end": fn(NSEndFunctionKey), "pageup": fn(NSPageUpFunctionKey), "pagedown": fn(NSPageDownFunctionKey)]
        for n in 1...12 { named["f\(n)"] = fn(NSF1FunctionKey + n - 1) }
        // AppKit wants the shifted character for shifted punctuation (⇧⌘] is "}").
        let shifted: [String: String] = ["\\": "|", "]": "}", "[": "{", "=": "+", "-": "_", "/": "?", ";": ":", "'": "\"", ",": "<", ".": ">", "`": "~"]
        if mods.contains(.shift), let s = shifted[key] { return (s, mods) }
        return (named[key] ?? key, mods)
    }
}
