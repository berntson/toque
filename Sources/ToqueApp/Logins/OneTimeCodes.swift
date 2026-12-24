import BrowserCore
import Foundation
import WebKit

// Two-factor codes (hopper#1309, the user's yes on hopper#585, 7 November 2026). After Toque fills a
// saved password, the page that asks for a one-time code next (a field marked one-time-code, or
// named for a code, or six one-digit boxes) gets the login's code from the password manager's socket `code`,
// which answers only Toque and only while unlocked. Toque fills it and never sends the form: the
// Verify click stays with whoever signed in. Only within five minutes of the password, on the same
// site, once per sign-in, and only for a login that has a code in the password manager.

extension Tab {
    static let codeWindow: TimeInterval = 300

    /// Looks for a one-time-code field and fills the code of the login just used here. Pages
    /// that draw the field by script are looked at again, each second for ten.
    func fillCode(tries: Int = 10) async {
        guard let pending = codeLogin, Date().timeIntervalSince(pending.at) < Tab.codeWindow, !isPrivate,
              let host = secureHost, Store.siteHost(host) == Store.siteHost(pending.host) else { return }
        let url = webView.url
        let found = (try? await webView.callAsyncJavaScript(oneTimeCodeJS + "return codeField() ? codeField().length : 0",
                                                           arguments: [:], contentWorld: .defaultClient)) as? Int ?? 0
        guard found > 0 else {
            if tries > 1 {
                try? await Task.sleep(for: .seconds(1))
                if webView.url == url { await fillCode(tries: tries - 1) }
            }
            return
        }
        guard codeLogin != nil else { return }   // another look (a load and the submit) got here first
        codeLogin = nil   // once per sign-in, whatever the password manager says
        guard var c = await Task.detached(operation: { LoginStore.code(host: pending.host, user: pending.user) }).value else { return }
        // A code about to expire: wait for the next one rather than fill one that dies in the field.
        if c.remaining < 3 {
            try? await Task.sleep(for: .seconds(Double(c.remaining) + 0.5))
            guard let next = await Task.detached(operation: { LoginStore.code(host: pending.host, user: pending.user) }).value else { return }
            c = next
        }
        if let said = await putCode(c.code, on: host) { window.subtitle = said }
    }

    /// Fills the page's empty code field (or boxes) with `code`; never sends it. What it did, or nil.
    func putCode(_ code: String, on host: String) async -> String? {
        guard secureHost == host else { return nil }
        return try? await webView.callAsyncJavaScript(rightPageJS + oneTimeCodeJS + """
            const f = codeField(); if (!f) return 'No code field on this page';
            const put = (e, v) => {
              e.focus();
              Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(e, v);
              e.dispatchEvent(new Event('input', { bubbles: true }));
              e.dispatchEvent(new Event('change', { bubbles: true }));
            };
            if (f.length === 1) put(f[0], code); else f.forEach((e, i) => put(e, code[i] || ''));
            return 'Filled the two-factor code';
            """, arguments: ["code": code, "origin": "https://\(host)"], contentWorld: .defaultClient) as? String
    }
}

/// `codeField()`: the empty, visible field (or the row of one-digit boxes) a page asks a one-time
/// code in, or null. Runs in the app's own script world.
let oneTimeCodeJS = #"""
function codeField() {
  const shown = (e) => { const r = e.getBoundingClientRect(), s = getComputedStyle(e);
    return r.width > 1 && r.height > 1 && s.visibility !== 'hidden' && s.display !== 'none' && !e.disabled && !e.readOnly; };
  const inputs = [...document.querySelectorAll('input')].filter((e) => ['text', 'tel', 'number', ''].includes(e.type) && shown(e));
  const words = (e) => [e.name, e.id, e.placeholder, e.getAttribute('aria-label'), e.autocomplete].join(' ');
  const one = inputs.find((e) => (e.autocomplete || '').toLowerCase() === 'one-time-code' && e.maxLength !== 1) ||
              inputs.find((e) => e.maxLength !== 1 && !/^cc-/i.test(e.autocomplete || '') &&
                (/(^|[\s_-])(otp|totp|2fa|mfa|code)([\s_-]|$)/i.test(e.name + ' ' + e.id) && !/promo|coupon|gift|voucher|discount|referral|invit|post(al)?|zip|country|area|dial/i.test(words(e)) ||
                 /one.?time|verification.?code|security.?code|auth(entication)?.?code|passcode|\b(otp|totp|2fa|mfa)\b/i.test(words(e))));
  if (one) return one.value ? null : [one];
  const boxes = inputs.filter((e) => e.maxLength === 1);
  if (boxes.length >= 6 && boxes.length <= 8 && boxes.every((e) => !e.value)) return boxes;
  return null;
}
"""#
