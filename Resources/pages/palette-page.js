// browser://palette: App Kit's palette (window.KitPalette) inside Toque's palette panel. The app
// sends the command table for the current tab with `toque.open(payload)`; choosing runs it back in
// the app through the bridge. Levels such as a site's dark-page brightness are previewed on the
// page while they are chosen and undone if the palette is closed without a choice.

const K = window.KitPalette;
let palette = null;
let payload = { commands: [], tabs: [] };
let hints = {};
let previewing = false;
let listing = false;
let wasOpen = false;

const storage = (() => {
  try { localStorage.setItem('toque-test', '1'); localStorage.removeItem('toque-test'); return localStorage; }
  catch { const m = new Map(); return { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) }; }
})();

function toCommands(p) {
  return p.commands.map((c) => {
    const cmd = { id: c.id, label: c.label, section: c.section, aliases: c.aliases || [] };
    const pr = c.prompt;
    if (pr && pr.kind === 'choice') {
      cmd.prompt = {
        kind: 'choice',
        placeholder: pr.placeholder,
        selected: pr.selected,
        choices: () => pr.choices.map((x) => ({ label: x.label, value: x.value, id: x.value })),
        // A typed number in range is a choice too.
        search: async (q) => {
          const t = q.trim(), n = Number(t);
          if (!t || !Number.isFinite(n) || !pr.range || n < pr.range[0] || n > pr.range[1]) return [];
          return [{ label: String(n), value: String(n), id: 'typed-' + n }];
        },
        onActive: pr.preview ? (v) => { previewing = true; call('palette preview', [pr.preview, v === 'default' ? '' : String(v)]); } : undefined,
        onCancel: pr.preview ? () => { if (previewing) { previewing = false; call('palette unpreview'); } } : undefined,
      };
      cmd.run = (v) => { previewing = false; return call('palette run', [c.id, String(v)]); };
    } else if (pr) {
      cmd.prompt = { kind: 'text', placeholder: pr.placeholder, value: pr.value };
      cmd.run = (v) => call('palette run', [c.id, String(v)]);
    } else {
      cmd.run = () => call('palette run', [c.id]);
    }
    return cmd;
  });
}

const words = (q) => q.toLowerCase().split(/\s+/).filter(Boolean);

// Prefixes (App Kit's palette, INTERFACE K5): > commands, # tabs, * bookmarks and history, @ the
// headings on this page (hopper#480).
const tabsSource = {
  id: 'tabs', section: 'Tabs', limit: 8, debounceMs: 0, prefix: '#',
  search(q) {
    const ws = words(q);
    return payload.tabs.filter((t) => !t.here && ws.every((w) => (t.title + ' ' + t.url).toLowerCase().includes(w)))
      .map((t) => ({ id: 'tab-' + t.id, label: t.title || t.url, detail: t.url, badge: 'Tab', run: () => call('palette tab', [String(t.id)]) }));
  },
};

const badges = { bookmark: 'Bookmark', history: 'History', search: 'Search', go: 'Go' };
const pagesSource = {
  id: 'pages', section: 'Bookmarks and history', limit: 8, debounceMs: 100, minLength: 2, prefix: '*',
  async search(q) {
    const rows = await call('suggest', [q]);
    return rows.map((r) => ({ id: r.url, label: r.title || r.url, detail: r.url, badge: badges[r.kind] || '', run: () => call('palette open', [r.url]) }));
  },
  resolve: (id) => ({ id, label: id, detail: id, badge: 'Page', run: () => call('palette open', [id]) }),
};

// Only under its prefix (minLength keeps it out of plain searches); the headings are asked for
// once each time the palette opens.
let headings = null;
const headingsSource = {
  id: 'headings', section: 'On this page', limit: 8, minLength: 1e9, prefix: '@', prefixLimit: 200,
  async search(q) {
    headings = headings || call('palette headings');
    const ws = words(q);
    return (await headings).filter((h) => ws.every((w) => h.text.toLowerCase().includes(w)))
      .map((h) => ({ id: 'h-' + h.n + '-' + h.text, label: h.text, badge: 'H' + h.level, run: () => call('palette heading', [String(h.n)]) }));
  },
};

function make() {
  palette = K.createPalette({
    commands: toCommands(payload),
    sources: [tabsSource, pagesSource, headingsSource],
    commandPrefix: '>',
    storage,
    storageKey: 'toque-palette-recent',
    hint: (id) => hints[id] || undefined,
    mac: true,
    placeholder: 'Commands, tabs, bookmarks and history',
    label: 'Search and commands',
    onError: (error, where) => console.error('palette', where, error),
  });
}

// The app hears when the palette closes (Esc, ⌘K, a click outside, or after a choice).
new MutationObserver(() => {
  const open = !!document.querySelector('.kit-palette-scrim');
  if (wasOpen && !open && !listing) {
    if (previewing) { previewing = false; call('palette unpreview'); }
    call('palette closed');
  }
  wasOpen = open;
}).observe(document.body, { childList: true });

function load(p) {
  payload = p;
  hints = Object.fromEntries(p.commands.map((c) => [c.id, c.hint]));
  if (!palette) make(); else palette.setCommands(toCommands(p));
}

window.toque = {
  open(p) {
    headings = null;
    load(p);
    if (p.command) palette.run(p.command); else palette.open(p.query || '');
  },
  close() { if (palette && palette.isOpen) palette.close(); },

  /** What the palette lists for a query, read from its rows (for `toque ui palette`). */
  async list(p) {
    listing = true;
    try {
      headings = null;
      load(p);
      if (palette.isOpen) palette.close();
      palette.open(p.query || '');
      const deadline = Date.now() + 2500;
      await new Promise((r) => setTimeout(r, 350));
      while (Date.now() < deadline && document.querySelector('.kit-palette-status')?.textContent.match(/search/i)) {
        await new Promise((r) => setTimeout(r, 100));
      }
      const out = [];
      let section = '';
      for (const el of document.querySelectorAll('.kit-palette-section, .kit-palette-row')) {
        if (el.classList.contains('kit-palette-section')) { section = el.textContent.trim(); continue; }
        out.push({
          section,
          label: el.querySelector('.kit-palette-label')?.textContent.trim() || el.textContent.trim(),
          detail: el.querySelector('.kit-palette-detail')?.textContent.trim() || '',
          hint: el.querySelector('.kit-palette-hint')?.textContent.trim() || '',
          badge: el.querySelector('.kit-palette-badge')?.textContent.trim() || '',
        });
      }
      palette.close();
      await new Promise((r) => setTimeout(r, 0));
      return out;
    } finally {
      wasOpen = false;
      listing = false;
    }
  },
};

call('palette ready');
