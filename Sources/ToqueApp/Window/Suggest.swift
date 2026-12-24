import AppKit
import BrowserCore
import SwiftUI

// Address-bar suggestions: a panel under the field listing the top hit, the search engine's
// suggestions, then bookmarks and history (by frecency), as Safari 26 does; the local part is the
// list `toque suggest TEXT` prints. Up/down choose, Return opens, Esc closes.

@MainActor
final class SuggestController: NSObject, NSTextFieldDelegate {
    private let field: AddressField
    private weak var tab: Tab?
    private let panel: NSPanel
    private let list = SuggestList()
    private let host: NSHostingView<SuggestPanel>
    private var rows: [[String: Any]] { list.rows }
    private var typed = ""
    /// The engine's last suggestions and the text they were for, kept while newer ones load.
    private var engineHits: [String] = []
    private var engineFor = ""
    private var fetch: Task<Void, Never>?
    /// True while there are suggestions for what was typed (drawn under the field when the window is on screen).
    private var active = false
    var shownRows: [[String: Any]] { active ? rows : [] }

    init(field: AddressField, tab: Tab) {
        self.field = field
        self.tab = tab
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        host = NSHostingView(rootView: SuggestPanel(list: list))
        super.init()
        field.delegate = self
        list.pick = { [weak self] i in
            guard let self else { return }
            self.list.selected = i
            _ = self.acceptSelection()
        }

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Safari's rounded panel: the menu material, a hairline edge, 18-point corners.
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = SuggestPanel.radius
        box.layer?.cornerCurve = .continuous
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 0.5
        box.layer?.borderColor = NSColor.separatorColor.cgColor
        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        box.addSubview(effect)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        panel.contentView = box
        effect.frame = box.bounds
        host.frame = box.bounds
    }

    // MARK: Field events

    func controlTextDidChange(_ note: Notification) {
        let shorter = field.stringValue.count < typed.count
        typed = field.stringValue
        update()
        complete(afterDeleting: shorter)
        if !shorter { warm() }
    }

    /// Opens a connection to the top hit's site while the user is still typing, as Safari does, so
    /// Return skips the lookup and the handshakes. Only a site already visited, over https, and never
    /// from a private window; nothing is asked of it. Private WebKit, so only where it is there.
    private func warm() {
        guard active, let tab, !tab.isPrivate, let top = rows.first, top["top"] as? Bool == true, (top["visited"] as? Double ?? 0) > 0,
              let url = (top["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https", let host = url.host(),
              Date().timeIntervalSince(Self.warmed[host] ?? .distantPast) > 30, host != tab.webView.url?.host() else { return }
        let sel = NSSelectorFromString("_preconnectToServer:")
        guard tab.webView.responds(to: sel), let root = URL(string: "https://\(host)/") else { return }
        Self.warmed[host] = Date()
        tab.webView.perform(sel, with: root)
    }
    private static var warmed: [String: Date] = [:]

    /// The grey completion after the caret, as Safari draws it: the top hit's site name, then its
    /// title. Not after deleting (you are taking letters away), nor when the arrows move.
    private func complete(afterDeleting: Bool) {
        let box = field.superview as? AddressBox
        guard !afterDeleting, active, let top = rows.first, top["top"] as? Bool == true,
              let url = (top["url"] as? String).flatMap(URL.init(string:)),
              let editor = field.currentEditor(), editor.selectedRange.location == (typed as NSString).length
        else { box?.hideCompletion(); return }
        let host = Tab.display(for: url)
        let title = (top["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let tail = title.map { " — " + $0 } ?? ""
        if host.lowercased().hasPrefix(typed.lowercased()) {
            box?.showCompletion(typed: typed, rest: String(host.dropFirst(typed.count)) + tail)
        } else {
            box?.showCompletion(typed: typed, rest: " — " + host + tail)
        }
    }

    func controlTextDidEndEditing(_ note: Notification) { hide() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1); return active
        case #selector(NSResponder.moveUp(_:)): move(-1); return active
        // Return: open the chosen row here, before the field ends editing and the list closes
        // (the field's own action would then find nothing chosen and search).
        case #selector(NSResponder.insertNewline(_:)): return acceptSelection()
        // Tab after a site with a search box of its own (the top hit says so): start its search,
        // as Chrome's Tab to search does (hopper#482).
        case #selector(NSResponder.insertTab(_:)):
            guard active, !typed.contains(" "), let top = rows.first, top["top"] as? Bool == true, let site = top["site"] as? String else { return false }
            field.stringValue = site + " "
            typed = field.stringValue
            (field.superview as? AddressBox)?.hideCompletion()
            if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (typed as NSString).length, length: 0) }
            update()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if panel.isVisible { hide(); field.stringValue = typed; return true }
            if let t = tab {
                field.stringValue = t.isStartPage ? "" : (t.webView.url?.absoluteString ?? "")
                if t.openBox != nil { t.closeOpenBox() } else { t.window.makeFirstResponder(t.webView) }
            }
            return true
        default: return false
        }
    }

    private func move(_ d: Int) {
        guard active, !rows.isEmpty else { return }
        let next = max(-1, min(rows.count - 1, list.selected + d))
        list.selected = next
        (field.superview as? AddressBox)?.hideCompletion()
        if next < 0 { field.stringValue = typed; return }
        switch rows[next]["kind"] as? String {
        case "search": field.stringValue = typed
        case "suggestion": field.stringValue = rows[next]["title"] as? String ?? typed
        default: field.stringValue = rows[next]["url"] as? String ?? ""
        }
        field.currentEditor()?.selectAll(nil)
    }

    /// Return was pressed: open the chosen row (the first one unless the arrows moved).
    func acceptSelection() -> Bool {
        defer { hide() }
        let i = list.selected
        guard active, i >= 0, i < rows.count,
              let url = (rows[i]["url"] as? String).flatMap(URL.init(string:)) else { return false }
        // Claude never brings a tab of the user's forward: it opens the address in its own.
        if tab?.currentDriver != "claude", rows[i]["kind"] as? String == "tab", let id = rows[i]["tab"] as? Int, let other = Browser.shared.tabs[id], let t = tab {
            // Switch to that tab; this one goes back to showing its own page.
            field.stringValue = t.isStartPage ? "" : (t.webView.url?.absoluteString ?? "")
            if t.openBox != nil { t.closeOpenBox() } else { t.window.makeFirstResponder(t.webView) }
            Browser.shared.reveal(other)
            return true
        }
        tab?.navigateFromAddress(url)
        return true
    }

    // MARK: Panel

    private func update() {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, tab != nil else { hide(); return }
        let local = withTabs((try? CoreCommands.run("suggest", Args(positional: [text]), store: Browser.shared.store).json as? [[String: Any]]) ?? [], text)
        // The engine's suggestions for an earlier, shorter text stay while they still fit.
        let kept = text.lowercased().hasPrefix(engineFor.lowercased()) ? engineHits.filter { $0.lowercased().hasPrefix(text.lowercased()) } : []
        show(local, kept, for: text)
        guard active, Settings.keywordSearch(text) == nil else { return }
        ask(text, local: local)
    }

    /// Lays the rows out in Safari's groups (top hit and tabs; the engine's suggestions after the
    /// search row; bookmarks and history) and shows the panel under the field.
    private func show(_ local: [[String: Any]], _ hits: [String], for text: String) {
        let engine = Settings.suggestionsURL(text)?.1
        var lead: [[String: Any]] = [], search: [[String: Any]] = [], rest: [[String: Any]] = []
        for r in local {
            switch r["kind"] as? String {
            case "search": search.append(r)
            case "bookmark", "history": r["top"] as? Bool == true ? lead.append(r) : rest.append(r)
            default: lead.append(r)
            }
        }
        let said = Set(search.compactMap { ($0["title"] as? String)?.lowercased() })
        for h in hits.prefix(6) where !said.contains(h.lowercased()) {
            if let u = Settings.searchURL(h) { search.append(["kind": "suggestion", "title": h, "url": u.absoluteString]) }
        }
        list.rows = []
        list.groups = [(nil, lead.count), (engine.map { "\($0) Suggestions" } ?? "Search", search.count), ("Bookmarks and History", rest.count)]
        list.rows = lead + search + rest
        list.typed = text
        guard !list.rows.isEmpty else { hide(); return }
        active = true
        // Return opens the top hit, or the site typed, or searches: Safari's way. An open tab that
        // happens to match is offered, never what Return does.
        list.selected = lead.firstIndex { $0["top"] as? Bool == true || $0["kind"] as? String == "go" } ?? (search.isEmpty ? 0 : lead.count)
        guard let t = tab else { return }
        let anchor: NSView = (field.superview as? AddressBox) ?? field
        // The window the box is really in: in full screen macOS moves the toolbar into a window
        // of its own, so the tab's window would put the list at the bottom of the screen.
        let window = anchor.window ?? t.window
        let screenRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let width = max(screenRect.width + 160, 520)
        let height = SuggestPanel.height(list)
        panel.setFrame(NSRect(x: screenRect.midX - width / 2, y: screenRect.minY - height - 7, width: width, height: height), display: true)
        guard t.window.isShown else { return }
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    /// The panel's content and where it sits, in screen coordinates, while there are suggestions
    /// (`shot --toolbar` draws it into the window's picture, hidden windows too).
    var drawing: (NSView, NSRect)? { active ? panel.contentView.map { ($0, panel.frame) } : nil }

    /// Waits for the engine's suggestions for what is typed now, if they are on their way.
    func settled() async { await fetch?.value }

    /// Asks the search engine what it would suggest (after a short pause, so fast typing asks once).
    private func ask(_ text: String, local: [[String: Any]]) {
        fetch?.cancel()
        // Never from a private window: what is typed there stays on the Mac.
        guard tab?.isPrivate != true, let (url, _) = Settings.suggestionsURL(text) else { return }
        fetch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let (data, _) = try? await URLSession.plain.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count > 1,
                  let hits = json[1] as? [String], !Task.isCancelled, let self,
                  self.active, self.typed.trimmingCharacters(in: .whitespaces) == text else { return }
            self.engineHits = hits
            self.engineFor = text
            // Keep the chosen row chosen when the new ones push it down.
            let chosen = self.list.selected >= 0 && self.list.selected < self.rows.count ? self.rows[self.list.selected]["url"] as? String : nil
            self.show(local, hits, for: text)
            if let chosen, let i = self.rows.firstIndex(where: { $0["url"] as? String == chosen }) { self.list.selected = i }
        }
    }

    /// The user's open tabs that match (hopper#481): a row for an address already open becomes
    /// "Switch to Tab", and up to three more tabs whose title or address hold every word follow the
    /// first row. Claude's own tabs and private windows are left out.
    private func withTabs(_ found: [[String: Any]], _ text: String) -> [[String: Any]] {
        guard let me = tab else { return found }
        let open = Browser.shared.windows.flatMap { $0 }.filter { $0 !== me && $0.owner == Person.id && !$0.isPrivate && !$0.isStartPage }
        guard !open.isEmpty else { return found }
        var rows = found, used = Set<Int>()
        for i in rows.indices where rows[i]["kind"] as? String != "search" && rows[i]["kind"] as? String != "go" {
            if let u = rows[i]["url"] as? String, let t = open.first(where: { $0.webView.url?.absoluteString == u }), !used.contains(t.id) {
                rows[i]["kind"] = "tab"; rows[i]["tab"] = t.id; used.insert(t.id)
            }
        }
        let words = text.lowercased().split(separator: " ")
        guard text.count >= 2, !words.isEmpty else { return rows }
        let more = open.filter { t in
            !used.contains(t.id) && words.allSatisfy { ((t.webView.title ?? "") + " " + (t.webView.url?.absoluteString ?? "")).lowercased().contains($0) }
        }.prefix(3).map { t -> [String: Any] in ["kind": "tab", "tab": t.id, "title": t.webView.title ?? "", "url": t.webView.url?.absoluteString ?? ""] }
        rows.insert(contentsOf: more, at: min(1, rows.count))
        return rows
    }

    func hide() {
        active = false
        fetch?.cancel()
        (field.superview as? AddressBox)?.hideCompletion()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

/// What the panel shows: the rows in order, how many fall in each group (with its heading), which
/// is chosen, and what was typed (drawn darker in the engine's suggestions).
@Observable @MainActor
final class SuggestList {
    var rows: [[String: Any]] = []
    var groups: [(title: String?, count: Int)] = []
    var selected = -1
    var typed = ""
    var pick: (Int) -> Void = { _ in }
}

/// Safari 26's suggestions panel, measured from its screenshots: 18-point corners; headings in 12
/// point semibold, 16 in; rows 24 points high (38 with a second line), their highlight 8 in with
/// 10-point corners in the accent colour; icons 16, the text 34 in from the highlight's edge.
struct SuggestPanel: View {
    let list: SuggestList
    static let radius: CGFloat = 18
    static let pad: CGFloat = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.sections(list).enumerated()), id: \.offset) { n, section in
                if let title = section.title {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(height: 22)
                        .padding(.leading, 16)
                        .padding(.top, n == 0 ? 1 : 11)
                        .padding(.bottom, 4)
                }
                // SwiftUI may draw a row of the last list once more as a shorter one comes in.
                ForEach(section.range, id: \.self) { i in if i < list.rows.count { row(i) } }
            }
        }
        .padding(.vertical, Self.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The groups that have rows, each with the indices of its rows.
    static func sections(_ list: SuggestList) -> [(title: String?, range: Range<Int>)] {
        var start = 0
        var out: [(String?, Range<Int>)] = []
        for g in list.groups {
            let end = min(start + g.count, list.rows.count)
            if end > start { out.append((g.title, start..<end)) }
            start = end
        }
        return out
    }

    static func height(_ list: SuggestList) -> CGFloat {
        sections(list).enumerated().reduce(pad * 2) { sum, s in
            sum + (s.element.title == nil ? 0 : 22 + 4 + (s.offset == 0 ? 1 : 11))
                + s.element.range.reduce(0) { $0 + (subtitle(list.rows[$1]) == nil ? 24 : 38) }
        }
    }

    /// The second line: the site, and when it was visited, that it is a bookmark or an open tab.
    static func subtitle(_ r: [String: Any]) -> String? {
        let kind = r["kind"] as? String ?? ""
        guard !["search", "suggestion", "go"].contains(kind), let u = (r["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        var parts = [Tab.display(for: u)]
        switch kind {
        case "tab": parts.append("Switch to Tab")
        case "bookmark": parts.append("Bookmark")
        default:
            if let at = r["visited"] as? Double, at > 0, r["top"] as? Bool != true {
                parts.append("Visited " + Self.ago.localizedString(for: Date(timeIntervalSince1970: at), relativeTo: Date()))
            }
        }
        if let site = r["tabSearch"] as? String { parts.append("Tab to search \(site)") }
        return parts.joined(separator: " • ")
    }

    private static let ago: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    @ViewBuilder private func row(_ i: Int) -> some View {
        let r = list.rows[i]
        let on = i == list.selected
        let sub = Self.subtitle(r)
        HStack(spacing: 8) {
            icon(r, on: on).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                title(r, on: on).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                if let sub {
                    Text(sub).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(on ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: sub == nil ? 24 : 38)
        .background { if on { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor) } }
        .contentShape(Rectangle())
        .padding(.horizontal, 8)
        .onTapGesture { list.pick(i) }
    }

    /// A search shows what was typed in the usual colour and the engine's rest of it lighter.
    private func title(_ r: [String: Any], on: Bool) -> Text {
        let kind = r["kind"] as? String ?? ""
        let t = r["title"] as? String ?? ""
        let main: Color = on ? .white : .primary
        if kind == "search" || kind == "suggestion" {
            let typed = list.typed
            if t.lowercased().hasPrefix(typed.lowercased()), t.count > typed.count {
                return Text(String(t.prefix(typed.count))).foregroundColor(main)
                    + Text(String(t.dropFirst(typed.count))).foregroundColor(on ? .white.opacity(0.85) : .secondary)
            }
            return Text(t).foregroundColor(main)
        }
        let shown = t.isEmpty ? (r["url"] as? String ?? "") : t
        return Text(shown).foregroundColor(main)
    }

    @ViewBuilder private func icon(_ r: [String: Any], on: Bool) -> some View {
        let kind = r["kind"] as? String ?? ""
        let host = (r["url"] as? String).flatMap(URL.init(string:))?.host()?.lowercased()
        if !["search", "suggestion"].contains(kind), let host, let image = Favicons.shared.cached(host) {
            Image(nsImage: image).resizable().interpolation(.high).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            let symbol = ["search": "magnifyingglass", "suggestion": "magnifyingglass", "tab": "square.on.square", "bookmark": "star"][kind] ?? "globe"
            Image(systemName: symbol).font(.system(size: 13))
                .foregroundStyle(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
        }
    }
}
