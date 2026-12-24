import AppKit
import BrowserCore
import SwiftUI
import WebKit

// The window around the page (`look.window`, 31 October 2026), four to compare:
//
// - mac: the window as it was: macOS's own toolbar and the rounded address box.
// - safari: Safari 26, drawn in SwiftUI wherever it makes sense: back and forward, + and the tab
//   overview as shared glass capsules, Safari's rounded tab strip and the menus' few icons
//   (SafariTabs.swift), and an address capsule (glass, the site's icon on the left, reload on the
//   right, Safari's blue ring while typing). The typing itself stays the AppKit field, with its
//   suggestions, completion and settle.
// - flat: Claude's look (or the chosen style's): the bar painted in the style's paper with a
//   hairline under it, borderless buttons, a pill-shaped address field; no glass (INTERFACE K12).
// - clear: flat, with Apple's translucency where Apple puts it: the page scrolls under a blurred
//   bar washed with the paper.
//
// The bar is a view at the top of the window's content, under the (transparent) title bar, so the
// toolbar's items sit on it; the page's own layout is untouched.

enum WindowLook: String, CaseIterable {
    case mac, safari, flat, clear

    @MainActor static var current: WindowLook { WindowLook(rawValue: Look.setting("look.window")) ?? .mac }

    /// Drawn in the style's colours rather than macOS's.
    var themed: Bool { self == .flat || self == .clear }
}

/// What the bar behind the toolbar shows: nothing (mac, safari), the paper (flat), or a blur of the
/// page under a wash of the paper (clear).
final class LookBar: NSView {
    var look: WindowLook = .mac { didSet { if look != oldValue { rebuild() } } }
    /// Told when the bar's height may have changed (the tab bar came or went).
    var onLayout: (() -> Void)?
    private var blur: NSVisualEffectView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // The toolbar's items are above it in the title bar; clicks that reach it belong to the window.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { true }

    private func rebuild() {
        isHidden = !look.themed
        if look == .clear, blur == nil {
            let v = NSVisualEffectView()
            v.material = .headerView
            v.blendingMode = .withinWindow
            v.state = .active
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v, positioned: .below, relativeTo: nil)
            blur = v
        } else if look != .clear {
            blur?.removeFromSuperview()
            blur = nil
        }
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let r = MainActor.assumeIsolated { Look.resolved(dark: dark) }
        let paper = Look.color(r.colors["bg"]) ?? .windowBackgroundColor
        let line = Look.color(r.surfaces["line"]) ?? .separatorColor
        layer?.backgroundColor = (look == .clear ? paper.withAlphaComponent(0.6) : paper).cgColor
        // The hairline under the bar, as a border on the bottom edge only.
        let edge = layer?.sublayers?.first { $0.name == "hairline" } ?? {
            let l = CALayer()
            l.name = "hairline"
            layer?.addSublayer(l)
            return l
        }()
        edge.backgroundColor = line.cgColor
        edge.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1 / max(1, window?.backingScaleFactor ?? 2))
        edge.zPosition = 1
    }

    override func layout() {
        super.layout()
        needsDisplay = true
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: Safari's address capsule (SwiftUI)

/// What the capsule shows; the tab keeps it current.
@Observable @MainActor
final class SafariFieldModel {
    var favicon: NSImage?
    var loading = false
    var focused = false
    var empty = true
    var isPrivate = false
    var reload: () -> Void = {}
}

/// The capsule itself: the toolbar's glass on macOS 26, the quaternary fill before, and Safari's blue ring while
/// typing. It takes no clicks (the box under it starts editing).
struct SafariFieldBack: View {
    let model: SafariFieldModel

    var body: some View {
        ZStack {
            // macOS 26 puts the toolbar's own glass behind the box, as behind the buttons.
            if #unavailable(macOS 26.0) { Capsule().fill(.quaternary) }
            if model.isPrivate { Capsule().fill(Color.indigo.opacity(0.22)) }
            if model.focused {
                Capsule().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 3)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The site's icon at the left of the capsule (a globe until one arrives).
struct SafariFieldIcon: View {
    let model: SafariFieldModel

    var body: some View {
        Group {
            if let icon = model.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
            } else if model.empty {
                Image(systemName: "magnifyingglass").foregroundStyle(SafariInk.symbol)
            } else {
                Image(systemName: "globe").foregroundStyle(SafariInk.symbol)
            }
        }
        .font(.system(size: 13, weight: .regular))
        .frame(width: 20, height: 20)
        .allowsHitTesting(false)
    }
}

/// Reload, or stop while the page loads, at the right of the capsule (Safari's place for it).
struct SafariFieldReload: View {
    let model: SafariFieldModel

    var body: some View {
        Button(action: model.reload) {
            Image(systemName: model.loading ? "xmark" : "arrow.clockwise")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(SafariInk.symbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.loading ? "Stop loading this page" : "Reload this page")
        .opacity(model.empty || model.focused ? 0 : 1)
        .disabled(model.empty || model.focused)
    }
}

/// A hosting view that lets clicks through to the box (the capsule and the icon).
final class PassThroughHost<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension AddressBox {
    /// Puts Safari's SwiftUI capsule in the box, or takes it out.
    func wearSafari(_ on: Bool, model: SafariFieldModel) {
        let id = NSUserInterfaceItemIdentifier("safariChrome")
        let parts = subviews.filter { $0.identifier == id }
        if !on {
            parts.forEach { $0.removeFromSuperview() }
            tall.constant = AddressBox.onGlass ? 36 : 30
            inset(12, 12)
            return
        }
        tall.constant = 36
        guard parts.isEmpty else { return }
        let back = PassThroughHost(rootView: SafariFieldBack(model: model))
        back.sizingOptions = []   // it fills the box, and never sizes it
        let icon = PassThroughHost(rootView: SafariFieldIcon(model: model))
        let reload = NSHostingView(rootView: SafariFieldReload(model: model))
        for v in [back, icon, reload] as [NSView] {
            v.identifier = id
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(back, positioned: .below, relativeTo: nil)
        addSubview(icon)
        addSubview(reload)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: leadingAnchor), back.trailingAnchor.constraint(equalTo: trailingAnchor),
            back.topAnchor.constraint(equalTo: topAnchor), back.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            reload.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7), reload.centerYAnchor.constraint(equalTo: centerYAnchor),
            reload.widthAnchor.constraint(equalToConstant: 22), reload.heightAnchor.constraint(equalToConstant: 22),
        ])
        inset(34, 32)
    }
}

// MARK: Applying a look to a window

extension Tab {
    /// Sets this window's chrome to `look.window`: the bar behind the toolbar, the toolbar (rebuilt
    /// for Safari's items or borderless buttons), and the address box.
    func applyWindowLook() {
        let look = WindowLook.current
        window.titlebarAppearsTransparent = look.themed
        if look.themed, lookBar.superview == nil, let content = window.contentView,
           let guide = window.contentLayoutGuide as? NSLayoutGuide {
            content.addSubview(lookBar, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                lookBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                lookBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                lookBar.topAnchor.constraint(equalTo: content.topAnchor),
                lookBar.bottomAnchor.constraint(equalTo: guide.topAnchor),
            ])
        }
        lookBar.look = look
        lookBar.needsDisplay = true
        lookBar.onLayout = { [weak self] in self?.insetPage() }
        insetPage()
        safariField.isPrivate = isPrivate
        safariField.reload = { [weak self] in
            guard let self else { return }
            if self.webView.isLoading { self.webView.stopLoading() } else { self.webView.reload() }
        }
        addressBox.focusChanged = { [weak self] on in self?.safariField.focused = on }
        addressBox.wearSafari(look == .safari, model: safariField)
        addressBox.needsDisplay = true
        applyToolbar()
        fitAddress()
        applySafariTabs()
    }

    /// With the title bar transparent (flat, clear), WebKit no longer starts the page below the
    /// bar by itself, so the inset is set here from the bar's height; `toque click` and the rest
    /// count on the page starting there (Live.topInset). Mac and Safari give it back to WebKit.
    func insetPage() {
        guard #available(macOS 26.0, *) else { return }
        let auto = NSSelectorFromString("_setAutomaticallyAdjustsContentInsets:")
        if WindowLook.current.themed {
            let top = Live.topInset(self)
            if webView.obscuredContentInsets.top != top { webView.obscuredContentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0) }
            pageInsetSet = true
        } else if pageInsetSet {
            pageInsetSet = false
            // WebKit's private switch back to its own inset (as setOcclusionDetection calls one).
            if let m = class_getInstanceMethod(WKWebView.self, auto) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method_getImplementation(m), to: Setter.self)(webView, auto, true)
            } else {
                webView.obscuredContentInsets = NSEdgeInsets(top: Live.topInset(self), left: 0, bottom: 0, right: 0)
            }
        }
    }

    /// Keeps Safari's capsule showing this page's icon and loading state.
    func refreshSafariField() {
        safariField.favicon = favicon
        safariField.loading = webView.isLoading
        safariField.empty = isStartPage
    }
}

// MARK: Timing (`toque bench`)

/// Times the window's work in each look, in a hidden window of its own: making a window, resizing
/// it, switching between two tabs, focusing the address bar, and changing look. Each is the main
/// thread's time until AppKit has laid out and drawn (Core Animation's commit included); the
/// compositing of glass on the GPU is not in it.
@MainActor
enum WindowBench {
    static func run(rounds: Int, looks: [WindowLook]) async -> (json: [[String: Any]], text: String) {
        let saved = Look.previewing["look.window"]
        defer { Look.previewing["look.window"] = saved; Look.apply() }
        var rows: [[String: Any]] = []
        var lines = ["look      open   resize  switch  focus  restyle   (ms, median of \(rounds))"]
        for look in looks {
            Look.previewing["look.window"] = look.rawValue
            Look.apply()
            var open: [Double] = [], resize: [Double] = [], swap: [Double] = [], focus: [Double] = [], restyle: [Double] = []
            for _ in 0..<rounds {
                var t0 = CACurrentMediaTime()
                let a = Browser.shared.newWindow(url: nil, show: false)
                a.owner = "claude"; a.note = "bench"
                draw(a.window)
                open.append(ms(since: t0))

                let start = a.window.frame
                var steps: [Double] = []
                for i in 0..<12 {
                    var f = start
                    f.size.width = i % 2 == 0 ? 1000 : 1320
                    f.size.height = i % 2 == 0 ? 760 : 860
                    t0 = CACurrentMediaTime()
                    a.window.setFrame(f, display: true)
                    draw(a.window)
                    steps.append(ms(since: t0))
                }
                resize.append(median(steps))

                let b = Browser.shared.newTab(url: nil, beside: a, select: false)
                b.owner = "claude"; b.note = "bench"
                if b.window.tabGroup !== a.window.tabGroup { a.window.addTabbedWindow(b.window, ordered: .above) }
                guard a.window.tabbedWindows?.count == 2 else { b.window.close(); a.window.close(); continue }
                draw(a.window)
                var switches: [Double] = []
                for i in 0..<6 {
                    let to = i % 2 == 0 ? b.window : a.window
                    t0 = CACurrentMediaTime()
                    a.window.tabGroup?.selectedWindow = to
                    draw(to)
                    switches.append(ms(since: t0))
                }
                swap.append(median(switches))

                let front = a.window.tabGroup?.selectedWindow === b.window ? b : a
                t0 = CACurrentMediaTime()
                front.window.makeFirstResponder(front.address)
                draw(front.window)
                focus.append(ms(since: t0))
                front.window.makeFirstResponder(front.webView)

                // Changing to the next look and back, for this window alone.
                let other = WindowLook.allCases[(WindowLook.allCases.firstIndex(of: look)! + 1) % WindowLook.allCases.count]
                t0 = CACurrentMediaTime()
                Look.previewing["look.window"] = other.rawValue
                front.applyWindowLook()
                draw(front.window)
                Look.previewing["look.window"] = look.rawValue
                front.applyWindowLook()
                draw(front.window)
                restyle.append(ms(since: t0) / 2)

                b.window.close()
                a.window.close()
                try? await Task.sleep(for: .milliseconds(150))
            }
            let row: [String: Any] = ["look": look.rawValue, "open": median(open), "resize": median(resize),
                                      "switch": median(swap), "focus": median(focus), "restyle": median(restyle)]
            rows.append(row)
            func f(_ x: Double) -> String { String(format: "%6.1f", x) }
            lines.append(look.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)
                         + f(median(open)) + "  " + f(median(resize)) + "  " + f(median(swap)) + "  " + f(median(focus)) + "  " + f(median(restyle)))
        }
        return (rows, lines.joined(separator: "\n"))
    }

    private static func draw(_ w: NSWindow) {
        w.contentView?.superview?.layoutSubtreeIfNeeded()
        w.displayIfNeeded()
        CATransaction.flush()
    }

    private static func ms(since t0: CFTimeInterval) -> Double { (CACurrentMediaTime() - t0) * 1000 }

    private static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
