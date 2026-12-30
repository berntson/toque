import BrowserCore
import CloudSync
import SwiftUI
import WebKit

// The browser: the page, edge to edge, and one bar at the bottom within reach of the thumb.

struct BrowserScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.accessibilityReduceMotion) private var still
    // The way between the page and the tab view (TabZoom.swift).
    @State private var cards = Cards()
    @State private var grid = false      // the tab view is there, behind the page or alone
    @State private var landed = false    // the page is in its card, which shows a picture of it
    @State private var flying = false    // the page's picture stands in for it
    @State private var at = 0.0
    @State private var card = CGRect.zero
    @State private var fades = false
    @State private var cover: UIImage?   // that picture, which stays until a page loaded again has drawn
    @State private var moving: Task<Void, Never>?
    @State private var screen = CGSize.zero
    @State private var insets = EdgeInsets()

    var body: some View {
        @Bindable var phone = phone
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if grid { TabsScreen(cards: cards, away: landed ? nil : phone.selected) }
            if let t = phone.tab {
                page(t).id(t.id).opacity(landed ? 0 : 1).allowsHitTesting(!grid).accessibilityHidden(grid)
            }
        }
        .onChange(of: phone.screen == .tabs) { _, open in move(toGrid: open) }
        .overlay(alignment: .top) { if let m = phone.message { Note(text: m) } }
        .overlay { if phone.editing { SearchScreen().transition(.opacity) } }
        .animation(.snappy(duration: 0.2), value: phone.editing)
        .sheet(item: Binding { phone.screen == .tabs ? nil : phone.screen } set: { if phone.screen != .tabs || $0 != nil { phone.screen = $0 } }) { s in
            switch s {
            case .tabs: EmptyView()
            case .bookmarks: BookmarksScreen()
            case .history: HistoryScreen()
            case .downloads: DownloadsScreen()
            case .settings: SettingsScreen()
            case .site: SiteScreen()
            }
        }
        .userActivity(NSUserActivityTypeBrowsingWeb, element: phone.isPrivate ? nil : phone.tab?.url) { u, a in
            // Handoff: the page is offered on the Mac.
            if ["http", "https"].contains(u.scheme ?? "") { a.webpageURL = u; a.title = phone.tab?.title }
        }
    }

    @ViewBuilder private func page(_ t: PhoneTab) -> some View {
        ZStack {
            // The page itself never moves: a web view that does loses its place under the clock.
            if t.failure == nil, t.url != nil, let w = t.web { PageView(web: w, away: landed).id(ObjectIdentifier(w)).ignoresSafeArea().opacity(flying ? 0 : 1) }
            if t.failure != nil || t.url == nil {
                Group { if let f = t.failure { FailureView(failure: f, retry: t.reload) } else { StartView() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { if flying { Color(.systemBackground).ignoresSafeArea() } }
                    .modifier(Shrink(at: at, card: card, screen: screen, insets: insets, fades: fades, melts: true))
            } else if flying || cover != nil {
                Color(.systemBackground).overlay(alignment: .top) { if let cover { Image(uiImage: cover).resizable().scaledToFill() } }
                    .modifier(Shrink(at: at, card: card, screen: screen, insets: EdgeInsets(), fades: fades, melts: cover == nil))
                    .ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Bar(tab: t).ignoresSafeArea(.keyboard).opacity(1 - min(1, at * 2)) }
        .ignoresSafeArea(.keyboard)
        .modifier(Questions(tab: t))
    }

    private func move(toGrid: Bool) {
        moving?.cancel()
        moving = Task {
            guard let t = phone.tab else { return }
            if let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
                screen = w.bounds.size
                insets = EdgeInsets(top: w.safeAreaInsets.top, leading: w.safeAreaInsets.left, bottom: 0, trailing: 0)
            }
            if toGrid, !flying {
                // The picture first, over the page: what is laid out behind it can shift the page for a moment.
                if t.failure == nil { t.snap() }
                cover = t.url == nil ? nil : t.picture
                flying = true
            }
            if toGrid { grid = true }
            // The card must be laid out, and scrolled to, before the page can go there.
            var f = cards.frames[t.id]
            for i in 0..<10 where toGrid || f == nil {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
                let now = cards.frames[t.id]
                if i > 1, now != nil, now == f { break }
                f = now
            }
            card = f ?? .zero
            fades = still || f == nil
            cover = t.url == nil ? nil : t.picture
            flying = true
            landed = false
            // One frame with the picture in place, so that nothing is ever empty.
            try? await Task.sleep(for: .milliseconds(16))
            if Task.isCancelled { return }
            withAnimation(fades ? .easeInOut(duration: 0.2) : toGrid ? .spring(duration: 0.4, bounce: 0.1) : .spring(duration: 0.38, bounce: 0)) { at = toGrid ? 1 : 0 }
            try? await Task.sleep(for: .milliseconds(fades ? 220 : 480))
            if Task.isCancelled { return }
            if toGrid { landed = true; return }
            flying = false; grid = false; cards.frames = [:]
            // The picture goes once the page has something to show, or in any case soon.
            if let w = t.woken, w.timeIntervalSinceNow > -2 {
                for _ in 0..<15 where t.loading && t.progress < 0.6 { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.12)) { cover = nil }
        }
    }
}

struct PageView: UIViewRepresentable {
    let web: WKWebView
    /// Behind the tab view, where VoiceOver must not read it.
    var away = false
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ w: WKWebView, context: Context) { w.isHidden = away }
}

/// A short word from the app, gone by itself.
struct Note: View {
    @Environment(Phone.self) private var phone
    let text: String
    var body: some View {
        Text(text).font(.subheadline).multilineTextAlignment(.center)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 24).padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { phone.message = nil }
            .task(id: text) { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { withAnimation { phone.message = nil } } }
    }
}

struct FailureView: View {
    let failure: (url: URL, text: String), retry: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Can’t Open This Page", systemImage: "wifi.exclamationmark")
        } description: {
            Text(failure.text)
            Text(failure.url.host() ?? "").foregroundStyle(.secondary)
        } actions: { Button("Try Again", action: retry).buttonStyle(.borderedProminent) }
    }
}

// MARK: - The bar

struct Bar: View {
    @Environment(Phone.self) private var phone
    let tab: PhoneTab
    @State private var pulled = 0.0

    var body: some View {
        // No GlassEffectContainer: inside one, a menu's row over the bar never gets its tap.
        Group {
            if tab.small {
                Button { withAnimation(.snappy) { tab.small = false } } label: {
                    Text(tab.site).font(.footnote.weight(.medium)).lineLimit(1).padding(.horizontal, 16).frame(height: 30)
                }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityLabel("Show the bar, \(tab.site)")
            } else {
                HStack(spacing: 8) {
                    if tab.canGoBack || tab.opener != nil {
                        round("Back", "chevron.backward") { if tab.canGoBack { tab.back() } else { phone.close(tab) } }
                            .contextMenu { places(tab.web?.backForwardList.backList.reversed() ?? []) }
                    }
                    address
                    round("Tabs", "square.on.square") { phone.screen = .tabs }
                        .overlay(alignment: .topTrailing) { if tab.isPrivate { Image(systemName: "hand.raised.fill").font(.system(size: 9)).padding(9) } }
                        .contextMenu { newTabs }
                    more
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 4).padding(.top, 8)
        .frame(maxWidth: 560)
    }

    private func round(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 32, height: 32) }
            .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(name)
    }

    private var address: some View {
        HStack(spacing: 0) {
            if tab.url != nil {
                PageMenu(tab: tab)
            } else { Image(systemName: "magnifyingglass").foregroundStyle(.secondary).frame(width: 40) }
            Button { phone.editing = true } label: {
                HStack(spacing: 4) {
                    Text(tab.url == nil ? "Search or enter address" : (tab.notSecure ? "Not Secure — " : "") + (tab.site.isEmpty ? tab.title : tab.site)).lineLimit(1).minimumScaleFactor(tab.notSecure ? 0.7 : 1)
                        .foregroundStyle(tab.url == nil ? .secondary : .primary)
                }
                .frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect)
            }
            .accessibilityLabel(tab.url == nil ? "Search or enter address" : "Address, \(tab.notSecure ? "Not Secure, " : "")\(tab.site)")
            if tab.url != nil {
                Button { if tab.loading { tab.web?.stopLoading() } else { tab.reload() } } label: {
                    Image(systemName: tab.loading ? "xmark" : "arrow.clockwise").font(.system(size: 15, weight: .medium)).frame(width: 40, height: 46).contentShape(.rect)
                }.accessibilityLabel(tab.loading ? "Stop" : "Reload")
            } else { Color.clear.frame(width: 40, height: 1) }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomLeading) {
            if tab.loading { GeometryReader { g in Capsule().fill(.tint).frame(width: g.size.width * tab.progress, height: 2.5).frame(maxHeight: .infinity, alignment: .bottom) }.padding(.horizontal, 20).allowsHitTesting(false) }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .offset(x: pulled)
        // Sideways goes to the next tab; up shows them all.
        .simultaneousGesture(DragGesture(minimumDistance: 20)
            .onChanged { pulled = abs($0.translation.width) > abs($0.translation.height) ? $0.translation.width / 3 : 0 }
            .onEnded { g in
                withAnimation(.snappy) { pulled = 0 }
                if g.translation.height < -40, abs(g.translation.width) < 60 { phone.screen = .tabs }
                else if abs(g.translation.width) > 70 { phone.step(g.translation.width < 0 ? 1 : -1) }
            })
    }

    @ViewBuilder private var newTabs: some View {
        Button("New Tab", systemImage: "plus") { phone.newTab(); phone.editing = true }
        Button("New Private Tab", systemImage: "hand.raised") { phone.newTab(isPrivate: true); phone.editing = true }
        if !phone.closed.isEmpty { Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") { phone.reopen() } }
        Button("Close This Tab", systemImage: "xmark", role: .destructive) { phone.close(tab) }
    }

    @ViewBuilder private func places(_ items: [WKBackForwardListItem]) -> some View {
        ForEach(Array(items.prefix(12).enumerated()), id: \.offset) { _, i in
            Button(i.title.flatMap { $0.isEmpty ? nil : $0 } ?? i.url.absoluteString) { tab.web?.go(to: i) }
        }
    }

    private var more: some View {
        Menu {
            if tab.url != nil {
                Section {
                    Button(phone.isBookmarked(tab) ? "Remove Bookmark" : "Add Bookmark", systemImage: phone.isBookmarked(tab) ? "bookmark.slash" : "bookmark") { phone.toggleBookmark(tab) }
                    Button("Share…", systemImage: "square.and.arrow.up") { tab.url.map { Share.show([$0]) } }
                    SendButtons(tab: tab)
                    if tab.canGoForward { Button("Forward", systemImage: "chevron.forward") { tab.web?.goForward() } }
                }
            }
            Section {
                Button("Bookmarks", systemImage: "book") { phone.screen = .bookmarks }
                Button("History", systemImage: "clock") { phone.screen = .history }
                Button("Downloads", systemImage: "arrow.down.circle") { phone.screen = .downloads }
                Button("Settings", systemImage: "gearshape") { phone.screen = .settings }
            }
            Section { newTabs }
        } label: {
            Image(systemName: phone.downloads.active > 0 ? "arrow.down.circle" : "ellipsis").font(.system(size: 17, weight: .medium)).frame(width: 32, height: 32)
        }
        .menuOrder(.fixed)
        .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("More")
    }
}

/// "Send to MacBook": the page opens there in a new tab. One for each of the user's other devices.
struct SendButtons: View {
    @Environment(Phone.self) private var phone
    let tab: PhoneTab
    var body: some View {
        let _ = phone.changes
        ForEach(Syncer.shared.devices, id: \.id) { d in Button("Send to \(d.name)", systemImage: d.symbol) { phone.send(tab, to: d) } }
    }
}
extension Sync.Device { var symbol: String { kind == "mac" ? "laptopcomputer" : kind } }

/// What can be done to this page.
struct PageMenu: View {
    @Environment(Phone.self) private var phone
    let tab: PhoneTab

    var body: some View {
        let _ = phone.changes
        let host = tab.host ?? "", dark = phone.content.darkOn(tab), block = phone.content.blockingOn(host, tab)
        let desktop = phone.site(host, "version", in: tab) as? String == "desktop"
        Menu {
            Section {
                Button(tab.reader ? "Hide Reader" : "Show Reader", systemImage: "doc.plaintext") { tab.toggleReader() }
                Button("Find on Page", systemImage: "magnifyingglass") { tab.web?.findInteraction?.presentFindNavigator(showingReplace: false) }
            }
            ControlGroup {
                Button("Smaller", systemImage: "textformat.size.smaller") { tab.zoom(by: -10) }
                Button("\(tab.zoomLevel)%") { tab.zoom(by: 0) }
                Button("Larger", systemImage: "textformat.size.larger") { tab.zoom(by: 10) }
            }
            .menuActionDismissBehavior(.disabled)
            Section {
                Button(dark ? "Show Light Page" : "Show Dark Page", systemImage: dark ? "sun.max" : "moon") { set("dark", dark ? "off" : "on"); tab.web?.setNeedsDisplay() }
                Button("\(block ? "Turn Off" : "Turn On") Blocking", systemImage: block ? "shield.slash" : "shield") {
                    let to = !block
                    set("block", to == Settings.bool("blocking.enabled") ? nil : to ? "on" : "off"); tab.reload()
                }
                Button("Show \(desktop ? "Mobile" : "Desktop") Version", systemImage: desktop ? "iphone" : "desktopcomputer") { set("version", desktop ? nil : "desktop"); tab.reload() }
            }
            Button("Site Settings…", systemImage: "slider.horizontal.3") { phone.screen = .site }
        } label: {
            Image(systemName: tab.reader ? "doc.plaintext.fill" : block ? "shield.lefthalf.filled" : "shield.slash").font(.system(size: 15)).frame(width: 40, height: 46).contentShape(.rect)
        }
        .menuOrder(.fixed).accessibilityLabel("Page Menu")
    }

    private func set(_ k: String, _ v: String?) { phone.setSite(tab, k, v) }
}

// MARK: - Questions from pages

struct Questions: ViewModifier {
    @Bindable var tab: PhoneTab
    @State private var text = ""
    @State private var password = ""

    func body(content: Content) -> some View {
        let q = tab.question
        content.alert(title(q), isPresented: Binding(get: { tab.question != nil }, set: { _ in }), presenting: q) { q in
            switch q.kind {
            case .alert: Button("Close") { end(q, "") }
            case .confirm: Button("Cancel", role: .cancel) { end(q, nil) }; Button("OK") { end(q, "") }
            case .prompt: TextField("", text: $text); Button("Cancel", role: .cancel) { end(q, nil) }; Button("OK") { end(q, text) }
            case .login:
                TextField("Name", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password)
                Button("Cancel", role: .cancel) { end(q, nil) }; Button("Sign In") { end(q, text) }
            case .app: Button("Cancel", role: .cancel) { end(q, nil) }; Button("Open") { end(q, "") }
            }
        } message: { Text($0.text) }
        .onChange(of: q?.id) { password = ""; if case .prompt(let d)? = q?.kind { text = d } else { text = "" } }
    }

    private func title(_ q: PhoneTab.Question?) -> String {
        guard let q else { return "" }
        if case .app(let u) = q.kind { return "Open “\(u.scheme ?? "")” Link?" }
        return q.from
    }

    private func end(_ q: PhoneTab.Question, _ a: String?) { tab.question = nil; q.answer(a, password) }
}
