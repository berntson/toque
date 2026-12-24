import AppKit
import BrowserCore
import WebKit

// Changing a password for the user (hopper#942): `toque password change` on a site's own change-password
// page fills the current password, makes a new one, saves it over the old and fills it in. The password
// manager gives the current one behind the same Touch ID as a sign-in, Claude sees neither, and nothing is
// sent: the site's button is pressed by whoever asked, after a look at the page. A site that refuses the
// new password leaves the saved one wrong, so `--undo` puts the old one back.

/// `changeForm()`: the fields of a change-password form, `{ current, fresh }`, or null. The current one is
/// marked or named as such, or is the first of three; one that cannot be told apart is never guessed.
private let changeFormJS = #"""
function changeForm() {
  const all = [...document.querySelectorAll('input[type=password]')].filter((e) => visible(e) && !e.readOnly && !idField(e));
  const mark = (e) => (e.autocomplete || '').toLowerCase();
  const says = (e) => [e.name, e.id, e.placeholder, e.getAttribute('aria-label'), ...[...(e.labels || [])].map((l) => l.textContent)].join(' ');
  const others = all.filter((e) => mark(e) !== 'new-password');
  const current = all.find((e) => mark(e) === 'current-password') || others.find((e) => /current|existing|\bold|old.?pass/i.test(says(e))) ||
    (others.length === 1 && all.length > 1 ? others[0] : others.length === 3 ? others[0] : null);
  const fresh = all.filter((e) => e !== current);
  return current && (fresh.length === 1 || fresh.length === 2) ? { current, fresh } : null;
}
"""#

extension Tab {
    /// `toque password change [USER | lNN] [--rules RULES]`.
    func claudeChangePassword(user given: String?, rules said: String?) async throws -> String {
        guard let host = secureHost else { throw CoreError("password change works only on an https page") }
        let (user, pinned) = try chooseLogin(given, host: host)
        guard let id = pinned ?? LoginStore.ids(host: host, user: user).first, LoginStore.hasPassword(host: host, user: user) else {
            throw CoreError("no saved password for \(user) on \(host)")
        }
        let probe = loginFormJS + changeFormJS + """
            const f = changeForm();
            if (!f) return [-1, ''];
            const max = Math.min(...f.fresh.map((e) => e.maxLength > 0 ? e.maxLength : 9999));
            return [max === 9999 ? 0 : max, f.fresh[0].getAttribute('passwordrules') || ''];
            """
        let found = (try? await webView.callAsyncJavaScript(probe, arguments: [:], contentWorld: .defaultClient)) as? [Any] ?? []
        guard let max = found.first as? Int, max >= 0 else {
            throw CoreError("no change-password form on this page (the current password and a new one); nothing filled or changed")
        }
        let rules = [found.dropFirst().first as? String, said].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        guard await Unlock.check(reason: "let Claude change your password on \(host) for \(user)") else { throw CoreError("locked, and the user did not approve") }
        let old: String
        do { old = try await Unlock.secret(host: host, user: user, id: id) } catch {
            throw CoreError("\(LoginStore.name) gave no password, so nothing was changed: \((error as? CoreError)?.message ?? "\(error)")")
        }
        let new = LoginStore.generate(host: host, rules: rules.isEmpty ? nil : rules, maxLength: max > 0 ? max : nil) ?? StrongPassword.make(maxLength: max > 0 ? max : nil)
        guard !old.isEmpty, new != old else { throw CoreError("no new password was made; nothing changed") }
        // The page may have moved on while Touch ID was up: nothing is saved unless the form is still there.
        let still = (try? await webView.callAsyncJavaScript(rightPageJS + loginFormJS + changeFormJS + "return !!changeForm();",
                                                            arguments: ["origin": "https://\(host)"], contentWorld: .defaultClient)) as? Bool ?? false
        guard secureHost == host, still else { throw CoreError("the page changed; nothing filled or changed") }
        // Saved first: a password on the site that is saved nowhere would lock the user out.
        guard LoginStore.save(host: host, user: user, pass: new, by: "claude", id: id) else { throw CoreError("\(LoginStore.name) didn't save the new password; nothing filled") }
        let filled = (try? await webView.callAsyncJavaScript(rightPageJS + loginFormJS + changeFormJS + """
            const f = changeForm();
            if (!f) return 0;
            secret([f.current, ...f.fresh]);
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
            const put = (e, v) => {
              e.focus(); setter.call(e, v);
              e.dispatchEvent(new Event('input', { bubbles: true }));
              e.dispatchEvent(new Event('change', { bubbles: true }));
              e.blur();
            };
            put(f.current, was);
            for (const e of f.fresh) put(e, pass);
            return 1 + f.fresh.length;
            """, arguments: ["was": old, "pass": new, "origin": "https://\(host)"], contentWorld: .defaultClient)) as? Int ?? 0
        guard filled > 0 else {
            do { try LoginStore.restore(id: id, by: "claude") } catch {
                throw CoreError("the page changed and nothing was filled, but the new password is saved: put the old one back with toque password change l\(id) --undo")
            }
            throw CoreError("the page changed; nothing filled, and the saved password is the old one again")
        }
        lastFilledLogin = (host, user, new)
        window.subtitle = "Claude filled a new password (saved in \(LoginStore.name))"
        return "filled the current password and a new \(new.count)-character one\(rules.isEmpty ? "" : " meeting \(rules)") for \(user) on \(host), and saved the new one in \(LoginStore.name); nothing submitted. "
            + "If the site refuses it: toque password change l\(id) --undo puts the old one back"
    }

    /// `toque password change [USER | lNN] --undo`: the site refused the new password, so the saved one is the old one again.
    func claudeUndoPasswordChange(user given: String?) async throws -> String {
        guard let host = secureHost else { throw CoreError("password change works only on an https page") }
        let (user, pinned) = try chooseLogin(given, host: host)
        guard let id = pinned ?? LoginStore.ids(host: host, user: user).first else { throw CoreError("no saved login for \(user) on \(host)") }
        guard await Unlock.check(reason: "let Claude put back your earlier password for \(host)") else { throw CoreError("locked, and the user did not approve") }
        try await Task.detached { try LoginStore.restore(id: id, by: "claude") }.value
        return "\(LoginStore.name) has the earlier password for \(user) on \(host) again (the other one is in its history)"
    }
}
