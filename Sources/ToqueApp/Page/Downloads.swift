import AppKit
import BrowserCore
import UniformTypeIdentifiers
import WebKit

// Downloads: saved to the downloads folder (or asked, if the setting says so) with a name that
// does not overwrite anything, recorded in the database, shown at browser://downloads and by
// `toque downloads`. The app has file quarantine on, so downloaded files get Gatekeeper's checks.
// As in Safari, a downloads button appears at the end of the toolbar once something downloads (a bar
// under its arrow fills as it goes) and opens a list: each file's icon, progress, show in Finder or retry, Clear.
// The list keeps itself short (setting `downloads.removeFromList`: after a day, once finished, or
// when Toque quits; at most 20 entries), and with nothing on it the button goes away.

@MainActor
final class Downloads: NSObject, WKDownloadDelegate {
    struct Item {
        let id: Int
        var path: String = ""
        var progress: Progress?
        var state = "running"
        /// Held while it runs: WebKit keeps no download alive by itself, and one nobody holds (a
        /// `toque download` that timed out) stops dead but stays "running" on the list (hopper#619).
        var download: WKDownload?
        /// The tab it came from, so Retry downloads with the same cookies.
        weak var webView: WKWebView?
        /// The file the user chose to replace; the download goes beside it and takes its place when done.
        var replaces: String?
        var url = ""
        /// The tab that started it (`toque downloads --tab ID`).
        var tab: Int?
        /// That tab's own folder; the tab may be gone (an empty pop-up) before the file is placed.
        var folder: URL?
        var finishedAt: Date?
        /// What WebKit kept of a failed download, so Retry can resume it.
        var resumeData: Data?
        var name: String { if let replaces { return (replaces as NSString).lastPathComponent }; return path.isEmpty ? (URL(string: url)?.lastPathComponent ?? "Download") : (path as NSString).lastPathComponent }
    }
    /// Every download of this run by a number of its own: a finished one's object is gone, and WebKit
    /// uses its address again. `keys` finds a running one.
    private var items: [Int: Item] = [:]
    private var keys: [ObjectIdentifier: Int] = [:]
    private var next = 1
    /// Downloads in a private window are never written down: numbers below zero, on this list only.
    private var unwritten = -1
    /// What the toolbar's list shows, oldest first, until Clear.
    private var shown: [Int] = []
    private var ticker: Timer?
    private var sweeper: Timer?
    /// A retried download goes where its failed attempt was, replacing the partial file it left.
    private var retryPaths: [Int: String] = [:]
    /// The longest the toolbar's list gets; older finished entries drop off.
    static let cap = 20

    /// Starts following a download; `replacing` puts it where a failed one was (Retry).
    func track(_ download: WKDownload, actor: String, replacing old: Int? = nil) {
        download.delegate = self
        let previous = old.flatMap { items[$0] }
        let url = download.originalRequest?.url?.absoluteString ?? ""
        let tab = Browser.shared.tabs.values.first { $0.webView === download.webView }
        let id: Int
        if download.webView?.configuration.websiteDataStore.isPersistent == false { id = unwritten; unwritten -= 1 }
        else { id = (try? Browser.shared.store.startDownload(url: url, actor: actor)) ?? 0 }
        let key = next
        next += 1
        keys[ObjectIdentifier(download)] = key
        items[key] = Item(id: id, progress: download.progress, download: download, webView: download.webView, url: url, tab: tab?.id, folder: tab?.downloadFolder)
        items[key]?.replaces = previous?.replaces
        if let old, let i = shown.firstIndex(of: old) {
            shown[i] = key
            if let o = previous, o.state == "failed", !o.path.isEmpty { retryPaths[key] = o.path }
        } else { shown.append(key) }
        if sweeper == nil {
            sweeper = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
                MainActor.assumeIsolated { Browser.shared.downloads.sweep() }
            }
        }
        Browser.shared.pages.notify(["downloads"])
        changed()
        // Progress for the button and the list while anything runs.
        if ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let d = Browser.shared.downloads
                    d.sample()
                    d.changed()
                    if d.running.isEmpty { d.ticker?.invalidate(); d.ticker = nil }
                }
            }
        }
    }

    /// The list, newest first.
    var list: [Item] { shown.reversed().compactMap { items[$0] } }

    /// Each running download's speed in bytes a second, smoothed over one-second samples so the
    /// figure and the time left don't jump about, as Safari's.
    private var speeds: [Int: (at: Date, bytes: Int64, rate: Double)] = [:]

    func sample() {
        let now = Date()
        for i in items.values where i.state == "running" {
            let bytes = i.progress?.completedUnitCount ?? 0
            guard let s = speeds[i.id] else { speeds[i.id] = (now, bytes, 0); continue }
            let dt = now.timeIntervalSince(s.at)
            guard dt >= 1 else { continue }
            let rate = Double(max(0, bytes - s.bytes)) / dt
            speeds[i.id] = (now, bytes, s.rate == 0 ? rate : 0.7 * s.rate + 0.3 * rate)
        }
        speeds = speeds.filter { id, _ in items.values.contains { $0.id == id && $0.state == "running" } }
    }

    func speed(_ id: Int) -> Double? { speeds[id].flatMap { $0.rate > 0 ? $0.rate : nil } }

    /// All running downloads together, 0–1, or nil when none runs. Only downloads whose size is
    /// known count, so one of unknown size can't push the ring past its end or back (hopper#251).
    var overall: Double? {
        let r = list.filter { $0.state == "running" }
        guard !r.isEmpty else { return nil }
        let sized = r.filter { ($0.progress?.totalUnitCount ?? 0) > 0 }
        let total = sized.reduce(Int64(0)) { $0 + ($1.progress?.totalUnitCount ?? 0) }
        let done = sized.reduce(Int64(0)) { $0 + min($1.progress?.completedUnitCount ?? 0, $1.progress?.totalUnitCount ?? 0) }
        return total > 0 ? Double(done) / Double(total) : 0
    }

    /// Takes finished and failed downloads off the list (the history at browser://downloads keeps them).
    func clear() {
        shown.removeAll { items[$0]?.state != "running" }
        changed()
    }

    /// Keeps the list short: drops what the setting says has had its time, then the oldest
    /// finished entries beyond the cap. Never touches the files.
    func sweep() {
        let policy = Settings.string("downloads.removeFromList")
        let before = shown.count
        shown.removeAll { key in
            guard let i = items[key], i.state != "running" else { return false }
            switch policy {
            case "finished": return i.state == "done"
            case "quit": return false
            default: return (i.finishedAt ?? .distantFuture) < Date().addingTimeInterval(-86400)
            }
        }
        while shown.count > Self.cap, let i = shown.firstIndex(where: { items[$0]?.state != "running" }) { shown.remove(at: i) }
        if shown.count != before { changed() }
    }

    /// Stops a running download. WebKit tells the delegate nothing when we cancel, so it is marked
    /// failed here, with what WebKit kept, and the row offers Retry from where it stopped (hopper#619).
    func cancel(_ item: Item) {
        guard let download = item.download else { return }
        download.cancel { data in
            MainActor.assumeIsolated {
                if let key = self.keys[ObjectIdentifier(download)] { self.items[key]?.resumeData = data }
                self.finish(download, state: "failed")
            }
        }
    }

    /// Stops running download `id`; false when no download with that id is running.
    @discardableResult
    func cancel(id: Int) -> Bool {
        guard let item = items.values.first(where: { $0.id == id && $0.state == "running" }) else { return false }
        cancel(item)
        return true
    }

    /// Tries a failed download again, from where it stopped when WebKit kept enough, in the tab it
    /// came from (else the front tab), in the same place on the list (hopper#249).
    func retry(_ item: Item) {
        guard let key = items.first(where: { $0.value.id == item.id })?.key,
              let webView = item.webView ?? Browser.shared.frontTab?.webView ?? Browser.shared.tabs.values.first?.webView else { return }
        let start: (WKDownload) -> Void = { d in MainActor.assumeIsolated { self.track(d, actor: Person.id, replacing: key) } }
        if let data = item.resumeData {
            webView.resumeDownload(fromResumeData: data) { start($0) }
        } else if let url = URL(string: item.url) {
            webView.startDownload(using: URLRequest(url: url)) { start($0) }
        }
    }

    /// The toolbar buttons and an open list redraw.
    func changed() {
        for t in Browser.shared.tabs.values { t.refreshDownloadsItem() }
        DownloadsList.current?.reload()
    }

    var running: [[String: Any]] {
        items.values.filter { $0.state == "running" }.map { i in
            ["id": i.id, "path": i.path, "fraction": i.progress?.fractionCompleted ?? 0,
             "bytes": i.progress?.completedUnitCount ?? 0, "total": i.progress?.totalUnitCount ?? -1]
        }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        // A scratch instance keeps its downloads in its own home, unless told where: never among the user's.
        let set = Settings.string("downloads.folder")
        let folder = Paths.isScratch && set == "~/Downloads" ? Paths.home.appendingPathComponent("downloads")
            : URL(fileURLWithPath: (set as NSString).expandingTildeInPath)
        guard let key = keys[ObjectIdentifier(download)] else { completionHandler(nil); return }
        let finish: (URL?) -> Void = { url in
            if let url {
                self.items[key]?.path = url.path
                if let id = self.items[key]?.id, id > 0 { try? Browser.shared.store.updateDownload(id: id, path: url.path) }
            }
            completionHandler(url)
        }
        if let again = retryPaths.removeValue(forKey: key) {
            // Its own partial file from the failed attempt (`track` takes only a failed entry's own
            // path), never anything else's. First, so a tab with a folder of its own, or the ask
            // setting, does not start a 'name 2' beside it (hopper#638).
            try? FileManager.default.removeItem(atPath: again)
            finish(URL(fileURLWithPath: again))
            return
        }
        // A tab with a folder of its own (`toque new --downloads DIR`) never asks and never uses the
        // downloads folder: its downloads stay apart from everyone else's.
        if let own = items[key]?.folder {
            try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            finish(unique(own.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)))
            return
        }
        if Settings.bool("downloads.ask"), let window = Browser.shared.frontTab?.window, NSApp.isActive {
            let panel = NSSavePanel()
            panel.directoryURL = folder
            panel.nameFieldStringValue = Self.fitting(suggestedFilename)
            panel.beginSheetModal(for: window) { r in
                MainActor.assumeIsolated {
                    guard r == .OK, let url = panel.url else { finish(nil); return }
                    // WebKit will not write over a file. The one being replaced stays until the new one is whole.
                    guard FileManager.default.fileExists(atPath: url.path) else { finish(url); return }
                    self.items[key]?.replaces = url.path
                    finish(self.unique(url.deletingLastPathComponent().appendingPathComponent(Self.fitting(url.lastPathComponent + ".download"))))
                }
            }
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        finish(unique(folder.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)))
    }

    /// A name the disk takes (255 bytes), with room for a number, its extension kept.
    static func fitting(_ name: String) -> String {
        guard name.utf8.count > 245 else { return name }
        let ext = (name as NSString).pathExtension
        let tail = ext.isEmpty || ext.utf8.count > 20 ? "" : "." + ext
        var base = tail.isEmpty ? name : String(name.dropLast(tail.count))
        while base.utf8.count + tail.utf8.count > 245 { base.removeLast() }
        return base + tail
    }

    private func unique(_ url: URL) -> URL {
        let url = url.deletingLastPathComponent().appendingPathComponent(Self.fitting(url.lastPathComponent))
        var candidate = url
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    func downloadDidFinish(_ download: WKDownload) { finish(download, state: "done") }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let key = keys[ObjectIdentifier(download)] { items[key]?.resumeData = resumeData }
        finish(download, state: "failed")
    }

    private func finish(_ download: WKDownload, state: String) {
        guard let key = keys.removeValue(forKey: ObjectIdentifier(download)), var item = items[key], item.state == "running" else { return }
        item.state = state
        if state == "done", let old = item.replaces {
            let target = URL(fileURLWithPath: old)
            if (try? FileManager.default.replaceItemAt(target, withItemAt: URL(fileURLWithPath: item.path))) != nil {
                item.path = old
                if item.id > 0 { try? Browser.shared.store.updateDownload(id: item.id, path: old) }
            }
            item.replaces = nil
        }
        item.finishedAt = Date()
        item.download = nil
        items[key] = item
        let size = (try? FileManager.default.attributesOfItem(atPath: item.path)[.size] as? Int) ?? Int(item.progress?.completedUnitCount ?? 0)
        defer { sweep(); changed() }
        if item.id > 0 { try? Browser.shared.store.updateDownload(id: item.id, bytes: size, state: state) }
        if state == "done" {
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: item.path)
        }
        Browser.shared.pages.notify(["downloads"])
    }

    /// Waits until this download finishes or fails (nil if the timeout passes first).
    func wait(for download: WKDownload, timeout: Double) async -> Item? {
        guard let key = keys[ObjectIdentifier(download)] else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let i = items[key], i.state != "running" { return i }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// Waits until download `id` is no longer running (or the timeout passes).
    func wait(timeout: Double, for id: Int) async {
        let deadline = Date().addingTimeInterval(timeout)
        while running.contains(where: { $0["id"] as? Int == id }) && Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Waits until no download is running (or the timeout passes).
    func wait(timeout: Double) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !running.isEmpty && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }
}

/// The toolbar's downloads button, as Safari's: a down arrow, and while anything downloads the arrow
/// rises and a small bar under it fills, so a download that has just started shows at once. The
/// bar never stands alone: its tooltip and VoiceOver value say the percentage (ICONS rule 15).
final class DownloadsButton: NSButton {
    var fraction: Double? {
        didSet {
            guard fraction != oldValue else { return }
            if (fraction == nil) != (oldValue == nil) { image = fraction == nil ? Self.arrow : Self.raisedArrow }
            needsDisplay = true
            let percent = fraction.map { "\(Int((max(0, min(1, $0)) * 100).rounded()))%" }
            toolTip = percent.map { "Downloads \($0)" } ?? "Downloads"
            setAccessibilityValue(percent)
        }
    }

    private static let symbol = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "Downloads")!
        .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))!
    static let arrow = symbol
    /// The arrow drawn higher in a taller image, leaving room for the bar; a template, so it takes
    /// the toolbar's tint like the plain one.
    static let raisedArrow: NSImage = {
        let s = symbol.size
        let image = NSImage(size: NSSize(width: s.width, height: s.height + 7), flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: 7, width: s.width, height: s.height))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Downloads"
        return image
    }()

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 24))
        bezelStyle = .texturedRounded
        isBordered = true
        title = ""
        image = Self.arrow
        imagePosition = .imageOnly
        toolTip = "Downloads"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let f = fraction else { return }
        // A capsule under the arrow: a faint track, filled from the left in the accent colour. A
        // sliver shows from the start, before the size is known.
        // Arrow and bar sit together as one group centred on the button, 4 points apart, as Safari's.
        let track = NSRect(x: (bounds.width - 20) / 2, y: isFlipped ? bounds.midY + 6.75 : bounds.midY - 9.75, width: 20, height: 3)
        NSColor.labelColor.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
        var fill = track
        fill.size.width = max(3, track.width * CGFloat(min(1, f)))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// The list the button opens, laid out as Safari's: a centred title with Clear beside it, then each
/// download with its file's icon, name, progress or size, and a button (stop while running, show
/// in Finder after). The popover's own glass shows through: nothing here draws a background.
/// Double-click a finished one to open it.
@MainActor
final class DownloadsList: NSViewController {
    static weak var current: DownloadsList?
    private let stack = NSStackView()
    private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
    private let popover = NSPopover()

    static func show(from view: NSView) {
        let c = DownloadsList()
        c.popover.contentViewController = c
        c.popover.behavior = .transient
        c.popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        current = c
    }

    override func loadView() {
        let root = NSView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: "Downloads")
        title.font = .systemFont(ofSize: 13)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        clearButton.target = self
        clearButton.action = #selector(clear(_:))
        clearButton.bezelStyle = .push
        clearButton.controlSize = .regular
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(title)
        root.addSubview(clearButton)
        root.addSubview(stack)
        // Measured from Safari's (14 November 2026): 480 points wide, Clear at the top right.
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 480),
            title.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            clearButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            clearButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: clearButton.bottomAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
        reload()
    }

    /// The rows on show, by download and state: a running download's row stays and updates in
    /// place, so the pointer's highlight holds steady and the bar moves on rather than starting
    /// over (hopper#60, #251). Rows are made again only when the list or a state changes.
    private var signature: [String] = []

    func reload() {
        let items = Array(Browser.shared.downloads.list.prefix(12))
        let now = items.map { "\($0.id) \($0.state)" }
        if now == signature, !items.isEmpty {
            for (row, item) in zip(stack.arrangedSubviews.compactMap { $0 as? DownloadRow }, items) { row.update(item) }
            return
        }
        signature = now
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let row = DownloadRow(item: item)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if items.isEmpty {
            let none = NSTextField(labelWithString: "No downloads")
            none.textColor = .secondaryLabelColor
            stack.addArrangedSubview(none)
        }
        clearButton.isEnabled = items.contains { $0.state != "running" }
    }

    @objc private func clear(_ sender: Any?) {
        Browser.shared.downloads.clear()
        if Browser.shared.downloads.list.isEmpty { popover.close() }
    }
}

/// One download, laid out as Safari's: its file's icon (by type while it runs, the file's own
/// after), the name, then while it runs a bar the width of the row and "177.0 MB of 387.6 MB
/// (18 MB/sec) — 11 seconds remaining"; after, its size or "Failed". At the right, Stop and Show in
/// Finder while it runs, Show in Finder after, Retry when it failed. The row lights up under the pointer.
final class DownloadRow: NSView {
    private var item: Downloads.Item
    private var hover = false { didSet { layer?.backgroundColor = hover ? NSColor.labelColor.withAlphaComponent(0.06).cgColor : nil } }
    private var bar: NSProgressIndicator?
    private var amount: NSTextField?

    init(item: Downloads.Item) {
        self.item = item
        super.init(frame: .zero)
        let running = item.state == "running", failed = item.state == "failed"
        let icon = NSImageView(image: DownloadRow.icon(for: item))
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: item.name)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let done = item.progress?.completedUnitCount ?? 0, total = item.progress?.totalUnitCount ?? -1
        let detail = NSTextField(labelWithString: "")
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = failed ? .systemRed : .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var lines: [NSView] = [name]
        if running {
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.controlSize = .small
            bar.minValue = 0
            bar.maxValue = 100
            bar.isIndeterminate = total <= 0
            if total > 0 { bar.doubleValue = Double(done) / Double(total) * 100 } else { bar.startAnimation(nil) }
            self.bar = bar
            amount = detail
            detail.stringValue = DownloadRow.detail(item)
            lines.append(bar)
        } else {
            let size = (try? FileManager.default.attributesOfItem(atPath: item.path)[.size] as? Int64) ?? done
            detail.stringValue = failed ? "Failed" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        lines.append(detail)
        let words = NSStackView(views: lines)
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 3
        words.setHuggingPriority(.defaultLow, for: .horizontal)
        for v in lines { v.widthAnchor.constraint(equalTo: words.widthAnchor).isActive = true }

        var buttons: [NSButton] = []
        if running {
            let stop = DownloadRow.button("xmark.circle.fill", "Stop", target: self, action: #selector(stop(_:)))
            // Stop is the one thing to do while it runs, so it reads as a button, not a hint (hopper#619).
            stop.contentTintColor = .secondaryLabelColor
            buttons.append(stop)
        }
        if failed {
            buttons.append(DownloadRow.button("arrow.clockwise.circle.fill", "Retry", target: self, action: #selector(retry(_:))))
        } else if !item.path.isEmpty {
            buttons.append(DownloadRow.button("magnifyingglass.circle.fill", "Show in Finder", target: self, action: #selector(reveal(_:))))
        }
        let actions = NSStackView(views: buttons)
        actions.spacing = 6
        actions.widthAnchor.constraint(equalToConstant: actions.fittingSize.width).isActive = true
        let row = NSStackView(views: [icon, words, actions])
        // The words take the room between the icon and the buttons, so the bar runs up to the buttons.
        row.distribution = .fill
        row.spacing = 12
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32),
        ])
        wantsLayer = true
        layer?.cornerRadius = 8
        toolTip = item.path.isEmpty ? item.url : item.path
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ glyph: String, _ label: String, target: AnyObject, action: Selector) -> NSButton {
        let symbol = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let b = NSButton(image: NSImage(systemSymbolName: glyph, accessibilityDescription: label)!.withSymbolConfiguration(symbol)!,
                         target: target, action: action)
        b.isBordered = false
        b.contentTintColor = .tertiaryLabelColor
        b.toolTip = label
        return b
    }

    /// The finished file's own icon (a picture's thumbnail-style icon, an app's icon); before that,
    /// the icon for its type, from the name's extension.
    static func icon(for item: Downloads.Item) -> NSImage {
        if item.state == "done", !item.path.isEmpty, FileManager.default.fileExists(atPath: item.path) {
            return NSWorkspace.shared.icon(forFile: item.path)
        }
        let ext = (item.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    /// "177.0 MB of 387.6 MB (18 MB/sec) — 11 seconds remaining", as Safari words it; the speed and
    /// time once a second's worth has been measured, the time only when the size is known.
    @MainActor static func detail(_ item: Downloads.Item) -> String {
        let done = item.progress?.completedUnitCount ?? 0, total = item.progress?.totalUnitCount ?? -1
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        fmt.zeroPadsFractionDigits = true
        var s = total > 0 ? "\(fmt.string(fromByteCount: done)) of \(fmt.string(fromByteCount: total))" : fmt.string(fromByteCount: done)
        guard let rate = Browser.shared.downloads.speed(item.id) else { return s }
        fmt.zeroPadsFractionDigits = false
        s += " (\(fmt.string(fromByteCount: Int64(rate)))/sec)"
        if total > done {
            let left = DateComponentsFormatter()
            left.unitsStyle = .full
            left.maximumUnitCount = 1
            left.allowedUnits = [.hour, .minute, .second]
            if let t = left.string(from: max(1, Double(total - done) / rate)) { s += " — \(t) remaining" }
        }
        return s
    }

    /// New progress for the same running download: the bar only moves forward, and turns from
    /// indeterminate to a value once the size is known, never back.
    @MainActor func update(_ new: Downloads.Item) {
        item = new
        let done = new.progress?.completedUnitCount ?? 0, total = new.progress?.totalUnitCount ?? -1
        amount?.stringValue = DownloadRow.detail(new)
        guard let bar, total > 0 else { return }
        if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false; bar.doubleValue = 0 }
        bar.doubleValue = max(bar.doubleValue, min(100, Double(done) / Double(total) * 100))
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }

    @MainActor @objc private func stop(_ sender: Any?) { Browser.shared.downloads.cancel(item) }
    @MainActor @objc private func retry(_ sender: Any?) { Browser.shared.downloads.retry(item) }
    /// While it runs the file may not be there yet; then the folder it is going to.
    @objc private func reveal(_ sender: Any?) {
        let url = URL(fileURLWithPath: item.path)
        if FileManager.default.fileExists(atPath: item.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, item.state == "done", !item.path.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
    }
}

