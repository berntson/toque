// Shared helpers for the browser's own pages. `call` runs the same commands as `toque`
// (data commands, plus open/status/downloads), relayed to the app by a script in a private world.

let seq = 0;
const waiting = new Map();
document.addEventListener('abr-reply', (e) => {
  const r = JSON.parse(e.detail);
  const w = waiting.get(r.id);
  if (!w) return;
  waiting.delete(r.id);
  r.ok ? w.resolve(r.result) : w.reject(new Error(r.error));
});

/** call('bookmarks add', ['https://…'], {folder: 'Bar'}, ['flag']) */
function call(cmd, args = [], options = {}, flags = []) {
  return new Promise((resolve, reject) => {
    const id = ++seq;
    waiting.set(id, { resolve, reject });
    document.dispatchEvent(new CustomEvent('abr-call', { detail: JSON.stringify({ id, cmd, args: { args, options, flags } }) }));
  });
}

const $ = (s, el = document) => el.querySelector(s);
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
/** An address for an href: only what a link here may open, never a bookmarklet (`javascript:`), which would run in this page. */
const link = (u) => (/^(https?|file|browser):/i.test(u) ? esc(u) : '#');
const hostOf = (u) => { try { return new URL(u).hostname.replace(/^www\./, ''); } catch { return ''; } };

function ago(t) {
  const s = Date.now() / 1000 - t;
  if (s < 60) return 'now';
  if (s < 3600) return Math.floor(s / 60) + ' min';
  if (s < 86400) return new Date(t * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  return new Date(t * 1000).toLocaleDateString([], { month: 'short', day: 'numeric' });
}

function dayLabel(t) {
  const d = new Date(t * 1000), today = new Date();
  const y = new Date(); y.setDate(today.getDate() - 1);
  if (d.toDateString() === today.toDateString()) return 'Today';
  if (d.toDateString() === y.toDateString()) return 'Yesterday';
  return d.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' });
}

/** A coloured letter square for a site, so lists are easy to scan. */
function badge(url) {
  const h = hostOf(url) || '?';
  let n = 0;
  for (const c of h) n = (n * 31 + c.charCodeAt(0)) >>> 0;
  return `<span class="favicon" style="background:hsl(${n % 360} 45% 48%)">${esc(h[0].toUpperCase())}</span>`;
}

function nav(here) {
  const pages = [['start', 'Start'], ['history', 'History'], ['bookmarks', 'Bookmarks'], ['downloads', 'Downloads'], ['blocking', 'Blocking'], ['actions', 'Claude']];
  return `<nav class="pages">${pages.map(([p, l]) => `<a href="browser://${p}" class="${p === here ? 'here' : ''}">${l}</a>`).join('')}</nav>`;
}

function debounce(fn, ms = 150) {
  let t;
  return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); };
}

/** A short message at the foot of the page in place of an alert (INTERFACE K9): one sentence, with
 *  the technical text under Details when there is any. It goes after a few seconds or on a click. */
function say(text, details = '', problem = false) {
  document.querySelector('.toast')?.remove();
  const t = document.createElement('div');
  t.className = 'toast' + (problem ? ' problem' : '');
  t.setAttribute('role', problem ? 'alert' : 'status');
  t.innerHTML = esc(text) + (details ? `<details><summary>Details</summary>${esc(details)}</details>` : '');
  document.body.append(t);
  let timer = setTimeout(() => t.remove(), details ? 12000 : 4000);
  t.addEventListener('toggle', () => clearTimeout(timer), true);
  t.addEventListener('click', (e) => { if (!e.target.closest('details')) t.remove(); });
}
const sayProblem = (text, err) => say(text, err?.message || String(err ?? ''), true);
