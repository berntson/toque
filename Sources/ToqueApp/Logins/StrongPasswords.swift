import AppKit
import BrowserCore
import WebKit

// Strong passwords for new-password fields (27 October 2026). Clicking a field that takes a
// new password offers "Use Strong Password…" at the top of the login menu; the sheet shows the
// password (StrongPassword), the username it will be saved under, and saves it in the password manager before
// filling it in, so a sign-up that fails halfway never loses it. `toque password new [USER]` does
// the same for Claude without the sheet: the password manager keeps the password and the page gets it, and
// Claude sees neither. Neither route replaces a saved password for Claude; the sheet says when it
// would replace one of the user's.

extension Tab {
    /// The username the new login goes under: an email or username field on the page with a value,
    /// else the username sent on this site in the last half hour (an email-first sign-up).
    func guessNewUser(host: String) async -> String? {
        let js = loginFormJS + """
            const v = [...document.querySelectorAll('input')].filter(visible).find(e => e.value &&
              (e.type === 'email' || /username|email/i.test(e.autocomplete || '') || /user|login|email/i.test(e.name + ' ' + e.id)));
            return v ? v.value : '';
            """
        let found = (try? await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .defaultClient)) as? String ?? ""
        if !found.isEmpty { return found }
        if let (h, u, at) = lastLoginUser, h == host, Date().timeIntervalSince(at) < 1800 { return u }
        return nil
    }

    /// Whether the page has a field a new password can go in.
    private func takesNewPassword() async -> Bool {
        let js = loginFormJS + "return [...document.querySelectorAll('input[type=password]')].some((e) => isNewPassword(e) || (visible(e) && e.autocomplete === 'new-password'));"
        return (try? await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .defaultClient)) as? Bool ?? false
    }

    /// Fills the page's new-password fields (the password and its confirmation) with `pass`.
    @discardableResult
    func fillNewPassword(_ pass: String, on host: String) async -> Int {
        let js = rightPageJS + loginFormJS + """
            const all = [...document.querySelectorAll('input[type=password]')].filter(visible);
            const marked = all.filter(e => (e.autocomplete || '').toLowerCase() === 'new-password');
            const named = globalThis.__toqueNew;
            const targets = named && all.includes(named) ? [named] : marked.length ? marked : all.filter(isNewPassword);
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
            secret(targets);
            for (const e of targets) {
              e.focus();
              setter.call(e, pass);
              e.dispatchEvent(new Event('input', { bubbles: true }));
              e.dispatchEvent(new Event('change', { bubbles: true }));
              e.blur();
            }
            globalThis.__toqueNew = null;
            return targets.length;
            """
        return (try? await webView.callAsyncJavaScript(js, arguments: ["pass": pass, "origin": "https://\(host)"], contentWorld: .defaultClient)) as? Int ?? 0
    }

    /// The user picked "Use Strong Password…": the sheet, then save and fill.
    func offerStrongPassword(host: String, maxLength: Int?) async {
        guard window.attachedSheet == nil else { return }
        let user = await guessNewUser(host: host) ?? ""
        let sheet = StrongPasswordSheet(host: host, user: user, saved: LoginStore.accounts(host: host), maxLength: maxLength) { [weak self] answer in
            guard let self else { return }
            if let sheet = self.strongSheet { self.window.endSheet(sheet.panel) }
            self.strongSheet = nil
            guard let (user, pass) = answer else { return }
            Task { @MainActor in
                guard self.secureHost(is: host) else { self.window.subtitle = "The page changed; nothing filled"; return }
                // Before saving: a password saved and not filled is one the site does not have.
                guard await self.takesNewPassword() else { self.window.subtitle = "No field for a new password; nothing saved"; return }
                guard LoginStore.save(host: host, user: user, pass: pass, newAccount: true) else {
                    self.window.subtitle = "\(LoginStore.name) didn't save it; nothing filled"; return
                }
                self.lastFilledLogin = (host, user, pass)
                let n = await self.fillNewPassword(pass, on: host)
                self.window.subtitle = n > 0 ? "Strong password saved in \(LoginStore.name) and filled" : "Strong password saved in \(LoginStore.name); no field to fill"
            }
        }
        strongSheet = sheet
        window.beginSheet(sheet.panel, completionHandler: nil)
    }

    /// `toque password new [USER] [--rules RULES] [--replace]`: a strong password for this page's
    /// new-password field, made by the password manager, saved there and filled in. Claude gets back only the
    /// outcome. The password meets the field's own `passwordrules` and the `RULES` Claude read on
    /// the page (1 November 2026, hopper#940). Without --replace it never replaces a saved login.
    /// With --replace it replaces one that never signed in (a sign-up that refused the first
    /// password, hopper#941) or, since 3 November 2026, one that has (a password change or reset
    /// the user asked for in chat).
    /// Either way the password manager keeps the old password in the login's history, so it can be put back.
    func claudeStrongPassword(user given: String?, rules given2: String? = nil, field: String? = nil, replace: Bool = false) async throws -> String {
        guard let url = webView.url, url.scheme == "https", let host = url.host()?.lowercased() else {
            throw CoreError("password new works only on an https page")
        }
        // --field: a sign-up drawn as a plain login form, where nothing marks the password as new (hopper#872).
        _ = try await Drive.call(self, Locate.library + """

            globalThis.__toqueNew = null;
            if (!loc) return 1;
            const e = __toque.one(loc, '');
            if (e.tagName !== 'INPUT' || e.type !== 'password') throw new Error(loc + ' is not a password field');
            if (e.value) throw new Error(loc + ' is already filled in');
            globalThis.__toqueNew = e;
            return 1;
            """, ["loc": field ?? ""])
        let probe = loginFormJS + """
            const e = [...document.querySelectorAll('input[type=password]')].find((x) => globalThis.__toqueNew ? x === globalThis.__toqueNew && isNewPassword(x) : isNewPassword(x));
            return e ? [e.maxLength > 0 ? e.maxLength : 0, e.getAttribute('passwordrules') || ''] : [-1, ''];
            """
        let found = (try? await webView.callAsyncJavaScript(probe, arguments: [:], contentWorld: .defaultClient)) as? [Any] ?? []
        let max = found.first as? Int ?? -1
        guard max >= 0 else { throw CoreError("no field for a new password on this page; --field LOCATOR names one on a sign-up that looks like a sign-in") }
        let rules = [found.dropFirst().first as? String ?? "", given2 ?? ""].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        var user = given?.trimmingCharacters(in: .whitespaces) ?? ""
        if user.isEmpty { user = await guessNewUser(host: host) ?? "" }
        guard !user.isEmpty else { throw CoreError("no username on this page to save it under; name it: toque password new USER") }
        var replacing: String? = nil
        // Only a login for this exact host is the same account: one for another host of the same
        // site (pay.example.gov beside apply.example.gov) is a different one, and gets its own (hopper#2088).
        if let saved = LoginStore.login(host: host, user: user), LoginStore.hasHost(saved, host) {
            let used = (saved["used"] as? String).map { !$0.isEmpty } ?? (saved["used"] != nil && !(saved["used"] is NSNull))
            guard replace else {
                throw CoreError(used
                    ? "a login for \(user) on \(host) is saved and has signed in; to replace it (a password change or reset the user asked for): toque password new \(user) --replace (\(LoginStore.name) keeps the old one in its history)"
                    : "a login for \(user) on \(host) is already saved and has never signed in; to replace it (a sign-up that refused it): toque password new \(user) --replace")
            }
            replacing = used ? "replaced the saved password (kept in \(LoginStore.name)'s history) with" : "replaced the never-used password with"
        }
        let pass = LoginStore.generate(host: host, rules: rules.isEmpty ? nil : rules, maxLength: max > 0 ? max : nil)
            ?? StrongPassword.make(maxLength: max > 0 ? max : nil)
        guard LoginStore.save(host: host, user: user, pass: pass, by: "claude", newAccount: replacing == nil) else { throw CoreError("\(LoginStore.name) didn't save it; nothing filled") }
        lastFilledLogin = (host, user, pass)
        let n = await fillNewPassword(pass, on: host)
        window.subtitle = "Claude filled a strong password (saved in \(LoginStore.name))"
        let how = rules.isEmpty ? "" : " meeting \(rules)"
        return "\(replacing ?? "saved") a new \(pass.count)-character password\(how) in \(LoginStore.name) for \(user) on \(host) and filled \(n) field\(n == 1 ? "" : "s"); nothing submitted"
    }

    private func secureHost(is host: String) -> Bool {
        webView.url?.scheme == "https" && webView.url?.host()?.lowercased() == host
    }
}

/// "Use a strong password?" as a sheet on the window: the password, the username it goes under, and
/// a button for another one.
@MainActor
final class StrongPasswordSheet: NSObject, NSTextFieldDelegate {
    let panel: NSPanel
    private let onAnswer: ((String, String)?) -> Void
    private let maxLength: Int?
    private let saved: [String]
    private var pass: String
    private let passLabel: NSTextField
    private let userField: NSTextField
    private let note: NSTextField
    private let use: NSButton

    init(host: String, user: String, saved: [String], maxLength: Int?, onAnswer: @escaping ((String, String)?) -> Void) {
        self.onAnswer = onAnswer
        self.maxLength = maxLength
        self.saved = saved
        pass = StrongPassword.make(maxLength: maxLength)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 10), styleMask: [.titled, .docModalWindow],
                        backing: .buffered, defer: false)
        passLabel = NSTextField(labelWithString: "")
        userField = NSTextField(string: user)
        note = NSTextField(wrappingLabelWithString: "")
        use = NSButton(title: "Use Password", target: nil, action: nil)
        super.init()
        let icon = NSImageView(image: NSImage(systemSymbolName: "key.horizontal.fill", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: "Use a strong password?")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let about = NSTextField(wrappingLabelWithString: "Made for \(host) and saved in \(LoginStore.name) before it goes into the page, so you won't need to remember it.")
        about.font = .systemFont(ofSize: 12)
        about.textColor = .secondaryLabelColor
        passLabel.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        passLabel.isSelectable = true
        let again = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Another Password")!, target: self, action: #selector(again(_:)))
        again.isBordered = false
        again.toolTip = "Another Password"
        let passRow = NSStackView(views: [passLabel, NSView(), again])
        let userLabel = NSTextField(labelWithString: "Username")
        userLabel.font = .systemFont(ofSize: 12)
        userField.placeholderString = "The email or username for this site"
        userField.delegate = self
        let userRow = NSStackView(views: [userLabel, userField])
        userRow.spacing = 8
        note.font = .systemFont(ofSize: 11)
        note.textColor = .systemOrange
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        use.target = self
        use.action = #selector(use(_:))
        use.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, use])
        let header = NSStackView(views: [icon, title])
        header.spacing = 10
        let stack = NSStackView(views: [header, about, passRow, userRow, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.setCustomSpacing(18, after: note)
        for v in [about, passRow, userRow, note, buttons] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
        ])
        panel.contentView = content
        passLabel.stringValue = pass
        refresh()
    }

    private func refresh() {
        let user = userField.stringValue.trimmingCharacters(in: .whitespaces)
        use.isEnabled = !user.isEmpty
        note.stringValue = saved.contains(user) ? "This replaces the password saved for \(user)." : ""
        note.isHidden = note.stringValue.isEmpty
        use.title = saved.contains(user) ? "Replace Password" : "Use Password"
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    @objc private func again(_ sender: Any?) {
        pass = StrongPassword.make(maxLength: maxLength)
        passLabel.stringValue = pass
    }
    @objc private func cancel(_ sender: Any?) { pass = ""; onAnswer(nil) }
    @objc private func use(_ sender: Any?) {
        let user = userField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { return }
        onAnswer((user, pass))
        pass = ""
    }
}
