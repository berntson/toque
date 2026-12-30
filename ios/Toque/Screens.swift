import BrowserCore
import CloudSync
import QuickLook
import SwiftUI

// The start page, and the sheets: tabs, bookmarks, history, downloads.

struct StartView: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        let _ = phone.changes
        let marks = ((try? phone.store.bookmarks()) ?? []).prefix(8)
        let recent = phone.isPrivate ? [] : recentPages()
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                TimelineView(.everyMinute) { c in
                    VStack(spacing: 6) {
                        Text(c.date, format: .dateTime.hour().minute()).font(.system(size: 76, weight: .thin)).monospacedDigit()
                        Text(phone.isPrivate ? "Private: nothing here is kept" : greeting(c.date)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                }.padding(.top, 48)
                if !marks.isEmpty, !phone.isPrivate {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 18) {
                        ForEach(Array(marks.enumerated()), id: \.offset) { _, b in tile(b) }
                    }
                }
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Recently Visited").font(.headline).padding(.bottom, 8)
                        ForEach(recent, id: \.url) { r in
                            Button { URL(string: r.url).map(phone.go) } label: { PageRow(title: r.title, url: r.url) }.buttonStyle(.plain).padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
            }.padding(.horizontal, 24)
        }
    }

    private func greeting(_ d: Date) -> String {
        let h = Calendar.current.component(.hour, from: d), name = Settings.string("start.name")
        return (h < 5 ? "Good night" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening") + (name.isEmpty ? "" : ", \(name)")
    }

    private func recentPages() -> [(url: String, title: String)] {
        var seen = Set<String>()
        return ((try? phone.store.history(limit: 60)) ?? []).compactMap { r in
            guard let u = r["url"] as? String, let t = r["title"] as? String, !t.isEmpty, !Store.isSearchPage(u), seen.insert(hostOf(u)).inserted else { return nil }
            return (u, t)
        }.prefix(6).map { $0 }
    }

    private func tile(_ b: [String: Any]) -> some View {
        let url = b["url"] as? String ?? "", host = Store.siteHost(hostOf(url)), title = b["title"] as? String ?? host
        return Button { URL(string: url).map(phone.go) } label: {
            VStack(spacing: 7) {
                SiteIcon(host: host, name: title, size: 58)
                Text(title).font(.caption).lineLimit(1)
            }
        }.buttonStyle(.plain)
    }
}

enum Mark {
    /// The same colour for a site each time.
    static func colour(_ host: String) -> Color {
        [Color.red, .orange, .green, .teal, .blue, .indigo, .purple, .pink, .brown][Int(host.utf8.reduce(UInt32(5381)) { ($0 &* 33) &+ UInt32($1) } % 9)]
    }
}

struct PageRow: View {
    let title: String, url: String
    var body: some View {
        HStack(spacing: 12) {
            let host = Store.siteHost(hostOf(url))
            SiteIcon(host: host, name: title, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? url : title).lineLimit(1)
                Text(host).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.contentShape(.rect)
    }
}

// MARK: - Tabs

struct TabsScreen: View {
    @Environment(Phone.self) private var phone
    let cards: Cards
    /// The tab whose page is between here and the whole screen.
    let away: UUID?
    @State private var showsPrivate = Phone.shared.isPrivate
    @State private var place = Phone.shared.selected.map { ScrollPosition(id: $0, anchor: .center) } ?? ScrollPosition(idType: UUID.self)
    @State private var query = ""

    var body: some View {
        let tabs = phone.tabs.filter { $0.isPrivate == showsPrivate && (query.isEmpty || ($0.title + " " + ($0.url?.absoluteString ?? "")).localizedCaseInsensitiveContains(query)) }
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                    ForEach(tabs) { t in card(t) }
                }.scrollTargetLayout().padding(16).animation(.snappy, value: tabs.map(\.id))
                if !showsPrivate { elsewhere }
            }.scrollPosition($place, anchor: .center)
            .overlay { if tabs.isEmpty { ContentUnavailableView(showsPrivate ? "No Private Tabs" : "No Tabs", systemImage: showsPrivate ? "hand.raised" : "square.on.square", description: showsPrivate ? Text("Pages here leave no history, and their cookies go with the last private tab.") : nil) } }
            .searchable(text: $query, prompt: "Search Tabs")
            .navigationTitle(showsPrivate ? "Private" : "\(tabs.count) Tab\(tabs.count == 1 ? "" : "s")").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("More", systemImage: "ellipsis") {
                        if !phone.closed.isEmpty { Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") { phone.reopen(); done() } }
                        Button("Close All \(tabs.count) Tabs", systemImage: "xmark", role: .destructive) { phone.closeAll(isPrivate: showsPrivate) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { done() } }
                ToolbarItem(placement: .bottomBar) {
                    Button(showsPrivate ? "Show Other Tabs" : "Show Private Tabs", systemImage: showsPrivate ? "hand.raised.fill" : "hand.raised") { withAnimation { showsPrivate.toggle() } }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { Button("New Tab", systemImage: "plus") { phone.newTab(isPrivate: showsPrivate); done(); phone.editing = true } }
            }
        }
    }

    private func done() { phone.screen = nil }

    /// The tabs open on the user's other devices, below the ones here.
    @ViewBuilder private var elsewhere: some View {
        let _ = phone.changes
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Syncer.shared.devices, id: \.id) { d in
                let open = d.tabs.enumerated().filter { query.isEmpty || ($0.element.title + " " + $0.element.url).localizedCaseInsensitiveContains(query) }
                if !open.isEmpty {
                    Label(d.name, systemImage: d.symbol).font(.headline).padding(.top, 20).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                    ForEach(open, id: \.offset) { _, t in
                        Button { URL(string: t.url).map { _ = phone.newTab($0) }; done() } label: { PageRow(title: t.title, url: t.url).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }.padding(.horizontal, 16).padding(.bottom, 24)
    }

    private func card(_ t: PhoneTab) -> some View {
        Button { phone.show(t); done() } label: {
            VStack(spacing: 8) {
                Color(.secondarySystemBackground).aspectRatio(0.72, contentMode: .fit)
                    .overlay(alignment: .top) {
                        if let p = t.picture { Image(uiImage: p).resizable().scaledToFill() }
                        else { Image(systemName: t.url == nil ? "star" : "globe").font(.largeTitle).foregroundStyle(.tertiary).frame(maxHeight: .infinity) }
                    }
                    .clipShape(.rect(cornerRadius: 18))
                    .opacity(t.id == away && t.url != nil ? 0 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cards.frames[t.id] = $0 }
                    .onDisappear { cards.frames[t.id] = nil }
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(t.id == phone.selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: t.id == phone.selected ? 3 : 0.5) }
                Text(t.url == nil ? "Start Page" : t.title.isEmpty ? t.site : t.title).font(.footnote.weight(.medium)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { phone.close(t) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30).glassEffect(.regular.interactive(), in: .circle).frame(width: 44, height: 44).contentShape(.rect) }
                .buttonStyle(.plain).accessibilityLabel("Close \(t.title)")
        }
        .contextMenu {
            if let u = t.url {
                Button("Share…", systemImage: "square.and.arrow.up") { Share.show([u]) }
                Button("Duplicate", systemImage: "plus.square.on.square") { phone.newTab(u, isPrivate: t.isPrivate, select: false, after: t) }
            }
            Button("Close Tab", systemImage: "xmark", role: .destructive) { phone.close(t) }
            Button("Close Other Tabs", systemImage: "xmark.square", role: .destructive) { for o in phone.tabs where o !== t && o.isPrivate == t.isPrivate { phone.close(o) } }
        }
    }
}

// MARK: - Bookmarks

struct BookmarksScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var edited: Edited?
    struct Edited: Identifiable { let id: Int }

    var body: some View {
        let _ = phone.changes
        let all = (try? phone.store.bookmarks(query: query)) ?? []
        let folders = Dictionary(grouping: all) { $0["folder"] as? String ?? "" }
        NavigationStack {
            List {
                ForEach(folders.keys.sorted(), id: \.self) { f in
                    Section(f) {
                        ForEach(folders[f]!.map { Mark(row: $0) }) { m in
                            Button { URL(string: m.url).map(phone.go); dismiss() } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    PageRow(title: m.title, url: m.url)
                                    if !m.about.isEmpty { Text(m.about).font(.footnote).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 40) }
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { _ = try? phone.store.removeBookmark(id: m.id); phone.changes += 1 } }
                            .swipeActions(edge: .leading) { Button("Edit", systemImage: "pencil") { edited = Edited(id: m.id) } }
                            .contextMenu {
                                Button("Open in New Tab", systemImage: "plus.square.on.square") { URL(string: m.url).map { phone.newTab($0) }; dismiss() }
                                Button("Edit…", systemImage: "pencil") { edited = Edited(id: m.id) }
                                Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.string = m.url }
                            }
                        }
                    }
                }
            }
            .overlay { if all.isEmpty { if query.isEmpty { ContentUnavailableView("No Bookmarks", systemImage: "book", description: Text("Add one from the … menu, or bring in your Mac’s in Settings.")) } else { ContentUnavailableView.search(text: query) } } }
            .searchable(text: $query, prompt: "Titles, Notes, Tags")
            .navigationTitle("Bookmarks")
            .toolbar { DefaultToolbarItem(kind: .search, placement: .bottomBar); ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .sheet(item: $edited) { BookmarkEditor(id: $0.id) }
        }
    }

    struct Mark: Identifiable {
        let id: Int, title: String, url: String, about: String
        init(row r: [String: Any]) {
            id = r["id"] as? Int ?? 0; title = r["title"] as? String ?? ""; url = r["url"] as? String ?? ""
            let note = r["note"] as? String ?? "", tags = (r["tags"] as? [String] ?? []).map { "#" + $0 }.joined(separator: " ")
            about = [note.isEmpty ? r["summary"] as? String ?? "" : note, tags].filter { !$0.isEmpty }.joined(separator: "  ")
        }
    }
}

struct BookmarkEditor: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    let id: Int
    @State private var title = ""
    @State private var folder = ""
    @State private var tags = ""
    @State private var note = ""
    @State private var before: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("Folder", text: $folder)
                TextField("Tags, separated by commas", text: $tags).textInputAutocapitalization(.never)
                Section("Note") { TextField("Note", text: $note, axis: .vertical).lineLimit(3...10) }
            }
            .navigationTitle("Edit Bookmark").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark", action: save) }
            }
        }
        .onAppear {
            guard let b = try? phone.store.bookmark(id: id) else { return }
            title = b["title"] as? String ?? ""; folder = b["folder"] as? String ?? ""; note = b["note"] as? String ?? ""
            before = b["tags"] as? [String] ?? []; tags = before.joined(separator: ", ")
        }
    }

    private func save() {
        let now = Store.tagList(tags)
        _ = try? phone.store.editBookmark(id: id, title: title, folder: folder, note: note)
        try? phone.store.tagBookmark(id: id, add: now.filter { !before.contains($0) }, remove: before.filter { !now.contains($0) }, actor: Person.id)
        phone.changes += 1
        dismiss()
    }
}

// MARK: - History

struct HistoryScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var clearing = false

    struct Visit: Identifiable { let id: Int, url: String, title: String, at: Date }

    var body: some View {
        let _ = phone.changes
        let rows = ((try? phone.store.history(query: query, limit: 500)) ?? []).map {
            Visit(id: $0["id"] as? Int ?? 0, url: $0["url"] as? String ?? "", title: $0["title"] as? String ?? "", at: Date(timeIntervalSince1970: $0["at"] as? Double ?? 0))
        }
        let days = Dictionary(grouping: rows) { Calendar.current.startOfDay(for: $0.at) }
        NavigationStack {
            List {
                ForEach(days.keys.sorted(by: >), id: \.self) { d in
                    Section(d.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                        ForEach(days[d]!) { v in
                            Button { URL(string: v.url).map(phone.go); dismiss() } label: {
                                HStack { PageRow(title: v.title, url: v.url); Text(v.at, format: .dateTime.hour().minute()).font(.footnote).foregroundStyle(.secondary) }
                            }
                            .buttonStyle(.plain)
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { _ = try? phone.store.forgetHistory(url: v.url, apply: true); phone.changes += 1 } }
                        }
                    }
                }
            }
            .overlay { if rows.isEmpty { if query.isEmpty { ContentUnavailableView("No History", systemImage: "clock") } else { ContentUnavailableView.search(text: query) } } }
            .searchable(text: $query, prompt: "Search History")
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Clear…") { clearing = true }.disabled(rows.isEmpty) }
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
            .confirmationDialog("Clear history from", isPresented: $clearing, titleVisibility: .visible) {
                Button("The Last Hour", role: .destructive) { clear(1) }
                Button("Today", role: .destructive) { clear(Date().timeIntervalSince(Calendar.current.startOfDay(for: Date())) / 3600) }
                Button("All Time", role: .destructive) { clear(nil) }
            }
        }
    }

    private func clear(_ hours: Double?) {
        _ = try? phone.store.forgetHistory(sinceHours: hours, all: hours == nil, apply: true)
        if hours == nil { Icons.shared.forget() }
        phone.changes += 1
    }
}

// MARK: - Downloads

struct DownloadsScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var shown: URL?

    var body: some View {
        let running = phone.downloads.items.filter { $0.state == "active" }
        let files = ((try? FileManager.default.contentsOfDirectory(at: Downloads.folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles)) ?? [])
            .filter { f in !running.contains { $0.file.lastPathComponent == f.lastPathComponent } }
            .map { ($0, try? $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])) }.sorted { ($0.1?.contentModificationDate ?? .distantPast) > ($1.1?.contentModificationDate ?? .distantPast) }
        NavigationStack {
            List {
                ForEach(running) { d in
                    HStack { VStack(alignment: .leading) { Text(d.name).lineLimit(1); ProgressView(d.progress).labelsHidden() }; Button("Cancel", systemImage: "xmark.circle.fill") { phone.downloads.cancel(d) }.labelStyle(.iconOnly).foregroundStyle(.secondary) }
                }
                ForEach(files, id: \.0) { f, v in
                    Button { shown = f } label: {
                        VStack(alignment: .leading) { Text(f.lastPathComponent).lineLimit(1); Text("\((v?.fileSize ?? 0).formatted(.byteCount(style: .file))) · \((v?.contentModificationDate ?? Date()).formatted(.relative(presentation: .named)))").font(.footnote).foregroundStyle(.secondary) }
                    }.foregroundStyle(.primary)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { try? FileManager.default.removeItem(at: f); phone.changes += 1 }
                        Button("Share", systemImage: "square.and.arrow.up") { Share.show([f]) }
                    }
                }
            }
            .overlay { if running.isEmpty, files.isEmpty { ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle", description: Text("Downloads are kept in Files, under On My iPhone › Toque.")) } }
            .navigationTitle("Downloads").id(phone.changes)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .quickLookPreview($shown)
        }
    }
}
