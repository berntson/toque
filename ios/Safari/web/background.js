// The app is asked about a page as soon as Safari starts for it, so that its answer is here when the page is.
const asked = new Map();
const ask = (m) => {
  const k = m.url + '\n' + m.top, had = asked.get(k);
  if (had && Date.now() - had.at < 10000) return had.answer;
  const answer = browser.runtime.sendNativeMessage('toque', m).catch(() => null);
  asked.set(k, { at: Date.now(), answer });
  for (const [o, v] of asked) if (Date.now() - v.at > 10000) asked.delete(o);
  return answer;
};

// Scriptlets go into the page's own world. scriptlets.js is every scriptlet, made by scripts/ios-scriptlets.py;
// it leaves one function, which goes as it is used. A frame gets them once, whoever is first.
const given = new Set();
const give = async (tabId, frameId, documentId, r) => {
  if (!r || !r.calls || !r.calls.length) return;
  const k = tabId + ' ' + (documentId || frameId + ' ' + Math.random());
  if (given.has(k)) return;
  given.add(k); if (given.size > 500) given.delete(given.values().next().value);
  const target = { tabId, frameIds: [frameId] };
  await browser.scripting.executeScript({ target, world: 'MAIN', injectImmediately: true, files: ['scriptlets.js'] })
    .then(() => browser.scripting.executeScript({ target, world: 'MAIN', injectImmediately: true, args: [r.calls], func: (calls) => { const run = window.__toqueRun; delete window.__toqueRun; if (run) run(calls); } }))
    .catch(() => {});
};

browser.webNavigation.onBeforeNavigate.addListener((d) => { if (d.frameId === 0 && /^https?:/.test(d.url)) ask({ url: d.url, top: d.url }); });

browser.runtime.onMessage.addListener((m, sender, reply) => {
  ask(m).then((r) => { reply(r); if (sender.tab) give(sender.tab.id, sender.frameId || 0, sender.documentId, r); });
  return true;
});
