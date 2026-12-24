import BrowserCore
import Foundation
import WebKit

// PINs from the password manager (hopper#2078, 28 November 2026). A chat app may ask for a six-digit PIN in
// six one-digit boxes to restore chat history. A PIN is a login named with the word PIN
// (`LoginStore.isPIN`), its password the PIN, linked by the user to the sites that ask for it
// in the password manager. `toque pin [lNN]` fills it into the page's PIN field, or its run of
// one-character boxes, behind the same gate as `toque signin` (Touch ID unless the password manager is
// unlocked, or the login allowed once from the phone). The PIN goes the password manager → app → page, as a
// password does; Claude gets back only the outcome. Never submits (a page may send itself once
// every box is full). Afterwards the filled fields are marked in the app's script world, so
// snapshot masks them and eval, page-world scripts, storage, shots and PDFs refuse while they hold
// a value, as for a filled password.

extension Tab {
    /// `toque pin [lNN]`: fill a PIN saved in the password manager for this site.
    func claudePIN(_ ref: String?) async throws -> String {
        guard let url = webView.url, url.scheme == "https", let host = url.host()?.lowercased() else {
            throw CoreError("pin works only on an https page")
        }
        let pins = LoginStore.pins(host: host)
        let chosen: (id: Int, name: String)
        if let ref {
            guard ref.first == "l", let id = Int(ref.dropFirst()) else { throw CoreError("pin [lNN]: name a PIN by its \(LoginStore.name) ref") }
            guard let p = pins.first(where: { $0.id == id }) else {
                throw CoreError("\(ref) is not a PIN offered on \(host)" + (pins.isEmpty ? "" : "; PINs here: " + pins.map { "l\($0.id) (\($0.name))" }.joined(separator: ", ")))
            }
            chosen = p
        } else if pins.count == 1 {
            chosen = pins[0]
        } else if pins.isEmpty {
            throw CoreError("no PIN in \(LoginStore.name) for \(host): a PIN is a login named with the word PIN, and the user links it to the site there (\(Store.siteHost(host)))")
        } else {
            throw CoreError("several PINs on \(host); name one: " + pins.map { "l\($0.id) (\($0.name))" }.joined(separator: ", "))
        }
        // Look for the field before asking the user anything.
        let place = await pinFrame(id: chosen.id)
        guard place.found else { throw CoreError("no empty PIN field on this page") }

        window.subtitle = "Claude is filling a PIN"
        let pin: String
        if !Unlock.isUnlocked, LoginStore.heldOnce == chosen.id {
            pin = try await Unlock.secret(host: host, user: "", id: chosen.id)
        } else {
            guard await Unlock.check(reason: "let Claude fill your PIN \(chosen.name) on \(host)") else {
                window.subtitle = "Declined"
                throw CoreError("locked, and the user did not approve")
            }
            do { pin = try await Unlock.secret(host: host, user: "", id: chosen.id) } catch {
                window.subtitle = Unlock.why(error)
                throw CoreError("\(LoginStore.name) is unlocked but gave no PIN: \((error as? CoreError)?.message ?? "\(error)")")
            }
        }
        guard !pin.isEmpty else { throw CoreError("l\(chosen.id) has no PIN saved") }
        guard secureHost == host else { throw CoreError("the page changed; nothing filled") }
        let result = (try? await webView.callAsyncJavaScript(rightPageJS + secretFieldsJS + pinJS + "return fillPIN(pin);",
                                                             arguments: ["pin": pin, "origin": Tab.origin(of: place.frame) ?? "https://\(host)"],
                                                             in: place.frame, contentWorld: .defaultClient)) as? String
            ?? "Could not fill the PIN"
        window.subtitle = result
        return result
    }

    /// The frame holding an empty PIN field: the page's own (nil) first, then an https frame of the
    /// page's host or of a host this same PIN is offered on.
    func pinFrame(id: Int) async -> (found: Bool, frame: WKFrameInfo?) {
        let js = pinJS + "return pinField() ? 1 : 0"
        let top = webView.url?.host()?.lowercased() ?? ""
        let subframes = ((try? await Drive.frames(self)) ?? []).filter { f in
            guard f.parent != nil, f.info.securityOrigin.protocol == "https" else { return false }
            let h = f.info.securityOrigin.host.lowercased()
            return h == top || LoginStore.pins(host: h).contains { $0.id == id }
        }
        for frame in [nil] + subframes.map(\.info) {
            if (try? await webView.callAsyncJavaScript(js, arguments: [:], in: frame, contentWorld: .defaultClient)) as? Int == 1 {
                return (true, frame)
            }
        }
        return (false, nil)
    }

    /// True while a PIN Toque filled shows as text on the page or in a frame (not a password field):
    /// `shot` and `pdf` refuse then.
    func pinIsShown() async -> Bool {
        let js = "return (globalThis.__toquePins || []).some(e => e.isConnected && e.value && e.type !== 'password')"
        if (try? await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .defaultClient)) as? Bool == true { return true }
        for f in ((try? await Drive.frames(self)) ?? []) where f.parent != nil {
            if (try? await webView.callAsyncJavaScript(js, arguments: [:], in: f.info, contentWorld: .defaultClient)) as? Bool == true { return true }
        }
        return false
    }
}

/// `pinField()`: the empty PIN field, or the run of one-character boxes, or null. `fillPIN(pin)`
/// types it in and says what happened, never the PIN. Runs in the app's own script world.
let pinJS = #"""
function pinField() {
  const shown = (e) => { const r = e.getBoundingClientRect(), s = getComputedStyle(e);
    return r.width > 1 && r.height > 1 && s.visibility !== 'hidden' && s.display !== 'none' && !e.disabled && !e.readOnly; };
  const inputs = [...document.querySelectorAll('input')].filter((e) => ['text', 'tel', 'number', 'password', ''].includes(e.type) && shown(e));
  const digitish = (e) => e.inputMode === 'numeric' || e.type === 'tel' || e.type === 'number' || (e.autocomplete || '').toLowerCase() === 'one-time-code';
  // A run of boxes: one character each (maxlength 1, or narrow numeric boxes without one).
  let boxes = inputs.filter((e) => e.maxLength === 1);
  if (boxes.length < 4) boxes = inputs.filter((e) => digitish(e) && e.getBoundingClientRect().width < 80);
  if (boxes.length >= 4 && boxes.length <= 8) return boxes.every((e) => !e.value) ? boxes : null;
  const words = (e) => [e.name, e.id, e.placeholder, e.getAttribute('aria-label'), e.autocomplete,
    ...[...(e.labels || [])].map((l) => l.textContent)].join(' ');
  const one = inputs.find((e) => /(^|[^a-z0-9])pin([^a-z0-9]|$)|pin.?code|passcode/i.test(words(e))) ||
              inputs.find((e) => (e.autocomplete || '').toLowerCase() === 'one-time-code') ||
              (inputs.length === 1 && digitish(inputs[0]) ? inputs[0] : null);
  return one && !one.value ? [one] : null;
}
function fillPIN(pin) {
  const f = pinField();
  if (!f) return 'No empty PIN field on this page';
  const chars = [...pin];
  if (f.length > 1 ? f.length !== chars.length : (f[0].maxLength > 0 && f[0].maxLength < chars.length)) {
    return 'The PIN does not fit the field on this page; nothing filled';
  }
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  const key = (e, type, ch) => e.dispatchEvent(new KeyboardEvent(type, { key: ch, code: /\d/.test(ch) ? 'Digit' + ch : 'Key' + ch.toUpperCase(),
    bubbles: true, cancelable: true, composed: true }));
  // As a key at a time: keydown, beforeinput, the value, input, keyup (React reads the value setter
  // and the input event; split boxes often move on at keydown or input).
  const type = (e, ch, before) => {
    if (document.activeElement !== e) e.focus();
    key(e, 'keydown', ch);
    key(e, 'keypress', ch);
    e.dispatchEvent(new InputEvent('beforeinput', { inputType: 'insertText', data: ch, bubbles: true, cancelable: true, composed: true }));
    setter.call(e, before + ch);
    e.dispatchEvent(new InputEvent('input', { inputType: 'insertText', data: ch, bubbles: true, composed: true }));
    key(e, 'keyup', ch);
  };
  if (f.length === 1) {
    let sofar = '';
    for (const ch of chars) { type(f[0], ch, sofar); sofar += ch; }
  } else {
    f.forEach((e, i) => type(e, chars[i], ''));
  }
  f.forEach((e) => e.dispatchEvent(new Event('change', { bubbles: true })));
  secret(f);
  const ok = f.length === 1 ? f[0].value === pin : f.every((e, i) => e.value === chars[i]);
  return ok ? 'Filled the PIN' + (f.length > 1 ? ' (' + f.length + ' boxes)' : '') + '; not sent'
            : 'Typed the PIN, but the page shows something else; check it';
}
"""#
