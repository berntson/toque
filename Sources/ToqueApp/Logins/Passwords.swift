import AppKit
import BrowserCore
import WebKit

// Logins as Safari offers them, started only by the user's own clicks and keys:
// - A click (or Tab) into a login field on a site with saved logins shows them under the field;
//   picking one asks Touch ID and fills the form. With logins.oneClick (22 October 2026),
//   a site with one saved login skips the menu: the click asks Touch ID at once, then fills and
//   signs in. Cancelling Touch ID, or a second click soon after (the sign-in failed), shows the menu.
// - Signing in with a login the browser does not know, or a new password for one it does, offers
//   to save it in a sheet on the window. The password waits in memory until there is an answer.
// - A username sent on its own, when the sign-in then goes on at another site (Microsoft sending
//   a work account to its organization's sign-in page), is offered for saving by itself.
// - Sites in logins.autoSignIn (24 October 2026) sign in by themselves, in the user's tabs and
//   Claude's: when the page shows a login form, the one saved login (LoginStore.autoAccount) is filled and sent, after Touch ID
//   unless the password manager is unlocked. The username goes in first, so the fingerprint is
//   the only step. The same step back within two minutes means it failed: it stops, so a wrong
//   password is never sent again and again.
// All of this works in embedded frames too (Hopper #639): a sign-in form in a frame of the same
// site by the password manager's rules (a company's own sign-in host) is watched and filled like the
// page's own; another site's frame is ignored (Tab.loginMayFill).
// The watcher runs in its own script world ("logins"), which neither the page nor `toque eval`
// can post from, and reports only events the Mac marks as real (isTrusted). `toque click` and
// `toque key` send native events too, so the app also needs a real click or key in the web view
// within the last moment (Tab.lastRealInput, which Live.synthetic keeps clear of those).

struct PendingLogin {
    let host: String
    let user: String
    var pass: String
    let update: Bool
    let at: Date
}

let loginWatchJS = loginFormJS + oneTimeCodeJS + #"""
(() => {
  if (location.protocol !== 'https:') return;
  const post = (m) => { try { window.webkit.messageHandlers.logins.postMessage(m); } catch (e) {} };
  const field = (e) => {
    if (!e || e.tagName !== 'INPUT' || idField(e)) return null;
    const f = findLogin();
    return e === f.username || e === f.password || isNewPassword(e) ? e : null;
  };
  // What on the page says whose account this is (LoginStore.pointedTo): the username typed, hidden
  // or read-only identifier fields and data-email chips (Google's password step), and the page's text.
  const pointers = () => {
    const f = findLogin();
    const idName = /user|email|login|identifier|account/i;
    const ids = [...document.querySelectorAll('input[type=hidden], input[readonly]')]
      .filter((i) => i !== f.username && i.value && idName.test(i.name + ' ' + i.id + ' ' + (i.autocomplete || '')))
      .map((i) => i.value)
      .concat([...document.querySelectorAll('[data-email], [data-identifier]')]
        .map((d) => d.getAttribute('data-email') || d.getAttribute('data-identifier')))
      .filter(Boolean).slice(0, 20);
    return { typed: f.username ? f.username.value : '', ids, text: (document.body ? document.body.innerText : '').slice(0, 20000) };
  };
  const show = (e) => {
    const r = e.getBoundingClientRect();
    post(Object.assign({ kind: 'field', x: r.left, y: r.top, width: r.width, height: r.height,
           newPassword: isNewPassword(e), maxLength: e.maxLength > 0 ? e.maxLength : 0 }, pointers()));
  };
  // A field asking for an identity number (IdentityFill.swift): the password manager's numbers, never a login.
  const showId = (e) => {
    const r = e.getBoundingClientRect();
    post({ kind: 'idfield', x: r.left, y: r.top, width: r.width, height: r.height, idKind: idKind(e) || '' });
  };
  let open = false, tabbed = 0;
  document.addEventListener('mousedown', (ev) => {
    if (!ev.isTrusted || ev.button !== 0) return;
    if (idField(ev.target)) { open = true; showId(ev.target); return; }
    const code = ev.target.tagName === 'INPUT' ? codeField() : null;
    if (code && code.includes(ev.target)) {
      const r = code[0].getBoundingClientRect();
      open = true;
      post({ kind: 'code', x: r.left, y: r.top, width: r.width, height: r.height });
      return;
    }
    const e = field(ev.target);
    if (e) { open = true; show(e); } else if (open) { open = false; post({ kind: 'away' }); }
  }, true);
  document.addEventListener('focusin', (ev) => {
    if (ev.isTrusted && Date.now() - tabbed < 400 && idField(ev.target)) { open = true; showId(ev.target); return; }
    const e = ev.isTrusted && Date.now() - tabbed < 400 ? field(ev.target) : null;
    if (e) { open = true; show(e); }
  }, true);
  document.addEventListener('scroll', () => { if (open) { open = false; post({ kind: 'away' }); } }, true);

  // Signing in: Return in a field, a click on the form's button, or the form's own submit.
  let sent = 0;
  const capture = () => {
    const f = findLogin();
    if (!f.password || !f.password.value) {
      if (f.username && f.username.value) post({ kind: 'user', user: f.username.value });
      return;
    }
    if (Date.now() - sent < 1000) return;
    sent = Date.now();
    post({ kind: 'submit', user: f.username ? f.username.value : '', pass: f.password.value });
  };
  document.addEventListener('keydown', (ev) => {
    if (!ev.isTrusted) return;
    if (ev.key === 'Tab') { tabbed = Date.now(); if (open) { open = false; post({ kind: 'away' }); } return; }
    if (open && !['Shift', 'Meta', 'Alt', 'Control'].includes(ev.key)) { open = false; post({ kind: 'away' }); }
    if (ev.key === 'Enter' && ev.target.tagName === 'INPUT') capture();
  }, true);
  document.addEventListener('click', (ev) => {
    if (!ev.isTrusted || !ev.target.closest) return;
    const b = ev.target.closest('button, input[type=submit], input[type=image], [role=button]');
    if (!b) return;
    const submits = b.form ? (b.type === 'submit' || b.type === 'image')
                           : /sign|log|continue|next|submit|enter|verify|go/i.test(b.textContent + ' ' + (b.value || '') + ' ' + (b.getAttribute('aria-label') || ''));
    if (submits) capture();
  }, true);
  document.addEventListener('submit', (ev) => { if (ev.isTrusted) capture(); }, true);
})();
"""#

extension Tab {
    /// Hosts the user told never to offer saving for (kept by the app, out of `toque`'s reach).
    static var neverSave: Set<String> {
        get { neverSaveFile.value }
        set { neverSaveFile.value = newValue }
    }
    private static let neverSaveFile = KeptSet(Paths.home.appendingPathComponent("never-save.json"),
        old: Paths.isScratch ? [] : UserDefaults.standard.stringArray(forKey: "loginsNeverSave") ?? [])

    private var realInputJustNow: Bool { Date().timeIntervalSince(lastRealInput) < 1.5 }

    var secureHost: String? {
        guard let url = webView.url, url.scheme == "https", let h = url.host()?.lowercased(), !h.isEmpty else { return nil }
        return h
    }

    /// `frame`: the embedded frame the message came from (nil for the page itself).
    func loginMessage(_ m: [String: Any], frame: WKFrameInfo? = nil, origin: WKSecurityOrigin? = nil) {
        // The page that sent it, not `webView.url`, which may already name the next one.
        let pageHost = origin.map { $0.protocol == "https" ? $0.host.lowercased() : "" } ?? secureHost ?? ""
        if m["kind"] as? String == "idfield" { identityFieldMessage(m, frame: frame, realInput: realInputJustNow); return }
        // A field in an embedded frame: its place is in the frame, so move it into the page's viewport for the menu.
        if let frame, m["kind"] as? String == "field", realInputJustNow {
            Task {
                var m = m
                if let all = try? await Drive.frames(self),
                   let f = all.first(where: { $0.parent != nil && $0.info.request.url == frame.request.url }),
                   let o = try? await Drive.offset(self, f, in: all) {
                    m["x"] = ((m["x"] as? NSNumber)?.doubleValue ?? 0) + o.x
                    m["y"] = ((m["y"] as? NSNumber)?.doubleValue ?? 0) + o.y
                }
                m["inFrame"] = true
                loginMessage(m)
            }
            return
        }
        switch m["kind"] as? String {
        case "code":
            guard realInputJustNow, frame == nil, !pageHost.isEmpty else { return }
            let n = { (k: String) in CGFloat((m[k] as? NSNumber)?.doubleValue ?? 0) }
            codeFieldClicked(host: pageHost, field: CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height")))
        case "field":
            guard realInputJustNow, Settings.bool("logins.suggest"), case let host = pageHost, !host.isEmpty, signInSheet == nil else { return }
            let all = LoginStore.accounts(host: host)
            let n = { (k: String) in CGFloat((m[k] as? NSNumber)?.doubleValue ?? 0) }
            let field = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
            // The page is waiting for a quiet passkey sign-in (Passkeys.swift): its passkeys come first.
            let keys = m["newPassword"] as? Bool == true ? [] : passkeyChoices(host: host)
            if !keys.isEmpty {
                showLoginMenu(all, host: host, field: field, passkeys: keys)
                return
            }
            // A field for a new password (a sign-up, a change of password): offer a strong one first.
            // Not in an embedded frame, which the filling does not reach: it would save one the page never gets.
            if m["newPassword"] as? Bool == true, m["inFrame"] as? Bool != true, LoginStore.provider != nil, Settings.bool("logins.strongPasswords"), !isPrivate {
                let max = (m["maxLength"] as? NSNumber)?.intValue ?? 0
                showLoginMenu(all, host: host, field: field, strong: max > 0 ? max : Int.max)
                return
            }
            guard !all.isEmpty else { return }
            // When the page names one of them (the account Google asks to verify), offer that one; Other Login… keeps the rest.
            let saved = LoginStore.pointedTo(all, typed: m["typed"] as? String ?? "", ids: m["ids"] as? [String] ?? [],
                                             text: m["text"] as? String ?? "")
            if Settings.bool("logins.oneClick"), saved.count == 1, loginMenu == nil,
               quickFill.map({ $0.0 != host || Date().timeIntervalSince($0.1) > 30 }) ?? true {
                quickFill = (host, Date())
                Task {
                    switch await fillSaved(saved[0], host: host) {
                    case .declined: showLoginMenu(all, host: host, field: field)
                    // A username alone (an email-first sign-in): the password step comes next, so its click goes straight on too.
                    case .filled where !LoginStore.hasPassword(host: host, user: saved[0]): quickFill = nil
                    default: break
                    }
                }
                return
            }
            if let (h, at) = quickFill, h == host, Date().timeIntervalSince(at) < 2 { return }   // Touch ID is up
            showLoginMenu(quickFill.map({ $0.0 == host && Date().timeIntervalSince($0.1) <= 30 }) == true ? all : saved, host: host, field: field)   // a second click: the one-click fill failed
        case "away":
            codeWait += 1
            closeLoginMenu()
        case "user":
            guard realInputJustNow, case let host = pageHost, !host.isEmpty, let user = m["user"] as? String, !user.isEmpty else { return }
            lastLoginUser = (host, user, Date())
            if LoginStore.provider != nil, Settings.bool("logins.offerToSave"), !isPrivate, !Tab.neverSave.contains(host),
               !LoginStore.accounts(host: host).contains(user) {
                pendingUser = PendingLogin(host: host, user: user, pass: "", update: false, at: Date())
            }
        case "submit":
            guard realInputJustNow, LoginStore.provider != nil, Settings.bool("logins.offerToSave"), !isPrivate, case let host = pageHost, !host.isEmpty,
                  !Tab.neverSave.contains(host), let pass = m["pass"] as? String, !pass.isEmpty else { return }
            var user = (m["user"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if user.isEmpty, let (h, u, at) = lastLoginUser, h == host, Date().timeIntervalSince(at) < 600 { user = u }
            guard !user.isEmpty else { return }
            pendingUser = nil
            let known = LoginStore.accounts(host: host).contains(user)
            let hasPassword = known && LoginStore.hasPassword(host: host, user: user)
            if hasPassword {
                if let saved = LoginStore.password(host: host, user: user) {
                    if saved == pass { return }
                } else if let f = lastFilledLogin, f.host == host, f.user == user, f.pass == pass {
                    // the password manager is locked, so the saved password can't be read: one Toque filled in is the
                    // saved one. One typed by hand may not be, so it is offered as an update.
                    return
                }
            }
            closeLoginMenu()
            if pendingLogin?.pass.isEmpty == true { dropPendingLogin() }   // a username offer still up gives way
            pendingLogin = PendingLogin(host: host, user: user, pass: pass, update: hasPassword, at: Date())
            // Offer once the page has moved on (didFinish), or now if it signs in without loading.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingLogin != nil, !self.webView.isLoading else { return }
                    self.offerToSave()
                }
            }
        default: break
        }
    }

    // MARK: The menu under a login field

    /// `strong`: the field takes a new password (up to that many characters), so the menu offers a strong one.
    func showLoginMenu(_ users: [String], host: String, field r: CGRect, strong: Int? = nil, passkeys: [[String: Any]] = []) {
        closeLoginMenu()
        let onStrong: (() -> Void)? = strong.map { max in { [weak self] in
            guard let self else { return }
            self.closeLoginMenu()
            Task { await self.offerStrongPassword(host: host, maxLength: max == Int.max ? nil : max) }
        } }
        let onPasskey = { [weak self] (i: Int) in
            guard let self, let ask = self.passkeyAsk else { return }
            self.closeLoginMenu()
            Task { await self.usePasskey(passkeys[i], ask: ask) }
        }
        // One row for each login, not each username: two may share one (hopper#1288).
        let named = Set(users.map { $0.lowercased() }), rows = LoginStore.choices(host: host).filter { named.contains($0.user.lowercased()) }
        let menu = LoginMenu(logins: rows, unlocked: Unlock.isUnlocked, strong: onStrong,
                             passkeys: passkeys.map(Tab.accountName), onPasskey: onPasskey) { [weak self] choice in
            guard let self else { return }
            self.closeLoginMenu()
            if let c = choice { Task { await self.fillSaved(c.user, id: c.label == nil ? nil : c.id, host: host) } }
            else { self.showSignIn(nil) }
        }
        place(menu, under: r)
    }

    /// Puts a menu under a field of the page, in place of any other.
    func place(_ menu: LoginMenu, under r: CGRect) {
        closeLoginMenu()
        let v = webView, z = v.pageZoom
        let y = Live.topInset(self) + r.maxY * z
        let local = NSPoint(x: r.minX * z, y: v.isFlipped ? y : v.bounds.height - y)
        let corner = window.convertPoint(toScreen: v.convert(local, to: nil))
        let width = min(max(r.width * z, 260), 380)
        let size = menu.fittingSize(width: width)
        menu.panel.setFrame(NSRect(x: corner.x, y: corner.y - size.height - 4, width: width, height: size.height), display: true)
        window.addChildWindow(menu.panel, ordered: .above)
        loginMenu = menu
    }

    func closeLoginMenu() {
        guard let menu = loginMenu else { return }
        loginMenu = nil
        window.removeChildWindow(menu.panel)
        menu.panel.orderOut(nil)
    }

    enum FillResult { case filled, declined, stale }

    /// Fills a saved login after Touch ID, and signs in when logins.oneClick is on.
    @discardableResult
    private func fillSaved(_ user: String, id: Int? = nil, host: String) async -> FillResult {
        // A username saved alone fills without Touch ID: there is no secret in it.
        var unlocked = !LoginStore.hasPassword(host: host, user: user)
        if !unlocked { unlocked = await Unlock.check(reason: "fill your login for \(host)") }
        guard unlocked else { window.subtitle = "Not unlocked"; return .declined }
        let pass: String
        do { pass = try await Unlock.secret(host: host, user: user, id: id, byUser: true) } catch { window.subtitle = Unlock.why(error); return .declined }
        guard secureHost == host else { window.subtitle = Tab.pageChanged; return .stale }
        // Sent only when the page asks to sign in: the same field confirms deleting an account.
        let sends = Settings.bool("logins.oneClick") ? await asksToSignIn(host: host, user: user) : false
        let said = await fillLogin(user: user, pass: pass, id: id, submit: sends, on: "https://\(host)")
        if sends, pass.isEmpty { Tab.userSent[host] = Date() }
        return said == Tab.pageChanged ? .stale : .filled
    }

    // MARK: Automatic sign-in

    /// When this host last signed itself in: whether that step held the password, and whether Touch ID was declined.
    private static var autoTried: [String: (at: Date, password: Bool, declined: Bool)] = [:]

    /// Whether the login form on the page is for signing in (`isSignIn`).
    private func asksToSignIn(host: String, user: String) async -> Bool {
        let (has, frame) = await loginFormFrame(user: user)
        guard has else { return false }
        let js = loginFormJS + "return isSignIn(stepped);"
        return (try? await webView.callAsyncJavaScript(js, arguments: ["stepped": Tab.stepped(host)], in: frame, contentWorld: .defaultClient)) as? Bool ?? false
    }

    /// Whether this host's username step was sent in the last two minutes.
    private static func stepped(_ host: String) -> Bool {
        if let t = autoTried[host], !t.password, !t.declined, Date().timeIntervalSince(t.at) < 120 { return true }
        return userSent[host].map { Date().timeIntervalSince($0) < 120 } ?? false
    }
    private static var userSent: [String: Date] = [:]

    /// On a page load: signs in by itself on a site in logins.autoSignIn with one saved login.
    func autoSignIn(retry: Bool = true) async {
        guard !isPrivate, let host = secureHost, Settings.list("logins.autoSignIn").contains(host),
              signInSheet == nil, loginMenu == nil, window.attachedSheet == nil else { return }
        guard let user = await Task.detached(operation: { LoginStore.autoAccount(host: host) }).value, secureHost == host else { return }
        let usernameOnly = !LoginStore.hasPassword(host: host, user: user)
        let js = loginFormJS + "const f = findLogin(); return [!!f.username, !!f.password, isSignIn(stepped)];"
        let (has, frame) = await loginFormFrame(user: user)
        let found = has ? (try? await webView.callAsyncJavaScript(js, arguments: ["stepped": Tab.stepped(host)], in: frame, contentWorld: .defaultClient)) as? [Bool] ?? [] : []
        guard found.count == 3, found[0] || found[1] else {
            // Forms drawn by script after the load: look once more.
            if retry {
                try? await Task.sleep(for: .seconds(1.5))
                await autoSignIn(retry: false)
            }
            return
        }
        // A password asked for to confirm something, or an address to invite: not a sign-in, so left alone.
        guard found[2] else { return }
        let wantsPassword = found[1]
        if let t = Tab.autoTried[host] {
            let since = Date().timeIntervalSince(t.at)
            if t.declined, since < 600 { return }
            // An email-first sign-in may go on from the username to the password; anything else back so soon failed.
            if !t.declined, since < 120, t.password || !wantsPassword {
                window.subtitle = "Automatic sign-in stopped: the sign-in page came back"
                return
            }
        }
        Tab.autoTried[host] = (Date(), wantsPassword, false)
        // A username step, or a username saved alone: no secret, so no Touch ID (and nothing sent without a password it asks for).
        guard wantsPassword, !usernameOnly else {
            await fillLogin(user: user, pass: "", submit: !wantsPassword, on: "https://\(host)")
            return
        }
        if found[0] { await fillLogin(user: user, pass: "", submit: false, on: "https://\(host)") }
        window.subtitle = "Signing in automatically as \(user)"
        let who = owner == Person.id ? "sign in" : "let Claude's tab sign in"
        guard await Unlock.check(reason: "\(who) to \(host) as \(user)") else {
            Tab.autoTried[host] = (Date(), true, true)
            window.subtitle = "Not unlocked"; return
        }
        let pass: String
        do { pass = try await Unlock.secret(host: host, user: user) } catch { window.subtitle = Unlock.why(error); return }
        guard secureHost == host else { window.subtitle = Tab.pageChanged; return }
        await fillLogin(user: user, pass: pass, submit: true, on: "https://\(host)")
    }

    /// When this host last filled itself on load, and whether Touch ID was declined then.
    private static var loadFilled: [String: (at: Date, declined: Bool)] = [:]

    /// On a page load (logins.fillOnLoad, 31 October 2026): an ordinary sign-in page with a
    /// saved login comes up with the username in, and is never sent. The password waits for the user's first
    /// click or key on the page (`fillAtTouch`), or the Touch ID that is asked for it: until then any script on the
    /// page, an advert's too, could read it (hopper#2577). Locked, the user's visible tab asks Touch ID once (one unlock lasts a
    /// while, so the next pages fill quietly); Claude's tabs and hidden windows don't ask. A sign-up form
    /// (a new-password field) and sites in logins.autoSignIn are left alone.
    func fillOnLoad(tries: Int = 10, as known: String? = nil) async {
        guard Settings.bool("logins.fillOnLoad"), !isPrivate, let host = secureHost,
              !Settings.list("logins.autoSignIn").contains(host),
              signInSheet == nil, loginMenu == nil, window.attachedSheet == nil else { return }
        // Only a login that clearly belongs here: with several (a host many employers share), the menu asks instead (hopper#957).
        // Asked once per page load and off the main thread: this runs on every page.
        var account = known
        if account == nil { account = await Task.detached(operation: { LoginStore.autoAccount(host: host) }).value }
        guard let user = account, secureHost == host else { return }
        let js = loginFormJS + """
            const f = findLogin();
            if (f.password && isNewPassword(f.password)) return [];
            const empty = (e) => !!e && !e.value;
            if (!f.password && f.username && !isSignIn(false)) return [];
            return [!!f.username, !!f.password, empty(f.username) || !f.username, empty(f.password) || !f.password];
            """
        let (has, frame) = await loginFormFrame()
        let found = has ? (try? await webView.callAsyncJavaScript(js, arguments: [:], in: frame, contentWorld: .defaultClient)) as? [Bool] ?? [] : []
        guard found.count == 4, found[0] || found[1] else {
            // Forms drawn by script after the load (some take seconds): look again, each second for ten.
            if tries > 1, found.isEmpty == false || !has, !webView.isLoading {
                let url = webView.url
                try? await Task.sleep(for: .seconds(1))
                if webView.url == url { await fillOnLoad(tries: tries - 1, as: user) }
            }
            return
        }
        // Something typed already (or a field the page filled): leave it.
        guard found[2], found[3] else { return }
        let wantsPassword = found[1] && LoginStore.hasPassword(host: host, user: user)
        if let t = Tab.loadFilled[host], Date().timeIntervalSince(t.at) < (t.declined ? 600 : 20) { return }
        Tab.loadFilled[host] = (Date(), false)
        if found[0] { await fillLogin(user: user, pass: "", submit: false, on: "https://\(host)") }
        guard wantsPassword, secureHost == host else { return }
        if await Task.detached(operation: { LoginStore.isUnlocked }).value {
            if secureHost == host { firstTouch = (host, user) }
            return
        }
        guard owner == Person.id, window.isVisible, window.alphaValue > 0, !ghost else { return }
        guard await Unlock.check(reason: "fill your login for \(host) as \(user)") else {
            Tab.loadFilled[host] = (Date(), true); return
        }
        guard let pass = try? await Unlock.secret(host: host, user: user), secureHost == host else { return }
        await fillLogin(user: user, pass: pass, submit: false, on: "https://\(host)")
    }

    /// Puts the password in at the user's first click or key on the page, and leaves the keyboard where it was. Not
    /// over a password already there, nor beside another username. Locked since, it stays out: a click in the field asks.
    func fillAtTouch(_ login: (host: String, user: String)) async {
        let (host, user) = login
        guard signInSheet == nil, loginMenu == nil,
              let pass = await Task.detached(operation: { LoginStore.password(host: host, user: user) }).value, secureHost == host else { return }
        let (has, frame) = await loginFormFrame(user: user)
        guard has else { return }
        lastFilledLogin = (host, user, pass)
        codeLogin = (host, user, Date())
        let js = rightPageJS + loginFormJS + putJS + """
            const f = findLogin(), u = f.username && f.username.value.trim().toLowerCase();
            if (!f.password || f.password.value || isNewPassword(f.password) || (u && u !== user.toLowerCase())) return;
            const was = document.activeElement;
            secret([f.password]); put(f.password, pass);
            if (was && was !== document.body && was !== f.password) was.focus();
            """
        _ = try? await webView.callAsyncJavaScript(js, arguments: ["user": user, "pass": pass, "origin": Tab.origin(of: frame) ?? "https://\(host)"], in: frame, contentWorld: .defaultClient)
    }

    // MARK: Sign-in routes

    /// When each route's step last clicked, so a step that comes back soon (the sign-in failed) stops it.
    private static var routeTried: [String: Date] = [:]

    /// On a page load: on a step of a sign-in route (SignInRoutes) while signed out, clicks on toward
    /// the sign-in page, where automatic sign-in takes over. Never fills anything itself.
    func followSignInRoute() async {
        guard !isPrivate, let url = webView.url, let (route, index, step) = SignInRoutes.find(url),
              signInSheet == nil, loginMenu == nil, window.attachedSheet == nil else { return }
        let (cookieHost, cookieName) = route.signedInCookie
        let jar = await webView.configuration.websiteDataStore.httpCookieStore.ownCookies()
        let signedIn = jar.contains { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return c.name == cookieName && (cookieHost == d || cookieHost.hasSuffix("." + d))
        }
        guard !signedIn else { return }
        let key = "\(route.name) \(index)"
        if let t = Tab.routeTried[key], Date().timeIntervalSince(t) < 120 {
            window.subtitle = "Automatic sign-in stopped: \(route.name) came back to the same step"
            return
        }
        // Pages drawn by script put the control in after the load: look for up to ten seconds.
        let js = """
            const norm = (t) => (t || '').trim().replace(/\\s+/g, ' ').toLowerCase();
            const wants = name.split(' | ').map(norm);
            const label = (e) => norm(e.getAttribute('aria-label') || e.textContent);
            const matches = (e, w) => label(e) === w || norm(e.getAttribute('data-identifier')) === w
              || (w.includes('@') && e.hasAttribute('data-identifier') && label(e).includes(w));
            for (let i = 0; i < 20; i++) {
              const all = [...document.querySelectorAll('a, button, [role=button], [role=link], [data-identifier]')]
                .filter(e => e.getClientRects().length > 0);
              let hit = null;
              for (const w of wants) { hit = all.find(e => matches(e, w)); if (hit) break; }
              if (hit) { hit.click(); return true; }
              await new Promise(r => setTimeout(r, 500));
            }
            return false;
            """
        Tab.routeTried[key] = Date()
        window.subtitle = "Signing in automatically: \(step.click)"
        let clicked = (try? await webView.callAsyncJavaScript(js, arguments: ["name": step.click], contentWorld: .defaultClient)) as? Bool ?? false
        if !clicked { window.subtitle = "Automatic sign-in: no “\(step.click)” on this page" }
    }

    // MARK: The offer to save

    func offerToSave() {
        guard let p = pendingLogin else { return }
        // Offered on whatever page comes next: sign-ins often go straight on to another site.
        guard Date().timeIntervalSince(p.at) < 120 else { dropPendingLogin(); return }
        // Another sheet up (the sign-in sheet, a dialog): ask after the next page instead.
        guard saveSheet == nil, window.attachedSheet == nil else { return }
        let sheet = SaveLoginSheet(user: p.user, host: p.host, update: p.update, usernameOnly: p.pass.isEmpty) { [weak self] answer in
            self?.answerSave(answer)
        }
        saveSheet = sheet
        window.beginSheet(sheet.panel)
    }

    func answerSave(_ answer: SaveLoginSheet.Answer) {
        guard let p = pendingLogin else { dropPendingLogin(); return }
        switch answer {
        case .save:
            if LoginStore.save(host: p.host, user: p.user, pass: p.pass) {
                window.subtitle = p.update ? "Password updated" : p.pass.isEmpty ? "Username saved" : "Login saved"
                if !p.pass.isEmpty { Task { await markLoginForm() } }
            } else { window.subtitle = "\(LoginStore.name) didn't save it" }
        case .never:
            Tab.neverSave.insert(p.host)
        case .notNow:
            break
        }
        dropPendingLogin()
    }

    func dropPendingLogin() {
        pendingLogin?.pass = ""
        pendingLogin = nil
        if let sheet = saveSheet {
            saveSheet = nil
            window.endSheet(sheet.panel)
        }
    }
}

/// Saved logins under a login field: one row each, then "Other Login…" (the sheet).
@MainActor
final class LoginMenu: NSObject {
    let panel: NSPanel
    private let stack = NSStackView()

    /// Identity numbers under a field that asks for one: one row each, nothing else (IdentityFill.swift).
    convenience init(identities: [String], onPick: @escaping (Int) -> Void) {
        self.init(logins: [], unlocked: false, identities: identities, onIdentity: onPick) { _ in }
    }

    /// Codes that came by email or text, one row each (MessageCodeMenu.swift).
    convenience init(codes: [(title: String, detail: String)], onPick: @escaping (Int) -> Void) {
        self.init(logins: [], unlocked: false, codes: codes, onIdentity: onPick) { _ in }
    }

    init(logins: [LoginStore.Choice], unlocked: Bool, codes: [(title: String, detail: String)] = [], strong: (() -> Void)? = nil, passkeys: [String] = [], onPasskey: ((Int) -> Void)? = nil,
         identities: [String] = [], onIdentity: ((Int) -> Void)? = nil, onPick: @escaping (LoginStore.Choice?) -> Void) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.becomesKeyOnlyIfNeeded = true
        let back = NSVisualEffectView()
        back.material = .menu
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 8
        back.layer?.masksToBounds = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let strong {
            stack.addArrangedSubview(LoginMenuRow(symbol: "key.horizontal.fill", title: "Use Strong Password…", detail: "Made here, saved in \(LoginStore.name)") { strong() })
        }
        for (i, u) in passkeys.enumerated() {
            stack.addArrangedSubview(LoginMenuRow(symbol: "person.badge.key.fill", title: u,
                                                  detail: unlocked ? "Sign in with passkey" : "Sign in with passkey and Touch ID") { onPasskey?(i) })
        }
        for c in logins {
            let fill = unlocked ? "Fill" : "Fill with Touch ID"
            stack.addArrangedSubview(LoginMenuRow(symbol: "key.fill", title: c.user, detail: c.label.map { "\(fill): \($0)" } ?? fill) { onPick(c) })
        }
        for (i, label) in identities.enumerated() {
            stack.addArrangedSubview(LoginMenuRow(symbol: "person.text.rectangle", title: label, detail: "Fill with Touch ID") { onIdentity?(i) })
        }
        for (i, c) in codes.enumerated() {
            stack.addArrangedSubview(LoginMenuRow(symbol: "ellipsis.message", title: c.title, detail: c.detail) { onIdentity?(i) })
        }
        if identities.isEmpty, codes.isEmpty {
            let line = NSBox()
            line.boxType = .separator
            stack.addArrangedSubview(line)
            stack.setCustomSpacing(4, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
            stack.setCustomSpacing(4, after: line)
            stack.addArrangedSubview(LoginMenuRow(symbol: "ellipsis.circle", title: "Other Login…", detail: nil) { onPick(nil) })
        }
        for row in stack.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -10).isActive = true
        }
        back.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        ])
        panel.contentView = back
    }

    func fittingSize(width: CGFloat) -> NSSize {
        let w = stack.widthAnchor.constraint(equalToConstant: width)
        w.isActive = true
        defer { w.isActive = false }
        return NSSize(width: width, height: stack.fittingSize.height)
    }
}

/// One row: acts on mouse-down, so the page losing focus cannot close the menu first.
final class LoginMenuRow: NSView {
    private let run: () -> Void
    private var hover = false { didSet { layer?.backgroundColor = hover ? NSColor.controlAccentColor.cgColor : nil; tint() } }
    private let icon: NSImageView
    private let title: NSTextField
    private let detail: NSTextField?

    init(symbol: String, title text: String, detail sub: String?, run: @escaping () -> Void) {
        self.run = run
        icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        title = NSTextField(labelWithString: text)
        detail = sub.map { NSTextField(labelWithString: $0) }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        detail?.font = .systemFont(ofSize: 11)
        let text = NSStackView(views: [title] + (detail.map { [$0] } ?? []))
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let row = NSStackView(views: [icon, text])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
        ])
        tint()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func tint() {
        icon.contentTintColor = hover ? .white : .secondaryLabelColor
        title.textColor = hover ? .white : .labelColor
        detail?.textColor = hover ? .white.withAlphaComponent(0.8) : .secondaryLabelColor
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) { run() }
}

/// "Save this password?" as a sheet on the window, like the sign-in sheet.
@MainActor
final class SaveLoginSheet: NSObject {
    enum Answer { case save, notNow, never }
    let panel: NSPanel
    private let onAnswer: (Answer) -> Void

    init(user: String, host: String, update: Bool, usernameOnly: Bool = false, onAnswer: @escaping (Answer) -> Void) {
        self.onAnswer = onAnswer
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 10), styleMask: [.titled, .docModalWindow],
                        backing: .buffered, defer: false)
        super.init()
        let icon = NSImageView(image: NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: update ? "Update the saved password?" : usernameOnly ? "Save this username?" : "Save this password?")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let who = NSTextField(wrappingLabelWithString: update
            ? "You signed in to \(host) as \(user) with a new password."
            : usernameOnly
            ? "Save \(user) for \(host)? Next time, click the field and pick it. The sign-in went on at another site, so there is no password here."
            : "Save the password for \(user) on \(host) in \(LoginStore.name). Next time, click the login field and use Touch ID.")
        who.font = .systemFont(ofSize: 12)
        who.textColor = .secondaryLabelColor
        let never = NSButton(title: "Never for This Site", target: self, action: #selector(never(_:)))
        let notNow = NSButton(title: "Not Now", target: self, action: #selector(notNow(_:)))
        notNow.keyEquivalent = "\u{1b}"
        let save = NSButton(title: update ? "Update" : "Save", target: self, action: #selector(save(_:)))
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [never, NSView(), notNow, save])
        let header = NSStackView(views: [icon, title])
        header.spacing = 10
        let stack = NSStackView(views: [header, who, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.setCustomSpacing(18, after: who)
        for v in [who, buttons] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
        ])
        panel.contentView = content
    }

    @objc private func save(_ sender: Any?) { onAnswer(.save) }
    @objc private func notNow(_ sender: Any?) { onAnswer(.notNow) }
    @objc private func never(_ sender: Any?) { onAnswer(.never) }
}
