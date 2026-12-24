import AppKit
import BrowserCore
import WebKit

// Find in page (⌘F): the bar above the page.

/// The find bar above the page.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    weak var tab: Tab?
    /// Holds the room above it down to the toolbar's bottom edge while it shows.
    var pin: NSLayoutConstraint?
    override var isHidden: Bool { didSet { pin?.isActive = !isHidden } }
    var notFound = false { didSet { status.stringValue = notFound ? "Not found" : "" } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.placeholderString = "Find in page"
        field.delegate = self
        field.target = self
        field.action = #selector(search(_:))
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        let done = NSButton(title: "Done", target: self, action: #selector(close(_:)))
        done.bezelStyle = .push
        done.controlSize = .small
        let row = NSStackView(views: [field, status, NSView(), done])
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(equalToConstant: 260),
        ])
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func search(_ sender: Any?) {
        let back = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        Task { await tab?.find(field.stringValue, backwards: back) }
    }

    @objc func close(_ sender: Any?) {
        isHidden = true
        if let t = tab { t.window.makeFirstResponder(t.webView) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { close(nil); return true }
        return false
    }
}
