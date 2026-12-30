import Foundation

// The scripts Toque adds to pages, as text: dark pages, hiding and scriptlets, per-site styles and small
// repairs. The Mac app and the iPhone app install the same ones; what differs is only how.

public enum PageScripts {
    /// Drops error trackers' tracing headers (`sentry-trace`, `baggage`) from the page's fetch and
    /// XHR. Runs first, so a tracker that wraps fetch later still goes through it (hopper#1981).
    public static let traceHeaders = #"""
    (() => {
      const bad = k => /^(sentry-trace|baggage)$/i.test(k);
      const clean = h => { const c = new Headers(h); [...c.keys()].filter(bad).forEach(k => c.delete(k)); return c; };
      const f = window.fetch;
      if (f) window.fetch = function (input, init) {
        try {
          if (init && init.headers) init = { ...init, headers: clean(init.headers) };
          else if (input instanceof Request && [...input.headers.keys()].some(bad)) input = new Request(input, { headers: clean(input.headers) });
        } catch (e) {}
        return f.call(this, input, init);
      };
      const set = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader = function (k, v) { if (bad(String(k))) return; return set.call(this, k, v); };
    })();
    """#

    /// What Safari on the Mac gives pages and a WKWebView lacks: `window.safari`, and `ApplePaySession` (WebKit turns Apple
    /// Pay off where an app adds scripts), which says "not available" as Safari does with no card set up. A site's
    /// `safari` switch chooses: `full`, unset, adds `safariNative`; `plain` has these alone; `off` neither.
    public static let safari = #"""
    (() => {
      if (window.safari && window.ApplePaySession) return;
      const def = (obj, key, value) => Object.defineProperty(obj, key, { value, writable: true, configurable: true, enumerable: false });

      if (!window.safari) {
        function SafariRemoteNotification() { throw new TypeError('Illegal constructor'); }
        const proto = SafariRemoteNotification.prototype;
        def(proto, 'permission', function permission() { return { permission: 'default' }; });
        def(proto, 'requestPermission', function requestPermission(url, id, info, cb) { if (typeof cb === 'function') setTimeout(() => cb({ permission: 'denied' }), 0); });
        Object.defineProperty(proto, Symbol.toStringTag, { value: 'SafariRemoteNotification', configurable: true });
        const push = Object.create(proto);
        const safari = {};
        Object.defineProperty(safari, 'pushNotification', { get: function pushNotification() { return push; }, enumerable: true, configurable: true });
        Object.defineProperty(window, 'safari', { value: safari, writable: true, configurable: true, enumerable: true });
        def(window, 'SafariRemoteNotification', SafariRemoteNotification);
      }

      if (!window.ApplePaySession) {
        function ApplePaySession() { throw new Error('InvalidAccessError: Apple Pay is not available.'); }
        const statics = {
          canMakePayments: function canMakePayments() { return false; },
          canMakePaymentsWithActiveCard: function canMakePaymentsWithActiveCard() { return Promise.resolve(false); },
          openPaymentSetup: function openPaymentSetup() { return Promise.resolve(false); },
          supportsVersion: function supportsVersion(v) { return Number.isInteger(v) && v >= 1 && v <= 14; },
          applePayCapabilities: function applePayCapabilities() { return Promise.resolve({ paymentCredentialStatus: 'applePayUnsupported' }); },
        };
        for (const [k, f] of Object.entries(statics)) def(ApplePaySession, k, f);
        const consts = { STATUS_SUCCESS: 0, STATUS_FAILURE: 1, STATUS_INVALID_BILLING_POSTAL_ADDRESS: 2, STATUS_INVALID_SHIPPING_POSTAL_ADDRESS: 3, STATUS_INVALID_SHIPPING_CONTACT: 4, STATUS_PIN_REQUIRED: 5, STATUS_PIN_INCORRECT: 6, STATUS_PIN_LOCKOUT: 7 };
        for (const [k, v] of Object.entries(consts)) Object.defineProperty(ApplePaySession, k, { value: v, enumerable: true });
        Object.setPrototypeOf(ApplePaySession.prototype, EventTarget.prototype);
        Object.defineProperty(ApplePaySession.prototype, Symbol.toStringTag, { value: 'ApplePaySession', configurable: true });
        def(window, 'ApplePaySession', ApplePaySession);
      }
    })();
    """#

    /// Makes the functions `safari` adds print as WebKit's own do. It replaces `Function.prototype.toString`, which a few
    /// sites refuse a page for: those get `plain`.
    public static let safariNative = #"""
    (() => {
      const origToString = Function.prototype.toString;
      const fns = [];
      const add = (f) => { if (typeof f === 'function' && !origToString.call(f).includes('[native code]')) fns.push(f); };
      const value = (o, k) => o && Object.getOwnPropertyDescriptor(o, k)?.value;
      const S = window.SafariRemoteNotification;
      if (S) { add(S); add(value(S.prototype, 'permission')); add(value(S.prototype, 'requestPermission')); }
      if (window.safari) add(Object.getOwnPropertyDescriptor(window.safari, 'pushNotification')?.get);
      const A = window.ApplePaySession;
      if (A) {
        add(A);
        for (const k of ['canMakePayments', 'canMakePaymentsWithActiveCard', 'openPaymentSetup', 'supportsVersion', 'applePayCapabilities']) add(value(A, k));
      }
      if (!fns.length) return;
      const nativeStr = new WeakSet(fns);
      const toString = function toString() {
        if (nativeStr.has(this)) return `function ${this.name}() {\n    [native code]\n}`;
        return origToString.call(this);
      };
      nativeStr.add(toString);
      Object.defineProperty(Function.prototype, 'toString', { value: toString, writable: true, configurable: true, enumerable: false });
    })();
    """#

    /// Keeps the mouse's movement from the page while no button is held (hopper#2516): caught on the window before
    /// any listener of the page's, from a world of its own, so the page can neither see nor undo it. With a button
    /// down (dragging, drawing, a slider) or the pointer locked by the page (a game) it passes; so do entering and
    /// leaving an element, which menus need, and events a page makes itself. `document.open` drops every listener,
    /// so they are put back when the document is replaced.
    public static let mouseStill = #"""
    (() => {
      // `buttons` is the real mouse's, so a drag the app makes is known by its press and release.
      let held = false;
      const press = e => { if (e.isTrusted) held = true; }, release = e => { if (e.isTrusted) held = false; };
      const stop = e => { if (e.isTrusted && !e.buttons && !held && !document.pointerLockElement) e.stopImmediatePropagation(); };
      const on = () => {
        for (const t of ['pointerdown', 'mousedown']) window.addEventListener(t, press, true);
        for (const t of ['pointerup', 'pointercancel', 'mouseup', 'dragend', 'blur']) window.addEventListener(t, release, true);
        for (const t of ['mousemove', 'pointermove', 'pointerrawupdate']) window.addEventListener(t, stop, true);
      };
      on();
      new MutationObserver(on).observe(document, { childList: true });
    })();
    """#

    /// What to run in the page's own world: the scriptlets together, and each script a list wrote out by
    /// itself, so a mistake in one stops only that one.
    public static func page(_ p: SiteRules.Page) -> [String] {
        [Scriptlets.standard.page(p.scriptlets)].filter { !$0.isEmpty } + p.scripts.map { "(() => { \($0)\n})();" }
    }

    /// The script that hides what the site's rules say, for a world of its own; nil for nothing to hide.
    public static func hiding(_ p: SiteRules.Page) -> String? {
        var code: [String] = []
        if p.gaps { code.append(gaps + "\n__toqueGaps();") }
        if p.whole { code.append(whole + "\n__toqueWhole();") }
        if !p.hide.isEmpty || !p.css.isEmpty || !p.smart.isEmpty {
            code.append(smart + "\n__toqueHide(\(JSON.string(["hide": p.hide, "css": p.css, "smart": p.smart], pretty: false)));")
        }
        return code.isEmpty ? nil : code.joined(separator: "\n")
    }

    private static let smart = Scriptlets.file("smart.js"), gaps = Scriptlets.file("gaps.js"), whole = Scriptlets.file("whole.js")

    /// What decides whether a page is dark, and how: the settings, and each site's own (`dark`, `dark.*`).
    public static let darkKeys = ["dark", "dark.brightness", "dark.contrast", "dark.sepia"]
    public static func darkConfig(_ sites: [String: [String: Any]]) -> [String: Any] {
        ["mode": Settings.string("dark.mode"), "brightness": Settings.number("dark.brightness"),
         "contrast": Settings.number("dark.contrast"), "sepia": Settings.number("dark.sepia"), "sites": sites]
    }
    /// The sites with dark-page choices of their own.
    public static func darkSites(_ store: Store) -> [String: [String: Any]] {
        var sites: [String: [String: Any]] = [:]
        for s in (try? store.sites()) ?? [] {
            guard let host = s["host"] as? String, let settings = s["settings"] as? [String: Any] else { continue }
            let own = settings.filter { darkKeys.contains($0.key) }
            if !own.isEmpty { sites[host] = own }
        }
        return sites
    }

    /// Dark Reader as Toque runs it. In WebKit it reads `background: var(--x) !important` with the "!important"
    /// left in the value, writes a rule that means nothing, and the box stays light under light words. Still so
    /// in 4.9.135; the file itself is untouched. scripts/bugs-check.sh says if a new release needs another look.
    public static func darkLibrary(_ source: String) -> String {
        source.replacingOccurrences(of: "const val = match[1].trim();", with: "const val = match[1].replace(/!\\s*important\\s*$/, '').trim();")
    }

    /// Runs in every frame, in the dark world, where Dark Reader is or can be asked for (`darkFetch`).
    public static func dark(_ config: [String: Any]) -> String {
        """
        (() => {
          if (location.protocol === 'browser:') return;
          const wake = matchMedia('(prefers-color-scheme: dark)');
          let last = null, ready = false, asked = false, own = false, turns = 0;
          // Cross-origin style sheets and images, fetched by the app: bytes and their type, so an
          // image (a dark checkmark, say) can be analysed and inverted too (hopper#205).
          const setUp = () => { ready = true; DarkReader.setFetchMethod((url) => window.webkit.messageHandlers.darkFetch.postMessage(String(url))
            .then((r) => {
              if (!r) return new Response('', { status: 404 });
              const bytes = Uint8Array.from(atob(r.data), (c) => c.charCodeAt(0));
              return new Response(bytes, { status: 200, headers: { 'Content-Type': r.type } });
            }));
            document.addEventListener('change', (e) => {
              if (e.target && e.target.matches && e.target.matches('input[type=checkbox], input[type=radio]')) { setTimeout(ticks, 1200); setTimeout(ticks, 3500); }
            }, true);
            if (document.readyState === 'complete') setTimeout(ticks, 1500); else window.addEventListener('load', () => setTimeout(ticks, 1500));
          };
          // The Mac turning dark while a page is open.
          wake.addEventListener('change', () => { if (last) { own = false; window.__abrDark(last); } });
          // The nearest site (this host or a parent domain) that sets each value wins; then the setting.
          const pick = (cfg) => {
            const got = {};
            // A frame follows the page it is in.
            const over = location.ancestorOrigins, top = over && over.length ? over[over.length - 1] : '';
            let h = location.hostname;
            try { if (top) h = new URL(top).hostname || h; } catch (e) {}
            if (h.startsWith('www.') && !(h in cfg.sites)) h = h.slice(4);
            while (h) {
              const s = cfg.sites[h] || {};
              for (const [k, v] of Object.entries(s)) if (!(k in got)) got[k] = v;
              const i = h.indexOf('.');
              if (i < 0) break;
              h = h.slice(i + 1);
            }
            return { asked: got.dark === 'on', mode: got.dark ?? cfg.mode, brightness: got['dark.brightness'] ?? cfg.brightness,
                     contrast: got['dark.contrast'] ?? cfg.contrast, sepia: got['dark.sepia'] ?? cfg.sepia };
          };
          window.__abrDark = (cfg) => {
            last = cfg;
            const p = pick(cfg);
            if (!ready) {
              if (!(p.mode === 'on' || (p.mode === 'system' && wake.matches))) return;
              if (window.DarkReader) setUp();
              else {
                if (!asked) { asked = true; window.webkit.messageHandlers.darkFetch.postMessage(null).then(() => { asked = false; if (window.DarkReader) { if (!ready) setUp(); window.__abrDark(last); } }, () => { asked = false; }); }
                return;
              }
            }
            const theme = { brightness: p.brightness, contrast: p.contrast, sepia: p.sepia };
            const mode = own && !p.asked ? 'off' : p.mode;
            try { DarkReader.auto(false); } catch (e) {}
            if (mode === 'on') DarkReader.enable(theme);
            else if (mode === 'system') DarkReader.auto(theme);
            else DarkReader.disable();
            setTimeout(ticks, 1500);
            look(100); lit(1500); watchLogos();
          };
          // A page that is dark by itself keeps its own colours: darkened twice, its white logo went
          // dark and its colours dull (hopper#2487). A site the user turned dark by hand is darkened anyway.
          const look = (ms) => setTimeout(() => {
            if (!last || !ready || !document.body) return;
            const p = pick(last);
            if (p.asked || !(p.mode === 'on' || (p.mode === 'system' && wake.matches))) return;
            const now = ownDark();
            if (now !== own && turns++ < 20) { own = now; window.__abrDark(last); }
          }, ms);
          const rgba = (c) => { const m = (c.match(/[\\d.]+/g) || []).map(Number); return /^rgb/.test(c) && m.length > 2 ? [m[0], m[1], m[2], m.length > 3 ? m[3] : 1] : null; };
          // The page's own colour at an element: true for dark, false for light, null where it has none.
          const shade = (el) => { const c = rgba(getComputedStyle(el).backgroundColor); return !c || c[3] < 0.9 ? null : (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255 < 0.25; };
          // Dark Reader's sheets are off, and the page's transitions stopped, only while `read` runs: nothing is drawn.
          const asMade = (read) => {
            const sheets = [...document.querySelectorAll('style.darkreader')].map((s) => s.sheet).filter((s) => s && !s.disabled);
            const still = document.createElement('style');
            still.className = 'darkreader'; still.textContent = '* { transition: none !important; }';
            document.documentElement.append(still);
            for (const s of sheets) s.disabled = true;
            try { return read(); } finally { for (const s of sheets) s.disabled = false; still.remove(); }
          };
          const ownDark = () => asMade(() => {
              // What lies under it all: the page, or the box that holds all of it.
              const root = document.documentElement, body = document.body;
              let under = shade(root) ?? shade(body);
              for (let el = body, i = 0; under === null && i < 8; i++) {
                const all = el.getBoundingClientRect();
                el = [...el.children].find((c) => { const r = c.getBoundingClientRect(); return r.width >= all.width * 0.9 && r.height > 0 && r.height >= all.height * 0.9; });
                if (!el) break;
                under = shade(el);
              }
              if (under === null) {
                const says = document.querySelector('meta[name=color-scheme]')?.content || getComputedStyle(root).colorScheme;
                under = /dark/.test(says) && (wake.matches || !/light/.test(says));
              }
              if (!under) return false;
              // And most of what is in view is dark too, not light boxes on a dark page.
              let dark = 0, light = 0;
              for (let x = 1; x < 6; x++) for (let y = 1; y < 8; y++) {
                let el = document.elementFromPoint(innerWidth * x / 6, innerHeight * y / 8), s = null;
                while (el && (s = shade(el)) === null) el = el.parentElement;
                if (s === false) light++; else dark++;
              }
              return light * 4 <= dark;
          });
          document.addEventListener('DOMContentLoaded', () => look(0));
          window.addEventListener('load', () => { look(0); look(1500); lit(1500); });
          // A page's own light and dark switch.
          let waiting = 0;
          const turned = new MutationObserver(() => { clearTimeout(waiting); waiting = setTimeout(() => look(0), 250); });
          const names = ['class', 'style', 'theme', 'data-theme', 'data-mode', 'data-color-mode', 'data-color-scheme', 'data-bs-theme'];
          const watch = () => { for (const el of [document.documentElement, document.body]) if (el) turned.observe(el, { attributes: true, attributeFilter: names }); };
          if (document.body) watch(); else document.addEventListener('DOMContentLoaded', watch);
          // Words on a light picture (a product shot with its grey ground in it, under a headline) keep the
          // colour the page gave them: Dark Reader leaves the picture light and turns them pale (hopper#2524).
          const LIT = 'data-toque-lit', GRID = 24, grids = new Map();
          let litSoon = 0;
          const lit = (ms) => { clearTimeout(litSoon); litSoon = setTimeout(overPictures, ms); };
          const pixels = (from) => {
            const c = document.createElement('canvas'); c.width = c.height = GRID;
            const x = c.getContext('2d', { willReadFrequently: true }); x.drawImage(from, 0, 0, GRID, GRID);
            return x.getImageData(0, 0, GRID, GRID).data;
          };
          // A picture as 24 by 24 dots, looked at once; null while another site's is fetched, or where it cannot be read.
          const dots = (pic) => {
            const url = pic.currentSrc || pic.src;
            if (!url || grids.has(url)) return grids.get(url) || null;
            grids.set(url, null);
            try { grids.set(url, pixels(pic)); } catch (e) {
              if (pic.tagName === 'IMG' && /^https?:/.test(url)) window.webkit.messageHandlers.darkFetch.postMessage(url).then(async (r) => {
                if (!r) return;
                const im = new Image(); im.src = `data:${r.type};base64,${r.data}`; await im.decode();
                grids.set(url, pixels(im)); lit(100); for (const i of near) if ((i.currentSrc || i.src) === url) logo(i);
              }).catch(() => {});
            }
            return grids.get(url);
          };
          const luma = (r, g, b) => (0.299 * r + 0.587 * g + 0.114 * b) / 255;
          // How light the picture is under a box, 0 to 1; null where it is clear or the box is not on it.
          const under = (pic, at, box) => {
            const d = dots(pic); if (!d) return null;
            let { left, top, width, height } = at;
            const w = pic.naturalWidth || pic.videoWidth, h = pic.naturalHeight || pic.videoHeight, fit = getComputedStyle(pic).objectFit;
            if (w && h && (fit === 'cover' || fit === 'contain')) {
              const k = Math[fit === 'cover' ? 'max' : 'min'](width / w, height / h);
              left += (width - w * k) / 2; top += (height - h * k) / 2; width = w * k; height = h * k;
            }
            const cell = (v, from, size) => Math.floor((v - from) / size * GRID), keep = (v) => Math.min(GRID - 1, Math.max(0, v));
            let sum = 0, n = 0;
            for (let y = keep(cell(box.top, top, height)); y <= keep(cell(box.bottom, top, height)); y++)
              for (let x = keep(cell(box.left, left, width)); x <= keep(cell(box.right, left, width)); x++) {
                const i = (y * GRID + x) * 4; if (d[i + 3] < 230) return null;
                sum += luma(d[i], d[i + 1], d[i + 2]); n++;
              }
            return n ? sum / n : null;
          };
          const overPictures = () => {
            if (!document.body || document.documentElement.getAttribute('data-darkreader-scheme') !== 'dark') return;
            const found = new Map();
            for (const pic of document.querySelectorAll('img, video')) {
              if (pic.tagName === 'IMG' ? !pic.complete || !pic.naturalWidth : pic.readyState < 2) continue;
              const at = pic.getBoundingClientRect();
              if (at.width < 150 || at.width * at.height < 40000) continue;
              // The box the picture fills, and the words in it.
              let box = pic.parentElement;
              while (box && box !== document.body && box.parentElement !== document.body && box.parentElement && box.parentElement.offsetHeight <= at.height * 1.5) box = box.parentElement;
              if (!box) continue;
              const texts = document.createTreeWalker(box, NodeFilter.SHOW_TEXT);
              for (let n = 0, t; n < 400 && (t = texts.nextNode()); n++) {
                const el = t.parentElement;
                if (!/\\S/.test(t.data) || found.has(el)) continue;
                const r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
                if (r.width < 2 || x < at.left || x > at.right || y < at.top || y > at.bottom) continue;
                const ground = under(pic, at, r);
                if (ground !== null && ground > 0.6) found.set(el, [pic, ground]);
              }
            }
            const old = document.querySelectorAll(`[${LIT}]`);
            if (!found.size && !old.length) return;
            const colours = [];
            const kept = new Map();
            if (found.size) asMade(() => {
              for (const [el, [pic, ground]] of found) {
                // Not where something of its own lies between the words and the picture (a button, a card).
                let bare = true;
                for (let p = el; bare && p && !p.contains(pic); p = p.parentElement) { const s = getComputedStyle(p), c = rgba(s.backgroundColor); bare = s.backgroundImage === 'none' && !(c && c[3] > 0.3); }
                const said = getComputedStyle(el).color, ink = rgba(said);
                if (!bare || !ink || ground - luma(...ink) < 0.25) continue;
                if (!colours.includes(said)) colours.push(said);
                kept.set(el, colours.indexOf(said));
              }
            });
            for (const el of old) if (!kept.has(el)) el.removeAttribute(LIT);
            for (const [el, n] of kept) if (el.getAttribute(LIT) !== String(n)) el.setAttribute(LIT, n);
            let st = document.getElementById(LIT);
            if (!st) { st = document.createElement('style'); st.id = LIT; st.className = 'darkreader'; document.documentElement.append(st); }
            // A link under the pointer may get a ground of its own, so there it is Dark Reader's.
            const css = colours.map((c, n) => `html[data-darkreader-scheme=dark] [${LIT}="${n}"][${LIT}][${LIT}]:not(:is(a, button):hover) { color: ${c} !important; }`).join('\\n');
            if (st.textContent !== css) st.textContent = css;
          };
          // A dark logo on a clear ground, drawn for a light page, is black on black here: it is turned light.
          // Only a flat one, nearly all dark: a photograph with its ground cut out would look like a negative.
          // A drawing (SVG) may have some colour too, whose hue is kept.
          const LOGO = 'data-toque-logo', near = new Set();
          const flat = (d, drawing) => {
            let ink = 0, dark = 0, light = 0;
            for (let i = 0; i < d.length; i += 4) {
              const a = d[i + 3] / 255; if (a < 0.1) continue;
              const l = luma(d[i], d[i + 1], d[i + 2]);
              ink += a; if (l < 0.25) dark += a; else if (l > 0.6) light += a;
            }
            const all = d.length / 4;
            return ink > all * 0.01 && ink < all * 0.85 && dark > ink * (drawing ? 0.5 : 0.85) && light < ink * 0.05;
          };
          const logo = (pic) => {
            if (document.documentElement.getAttribute('data-darkreader-scheme') !== 'dark' || !pic.complete || !pic.naturalWidth) return;
            const at = pic.getBoundingClientRect();
            if (at.width < 12 || at.height < 8 || /\\.jpe?g($|[?#])/i.test(pic.currentSrc || pic.src)) return;
            if (pic.hasAttribute(LOGO)) return;
            // The page turns it itself, or it lies on something light or on a picture.
            if (getComputedStyle(pic).filter !== 'none') return;
            for (let p = pic.parentElement; p; p = p.parentElement) {
              const s = getComputedStyle(p), c = rgba(s.backgroundColor);
              if (s.filter !== 'none' || s.backgroundImage !== 'none') return;
              if (c && c[3] > 0.3) { if (luma(...c) > 0.3) return; break; }
            }
            const d = dots(pic);
            if (!d || !flat(d, /\\.svg($|[.?#])|^data:image\\/svg/i.test(pic.currentSrc || pic.src))) return;
            if (!document.getElementById(LOGO)) {
              const st = document.createElement('style'); st.id = LOGO; st.className = 'darkreader';
              st.textContent = `html[data-darkreader-scheme=dark] img[${LOGO}] { filter: invert(1) hue-rotate(180deg) !important; background-color: transparent !important; }`;
              document.documentElement.append(st);
            }
            pic.setAttribute(LOGO, '');
          };
          // Each is looked at as it comes near the window, so a long page's pictures are not all fetched.
          const nearby = new IntersectionObserver((all) => { for (const e of all) { if (e.isIntersecting) { near.add(e.target); logo(e.target); } else near.delete(e.target); } }, { rootMargin: '600px' });
          const watchLogos = () => { if (ready) setTimeout(() => { for (const pic of document.images) { nearby.unobserve(pic); nearby.observe(pic); } }, 300); };
          document.addEventListener('DOMContentLoaded', watchLogos);
          document.addEventListener('load', (e) => { if (ready && e.target.tagName === 'IMG') { e.target.removeAttribute(LOGO); nearby.unobserve(e.target); nearby.observe(e.target); } }, true);
          // Pictures that come later, as one scrolls or as a film starts.
          for (const kind of ['load', 'loadeddata']) document.addEventListener(kind, (e) => { if (ready && /^(IMG|VIDEO)$/.test(e.target.tagName || '')) lit(300); }, true);
          window.addEventListener('resize', () => { if (ready) lit(300); });
          // A checkbox or radio the page draws itself with a picture (a dark tick on its label's
          // ::before) that Dark Reader left as it was: inverted, so a ticked box stays visible on a
          // dark page (hopper#205). Dark Reader's own replacements (blob: or data:) are left alone.
          const TICK = 'toque-dark-tick';
          const ticks = () => {
            const dark = document.documentElement.getAttribute('data-darkreader-scheme') === 'dark';
            if (!document.getElementById(TICK)) {
              const st = document.createElement('style'); st.id = TICK;
              st.textContent = `html[data-darkreader-scheme=dark] .${TICK}::before, html[data-darkreader-scheme=dark] .${TICK}::after, html[data-darkreader-scheme=dark] input.${TICK} { filter: invert(1) hue-rotate(180deg); }`;
              (document.head || document.documentElement).append(st);
            }
            if (!dark) return;
            const own = (bi) => /url\\(/.test(bi) && !/url\\("?(blob|data):/.test(bi);
            for (const box of document.querySelectorAll('input[type=checkbox], input[type=radio]')) {
              const marks = new Set([...(box.labels || [])]);
              if (box.nextElementSibling && box.nextElementSibling.tagName === 'LABEL') marks.add(box.nextElementSibling);
              // Dark Reader swaps a picture for its own a moment after a rule first applies, so this
              // runs late, and takes the mark off again once Dark Reader has done it.
              for (const l of marks) l.classList.toggle(TICK, ['::before', '::after'].some((p) => own(getComputedStyle(l, p).backgroundImage)));
              box.classList.toggle(TICK, own(getComputedStyle(box).backgroundImage));
            }
          };
          window.__abrDark(\(JSON.string(config, pretty: false)));
        })();
        """
    }

    /// A frame says where it is, and the app runs what its site's rules ask for.
    public static let frames = """
        if (window.top !== window && /^https?:$/.test(location.protocol)) window.webkit.messageHandlers.block.postMessage(location.href);
        """

    /// A full-screen video fits the screen, letterboxed, never cropped (hopper#617): YouTube's embeds
    /// in Google's results set cover mode (.ytp-fit-cover-video), which zooms a vertical video to the
    /// screen's width. Only while full screen; every frame, since players sit in embeds.
    /// Only cover mode is resized, and to the viewport, not the container (hopper#2082): YouTube's
    /// own player now full-screens the whole page, whose video container has no height, so
    /// `height: 100%` collapsed every full-screen YouTube video.
    public static let fullScreenFit = """
        (() => {
          const css = `video:fullscreen { object-fit: contain !important; }
        :fullscreen .ytp-fit-cover-video video.html5-main-video { width: 100vw !important; height: 100vh !important; left: 0 !important; top: 0 !important; object-fit: contain !important; }`;
          const add = () => { const el = document.createElement('style'); el.textContent = css; (document.head || document.documentElement).appendChild(el); };
          if (document.documentElement) add(); else document.addEventListener('readystatechange', add, { once: true });
        })();
        """

    public static func styles(_ all: [String: [String: String]], on: [String: Bool]) -> String {
        """
        (() => {
          const all = \(JSON.string(all, pretty: false));
          const on = \(JSON.string(on, pretty: false));
          const hosts = [];
          let h = location.hostname;
          while (h) { hosts.push(h); const i = h.indexOf('.'); if (i < 0) break; h = h.slice(i + 1); }
          if (on[hosts.find((x) => x in on)] === false) return;
          for (const x of hosts.reverse()) {
            const s = all[x];
            if (!s) continue;
            if (s.css) {
              // A sheet made in script, which a page's policy against inline styles leaves alone.
              const add = () => { try { const sheet = new CSSStyleSheet(); sheet.replaceSync(s.css); document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; return; } catch (e) {}
                const el = document.createElement('style'); el.textContent = s.css; (document.head || document.documentElement).appendChild(el); };
              if (document.documentElement) add(); else document.addEventListener('readystatechange', add, { once: true });
            }
            if (s.js) { try { new Function(s.js)(); } catch (e) { console.error('site script for ' + x, e); } }
          }
        })();
        """
    }

    /// The reader view (needs Readability before it): opens it over the page, or closes it.
    public static let reader = #"""
    const ID = '__toque_reader';
    const close = () => {
      document.getElementById(ID)?.remove();
      document.documentElement.style.removeProperty('overflow');
      removeEventListener('keydown', window.__toqueReaderKeys, true);
    };
    if (document.getElementById(ID)) { close(); return 'closed'; }
    const art = new Readability(document.cloneNode(true), { charThreshold: 300 }).parse();
    if (!art || !art.content) return 'none';
    const host = document.createElement('div');
    host.id = ID;
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647;';
    const root = host.attachShadow({ mode: 'closed' });
    const ink = dark ? '#e6e6e6' : '#1d1d1f', paper = dark ? '#1e1e1e' : '#fbfbfa', soft = dark ? '#a0a0a0' : '#6e6e73', link = dark ? '#7aa2ff' : '#0b62d6';
    root.innerHTML = `<style>
      .scroll { position: absolute; inset: 0; overflow-y: auto; background: ${paper}; color: ${ink}; outline: none; }
      article { max-width: 38em; margin: 0 auto; padding: 64px 32px 120px; font: 19px/1.62 -apple-system, "SF Pro Text", sans-serif; }
      .site { color: ${soft}; font-size: 14px; letter-spacing: .3px; margin: 0 0 10px; }
      h1 { font: 700 34px/1.18 -apple-system, "SF Pro Display", sans-serif; letter-spacing: -.4px; margin: 0 0 12px; }
      .byline { color: ${soft}; font-size: 15px; margin: 0 0 34px; }
      .body img, .body video, .body figure { max-width: 100%; height: auto; }
      .body figure { margin: 1.4em 0; } figcaption { color: ${soft}; font-size: 14px; }
      .body a { color: ${link}; text-decoration: none; } .body a:hover { text-decoration: underline; }
      @media (max-width: 500px) { article { padding: calc(28px + env(safe-area-inset-top)) 20px calc(140px + env(safe-area-inset-bottom)); font-size: 18px; } h1 { font-size: 28px; } }
      .body pre, .body code { font: 15px/1.5 ui-monospace, Menlo, monospace; }
      .body pre { overflow-x: auto; padding: 12px 14px; border-radius: 8px; background: ${dark ? '#2a2a2a' : '#f0f0ee'}; }
      .body blockquote { margin: 1.2em 0; padding-left: 1em; border-left: 3px solid ${soft}; color: ${soft}; }
      .body table { border-collapse: collapse; } .body td, .body th { padding: 4px 8px; border: 1px solid ${dark ? '#3a3a3a' : '#ddd'}; }
    </style><div class="scroll" tabindex="-1"><article><p class="site"></p><h1></h1><p class="byline"></p><div class="body"></div></article></div>`;
    root.querySelector('.site').textContent = art.siteName || location.hostname.replace(/^www\./, '');
    root.querySelector('h1').textContent = art.title || document.title;
    root.querySelector('.byline').textContent = art.byline || '';
    root.querySelector('.body').innerHTML = art.content;
    document.documentElement.appendChild(host);
    document.documentElement.style.overflow = 'hidden';
    window.__toqueReaderKeys = (e) => { if (e.key === 'Escape') { e.preventDefault(); close(); } };
    addEventListener('keydown', window.__toqueReaderKeys, true);
    root.querySelector('.scroll').focus();
    return 'open';
    """#
}
