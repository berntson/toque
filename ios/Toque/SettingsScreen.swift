import BrowserCore
import CloudSync
import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Settings: the core's own (the same names and defaults as on the Mac), the ones that mean something here.

struct SettingsScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var clearing = false
    @State private var erasing = false
    @State private var sending: CarryFile?

    var body: some View {
        let _ = phone.changes
        NavigationStack {
            Form {
                Section("Blocking") {
                    toggle("Block Ads and Trackers", "blocking.enabled")
                    toggle("Hide Ad Boxes", "blocking.cosmetic")
                    toggle("Hide Cookie Notices", "blocking.annoyances")
                    toggle("Block Paywalls", "blocking.paywalls")
                    LabeledContent("Lists") { Text(phone.content.state).multilineTextAlignment(.trailing) }
                    Button("Update Lists") { phone.content.updateIfOld(force: true) }.disabled(phone.content.working)
                    NavigationLink("Your Rules") { RulesScreen() }
                    NavigationLink("Blocking in Safari") { SafariScreen() }
                }
                Section("Dark Pages") {
                    pick("Dark Pages", "dark.mode", [("system", "With iPhone"), ("on", "Always"), ("off", "Never")])
                    slider("Brightness", "dark.brightness", 50...150)
                    slider("Contrast", "dark.contrast", 50...150)
                    slider("Sepia", "dark.sepia", 0...100)
                }
                Section("Search") {
                    pick("Search With", "search.engine", [("google", "Google"), ("duckduckgo", "DuckDuckGo"), ("kagi", "Kagi"), ("bing", "Bing"), ("ecosia", "Ecosia"), ("startpage", "Startpage")])
                    toggle("Search Engine Suggestions", "search.suggestions")
                }
                Section("Pages") {
                    pick("Videos Play", "autoplay", [("no-sound", "Silently"), ("click", "When Tapped"), ("allow", "By Themselves")])
                    toggle("Remove Tracking from Links", "links.stripTracking")
                    toggle("Skip Redirect Links", "links.skipRedirects")
                    toggle("Prefer Secure Connections", "links.preferHTTPS")
                }
                Section("Toque") {
                    pick("Appearance", "look.appearance", [("system", "With iPhone"), ("light", "Light"), ("dark", "Dark")])
                    toggle("Reopen Tabs at Start", "session.restore")
                    toggle("Summarize New Bookmarks", "bookmarks.summarize")
                    Button("Choose the Default Browser…") { URL(string: UIApplication.openDefaultApplicationsSettingsURLString).map { UIApplication.shared.open($0) } }
                }
                if Sync.isAvailable {
                    Section {
                        Toggle("Sync with iCloud", isOn: Binding { Settings.bool("sync.icloud") } set: { phone.setSyncing($0) })
                        if Settings.bool("sync.icloud") {
                            LabeledContent("Status", value: Syncer.shared.status)
                            ForEach(Syncer.shared.devices, id: \.id) { d in LabeledContent { Text("\(d.tabs.count) Tab\(d.tabs.count == 1 ? "" : "s")") } label: { Label(d.name, systemImage: d.symbol) } }
                            Button("Delete from iCloud…", role: .destructive) { erasing = true }
                        }
                    } header: { Text("Your Other Devices") } footer: {
                        Text("Bookmarks, history, open tabs, blocking rules, and choices about sites and searching, kept the same on your Macs and iPhones through your own iCloud. Never cookies, passwords or private tabs.")
                    }
                }
                if let r = PageReports.reporter {
                    Section("Extensions") {
                        NavigationLink { ExtensionScreen(service: r) } label: { LabeledContent(r.name, value: r.status) }
                    }
                }
                Section {
                    Button("Bring In from Mac…") { picking = true }
                    Button("Send to Mac…") {
                        let f = FileManager.default.temporaryDirectory.appendingPathComponent("From iPhone.toquecarry")
                        if let d = try? Carry.export(phone.store), (try? Data(JSON.string(d).utf8).write(to: f)) != nil { sending = CarryFile(url: f) }
                    }
                } header: { Text("Your Mac’s Toque") } footer: {
                    Text("Bookmarks, blocking rules, and choices about sites and searching. On the Mac, “toque carry export FILE” makes the file; AirDrop it here. Nothing already here is changed.")
                }
                Section {
                    Button("Clear Cookies and Website Data…", role: .destructive) { clearing = true }
                } footer: { Text("Signs you out of every site. History is cleared from History.") }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json, UTType(filenameExtension: "toquecarry") ?? .data, .data]) { if case .success(let u) = $0 { phone.bringIn(u); dismiss() } }
            .sheet(item: $sending) { ShareSheet(items: [$0.url]) }
            .confirmationDialog("Delete what Toque keeps in iCloud?", isPresented: $erasing, titleVisibility: .visible) {
                Button("Delete and Stop Syncing Everywhere", role: .destructive) { Task { do { try await Syncer.shared.erase(); phone.message = "Deleted from iCloud" } catch { phone.message = "\(error)" } } }
            } message: { Text("Bookmarks and history stay on each device.") }
            .confirmationDialog("Clear cookies and website data?", isPresented: $clearing, titleVisibility: .visible) {
                Button("Clear and Sign Out Everywhere", role: .destructive) {
                    Task { await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast); phone.message = "Cleared"; dismiss() }
                }
            }
        }
    }

    struct CarryFile: Identifiable { let url: URL; var id: URL { url } }

    private func toggle(_ name: String, _ key: String) -> some View {
        Toggle(name, isOn: Binding { Settings.bool(key) } set: { phone.set(key, $0 ? "true" : "false") })
    }
    private func pick(_ name: String, _ key: String, _ choices: [(String, String)]) -> some View {
        Picker(name, selection: Binding { Settings.string(key) } set: { phone.set(key, $0) }) { ForEach(choices, id: \.0) { Text($0.1).tag($0.0) } }
    }
    private func slider(_ name: String, _ key: String, _ range: ClosedRange<Double>) -> some View { SettingSlider(name: name, key: key, range: range) }
}

/// The service the user connects Toque to, if this copy has one: its switch, what it sees, and its own page.
struct ExtensionScreen: View {
    let service: PageReporter
    var body: some View {
        Form {
            if service.isConnected { Section { Toggle("Allow Extension", isOn: Binding { service.isOn } set: { service.isOn = $0 }) } }
            Section {
                LabeledContent("Status", value: service.status)
                LabeledContent("Sees") { Text(service.sees).multilineTextAlignment(.trailing) }
            }
            Section { Button(service.isConnected ? "Account" : "Set Up…") { service.open() } }
        }.navigationTitle(service.name).navigationBarTitleDisplayMode(.inline)
    }
}

/// Saved when let go, not at every step.
struct SettingSlider: View {
    @Environment(Phone.self) private var phone
    let name: String, key: String, range: ClosedRange<Double>
    @State private var value = 0.0
    var body: some View {
        LabeledContent(name) {
            HStack {
                Slider(value: $value, in: range, step: 5) { if !$0 { phone.set(key, "\(Int(value))") } }.accessibilityLabel(name)
                Text("\(Int(value))").monospacedDigit().frame(width: 36, alignment: .trailing)
            }.frame(width: 190)
        }.onAppear { value = Settings.number(key) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct RulesScreen: View {
    @Environment(Phone.self) private var phone
    @State private var new = ""
    var body: some View {
        let _ = phone.changes
        let rules = Blocklists.numberedRules()
        List {
            Section {
                TextField("Add a rule", text: $new).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(add)
            } footer: { Text("As uBlock writes them: ||ads.example.com^ blocks a server, example.com##.promo hides a box.") }
            ForEach(rules, id: \.0) { n, rule, note in
                VStack(alignment: .leading) { Text(rule).font(.callout.monospaced()); if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) } }
                    .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { _ = try? Blocklists.removeRule(n); done() } }
            }
        }.navigationTitle("Your Rules")
    }
    private func add() {
        let r = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty else { return }
        try? Blocklists.addRule(r, note: nil, actor: Person.id)
        new = ""; done()
    }
    private func done() { phone.changes += 1; phone.content.convert(); Syncer.shared.poke() }
}

/// The same blocker for Safari and the apps that show pages with it.
struct SafariScreen: View {
    @State private var on = 0
    @State private var needed = 0
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Form {
            Section {
                LabeledContent("Blockers On", value: "\(on) of \(needed)")
                Button("Open Safari’s Extension Settings") { Task { try? await SFSafariSettings.openExtensionsSettings(forIdentifiers: PhoneContent.blockers.prefix(max(needed, 1)) + [Bundle.main.bundleIdentifier! + ".safari"]) } }
            } footer: {
                Text("In Settings › Apps › Safari › Extensions, turn on “Toque”, with All Websites set to Allow, and each of its blockers. There are several because Safari holds each to 150,000 rules; spare ones do nothing until the lists grow.")
            }
        }
        .navigationTitle("Blocking in Safari")
        .task(id: phase) {
            needed = min(Blocklists.compiled().count, PhoneContent.blockers.count)
            var n = 0
            for id in PhoneContent.blockers.prefix(needed) where await PhoneContent.isOn(id) { n += 1 }
            on = n
        }
    }
}

/// One site's own choices.
struct SiteScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    private static let rows: [(String, String, [(String, String)])] = [
        ("block", "Blocking", [("on", "On"), ("off", "Off")]), ("paywalls", "Block Paywalls", [("on", "On"), ("off", "Off")]), ("dark", "Dark Pages", [("on", "On"), ("off", "Off")]),
        ("version", "Version", [("mobile", "Mobile"), ("desktop", "Desktop")]), ("popups", "Pop-ups", [("allow", "Allow"), ("block", "Block")]),
        ("javascript", "Scripts", [("on", "On"), ("off", "Off")]),
        ("camera", "Camera", [("ask", "Ask"), ("allow", "Allow"), ("deny", "Deny")]), ("microphone", "Microphone", [("ask", "Ask"), ("allow", "Allow"), ("deny", "Deny")]),
        ("gpc", "Ask Not to Be Tracked", [("on", "On"), ("off", "Off")]),
    ]
    var body: some View {
        let _ = phone.changes
        NavigationStack {
            Form {
                if let t = phone.tab, let h = t.host {
                    ForEach(Self.rows, id: \.0) { key, name, choices in
                        Picker(name, selection: Binding { phone.site(h, key, in: t) as? String ?? "" } set: { phone.setSite(t, key, $0.isEmpty ? nil : $0) }) {
                            Text("As Usual").tag("")
                            ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                    Section { Button("Remove This Site’s Data", role: .destructive) { forget(h, t) } } footer: { Text("Its cookies and storage, which signs you out there.") }
                }
            }
            .navigationTitle(phone.tab?.site ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { phone.tab?.reload(); dismiss() } } }
        }.presentationDetents([.medium, .large])
    }

    private func forget(_ host: String, _ t: PhoneTab) {
        Task {
            let s = phone.dataStore(isPrivate: t.isPrivate), all = WKWebsiteDataStore.allWebsiteDataTypes()
            let mine = await s.dataRecords(ofTypes: all).filter { host == $0.displayName || host.hasSuffix("." + $0.displayName) }
            await s.removeData(ofTypes: all, for: mine)
            phone.message = mine.isEmpty ? "Nothing was kept" : "Removed"
            dismiss(); t.reload()
        }
    }
}
