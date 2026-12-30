import AppKit
import BrowserCore
import WebKit

// The live commands: what `toque` asks of the running app. Each acts on a target tab (--tab ID, else
// the tab Claude last chose, else the front tab) and never brings the app forward unless the
// command is `show` or has --show. Claude's scripts run in WebKit's isolated client world, so the
// page cannot see them; `snapshot` keeps its element list there too, not in the page's DOM.

@MainActor
enum Live {
    /// True while `toque` sends a native click or key to a page: not the user's.
    static var synthetic = false
    /// login-check.sh and bugs-check.sh: made input counts as the user's own, in a scratch copy told so and nowhere else.
    static let byHand = Paths.isScratch && ProcessInfo.processInfo.environment["\(Brand.env)_TEST_HAND"] != nil
    private static var b: Browser { .shared }

    static func run(_ cmd: String, _ a: Args) async throws -> Reply {
        switch cmd {
        // MARK: Tabs and windows
        case "tabs":
            var lines: [String] = [], json: [[String: Any]] = []
            for (i, group) in b.windows.enumerated() {
                let selected = group.first?.window.tabGroup?.selectedWindow
                let visible = group.first?.window.isShown ?? false
                let shown = group.filter { !a.flags.contains("mine") || $0.owner == a.actor }
                if shown.isEmpty { continue }
                let ghost = group.count == 1 && group.first?.ghost == true
                lines.append("Window \(i + 1)\(visible ? "" : ghost ? " (ghost)" : " (hidden)")")
                for t in shown {
                    let sel = t.window === selected || group.count == 1
                    // Whose it is, why, and which session opened it (first 8 characters).
                    let tag = t.owner == Person.id && t.note == nil ? "" :
                        "  [" + ([t.owner] + [t.note, t.session.map { String($0.prefix(8)) }].compactMap { $0 }).joined(separator: " · ") + "]"
                    lines.append("  \(b.targetID(a) == t.id ? "*" : " ")\(sel ? ">" : " ") \(t.id)  \(t.webView.title ?? "")  \(t.webView.url?.absoluteString ?? "")\(tag)")
                    var row: [String: Any] = ["window": i + 1, "id": t.id, "title": t.webView.title ?? "", "url": t.webView.url?.absoluteString ?? "",
                                              "selected": sel, "target": b.targetID(a) == t.id, "visible": visible, "ghost": t.ghost, "loading": t.webView.isLoading,
                                              "owner": t.owner, "note": t.note ?? NSNull(), "session": t.session ?? NSNull()]
                    // --summary: a line about the page from Apple's on-device model (hopper#472).
                    if a.flags.contains("summary"), let line = await tabSummary(t) {
                        lines.append("        " + line)
                        row["summary"] = line
                    }
                    json.append(row)
                }
            }
            return Reply(json, lines.isEmpty ? "No tabs." : lines.joined(separator: "\n"))

        case "tab":
            let t: Tab
            if a[0] == "front" {
                guard let f = b.frontTab else { throw CoreError("no window is showing") }
                t = f
            } else {
                guard let id = a[0].flatMap(Int.init), let found = b.tabs[id] else { throw CoreError("tab ID|front; `\(Brand.cli) tabs` lists them") }
                t = found
            }
            if a.options["for"] != nil || a.options["note"] != nil { t.owner = a.owner ?? t.owner; t.note = a.options["note"] ?? t.note }
            t.handedOver = a.owner == Person.id
            b.setTarget(t.id, a)
            if a.flags.contains("show") { b.show(t) }
            return here(t)

        case "new":
            let url = a[0].flatMap(Settings.resolve) ?? b.startURL
            try keepOut(url, a)
            // A hidden window of Claude's own, or beside `--tab ID|front` (which may be in the user's
            // window) when asked. Never beside the current target: it may be one of the user's tabs.
            let anchor = a.options["tab"] != nil ? try b.target(a, .read) : nil
            let t: Tab
            if let name = a.options["profile"] {
                // A named profile: cookies and site data of its own, kept between runs.
                t = b.newWindow(url: nil, show: false, configuration: Tab.makeConfiguration(store: try Stores.profile(name)))
            } else if a.flags.contains("private") {
                // A hidden private window: a cookie jar of its own, no history.
                t = b.newWindow(url: nil, show: false, configuration: Tab.makeConfiguration(store: .nonPersistent()))
            } else {
                t = a.flags.contains("window") || anchor == nil ? b.newWindow(url: nil, show: false) : b.newTab(url: nil, beside: anchor, select: false)
            }
            t.claim(a)
            t.claudeDriving()
            t.load(url)
            b.setTarget(t.id, a)
            if a.flags.contains("show") { b.show(t) }
            await settle(t, navigating: true)
            return arrived(t)

        case "duplicate":
            // Safari's Duplicate Tab: a copy of the page in a hidden window of Claude's that starts
            // with the source tab's sessionStorage, which is where some sites keep a sign-in
            // of their own. The copy is opened the standard way, by the source page itself
            // (window.open from a script world the page cannot see), so WebKit copies the storage;
            // then its window.opener is cut, so afterwards the two tabs share only what any two tabs
            // share. The source tab is only read.
            let source = try b.target(a, .read)
            guard let url = source.webView.url, ["http", "https"].contains(url.scheme ?? "") else { throw CoreError("nothing to duplicate in tab \(source.id)") }
            let prefs = source.webView.configuration.preferences
            let allowed = prefs.javaScriptCanOpenWindowsAutomatically
            let copy: Tab? = await withCheckedContinuation { done in
                var finished = false
                let finish: (Tab?) -> Void = { t in if !finished { finished = true; done.resume(returning: t) } }
                source.duplicateInto = { finish($0) }
                prefs.javaScriptCanOpenWindowsAutomatically = true
                source.webView.evaluateJavaScript("window.open(location.href, '_blank'); undefined", in: nil, in: .defaultClient) { _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(nil) }
            }
            prefs.javaScriptCanOpenWindowsAutomatically = allowed
            source.duplicateInto = nil
            guard let t = copy else { throw CoreError("tab \(source.id) did not open its copy") }
            t.claim(a)
            if a.options["note"] == nil { t.note = "copy of tab \(source.id)" }
            t.claudeDriving()
            b.setTarget(t.id, a)
            await settle(t, navigating: true)
            _ = try? await t.webView.evaluateJavaScript("window.opener = null")
            if a.flags.contains("show") { b.show(t) }
            return arrived(t)

        case "close":
            try a.refuseUnknown("close", flags: ["mine", "this-session", "all-sessions"])
            if a.flags.contains("mine") {
                // Claude's leftovers: every tab of this actor's. --this-session: only the calling
                // session's. Bare --mine refuses while tabs of other sessions would close too
                // (Hopper #657), unless --all-sessions says that is meant.
                let session = a.options["session"]
                let thisSession = a.flags.contains("this-session")
                if thisSession && (session ?? "").isEmpty {
                    throw CoreError("close --this-session: this command does not know its Claude session (CLAUDE_CODE_SESSION_ID is unset; pass --session ID). Nothing closed.")
                }
                let owned = b.tabs.values.filter { $0.owner == a.actor }
                let mine = thisSession ? owned.filter { $0.session == session } : owned
                let others = mine.filter { $0.session != session }
                if !thisSession && !others.isEmpty && !a.flags.contains("all-sessions") {
                    let list = others.map { "\($0.id) (\($0.session.map { String($0.prefix(8)) } ?? "no session")\($0.note.map { " · " + $0 } ?? ""))" }.joined(separator: ", ")
                    throw CoreError("close --mine would also close \(others.count) tab(s) opened by other Claude sessions: \(list). Nothing closed. Use close --mine --this-session for only your own, or close --mine --all-sessions to close all of them.")
                }
                mine.forEach { $0.window.close() }
                if let id = b.targetID(a), mine.contains(where: { $0.id == id }) { b.setTarget(nil, a) }
                return .text("Closed \(mine.count) tab(s): \(mine.map { String($0.id) }.joined(separator: ", ")).")
            }
            let t = try a[0].flatMap(Int.init).map { id in try b.tabs[id] ?? { throw CoreError("no tab \(id)") }() } ?? b.target(a)
            t.window.close()
            return .text("Closed tab \(t.id).")

        case "show":
            let t = try b.target(a)
            b.show(t)
            return here(t)
        case "address":
            // Types into the address bar as the user would: suggestions, the grey completion, Return.
            let t = try await b.actTarget(a)
            t.claudeDriving()
            // With the address bar off, the field is in the Open box (⌘L) while it is used.
            if Settings.bool("address.bar") { t.window.makeFirstResponder(t.address) } else { t.showOpenBox() }
            if let text = a[0], let editor = t.address.currentEditor() as? NSTextView {
                editor.selectAll(nil)
                for ch in text { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
                await t.suggestionsSettled()
            }
            // --press KEY: a key in the field as the user would press it (tab starts a site's search).
            if let k = a.options["press"], let editor = t.address.currentEditor() as? NSTextView {
                let sel: Selector? = ["tab": #selector(NSResponder.insertTab(_:)), "down": #selector(NSResponder.moveDown(_:)),
                                      "up": #selector(NSResponder.moveUp(_:)), "escape": #selector(NSResponder.cancelOperation(_:))][k]
                guard let sel else { throw CoreError("--press tab, down, up or escape") }
                editor.doCommand(by: sel)
            }
            let shown = t.suggestRows.map { r -> String in
                let kind = r["top"] as? Bool == true ? "top hit" : (r["kind"] as? String ?? "")
                let visited = (r["visited"] as? Double).map { "  (visited \(Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named))))" } ?? ""
                let extra = r["kind"] as? String == "tab" ? "  (switch to tab \(r["tab"] ?? ""))" : (r["tabSearch"] as? String).map { "  (Tab to search \($0))" } ?? ""
                return "\(kind): \(r["engine"].map { "\($0): " } ?? "")\(r["title"] as? String ?? "")  \(r["url"] as? String ?? "")\(extra)\(visited)"
            }
            let completion = (t.address.superview as? AddressBox)?.completionText ?? ""
            if a.flags.contains("enter") {
                // Return as the keyboard sends it: the field editor's insertNewline, which ends
                // editing and then sends the field's action.
                if let editor = t.address.currentEditor() as? NSTextView {
                    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                } else {
                    t.go(nil)
                }
                await settle(t, navigating: true)
                return here(t)
            }
            return .text((["typed: \(t.address.stringValue)" + (completion.isEmpty ? "" : "  [grey: \(completion)]")] + shown).joined(separator: "\n"))
        case "translate":
            let t = try await b.actTarget(a)
            return .text(await Translator.toggle(t))
        case "reader":
            let t = try await b.actTarget(a)
            let state = await Reader.toggle(t)
            return .text(state == "none" ? "No article found on this page." : "Reader \(state).")
        case "ghost":
            let t = try b.target(a)
            let on = a[0] != "off"
            if on {
                guard (t.window.tabbedWindows?.count ?? 1) == 1 else { throw CoreError("tab \(t.id) shares a window with other tabs; ghost works on a window of its own (`\(Brand.cli) new` makes one)") }
                guard !t.window.isShown else { throw CoreError("tab \(t.id) is on screen") }
                guard b.unhideQuietly() else { throw CoreError("the app is hidden (⌘H) with the user's windows; ghost would show them") }
            }
            if on { await b.ghost(t) } else { t.setGhost(false) }
            return .text(t.ghost ? "Ghost: on screen but invisible." : "Ghost off: hidden window.")
        case "peek":
            // For screenshots of the window as the screen draws it (glass and blur included): the
            // target's window, at full opacity, behind every other window and off the screens'
            // edge unless --here, drawn as the key window, never taking focus or clicks.
            let t = try b.target(a)
            guard let w = t.window as? TabWindow else { throw CoreError("no window") }
            if a[0] == "off" {
                w.orderOut(nil)
                t.endPeek()
                return .text("Peek off: hidden window.")
            }
            guard !w.isShown || t.peekFrom != nil else { throw CoreError("tab \(t.id) is on screen") }
            if t.peekFrom == nil { t.peekFrom = w.frame }
            if !a.flags.contains("here") {
                let right = NSScreen.screens.map(\.frame.maxX).max() ?? 0
                w.setFrameOrigin(NSPoint(x: right + 400, y: 0))
            }
            w.ignoresMouseEvents = true
            w.alphaValue = 1
            w.sharingType = .readOnly
            w.keyBehindLock = true
            w.orderBack(nil)
            w.displayIfNeeded()
            return Reply(["window": w.windowNumber], "Peek: window \(w.windowNumber) behind everything (screencapture -l \(w.windowNumber)).")
        case "hide":
            let t = try b.target(a)
            b.hide(t)
            return here(t)

        case "quit":
            try Relaunch.refuseIfDialogs("quit")
            await SessionCookies.save()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return .text("Quitting.")

        // MARK: Navigation
        case "open":
            guard let raw = a[0], let url = Settings.resolve(raw) else { throw CoreError("open ADDRESS") }
            // A tab Claude opened for the user is the user's now: the next page goes in one of Claude's own (hopper#2427).
            let fresh = a.flags.contains("new") || (a.options["tab"] == nil && b.targetID(a).flatMap { b.tabs[$0] }?.handedOver == true)
            if fresh { try keepOut(url, a) }
            let t: Tab
            if fresh {
                // As `new`: a hidden window of Claude's own, or beside `--tab ID|front` when asked.
                t = a.options["tab"] != nil ? b.newTab(url: nil, beside: try b.target(a, .read), select: false) : b.newWindow(url: nil, show: false)
                t.claim(a)
                b.setTarget(t.id, a)
            } else {
                t = try b.target(a)
                if a.options["for"] != nil || a.options["note"] != nil { t.owner = a.owner ?? t.owner; t.note = a.options["note"] ?? t.note }
                if a.owner == Person.id { t.handedOver = true }
            }
            t.claudeDriving()
            if t.keepsOut(url) { throw CoreError(AgentFiles.refusal) }
            t.load(url)
            if a.flags.contains("show") { b.show(t) }
            await settle(t, navigating: true)
            return await failed(t, arrived(t))

        case "where": return here(try b.target(a, .read))
        case "url":
            let u = try b.target(a, .read).webView.url?.absoluteString ?? ""
            return Reply(["url": u], u)
        case "back": let t = try b.target(a); t.claudeDriving(); t.awaited = t.webView.goBack(); await settle(t, navigating: true); return here(t)
        case "forward": let t = try b.target(a); t.claudeDriving(); t.awaited = t.webView.goForward(); await settle(t, navigating: true); return here(t)
        case "reload":
            let t = try b.target(a); t.claudeDriving()
            // An error page's reload would load the error page again: load the address that failed.
            if let e = t.loadError, t.webView.url?.absoluteString == e.url, let u = URL(string: e.url) { t.load(u) } else { t.awaited = t.webView.reload() }
            await settle(t, navigating: true)
            return await failed(t, here(t))
        case "stop": let t = try b.target(a); t.webView.stopLoading(); return here(t)
        case "home": let t = try b.target(a); t.claudeDriving(); t.load(b.startURL); await settle(t, navigating: true); return here(t)
        case "next", "prev":
            // The page's own way to its next or previous page (hopper#474), found as qutebrowser's
            // :navigate does: rel=next, then a control named Next (or ›, », →), then the page after
            // the current one in numbered pagination.
            let t = try await b.actTarget(a)
            t.claudeDriving()
            guard let r = try await Drive.call(t, Locate.library + "\n" + navigateJS, ["dir": cmd]) as? [String: Any] else {
                throw CoreError("no \(cmd == "next" ? "next" : "previous") page link found on this page")
            }
            let name = r["name"] as? String ?? ""
            if let raw = r["url"] as? String, let url = URL(string: raw) {
                t.load(url)
                await settle(t, navigating: true)
            } else if let p = r["at"] as? [NSNumber], p.count == 2 {
                let m = await mark(t, a, see: false)
                nativeClick(t, CGPoint(x: p[0].doubleValue, y: p[1].doubleValue))
                await react(t, since: m)
            }
            let h = here(t)
            return Reply((h.json as? [String: Any] ?? [:]).merging(["followed": name, "how": r["how"] ?? ""]) { a, _ in a }, "Followed \(r["how"] ?? "") “\(name)”.\n" + h.text)
        case "wait":
            let t = try b.target(a)
            let conditions = ["for", "text", "url", "js"].filter { a.options[$0] != nil } + (a.flags.contains("idle") ? ["idle"] : [])
            if conditions.isEmpty { await settle(t, timeout: Double(a[0] ?? "") ?? 20); return here(t) }
            var why: String?
            guard try await Drive.wait(t, a, last: &why) else { throw CoreError("timed out waiting (\(conditions.joined(separator: ", ")))" + (why.map { "; the last answer was: " + $0 } ?? "")) }
            return here(t)

        // MARK: Reading the page
        case "text":
            let t = try b.target(a, .read)
            guard let within = a.options["within"] else { return .text(try await js(t, "return document.body ? document.body.innerText : ''", a)) }
            let f = try await Drive.frame(t, a)
            return .text(describe(try await Drive.call(t, Locate.library + "\nreturn __toque.find(loc).map((e) => e.innerText || '').join('\\n\\n');", ["loc": within], frame: f?.info)))
        case "read":
            let t = try b.target(a, .read)
            let f = try await Drive.frame(t, a)
            let whole = describe(try await Drive.call(t, readJS, ["md": a.flags.contains("markdown"), "twins": !b.content.ignoresAgentFiles(t.webView.url?.host()?.lowercased() ?? "")], frame: f?.info))
            return .text(try a.options["section"].map { try Inspect.section(whole, $0) } ?? whole)
        case "source":
            // The live DOM, not what the server sent: what the page is now.
            let t = try b.target(a, .read)
            return .text(try await js(t, secretFieldJS + Inspect.pageHTMLJS + """

                const d = document.doctype;
                const head = d ? '<!DOCTYPE ' + d.name + (d.publicId ? ' PUBLIC "' + d.publicId + '"' : '') + (d.systemId ? (d.publicId ? '' : ' SYSTEM') + ' "' + d.systemId + '"' : '') + '>\\n' : '';
                return head + pageHTML();
                """, a))
        case "snapshot":
            let t = try b.target(a, .read)
            // --within LOCATOR: one part of the page; --only links,buttons,fields: those controls
            // (and the headings), for a smaller outline (hopper#471).
            let only = a.options["only"] ?? ""
            let groups = only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if let bad = groups.first(where: { !["links", "buttons", "fields"].contains($0) }) { throw CoreError("--only takes links, buttons or fields (comma-separated), not \(bad)") }
            let f = try await Drive.frame(t, a)
            var text = describe(try await Drive.call(t, Locate.library + "\n" + snapshotJS, ["within": a.options["within"] ?? "", "only": groups.joined(separator: ",")], frame: f?.info))
            // A human check (Cloudflare Turnstile, reCAPTCHA, hCaptcha) sits in another site's frame,
            // often in a closed shadow root, so the outline can't show it: say it is there, and that
            // it is the user's to answer. Toque never answers one (hopper#6).
            if a.options["frame"] == nil, a.options["within"] == nil, let frames = try? await Drive.frames(t),
               let check = frames.first(where: { f in ["challenges.cloudflare.com", "google.com/recaptcha", "recaptcha.net/recaptcha", "hcaptcha.com"].contains { f.url.contains($0) } }) {
                let who = check.url.contains("cloudflare") ? "Cloudflare" : check.url.contains("hcaptcha") ? "hCaptcha" : "reCAPTCHA"
                text += "\n(a human check from \(who) is on this page, in frame \(check.number): it is the user's to answer in a visible window (`\(Brand.cli) show`))"
            }
            // --delta: only what changed since this tab's last snapshot of the same page and scope (hopper#484).
            let s = Drive.st(t), url = t.webView.url?.absoluteString ?? ""
            let scope = [a.options["frame"] ?? "", a.options["within"] ?? "", groups.joined(separator: ",")].joined(separator: "|")
            let before = s.lastSnapshot
            s.lastSnapshot = (url, scope, text)
            if a.flags.contains("delta") {
                guard let before, before.url == url, before.frame == scope else {
                    return .text("(no earlier snapshot of this page here: the whole outline)\n" + text)
                }
                return .text(snapshotDelta(before.text, text))
            }
            return .text(text)
        case "update":
            if a.flags.contains("check") { try await Updates.check() }
            return Reply(["version": Updates.current, "newer": Updates.newer as Any? ?? NSNull(), "worthSaying": Updates.worthSaying as Any? ?? NSNull(), "looks": Updates.repository != nil],
                         Updates.newer.map { "\(Brand.name) \($0) can be downloaded; this is \(Updates.current)" } ?? "\(Brand.name) \(Updates.current)" + (Updates.repository == nil ? ", built from the code" : ""))
        case "bench":
            let rounds = max(1, min(30, a.options["rounds"].flatMap(Int.init) ?? 7))
            let looks = (a.options["look"] ?? "mac,safari,flat,clear").split(separator: ",").compactMap { WindowLook(rawValue: String($0)) }
            guard !looks.isEmpty else { throw CoreError("bench [--rounds N] [--look mac,safari,flat,clear]") }
            let r = await WindowBench.run(rounds: rounds, looks: looks)
            return Reply(r.json, r.text)

        case "shot":
            let t = try b.target(a, .read)
            guard let path = a[0] else { throw CoreError("shot PATH") }
            if await t.pinIsShown() { throw CoreError("a PIN is filled in on this page; shots are off until the page moves on") }
            await wholeLoad(t)
            // Only the page: snapshot coordinates start at the top of the page, below the toolbar.
            let config = WKSnapshotConfiguration()
            var full = false
            config.rect = CGRect(x: 0, y: 0, width: t.webView.bounds.width, height: t.webView.bounds.height - topInset(t))
            if let loc = a.options["el"] {
                // One element: its box, after scrolling it into view.
                let f = try await Drive.frame(t, a)
                let all = f == nil ? [] : try await Drive.frames(t)
                var o = CGPoint.zero
                if let f { o = try await Drive.offset(t, f, in: all) }
                let r = try await Drive.call(t, Locate.library + "\nconst e = __toque.one(loc, nth); e.scrollIntoView({ block: 'center', inline: 'center' }); const b = e.getBoundingClientRect(); return [b.left, b.top, b.width, b.height];",
                                             ["loc": loc, "nth": a.options["nth"] ?? ""], frame: f?.info) as? [NSNumber] ?? []
                guard r.count == 4 else { throw CoreError("could not find \(loc)") }
                let z = t.webView.pageZoom
                config.rect = CGRect(x: (o.x + r[0].doubleValue) * z, y: (o.y + r[1].doubleValue) * z, width: r[2].doubleValue * z, height: r[3].doubleValue * z)
            } else if a.flags.contains("full") {
                full = true
            }
            // --labels: the last snapshot's numbers drawn on their elements (hopper#486).
            var boxes: [[Double]] = [], fresh = false
            if a.flags.contains("labels") {
                guard a.options["el"] == nil, !a.flags.contains("full"), !a.flags.contains("toolbar") else { throw CoreError("--labels works on the visible page only") }
                let boxJS = """
                    const els = window.__abrEls; if (!els) return null;
                    return els.map((e, i) => { if (!e.isConnected) return null; const r = e.getBoundingClientRect();
                      if (r.width < 1 || r.height < 1 || r.bottom < 0 || r.right < 0 || r.top > innerHeight || r.left > innerWidth) return null;
                      return [i + 1, r.left, r.top, r.width, r.height]; }).filter(Boolean);
                    """
                var found = try await Drive.call(t, boxJS) as? [[NSNumber]]
                if found == nil {
                    // No snapshot yet on this page: take one, so the numbers mean something.
                    _ = try await Drive.call(t, Locate.library + "\n" + snapshotJS, ["within": "", "only": ""])
                    found = try await Drive.call(t, boxJS) as? [[NSNumber]]
                    fresh = true
                }
                boxes = (found ?? []).map { $0.map(\.doubleValue) }
            }
            var image = full ? try await whole(t) : try await t.webView.takeSnapshot(configuration: config)
            if a.flags.contains("toolbar") { image = try windowImage(t, page: image) }
            if !boxes.isEmpty { image = label(image, boxes, zoom: t.webView.pageZoom) }
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { throw CoreError("snapshot failed") }
            try png.write(to: URL(fileURLWithPath: path))
            if a.flags.contains("labels") {
                return Reply(["path": path, "labels": boxes.count, "snapshotTaken": fresh],
                             "\(path)\n\(boxes.count) numbered element(s) in view" + (fresh ? " (from a snapshot taken now: `\(Brand.cli) snapshot` lists them)" : ""))
            }
            return Reply(["path": path], path)
        case "pdf":
            let t = try b.target(a, .read)
            guard let path = a[0] else { throw CoreError("pdf PATH") }
            if await t.pinIsShown() { throw CoreError("a PIN is filled in on this page; PDFs are off until the page moves on") }
            await wholeLoad(t)
            let data = try await t.webView.pdf(configuration: WKPDFConfiguration())
            try data.write(to: URL(fileURLWithPath: path))
            return Reply(["path": path, "bytes": data.count], path)

        // MARK: Acting on the page
        case "click":
            let t = try await b.actTarget(a)
            t.claudeDriving()
            let m = await mark(t, a)
            // `--human`: the pointer travels to a spot inside the element, waits and holds the press.
            let human = Human.on(a)
            var p: CGPoint, width = 16.0
            if human { (p, width) = try await Human.target(t, a.positional, a) } else { p = try await Drive.point(t, a.positional, a) }
            let mods = try Drive.mods(a.options["mods"])
            if let over = await unseen(t, a) { throw CoreError("nothing clicked: \(over) lies over it, invisible, and would take the click. `jsclick` presses the control itself") }
            if a.flags.contains("right") {
                if human { await Human.travel(t, to: p, width: width); await Human.pause(Human.dwell()) }
                // A native right click opens a context menu that holds the main thread; the page gets
                // the events from script instead (untrusted).
                _ = try await Drive.call(t, """
                    const e = document.elementFromPoint(x, y); if (!e) throw new Error('nothing at that point');
                    const o = { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 2, buttons: 2 };
                    e.dispatchEvent(new MouseEvent('mousedown', o)); e.dispatchEvent(new MouseEvent('mouseup', o)); e.dispatchEvent(new MouseEvent('contextmenu', o));
                    return 1
                    """, ["x": p.x, "y": p.y])
            } else if a.flags.contains("double"), human {
                await Human.click(t, p, width: width, mods: mods, double: true)
            } else if a.flags.contains("double") {
                Drive.mouse(t, [(.mouseMoved, p), (.leftMouseDown, p), (.leftMouseUp, p)], clicks: 1, mods: mods)
                Drive.mouse(t, [(.leftMouseDown, p), (.leftMouseUp, p)], clicks: 2, mods: mods)
            } else if mods.isEmpty, a.positional.count == 1, a.options["frame"] == nil {
                // Press, then look again before letting go: a page may move what was pressed
                // (Teams focuses the whole post on mouse down and scrolls it, which can push the
                // button out of view). Let go where the element is now, bringing it back into
                // view if needed, so the click still reaches it instead of whatever slid under
                // the pointer.
                // First wait until it holds still (a page that is loading or restoring its
                // scroll moves things just after they are found), then press for about as long
                // as a hand would.
                if human {
                    await Human.press(t, p, width: width)
                } else {
                if let q = try? await Drive.call(t, Locate.library + """

                    const e = __toque.one(loc, nth);
                    const at = () => { const b = e.getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2]; };
                    let last = at();
                    for (let i = 0, still = 0; i < 60 && still < 2; i++) {
                      await new Promise((r) => setTimeout(r, 25));
                      const now = at();
                      still = now[0] === last[0] && now[1] === last[1] ? still + 1 : 0;
                      last = now;
                    }
                    if (last[1] < 0 || last[1] > innerHeight) last = __toque.centre(e);
                    return last;
                    """, ["loc": a.positional[0], "nth": a.options["nth"] ?? ""]) as? [NSNumber], q.count == 2 {
                    p = CGPoint(x: q[0].doubleValue, y: q[1].doubleValue)
                }
                nativeClick(t, p, [.mouseMoved, .leftMouseDown])
                await pause(40)
                }
                var up = p
                if let q = try? await Drive.call(t, Locate.library + """

                    const e = __toque.one(loc, nth);
                    const at = () => { const b = e.getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2, b]; };
                    const settle = async () => {
                      let last = at();
                      for (let i = 0, still = 0; i < 28 && still < need; i++) {
                        await new Promise((r) => setTimeout(r, 25));
                        const now = at();
                        still = now[0] === last[0] && now[1] === last[1] ? still + 1 : 0;
                        last = now;
                      }
                      return last;
                    };
                    let [cx, cy, b] = await settle();
                    if (x >= b.left && x <= b.right && y >= b.top && y <= b.bottom) return [x, y];
                    const reachable = () => { const h = document.elementFromPoint(cx, cy); return h && (h === e || e.contains(h)); };
                    if (!reachable()) {
                      // Pushed out of view (or under something) while held: bring it back to the
                      // middle, as a hand would scroll.
                      e.scrollIntoView({ block: 'center', inline: 'center' });
                      need = 2;
                      [cx, cy] = await settle();
                    }
                    return [cx, cy];
                    """, ["loc": a.positional[0], "nth": a.options["nth"] ?? "", "x": p.x, "y": p.y, "need": human ? 0 : 2]) as? [NSNumber], q.count == 2 {
                    up = CGPoint(x: q[0].doubleValue, y: q[1].doubleValue)
                }
                nativeClick(t, up, [.leftMouseUp])
            } else if human {
                await Human.click(t, p, width: width, mods: mods)
            } else if mods.isEmpty {
                nativeClick(t, p)
            } else {
                Drive.mouse(t, [(.mouseMoved, p), (.leftMouseDown, p), (.leftMouseUp, p)], mods: mods)
            }
            await react(t, since: m)
            // A click in a frame changes that frame, which the count does not see.
            let hint = a.options["frame"] == nil && t.opened.count == m.opened && t.downloadsBegun == m.downloads ? await watchHint(t, since: m) : nil
            if t.leaving { await settle(t, navigating: true) }
            let bare = here(t)
            var reply = await report(t, a, since: m, bare)
            // What changed inside a web component shows in the outline, not in the count.
            if let hint, reply.text == bare.text { reply.text += "\n" + (await cover(t, a) ?? hint) }
            return reply
        case "jsclick":
            let t = try await b.actTarget(a)
            guard let loc = a[0] else { throw CoreError("jsclick ID|LOCATOR") }
            t.claudeDriving()
            let m = await mark(t, a)
            let f = try await Drive.frame(t, a)
            _ = try await Drive.call(t, Locate.library + "\n__toque.one(loc, nth).click(); return ''", ["loc": loc, "nth": a.options["nth"] ?? ""], frame: f?.info)
            await react(t, since: m)
            return await report(t, a, since: m, here(t))
        case "fill":
            let t = try await b.actTarget(a)
            t.claudeDriving()
            return try await Fill.run(t, a)
        case "choose":
            let t = try await b.actTarget(a)
            guard let id = a[0], let option = a[1] else { throw CoreError("choose ID|LOCATOR OPTION") }
            t.claudeDriving()
            let m = await mark(t, a)
            let f = try await Drive.frame(t, a)
            let r = try await Drive.call(t, Locate.library + """

                const e = __toque.one(id, nth);
                if (e.tagName !== 'SELECT') {
                  const drawn = e.matches('[role=combobox], [aria-haspopup], [role=listbox]') || !!e.closest('[role=combobox]');
                  throw new Error(id + ' is not a drop-down menu' + (drawn ? ': it is a custom drop-down; use `toque fill "NAME=OPTION"`, or click it and then its option' : ''));
                }
                const want = option.trim().toLowerCase();
                const o = [...e.options].find((o) => o.value.toLowerCase() === want || o.text.trim().toLowerCase() === want)
                       || [...e.options].find((o) => o.text.trim().toLowerCase().includes(want));
                if (!o) throw new Error('no option ' + option + '; options: ' + [...e.options].map((o) => o.text.trim()).join(', '));
                e.focus();
                e.selectedIndex = o.index;   // not by value, which two options can share
                e.dispatchEvent(new Event('input', { bubbles: true }));
                e.dispatchEvent(new Event('change', { bubbles: true }));
                // Say so when the choice did not take (hopper#1789): the page put the menu back, or
                // the menu is a hidden one under a drop-down the page draws itself (some help desks'),
                // which may not have heard of it.
                await new Promise((r) => setTimeout(r, 150));
                if (e.options[e.selectedIndex] !== o && e.value !== o.value) throw new Error('chose ' + o.text.trim() + ', but the page put the menu back to "' + (e.options[e.selectedIndex]?.text.trim() || '') + '"; click its drop-down and then the option instead');
                const box = e.getBoundingClientRect(), st = getComputedStyle(e);
                const hidden = box.width < 4 || box.height < 4 || st.display === 'none' || st.visibility === 'hidden' || +st.opacity === 0
                  || (st.clip.startsWith('rect') && st.clip.replace(/[^0-9]/g, '') === '0000') || (e.checkVisibility && !e.checkVisibility({ visibilityProperty: true, opacityProperty: true }));
                return 'chose ' + o.text.trim() + (hidden ? ' in a hidden menu; the page draws its own drop-down and may not show it: check with snapshot, or click the drop-down and then its option' : '');
                """, ["id": id, "option": option, "nth": a.options["nth"] ?? ""], frame: f?.info)
            await react(t, since: m, idle: 0.1)
            return await report(t, a, since: m, .text(r as? String ?? ""))
        case "type":
            let t = try await b.actTarget(a)
            guard let text = a[0] else { throw CoreError("type TEXT [ID|LOCATOR] [--clear] [--keys]") }
            t.claudeDriving()
            let m = await mark(t, a)
            let f = try await Drive.frame(t, a)
            let rest = Array(a.positional.dropFirst())
            let human = Human.on(a)
            if !rest.isEmpty {
                _ = try await Drive.call(t, "window.__toqueHad = document.activeElement; return 1", frame: f?.info)
                if human {
                    let (p, w) = try await Human.target(t, rest, a)
                    await Human.click(t, p, width: w)
                } else {
                    nativeClick(t, try await Drive.point(t, rest, a))
                }
                if rest.count == 1 {
                    // The click may land on a wrapper that takes no focus (a div with role=combobox
                    // around its input, as React libraries make them): focus the element's own field.
                    try? await Task.sleep(for: .milliseconds(100))
                    _ = try await Drive.call(t, Locate.library + """

                        const a = document.activeElement;
                        if (a && a !== document.body) return 1;
                        let e;
                        try { e = __toque.one(loc, nth); } catch (x) { return 1; }   // gone with its dialog: said below
                        const ok = (x) => x && (x.isContentEditable || (/^(INPUT|TEXTAREA)$/.test(x.tagName) && !x.disabled));
                        const own = (x) => x && [...x.querySelectorAll('input:not([type=hidden]), textarea, [contenteditable]')].find(ok);
                        const ref = (x) => (x.getAttribute('aria-controls') || x.getAttribute('aria-owns') || '').split(/\\s+/).map((id) => document.getElementById(id)).find(Boolean);
                        const box = ok(e) ? e : own(e) || (ref(e) && (ok(ref(e)) ? ref(e) : own(ref(e))));
                        (box || e).focus();
                        return 1
                        """, ["loc": rest[0], "nth": a.options["nth"] ?? ""], frame: f?.info)
                }
            }
            // A focused element that takes no text (a custom drop-down): real keys, so its own
            // type-ahead handlers see them.
            // With an element named, it must still be there, and a focus that takes no text must be
            // in it: when its dialog closed under the click, the focus went back to the page, and
            // the keys meant for the dialog went to whatever had it (hopper#2179).
            let named = rest.count == 1 ? rest[0] : ""
            let focus = try await Drive.call(t, Locate.library + """

                let e = document.activeElement;
                while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement;
                const kind = !e || e === document.body ? 'none'
                  : e.isContentEditable || (/^(INPUT|TEXTAREA)$/.test(e.tagName) && !e.readOnly && !e.disabled) ? 'text' : 'other';
                // A text field with the focus is where the click meant to go, even if the element
                // clicked made way for it (a "Write a reply" box that opens an editor).
                // Not when the focus was there before the click, which then never landed (a layer over the field took it).
                if (!loc || (kind === 'text' && document.activeElement !== window.__toqueHad)) return kind;
                let it = null;
                try { it = __toque.one(loc, nth); } catch (x) { return 'gone'; }
                if (!it.isConnected || !__toque.visible(it)) return 'gone';
                if (kind === 'none') return kind;
                // The element is a text field, but the click left the focus on something else (a date
                // picker's pop-up, a dismissed dialog's opener): give the field the focus itself
                // (hopper#955, hopper#2043).
                const takes = (x) => x.isContentEditable || (/^(INPUT|TEXTAREA)$/.test(x.tagName) && !x.readOnly && !x.disabled
                  && !['checkbox', 'radio', 'button', 'submit', 'reset', 'file', 'image', 'range', 'color', 'hidden'].includes(x.type));
                if (takes(it) && e !== it) { it.focus(); if (document.activeElement === it || it.contains(document.activeElement)) return 'text'; }
                const ref = (x) => (x.getAttribute('aria-controls') || x.getAttribute('aria-owns') || '').split(/\\s+/).map((id) => document.getElementById(id)).filter(Boolean);
                const near = e === it || it.contains(e) || e.contains(it) || it.control === e || ref(it).some((r) => r === e || r.contains(e))
                  || (it.getRootNode().host && it.getRootNode().host.contains(e));
                return near ? kind : 'elsewhere:' + e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') + (__toque.name(e) ? ' "' + __toque.name(e).slice(0, 40) + '"' : '');
                """, ["loc": named, "nth": a.options["nth"] ?? ""], frame: f?.info) as? String
            if focus == "gone" { throw CoreError("\(named) is no longer on the page (did its dialog close?); nothing typed. Run snapshot again") }
            if let other = focus, other.hasPrefix("elsewhere:") {
                throw CoreError("the focus is on \(other.dropFirst(10)), not in \(named) (did its dialog close?); nothing typed")
            }
            if focus == "none", !a.flags.contains("keys") { throw CoreError("nothing is focused; give an element") }
            // Typing at the focus with no element named, when the focus is not a text field (a
            // reply box that never opened), would send the text to the page as shortcuts: refuse.
            if focus == "other", rest.isEmpty, !a.flags.contains("keys") {
                throw CoreError("the focus is not a text field, so nothing was typed; give the field, or --keys to send keys")
            }
            let takesText = focus == "text"
            if a.flags.contains("clear"), takesText, human {
                try await Human.key(t, "cmd+a")
                try await Human.key(t, "backspace")
            } else if a.flags.contains("clear"), takesText {
                _ = try await Drive.call(t, """
                    const e = document.activeElement;
                    if (typeof e.select === 'function' && 'value' in e) e.select(); else document.execCommand('selectAll');
                    document.execCommand('delete');
                    if ('value' in e && e.value) { e.value = ''; e.dispatchEvent(new Event('input', { bubbles: true })); }
                    return 1
                    """, frame: f?.info)
            }
            if human {
                try await Human.type(t, text)
                return .text("typed \(text.count) key(s) gradually")
            }
            if a.flags.contains("keys") || !takesText {
                try await Drive.typeKeys(t, text, delay: Double(a.options["delay"] ?? "") ?? 0)
                await react(t, since: m, touch: true, idle: 0.1)
                return await report(t, a, since: m, .text("typed \(text.count) key(s)" + (focus == "other" ? " into a field that takes no text (as keys)" : "")))
            }
            let r = try await Drive.call(t, """
                const e = document.activeElement;
                if (!e || e === document.body) throw new Error('nothing is focused; give an element id');
                if (!text) return 'cleared ' + e.tagName.toLowerCase();
                if (!document.execCommand('insertText', false, text)) {
                  e.value = (e.value || '') + text;
                  e.dispatchEvent(new Event('input', { bubbles: true }));
                }
                return 'typed into ' + e.tagName.toLowerCase() + (e.name ? ' ' + e.name : '');
                """, ["text": text], frame: f?.info)
            await react(t, since: m, idle: 0.1)
            return await report(t, a, since: m, .text(r as? String ?? ""))
        case "key":
            let t = try await b.actTarget(a)
            guard let name = a[0] else { throw CoreError("key NAME") }
            // The clipboard would show what snapshot masks.
            if ["c", "x"].contains(name.lowercased().split(separator: "+").last.map(String.init)), name.contains("+") {
                let pin = await t.pinIsShown(), secret = await t.secretIsShown()
                if pin || secret { throw CoreError("a password, PIN, key or secret shows on this page; copying is off until the page moves on") }
            }
            t.claudeDriving()
            let m = await mark(t, a)
            if Human.on(a) { try await Human.key(t, name) } else { try Drive.key(t, name) }
            await react(t, since: m, touch: true, idle: 0.25)
            return await report(t, a, since: m, here(t))
        case "eval":
            let t = try await b.actTarget(a)
            if await t.passwordIsFilled() { throw CoreError("a password is filled in on this page; eval is off until the page moves on") }
            if await t.secretIsShown() { throw CoreError("a field on this page shows a key or secret (snapshot masks it); eval is off until the page moves on") }
            let body = try a.options["file"].map { try String(contentsOfFile: $0, encoding: .utf8) } ?? a.positional.joined(separator: " ")
            let code = Drive.evalBody(body)
            let world: WKContentWorld = a.flags.contains("isolated") ? .defaultClient : .page
            let f = try await Drive.frame(t, a)
            return .text(describe(try await Drive.call(t, code, frame: f?.info, world: world)))
        case "find" where a.flags.contains("tabs"):
            // Every tab whose page has the text, with the lines that hold it (hopper#472).
            guard !a.positional.isEmpty else { throw CoreError("find TEXT --tabs") }
            let q = a.positional.joined(separator: " ")
            var lines: [String] = [], json: [[String: Any]] = []
            for t in b.windows.flatMap({ $0 }) where !a.flags.contains("mine") || t.owner == a.actor {
                guard !t.isStartPage, let found = try? await Drive.call(t, """
                    const want = q.toLowerCase();
                    const text = document.body ? document.body.innerText : '';
                    const hits = text.split('\\n').map((l) => l.trim()).filter((l) => l && l.toLowerCase().includes(want));
                    return [hits.length, hits.slice(0, 3).map((l) => l.length > 160 ? l.slice(0, 159) + '…' : l)];
                    """, ["q": q]) as? [Any], let n = found.first as? Int, n > 0 else { continue }
                let hits = found.last as? [String] ?? []
                lines.append("\(t.id)  \(t.webView.title ?? "")  \(t.webView.url?.absoluteString ?? "")  (\(n) line\(n == 1 ? "" : "s"))")
                lines += hits.map { "      " + $0 }
                json.append(["id": t.id, "title": t.webView.title ?? "", "url": t.webView.url?.absoluteString ?? "", "count": n, "lines": hits])
            }
            return Reply(json, lines.isEmpty ? "No tab has “\(q)”." : lines.joined(separator: "\n"))
        case "find":
            let t = try b.target(a, .read)
            guard !a.positional.isEmpty else { throw CoreError("find TEXT") }
            let found = await t.find(a.positional.joined(separator: " "), backwards: a.flags.contains("back"))
            return Reply(["found": found], found ? "Found." : "Not found.")
        case "zoom":
            let t = try await b.actTarget(a)
            switch a[0] {
            case "in": UICommands.zoom(t, by: 1.1)
            case "out": UICommands.zoom(t, by: 1 / 1.1)
            case "reset": UICommands.zoom(t, to: 100)
            case let p?: guard let n = Double(p.replacingOccurrences(of: "%", with: "")) else { throw CoreError("zoom in|out|reset|PERCENT") }; UICommands.zoom(t, to: n)
            case nil: break
            }
            let z = Int((t.webView.pageZoom * 100).rounded())
            return Reply(["zoom": z], "\(z)%")
        case "upload":
            let t = try await b.actTarget(a)
            // Files that exist (the command line makes them absolute); anything else is the element.
            let ids = a.positional.filter { !FileManager.default.fileExists(atPath: $0) }
            let files = a.positional.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
            if ids.count > 1 { throw CoreError("no file \(ids.first { $0.hasPrefix("/") } ?? ids[0])") }
            guard !files.isEmpty else { throw CoreError("upload PATH... [ID]") }
            t.pendingUploads = files
            t.uploadsTaken = 0
            if let id = ids.first { t.claudeDriving(); nativeClick(t, try await Drive.point(t, [id], a))
                // Some pages fetch their uploader first, so the chooser comes a while after the click (hopper#580).
                for _ in 0..<60 where t.pendingUploads != nil { await pause(50) }
            }
            let used = t.pendingUploads == nil
            let left = files.dropFirst(t.uploadsTaken).map(\.lastPathComponent)
            return Reply(["queued": files.map(\.path), "used": used, "given": used ? t.uploadsTaken : 0],
                         !used ? "Queued \(files.count) file(s) for this page's next file chooser (until it leaves the page, or five minutes)."
                         + (ids.isEmpty ? "" : " Nothing is uploaded yet: the click opened no file chooser within 3 seconds. Open the page's menu and click its upload again.")
                         : "Gave the page \(t.uploadsTaken) file(s)." + (left.isEmpty ? "" : " The field takes only one; left out: " + left.joined(separator: ", ")))
        case "dialog":
            let t = try await b.actTarget(a)
            guard let d = t.dialog else { return Reply(["dialog": NSNull()], "No dialog waiting.") }
            guard let action = a[0] else {
                return Reply(["kind": d.kind.rawValue, "message": d.message], "\(d.kind.rawValue): \(d.message)")
            }
            if let text = a[1] { d.answer = text; d.input?.stringValue = text }
            t.answerDialog(d, action == "accept" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
            return .text("\(action == "accept" ? "Accepted" : "Dismissed") the \(d.kind.rawValue).")
        case "password new":
            let t = try await b.actTarget(a)
            let result = try await t.claudeStrongPassword(user: a[0], rules: a.options["rules"], field: a.options["field"], replace: a.flags.contains("replace"))
            return Reply(["result": result], result)
        case "password change":
            let t = try await b.actTarget(a)
            let result = a.flags.contains("undo") ? try await t.claudeUndoPasswordChange(user: a[0])
                : try await t.claudeChangePassword(user: a[0], rules: a.options["rules"])
            return Reply(["result": result], result)
        case "signin code":
            let t = try await b.actTarget(a)
            let result = try await t.claudeCode(fill: a[0] == "fill", wait: a.flags.contains("wait") ? a.int("timeout", 60) : 0)
            return Reply(["result": result], result)
        case "pin":
            let t = try await b.actTarget(a)
            let result = try await t.claudePIN(a[0])
            return Reply(["result": result], result)
        case "signin":
            let t = try await b.actTarget(a)
            let result = try await t.claudeSignIn(user: a[0])
            try? await Task.sleep(for: .milliseconds(500))
            await settle(t, navigating: true)
            return Reply(["result": result, "url": t.webView.url?.absoluteString ?? ""], result + "\n" + here(t).text)

        // MARK: Site switches
        case "wall":
            switch a[0] ?? "" {
            case "add":
                let t = try await b.actTarget(a)
                guard UICommands.onSite(t) else { throw CoreError("the wall takes a website's video") }
                try VideoWall.open(beside: t).add(t)
            case "remove":
                guard let w = VideoWall.shared else { throw CoreError("the video wall is not open") }
                var t = try await b.actTarget(a)
                if let id = a[1].flatMap(Int.init) {
                    guard let x = w.tabs.first(where: { $0.id == id }) else { throw CoreError("tab \(id) is not in the wall") }
                    t = x
                }
                w.remove(t)
            case "sound":
                guard let w = VideoWall.shared, let id = a[1].flatMap(Int.init), let t = w.tabs.first(where: { $0.id == id }) else { throw CoreError("wall sound TAB (a tab in the wall)") }
                w.give(soundTo: t)
            case "close": VideoWall.shared?.close(closingTab: true)
            case "": break
            default: throw CoreError("wall [add|remove [TAB]|sound TAB|close]")
            }
            let s = VideoWall.shared?.status ?? []
            return Reply(["open": VideoWall.shared != nil, "videos": s],
                         s.isEmpty ? "The video wall is empty." : s.map { "\($0["tab"]!)  \($0["sound"] as? Bool == true ? "♪ " : "  ")\($0["title"]!)" }.joined(separator: "\n"))
        case "dark":
            let t = try await b.actTarget(a)
            guard UICommands.onSite(t) else { throw CoreError("dark pages apply to websites; this tab is not showing one") }
            if let v = a[0] {
                guard ["on", "off", "auto"].contains(v) else { throw CoreError("dark on|off|auto") }
                UICommands.toggleDark(t, to: v, actor: a.actor)
            }
            for k in ["brightness", "contrast", "sepia"] {
                if a.flags.contains("reset") { try UICommands.adjustDark(t, k, nil, actor: a.actor) }
                if let raw = a.options[k] { try UICommands.adjustDark(t, k, raw == "default" ? nil : raw, actor: a.actor) }
            }
            let host = t.webView.url?.host()?.lowercased() ?? ""
            let s = b.content.darkStatus(host: host, in: t)
            return Reply(s.json, s.text)
        case "block":
            let t = try await b.actTarget(a)
            if let v = a[0] {
                guard ["on", "off"].contains(v) else { throw CoreError("block on|off") }
                UICommands.toggleBlock(t, to: v, actor: a.actor)
                await settle(t, navigating: true)
            }
            let host = t.webView.url?.host()?.lowercased() ?? ""
            let on = b.content.blockingOn(host: host, in: t)
            return Reply(["host": host, "blocking": on], "Blocking \(on ? "on" : "off") for \(host).")
        case "blocked":
            let t = try b.target(a, .read)
            let host = t.webView.url?.host()?.lowercased() ?? ""
            let hosts = Dictionary(grouping: t.blocked, by: { hostOf($0) }).mapValues(\.count).sorted { $0.value > $1.value }
            return Reply(["host": host, "on": b.content.blockingOn(host: host, in: t), "count": t.blocked.count, "requests": t.blocked, "status": b.content.status],
                         "\(t.blocked.count) requests blocked on this page (blocking \(b.content.blockingOn(host: host, in: t) ? "on" : "off")).\n"
                         + hosts.prefix(20).map { "  \($0.value)  \($0.key)" }.joined(separator: "\n"))
        case "style":
            b.content.refreshStatic()
            return .text("Styles reloaded; open pages pick them up when reloaded.")
        case "download":
            let t = try await b.actTarget(a)
            t.claudeDriving()
            guard let raw = a[0] ?? t.webView.url?.absoluteString,
                  let url = URL(string: raw, relativeTo: t.webView.url)?.absoluteURL else { throw CoreError("download URL (or a target tab with a page)") }
            if t.keepsOut(url) { throw CoreError(AgentFiles.refusal) }
            let download = await t.webView.startDownload(using: URLRequest(url: url))
            b.downloads.track(download, actor: t.currentDriver)
            let item = await b.downloads.wait(for: download, timeout: Double(a.options["timeout"] ?? "") ?? 300)
            guard let item, item.state == "done" else { throw CoreError("download \(item?.state ?? "timed out"): \(url.absoluteString)") }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: item.path)[.size] as? Int) ?? 0
            return Reply(["path": item.path, "url": url.absoluteString, "bytes": bytes, "state": item.state], item.path)
        case "save":
            // The document the tab shows, read by the page itself: the bytes it already
            // has, which a new download may not get.
            guard let out = a[0] else { throw CoreError("save PATH") }
            let t = try await b.actTarget(a)
            guard let got = try await Drive.call(t, """
                const r = await fetch(location.href, {credentials: 'include'});
                if (!r.ok) throw new Error('HTTP ' + r.status);
                const b = new Uint8Array(await r.arrayBuffer());
                let s = '';
                for (let i = 0; i < b.length; i += 32768) s += String.fromCharCode.apply(null, b.subarray(i, i + 32768));
                return [r.headers.get('content-type') || '', btoa(s)];
                """, world: .defaultClient) as? [Any], let type = got.first as? String,
                  let data = (got.last as? String).flatMap({ Data(base64Encoded: $0) }) else { throw CoreError("save: the page gave nothing") }
            let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return Reply(["path": url.path, "bytes": data.count, "type": type, "url": t.webView.url?.absoluteString ?? ""], "\(url.path)  \(data.count) bytes  \(type)")
        case "downloads":
            if a[0] == "wait" { await b.downloads.wait(timeout: Double(a.options["timeout"] ?? "") ?? 300) }
            if a[0] == "clear" { b.downloads.clear() }
            if a[0] == "cancel" {
                // ID, else the newest running one (that tab's, with --tab ID), as Stop on its row does.
                let want = a[1].flatMap(Int.init), tab = a.options["tab"].flatMap(Int.init)
                guard let item = b.downloads.list.first(where: { $0.state == "running" && (want == nil || $0.id == want) && (tab == nil || $0.tab == tab) }) else {
                    throw CoreError(want.map { "download \($0) is not running" } ?? "no download is running")
                }
                b.downloads.cancel(item)
                await b.downloads.wait(timeout: 5, for: item.id)
            }
            if a[0] == "retry" {
                let want = a[1].flatMap(Int.init)
                guard let item = b.downloads.list.first(where: { $0.state == "failed" && (want == nil || $0.id == want) }) else {
                    throw CoreError(want.map { "download \($0) is not a failed download on the toolbar's list" } ?? "no failed download on the toolbar's list")
                }
                b.downloads.retry(item)
                try? await Task.sleep(for: .milliseconds(300))
            }
            var rows = try b.store.downloads(limit: a.int("limit", 10))
            var running = b.downloads.running
            // Which tab each download on the list came from; `--tab ID` keeps only that tab's, from
            // the list (this run of the app), so tools downloading side by side find their own.
            let tabOf = Dictionary(b.downloads.list.compactMap { i in i.tab.map { (i.id, $0) } }, uniquingKeysWith: { a, _ in a })
            rows = rows.map { r in var r = r; if let id = r["id"] as? Int, let t = tabOf[id] { r["tab"] = t }; return r }
            if let want = a.options["tab"].flatMap(Int.init) {
                let mine = Set(tabOf.filter { $0.value == want }.keys)
                rows = b.downloads.list.filter { $0.tab == want }.map { ["id": $0.id, "path": $0.path, "url": $0.url, "state": $0.state, "tab": want] }
                running = running.filter { mine.contains(($0["id"] as? Int) ?? -1) }
            }
            return Reply(["running": running, "recent": rows],
                         (running.isEmpty ? "" : running.map { "running  \(Int((($0["fraction"] as? Double) ?? 0) * 100))%  \($0["path"] ?? "")" }.joined(separator: "\n") + "\n")
                         + rows.map { "\(($0["state"] as? String ?? "").padding(toLength: 8, withPad: " ", startingAt: 0)) \($0["path"] as? String ?? "")  \($0["url"] ?? "")" }.joined(separator: "\n"))

        // MARK: The live interface (App Kit rule 4)
        case "ui state":
            return Reply(uiState(), JSON.string(uiState()))
        case "ui menus":
            let over = b.frontTab ?? (try? b.target(a, .read))
            await over?.askPageState()
            let rows = Menus.table(over)
            var last = "", lines: [String] = []
            for r in rows {
                let m = r["menu"] as? String ?? ""
                if m != last { lines.append("\(m)"); last = m }
                let title = r["title"] as? String ?? ""
                lines.append(title == "-" ? "  ───" : "  \(title)  \(r["key"] as? String ?? "")\(r["enabled"] as? Bool == true ? "" : "  (dimmed)")")
            }
            return Reply(rows, lines.joined(separator: "\n"))
        case "ui commands":
            let rows = UICommands.table
            return Reply(rows, rows.map { r in
                let key = (r["key"] as? String).map { $0.isEmpty ? "" : $0 } ?? ""
                return "\((r["id"] as? String ?? "").padding(toLength: 20, withPad: " ", startingAt: 0)) \(key.padding(toLength: 14, withPad: " ", startingAt: 0)) \(r["menu"] ?? "") › \(r["label"] ?? "")\(r["asks"] as? Bool == true ? "  (takes a value)" : "")\(r["guiOnly"] as? Bool == true ? "  (user only)" : "")"
            }.joined(separator: "\n"))
        case "ui run":
            guard let id = a[0] else { throw CoreError("ui run ID [VALUE]") }
            // What acts on a tab needs one of Claude's, or the user's by name, as `click` does. New
            // windows, the app's pages and its look need none.
            let free = ["app.", "help.", "look.", "newtab.", "show.", "login.", "window.new", "window.private", "tab.new", "tab.reopen", "tab.overview", "palette.", "toolbar."]
            let t = free.contains(where: id.hasPrefix) || b.tabs.values.allSatisfy({ $0 === b.spare }) ? try? b.target(a, .read) : try b.target(a, .act)
            if id == "app.quit" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
                return .text("Quitting.")
            }
            // The palette is the user's: opening it would bring the window forward.
            if id == "palette.show" && !NSApp.isActive {
                throw CoreError("the palette opens only while the user is using the window; `\(Brand.cli) ui palette QUERY` shows what it lists")
            }
            try UICommands.run(id, tab: t, value: a[1])
            return .text("Ran \(id)\(a[1].map { " with \($0)" } ?? "").")
        case "ui palette":
            let t = try? b.target(a, .read)
            let rows = try await Palette.shared.list(a.positional.joined(separator: " "), over: t)
            var last = ""
            let text = rows.map { r -> String in
                let section = r["section"] as? String ?? ""
                let head = section != last ? "\(section.isEmpty ? "" : section + "\n")" : ""
                last = section
                let hint = (r["hint"] as? String).map { $0.isEmpty ? "" : "  \($0)" } ?? ""
                let badge = (r["badge"] as? String).map { $0.isEmpty ? "" : "  [\($0)]" } ?? ""
                return head + "  \(r["label"] ?? "")\(hint)\(badge)"
            }.joined(separator: "\n")
            return Reply(rows, rows.isEmpty ? "Nothing." : text)
        case "ui show":
            guard let what = a[0] else { throw CoreError("ui show PAGE|ADDRESS") }
            let show = a.flags.contains("show")
            // The Settings window comes forward only with --show; otherwise the page opens in a background tab.
            if what == "settings" && show { b.pages.showSettings(); return .text("Showing settings.") }
            if Pages.names.contains(what) {
                // Without --show, the page opens in Claude's own tab, out of sight.
                guard show else { return try await run("open", Args(positional: ["browser://\(what)"], options: a.options, flags: [])) }
                UICommands.show(what, near: b.frontTab, select: true)
                return .text("Showing browser://\(what).")
            }
            return try await run("open", Args(positional: [what], options: a.options, flags: a.flags.union(["new"])))
        case "ui window":
            let t = try a[0].flatMap(Int.init).map { id in try b.tabs[id] ?? { throw CoreError("no tab \(id)") }() } ?? b.target(a, .read)
            if a.flags.contains("close") { (t.window.tabbedWindows ?? [t.window]).forEach { $0.close() }; return .text("Closed.") }
            var f = t.window.frame
            if let m = a.options["move"]?.split(separator: ",").compactMap({ Double($0) }), m.count == 2 { f.origin = NSPoint(x: m[0], y: m[1]) }
            if let r = a.options["resize"]?.split(separator: ",").compactMap({ Double($0) }), r.count == 2 { f.size = NSSize(width: r[0], height: r[1]) }
            t.window.setFrame(f, display: true)
            if a.flags.contains("front") { b.show(t) }
            if a.flags.contains("fullscreen") != t.window.styleMask.contains(.fullScreen), a.flags.contains("fullscreen") || a.flags.contains("windowed") {
                t.window.toggleFullScreen(nil)
            }
            return Reply(["frame": NSStringFromRect(t.window.frame), "fullscreen": t.window.styleMask.contains(.fullScreen)], NSStringFromRect(t.window.frame))

        default:
            return try await Drive.run(cmd, a)
        }
    }

    // MARK: Helpers

    /// The lines that differ between two snapshots, matched without their numbers (an element added
    /// higher up renumbers everything after it): `+` lines with their new numbers, `-` lines without.
    static func snapshotDelta(_ old: String, _ new: String) async -> String {
        let d = await delta(old, new)
        if d.lines.isEmpty { return "(no change since the last snapshot; \(d.same) lines)" }
        return "(since the last snapshot: \(d.added) added, \(d.removed) removed, \(d.same) unchanged)\n" + d.lines.joined(separator: "\n")
    }

    /// One line about a tab's page from Apple's on-device model, kept per address for the run.
    private static var summaries: [String: String] = [:]
    static func tabSummary(_ t: Tab) async -> String? {
        guard !t.isStartPage, let url = t.webView.url?.absoluteString, ["http", "https", "file"].contains(t.webView.url?.scheme ?? "") else { return nil }
        if let s = summaries[url] { return s }
        var text = await Reader.text(t)
        if text == nil { text = try? await Drive.call(t, "return document.body ? document.body.innerText : ''") as? String }
        let title = t.webView.title ?? ""
        guard let body = text?.split(whereSeparator: \.isWhitespace).joined(separator: " "), body.count > 40 else { return nil }
        let line = await Task.detached(priority: .userInitiated) {
            LocalModel.ask("You describe a web page for a list of open browser tabs. In one plain sentence of at most 20 words, say what the page is and what it is for. Start with the subject. No preamble or markdown.",
                           "Title: \(title)\nAddress: \(url)\n\nPage text:\n\(body.prefix(4000))", transform: true)
        }.value?.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "**", with: "")
        guard let line, !line.isEmpty else { return nil }
        summaries[url] = line
        return line
    }

    static func here(_ t: Tab) -> Reply {
        let url = t.isStartPage ? "start page" : (t.webView.url?.absoluteString ?? "")
        return stopped(t, Reply(["tab": t.id, "title": t.webView.title ?? "", "url": t.webView.url?.absoluteString ?? "", "loading": t.webView.isLoading],
                                "\(t.webView.title ?? "")\n\(url)"))
    }

    /// `here`, plus a line when Claude keeps notes on this site (hopper#483), for the commands that
    /// arrive somewhere (open, new).
    /// A reply for a page that failed to load says so, and why (hopper#2299). A server WebKit
    /// could not find that the Mac's own lookup finds is tried once more; one the Mac cannot look
    /// up either is named as the Mac's or the network's trouble, so an agent does not go hunting
    /// in cookies and sign-ins.
    static func failed(_ t: Tab, _ r: Reply, retry: Bool = true) async -> Reply {
        guard let e = t.loadError, t.webView.url?.absoluteString == e.url || t.webView.url == nil || t.webView.url?.absoluteString == "about:blank" else { return r }
        var r = r
        var why = e.message
        if let lookup = e.lookup {
            let answer = await lookup.value
            if answer.address != nil, retry, let u = URL(string: e.url) {
                t.load(u)
                await settle(t, navigating: true)
                return await failed(t, here(t), retry: false)
            }
            why += " " + answer.text
        }
        r.text += "\n(could not open \(e.url): \(why))"
        if var j = r.json as? [String: Any] { j["error"] = why; r.json = j }
        return r
    }

    /// Refuses a file for AI agents before a new tab of Claude's is made for it (hopper#2456).
    static func keepOut(_ url: URL, _ a: Args) throws {
        if (a.owner ?? a.actor) == "claude", AgentFiles.matches(url), b.content.ignoresAgentFiles(url.host()?.lowercased() ?? "") {
            throw CoreError(AgentFiles.refusal)
        }
    }

    /// Adds what a command's reply should say about where the tab is: a warning over the page, no
    /// encryption, and, once, another app or a file for AI agents that was not opened.
    static func stopped(_ t: Tab, _ r: Reply) -> Reply {
        var r = r, j = r.json as? [String: Any] ?? [:]
        // It lies over the page and is no part of it: `text` still reads what is under it.
        if let w = t.warning {
            r.text += t.warnsOfHTTP.map { "\n(WebKit asks the user first: \($0.absoluteString) does not open over https, only without encryption.)" }
                ?? "\n(WebKit warns about this page: \"\(w)\". Leave it, and tell the user.)"
            j["warning"] = w
        }
        if t.notSecure { r.text += "\n(Not secure: this page came over http, without encryption.)"; j["notSecure"] = true }
        if let s = t.stoppedApp {
            t.stoppedApp = nil
            r.text += "\n(The page wanted to open \(s.name) with a \(s.scheme): address; a tab nobody sees doesn't.)"
            j["stoppedApp"] = s.name
        }
        if let u = t.stoppedAgentFile {
            t.stoppedAgentFile = nil
            r.text += "\n(\(AgentFiles.refusal))"
            j["stopped"] = u
        }
        if r.json is [String: Any] { r.json = j }
        return r
    }

    static func arrived(_ t: Tab) -> Reply {
        var r = here(t)
        guard let host = t.webView.url?.host(), let notes = try? b.store.siteNotes(site: host), !notes.isEmpty else { return r }
        let site = SiteSearches.site(host)
        r.text += "\n(Claude's notes for this site: `\(Brand.cli) notes \(site)`" + (notes.compactMap { ($0["adapter"] as? String).flatMap { $0.isEmpty ? nil : $0 } }.first.map { "; adapter `\(Brand.cli) \($0)`" } ?? "") + ")"
        if var j = r.json as? [String: Any] { j["notes"] = site; r.json = j }
        return r
    }

    /// After a click in a hidden window: nothing on the page changed and it went nowhere, so the
    /// page may be waiting for an animation frame it never gets while hidden (hopper#902).
    static func watchHint(_ t: Tab, since m: Mark) async -> String? {
        guard !t.ghost, !t.window.isShown, t.dialog == nil else { return nil }
        func still() async -> Bool {
            guard !t.leaving, t.webView.url?.absoluteString == m.url, let p = await pulse(t) else { return false }
            return p.origin == m.origin && p.changes == m.changes
        }
        // `react` gave it a third of a second; one that answers later still counts.
        for _ in 0..<8 { guard await still() else { return nil }; await pause(50) }
        guard await still(), let host = t.webView.url?.host() else { return nil }
        let site = Store.siteHost(host)
        return "(Nothing on the page changed. If \(site) needs to be on screen to answer clicks, try `--ghost` once, then `\(Brand.cli) site \(site) ghost act`.)"
    }

    /// Runs a function body in Claude's isolated world and returns text.
    static func js(_ t: Tab, _ body: String, _ a: Args? = nil) async throws -> String {
        var f: Drive.Frame?
        if let a { f = try await Drive.frame(t, a) }
        return describe(try await Drive.call(t, body, frame: f?.info))
    }

    static func describe(_ value: Any?) -> String {
        switch value {
        case nil: return ""
        case let s as String: return s
        case let v?:
            if JSONSerialization.isValidJSONObject(v) { return JSON.string(v) }
            return "\(v)"
        }
    }

    /// A real mouse click through the window, so the page sees a trusted event.
    /// The window as AppKit draws it (toolbar and all), with the page's snapshot laid in, since the
    /// page itself is drawn by another process. Works for hidden windows; no screen recording.
    static func windowImage(_ t: Tab, page: NSImage) throws -> NSImage {
        guard let frame = t.window.contentView?.superview,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { throw CoreError("could not draw the window") }
        frame.layoutSubtreeIfNeeded()
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let image = NSImage(size: frame.bounds.size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        frame.bounds.fill()
        rep.draw(in: frame.bounds)
        var pageRect = t.webView.convert(t.webView.bounds, to: frame)
        pageRect.size.height -= topInset(t)
        if t.warning == nil { page.draw(in: pageRect) }   // WebKit's warning is the window's, and is already drawn
        // The address bar's suggestions, a window of their own, where they sit over this one.
        if let (view, screen) = t.suggestDrawing, let shot = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: shot)
            let r = NSRect(origin: NSPoint(x: screen.minX - t.window.frame.minX, y: screen.minY - t.window.frame.minY), size: screen.size)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: SuggestPanel.radius, yRadius: SuggestPanel.radius).addClip()
            shot.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
        }
        image.unlockFocus()
        return image
    }

    /// The image with a box and its number drawn over each element ([n, x, y, w, h] in CSS pixels).
    static func label(_ image: NSImage, _ boxes: [[Double]], zoom: CGFloat) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: image.size))
        let colour = NSColor(calibratedRed: 0.9, green: 0.1, blue: 0.35, alpha: 1)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white]
        for b in boxes where b.count == 5 {
            let r = NSRect(x: b[1] * zoom, y: image.size.height - (b[2] + b[4]) * zoom, width: b[3] * zoom, height: b[4] * zoom)
            colour.withAlphaComponent(0.9).setStroke()
            let path = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)); path.lineWidth = 1.5; path.stroke()
            let text = NSAttributedString(string: "\(Int(b[0]))", attributes: attrs)
            let size = text.size()
            // The number sits just above the box's top-left corner, so it covers none of the
            // element's words; inside the corner when the box touches the top of the page.
            let h = size.height + 2, above = r.maxY + h <= image.size.height
            let tag = NSRect(x: max(0, r.minX), y: above ? r.maxY : min(r.maxY, image.size.height) - h, width: size.width + 6, height: h)
            colour.setFill(); NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
            text.draw(at: NSPoint(x: tag.minX + 3, y: tag.minY + 1))
        }
        out.unlockFocus()
        return out
    }

    /// The web view runs under the toolbar; the page starts below it (WebKit's automatic inset).
    static func topInset(_ t: Tab) -> CGFloat {
        max(0, t.webView.convert(t.webView.bounds, to: nil).maxY - (t.webView.window ?? t.window).contentLayoutRect.maxY)
    }

    /// An invisible link, button or frame much larger than the control a click is meant for, lying over it: how a page gets a click
    /// for something else. A clear file field over its own button, or a label's, is the usual way to draw one and is left alone.
    static func unseen(_ t: Tab, _ a: Args) async -> String? {
        guard a.positional.count == 1, let f = try? await Drive.frame(t, a) ?? .some(nil) else { return nil }
        return try? await Drive.call(t, Locate.library + """

            const e = __toque.one(loc, nth), b = e.getBoundingClientRect();
            const top = e.getRootNode().elementFromPoint(b.left + b.width / 2, b.top + b.height / 2);
            if (!top || top === e || e.contains(top) || top.contains(e)) return null;
            const c = top.closest('a[href], button, iframe, [role=button], [role=link], [onclick]');
            if (!c || c.contains(e)) return null;
            let clear = 1;
            for (let x = c; x; x = x.parentElement) clear *= +getComputedStyle(x).opacity;
            const r = c.getBoundingClientRect();
            if (clear > 0.1 || r.width * r.height < 3 * b.width * b.height) return null;
            const says = (c.getAttribute('aria-label') || c.innerText || c.src || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
            return 'a ' + ({ A: 'link', IFRAME: 'frame' }[c.tagName] || 'button') + (says ? ' "' + says + '"' : '');
            """, ["loc": a.positional[0], "nth": a.options["nth"] ?? ""], frame: f?.info) as? String
    }

    /// What lies over the element a click was meant for (a notice, a dialog's shade), if anything (hopper#2416).
    static func cover(_ t: Tab, _ a: Args) async -> String? {
        guard a.positional.count == 1, let f = try? await Drive.frame(t, a) ?? .some(nil) else { return nil }
        let r = try? await Drive.call(t, Locate.library + """

            const e = __toque.one(loc, nth), b = e.getBoundingClientRect();
            const top = e.getRootNode().elementFromPoint(b.left + b.width / 2, b.top + b.height / 2);
            if (!top || top === e || e.contains(top) || top.contains(e) || [...(e.labels || [])].some((l) => l.contains(top))) return null;
            // The largest box around what was hit that does not hold the element too: the notice, not the word in it.
            let c = top;
            while (c.parentElement && !c.parentElement.contains(e)) c = c.parentElement;
            const says = (c.getAttribute('aria-label') || c.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
            return (c.getAttribute('role') || c.tagName.toLowerCase()) + (c.id ? '#' + c.id : '') + (says ? ' "' + says + '"' : '');
            """, ["loc": a.positional[0], "nth": a.options["nth"] ?? ""], frame: f?.info) as? String
        return r.map { "The click did not reach it: it is covered by \($0). Close or answer that first." }
    }

    /// The whole page as one picture, by way of a PDF of it: that has all of the page, in its screen
    /// style, and neither scrolls it nor lays it out again (hopper#2476).
    static func whole(_ t: Tab) async throws -> NSImage {
        let data = try await t.webView.pdf(configuration: WKPDFConfiguration())
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider), doc.numberOfPages > 0 else { throw CoreError("snapshot failed") }
        let pages = (1...doc.numberOfPages).compactMap { doc.page(at: $0) }.map { ($0, $0.getBoxRect(.mediaBox)) }
        let width = pages.map(\.1.width).max() ?? 0, height = pages.reduce(0) { $0 + $1.1.height }
        // At the screen's sharpness, less for a page so long that the picture would run to gigabytes.
        let scale = min(t.window.backingScaleFactor, max(0.25, 60_000 / max(height, 1)))
        guard width > 0, let c = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CoreError("the page is too large for one picture; `\(Brand.cli) pdf` saves it")
        }
        c.setFillColor(t.webView.underPageBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? .white)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: scale, y: scale)
        var top = height
        for (page, box) in pages {
            top -= box.height
            c.saveGState()
            c.translateBy(x: -box.minX, y: top - box.minY)
            c.drawPDFPage(page)
            c.restoreGState()
        }
        guard let image = c.makeImage() else { throw CoreError("snapshot failed") }
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }

    static func nativeClick(_ t: Tab, _ p: CGPoint, _ phases: [NSEvent.EventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp]) {
        Drive.mouse(t, phases.map { ($0, p) })
    }

    /// The recent pages the History menu lists, by address, as the user would see them on opening it.
    static func historyMenuPages() -> [String] {
        guard let m = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "History" }) else { return [] }
        HistoryMenu.shared.menuNeedsUpdate(m)
        return m.items.compactMap { $0.representedObject as? String }
    }

    /// The windows the Window menu lists, by title, as the user would see them on opening it.
    static func windowsMenuTitles() -> [String] {
        guard let m = NSApp.windowsMenu else { return [] }
        m.delegate?.menuNeedsUpdate?(m)
        return m.items.filter { $0.target is NSWindow }.map(\.title)
    }

    static func uiState() -> [String: Any] {
        let key = b.tab(for: NSApp.keyWindow)
        return [
            "active": NSApp.isActive, "hidden": NSApp.isHidden, "background": b.background, "target": b.targetID ?? NSNull(), "key": key?.id ?? NSNull(),
            "palette": Palette.shared.isOpen, "downloadsList": b.downloads.list.count, "windowsMenu": windowsMenuTitles(), "historyMenu": historyMenuPages(),
            "windows": b.windows.enumerated().map { i, group -> [String: Any] in
                let w = group.first!.window
                return ["window": i + 1, "frame": NSStringFromRect(w.frame), "visible": w.isShown, "fullscreen": w.styleMask.contains(.fullScreen),
                        "onScreen": w.isVisible, "ghost": group.contains { $0.ghost },
                        "occluded": !w.occlusionState.contains(.visible),
                        "tabs": group.map { t -> [String: Any] in
                            var d: [String: Any] = ["id": t.id, "title": t.webView.title ?? "", "url": t.webView.url?.absoluteString ?? "",
                                                    "selected": t.window === w.tabGroup?.selectedWindow || group.count == 1,
                                                    "loading": t.webView.isLoading, "zoom": Int(t.webView.pageZoom * 100),
                                                    "find": t.findBar.isHidden ? NSNull() : t.findBar.field.stringValue as Any,
                                                    "signInOpen": t.signInSheet != nil, "silent": !t.heard,
                                                    "pinned": t.pinned, "private": t.isPrivate, "muted": t.userMuted, "playing": t.playingAudio]
                            if let d0 = t.dialog { d["dialog"] = ["kind": d0.kind.rawValue, "message": d0.message] }
                            if let editor = t.address.currentEditor(), t.address.window?.firstResponder === editor { d["addressEditing"] = t.address.stringValue }
                            if t.openBox != nil { d["openBox"] = true }
                            if let s = t.safariTabs {
                                d["safariTabs"] = ["shown": !s.isHidden && s.window != nil, "frame": NSStringFromRect(s.convert(s.bounds, to: nil)),
                                                   "over": s.native.map { NSStringFromRect($0.convert($0.bounds, to: nil)) } ?? NSNull(),
                                                   "room": s.spacer.isHidden ? NSNull() : NSStringFromRect(s.spacer.view.convert(s.spacer.view.bounds, to: nil)),
                                                   "tabs": s.model.items.map(\.title),
                                                   // AppKit's bar as found in this window now, and whether the strip covers that one.
                                                   "found": SafariTabBar.nativeBar(in: t.window).map { b in ["id": String(UInt(bitPattern: ObjectIdentifier(b).hashValue), radix: 16), "covered": b === s.native] } ?? NSNull(),
                                                   "barVisible": t.window.tabGroup?.isTabBarVisible ?? false]
                            }
                            if t.loginMenu != nil { d["loginMenu"] = true }
                            if let p = t.pendingLogin { d["saveOffer"] = ["host": p.host, "user": p.user, "update": p.update, "shown": t.saveSheet != nil] }
                            return d
                        }]
            },
        ]
    }
}

extension Tab {
    /// True while a field on the page, or in a frame on it, shows a key or secret (`Live.secretFieldJS`,
    /// hopper#2222): `toque eval` refuses then, as for a filled password.
    func secretIsShown() async -> Bool {
        let js = Live.secretFieldJS + "\nreturn [...document.querySelectorAll('input, textarea')].some((e) => e.value && isSecretField(e))"
        if (try? await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .defaultClient)) as? Bool == true { return true }
        for f in ((try? await Drive.frames(self)) ?? []) where f.parent != nil {
            if (try? await webView.callAsyncJavaScript(js, arguments: [:], in: f.info, contentWorld: .defaultClient)) as? Bool == true { return true }
        }
        return false
    }
}
