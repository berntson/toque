import AppKit
import BrowserCore
import WebKit

// Sign-in sheet. Apple Passwords will not fill a third-party WebKit app (docs/SPEC.md, M3), so the browser
// has its own logins (LoginStore in the core). The key button opens this sheet: pick a saved login
// for this exact site (Touch ID), or type one and optionally remember it. Fill copies it into the
// page's form. Only the user can open the sheet (its commands are guiOnly). Claude may ask for any
// saved login with `toque signin`, which fills at once while the password manager is unlocked and otherwise asks
// for Touch ID (27 October 2026; before, it asked every time).

enum SignInChoice {
    case saved(LoginStore.Choice, submit: Bool)
    case typed(user: String, pass: String, remember: Bool, submit: Bool)
}

/// Touch ID gate: the password manager's lock (`LoginStore`). One Touch ID unlocks every login for the password manager's
/// unlock period (30 minutes unless changed), for the user's tabs and Claude's alike.
@MainActor
enum Unlock {
    static var isUnlocked: Bool { LoginStore.isUnlocked }

    /// Asks for Touch ID unless the password manager is unlocked; a yes unlocks every login, not just this one.
    static func check(reason: String, duration: String? = nil) async -> Bool {
        if duration == nil && isUnlocked { return true }
        return await Task.detached { LoginStore.unlock(reason: reason, duration: duration) }.value
    }

    /// A saved login's password, off the main thread: the password manager may be asking the user something first.
    static func secret(host: String, user: String, id: Int? = nil, byUser: Bool = false) async throws -> String {
        try await Task.detached { try LoginStore.secret(host: host, user: user, id: id, byUser: byUser) }.value
    }

    /// Why a fill did not happen, for the window's subtitle.
    static func why(_ e: Error) -> String {
        let m = (e as? CoreError)?.message ?? "\(e)"
        return m == "locked" ? "Not unlocked" : m.prefix(1).uppercased() + m.dropFirst()
    }
}

@MainActor
final class SignInSheet: NSObject {
    let panel: NSPanel
    private let host: String
    private let saved: [LoginStore.Choice]
    /// The one login this site could sign in with by itself.
    private let single: String?
    private let picker = NSPopUpButton()
    private let username = NSTextField()
    private let password = NSSecureTextField()
    private let remember = NSButton(checkboxWithTitle: "Remember for this site", target: nil, action: nil)
    private let forget = NSButton(title: "Forget", target: nil, action: nil)
    private let auto = NSButton(checkboxWithTitle: "Sign in automatically on this site", target: nil, action: nil)
    private let onChoice: (SignInChoice) -> Void

    init(host: String, secure: Bool, onChoice: @escaping (SignInChoice) -> Void) {
        self.host = host
        self.saved = secure ? LoginStore.choices(host: host) : []
        self.single = secure ? LoginStore.autoAccount(host: host) : nil
        self.onChoice = onChoice
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 10), styleMask: [.titled, .docModalWindow],
                        backing: .buffered, defer: false)
        super.init()

        let icon = NSImageView(image: NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: host.isEmpty ? "Sign in" : "Sign in to \(host)")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        let note = NSTextField(wrappingLabelWithString: secure
            ? (LoginStore.provider == nil ? "The login goes straight into the page and is not saved. Claude never sees it."
               : "Logins are kept in \(LoginStore.name) for this exact site and go straight into the page. Claude never sees them.")
            : "This page is not secure (no HTTPS), so saved logins are not offered here.")
        note.font = .systemFont(ofSize: 12)
        note.textColor = secure ? .secondaryLabelColor : .systemRed

        picker.removeAllItems()
        picker.addItems(withTitles: saved.map(\.title))
        if !saved.isEmpty { picker.menu?.addItem(.separator()) }
        picker.addItem(withTitle: "Another login…")
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        picker.isHidden = saved.isEmpty

        for (field, placeholder) in [(username as NSTextField, "Username or email"), (password, "Password")] {
            field.placeholderString = placeholder
            field.bezelStyle = .roundedBezel
            field.controlSize = .large
            field.font = .systemFont(ofSize: 14)
        }
        remember.state = secure ? .on : .off
        remember.isEnabled = secure
        remember.isHidden = LoginStore.provider == nil
        remember.font = .systemFont(ofSize: 12)
        auto.font = .systemFont(ofSize: 12)
        auto.state = Settings.list("logins.autoSignIn").contains(host) ? .on : .off
        auto.target = self
        auto.action = #selector(autoChanged(_:))
        auto.toolTip = "When this site shows its login page, in your tabs or Claude's, fill this login and sign in (Touch ID first unless logins are unlocked)."

        forget.target = self
        forget.action = #selector(forget(_:))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let fill = NSButton(title: "Fill", target: self, action: #selector(fill(_:)))
        let signIn = NSButton(title: "Sign In", target: self, action: #selector(signIn(_:)))
        signIn.keyEquivalent = "\r"
        let buttons = NSStackView(views: [forget, NSView(), cancel, fill, signIn])

        let header = NSStackView(views: [icon, title])
        header.spacing = 10
        let stack = NSStackView(views: [header, note, picker, username, password, remember, auto, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.setCustomSpacing(18, after: note)
        stack.setCustomSpacing(20, after: auto)
        for v in [note, picker, username, password, buttons] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
        ])
        panel.contentView = content
        pickerChanged(nil)
    }

    private var selectedSaved: LoginStore.Choice? {
        guard !picker.isHidden, let t = picker.titleOfSelectedItem else { return nil }
        return saved.first { $0.title == t }
    }

    @objc private func pickerChanged(_ sender: Any?) {
        let usingSaved = selectedSaved != nil
        username.isHidden = usingSaved
        password.isHidden = usingSaved
        remember.isHidden = usingSaved
        forget.isHidden = !usingSaved || selectedSaved?.label != nil   // by username, so not one of two that share it
        // Signs in by itself only with one login to choose, as `autoSignIn` counts them (hopper#525).
        auto.isHidden = !usingSaved || selectedSaved?.user.lowercased() != single?.lowercased()
        panel.initialFirstResponder = usingSaved ? picker : username
        panel.makeFirstResponder(usingSaved ? picker : username)
    }

    @objc private func autoChanged(_ sender: Any?) {
        var hosts = Settings.list("logins.autoSignIn").filter { $0 != host }
        if auto.state == .on { hosts.append(host) }
        _ = try? Settings.set("logins.autoSignIn", hosts.isEmpty ? nil : JSON.string(hosts, pretty: false), fromGUI: true)
    }

    @objc private func fill(_ sender: Any?) { finish(submit: false) }
    @objc private func signIn(_ sender: Any?) { finish(submit: true) }
    @objc private func cancel(_ sender: Any?) { close() }

    @objc private func forget(_ sender: Any?) {
        guard let user = selectedSaved?.user else { return }
        let alert = NSAlert()
        alert.messageText = "Forget the login for \(user) on \(host)?"
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .alertFirstButtonReturn else { return }
                LoginStore.forget(host: self.host, user: user)
                self.close()
            }
        }
    }

    private func finish(submit: Bool) {
        let choice: SignInChoice = selectedSaved.map { .saved($0, submit: submit) }
            ?? .typed(user: username.stringValue, pass: password.stringValue, remember: remember.state == .on && remember.isEnabled && !remember.isHidden,
                      submit: submit)
        close()
        onChoice(choice)
    }

    private func close() {
        username.stringValue = ""
        password.stringValue = ""
        panel.sheetParent?.endSheet(panel)
    }
}

extension Tab {
    @objc func showSignIn(_ sender: Any?) {
        guard signInSheet == nil else { return }
        let host = webView.url?.host()?.lowercased() ?? ""
        let secure = webView.url?.scheme == "https" && !host.isEmpty
        // Unlocked, one saved login for this site, no Shift: sign in straight away.
        let saved = secure ? LoginStore.choices(host: host) : []
        if Unlock.isUnlocked, saved.count == 1, !NSEvent.modifierFlags.contains(.shift) {
            Task { await complete(.saved(saved[0], submit: true), host: host, secure: secure) }
            return
        }
        let sheet = SignInSheet(host: host, secure: secure) { [weak self] choice in
            Task { await self?.complete(choice, host: host, secure: secure) }
        }
        signInSheet = sheet
        Browser.shared.reveal(self)
        window.beginSheet(sheet.panel) { [weak self] _ in MainActor.assumeIsolated { self?.signInSheet = nil } }
    }

    @objc func lockLogins(_ sender: Any?) {
        LockMenu.shared.lock(nil)
        window.subtitle = "Logins locked"
    }

    private func complete(_ choice: SignInChoice, host: String, secure: Bool) async {
        // A typed login may go to a page without HTTPS, as the sheet warned; a saved one never does.
        let origin = "\(secure ? "https" : webView.url?.scheme ?? "http")://\(host)"
        switch choice {
        case let .saved(login, submit):
            guard await Unlock.check(reason: "fill your login for \(host)") else { window.subtitle = "Not unlocked"; return }
            let pass: String
            do { pass = try await Unlock.secret(host: host, user: login.user, id: login.label == nil ? nil : login.id, byUser: true) } catch { window.subtitle = Unlock.why(error); return }
            guard secureHost == host else { window.subtitle = Tab.pageChanged; return }
            await fillLogin(user: login.user, pass: pass, id: login.label == nil ? nil : login.id, submit: submit, on: "https://\(host)")
        case let .typed(user, pass, remember, submit):
            if remember && secure && !user.isEmpty && !pass.isEmpty {
                if !LoginStore.save(host: host, user: user, pass: pass) { window.subtitle = "\(LoginStore.name) didn't save it" }
            }
            await fillLogin(user: user, pass: pass, submit: submit, on: origin)
        }
    }

    /// The saved login Claude's command means on `host`: the one named (a username, or lNN), else the only
    /// one. Never a guess between two.
    func chooseLogin(_ user: String?, host: String) throws -> (user: String, id: Int?) {
        let allowed = LoginStore.accounts(host: host)
        let chosen: String
        var pinned: Int?
        if let user, user.first == "l", let id = Int(user.dropFirst()) {
            guard let u = LoginStore.user(host: host, id: id) else { throw CoreError("no saved login \(user) on \(host)") }
            chosen = u; pinned = id
        } else if let user {
            guard allowed.contains(user) else { throw CoreError("no saved login for \(user) on \(host)") }
            chosen = user
            // Two logins with this username have two passwords: never guess between them (hopper#1288).
            let twins = LoginStore.offered(host: host).filter { $0.user.lowercased() == user.lowercased() }
            if twins.count > 1 {
                let own = twins.filter { $0.savedFor == host || host.hasSuffix("." + $0.savedFor) }
                guard own.count == 1 else { throw CoreError("several logins for \(user) on \(host); name one: " + twins.map { "l\($0.id) (saved for \($0.savedFor))" }.joined(separator: ", ")) }
                pinned = own[0].id
            }
        } else if allowed.count == 1 {
            chosen = allowed[0]
        } else if allowed.isEmpty {
            throw CoreError("no saved login on \(host); the user signs in and saves it when Toque offers")
        } else {
            // Several logins: one saved for this very host (or a parent of it) wins; otherwise name
            // each by its lNN ref so Claude can pick one (hopper#2080).
            let offered = LoginStore.offered(host: host)
            let own = offered.filter { $0.savedFor == host || host.hasSuffix("." + $0.savedFor) }
            if own.count == 1 {
                chosen = own[0].user; pinned = own[0].id
            } else {
                throw CoreError("several logins on \(host); name one: " + offered.map { "l\($0.id) (\($0.user), saved for \($0.savedFor))" }.joined(separator: ", "))
            }
        }
        return (chosen, pinned)
    }

    /// `toque signin [USER | lNN]`: Claude asks to use a saved login for this exact site. Fills at once
    /// while the password manager is unlocked or holds this login allowed once from the phone, otherwise asks for
    /// Touch ID; Claude gets back only the outcome. `lNN` names one login when several share a username.
    func claudeSignIn(user: String?) async throws -> String {
        guard let url = webView.url, url.scheme == "https", let host = url.host()?.lowercased() else {
            throw CoreError("signin works only on an https page")
        }
        let (chosen, pinned) = try chooseLogin(user, host: host)
        // A login the user allowed once from a phone fills without Touch ID, even when other saved
        // logins share its username (hopper#1971).
        if !Unlock.isUnlocked, let held = LoginStore.heldOnce, pinned == nil || pinned == held,
           LoginStore.ids(host: host, user: chosen).contains(held) {
            window.subtitle = "Claude is signing in as \(chosen)"
            let pass: String
            do { pass = try await Unlock.secret(host: host, user: chosen, id: held) } catch { throw CoreError("the login allowed once was not given: \((error as? CoreError)?.message ?? "\(error)")") }
            guard secureHost == host else { throw CoreError("the page changed; nothing filled") }
            return try signedIn("allowed once from the phone", as: chosen, said: await fillLogin(user: chosen, pass: pass, id: held, submit: true, on: "https://\(host)"))
        }
        // Only the Touch ID dialog appears (when locked); the window stays where it is, so the user can
        // approve from whatever app is in use.
        window.subtitle = "Claude is signing in as \(chosen)"
        guard await Unlock.check(reason: "let Claude sign in to \(host) as \(chosen)") else {
            window.subtitle = "Declined"
            throw CoreError("locked, and the user did not approve")
        }
        let pass: String
        do { pass = try await Unlock.secret(host: host, user: chosen, id: pinned) } catch {
            window.subtitle = Unlock.why(error)
            throw CoreError("\(LoginStore.name) is unlocked but gave no password: \((error as? CoreError)?.message ?? "\(error)")")
        }
        guard secureHost == host else { throw CoreError("the page changed; nothing filled") }
        return try signedIn("approved", as: chosen, said: await fillLogin(user: chosen, pass: pass, id: pinned, submit: true, on: "https://\(host)"))
    }

    /// Whether logins may go into this frame. The page itself, yes; an embedded frame only over https
    /// and when a login saved for the page also matches the frame's host by the password manager's own rules
    /// (a company's sign-in often sits in a frame from another of its hosts). Another site's frame
    /// never sees the page's logins.
    func loginMayFill(_ f: WKFrameInfo) -> Bool {
        if f.isMainFrame { return true }
        guard f.securityOrigin.protocol == "https", let url = webView.url, url.scheme == "https",
              let top = url.host()?.lowercased() else { return false }
        return Tab.sharesLogin(f.securityOrigin.host.lowercased(), with: top)
    }

    /// Whether a login saved for the page's host also matches the frame's. Asks the password manager.
    nonisolated static func sharesLogin(_ host: String, with top: String) -> Bool {
        if host == top { return true }
        let key = { (l: [String: Any]) in "\(l["host"] ?? "")\u{0}\(l["user"] ?? "")" }
        return !Set(LoginStore.list(host: top).map(key)).isDisjoint(with: LoginStore.list(host: host).map(key))
    }

    /// The frame holding the login form: the page's own if it has one (nil), else the first embedded frame that may be filled.
    /// With `user` (and `id`, when one login is meant), another host's frame must be one that very login is saved for.
    func loginFormFrame(user: String? = nil, id: Int? = nil) async -> (found: Bool, frame: WKFrameInfo?) {
        let js = loginFormJS + "return !!(findLogin().password || findLogin().username);"
        func hasForm(_ frame: WKFrameInfo?) async -> Bool {
            (try? await Drive.call(self, js, frame: frame)) as? Bool == true
        }
        if await hasForm(nil) { return (true, nil) }
        guard let top = secureHost else { return (false, nil) }
        // The form first, then the password manager, off the main thread: this runs on every page
        // load, and a page may have dozens of frames.
        for f in ((try? await Drive.frames(self)) ?? []) where f.parent != nil && f.info.securityOrigin.protocol == "https" {
            guard await hasForm(f.info) else { continue }
            let host = f.info.securityOrigin.host.lowercased()
            let fits = await Task.detached {
                guard Tab.sharesLogin(host, with: top) else { return false }
                guard host != top, let user else { return true }
                let mine = id.map { [$0] } ?? LoginStore.ids(host: top, user: user)
                return mine.isEmpty || Set(mine).isSubset(of: LoginStore.ids(host: host, user: user))   // empty: typed in, not saved
            }.value
            if fits { return (true, f.info) }
        }
        return (false, nil)
    }

    /// Shows a filled key in the toolbar when the page has a login form.
    func markLoginForm() async {
        guard passwordsItem != nil else { return }
        let has = await loginFormFrame().found
        passwordsItem?.image = NSImage(systemSymbolName: has ? "key.fill" : "key", accessibilityDescription: "Sign in")
    }

    /// Fills the login form and, with `submit`, presses its sign-in. Returns what the page script
    /// says it did ("Filled username and password and signed in"), which is also the window's subtitle.
    /// `origin` ("https://host") is the site the login was approved for: see `rightPageJS`.
    @discardableResult
    func fillLogin(user: String, pass: String, id: Int? = nil, submit: Bool, on origin: String) async -> String? {
        if let host = URL(string: origin)?.host()?.lowercased() {
            lastFilledLogin = (host, user, pass)
            if !pass.isEmpty { codeLogin = (host, user, Date()) }
        }
        let (found, frame) = await loginFormFrame(user: user, id: id)
        guard found else {
            window.subtitle = "No login form found on this page"
            return "No login form found on this page"
        }
        let result = try? await webView.callAsyncJavaScript(rightPageJS + loginFormJS + fillJS,
                                                            arguments: ["user": user, "pass": pass, "submit": submit, "origin": Tab.origin(of: frame) ?? origin],
                                                            in: frame, contentWorld: .defaultClient)
        if let message = result as? String { window.subtitle = message }
        // A sign-in that asks for its code on the same page, without a load (hopper#1309).
        if submit, !pass.isEmpty { Task { try? await Task.sleep(for: .seconds(1)); await self.fillCode() } }
        return result as? String
    }

    /// What `toque signin` answers after a fill: never "signed in" when the page's form was held
    /// back because sending it would have put the password in the address (hopper#2213).
    private func signedIn(_ how: String, as user: String, said: String?) throws -> String {
        if said == Tab.pageChanged { throw CoreError("the page changed; nothing filled") }
        if said == "No login form found on this page" { throw CoreError("no login form found on this page; nothing filled") }
        if said?.contains("no sign-in button") == true { throw CoreError("filled as \(user), but not signed in: found no sign-in button after the fields. Press the page's own") }
        guard let said, said.contains("the form itself was not sent") else { return "\(how); signed in as \(user)" }
        if said.contains("not signed in") {
            throw CoreError("filled as \(user), but not signed in: sending this page's form would have put the password in its address. The user presses its sign-in button")
        }
        return "\(how); filled as \(user) and pressed the sign-in button. The form itself was not sent (it would have put the password in the address): check that the page signed in"
    }

    static let pageChanged = "The page changed; nothing filled"

    /// An embedded frame's origin as `rightPageJS` checks it; nil for the page itself.
    static func origin(of frame: WKFrameInfo?) -> String? {
        frame.map { "\($0.securityOrigin.protocol)://\($0.securityOrigin.host.lowercased())" }
    }

    /// True while a password field on the page, or in any frame on it, holds a value, or a PIN Toque
    /// filled (PIN.swift) is still there; `toque eval` refuses then.
    func passwordIsFilled() async -> Bool {
        let js = "const p = globalThis.__toquePins ||= []; for (const e of document.querySelectorAll('input[type=password]')) if (!p.includes(e)) p.push(e); return [...document.querySelectorAll('input[type=password]')].some(e => e.value.length > 0) || (globalThis.__toquePins || []).some(e => e.isConnected && e.value.length > 0)"
        if ((try? await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .defaultClient)) as? Bool) ?? true { return true }
        for f in ((try? await Drive.frames(self)) ?? []) where f.parent != nil {
            if (try? await webView.callAsyncJavaScript(js, arguments: [:], in: f.info, contentWorld: .defaultClient)) as? Bool == true { return true }
        }
        return false
    }
}

/// First in every script that puts a secret into a page: it does nothing unless the document it
/// runs in is on `origin`, the site the secret was approved for. The checks in Swift come before and
/// cannot be enough: `webView.url` names the next address while the last page is still there and
/// listening, and a page can go elsewhere between a check and the fill (23 December 2026).
let rightPageJS = """
if (location.protocol + '//' + location.hostname.replace(/[\\[\\]]/g, '').toLowerCase() !== origin) return '\(Tab.pageChanged)';

"""

/// `secret(fields)`: remembers fields Toque filled, so eval, shot and snapshot treat them as secret
/// even once the page shows the password as text ("Show password").
let secretFieldsJS = #"""
function secret(fields) {
  globalThis.__toquePins = (globalThis.__toquePins || []).filter((e) => e.isConnected && !fields.includes(e)).concat(fields);
}

"""#

/// Finds the visible password field and the username field before it (or a lone username field,
/// for sign-ins that ask for the email first). Runs in the app's own script world.
let loginFormJS = idFieldJS + secretFieldsJS + #"""
function visible(e) {
  const r = e.getBoundingClientRect(), s = getComputedStyle(e);
  return r.width > 1 && r.height > 1 && s.visibility !== 'hidden' && s.display !== 'none' && !e.disabled;
}
function findLogin() {
  const inputs = [...document.querySelectorAll('input')].filter(visible);
  // A field for an identity number (an SSN drawn as a password field) is never a login's (IdentityFill.swift).
  const password = inputs.find(e => e.type === 'password' && !idField(e));
  const userish = e => ['text', 'email', 'tel', ''].includes(e.type) && !idField(e) &&
    !/search|captcha|otp|code/i.test(e.name + ' ' + e.id + ' ' + (e.autocomplete || ''));
  let username = null;
  if (password) {
    const before = inputs.slice(0, inputs.indexOf(password)).filter(userish);
    username = before[before.length - 1] || null;
  } else {
    username = inputs.find(e => /username|email/i.test(e.autocomplete || '') || e.type === 'email') ||
               inputs.find(e => userish(e) && /user|login|email|id/i.test(e.name + ' ' + e.id + ' ' + e.placeholder)) || null;
  }
  return { username, password };
}
// A field that takes a new password: marked new-password, one of two password fields (a password
// and its confirmation), or named for a new or chosen password. Never one marked current-password.
function isNewPassword(e) {
  if (!e || e.tagName !== 'INPUT' || e.type !== 'password' || !visible(e) || idField(e)) return false;
  if (e === globalThis.__toqueNew) return true;   // named by `toque password new --field`
  const ac = (e.autocomplete || '').toLowerCase();
  if (ac === 'new-password') return true;
  if (ac === 'current-password') return false;
  if (/current|old|existing/i.test([e.name, e.id, e.placeholder, e.getAttribute('aria-label'), ...[...(e.labels || [])].map((l) => l.textContent)].join(' '))) return false;
  if ([...document.querySelectorAll('input[type=password]')].filter((x) => visible(x) && !idField(x)).length >= 2) return true;
  return /new|create|choose|confirm|sign.?up|register/i.test([e.name, e.id, e.placeholder, e.getAttribute('aria-label')].join(' '));
}
// What a control says, in plain lower-case words.
function saidBy(e) { return e ? [e.textContent, e.value, e.getAttribute('aria-label')].map((s) => (s || '').replace(/[^\p{L}\p{N}\s]/gu, ' ').replace(/\s+/g, ' ').trim().toLowerCase()).filter(Boolean) : []; }
const SIGN_IN = /^(log ?in|log ?on|sign ?in|sign ?on|anmelden|einloggen|connexion|se connecter|logga in|log ind|logg inn|inloggen|aanmelden|iniciar sesi[oó]n|acceder|entrar|accedi|zaloguj si[eę]|kirjaudu)$/;
const ANOTHER_ACT = /delete|remove|close|cancel|change|update|save|confirm|register|sign ?up|create|join|pay|transfer|invite|subscribe|send|reset|deactivate/;
// The control that sends the form the field is in: the form's own, else the first after the field.
function sendControl(field) {
  const kinds = 'button[type=submit], input[type=submit], input[type=image], button:not([type])';
  if (field.form) return field.form.querySelector(kinds) || signInControlAfter(field);
  return signInControlAfter(field) || [...document.querySelectorAll(kinds)].find((e) => visible(e) && !e.form &&
    (field.compareDocumentPosition(e) & Node.DOCUMENT_POSITION_FOLLOWING)) || null;
}
// Whether the page asks to sign in, and not for a password to confirm something, or an address to
// invite or subscribe: nothing is sent by itself unless this holds. `stepped`: this site's
// username step was sent a moment ago, so a password alone is its second step.
function isSignIn(stepped) {
  const { username, password } = findLogin(), field = password || username;
  if (!field) return false;
  const says = saidBy(sendControl(field));
  if (says.some((s) => ANOTHER_ACT.test(s))) return false;
  const plain = says.some((s) => SIGN_IN.test(s));
  const place = [location.hostname, location.pathname, field.form && field.form.getAttribute('action'), field.form && field.form.id, field.form && field.form.name].join(' ');
  const hint = /log-?_?[io]n|sign-?_?[io]n|auth|sso|saml|\bcas\b|\bidp?\b|session|account/i.test(place);
  if (password) {
    if (isNewPassword(password) || [...document.querySelectorAll('input[autocomplete~=new-password]')].some(visible)) return false;
    return username ? plain || hint || /current-password/.test(password.autocomplete || '') : plain || stepped;
  }
  return /username/.test(username.autocomplete || '') || plain || hint;
}
// The first visible control after a field whose whole label is a sign-in word ("Log In", "Sign in",
// "Continue"), so "Log in using Another Service" and a header's "Log In" link before the form are skipped.
function signInControlAfter(field) {
  const word = /^(log\s*in|log\s*on|sign\s*in|sign\s*on|continue|next|submit|go|ok|enter)$/i;
  const says = s => word.test((s || '').replace(/[^\p{L}\p{N}\s]/gu, ' ').replace(/\s+/g, ' ').trim());
  return [...document.querySelectorAll('a, button, input[type=button], [role=button]')]
    .find(e => visible(e) && (field.compareDocumentPosition(e) & Node.DOCUMENT_POSITION_FOLLOWING) &&
               [e.textContent, e.value, e.getAttribute('aria-label')].some(says)) || null;
}
"""#

let putJS = #"""
function put(e, v) {
  e.focus();
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  setter.call(e, v);
  e.dispatchEvent(new Event('input', { bubbles: true }));
  e.dispatchEvent(new Event('change', { bubbles: true }));
}

"""#
let fillJS = putJS + #"""
const f = findLogin();
const done = [];
if (f.username && user) { put(f.username, user); done.push('username'); }
if (f.password && pass) { secret([f.password]); put(f.password, pass); done.push('password'); }
if (!done.length) return 'No login form found on this page';
const last = f.password && pass ? f.password : f.username;
last.focus();
if (submit) {
  const form = last.form;
  // Without a form, only what follows the field: the page's first button is its menu or its search.
  const button = form ? form.querySelector('button[type=submit], input[type=submit], input[type=image], button:not([type])') : null;
  const send = sendControl(last);
  if (!form && !send) return 'Filled ' + done.join(' and ') + '; not signed in (no sign-in button found)';
  // No submit button: a sign-in drawn as a link or a script button (one site's "Log In" sets the
  // form's login action before posting it). Click the first such control after the field, as a person
  // would; posting the bare form instead sends the page's form without the sign-in (hopper#2027).
  const control = button ? null : send;
  // A filled password is never sent as a GET: that would put it in the page's address, and so in
  // the history and the site's log. Some sign-ins leave the form's own sending to the browser and
  // sign in from the button's click instead (a form with no method, so a GET; hopper#2213). While we
  // press the button, a sending of such a form that no script of the page has stopped is stopped
  // here. The check sits on the window, where an event arrives after every handler of the page's.
  let stopped = false;
  const guard = (e) => {
    const t = e.target;
    if (e.defaultPrevented || !(t instanceof HTMLFormElement) || (t.method || 'get').toLowerCase() !== 'get') return;
    if (![...t.querySelectorAll('input[type=password]')].some((x) => x.value.length > 0)) return;
    e.preventDefault();
    stopped = true;
  };
  window.addEventListener('submit', guard);
  setTimeout(() => window.removeEventListener('submit', guard), 5000);
  if (control) control.click();
  else if (form && form.requestSubmit) form.requestSubmit(button || undefined);
  else if (button) button.click();
  const unsent = 'the form itself was not sent: that would have put the password in the address';
  if (stopped && button) {
    // The page did not take the form's submit: click its button, as a person would. If the click
    // only sends the same form again, that is stopped again. Whether the page's own script signed
    // in from the click cannot be seen from here, so the message says only what was done.
    stopped = false;
    button.click();
    if (stopped) return 'Filled ' + done.join(' and ') + ' and pressed the sign-in button (' + unsent + ')';
    return 'Filled ' + done.join(' and ') + ' and signed in';
  }
  if (stopped) return 'Filled ' + done.join(' and ') + '; not signed in (' + unsent + '). Press its sign-in button yourself';
  return 'Filled ' + done.join(' and ') + ' and signed in';
}
return 'Filled ' + done.join(' and ');
"""#
