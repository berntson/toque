import AppKit
import BrowserCore

// Says when a newer Toque can be downloaded (24 December 2026). Only a copy from the download page looks:
// scripts/release.sh writes where that page is into Info.plist (ToqueReleases), and a copy you built
// yourself has no such line. Once a day it asks GitHub for the latest release's number, sending nothing about
// the user, and shows it on the start page and in the app's menu. It downloads and installs nothing.

@MainActor
enum Updates {
    private struct Seen: Codable { var at: Date; var version: String }
    private static var file: URL { Paths.home.appendingPathComponent("update.json") }
    private static var timer: Timer?

    /// "owner/name" on GitHub, in a downloaded copy.
    static var repository: String? {
        if Paths.isScratch, let r = ProcessInfo.processInfo.environment["\(Brand.env)_TEST_RELEASES"] { return r }
        return Bundle.main.infoDictionary?["ToqueReleases"] as? String
    }
    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// The newer version to be had, or nil.
    static var newer: String? {
        guard repository != nil, let v = seen?.version, isNewer(v, than: current) else { return nil }
        return v
    }
    /// The newer version when it is one to tell people of unasked. A third number (0.3.1) is a small
    /// release: only someone who checks hears of it. An urgent fix takes the second number instead.
    static var worthSaying: String? { newer.flatMap { isNewer(main($0), than: main(current)) ? $0 : nil } }
    private static func main(_ v: String) -> String { v.split(separator: ".").prefix(2).joined(separator: ".") }
    private static var seen: Seen? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Seen.self, from: $0) } }

    static func start() {
        guard repository != nil else { return }
        let look = { MainActor.assumeIsolated {
            guard Settings.bool("updates.check"), seen.map({ Date().timeIntervalSince($0.at) > 86400 }) ?? true else { return }
            Task { try? await check() }
        } }
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in look() }
    }

    /// Asks now; the newest version there is.
    @discardableResult
    static func check() async throws -> String {
        guard let repository else { throw CoreError("this copy was built from the code, so it does not look for downloads; `git pull` and build again") }
        let base = repository.hasPrefix("http://localhost:") ? repository : "https://api.github.com/repos/\(repository)/releases/latest"
        guard let url = URL(string: base) else { throw CoreError("no address to ask") }
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 15
        var ask = URLRequest(url: url)
        ask.setValue(Brand.name, forHTTPHeaderField: "User-Agent")   // GitHub wants one; without the version or the Mac's
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: ask), (response as? HTTPURLResponse)?.statusCode == 200,
              let tag = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["tag_name"] as? String, let version = number(tag) else {
            throw CoreError("GitHub did not say which version is the latest")
        }
        try JSONEncoder().encode(Seen(at: Date(), version: version)).write(to: file, options: .atomic)
        Browser.shared.changed(["update"])
        return version
    }

    /// Opens the download page: always the repository's own, whatever the answer held.
    static func open(beside t: Tab?) {
        guard let repository, let url = URL(string: "https://github.com/\(repository)/releases/latest") else { return }
        if let t { Browser.shared.newTab(url: url, beside: t, select: true) } else { Browser.shared.newWindow(url: url, show: true) }
    }

    /// "v0.4" or "0.4.1" as "0.4", "0.4.1"; anything else is no version.
    static func number(_ tag: String) -> String? {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return v.wholeMatch(of: #/\d{1,4}(\.\d{1,4}){1,2}/#) == nil ? nil : v
    }
    static func isNewer(_ a: String, than b: String) -> Bool {
        let (x, y) = (a, b), p = x.split(separator: ".").map { Int($0) ?? 0 }, q = y.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(p.count, q.count) {
            let l = i < p.count ? p[i] : 0, r = i < q.count ? q[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
