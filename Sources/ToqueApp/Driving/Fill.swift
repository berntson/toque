import Foundation
import BrowserCore
import WebKit

// `toque fill LABEL=VALUE… [--file PATH] [--frame N]`: a whole form in one call. A label may be a
// snapshot number (exact); otherwise it is matched to a field by what a person would read (its <label>, aria label, legend, placeholder),
// then its name or id: exact first, then the closest. Text, dates, drop-downs, checkboxes and radio
// choices are filled; nothing is submitted. Password fields are never filled (the user's key and
// Touch ID only). The reply says what was filled, what found no field, and which required fields
// are still empty. A custom drop-down (a div with role=combobox, a read-only date input, as React
// libraries make them) cannot take a value from script: it is clicked open with a real click, its
// option is clicked (a date picker's month turned until the day shows), or, failing that, the value
// is typed into its search box and Return pressed (`pick`).

enum Fill {
    /// LABEL=VALUE words, then the pairs in a JSON file ({"Label": "value"} or [{"label", "value"}]).
    static func pairs(_ a: Args) throws -> [[String]] {
        var out: [[String]] = []
        for word in a.positional {
            guard let eq = word.firstIndex(of: "=") else { throw CoreError("fill takes LABEL=VALUE pairs; \(word) has no =") }
            out.append([String(word[..<eq]).trimmingCharacters(in: .whitespaces), String(word[word.index(after: eq)...])])
        }
        if let path = a.options["file"] {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
            if let d = obj as? [String: Any] {
                out += d.map { [$0.key, "\($0.value)"] }
            } else if let list = obj as? [[String: Any]] {
                out += list.compactMap { e in (e["label"] as? String).map { [$0, "\(e["value"] ?? "")"] } }
            } else { throw CoreError("--file: a JSON object of label: value, or a list of {label, value}") }
        }
        guard !out.isEmpty else { throw CoreError("fill LABEL=VALUE… [--file PATH] [--frame N]") }
        return out
    }

    static func run(_ t: Tab, _ a: Args) async throws -> Reply {
        let pairs = try pairs(a)
        let f = try await Drive.frame(t, a)
        var r = try await Drive.call(t, js, ["pairs": pairs], frame: f?.info) as? [String: Any] ?? [:]
        var filled = r["filled"] as? [[String: Any]] ?? []
        var problems = r["problems"] as? [[String: Any]] ?? []
        for c in r["custom"] as? [[String: Any]] ?? [] {
            do {
                filled.append(["label": c["label"] ?? "", "field": c["field"] ?? "", "value": try await pick(t, f, c)])
            } catch {
                problems.append(["label": c["label"] ?? "", "why": "\(error)"])
            }
        }
        r["filled"] = filled
        r["problems"] = problems
        var lines: [String] = []
        for d in filled {
            lines.append("filled  \(d["label"] ?? "") → \(d["field"] ?? ""): \(d["value"] ?? "")")
        }
        for d in problems {
            lines.append("not filled  \(d["label"] ?? ""): \(d["why"] ?? "")")
        }
        for l in r["unmatched"] as? [String] ?? [] { lines.append("no field  \(l)") }
        let required = r["required"] as? [String] ?? []
        if !required.isEmpty { lines.append("still empty and required: " + required.joined(separator: "; ")) }
        if let n = r["emptyOther"] as? Int, n > 0 { lines.append("\(n) other field\(n == 1 ? "" : "s") left empty") }
        return Reply(r, lines.joined(separator: "\n"))
    }

    /// A custom drop-down or date picker (`window.__toqueFill[i]`, kept by `js`): click it open,
    /// then click the option that matches; a date picker's month is turned until the day shows; a
    /// search box gets the value typed and the option clicked, or Return. Real clicks and keys, so
    /// the page's own handlers run. Returns what the field shows afterwards.
    @MainActor static func pick(_ t: Tab, _ f: Drive.Frame?, _ c: [String: Any]) async throws -> String {
        let i = c["i"] as? Int ?? 0
        let value = "\(c["value"] ?? "")"
        let all = f == nil ? [] : try await Drive.frames(t)
        func at(_ expr: String, _ args: [String: Any] = [:]) async throws -> CGPoint? {
            guard let p = try await Drive.call(t, Locate.library + "\nconst e = \(expr); return e ? __toque.centre(e) : null;",
                                               args.merging(["i": i, "value": value]) { a, _ in a }, frame: f?.info) as? [NSNumber], p.count == 2 else { return nil }
            var o = CGPoint.zero
            if let f { o = try await Drive.offset(t, f, in: all) }
            return CGPoint(x: o.x + p[0].doubleValue, y: o.y + p[1].doubleValue)
        }
        var m = await Live.mark(t, Args([]), see: false)
        /// The drop-down has reacted to the click or key just sent; then ready for the next one.
        func settle() async { await Live.react(t, since: m); m = await Live.mark(t, Args([]), see: false) }
        guard let p = try await at("window.__toqueFill[i]") else { throw CoreError("the field went away") }
        // Already open (aria-expanded): a click would close it.
        if try await Drive.call(t, "return window.__toqueFill[i].getAttribute('aria-expanded') === 'true'", ["i": i], frame: f?.info) as? Bool != true {
            Live.nativeClick(t, p)
            await settle()
        }
        var typed = false
        for _ in 0..<30 {
            if let q = try await at("window.__toqueOption(value)") {
                Live.nativeClick(t, q)
                await settle()
                return try await Drive.call(t, "return window.__toqueShows(window.__toqueFill[i])", ["i": i], frame: f?.info) as? String ?? value
            }
            // A date picker showing another month: turn it toward the date.
            if let q = try await at("window.__toqueTurn(value)") { Live.nativeClick(t, q); await settle(); continue }
            // A search box (the field's own, or one the pop-up focused): type the value once.
            if !typed, try await Drive.call(t, "return window.__toqueSearch(window.__toqueFill[i], value)", ["i": i, "value": value], frame: f?.info) as? Bool == true {
                typed = true
                await settle()
                continue
            }
            break
        }
        if typed {
            try Drive.key(t, "Enter")
            await settle()
            return try await Drive.call(t, "return window.__toqueShows(window.__toqueFill[i])", ["i": i], frame: f?.info) as? String ?? value
        }
        let opts = try await Drive.call(t, "return window.__toqueOptions()", frame: f?.info) as? [String] ?? []
        throw CoreError("opened it, but no option " + value + (opts.isEmpty ? " (nothing opened)" : "; options: " + opts.prefix(20).joined(separator: ", ")))
    }

    static let js = #"""
    const norm = (s) => (s || '').replace(/\s+/g, ' ').replace(/[\s*:：?]+$/, '').replace(/^[\s*]+/, '').trim().toLowerCase();
    const shown = (e) => { const r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
    // A label's own words, without the text of the controls inside it (a select's options).
    const textOf = (el) => { if (!el) return ''; const c = el.cloneNode(true); c.querySelectorAll('input, select, textarea, button, option').forEach((x) => x.remove()); return c.textContent; };
    const byIds = (ids) => (ids || '').split(/\s+/).map((id) => textOf(document.getElementById(id))).join(' ');
    const question = (e) => {
      const fs = e.closest('fieldset'); if (fs && fs.querySelector('legend')) return textOf(fs.querySelector('legend'));
      const g = e.closest('[role=radiogroup], [role=group]');
      if (g) return g.getAttribute('aria-label') || byIds(g.getAttribute('aria-labelledby'));
      return '';
    };
    const ownNames = (e) => {
      const out = [];
      if (e.labels) for (const l of e.labels) out.push(textOf(l));
      out.push(byIds(e.getAttribute('aria-labelledby')), e.getAttribute('aria-label'), e.placeholder, e.title);
      // Text just before the field: a table cell, a sibling, a parent's first words.
      const cell = e.closest('td, th'); if (cell && cell.previousElementSibling) out.push(textOf(cell.previousElementSibling));
      let p = e.previousElementSibling; if (p && !/^(INPUT|SELECT|TEXTAREA)$/.test(p.tagName)) out.push(textOf(p));
      return out.map(norm).filter((s) => s && s.length < 200);
    };
    const idNames = (e) => [e.name, e.id].map((s) => norm((s || '').replace(/[_\-\[\].]+/g, ' ')).trim()).filter(Boolean);
    const describe = (e) => (e.tagName === 'SELECT' ? 'menu' : e.type === 'checkbox' ? 'checkbox' : e.type === 'radio' ? 'choice' : e.tagName === 'TEXTAREA' ? 'text box' : (e.type || e.getAttribute('role') || 'field'))
      + ' "' + (ownNames(e)[0] || question(e) || idNames(e)[0] || '?') + '"';

    // Every field, inside open shadow roots (web components) too.
    const deep = (root, sel, acc = []) => { for (const e of root.querySelectorAll('*')) { if (e.matches(sel)) acc.push(e); if (e.shadowRoot) deep(e.shadowRoot, sel, acc); } return acc; };
    const all = deep(document, 'input, select, textarea, [contenteditable=""], [contenteditable=true]')
      .filter((e) => !['hidden', 'submit', 'button', 'reset', 'image', 'file'].includes(e.type) && !e.disabled && !e.readOnly && shown(e))
      // Custom drop-downs: no value to set, so `pick` clicks them.
      .concat(deep(document, '[role=combobox], [aria-haspopup=listbox], [aria-haspopup=dialog], [aria-haspopup=grid]')
        .filter((e) => !/^(INPUT|SELECT|TEXTAREA|BUTTON|A)$/.test(e.tagName) && e.getAttribute('aria-disabled') !== 'true' && shown(e)));
    // A field that takes a value from script; anything else is clicked (`pick`).
    const fillable = (e) => e.isContentEditable || e.tagName === 'SELECT' || ['checkbox', 'radio'].includes(e.type)
      || (/^(INPUT|TEXTAREA)$/.test(e.tagName) && !e.readOnly && !e.disabled);
    const editable = (e) => e && (e.isContentEditable || (/^(INPUT|TEXTAREA)$/.test(e.tagName) && !e.readOnly && !e.disabled && !['checkbox', 'radio', 'button', 'submit'].includes(e.type)));
    // For `pick`, in this (Claude's) script world: the fields, and helpers it calls between clicks.
    window.__toqueFill = [];
    const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
    const asDate = (v) => {
      v = String(v).trim();
      let m = v.match(/^(\d{4})-(\d{1,2})-(\d{1,2})$/); if (m) return new Date(+m[1], +m[2] - 1, +m[3]);
      m = v.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/); if (m) return new Date(+m[3], +m[1] - 1, +m[2]);
      if (!/[a-z]/i.test(v) || !/\d{4}/.test(v)) return null;
      const d = new Date(v); return isNaN(d) ? null : d;
    };
    const dateWords = (d) => {
      const M = MONTHS[d.getMonth()], Mo = M.slice(0, 3), D = d.getDate(), Y = d.getFullYear(), p = (n) => String(n).padStart(2, '0');
      return [`${M} ${D}, ${Y}`, `${M} ${D} ${Y}`, `${D} ${M} ${Y}`, `${Mo} ${D}, ${Y}`, `${D} ${Mo} ${Y}`, `${Y}-${p(d.getMonth() + 1)}-${p(D)}`,
              `${p(d.getMonth() + 1)}/${p(D)}/${Y}`, `${d.getMonth() + 1}/${D}/${Y}`];
    };
    const OPTS = '[role=option], [role=gridcell], [role=menuitem], [role=menuitemradio], [role=menuitemcheckbox], [role=treeitem], [role=listbox] li, [role=grid] button, [role=grid] td';
    const optionText = (o) => [o.getAttribute('aria-label'), o.getAttribute('title'), o.getAttribute('data-value'), o.getAttribute('data-date'), o.textContent];
    const options = () => deep(document, OPTS).filter((o) => shown(o) && o.getAttribute('aria-disabled') !== 'true' && !o.disabled);
    window.__toqueOptions = () => [...new Set(options().map((o) => (o.getAttribute('aria-label') || o.textContent || '').replace(/\s+/g, ' ').trim()).filter(Boolean))];
    window.__toqueOption = (v) => {
      const os = options(), d = asDate(v);
      if (d) {
        const words = dateWords(d).map(norm);
        return os.find((o) => optionText(o).some((x) => x && words.some((w) => { const s = norm(x), i = s.indexOf(w); return i >= 0 && !/\d/.test(s[i - 1] || '') && !/\d/.test(s[i + w.length] || ''); }))) || null;
      }
      const want = norm(v);
      return os.find((o) => optionText(o).some((x) => norm(x) === want))
          || os.find((o) => want.length >= 2 && optionText(o).some((x) => norm(x).startsWith(want)))
          || os.find((o) => want.length >= 3 && optionText(o).some((x) => norm(x).includes(want))) || null;
    };
    // A date picker's previous or next button, toward the wanted date (judged by the dates its days show).
    window.__toqueTurn = (v) => {
      const d = asDate(v); if (!d) return null;
      const days = options().filter((o) => asDate(o.getAttribute('aria-label') || o.getAttribute('data-date') || ''));
      if (!days.length) return null;
      const dates = days.map((o) => asDate(o.getAttribute('aria-label') || o.getAttribute('data-date')));
      const later = d > dates[dates.length - 1], earlier = d < dates[0];
      if (!later && !earlier) return null;
      const re = later ? /next/i : /prev/i;
      // The button nearest the days (the picker's own), never a form's "Next".
      for (let box = days[0].parentElement, k = 0; box && k < 6; box = box.parentElement, k++) {
        const b = [...box.querySelectorAll('button, [role=button]')].find((b) => shown(b) && re.test(b.getAttribute('aria-label') || b.getAttribute('title') || b.textContent));
        if (b) return b;
      }
      return null;
    };
    window.__toqueSearch = (field, v) => {
      const a = document.activeElement;
      const box = editable(a) ? a : editable(field) ? field : [...field.querySelectorAll('input, textarea, [contenteditable]')].find(editable);
      if (!box) return false;
      box.focus();
      if (typeof box.select === 'function') box.select(); else document.execCommand('selectAll');
      if (!document.execCommand('insertText', false, v)) { box.value = v; box.dispatchEvent(new Event('input', { bubbles: true })); }
      return true;
    };
    window.__toqueShows = (e) => (e.tagName === 'INPUT' ? e.value : (e.querySelector('input') || {}).value || e.textContent || '').replace(/\s+/g, ' ').trim();
    // Radio buttons count once per group, named by the group's question; their own labels are the options.
    const targets = [];
    const groups = new Map();
    for (const e of all) {
      if (e.type === 'radio') {
        const key = e.name || question(e) || Math.random();
        if (!groups.has(key)) { const g = { kind: 'radio', els: [], names: [norm(question(e))].filter(Boolean).concat(idNames(e)) }; groups.set(key, g); targets.push(g); }
        groups.get(key).els.push(e);
      } else {
        targets.push({ kind: 'one', el: e, names: ownNames(e), ids: idNames(e) });
      }
    }
    const score = (t, want) => {
      let best = 0;
      const check = (n, base) => {
        if (n === want) best = Math.max(best, base + 3);
        else if (want.length >= 3 && n.length >= 3 && (n.startsWith(want) || want.startsWith(n))) best = Math.max(best, base + 2);
        else if (want.length >= 3 && (n.includes(want) || (n.length >= 4 && want.includes(n)))) best = Math.max(best, base + 1);
      };
      for (const n of t.names) check(n, 3);
      for (const n of t.ids || []) check(n, 0);
      return best;
    };
    const setValue = (e, v) => {
      e.focus();
      const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, v);
      e.dispatchEvent(new Event('input', { bubbles: true }));
      e.dispatchEvent(new Event('change', { bubbles: true }));
      e.blur();
    };
    const yes = (v) => /^(y|yes|true|on|1|x|checked|tick|✓|✔)$/i.test(String(v).trim());
    const pickOption = (opts, v, textOfOpt) => {
      const want = norm(v);
      return opts.find((o) => norm(textOfOpt(o)) === want || norm(o.value) === want)
          || opts.find((o) => want.length >= 2 && norm(textOfOpt(o)).startsWith(want))
          || opts.find((o) => want.length >= 3 && norm(textOfOpt(o)).includes(want));
    };
    const isoDate = (v) => { if (/^\d{4}-\d{2}-\d{2}$/.test(v)) return v; const d = new Date(v); return isNaN(d) ? null : `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };

    const used = new Set(), filled = [], problems = [], unmatched = [], custom = [];
    for (const [label, value] of pairs) {
      let best = null;
      if (/^\d+$/.test(label.trim())) {
        // A snapshot number: that element exactly.
        const e = (window.__abrEls || [])[+label - 1];
        if (!e || !e.isConnected) { problems.push({ label, why: 'no element ' + label + ': run snapshot again' }); continue; }
        if (e.type === 'radio') {
          if (!e.checked) e.click();
          if (!e.checked && e.labels && e.labels[0]) e.labels[0].click();
          if (e.checked) filled.push({ label, field: describe(e), value: 'chosen' }); else problems.push({ label, why: 'clicked it, but it is not chosen' });
          continue;
        }
        // A radio, checkbox or switch drawn by the page (role=…, aria-checked): a click, then its
        // own state says whether it took; never the drop-down path (hopper#50).
        const r = e.getAttribute('role');
        if (r === 'radio' || r === 'checkbox' || r === 'switch' || r === 'menuitemradio' || r === 'menuitemcheckbox') {
          const on = () => e.getAttribute('aria-checked') === 'true';
          const want = r === 'radio' || r === 'menuitemradio' ? true : yes(value);
          if (on() !== want) e.click();
          // A page that redraws later (React) may not show the new state yet: say so, not "failed".
          const field = r + ' "' + (e.getAttribute('aria-label') || textOf(e).trim()).slice(0, 60) + '"';
          filled.push({ label, field, value: on() === want ? (want ? (r.includes('radio') ? 'chosen' : 'checked') : 'unchecked') : 'clicked (not shown as changed yet; snapshot to check)' });
          continue;
        }
        best = targets.find((t) => t.el === e) || { kind: 'one', el: e, names: [] };
      } else {
        const want = norm(label);
        let bestScore = 0;
        for (const t of targets) {
          if (used.has(t)) continue;
          const s = score(t, want);
          if (s > bestScore) { best = t; bestScore = s; }
        }
      }
      if (!best) { unmatched.push(label); continue; }
      used.add(best);
      if (best.kind === 'radio') {
        const o = pickOption(best.els, value, (r) => ownNames(r)[0] || r.value);
        if (!o) { problems.push({ label, why: 'no choice ' + value + '; choices: ' + best.els.map((r) => ownNames(r)[0] || r.value).join(', ') }); continue; }
        if (!o.checked) o.click();
        filled.push({ label, field: 'choice "' + (best.names[0] || '?') + '"', value: (o.labels && o.labels[0] ? textOf(o.labels[0]).trim() : '') || o.value });
        continue;
      }
      const e = best.el;
      if (!fillable(e)) { custom.push({ label, value, field: describe(e), i: window.__toqueFill.push(e) - 1 }); continue; }
      try {
        if (e.type === 'password') { problems.push({ label, why: 'a password field: yours to fill (the key, Touch ID)' }); continue; }
        if (e.tagName === 'SELECT') {
          const o = pickOption([...e.options], value, (o) => o.text);
          if (!o) { problems.push({ label, why: 'no option ' + value + '; options: ' + [...e.options].map((o) => o.text.trim()).filter(Boolean).slice(0, 30).join(', ') }); continue; }
          e.selectedIndex = o.index;   // not by value, which two options can share
          e.dispatchEvent(new Event('input', { bubbles: true }));
          e.dispatchEvent(new Event('change', { bubbles: true }));
          filled.push({ label, field: describe(e), value: o.text.trim() });
        } else if (e.type === 'checkbox') {
          if (e.checked !== yes(value)) e.click();
          filled.push({ label, field: describe(e), value: e.checked ? 'checked' : 'unchecked' });
        } else if (e.isContentEditable) {
          e.focus(); document.execCommand('selectAll'); document.execCommand('insertText', false, value);
          filled.push({ label, field: describe(e), value });
        } else {
          let v = String(value);
          if (e.type === 'date') { const d = isoDate(v); if (!d) { problems.push({ label, why: 'not a date: ' + v }); continue; } v = d; }
          setValue(e, v);
          if (e.value !== v && e.type !== 'number') { problems.push({ label, why: 'the page kept ' + JSON.stringify(e.value) + ' instead' }); continue; }
          filled.push({ label, field: describe(e), value: e.value });
        }
      } catch (err) { problems.push({ label, why: String(err.message || err) }); }
    }
    const empty = (e) => e.type === 'checkbox' ? false : e.type === 'radio' ? !document.querySelector('input[type=radio][name="' + CSS.escape(e.name) + '"]:checked') : !(e.value || e.textContent || '').trim();
    const leftover = targets.filter((t) => !used.has(t)).filter((t) => t.kind === 'radio' ? empty(t.els[0]) : empty(t.el) && t.el.type !== 'password');
    const isRequired = (t) => { const e = t.kind === 'radio' ? t.els[0] : t.el; return e.required || e.getAttribute('aria-required') === 'true'; };
    const nameOf = (t) => t.kind === 'radio' ? 'choice "' + (t.names[0] || '?') + '"' : describe(t.el);
    return { filled, problems, unmatched, custom, required: leftover.filter(isRequired).map(nameOf), emptyOther: leftover.filter((t) => !isRequired(t)).length };
    """#
}
