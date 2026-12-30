import AppKit
import BrowserCore
import CloudSync
import JavaScriptCore
import WebKit

// What Claude needs beyond the first commands to do all that Playwright does (docs/PLAYWRIGHT.md):
// locators, frames, more native input (hover, drag, wheel, keys with modifiers), the console and
// page errors, the network log, cookies and storage, emulation, profiles, and extensions. Live.swift
// sends the commands it does not know here. Per-tab state lives in `Drive.state`, keyed by tab id.
//
// Private WebKit used here, each behind a `responds(to:)` check that fails with a message:
// `_frames:` (the frame tree, for `--frame`), `_setResourceLoadDelegate:` (the network log, only
// with the `developer.network` setting; and counting requests under way), `_setOverrideDeviceScaleFactor:` (`emulate --scale`).

@MainActor
final class TabState {
    var console: [[String: Any]] = []
    var consoleOn = false
    var net: NetLog?
    /// Requests under way, counted without a log (`NetLog.count`).
    var counter: NetLog?
    /// Where Claude's pointer last was in this tab (viewport, CSS pixels; Human.swift).
    var pointer: CGPoint?
    /// The last snapshot's text and the page it was of, for `snapshot --delta` (hopper#484).
    var lastSnapshot: (url: String, frame: String, text: String)?
}

@MainActor
enum Drive {
    static var state: [Int: TabState] = [:]
    static func st(_ t: Tab) -> TabState {
        if let s = state[t.id] { return s }
        let s = TabState()
        state[t.id] = s
        return s
    }
    private static var b: Browser { .shared }
    static let extWorld = WKContentWorld.world(name: "ext")

    // MARK: Hooks from Tab

    /// A new tab: Claude's message handlers, scripts and (with the setting) the network log.
    static func attach(_ t: Tab) {
        let ucc = t.webView.configuration.userContentController
        ucc.add(LogHandler.shared, contentWorld: .defaultClient, name: "toqueLog")
        install(t)
        if Settings.bool("developer.network") { NetLog.attach(t) }
    }

    /// Scripts that must be in every page: re-added after Content.prepare clears them per navigation.
    /// `host` is the page about to load (default: the tab's); an extension with `@when` goes in only
    /// where that site's switches allow it (hopper#2108).
    static func install(_ t: Tab, host: String? = nil) {
        let pageHost = host ?? (t.webView.url?.host()?.lowercased() ?? "")
        let ucc = t.webView.configuration.userContentController
        ucc.addUserScript(WKUserScript(source: errorWatchJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        if state[t.id]?.consoleOn == true {
            ucc.addUserScript(WKUserScript(source: consoleJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        for e in extensions where !e.command && !e.off && e.runs({ b.content.siteValue(pageHost, $0) }) {
            ucc.addUserScript(WKUserScript(source: extensionSource(e), injectionTime: e.runAt == "start" ? .atDocumentStart : .atDocumentEnd,
                                           forMainFrameOnly: e.frames != "all", in: e.world == "page" ? .page : extWorld))
        }
    }

    static func forget(_ t: Tab) { state.removeValue(forKey: t.id) }

    // MARK: Extensions

    static var extensions: [Extension] = Extensions.all()

    static func extensionsChanged() { extensions = Extensions.all() }

    static func extensionSource(_ e: Extension) -> String {
        """
        (() => { const h = location.hostname.toLowerCase(); const m = \(JSON.string(e.match, pretty: false));
        if (!m.some((p) => p === '*' || h === p.replace(/^\\*\\./, '') || h.endsWith('.' + p.replace(/^\\*\\./, '')))) return;
        try {
        \(e.body)
        } catch (err) { console.error('toque extension \(e.name):', err); } })();
        """
    }

    // MARK: Running scripts

    /// Runs a function body in a frame (nil: the main frame) and world, turning a script's
    /// exception into its message. A page waiting on its alert, confirm or prompt runs no script
    /// until it is answered, so the call fails at once when one is waiting or appears meanwhile.
    static func call(_ t: Tab, _ body: String, _ args: [String: Any] = [:], frame: WKFrameInfo? = nil,
                     world: WKContentWorld = .defaultClient) async throws -> Any? {
        if ControlServer.fromAgent, AgentStop.on { throw AgentStop.error }
        if let d = t.dialog { throw dialogWaiting(d) }
        // A frame may run in a process of its own (Site Isolation). One that is stuck there says nothing about the
        // page around it, so it is given up on sooner, and only calls to that process fail.
        let process = processID(t, frame), apart = process != processID(t, nil)
        if let asked = t.unanswered[process] {
            if apart, asked.timeIntervalSinceNow > -10 { throw silentFrame }
            guard await answers(t, frame, world, within: apart ? 1 : 3) else { t.unanswered[process] = Date(); throw apart ? silentFrame : silent }
            t.unanswered[process] = nil
        }
        return try await withCheckedThrowingContinuation { c in
            var done = false
            let finish: (Result<Any?, Error>) -> Void = { r in if !done { done = true; c.resume(with: r) } }
            let id = UUID()
            // A script may take its time, but a page that runs no script at all is stuck, and the
            // command would wait for it until `toque` gave up (hopper#2169, hopper#1239).
            Task { @MainActor in
                while true {
                    for _ in 0..<(apart ? 6 : 20) { try? await Task.sleep(for: .milliseconds(500)); if done { return } }
                    if t.dialog == nil, !(await answers(t, frame, world, within: apart ? 4 : 20)), !done, t.dialog == nil {
                        t.unanswered[process] = Date()
                        t.dialogWatchers[id] = nil
                        finish(.failure(apart ? silentFrame : silent))
                        return
                    }
                }
            }
            t.dialogWatchers[id] = { finish(.failure(dialogWaiting($0))) }
            Task { @MainActor in
                defer { t.dialogWatchers[id] = nil }
                do {
                    finish(.success(try await t.webView.callAsyncJavaScript(body, arguments: args, in: frame, contentWorld: world)))
                } catch let e as NSError where e.domain == WKError.errorDomain {
                    let msg = e.userInfo["WKJavaScriptExceptionMessage"] as? String ?? e.localizedDescription
                    finish(.failure(CoreError(msg.hasPrefix("Error: ") ? String(msg.dropFirst(7)) : msg)))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    static let silent = CoreError("the page is not answering (busy or stuck). `\(Brand.cli) reload` or `\(Brand.cli) close` it; other tabs still work")

    static let silentFrame = CoreError("a frame in the page is not answering (busy or stuck), so its frames can't be read; the page itself still works")

    /// The process a frame (nil: the main frame) runs in; 0 where WebKit doesn't say.
    static func processID(_ t: Tab, _ frame: WKFrameInfo?) -> Int32 {
        let o: NSObject = frame ?? t.webView, key = frame == nil ? "_webProcessIdentifier" : "_processIdentifier"
        return o.responds(to: NSSelectorFromString(key)) ? (o.value(forKey: key) as? NSNumber)?.int32Value ?? 0 : 0
    }

    /// Whether the page (or frame) runs a script at all within `seconds`. An error is an answer too.
    static func answers(_ t: Tab, _ frame: WKFrameInfo?, _ world: WKContentWorld, within seconds: Double) async -> Bool {
        await withCheckedContinuation { c in
            var done = false
            let finish: (Bool) -> Void = { r in if !done { done = true; c.resume(returning: r) } }
            Task { @MainActor in
                _ = try? await t.webView.callAsyncJavaScript("return 1", arguments: [:], in: frame, contentWorld: world)
                finish(true)
            }
            Task { @MainActor in try? await Task.sleep(for: .seconds(seconds)); finish(false) }
        }
    }

    static func dialogWaiting(_ d: PendingDialog) -> CoreError {
        CoreError("the page is waiting on its \(d.kind.rawValue) \"\(d.message)\": answer it with `\(Brand.cli) dialog accept|dismiss`")
    }

    /// `eval`'s script as a function body: an expression is returned; anything that is not one
    /// (statements, `const`, its own `return`) runs as it is. Decided by JavaScriptCore's parser
    /// here rather than in the page, where a CSP can forbid `new Function`. Nothing runs: it only
    /// compiles an async function around the script.
    static func evalBody(_ script: String) -> String {
        let expression = "return (\(script)\n)"
        let ctx = JSContext()!
        ctx.setObject(expression, forKeyedSubscript: "src" as NSString)
        let ok = ctx.evaluateScript("(() => { try { new (Object.getPrototypeOf(async function(){}).constructor)(src); return true } catch (e) { return false } })()")
        return ok?.toBool() == true ? expression : script
    }

    // MARK: Frames

    struct Frame {
        let number: Int
        let info: WKFrameInfo
        let parent: Int?
        let index: Int
        let depth: Int
        var url: String { info.request.url?.absoluteString ?? "" }
    }

    /// Every frame in the tab, numbered in tree order (0 is the main frame), from WebKit's frame
    /// tree. The numbers stay the same across reloads of the same page; a frame added or removed
    /// later moves the ones after it. WebKit asks every process in the page, so while a frame is stuck in one of its
    /// own there is no list (`framesStuck`); commands go on with the main frame after a short wait.
    static func frames(_ t: Tab) async throws -> [Frame] {
        let sel = NSSelectorFromString("_frames:")
        guard t.webView.responds(to: sel) else { throw CoreError("this WebKit has no frame tree (_frames:); frames are not available") }
        typealias Fn = @convention(c) (AnyObject, Selector, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        let fn = unsafeBitCast(t.webView.method(for: sel), to: Fn.self)
        let root: AnyObject? = await withCheckedContinuation { c in
            var done = false
            let finish: (AnyObject?) -> Void = { n in if !done { done = true; c.resume(returning: n) } }
            fn(t.webView, sel) { node in finish(node) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(framesStuck(t) ? 0.5 : 5))
                // The main frame's own process may be the busy one: give it the time it always had.
                if !done, !framesStuck(t), !(await answers(t, nil, .defaultClient, within: 5)) { return finish(nil) }
                if !done { t.framesStuckAt = Date() }
                finish(nil)
            }
        }
        guard let root else { return [] }
        t.framesStuckAt = nil
        var out: [Frame] = []
        func walk(_ node: AnyObject, parent: Int?, index: Int, depth: Int) {
            guard let info = node.value(forKey: "info") as? WKFrameInfo else { return }
            let n = out.count
            out.append(Frame(number: n, info: info, parent: parent, index: index, depth: depth))
            for (i, child) in ((node.value(forKey: "childFrames") as? [AnyObject]) ?? []).enumerated() { walk(child, parent: n, index: i, depth: depth + 1) }
        }
        walk(root, parent: nil, index: 0, depth: 0)
        return out
    }

    /// Whether the page's frames could not be listed in the last ten seconds, because one of them is stuck.
    static func framesStuck(_ t: Tab) -> Bool { t.framesStuckAt.map { $0.timeIntervalSinceNow > -10 } ?? false }

    /// `--frame N` (or a piece of its address): that frame, else nil for the main frame.
    static func frame(_ t: Tab, _ a: Args) async throws -> Frame? {
        guard let raw = a.options["frame"] else { return nil }
        let all = try await frames(t)
        if all.isEmpty, raw != "0", framesStuck(t) { throw silentFrame }
        if let n = Int(raw) {
            guard let f = all.first(where: { $0.number == n }) else { throw CoreError("no frame \(n); `\(Brand.cli) frames` lists them") }
            return n == 0 ? nil : f
        }
        let hits = all.filter { $0.url.localizedCaseInsensitiveContains(raw) && $0.parent != nil }
        guard hits.count == 1 else {
            throw CoreError(hits.isEmpty ? "no frame's address contains \(raw)" : "\(hits.count) frames match \(raw): \(hits.map { String($0.number) }.joined(separator: ", "))")
        }
        return hits[0]
    }

    /// Where a frame's viewport starts in the main frame's viewport (CSS pixels), scrolling each
    /// frame element into view on the way.
    static func offset(_ t: Tab, _ f: Frame, in all: [Frame]) async throws -> CGPoint {
        guard let pn = f.parent, let parent = all.first(where: { $0.number == pn }) else { return .zero }
        let above = try await offset(t, parent, in: all)
        let size = try await call(t, "return [innerWidth, innerHeight]", frame: f.info) as? [NSNumber] ?? []
        let r = try await call(t, """
            const w = window.frames[index];
            const els = [...document.querySelectorAll('iframe, frame, object, embed')];
            let el = els.find((e) => { try { return e.contentWindow === w; } catch (x) { return false; } });
            if (!el) el = els.find((e) => Math.abs(e.clientWidth - width) <= 1 && Math.abs(e.clientHeight - height) <= 1);
            if (!el) throw new Error('could not find the element holding this frame');
            el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
            const b = el.getBoundingClientRect(), cs = getComputedStyle(el);
            return [b.left + el.clientLeft + parseFloat(cs.paddingLeft), b.top + el.clientTop + parseFloat(cs.paddingTop)];
            """, ["index": f.index, "width": size.first?.doubleValue ?? -9, "height": size.last?.doubleValue ?? -9],
            frame: parent.number == 0 ? nil : parent.info) as? [NSNumber] ?? []
        guard r.count == 2 else { throw CoreError("could not place frame \(f.number)") }
        return CGPoint(x: above.x + r[0].doubleValue, y: above.y + r[1].doubleValue)
    }

    /// An element (snapshot number or locator, in `--frame`) or "X Y": a point in the main viewport.
    static func point(_ t: Tab, _ args: [String], _ a: Args) async throws -> CGPoint {
        if args.count >= 2, let x = num(args[0]), let y = num(args[1]) { return CGPoint(x: x, y: y) }
        guard let loc = args.first else { throw CoreError("an element: a snapshot number, a locator (css=…, text=…, role=…) or X Y") }
        let f = try await frame(t, a)
        let all = f == nil ? [] : try await frames(t)
        if let f { _ = try await offset(t, f, in: all) }   // brings the frame into view first
        let p = try await call(t, Locate.pointJS, ["loc": loc, "nth": a.options["nth"] ?? ""], frame: f?.info) as? [NSNumber] ?? []
        guard p.count == 2 else { throw CoreError("could not locate \(loc)") }
        var o = CGPoint.zero
        if let f { o = try await offset(t, f, in: all) }
        return CGPoint(x: o.x + p[0].doubleValue, y: o.y + p[1].doubleValue)
    }

    // MARK: Native input

    static func windowPoint(_ t: Tab, _ p: CGPoint) -> NSPoint {
        let v = t.webView
        let y = Live.topInset(t) + p.y * v.pageZoom
        return v.convert(NSPoint(x: p.x * v.pageZoom, y: v.isFlipped ? y : v.bounds.height - y), to: nil)
    }

    static func mods(_ raw: String?) throws -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        for part in (raw ?? "").lowercased().split(whereSeparator: { $0 == "," || $0 == "+" }) {
            switch part {
            case "cmd", "command", "meta": m.insert(.command)
            case "shift": m.insert(.shift)
            case "alt", "option", "opt": m.insert(.option)
            case "ctrl", "control": m.insert(.control)
            default: throw CoreError("modifiers are cmd, shift, alt, ctrl")
            }
        }
        return m
    }

    /// Mouse events straight to the web view (trusted to the page, and fine in hidden windows).
    static func mouse(_ t: Tab, _ seq: [(NSEvent.EventType, CGPoint)], clicks: Int = 1, mods: NSEvent.ModifierFlags = [], pressure: Float? = nil) {
        let v = t.webView
        let w = v.window ?? t.window   // the video wall holds the page while it is there
        if w.firstResponder !== v { w.makeFirstResponder(v) }
        Live.synthetic = true
        defer { Live.synthetic = false }
        // Straight to the web view rather than through the window: a hidden or unselected window
        // would otherwise swallow the first click to become key.
        for (type, p) in seq {
            let moving = type == .mouseMoved || type == .leftMouseDragged
            guard let e = NSEvent.mouseEvent(with: type, location: windowPoint(t, p), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: moving ? 0 : clicks, pressure: pressure ?? (type == .leftMouseUp || type == .mouseMoved ? 0 : 1)) else { continue }
            switch type {
            case .mouseMoved: v.mouseMoved(with: e)
            case .leftMouseDown: v.mouseDown(with: e)
            case .leftMouseDragged: v.mouseDragged(with: e)
            case .leftMouseUp: v.mouseUp(with: e)
            default: break
            }
        }
        if let last = seq.last { st(t).pointer = last.1 }
    }

    /// A scroll-wheel event in pixels (positive dy scrolls down) at a point.
    static func wheel(_ t: Tab, at p: CGPoint, dx: Double, dy: Double) throws {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0)
        else { throw CoreError("could not make a wheel event") }
        let screen = t.window.convertPoint(toScreen: windowPoint(t, p))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        cg.location = CGPoint(x: screen.x, y: top - screen.y)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(t.window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(t.window.windowNumber))
        guard let e = NSEvent(cgEvent: cg) else { throw CoreError("could not make a wheel event") }
        Live.synthetic = true
        defer { Live.synthetic = false }
        t.webView.scrollWheel(with: e)
    }

    static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
    ]
    static let namedKeys: [String: (UInt16, Int)] = [
        "enter": (36, 13), "return": (36, 13), "tab": (48, 9), "escape": (53, 27), "esc": (53, 27), "backspace": (51, 127), "space": (49, 32),
        "left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey), "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
        "home": (115, NSHomeFunctionKey), "end": (119, NSEndFunctionKey), "pageup": (116, NSPageUpFunctionKey), "pagedown": (121, NSPageDownFunctionKey),
        "delete": (117, NSDeleteFunctionKey), "f1": (122, NSF1FunctionKey), "f2": (120, NSF2FunctionKey), "f3": (99, NSF3FunctionKey),
        "f4": (118, NSF4FunctionKey), "f5": (96, NSF5FunctionKey), "f6": (97, NSF6FunctionKey), "f7": (98, NSF7FunctionKey),
        "f8": (100, NSF8FunctionKey), "f9": (101, NSF9FunctionKey), "f10": (109, NSF10FunctionKey), "f11": (103, NSF11FunctionKey), "f12": (111, NSF12FunctionKey),
    ]

    /// A key as the keyboard sends it: `enter`, `shift+tab`, `cmd+a`, `a`, `F5`. Command keys go to
    /// the page; the editing ones (⌘A, ⌘C, ⌘X, ⌘V, ⌘Z) also act on the page, never on the menus.
    static func key(_ t: Tab, _ spec: String, _ types: [NSEvent.EventType] = [.keyDown, .keyUp]) throws {
        var parts = spec.split(separator: "+").map(String.init)
        if spec.hasSuffix("++") { parts = parts.filter { !$0.isEmpty } + ["+"] }
        guard let last = parts.popLast() else { throw CoreError("key NAME") }
        let m = try mods(parts.joined(separator: ","))
        let name = last.lowercased()
        let code: UInt16, chars: String, plain: String
        if let (c, u) = namedKeys[name] {
            code = c; chars = String(UnicodeScalar(u)!); plain = chars
        } else if last.count == 1 {
            code = keyCodes[name] ?? 0
            plain = name
            chars = m.contains(.shift) ? last.uppercased() : last
        } else {
            throw CoreError("unknown key \(last): a single character, or one of \(namedKeys.keys.sorted().joined(separator: ", "))")
        }
        if t.window.firstResponder !== t.webView { t.window.makeFirstResponder(t.webView) }
        Live.synthetic = true
        defer { Live.synthetic = false }
        for type in types {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: t.window.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code) else { continue }
            if type == .keyDown, m.contains(.command) {
                // The page sees the key; the editing ones are then done on the page directly (in
                // the user's windows the Edit menu does this; Claude's must not reach the menus).
                _ = t.webView.performKeyEquivalent(with: e)
                if !m.contains(.shift) {
                    switch name {
                    case "a": t.webView.selectAll(nil)
                    case "c": NSApp.sendAction(#selector(NSText.copy(_:)), to: t.webView, from: nil)
                    case "x": NSApp.sendAction(#selector(NSText.cut(_:)), to: t.webView, from: nil)
                    case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: t.webView, from: nil)
                    case "z": t.webView.undoManager?.undo()
                    default: break
                    }
                }
                continue
            }
            type == .keyDown ? t.webView.keyDown(with: e) : t.webView.keyUp(with: e)
        }
    }

    /// Shifted characters on a US keyboard and the key that types them.
    static let shifted: [Character: Character] = ["!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
                                                  "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";",
                                                  "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`"]

    /// The key that types `ch` on a US keyboard, and whether it needs Shift (nil: no key types it).
    static func keyFor(_ ch: Character) -> (code: UInt16, shift: Bool)? {
        if ch == " " { return (49, false) }
        if let b = shifted[ch], let c = keyCodes[String(b)] { return (c, true) }
        guard let c = keyCodes[String(ch).lowercased()] else { return nil }
        return (c, ch.isUppercase)
    }

    /// One key event typing `ch`, on the key that makes it (so the page's `code` is right).
    static func sendKey(_ t: Tab, _ ch: Character, _ type: NSEvent.EventType, shift: Bool) {
        let s = String(ch)
        guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: t.window.windowNumber, context: nil, characters: s,
                                       charactersIgnoringModifiers: s, isARepeat: false, keyCode: keyFor(ch)?.code ?? 0) else { return }
        Live.synthetic = true
        defer { Live.synthetic = false }
        type == .keyDown ? t.webView.keyDown(with: e) : t.webView.keyUp(with: e)
    }

    /// Types text a key event at a time (`type --keys`).
    static func typeKeys(_ t: Tab, _ text: String, delay: Double) async throws {
        if t.window.firstResponder !== t.webView { t.window.makeFirstResponder(t.webView) }
        for ch in text {
            if ch == "\n" { try key(t, "enter") } else if ch == "\t" { try key(t, "tab") } else {
                let shift = keyFor(ch)?.shift ?? ch.isUppercase
                sendKey(t, ch, .keyDown, shift: shift)
                sendKey(t, ch, .keyUp, shift: shift)
            }
            if delay > 0 { try? await Task.sleep(for: .milliseconds(Int(delay))) }
        }
    }

    // MARK: Commands

    static func run(_ cmd: String, _ a: Args) async throws -> Reply {
        switch cmd {
        case "hover":
            let t = try await b.actTarget(a)
            if Human.on(a) {
                t.claudeDriving()
                let (p, w) = try await Human.target(t, a.positional, a)
                await Human.travel(t, to: p, width: w)
                try? await Task.sleep(for: .milliseconds(200))
                return Reply(["x": p.x, "y": p.y, "human": true], "Hovering at \(Int(p.x)),\(Int(p.y)).")
            }
            let p = try await point(t, a.positional, a)
            // WebKit drops plain mouse moves in a window that is not key (all of Claude's). A drag
            // event with no button held reaches the page as an ordinary trusted mousemove
            // (buttons 0), and hover, mouseenter and :hover follow.
            mouse(t, [(.leftMouseDragged, p)], pressure: 0)
            try? await Task.sleep(for: .milliseconds(200))
            return Reply(["x": p.x, "y": p.y], "Hovering at \(Int(p.x)),\(Int(p.y)).")

        case "drag":
            let t = try await b.actTarget(a)
            guard a.positional.count >= 2 else { throw CoreError("drag FROM TO (each an element, a locator or X,Y)") }
            func spot(_ s: String) async throws -> CGPoint {
                let xy = s.split(separator: ",").compactMap { num(String($0)) }
                if xy.count == 2 { return CGPoint(x: xy[0], y: xy[1]) }
                return try await point(t, [s], a)
            }
            if a.flags.contains("html5") {
                // HTML drag and drop needs a real drag session, which WebKit starts only from the
                // real mouse; this plays the drag events from script instead (untrusted).
                let f = try await frame(t, a)
                let r = try await call(t, Locate.library + """

                    const s = __toque.one(from, ''), d = __toque.one(to, '');
                    const dt = new DataTransfer();
                    const at = (e) => { const b = e.getBoundingClientRect(); return { clientX: b.left + b.width / 2, clientY: b.top + b.height / 2 }; };
                    const fire = (e, type) => e.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer: dt, ...at(e) }));
                    fire(s, 'dragstart'); fire(d, 'dragenter'); fire(d, 'dragover'); const dropped = !fire(d, 'drop'); fire(s, 'dragend');
                    return dropped ? 'dropped' : 'the target did not take the drop';
                    """, ["from": a.positional[0], "to": a.positional[1]], frame: f?.info)
                return .text(Live.describe(r))
            }
            if Human.on(a) {
                t.claudeDriving()
                func aim(_ s: String) async throws -> (CGPoint, Double) {
                    let xy = s.split(separator: ",").compactMap { num(String($0)) }
                    return xy.count == 2 ? (CGPoint(x: xy[0], y: xy[1]), 16) : try await Human.aim(t, s, a)
                }
                let from = try await aim(a.positional[0])
                let to = try await aim(a.positional[1])
                await Human.drag(t, from: from, to: to)
                try? await Task.sleep(for: .milliseconds(250))
                return Reply(["from": [from.0.x, from.0.y], "to": [to.0.x, to.0.y], "human": true],
                             "Dragged \(Int(from.0.x)),\(Int(from.0.y)) → \(Int(to.0.x)),\(Int(to.0.y)).")
            }
            let m = await Live.mark(t, a)
            let from = try await spot(a.positional[0])
            let to = try await spot(a.positional[1])
            t.claudeDriving()
            let steps = min(1000, max(2, a.int("steps", 12)))
            mouse(t, [(.mouseMoved, from), (.leftMouseDown, from)])
            for i in 1...steps {
                let f = Double(i) / Double(steps)
                mouse(t, [(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f))])
                try? await Task.sleep(for: .milliseconds(16))
            }
            mouse(t, [(.leftMouseUp, to)])
            await Live.react(t, since: m, idle: 0.25)
            return await Live.report(t, a, since: m, Reply(["from": [from.x, from.y], "to": [to.x, to.y]], "Dragged \(Int(from.x)),\(Int(from.y)) → \(Int(to.x)),\(Int(to.y))."))

        case "scroll", "wheel":
            let t = try await b.actTarget(a)
            var dx = 0.0, dy = 0.0
            var at = CGPoint(x: t.webView.bounds.width / 2 / t.webView.pageZoom, y: (t.webView.bounds.height - Live.topInset(t)) / 2 / t.webView.pageZoom)
            if cmd == "wheel" {
                guard a.positional.count >= 2, let x = num(a.positional[0]), let y = num(a.positional[1]) else { throw CoreError("wheel DX DY [--at LOCATOR]") }
                dx = x; dy = y
            } else {
                let dir = a[0] ?? "down"
                if let raw = a[1], num(raw) == nil { throw CoreError("scroll takes a distance in pixels, not \(raw)") }
                let amount = a[1].flatMap(num) ?? 0
                let page = (t.webView.bounds.height - Live.topInset(t)) / t.webView.pageZoom * 0.85
                switch dir {
                case "down": dy = amount == 0 ? page : amount
                case "up": dy = -(amount == 0 ? page : amount)
                case "right": dx = amount == 0 ? 400 : amount
                case "left": dx = -(amount == 0 ? 400 : amount)
                case "top", "bottom":
                    let f = try await frame(t, a)
                    _ = try await call(t, "window.scrollTo(0, \(dir == "top" ? "0" : "document.documentElement.scrollHeight")); return 1", frame: f?.info)
                    return try await scrollReport(t, a)
                default:
                    // An element: scroll it into view (with `--human` by wheel, only if it is not).
                    if Human.on(a) { _ = try await Human.aim(t, dir, a) } else { _ = try await point(t, [dir], a) }
                    return try await scrollReport(t, a)
                }
            }
            let human = Human.on(a)
            if let loc = a.options["at"] {
                if human { let (p, w) = try await Human.target(t, [loc], a); await Human.travel(t, to: p, width: w) } else { at = try await point(t, [loc], a) }
            }
            let before = try await scrollPosition(t, a)
            /// Where the page is once it has moved and stopped, or after 300 ms if it has not moved.
            func rest() async throws -> CGPoint {
                let begun = Date()
                var last = before, still = 0
                while Date().timeIntervalSince(begun) < 0.3 || (last != before && still < 3 && Date().timeIntervalSince(begun) < 1) {
                    await Live.pause(16)
                    let now = try await scrollPosition(t, a)
                    still = now == last ? still + 1 : 0
                    last = now
                    if last != before, still >= 3 { break }
                }
                return last
            }
            if human { await Human.scroll(t, dx: dx, dy: dy) } else { try wheel(t, at: at, dx: dx, dy: dy) }
            var after = try await rest()
            // WebKit now and then drops the first wheel on a page: once more before giving up on it.
            if after == before, !human {
                try wheel(t, at: at, dx: dx, dy: dy)
                after = try await rest()
            }
            // A page that ignores the wheel (or a WebKit that drops it in a hidden window) is scrolled from script.
            if after == before, !a.flags.contains("native") {
                let f = try await frame(t, a)
                _ = try await call(t, "window.scrollBy(\(dx), \(dy)); return 1", frame: f?.info)
                after = try await scrollPosition(t, a)
                return Reply(["x": after.x, "y": after.y, "native": false], "Scrolled to \(Int(after.x)),\(Int(after.y)) (by script; the wheel did not move it).")
            }
            return Reply(["x": after.x, "y": after.y, "native": true], "Scrolled to \(Int(after.x)),\(Int(after.y)).")

        case "map", "code": return try await Inspect.run(cmd, a)

        case "locate":
            let t = try b.target(a, .read)
            guard let loc = a[0] else { throw CoreError("locate LOCATOR") }
            let f = try await frame(t, a)
            // --fields text,href,ANY-ATTRIBUTE: those values of every match, a line each, tabs between.
            if let fields = a.options["fields"] {
                let names = fields.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let rows = try await call(t, Live.secretFieldJS + Locate.library + """

                    const one = (e, k) => {
                      if (k === 'text') return e.innerText ?? e.textContent;
                      if (k === 'value') return e.type === 'password' || (globalThis.__toquePins || []).includes(e) || isSecretField(e) ? (e.value ? '•••' : '') : e.value;
                      if (k === 'href' || k === 'src') return (e.matches('[' + k + ']') ? e : e.querySelector('[' + k + ']'))?.[k];
                      if (k === 'checked') return e.checked ?? e.getAttribute('aria-checked');
                      return e.getAttribute(k);
                    };
                    return __toque.find(loc).slice(0, limit).map((e) => names.map((k) => String(one(e, k) ?? '').replace(/\\s+/g, ' ').trim()));
                    """, ["loc": loc, "names": names, "limit": a.int("limit", 200)], frame: f?.info) as? [[String]] ?? []
                return Reply(rows.map { Dictionary(zip(names, $0)) { x, _ in x } }, rows.isEmpty ? "Nothing matches \(loc)." : rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
            }
            let r = try await call(t, Locate.library + "\nreturn __toque.find(loc).map(__toque.describe);", ["loc": loc], frame: f?.info) as? [[String: Any]] ?? []
            let text = r.enumerated().map { i, d in
                let box = d["box"] as? [String: Any] ?? [:]
                return "\(i + 1). \(d["role"] ?? "") \"\(d["name"] ?? "")\"\((d["id"] as? String).map { " #\($0)" } ?? "")\((d["visible"] as? Bool) == true ? "" : " (hidden)") at \(box["x"] ?? 0),\(box["y"] ?? 0) \(box["width"] ?? 0)×\(box["height"] ?? 0)"
            }
            return Reply(["count": r.count, "matches": r], r.isEmpty ? "Nothing matches \(loc)." : "\(r.count) match\(r.count == 1 ? "" : "es"):\n" + text.joined(separator: "\n"))

        case "frames":
            let t = try b.target(a, .read)
            let all = try await frames(t)
            if all.isEmpty { throw framesStuck(t) ? silentFrame : silent }
            return Reply(all.map { ["frame": $0.number, "parent": $0.parent as Any? ?? NSNull(), "url": $0.url, "origin": $0.info.securityOrigin.host, "main": $0.parent == nil,
                                    "process": Int(processID(t, $0.parent == nil ? nil : $0.info))] },
                         all.map { String(repeating: "  ", count: $0.depth) + "\($0.number)  \($0.url.isEmpty ? "(empty)" : $0.url)" }.joined(separator: "\n"))

        case "console":
            let t = try b.target(a, .read)
            let s = st(t)
            switch a[0] {
            case "on":
                s.consoleOn = true
                for f in (try? await frames(t)) ?? [] { _ = try? await call(t, consoleJS + "\nreturn 1", frame: f.parent == nil ? nil : f.info, world: .page) }
                t.webView.configuration.userContentController.addUserScript(WKUserScript(source: consoleJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
                return .text("Console capture on for tab \(t.id) (the page's console is wrapped while it is on; `console off` stops at the next load).")
            case "off":
                s.consoleOn = false
                return .text("Console capture off for tab \(t.id) from its next page.")
            case "clear":
                s.console = []
                return .text("Cleared.")
            default:
                var rows = s.console
                if a.flags.contains("errors") { rows = rows.filter { ["error", "pageerror"].contains($0["level"] as? String ?? "") } }
                if a.options["limit"] != nil { rows = Array(rows.suffix(a.int("limit", 200))) }
                let head = s.consoleOn ? "" : "(page errors only; `\(Brand.cli) console on` adds console.log and friends)\n"
                return Reply(rows, rows.isEmpty ? head + "Nothing logged." : head + rows.map { r in
                    "\(r["level"] ?? "")  \(r["text"] ?? "")\((r["source"] as? String).flatMap { $0.isEmpty ? nil : "  (\($0))" } ?? "")"
                }.joined(separator: "\n"))
            }

        case "network":
            let t = try b.target(a, .read)
            guard Settings.bool("developer.network") else {
                throw CoreError("the network log is a developer setting: `\(Brand.cli) settings set developer.network true` (it uses private WebKit)")
            }
            guard let log = NetLog.attach(t) else { throw CoreError("this WebKit has no resource-load delegate; the network log is not available") }
            if a[0] == "clear" { log.clear(); return .text("Cleared.") }
            var rows = log.entries
            if let f = a.options["filter"] { rows = rows.filter { ($0["url"] as? String ?? "").localizedCaseInsensitiveContains(f) } }
            if a.flags.contains("failed") { rows = rows.filter { $0["error"] != nil || ($0["status"] as? Int ?? 0) >= 400 } }
            if let path = a.options["har"] {
                // The whole log (filtered as asked) as a HAR file, owner-only: it may hold sign-ins (hopper#488).
                let har = NetLog.har(rows, page: t.webView.url?.absoluteString ?? "", values: a.flags.contains("values"))
                let data = try JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted, .sortedKeys])
                FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
                return Reply(["path": path, "entries": rows.count], "Wrote \(rows.count) requests to \(path) (HAR; no bodies).")
            }
            rows = Array(rows.suffix(a.int("limit", 200)))
            return Reply(rows, rows.isEmpty ? "No requests yet (pages loaded before the log started are not in it)." : rows.map(NetLog.line).joined(separator: "\n")
                         + "\n\(log.inflight.count) in flight")

        case "cookies", "cookies set", "cookies clear":
            let t = try b.target(a, .read)
            let store = t.webView.configuration.websiteDataStore
            let jar = store.httpCookieStore
            let host = a.options["host"]?.lowercased() ?? (cmd == "cookies set" ? t.webView.url?.host()?.lowercased() : nil)
            func onHost(_ c: HTTPCookie) -> Bool {
                guard let h = host else { return true }
                let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return h == d || h.hasSuffix("." + d) || d.hasSuffix("." + h)
            }
            if cmd == "cookies set" {
                guard let name = a[0], let value = a[1], let host else { throw CoreError("cookies set NAME VALUE [--host H] [--path P] [--secure] [--http-only] [--days N]") }
                var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: host, .path: a.options["path"] ?? "/"]
                if a.flags.contains("secure") { props[.secure] = "TRUE" }
                if a.flags.contains("http-only") { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
                if let d = a.options["days"].flatMap(Double.init) { props[.expires] = Date().addingTimeInterval(d * 86400) }
                guard let c = HTTPCookie(properties: props) else { throw CoreError("not a valid cookie") }
                await jar.setCookie(c)
                return .text("Set \(name) for \(host).")
            }
            if cmd == "cookies clear" {
                guard !Stores.isMain(store) else {
                    throw CoreError("cookies clear works only in a profile or private window, never on the user's own cookies (the user removes a site's data in Settings › Websites)")
                }
                let gone = await jar.allCookies().filter(onHost)
                for c in gone { await jar.deleteCookie(c) }
                return .text("Removed \(gone.count) cookie(s).")
            }
            let all = await jar.allCookies().filter(onHost).sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
            let show = a.flags.contains("values")
            return Reply(all.map { cookieJSON($0, values: show) }, all.isEmpty ? "No cookies." : all.map { c in
                "\(c.domain)\(c.path)  \(c.name)=\(show ? c.value : "(\(c.value.count) chars)")\(c.isSecure ? "  secure" : "")\(c.isHTTPOnly ? "  httpOnly" : "")\(c.partition.map { "  only under \($0)" } ?? "")\(c.expiresDate.map { "  expires \(ISO8601DateFormatter().string(from: $0))" } ?? "  session")"
            }.joined(separator: "\n"))

        case "storage":
            let t = try await b.actTarget(a)
            if await t.passwordIsFilled() { throw CoreError("a password is filled in on this page; storage is off until the page moves on") }
            let kind = ["local", "session"].contains(a[0] ?? "") ? a[0]! : "local"
            var rest = ["local", "session"].contains(a[0] ?? "") ? Array(a.positional.dropFirst()) : a.positional
            if rest.isEmpty { rest = ["get"] }
            let f = try await frame(t, a)
            let r = try await call(t, """
                const s = kind === 'session' ? sessionStorage : localStorage;
                if (op === 'get') { if (key) return s.getItem(key); const o = {}; for (let i = 0; i < s.length; i++) o[s.key(i)] = s.getItem(s.key(i)); return o; }
                if (op === 'set') { s.setItem(key, value); return 'set ' + key; }
                if (op === 'remove') { s.removeItem(key); return 'removed ' + key; }
                if (op === 'clear') { const n = s.length; s.clear(); return 'cleared ' + n; }
                throw new Error('storage [local|session] [get [KEY] | set KEY VALUE | remove KEY | clear]');
                """, ["kind": kind, "op": rest[0], "key": rest.count > 1 ? rest[1] : "", "value": rest.dropFirst(2).joined(separator: " ")], frame: f?.info)
            return Reply(r ?? NSNull(), Live.describe(r))

        case "state save":
            let t = try b.target(a, .read)
            guard let path = a[0] else { throw CoreError("state save PATH") }
            if await t.passwordIsFilled() { throw CoreError("a password is filled in on this page; try again once it has moved on") }
            let cookies = await t.webView.configuration.websiteDataStore.httpCookieStore.ownCookies()
            let host = a.options["host"]?.lowercased()
            let mine = cookies.filter { c in host.map { h in let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")); return h == d || h.hasSuffix("." + d) } ?? true }
            let ls = try await call(t, "const o = []; for (let i = 0; i < localStorage.length; i++) o.push({ name: localStorage.key(i), value: localStorage.getItem(localStorage.key(i)) }); return [location.origin, o];") as? [Any] ?? []
            var origins: [[String: Any]] = []
            if ls.count == 2, let origin = ls[0] as? String, origin != "null" { origins.append(["origin": origin, "localStorage": ls[1]]) }
            let state: [String: Any] = ["cookies": mine.map { cookieJSON($0, values: true) }, "origins": origins]
            let url = URL(fileURLWithPath: path)
            // Private before the cookies go in, then moved into place in one step.
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: tmp.path, contents: Data(JSON.string(state).utf8), attributes: [.posixPermissions: 0o600]),
                  rename(tmp.path, url.path) == 0 else { try? FileManager.default.removeItem(at: tmp); throw CoreError("could not write \(path)") }
            return Reply(["path": path, "cookies": mine.count, "origins": origins.count],
                         "Saved \(mine.count) cookie(s) and \(origins.count) origin's storage to \(path) (it holds sign-ins: keep it out of repositories).")

        case "state load":
            let t = try await b.actTarget(a)
            guard let path = a[0], let d = FileManager.default.contents(atPath: path),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw CoreError("state load PATH (a file from `state save` or Playwright's storageState)") }
            let jar = t.webView.configuration.websiteDataStore.httpCookieStore
            var n = 0
            for c in o["cookies"] as? [[String: Any]] ?? [] {
                if let cookie = cookie(c) { await jar.setCookie(cookie); n += 1 }
            }
            let here = (try? await call(t, "return location.origin")) as? String ?? ""
            var applied = 0, skipped: [String] = []
            for origin in o["origins"] as? [[String: Any]] ?? [] {
                let name = origin["origin"] as? String ?? ""
                guard name == here else { skipped.append(name); continue }
                _ = try await call(t, "for (const kv of items) localStorage.setItem(kv.name, kv.value); return 1", ["items": origin["localStorage"] ?? []])
                applied += 1
            }
            return Reply(["cookies": n, "origins": applied, "skipped": skipped],
                         "Loaded \(n) cookie(s)\(applied > 0 ? " and this origin's storage" : "")." + (skipped.isEmpty ? "" : " Storage for \(skipped.joined(separator: ", ")) needs a tab on that origin: open it and load again."))

        case "emulate":
            let t = try await b.actTarget(a)
            let s = st(t)
            if a.flags.contains("reset") {
                t.webView.customUserAgent = nil
                t.webView.appearance = Look.nsAppearance
                t.webView.mediaType = nil
                try? setScale(t, nil)
            }
            if let v = a.options["viewport"] {
                let wh = v.lowercased().split(separator: "x").compactMap { num(String($0)) }
                guard wh.count == 2, wh.allSatisfy({ $0 >= 50 && $0 <= 10_000 }) else { throw CoreError("--viewport WIDTHxHEIGHT, each from 50 to 10000") }
                guard !t.window.isShown else { throw CoreError("--viewport resizes only Claude's hidden windows; `\(Brand.cli) ui window ID --resize W,H` resizes others") }
                let z = t.webView.pageZoom
                t.window.setContentSize(NSSize(width: wh[0] * z, height: wh[1] * z + Live.topInset(t)))
            }
            if let ua = a.options["ua"] { t.webView.customUserAgent = ua == "reset" ? nil : ua }
            if let ap = a.options["appearance"] {
                switch ap {
                case "light": t.webView.appearance = NSAppearance(named: .aqua)
                case "dark": t.webView.appearance = NSAppearance(named: .darkAqua)
                case "auto", "reset": t.webView.appearance = Look.nsAppearance
                default: throw CoreError("--appearance light|dark|auto")
                }
            }
            if let m = a.options["media"] { t.webView.mediaType = m == "screen" || m == "reset" ? nil : m }
            if let sc = a.options["scale"] {
                guard sc == "reset" || num(sc).map({ $0 >= 0.25 && $0 <= 8 }) == true else { throw CoreError("--scale takes 0.25 to 8, or reset") }
                try setScale(t, sc == "reset" ? nil : num(sc))
            }
            try? await Task.sleep(for: .milliseconds(150))   // the page hears of a new appearance a moment later
            let info = try await call(t, "return [innerWidth, innerHeight, devicePixelRatio, matchMedia('(prefers-color-scheme: dark)').matches, navigator.userAgent, matchMedia('print').matches]") as? [Any] ?? []
            let d: [String: Any] = ["viewport": "\(info.first ?? 0)x\(info.count > 1 ? info[1] : 0)", "scale": info.count > 2 ? info[2] : 1,
                                    "dark": info.count > 3 ? info[3] : false, "userAgent": info.count > 4 ? info[4] : "", "print": info.count > 5 ? info[5] : false]
            return Reply(d, "viewport \(d["viewport"]!)  scale \(d["scale"]!)  \((d["dark"] as? Bool) == true ? "dark" : "light")\((d["print"] as? Bool) == true ? "  print" : "")\n\(d["userAgent"]!)")

        case "profiles":
            let names = Profiles.all()
            let open = Dictionary(grouping: b.tabs.values, by: { Stores.profileName($0.webView.configuration.websiteDataStore) ?? "" })
            return Reply(names.keys.sorted().map { ["name": $0, "tabs": open[$0]?.count ?? 0] },
                         names.isEmpty ? "No profiles yet: `\(Brand.cli) new --profile NAME` makes one." : names.keys.sorted().map { "\($0)\((open[$0]?.count).map { "  (\($0) tab\($0 == 1 ? "" : "s") open)" } ?? "")" }.joined(separator: "\n"))
        case "profiles remove":
            guard let name = a[0], let id = try Profiles.identifier(name, create: false) else { throw CoreError("profiles remove NAME; `\(Brand.cli) profiles` lists them") }
            let using = b.tabs.values.filter { Stores.profileName($0.webView.configuration.websiteDataStore) == name }
            guard using.isEmpty else { throw CoreError("close its tabs first: \(using.map { String($0.id) }.joined(separator: ", "))") }
            guard a.flags.contains("apply") else { return .text("Would delete profile \(name) and all its cookies and site data (--apply to do it).") }
            Stores.drop(name)
            // WebKit's network process lets go of a store a moment after its last tab closes, and
            // until then refuses ("Data store is in use"): ask again for a few seconds (hopper#287).
            var attempt = 0
            while true {
                do { try await WKWebsiteDataStore.remove(forIdentifier: id); break }
                catch where attempt < 12 {
                    attempt += 1
                    try? await Task.sleep(for: .milliseconds(250 * attempt))
                }
            }
            try Profiles.forget(name)
            await SessionCookies.save()   // its jar leaves the file, or the next start would make it again
            return .text("Deleted profile \(name).")

        case "ext reload":
            extensionsChanged()
            return Reply(extensions.map(\.dictionary), "\(extensions.count) extension(s); open pages pick them up on their next load.")
        case "ext run":
            guard let name = a[0], let e = Extensions.named(name) else { throw CoreError("ext run NAME [ARGS…]; `\(Brand.cli) ext` lists them") }
            if e.off { throw CoreError("\(name) is off; `\(Brand.cli) ext on \(name)` turns it on") }
            let t = try await b.actTarget(a)
            if await t.passwordIsFilled() { throw CoreError("a password is filled in on this page; scripts are off until it moves on") }
            let f = try await frame(t, a)
            let r = try await call(t, e.body, ["args": Array(a.positional.dropFirst())], frame: f?.info, world: e.world == "page" ? .page : extWorld)
            return Reply(r ?? NSNull(), Live.describe(r))

        case "sync", "sync tabs":
            let s = Syncer.shared, all = s.devices.filter { d in cmd == "sync" || a[0].map { d.name.localizedCaseInsensitiveContains($0) } ?? true }
            let json: [String: Any] = ["status": s.status, "on": Settings.bool("sync.icloud"), "available": Sync.isAvailable,
                                       "devices": all.map { d in ["id": d.id, "name": d.name, "kind": d.kind, "at": d.at, "tabs": d.tabs.map { ["url": $0.url, "title": $0.title] }] as [String: Any] }]
            let lines = all.flatMap { d in ["\(d.name)  \(d.tabs.count) tab\(d.tabs.count == 1 ? "" : "s")"] + (cmd == "sync" ? [] : d.tabs.map { "  \($0.title)  \($0.url)" }) }
            return Reply(json, ((cmd == "sync" ? [s.status] : []) + (lines.isEmpty ? ["No other devices."] : lines)).joined(separator: "\n"))
        case "sync now":
            let s = try await Syncer.shared.now()
            return Reply(["status": s], s)
        case "sync erase":
            guard a.flags.contains("apply") else { return Reply(["erased": false], "Would delete what Toque keeps in iCloud and turn syncing off on every device; bookmarks and history stay on each. Add --apply.") }
            try await Syncer.shared.erase()
            return Reply(["erased": true], "Deleted from iCloud, and syncing is off.")
        case "send":
            var url = a[0] ?? "", title = ""
            if url.isEmpty {
                let t = try b.target(a, .read)
                guard !t.isPrivate else { throw CoreError("a private page stays on this Mac; name its address to send it all the same") }
                url = t.webView.url?.absoluteString ?? ""; title = t.webView.title ?? ""
            } else if !url.contains("://") { url = "https://" + url }
            let to = try b.send(url, title: title, to: a.options["to"])
            return Reply(["url": url, "to": to], "Sent to \(to).")

        case "relaunch":
            try Relaunch.refuseIfDialogs("relaunch")
            await Relaunch.readTabs()
            SessionCookies.carry = true
            await SessionCookies.save()
            return try Relaunch.prepare(a)
        case "relaunched":
            return Relaunch.report()
        case "keepalive":
            return await KeepAlive.reply(now: a.flags.contains("now"))

        default:
            throw CoreError("unknown live command \(cmd)")
        }
    }

    static func scrollPosition(_ t: Tab, _ a: Args) async throws -> CGPoint {
        let f = try await frame(t, a)
        let r = try await call(t, "return [scrollX, scrollY]", frame: f?.info) as? [NSNumber] ?? []
        return r.count == 2 ? CGPoint(x: r[0].doubleValue, y: r[1].doubleValue) : .zero
    }

    static func scrollReport(_ t: Tab, _ a: Args) async throws -> Reply {
        let p = try await scrollPosition(t, a)
        return Reply(["x": p.x, "y": p.y], "Scrolled to \(Int(p.x)),\(Int(p.y)).")
    }

    /// A coordinate or a distance typed as text: "nan" and 1e30 would end the app further on.
    static func num(_ s: String) -> Double? {
        guard let n = Double(s), n.isFinite, abs(n) <= 1_000_000 else { return nil }
        return n
    }

    static func setScale(_ t: Tab, _ scale: Double?) throws {
        let sel = NSSelectorFromString("_setOverrideDeviceScaleFactor:")
        guard t.webView.responds(to: sel) else { throw CoreError("this WebKit cannot override the scale") }
        typealias Fn = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        unsafeBitCast(t.webView.method(for: sel), to: Fn.self)(t.webView, sel, CGFloat(scale ?? 0))
    }

    static func cookieJSON(_ c: HTTPCookie, values: Bool) -> [String: Any] {
        var d: [String: Any] = ["name": c.name, "domain": c.domain, "path": c.path, "secure": c.isSecure, "httpOnly": c.isHTTPOnly,
                                "expires": c.expiresDate?.timeIntervalSince1970 ?? -1]
        d["value"] = values ? c.value : NSNull()
        if let p = c.partition { d["partition"] = p }
        if let s = c.sameSitePolicy { d["sameSite"] = s.rawValue.capitalized }
        return d
    }

    /// The reverse of `cookieJSON` (and Playwright's storageState); no `expires` makes a session cookie.
    static func cookie(_ c: [String: Any]) -> HTTPCookie? {
        guard let name = c["name"] as? String, let value = c["value"] as? String, let domain = c["domain"] as? String else { return nil }
        var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: c["path"] as? String ?? "/"]
        if c["secure"] as? Bool == true { props[.secure] = "TRUE" }
        if c["httpOnly"] as? Bool == true { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let e = (c["expires"] as? NSNumber)?.doubleValue, e > 0 { props[.expires] = Date(timeIntervalSince1970: e) }
        if let p = c["partition"] as? String { props[HTTPCookie.partitionKey] = p }
        if let s = c["sameSite"] as? String { props[.sameSitePolicy] = s.lowercased() }
        return HTTPCookie(properties: props)
    }

    // MARK: Waiting

    /// `wait --for LOCATOR [--state …]`, `--text`, `--url`, `--js`, `--idle`: polls until true.
    static func wait(_ t: Tab, _ a: Args, last: inout String?) async throws -> Bool {
        let timeout = num(a.options["timeout"] ?? a[0] ?? "") ?? 20
        let deadline = Date().addingTimeInterval(timeout)
        var quietSince: Date?
        var lastCount = -1
        while Date() < deadline {
            if ControlServer.fromAgent, AgentStop.on { throw AgentStop.error }
            if let u = a.options["url"], !(t.webView.url?.absoluteString.localizedCaseInsensitiveContains(u) ?? false) {
                try? await Task.sleep(for: .milliseconds(100)); continue
            }
            var ok = true
            let f = try? await frame(t, a)
            // The frame asked for is not there yet: never the page in its place.
            if a.options["frame"] != nil, f == nil { try? await Task.sleep(for: .milliseconds(100)); continue }
            if let loc = a.options["for"] {
                let state = a.options["state"] ?? "visible"
                let r = try? await call(t, Locate.library + """
                    let xs; try { xs = __toque.find(loc); } catch (e) { if (/^nothing|no element/.test(e.message)) xs = []; else return 'bad: ' + e.message; }
                    const vis = xs.filter(__toque.visible).length;
                    return state === 'visible' ? vis > 0 : state === 'hidden' ? vis === 0 : state === 'attached' ? xs.length > 0 : xs.length === 0;
                    """, ["loc": loc, "state": state], frame: f?.info)
                // A locator that can never match says so now, not after the whole wait.
                if let bad = r as? String { throw CoreError("wait --for \(loc): " + bad.dropFirst(5)) }
                ok = ok && (r as? Bool ?? false)
            }
            if ok, let text = a.options["text"] {
                let r = try? await call(t, "return (document.body ? document.body.innerText : '').toLowerCase().includes(text.toLowerCase())", ["text": text], frame: f?.info) as? Bool
                ok = r ?? false
            }
            if ok, let js = a.options["js"] {
                if await t.passwordIsFilled() { throw CoreError("a password is filled in on this page; --js is off until it moves on") }
                let body = js.contains("return") ? js : "return (\(js))"
                var r: Any?
                do { r = try await call(t, body, frame: f?.info, world: .page); last = nil } catch {
                    let said = "\(error)"
                    if said.contains("SyntaxError") { throw CoreError("wait --js: \(said)") }
                    last = said   // the page may still be loading what it names
                }
                ok = (r as? Bool) ?? ((r as? NSNumber)?.boolValue ?? (r != nil && !(r is NSNull)))
            }
            if ok, a.flags.contains("idle") {
                if t.webView.isLoading { ok = false; quietSince = nil } else if let log = state[t.id]?.net {
                    if log.inflight.isEmpty { quietSince = quietSince ?? Date() } else { quietSince = nil }
                    ok = quietSince.map { Date().timeIntervalSince($0) >= 0.5 } ?? false
                } else {
                    let n = (try? await call(t, "return document.readyState === 'complete' ? performance.getEntriesByType('resource').length : -2") as? NSNumber)?.intValue ?? -2
                    if n >= 0 && n == lastCount { quietSince = quietSince ?? Date() } else { quietSince = nil }
                    lastCount = n
                    ok = quietSince.map { Date().timeIntervalSince($0) >= 0.5 } ?? false
                }
            }
            if ok { return true }
            await Live.pause(a.options["js"] == nil ? 30 : 60)
        }
        return false
    }

    // MARK: Page scripts

    /// Page errors and unhandled rejections, caught from Claude's world (the page cannot see it),
    /// plus console lines from the page's world while `console on`.
    static let errorWatchJS = #"""
    (() => {
      if (window.__toqueLog) return; window.__toqueLog = 1;
      const post = (level, text, source) => { try { webkit.messageHandlers.toqueLog.postMessage({ level, text: String(text).slice(0, 4000), source: source || '', url: location.href }); } catch (e) {} };
      addEventListener('error', (e) => { if (e instanceof ErrorEvent) post('pageerror', e.message, (e.filename || '') + ':' + e.lineno + ':' + e.colno); }, true);
      addEventListener('unhandledrejection', (e) => { const r = e.reason; post('pageerror', 'Unhandled rejection: ' + ((r && (r.stack || r.message)) || r || '(no reason given)')); });
      document.addEventListener('__toque_console', (e) => { try { const d = JSON.parse(e.detail); post(d.level, d.text, d.source); } catch (x) {} });
    })();
    """#

    /// Wraps the page's console (only while `console on`; the page can see this).
    static let consoleJS = #"""
    (() => {
      const k = Symbol.for('toque.console');
      if (console[k]) return;
      Object.defineProperty(console, k, { value: 1 });
      const fmt = (v) => { if (typeof v === 'string') return v; if (v instanceof Error) return v.stack || String(v);
        try { return JSON.stringify(v); } catch (e) { return String(v); } };
      for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
        const orig = console[level];
        console[level] = function (...args) {
          try { document.dispatchEvent(new CustomEvent('__toque_console', { detail: JSON.stringify({ level, text: args.map(fmt).join(' ').slice(0, 4000) }) })); } catch (e) {}
          return orig.apply(this, args);
        };
      }
    })();
    """#
}

/// Receives page errors and console lines from every tab (Claude's world only).
@MainActor
final class LogHandler: NSObject, WKScriptMessageHandler {
    static let shared = LogHandler()
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let t = Browser.shared.tabs.values.first(where: { $0.webView === message.webView }),
              var d = message.body as? [String: Any] else { return }
        d["time"] = now()
        d["frame"] = message.frameInfo.isMainFrame ? "main" : (message.frameInfo.request.url?.host() ?? "frame")
        let s = Drive.st(t)
        s.console.append(d)
        if s.console.count > 1000 { s.console.removeFirst(s.console.count - 1000) }
    }
}

/// Data stores: the user's own (the default; a scratch instance gets one named after its folder),
/// and named profiles.
@MainActor
enum Stores {
    private static var profiles: [String: WKWebsiteDataStore] = [:]

    static let main: WKWebsiteDataStore = Profiles.scratchIdentifier.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()

    static func profile(_ name: String) throws -> WKWebsiteDataStore {
        if let s = profiles[name] { return s }
        guard let id = try Profiles.identifier(name, create: true) else { throw CoreError("no profile \(name)") }
        let s = WKWebsiteDataStore(forIdentifier: id)
        profiles[name] = s
        SessionCookies.watch(s)
        return s
    }

    /// Every profile store made this run, open tabs or not (`restore` makes each one with cookies).
    static var loaded: [String: WKWebsiteDataStore] { profiles }

    static func drop(_ name: String) { profiles.removeValue(forKey: name) }

    static func isMain(_ s: WKWebsiteDataStore) -> Bool { s === main || (s.isPersistent && s.identifier == main.identifier) }

    static func profileName(_ s: WKWebsiteDataStore) -> String? {
        guard let id = s.identifier, !isMain(s) else { return nil }
        return Profiles.all().first { $0.value == id.uuidString }?.key
    }
}
