import AppKit
import BrowserCore
import CloudSync
import WebKit

// The menu bar, in Safari's order and groups. `layout` says where each command (UICommands.swift)
// stands; titles say what a toggle will do now, and what does not apply is dimmed (`validate`).

/// What the menus need to know of a page and must ask it: is there a video, is the reader open.
/// Asked as a menu opens; the answer comes back while it does.
struct PageState { var video = true, pip = false, reader = false, translated = false }

@MainActor
enum Menus {
    enum Entry: ExpressibleByStringLiteral {
        case command(String), line, submenu(String, [Entry])
        init(stringLiteral s: String) { self = s == "-" ? .line : .command(s) }
    }

    static let layout: [(String, [Entry])] = [
        ("File", ["window.new", "window.private", "tab.new", "address.focus", "-",
                  "window.close", "tab.close", "-",
                  "login.signin", "login.unlock", "login.lock", "login.saved", "-",
                  "page.share", "page.pdf", "-", "page.print"]),
        ("Edit", ["page.copyAddress", "-", .submenu("Find", ["find.show", "find.next", "find.previous"])]),
        ("View", ["palette.show", "-", "page.stop", "page.reload", "-",
                  "page.reader", "page.translate", .submenu("Video", ["video.pip", "video.wall.add", "video.wall.remove"]), "-",
                  "zoom.reset", "zoom.in", "zoom.out", "-",
                  "dark.toggle", "block.toggle", "mouse.toggle", "mobile.toggle", "show.blocking", "-", "toolbar.customize"]),
        ("History", ["page.home", "history.back", "history.forward", "-", "tab.reopen", "-", "show.history", "-", "show.actions", "claude.stop"]),
        ("Bookmarks", ["show.bookmarks", "bookmark.toggle"]),
        ("Window", ["tab.previous", "tab.next", "tab.overview", "-", "tab.pin", "tab.mute", "-", "show.downloads"]),
        ("Help", ["help.guide", "help.keys"]),
    ]

    /// Items left out, not dimmed, while they do not apply: one of a pair always does.
    private static let hides: Set<String> = ["login.unlock", "login.lock", "login.saved", "video.wall.add", "video.wall.remove", "app.default", "app.update"]

    /// The few menu items Safari 26 gives an icon, in the Safari window look (its own choices: the
    /// rest of its menus are words only).
    static let safariMenuIcons: [String: String] = [
        "app.settings": "gearshape", "show.blocking": "shield.lefthalf.filled", "page.share": "square.and.arrow.up",
        "page.print": "printer", "page.reader": "doc.plaintext", "tab.overview": "square.on.square",
        "show.downloads": "arrow.down.circle", "page.translate": "translate", "show.history": "clock",
    ]

    static func build(target: AnyObject) -> NSMenu {
        let main = NSMenu()
        let safari = WindowLook.current == .safari
        let overrides = UICommands.keyOverrides
        func item(_ c: UICommand) -> NSMenuItem {
            let i = NSMenuItem(title: c.label, action: #selector(AppDelegate.runCommand(_:)), keyEquivalent: "")
            i.target = target
            i.tag = UICommands.tag(c.id)
            if let (key, mods) = UICommands.parseKey(overrides[c.id] ?? c.key) { i.keyEquivalent = key; i.keyEquivalentModifierMask = mods }
            if safari, let symbol = safariMenuIcons[c.id] { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return i
        }
        func sub(_ title: String, in m: NSMenu, _ build: (NSMenu) -> Void) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let s = NSMenu(title: title)
            build(s)
            holder.submenu = s
            m.addItem(holder)
        }
        func add(_ entries: [Entry], to m: NSMenu) {
            for e in entries {
                switch e {
                case .line: m.addItem(.separator())
                case .command(let id): if let c = UICommands.all.first(where: { $0.id == id }) { m.addItem(item(c)) }
                case .submenu(let title, let inside): sub(title, in: m) { add(inside, to: $0) }
                }
            }
        }
        func system(_ m: NSMenu, _ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) {
            m.addItem(withTitle: title, action: sel, keyEquivalent: key).keyEquivalentModifierMask = mods
        }

        sub(Brand.name, in: main) { m in
            system(m, "About \(Brand.name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            add(["app.update"], to: m)
            m.addItem(.separator())
            add(["app.settings", "app.default", "-"], to: m)
            sub("Services", in: m) { NSApp.servicesMenu = $0 }
            m.addItem(.separator())
            system(m, "Hide \(Brand.name)", #selector(NSApplication.hide(_:)), "h")
            system(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            system(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
            add(["-", "app.quit"], to: m)
        }
        for (title, entries) in layout {
            sub(title, in: main) { m in
                switch title {
                case "Edit":
                    system(m, "Undo", Selector(("undo:")), "z")
                    system(m, "Redo", Selector(("redo:")), "z", [.command, .shift])
                    m.addItem(.separator())
                    system(m, "Cut", #selector(NSText.cut(_:)), "x")
                    system(m, "Copy", #selector(NSText.copy(_:)), "c")
                    system(m, "Paste", #selector(NSText.paste(_:)), "v")
                    system(m, "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
                    system(m, "Select All", #selector(NSText.selectAll(_:)), "a")
                    m.addItem(.separator())
                case "Window":
                    system(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
                    system(m, "Zoom", #selector(NSWindow.performZoom(_:)))
                    m.addItem(.separator())
                default: break
                }
                add(entries, to: m)
                switch title {
                case "Edit":
                    sub("Spelling and Grammar", in: m) { s in
                        system(s, "Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":")
                        system(s, "Check Document Now", #selector(NSText.checkSpelling(_:)), ";")
                        s.addItem(.separator())
                        system(s, "Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)))
                    }
                case "File": m.delegate = SendMenu.shared
                case "View": m.delegate = PageMenu.shared
                case "History": m.delegate = HistoryMenu.shared
                case "Bookmarks": m.delegate = BookmarksMenu.shared
                case "Window":
                    for c in UICommands.all where c.menu == "Hidden" {
                        let i = item(c)
                        i.isHidden = true
                        i.allowsKeyEquivalentWhenHidden = true
                        m.addItem(i)
                    }
                    m.delegate = WindowsMenu.shared
                    NSApp.windowsMenu = m
                case "Help": NSApp.helpMenu = m
                default: break
                }
            }
        }
        return main
    }

    /// An item's title now, and whether it can be chosen. Asked by AppKit before it shows a menu or takes a key.
    static func validate(_ i: NSMenuItem, _ t: Tab?) -> Bool {
        guard let c = UICommands.command(tag: i.tag) else { return true }
        i.title = c.title?(t) ?? c.label
        var on = c.applies(t)
        if c.id.hasPrefix("video."), c.id != "video.wall.remove", t?.pageState.video == false { on = false }
        if hides.contains(c.id) { i.isHidden = !c.applies(t) }
        return on
    }

    /// Every menu as the user would see it now, for `toque ui menus`: titles, keys, dimmed or not.
    static func table(_ t: Tab?) -> [[String: Any]] {
        func rows(_ m: NSMenu, _ path: String) -> [[String: Any]] {
            m.delegate?.menuNeedsUpdate?(m)
            m.update()
            return m.items.flatMap { i -> [[String: Any]] in
                let c = UICommands.command(tag: i.tag), on = c == nil ? i.isEnabled : validate(i, t)
                if i.isHidden { return [] }
                if i.isSeparatorItem { return [["menu": path, "title": "-"]] }
                if let s = i.submenu, i.title != "Services" { return rows(s, path.isEmpty ? i.title : path + " > " + i.title) }
                return [["menu": path, "title": i.title, "enabled": on, "id": c?.id ?? "", "key": c.map { UICommands.keyLabel(UICommands.keyOverrides[$0.id] ?? $0.key) } ?? ""]]
            }
        }
        return NSApp.mainMenu.map { rows($0, "") } ?? []
    }
}

/// The View menu asks the page about its video and reader as it opens, and corrects itself.
final class PageMenu: NSObject, NSMenuDelegate {
    @MainActor static let shared = PageMenu()
    func menuNeedsUpdate(_ menu: NSMenu) {}
    func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            guard let t = Browser.shared.tab(for: NSApp.keyWindow) ?? Browser.shared.frontTab else { return }
            Task { await t.askPageState(); menu.update(); menu.items.forEach { $0.submenu?.update() } }
        }
    }
}

extension Tab {
    func askPageState() async {
        guard UICommands.onSite(self) else { pageState = PageState(video: false); return }
        let video = """
            const vs = [...document.querySelectorAll('video')];
            return [vs.length > 0, vs.some((v) => v.webkitPresentationMode === 'picture-in-picture') || !!document.pictureInPictureElement];
            """
        var s = PageState(video: false)
        for f in (try? await Drive.frames(self).map { $0.info as WKFrameInfo? }) ?? [nil] {
            guard let r = (try? await webView.callAsyncJavaScript(video, arguments: [:], in: f, contentWorld: .defaultClient)) as? [Bool], r.count == 2 else { continue }
            s.video = s.video || r[0]; s.pip = s.pip || r[1]
        }
        s.reader = await Reader.isOpen(self)
        s.translated = await Translator.isOn(self)
        pageState = s
    }
}

/// The History menu's recent pages, as Safari's: the last ten the user opened (never Claude's
/// visits; a private window's are not kept at all), above Show All History. Filled as it opens.
final class HistoryMenu: NSObject, NSMenuDelegate {
    @MainActor static let shared = HistoryMenu()
    static let count = 10

    func menuNeedsUpdate(_ menu: NSMenu) { MainActor.assumeIsolated { fill(menu) } }

    @MainActor private func fill(_ menu: NSMenu) {
        for i in menu.items where i.tag == -1 { menu.removeItem(i) }
        let all = menu.items.firstIndex { $0.tag == UICommands.tag("show.history") } ?? menu.numberOfItems
        var rows: [NSMenuItem] = [], seen = Set<String>()
        for r in (try? Browser.shared.store.history(limit: 80, includeClaude: false)) ?? [] {
            guard let url = r["url"] as? String, !url.hasPrefix("browser:"), seen.insert(url).inserted else { continue }
            rows.append(PageItem.make(url, r["title"] as? String))
            if rows.count == Self.count { break }
        }
        // The tabs open on the user's other devices, a submenu each (docs/SYNC.md).
        let others = Syncer.shared.devices.filter { !$0.tabs.isEmpty }.map { d in
            let holder = NSMenuItem(title: "Tabs on \(d.name)", action: nil, keyEquivalent: "")
            holder.image = NSImage(systemSymbolName: SendMenu.symbol(d), accessibilityDescription: nil)
            holder.submenu = NSMenu(title: holder.title)
            d.tabs.prefix(BookmarksMenu.most).forEach { holder.submenu!.addItem(PageItem.make($0.url, $0.title)) }
            return holder
        }
        let parts = [rows, others].filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        for (n, i) in (parts.flatMap { [.separator()] + $0 } + [.separator()]).enumerated() {
            i.tag = -1
            menu.insertItem(i, at: all + n)
        }
    }
}

/// The File menu's "Send to" items, one for each of the user's other devices, under Share.
final class SendMenu: NSObject, NSMenuDelegate {
    @MainActor static let shared = SendMenu()
    static func symbol(_ d: Sync.Device) -> String { d.kind == "iphone" ? "iphone" : d.kind == "ipad" ? "ipad" : "laptopcomputer" }

    func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            for i in menu.items where i.tag == -1 { menu.removeItem(i) }
            guard let share = menu.items.firstIndex(where: { $0.tag == UICommands.tag("page.share") }) else { return }
            for (n, d) in Syncer.shared.devices.enumerated() {
                let i = NSMenuItem(title: "Send to \(d.name)", action: #selector(send(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = d.id; i.tag = -1
                menu.insertItem(i, at: share + 1 + n)
            }
        }
    }

    @MainActor private var tab: Tab? { Browser.shared.tab(for: NSApp.keyWindow) ?? Browser.shared.frontTab }
    @MainActor func validateMenuItem(_ i: NSMenuItem) -> Bool { UICommands.onSite(tab) }
    @MainActor @objc private func send(_ i: NSMenuItem) {
        guard let t = tab, let url = t.webView.url?.absoluteString else { return }
        if (try? Browser.shared.send(url, title: t.webView.title ?? "", to: i.representedObject as? String)) == nil { NSSound.beep() }
    }
}

/// The Bookmarks menu lists the user's bookmarks, as Safari's: folders as submenus, then the rest.
final class BookmarksMenu: NSObject, NSMenuDelegate {
    @MainActor static let shared = BookmarksMenu()
    /// A longer list (in one folder, or outside folders) ends here; Show Bookmarks has them all.
    static let most = 30

    func menuNeedsUpdate(_ menu: NSMenu) { MainActor.assumeIsolated { fill(menu) } }

    @MainActor private func fill(_ menu: NSMenu) {
        for i in menu.items where i.tag == -1 { menu.removeItem(i) }
        let all = (try? Browser.shared.store.bookmarks()) ?? []
        guard !all.isEmpty else { return }
        func rows(_ list: [[String: Any]]) -> [NSMenuItem] {
            list.prefix(Self.most).compactMap { r in (r["url"] as? String).map { PageItem.make($0, r["title"] as? String) } }
        }
        let folders = Dictionary(grouping: all) { $0["folder"] as? String ?? "" }
        var items: [NSMenuItem] = [.separator()]
        for name in folders.keys.filter({ !$0.isEmpty }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let holder = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            holder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            holder.submenu = NSMenu(title: name)
            rows(folders[name]!).forEach { holder.submenu!.addItem($0) }
            items.append(holder)
        }
        items += rows(folders[""] ?? [])
        for i in items { i.tag = -1; menu.addItem(i) }
    }
}

/// A menu item that opens a page: its icon and title, its address as the tooltip.
@MainActor
final class PageItem: NSObject {
    static let opener = PageItem()

    static func make(_ url: String, _ title: String?) -> NSMenuItem {
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? url
        let i = NSMenuItem(title: name.count > 60 ? String(name.prefix(59)) + "…" : name, action: #selector(open(_:)), keyEquivalent: "")
        i.target = opener
        i.representedObject = url
        i.toolTip = url
        if let host = URL(string: url)?.host()?.lowercased(), let icon = Favicons.shared.cached(host)?.copy() as? NSImage {
            icon.size = NSSize(width: 16, height: 16)
            i.image = icon
        } else { i.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        return i
    }

    /// In the user's tab, as Safari does; with ⌘ held, in a new one.
    @objc private func open(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let url = URL(string: raw) else { return }
        let b = Browser.shared
        guard let t = b.tab(for: NSApp.keyWindow) ?? b.frontTab else { b.newWindow(url: url, show: true); return }
        if NSEvent.modifierFlags.contains(.command) { b.newTab(url: url, beside: t, select: false) } else { t.load(url) }
    }
}

/// Keeps the Window menu to one entry per window (`Browser.refreshWindowsMenu`).
final class WindowsMenu: NSObject, NSMenuDelegate {
    @MainActor static let shared = WindowsMenu()
    func menuNeedsUpdate(_ menu: NSMenu) { MainActor.assumeIsolated { Browser.shared.refreshWindowsMenu() } }
}
