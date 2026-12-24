import AppKit
import BrowserCore
import WebKit

// The video wall: an ordinary tab (browser://wall, with the address bar and everything else a tab
// has; drag it out or make it full screen) showing up to four tabs' videos side by side over its
// page. "Add Video to Wall" moves a tab's page (its web view) into the wall, where only its video
// shows (the frame holding it and the video are pinned over the page by a style the app adds), and
// leaves a note in the tab. With more than one video all are silent until the user turns one on; each
// has a small control bar on hover (play, sound, this one alone, remove), below the picture when
// there is room. "Remove from Video Wall", the note's button, closing the wall's tab or going
// elsewhere in it puts each page back.

/// The videos' layer over the wall tab's page; lays them out as it resizes.
final class WallGrid: NSView {
    weak var wall: VideoWall?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); wall?.layout() }
}

@MainActor
final class VideoWall: NSObject {
    static var shared: VideoWall?
    static let limit = 4
    static let address = URL(string: "browser://wall")!

    /// The tab the wall lives in.
    let host: Tab
    private let grid = WallGrid()
    private(set) var tabs: [Tab] = []
    private var cells: [Int: WallCell] = [:]
    private(set) var sound: Int?
    private var keeper: Timer?

    /// The wall, made as a new tab beside BESIDE if it is not open.
    static func open(beside: Tab?) -> VideoWall {
        if let w = shared { return w }
        let host = Browser.shared.newTab(url: address, beside: beside, select: true)
        let w = VideoWall(host: host)
        shared = w
        return w
    }

    init(host: Tab) {
        self.host = host
        super.init()
        grid.wall = self
        grid.wantsLayer = true
        grid.translatesAutoresizingMaskIntoConstraints = false
        do {
            host.pageHolder.addSubview(grid, positioned: .above, relativeTo: host.webView)
            NSLayoutConstraint.activate([
                grid.leadingAnchor.constraint(equalTo: host.webView.leadingAnchor), grid.trailingAnchor.constraint(equalTo: host.webView.trailingAnchor),
                grid.topAnchor.constraint(equalTo: host.webView.topAnchor), grid.bottomAnchor.constraint(equalTo: host.webView.bottomAnchor),
            ])
        }
        // Players swap their video element and pages navigate: keep the video pinned.
        keeper = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { VideoWall.shared?.tabs.forEach { t in Task { await VideoWall.pin(t, on: true) } } }
        }
    }

    func contains(_ t: Tab) -> Bool { tabs.contains { $0 === t } }

    /// Brings the wall's tab forward.
    func show() {
        if host.window.isVisible || host.window.tabGroup?.isTabBarVisible == true { host.window.makeKeyAndOrderFront(nil) }
        else { Browser.shared.reveal(host) }
    }

    func add(_ t: Tab) throws {
        guard t !== host else { throw CoreError("that is the wall itself") }
        guard !contains(t) else { show(); return }
        guard tabs.count < VideoWall.limit else { throw CoreError("the wall holds \(VideoWall.limit) videos; remove one first") }
        t.leaveForWall()
        let cell = WallCell(tab: t, wall: self)
        grid.addSubview(cell)
        cells[t.id] = cell
        tabs.append(t)
        // One video plays with its sound; with more, all are silent until one is turned on.
        sound = tabs.count == 1 ? t.id : nil
        applySound()
        layout()
        show()
        Task {
            let aspect = await VideoWall.pin(t, on: true)
            if let aspect { cells[t.id]?.aspect = aspect }
        }
    }

    func remove(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        tabs.remove(at: i)
        cells.removeValue(forKey: t.id)?.removeFromSuperview()
        Task { await VideoWall.pin(t, on: false) }
        t.returnFromWall()
        t.setWallSound(nil)
        if solo == t.id { solo = nil }
        if sound == t.id || tabs.count == 1 { sound = tabs.count == 1 ? tabs[0].id : nil }
        applySound()
        layout()
        if tabs.isEmpty { close(closingTab: true) }
    }

    func give(soundTo t: Tab) {
        sound = t.id
        applySound()
    }

    /// Sound on for T (and off for the others), or off.
    func toggleSound(_ t: Tab) {
        sound = sound == t.id ? nil : t.id
        applySound()
    }

    private func applySound() {
        for t in tabs {
            t.setWallSound(t.id == sound)
            cells[t.id]?.refresh()
        }
    }

    /// One video alone in the wall, or back to all of them.
    private(set) var solo: Int?
    func toggleSolo(_ t: Tab) {
        solo = solo == t.id ? nil : t.id
        layout()
        cells.values.forEach { $0.refresh() }
    }

    /// Every page back to its tab; CLOSINGTAB also closes the wall's tab (not when it is closing
    /// already, or going somewhere else).
    func close(closingTab: Bool) {
        guard VideoWall.shared === self else { return }
        VideoWall.shared = nil
        for t in tabs { remove(t) }
        keeper?.invalidate()
        keeper = nil
        grid.removeFromSuperview()
        if closingTab { host.window.close() }
    }

    /// One fills the wall; two side by side; three as one large and two stacked; four as 2×2.
    /// (The grid is flipped: y runs down from the top.)
    func layout() {
        let b = grid.bounds, gap: CGFloat = 2
        let views = tabs.filter { solo == nil || $0.id == solo }.compactMap { cells[$0.id] }
        for (id, c) in cells { c.isHidden = solo != nil && id != solo }
        var frames: [NSRect] = []
        switch views.count {
        case 1: frames = [b]
        case 2:
            let w = (b.width - gap) / 2
            frames = [NSRect(x: 0, y: 0, width: w, height: b.height), NSRect(x: w + gap, y: 0, width: w, height: b.height)]
        case 3:
            let big = (b.width - gap) * 2 / 3, small = b.width - big - gap, h = (b.height - gap) / 2
            frames = [NSRect(x: 0, y: 0, width: big, height: b.height),
                      NSRect(x: big + gap, y: 0, width: small, height: h), NSRect(x: big + gap, y: h + gap, width: small, height: h)]
        case 4:
            let w = (b.width - gap) / 2, h = (b.height - gap) / 2
            frames = [NSRect(x: 0, y: 0, width: w, height: h), NSRect(x: w + gap, y: 0, width: w, height: h),
                      NSRect(x: 0, y: h + gap, width: w, height: h), NSRect(x: w + gap, y: h + gap, width: w, height: h)]
        default: break
        }
        for (v, f) in zip(views, frames) { v.frame = f }
    }

    var status: [[String: Any]] {
        tabs.map { ["tab": $0.id, "title": $0.webView.title ?? "", "url": $0.webView.url?.absoluteString ?? "", "sound": $0.id == sound] }
    }

    // MARK: Only the video

    /// Pins the tab's main video (the playing one, else the largest, in whichever frame holds it)
    /// over its page, and each frame on the way to it over its parent; or takes all that off.
    /// Returns the video's shape (width over height) when it knows it.
    @discardableResult
    static func pin(_ t: Tab, on: Bool) async -> CGFloat? {
        guard let frames = try? await Drive.frames(t), !frames.isEmpty else { return nil }
        if !on {
            for f in frames { _ = try? await Drive.call(t, unpinJS, frame: f.parent == nil ? nil : f.info) }
            return nil
        }
        var best: (Drive.Frame, Double)?
        for f in frames {
            let s = ((try? await Drive.call(t, scoreJS, frame: f.parent == nil ? nil : f.info)) as? NSNumber)?.doubleValue ?? 0
            if s > (best?.1 ?? 0) { best = (f, s) }
        }
        guard let (target, _) = best else { return nil }
        t.wallVideoFrame = target.parent == nil ? nil : target.info
        let shape = (try? await Drive.call(t, pinVideoJS, ["css": css], frame: target.parent == nil ? nil : target.info)) as? NSNumber
        var child = target
        while let pn = child.parent, let parent = frames.first(where: { $0.number == pn }) {
            _ = try? await Drive.call(t, pinFrameJS, ["css": css, "index": child.index], frame: parent.parent == nil ? nil : parent.info)
            child = parent
        }
        if let shape, shape.doubleValue > 0.2 { VideoWall.shared?.cells[t.id]?.aspect = CGFloat(shape.doubleValue) }
        return shape.map { CGFloat($0.doubleValue) }
    }

    static let css = """
        .toque-wall-pin { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important;
          max-width: none !important; max-height: none !important; min-width: 0 !important; min-height: 0 !important;
          margin: 0 !important; padding: 0 !important; border: 0 !important; z-index: 2147483647 !important;
          background: #000 !important; transform: none !important; visibility: visible !important; opacity: 1 !important;
          clip-path: none !important; }
        video.toque-wall-pin { object-fit: contain !important; }
        .toque-wall-path { transform: none !important; filter: none !important; contain: none !important;
          will-change: auto !important; overflow: visible !important; visibility: visible !important; }
        html, body { overflow: hidden !important; }
        """

    static let scoreJS = """
        const vs = [...document.querySelectorAll('video')];
        return Math.max(0, ...vs.map((v) => v.clientWidth * v.clientHeight * (v.paused ? 1 : 1000) + (v.classList.contains('toque-wall-pin') ? 1e9 : 0)));
        """

    /// Marks an element and the path above it, and adds the style once.
    static let markJS = """
        const mark = (el) => {
          if (!document.getElementById('toque-wall-style')) {
            const s = document.createElement('style'); s.id = 'toque-wall-style'; s.textContent = css;
            (document.head || document.documentElement).appendChild(s);
          }
          el.classList.add('toque-wall-pin');
          for (let p = el.parentElement; p; p = p.parentElement) p.classList.add('toque-wall-path');
        };
        """

    static let pinVideoJS = markJS + """
        const vs = [...document.querySelectorAll('video')];
        const v = vs.find((x) => x.classList.contains('toque-wall-pin') && x.isConnected) || vs.find((x) => !x.paused)
               || vs.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
        if (!v) return 0;
        for (const o of document.querySelectorAll('.toque-wall-pin')) if (o !== v) o.classList.remove('toque-wall-pin');
        mark(v);
        return v.videoWidth && v.videoHeight ? v.videoWidth / v.videoHeight : 0;
        """

    static let pinFrameJS = markJS + """
        const w = window.frames[index];
        const el = [...document.querySelectorAll('iframe, frame')].find((e) => { try { return e.contentWindow === w; } catch (x) { return false; } });
        if (!el) return 'none';
        mark(el);
        return 'ok';
        """

    static let unpinJS = """
        document.getElementById('toque-wall-style')?.remove();
        for (const e of document.querySelectorAll('.toque-wall-pin, .toque-wall-path')) e.classList.remove('toque-wall-pin', 'toque-wall-path');
        for (const v of document.querySelectorAll('video[data-toque-wall-controls]')) { v.controls = false; delete v.dataset.toqueWallControls; }
        return 'ok';
        """
}

/// One video's place in the wall: the tab's web view, and a small control bar while the mouse is
/// over it (macOS's dark rounded bar: play or pause, sound, this video alone, remove).
final class WallCell: NSView {
    let tab: Tab
    weak var wall: VideoWall?
    private let bar = NSVisualEffectView()
    private let play = NSButton(), sound = NSButton(), solo = NSButton(), remove = NSButton()
    private var hideTimer: Timer?
    private var playing = true

    init(tab: Tab, wall: VideoWall) {
        self.tab = tab
        self.wall = wall
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let v = tab.webView
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = true
        v.frame = bounds
        v.autoresizingMask = [.width, .height]
        addSubview(v)

        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.translatesAutoresizingMaskIntoConstraints = false
        for (b, sel, tip) in [(play, #selector(playPause(_:)), "Play or pause"), (sound, #selector(toggleSound(_:)), "Sound on or off"),
                              (solo, #selector(toggleSolo(_:)), "Only this video, or all"), (remove, #selector(removeIt(_:)), "Remove from the wall (back to its tab)")] {
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.contentTintColor = .white
            b.target = self
            b.action = sel
            b.toolTip = tip
            b.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        }
        let row = NSStackView(views: [play, sound, solo, remove])
        row.spacing = 18
        row.edgeInsets = NSEdgeInsets(top: 7, left: 16, bottom: 7, right: 16)
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        addSubview(bar)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor), row.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            row.topAnchor.constraint(equalTo: bar.topAnchor), row.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        bar.translatesAutoresizingMaskIntoConstraints = true
        bar.alphaValue = 0
        refresh()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The video's shape (width over height), for where its picture sits in the cell.
    var aspect: CGFloat = 16 / 9 { didSet { if abs(aspect - oldValue) > 0.01 { needsLayout = true } } }

    /// The bar sits just below the picture when the letterbox leaves room (two videos side by
    /// side), else over the bottom of the picture.
    override func layout() {
        super.layout()
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }
        var pic = b
        if b.width / b.height > aspect { pic.size.width = b.height * aspect; pic.origin.x = (b.width - pic.width) / 2 }
        else { pic.size.height = b.width / aspect; pic.origin.y = (b.height - pic.height) / 2 }
        let size = bar.fittingSize
        let below = b.maxY - pic.maxY >= size.height + 24
        let y = below ? pic.maxY + 12 : pic.maxY - size.height - 16
        bar.frame = NSRect(x: (pic.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    func refresh() {
        let on = wall?.sound == tab.id
        play.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: playing ? "Pause" : "Play")
        sound.image = NSImage(systemSymbolName: on ? "speaker.wave.2.fill" : "speaker.slash.fill", accessibilityDescription: on ? "Sound off" : "Sound on")
        let alone = wall?.solo == tab.id
        solo.image = NSImage(systemSymbolName: alone ? "rectangle.grid.2x2" : "arrow.up.left.and.arrow.down.right",
                             accessibilityDescription: alone ? "All videos" : "Only this video")
        remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")
    }

    private func showBar() {
        hideTimer?.invalidate()
        if bar.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; bar.animator().alphaValue = 1 }
            Task { await readPlaying() }
        }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideBar() }
        }
    }

    private func hideBar() {
        hideTimer?.invalidate()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; bar.animator().alphaValue = 0 }
    }

    override func mouseEntered(with event: NSEvent) { showBar() }
    override func mouseMoved(with event: NSEvent) { showBar() }
    override func mouseExited(with event: NSEvent) { hideBar() }

    private func readPlaying() async {
        let r = try? await Drive.call(tab, "const v = document.querySelector('video.toque-wall-pin'); return v ? !v.paused : true", frame: tab.wallVideoFrame)
        playing = (r as? Bool) ?? true
        refresh()
    }

    @objc private func playPause(_ sender: Any?) {
        Task {
            let r = try? await Drive.call(tab, """
                const v = document.querySelector('video.toque-wall-pin');
                if (!v) return true;
                if (v.paused) await v.play(); else v.pause();
                return !v.paused;
                """, frame: tab.wallVideoFrame)
            playing = (r as? Bool) ?? playing
            refresh()
        }
        showBar()
    }
    @objc private func toggleSound(_ sender: Any?) { wall?.toggleSound(tab); showBar() }
    @objc private func toggleSolo(_ sender: Any?) { wall?.toggleSolo(tab); showBar() }
    @objc private func removeIt(_ sender: Any?) { wall?.remove(tab) }
}

/// What a tab shows while its page is in the wall.
final class WallNote: NSView {
    init(tab: Tab) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: "Playing in the Video Wall")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .secondaryLabelColor
        let back = NSButton(title: "Bring Back", target: nil, action: nil)
        let show = NSButton(title: "Show Wall", target: nil, action: nil)
        back.target = ClosureItem { [weak tab] in if let tab { VideoWall.shared?.remove(tab) } }
        back.action = #selector(ClosureItem.fire(_:))
        show.target = ClosureItem { MainActor.assumeIsolated { VideoWall.shared?.show() } }
        show.action = #selector(ClosureItem.fire(_:))
        targets = [back.target as AnyObject, show.target as AnyObject]
        let buttons = NSStackView(views: [show, back])
        let stack = NSStackView(views: [label, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    private var targets: [AnyObject] = []
}

extension Tab {
    /// The page leaves for the wall; the tab shows a note where it was.
    func leaveForWall() {
        guard wallNote == nil else { return }
        let note = WallNote(tab: self)
        note.translatesAutoresizingMaskIntoConstraints = true
        note.frame = pageHolder.bounds
        note.autoresizingMask = [.width, .height]
        pageHolder.addSubview(note)
        wallNote = note
        setOcclusionDetection(false)
    }

    /// The page comes back to its tab, where it was.
    func returnFromWall() {
        guard let note = wallNote else { return }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = pageHolder.bounds
        webView.autoresizingMask = [.width, .height]
        pageHolder.addSubview(webView, positioned: .below, relativeTo: nil)
        note.removeFromSuperview()
        wallNote = nil
        setOcclusionDetection(!ghost)
    }
}
