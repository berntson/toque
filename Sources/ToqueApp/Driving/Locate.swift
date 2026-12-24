import Foundation

// Locators, as Playwright has them: where `toque` wants an element it takes a snapshot number or
// a locator. The library below is defined in Claude's isolated script world of whichever frame it
// runs in (`window.__toque`), on first use, so pages never see it.
//
//   12                         element 12 of the last `snapshot` (in that frame)
//   css=nav a.active           a CSS selector (also a bare selector: `nav a.active`)
//   xpath=//button             XPath (also a bare `//button`)
//   text=Sign in               visible text, case-insensitive, smallest element holding it;
//   text="Sign in"             in quotes: the whole text, exactly; text=/sign ?in/i a pattern
//   role=button[name=Send]     ARIA role (explicit or implied) and accessible name; [level=2], [checked]
//   label=Email  placeholder=Search  alt=Logo  title=Close  testid=submit
//   css=form >> text=Send      each step looks inside the matches of the one before
//
// More than one match is an error listing them, unless exactly one is visible or `--nth N`
// (1 is the first, `last` the last) picks one.

enum Locate {
    static let library = #"""
    if (!window.__toque) {
      const norm = (s) => (s || '').replace(/\s+/g, ' ').trim();
      const visible = (e) => {
        if (!e || !e.isConnected) return false;
        if (e.nodeType !== 1) return false;
        const r = e.getBoundingClientRect();
        if (r.width < 1 && r.height < 1) return false;
        const st = getComputedStyle(e);
        return st.visibility !== 'hidden' && st.display !== 'none' && st.opacity !== '0';
      };
      const ROLES = { a: (e) => e.hasAttribute('href') ? 'link' : null, area: (e) => e.hasAttribute('href') ? 'link' : null,
        button: () => 'button', textarea: () => 'textbox', option: () => 'option', summary: () => 'button',
        h1: () => 'heading', h2: () => 'heading', h3: () => 'heading', h4: () => 'heading', h5: () => 'heading', h6: () => 'heading',
        ul: () => 'list', ol: () => 'list', li: () => 'listitem', nav: () => 'navigation', main: () => 'main',
        header: () => 'banner', footer: () => 'contentinfo', aside: () => 'complementary', form: () => 'form',
        table: () => 'table', tr: () => 'row', td: () => 'cell', th: () => 'columnheader', dialog: () => 'dialog',
        article: () => 'article', section: (e) => (e.hasAttribute('aria-label') || e.hasAttribute('aria-labelledby')) ? 'region' : null,
        progress: () => 'progressbar', hr: () => 'separator', fieldset: () => 'group', details: () => 'group',
        p: () => 'paragraph', img: (e) => e.getAttribute('alt') === '' ? 'presentation' : 'img', iframe: () => 'iframe',
        select: (e) => (e.multiple || e.size > 1) ? 'listbox' : 'combobox',
        input: (e) => {
          const t = (e.getAttribute('type') || 'text').toLowerCase();
          if (['button', 'submit', 'reset', 'image'].includes(t)) return 'button';
          if (t === 'checkbox' || t === 'radio') return t;
          if (t === 'range') return 'slider';
          if (t === 'number') return 'spinbutton';
          if (t === 'search') return e.list ? 'combobox' : 'searchbox';
          if (['text', 'email', 'tel', 'url'].includes(t)) return e.list ? 'combobox' : 'textbox';
          return null;
        } };
      const role = (e) => {
        const r = e.getAttribute('role');
        if (r) return r.trim().split(/\s+/)[0].toLowerCase();
        const f = ROLES[e.tagName.toLowerCase()];
        return f ? f(e) : null;
      };
      const name = (e) => {
        const by = e.getAttribute('aria-labelledby');
        if (by) { const t = by.split(/\s+/).map((id) => document.getElementById(id)).filter(Boolean).map((x) => norm(x.innerText || x.textContent)).join(' '); if (t) return t; }
        const al = e.getAttribute('aria-label');
        if (al && al.trim()) return norm(al);
        const tag = e.tagName.toLowerCase();
        if (['input', 'textarea', 'select'].includes(tag)) {
          if (e.labels && e.labels.length) return norm([...e.labels].map((l) => l.innerText).join(' '));
          if (['button', 'submit', 'reset'].includes(e.type)) return norm(e.value || (e.type === 'submit' ? 'Submit' : ''));
          if (e.type === 'image') return norm(e.alt);
          return norm(e.title || e.placeholder || '');
        }
        if (tag === 'img' || tag === 'area') return norm(e.alt || e.title);
        if (tag === 'iframe') return norm(e.title);
        const t = norm(e.innerText || e.textContent);
        return t || norm(e.title);
      };
      const matcher = (raw) => {
        let s = raw.trim();
        const re = s.match(/^\/(.*)\/([a-z]*)$/);
        if (re) { const r = new RegExp(re[1], re[2]); return (v) => r.test(v || ''); }
        if (s.length >= 2 && (s[0] === '"' || s[0] === "'") && s[s.length - 1] === s[0]) { const x = norm(s.slice(1, -1)); return (v) => norm(v) === x; }
        const x = norm(s).toLowerCase();
        return (v) => norm(v).toLowerCase().includes(x);
      };
      // Every element under root, inside open shadow roots too (web components), as snapshot sees them.
      const walk = (root, acc) => {
        for (const e of (root.querySelectorAll ? root.querySelectorAll('*') : [])) { acc.push(e); if (e.shadowRoot) walk(e.shadowRoot, acc); }
        return acc;
      };
      const all = (root) => walk(root, []);   // one argument: it is passed to flatMap
      const CONTROLS = 'a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=option], [role=switch], [role=combobox], [role=textbox]';
      const byText = (roots, raw) => {
        const m = matcher(raw);
        const out = [];
        for (const root of roots) {
          for (const e of all(root)) {
            if (['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD'].includes(e.tagName)) continue;
            if (!m(e.innerText)) continue;
            // the smallest element holding it: skip if a child element holds it too
            if ([...e.children].some((c) => m(c.innerText))) continue;
            // a label's text points at its control
            out.push(e);
          }
        }
        // Nothing by its words: a control whose name says it (aria-label, alt, title), which is
        // what snapshot lists, so text= finds what snapshot shows (hopper#18).
        if (!out.length) for (const root of roots) for (const e of all(root)) if (e.matches(CONTROLS) && m(name(e))) out.push(e);
        return out;
      };
      const step = (roots, part) => {
        part = part.trim();
        const eq = part.match(/^([a-z-]+)=([\s\S]*)$/);
        const kind = eq ? eq[1] : (part.startsWith('//') || part.startsWith('(') ? 'xpath' : 'css');
        const arg = eq ? eq[2] : part;
        const uniq = (xs) => [...new Set(xs)];
        switch (kind) {
          case 'css': return uniq(roots.flatMap((r) => [...r.querySelectorAll(arg)]));
          case 'xpath': return uniq(roots.flatMap((r) => {
            const res = document.evaluate(arg, r, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
            const xs = []; for (let i = 0; i < res.snapshotLength; i++) if (res.snapshotItem(i).nodeType === 1) xs.push(res.snapshotItem(i));
            return xs;
          }));
          case 'text': return uniq(byText(roots, arg)).filter(visible);
          case 'role': {
            const m = arg.match(/^([a-z]+)\s*((?:\[[^\]]*\])*)$/i);
            if (!m) throw new Error('role=ROLE[name=…]: ' + arg);
            const want = m[1].toLowerCase();
            const opts = {};
            for (const o of m[2].matchAll(/\[\s*([a-z-]+)\s*(?:=\s*([\s\S]*?))?\s*\]/gi)) opts[o[1].toLowerCase()] = o[2] === undefined ? 'true' : o[2];
            const nm = opts.name !== undefined ? matcher(opts.name) : null;
            return uniq(roots.flatMap(all)).filter((e) => role(e) === want && visible(e)
              && (!nm || nm(name(e)))
              && (opts.level === undefined || e.tagName === 'H' + opts.level || e.getAttribute('aria-level') === opts.level)
              && (opts.checked === undefined || String(!!(e.checked || e.getAttribute('aria-checked') === 'true')) === opts.checked)
              && (opts.disabled === undefined || String(!!(e.disabled || e.getAttribute('aria-disabled') === 'true')) === opts.disabled));
          }
          case 'label': {
            const m = matcher(arg);
            const out = [];
            for (const r of roots) for (const e of all(r)) {
              if (!['INPUT', 'TEXTAREA', 'SELECT'].includes(e.tagName) && !e.isContentEditable) continue;
              const labels = e.labels ? [...e.labels].map((l) => l.innerText) : [];
              if (labels.some(m) || m(e.getAttribute('aria-label')) || (e.getAttribute('aria-labelledby') && m(name(e)))) out.push(e);
            }
            return uniq(out).filter(visible);
          }
          case 'placeholder': { const m = matcher(arg); return uniq(roots.flatMap(all)).filter((e) => m(e.getAttribute('placeholder'))).filter(visible); }
          case 'alt': { const m = matcher(arg); return uniq(roots.flatMap(all)).filter((e) => m(e.getAttribute('alt'))).filter(visible); }
          case 'title': { const m = matcher(arg); return uniq(roots.flatMap(all)).filter((e) => m(e.getAttribute('title'))).filter(visible); }
          case 'testid': return uniq(roots.flatMap((r) => [...r.querySelectorAll('[data-testid="' + CSS.escape(arg) + '"], [data-test-id="' + CSS.escape(arg) + '"], [data-test="' + CSS.escape(arg) + '"]')]));
          default: throw new Error('unknown locator ' + kind + '= (css, xpath, text, role, label, placeholder, alt, title, testid)');
        }
      };
      const describe = (e) => {
        const r = e.getBoundingClientRect();
        const tag = e.tagName.toLowerCase();
        return { role: role(e) || tag, name: (e.type === 'password' ? '' : name(e)).slice(0, 80), tag,
                 id: e.id || undefined, visible: visible(e),
                 box: { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) } };
      };
      const line = (d, i) => (i + 1) + '. ' + d.role + ' "' + d.name + '"' + (d.id ? ' #' + d.id : '') + (d.visible ? '' : ' (hidden)')
        + ' at ' + d.box.x + ',' + d.box.y + ' ' + d.box.width + '×' + d.box.height;
      const find = (loc) => {
        loc = String(loc).trim();
        if (/^\d+$/.test(loc)) {
          const e = (window.__abrEls || [])[+loc - 1];
          if (!e || !e.isConnected) throw new Error('no element ' + loc + ': run snapshot again (in this frame)');
          return [e];
        }
        let roots = [document];
        for (const part of loc.split(/\s+>>\s+/)) roots = step(roots, part);
        return roots;
      };
      const one = (loc, nth) => {
        const xs = find(loc);
        if (!xs.length) throw new Error('nothing matches ' + loc);
        if (nth) {
          const i = nth === 'last' ? xs.length - 1 : (+nth) - 1;
          if (!(i >= 0 && i < xs.length)) throw new Error(loc + ' has ' + xs.length + ' matches; --nth ' + nth + ' is out of range');
          return xs[i];
        }
        if (xs.length === 1) return xs[0];
        const vis = xs.filter(visible);
        if (vis.length === 1) return vis[0];
        throw new Error(xs.length + ' elements match ' + loc + '; pick one with --nth N:\n' + xs.slice(0, 8).map(describe).map(line).join('\n') + (xs.length > 8 ? '\n…' : ''));
      };
      // The element's centre in this frame's viewport, after scrolling it into view.
      const centre = (e) => {
        e.scrollIntoView({ block: 'center', inline: 'center' });
        const b = e.getBoundingClientRect();
        if (b.width < 1 && b.height < 1) throw new Error('the element has no size (hidden?)');
        return [b.left + b.width / 2, b.top + b.height / 2];
      };
      window.__toque = { find, one, visible, role, name, describe, line, centre, norm };
    }
    """#

    /// A function body run with `loc` and `nth` arguments, returning [x, y] in the frame's viewport.
    static let pointJS = library + "\nreturn __toque.centre(__toque.one(loc, nth));"
}
