import AppKit
import BrowserCore
import WebKit

// The address box in the toolbar: the field, what it shows while not being typed in, its loading line.

/// The address field: an NSTextField that selects everything when clicked into, like Safari's.
final class AddressField: NSTextField {
    /// Told when editing starts and ends (the box draws the focus ring).
    var onFocus: ((Bool) -> Void)?
    private(set) var editing = false
    /// Set when Return opens a page: the end of editing animates the address to the middle.
    var settleAnimated = false
    /// The whole address, shown while editing.
    var full = ""
    /// What shows when not editing: the site, as Safari does (Tab.addressDisplay).
    var display = "" { didSet { if !editing && !settling { stringValue = display; alignment = display.isEmpty ? .left : .center } } }
    /// True while the settle animation draws the address; the field stays empty meanwhile.
    var settling = false

    /// The hint in the empty field, brighter than macOS's faint default but lighter than typed text.
    var placeholder = "" { didSet { showPlaceholder() } }

    /// Plain black or white, not macOS's label colours: in the toolbar those drew near-white on the
    /// light box, the hint and the site alike (light mode, macOS 26).
    var ink: NSColor {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
    }

    /// (A separate step: Swift runs no didSet for a value set in the class's own init.)
    private func showPlaceholder() {
        textColor = ink.withAlphaComponent(0.85)
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: font ?? .systemFont(ofSize: 13.5), .foregroundColor: ink.withAlphaComponent(0.5)])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showPlaceholder()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBezeled = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 13.5)
        placeholder = "Search or enter address"
        showPlaceholder()
        lineBreakMode = .byTruncatingTail
        usesSingleLineMode = true
        cell?.isScrollable = true
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func becomeFirstResponder() -> Bool {
        // The whole address replaces the site before editing starts: setting the text once the
        // field editor is in place ends the editing at once (⌘L on a website lost the keyboard).
        let showFull = !full.isEmpty && stringValue == display
        if showFull { stringValue = full; alignment = .left }
        let ok = super.becomeFirstResponder()
        if !ok, showFull { stringValue = display; alignment = .center }
        if ok {
            editing = true
            alignment = .left
            onFocus?(true)
            DispatchQueue.main.async { self.currentEditor()?.selectAll(nil) }
        }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        editing = false
        (superview as? AddressBox)?.hideCompletion()
        if settleAnimated, !display.isEmpty, let box = superview as? AddressBox {
            settleAnimated = false
            box.settle(display)
        } else {
            settleAnimated = false
            stringValue = display
            alignment = display.isEmpty ? .left : .center
        }
        onFocus?(false)
    }
}

/// The rounded, filled box the address field sits in, so it stands out from the toolbar the way
/// Safari's does. It draws the focus ring while the field is being edited.
final class AddressBox: NSView {
    let field: AddressField
    private var focused = false { didSet { needsDisplay = true } }
    /// 0 when idle; otherwise WebKit's estimate of how far the page has loaded. The line along the
    /// bottom does not jump to each estimate: it glides toward where loading is predicted to be.
    var progress: Double = 0 { didSet { if progress != oldValue { progressChanged(from: oldValue) } } }
    private let track = CALayer(), bar = CALayer()
    private var link: CADisplayLink?
    private var shown = 0.0, finishing = false
    private var real = 0.0, realAt = 0.0, rate = 0.0, lastTick = 0.0
    var isPrivate = false { didSet { needsDisplay = true } }
    /// Told when typing starts and ends (Safari's capsule draws its ring).
    var focusChanged: ((Bool) -> Void)?
    /// The grey rest of the top hit after what was typed ("appl" → "e.com — Apple").
    private let completion = NSTextField(labelWithString: "")
    /// Where the field's text starts inside the box (the field's inset plus the cell's padding).
    private var textX: CGFloat { field.frame.minX + 2 }

    var completionText: String { completion.isHidden ? "" : completion.stringValue }

    func showCompletion(typed: String, rest: String) {
        let font = field.font ?? .systemFont(ofSize: 13.5)
        completion.font = font
        completion.textColor = field.ink.withAlphaComponent(0.35)
        completion.stringValue = rest
        completion.sizeToFit()
        let x = textX + (typed as NSString).size(withAttributes: [.font: font]).width
        guard x + 20 < bounds.maxX else { hideCompletion(); return }
        completion.frame = NSRect(x: x, y: field.frame.minY, width: min(completion.frame.width, bounds.maxX - x - 10), height: field.frame.height)
        completion.isHidden = false
    }

    func hideCompletion() { completion.isHidden = true }

    /// Safari's settle after Return: the address, drawn where it was typed, slides to the middle.
    func settle(_ text: String) {
        // The text is drawn once into a layer and moved by Core Animation, off the main thread, so
        // the slide stays smooth while the page starts loading.
        let label = NSTextField(labelWithString: text)
        label.font = field.font ?? .systemFont(ofSize: 13.5)
        label.textColor = field.textColor ?? .labelColor
        label.appearance = effectiveAppearance
        label.sizeToFit()
        guard let rep = label.bitmapImageRepForCachingDisplay(in: label.bounds) else { return }
        label.cacheDisplay(in: label.bounds, to: rep)
        let image = NSImage(size: label.bounds.size)
        image.addRepresentation(rep)
        guard let host = layer else { return }
        let size = label.bounds.size
        let y = field.frame.minY + (field.frame.height - size.height) / 2
        let from = NSPoint(x: textX + size.width / 2, y: y + size.height / 2)
        let to = NSPoint(x: bounds.midX, y: from.y)
        let moving = CALayer()
        moving.contents = image
        moving.contentsScale = window?.backingScaleFactor ?? 2
        moving.bounds = CGRect(origin: .zero, size: size)
        moving.position = to
        host.addSublayer(moving)
        field.settling = true
        field.stringValue = ""
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { moving.removeFromSuperlayer(); return }
                self.field.settling = false
                if !self.field.editing {
                    self.field.stringValue = self.field.display
                    self.field.alignment = self.field.display.isEmpty ? .left : .center
                }
                // Swap after the field has drawn, so the text never blinks.
                DispatchQueue.main.async { moving.removeFromSuperlayer() }
            }
        }
        let slide = CABasicAnimation(keyPath: "position")
        slide.fromValue = NSValue(point: from)
        slide.toValue = NSValue(point: to)
        slide.duration = 0.16
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        moving.add(slide, forKey: "slide")
        CATransaction.commit()
    }

    /// Its width in the toolbar, set by `Tab.fitAddress` as the window changes size.
    lazy var fit = widthAnchor.constraint(equalToConstant: AddressBox.natural)
    /// 30 points; 36 in the Safari look and on the toolbar's glass, as Safari 26's field is.
    lazy var tall = heightAnchor.constraint(equalToConstant: 30)
    static let natural: CGFloat = 640, least: CGFloat = 240

    private lazy var lead = field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
    private lazy var trail = field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)

    /// Room for the text inside the box (Safari's capsule keeps its icon and reload button clear).
    func inset(_ left: CGFloat, _ right: CGFloat) {
        lead.constant = left
        trail.constant = -right
    }

    /// Since macOS 26 the toolbar puts a glass capsule behind the box, as behind the buttons; the flat
    /// looks take theirs off and draw their own field.
    static var onGlass: Bool {
        if #available(macOS 26.0, *) { return !WindowLook.current.themed }
        return false
    }

    /// The box's corner: 10 on the older macOS toolbar, else a pill.
    private var radius: CGFloat {
        WindowLook.current == .mac && !AddressBox.onGlass ? 10 : (bounds.height - 2) / 2
    }

    init(field: AddressField) {
        self.field = field
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 30))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true   // for the settle slide and the loading line
        track.cornerRadius = 10
        track.masksToBounds = true
        track.addSublayer(bar)
        layer?.addSublayer(track)
        addSubview(field)
        completion.isHidden = true
        addSubview(completion)
        field.onFocus = { [weak self] on in self?.focused = on; self?.focusChanged?(on) }
        fit.priority = .init(999)
        NSLayoutConstraint.activate([
            tall,
            widthAnchor.constraint(greaterThanOrEqualToConstant: AddressBox.least),
            widthAnchor.constraint(lessThanOrEqualToConstant: 780),
            fit,
            lead, trail,
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        track.cornerRadius = radius
        // Safari's capsule is drawn in SwiftUI under the field (WindowLook.swift); only the loading line is ours.
        let safari = subviews.contains { $0.identifier?.rawValue == "safariChrome" }
        if safari {
            bar.backgroundColor = NSColor.controlAccentColor.cgColor
            return
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
        // macOS's colours for Apple's style; otherwise the chosen theme's field colours.
        let themed = Look.field(dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let accent = themed?.accent ?? .controlAccentColor
        (isPrivate ? NSColor.systemIndigo.withAlphaComponent(0.28) : themed?.fill ?? .quaternaryLabelColor).setFill()
        if !AddressBox.onGlass || isPrivate { path.fill() }
        path.lineWidth = focused ? 2 : 1
        (focused ? (themed?.accent ?? .keyboardFocusIndicatorColor) : themed?.edge ?? .separatorColor).setStroke()
        if !AddressBox.onGlass || focused { path.stroke() }
        bar.backgroundColor = accent.cgColor
    }

    override func layout() {
        super.layout()
        track.frame = bounds.insetBy(dx: 1, dy: 1)
        placeBar()
    }

    // MARK: The loading line

    /// Each new estimate updates the predicted loading speed (smoothed, so one slow or fast step
    /// does not throw it); the end of loading sends the line quickly to the end, then fades it.
    private func progressChanged(from old: Double) {
        let now = CACurrentMediaTime()
        if progress > 0 {
            if old == 0 || finishing {
                shown = 0; finishing = false; rate = 0.35
                bar.removeAllAnimations(); bar.opacity = 1
            } else {
                let step = (progress - real) / max(now - realAt, 0.05)
                rate = rate * 0.6 + max(0, step) * 0.4
            }
            real = progress; realAt = now
        } else {
            finishing = shown > 0
            if !finishing { shown = 0; placeBar() }
        }
        startTicking()
    }

    private func startTicking() {
        guard link == nil else { return }
        guard window != nil, window!.isShown else {
            // Nobody sees a hidden window's line: settle at once.
            if finishing || progress == 0 { shown = 0; finishing = false } else { shown = progress }
            placeBar()
            return
        }
        lastTick = CACurrentMediaTime()
        link = displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }

    private func stopTicking() { link?.invalidate(); link = nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopTicking() }   // the link holds the box
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTick, 0), 0.1)
        lastTick = now
        if finishing {
            shown += (1 - shown) * (1 - exp(-dt * 16))
            if shown > 0.995 {
                shown = 1; finishing = false; stopTicking(); placeBar()
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.3)
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.progress == 0 else { return }
                        self.shown = 0; self.placeBar()
                    }
                }
                bar.opacity = 0
                CATransaction.commit()
                return
            }
        } else if progress > 0 {
            // Where loading should be by now at the recent speed, never far ahead of WebKit, plus
            // a slow creep so the line never looks stuck while the server thinks.
            let predicted = min(real + rate * (now - realAt) * 0.8, real + 0.2, 0.94)
            var goal = max(real, predicted)
            if shown < 0.9 { goal = max(goal, shown + (0.9 - shown) * 0.12 * dt) }
            // Eased, and never faster than the whole width in 0.8 s, so a big jump in WebKit's
            // estimate (a redirect, a cached page) reads as a quick glide, not a leap (hopper#252).
            if goal > shown { shown += min((goal - shown) * (1 - exp(-dt * 5)), dt * 1.25) }
        } else {
            stopTicking()
        }
        placeBar()
    }

    private func placeBar() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: 0, y: 0, width: track.bounds.width * min(1, shown), height: 2.5)
        CATransaction.commit()
    }

    /// A click anywhere in the box edits the address.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}
