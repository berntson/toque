// Toque's scriptlets: the small scripts filter lists run in a page by name. Written for Toque from the
// descriptions the list makers publish (uBlock's "Resources library", AdGuard's "About scriptlets").
// A page gets only the ones it calls and the helpers those use, before its own scripts run.
//
// `//# name | other names` starts a scriptlet, a function s_name (every other character than a letter
// or digit becomes _); `//: name` starts a helper. Scriptlets.swift cuts the file at those lines.

//: pattern
const pattern = (s = '') => {
  const m = /^\/([\s\S]+)\/([dgimsuvy]*)$/.exec(s);
  if (m) { try { return new RegExp(m[1], m[2].replace(/[gy]/g, '')); } catch { return /(?!)/; } }
  return new RegExp(s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
};
//: test
// A pattern, or `!pattern` for whatever does not fit it. Nothing given fits everything.
const test = (s) => {
  if (s === undefined || s === '' || s === '*') return () => true;
  const no = s.length > 1 && s[0] === '!', r = pattern(no ? s.slice(1) : s);
  return (t) => r.test(t) !== no;
};
//: options
// The name, value pairs that may follow a scriptlet's own arguments.
const options = (list) => { const o = {}; for (let i = 0; i + 1 < list.length; i += 2) o[list[i]] = list[i + 1]; return o; };
//: text
const text = (v) => {
  try {
    if (typeof v === 'string') return v;
    if (typeof v === 'function') return Function.prototype.toString.call(v);
    if (v instanceof Element) return v.outerHTML;
    if (v && typeof v === 'object') return JSON.stringify(v) ?? String(v);
    return String(v);
  } catch { return ''; }
};
//: stop
// Ends the script that is running, without an error for the page to see.
const stopToken = Math.random().toString(36).slice(2, 12);
addEventListener('error', (e) => { if (String(e.message).includes(stopToken)) { e.preventDefault(); e.stopImmediatePropagation(); } }, true);
const stop = () => { throw new ReferenceError(stopToken); };
//: place
// The object that holds the last name of `a.b.c`, and that name.
const place = (path) => {
  const names = path.split('.'), last = names.pop();
  let o = window;
  for (const n of names) { o = o?.[n]; if (o === null || (typeof o !== 'object' && typeof o !== 'function')) return [null, last]; }
  return [o, last];
};
//: wrap
// Puts `handler(target, this, args, isNew)` in front of a function. It still looks like the built-in one.
const wrap = (path, handler) => {
  const [o, k] = typeof path === 'string' ? place(path) : path;
  const f = o?.[k];
  if (typeof f !== 'function') return false;
  const p = new Proxy(f, { apply: (t, self, args) => handler(t, self, args, false), construct: (t, args, n) => handler(t, n, args, true) });
  try { o[k] = p; } catch {}
  if (o[k] !== p) { try { Object.defineProperty(o, k, { value: p, configurable: true, writable: true }); } catch { return false; } }
  return true;
};
//: call
const call = (t, self, args, made) => (made ? Reflect.construct(t, args, self) : Reflect.apply(t, self, args));
//: trap
// Watches `a.b.c`, also before `a` or `b` exist. `make(value)` gives the property's get and set.
const trap = (path, make) => {
  const at = (o, names) => {
    const k = names[0], more = names.slice(1);
    const d = Object.getOwnPropertyDescriptor(o, k);
    if (more.length) {
      const object = (x) => x !== null && (typeof x === 'object' || typeof x === 'function'), next = o[k];
      if (object(next)) at(next, more);
      if (d && !d.configurable) return;
      // Several rules may wait for the same object: each new one goes in front of those before it.
      let v = next;
      const get = d?.get ?? (() => v), set = d?.get ? d.set : (n) => { v = n; };
      try { Object.defineProperty(o, k, { configurable: true, enumerable: true, get, set(n) { set?.call(this, n); const now = get.call(this); if (object(now)) at(now, more); } }); } catch {}
      return;
    }
    if (d && !d.configurable) return;
    const t = make(d?.get ? d.get.call(o) : o[k], d, o);
    if (t) { try { Object.defineProperty(o, k, { configurable: t.fixed ? false : true, enumerable: d ? d.enumerable : true, get: t.get, set: t.set }); } catch {} }
  };
  at(window, path.split('.'));
};
//: constant
const constant = (s, any) => {
  const noop = function () {};
  switch (s) {
    case 'undefined': return undefined;
    case 'null': return null;
    case 'true': return true;
    case 'false': return false;
    case '': case 'emptyStr': return '';
    case 'emptyArr': case '[]': return [];
    case 'emptyObj': case '{}': return {};
    case 'noopFunc': return noop;
    case 'trueFunc': return () => true;
    case 'falseFunc': return () => false;
    case 'throwFunc': return () => { throw ''; };
    case 'noopCallbackFunc': return () => noop;
    case 'noopPromiseResolve': return () => Promise.resolve(new Response());
    case 'noopPromiseReject': return () => Promise.reject();
    case 'yes': case 'no': case 'on': case 'off': case 'accept': case 'reject': case 'accepted': case 'rejected': case 'allowed': case 'denied': case 'approve': case 'necessary': case 'Yes': case 'No': return s;
  }
  if (s === 'NaN') return NaN;
  if (/^-?\d+(\.\d+)?$/.test(s) && (any || Math.abs(+s) <= 0x7FFF)) return +s;
  if (any) {
    if (s.startsWith('json:')) return JSON.parse(s.slice(5));
    try { const v = JSON.parse(s); return v && typeof v === 'object' && 'value' in v && Object.keys(v).length === 1 ? v.value : v; } catch { return s; }
  }
  throw 0;
};
//: stackHas
const stackHas = (want) => {
  if (!want) return () => true;
  const inline = want.includes('inlineScript'), injected = want.includes('injectedScript');
  const t = test(want), here = location.href.replace(/#.*/, '');
  return () => {
    const lines = (new Error().stack || '').split('\n').slice(2);
    if ((inline && want === 'inlineScript') || injected) return lines.some((l) => (inline && l.includes(here)) || (injected && !/https?:/.test(l)));
    return t(lines.map((l) => l.replace('@', ' ').trim()).join('\n')) || t(lines.map((l) => 'at ' + l.replace(/^(.*)@(.*)$/, '$1 ($2)')).join('\n'));
  };
};
//: change
// Runs `f` now, as the page grows, and, unless told otherwise, until it is loaded.
const change = (f, { stay = true, attributes = false } = {}) => {
  let due, o;
  const go = () => { due = undefined; try { f(); } catch {} o?.takeRecords(); };
  const begin = () => {
    go();
    o = new MutationObserver(() => { due ??= setTimeout(go, 20); });
    o.observe(document, { childList: true, subtree: true, attributes });
    if (!stay) addEventListener('load', () => setTimeout(() => { go(); o.disconnect(); }, 50), { once: true });
  };
  document.documentElement ? begin() : new MutationObserver((_, m) => { if (document.documentElement) { m.disconnect(); begin(); } }).observe(document, { childList: true });
};
//: ready
const ready = (f) => (document.readyState === 'loading' ? addEventListener('DOMContentLoaded', f, { once: true }) : f());
//: deep
// `a >>> b`: b inside the shadow tree of a.
const deep = (selector) => {
  let roots = [document];
  const parts = selector.split('>>>').map((p) => p.trim());
  for (const [i, p] of parts.entries()) {
    const found = roots.flatMap((r) => [...r.querySelectorAll(p)]);
    if (i === parts.length - 1) return found;
    roots = found.map((e) => e.shadowRoot).filter(Boolean);
  }
  return [];
};
//: shadows
// Calls `f` with every shadow tree the page makes.
const shadows = (f) => {
  wrap('Element.prototype.attachShadow', (t, self, args) => { const r = Reflect.apply(t, self, args); setTimeout(() => f(r, self), 0); new MutationObserver(() => f(r, self)).observe(r, { childList: true, subtree: true }); return r; });
  change(() => { for (const e of document.querySelectorAll('*')) if (e.shadowRoot) f(e.shadowRoot, e); }, { stay: false });
};
//: request
// Whether a request fits `url:… method:…`, or an address alone.
const request = (want = '') => {
  const props = /^(?:!?\/|[^ ]*:\/\/)/.test(want) || !/(^| )[a-zA-Z]+:/.test(want) ? [['url', test(want)]]
    : want.split(/ (?=[a-zA-Z]+:)/).map((p) => { const i = p.indexOf(':'); return /^https?$/.test(p.slice(0, i)) ? ['url', test(p)] : [p.slice(0, i), test(p.slice(i + 1))]; });
  return (r) => props.every(([k, t]) => r[k] !== undefined && t(String(r[k])));
};
//: fetched
const fetched = ([input, init]) => {
  const r = input instanceof Request ? { url: input.url, method: input.method, mode: input.mode, credentials: input.credentials, body: '' } : { url: String(input), method: 'GET' };
  for (const k in init || {}) if (typeof init[k] !== 'object' || k === 'body') r[k] = init[k];
  return r;
};
//: filler
// What a stopped request answers with.
const filler = (kind = '') => {
  if (kind === 'true') return Math.random().toString(36).slice(2);
  if (kind === 'emptyObj') return '{}';
  if (kind === 'emptyArr') return '[]';
  const m = /^length:(\d+)(?:-(\d+))?$/.exec(kind);
  if (m) { const n = Math.min(500000, +m[1] + Math.floor(Math.random() * ((+m[2] || +m[1]) - +m[1] + 1))); let s = ''; while (s.length < n) s += Math.random().toString(36).slice(2) + ' '; return s.slice(0, n); }
  return /^(emptyStr|false|)$/.test(kind) ? '' : null;
};
//: answer
const answer = (r, body, like) => {
  const a = new Response(body, like ? { status: like.status, statusText: like.statusText, headers: like.headers } : { status: 200, statusText: 'OK' });
  const p = { url: like?.url || new URL(r.url, document.baseURI).href, type: like?.type || (new URL(r.url, document.baseURI).origin === origin ? 'basic' : 'cors'), ok: like ? like.ok : true, redirected: like?.redirected || false };
  for (const k in p) Object.defineProperty(a, k, { value: p[k] });
  return a;
};
//: editFetch
// Lets `edit(text)` rewrite what matching fetches bring back (undefined: leave it).
const editFetch = (want, edit) => {
  const fits = request(want);
  wrap('fetch', async (t, self, args) => {
    const got = Reflect.apply(t, self, args);
    let r; try { r = fetched(args); if (!fits(r)) return got; } catch { return got; }
    const res = await got;
    try { const before = await res.clone().text(), after = edit(before); if (after === undefined || after === before) return res; return answer(r, after, res); } catch { return res; }
  });
};
//: editXHR
const editXHR = (want, edit) => {
  const fits = request(want), mine = new WeakMap(), P = XMLHttpRequest.prototype;
  wrap('XMLHttpRequest.prototype.open', (t, self, args) => { try { fits({ method: args[0], url: String(args[1]) }) ? mine.set(self, {}) : mine.delete(self); } catch {} return Reflect.apply(t, self, args); });
  for (const k of ['response', 'responseText']) {
    const d = Object.getOwnPropertyDescriptor(P, k);
    Object.defineProperty(P, k, { ...d, get() {
      const v = d.get.call(this), m = mine.get(this);
      if (!m || this.readyState !== 4 || v === null || v === '') return v;
      if (typeof v !== 'string' && this.responseType !== 'json') return v;
      if (!(k in m)) { try { const s = typeof v === 'string' ? v : JSON.stringify(v), e = edit(s); m[k] = e === undefined ? v : typeof v === 'string' ? e : JSON.parse(e); } catch { m[k] = v; } }
      return m[k];
    } });
  }
};
//: prune
// Takes `a.b.[].c` paths out of an object: `[]` or `*` is every member, `[-]` and `{-}` take out the
// members that have what follows. False when nothing was there.
const prune = (root, paths, needs = '', check = () => true) => {
  const list = (s) => s.split(/\s+/).filter(Boolean).map((p) => p.split('.'));
  const seen = (o, p, i = 0) => {
    if (i === p.length) return true;
    if (o === null || typeof o !== 'object') return false;
    if (p[i] === '[]' || p[i] === '{}' || p[i] === '*' || p[i] === '[-]' || p[i] === '{-}') return Object.values(o).some((v) => seen(v, p, i + 1)) || (p[i] === '*' && seen(o, p, i + 1));
    return p[i] in o && seen(o[p[i]], p, i + 1);
  };
  if (!check() || !list(needs).every((p) => seen(root, p))) return false;
  let done = false;
  const cut = (o, p, i) => {
    if (o === null || typeof o !== 'object') return;
    const k = p[i], end = i === p.length - 1;
    if (k === '[-]' || k === '{-}') {
      for (const m of Object.keys(o).reverse()) if (seen(o[m], p, i + 1)) { Array.isArray(o) ? o.splice(+m, 1) : delete o[m]; done = true; }
    } else if (k === '[]' || k === '{}' || k === '*') {
      if (end) { if (k === '*') for (const m of Object.keys(o)) { delete o[m]; done = true; } return; }
      if (k === '*') cut(o, p, i + 1);
      for (const m of Object.keys(o)) cut(o[m], p, k === '*' && p[0] === '*' && i === 0 ? i : i + 1);
    } else if (k in o) { if (end) { delete o[k]; done = true; } else cut(o[k], p, i + 1); }
  };
  for (const p of list(paths)) cut(root, p, 0);
  return done;
};
//: jsonpath
// uBlock's and AdGuard's JSON paths: `.a`, `..a`, `.*`, `[0]`, `["a"]`, `./name pattern/`, and tests such
// as `[?.type=="ad"]` or `[?(@.id)]`. With `=value`, `+=object` or `=repl(…)` at the end what is found is
// changed; without, taken out. Gives edit(object), which says how many places it changed.
const jsonpath = (src) => {
  let s = src.replace(/^v\d+:/, ''), i = 0;
  const str = () => { const q = s[i++]; let o = ''; while (i < s.length && s[i] !== q) { if (s[i] === '\\') i++; o += s[i++]; } i++; return o; };
  const name = () => {
    if (s[i] === '"' || s[i] === "'") return str();
    if (s[i] === '/') { let j = i + 1; while (j < s.length && (s[j] !== '/' || s[j - 1] === '\\')) j++; const r = pattern(s.slice(i, j + 1)); i = j + 1; return r; }
    const m = /^[^\s.[\]=!<>()~^*$+&|?"']+/.exec(s.slice(i)); if (!m) return null; i += m[0].length; return m[0];
  };
  const steps = () => {
    const out = [];
    if (s[i] === '$' || s[i] === '@') i++;
    for (;;) {
      if (s.startsWith('+=', i) || i >= s.length) break;
      if (s[i] === '.') {
        i++; const down = s[i] === '.'; if (down) i++;
        if (s[i] === '*') { i++; out.push({ down, all: true }); }
        else if (s[i] === '[') { if (down) out.push({ down, self: true }); }
        else { const n = name(); if (n === null) throw 0; out.push({ down, name: n }); }
      } else if (s[i] === '[') {
        i++;
        if (s[i] === '*') { i += 2; out.push({ all: true }); continue; }
        if (s[i] === '?') {
          i++; const round = s[i] === '('; if (round) i++;
          const no = s[i] === '!'; if (no) i++;
          const p = steps(); let op = '', value;
          const m = /^\s*(===?|!==?|\^=|\$=|\*=|<=|>=|<|>|=)\s*/.exec(s.slice(i));
          if (m) {
            op = m[1]; i += m[0].length;
            if (s[i] === '"' || s[i] === "'") value = str();
            else if (s[i] === '/') value = name();
            else { const e = /^[^\])]+/.exec(s.slice(i))[0]; i += e.length; value = JSON.parse(e); }
          }
          if (round) i++;
          i++; out.push({ test: p, op, value, no }); continue;
        }
        const n = s[i] === '"' || s[i] === "'" ? str() : (() => { const m = /^-?\d+/.exec(s.slice(i)); if (!m) throw 0; i += m[0].length; return +m[0]; })();
        i++; out.push({ name: n });
      } else break;
    }
    return out;
  };
  const path = steps();
  let set, merge = false;
  if (s.startsWith('+=', i)) { merge = true; set = JSON.parse(s.slice(i + 2)); }
  else if (s[i] === '=') {
    const v = s.slice(i + 1), m = /^repl\(([\s\S]*)\)$/.exec(v);
    if (m) { const r = JSON.parse(m[1]); set = (o) => (typeof o === 'string' ? o.replace(r.regex ? new RegExp(r.regex.replace(/^\/|\/[a-z]*$/g, ''), r.flags || '') : r.pattern, r.replacement) : o); }
    else set = JSON.parse(v);
  } else if (i < s.length) throw 0;
  const holds = (v, st) => {
    const found = find(v, st.test);
    const ok = found.some(([o, k]) => {
      const x = o[k];
      switch (st.op) {
        case '': return true;
        case '==': case '===': return x === st.value || (st.op === '==' && String(x) === String(st.value));
        case '!=': case '!==': return x !== st.value;
        case '^=': return String(x).startsWith(st.value);
        case '$=': return String(x).endsWith(st.value);
        case '*=': return st.value instanceof RegExp ? st.value.test(x) : String(x).includes(st.value);
        case '=': return st.value instanceof RegExp ? st.value.test(x) : x === st.value;
        case '<': return x < st.value; case '>': return x > st.value; case '<=': return x <= st.value; default: return x >= st.value;
      }
    });
    return ok !== !!st.no;
  };
  // Places are [object, key] pairs; the start is { r: root } at 'r'.
  const find = (root, p) => {
    let at = [[{ r: root }, 'r']];
    for (const st of p) {
      const next = [], obj = (v) => v !== null && typeof v === 'object';
      const each = (v) => {
        if (!obj(v)) return;
        if (st.all) for (const k of Object.keys(v)) next.push([v, k]);
        else if (st.name instanceof RegExp) { for (const k of Object.keys(v)) if (st.name.test(k)) next.push([v, k]); }
        else { const k = typeof st.name === 'number' && st.name < 0 && Array.isArray(v) ? v.length + st.name : st.name; if (Object.hasOwn(v, k)) next.push([v, k]); }
      };
      const walk = (v, f, n = 0) => { if (!obj(v) || n > 60) return; f(v); for (const k of Object.keys(v)) walk(v[k], f, n + 1); };
      for (const [o, k] of at) {
        const v = o[k];
        if (st.test) {
          // On a list it picks members; on anything else it says whether to go on.
          if (Array.isArray(v)) { for (const m of Object.keys(v)) if (holds(v[m], st)) next.push([v, m]); }
          else if (holds(v, st)) next.push([o, k]);
        } else if (st.self) { next.push([o, k]); walk(v, (x) => { for (const m of Object.keys(x)) if (obj(x[m])) next.push([x, m]); }); }
        else if (st.down) walk(v, each); else each(v);
      }
      at = next;
      if (!at.length) break;
    }
    return at;
  };
  const edit = (root) => {
    const at = find(root, path);
    for (const [o, k] of at.reverse()) {
      if (set === undefined) { Array.isArray(o) ? o.splice(+k, 1) : delete o[k]; }
      else if (merge) { if (o[k] && typeof o[k] === 'object') Object.assign(o[k], set); }
      else o[k] = typeof set === 'function' ? set(o[k]) : structuredClone(set);
    }
    return at.length;
  };
  edit.found = (root) => find(root, path);
  return edit;
};
//: editJSON
// Text of JSON, or of JSON lines, with each value edited; undefined when nothing changed.
const editJSON = (edit, lines) => (s) => {
  let n = 0;
  const one = (t) => { try { const o = JSON.parse(t); if (o && typeof o === 'object') { const c = edit(o); if (c) { n++; return JSON.stringify(o); } } } catch {} return t; };
  const out = lines ? s.split('\n').map(one).join('\n') : one(s);
  return n ? out : undefined;
};
//: propsOf
const propsOf = (rest) => options(rest).propsToMatch ?? '';
//: when
const when = (v) => { switch (v) { case '$now$': return String(Date.now()); case '$currentDate$': return Date(); case '$currentISODate$': return new Date().toISOString(); default: return v.replace(/\$now\$/g, () => Date.now()); } };
//: plainValue
// The values a cookie or stored item may be given by a rule: ones that say yes, no or how many.
const plainValue = (v) => /^\d+$/.test(v) ? +v <= 0x7FFF : /^(?:true|false|t|f|yes|no|y|n|ok|on|off|none|all|accept|accepted|notaccepted|reject|rejected|decline|declined|deny|denied|allow|allowed|disallow|forbidden|forever|enable|enabled|disable|disabled|approve|approved|necessary|required|essential|functional|optional|dismiss|dismissed|close|closed|hide|hidden|show|shown|checked|unchecked|undecided|agree|agreed|disagree|granted|set|done|seen|viewed|read|consent|configured|selected|saved|ignore|ignored|essentials|only-essential|under|unset|default|0|1|)$/i.test(v);
//: putCookie
const putCookie = (name, value, { path = '/', seconds, domain } = {}) => {
  if (/[;\n]/.test(name + value + (path || '') + (domain || ''))) return false;
  const enc = (s) => (/[=\s]/.test(s) ? encodeURIComponent(s) : s);
  let c = `${enc(name)}=${value}`;
  if (seconds) c += `; expires=${new Date(Date.now() + seconds * 1000).toUTCString()}`;
  if (path !== 'none') c += `; path=${path || '/'}`;
  if (domain) c += `; domain=${domain}`;
  if (/^__(Secure|Host)-/.test(name)) c += '; Secure';
  document.cookie = c;
  return document.cookie.split('; ').some((x) => x.startsWith(`${enc(name)}=`));
};
//: cookieArgs
const cookieArgs = (path, rest) => {
  const o = { path: path || '/' };
  if (rest[0] === 'domain') o.domain = rest[1]; else if (rest[0] && rest[0] !== 'reload' && rest[0].includes('.')) o.domain = rest[0];
  return o;
};
//: later
const later = (s) => ({ '1year': 31536000, '1day': 86400 }[s] ?? (+s || 0));
//: reloadOnce
const reloadOnce = (had, name) => { if (!had && document.cookie.includes(name + '=')) location.reload(); };
//: putItem
const putItem = (store, key, value) => {
  try {
    const s = window[store];
    if (value === '$remove$') { const m = /^\/[\s\S]+\/[a-z]*$/.test(key) && pattern(key); for (const k of Object.keys(s)) if (m ? m.test(k) : k === key) s.removeItem(k); } else s.setItem(key, value);
  } catch {}
};
//: nodes
// Runs `f` on each node of a kind as the page's text arrives, before a script in it runs.
const nodes = (kind, f, stay) => {
  const k = /^\/.*\/[a-z]*$/.test(kind) ? pattern(kind) : { test: (n) => n === kind.toLowerCase() };
  const see = (n) => { if (k.test(n.nodeName.toLowerCase()) && n !== document.currentScript) { try { f(n); } catch {} } };
  const all = (r) => { see(r); if (r.firstChild) { const w = document.createTreeWalker(r, kind.toLowerCase() === '#text' ? NodeFilter.SHOW_TEXT : NodeFilter.SHOW_ALL); while (w.nextNode()) see(w.currentNode); } };
  const o = new MutationObserver((ms) => { for (const m of ms) for (const n of m.addedNodes) (m.target.nodeName === 'SCRIPT' && see(m.target), all(n)); });
  if (document.documentElement) all(document.documentElement);
  o.observe(document, { childList: true, subtree: true });
  if (!stay) ready(() => setTimeout(() => o.disconnect(), 3000));
};
//: put
// A node's text, also where the page asks for trusted text only.
const put = (n, s) => {
  if (n.nodeName === 'SCRIPT' && window.trustedTypes?.createPolicy) { try { s = trustedTypes.createPolicy('t' + Math.random().toString(36).slice(2), { createScript: (x) => x }).createScript(s); } catch {} }
  n.textContent = s;
};
//: swap
const swap = (s, from, to) => {
  const m = /^\/([\s\S]+)\/([a-z]*)$/.exec(from);
  if (from === '' || from === '*') return to;
  return m ? s.replace(new RegExp(m[1], m[2]), to) : s.replaceAll(from, () => to);
};
//: timers
const timers = (name, needle, delay, act) => {
  const f = test(needle), no = delay?.[0] === '!', d = (delay ?? '').replace('!', '');
  const [a, b] = d.split('-').map(Number), any = d === '' || d === '*';
  wrap(name, (t, self, args) => {
    let hit = false;
    try { const n = Number(args[1]) || 0; hit = f(text(args[0])) && (any || (Number.isNaN(b ?? 0) || b === undefined ? n === a : n >= a && n <= b) !== no); } catch {}
    if (hit) args = act([...args]);
    return Reflect.apply(t, self, args);
  });
};
//: classesOrAttributes
const classesOrAttributes = (raw, selector, how = '', drop, selectorOf) => {
  const names = raw.split(/\s*\|\s*/).filter(Boolean), sel = selector || names.map(selectorOf).join(',');
  const f = () => { for (const e of deep(sel)) for (const n of names) drop(e, n); };
  if (/asap/.test(how)) f();
  /stay/.test(how) ? change(f, { attributes: true }) : /complete/.test(how) ? addEventListener('load', f, { once: true }) : change(f, { stay: false });
};
//: dummy
// Stands in for a library: any part of it can be read, called or made, and nothing happens.
const dummy = (own = {}) => {
  const p = new Proxy(function () {}, {
    get: (t, k) => (k in own ? own[k] : k === Symbol.toPrimitive ? () => '' : k === 'then' || typeof k === 'symbol' ? undefined : k === 'length' ? 0 : p),
    set: (t, k, v) => { own[k] = v; return true; }, apply: () => p, construct: () => p, has: () => true,
  });
  return p;
};

//# set-constant | set, set-constant.js
function s_set_constant(path, value, ...rest) {
  let v; try { v = constant(value); } catch { return; }
  s_fix(path, v, value, rest);
}
//: s_fix
function s_fix(path, v, raw, rest) {
  const o = rest[0] === 'as' || rest[0] === 'runAt' ? options(rest) : { stack: rest[0], wrapper: rest[1] };
  if (o.as === 'function' || o.wrapper === 'asFunction') { const x = v; v = () => x; }
  if (o.as === 'callback' || o.wrapper === 'asCallback') { const x = v; v = () => () => x; }
  if (o.as === 'resolved' || o.wrapper === 'asResolved') v = Promise.resolve(v);
  if (o.as === 'rejected' || o.wrapper === 'asRejected') v = Promise.reject(v);
  const from = o.stack ? stackHas(o.stack) : null;
  const run = () => trap(path, (now) => {
    // A thing of one kind is not turned into another, except to and from nothing.
    if (!from && now !== undefined && now !== null && v !== undefined && v !== null && typeof now !== typeof v && raw !== 'noopFunc' && !o.as) return null;
    let real = now;
    return { get: () => (from && !from() ? real : v), set: (n) => { real = n; } };
  });
  o.runAt === 'interactive' || o.runAt === 'end' ? ready(run) : o.runAt === 'complete' || o.runAt === 'idle' ? addEventListener('load', run) : run();
}
//# trusted-set-constant | trusted-set
function s_trusted_set_constant(path, value, ...rest) { let v; try { v = constant(value, true); } catch { return; } s_fix(path, v, value, rest); }
//# abort-on-property-read | aopr
function s_abort_on_property_read(path) { trap(path, () => ({ get: stop, set() {} })); }
//# abort-on-property-write | aopw
function s_abort_on_property_write(path) { trap(path, (now) => ({ get: () => now, set: stop })); }
//# abort-current-script | acs, acis, abort-current-inline-script
function s_abort_current_script(path, needle, context) {
  const t = test(needle), src = test(context), self = document.currentScript;
  const check = () => {
    const s = document.currentScript;
    if (!s || s === self || (context && !src(s.src))) return;
    let code = s.textContent;
    if (s.src.startsWith('data:text/javascript')) { try { const [h, b] = s.src.split(/,(.*)/s); code = /;base64/.test(h) ? atob(b) : decodeURIComponent(b); } catch {} }
    else if (s.src && !context) return;
    if (t(code)) stop();
  };
  trap(path, (now, d, o) => {
    let v = now;
    return { get() { check(); return d?.get ? d.get.call(this) : v; }, set(n) { check(); if (d?.set) d.set.call(this, n); else v = n; } };
  });
}
//# abort-on-stack-trace | aost
function s_abort_on_stack_trace(path, stack) {
  const from = stackHas(stack);
  trap(path, (now, d) => { let v = now; return { get() { if (from()) stop(); return d?.get ? d.get.call(this) : v; }, set(n) { if (from()) stop(); if (d?.set) d.set.call(this, n); else v = n; } }; });
}
//# prevent-setTimeout | nostif, no-setTimeout-if, setTimeout-defuser
function s_prevent_setTimeout(needle, delay) { if (needle || delay) timers('setTimeout', needle, delay, (a) => { a[0] = () => {}; return a; }); }
//# prevent-setInterval | nosiif, no-setInterval-if, setInterval-defuser
function s_prevent_setInterval(needle, delay) { if (needle || delay) timers('setInterval', needle, delay, (a) => { a[0] = () => {}; return a; }); }
//: faster
const faster = (name, needle, delay, boost) => { const b = Math.min(50, Math.max(0.001, +boost || 0.05)); timers(name, needle, delay === '' || delay === undefined ? '1000' : delay, (a) => { a[1] = a[1] * b; return a; }); };
//# adjust-setTimeout | nano-stb, nano-setTimeout-booster
function s_adjust_setTimeout(needle, delay, boost) { faster('setTimeout', needle, delay, boost); }
//# adjust-setInterval | nano-sib, nano-setInterval-booster
function s_adjust_setInterval(needle, delay, boost) { faster('setInterval', needle, delay, boost); }
//# prevent-requestAnimationFrame | norafif, no-requestAnimationFrame-if
function s_prevent_requestAnimationFrame(needle) { const t = test(needle); if (needle) wrap('requestAnimationFrame', (f, self, a) => Reflect.apply(f, self, t(text(a[0])) ? [() => {}] : a)); }
//# prevent-addEventListener | aeld, addEventListener-defuser
function s_prevent_addEventListener(type, needle, ...rest) {
  const t = test(type), f = test(needle), o = options(rest);
  const on = (e) => !o.elements || (o.elements === 'window' ? e === window : o.elements === 'document' ? e === document : e instanceof Element && e.matches(o.elements));
  const run = () => wrap('EventTarget.prototype.addEventListener', (add, self, a) => {
    try { const h = a[1]; if (t(String(a[0])) && f(h && typeof h === 'object' && h.handleEvent ? text(h.handleEvent) : text(h)) && on(self ?? window)) return undefined; } catch {}
    return Reflect.apply(add, self, a);
  });
  o.runAt === 'interactive' ? ready(run) : run();
}
//# log-addEventListener | aell
function s_log_addEventListener() {}
//# prevent-window-open | nowoif, no-window-open-if, window.open-defuser
function s_prevent_window_open(match = '', delay = '', decoy = '') {
  // AdGuard's older form: 1 or 0 for "fits" or "doesn't", then the pattern.
  let no = false;
  if (match === '1' || match === '0') { no = match === '0'; match = delay; delay = ''; }
  const fits = test(match), seconds = parseInt(delay, 10);
  wrap('open', (t, self, a) => {
    if (fits(a.map(String).join(' ')) === no) return Reflect.apply(t, self, a);
    if (Number.isNaN(seconds)) return decoy === 'obj' || decoy === 'blank' || decoy === '' ? closed() : null;
    // A stand-in the page can hold, gone after a while.
    const e = document.createElement(/^obj/.test(decoy) ? 'object' : 'iframe');
    e.style.cssText = 'position:fixed!important;top:-1px!important;left:-1px!important;width:1px!important;height:1px!important;visibility:hidden!important';
    document.body?.append(e); setTimeout(() => e.remove(), seconds * 1000);
    return e.contentWindow ?? closed();
  });
  function closed() { const w = { closed: false, opener: window, focus() {}, blur() {}, close() { w.closed = true; }, postMessage() {}, moveTo() {}, resizeTo() {}, location: { href: 'about:blank', replace() {}, assign() {} }, document: { write() {}, close() {}, open() {}, body: {} } }; return new Proxy(w, { get: (o, k) => (k in o ? o[k] : typeof window[k] === 'function' && typeof k === 'string' ? () => {} : undefined) }); }
}
//# noeval | noeval.js, silent-noeval
function s_noeval() { window.eval = new Proxy(window.eval, { apply() {} }); }
//# prevent-eval-if | noeval-if
function s_prevent_eval_if(needle) { const t = test(needle); wrap('eval', (f, self, a) => (t(text(a[0])) ? undefined : Reflect.apply(f, self, a))); }
//# prevent-fetch | no-fetch-if
function s_prevent_fetch(want, body, type) { s_stopFetch(want, filler(body) ?? '', type); }
//: s_stopFetch
function s_stopFetch(want, body, type) {
  const fits = request(want);
  wrap('fetch', (t, self, a) => {
    let r; try { r = fetched(a); if (!fits(r)) return Reflect.apply(t, self, a); } catch { return Reflect.apply(t, self, a); }
    const res = answer(r, body); if (type) Object.defineProperty(res, 'type', { value: type });
    return Promise.resolve(res);
  });
}
//# trusted-prevent-fetch
function s_trusted_prevent_fetch(want, body = '', type) { s_stopFetch(want, filler(body) ?? body, type); }
//# prevent-xhr | no-xhr-if
function s_prevent_xhr(want, body) { s_stopXHR(want, filler(body) ?? ''); }
//: s_stopXHR
function s_stopXHR(want, body) {
  const fits = request(want), mine = new WeakMap();
  wrap('XMLHttpRequest.prototype.open', (t, self, a) => { const r = { method: a[0], url: String(a[1]) }; try { fits(r) ? mine.set(self, r) : mine.delete(self); } catch {} return Reflect.apply(t, self, a); });
  wrap('XMLHttpRequest.prototype.send', (t, self, a) => {
    const r = mine.get(self); if (!r) return Reflect.apply(t, self, a);
    let v = body;
    try { switch (self.responseType) { case 'json': v = JSON.parse(body || '{}'); break; case 'arraybuffer': v = new TextEncoder().encode(body).buffer; break; case 'blob': v = new Blob([body]); break; case 'document': v = new DOMParser().parseFromString(body, 'text/html'); break; } } catch {}
    const set = (o) => { for (const k in o) Object.defineProperty(self, k, { configurable: true, value: o[k] }); };
    const url = new URL(r.url, document.baseURI).href;
    set({ getAllResponseHeaders: () => 'content-type: text/plain\r\n', getResponseHeader: () => null });
    setTimeout(() => {
      set({ readyState: 2, status: 200, statusText: 'OK', responseURL: url }); self.dispatchEvent(new Event('readystatechange'));
      const o = { readyState: 4, response: v }; if (typeof v === 'string') o.responseText = v; set(o);
      const n = { lengthComputable: true, loaded: body.length, total: body.length };
      self.dispatchEvent(new Event('readystatechange')); self.dispatchEvent(new ProgressEvent('load', n)); self.dispatchEvent(new ProgressEvent('loadend', n));
    }, 1);
  });
}
//# trusted-prevent-xhr
function s_trusted_prevent_xhr(want, body = '') { s_stopXHR(want, filler(body) ?? body); }
//# prevent-element-src-loading
function s_prevent_element_src_loading(tag, match) {
  const t = test(match), T = tag.toLowerCase(), C = { script: HTMLScriptElement, img: HTMLImageElement, iframe: HTMLIFrameElement, link: HTMLLinkElement }[T];
  if (!C) return;
  const k = T === 'link' ? 'href' : 'src', empty = { script: 'data:text/javascript;base64,KCk9Pnt9', img: 'data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==', iframe: 'data:text/html;base64,PGRpdj48L2Rpdj4=', link: 'data:text/plain;base64,' }[T];
  const d = Object.getOwnPropertyDescriptor(C.prototype, k), asked = new WeakMap();
  const pick = (e, v) => { if (!t(String(v))) { asked.delete(e); return v; } asked.set(e, String(v)); e.removeAttribute('integrity'); return empty; };
  Object.defineProperty(C.prototype, k, { ...d, get() { return asked.get(this) ?? d.get.call(this); }, set(v) { d.set.call(this, pick(this, v)); } });
  wrap('Element.prototype.setAttribute', (f, self, a) => Reflect.apply(f, self, self instanceof C && String(a[0]).toLowerCase() === k ? [a[0], pick(self, a[1])] : a));
}
//# json-prune | json-prune.js
function s_json_prune(paths = '', needs = '', stack = '') {
  const from = stack ? stackHas(stack) : () => true;
  let edit; if (paths.startsWith('$')) { try { edit = jsonpath(paths); } catch { return; } } else edit = (o) => prune(o, paths, needs, from);
  wrap('JSON.parse', (t, self, a) => { const o = Reflect.apply(t, self, a); if (o && typeof o === 'object') { try { edit(o); } catch {} } return o; });
  wrap('Response.prototype.json', (t, self, a) => Reflect.apply(t, self, a).then((o) => { if (o && typeof o === 'object') { try { edit(o); } catch {} } return o; }));
}
//# json-prune-fetch-response
function s_json_prune_fetch_response(paths = '', needs = '', ...rest) { editFetch(propsOf(rest), editJSON((o) => prune(o, paths, needs))); }
//# json-prune-xhr-response
function s_json_prune_xhr_response(paths = '', needs = '', ...rest) { editXHR(propsOf(rest), editJSON((o) => prune(o, paths, needs))); }
//# evaldata-prune
function s_evaldata_prune(paths = '', needs = '') { wrap('eval', (t, self, a) => { const o = Reflect.apply(t, self, a); if (o && typeof o === 'object') prune(o, paths, needs); return o; }); }
//# json-edit | trusted-json-edit
function s_json_edit(path, ...rest) {
  const edit = jsonpath(path), m = options(rest).matches, fits = m ? test(m) : null;
  wrap('JSON.parse', (t, self, a) => { const o = Reflect.apply(t, self, a); if (o && typeof o === 'object' && (!fits || fits(String(a[0])))) { try { edit(o); } catch {} } return o; });
}
//# json-edit-fetch-response | trusted-json-edit-fetch-response
function s_json_edit_fetch_response(path, ...rest) { editFetch(propsOf(rest), editJSON(jsonpath(path))); }
//# json-edit-xhr-response | trusted-json-edit-xhr-response
function s_json_edit_xhr_response(path, ...rest) { editXHR(propsOf(rest), editJSON(jsonpath(path))); }
//# jsonl-edit-fetch-response | trusted-jsonl-edit-fetch-response
function s_jsonl_edit_fetch_response(path, ...rest) { editFetch(propsOf(rest), editJSON(jsonpath(path), true)); }
//# jsonl-edit-xhr-response | trusted-jsonl-edit-xhr-response
function s_jsonl_edit_xhr_response(path, ...rest) { editXHR(propsOf(rest), editJSON(jsonpath(path), true)); }
//# json-edit-fetch-request | trusted-json-edit-fetch-request
function s_json_edit_fetch_request(path, ...rest) {
  const edit = editJSON(jsonpath(path)), fits = request(propsOf(rest));
  wrap('fetch', (t, self, a) => { try { if (typeof a[1]?.body === 'string' && fits(fetched(a))) { const b = edit(a[1].body); if (b !== undefined) a = [a[0], { ...a[1], body: b }]; } } catch {} return Reflect.apply(t, self, a); });
}
//# json-edit-xhr-request | trusted-json-edit-xhr-request
function s_json_edit_xhr_request(path, ...rest) {
  const edit = editJSON(jsonpath(path)), fits = request(propsOf(rest)), mine = new WeakSet();
  wrap('XMLHttpRequest.prototype.open', (t, self, a) => { try { fits({ method: a[0], url: String(a[1]) }) ? mine.add(self) : mine.delete(self); } catch {} return Reflect.apply(t, self, a); });
  wrap('XMLHttpRequest.prototype.send', (t, self, a) => { if (mine.has(self) && typeof a[0] === 'string') a = [edit(a[0]) ?? a[0]]; return Reflect.apply(t, self, a); });
}
//# trusted-json-set
function s_trusted_json_set(method, path, value, needs = '', source = '', stack = '') {
  const edit = jsonpath(path + (value === '$remove$' ? '' : '=null')), v = value === '$remove$' ? undefined : constant(value, true), from = stackHas(stack);
  const go = (o) => { if (!o || typeof o !== 'object' || !from() || !prune(o, '', needs) && needs && !needs.split(' ').every((n) => n.replace(/^\$\.?/, '').split('.').reduce((x, k) => x?.[k], o) !== undefined)) return; if (value === '$remove$') edit(o); else for (const [p, k] of edit.found(o)) p[k] = v; };
  const n = /^arg(?::(\d+))?$/.exec(source);
  wrap(method, (t, self, a, made) => {
    if (n || source === 'args') { for (const x of n ? [a[+(n[1] ?? 0)]] : a) { try { go(x); } catch {} } return call(t, self, a, made); }
    const o = call(t, self, a, made); try { if (o instanceof Promise) return o.then((x) => { go(x); return x; }); go(o); } catch {} return o;
  });
}
//# edit-object-on-setter | trusted-edit-object-on-setter
function s_edit_object_on_setter(path, jp) {
  const edit = jsonpath(jp);
  trap(path, (now) => { let v = now; const go = (o) => { if (o && typeof o === 'object') { try { edit(o); } catch {} } }; go(v); return { get: () => v, set: (n) => { go(n); v = n; } }; });
}
//# trusted-edit-inbound-object | edit-inbound-object
function s_trusted_edit_inbound_object(method, at, jp) { const edit = jsonpath(jp); wrap(method, (t, self, a, made) => { try { const o = a[+at]; if (o && typeof o === 'object') edit(o); } catch {} return call(t, self, a, made); }); }
//# trusted-prune-inbound-object
function s_trusted_prune_inbound_object(method, paths = '', needs = '', stack = '') { const from = stackHas(stack); wrap(method, (t, self, a, made) => { try { const o = a[0]; if (o && typeof o === 'object') paths === '*' ? needs.split(/\s+/).every((n) => n in o) && from() && (a = [{}, ...a.slice(1)]) : prune(o, paths, needs, from); } catch {} return call(t, self, a, made); }); }
//# trusted-replace-xhr-response
function s_trusted_replace_xhr_response(from = '', to = '', want = '') { if (from) editXHR(want, (s) => swap(s, from, to)); }
//# trusted-replace-fetch-response | trusted-rpfr
function s_trusted_replace_fetch_response(from = '', to = '', want = '') { if (from) editFetch(want, (s) => swap(s, from, to)); }
//# m3u-prune
function s_m3u_prune(what, url) {
  const edit = (s) => {
    if (!s.trimStart().startsWith('#EXTM3U')) return undefined;
    if (/^\/[\s\S]+\/[a-z]*m[a-z]*$/.test(what) || /^\/.*\\n.*\/[a-z]*$/.test(what)) return s.replace(new RegExp(/^\/([\s\S]+)\/[a-z]*$/.exec(what)[1], what.replace(/^[\s\S]*\//, '').replace('g', '') + 'g'), '');
    // A segment is its #EXT lines and the address after them.
    const t = pattern(what.replace(/\*/g, '')), out = []; let part = [];
    for (const l of s.split('\n')) { part.push(l); if (l && l[0] !== '#') { if (!t.test(part.join('\n')) || part.some((x) => x.startsWith('#EXTM3U'))) out.push(...part); part = []; } }
    return [...out, ...part].join('\n');
  };
  editFetch(url, edit); editXHR(url, edit);
}
//# xml-prune | mpegdash-prune
function s_xml_prune(what, needs = '', url = '') {
  const edit = (s) => {
    if (!/^\s*</.test(s)) return undefined;
    const d = new DOMParser().parseFromString(s, 'text/xml'); if (d.querySelector('parsererror')) return undefined;
    if (needs && !d.querySelector(needs)) return undefined;
    const x = /^xpath\(([\s\S]+)\)$/.exec(what), found = [];
    if (x) { const r = d.evaluate(x[1], d, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null); for (let i = 0; i < r.snapshotLength; i++) found.push(r.snapshotItem(i)); } else found.push(...d.querySelectorAll(what));
    if (!found.length) return undefined;
    for (const n of found) n.nodeType === 2 ? n.ownerElement.removeAttribute(n.name) : n.remove();
    return new XMLSerializer().serializeToString(d);
  };
  if (!url && !needs.includes(' ') && /\./.test(needs) && !/[[#>]/.test(needs)) { url = needs; needs = ''; }
  editFetch(url, edit); editXHR(url, edit);
}
//# set-cookie | set-cookie.js
function s_set_cookie(name, value, path, ...rest) { if (plainValue(value)) putCookie(name, value, cookieArgs(path, rest)); }
//# set-cookie-reload
function s_set_cookie_reload(name, value, path, ...rest) { if (!plainValue(value)) return; const had = document.cookie.includes(name + '='); putCookie(name, value, cookieArgs(path, rest)); reloadOnce(had, name); }
//# trusted-set-cookie
function s_trusted_set_cookie(name, value, seconds, path, ...rest) { putCookie(name, when(value), { ...cookieArgs(path, rest), seconds: later(seconds) }); }
//# trusted-set-cookie-reload
function s_trusted_set_cookie_reload(name, value, seconds, path, ...rest) { const had = document.cookie.includes(name + '='); putCookie(name, when(value), { ...cookieArgs(path, rest), seconds: later(seconds) }); reloadOnce(had, name); }
//# remove-cookie | cookie-remover
function s_remove_cookie(needle, ...rest) {
  const t = pattern(needle || '/^/');
  const go = () => {
    for (const c of document.cookie.split('; ')) {
      const name = c.split('=')[0]; if (!name || !(/^\/[\s\S]+\/[a-z]*$/.test(needle) ? t.test(name) : name.includes(needle ?? ''))) continue;
      const gone = `${name}=; expires=Thu, 01 Jan 1970 00:00:00 GMT`, labels = location.hostname.split('.');
      for (const p of ['', '; path=/', `; path=${location.pathname}`]) { document.cookie = gone + p; for (let i = 0; i < labels.length - 1; i++) { const d = labels.slice(i).join('.'); document.cookie = `${gone}${p}; domain=${d}`; document.cookie = `${gone}${p}; domain=.${d}`; } }
    }
  };
  go(); ready(go); for (const e of ['load', 'beforeunload']) addEventListener(e, go);
  const o = options(rest); if (o.when) { let last = 0; for (const e of o.when.split(' ')) document.addEventListener(e, () => { if (Date.now() - last > 200) { last = Date.now(); go(); } }, { passive: true }); }
}
//# set-local-storage-item
function s_set_local_storage_item(key, value) { const v = { emptyArr: '[]', emptyObj: '{}', emptyStr: '', undefined: 'undefined', null: 'null' }[value]; if (value === '$remove$' || v !== undefined || plainValue(value)) putItem('localStorage', key, v ?? value); }
//# set-session-storage-item
function s_set_session_storage_item(key, value) { const v = { emptyArr: '[]', emptyObj: '{}', emptyStr: '', undefined: 'undefined', null: 'null' }[value]; if (value === '$remove$' || v !== undefined || plainValue(value)) putItem('sessionStorage', key, v ?? value); }
//# trusted-set-local-storage-item
function s_trusted_set_local_storage_item(key, value) { putItem('localStorage', key, when(value)); }
//# trusted-set-session-storage-item
function s_trusted_set_session_storage_item(key, value) { putItem('sessionStorage', key, when(value)); }
//# stop-inline-scripts
// Ours, for site lists. The scripts written into the page itself, and its on… handlers, don't run; its script
// files do. For addresses whose path (with its query) fits, or all. A page can only make its policy
// stricter, so one that allows script files but not inline ones is added before the first script is read.
function s_stop_inline_scripts(path) {
  if (!test(path)(location.pathname + location.search)) return;
  const m = document.createElement('meta');
  m.httpEquiv = 'Content-Security-Policy'; m.content = "script-src * data: blob: 'unsafe-eval'";
  const put = () => { if (!document.head) return false; document.head.prepend(m); m.remove(); return true; };
  if (!put()) { const o = new MutationObserver(() => { if (put()) o.disconnect(); }); o.observe(document, { childList: true, subtree: true }); }
}
//# remove-attr | ra
function s_remove_attr(names, selector, how) { classesOrAttributes(names, selector, how, (e, n) => e.removeAttribute(n), (n) => `[${CSS.escape(n)}]`); }
//# remove-class | rc
function s_remove_class(names, selector, how) { classesOrAttributes(names, selector, how, (e, n) => e.classList.remove(n), (n) => '.' + CSS.escape(n)); }
//: s_put
function s_put(selector, name, value) {
  const copy = /^\[(.+)\]$/.exec(value);
  change(() => { for (const e of document.querySelectorAll(selector)) { const v = copy ? e.getAttribute(copy[1]) : value; if (v !== null && e.getAttribute(name) !== v) e.setAttribute(name, v); } });
}
//# set-attr
function s_set_attr(selector, name, value = '') { if (!/^on/i.test(name) && (value === '' || /^(true|false|\d{1,5}|\[.+\])$/.test(value))) s_put(selector, name, value); }
//# trusted-set-attr
function s_trusted_set_attr(selector, name, value = '') { s_put(selector, name, value); }
//# href-sanitizer
function s_href_sanitizer(selector, source = 'text', ...more) {
  const todo = more.join(' ').split(/ (?=[-?&/#]|removeParam:)/).filter(Boolean);
  const param = (u, k) => new URL(u, document.baseURI).searchParams.get(k);
  const step = (v, s) => {
    if (s[0] === '?' || s[0] === '&') return param(v, s.slice(1));
    if (/^-?(base64|safebase64|base64decode)$/.test(s)) return atob(v.replace(/-/g, '+').replace(/_/g, '/'));
    if (s === '-uricomponent') return decodeURIComponent(v);
    if (s.startsWith('removeParam')) { const u = new URL(v, document.baseURI), k = s.slice(12); if (k) k.split(',').forEach((x) => u.searchParams.delete(x)); else u.search = ''; return u.href; }
    if (s[0] === '/') { const m = pattern(s).exec(v); return m && (m[1] ?? m[0]); }
    return v;
  };
  const read = (a) => { let v = source === 'text' ? a.textContent.trim() : source[0] === '[' ? a.getAttribute(source.slice(1, -1)) : source[0] === '?' || source[0] === '&' ? param(a.href, source.slice(1).split(' ')[0]) : null; for (const s of [...(source.includes(' ') ? source.split(' ').slice(1) : []), ...todo]) if (v) v = step(v, s); return v; };
  change(() => { for (const a of document.querySelectorAll(selector)) { try { const v = read(a), u = v && new URL(v, document.baseURI); if (u && /^https?:$/.test(u.protocol) && /^(https?:|\/)/.test(v) && a.href !== u.href) a.setAttribute('href', u.href); } catch {} } });
}
//# remove-node-text | rmnt
function s_remove_node_text(kind, needle, ...rest) { const t = test(needle), o = options(rest), c = test(o.condition ?? o.includes); nodes(kind, (n) => { const s = n.textContent; if (s && t(s) && c(s)) put(n, ''); }, o.stay); }
//# trusted-rpnt | rpnt, replace-node-text, replace-node-text.js
function s_trusted_rpnt(kind, from, to = '', ...rest) {
  const o = options(rest), c = test(o.condition ?? o.includes), x = o.excludes ? test(o.excludes) : () => false, m = /^\/([\s\S]+)\/([a-z]*)$/.exec(from);
  const r = from === '' || from === '*' ? /^[\s\S]*$/ : m ? new RegExp(m[1], m[2]) : pattern(from); let left = +o.sedCount || Infinity;
  nodes(kind, (n) => { const s = n.textContent; if (left > 0 && s && c(s) && !x(s) && s.search(r) >= 0) { left--; put(n, m ? s.replace(r, to) : s.replace(r, () => to)); } }, o.stay);
}
//# trusted-replace-node-text
function s_trusted_replace_node_text(kind, needle, from, to = '', ...rest) { const t = test(needle); nodes(kind, (n) => { const s = n.textContent; if (s && t(s)) { const v = swap(s, from, to); if (v !== s) put(n, v); } }, true); }
//# trusted-replace-argument
function s_trusted_replace_argument(method, at, value, ...rest) {
  const uB = rest[0] === 'condition', o = uB ? options(rest) : { condition: rest[0], stack: rest[1] }, from = stackHas(o.stack);
  const r = /^repl(?:ace)?:\/((?:\\.|\[(?:\\.|[^\]])*\]|[^/])+)\/([\s\S]*)\/([a-z]*)$/.exec(value);
  const v = r ? null : value === "''" ? '' : constant(value, true), t = test(o.condition), re = r && new RegExp(r[1], r[3]);
  wrap(method, (f, self, a, made) => {
    try {
      const i = at === 'this' ? -1 : +at < 0 ? a.length + +at : +at, old = i < 0 ? self : a[i];
      if (t(uB ? text(old) : a.map(text).join(' ')) && from()) { const n = r ? String(old).replace(re, r[2].replace(/\\\//g, '/')) : v; if (i < 0) self = n; else { a = [...a]; a[i] = n; } }
    } catch {}
    return call(f, self, a, made);
  });
}
//# trusted-replace-outbound-text
function s_trusted_replace_outbound_text(method, from = '', to = '', ...rest) {
  const uB = rest[0] === 'condition', c = test(uB ? rest[1] : ''), b64 = !uB && rest[0] === 'base64', by = stackHas(uB ? '' : rest[1]);
  wrap(method, (t, self, a, made) => { const v = call(t, self, a, made); if (typeof v !== 'string' || !c(v) || !by()) return v; try { return b64 ? btoa(swap(atob(v), from, to)) : swap(v, from, to); } catch { return v; } });
}
//# trusted-suppress-native-method
function s_trusted_suppress_native_method(method, signature = '', how = 'abort', stack = '') {
  const want = signature.split(/\s*\|\s*(?=(?:[^/]*\/[^/]*\/)*[^/]*$)/).map((s) => { if (s === '') return () => true; if (/^".*"$|^'.*'$/.test(s)) { const q = s.slice(1, -1); return (v) => v === q; } if (/^\/[\s\S]+\/[a-z]*$/.test(s)) { const r = pattern(s); return (v) => r.test(text(v)); } if (/^(null|true|false|undefined|-?\d+)$/.test(s)) return (v) => String(v) === s; return (v) => (s === '{}' ? v && typeof v === 'object' : s === '[]' ? Array.isArray(v) : typeof v === 'string' ? v === s : text(v).includes(s)); });
  const from = stackHas(stack);
  wrap(method, (t, self, a, made) => { let hit = false; try { hit = want.every((w, i) => (i < a.length || signature === '' ? w(a[i]) : false)) && from(); } catch {} if (!hit) return call(t, self, a, made); if (how === 'abort') stop(); return how === 'debug' ? call(t, self, a, made) : undefined; });
}
//# trusted-prevent-dom-bypass
function s_trusted_prevent_dom_bypass(method, targets = '') {
  // A frame made only to borrow untouched functions gets this window's.
  wrap(method, (t, self, a) => {
    const v = Reflect.apply(t, self, a);
    try {
      const found = a.filter((n) => n instanceof Node).flatMap((n) => [...(n.nodeName === 'IFRAME' ? [n] : []), ...(n.querySelectorAll?.('iframe') ?? [])]);
      for (const f of found) { const w = f.contentWindow; if (!w) continue; void w.document; if (!targets) { Object.defineProperty(f, 'contentWindow', { value: window }); continue; } for (const p of targets.split(/\s+/)) { const names = p.split('.'), k = names.pop(), o = names.reduce((x, n) => x[n], w); o[k] = names.reduce((x, n) => x[n], window)[k]; } }
    } catch {}
    return v;
  });
}
//# trusted-override-element-method
function s_trusted_override_element_method(method, selector = '', how = '') { wrap(method, (t, self, a) => { let hit = false; try { hit = !selector || self.matches(selector); } catch {} if (!hit) return Reflect.apply(t, self, a); if (how === 'throw') stop(); return how && how !== 'debug' ? constant(how) : undefined; }); }
//# trusted-click-element
function s_trusted_click_element(selectors, extra = '', delay = '', ...rest) {
  // A number between two selectors is a wait (ms); so is `delay`, before the first.
  const parts = []; let cur = '', d = 0, q = '';
  for (const c of selectors) { if (q) { if (c === q) q = ''; } else if (c === '"' || c === "'") q = c; else if (c === '[' || c === '(') d++; else if (c === ']' || c === ')') d--; else if (c === ',' && !d) { parts.push(cur.trim()); cur = ''; continue; } cur += c; }
  parts.push(cur.trim());
  let words = '';
  for (const e of extra.split(/,\s*(?=!?(?:cookie|localStorage|containsText):)/).filter(Boolean)) {
    const m = /^(!?)(cookie|localStorage|containsText):([\s\S]*)$/.exec(e); if (!m) continue;
    if (m[2] === 'containsText') { words = m[3]; continue; }
    const t = pattern(m[3]), have = (m[2] === 'cookie' ? document.cookie.split('; ') : Object.keys(localStorage)).some((x) => t.test(x));
    if (have === !!m[1]) return;
  }
  const w = test(words), end = Date.now() + (+delay || 0) + 10000, wait = (ms) => new Promise((r) => setTimeout(r, ms));
  (async () => {
    if (+delay) await wait(+delay);
    for (const p of parts) {
      if (/^\d+$/.test(p)) { await wait(+p); continue; }
      let e; while (!(e = deep(p).find((x) => w(x.textContent)))) { if (Date.now() > end) return; await wait(100); }
      e.click();
    }
  })();
}
//# trusted-create-html
function s_trusted_create_html(parent, html, ms = '') {
  const go = () => { const p = document.querySelector(parent); if (!p) return false; const d = new DOMParser().parseFromString(html, 'text/html'), made = [...d.body.childNodes].map((n) => document.importNode(n, true)); p.append(...made); if (ms) setTimeout(() => made.forEach((n) => n.remove()), +ms); return true; };
  if (!go()) { const o = new MutationObserver(() => { if (go()) o.disconnect(); }); o.observe(document, { childList: true, subtree: true }); }
}
//# trusted-create-element
function s_trusted_create_element(parent, tag, attrs = '', words = '', ms = '') {
  const go = () => { const p = document.querySelector(parent); if (!p) return false; const e = document.createElement(tag); for (const m of attrs.matchAll(/([\w:-]+)(?:="([^"]*)"|='([^']*)')?/g)) e.setAttribute(m[1], m[2] ?? m[3] ?? ''); if (words) put(e, words); p.append(e); if (+ms) setTimeout(() => e.remove(), +ms); return true; };
  if (!go()) { const o = new MutationObserver(() => { if (go()) o.disconnect(); }); o.observe(document, { childList: true, subtree: true }); }
}
//# trusted-dispatch-event
function s_trusted_dispatch_event(event, target) { ready(() => (target === 'window' ? window : target ? document.querySelector(target) : document)?.dispatchEvent(new Event(event))); }
//# spoof-css
function s_spoof_css(selector, ...pairs) {
  const want = {}; const flat = pairs.length === 1 && pairs[0].includes(':') ? pairs[0].split(';').flatMap((p) => p.split(/:(.*)/s).slice(0, 2)) : pairs;
  for (let i = 0; i + 1 < flat.length; i += 2) want[flat[i].trim()] = flat[i + 1].trim();
  const camel = (k) => k.replace(/-(.)/g, (_, c) => c.toUpperCase()), byName = Object.fromEntries(Object.entries(want).flatMap(([k, v]) => [[k, v], [camel(k), v]]));
  wrap('getComputedStyle', (t, self, a) => { const s = Reflect.apply(t, self, a); try { if (!a[0].matches(selector)) return s; } catch { return s; } return new Proxy(s, { get: (o, k) => (k === 'getPropertyValue' ? (n) => byName[n] ?? o.getPropertyValue(n) : typeof k === 'string' && k in byName ? byName[k] : typeof o[k] === 'function' ? o[k].bind(o) : o[k]) }); });
  wrap('Element.prototype.getBoundingClientRect', (t, self, a) => { const r = Reflect.apply(t, self, a); if (!self.matches(selector) || !(want.width || want.height)) return r; return new DOMRect(r.x, r.y, parseFloat(want.width ?? r.width), parseFloat(want.height ?? r.height)); });
}
//# hide-in-shadow-dom
function s_hide_in_shadow_dom(selector, base) { shadows((r, h) => { if (!base || h.matches(base)) for (const e of r.querySelectorAll(selector)) e.style.setProperty('display', 'none', 'important'); }); }
//# remove-in-shadow-dom
function s_remove_in_shadow_dom(selector, base) { shadows((r, h) => { if (!base || h.matches(base)) for (const e of r.querySelectorAll(selector)) e.remove(); }); }
//# inject-css-in-shadow-dom
function s_inject_css_in_shadow_dom(css, host = '') { if (/url\(|image-set\(/i.test(css)) return; const done = new WeakSet(); shadows((r, h) => { if (done.has(r) || (host && !h.matches(host))) return; done.add(r); const s = new CSSStyleSheet(); s.replaceSync(css); r.adoptedStyleSheets = [...r.adoptedStyleSheets, s]; }); }
//# prevent-innerHTML
function s_prevent_innerHTML(selector, needle) {
  const t = test(needle), d = Object.getOwnPropertyDescriptor(Element.prototype, 'innerHTML');
  Object.defineProperty(Element.prototype, 'innerHTML', { ...d, set(v) { try { if ((!selector || this.matches(selector)) && t(String(v))) return; } catch {} d.set.call(this, v); } });
}
//# prevent-canvas
function s_prevent_canvas(type) { const t = test(type); wrap('HTMLCanvasElement.prototype.getContext', (f, self, a) => (t(String(a[0])) ? null : Reflect.apply(f, self, a))); }
//# prevent-constructor
function s_prevent_constructor(name, needle) { const t = test(needle); wrap(name, (f, self, a, made) => (t(text(a[0])) && made ? Reflect.construct(f, [() => {}, ...a.slice(1)], self) : call(f, self, a, made))); }
//# prevent-refresh | refresh-defuser
function s_prevent_refresh(seconds) { ready(() => { const m = document.querySelector('meta[http-equiv="refresh" i][content]'); if (m) { const n = +seconds || parseFloat(m.content) || 0; m.remove(); setTimeout(() => stopLoading(), n * 1000); } }); const stopLoading = () => window.stop(); }
//# prevent-navigation
function s_prevent_navigation(needle) { const t = test(needle); window.navigation?.addEventListener('navigate', (e) => { if (t(e.destination.url) && e.cancelable) e.preventDefault(); }); }
//# prevent-clipboard-write
function s_prevent_clipboard_write(needle) { const t = test(needle); wrap('Clipboard.prototype.writeText', (f, self, a) => (t(String(a[0])) ? Promise.resolve() : Reflect.apply(f, self, a))); wrap('Document.prototype.execCommand', (f, self, a) => (String(a[0]).toLowerCase() === 'copy' && t(document.activeElement?.value ?? String(getSelection())) ? false : Reflect.apply(f, self, a))); }
//# nowebrtc
function s_nowebrtc() { if (window.RTCPeerConnection) window.RTCPeerConnection = window.webkitRTCPeerConnection = function () { return dummy(); }; }
//# disable-newtab-links
function s_disable_newtab_links() { document.addEventListener('click', (e) => { for (let n = e.target; n; n = n.parentElement) if (n.localName === 'a' && n.target) { e.stopPropagation(); e.preventDefault(); return; } }, { capture: true }); }
//# close-window | window-close-if
function s_close_window(needle = '') { const t = test(needle); if (t(needle[0] === '/' && !/^\/.+\/[a-z]*$/.test(needle) ? location.pathname + location.search : location.href)) window.close(); }
//# remove-request-query-parameter
function s_remove_request_query_parameter(name, want = '') { const t = test(want), cut = (u) => { try { const x = new URL(u, document.baseURI); if (t(x.href) && x.searchParams.has(name)) { x.searchParams.delete(name); return x.href; } } catch {} return u; }; wrap('fetch', (f, self, a) => Reflect.apply(f, self, typeof a[0] === 'string' || a[0] instanceof URL ? [cut(a[0]), ...a.slice(1)] : a)); wrap('XMLHttpRequest.prototype.open', (f, self, a) => Reflect.apply(f, self, [a[0], cut(a[1]), ...a.slice(2)])); }
//# alert-buster
function s_alert_buster() { window.alert = new Proxy(window.alert, { apply() {} }); }
//# prevent-fab-3.2.0 | nofab, fuckadblock.js-3.2.0
function s_prevent_fab_3_2_0() {
  const F = function () {}; const P = F.prototype; for (const k of ['setOption', 'check', 'emitEvent', 'clearEvent', 'on', 'onDetected']) P[k] = function () { return this; };
  P.onNotDetected = function (f) { try { f?.(); } catch {} return this; }; P.on = function (d, f) { return d ? this : this.onNotDetected(f); };
  const it = new F(); for (const k of ['FuckAdBlock', 'BlockAdBlock', 'SniffAdBlock']) try { Object.defineProperty(window, k, { get: () => F, set() {} }); } catch {}
  for (const k of ['fuckAdBlock', 'blockAdBlock', 'sniffAdBlock']) try { Object.defineProperty(window, k, { get: () => it, set() {} }); } catch {}
}
//# prevent-bab | nobab, bab-defuser, prevent-bab2, nobab2
function s_prevent_bab() {
  wrap('setTimeout', (t, self, a) => Reflect.apply(t, self, typeof a[0] === 'string' && /\.bab_elementid.$/.test(a[0]) ? [() => {}] : a));
  const marks = ['blockadblock', 'babasbm', /getItem\('babn'\)/, /getElementById[\s\S]*style\.display[\s\S]*adblock/i, /\.outerHTML[\s\S]*bab_/];
  wrap('eval', (t, self, a) => { const s = String(a[0]); if (marks.filter((m) => (typeof m === 'string' ? s.includes(m) : m.test(s))).length >= 2) { const b = document.body; if (b) b.style.removeProperty('visibility'); document.getElementById('babasbmsgx')?.remove(); return undefined; } return Reflect.apply(t, self, a); });
}
//# prevent-popads-net | popads-dummy, popads, popads.net, popads.net.js
function s_prevent_popads_net() { for (const k of ['PopAds', 'popns']) { try { delete window[k]; Object.defineProperty(window, k, { get: () => ({}), set: stop }); } catch {} } }
//# google-ima3 | google-ima
function s_google_ima3() {
  // The ad player's own library, which says at once that there is no ad, so the video starts.
  const T = Object.fromEntries('AD_CAN_PLAY AD_IMPRESSION CLICK VIDEO_CLICKED VIDEO_ICON_CLICKED AD_PROGRESS AD_BUFFERING IMPRESSION DURATION_CHANGE USER_CLOSE LINEAR_CHANGED SKIPPABLE_STATE_CHANGED AD_METADATA INTERACTION COMPLETE FIRST_QUARTILE LOADED MIDPOINT PAUSED RESUMED STARTED THIRD_QUARTILE SKIPPED VOLUME_CHANGED VOLUME_MUTED LOG ALL_ADS_COMPLETED CONTENT_PAUSE_REQUESTED CONTENT_RESUME_REQUESTED AD_BREAK_READY'.split(' ').map((k) => [k, k.toLowerCase().replace(/_(.)/g, (_, c) => c.toUpperCase())]));
  const handler = () => { const on = new Map(); return { addEventListener(t, f, _o, c) { for (const k of [].concat(t)) on.set(k, [...(on.get(k) ?? []), c ? f.bind(c) : f]); }, removeEventListener(t) { on.delete(t); }, dispatchEvent(e) { for (const f of on.get(e.type) ?? []) { try { f(e); } catch {} } } }; };
  const manager = () => Object.assign(handler(), { volume: 1, init() {}, start() { for (const type of [T.LOADED, T.STARTED, T.CONTENT_RESUME_REQUESTED, T.AD_BUFFERING, T.FIRST_QUARTILE, T.MIDPOINT, T.THIRD_QUARTILE, T.COMPLETE, T.ALL_ADS_COMPLETED]) this.dispatchEvent({ type, getAd: () => dummy({ isLinear: () => false, getAdPodInfo: () => dummy() }), getAdData: () => ({}) }); }, stop() {}, destroy() {}, pause() {}, resume() {}, resize() {}, skip() {}, collapse() {}, expand() {}, discardAdBreak() {}, updateAdsRenderingSettings() {}, getCuePoints: () => [], getRemainingTime: () => 0, getVolume() { return this.volume; }, setVolume(v) { this.volume = v; }, getAdSkippableState: () => false, isCustomPlaybackUsed: () => false, isCustomClickTrackingUsed: () => false, configureAdsManager() {} });
  const LOADED = 'adsManagerLoaded', ERROR = 'adError';
  const C = (o = {}) => function () { return dummy({ ...o }); };
  const ima = {
    AdDisplayContainer: C({ initialize() {}, destroy() {} }), ImaSdkSettings: C(), AdsRenderingSettings: C(), AdsRequest: C({ setAdWillAutoPlay() {}, setAdWillPlayMuted() {} }),
    AdsLoader: function () { const h = handler(); return Object.assign(h, { contentComplete() {}, destroy() {}, getSettings: () => ima.settings, getVersion: () => ima.VERSION, requestAds(r, c) { setTimeout(() => h.dispatchEvent({ type: LOADED, getAdsManager: manager, getUserRequestContext: () => c ?? {} }), 1); } }); },
    AdEvent: Object.assign(function () {}, { Type: T }), AdErrorEvent: Object.assign(function () {}, { Type: { AD_ERROR: ERROR } }), AdsManagerLoadedEvent: Object.assign(function () {}, { Type: { ADS_MANAGER_LOADED: LOADED } }),
    AdError: Object.assign(function () {}, { ErrorCode: {}, Type: { AD_LOAD: 'adLoadError', AD_PLAY: 'adPlayError' } }), ViewMode: { FULLSCREEN: 'fullscreen', NORMAL: 'normal' }, UiElements: { AD_ATTRIBUTION: 'adAttribution', COUNTDOWN: 'countdown' },
    ImaSdkSettingsVpaidMode: { DISABLED: 0, ENABLED: 1, INSECURE: 2 }, OmidAccessMode: {}, OmidVerificationVendor: {}, CompanionAdSelectionSettings: C(), settings: dummy(), VERSION: '3.700.0',
  };
  ima.ImaSdkSettings.VpaidMode = ima.ImaSdkSettingsVpaidMode; ima.CompanionAdSelectionSettings.SizeCriteria = ima.CompanionAdSelectionSettings.ResourceType = {};
  (window.google ??= {}).ima = ima;
}
//# google-ima3-dai
function s_google_ima3_dai() { const g = (window.google ??= {}); (g.ima ??= {}).dai ??= dummy(); }
//# googletagservices-gpt | googletagservices_gpt
function s_googletagservices_gpt() { const cmd = { push(f) { try { f(); } catch {} return 1; } }, had = window.googletag?.cmd ?? []; window.googletag = dummy({ apiReady: true, pubadsReady: true, cmd, getVersion: () => '' }); for (const f of [].concat(had)) cmd.push(f); }
//# googlesyndication-adsbygoogle | googlesyndication_adsbygoogle
function s_googlesyndication_adsbygoogle() { window.adsbygoogle = { loaded: true, length: 0, push() { this.length++; } }; }
//# google-analytics | google-analytics_analytics
function s_google_analytics() { const ga = function (...a) { for (const x of a) { const f = typeof x === 'function' ? x : x?.hitCallback; if (typeof f === 'function') setTimeout(f, 1); } }; ga.create = () => dummy(); ga.getByName = () => null; ga.getAll = () => []; ga.remove = () => {}; ga.loaded = true; window[window.GoogleAnalyticsObject || 'ga'] = ga; }
//# amazon-apstag | amazon_apstag
function s_amazon_apstag() { window.apstag = { init() {}, setDisplayBids() {}, targetingKeys: () => [], fetchBids(_c, f) { if (typeof f === 'function') setTimeout(() => f([]), 1); } }; }
//# fingerprint2 | fingerprintjs2
function s_fingerprint2() { const id = 'x'.repeat(32), F = function () {}; F.get = (o, f) => setTimeout(() => (f || o)([]), 1); F.getPromise = () => Promise.resolve([]); F.prototype.get = (f) => setTimeout(() => f(id, []), 1); F.x64hash128 = () => id; window.Fingerprint2 = F; }
//# fingerprintjs3
function s_fingerprintjs3() { const get = () => Promise.resolve({ visitorId: '', components: {} }); window.FingerprintJS = { load: () => Promise.resolve({ get }), hashComponents: () => '' }; }
//# gemius
function s_gemius() { for (const k of ['gemius_pending', 'gemius_hit', 'gemius_event', 'gemius_init', 'pp_gemius_hit', 'pp_gemius_event', 'pp_gemius_init']) window[k] = () => {}; }
//# no-topics
function s_no_topics() { delete Document.prototype.browsingTopics; }
//# no-protected-audience
function s_no_protected_audience() { for (const k of ['joinAdInterestGroup', 'runAdAuction', 'leaveAdInterestGroup']) delete Navigator.prototype[k]; }
