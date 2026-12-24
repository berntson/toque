import AppKit

// The app icon: a knit toque on a winter tile, in one of several hats (`look.hat`). The build draws
// the bundle's icon (Canada) with `toque hat draw`; the app puts the chosen hat in the Dock while it
// runs, and the Dock tile plug-in (ToqueDock) keeps it there when the app is closed. Shapes are
// given in a unit square (0–1, origin bottom-left) and scaled to each size. The ids and labels are
// in BrowserCore (`HatList`), which has no AppKit; an unknown id draws Canada.

public enum HatArt {
    /// One hat: the crown's gradient and stripes, the cuff's gradient and emblem, the pom-pom.
    struct Hat {
        var crown: (Int, Int)                       // light, dark
        var stripes: [(CGFloat, CGFloat, Int)] = [] // y, height, colour
        var ribs: CGFloat = 0.13
        var cuff: (Int, Int)
        var pom = [0xFFFFFF, 0xE4E0DA, 0xC9C4BD]    // light, middle, edge
        var tile = (0x5B9BE6, 0x1C3F8C)             // winter blue; blue hats sit on pale ice instead
        var emblem: (() -> Void)? = nil             // a few hats only; the rest are just their colours
    }

    static let cream = 0xFBF8F3
    static let ice = (0xBFE3F2, 0x6FA9C9)

    static let hats: [String: Hat] = [
        "canada": Hat(crown: (0xE5452F, 0xA3170F), stripes: [(0.50, 0.075, cream)], cuff: (0xD0291F, 0x8E140D),
                      emblem: { fill(cream, mapleLeaf(x: 0.5, y: 0.215, size: 0.15)) }),
        "maple-leafs": Hat(crown: (0x1D4F9C, 0x00205B), stripes: [(0.47, 0.035, cream), (0.535, 0.035, cream)],
                           cuff: (0xF4F1EC, 0xCFCAC2), tile: ice,
                           emblem: { fill(0x00205B, mapleLeaf(x: 0.5, y: 0.215, size: 0.15)) }),
        "quebec": Hat(crown: (0x2A62C2, 0x0B3784), stripes: [(0.50, 0.075, cream)], cuff: (0x1E56B4, 0x0A2F70), tile: ice,
                      emblem: { fleurDeLis(cream) }),
        "newfoundland": Hat(crown: (0x3F9A55, 0x1E6334), stripes: [(0.46, 0.05, cream), (0.51, 0.06, 0xF29BB4)],
                            cuff: (0xF6A9BE, 0xD9708E), pom: [0xFFFFFF, 0xFFE3EB, 0xF0B5C6]),
        "alberta": Hat(crown: (0x2E64B8, 0x123A80), stripes: [(0.50, 0.075, 0xF2C230)], cuff: (0x255AA8, 0x0F2F6A), tile: ice),
        "hudsons-bay": Hat(crown: (0xF7F1E3, 0xD8CFBB),
                           stripes: [(0.43, 0.05, 0x22336E), (0.48, 0.05, 0xF2C230), (0.53, 0.05, 0xD12A2A), (0.58, 0.05, 0x1E7B4A)],
                           ribs: 0.08, cuff: (0xF7F1E3, 0xD2C8B2)),
        "uoft": Hat(crown: (0x2D4F8E, 0x14284F), stripes: [(0.50, 0.075, cream)], cuff: (0x25457F, 0x102043), tile: ice),
        "ualberta": Hat(crown: (0x2F7A47, 0x154A26), stripes: [(0.50, 0.075, 0xF2CD00)], cuff: (0x2A6E40, 0x123F21),
                        pom: [0xFFF07A, 0xF2CD00, 0xC9A800]),
        "princeton": Hat(crown: (0xFF8A3D, 0xD9570F), stripes: [(0.46, 0.04, 0x1A1A1A), (0.54, 0.04, 0x1A1A1A)],
                         cuff: (0x2A2A2A, 0x0E0E0E), pom: [0xFFB070, 0xF58025, 0xC85E10],
                         emblem: { letter("P", 0xF58025) }),
        "usa": Hat(crown: (0xE04A3C, 0xA81C1C), stripes: [(0.44, 0.04, cream), (0.52, 0.04, cream), (0.60, 0.04, cream)],
                   cuff: (0x2B4C8C, 0x13254F),
                   emblem: { for x in [0.32, 0.41, 0.50, 0.59, 0.68] as [CGFloat] { fill(cream, star(x, 0.29, 0.032)) } }),
        "sweden": Hat(crown: (0x1F7FC4, 0x0A4A86), stripes: [(0.50, 0.075, 0xFECC02)], cuff: (0x1A6FB0, 0x083A6E),
                      pom: [0xFFE45C, 0xFECC02, 0xD9A800], tile: ice),
        "norway": Hat(crown: (0xE0453A, 0xA8161F), stripes: [(0.485, 0.105, cream), (0.51, 0.055, 0x00205B)], cuff: (0x1A3A7A, 0x00205B), tile: ice),
        "finland": Hat(crown: (0xFBF8F3, 0xD9D4CA), stripes: [(0.49, 0.09, 0x1E4FA0)], ribs: 0.08, cuff: (0x2A5DB0, 0x123A80),
                       pom: [0x6C95D6, 0x2A5DB0, 0x123A80], tile: ice),
    ]

    /// Posted (distributed) when the user picks a hat, with its id as the object, for the Dock tile plug-in.
    public static let changed = Notification.Name("net.berntson.agent-browser.hat")

    /// The hat in settings.json, read without BrowserCore (the plug-in runs inside the Dock).
    public static func saved() -> String {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Toque/settings.json")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let m = text.range(of: #""look\.hat"\s*:\s*"[^"]+""#, options: .regularExpression) else { return "canada" }
        return text[m].split(separator: "\"").last.map(String.init) ?? "canada"
    }

    /// The hat at any size, drawn fresh for each resolution.
    public static func image(_ id: String, size: CGFloat = 512) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(id, size: rect.width)
            return true
        }
    }

    /// A square PNG of the hat.
    /// `full`: the tile fills the square, corners and all, for iPhone, which cuts its own;
    /// no transparency then, which the App Store refuses.
    public static func png(_ id: String, pixels: Int, full: Bool = false) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: full ? 3 : 4, hasAlpha: !full, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 32)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(id, size: CGFloat(pixels), full: full)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// An .iconset folder for `iconutil`.
    public static func writeIconset(_ id: String, to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
            try png(id, pixels: size * scale).write(to: dir.appendingPathComponent(name))
        }
    }

    // MARK: Drawing

    static func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }

    static func fill(_ hex: Int, _ p: NSBezierPath) { rgb(hex).setFill(); p.fill() }

    static func poly(_ pts: [(CGFloat, CGFloat)]) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
        for (x, y) in pts.dropFirst() { p.line(to: NSPoint(x: x, y: y)) }
        p.close()
        return p
    }

    /// The crown of the hat, from the top of the cuff up to the pom-pom.
    static func crown() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 0.23, y: 0.36))
        p.curve(to: NSPoint(x: 0.50, y: 0.79), controlPoint1: NSPoint(x: 0.21, y: 0.62), controlPoint2: NSPoint(x: 0.33, y: 0.79))
        p.curve(to: NSPoint(x: 0.77, y: 0.36), controlPoint1: NSPoint(x: 0.67, y: 0.79), controlPoint2: NSPoint(x: 0.79, y: 0.62))
        p.close()
        return p
    }

    /// A maple leaf (after the flag's), `size` wide, centred on x with its stem at y.
    static func mapleLeaf(x: CGFloat, y: CGFloat, size: CGFloat) -> NSBezierPath {
        let p = poly([(0.50, 1.00), (0.43, 0.86), (0.36, 0.90), (0.38, 0.66), (0.27, 0.78), (0.24, 0.71), (0.12, 0.73),
                      (0.16, 0.59), (0.10, 0.56), (0.29, 0.40), (0.25, 0.33), (0.47, 0.36), (0.47, 0.12), (0.53, 0.12),
                      (0.53, 0.36), (0.75, 0.33), (0.71, 0.40), (0.90, 0.56), (0.84, 0.59), (0.88, 0.73), (0.76, 0.71),
                      (0.73, 0.78), (0.62, 0.66), (0.64, 0.90), (0.57, 0.86)])
        let t = NSAffineTransform()
        t.translateX(by: x - size / 2, yBy: y)
        t.scale(by: size)
        p.transform(using: t as AffineTransform)
        return p
    }

    static func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
        poly((0..<10).map { k in
            let a = CGFloat.pi / 2 + CGFloat(k) * .pi / 5, rr = k % 2 == 0 ? r : r * 0.4
            return (x + cos(a) * rr, y + sin(a) * rr)
        })
    }

    static func fleurDeLis(_ hex: Int) {
        rgb(hex).setFill()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 0.5, y: 0.37))
        p.curve(to: NSPoint(x: 0.5, y: 0.25), controlPoint1: NSPoint(x: 0.46, y: 0.33), controlPoint2: NSPoint(x: 0.47, y: 0.28))
        p.curve(to: NSPoint(x: 0.5, y: 0.37), controlPoint1: NSPoint(x: 0.53, y: 0.28), controlPoint2: NSPoint(x: 0.54, y: 0.33))
        p.fill()
        for s in [-1, 1] as [CGFloat] {
            let q = NSBezierPath()
            q.move(to: NSPoint(x: 0.5, y: 0.27))
            q.curve(to: NSPoint(x: 0.5 + s * 0.065, y: 0.335), controlPoint1: NSPoint(x: 0.5 + s * 0.02, y: 0.33), controlPoint2: NSPoint(x: 0.5 + s * 0.06, y: 0.36))
            q.curve(to: NSPoint(x: 0.5, y: 0.27), controlPoint1: NSPoint(x: 0.5 + s * 0.08, y: 0.30), controlPoint2: NSPoint(x: 0.5 + s * 0.04, y: 0.26))
            q.fill()
        }
        NSBezierPath(rect: NSRect(x: 0.45, y: 0.255, width: 0.10, height: 0.018)).fill()
        poly([(0.488, 0.255), (0.512, 0.255), (0.52, 0.225), (0.48, 0.225)]).fill()
    }

    /// A single bold serif letter, centred on the cuff.
    static func letter(_ text: String, _ hex: Int) {
        let font = NSFont(name: "Georgia-Bold", size: 0.14) ?? NSFont.boldSystemFont(ofSize: 0.14)
        let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: rgb(hex)])
        // The capital's middle on the cuff's: draw(at:) takes the bottom of the line, below the baseline.
        let baseline = 0.29 - font.capHeight / 2
        s.draw(at: NSPoint(x: 0.5 - s.size().width / 2, y: baseline + font.descender))
    }

    static func draw(_ id: String, size s: CGFloat, full: Bool = false) {
        let h = hats[id] ?? hats["canada"]!
        let inset = full ? 0 : s * 0.1
        let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let shape = NSBezierPath(roundedRect: tile, xRadius: full ? 0 : tile.width * 0.225, yRadius: full ? 0 : tile.width * 0.225)
        NSGradient(starting: rgb(h.tile.0), ending: rgb(h.tile.1))!.draw(in: shape, angle: -70)

        // Falling snow, faint.
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        rgb(0xFFFFFF, 0.28).setFill()
        let flakes: [(CGFloat, CGFloat, CGFloat)] = [(0.16, 0.84, 0.018), (0.30, 0.92, 0.012), (0.80, 0.86, 0.016),
                                                     (0.88, 0.70, 0.012), (0.12, 0.60, 0.012), (0.90, 0.48, 0.014),
                                                     (0.70, 0.95, 0.010), (0.08, 0.36, 0.010)]
        for (x, y, r) in flakes {
            NSBezierPath(ovalIn: NSRect(x: tile.minX + (x - r) * tile.width, y: tile.minY + (y - r) * tile.height,
                                        width: 2 * r * tile.width, height: 2 * r * tile.width)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Everything below is in the unit square of the tile.
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: tile.minX, yBy: tile.minY)
        t.scale(by: tile.width)
        // The hat runs from the cuff (0.20) to the top of the pom-pom (about 0.94); lower it so it sits centred.
        t.translateX(by: 0, yBy: -0.065)
        t.concat()
        let detail = s >= 64   // ribs and emblems only where they can be seen

        let shadow = NSShadow()
        shadow.shadowColor = rgb(0x0A1A3A, 0.45)
        shadow.shadowBlurRadius = s * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)

        // Crown: lit from the upper left, with stripes and knit ribs.
        let hat = crown()
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        fill(h.crown.1, hat)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        hat.addClip()
        NSGradient(starting: rgb(h.crown.0), ending: rgb(h.crown.1))!.draw(in: hat, angle: -55)
        for (y, height, c) in h.stripes { fill(c, NSBezierPath(rect: NSRect(x: 0, y: y, width: 1, height: height))) }
        if detail {
            rgb(0x000000, h.ribs).setStroke()
            for i in stride(from: 0.27 as CGFloat, through: 0.74, by: 0.055) {
                let rib = NSBezierPath()
                rib.move(to: NSPoint(x: i, y: 0.34))
                rib.curve(to: NSPoint(x: 0.5 + (i - 0.5) * 0.25, y: 0.80),
                          controlPoint1: NSPoint(x: i + (i - 0.5) * 0.08, y: 0.58), controlPoint2: NSPoint(x: 0.5 + (i - 0.5) * 0.6, y: 0.76))
                rib.lineWidth = 0.008
                rib.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        // Cuff: a ribbed band with the hat's emblem.
        let cuff = NSBezierPath(roundedRect: NSRect(x: 0.17, y: 0.20, width: 0.66, height: 0.18), xRadius: 0.07, yRadius: 0.07)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        fill(h.cuff.1, cuff)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        cuff.addClip()
        NSGradient(starting: rgb(h.cuff.0), ending: rgb(h.cuff.1))!.draw(in: cuff, angle: -80)
        if detail {
            rgb(0x000000, h.ribs + 0.03).setFill()
            for x in stride(from: 0.19 as CGFloat, through: 0.82, by: 0.036) {
                NSBezierPath(rect: NSRect(x: x, y: 0.20, width: 0.011, height: 0.18)).fill()
            }
            h.emblem?()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Pom-pom: a ball with a bumpy edge.
        let centre = NSPoint(x: 0.5, y: 0.83), r: CGFloat = 0.095
        let pom = NSBezierPath(ovalIn: NSRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        if detail {
            for k in 0..<14 {
                let a = CGFloat(k) / 14 * 2 * .pi
                let br: CGFloat = 0.03
                pom.append(NSBezierPath(ovalIn: NSRect(x: centre.x + cos(a) * (r - 0.012) - br, y: centre.y + sin(a) * (r - 0.012) - br,
                                                       width: 2 * br, height: 2 * br)))
            }
        }
        pom.windingRule = .nonZero
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        fill(h.pom[1], pom)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        pom.addClip()
        NSGradient(colors: h.pom.map { rgb($0) }, atLocations: [0, 0.6, 1], colorSpace: .sRGB)!
            .draw(in: NSRect(x: centre.x - r - 0.04, y: centre.y - r - 0.04, width: 2 * r + 0.08, height: 2 * r + 0.08),
                  relativeCenterPosition: NSPoint(x: -0.35, y: 0.4))
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.restoreGraphicsState()
    }
}
