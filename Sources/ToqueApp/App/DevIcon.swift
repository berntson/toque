import AppKit

// The development mark (App Kit parts/devicon, ICONS "Development builds wear a mark"): a build
// run from the project, or with TOQUE_HOME set, shows its Dock icon with a band of yellow and black
// stripes, so it can't be mistaken for the installed app. KIT_DEV_ICON=0 never marks (screenshots),
// =1 always. A Swift copy of the part's crate and scripts/mark.swift; keep the three in step.

enum DevIcon {
    static var isDev: Bool {
        let env = ProcessInfo.processInfo.environment
        switch env["KIT_DEV_ICON"] { case "0": return false; case "1": return true; default: break }
        if let h = env["TOQUE_HOME"], !h.isEmpty { return true }
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let home = NSHomeDirectory()
        let inApps = exe.hasPrefix("/Applications/") || exe.hasPrefix(home + "/Applications/")
        return !(inApps && exe.contains(".app/Contents/MacOS/"))
    }

    /// `image` with the band across its lower part, inside its own shape.
    static func mark(_ image: NSImage) -> NSImage {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = source.width, h = source.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(source, in: full)
        ctx.clip(to: full, mask: source)
        let band = CGRect(x: 0, y: CGFloat(h) * 0.12, width: CGFloat(w), height: CGFloat(h) * 0.22)
        ctx.clip(to: band)
        ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.80, blue: 0.08, alpha: 1))
        ctx.fill(band)
        ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.10, blue: 0.10, alpha: 1))
        let stripe = CGFloat(w) / 12
        var x = -band.height
        while x < CGFloat(w) + band.height {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: band.minY))
            ctx.addLine(to: CGPoint(x: x + stripe, y: band.minY))
            ctx.addLine(to: CGPoint(x: x + stripe + band.height, y: band.maxY))
            ctx.addLine(to: CGPoint(x: x + band.height, y: band.maxY))
            ctx.closePath()
            ctx.fillPath()
            x += stripe * 2
        }
        guard let out = ctx.makeImage() else { return image }
        return NSImage(cgImage: out, size: image.size)
    }

    /// Marks the Dock icon for this run when this is a development build. `base` is the icon
    /// to mark (default: the app's own).
    @MainActor static func apply(_ base: NSImage? = nil) {
        guard isDev else { return }
        let icon = base ?? NSImage(named: NSImage.applicationIconName) ?? NSApp.applicationIconImage!
        let sized = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { r in icon.draw(in: r); return true }
        NSApp.applicationIconImage = mark(sized)
    }
}
