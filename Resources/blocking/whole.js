// Shows the whole of an article that the page has loaded but hides, cuts short, blurs or covers until the reader
// subscribes. It knows no site. It goes by what publishers tell search engines (schema.org's isAccessibleForFree,
// with the part that isn't free) and by what hidden text and a box over a page look like. It fetches nothing: where
// the page never got the text, it leaves the page as it is, wall and all, so the reader sees why it stops.
// Runs in the page's main frame, in a world of its own.
(() => {
  if (window.__toqueWhole) return;
  const wall = /(?:^|[^a-z])(?:pay-?wall(?:s|ed)?|reg-?wall|sub-?wall|soft-?wall|hard-?wall|login-?wall|registration-?wall|subscri(?:be|bers?|ption)|gat(?:e|ed|ing)|meter(?:ed|ing)?|piano|tp-(?:modal|backdrop|container|iframe)|poool|zephr|evolok|pelcro|leaky|premium|locked|barrier|lightbox|interstitial|cta-(?:popup|modal))(?:$|[^a-z])/i;
  const asks = /subscri|sign (?:in|up)|log ?in|regist|already a (?:member|subscriber)|(?:continue|keep) reading|unlock|free trial|free article|become a member|create (?:a|an|your) (?:free )?account|abonn|anmelden|weiterlesen|s['’]inscrire|se connecter|suscr[ií]b|inicia(?:r)? sesi|assine|abbonat|accedi|prenumerera|logga in/i;
  const marks = '[class*="paywall" i],[id*="paywall" i],[class*="regwall" i],[id*="regwall" i],[class*="tp-modal"],[id*="piano" i],[class*="poool" i],[class*="content-gate" i],[class*="gated" i],[subscriptions-section="content"],[amp-access-hide]';
  const beside = 'nav,aside,footer,header,form,dialog,figure,figcaption,noscript,template,[role="dialog"],[role="navigation"],[class*="comment" i],[class*="related" i],[class*="recommend" i],[class*="newsletter" i],[class*="footer" i],[class*="caption" i],[class*="offer" i],[class*="promo" i],[class*="plea" i],[class*="author" i],[class*="share" i]';
  const paragraphs = 'p,[data-testid*="paragraph" i],[class*="paragraph" i]';

  const name = (e) => `${e.id} ${e.getAttribute('class') || ''}`.replace(/([a-z\d])([A-Z])/g, '$1-$2');
  const text = (e) => (e.textContent || '').replace(/\s+/g, ' ').trim();
  const key = (t) => t.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '').slice(0, 60);
  const put = (e, o) => { for (const [k, v] of Object.entries(o)) if (e.style.getPropertyValue(k) !== v || !e.style.getPropertyPriority(k)) e.style.setProperty(k, v, 'important'); };
  const root = () => document.documentElement;

  // What the page says of itself.
  let at = '', paid = false, parts = [], whole = '', added = false, read = new WeakSet();
  const no = (v) => v === false || /^(?:false|no|https?:\/\/schema\.org\/false)$/i.test(String(v));
  const visit = (o, depth = 0) => {
    if (!o || typeof o !== 'object' || depth > 6) return;
    if (Array.isArray(o)) { for (const x of o.slice(0, 60)) visit(x, depth + 1); return; }
    if ('isAccessibleForFree' in o && no(o.isAccessibleForFree)) { paid = true; for (const q of [o.cssSelector].flat()) if (typeof q === 'string') parts.push(q); }
    if (typeof o.articleBody === 'string' && o.articleBody.length > whole.length) whole = o.articleBody;
    for (const k of ['@graph', 'hasPart', 'mainEntity', 'mainEntityOfPage']) if (o[k]) visit(o[k], depth + 1);
  };
  const claims = () => {
    if (at !== location.pathname) { at = location.pathname; paid = false; parts = []; whole = ''; added = false; read = new WeakSet(); }
    for (const s of document.querySelectorAll('script[type="application/ld+json"]')) {
      if (read.has(s)) continue;
      read.add(s);
      try { visit(JSON.parse(s.textContent)); } catch { if (/"isAccessibleForFree"\s*:\s*"?false/i.test(s.textContent)) paid = true; }
    }
    paid ||= !!document.querySelector('meta[property="article:content_tier" i][content="metered" i],meta[property="article:content_tier" i][content="locked" i],meta[name="article:content_tier" i][content="metered" i],meta[name="article:content_tier" i][content="locked" i],[itemprop="isAccessibleForFree"][content="false" i]');
    return paid || !!document.querySelector(marks);
  };

  // The article: what holds the most running text, shown or not.
  const running = (p) => {
    const t = text(p);
    if (t.length < 60 || p.closest(beside) || p.parentElement.closest(paragraphs)) return false;
    let links = 0; for (const a of p.querySelectorAll('a')) links += text(a).length;
    return links < t.length * 0.6;
  };
  const article = () => {
    const score = new Map(), all = [...document.querySelectorAll(paragraphs)].filter(running);
    for (const p of all) {
      const n = Math.min(text(p).length, 800);
      for (let e = p.parentElement, w = 1; e && e !== document.body && w > 0.2; e = e.parentElement, w *= 0.6) score.set(e, (score.get(e) || 0) + n * w);
    }
    let best = null, top = 0;
    for (const [e, n] of score) if (n > top) { top = n; best = e; }
    const e = best?.closest('article,[itemprop="articleBody"],main') ?? best;
    return e && { e, p: all.filter((p) => e.contains(p)) };
  };

  // Text that is there and not shown.
  const covered = (s) => s.display === 'none' || s.visibility === 'hidden' || +s.opacity < 0.4 || /blur\((?!0)/.test(s.filter) || /gradient/.test(s.maskImage || s.webkitMaskImage || '');
  const cut = (e, s) => (/hidden|clip/.test(s.overflowY) && e.scrollHeight > e.clientHeight + 30) || !['none', ''].includes(s.webkitLineClamp || '');
  const visible = (p) => p.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  const reveal = (a) => {
    const seen = new Set(a.p.filter(visible).map((p) => key(text(p)))), known = new Set(), boxes = new Map();
    for (const q of parts) try { for (const e of document.querySelectorAll(q)) known.add(e); } catch {}
    for (const p of a.p) for (let e = p; e && e !== document.body; e = e.parentElement) {
      const s = getComputedStyle(e);
      if (covered(s) || (s.position !== 'fixed' && cut(e, s))) boxes.set(e, [...(boxes.get(e) || []), p]);
    }
    for (const [e, inside] of boxes) {
      const s = getComputedStyle(e), gone = s.display === 'none' || s.visibility === 'hidden';
      // Hidden outright, it may be a copy for print or a small screen: it must be new, and enough or named as the paid part.
      if (gone) {
        const fresh = inside.filter((p) => !seen.has(key(text(p)))), n = fresh.reduce((n, p) => n + text(p).length, 0);
        if (n < 60 || !(known.has(e) || wall.test(name(e)) || (e.matches(paragraphs) ? boxes.size > 2 : n > 500 && fresh.length > 1))) continue;
      }
      if (covered(s)) {
        put(e, { visibility: 'visible', opacity: '1', filter: 'none', 'mask-image': 'none', '-webkit-mask-image': 'none', 'user-select': 'auto', '-webkit-user-select': 'auto', 'pointer-events': 'auto' });
        if (getComputedStyle(e).display === 'none') { e.removeAttribute('hidden'); if (getComputedStyle(e).display === 'none') put(e, { display: 'block' }); }
      }
      if (cut(e, getComputedStyle(e))) put(e, { 'max-height': 'none', height: 'auto', overflow: 'visible', '-webkit-line-clamp': 'none' });
    }
    // A fade drawn over the end of the text.
    const line = new Set(); for (const p of a.p) for (let e = p; e && e !== document.body && !line.has(e); e = e.parentElement) line.add(e);
    for (const e of line) for (const w of ['::after', '::before']) {
      const s = getComputedStyle(e, w);
      if (s.content !== 'none' && s.position === 'absolute' && /gradient/.test(s.backgroundImage) && parseFloat(s.height) > 40) e.classList.add('toque-no-fade');
    }
  };

  // The text as the page gives it to search engines, where the page shows only its start.
  const complete = (a) => {
    if (added || whole.length < 600) return;
    const now = a.p.map(text), plain = new DOMParser().parseFromString(whole.replace(/<\/p>|<br\s*\/?>/gi, '\n'), 'text/html').body.textContent;
    const all = key(plain.slice(0, 200)) && plain.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
    const last = a.p.filter((p) => all.includes(key(text(p)))).at(-1);
    if (!last || plain.length < now.join(' ').length * 1.3 + 400) return;   // another article's, or no more than is shown
    added = true;
    let lines = plain.split(/\n+/).map((l) => l.trim()).filter(Boolean);
    if (lines.length < 3) lines = (plain.match(/[^.!?]+[.!?]+["”’)]*\s*|.+$/g) || [plain]).reduce((o, s) => { if (!o.length || o.at(-1).length > 420) o.push(s); else o[o.length - 1] += s; return o; }, []);
    const has = now.map(key).join(' '); let after = last;
    for (const l of lines) {
      const k = key(l);
      if (!k || has.includes(k) || now.some((t) => t.includes(l.slice(0, 80)))) continue;
      const p = document.createElement('p'); p.textContent = l; p.className = last.className; after.after(p); after = p;
    }
  };

  // Boxes over the page, unless the reader has just asked for one.
  let clicked = -1e9;
  addEventListener('click', (e) => { if (e.isTrusted) clicked = performance.now(); }, true);
  const uncover = (a) => {
    const W = innerWidth, H = innerHeight, over = new Set(document.querySelectorAll('dialog[open],[role="dialog"],[aria-modal="true"]')), blank = [];
    for (const [x, y] of [[.5, .5], [.5, .85], [.5, .15], [.1, .5], [.9, .5]]) for (const e of document.elementsFromPoint(W * x, H * y)) {
      for (let p = e; p && p !== document.body; p = p.parentElement) if (getComputedStyle(p).position === 'fixed') { over.add(p); break; }
    }
    let took = false;
    for (const e of over) {
      const r = e.getBoundingClientRect();
      if (e.contains(a.e) || a.p.filter((p) => e.contains(p)).length > 3 || r.height < 90 || r.width < W * 0.3 || e.matches('header,nav') || e.querySelector('nav,input[type="password"]')) continue;
      const t = text(e).slice(0, 4000), frame = e.querySelector('iframe'), from = frame ? name(frame) + ' ' + frame.src.split('?')[0] : '', named = wall.test(name(e) + ' ' + from);
      if (/cookie|consent|privacy/i.test(name(e) + ' ' + from + ' ' + t.slice(0, 300))) continue;
      if (named || (asks.test(t) && r.height > H * 0.25)) { put(e, { display: 'none' }); took = true; }
      else if (!t && !frame && !e.querySelector('img,video,canvas') && r.height > H * 0.9 && r.width > W * 0.9) blank.push(e);
    }
    if (took) for (const e of blank) put(e, { display: 'none' });
  };
  const free = () => {
    for (const e of [root(), document.body]) {
      const s = getComputedStyle(e);
      if (/hidden|clip/.test(s.overflowY)) put(e, { overflow: 'visible', 'overflow-y': 'visible', height: 'auto', 'max-height': 'none' });
      if (s.position === 'fixed') put(e, { position: 'static' });
      if (/blur\((?!0)/.test(s.filter)) put(e, { filter: 'none' });
    }
  };

  let timer, last = 0, cost = 0, styled = false;
  const look = () => {
    timer = undefined;
    const start = performance.now(), a = claims() && article();
    if (a && Math.max(a.p.reduce((n, p) => n + text(p).length, 0), whole.length) > 900) {
      if (!styled) { styled = true; const s = document.createElement('style'); s.textContent = '.toque-no-fade::after,.toque-no-fade::before{background-image:none!important}'; root().append(s); }
      reveal(a); complete(a);
      if (start - clicked > 4000) { uncover(a); free(); }
    }
    last = performance.now(); cost = last - start;
  };
  // As the page changes, for a small part of the time.
  const soon = () => { timer ??= setTimeout(look, Math.max(50, last + Math.max(400, cost * 30) - performance.now())); };
  let begun = false;
  const begin = () => {
    look();
    new MutationObserver(soon).observe(root(), { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'hidden'] });
    addEventListener('load', soon, { once: true });
  };
  window.__toqueWhole = () => {
    if (begun) return;
    begun = true;
    if (document.readyState === 'loading') addEventListener('DOMContentLoaded', begin, { once: true }); else begin();
  };
})();
