import BrowserCore
import SwiftUI
import WebKit

// Sites' own icons, kept from the pages visited: the picture a page offers for a home screen. A site never
// visited has its first letter, and nothing is ever asked of a server for a page not open.

@MainActor @Observable
final class Icons {
    static let shared = Icons()
    private var known: [String: UIImage?] = [:]
    @ObservationIgnored private let dir = Paths.home.appendingPathComponent("icons")

    func image(_ host: String) -> UIImage? {
        if let i = known[host] { return i }
        let i = UIImage(contentsOfFile: file(host).path)
        Task { known[host] = .some(i) }   // not while a view is being drawn
        return i
    }

    private func file(_ host: String) -> URL { dir.appendingPathComponent(host.replacing(/[^a-z0-9.-]/, with: "_")) }

    /// Keeps the page's icon, once a month for a site.
    func learn(_ web: WKWebView) {
        guard let host = web.url.map({ Store.siteHost($0.host()?.lowercased() ?? "") }), !host.isEmpty else { return }
        let f = file(host)
        if let d = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date, d.timeIntervalSinceNow > -30 * 86400 { return }
        let find = """
        const all = [...document.querySelectorAll('link[rel~="apple-touch-icon"],link[rel="apple-touch-icon-precomposed"]')];
        const best = all.sort((a, b) => (parseInt(b.sizes?.value) || 180) - (parseInt(a.sizes?.value) || 180))[0];
        return best ? best.href : new URL('/apple-touch-icon.png', location).href;
        """
        Task {
            guard let s = try? await web.callAsyncJavaScript(find, contentWorld: .defaultClient) as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? ""),
                  let (d, r) = try? await Self.session.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, d.count < 1_000_000,
                  let i = UIImage(data: d), i.size.width >= 32, let small = await i.byPreparingThumbnail(ofSize: CGSize(width: 180, height: 180)), let png = small.pngData() else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? png.write(to: f)
            known[host] = .some(small)
        }
    }
    @ObservationIgnored private static let session = URLSession(configuration: .ephemeral)

    func forget() { known = [:]; try? FileManager.default.removeItem(at: dir) }
}

/// A site's icon, or its letter on a colour of its own.
struct SiteIcon: View {
    let host: String, name: String, size: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25)
        if let i = Icons.shared.image(host) { Image(uiImage: i).resizable().scaledToFill().frame(width: size, height: size).background(.white).clipShape(shape) }
        else {
            Text((name.isEmpty ? host : name).prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Mark.colour(host).gradient, in: shape)
        }
    }
}
