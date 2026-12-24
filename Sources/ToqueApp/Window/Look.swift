import AppKit
import BrowserCore
import Hats
import JavaScriptCore

// The look: a style and a colour theme from the author's shared Themes (a private repository, vendored
// as JavaScript in Resources/vendor/themes by its `npm run sync`; never edit that copy), and light,
// dark or the Mac's choice. Apple's style and colours, the default, are as close to Safari as the
// window gets. The browser:// pages and the palette draw with it through browser://look.css; the
// window takes its light or dark and, for styles other than Apple's, the address bar's colours.
//
// The theme code is run here with JavaScriptCore, so the app and its pages use one source.

@MainActor
enum Look {
    /// Colours, surfaces and metrics for one appearance.
    struct Resolved {
        var colors: [String: String] = [:]
        var surfaces: [String: String] = [:]
        var vars: [String: String] = [:]   // --theme-* and --style-*
        var style = "apple"
    }

    /// Choices shown on the page while the palette is open on them (key → value).
    static var previewing: [String: String] = [:]

    static func setting(_ key: String) -> String { previewing[key] ?? Settings.string(key) }
    /// The style; Apple's turns into Claude's in the flat window looks, which are drawn in a style's colours.
    static var style: String {
        let s = setting("look.style")
        return s == "apple" && WindowLook.current.themed ? "claude" : s
    }
    static var appearance: String { setting("look.appearance") }
    /// True for Apple's style: the window keeps macOS's own colours, as Safari does.
    static var native: Bool { style == "apple" }

    private static var cache: [Bool: Resolved] = [:]
    private static var cacheKey = ""

    static func resolved(dark: Bool) -> Resolved {
        let key = [style, setting("look.theme"), appearance, setting("look.window")].joined(separator: "|")
        if key != cacheKey { cache = [:]; cacheKey = key }
        if let hit = cache[dark] { return hit }
        var r = Resolved()
        r.style = style
        let theme = setting("look.theme")
        let look = JSON.string(["style": style, "theme": theme == "style" ? NSNull() : theme as Any, "appearance": appearance], pretty: false)
        let js = """
        (() => { const r = __m.styles.resolveLook(\(look), \(dark));
          return JSON.stringify({ colors: r.variant.colors, surfaces: r.surfaces,
            vars: Object.assign(__m.themes.cssVars(r.variant.colors), __m.styles.styleVars(r)) }); })()
        """
        if let text = context?.evaluateScript(js)?.toString(), let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] {
            r.colors = obj["colors"] ?? [:]
            r.surfaces = obj["surfaces"] ?? [:]
            r.vars = obj["vars"] ?? [:]
        }
        cache[dark] = r
        return r
    }

    /// browser://look.css: the theme's and style's variables, and the pages' own names for them.
    static var css: String {
        func block(_ r: Resolved) -> String {
            let c = r.colors, s = r.surfaces
            var v = r.vars
            for (name, value) in [("--bg", c["bg"]), ("--bg2", c["surface"]), ("--panel", c["raised"]), ("--ink", c["text"]),
                                  ("--soft", c["muted"]), ("--line", s["line"]), ("--accent", c["accent"]),
                                  ("--danger", c["error"]), ("--hover", s["hover"])] {
                if let value { v[name] = value }
            }
            return v.sorted { $0.key < $1.key }.map { "  \($0.key): \($0.value);" }.joined(separator: "\n")
        }
        let fonts = "body { font-family: var(--style-font-ui); }\nh1, h2, .time { font-family: var(--style-font-display); }\n"
        switch appearance {
        case "light": return ":root {\n  color-scheme: light;\n\(block(resolved(dark: false)))\n}\n" + fonts
        case "dark": return ":root {\n  color-scheme: dark;\n\(block(resolved(dark: true)))\n}\n" + fonts
        default:
            return ":root {\n\(block(resolved(dark: false)))\n}\n@media (prefers-color-scheme: dark) {\n:root {\n\(block(resolved(dark: true)))\n}\n}\n" + fonts
        }
    }

    /// The window's appearance: nil follows the Mac.
    static var nsAppearance: NSAppearance? {
        switch appearance {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    /// The address bar's fill, edge and accent for a non-Apple style (nil: macOS's own colours).
    static func field(dark: Bool) -> (fill: NSColor, edge: NSColor, accent: NSColor)? {
        guard !native else { return nil }
        let r = resolved(dark: dark)
        guard let fill = color(r.surfaces["fieldBg"]), let edge = color(r.surfaces["fieldBorder"]),
              let accent = color(r.colors["accent"]) else { return nil }
        return (fill, edge, accent)
    }

    /// "#rrggbb" or "#rrggbbaa".
    static func color(_ hex: String?) -> NSColor? {
        guard var h = hex, h.hasPrefix("#") else { return nil }
        h.removeFirst()
        guard h.count == 6 || h.count == 8, let n = UInt64(h, radix: 16) else { return nil }
        let a = h.count == 8 ? CGFloat(n & 0xff) / 255 : 1
        let rgb = h.count == 8 ? n >> 8 : n
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                       blue: CGFloat(rgb & 0xff) / 255, alpha: a)
    }

    /// Applies the look everywhere: windows, the palette, open browser:// pages.
    static func apply() {
        cacheKey = ""
        let appearance = nsAppearance
        for t in Browser.shared.tabs.values {
            t.window.appearance = appearance
            t.webView.appearance = appearance
            t.address.superview?.needsDisplay = true
            t.applyWindowLook()
        }
        Palette.shared.applyLook(appearance)
        Browser.shared.pages.refreshLook()
        applyHat()
    }

    private static var hat: String?

    /// The Dock icon wears the chosen hat (`look.hat`; Canada is the bundle's own icon, also while
    /// the palette previews one). A choice that stays is passed on to the Dock tile plug-in, which
    /// keeps the hat in the Dock after the app quits; a scratch instance leaves it alone.
    static func applyHat() {
        let id = setting("look.hat")
        defer { tellDock(id) }
        guard id != hat else { return }
        hat = id
        let art = id == "canada" ? nil : HatArt.image(id)
        // A development build (a scratch instance, the build folder) wears the striped band.
        if DevIcon.isDev { DevIcon.apply(art) } else { NSApp.applicationIconImage = art }
    }

    private static var dockHat: String?
    /// Once for each hat that stays, also one already worn as a preview.
    private static func tellDock(_ id: String) {
        guard id != dockHat else { return }
        if previewing["look.hat"] == nil, (ProcessInfo.processInfo.environment["\(Brand.env)_HOME"] ?? "").isEmpty {
            dockHat = id
            DistributedNotificationCenter.default().postNotificationName(HatArt.changed, object: id, deliverImmediately: true)
        }
    }

    // MARK: Running the vendored modules

    /// themes.js, contrast.js and styles.js as one script: each module in a function of its own,
    /// its exports in `__m.<name>`, its imports read from there.
    private static let context: JSContext? = {
        let base = Bundle.main.resourceURL!.appendingPathComponent("vendor/themes")
        var program = "var __m = {};\n"
        for name in ["themes", "contrast", "styles"] {
            guard let source = try? String(contentsOf: base.appendingPathComponent(name + ".js"), encoding: .utf8) else { return nil }
            var body: [String] = [], exports: [String] = []
            for line in source.components(separatedBy: "\n") {
                if line.hasPrefix("import ") {
                    if line.hasPrefix("import type") { continue }
                    guard let open = line.firstIndex(of: "{"), let close = line.firstIndex(of: "}"),
                          let from = line.range(of: "./", options: .backwards) else { continue }
                    let module = line[from.upperBound...].prefix { $0 != "." && $0 != "'" }
                    let names = line[line.index(after: open)..<close].split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty && !$0.hasPrefix("type ") }
                        .map { $0.replacingOccurrences(of: " as ", with: ": ") }
                    body.append("const { \(names.joined(separator: ", ")) } = __m.\(module);")
                } else if line.hasPrefix("export {") {
                    exports += line.dropFirst(8).prefix { $0 != "}" }.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                } else if line.hasPrefix("export ") {
                    let rest = String(line.dropFirst(7))
                    let words = rest.split(separator: " ", maxSplits: 2)
                    if words.count > 1, ["const", "let", "function", "class"].contains(String(words[0])) {
                        exports.append(String(words[1].prefix { $0.isLetter || $0.isNumber || $0 == "_" }))
                    }
                    body.append(rest)
                } else {
                    body.append(line)
                }
            }
            program += "__m.\(name) = (function () {\n\(body.joined(separator: "\n"))\nreturn { \(exports.joined(separator: ", ")) };\n})();\n"
        }
        let c = JSContext()!
        c.exceptionHandler = { _, e in NSLog("Toque look: %@", e?.toString() ?? "?") }
        c.evaluateScript("var matchMedia = () => ({ matches: false });")
        c.evaluateScript(program)
        return c
    }()
}
