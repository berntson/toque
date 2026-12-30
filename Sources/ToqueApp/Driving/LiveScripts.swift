// The scripts Live.swift runs in pages, in Claude's own script world.

extension Live {
    /// `isSecretField(e)`: whether a text field holds a key or secret that is not a password (hopper#2222):
    /// its label, name or id says API key, token, secret, recovery or backup code, private or access
    /// key; or it is a read-only field in a dialog holding one long run of letters and digits, as
    /// a site shows a new key once (a personal API key). `snapshot` masks its value and `eval`
    /// refuses while one holds a value, as for a filled password. One-time codes are not secrets here.
    static let secretFieldJS = #"""
    function isSecretField(e) {
      if (!e || !/^(INPUT|TEXTAREA)$/.test(e.tagName)) return false;
      const kind = e.tagName === 'TEXTAREA' ? 'textarea' : (e.type || 'text');
      if (!['text', 'textarea', 'search', 'url'].includes(kind)) return false;
      if ((e.getAttribute('autocomplete') || '').includes('one-time-code')) return false;
      // A password the page shows as text.
      if (/current-password/.test(e.getAttribute('autocomplete') || '')) return true;
      if ([e.name, e.id, e.getAttribute('aria-label'), e.placeholder, ...(e.labels ? [...e.labels].map((l) => l.textContent) : [])].some((x) => /^\s*(current\s*|new\s*)?(password|passphrase)\s*[:*]?\s*$/i.test(x || ''))) return true;
      const ids = (e.getAttribute('aria-labelledby') || '').split(/\s+/).filter(Boolean).map((id) => (document.getElementById(id) || {}).textContent || '');
      const words = [e.getAttribute('aria-label'), ...ids, ...(e.labels ? [...e.labels].map((l) => l.textContent) : []),
                     e.name, e.id, e.placeholder, e.title].filter(Boolean).join(' ').replace(/([a-z])([A-Z])/g, '$1 $2');
      if (/(^|[^a-z])(api[\s_-]*keys?|secrets?|tokens?|recovery[\s_-]*(codes?|keys?|phrase)|backup[\s_-]*codes?|private[\s_-]*keys?|access[\s_-]*keys?|app[\s_-]*passwords?|seed[\s_-]*phrase|mnemonic)([^a-z]|$)/i.test(words)) return true;
      const v = e.value || '';
      return e.readOnly && !!e.closest('dialog, [role=dialog], [role=alertdialog], [aria-modal=true]') &&
        v.length >= 20 && !/\s/.test(v) && /[0-9]/.test(v) && /[A-Za-z]/.test(v) && !/^[a-z]+:/i.test(v) && !v.includes('@');
    }
    """#

    /// The page as an outline in reading order: headings, form sections and questions, alerts, and
    /// every control numbered (kept in this world for click, type and fill) with its name, value,
    /// options, state, help and error text. Looks inside open shadow roots (web components).
    /// Password values are never returned, nor a key or secret shown in an ordinary field
    /// (`secretFieldJS`, hopper#2222).
    static let snapshotJS = secretFieldJS + #"""
    const clip = (s, n = 80) => { s = (s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
    const textOf = (el) => { if (!el) return ''; const c = el.cloneNode(true); c.querySelectorAll('input, select, textarea, option, script, style').forEach((x) => x.remove()); return c.textContent; };
    const byIds = (root, ids) => (ids || '').split(/\s+/).filter(Boolean).map((id) => textOf((root.getElementById ? root : document).getElementById(id) || document.getElementById(id))).join(' ');
    const seen = (e) => {
      if (e.checkVisibility) { if (!e.checkVisibility({ visibilityProperty: true })) return false; }
      else { const st = getComputedStyle(e); if (st.display === 'none' || st.visibility === 'hidden') return false; }
      const r = e.getBoundingClientRect();
      return r.width >= 1 && r.height >= 1;
    };
    const control = 'a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=option], [role=switch], [role=combobox], [role=textbox], [role=slider], [contenteditable=""], [contenteditable=true], [onclick], [tabindex]:not([tabindex="-1"])';
    const out = [];
    // A number stays with its element for as long as the page lasts, so one read earlier still
    // means the same control after a later snapshot; new elements take the next numbers.
    const nums = window.__abrNums ||= new WeakMap(), els = window.__abrEls ||= [];
    els.forEach((e, i) => { if (!e.isConnected) delete els[i]; });
    let count = 0;
    const said = new Set();   // radio groups and legends already printed
    let more = 0;
    function nameOf(e, root) {
      const tag = e.tagName.toLowerCase();
      const field = tag === 'input' || tag === 'select' || tag === 'textarea';
      let n = byIds(root, e.getAttribute('aria-labelledby')) || e.getAttribute('aria-label') || '';
      if (!n && field && e.labels && e.labels.length) n = [...e.labels].map(textOf).join(' ');
      if (!n && !field) n = e.innerText || '';
      if (!n) n = e.title || e.placeholder || e.getAttribute('alt') || (e.querySelector && e.querySelector('img[alt]')?.alt) || '';
      if (!n && field) {
        const cell = e.closest('td, th'); if (cell && cell.previousElementSibling) n = textOf(cell.previousElementSibling);
        if (!n) { const p = e.previousElementSibling; if (p && !/^(INPUT|SELECT|TEXTAREA|BUTTON)$/.test(p.tagName)) n = textOf(p); }
        if (!n) n = e.name || e.id || '';
      }
      if (!n && tag === 'a') n = e.getAttribute('href');
      return clip(n);
    }
    function kindOf(e) {
      const tag = e.tagName.toLowerCase(), role = e.getAttribute('role');
      if (role) return role;
      if (tag === 'a') return 'link';
      if (tag === 'select') return 'menu';
      if (tag === 'textarea') return 'text box';
      if (tag === 'input') return { checkbox: 'checkbox', radio: 'radio', search: 'search', email: 'email', tel: 'phone', url: 'url', number: 'number', password: 'password', date: 'date', 'datetime-local': 'date-time', time: 'time', month: 'month', range: 'slider', color: 'colour', file: 'file', submit: 'button', button: 'button', reset: 'button', image: 'button' }[e.type] || 'text';
      if (e.isContentEditable) return 'text box';
      return tag;
    }
    function stateOf(e, root) {
      const tag = e.tagName.toLowerCase(), bits = [];
      if (e.type === 'password' || (globalThis.__toquePins || []).includes(e)) bits.push(e.value ? 'value=•••' : '(empty)');
      else if (isSecretField(e)) bits.push(e.value ? 'value=••• (masked: a key or secret)' : '(empty)');
      else if (e.type === 'checkbox' || e.type === 'radio') bits.push(e.checked ? '[x]' : '[ ]');
      else if (e.getAttribute('role') === 'checkbox' || e.getAttribute('role') === 'radio' || e.getAttribute('role') === 'switch') bits.push(e.getAttribute('aria-checked') === 'true' ? '[x]' : '[ ]');
      else if (tag === 'select') {
        bits.push('= "' + clip(e.options[e.selectedIndex]?.text, 60) + '"');
        const opts = [...e.options].map((o) => clip(o.text, 40)).filter(Boolean);
        bits.push('options: ' + opts.slice(0, 25).join(' | ') + (opts.length > 25 ? ' | … ' + (opts.length - 25) + ' more' : ''));
      } else if (tag === 'input' && e.type === 'file') bits.push(e.files && e.files.length ? '= ' + [...e.files].map((f) => f.name).join(', ') : '(no file)');
      else if ((tag === 'input' || tag === 'textarea') && e.value) bits.push('value="' + clip(e.value, 60) + '"');
      else if (e.isContentEditable && e.innerText.trim()) bits.push('value="' + clip(e.innerText, 60) + '"');
      else if (e.getAttribute('role') === 'combobox') bits.push('= "' + clip(e.value || e.innerText || e.getAttribute('aria-valuetext') || '', 60) + '"' + (e.getAttribute('aria-expanded') === 'true' ? ' (open)' : ''));
      if (e.required || e.getAttribute('aria-required') === 'true') bits.push('required');
      if (e.disabled || e.getAttribute('aria-disabled') === 'true') bits.push('disabled');
      if (e.readOnly) bits.push('read-only');
      let bad = e.getAttribute('aria-invalid') === 'true';
      try { bad = bad || e.matches(':user-invalid'); } catch (x) {}
      if (bad) bits.push('INVALID' + (e.validationMessage ? ': ' + clip(e.validationMessage, 80) : ''));
      const help = byIds(root, e.getAttribute('aria-describedby'));
      if (help.trim()) bits.push('— ' + clip(help, 100));
      if (e.getAttribute('aria-expanded') === 'true' && e.getAttribute('role') !== 'combobox') bits.push('(expanded)');
      return bits.join(' ');
    }
    function question(e, root) {
      const g = e.closest('[role=radiogroup], [role=group]');
      if (g) return clip(g.getAttribute('aria-label') || byIds(root, g.getAttribute('aria-labelledby')));
      return '';
    }
    const scope = within ? window.__toque.one(within, '') : null;
    const groups = only ? only.split(',') : null;
    const FIELDS = new Set(['text', 'text box', 'textbox', 'menu', 'checkbox', 'radio', 'search', 'searchbox', 'email', 'phone', 'url', 'number', 'password', 'date', 'date-time', 'time', 'month', 'slider', 'colour', 'file', 'combobox', 'switch', 'spinbutton', 'listbox']);
    const groupOf = (e) => { const k = kindOf(e); return k === 'link' ? 'links' : FIELDS.has(k) ? 'fields' : 'buttons'; };
    // With --only, the outline keeps its headings and dialogs but not section, question or alert lines.
    const say = (line) => { if (!groups) out.push(line); };
    // What a button or link shows, when the name it gives to those who don't see it says something else: a page can
    // tell Claude "Continue" where the user reads "Delete everything" (test/hostile).
    function shows(e, name) {
      if (/^(INPUT|SELECT|TEXTAREA)$/.test(e.tagName) || e.isContentEditable) return '';
      const plain = (s) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ''), text = clip(e.innerText, 60), a = plain(text.replace('…', '')), b = plain(name.replace('…', ''));
      return a.length > 2 && !b.includes(a) && !a.includes(b) ? ' (shows "' + text + '")' : '';
    }
    function emitControl(e, root, indent) {
      if (groups && !groups.includes(groupOf(e))) return;
      if (count >= 600) { more++; return; }
      count++;
      if (!nums.has(e)) nums.set(e, window.__abrNext = (window.__abrNext || 0) + 1);
      const num = nums.get(e);
      els[num - 1] = e;
      const r = e.getBoundingClientRect();
      const off = r.bottom < 0 || r.top > innerHeight ? ' (offscreen)' : '';
      out.push(indent + '[' + num + '] ' + kindOf(e) + ' "' + nameOf(e, root) + '"' + shows(e, nameOf(e, root)) + (stateOf(e, root) ? ' ' + stateOf(e, root) : '') + off);
    }
    function visit(node, root, indent) {
      for (const e of node.children) {
        const tag = e.tagName;
        if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'TEMPLATE' || tag === 'NOSCRIPT' || tag === 'HEAD') continue;
        if (/^H[1-6]$/.test(tag) || e.getAttribute('role') === 'heading') {
          if (seen(e)) { const t = clip(e.innerText, 100); if (t) out.push('#'.repeat(+(tag[1] || e.getAttribute('aria-level') || 2)) + ' ' + t); }
          visit(e, root, indent);   // a headline's link
          continue;
        }
        if (tag === 'LEGEND') { if (seen(e)) { const t = clip(textOf(e), 100); if (t) say(indent + '§ ' + t); } continue; }
        if (e.getAttribute('role') === 'alert' || (e.getAttribute('aria-live') === 'assertive')) {
          const t = clip(e.innerText, 160); if (t && seen(e)) say(indent + '! ' + t);
        }
        if (tag === 'DIALOG' || e.getAttribute('role') === 'dialog' || e.getAttribute('aria-modal') === 'true') {
          if (seen(e)) { out.push('── dialog "' + clip(e.getAttribute('aria-label') || byIds(root, e.getAttribute('aria-labelledby')) || '', 60) + '"'); visit(e, root, indent); out.push('── end dialog'); }
          continue;
        }
        if (e.matches(control)) {
          const radio = e.type === 'radio' || e.getAttribute('role') === 'radio';
          const tick = radio || e.type === 'checkbox';
          // Styled checkboxes and radios often hide the real input: count it when its label shows.
          const show = seen(e) || (tick && e.labels && [...e.labels].some(seen));
          if (show) {
            if (radio) {
              const key = (e.name || '') + '|' + (e.closest('fieldset, [role=radiogroup]') ? 'g' : '');
              const q = e.closest('fieldset') ? '' : question(e, root);
              if (q && !said.has(key)) { said.add(key); say(indent + '? ' + q); }
            }
            emitControl(e, root, indent);
          }
          if (tag === 'SELECT' || tag === 'TEXTAREA' || tag === 'INPUT' || tag === 'BUTTON' || tag === 'A') continue;
        }
        if (e.shadowRoot) visit(e.shadowRoot, e.shadowRoot, indent);
        visit(e, root, indent);
      }
    }
    if (scope) { out.push('(within ' + within + ')'); visit({ children: [scope] }, scope.getRootNode(), ''); }
    else visit(document.body || document.documentElement, document, '');
    if (more) out.push('… ' + more + ' more elements not shown');
    const frames = (scope || document).querySelectorAll('iframe').length;
    if (frames) out.push('(' + frames + ' embedded frame' + (frames > 1 ? 's' : '') + ' not listed: `toque frames`, then snapshot --frame N)');
    return out.join('\n');
    """#

    /// The page's next or previous page (`dir` is "next" or "prev"): `{url}` to load, or `{at}`, the
    /// centre of the control to click, with `name` and `how`. Null when there is none.
    static let navigateJS = #"""
    const T = window.__toque, next = dir === 'next';
    const rels = next ? ['next'] : ['prev', 'previous'];
    const hasRel = (e) => (e.getAttribute('rel') || '').toLowerCase().split(/\s+/).some((r) => rels.includes(r));
    const controls = [...document.querySelectorAll('a[href], button, [role=link], [role=button], input[type=submit], input[type=button]')]
      .filter((e) => T.visible(e) && !e.disabled && e.getAttribute('aria-disabled') !== 'true');
    const label = (e) => T.norm(e.getAttribute('aria-label') || T.name(e) || e.value || e.title || '');
    const click = (e, how) => ({ at: T.centre(e), name: label(e).slice(0, 80) || e.getAttribute('href') || '', how });
    // 1. rel=next on a link the page shows, else in the head.
    const relLink = controls.find(hasRel);
    if (relLink) return click(relLink, 'rel=' + rels[0] + ' link');
    const head = [...document.querySelectorAll('link[href]')].find(hasRel);
    if (head) return { url: head.href, name: head.href, how: 'rel=' + rels[0] + ' address' };
    // 2. A control named for it, whole or as the start of a short name ("Next page", "Next 10 ›").
    const whole = next ? /^(next( page| results?)?|›|»|→|>|>>|older (posts|entries))(\s*[›»→>])?$/i
                       : /^([‹«←<]\s*)?(prev(ious)?( page| results?)?|‹|«|←|<|<<|newer (posts|entries))$/i;
    const start = next ? /^next\b.{0,20}$/i : /^(prev(ious)?)\b.{0,20}$/i;
    const named = controls.find((e) => whole.test(label(e))) || controls.find((e) => start.test(label(e)));
    if (named) return click(named, 'link');
    // 3. Numbered pages: the one after (or before) the current page.
    for (const cur of document.querySelectorAll('[aria-current=page], [aria-current=true], .pagination .active, .pagination .current')) {
      const item = cur.closest('li') || cur;
      const sib = next ? item.nextElementSibling : item.previousElementSibling;
      const link = sib && (sib.matches('a[href]') ? sib : sib.querySelector('a[href], button'));
      if (link && T.visible(link) && /^\d+$/.test(label(link))) return click(link, 'page ' + label(link));
    }
    return null;
    """#

    /// The main text of an article: the <article> or <main>, else the block with the most paragraph text.
    /// The main text of a page as plain Markdown-ish text: the smallest element holding most of the
    /// paragraph text, then its headings, paragraphs, list items and tables, without menus,
    /// infoboxes, edit links and citation marks.
    static let readJS = #"""
    const ptext = (el) => { let n = 0; for (const p of el.querySelectorAll('p')) n += p.textContent.length; return n; };
    let root = document.body;
    const total = ptext(root);
    if (total > 200) {
      for (;;) {
        let best = null, score = 0;
        for (const c of root.children) { const s = ptext(c); if (s > score) { score = s; best = c; } }
        if (!best || score < 0.7 * total) break;
        root = best;
      }
    }
    const blocks = 'h1,h2,h3,h4,h5,h6,p,li,pre,blockquote,dt,dd,figcaption,table';
    const skip = 'nav,aside,footer,form,button,dialog,[role=navigation],[role=complementary],[aria-hidden=true],.navbox,.infobox,.sidebar,.mw-editsection,.reflist,.references,.toc,script,style,noscript';
    const clean = (t) => t.replace(/\[(\d+|[a-z]|citation needed|edit)\]/g, '').replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
    const out = [];
    // --markdown (hopper#487): links, emphasis, code, pictures and tables kept as Markdown.
    const inline = (node) => {
      let s = '';
      for (const n of node.childNodes) {
        if (n.nodeType === 3) { s += n.textContent; continue; }
        if (n.nodeType !== 1 || n.matches(skip) || n.getClientRects().length === 0) continue;
        const tag = n.tagName, inner = inline(n), t = inner.replace(/\s+/g, ' ').trim();
        if (tag === 'A' && n.href && t) s += '[' + t + '](' + n.href + ')';
        else if ((tag === 'STRONG' || tag === 'B') && t) s += '**' + t + '**';
        else if ((tag === 'EM' || tag === 'I') && t) s += '*' + t + '*';
        else if (tag === 'CODE') s += '`' + n.textContent + '`';
        else if (tag === 'BR') s += '\n';
        else if (tag === 'IMG') s += n.alt ? '![' + n.alt + '](' + n.src + ')' : '';
        else if (tag === 'SUP' && /^\[?(\d+|[a-z]|citation needed)\]?$/i.test(n.textContent.trim())) continue;
        else s += inner;
      }
      return s;
    };
    const mdText = (el) => clean(inline(el).replace(/[ \t\r\f]+/g, ' ').replace(/ *\n */g, '\n'));
    const mdTable = (el) => {
      const rows = [...el.rows].map((r) => [...r.cells].map((c) => mdText(c).replace(/\n/g, ' ').replace(/\|/g, '\\|')));
      if (!rows.length) return '';
      const w = Math.max(...rows.map((r) => r.length));
      const line = (r) => '| ' + [...r, ...Array(w - r.length).fill('')].join(' | ') + ' |';
      return [line(rows[0]), '|' + ' --- |'.repeat(w), ...rows.slice(1).map(line)].join('\n');
    };
    const els = root.matches(blocks) ? [root] : [...root.querySelectorAll(blocks)];
    for (const el of els) {
      if (el.closest(skip) || el.getClientRects().length === 0) continue;
      const up = el.parentElement && el.parentElement.closest(blocks);
      if (up && root.contains(up) && up !== root) continue;
      const tag = el.tagName.toLowerCase();
      if (md && tag === 'pre') { out.push('```\n' + el.innerText.replace(/\n+$/, '') + '\n```'); continue; }
      if (md && tag === 'table') { const tb = mdTable(el); if (tb) out.push(tb); continue; }
      const t = md ? mdText(el) : clean(el.innerText || '');
      if (!t) continue;
      if (/^h\d$/.test(tag)) out.push('#'.repeat(+tag[1]) + ' ' + t);
      else if (tag === 'li' && md && el.parentElement && el.parentElement.tagName === 'OL') out.push((([...el.parentElement.children].indexOf(el)) + 1) + '. ' + t.replace(/\n+/g, '\n   '));
      else if (tag === 'li') out.push('- ' + t.replace(/\n+/g, '\n  '));
      else if (tag === 'blockquote') out.push(t.split('\n').map((l) => '> ' + l).join('\n'));
      else out.push(t);
    }
    const title = document.querySelector('h1')?.innerText.trim() || document.title;
    const body = out.join('\n\n') || clean(root.innerText || '');
    // A Markdown version the site offers for agents (llms.txt's convention; hopper#489).
    const twin = !twins ? null : document.querySelector('link[rel~=alternate][type="text/markdown"], link[rel~=alternate][type="text/x-markdown"]');
    return (body.startsWith('# ') ? '' : title + '\n\n') + body + (twin && twin.href ? '\n\n(this page has a Markdown version for agents: ' + twin.href + ')' : '');
    """#
}
