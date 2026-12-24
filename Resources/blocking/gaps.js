// Closes the space an ad was to fill: a box named as one, with nothing in it but perhaps a label. Sites
// give these a fixed height, so a blocked ad leaves a hole. Runs in the page's main frame, in a world of
// its own. A box that is filled after all comes back.
(() => {
  if (window.__toqueGaps) return;
  const named = '[class*="ad" i],[id*="ad" i],[class*="sponsor" i],[id*="sponsor" i],[data-ad],[data-ad-slot],[data-ad-unit]';
  const word = /(?:^|[^a-z])(?:ads?|adverts?|advertisements?|advertising|ad(?:slot|unit|box|container|wrapper|banner)s?|adsbygoogle|dfp|sponsor(?:ed)?)(?:$|[^a-z])/i;
  const label = /^(?:(?:advertisements?|advertising|ads?|sponsored(?: content)?|reklam|annons|anzeige|werbung|publicité|publicidad|pubblicità|advertentie|(?:(?:article|story|content) )?continues? (?:reading )?below(?: (?:this )?(?:ad|advertisement))?|scroll to continue)[\s.:·|–—-]*)*$/i;
  const things = 'img,picture,video,audio,canvas,svg,iframe,object,embed,input,textarea,select,button';

  const isNamed = (e) => ['data-ad', 'data-ad-slot', 'data-ad-unit'].some((n) => e.hasAttribute(n))
    || word.test(`${e.id} ${e.getAttribute('class') || ''}`.replace(/([a-z\d])([A-Z])/g, '$1-$2'));
  const shows = (e) => { const r = e.getBoundingClientRect(); return r.width > 2 && r.height > 2 && getComputedStyle(e).visibility !== 'hidden'; };
  const empty = (e) => {
    if (e.matches(things) || e.shadowRoot || !label.test(e.innerText.trim())) return false;
    if (getComputedStyle(e).backgroundImage !== 'none') return false;
    // A component of the site's own may draw where a script can't look.
    for (const c of e.querySelectorAll('*')) if ((c.matches(things) || c.shadowRoot || c.localName.includes('-')) && shows(c)) return false;
    return true;
  };
  const size = (e) => e.getElementsByTagName('*').length + ':' + e.textContent.length;

  const closed = new Map();   // element → its size when closed, and the styles it had
  const close = (e) => {
    // Beside other things in a row or grid, only the height goes, so the others keep their places.
    const p = getComputedStyle(e.parentElement), row = /grid/.test(p.display) || (/flex/.test(p.display) && !p.flexDirection.startsWith('column'));
    const set = row ? ['height', 'min-height', 'padding-top', 'padding-bottom'].map((n) => [n, '0']) : [['display', 'none']];
    closed.set(e, { size: size(e), was: set.map(([n]) => [n, e.style.getPropertyValue(n), e.style.getPropertyPriority(n)]) });
    for (const [n, v] of set) e.style.setProperty(n, v, 'important');
  };
  const open = (e) => {
    for (const [n, v, i] of closed.get(e).was) v ? e.style.setProperty(n, v, i) : e.style.removeProperty(n);
    closed.delete(e);
  };

  let timer, last = 0, cost = 0;
  const look = () => {
    timer = undefined;
    const start = performance.now();
    for (const [e, c] of closed) if (!e.isConnected) closed.delete(e); else if (size(e) !== c.size) open(e);
    for (let e of document.body.querySelectorAll(named)) {
      if (closed.has(e) || !isNamed(e)) continue;
      const r = e.getBoundingClientRect();
      if (r.height < 40 || r.width < 100 || !empty(e)) continue;
      close(e);
      // What held nothing else goes too, with its padding.
      for (let p = e.parentElement; p && p !== document.body && !p.matches('main,article') && [...p.children].every((c) => closed.has(c) || /^(SCRIPT|STYLE|LINK|TEMPLATE)$/.test(c.tagName)) && empty(p); p = p.parentElement) close(p);
    }
    last = performance.now(); cost = last - start;
  };
  // As the page changes, twice a second at most and for a small part of the time.
  const soon = () => { timer ??= setTimeout(look, Math.max(50, last + Math.max(500, cost * 30) - performance.now())); };
  let begun = false;
  const begin = () => { look(); new MutationObserver(soon).observe(document.body, { childList: true, subtree: true }); };
  window.__toqueGaps = () => {
    if (begun) return;
    begun = true;
    if (document.readyState === 'loading') addEventListener('DOMContentLoaded', begin, { once: true }); else begin();
    addEventListener('load', soon, { once: true });   // styles may give a box its height late
  };
})();
