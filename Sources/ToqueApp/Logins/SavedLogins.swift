import AppKit
import BrowserCore
import UniformTypeIdentifiers

// The Saved Logins window: what Toque keeps in the Mac's keychain (KeychainLogins), to find, copy,
// delete, import and export. Only with Toque's own logins; a password manager has its own window. Only the
// user opens it (guiOnly), every password out of it takes an unlock, and screenshots leave it blank.

@MainActor
final class SavedLogins: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    static let shared = SavedLogins()
    private let table = NSTableView(), search = NSSearchField(), empty = NSTextField(labelWithString: "No logins")
    private var all: [KeychainLogins.Entry] = [], rows: [KeychainLogins.Entry] = []
    private var shown: (id: Int, pass: String)?
    private var needSelection: [NSButton] = []
    private var showButton = NSButton()

    private lazy var window: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Saved Logins"
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.sharingType = .none
        w.minSize = NSSize(width: 520, height: 260)
        for (id, title, width) in [("site", "Site", 220.0), ("user", "Username", 220.0), ("pass", "Password", 160.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title; c.width = width
            table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.target = self; table.doubleAction = #selector(copyPassword(_:))
        table.setAccessibilityLabel("Saved logins")
        let menu = NSMenu(); menu.delegate = self; table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true
        search.placeholderString = "Search"; search.delegate = self
        empty.textColor = .secondaryLabelColor
        func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
        showButton = button("Show", #selector(show(_:)))
        let copy = button("Copy Password", #selector(copyPassword(_:))), delete = button("Delete…", #selector(remove(_:)))
        needSelection = [showButton, copy, delete]
        let bar = NSStackView(views: [button("Import…", #selector(importFile(_:))), button("Export…", #selector(exportFile(_:))), NSView(), delete, showButton, copy])
        let content = NSView()
        for v in [search, scroll, bar, empty] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 12), search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            search.widthAnchor.constraint(equalToConstant: 220),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -12),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16), bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        w.contentView = content
        w.center()
        w.setFrameAutosaveName("SavedLogins")
        return w
    }()

    func open() {
        reload()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
    }

    private func reload() {
        all = LoginStore.own?.entries() ?? []
        filter()
    }

    private func filter() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces), kept = selected?.id
        rows = q.isEmpty ? all : all.filter { e in (e.hosts + [e.user, e.title ?? ""]).contains { $0.localizedCaseInsensitiveContains(q) } }
        table.reloadData()
        if let i = rows.firstIndex(where: { $0.id == kept }) { table.selectRowIndexes([i], byExtendingSelection: false) }
        empty.stringValue = all.isEmpty ? "No logins" : "No matches"
        empty.isHidden = !rows.isEmpty
        selectionChanged()
    }

    private var selected: KeychainLogins.Entry? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    func controlTextDidChange(_ note: Notification) { filter() }
    func tableViewSelectionDidChange(_ note: Notification) { selectionChanged() }

    private func selectionChanged() {
        if shown != nil, shown?.id != selected?.id {
            shown = nil
            table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: [2])
        }
        needSelection.forEach { $0.isEnabled = selected != nil }
        showButton.title = shown == nil ? "Show" : "Hide"
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let e = rows[row], id = column?.identifier ?? .init("site")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = NSTableCellView(), t = NSTextField(labelWithString: "")
            c.identifier = id
            t.lineBreakMode = .byTruncatingTail
            t.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(t); c.textField = t
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2), t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                                         t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
        switch id.rawValue {
        case "site": cell.textField?.stringValue = e.hosts.first ?? ""; cell.toolTip = e.hosts.joined(separator: "\n")
        case "user": cell.textField?.stringValue = e.user; cell.toolTip = e.user
        default:
            let mine = shown?.id == e.id
            cell.textField?.stringValue = mine ? shown!.pass : e.password ? "••••••••" : ""
            cell.textField?.font = mine ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        }
        return cell
    }

    /// Unlocks if need be, then the login with its secrets.
    private func withSecrets(_ id: Int, _ reason: String, _ then: @escaping (KeychainLogins.Login) -> Void) {
        Task {
            guard await Unlock.check(reason: reason) else { return }
            LockMenu.shared.refresh()
            do { if let l = try LoginStore.own?.all().first(where: { $0.id == id }) { then(l) } } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "\(error)"
        a.beginSheetModal(for: window)
    }

    /// Copied for pasting, not for keeping: clipboard managers skip it and it goes after a minute and a half.
    private func copySecret(_ s: String) {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(s, forType: .string)
        p.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let n = p.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { if NSPasteboard.general.changeCount == n { NSPasteboard.general.clearContents() } }
    }

    @objc private func show(_ sender: Any?) {
        guard let e = selected else { return }
        if shown != nil { shown = nil; filter(); return }
        withSecrets(e.id, "show your login for \(e.hosts.first ?? "this site")") { [self] l in
            guard selected?.id == l.id else { return }
            shown = (l.id, l.pass); filter()
        }
    }

    @objc private func copyPassword(_ sender: Any?) {
        guard let e = selected else { return }
        withSecrets(e.id, "copy your password for \(e.hosts.first ?? "this site")") { [self] in copySecret($0.pass) }
    }

    @objc private func copyOld(_ sender: Any?) {
        guard let e = selected else { return }
        withSecrets(e.id, "copy an earlier password for \(e.hosts.first ?? "this site")") { [self] l in
            guard let old = l.old, !old.isEmpty else {
                let a = NSAlert(); a.messageText = "No earlier passwords"; a.beginSheetModal(for: window); return
            }
            let menu = NSMenu()
            for o in old {
                let i = NSMenuItem(title: "Until \(o.until.formatted(date: .abbreviated, time: .shortened))", action: #selector(copyThis(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = o.pass
                menu.addItem(i)
            }
            let r = table.rect(ofRow: table.selectedRow)
            menu.popUp(positioning: nil, at: NSPoint(x: r.minX + 20, y: r.maxY), in: table)
        }
    }
    @objc private func copyThis(_ sender: NSMenuItem) { if let s = sender.representedObject as? String { copySecret(s) } }
    @objc private func copyUser(_ sender: Any?) { if let e = selected { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e.user, forType: .string) } }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rows.indices.contains(table.clickedRow) else { return }
        table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
        for (title, action) in [("Copy Username", #selector(copyUser(_:))), ("Copy Password", #selector(copyPassword(_:))),
                                ("Copy Earlier Password…", #selector(copyOld(_:))), ("Delete…", #selector(remove(_:)))] {
            if action == #selector(remove(_:)) { menu.addItem(.separator()) }
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }

    @objc private func remove(_ sender: Any?) {
        guard let e = selected else { return }
        let a = NSAlert()
        a.messageText = "Delete the login for \(e.user) on \(e.hosts.first ?? "this site")?"
        a.informativeText = "This can't be undone."
        a.addButton(withTitle: "Delete").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { [self] r in
            MainActor.assumeIsolated {
                guard r == .alertFirstButtonReturn else { return }
                do { try LoginStore.own?.delete(id: e.id) } catch { report(error) }
                reload()
            }
        }
    }

    // MARK: Import and export

    @objc private func importFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.message = "Choose the file you exported from Passwords, Chrome or Firefox."
        panel.prompt = "Import"
        panel.beginSheetModal(for: window) { [self] r in
            guard r == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { Task { await bring(in: url) } }
        }
    }

    private func bring(in url: URL) async {
        guard await Unlock.check(reason: "import logins"), let own = LoginStore.own else { return }
        LockMenu.shared.refresh()
        do {
            let n = try own.importCSV(String(decoding: Data(contentsOf: url), as: UTF8.self))
            reload()
            let a = NSAlert()
            a.messageText = n.added == 1 ? "Imported 1 login" : "Imported \(n.added) logins"
            var more: [String] = []
            if n.same > 0 { more.append("\(n.same) already here.") }
            if n.differ > 0 { more.append("\(n.differ) not imported: a different password is saved here.") }
            if n.skipped > 0 { more.append("\(n.skipped) without a website or password.") }
            more.append("Anyone who opens the file can read its passwords.")
            a.informativeText = more.joined(separator: "\n")
            a.addButton(withTitle: "Delete File").hasDestructiveAction = true
            a.addButton(withTitle: "Keep File")
            a.beginSheetModal(for: window) { [self] r in
                MainActor.assumeIsolated {
                    if r == .alertFirstButtonReturn { do { try FileManager.default.removeItem(at: url) } catch { report(error) } }
                }
            }
        } catch { report(error) }
    }

    @objc private func exportFile(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Logins.csv"
        panel.message = "Anyone who opens this file can read its passwords."
        panel.prompt = "Export"
        panel.beginSheetModal(for: window) { [self] r in
            guard r == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                Task {
                    guard await Unlock.check(reason: "export your logins"), let own = LoginStore.own else { return }
                    LockMenu.shared.refresh()
                    do {
                        let d = Data(try own.exportCSV().utf8)
                        try? FileManager.default.removeItem(at: url)
                        guard FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600]) else { throw CoreError("The file could not be written") }
                    } catch { report(error) }
                }
            }
        }
    }
}
