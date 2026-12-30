import AppKit
import BrowserCore
import WebKit

// Safari's small comforts around the page: the link under the mouse shown at the bottom, link and
// image menus that open tabs and download through the browser, Share, and the address bar that
// shows only the site until you click into it.

/// The web view, with the right-click menu reworked (WebKit's defaults lean on new windows).
final class BrowserWebView: WKWebView {
    weak var tab: Tab?

    // Real clicks and keys, for the login menu and the offer to save (`toque click` and `toque key`
    // send native events too, marked by Live.synthetic).
    override func mouseDown(with event: NSEvent) { came(event) }
    override func keyDown(with event: NSEvent) { came(event) }
    override func mouseDragged(with event: NSEvent) { if held == nil { super.mouseDragged(with: event) } else { held?.append(event) } }
    override func mouseUp(with event: NSEvent) { if held == nil { super.mouseUp(with: event) } else { held?.append(event) } }
    override func keyUp(with event: NSEvent) { if held == nil { super.keyUp(with: event) } else { held?.append(event) } }

    /// The user's first click or key on a sign-in page, and what followed it, kept back while the password goes in
    /// (hopper#2577), so a click on Sign In finds it there. A second and a half at most.
    private var held: [NSEvent]?

    private func came(_ event: NSEvent) {
        let made = Live.synthetic && !Live.byHand
        if made { tab?.lastMadeInput = Date() } else { tab?.lastRealInput = Date() }
        if held != nil { held?.append(event); return }
        guard !made, !event.modifierFlags.contains(.command), let tab, let login = tab.firstTouch else { pass(event); return }
        tab.firstTouch = nil
        held = [event]
        Task { await tab.fillAtTouch(login); self.release() }
        Task { try? await Task.sleep(for: .seconds(1.5)); self.release() }
    }

    private func release() {
        guard let all = held else { return }
        held = nil
        all.forEach(pass)
    }

    private func pass(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown: super.mouseDown(with: e)
        case .leftMouseDragged: super.mouseDragged(with: e)
        case .leftMouseUp: super.mouseUp(with: e)
        case .keyDown: super.keyDown(with: e)
        case .keyUp: super.keyUp(with: e)
        default: break
        }
    }

    // WebKit's warnings come and go with no call to the app; the address box names the site they are about.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if Tab.isWarning(subview) { tab?.warningCame() }
    }
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if Tab.isWarning(subview) { DispatchQueue.main.async { [weak tab] in tab?.refreshChrome() } }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab else { return }
        let link = tab.hoveredLink, image = tab.hoveredImage
        func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: #selector(ClosureItem.fire(_:)), keyEquivalent: "")
            let target = ClosureItem(run)
            i.target = target
            i.representedObject = target   // keeps the closure alive with the menu
            return i
        }
        for (index, mi) in menu.items.enumerated().reversed() {
            switch mi.identifier?.rawValue {
            case "WKMenuItemIdentifierOpenLinkInNewWindow":
                guard let link else { continue }
                menu.removeItem(at: index)
                menu.insertItem(item("Open Link in New Window") { Browser.shared.newWindow(url: link, show: true) }, at: index)
                menu.insertItem(item("Open Link in New Tab") { Browser.shared.newTab(url: link, beside: tab, select: false) }, at: index)
            case "WKMenuItemIdentifierDownloadLinkedFile":
                guard let link else { continue }
                menu.removeItem(at: index)
                menu.insertItem(item("Download Linked File") { tab.download(link) }, at: index)
            case "WKMenuItemIdentifierOpenImageInNewWindow":
                guard let image else { continue }
                menu.removeItem(at: index)
                menu.insertItem(item("Open Image in New Tab") { Browser.shared.newTab(url: image, beside: tab, select: false) }, at: index)
            case "WKMenuItemIdentifierDownloadImage":
                guard let image else { continue }
                menu.removeItem(at: index)
                menu.insertItem(item("Download Image") { tab.download(image) }, at: index)
            default: break
            }
        }
        // Share what was clicked: the link, else the page.
        if let target = link ?? tab.webView.url, target.scheme?.hasPrefix("http") == true,
           !menu.items.contains(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierShareMenu" }) {
            menu.addItem(.separator())
            if link == nil {
                menu.addItem(item("Copy Page Address") { Tab.copy(target) })
            }
            menu.addItem(NSSharingServicePicker(items: [target]).standardShareMenuItem)
        }
    }
}

/// A menu item's action as a closure.
final class ClosureItem: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }
}

/// The address of the link under the mouse, at the bottom left of the page (Safari's status bar).
final class LinkStatus: NSView {
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.5
        label.font = .systemFont(ofSize: 11.5)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.94).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        label.textColor = .secondaryLabelColor
    }

    func show(_ url: URL?) {
        hideWork?.cancel()
        guard let url else {
            let work = DispatchWorkItem { [weak self] in self?.isHidden = true }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            return
        }
        var text = url.absoluteString
        if url.scheme == "mailto" { text = "Email " + text.dropFirst(7) }
        label.stringValue = text
        isHidden = false
    }
}

extension Tab {
    // WebKit's private delegate call for what is under the mouse (as Safari's status bar uses);
    // harmless if absent.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func mouseDidMoveOver(_ webView: WKWebView, element: NSObject?, flags: NSEvent.ModifierFlags, userInfo: Any?) {
        hoveredLink = element?.value(forKey: "absoluteLinkURL") as? URL
        hoveredImage = element?.value(forKey: "absoluteImageURL") as? URL
        linkStatus.show(hoveredLink)
    }

    func download(_ url: URL) {
        webView.startDownload(using: URLRequest(url: url)) { download in
            MainActor.assumeIsolated { Browser.shared.downloads.track(download, actor: Person.id) }
        }
    }

    static func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// Opens what was typed or chosen in the address bar, with Safari's settle: the address slides
    /// from where it was typed to the middle.
    func navigateFromAddress(_ url: URL) {
        driverUntil = .distantPast
        address.display = Tab.display(for: url)
        address.settleAnimated = true
        load(url)
        if openBox != nil { closeOpenBox() } else { window.makeFirstResponder(webView) }
    }

    /// File > Share…: the page, from under the address bar.
    func share() {
        guard let url = webView.url, url.scheme?.hasPrefix("http") == true else { NSSound.beep(); return }
        let anchor: NSView = address.superview ?? webView
        NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    /// What the address bar shows when you are not typing in it: the site (Safari's default), or
    /// the whole address with the `address.full` setting. A page without encryption says so, as in Safari.
    var addressDisplay: String {
        if let u = warnsOfHTTP { return "Not Secure — " + Tab.display(for: u) }
        return isStartPage ? "" : (notSecure ? "Not Secure — " : "") + Tab.display(for: webView.url)
    }

    /// The page WebKit's warning about http stands in for, while it shows: the web view still has the last page's address.
    var warnsOfHTTP: URL? { asksHTTP.flatMap { u in warningView != nil && webView.url?.host() != u.host() ? u : nil } }

    var notSecure: Bool { webView.url?.scheme == "http" && !showsError && !PlainHTTP.isThisMac(webView.url?.host() ?? "") }

    static func display(for url: URL?) -> String {
        guard let url else { return "" }
        if url.scheme == "browser" { return url.host() == "wall" ? "Video Wall" : (url.host() ?? "").capitalized }
        if Settings.bool("address.full") || !(url.scheme?.hasPrefix("http") ?? false) { return url.absoluteString }
        var host = url.host() ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}
