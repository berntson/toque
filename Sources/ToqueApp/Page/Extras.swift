import AppKit
import BrowserCore
import NaturalLanguage
import Translation
import WebKit

// Smaller comforts: site icons in tabs, pinned tabs, picture in picture, and translating a page
// with macOS's own Translation framework (on the Mac, no web service).

/// Site icons, from the page's own <link rel=icon> (else /favicon.ico); kept in memory and in
/// the cache folder, by host.
@MainActor
final class Favicons {
    static let shared = Favicons()
    private var memory: [String: NSImage] = [:]
    /// Sites that gave no icon this run, not asked again on every page.
    private var none = Set<String>()
    private var folder: URL { Paths.cache.appendingPathComponent("favicons") }

    /// A site's icon if it is already kept (in memory or on disk), without loading anything.
    func cached(_ host: String) -> NSImage? {
        if let hit = memory[host] { return hit }
        let file = folder.appendingPathComponent(host + ".png")
        guard FileManager.default.fileExists(atPath: file.path), let disk = NSImage(contentsOf: file) else { return nil }
        memory[host] = disk
        return disk
    }

    func icon(for t: Tab) async -> NSImage? {
        guard let url = t.webView.url, url.scheme?.hasPrefix("http") == true, let host = url.host()?.lowercased() else { return nil }
        if let hit = memory[host] { return hit }
        let file = folder.appendingPathComponent(host + ".png")
        if let disk = NSImage(contentsOf: file) { memory[host] = disk; return disk }
        guard !none.contains(host) else { return nil }
        let js = """
        const links = [...document.querySelectorAll('link[rel~="icon" i], link[rel="apple-touch-icon" i]')]
          .map((l) => ({ href: l.href, size: parseInt(((l.sizes && l.sizes.value) || '0').split('x')[0]) || 0, svg: /svg/.test(l.type) || /\\.svg(\\?|$)/.test(l.href) }));
        const fit = links.filter((l) => !l.svg).sort((a, b) => Math.abs(a.size - 32) - Math.abs(b.size - 32))[0] || links[0];
        return fit ? fit.href : location.origin + '/favicon.ico';
        """
        guard let href = try? await t.webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .defaultClient) as? String,
              let src = URL(string: href),
              ["http", "https", "data"].contains(src.scheme?.lowercased() ?? ""),
              let (data, response) = try? await URLSession.plain.data(from: src),
              (response as? HTTPURLResponse)?.statusCode ?? 0 < 400,
              let image = NSImage(data: data), image.size.width > 0 else { none.insert(host); return nil }
        let small = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in image.draw(in: r); return true }
        if t.isPrivate { return small }   // nothing kept of a private window
        memory[host] = small
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let tiff = small.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: file)
        }
        return small
    }
}

extension URLSession {
    /// For what the browser itself fetches beside a page (icons, suggestions, style sheets for dark
    /// pages): no cookies kept or sent, nothing on disk.
    static let plain: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()
}

extension Tab {
    /// Pins or unpins a tab: pinned tabs move to the left of their window.
    func setPinned(_ on: Bool) {
        pinned = on
        guard let group = window.tabGroup, group.windows.count > 1 else { return }
        let others = group.windows.filter { $0 !== window }
        let place = others.filter { browser.tab(for: $0)?.pinned == true }.count
        if group.windows.firstIndex(of: window) != place {
            let selected = group.selectedWindow
            group.removeWindow(window)
            group.insertWindow(window, at: place)
            group.selectedWindow = selected
        }
    }

    /// Picture in picture for the playing (or largest) video, in whichever frame holds it: most
    /// players sit in an embedded frame. Run as the app's own script, which WebKit counts as a
    /// user's gesture.
    func togglePictureInPicture() {
        let score = """
            const vs = [...document.querySelectorAll('video')];
            if (vs.some((v) => v.webkitPresentationMode === 'picture-in-picture') || document.pictureInPictureElement) return 1e12;
            return Math.max(0, ...vs.map((v) => v.clientWidth * v.clientHeight * (v.paused ? 1 : 1000)));
            """
        let toggle = """
            const vs = [...document.querySelectorAll('video')];
            const v = vs.find((x) => x.webkitPresentationMode === 'picture-in-picture') || vs.find((x) => !x.paused)
                   || vs.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
            if (!v) return 'none';
            if (v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) {
              v.webkitSetPresentationMode(v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
              return 'ok';
            }
            if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'ok'; }
            await v.requestPictureInPicture();
            return 'ok';
            """
        Task {
            let frames = (try? await Drive.frames(self).map { $0.info as WKFrameInfo? }) ?? [nil]
            var best: (WKFrameInfo?, Double) = (nil, 0)
            for f in frames {
                let s = ((try? await webView.callAsyncJavaScript(score, arguments: [:], in: f, contentWorld: .page)) as? NSNumber)?.doubleValue ?? 0
                if s > best.1 { best = (f, s) }
            }
            guard best.1 > 0 else { NSSound.beep(); return }
            let r = try? await webView.callAsyncJavaScript(toggle, arguments: [:], in: best.0, contentWorld: .page)
            if r as? String != "ok" { NSSound.beep() }
        }
    }

    /// The picture-in-picture slider (and Now Playing's) seeks through the page's Media Session
    /// "seekto" handler once the page has set any handler, and sites like X leave it missing or
    /// broken, so the slider does nothing. This keeps a "seekto" of our own that seeks the video
    /// first and then calls the page's, which sets the same time again.
    static let mediaSeekJS = #"""
        (() => {
          const proto = window.MediaSession && MediaSession.prototype;
          const native = proto && proto.setActionHandler;
          if (!native) return;
          let page = null, ours = false;
          const video = () => {
            const vs = [...document.querySelectorAll('video')];
            return vs.find((v) => v.webkitPresentationMode === 'picture-in-picture') || vs.find((v) => !v.paused) || null;
          };
          const seek = (d) => {
            const v = video();
            if (v && Number.isFinite(d && d.seekTime)) {
              if (d.fastSeek && v.fastSeek) v.fastSeek(d.seekTime); else v.currentTime = d.seekTime;
            }
            if (page) try { page(d); } catch (e) {}
          };
          // On the prototype: WebKit may make navigator.mediaSession afresh, losing a property set on it.
          proto.setActionHandler = function setActionHandler(action, handler) {
            if (action === 'seekto') { page = handler || null; if (ours) return; }
            else native.call(this, action, handler);
            if (!ours) { ours = true; native.call(this, 'seekto', seek); }
          };
        })();
        """#

    /// Lets WebKit offer picture in picture (a private preference, skipped if missing).
    static func allowPictureInPicture(_ c: WKWebViewConfiguration) {
        let sel = NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")
        guard let m = class_getInstanceMethod(WKPreferences.self, sel) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(m), to: Setter.self)(c.preferences, sel, true)
    }
}

/// Translates the page's text in place, on the Mac (Apple's Translation framework). Run again to
/// put the original back.
@MainActor
enum Translator {
    static let world = WKContentWorld.world(name: "translate")

    static func isOn(_ t: Tab) async -> Bool {
        (try? await t.webView.callAsyncJavaScript("return !!(window.__toqueTr && window.__toqueTr.translated)", arguments: [:], in: nil, contentWorld: world)) as? Bool == true
    }

    /// Returns what happened, for `toque ui run` and an alert in the window.
    static func toggle(_ t: Tab) async -> String {
        guard #available(macOS 26, *) else { return "Translation needs macOS 26." }
        if (try? await t.webView.callAsyncJavaScript(restoreJS, arguments: [:], in: nil, contentWorld: world)) as? Bool == true {
            return "Showing the original."
        }
        guard let texts = try? await t.webView.callAsyncJavaScript(collectJS, arguments: [:], in: nil, contentWorld: world) as? [String],
              !texts.isEmpty else { return "No text to translate." }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(texts.prefix(200).joined(separator: " "))
        guard let code = recognizer.dominantLanguage?.rawValue else { return "Could not tell the page's language." }
        let source = Locale.Language(identifier: code)
        let target = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
        if source.languageCode == target.languageCode { return "The page is already in \(name(target))." }
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: break
        case .supported:
            return "Translating \(name(source)) needs its language download: System Settings › General › Language & Region › Translation Languages."
        default:
            return "macOS cannot translate \(name(source)) to \(name(target))."
        }
        do {
            let session = TranslationSession(installedSource: source, target: target)
            var out = texts
            let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
            for chunk in stride(from: 0, to: requests.count, by: 200) {
                let part = Array(requests[chunk..<min(chunk + 200, requests.count)])
                for r in try await session.translations(from: part) {
                    if let i = r.clientIdentifier.flatMap(Int.init) { out[i] = r.targetText }
                }
            }
            _ = try await t.webView.callAsyncJavaScript(applyJS, arguments: ["texts": out], in: nil, contentWorld: world)
            return "Translated from \(name(source)) to \(name(target)). Run Translate Page again for the original."
        } catch {
            return "Couldn’t translate the page: \(error.localizedDescription)"
        }
    }

    private static func name(_ l: Locale.Language) -> String {
        Locale.current.localizedString(forLanguageCode: l.languageCode?.identifier ?? "") ?? l.minimalIdentifier
    }

    private static let collectJS = """
    const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'CODE', 'PRE', 'TEXTAREA', 'INPUT', 'SVG']);
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => {
        for (let p = n.parentElement; p; p = p.parentElement) if (skip.has(p.tagName.toUpperCase())) return NodeFilter.FILTER_REJECT;
        return /\\p{L}/u.test(n.nodeValue) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
      },
    });
    const nodes = [];
    while (walker.nextNode() && nodes.length < 5000) nodes.push(walker.currentNode);
    window.__toqueTr = { nodes, originals: nodes.map((n) => n.nodeValue) };
    return nodes.map((n) => n.nodeValue.trim());
    """

    private static let applyJS = """
    const tr = window.__toqueTr;
    tr.nodes.forEach((n, i) => {
      const o = tr.originals[i], lead = o.match(/^\\s*/)[0], trail = o.match(/\\s*$/)[0];
      n.nodeValue = lead + texts[i] + trail;
    });
    tr.translated = true;
    """

    private static let restoreJS = """
    const tr = window.__toqueTr;
    if (!tr || !tr.translated) return false;
    tr.nodes.forEach((n, i) => { n.nodeValue = tr.originals[i]; });
    window.__toqueTr = null;
    return true;
    """
}
