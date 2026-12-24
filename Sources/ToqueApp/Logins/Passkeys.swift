import AppKit
import BrowserCore
import WebKit

// Passkeys from the password manager (28 October 2026). WebKit's own WebAuthn needs Apple's browser entitlement,
// which needs an organization developer account (SPEC, Logins), so Toque answers WebAuthn itself:
// - A shim in the page's world (passkeyShimJS) replaces navigator.credentials.create and .get for
//   public-key requests and says passkeys are available. It talks to a relay in the "passkeys" world
//   through DOM events carrying JSON text, so the page never sees a webkit.messageHandlers.
// - The app takes the origin from WebKit's frame info, never from the page. Only the page itself, or
//   an embedded frame of the same origin, may ask; only in the user's tabs (Claude's never use passkeys).
// - Making a passkey or signing in with one asks the user in a sheet (a real click), then Touch ID unless
//   the password manager is unlocked. The password manager makes the key, checks the origin against the site again, and signs.
// - A sign-in the page asks for quietly (mediation "conditional", the autofill kind) waits; the
//   login menu under the username field then offers the site's passkeys first.

let passkeyShimJS = #"""
(() => {
  const C = window.CredentialsContainer;
  if (!window.isSecureContext || !C || !navigator.credentials) return;
  const proto = C.prototype, nativeCreate = proto.create, nativeGet = proto.get;
  const b64 = window.btoa.bind(window), unb64 = window.atob.bind(window);
  const enc = (v) => {
    if (v == null || typeof v === 'string') return v ?? null;
    let b;
    if (v instanceof ArrayBuffer) b = new Uint8Array(v);
    else if (ArrayBuffer.isView(v)) b = new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
    else return null;
    let s = '';
    for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
    return b64(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  };
  const dec = (s) => {
    s = String(s || '').replace(/-/g, '+').replace(/_/g, '/');
    while (s.length % 4) s += '=';
    const t = unb64(s), b = new Uint8Array(t.length);
    for (let i = 0; i < t.length; i++) b[i] = t.charCodeAt(i);
    return b.buffer;
  };
  const waiting = new Map();
  const send = (m) => document.dispatchEvent(new CustomEvent('toque-passkey-request', { detail: JSON.stringify(m) }));
  document.addEventListener('toque-passkey-reply', (e) => {
    let m;
    try { m = JSON.parse(e.detail); } catch (x) { return; }
    const w = m && waiting.get(m.n);
    if (!w) return;
    waiting.delete(m.n);
    if (m.error) w.reject(new DOMException(m.message || 'The request is not allowed.', m.error));
    else w.resolve(m.result);
  });
  const ask = (m, signal) => new Promise((resolve, reject) => {
    const aborted = () => signal.reason ?? new DOMException('The operation was aborted.', 'AbortError');
    if (signal && signal.aborted) { reject(aborted()); return; }
    const n = crypto.getRandomValues(new Uint32Array(1))[0];
    m.n = n;
    waiting.set(n, { resolve, reject });
    if (signal) signal.addEventListener('abort', () => {
      if (!waiting.delete(n)) return;
      send({ n, op: 'cancel' });
      reject(aborted());
    }, { once: true });
    send(m);
  });
  const own = (o, props) => {
    for (const k in props) Object.defineProperty(o, k, { value: props[k], enumerable: typeof props[k] !== 'function', configurable: true });
    return o;
  };
  const shell = (name) => Object.create((window[name] && window[name].prototype) || Object.prototype);
  const credential = (r, response, ext) => own(shell('PublicKeyCredential'), {
    id: r.credential, rawId: dec(r.credential), type: 'public-key', authenticatorAttachment: 'platform', response,
    getClientExtensionResults: () => ext,
    toJSON: () => ({ id: r.credential, rawId: r.credential, type: 'public-key', authenticatorAttachment: 'platform',
                     response: response.toJSON(), clientExtensionResults: ext }),
  });

  const create = function create(options) {
    const pk = options && options.publicKey;
    if (!pk) return nativeCreate.apply(this, arguments);
    const m = {
      op: 'create',
      rp: { id: pk.rp && pk.rp.id, name: pk.rp && pk.rp.name },
      user: { id: enc(pk.user && pk.user.id), name: pk.user && pk.user.name, displayName: pk.user && pk.user.displayName },
      challenge: enc(pk.challenge),
      algs: (pk.pubKeyCredParams || []).map((p) => p.alg),
      exclude: (pk.excludeCredentials || []).map((c) => enc(c.id)),
    };
    const props = !!(pk.extensions && pk.extensions.credProps);
    return ask(m, options.signal).then((r) => {
      const response = own(shell('AuthenticatorAttestationResponse'), {
        clientDataJSON: dec(r.client_data), attestationObject: dec(r.attestation_object),
        getTransports: () => r.transports.slice(), getAuthenticatorData: () => dec(r.authenticator_data),
        getPublicKey: () => dec(r.public_key), getPublicKeyAlgorithm: () => r.algorithm,
        toJSON: () => ({ clientDataJSON: r.client_data, attestationObject: r.attestation_object, transports: r.transports.slice(),
                         authenticatorData: r.authenticator_data, publicKey: r.public_key, publicKeyAlgorithm: r.algorithm }),
      });
      return credential(r, response, props ? { credProps: { rk: true } } : {});
    });
  };

  const get = function get(options) {
    const pk = options && options.publicKey;
    if (!pk) return nativeGet.apply(this, arguments);
    const m = {
      op: 'get', rpId: pk.rpId, challenge: enc(pk.challenge),
      allow: (pk.allowCredentials || []).map((c) => enc(c.id)), mediation: options.mediation || 'optional',
    };
    return ask(m, options.signal).then((r) => {
      const response = own(shell('AuthenticatorAssertionResponse'), {
        clientDataJSON: dec(r.client_data), authenticatorData: dec(r.authenticator_data),
        signature: dec(r.signature), userHandle: dec(r.user_handle),
        toJSON: () => ({ clientDataJSON: r.client_data, authenticatorData: r.authenticator_data,
                         signature: r.signature, userHandle: r.user_handle }),
      });
      return credential(r, response, {});
    });
  };

  const define = (o, k, v) => { try { Object.defineProperty(o, k, { value: v, writable: true, configurable: true }); } catch (e) {} };
  define(proto, 'create', create);
  define(proto, 'get', get);
  for (const name of ['PublicKeyCredential', 'AuthenticatorAttestationResponse', 'AuthenticatorAssertionResponse']) {
    if (window[name]) continue;
    const f = function () { throw new TypeError('Illegal constructor'); };
    Object.defineProperty(f, 'name', { value: name });
    define(window, name, f);
  }
  const P = window.PublicKeyCredential;
  define(P, 'isUserVerifyingPlatformAuthenticatorAvailable', () => Promise.resolve(true));
  define(P, 'isConditionalMediationAvailable', () => Promise.resolve(true));
  define(P, 'getClientCapabilities', () => Promise.resolve({
    conditionalCreate: false, conditionalGet: true, hybridTransport: false, passkeyPlatformAuthenticator: true,
    userVerifyingPlatformAuthenticator: true, relatedOrigins: false, signalAllAcceptedCredentials: false,
    signalCurrentUserDetails: false, signalUnknownCredential: false,
  }));
})();
"""#

/// The relay, in the "passkeys" world: page requests to the app, the app's answers back to the page.
let passkeyRelayJS = #"""
(() => {
  const reply = (r) => document.dispatchEvent(new CustomEvent('toque-passkey-reply', { detail: JSON.stringify(r) }));
  document.addEventListener('toque-passkey-request', (e) => {
    let m;
    try { m = JSON.parse(e.detail); } catch (x) { return; }
    if (!m || typeof m !== 'object') return;
    window.webkit.messageHandlers.passkeys.postMessage(m).then(
      (r) => { if (m.op !== 'cancel') reply(Object.assign({ n: m.n }, r && (r.result || r.error) ? r : { error: 'NotAllowedError' })); },
      () => reply({ n: m.n, error: 'NotAllowedError' }));
  });
})();
"""#

/// One page request waiting on the user.
@MainActor
final class PasskeyAsk {
    enum Kind { case create, get, conditional }
    let kind: Kind
    let n: Int
    let origin: String
    let host: String
    let rp: String
    let body: [String: Any]
    private var reply: (([String: Any]) -> Void)?

    init(kind: Kind, n: Int, origin: String, host: String, rp: String, body: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        self.kind = kind; self.n = n; self.origin = origin; self.host = host; self.rp = rp; self.body = body; self.reply = reply
    }

    var allow: [String] { body["allow"] as? [String] ?? [] }
    func answer(_ r: [String: Any]) { reply?(r); reply = nil }
    func fail(_ name: String, _ why: String) { answer(["error": name, "message": why]) }
}

extension Tab {
    /// When the user last turned a passkey sheet down, by host: a page asking again at once is refused quietly.
    private static var declined: [String: Date] = [:]

    /// A request from the page's shim (via the relay). Replies once, now or after the user answers.
    func passkeyMessage(_ m: [String: Any], frame: WKFrameInfo, reply: @escaping ([String: Any]) -> Void) {
        let n = (m["n"] as? NSNumber)?.intValue ?? -1
        let fail = { (name: String, why: String) in reply(["error": name, "message": why]) }
        let op = m["op"] as? String ?? ""
        if op == "cancel" {
            if passkeyAsk?.n == n { endPasskeyAsk("AbortError") }
            reply([:]); return
        }
        guard Settings.bool("logins.passkeys") else { return fail("NotAllowedError", "Passkeys are turned off.") }
        // The origin is WebKit's account of the frame, not the page's.
        let o = frame.securityOrigin
        let host = o.host.lowercased()
        let local = host == "localhost" || host.hasSuffix(".localhost")
        guard o.protocol == "https" || (o.protocol == "http" && local), !host.isEmpty else {
            return fail("SecurityError", "Passkeys need a secure page.")
        }
        let origin = "\(o.protocol)://\(host)" + (o.port != 0 ? ":\(o.port)" : "")
        if !frame.isMainFrame {
            guard let top = webView.url, top.scheme == o.protocol, top.host()?.lowercased() == host, (top.port ?? 0) == o.port else {
                return fail("NotAllowedError", "An embedded frame from another site can't use passkeys here.")
            }
        }
        guard owner == Person.id else { return fail("NotAllowedError", "Passkeys are used only in the user's own tabs.") }
        let asked = ((op == "create" ? (m["rp"] as? [String: Any])?["id"] : m["rpId"]) as? String)?.lowercased() ?? ""
        let rp = asked.isEmpty ? host : asked
        guard rp == host || host.hasSuffix("." + rp) else { return fail("SecurityError", "This page can't use passkeys for \(rp).") }

        let kind: PasskeyAsk.Kind
        switch op {
        case "create":
            guard !isPrivate else { return fail("NotAllowedError", "Private windows don't save passkeys.") }
            let algs = (m["algs"] as? [NSNumber] ?? []).map(\.intValue)
            guard algs.isEmpty || algs.contains(-7) else { return fail("NotSupportedError", "Only ES256 passkeys are supported.") }
            guard let user = m["user"] as? [String: Any], user["id"] as? String != nil, m["challenge"] as? String != nil else {
                return fail("TypeError", "A passkey needs a user id and a challenge.")
            }
            kind = .create
        case "get":
            guard m["challenge"] as? String != nil else { return fail("TypeError", "A sign-in needs a challenge.") }
            kind = m["mediation"] as? String == "conditional" ? .conditional : .get
        default:
            return fail("NotSupportedError", "Unknown request.")
        }
        if kind != .conditional, let t = Tab.declined[host], Date().timeIntervalSince(t) < 3 {
            return fail("NotAllowedError", "The request was declined.")
        }
        endPasskeyAsk()   // a new request replaces one still waiting
        let ask = PasskeyAsk(kind: kind, n: n, origin: origin, host: host, rp: rp, body: m, reply: reply)
        passkeyAsk = ask
        if kind != .conditional { showPasskeySheet(ask) }
    }

    /// Ends the waiting request (if any) with an error, and closes its sheet.
    func endPasskeyAsk(_ error: String = "NotAllowedError") {
        if let ask = passkeyAsk {
            passkeyAsk = nil
            ask.fail(error, error == "AbortError" ? "The operation was aborted." : "The request was not allowed.")
        }
        if let sheet = passkeySheet {
            passkeySheet = nil
            window.endSheet(sheet.panel)
        }
    }

    /// Passkeys the login menu offers under a field: those of a quiet (conditional) sign-in this page is waiting on.
    func passkeyChoices(host: String) -> [[String: Any]] {
        guard let a = passkeyAsk, a.kind == .conditional, a.host == host else { return [] }
        return LoginStore.passkeys(rp: a.rp, allow: a.allow)
    }

    private func showPasskeySheet(_ ask: PasskeyAsk) {
        let accounts = ask.kind == .create ? [] : LoginStore.passkeys(rp: ask.rp, allow: ask.allow)
        let user = ask.body["user"] as? [String: Any]
        let name = (user?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? user?["displayName"] as? String ?? ""
        let sheet = PasskeySheet(kind: ask.kind, rp: ask.rp, user: name, accounts: accounts.map(Tab.accountName)) { [weak self] pick in
            guard let self else { return }
            if let s = self.passkeySheet { self.passkeySheet = nil; self.window.endSheet(s.panel) }
            guard let pick, self.passkeyAsk === ask else {
                Tab.declined[ask.host] = Date()
                if self.passkeyAsk === ask { self.endPasskeyAsk() }
                return
            }
            Task {
                if ask.kind == .create { await self.makePasskey(ask) } else { await self.usePasskey(accounts[pick], ask: ask) }
            }
        }
        passkeySheet = sheet
        window.beginSheet(sheet.panel)
    }

    static func accountName(_ p: [String: Any]) -> String {
        let user = p["user"] as? String ?? ""
        return user.isEmpty ? p["display"] as? String ?? "" : user
    }

    /// The page is still the one that asked.
    private func stillAsking(_ ask: PasskeyAsk) -> Bool {
        passkeyAsk === ask && webView.url?.host()?.lowercased() == ask.host
    }

    private func makePasskey(_ ask: PasskeyAsk) async {
        guard await Unlock.check(reason: "save a passkey for \(ask.rp)") else { endPasskeyAsk(); window.subtitle = "Not unlocked"; return }
        guard stillAsking(ask) else { return }
        let user = ask.body["user"] as? [String: Any] ?? [:]
        let fields: [String: Any] = ["origin": ask.origin, "rp": ask.rp, "user_handle": user["id"] as? String ?? "",
                                     "user": user["name"] as? String ?? "", "display": user["displayName"] as? String ?? "",
                                     "challenge": ask.body["challenge"] as? String ?? "", "exclude": ask.body["exclude"] as? [String] ?? []]
        let result = await Task.detached { Result { try LoginStore.passkeyCreate(fields) } }.value
        guard stillAsking(ask) else { return }
        passkeyAsk = nil
        switch result {
        case let .success(r):
            ask.answer(["result": r])
            window.subtitle = "Passkey saved in \(LoginStore.name)"
        case let .failure(e):
            let excluded = "\(e)".contains("excluded")
            ask.fail(excluded ? "InvalidStateError" : "NotAllowedError", excluded ? "A passkey for this account is already saved." : "The passkey wasn't saved.")
            window.subtitle = excluded ? "\(LoginStore.name) already has a passkey for this account" : "Passkey not saved: \(e)"
        }
    }

    func usePasskey(_ account: [String: Any], ask: PasskeyAsk) async {
        guard let credential = account["credential"] as? String else { endPasskeyAsk(); return }
        guard await Unlock.check(reason: "sign in to \(ask.rp) with a passkey") else { endPasskeyAsk(); window.subtitle = "Not unlocked"; return }
        guard stillAsking(ask) else { return }
        let fields: [String: Any] = ["origin": ask.origin, "rp": ask.rp, "credential": credential, "challenge": ask.body["challenge"] as? String ?? ""]
        let result = await Task.detached { Result { try LoginStore.passkeyGet(fields) } }.value
        guard stillAsking(ask) else { return }
        passkeyAsk = nil
        switch result {
        case let .success(r):
            ask.answer(["result": r])
            window.subtitle = "Signed in with a passkey as \(Tab.accountName(account))"
        case let .failure(e):
            ask.fail("NotAllowedError", "The sign-in wasn't allowed.")
            window.subtitle = "Passkey sign-in failed: \(e)"
        }
    }
}

/// "Save a passkey?" or "Sign in with a passkey?" as a sheet on the window, answered only by the user's click.
@MainActor
final class PasskeySheet: NSObject {
    let panel: NSPanel
    private let picker = NSPopUpButton()
    /// The chosen account's index (0 for a new passkey), or nil for Cancel.
    private let onAnswer: (Int?) -> Void

    init(kind: PasskeyAsk.Kind, rp: String, user: String, accounts: [String], onAnswer: @escaping (Int?) -> Void) {
        self.onAnswer = onAnswer
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 10), styleMask: [.titled, .docModalWindow],
                        backing: .buffered, defer: false)
        super.init()
        let creating = kind == .create
        let icon = NSImageView(image: NSImage(systemSymbolName: "person.badge.key.fill", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: creating ? "Save a passkey?" : accounts.isEmpty ? "No passkey for \(rp)" : "Sign in with a passkey?")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let text = creating
            ? "Save a passkey for \(user.isEmpty ? "your account" : user) on \(rp) in \(LoginStore.name). Next time you sign in here, a click does it instead of a password."
            : accounts.isEmpty
            ? "\(LoginStore.name) has no passkey for \(rp). Sign in another way, then the site may offer to make one."
            : accounts.count == 1
            ? "Sign in to \(rp) as \(accounts[0]) with the passkey saved in \(LoginStore.name)."
            : "Sign in to \(rp) with a passkey saved in \(LoginStore.name):"
        let who = NSTextField(wrappingLabelWithString: text)
        who.font = .systemFont(ofSize: 12)
        who.textColor = .secondaryLabelColor
        var rows: [NSView] = [who]
        if accounts.count > 1 {
            // Through the menu: addItems drops equal names, and the rows would no longer match the accounts.
            for (i, name) in accounts.enumerated() {
                let same = accounts.filter { $0 == name }.count > 1
                picker.menu?.addItem(NSMenuItem(title: same ? "\(name) (\(accounts[...i].filter { $0 == name }.count))" : name, action: nil, keyEquivalent: ""))
            }
            rows.append(picker)
        }
        let cancel = NSButton(title: accounts.isEmpty && !creating ? "OK" : "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        var buttons: [NSView] = [NSView(), cancel]
        if creating || !accounts.isEmpty {
            let go = NSButton(title: creating ? "Save Passkey" : "Sign In", target: self, action: #selector(go(_:)))
            go.keyEquivalent = "\r"
            buttons.append(go)
        } else {
            cancel.keyEquivalent = "\r"
        }
        let bar = NSStackView(views: buttons)
        let header = NSStackView(views: [icon, title])
        header.spacing = 10
        let stack = NSStackView(views: [header] + rows + [bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.setCustomSpacing(18, after: rows.last!)
        for v in rows + [bar] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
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

    @objc private func go(_ sender: Any?) { onAnswer(max(picker.indexOfSelectedItem, 0)) }
    @objc private func cancel(_ sender: Any?) { onAnswer(nil) }
}
