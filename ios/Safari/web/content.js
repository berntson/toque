// Asks the app what its lists say about this page, and hides it. Scriptlets go into the page's own world,
// which only the background page can reach.
(async () => {
  const over = location.ancestorOrigins, top = over && over.length ? over[over.length - 1] + '/' : location.href;
  const r = await browser.runtime.sendMessage({ url: location.href, top }).catch(() => null);
  if (r && r.gaps && window === window.top && window.__toqueGaps) window.__toqueGaps();
  if (r && r.whole && window === window.top && window.__toqueWhole) window.__toqueWhole();
  if (r && window.__toqueHide && (r.hide || r.css || r.smart)) window.__toqueHide({ hide: r.hide || [], css: r.css || [], smart: r.smart || [] });
})();
