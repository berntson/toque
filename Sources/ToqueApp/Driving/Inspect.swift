import BrowserCore
import Foundation
import WebKit

// Reading a page's structure and code without a picture: `map` (what is where), `code` (search the
// page's HTML, scripts, styles and embedded data), and the parts of `text`, `read` and `source`
// that pick or mask (the user, 23 December 2026).

@MainActor
enum Inspect {
    static func run(_ cmd: String, _ a: Args) async throws -> Reply {
        let t = try Browser.shared.target(a, .read)
        return cmd == "map" ? try await map(t, a) : try await code(t, a)
    }

    // MARK: read --section

    /// One section of what `read` prints: from the heading that has the words to the next heading
    /// of its level or above.
    nonisolated static func section(_ text: String, _ want: String) throws -> String {
        let lines = text.components(separatedBy: "\n")
        func level(_ l: String) -> Int? {
            let n = l.prefix { $0 == "#" }.count
            return (1...6).contains(n) && l.dropFirst(n).first == " " ? n : nil
        }
        let heads = lines.indices.filter { level(lines[$0]) != nil }
        let name = { (i: Int) in String(lines[i].drop { $0 == "#" || $0 == " " }) }
        guard let start = heads.first(where: { name($0).localizedCaseInsensitiveCompare(want) == .orderedSame })
                ?? heads.first(where: { name($0).localizedCaseInsensitiveContains(want) }) else {
            throw CoreError("no section “\(want)”; the page has: " + (heads.isEmpty ? "no headings" : heads.prefix(60).map(name).joined(separator: " | ")))
        }
        let end = heads.first { $0 > start && level(lines[$0])! <= level(lines[start])! } ?? lines.count
        return lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: The page's HTML

    /// `pageHTML()`: the live DOM, without what is typed in a password field or shown as a secret
    /// (some frameworks copy a field's value into its HTML). Needs `Live.secretFieldJS` before it.
    static let pageHTMLJS = #"""

    function pageHTML() {
      const html = document.documentElement;
      const hide = [...html.querySelectorAll('input[value], textarea')].filter((e) => e.type === 'password' || (globalThis.__toquePins || []).includes(e) || isSecretField(e));
      if (!hide.length) return html.outerHTML;
      const all = [...html.querySelectorAll('*')], copy = html.cloneNode(true), twins = copy.querySelectorAll('*');
      for (const e of hide) { const c = twins[all.indexOf(e)]; if (!c) continue; if (c.hasAttribute('value')) c.setAttribute('value', '•••'); if (c.tagName === 'TEXTAREA') c.textContent = '•••'; }
      return copy.outerHTML;
    }
    """#

    // MARK: map

    static func map(_ t: Tab, _ a: Args) async throws -> Reply {
        let f = try await Drive.frame(t, a)
        let r = try await Drive.call(t, Locate.library + "\n" + mapJS, ["within": a.options["within"] ?? "", "limit": a.int("limit", 120)], frame: f?.info) as? [String: Any] ?? [:]
        let rows = r["rows"] as? [[String: Any]] ?? []
        let lines = rows.map { d -> String in
            let box = (d["box"] as? [NSNumber] ?? []).map(\.intValue)
            let label = d["label"] as? String ?? "", notes = d["notes"] as? [String] ?? []
            return String(repeating: "  ", count: d["depth"] as? Int ?? 0) + "\(d["kind"] ?? "")" + (label.isEmpty ? "" : " “\(label)”")
                + (box.count == 4 ? "  \(box[0]),\(box[1]) \(box[2])×\(box[3])" : "") + ((d["css"] as? String).map { "  \($0)" } ?? "")
                + (notes.isEmpty ? "" : "  (" + notes.joined(separator: ", ") + ")")
        }
        return Reply(r, "\(r["head"] ?? "")\n" + lines.joined(separator: "\n") + ((r["more"] as? Int).flatMap { $0 > 0 ? "\n… \($0) more parts (--limit N, or --within one of them)" : nil } ?? ""))
    }

    /// Landmarks, headings, columns, lists, tables, forms, pictures and frames, nested as they are on
    /// the page: each with its box in the window, a selector that finds it, and what is in it.
    static let mapJS = #"""
    const T = window.__toque;
    const clip = (s, n) => { s = (s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
    const show = (e) => { if (e.checkVisibility && !e.checkVisibility({ visibilityProperty: true })) return false; const r = e.getBoundingClientRect(); return r.width > 1 && r.height > 1; };
    const box = (e) => { const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].map(Math.round); };
    const only = (e, s) => { try { const x = e.getRootNode().querySelectorAll(s); return x.length === 1 && x[0] === e; } catch (x) { return false; } };
    const tidy = (c) => /^[a-zA-Z][\w-]{1,40}$/.test(c) && !/\d{4,}|^(css|sc|jsx?|_)-?[a-z0-9]{5,}$/i.test(c);
    const css = (e) => {
      const steps = [];
      for (let x = e, i = 0; x && x.nodeType === 1 && i < 5; x = x.parentElement, i++) {
        const tag = x.tagName.toLowerCase();
        const tries = [];
        if (x.id && tidy(x.id)) tries.push('#' + CSS.escape(x.id));
        for (const k of ['data-testid', 'aria-label', 'name', 'role']) { const v = x.getAttribute(k); if (v && v.length < 50) tries.push(tag + '[' + k + '="' + CSS.escape(v).replace(/\\ /g, ' ') + '"]'); }
        tries.push(tag, ...[...x.classList].filter(tidy).slice(0, 4).map((c) => tag + '.' + CSS.escape(c)));
        for (const s of tries) { const full = [s, ...steps].join(' > '); if (only(e, full)) return full; }
        const same = x.parentElement ? [...x.parentElement.children].filter((y) => y.tagName === x.tagName) : [x];
        steps.unshift(same.length > 1 ? tag + ':nth-of-type(' + (same.indexOf(x) + 1) + ')' : tag);
      }
      return steps.join(' > ');
    };
    const KIND = { banner: 'header', navigation: 'nav', main: 'main', complementary: 'aside', contentinfo: 'footer', form: 'form', search: 'search', dialog: 'dialog', alertdialog: 'dialog',
      table: 'table', grid: 'table', treegrid: 'table', article: 'article', region: 'section', tablist: 'tabs', toolbar: 'toolbar', menu: 'menu', listbox: 'list box', tree: 'tree', alert: 'alert' };
    const media = { IFRAME: 'frame', VIDEO: 'video', AUDIO: 'audio', CANVAS: 'canvas', EMBED: 'embed', OBJECT: 'embed' };
    const kids = (e) => [...(e.shadowRoot ? e.shadowRoot.children : []), ...e.children].filter((c) => !/^(SCRIPT|STYLE|TEMPLATE|NOSCRIPT|LINK|META|HEAD)$/.test(c.tagName));
    const what = (e) => {
      const n = [], q = (s) => [...e.querySelectorAll(s)].filter(show).length;
      const add = (k, one) => k && n.push(k + ' ' + one + (k > 1 ? (one.endsWith('x') ? 'es' : 's') : ''));
      add(q('a[href], [role=link]'), 'link'); add(q('button, [role=button], input[type=submit]'), 'button');
      add(q('input:not([type=hidden]):not([type=submit]):not([type=button]), select, textarea, [contenteditable=true], [role=textbox], [role=combobox]'), 'field');
      const w = (e.innerText || '').split(/\s+/).filter(Boolean).length; if (w > 20) n.push(w + ' words');
      return n;
    };
    const rows = []; let more = 0;
    const emit = (e, kind, label, depth, notes = [], sel = true) => {
      if (rows.length >= limit) { more++; return; }
      const st = getComputedStyle(e), b = box(e);
      if (st.position === 'fixed' || st.position === 'sticky') {
        const r = e.getBoundingClientRect(), over = Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
        notes = [...notes, st.position === 'fixed' && over > 0.5 * innerWidth * innerHeight && st.pointerEvents !== 'none' ? 'COVERS THE PAGE' : st.position];
      }
      if (/(auto|scroll)/.test(st.overflowY) && e.scrollHeight > e.clientHeight + 20 && e !== document.body) notes = [...notes, 'scrolls: ' + e.scrollHeight + ' tall'];
      const d = { kind, label: clip(label, 70), box: b, depth, notes }; if (sel) d.css = css(e);
      rows.push(d);
    };
    const own = (e) => clip(e.getAttribute('aria-label') || (e.getAttribute('aria-labelledby') ? T.name(e) : '') || e.querySelector('h1, h2, h3, h4, legend, caption')?.innerText || '', 70);
    const visit = (e, depth) => {
      if (!show(e)) { if (getComputedStyle(e).display === 'contents') kids(e).forEach((c) => visit(c, depth)); return; }
      const tag = e.tagName, role = T.role(e), r = e.getBoundingClientRect();
      if (/^H[1-6]$/.test(tag) || role === 'heading') { emit(e, '#'.repeat(+(tag[1] || e.getAttribute('aria-level') || 2) || 2), e.innerText, depth, [], false); return; }
      if (media[tag]) { emit(e, media[tag], e.title || e.getAttribute('aria-label') || (e.src || '').slice(0, 60), depth, tag === 'VIDEO' ? [e.paused ? 'paused' : 'playing'] : []); return; }
      if (tag === 'IMG' || tag === 'svg' || tag === 'PICTURE') { if (r.width >= 160 && r.height >= 90) emit(e, 'picture', e.alt || e.getAttribute('aria-label') || '', depth); return; }
      if (tag === 'svg') return;
      const inner = kids(e).filter(show);
      let kind = KIND[role];
      if ((kind === 'header' || kind === 'footer') && e.closest('article, li')) kind = null;
      if (kind === 'table') {
        const trs = [...e.querySelectorAll('tr, [role=row]')], head = trs[0] ? [...trs[0].children].map((c) => clip(c.innerText, 20)).filter(Boolean).slice(0, 8).join(' | ') : '';
        // A table that only lays out the page is not one.
        if (trs.length > 1 && !e.querySelector('table')) { emit(e, 'table', own(e), depth, [trs.length + ' rows', ...(head ? ['columns: ' + head] : [])]); return; }
        kind = null;
      }
      // Four or more alike in a row: a list, with its first two items for what they look like.
      // Runs of inline links in a paragraph are not one, nor is a frame whose one part holds the rest.
      const by = (key) => { const m = {}; for (const c of inner) (m[key(c)] ||= []).push(c); return Object.values(m).sort((x, y) => y.length - x.length)[0] || []; };
      let group = by((c) => c.tagName + '.' + (c.classList[0] || '') + '.' + (c.getAttribute('role') || ''));
      if (group.length < inner.length * 0.6) group = by((c) => c.tagName);
      const size = (c) => c.getBoundingClientRect().height, whole = group.reduce((n, c) => n + size(c), 0);
      if (group.length < 4 || (tag === 'P' && getComputedStyle(group[0]).display === 'inline') || (e.closest('p') && getComputedStyle(group[0]).display === 'inline')
        || group.every((c) => /^(A|SUP|SUB|CODE|EM|I|B|STRONG)$/.test(c.tagName) && getComputedStyle(c).display === 'inline' && c.parentElement.innerText.length > 1.5 * group.reduce((n, x) => n + x.innerText.length, 0))
        || group.some((c) => size(c) > 0.7 * whole && size(c) > 300)) group = [];
      if (group.length >= 4 && !/^(P|H\d|BR|SPAN|HR|PRE|SECTION)$/.test(group[0].tagName) && group.length >= inner.length * 0.6 && !group.slice(0, 4).every((c) => c.querySelector('h1, main') || (c.innerText || '').length > 4000)) {
        emit(e, kind || 'list', own(e), depth, [group.length + ' × ' + group[0].tagName.toLowerCase() + ([...group[0].classList].filter(tidy)[0] ? '.' + [...group[0].classList].filter(tidy)[0] : ''),
          'first: ' + (clip(group[0].innerText, 50) || '(no text)'), 'then: ' + (clip(group[1].innerText, 50) || '(no text)')]);
        for (const c of inner) if (!group.includes(c)) visit(c, depth + 1);
        return;
      }
      let deeper = depth;
      const fixed = getComputedStyle(e).position === 'fixed';
      if (kind) { emit(e, kind, own(e), depth, what(e)); deeper++; }
      else if (fixed && r.width * r.height > 2000) { emit(e, 'floating', own(e), depth, what(e)); deeper++; }
      // Tall parts side by side: columns.
      const tall = inner.filter((c) => { const b = c.getBoundingClientRect(); return b.width >= 120 && b.height >= 240 && !KIND[T.role(c)]; });
      const beside = tall.length > 1 && tall.length < 6 && tall.every((c, i) => !i || c.getBoundingClientRect().left >= tall[i - 1].getBoundingClientRect().right - 2);
      for (const c of inner) {
        if (beside && tall.includes(c)) { emit(c, 'column', own(c), deeper, what(c)); kids(c).forEach((x) => visit(x, deeper + 1)); }
        else visit(c, deeper);
      }
    };
    if (within) visit(T.one(within, ''), 0); else kids(document.body || document.documentElement).forEach((e) => visit(e, 0));
    const d = document.documentElement;
    const head = clip(document.title, 90) + '\nwindow ' + innerWidth + '×' + innerHeight + ', page ' + d.scrollWidth + '×' + d.scrollHeight + ', scrolled to ' + Math.round(scrollX) + ',' + Math.round(scrollY) + '; boxes are x,y width×height in the window';
    return { head, rows, more };
    """#

    // MARK: code

    struct Source { var name: String, kind: String, text: String?, url: String? }

    /// `code`: the page's sources, numbered; `code PATTERN`: where it occurs in them, with the code
    /// around it; `code --source N`: one whole.
    static func code(_ t: Tab, _ a: Args) async throws -> Reply {
        let kinds = ["html", "script", "style", "data"]
        let only = a.options["only"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.map { $0 == "scripts" ? "script" : $0 == "styles" ? "style" : $0 } }
        if let bad = only?.first(where: { !kinds.contains($0) }) { throw CoreError("--only takes html, scripts, styles or data (comma-separated), not \(bad)") }
        let f = try await Drive.frame(t, a)
        // Only what is asked for is fetched: one source, or the kinds named.
        let one = a.options["source"].flatMap(Int.init) ?? 0
        let raw = try await Drive.call(t, Live.secretFieldJS + pageHTMLJS + sourcesJS, ["one": one, "kinds": only ?? kinds], frame: f?.info) as? [[String: Any]] ?? []
        var all = raw.map { Source(name: $0["name"] as? String ?? "", kind: $0["kind"] as? String ?? "", text: $0["text"] as? String, url: $0["url"] as? String) }
        // What the page could not read itself (another site's file): fetched without cookies.
        await withTaskGroup(of: (Int, String?).self) { group in
            for (i, s) in all.enumerated() where s.text == nil && (one > 0 ? i == one - 1 : only?.contains(s.kind) ?? true) {
                guard let u = s.url.flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme ?? "") else { continue }
                group.addTask {
                    guard let (d, r) = try? await URLSession.plain.data(for: URLRequest(url: u, timeoutInterval: 8)), (r as? HTTPURLResponse)?.statusCode == 200 else { return (i, nil) }
                    return (i, String(decoding: d, as: UTF8.self))
                }
            }
            for await (i, text) in group { all[i].text = text }
        }
        if let s = a.options["source"] {
            guard let n = Int(s), all.indices.contains(n - 1) else { throw CoreError("code --source takes a number from `\(Brand.cli) code` (1–\(all.count))") }
            guard let text = all[n - 1].text else { throw CoreError("could not fetch \(all[n - 1].name)") }
            return .text(text)
        }
        let numbered = all.enumerated().filter { only?.contains($0.element.kind) ?? true }
        guard let want = a.positional.isEmpty ? nil : a.positional.joined(separator: " ") else {
            let lines = numbered.map { i, s in "\(i + 1). \(s.kind)  \(s.text.map { size($0.utf8.count) } ?? "not fetched")  \(s.name)" }
            return Reply(numbered.map { ["n": $0.offset + 1, "kind": $0.element.kind, "name": $0.element.name, "chars": $0.element.text?.count ?? -1] as [String: Any] },
                         lines.joined(separator: "\n") + "\n(`\(Brand.cli) code PATTERN` searches them; `code --source N` prints one)")
        }
        let limit = a.int("limit", 20), around = a.int("context", 90)
        let r = await Task.detached { search(numbered.map { ($0.offset + 1, $0.element) }, want, limit: limit, around: around) }.value
        let missed = numbered.filter { $0.element.text == nil }.count
        var text = try r.get().lines.joined(separator: "\n")
        let total = try r.get().total
        text = total == 0 ? "Nothing in the page's code matches \(want)." : text + "\n(\(total) match\(total == 1 ? "" : "es")" + (try r.get().json.count < total ? "; the first \(try r.get().json.count) shown, at most 5 a source: --limit N, --only, or `code --source N`)" : ")")
        if missed > 0 { text += "\n(\(missed) source\(missed == 1 ? "" : "s") could not be fetched)" }
        return Reply(["total": total, "matches": try r.get().json], text)
    }

    nonisolated static func size(_ n: Int) -> String { n >= 1024 ? "\(n / 1024) KB" : "\(n) B" }

    /// PATTERN is words (any case) or `/a regular expression/i`.
    nonisolated static func search(_ all: [(Int, Source)], _ want: String, limit: Int, around: Int) -> Result<(lines: [String], json: [[String: Any]], total: Int), Error> {
        var pattern = NSRegularExpression.escapedPattern(for: want), opts: NSRegularExpression.Options = [.caseInsensitive]
        if want.count > 2, want.hasPrefix("/"), let end = want.lastIndex(of: "/"), end > want.startIndex, want[want.index(after: end)...].allSatisfy({ "gimsu".contains($0) }) {
            pattern = String(want[want.index(after: want.startIndex)..<end])
            opts = want[end...].contains("i") ? [.caseInsensitive] : []
        }
        let re: NSRegularExpression
        do { re = try NSRegularExpression(pattern: pattern, options: opts) } catch { return .failure(CoreError("not a pattern: \(want)")) }
        var lines: [String] = [], json: [[String: Any]] = [], total = 0
        for (n, s) in all {
            guard let text = s.text else { continue }
            let ns = text as NSString
            var here = 0
            re.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                guard let m else { return }
                total += 1; here += 1
                guard here <= 5, json.count < limit else { return }
                if here == 1 { lines.append("\(n). \(s.name)") }
                let from = max(0, m.range.location - around), to = min(ns.length, NSMaxRange(m.range) + around)
                let bit = ns.substring(with: NSRange(location: from, length: min(to - from, 2 * around + 400))).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                lines.append("   @\(m.range.location)  \(from > 0 ? "…" : "")\(bit)\(to < ns.length ? "…" : "")")
                json.append(["n": n, "source": s.name, "at": m.range.location, "code": bit])
            }
        }
        return .success((lines, json, total))
    }

    /// Every source of the page: its HTML (scripts and styles apart), inline scripts, styles and
    /// embedded data, and its files, read from the cache where the page may read them.
    static let sourcesJS = #"""

    const out = [], files = [];
    const page = pageHTML().replace(/(<script\b[^>]*>)[\s\S]*?(<\/script>)/gi, '$1$2').replace(/(<style\b[^>]*>)[\s\S]*?(<\/style>)/gi, '$1$2');
    out.push({ name: 'page HTML', kind: 'html', text: page });
    let n = 0;
    for (const s of document.scripts) {
      if (s.src) { files.push({ name: s.src, kind: 'script', url: s.src }); continue; }
      if (!s.textContent.trim()) continue;
      const data = /json/.test(s.type);
      let keys = ''; if (data) { try { const v = JSON.parse(s.textContent); keys = ': ' + Object.keys(Array.isArray(v) ? v[0] || {} : v).slice(0, 10).join(', '); } catch (e) {} }
      out.push({ name: (data ? 'data ' : 'inline script ') + (++n) + (s.id ? ' #' + s.id : '') + (s.type && s.type !== 'text/javascript' ? ' (' + s.type + ')' : '') + keys, kind: data ? 'data' : 'script', text: s.textContent });
    }
    const known = new Set(files.map((f) => f.url));
    for (const l of document.querySelectorAll('link[rel=modulepreload][href], link[rel=preload][as=script][href]')) if (!known.has(l.href)) { known.add(l.href); files.push({ name: l.href, kind: 'script', url: l.href }); }
    // Scripts the page loaded and then removed, or imported.
    for (const r of performance.getEntriesByType('resource')) if (!known.has(r.name) && /\.m?js(\?|$)/.test(r.name)) { known.add(r.name); files.push({ name: r.name, kind: 'script', url: r.name }); }
    n = 0;
    for (const s of document.querySelectorAll('style')) if (s.textContent.trim()) out.push({ name: 'inline style ' + (++n), kind: 'style', text: s.textContent });
    for (const l of document.querySelectorAll('link[rel~=stylesheet][href]')) files.push({ name: l.href, kind: 'style', url: l.href });
    await Promise.all(files.map(async (f, i) => {
      if (one ? out.length + i + 1 !== one : !kinds.includes(f.kind)) return;
      if (new URL(f.url, location.href).origin !== location.origin) return;
      try { const r = await fetch(f.url, { cache: 'force-cache', signal: AbortSignal.timeout(5000) }); if (r.ok) f.text = await r.text(); } catch (e) {}
    }));
    return [...out, ...files];
    """#
}
