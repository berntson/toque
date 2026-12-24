// Hiding in the page: styles from the filter lists, and the smart rules (PageSelector.swift), which
// pick out boxes by what CSS can't see. Runs in a world of its own, which the page's scripts can't read.
//
// A smart rule is {s: [selector…], a: [action, value]}; a selector is a list of steps. A string is CSS;
// [name, argument] is a step below. Each step takes the elements so far and gives the next ones.
(() => {
  if (window.__toqueHide) return;

  const matcher = (t) => {
    const m = /^\/([\s\S]+)\/([a-z]*)$/.exec(t);
    if (m) { try { const r = new RegExp(m[1], m[2].replace(/[gy]/g, '')); return (s) => r.test(s); } catch { return () => false; } }
    return (s) => s.includes(t);
  };
  // `*` stands for anything.
  const whole = (t) => {
    if (/^\/[\s\S]+\/[a-z]*$/.test(t)) return matcher(t);
    const r = new RegExp('^' + t.split('*').map((p) => p.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[\\s\\S]*') + '$');
    return (s) => r.test(s);
  };
  const unquote = (s) => s.trim().replace(/^(["'])([\s\S]*)\1$/, '$2');
  const memo = new Map();
  const once = (kind, arg, make) => { const k = kind + '\0' + arg; let v = memo.get(k); if (!v) memo.set(k, v = make(arg)); return v; };

  const styled = (els, arg, pseudo) => {
    const [name, want] = once('css', arg, (a) => { const i = a.indexOf(':'); return [a.slice(0, i).trim(), whole(unquote(a.slice(i + 1)))]; });
    return els.filter((e) => want(unquote(getComputedStyle(e, pseudo).getPropertyValue(name))));
  };
  const steps = {
    text: (els, a) => { const t = once('text', a, matcher); return els.filter((e) => t(e.textContent)); },
    length: (els, a) => els.filter((e) => e.textContent.length >= +a),
    up: (els, a) => els.map((e) => {
      if (/^\d+$/.test(a)) { for (let n = +a; n > 0 && e; n--) e = e.parentElement; return e; }
      return e.parentElement && e.parentElement.closest(a);
    }).filter(Boolean),
    css: (els, a) => styled(els, a, null),
    'css-before': (els, a) => styled(els, a, '::before'),
    'css-after': (els, a) => styled(els, a, '::after'),
    attr: (els, a) => {
      const [name, value] = once('attr', a, (x) => { const m = /^("[^"]*"|\/(?:\\.|[^/])+\/|[^=]+)(?:=([\s\S]*))?$/.exec(x) || [0, x]; return [whole(unquote(m[1])), m[2] === undefined ? null : whole(unquote(m[2]))]; });
      return els.filter((e) => [...e.attributes].some((t) => name(t.name) && (!value || value(t.value))));
    },
    prop: (els, a) => {
      const [path, value] = once('prop', a, (x) => { const i = x.indexOf('='); return [unquote(i < 0 ? x : x.slice(0, i)).split('.'), i < 0 ? null : whole(unquote(x.slice(i + 1)))]; });
      return els.filter((e) => { let v = e; for (const p of path) { if (v == null) return false; v = v[p]; } return value ? value(String(v)) : v !== undefined; });
    },
    media: (els, a) => (matchMedia(a.startsWith('(') ? a : `(${a})`).matches ? els : []),
    xpath: (els, a) => {
      const out = [];
      for (const e of els) { const r = document.evaluate(a, e, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null); for (let i = 0; i < r.snapshotLength; i++) { const n = r.snapshotItem(i); if (n.nodeType === 1) out.push(n); } }
      return out;
    },
    shadow: (els, a) => els.flatMap((e) => (e.shadowRoot ? [...e.shadowRoot.querySelectorAll(a)] : [])),
    // Everything but these, what they are in and what is in them.
    others: (els) => {
      const keep = new Set(), out = [];
      for (const e of els) for (let p = e; p; p = p.parentElement) keep.add(p);
      for (const e of els) for (let p = e; p && p !== document.body && p !== document.documentElement; p = p.parentElement) for (const s of p.parentElement?.children ?? []) if (!keep.has(s) && !/^(SCRIPT|STYLE|LINK|HEAD)$/.test(s.tagName)) out.push(s);
      return out;
    },
    has: (els, lists) => els.filter((e) => lists.some((l) => run(l, e).length)),
    not: (els, lists) => els.filter((e) => !lists.some((l) => is(e, l))),
    is: (els, lists) => els.filter((e) => lists.some((l) => is(e, l))),
  };

  const is = (e, l) => {
    if (typeof l[0] !== 'string') return false;
    if (!l.slice(1).some((s) => typeof s === 'string' || s[0] === 'up' || s[0] === 'xpath' || s[0] === 'others')) return e.matches(l[0]) && rest([e], l, 1).length > 0;
    return run(l, document).includes(e);
  };
  // CSS that goes on from an element: down from it, to a sibling, or more about itself.
  const go = (e, css) => {
    if (css.startsWith(' ')) return [...e.querySelectorAll(css)];
    if (css.startsWith(':scope ')) {
      if (css[7] === '>') return [...e.querySelectorAll(css)];
      if (!e.parentElement) return [];
      return [...e.parentElement.querySelectorAll(`:scope > :nth-child(${[...e.parentElement.children].indexOf(e) + 1}) ${css.slice(7)}`)];
    }
    const m = /^((?:\[[^\]]*\]|\([^)]*\)|[^\s>+~[(])+)\s*([>+~]?)\s*(.*)$/.exec(css);
    if (!m || !e.matches(m[1])) return [];
    return m[3] ? go(e, m[2] ? `:scope ${m[2]} ${m[3]}` : ' ' + m[3]) : [e];
  };
  const rest = (els, l, from) => {
    for (let i = from; i < l.length && els.length; i++) {
      els = typeof l[i] === 'string' ? els.flatMap((e) => go(e, l[i])) : steps[l[i][0]](els, l[i][1]);
      if (i < l.length - 1 || els.length > 1) els = [...new Set(els)];
    }
    return els;
  };
  const run = (l, root) => {
    if (typeof l[0] !== 'string') return rest(l[0][0] === 'xpath' ? [root] : [...root.querySelectorAll('*')], l, 0);
    return rest(l[0].startsWith(':scope') && root !== document ? go(root, l[0]) : [...root.querySelectorAll(l[0])], l, 1);
  };

  const declarations = (t) => {
    const s = document.createElement('i').style; s.cssText = t;
    return [...s].map((p) => [p, s.getPropertyValue(p)]);
  };
  const names = (e, pattern) => { const t = whole(pattern); return (n) => t(n); };
  const actions = {
    remove: (e) => { e.textContent = ''; e.remove(); },
    'remove-attr': (e, a) => { const t = names(e, a); for (const n of e.getAttributeNames()) if (t(n)) e.removeAttribute(n); },
    'remove-class': (e, a) => { const t = names(e, a); for (const c of [...e.classList]) if (t(c)) e.classList.remove(c); },
  };

  let rules = [], observer, timer, last = 0, cost = 0;
  const options = { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['class', 'id', 'style', 'src', 'href', 'hidden'] };
  const apply = () => {
    timer = undefined;
    const start = performance.now();
    if (rules.some((r) => r.keeps)) observer?.disconnect();
    for (const r of rules) {
      let found;
      try { found = new Set(r.s.flatMap((l) => run(l, document))); } catch { r.bad = true; continue; }
      const [kind, value] = r.a;
      if (kind && kind !== 'style') { for (const e of found) actions[kind](e, value); continue; }
      r.set ??= kind ? declarations(value) : [['display', 'none']];
      for (const e of found) {
        const had = r.on.get(e);
        if (!had) r.on.set(e, r.set.map(([p]) => [p, e.style.getPropertyValue(p), e.style.getPropertyPriority(p)]));
        for (const [p, v] of r.set) if (e.style.getPropertyPriority(p) !== 'important' || !had) e.style.setProperty(p, v, 'important');
      }
      // What no longer fits comes back as it was.
      for (const [e, was] of r.on) if (!found.has(e)) { for (const [p, v, i] of was) v ? e.style.setProperty(p, v, i) : e.style.removeProperty(p); r.on.delete(e); }
    }
    rules = rules.filter((r) => !r.bad);
    last = performance.now(); cost = last - start;
    if (rules.length) observer?.observe(document, options);
  };
  // As the page changes, but never for more than about a tenth of the time.
  const soon = () => { timer ??= setTimeout(apply, Math.max(20, last + Math.min(cost * 10, 2000) - performance.now())); };

  window.__toqueHide = ({ hide = [], css = [], smart = [] }) => {
    if (hide.length || css.length) {
      const el = document.createElement('style');
      const add = () => {
        (document.head || document.documentElement).append(el);
        const sheet = el.sheet; if (!sheet) return;
        // One selector WebKit can't read spoils a rule: together first, one by one if that fails.
        const put = (r) => { try { sheet.insertRule(r, sheet.cssRules.length); return true; } catch { return false; } };
        if (hide.length && !put(hide.join(',') + '{display:none!important}')) for (const h of hide) put(h + '{display:none!important}');
        css.forEach(put);
      };
      if (document.documentElement) add();
      else new MutationObserver((_, o) => { if (document.documentElement) { o.disconnect(); add(); } }).observe(document, { childList: true });
      // Some pages replace their whole head.
      addEventListener('DOMContentLoaded', () => { if (!el.isConnected) add(); }, { once: true });
      addEventListener('load', () => { if (!el.isConnected) add(); }, { once: true });
    }
    if (smart.length) {
      rules.push(...smart.map((r) => ({ ...JSON.parse(r), on: new Map(), keeps: true })));
      if (!observer) { observer = new MutationObserver(soon); observer.observe(document, options); }
      if (document.body) soon();
      addEventListener('load', soon, { once: true });
    }
  };
})();
