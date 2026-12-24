import AppKit
import BrowserCore
import WebKit

// Gradual input, for `--human` or the `drive.human` setting: the pointer has a place per tab (`TabState.pointer`)
// and moves across the page to its target, scrolling goes in gestures and typing key by key.

@MainActor
enum Human {
    static func on(_ a: Args) -> Bool {
        if a.flags.contains("no-human") { return false }
        return a.flags.contains("human") || Settings.bool("drive.human")
    }

    static var speed: Double {
        let s = Settings.number("drive.humanSpeed")
        return s > 0 ? min(4, max(0.25, s)) : 1
    }

    // MARK: Chance

    static func uniform(_ lo: Double, _ hi: Double) -> Double { Double.random(in: lo...hi) }
    static func chance(_ p: Double) -> Bool { Double.random(in: 0..<1) < p }
    static func normal(_ mean: Double, _ sd: Double) -> Double {
        let u = Double.random(in: Double.ulpOfOne..<1), v = Double.random(in: 0..<1)
        return mean + sd * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
    static func lognormal(median: Double, sigma: Double) -> Double { median * exp(normal(0, sigma)) }
    static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, x)) }

    /// A pause of about `ms` at speed 1, shorter or longer with `drive.humanSpeed`.
    static func pause(_ ms: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, ms / speed) * 1_000_000))
    }
    static func sleep(_ ms: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, ms) * 1_000_000)) }

    static func dwell() -> Double { clamp(lognormal(median: 110, sigma: 0.45), 50, 300) }
    static func hold() -> Double { clamp(normal(95, 20), 60, 150) }

    // MARK: The pointer

    /// The tab's viewport in CSS pixels.
    static func viewport(_ t: Tab) -> CGSize {
        let v = t.webView
        return CGSize(width: v.bounds.width / v.pageZoom, height: (v.bounds.height - Live.topInset(t)) / v.pageZoom)
    }

    /// Where the tab's pointer is: where it last acted, pulled into the view; at first a random
    /// point in the middle of the view (no event: the mouse came in from outside).
    static func pointer(_ t: Tab) -> CGPoint {
        let v = viewport(t)
        let s = Drive.st(t)
        if let p = s.pointer {
            return CGPoint(x: clamp(p.x, 0, max(0, v.width - 1)), y: clamp(p.y, 0, max(0, v.height - 1)))
        }
        let p = CGPoint(x: (v.width * uniform(0.2, 0.8)).rounded(), y: (v.height * uniform(0.2, 0.8)).rounded())
        s.pointer = p
        return p
    }

    /// One pointer move. Claude's windows are never key, and WebKit drops plain moves there, so a move
    /// goes as a drag event (pressure 0 with no button: an ordinary trusted mousemove, buttons 0).
    static func emit(_ t: Tab, _ p: CGPoint, held: Bool) {
        Drive.mouse(t, [(.leftMouseDragged, p)], pressure: held ? 1 : 0)
    }

    /// Moves the pointer to `b` on a curve, sometimes overshooting a long way and correcting.
    /// `width` is the target's smaller side (Fitts's law: small far targets take longer).
    static func travel(_ t: Tab, to b: CGPoint, width: Double = 16, held: Bool = false) async {
        let a = pointer(t)
        let d = hypot(b.x - a.x, b.y - a.y)
        defer { Drive.st(t).pointer = b }
        if d <= 3 { emit(t, b, held: held); return }
        if !held, d > 250, chance(0.3) {
            let ux = (b.x - a.x) / d, uy = (b.y - a.y) / d
            let past = d * uniform(0.03, 0.07), aside = normal(0, 3)
            let end = CGPoint(x: (b.x + ux * past - uy * aside).rounded(), y: (b.y + uy * past + ux * aside).rounded())
            await stroke(t, from: a, to: end, width: width, slow: 1, held: held)
            await pause(uniform(30, 90))
            await stroke(t, from: end, to: b, width: width, slow: 1, held: held)
        } else {
            await stroke(t, from: a, to: b, width: width, slow: held ? 1.3 : 1, held: held)
        }
    }

    /// One aimed movement from `a` to `b`, as events about every 8 ms (a 125 Hz mouse).
    static func stroke(_ t: Tab, from a: CGPoint, to b: CGPoint, width: Double, slow: Double, held: Bool) async {
        let d = hypot(b.x - a.x, b.y - a.y)
        guard d > 3 else { emit(t, b, held: held); return }
        let total = max(80, (90 + 130 * log2(d / max(4, width) + 1)) * uniform(0.85, 1.25) * slow) / speed
        // A cubic Bézier whose control points are pushed to one side (mostly the same side).
        let ux = (b.x - a.x) / d, uy = (b.y - a.y) / d
        let side: Double = Bool.random() ? 1 : -1
        let spread = min(0.12 * d, 90)
        let o1 = side * abs(normal(0, spread)), o2 = (chance(0.8) ? side : -side) * abs(normal(0, spread))
        let c1 = CGPoint(x: a.x + ux * d / 3 - uy * o1, y: a.y + uy * d / 3 + ux * o1)
        let c2 = CGPoint(x: a.x + ux * 2 * d / 3 - uy * o2, y: a.y + uy * 2 * d / 3 + ux * o2)
        func at(_ s: Double) -> CGPoint {
            let r = 1 - s
            return CGPoint(x: r * r * r * a.x + 3 * r * r * s * c1.x + 3 * r * s * s * c2.x + s * s * s * b.x,
                           y: r * r * r * a.y + 3 * r * r * s * c1.y + 3 * r * s * s * c2.y + s * s * s * b.y)
        }
        var elapsed = 0.0, last: CGPoint?
        while elapsed < total {
            let dt = uniform(6, 10)
            elapsed = min(total, elapsed + dt)
            await sleep(dt)
            if elapsed >= total { break }
            let tau = elapsed / total
            let s = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)   // minimum jerk
            var p = at(s)
            p = CGPoint(x: (p.x + normal(0, 0.35)).rounded(), y: (p.y + normal(0, 0.35)).rounded())
            if p != last { emit(t, p, held: held); last = p }
        }
        emit(t, b, held: held)
    }

    // MARK: Aiming at elements

    /// Where to act on an element: scrolled into view by wheel if it is not (only then), held
    /// still, and a spot drawn around its centre that the element really owns there. Returns the
    /// point in the tab's viewport and the target's smaller side.
    static func aim(_ t: Tab, _ loc: String, _ a: Args) async throws -> (CGPoint, Double) {
        let nth = a.options["nth"] ?? ""
        let f = try await Drive.frame(t, a)
        let all = f == nil ? [] : try await Drive.frames(t)
        if let f { _ = try await Drive.offset(t, f, in: all) }   // brings the frame into view
        let box = Locate.library + """

            const e = __toque.one(loc, nth), b = e.getBoundingClientRect();
            if (b.width < 1 && b.height < 1) throw new Error('the element has no size (hidden?)');
            return [b.left, b.top, b.width, b.height, innerWidth, innerHeight];
            """
        func measure() async throws -> [Double] {
            (try await Drive.call(t, box, ["loc": loc, "nth": nth], frame: f?.info) as? [NSNumber] ?? []).map(\.doubleValue)
        }
        func inView(_ r: [Double]) -> Bool {
            r[1] >= 0 && r[0] >= 0 && r[0] + r[2] <= r[4] && (r[1] + r[3] <= r[5] || (r[3] > r[5] * 0.8 && r[1] < r[5] * 0.5))
        }
        var r = try await measure()
        guard r.count == 6 else { throw CoreError("could not locate \(loc)") }
        if !inView(r) {
            if f == nil {
                for _ in 0..<6 where !inView(r) {
                    let wantY = r[3] > r[5] * 0.8 ? r[5] * 0.15 + r[3] / 2 : r[5] * uniform(0.2, 0.67)
                    let dy = (r[1] + r[3] / 2 - wantY).rounded()
                    let dx = r[0] < 0 || r[0] + r[2] > r[4] ? (r[0] + r[2] / 2 - r[4] / 2).rounded() : 0
                    let before = r
                    await scroll(t, dx: dx, dy: dy)
                    await sleep(120)
                    r = try await measure()
                    if r.count != 6 || (r[0] == before[0] && r[1] == before[1]) { break }   // the wheel did not move it
                }
            }
            if r.count != 6 || !inView(r) {
                _ = try await Drive.call(t, Locate.library + "\n__toque.one(loc, nth).scrollIntoView({ block: 'nearest', inline: 'nearest' }); return 1",
                                         ["loc": loc, "nth": nth], frame: f?.info)
            }
        }
        let spot = try await Drive.call(t, Locate.library + """

            const e = __toque.one(loc, nth);
            const rect = () => { const b = e.getBoundingClientRect(); return [b.left, b.top, b.right, b.bottom]; };
            let last = rect();
            for (let i = 0, still = 0; i < 20 && still < 2; i++) {
              await new Promise((r) => setTimeout(r, 70));
              const now = rect();
              still = now.every((v, k) => v === last[k]) ? still + 1 : 0;
              last = now;
            }
            const L = Math.max(last[0], 0), T = Math.max(last[1], 0), R = Math.min(last[2], innerWidth), B = Math.min(last[3], innerHeight);
            const w = R - L, h = B - T, cx = (L + R) / 2, cy = (T + B) / 2;
            const mx = Math.max(2, w * 0.15), my = Math.max(2, h * 0.15);
            const g = () => Math.sqrt(-2 * Math.log(1 - Math.random())) * Math.cos(2 * Math.PI * Math.random());
            const owns = (x, y) => { const at = document.elementFromPoint(x, y); return at && (at === e || e.contains(at)); };
            for (let i = 0; i < 12; i++) {
              const x = w > 2 * mx ? Math.min(Math.max(cx + g() * w / 6, L + mx), R - mx) : cx;
              const y = h > 2 * my ? Math.min(Math.max(cy + g() * h / 6, T + my), B - my) : cy;
              if (owns(x, y)) return [Math.round(x), Math.round(y), Math.max(1, Math.min(w, h))];
            }
            return [cx, cy, Math.max(1, Math.min(w, h))];
            """, ["loc": loc, "nth": nth], frame: f?.info) as? [NSNumber] ?? []
        guard spot.count == 3 else { throw CoreError("could not locate \(loc)") }
        var o = CGPoint.zero
        if let f { o = try await Drive.offset(t, f, in: all) }
        return (CGPoint(x: o.x + spot[0].doubleValue, y: o.y + spot[1].doubleValue), spot[2].doubleValue)
    }

    /// The point a command names (an element, or X Y).
    static func target(_ t: Tab, _ args: [String], _ a: Args) async throws -> (CGPoint, Double) {
        if args.count >= 2, let x = Drive.num(args[0]), let y = Drive.num(args[1]) { return (CGPoint(x: x, y: y), 16) }
        guard let loc = args.first else { throw CoreError("an element: a snapshot number, a locator (css=…, text=…, role=…) or X Y") }
        return try await aim(t, loc, a)
    }

    // MARK: Clicking

    /// Travels to `p`, waits a moment and presses, and holds. The caller lets go.
    static func press(_ t: Tab, _ p: CGPoint, width: Double, mods: NSEvent.ModifierFlags = [], clicks: Int = 1) async {
        await travel(t, to: p, width: width)
        await pause(dwell())
        Drive.mouse(t, [(.leftMouseDown, p)], clicks: clicks, mods: mods)
        await pause(hold())
    }

    static func click(_ t: Tab, _ p: CGPoint, width: Double, mods: NSEvent.ModifierFlags = [], double: Bool = false) async {
        await press(t, p, width: width, mods: mods)
        Drive.mouse(t, [(.leftMouseUp, p)], mods: mods)
        guard double else { return }
        await pause(uniform(70, 150))
        let q = CGPoint(x: p.x + Double(Int.random(in: -1...1)), y: p.y + Double(Int.random(in: -1...1)))
        emit(t, q, held: false)
        Drive.mouse(t, [(.leftMouseDown, q)], clicks: 2, mods: mods)
        await pause(hold())
        Drive.mouse(t, [(.leftMouseUp, q)], clicks: 2, mods: mods)
        Drive.st(t).pointer = q
    }

    static func drag(_ t: Tab, from: (CGPoint, Double), to: (CGPoint, Double)) async {
        await travel(t, to: from.0, width: from.1)
        await pause(dwell())
        Drive.mouse(t, [(.leftMouseDown, from.0)])
        await pause(uniform(80, 160))
        await travel(t, to: to.0, width: to.1, held: true)
        await pause(uniform(60, 180))
        Drive.mouse(t, [(.leftMouseUp, to.0)])
    }

    // MARK: Scrolling

    /// Scrolls by `dx`, `dy` CSS pixels (positive: right, down) under the pointer, as trackpad
    /// gestures of at most a few hundred pixels each, with pauses between them.
    static func scroll(_ t: Tab, dx: Double, dy: Double) async {
        let p = pointer(t)
        var left = hypot(dx, dy)
        guard left >= 1 else { return }
        let ux = dx / left, uy = dy / left
        var first = true
        while left >= 1 {
            if !first { await pause(uniform(150, 450)) }
            first = false
            let size = min(left, uniform(250, 650).rounded())   // whole pixels, so the gestures add up exactly
            await gesture(t, at: p, dx: ux * size, dy: uy * size)
            left -= size
        }
    }

    /// One flick: events every 16 ms whose sizes fall off like a flick slowing down, whole pixels
    /// that add up to the distance, marked began, changed and ended as a trackpad marks them.
    static func gesture(_ t: Tab, at p: CGPoint, dx: Double, dy: Double) async {
        let n = max(3, Int(uniform(180, 420) / speed / 16))
        let k = uniform(2.5, 4)
        let w = (0..<n).map { exp(-k * Double($0) / Double(n)) }
        let sum = w.reduce(0, +)
        var cum = 0.0, sentX = 0, sentY = 0
        for i in 0..<n {
            cum += w[i] / sum
            let x = Int((dx * cum).rounded()), y = Int((dy * cum).rounded())
            wheel(t, at: p, dx: x - sentX, dy: y - sentY, phase: i == 0 ? 1 : 2)
            sentX = x; sentY = y
            await sleep(uniform(14, 18))
        }
        wheel(t, at: p, dx: 0, dy: 0, phase: 4)
    }

    /// A continuous (trackpad) wheel event in pixels with its scroll phase (1 began, 2 changed, 4 ended).
    static func wheel(_ t: Tab, at p: CGPoint, dx: Int, dy: Int, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0) else { return }
        let screen = t.window.convertPoint(toScreen: Drive.windowPoint(t, p))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        cg.location = CGPoint(x: screen.x, y: top - screen.y)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(t.window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(t.window.windowNumber))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        guard let e = NSEvent(cgEvent: cg) else { return }
        Live.synthetic = true
        defer { Live.synthetic = false }
        t.webView.scrollWheel(with: e)
    }

    // MARK: Typing

    static let pairs: Set<String> = ["th", "he", "in", "er", "an", "re", "on", "at", "en", "nd", "ti", "es", "or", "te", "of",
                                     "ed", "is", "it", "al", "ar", "st", "to", "nt", "ng", "se", "ha", "as", "ou", "io", "le"]

    /// The wait before typing `ch` after `prev`.
    static func gap(_ prev: Character?, _ ch: Character) -> Double {
        var g = lognormal(median: 105, sigma: 0.35)
        if let prev, pairs.contains(String([prev, ch]).lowercased()) { g *= 0.75 }
        if ch.isUppercase || ch.isNumber || Drive.keyFor(ch)?.shift == true || ch.isPunctuation { g *= 1.3 }
        if prev == " ", chance(1.0 / 6) { g += uniform(150, 500) }
        if let prev, ".,;:!?".contains(prev) { g += uniform(100, 350) }
        return clamp(g, 35, 900)
    }

    static func shift(_ t: Tab, down: Bool) {
        guard let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .shift : [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: t.window.windowNumber,
                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56) else { return }
        Live.synthetic = true
        defer { Live.synthetic = false }
        t.webView.flagsChanged(with: e)
    }

    /// Types `text` key by key: Shift as its own key around capitals and shifted symbols, each key
    /// held, uneven gaps between them.
    static func type(_ t: Tab, _ text: String) async throws {
        if t.window.firstResponder !== t.webView { t.window.makeFirstResponder(t.webView) }
        var shifted = false, prev: Character?
        for ch in text {
            if prev != nil { await pause(gap(prev, ch)) }
            prev = ch
            if ch == "\n" || ch == "\t" {
                if shifted { shift(t, down: false); shifted = false; await pause(uniform(20, 60)) }
                try await key(t, ch == "\n" ? "enter" : "tab", think: false)
                continue
            }
            let k = Drive.keyFor(ch)
            let wantShift = k?.shift ?? ch.isUppercase
            if wantShift != shifted {
                shift(t, down: wantShift)
                shifted = wantShift
                await pause(uniform(30, 90))
            }
            Drive.sendKey(t, ch, .keyDown, shift: shifted)
            await pause(clamp(normal(85, 18), 50, 140))
            Drive.sendKey(t, ch, .keyUp, shift: shifted)
        }
        if shifted { await pause(uniform(20, 60)); shift(t, down: false) }
    }

    /// A key (`key` syntax) after a short pause, held between down and up.
    static func key(_ t: Tab, _ spec: String, think: Bool = true) async throws {
        if think { await pause(uniform(40, 160)) }
        try Drive.key(t, spec, [.keyDown])
        await pause(clamp(normal(85, 18), 50, 140))
        try Drive.key(t, spec, [.keyUp])
    }
}
