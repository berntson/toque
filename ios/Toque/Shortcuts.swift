import AppIntents
import BrowserCore

// Siri and Shortcuts. `Run a Toque Command` is the Mac's `toque`, for the commands that need no window,
// so an agent working through Shortcuts has the same words here.

struct OpenPage: AppIntent {
    static let title: LocalizedStringResource = "Open Page"
    static let description = IntentDescription("Opens an address in Toque.")
    static let openAppWhenRun = true
    @Parameter(title: "Address") var url: URL
    @Parameter(title: "Private", default: false) var isPrivate: Bool
    @MainActor func perform() async throws -> some IntentResult {
        if isPrivate { Phone.shared.newTab(url, isPrivate: true) } else { Phone.shared.open(external: url) }
        return .result()
    }
}

struct SearchWeb: AppIntent {
    static let title: LocalizedStringResource = "Search the Web"
    static let description = IntentDescription("Searches with Toque's search engine, or a keyword such as \"w\" first.")
    static let openAppWhenRun = true
    @Parameter(title: "Words", requestValueDialog: "What do you want to look for?") var words: String
    @MainActor func perform() async throws -> some IntentResult {
        if let u = (Settings.keywordSearch(words).flatMap { $0.0.address(for: $0.1) }) ?? Settings.searchURL(words) { Phone.shared.open(external: u) }
        return .result()
    }
}

struct RunCommand: AppIntent {
    static let title: LocalizedStringResource = "Run a Toque Command"
    static let description = IntentDescription("Runs one of the toque commands that need no window (bookmarks, history, site, rules, settings, lists) and gives back what it prints.")
    @Parameter(title: "Command", description: "For example: bookmarks find sleep") var command: String
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await Self.run(command))
    }

    @MainActor static func run(_ command: String) async throws -> String {
        var argv = CommandWords.split(command)
        if argv.first == Brand.cli { argv.removeFirst() }
        guard let (info, rest) = Catalogue.match(argv) else { throw CoreError("no such command: \(command)") }
        guard !info.live else { throw CoreError("\(info.name) drives the Mac's window; it isn't on iPhone") }
        let a = Args(rest), store = Phone.shared.store
        let r = try await Task.detached { let r = try CoreCommands.run(info.name, a, store: store); return a.json ? JSON.string(r.json) : r.text }.value
        if info.writes, CoreCommands.isWrite(info.name, a) {
            let t = CoreCommands.topics(info.name)
            Phone.shared.changed(settings: t.contains("settings"))
            if t.contains("blocking") { Phone.shared.content.convert() }
        }
        return r
    }
}

enum CommandWords {
    /// Words as a shell would split them: quotes and backslashes, nothing more.
    static func split(_ s: String) -> [String] {
        var out: [String] = [], word = "", any = false, quote: Character?, literal = false
        for c in s {
            if literal { word.append(c); literal = false; continue }
            if c == "\\", quote != "'" { literal = true; any = true; continue }
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; any = true; continue }
            if c.isWhitespace { if any || !word.isEmpty { out.append(word) }; word = ""; any = false } else { word.append(c) }
        }
        if any || !word.isEmpty { out.append(word) }
        return out
    }
}

struct ToqueShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchWeb(), phrases: ["Search with \(.applicationName)", "Look something up in \(.applicationName)"], shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenPage(), phrases: ["Open a page in \(.applicationName)"], shortTitle: "Open Page", systemImageName: "globe")
    }
}
