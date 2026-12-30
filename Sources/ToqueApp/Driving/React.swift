import BrowserCore
import Foundation
import WebKit

// Knowing when a page has reacted, so driving it neither guesses with a fixed pause nor needs a
// second command to see what happened (the user, 23 December 2026: "as fast as humanly possible").
//
// A small observer in Claude's own script world counts what changes on the page and when it last
// did; the request counter (Network.swift) knows whether the page is still fetching from its own
// site. An action is over once the page has changed and gone quiet; one that changes nothing waits
// as long as the fixed pause used to.

@MainActor
extension Live {
    /// Where the page stood just before an action.
    struct Mark {
        var changes = 0, touches = 0
        var origin = 0.0
        var url = ""
        var pending: Set<UInt64> = []
        var outline: String?
        var opened = 0, downloads = 0
    }

    struct Pulse {
        var changes: Int, touches: Int
        /// Milliseconds since the page last changed (or since this was first asked).
        var quiet: Double
        var origin: Double
        var ready: String
        var scripted: Bool
    }

    /// `n` counts changes to the page and its fields; `f` moves of the focus, selection and scroll.
    static let pulseJS = """
        // A password field is remembered, so one the page then turns to text stays masked.
        const pins = globalThis.__toquePins ||= [];
        for (const e of document.querySelectorAll('input[type=password]')) if (!pins.includes(e)) pins.push(e);
        const q = window.__toquePulse ||= (() => {
          const q = { n: 0, f: 0, at: performance.now() };
          const hit = (k) => () => { q[k]++; q.at = performance.now(); };
          new MutationObserver(hit('n')).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
          // A checkbox, radio or field changes a property, not an attribute, so the observer misses it (hopper#954).
          for (const e of ['input', 'change']) document.addEventListener(e, hit('n'), true);
          for (const e of ['focusin', 'selectionchange', 'scroll']) document.addEventListener(e, hit('f'), true);
          return q;
        })();
        return [q.n, q.f, performance.now() - q.at, performance.timeOrigin, document.readyState, document.scripts.length > 0];
        """

    static func pulse(_ t: Tab) async -> Pulse? {
        guard t.dialog == nil, let r = try? await Drive.call(t, pulseJS) as? [Any], r.count == 6 else { return nil }
        func d(_ i: Int) -> Double { (r[i] as? NSNumber)?.doubleValue ?? 0 }
        return Pulse(changes: Int(d(0)), touches: Int(d(1)), quiet: d(2), origin: d(3), ready: r[4] as? String ?? "", scripted: (r[5] as? NSNumber)?.boolValue ?? true)
    }

    /// Notes the password fields in the page's frames (`pulseJS` does its own).
    static func rememberPasswords(_ t: Tab) async {
        for f in ((try? await Drive.frames(t)) ?? []) where f.parent != nil {
            _ = try? await Drive.call(t, "const p = globalThis.__toquePins ||= []; for (const e of document.querySelectorAll('input[type=password]')) if (!p.includes(e)) p.push(e); return 1", frame: f.info)
        }
    }

    static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    /// Looks at the page before an action; `see`: its outline too, for `report`.
    static func mark(_ t: Tab, _ a: Args, see: Bool = true) async -> Mark {
        NetLog.count(t)
        var m = Mark()
        if let p = await pulse(t) { m.changes = p.changes; m.touches = p.touches; m.origin = p.origin }
        m.url = t.webView.url?.absoluteString ?? ""
        m.opened = t.opened.count
        m.downloads = t.downloadsBegun
        await rememberPasswords(t)
        m.pending = NetLog.pending(t)
        if see, !a.flags.contains("quiet") {
            let begun = Date()
            m.outline = try? await outline(t, a)
            // A page this slow to outline is not worth reading twice more.
            if Date().timeIntervalSince(begun) > 0.4 { m.outline = nil }
        }
        return m
    }

    /// Waits for the page to react to an action and settle. `touch`: a move of the focus counts as
    /// a reaction (keys). `idle`: how long to give a page that shows none, in seconds.
    static func react(_ t: Tab, since m: Mark, touch: Bool = false, idle: Double = 0.35) async {
        let begun = Date()
        var lastBusy = Date.distantPast
        while true {
            await pause(12)
            let spent = Date().timeIntervalSince(begun)
            if t.dialog != nil { return }
            if t.leaving { await settle(t, navigating: true); return }
            guard let p = await pulse(t) else { if spent > idle { return }; continue }
            if m.origin != 0, p.origin != m.origin { await settle(t, navigating: true); return }
            let changed = p.changes > m.changes || (touch && p.touches > m.touches) || t.webView.url?.absoluteString != m.url
            if spent > 1.5 { return }
            if !NetLog.pending(t).subtracting(m.pending).isEmpty { lastBusy = Date(); continue }
            let rested = Date().timeIntervalSince(lastBusy) > 0.08
            if changed ? (rested && p.quiet >= 80) || spent > 0.6 : rested && spent >= idle { return }
        }
    }

    /// The page's outline, as `snapshot` prints it (whole, in the frame asked for).
    static func outline(_ t: Tab, _ a: Args) async throws -> String {
        let f = try await Drive.frame(t, a)
        return describe(try await Drive.call(t, Page.outline, ["within": "", "only": ""], frame: f?.info))
    }
    private enum Page { static let outline = Locate.library + "\n" + Live.snapshotJS }

    /// What an action changed, added to its reply: the lines of the outline that came and went, or,
    /// on a new page, how it begins. Numbers stay with their elements, so earlier ones still hold.
    static func report(_ t: Tab, _ a: Args, since m: Mark, _ reply: Reply) async -> Reply {
        var reply = stopped(t, reply)
        if let d = t.dialog { reply.text += "\nThe page asks (\(d.kind.rawValue)): \(d.message)\n(`\(Brand.cli) dialog accept|dismiss`)" }
        for id in t.opened.dropFirst(m.opened) where Browser.shared.tabs[id] != nil {
            reply.text += "\nOpened tab \(id): \(Browser.shared.tabs[id]?.webView.url?.absoluteString ?? "")"
        }
        if t.downloadsBegun > m.downloads { reply.text += "\nStarted a download (`\(Brand.cli) downloads wait`)." }
        guard !a.flags.contains("quiet"), let before = m.outline, t.dialog == nil, let after = try? await outline(t, a) else { return reply }
        let moved = await pulse(t).map { $0.origin != m.origin } ?? false
        let text: String
        if moved {
            let lines = after.split(separator: "\n", omittingEmptySubsequences: false)
            text = "New page:\n" + lines.prefix(40).joined(separator: "\n") + (lines.count > 40 ? "\n… \(lines.count - 40) more lines: `\(Brand.cli) snapshot`" : "")
        } else {
            let d = await delta(before, after)
            if d.lines.isEmpty { return reply }
            text = "Changed: \(d.added) added, \(d.removed) removed\n" + d.lines.prefix(30).joined(separator: "\n")
                + (d.lines.count > 30 ? "\n… \(d.lines.count - 30) more: `\(Brand.cli) snapshot`" : "")
        }
        reply.text += "\n" + text
        if var j = reply.json as? [String: Any] { j["changes"] = text; reply.json = j }
        return reply
    }

    /// The lines that differ between two outlines, `+` and `-`, in order. An element that only
    /// scrolled in or out of view has not changed.
    /// Away from the main thread: on a page that changed by the thousand lines it takes a second.
    nonisolated static func delta(_ old: String, _ new: String) async -> (lines: [String], added: Int, removed: Int, same: Int) {
        func key(_ l: Substring) -> Substring {
            var l = l
            if l.hasSuffix(" (offscreen)") { l = l.dropLast(12) }
            let body = l.drop { $0 == " " }
            guard body.first == "[", let end = body.firstIndex(of: "]"), body[body.index(after: body.startIndex)..<end].allSatisfy(\.isNumber) else { return l }
            return body[body.index(after: end)...]
        }
        let a = old.split(separator: "\n", omittingEmptySubsequences: false), b = new.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = [], added = 0, removed = 0
        for c in b.map(key).difference(from: a.map(key)).sorted(by: { Self.at($0) < Self.at($1) }) {
            switch c {
            case .insert(let i, _, _): out.append("+ " + b[i]); added += 1
            case .remove(let i, _, _): out.append("- " + a[i]); removed += 1
            }
        }
        return (out, added, removed, b.count - added)
    }
    nonisolated private static func at(_ c: CollectionDifference<Substring>.Change) -> Int {
        switch c { case .insert(let i, _, _), .remove(let i, _, _): i }
    }

    /// Waits for the page to load. After a navigation: for the new page to arrive, be read and go
    /// quiet, which on a page still fetching pictures and ads is well before the load ends.
    static func settle(_ t: Tab, timeout: Double = 20, navigating: Bool = false) async {
        let deadline = Date().addingTimeInterval(timeout)
        guard navigating else {
            while t.webView.isLoading && Date() < deadline { await pause(15) }
            return
        }
        NetLog.count(t)
        // A warning that comes up is the end of it; one on the page being left goes when the next arrives.
        let old = t.warningView
        func warned() -> Bool { t.warningView.map { $0 !== old } ?? false }
        let awaited = t.awaited
        // However this ends, nobody waits for that navigation again.
        defer { if t.awaited === awaited { t.awaited = nil } }
        if awaited == nil, !t.leaving { await pause(100) }   // one the page starts by itself
        var idle: Date?
        while Date() < deadline, t.dialog == nil, !warned(), t.leaving || (t.awaited != nil && t.committed !== t.awaited) {
            // A move within the page (#part, or back over a pushState) never arrives as a new one.
            if t.leaving || t.webView.isLoading { idle = nil } else {
                idle = idle ?? Date()
                if Date().timeIntervalSince(idle!) > 0.12 { break }
            }
            await pause(8)
        }
        var loaded: Date?, parsed: Date?
        while Date() < deadline, t.dialog == nil, !warned(), !t.leaving {
            let p = await pulse(t), busy = !NetLog.pending(t).isEmpty
            if !t.webView.isLoading {
                loaded = loaded ?? Date()
                // Loaded: a moment for scripts that draw the page after it.
                guard let p, p.scripted else { return }
                if (p.quiet >= 60 && !busy) || Date().timeIntervalSince(loaded!) > 0.8 { return }
            } else if let p, p.ready != "loading" {
                // Readable; one that never goes quiet (a ticker) is given a second and a half.
                parsed = parsed ?? Date()
                if (p.quiet >= 250 && !busy) || Date().timeIntervalSince(parsed!) > 1.5 { return }
            }
            await pause(12)
        }
        // The page moved on by itself (a redirect in script): that one, in the time left.
        if t.leaving, !warned(), Date() < deadline { await settle(t, timeout: deadline.timeIntervalSinceNow, navigating: true) }
    }

    /// For a picture or PDF of a page Claude is driving: its images too, within reason.
    static func wholeLoad(_ t: Tab) async {
        if t.currentDriver == "claude" { await settle(t, timeout: 4) }
    }
}
