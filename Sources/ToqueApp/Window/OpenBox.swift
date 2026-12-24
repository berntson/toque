import AppKit
import BrowserCore

// With `address.bar` off a window shows only its tabs. ⌘L, ⌘O, ⌘T and a new window lift the tab's
// own address box (the field, its suggestions, the grey completion, Return) into a floating box
// over the top of the page, in the same window; going somewhere, Esc or a click on the page puts
// it back in the (hidden) toolbar.

/// The floating box the address box sits in while it is out.
final class OpenBox: NSVisualEffectView {
    init() {
        super.init(frame: .zero)
        material = .popover
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 14
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
}

extension Tab {
    /// Shows or hides the toolbar for `address.bar`.
    func applyAddressBar() {
        let show = Settings.bool("address.bar")
        if window.toolbar?.isVisible != show { window.toolbar?.isVisible = show }
        if show { closeOpenBox(refocus: false) }
    }

    func showOpenBox() {
        guard let content = window.contentView else { return }
        if openBox == nil {
            let box = OpenBox()
            // The real box leaves the (hidden) toolbar; the toolbar keeps a stand-in.
            items[Tab.addressID]?.view = AddressBox(field: AddressField())
            addressBox.removeFromSuperview()
            addressBox.fit.isActive = false   // the box sets its width here
            box.addSubview(addressBox)
            // A soft shadow under the box, drawn by a layer behind it (the box clips its own).
            let shade = NSView()
            shade.translatesAutoresizingMaskIntoConstraints = false
            shade.wantsLayer = true
            shade.layer?.cornerRadius = 14
            shade.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            shade.layer?.shadowColor = NSColor.black.cgColor
            shade.layer?.shadowOpacity = 0.28
            shade.layer?.shadowRadius = 16
            shade.layer?.shadowOffset = CGSize(width: 0, height: -5)
            content.addSubview(shade, positioned: .above, relativeTo: nil)
            content.addSubview(box, positioned: .above, relativeTo: shade)
            let width = box.widthAnchor.constraint(equalToConstant: 680)
            width.priority = .defaultHigh
            NSLayoutConstraint.activate([
                width,
                box.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
                box.heightAnchor.constraint(equalToConstant: 52),
                box.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                box.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 56),
                shade.leadingAnchor.constraint(equalTo: box.leadingAnchor), shade.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                shade.topAnchor.constraint(equalTo: box.topAnchor), shade.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                addressBox.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 11),
                addressBox.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
                addressBox.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            openBox = box
            openBoxShade = shade
            openBoxEndObserver = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: address, queue: .main) { [weak self] _ in
                // Typing left the field (a click on the page, another window): put the box away,
                // once a click on a suggestion has landed.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.closeOpenBox(refocus: false) } }
            }
        }
        window.makeFirstResponder(address)
        address.currentEditor()?.selectAll(nil)
    }

    /// Puts the box back in the toolbar; REFOCUS returns typing to the page.
    func closeOpenBox(refocus: Bool = true) {
        guard let box = openBox else { return }
        openBox = nil
        if let o = openBoxEndObserver { NotificationCenter.default.removeObserver(o); openBoxEndObserver = nil }
        addressBox.removeFromSuperview()
        box.removeFromSuperview()
        openBoxShade?.removeFromSuperview()
        openBoxShade = nil
        addressBox.fit.isActive = true
        items[Tab.addressID]?.view = addressBox
        if refocus { window.makeFirstResponder(webView) }
    }
}
