import BrowserCore
import SwiftUI

// Typing an address or a search: the field above the keyboard, and what it might be, best nearest the top.

struct SearchScreen: View {
    @Environment(Phone.self) private var phone
    @State private var text = ""
    @State private var rows: [Row] = []
    @State private var engine: [String] = []
    @FocusState private var focused: Bool

    struct Row: Identifiable { let id: String, title: String, detail: String, symbol: String, act: () -> Void }

    var body: some View {
        List {
            if typed.isEmpty {
                if let u = phone.tab?.url {
                    Section { Button { UIPasteboard.general.url = u; phone.message = "Copied"; phone.editing = false } label: { line("Copy This Address", u.absoluteString, "doc.on.doc") } }
                }
                Section { PasteButton(payloadType: String.self) { s in s.first.map(phone.go) }.labelStyle(.titleAndIcon).buttonBorderShape(.capsule) }.listRowBackground(Color.clear)
            } else {
                Section { ForEach(rows) { r in Button(action: r.act) { line(r.title, r.detail, r.symbol) } } }
                if !engine.isEmpty {
                    Section(engineName) { ForEach(engine, id: \.self) { s in Button { search(s) } label: { line(s, "", "magnifyingglass") } } }
                }
            }
        }
        .listStyle(.insetGrouped).buttonStyle(.plain)
        .scrollDismissesKeyboard(.never)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: phone.isPrivate ? "hand.raised" : "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search or enter address", text: $text)
                        .focused($focused)
                        .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit { phone.go(text) }
                    if !text.isEmpty { Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 16).frame(height: 46).glassEffect(.regular.interactive(), in: .capsule)
                Button { phone.editing = false } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).frame(width: 46, height: 46).contentShape(.circle) }
                    .glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Cancel")
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 8)
        }
        .onAppear {
            if let u = phone.tab?.url?.absoluteString { text = u }
            untouched = text
            focused = true
        }
        // The page's address comes up selected, so typing replaces it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { n in
            guard let f = n.object as? UITextField else { return }
            Task { @MainActor in f.selectedTextRange = f.textRange(from: f.beginningOfDocument, to: f.endOfDocument) }
        }
        .task(id: text) { await look() }
    }

    @State private var untouched = ""
    /// What has been typed: the page's own address, still selected, is nothing yet.
    private var typed: String { text == untouched ? "" : text.trimmingCharacters(in: .whitespaces) }
    private var engineName: String { Settings.suggestionsURL("a")?.1 ?? "" }

    private func line(_ t: String, _ d: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(t).lineLimit(1)
                if !d.isEmpty { Text(d).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 0)
        }.contentShape(.rect)
    }

    private func search(_ s: String) { Settings.searchURL(s).map(phone.go) }

    private func look() async {
        let q = typed
        guard !q.isEmpty else { rows = []; engine = []; return }
        let found = (try? phone.store.suggest(q, limit: 7)) ?? []
        var out: [Row] = [], seen = Set<String>()
        func page(_ r: [String: Any]) {
            guard let raw = r["url"] as? String, let u = URL(string: raw), seen.insert(raw).inserted else { return }
            let title = r["title"] as? String ?? ""
            out.append(Row(id: raw, title: title.isEmpty ? raw : title, detail: raw.replacing(/^https?:\/\/(www\.)?/, with: ""), symbol: r["kind"] as? String == "bookmark" ? "bookmark" : "clock") { phone.go(u) })
        }
        if let (k, words) = Settings.keywordSearch(q) ?? Settings.siteSearch(q) {
            out.append(Row(id: "keyword", title: words, detail: "Search \(k.name)", symbol: "text.magnifyingglass") { k.address(for: words).map(phone.go) })
        } else if let hit = Store.topHit(q, in: found) { page(hit) }
        if let u = Settings.resolve(q), u.absoluteString != Settings.searchURL(q)?.absoluteString, out.first?.id != "keyword", out.isEmpty || u.path().count > 1 {
            out.append(Row(id: "go", title: q, detail: "Go to this address", symbol: "globe") { phone.go(u) })
        }
        out.append(Row(id: "search", title: q, detail: "Search the web", symbol: "magnifyingglass") { search(q) })
        var open = 0
        for t in phone.tabs where open < 2 && t.id != phone.selected && t.isPrivate == phone.isPrivate {
            guard let u = t.url?.absoluteString, (t.title + " " + u).localizedCaseInsensitiveContains(q), seen.insert(u).inserted else { continue }
            open += 1
            out.append(Row(id: t.id.uuidString, title: t.title.isEmpty ? u : t.title, detail: "Switch to this tab", symbol: "square.on.square") { phone.editing = false; phone.show(t) })
        }
        found.forEach(page)
        rows = Array(out.prefix(8))
        // The search engine's own ideas, once the typing pauses; never from a private tab.
        guard !phone.isPrivate, let (u, _) = Settings.suggestionsURL(q) else { engine = []; return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let (d, _) = try? await URLSession(configuration: .ephemeral).data(from: u), !Task.isCancelled,
              let a = try? JSONSerialization.jsonObject(with: d) as? [Any], a.count > 1 else { return }
        engine = Array((a[1] as? [String] ?? []).filter { $0.lowercased() != q.lowercased() }.prefix(5))
    }
}
