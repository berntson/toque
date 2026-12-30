import Foundation

// A service the user has asked to be told which pages they open (an accountability partner's, say). Toque has none of
// its own: a bolt-on may set `PageReports.reporter`, and both apps then hand it each page as it finishes loading,
// and list it in the Extensions section of Settings, the one place it is set up and switched.

public struct PageVisit: Sendable {
    public var url: String
    public var title: String
    public var isPrivate: Bool
    public init(url: String, title: String, isPrivate: Bool) { self.url = url; self.title = title; self.isPrivate = isPrivate }
}

@MainActor
public protocol PageReporter: AnyObject {
    /// The service's name, for the Extensions section of Settings.
    var name: String { get }
    /// What it is told, in a few words: "Every page you open".
    var sees: String { get }
    /// Whether the user has set it up. Only then is there anything to switch.
    var isConnected: Bool { get }
    /// The user's switch. Off, it is handed nothing.
    var isOn: Bool { get set }
    /// "Connected", "Not Connected", "Last Report Failed".
    var status: String { get }
    /// A page the user opened has loaded. `picture` draws what shows of it, if the service wants one.
    func visited(_ v: PageVisit, picture: @escaping @MainActor () async -> Data?)
    /// Shows the service's own sheet, over Settings: connecting, and its account page.
    func open()
}

@MainActor
public enum PageReports {
    public static var reporter: PageReporter?
    /// Called by the reporter when its status changes, so Settings shows it.
    public static var changed: () -> Void = {}

    /// Websites only: not Toque's own pages, files, or servers on this machine.
    /// `now`: the page's address and title when asked. WebKit often gives the title just after the page has loaded, so it is waited for, a second at most.
    public static func visited(_ url: URL?, isPrivate: Bool, now: @escaping @MainActor () -> (URL?, String?), picture: @escaping @MainActor () async -> Data?) {
        guard let reporter, reporter.isOn, let url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host()?.lowercased(),
              !["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) || Paths.isScratch else { return }
        Task {
            var title = ""
            for i in 0..<10 {
                if i > 0 { try? await Task.sleep(for: .milliseconds(100)) }
                let (at, t) = now()
                guard at == url else { break }   // gone on already: still a page that was opened
                title = t ?? ""
                if !title.isEmpty { break }
            }
            guard reporter.isOn else { return }
            reporter.visited(PageVisit(url: url.absoluteString, title: title, isPrivate: isPrivate), picture: picture)
        }
    }
}
