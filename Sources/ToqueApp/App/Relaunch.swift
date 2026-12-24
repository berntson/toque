import AppKit
import BrowserCore
import WebKit

// `toque relaunch`: swap in a new build without disturbing the user. The app writes every window
// (Claude's hidden ones too) with its tabs, their history and scroll positions, which window was
// in front, Claude's target and whether the app was in use, then quits. `toque` waits for it to
// go, optionally copies the new build in (`--from`), and starts it with `--relaunch`, in the
// background unless the user was using it; the new run puts everything back as it was. Private
// windows cannot come back (their cookies went with them) and are counted instead.
// Session cookies come across through `SessionCookies`, even with `session.keepSignIns` off.
// Fields a person typed or chose in come back too (`readForms`; history does not carry them,
// hopper#901), never passwords or card numbers.

@MainActor
enum Relaunch {
    static var file: URL { Paths.home.appendingPathComponent("relaunch.json") }
    private static var summary: [String: Any] = [:]

    struct Record {
        let windows: [[String: Any]]
        let active: Bool
        let background: Bool
        let target: Int?
        let targets: [String: Int]
        let saved: Double
        /// Hidden with ⌘H when it was saved: the windows are the user's, and stay out of sight.
        let hidden: Bool
    }

    /// A page's alert, confirm or prompt sheet makes AppKit cancel a quit, so `quit` and `relaunch`
    /// would wait for an app that never goes: they name the tabs to answer first (hopper#923).
    static func refuseIfDialogs(_ what: String) throws {
        let waiting = Browser.shared.tabs.values.filter { $0.dialog != nil }.sorted { $0.id < $1.id }
        guard !waiting.isEmpty else { return }
        let lines = waiting.map { t in
            let d = t.dialog!
            let msg = d.message.count > 80 ? String(d.message.prefix(80)) + "…" : d.message
            return "  tab \(t.id) (\(t.webView.url?.host() ?? "no page")): its \(d.kind.rawValue) \"\(msg)\""
        }
        throw CoreError("cannot \(what) while a page waits on its dialog (macOS cancels the quit):\n" + lines.joined(separator: "\n")
                        + "\nAnswer each with `\(Brand.cli) dialog accept|dismiss --tab ID`, then \(what) again.")
    }

    static func prepare(_ a: Args) throws -> Reply {
        let b = Browser.shared
        var wins: [[String: Any]] = []
        var privateTabs = 0
        let key = NSApp.keyWindow
        for group in b.windows {
            guard let first = group.first else { continue }
            // The window as it looks is its selected tab's: one never shown says it is not visible.
            let selected = first.window.tabGroup?.selectedWindow
            let w = selected ?? first.window
            var tabs: [[String: Any]] = []
            for t in group {
                if t.isPrivate { privateTabs += 1; continue }
                guard let url = t.webView.url?.absoluteString else { continue }
                var d: [String: Any] = ["url": t.loadError?.url ?? url, "failed": t.loadError != nil, "id": t.id, "selected": t.window === selected || group.count == 1]
                if t.pinned { d["pinned"] = true }
                d["owner"] = t.owner
                if t.userMuted { d["muted"] = true }
                if let f = t.downloadFolder { d["downloads"] = f.path }
                if let n = t.note { d["note"] = n }
                if let s = t.session { d["session"] = s }
                if let s = t.webView.interactionState as? Data { d["state"] = s.base64EncodedString() }
                if let p = Stores.profileName(t.webView.configuration.websiteDataStore) { d["profile"] = p }
                if let y = scrolls[t.id] { d["scroll"] = y }
                if let f = forms[t.id] { d["fields"] = f }
                if let st = storage[t.id] { d["sessionStorage"] = st }
                tabs.append(d)
            }
            guard !tabs.isEmpty else { continue }
            wins.append(["frame": NSStringFromRect(w.frame), "visible": b.isUsers(group), "miniaturized": w.isMiniaturized,
                         "fullscreen": w.styleMask.contains(.fullScreen), "key": group.contains { $0.window === key }, "tabs": tabs])
        }
        let record: [String: Any] = ["windows": wins, "active": NSApp.isActive, "hidden": b.hiddenWithWindows, "background": b.background,
                                     "target": b.targetID ?? NSNull(), "targets": b.targets, "saved": now()]
        try JSONSerialization.data(withJSONObject: record).write(to: file, options: .atomic)
        chmod(file.path, 0o600)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        let tabCount = wins.reduce(0) { $0 + (($1["tabs"] as? [Any])?.count ?? 0) }
        return Reply(["pid": Int(getpid()), "bundle": Bundle.main.bundlePath, "active": NSApp.isActive, "background": b.background,
                      "windows": wins.count, "tabs": tabCount, "private": privateTabs],
                     "Saved \(wins.count) window(s), \(tabCount) tab(s)\(privateTabs > 0 ? " (\(privateTabs) private tab(s) cannot come back)" : ""); quitting.")
    }

    /// Scroll positions, read just before `relaunch` (Live asks each tab's main frame).
    static var scrolls: [Int: [Double]] = [:]

    /// Scroll, form fields and sessionStorage of every tab, all asked at once. A tab with an alert
    /// waiting runs no script until it is answered (31 October 2026), and a page stuck in a loop
    /// never answers: after two seconds such a tab keeps its place and history, not these.
    static func readTabs() async {
        scrolls = [:]; forms = [:]; storage = [:]
        var open = Set<Int>()
        for t in Browser.shared.tabs.values where !t.isPrivate && t.dialog == nil {
            open.insert(t.id)
            Task { await readScroll(t); await readForms(t); await readStorage(t); open.remove(t.id) }
        }
        let deadline = Date().addingTimeInterval(2)
        while !open.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private static func readScroll(_ t: Tab) async {
        if let r = try? await Drive.call(t, "return [scrollX, scrollY]") as? [NSNumber], r.count == 2, r[0].doubleValue > 0 || r[1].doubleValue > 0 {
            scrolls[t.id] = r.map(\.doubleValue)
        }
    }

    /// Changed form fields, read just before `relaunch`, by tab: only fields whose value differs
    /// from the page's own default, in the main frame; never passwords, card numbers or files.
    static var forms: [Int: [[String: Any]]] = [:]

    /// Nor a PIN, identity number or password Toque filled or the page shows as text, nor a key or secret.
    static let readFormsJS = Live.secretFieldJS + idFieldJS + """

        const out = [];
        const all = [...document.querySelectorAll('input, textarea, select')];
        all.forEach((el, i) => {
          const type = (el.type || '').toLowerCase(), ac = (el.autocomplete || '').toLowerCase();
          if (['password', 'hidden', 'file', 'submit', 'button', 'reset', 'image'].includes(type) || ac.startsWith('cc-') || ac === 'one-time-code') return;
          if ((globalThis.__toquePins || []).includes(el) || isSecretField(el) || idField(el)) return;
          const d = { i, tag: el.tagName, name: el.name || '', id: el.id || '' };
          if (type === 'checkbox' || type === 'radio') {
            if (el.checked === el.defaultChecked) return;
            d.checked = el.checked;
          } else if (el.tagName === 'SELECT') {
            const picked = [...el.options].map((o) => o.selected), dflt = [...el.options].map((o) => o.defaultSelected);
            if (!dflt.some((x) => x)) dflt[0] = !el.multiple && el.options.length > 0;
            if (picked.every((x, k) => x === dflt[k])) return;
            d.selected = picked.flatMap((x, k) => x ? [k] : []);
          } else {
            if (el.value === el.defaultValue) return;
            d.value = el.value;
          }
          out.push(d);
        });
        return out.slice(0, 200);
        """

    /// Puts changed fields back once a restored page has loaded, only into fields still at their
    /// default (a page that restored its own keeps it), with the input and change events a person's typing sends.
    static let writeFormsJS = """
        const all = [...document.querySelectorAll('input, textarea, select')];
        let n = 0;
        for (const d of fields) {
          let el = d.id ? document.getElementById(d.id) : null;
          if (!el || !['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName)) el = all[d.i];
          if (!el || el.tagName !== d.tag || (el.name || '') !== d.name || (d.id && el.id !== d.id)) continue;
          const type = (el.type || '').toLowerCase();
          if (type === 'password' || type === 'file') continue;
          if ('checked' in d) {
            if (el.checked !== el.defaultChecked) continue;
            el.checked = d.checked;
          } else if ('selected' in d) {
            [...el.options].forEach((o, k) => { o.selected = d.selected.includes(k); });
          } else {
            if (el.value !== el.defaultValue) continue;
            const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, d.value);
          }
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          n += 1;
        }
        return n;
        """

    /// Each tab's sessionStorage (main frame), read just before `relaunch`: history does not carry
    /// it, and some sites keep a sign-in there (one signed out after a relaunch,
    /// hopper#611). Kept only in relaunch.json (0600, deleted once restored), as form fields are.
    static var storage: [Int: [String: Any]] = [:]

    private static func readStorage(_ t: Tab) async {
            guard ["http", "https"].contains(t.webView.url?.scheme ?? "") else { return }
            if let r = try? await Drive.call(t, """
                const items = [];
                let size = 0;
                for (let i = 0; i < sessionStorage.length; i++) {
                  const k = sessionStorage.key(i), v = sessionStorage.getItem(k);
                  size += k.length + v.length;
                  items.push([k, v]);
                }
                return items.length && size < 2000000 ? { origin: location.origin, items } : null;
                """) as? [String: Any] { storage[t.id] = r }
    }

    /// Puts a tab's sessionStorage back before its page's own scripts run: a script at document
    /// start, for that origin only, during the first minute (so a sign-out later is not undone),
    /// and only into keys the page has not set itself.
    static func putBack(_ s: [String: Any], into t: Tab) {
        guard let origin = s["origin"] as? String, let items = s["items"] as? [[String]], !items.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["origin": origin, "items": items, "until": (now() + 60) * 1000]),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = """
            (() => { const s = \(json);
              if (location.origin !== s.origin || Date.now() > s.until) return;
              try { for (const [k, v] of s.items) if (sessionStorage.getItem(k) === null) sessionStorage.setItem(k, v); } catch (e) {}
            })();
            """
        // `Content.prepare` sets each navigation's scripts afresh, and adds this one back.
        t.restoreStorage = WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
        t.webView.configuration.userContentController.addUserScript(t.restoreStorage!)
    }

    private static func readForms(_ t: Tab) async {
        if let r = try? await Drive.call(t, readFormsJS) as? [[String: Any]], !r.isEmpty { forms[t.id] = r }
    }

    static func load() -> Record? {
        guard let d = try? Data(contentsOf: file), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return Record(windows: o["windows"] as? [[String: Any]] ?? [], active: o["active"] as? Bool ?? false,
                      background: o["background"] as? Bool ?? false, target: o["target"] as? Int,
                      targets: o["targets"] as? [String: Int] ?? [:], saved: o["saved"] as? Double ?? 0, hidden: o["hidden"] as? Bool ?? false)
    }

    /// A relaunch whose new run never came up (hopper#2283): saved in the last ten minutes and not
    /// yet put back. A plain start takes it, so the windows return however the app is next started.
    static func unfinished() -> Record? {
        guard let r = load(), r.saved > 0, now() - r.saved < 600 else { return nil }
        return r
    }

    /// Puts the windows back: back to front, hidden ones hidden, the front one in front, without
    /// bringing the app forward unless it was in use.
    static func restore(_ r: Record) {
        let b = Browser.shared
        var map: [Int: Int] = [:]
        var made: [(Tab, [Double])] = []
        var filled: [(Tab, [[String: Any]])] = []
        var front: Tab?
        // Each tab keeps its id, so `--tab ID` from before the relaunch still means that page (hopper#964).
        let oldIDs = r.windows.flatMap { ($0["tabs"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int } }
        b.reserveIDs(through: oldIDs.max() ?? 0)
        for w in r.windows.reversed() {
            let tabsData = w["tabs"] as? [[String: Any]] ?? []
            guard !tabsData.isEmpty else { continue }
            let frame = (w["frame"] as? String).map(NSRectFromString)
            var group: [Tab] = []
            for (i, td) in tabsData.enumerated() {
                let config = (td["profile"] as? String).flatMap { try? Stores.profile($0) }.map { Tab.makeConfiguration(store: $0) }
                b.wantedID = td["id"] as? Int
                let t = Tab(configuration: config, frame: i == 0 ? frame : nil)
                if let st = td["sessionStorage"] as? [String: Any] { putBack(st, into: t) }
                t.owner = td["owner"] as? String ?? Person.id
                t.comeBack(url: td["url"] as? String, state: (td["state"] as? String).flatMap { Data(base64Encoded: $0) }, failed: td["failed"] as? Bool == true)
                t.pinned = td["pinned"] as? Bool ?? false
                if td["muted"] as? Bool == true { t.toggleMute(nil) }
                t.downloadFolder = (td["downloads"] as? String).map { URL(fileURLWithPath: $0) }
                t.note = td["note"] as? String
                t.session = td["session"] as? String
                if let old = td["id"] as? Int { map[old] = t.id }
                if let s = td["scroll"] as? [Double] { made.append((t, s)) }
                if let f = td["fields"] as? [[String: Any]], !f.isEmpty { filled.append((t, f)) }
                group.append(t)
            }
            let visible = w["visible"] as? Bool == true || w["miniaturized"] as? Bool == true
            if visible { group[0].window.orderFront(nil) }
            for (prev, t) in zip(group, group.dropFirst()) {
                if visible { prev.window.addTabbedWindow(t.window, ordered: .above) } else { prev.window.tabGroup?.addWindow(t.window) }
            }
            let sel = tabsData.firstIndex { $0["selected"] as? Bool == true } ?? 0
            let shown = group[min(sel, group.count - 1)]
            group.first?.window.tabGroup?.selectedWindow = shown.window
            if visible {
                b.everShown = true
                shown.window.orderFront(nil)
                if w["miniaturized"] as? Bool == true { shown.window.miniaturize(nil) }
                if w["key"] as? Bool == true { front = shown }
                for t in group { t.updateSound() }
            }
        }
        if let front {
            if r.active {
                front.window.makeKeyAndOrderFront(nil)
                // Only while the user is in the app: going full screen takes over the screen.
                if r.windows.contains(where: { $0["key"] as? Bool == true && $0["fullscreen"] as? Bool == true }) { front.window.toggleFullScreen(nil) }
            } else { front.window.orderFront(nil) }
        }
        if r.hidden { NSApp.hide(nil) }
        // Each session's target, renumbered; an older record has the one target only.
        let olds = r.targets.isEmpty ? r.target.map { ["": $0] } ?? [:] : r.targets
        b.targets = olds.compactMapValues { map[$0] }
        b.lastTarget = olds.first { $0.value == r.target }?.key
        try? FileManager.default.removeItem(at: file)
        summary = ["windows": r.windows.count, "tabs": map.count, "ids": map.map { ["old": $0.key, "new": $0.value] },
                   "target": b.targetID ?? NSNull()]
        // History brings scroll positions back for most pages; for the rest, once each has loaded.
        for (t, s) in made {
            Task { @MainActor in
                let deadline = Date().addingTimeInterval(20)
                try? await Task.sleep(for: .milliseconds(300))
                while (t.webView.isLoading || t.webView.url == nil) && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
                _ = try? await Drive.call(t, "if (scrollX === 0 && scrollY === 0) window.scrollTo(x, y); return 1", ["x": s[0], "y": s[1]])
            }
        }
        for (t, f) in filled {
            Task { @MainActor in
                let deadline = Date().addingTimeInterval(20)
                try? await Task.sleep(for: .milliseconds(300))
                while (t.webView.isLoading || t.webView.url == nil) && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
                _ = try? await Drive.call(t, writeFormsJS, ["fields": f])
            }
        }
    }

    static func report() -> Reply {
        let ids = (summary["ids"] as? [[String: Int]] ?? []).filter { $0["old"] != $0["new"] }.sorted { $0["old"]! < $1["old"]! }
        return Reply(summary, summary.isEmpty ? "This run did not come from a relaunch." :
                        "Restored \(summary["windows"] ?? 0) window(s), \(summary["tabs"] ?? 0) tab(s)" +
                        ((summary["target"] as? Int).map { "; Claude's target is tab \($0)" } ?? "") +
                        (ids.isEmpty ? "" : "\n" + ids.map { "tab \($0["old"]!) is now \($0["new"]!)" }.joined(separator: "\n")))
    }
}
