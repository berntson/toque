import AppKit
import SwiftUI

// Safari 26's tab bar, for the Safari window look (1 November 2026: "the rounded tabs").
// The tabs stay macOS's window tabs (one window each, as everywhere else in Toque); only the bar is
// ours, laid over AppKit's (which cannot be hidden while there are tabs), with a title-bar accessory
// above it making up Safari's taller bar, so the page starts below both. Measured from Safari 26 (1 November 2026,
// light mode, points): the bar is 38 tall; a grey capsule track 32 tall at its top, 8 in from each
// side, black at 7.5%; the selected tab a white capsule 29 tall, 1.5 in from the track, with a 0.5
// hairline at 12% and a soft shadow under it; the others split by hairlines 20% as dark as the
// text, 16 tall; titles 13 point, a little lighter on the selected tab than the others, icons 16 (the start page's star 14) 6 before the title. A tab shows its close button
// while the pointer is on it. Tabs are reordered from the menus (Move Tab to New Window and the
// like); dragging them is not ours yet.

struct SafariTabItem: Identifiable, Equatable {
    let id: Int
    let title: String
    let favicon: NSImage?
    let selected: Bool
    let pinned: Bool
}

@Observable @MainActor
final class SafariTabsModel {
    var items: [SafariTabItem] = []
    var select: (Int) -> Void = { _ in }
    var close: (Int) -> Void = { _ in }
    /// The tab under the pointer (state lives here: SwiftUI's @State is a macro, and Command Line
    /// Tools have no SwiftUI macro plug-in).
    var hovered: Int?
}

/// Safari's colours, light and dark.
enum SafariInk {
    static func dynamic(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    static let track = dynamic(.black.withAlphaComponent(0.075), .white.withAlphaComponent(0.08))
    static let pill = dynamic(.white, .white.withAlphaComponent(0.16))
    static let pillEdge = dynamic(.black.withAlphaComponent(0.12), .white.withAlphaComponent(0.1))
    static let hover = dynamic(.black.withAlphaComponent(0.05), .white.withAlphaComponent(0.06))
    static let divider = dynamic(.black.withAlphaComponent(0.05), .white.withAlphaComponent(0.08))
    /// Symbols on the address capsule: plain, since macOS's vibrant greys come out white on light glass.
    static let symbol = dynamic(.black.withAlphaComponent(0.55), .white.withAlphaComponent(0.6))
    static let glyph = Color(nsColor: .textColor)
}

struct SafariTabStrip: View {
    let model: SafariTabsModel
    private var hovered: Int? { model.hovered }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                tab(item)
                if i < model.items.count - 1 {
                    // No hairline beside the raised tab or the one under the pointer.
                    let quiet = item.selected || model.items[i + 1].selected || hovered == item.id || hovered == model.items[i + 1].id
                    Rectangle().fill(SafariInk.divider).frame(width: 1, height: 16).opacity(quiet ? 0 : 1)
                }
            }
        }
        .frame(height: 32)
        .background(Capsule().fill(SafariInk.track))
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func tab(_ item: SafariTabItem) -> some View {
        let on = hovered == item.id
        ZStack {
            if item.selected {
                Capsule()
                    .fill(SafariInk.pill)
                    .shadow(color: .black.opacity(0.08), radius: 0.75, y: 0.75)
                    .overlay(Capsule().strokeBorder(SafariInk.pillEdge, lineWidth: 0.5))
                    .padding(1.5)
            } else if on {
                Capsule().fill(SafariInk.hover).padding(1.5)
            }
            HStack(spacing: 6) {
                icon(item)
                if !item.pinned {
                    Text(item.title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(.primary.opacity(item.selected ? 0.82 : 0.92))
                }
            }
            .padding(.horizontal, item.pinned ? 0 : 26)
            if on, !item.pinned {
                HStack {
                    Button { model.close(item.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(SafariInk.hover))
                    }
                    .buttonStyle(.plain)
                    .help("Close this tab")
                    Spacer()
                }
                .padding(.leading, 6)
            }
        }
        .frame(maxWidth: item.pinned ? 44 : .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { model.hovered = $0 ? item.id : (model.hovered == item.id ? nil : model.hovered) }
        .onTapGesture { model.select(item.id) }
        .help(item.title)
    }

    @ViewBuilder private func icon(_ item: SafariTabItem) -> some View {
        if let f = item.favicon {
            Image(nsImage: f).resizable().interpolation(.high).frame(width: 16, height: 16)
        } else {
            Image(systemName: item.title == "Start Page" || item.title == "Start" ? "star" : "globe")
                .font(.system(size: 13.5)).foregroundStyle(.secondary).frame(width: 16, height: 16)
        }
    }
}

/// The strip's view, laid over AppKit's tab bar (which cannot be hidden while there are tabs) and
/// over a title-bar accessory above it that makes up Safari's height, so the window keeps room for
/// both and the page starts below. AppKit's bar is made invisible (alpha 0) while covered; the strip
/// is transparent, so the title bar's own material shows through, as it does behind Safari's tabs. Empty parts move the window, as a tab bar's do.
final class SafariTabBar: NSView {
    static let height: CGFloat = 38
    let model = SafariTabsModel()
    /// Room above AppKit's bar, where AppKit puts title-bar accessories (Safari's bar is taller).
    let spacer = NSTitlebarAccessoryViewController()
    weak var native: NSView?
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("safariTabBar")
        let host = NSHostingView(rootView: SafariTabStrip(model: model))
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        let room = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 10))
        spacer.layoutAttribute = .bottom
        spacer.view = room
        spacer.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    /// Lays the strip over AppKit's tab bar and keeps it there as that bar moves, grows or hides.
    /// A window whose bar AppKit has not made yet (a tab not yet shown) gets only the room, so the
    /// page does not move when the tab comes forward.
    func cover(_ bar: NSView?, in window: NSWindow) {
        if !window.titlebarAccessoryViewControllers.contains(spacer) { window.addTitlebarAccessoryViewController(spacer) }
        // Already over this bar, in this window: only follow it. AppKit moves one bar between a
        // group's windows, so a strip can hold the bar while sitting in another window (hopper#2282).
        guard let bar, bar.superview != nil, !(native === bar && self.window === window && bar.window === window) else { follow(in: window); return }
        // The lowest view holding both the bar and the room: the bar's own container clips to 28 points.
        var below: NSView = bar
        while let up = below.superview, !spacer.view.isDescendant(of: up) { below = up }
        guard let parent = below.superview else { follow(in: window); return }
        native?.alphaValue = 1
        native = bar
        bar.alphaValue = 0  // its titles would show through the strip's see-through track
        removeFromSuperview()
        parent.addSubview(self, positioned: .above, relativeTo: below)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = [bar, spacer.view].map { v in
            v.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow(in: window) }
            }
        }
        follow(in: window)
    }

    /// AppKit's bar and the room AppKit puts between it and the toolbar, together; both only while
    /// the window shows tabs.
    func follow(in window: NSWindow) {
        let shown = window.tabGroup?.isTabBarVisible == true
        // Since macOS 26 AppKit leaves room of its own under the bar, in the accessory that holds it.
        let holder = native.map(Self.holder)
        let extra = max(0, Self.height - (holder?.frame.height ?? Self.lastHolder))
        if let h = holder?.frame.height, h > 0 { Self.lastHolder = h }
        if spacer.isHidden == shown { spacer.isHidden = !shown }
        if spacer.view.frame.height != extra { spacer.view.frame.size.height = extra }
        guard let bar = native, let holder, let parent = superview else { isHidden = true; return }
        var f = parent.convert(holder.bounds, from: holder)
        if shown, spacer.view.window === window {
            f = f.union(parent.convert(spacer.view.bounds, from: spacer.view))
        }
        frame = f
        isHidden = !shown || bar.superview == nil
    }

    /// The title-bar accessory AppKit's bar sits in (a private view; found by its class name), else the bar.
    private static func holder(of bar: NSView) -> NSView {
        var v: NSView = bar
        while let up = v.superview {
            if String(describing: type(of: up)).contains("AccessoryContainer") { return up }
            v = up
        }
        return bar
    }
    /// Its height when last seen, for a window whose bar is not made yet.
    private static var lastHolder: CGFloat = 28

    func remove() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        native?.alphaValue = 1
        native = nil
        removeFromSuperview()
        if let w = spacer.view.window, let i = w.titlebarAccessoryViewControllers.firstIndex(of: spacer) {
            w.removeTitlebarAccessoryViewController(at: i)
        }
    }

    /// AppKit's tab bar in a window's title bar (a private view; found by its class name).
    static func nativeBar(in window: NSWindow) -> NSView? {
        func find(_ v: NSView) -> NSView? {
            if v is SafariTabBar { return nil }
            if String(describing: type(of: v)) == "NSTabBar" { return v }
            for s in v.subviews { if let hit = find(s) { return hit } }
            return nil
        }
        return window.contentView?.superview.flatMap(find)
    }
}

extension Tab {
    /// Puts Safari's tab strip over this window's tab bar, or takes it away (the other looks).
    func applySafariTabs() {
        // Safari draws no line between the toolbar and its tabs; AppKit adds one over an accessory.
        window.titlebarSeparatorStyle = WindowLook.current == .safari ? .none : .automatic
        guard WindowLook.current == .safari else {
            safariTabs?.remove()
            safariTabs = nil
            return
        }
        let strip = safariTabs ?? SafariTabBar()
        safariTabs = strip
        strip.model.select = { [weak self] id in
            guard let self, let t = self.browser.tabs.values.first(where: { $0.id == id }) else { return }
            self.browser.select(t.window, from: self)
        }
        strip.model.close = { [weak self] id in
            self?.browser.tabs.values.first { $0.id == id }?.window.performClose(nil)
        }
        refreshSafariTabs()
    }

    /// Brings every strip in this tab's window up to date (titles, icons, which is selected), and
    /// finds AppKit's tab bar again, which it makes when a second tab arrives.
    func refreshSafariTabs() {
        guard WindowLook.current == .safari else { return }
        watchTabGroup()
        let windows = window.tabbedWindows ?? [window]
        let selected = window.tabGroup?.selectedWindow ?? window
        let tabs = windows.compactMap { browser.tab(for: $0) }
        let items = tabs.map { t in
            SafariTabItem(id: t.id, title: t.window.title, favicon: t.favicon, selected: t.window === selected, pinned: t.pinned)
        }
        for t in tabs {
            guard let strip = t.safariTabs else { continue }
            if strip.model.items != items { strip.model.items = items }
            strip.cover(SafariTabBar.nativeBar(in: t.window), in: t.window)
        }
        coverLater(selected, tries: 0)
    }

    /// AppKit makes or moves its bar into a newly selected window, and adds the room above it, a
    /// moment after the events that call `refreshSafariTabs`; with nothing else to call it the
    /// window kept no tab strip at all (hopper#2282). So while the front window shows tabs and its
    /// strip covers no bar there, look again a few times.
    private func coverLater(_ selected: NSWindow, tries: Int) {
        let delays: [Double] = [0.05, 0.15, 0.4, 1, 2.5]
        guard tries < delays.count, WindowLook.current == .safari, selected.tabGroup?.isTabBarVisible == true,
              let strip = browser.tab(for: selected)?.safariTabs else { return }
        if let bar = strip.native, bar.window === selected, strip.window === selected { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[tries]) { [weak self, weak selected] in
            MainActor.assumeIsolated {
                guard let self, let selected, selected.tabGroup?.selectedWindow === selected,
                      let t = self.browser.tab(for: selected), let s = t.safariTabs else { return }
                s.cover(SafariTabBar.nativeBar(in: selected), in: selected)
                self.coverLater(selected, tries: tries + 1)
            }
        }
    }

    /// Tabs come, go and change places by many routes (⌘T, a link, Claude, a drag between windows);
    /// the group says when, so the strip follows them all.
    private func watchTabGroup() {
        guard let group = window.tabGroup, group !== watchedGroup else { return }
        watchedGroup = group
        let changed: @Sendable (NSWindowTabGroup, Any) -> Void = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshSafariTabs() } }
        }
        tabGroupWatch = [
            group.observe(\.windows) { g, c in changed(g, c) },
            group.observe(\.selectedWindow) { g, c in changed(g, c) },
            group.observe(\.isTabBarVisible) { g, c in changed(g, c) },
        ]
    }
}
