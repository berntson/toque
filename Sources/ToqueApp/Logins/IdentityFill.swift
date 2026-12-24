import AppKit
import BrowserCore
import WebKit

// Identity numbers from the password manager (hopper#2087, 28 November 2026): an SSN, ITIN, SIN,
// personnummer or passport number, filled the way a password is. Agents may not enter such a
// number even with the user's permission, so only the user starts a fill: a real click (or Tab) into a
// field that asks for one (`idField`) shows the numbers the password manager keeps ("Ada — SSN") under it, and
// picking one with a real click asks the password manager, which shows its own Touch ID dialog naming the person,
// the kind and the site, every time, unlocked or not. The number goes the password manager → app → page; no
// `toque` command, flag, palette entry or menu item reaches this, and the watcher's messages come
// only from the "logins" script world and only for events the Mac marks as real (Passwords.swift).
//
// The fill types into the field the user clicked, and into an empty "confirm" field of the same kind
// on the form, a key at a time in the app's script world; an SSN in three boxes (3, 2 and 4) is
// split. Filled fields join `__toquePins`, so they are masked as PIN fills are: snapshot shows •••,
// and eval, page-world scripts, storage, shots and PDFs refuse while they hold the number.

/// `idField(e)`: whether an input asks for an identity number; `idKind(e)` the kind it names
/// ("SSN", "ITIN", "SIN", "Personnummer", "Passport", or "" for a tax id that takes an SSN or ITIN).
let idFieldJS = #"""
function idWords(e) {
  const by = (e.getAttribute('aria-labelledby') || '').split(/\s+/).map((i) => document.getElementById(i)).filter(Boolean).map((x) => x.textContent);
  const legend = e.closest && e.closest('fieldset') ? (e.closest('fieldset').querySelector('legend') || {}).textContent : '';
  return [e.name, e.id, e.placeholder, e.getAttribute('aria-label'), e.autocomplete, e.getAttribute('data-testid'),
    ...[...(e.labels || [])].map((l) => l.textContent), ...by, legend || ''].join(' ').slice(0, 600);
}
function idKind(e) {
  const w = idWords(e);
  if (/\bitin\b|individual\s+taxpayer/i.test(w)) return 'ITIN';
  // The word, also inside a name such as applicantSsn or ssnConfirm, never businessName or className.
  if (/(^|[^a-z])ssn([^a-z]|$)|social[\s_-]*security/i.test(w.replace(/([a-z\d])([A-Z])/g, '$1 $2'))) return 'SSN';
  if (/\bsin\b|social[\s_-]*insurance/i.test(w)) return 'SIN';
  if (/personnummer|samordningsnummer/i.test(w)) return 'Personnummer';
  if (/passport[\s_-]*(no|num|#|id)|passport$/i.test(w)) return 'Passport';
  if (/\btin\b|tax[\s_-]*(payer[\s_-]*)?id(entification)?([\s_-]*(no|num))?\b/i.test(w)) return '';
  return null;
}
function idField(e) {
  if (!e || e.tagName !== 'INPUT' || !['text', 'tel', 'number', 'password', ''].includes(e.type) || e.disabled || e.readOnly) return false;
  return idKind(e) !== null;
}
"""#

let idFillJS = #"""
function fillIdentity(number, kind) {
  const target = document.activeElement && idField(document.activeElement) ? document.activeElement : null;
  if (!target) return 'Click the field again; nothing filled';
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  const key = (e, type, ch) => e.dispatchEvent(new KeyboardEvent(type, { key: ch, code: /\d/.test(ch) ? 'Digit' + ch : '',
    bubbles: true, cancelable: true, composed: true }));
  const typeInto = (e, text) => {
    e.focus();
    setter.call(e, '');
    e.dispatchEvent(new InputEvent('input', { inputType: 'deleteContentBackward', bubbles: true, composed: true }));
    let sofar = '';
    for (const ch of text) {
      key(e, 'keydown', ch);
      key(e, 'keypress', ch);
      e.dispatchEvent(new InputEvent('beforeinput', { inputType: 'insertText', data: ch, bubbles: true, cancelable: true, composed: true }));
      // A masked field may have added a dash already: append to what it holds now.
      sofar = e.value + ch;
      setter.call(e, sofar);
      e.dispatchEvent(new InputEvent('input', { inputType: 'insertText', data: ch, bubbles: true, composed: true }));
      key(e, 'keyup', ch);
    }
    e.dispatchEvent(new Event('change', { bubbles: true }));
  };
  const digitsOnly = (s) => s.replace(/\D/g, '');
  const nineDigits = ['SSN', 'ITIN'].includes(kind) && digitsOnly(number).length === 9;
  // An SSN as the field wants it: with dashes where it is long enough and shows them, else digits.
  const shaped = (e) => {
    if (!nineDigits) return number;
    const hint = (e.placeholder || '') + ' ' + (e.pattern || '');
    return e.maxLength >= 11 && /\d{3}-|#{3}-|x{3}-|-/i.test(hint) ? number : digitsOnly(number);
  };
  // Three boxes, 3-2-4: the target and the next two inputs on the form.
  const form = target.form || target.closest('form') || document;
  const inputs = [...form.querySelectorAll('input')].filter((e) => !e.disabled && e.type !== 'hidden');
  const at = inputs.indexOf(target);
  const filled = [];   // [field, what was typed]
  let confirmed = false;
  if (nineDigits && target.maxLength === 3 && inputs[at + 1] && inputs[at + 2] && inputs[at + 1].maxLength === 2 && inputs[at + 2].maxLength === 4) {
    const d = digitsOnly(number);
    [[target, d.slice(0, 3)], [inputs[at + 1], d.slice(3, 5)], [inputs[at + 2], d.slice(5)]].forEach(([e, t]) => { typeInto(e, t); filled.push([e, t]); });
  } else {
    if (target.maxLength > 0 && target.maxLength < shaped(target).length) return 'The number does not fit this field; nothing filled';
    typeInto(target, shaped(target));
    filled.push([target, shaped(target)]);
    // The confirming field beside it ("Confirm SSN", "Re-enter"), when it is empty and asks for the same kind.
    for (const e of inputs) {
      if (e === target || e.value || !idField(e) || (idKind(e) || kind) !== (idKind(target) || kind)) continue;
      if (!/confirm|re-?\s*enter|repeat|verify|again/i.test(idWords(e))) continue;
      if (e.maxLength > 0 && e.maxLength < shaped(e).length) continue;
      typeInto(e, shaped(e));
      filled.push([e, shaped(e)]);
      confirmed = true;
    }
  }
  secret(filled.map(([e]) => e));
  // A masked field shows its own dashes: compare what is there without them.
  const same = (a, b) => nineDigits ? digitsOnly(a) === digitsOnly(b) : a === b;
  const ok = filled.every(([e, t]) => same(e.value, t));
  return (ok ? 'Filled' : 'Typed, but the page shows something else; check it') + (confirmed ? ' with its confirmation' : '') + '; not sent';
}
"""#

extension Tab {
    /// The user clicked (or tabbed) into a field that asks for an identity number: offer the password manager's.
    func identityFieldMessage(_ m: [String: Any], frame: WKFrameInfo?, realInput: Bool) {
        guard realInput, let host = secureHost, signInSheet == nil, !isPrivate else { return }
        Task {
            var m = m
            if let frame, let all = try? await Drive.frames(self),
               let f = all.first(where: { $0.parent != nil && $0.info.request.url == frame.request.url }),
               let o = try? await Drive.offset(self, f, in: all) {
                m["x"] = ((m["x"] as? NSNumber)?.doubleValue ?? 0) + o.x
                m["y"] = ((m["y"] as? NSNumber)?.doubleValue ?? 0) + o.y
            }
            let kind = m["idKind"] as? String ?? ""
            let all = await Task.detached { LoginStore.identities() }.value
            guard !all.isEmpty, secureHost == host else { return }
            // The kinds the field asks for first: a tax id takes an SSN or an ITIN.
            let wanted = kind.isEmpty ? ["SSN", "ITIN"] : [kind]
            let sorted = all.filter { wanted.contains($0.kind) } + all.filter { !wanted.contains($0.kind) }
            let n = { (k: String) in CGFloat((m[k] as? NSNumber)?.doubleValue ?? 0) }
            showIdentityMenu(sorted, host: host, field: CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height")), frame: frame)
        }
    }

    func showIdentityMenu(_ ids: [LoginStore.Identity], host: String, field r: CGRect, frame: WKFrameInfo?) {
        closeLoginMenu()
        let v = webView, z = v.pageZoom
        let y = Live.topInset(self) + r.maxY * z
        let local = NSPoint(x: r.minX * z, y: v.isFlipped ? y : v.bounds.height - y)
        let corner = window.convertPoint(toScreen: v.convert(local, to: nil))
        let menu = LoginMenu(identities: ids.map(\.label)) { [weak self] i in
            guard let self else { return }
            self.closeLoginMenu()
            // A real click on the row, never one `toque` sent.
            guard !Live.synthetic, NSApp.currentEvent?.type == .leftMouseDown else { return }
            Task { await self.fillIdentity(ids[i], host: host, frame: frame) }
        }
        let width = min(max(r.width * z, 260), 380)
        let size = menu.fittingSize(width: width)
        menu.panel.setFrame(NSRect(x: corner.x, y: corner.y - size.height - 4, width: width, height: size.height), display: true)
        window.addChildWindow(menu.panel, ordered: .above)
        loginMenu = menu
    }

    /// Asks the password manager for the number (its Touch ID dialog), then types it into the field the user clicked.
    func fillIdentity(_ e: LoginStore.Identity, host: String, frame: WKFrameInfo?) async {
        let id = e.id
        let result = await Task.detached { () -> Result<String, Error> in
            Result { try LoginStore.identityNumber(id: id, host: host) }
        }.value
        guard case let .success(number) = result else {
            if case let .failure(err) = result { window.subtitle = "\(err)" == "declined" ? "Not filled" : "Not filled: \(err)" }
            return
        }
        guard secureHost == host else { window.subtitle = "The page changed; nothing filled"; return }
        let said = (try? await webView.callAsyncJavaScript(rightPageJS + secretFieldsJS + idFieldJS + idFillJS + "return fillIdentity(number, kind);",
                                                           arguments: ["number": number, "kind": e.kind, "origin": Tab.origin(of: frame) ?? "https://\(host)"], in: frame, contentWorld: .defaultClient)) as? String
        window.subtitle = said.map { "\(e.label): \($0)" } ?? "Could not fill \(e.label)"
    }
}
