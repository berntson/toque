"""Writes the made-up lists, the test page and what it should find. Each case is a rule and a line of the page."""
import json, sys
tmp, port = sys.argv[1], sys.argv[2]
rules, html, tests, expect = [], [], [], {}

def request(name, rule, address, blocked=True, how="fetch"):
    """A request to `address` is stopped, or not."""
    if rule: rules.extend([rule] if isinstance(rule, str) else rule)
    tests.append(f"await one({json.dumps(name)}, async () => {'viaImage' if how == 'image' else 'viaFetch'}({json.dumps(address)}));")
    expect[name] = "blocked" if blocked else "loaded"

def hidden(name, rule, body, gone=True, value=None):
    """`body` holds an element of class T: hidden (or changed) by the rule."""
    if rule: rules.extend([rule] if isinstance(rule, str) else rule)
    n = f"h{len(html)}"
    html.append(f'<section id="{n}">{body}</section>'.replace("SEC", n))
    rules[-1:] = [rules[-1].replace("SEC", n)] if rule else rules[-1:]
    look = value or "getComputedStyle(e).display === 'none' ? 'hidden' : 'shown'"
    tests.append(f"await one({json.dumps(name)}, () => {{ const e = document.querySelector('#{n} .T'); return e ? {look} : 'gone'; }});")
    expect[name] = gone if isinstance(gone, str) else "hidden" if gone else "shown"

def script(name, rule, code, want, early=""):
    """`early` runs in the page's first script; `code` gives the value looked for."""
    if rule: rules.extend([rule] if isinstance(rule, str) else rule)
    if early: head.append(f"try {{ {early} }} catch (e) {{ window.errors = (window.errors || []).concat({json.dumps(name)}); }}")
    tests.append(f"await one({json.dumps(name)}, async () => {{ {code} }});")
    expect[name] = want

head = []
H = f"http://localhost:{port}"; O = f"http://127.0.0.1:{port}"
S = "localhost##+js(%s)"; A = "localhost#%%#//scriptlet(%s)"

request("path", "/ads/", f"{H}/ads/x.txt")
request("path, exception", "@@/ads/fine^", f"{H}/ads/fine/x.txt", False)
request("host and path", "||localhost^*/banner-", f"{H}/a/banner-1.txt")
request("separator", "||localhost^*/track^", f"{H}/track?x")
request("separator, no match", None, f"{H}/tracker", False)
request("other site only", "/third/$third-party", f"{O}/third/x")
request("same site is left", None, f"{H}/third/x", False)
request("type", "/pic/$image", f"{H}/pic/x.gif", True, "image")
request("type, other left", None, f"{H}/pic/x.gif", False)
request("not a type", "/notpic/$~image", f"{H}/notpic/x")
request("site", "/here/$domain=localhost", f"{H}/here/x")
request("other site", "/yonder/$domain=example.com", f"{H}/yonder/x", False)
request("site by any ending", "/anyend/$domain=example.*", f"{H}/anyend/x", False)
request("site by pattern", "/rx/$domain=/^x/", f"{H}/rx/x", False)
request("not on a site", "/away/$domain=~localhost", f"{H}/away/x", False)
request("denyallow", "/deny/$domain=localhost,denyallow=127.0.0.1", f"{H}/deny/x")
request("denyallow, spared", None, f"{O}/deny/x", False)
request("regular expression", r"/\/r[0-9]{3}\/(aa|bb)\d\.txt/", f"{H}/r123/bb4.txt")
request("regular expression, no match", None, f"{H}/r12/bb4.txt", False)
request("important beats an exception", ["/must/$important", "@@/must/"], f"{H}/must/x")
request("badfilter", ["/bad/$image,domain=localhost", "/bad/$domain=localhost,image,badfilter"], f"{H}/bad/x.gif", False, "image")
request("to", "/toward^$to=127.0.0.1", f"{O}/a/toward/x")
request("to, other host left", None, f"{H}/a/toward/x", False)
request("case", "/CaSe/$match-case", f"{H}/case/x", False)
rules += ["!#if env_safari", "/ifsafari/", "!#else", "/ifnot/", "!#endif", "!#if (env_firefox && !cap_html_filtering)", "/iffirefox/", "!#endif"]
request("!#if", None, f"{H}/ifsafari/x"); request("!#else", None, f"{H}/ifnot/x", False); request("!#if, another browser", None, f"{H}/iffirefox/x", False)
request("everything is never blocked", "*$domain=/x/", f"{H}/plain.txt", False)

hidden("hide, every site", "##.gen-ad", '<p class="T gen-ad">x</p>')
hidden("hide, every site, exception", ["##.gen-ok", "localhost#@#.gen-ok"], '<p class="T gen-ok">x</p>', False)
hidden("hide, here", "localhost###SEC .T", '<p class="T">x</p>')
hidden("hide, elsewhere", "example.com###SEC .T", '<p class="T">x</p>', False)
hidden("hide, not here", "~localhost##.not-here", '<p class="T not-here">x</p>', False)
hidden("hide, exception", ["localhost##.exc", "localhost#@#.exc"], '<p class="T exc">x</p>', False)
hidden("hide, one bad among good", "localhost##:nonsense(", '<p class="T">x</p>', False)
hidden("hide, path", "[$path=/other]localhost###SEC .T", '<p class="T">x</p>', False)
hidden("hide, not this path", "localhost###SEC .T:not(:matches-path(/other/))", '<p class="T">x</p>')
hidden("css", "localhost#$##SEC .T { opacity: 0.5 !important; }", '<p class="T">x</p>', "0.5", "getComputedStyle(e).opacity")
hidden("css, media", "localhost#$#@media (min-width: 1px) { #SEC .T { opacity: 0.4 !important; } }", '<p class="T">x</p>', "0.4", "getComputedStyle(e).opacity")
hidden("css never loads", "localhost#$##SEC .T { background: url(/x.gif) !important; }", '<p class="T">x</p>', "none", "getComputedStyle(e).backgroundImage")
hidden("style()", "localhost###SEC .T:style(opacity: 0.3 !important)", '<p class="T">x</p>', "0.3", "getComputedStyle(e).opacity")
hidden("has-text", "localhost###SEC p:has-text(Sponsored)", '<p class="T">A Sponsored box</p>')
hidden("has-text, others left", "localhost###SEC p:has-text(Sponsored)", '<p>Sponsored</p><p class="T">news</p>', False)
hidden("contains, regex", "localhost#?##SEC p:contains(/^ad(vert)?\\b/i)", '<p class="T">Advert (here)</p>')
hidden("upward by count", "localhost#?##SEC b:upward(2)", '<div class="T"><i><b>x</b></i></div>')
hidden("upward by selector", "localhost#?##SEC b:upward(.T)", '<div class="T"><i><b>x</b></i></div>')
hidden("has with has-text", "localhost#?##SEC div:has(> span:contains(Ad))", '<div class="T"><span>Ad</span></div>')
hidden("has, child only", "localhost#?##SEC div:has(> span:contains(Ad))", '<div class="T"><i><span>Ad</span></i></div>', False)
hidden("not with has-text", "localhost###SEC p:not(:has-text(news))", '<p class="T">x</p><p>news</p>')
hidden("step, then child", "localhost###SEC div:has-text(Ad) > p", '<div>Ad<p class="T">x</p></div>')
hidden("step, then below", "localhost###SEC div:has-text(Ad) .T", '<div>Ad<i><p class="T">x</p></i></div>')
hidden("step, then sibling", "localhost###SEC h3:has-text(Ad) + p", '<h3>Ad</h3><p class="T">x</p>')
hidden("matches-css", "localhost###SEC p:matches-css(position: fixed)", '<p class="T" style="position:fixed">x</p>')
hidden("matches-css-before", 'localhost###SEC p:matches-css-before(content: "AD")', '<style>.bef::before{content:"AD"}</style><p class="T bef">x</p>')
hidden("matches-attr", 'localhost###SEC p:matches-attr("/^data-x/"="/ad/")', '<p class="T" data-x9="an ad">x</p>')
hidden("xpath", "localhost###SEC :xpath(.//b/..)", '<p class="T"><b>x</b></p>')
hidden("min-text-length", "localhost###SEC p:min-text-length(5)", '<p class="T">123456</p>')
hidden("remove", "localhost###SEC p:remove()", '<p class="T">x</p>', "gone")
hidden("remove with braces", "localhost#$?##SEC p:contains(x) { remove: true; }", '<p class="T">x</p>', "gone")
hidden("remove-attr", "localhost###SEC p:remove-attr(hidden)", '<p class="T" hidden>x</p>', False)
hidden("remove-class", "localhost###SEC p:remove-class(blur)", '<p class="T blur">x</p>', "T", "e.className")
hidden("matches-media", "localhost###SEC p:matches-media((min-width: 1px))", '<p class="T">x</p>')
hidden("style with a step", "localhost#$?##SEC p:contains(x) { opacity: 0.2 !important; }", '<p class="T">x</p>', "0.2", "getComputedStyle(e).opacity")
hidden("comma in a step", "localhost###SEC p:has-text(one, two)", '<p class="T">one, two</p>')
hidden("two selectors, one smart", "localhost###SEC .zzz, #SEC p:has-text(x)".replace("SEC", "SEC"), '<p class="T">x</p>')
box = "style='height:250px;width:300px'"
hidden("gap, named box with nothing in it", None, f'<div class="T RC3-AD RC3-AD-INLINE-1" {box}></div>')
hidden("gap, camel case and a label", None, f'<div id="topAdSlot" class="T" {box}><span>Advertisement</span></div>')
hidden("gap, what held only that", None, f'<div class="T" style="padding:12px"><div class="ad-wrapper" {box}></div></div>')
hidden("gap, in a row only the height goes", None, f'<div style="display:flex;align-items:start"><div class="T ad-rail" {box}></div><p>news</p></div>', "0 300", "e.offsetHeight + ' ' + e.offsetWidth")
hidden("gap, words left", None, f'<div class="T ad-box" {box}>Read this</div>', False)
hidden("gap, a picture left", None, f'<div class="T ad-box" {box}><svg width="50" height="50"></svg></div>', False)
hidden("gap, a site's component left", None, f'<div class="T ad-box" {box}><x-player style="display:block;height:90px"></x-player></div>', False)
hidden("gap, other names left", None, f'<div class="T header loading shadow-lg gradient" {box}></div>', False)
hidden("gap, small box left", None, '<div class="T ad-box" style="height:20px;width:300px"></div>', False)
html.append(f'<div id="fill77" class="ad-slot" {box}></div>')
script("gap, comes back when filled", None, "const e = document.getElementById('fill77'), g = () => getComputedStyle(e).display; const a = g(); e.append('late words'); await wait(1500); return a + ' ' + g();", "none block")
rules += ["@@||localhost/other$document", "@@||localhost/other$elemhide", "@@||example.com^$document"]   # one page's exceptions are not the site's
rules.append("localhost##.late:has-text(Ad)")
script("a box added later", None, "const p = document.createElement('p'); p.className = 'late'; p.textContent = 'Ad'; document.body.append(p); await wait(400); return getComputedStyle(p).display;", "none")
script("comes back when it no longer fits", None, "const p = document.querySelector('.late'); p.textContent = 'news'; await wait(400); return getComputedStyle(p).display;", "block")

script("set-constant", S % "set-constant, cfg.ads.on, false", "return cfg.ads.on;", False, "window.cfg = { ads: { on: true } };")
script("set, two in an object made later", [S % "set, later77.a, false", S % "set, later77.b, false", S % "aopr, later77.c"], "window.later77 = { a: true, b: true, c: 1, d: 1 }; let c = 'read'; try { later77.c; } catch { c = 'stopped'; } return [later77.a, later77.b, c, later77.d];", [False, False, "stopped", 1])
script("set, noopFunc", A % "'set-constant', 'loadAds', 'noopFunc'", "return typeof loadAds;", "function", "window.loadAds = 5;")
script("set, trusted", S % "trusted-set, tcfg, json:{\"a\":[1]}", "return tcfg.a[0];", 1)
script("abort on read", S % "aopr, evil.run", "return window.r1;", "kept", "window.r1 = 'kept'; window.evil = { run: 1 }; evil.run; window.r1 = 'ran';")
script("abort on write", S % "aopw, evilW", "return window.r2;", "kept", "window.r2 = 'kept'; window.evilW = 1; window.r2 = 'ran';")
script("abort current script", S % "acs, document.querySelectorAll, marker77", "return window.r3;", "kept", "window.r3 = 'kept'; /* marker77 */ document.querySelectorAll('p'); window.r3 = 'ran';")
script("abort on a stack", S % "aost, Math.cbrt, badCaller", "function badCaller() { return Math.cbrt(8); } let a = 'ran'; try { badCaller(); } catch { a = 'stopped'; } return a + Math.cbrt(8);", "stopped2")
script("no setTimeout", S % "nostif, adCheck, 10", "let a = 'kept'; setTimeout(function () { /* adCheck */ a = 'ran'; }, 10); setTimeout(function () { /* adCheck */ a += ', other'; }, 20); await wait(80); return a;", "kept, other")
script("no setInterval", S % "nosiif, adEvery", "let a = 'kept'; const i = setInterval(function () { /* adEvery */ a = 'ran'; }, 5); await wait(40); clearInterval(i); return a;", "kept")
script("faster interval", S % "nano-sib, countdown, 1000, 0.02", "let n = 0; const i = setInterval(function countdown() { n++; }, 1000); await wait(300); clearInterval(i); return n > 3;", True)
script("no listener", S % "aeld, click, popunder", "let a = ''; const b = document.createElement('b'); b.addEventListener('click', () => { a += 'popunder'; }); b.addEventListener('click', () => { a += 'fine'; }); b.click(); return a;", "fine")
script("no window.open", S % "nowoif, badpop", "return typeof window.open('http://x.invalid/badpop').close;", "function")
script("no fetch", S % "no-fetch-if, fetchme", "const r = await fetch('/fetchme/x'); return [r.status, await r.text(), r.url.endsWith('/fetchme/x')];", [200, "", True])
script("no fetch, by method", A % "'prevent-fetch', 'url:bymethod method:POST', 'emptyObj'", "const a = await (await fetch('/bymethod', { method: 'POST' })).text(), b = await (await fetch('/bymethod')).text(); return a + b;", "{}ok")
script("no xhr", S % "no-xhr-if, xhrme", "return await new Promise((d) => { const x = new XMLHttpRequest(); x.open('GET', '/xhrme'); x.onload = () => d([x.status, x.responseText, x.readyState]); x.send(); });", [200, "", 4])
script("json-prune", S % "json-prune, a.ads items.[].promo", "return JSON.stringify(JSON.parse('{\"a\":{\"ads\":1,\"b\":2},\"items\":[{\"promo\":1,\"c\":3}]}'));", '{"a":{"b":2},"items":[{"c":3}]}')
script("json-prune, needs", S % "json-prune, z1, z2", "return JSON.stringify([JSON.parse('{\"z1\":1}'), JSON.parse('{\"z1\":1,\"z2\":1}')]);", '[{"z1":1},{"z2":1}]')
script("json-prune, list members", S % "json-prune, rows.[-].sponsored", "return JSON.stringify(JSON.parse('{\"rows\":[{\"sponsored\":1},{\"n\":1},{\"sponsored\":2}]}'));", '{"rows":[{"n":1}]}')
script("json-prune, AdGuard path", A % "'json-prune', '$..kids[?(@.id==\"net\")].html'", "return JSON.stringify(JSON.parse('{\"x\":{\"kids\":[{\"id\":\"net\",\"html\":1},{\"id\":\"b\",\"html\":2}]}}'));", '{"x":{"kids":[{"id":"net"},{"id":"b","html":2}]}}')
script("json-edit, takes out", S % 'json-edit, ..node[?.kind=="Ad"]', "return JSON.stringify(JSON.parse('{\"e\":[{\"node\":{\"kind\":\"Ad\"}},{\"node\":{\"kind\":\"Post\"}}]}'));", '{"e":[{},{"node":{"kind":"Post"}}]}')
script("json-edit, sets", S % 'trusted-json-edit, .flags.showAds77=false', "return JSON.parse('{\"flags\":{\"showAds77\":true}}').flags.showAds77;", False)
script("json-edit, picks members", S % 'json-edit, .feed77.*[?.isAd==true]', "return JSON.stringify(JSON.parse('{\"feed77\":[{\"isAd\":true},{\"n\":1}]}'));", '{"feed77":[{"n":1}]}')
script("json-edit, merges", S % 'trusted-edit-inbound-object, JSON.stringify, 0, [?.ctx.ua*="bot77"]+={"params":"P"}', "return JSON.stringify({ ctx: { ua: 'a bot77' } });", '{"ctx":{"ua":"a bot77"},"params":"P"}')
script("edited fetch", S % "json-prune-fetch-response, ads77, , propsToMatch, /data.json", "return JSON.stringify(await (await fetch('/data.json')).json());", '{"n":1}')
script("edited xhr", S % "json-prune-xhr-response, ads77, , propsToMatch, /data.json", "return await new Promise((d) => { const x = new XMLHttpRequest(); x.open('GET', '/data.json'); x.onload = () => d(x.responseText); x.send(); });", '{"n":1}')
script("replaced fetch", S % "trusted-rpfr, /o(k)/, $1o, swapme", "return await (await fetch('/swapme')).text();", "ko")
script("set-cookie", S % "set-cookie, consent77, accepted", "return document.cookie.includes('consent77=accepted');", True)
script("set-cookie, odd value refused", A % "'set-cookie', 'odd77', 'some long secret'", "return document.cookie.includes('odd77');", False)
script("trusted-set-cookie", S % "trusted-set-cookie, tc77, a:b, 1year", "return document.cookie.includes('tc77=a:b');", True)
script("remove-cookie", S % "remove-cookie, gone77", "return document.cookie.includes('gone77');", False)
script("local storage", S % "set-local-storage-item, ls77, true", "return localStorage.getItem('ls77');", "true")
script("remove-attr", S % "ra, onclick, #ra77, stay", "return document.getElementById('ra77').hasAttribute('onclick');", False); html.append('<p id="ra77" onclick="1">x</p>')
script("remove-class", S % "rc, lock77, body", "return document.body.classList.contains('lock77');", False)
script("remove-node-text", S % "rmnt, script, /evilInline/", "return window.r5 ?? 'kept';", "kept"); html.append("<script>window.r5 = 'evilInline';</script>")
script("replace-node-text", S % "rpnt, script, vip77 = false, vip77 = true", "return window.vip77;", True); html.append("<script>window.vip77 = false;</script>")
script("replace-node-text, AdGuard", A % "'trusted-replace-node-text', 'script', 'cnt77', '/cnt77 = \\d/', 'cnt77 = 9'", "return window.cnt77;", 9); html.append("<script>window.cnt77 = 1;</script>")
script("href-sanitizer", S % 'href-sanitizer, a[href*="go77?"], ?url', "return document.getElementById('go').href;", "https://example.com/x"); html.append('<a id="go" href="/go77?url=https%3A%2F%2Fexample.com%2Fx">x</a>')
script("set-attr", S % "set-attr, #lazy77, src, [data-src]", "return document.getElementById('lazy77').getAttribute('src');", "/real.gif"); html.append('<img id="lazy77" data-src="/real.gif">')
script("click", S % "trusted-click-element, #close77", "await wait(300); return window.clicked77;", 1); html.append('<button id="close77" onclick="window.clicked77 = (window.clicked77 || 0) + 1">x</button>')
script("spoof-css", S % "spoof-css, #bait77, display, block", "return getComputedStyle(document.getElementById('bait77')).display;", "block"); html.append('<p id="bait77" style="display:none">x</p>')
script("replace-argument", S % "trusted-replace-argument, String.prototype.padEnd, 0, 7", "return 'a'.padEnd(3).length;", 7)
script("replace-outbound-text", S % "trusted-replace-outbound-text, atob, bad77, good", "return atob(btoa('a bad77 b'));", "a good b")
script("suppress a method", A % """'trusted-suppress-native-method', 'Storage.prototype.setItem', '"count77"', 'prevent'""", "sessionStorage.setItem('count77', 1); sessionStorage.setItem('fine77', 1); return [sessionStorage.getItem('count77'), sessionStorage.getItem('fine77')];", [None, "1"])
script("src loading", A % "'prevent-element-src-loading', 'script', 'srcload77'", "return await new Promise((d) => { const s = document.createElement('script'), n = window.ran || 0; s.onload = () => d(['load', (window.ran || 0) - n]); s.onerror = () => d('error'); s.src = '/srcload77.js'; document.body.append(s); });", ["load", 0])
script("shadow", A % "'hide-in-shadow-dom', '.sad77'", "const h = document.createElement('div'); document.body.append(h); const r = h.attachShadow({ mode: 'open' }); r.innerHTML = '<p class=sad77>x</p>'; await wait(200); return getComputedStyle(r.firstChild).display;", "none")
script("eval-if", S % "noeval-if, evil77", "return [eval('\"evil77\"') ?? 'no', eval('3')];", ["no", 3])
script("innerHTML", S % "prevent-innerHTML, , inner77", "const d = document.createElement('div'); d.innerHTML = 'inner77'; const a = d.textContent; d.innerHTML = 'ok'; return a + d.textContent;", "ok")
script("ima3", S % "google-ima3", "return await new Promise((d) => { const l = new google.ima.AdsLoader(); l.addEventListener(google.ima.AdsManagerLoadedEvent.Type.ADS_MANAGER_LOADED, (e) => { const m = e.getAdsManager(); m.addEventListener(google.ima.AdEvent.Type.CONTENT_RESUME_REQUESTED, () => d('resumed')); m.init(1, 1); m.start(); }); l.requestAds(new google.ima.AdsRequest()); });", "resumed")
script("bab", S % "nobab", "return typeof eval;", "function")
script("raw script", "localhost#%#window.raw77 = 'yes';", "return window.raw77;", "yes")
script("scriptlet exception", [S % "set, exc77, true", "localhost#@#+js(set, exc77, true)"], "return typeof window.exc77;", "undefined")
script("looks native", None, "return [Function.prototype.toString.call(fetch), Function.prototype.toString.call(setTimeout)].every((s) => /native code/.test(s));", True)
# A frame gets its own site's rules.
script("in a frame", ["127.0.0.1##.fr77", "127.0.0.1##+js(set, frv77, true)", "127.0.0.1##b:has-text(Ad)"], "const f = document.createElement('iframe'); const got = new Promise((d) => addEventListener('message', (e) => { if (e.data.fr) d(e.data.fr); })); f.src = '%s/frame.html'; document.body.append(f); return await got;" % O, ["none", "none", True])
script("no error seen", None, "return window.errors ?? [];", ["abort on read", "abort on write", "abort current script"])

untrusted = ["localhost#%#window.easy77 = 1;", "localhost##+js(trusted-set, easy78, 1)", "localhost##+js(set, easy79, 1)"]
script("a script from a plain list", None, "return [typeof easy77, typeof easy78, typeof easy79];", ["undefined", "undefined", "number"])

lists = f"{tmp}/home/cache/lists"
open(f"{lists}/ublock.txt", "a").write("\n".join(rules) + "\n")
open(f"{lists}/easyprivacy.txt", "a").write("\n".join(untrusted) + "\n")
# The user's own rules: beat the lists', either way.
open(f"{tmp}/home/rules.txt", "w").write("/mine/\n@@/mustnot/\nlocalhost##.mine77\n")
open(f"{lists}/ublock.txt", "a").write("/mustnot/$important\n@@/mine/\n")
request("own rule beats a list's exception", None, f"{H}/mine/x"); request("own exception beats an important rule", None, f"{H}/mustnot/x", False)
html.append('<p class="mine77 T">x</p>'); script("own hiding", None, "return getComputedStyle(document.querySelector('.mine77')).display;", "none")

www = f"{tmp}/www"
open(f"{www}/data.json", "w").write('{"ads77":1,"n":1}')
open(f"{www}/frame.html", "w").write("""<body><p class="fr77">x</p><b>Ad</b><script>const t0 = Date.now(), i = setInterval(() => { const g = (e) => getComputedStyle(document.querySelector(e)).display; const r = [g('.fr77'), g('b'), window.frv77]; if ((r[0] === 'none' && r[1] === 'none' && r[2]) || Date.now() - t0 > 3000) { clearInterval(i); parent.postMessage({ fr: r }, '*'); } }, 20);</script>""")
page = "<!doctype html><title>Blocking</title><script>document.cookie = 'gone77=1; path=/';</script>" + "".join(f"<script>{h}</script>" for h in head)
page += '<body class="lock77">' + "\n".join(html) + """<script>
const wait = (ms) => new Promise((r) => setTimeout(r, ms)), found = {};
const viaFetch = (u) => fetch(u).then(() => 'loaded', () => 'blocked');
// A picture that is let through still fails to draw (it is text), so ask the server what it was asked for.
const viaImage = async (u) => { const i = new Image(), t = performance.now(); u += '?' + t; u = u.replace(location.origin, ''); i.src = u; await new Promise((d) => { i.onload = i.onerror = d; }); await wait(20); return (await (await fetch('/hits')).json()).includes(u) ? 'loaded' : 'blocked'; };
const one = async (name, f) => { try { found[name] = await Promise.race([f(), wait(6000).then(() => 'no answer')]); } catch (e) { found[name] = 'error: ' + e; } if (found[name] === undefined) found[name] = null; };
addEventListener('load', async () => { await wait(300); await Promise.all([
""" + "\n".join("(async () => { " + t + " })()," for t in tests if "late'" not in t) + "\n]);\n" + "\n".join(t for t in tests if "late'" in t) + "\nwindow.results = found; if (location.search === '?send') fetch('/results', { method: 'POST', body: JSON.stringify(found) }); });</script>"
open(f"{www}/index.html", "w").write(page)
json.dump(expect, open(f"{tmp}/expect.json", "w"))
