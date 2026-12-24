// Vendored from Work/Software/Themes/src — do not edit here; change it there and run `npm run sync`.
// WCAG contrast for theme colours, and the checks every theme must pass. Ported from Logic
// Workbench's scripts/theme-contrast.ts (same maths: sRGB relative luminance, alpha composited over
// the background). Dependency-free; runs under Node (type stripping) and in a browser.

import { HUES, SYNTAX,                                       } from './themes.js';
                                                   

                                             
                                    

/** Parses `#rgb`, `#rrggbb`, `#rrggbbaa` and `rgb()/rgba()` (0–255 channels, 0–1 alpha). */
export function parse(color        )       {
  const v = color.trim();
  let m = v.match(/^#([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$/i);
  if (m) {
    let h = m[1] ;
    if (h.length === 3) h = [...h].map(c => c + c).join('');
    const n = (i        ) => parseInt(h.slice(i, i + 2), 16);
    return [n(0), n(2), n(4), h.length === 8 ? n(6) / 255 : 1];
  }
  m = v.match(/^rgba?\(([^)]+)\)$/);
  if (m) {
    const p = m[1] .split(/[ ,/]+/).filter(Boolean).map(Number);
    return [p[0] , p[1] , p[2] , p[3] ?? 1];
  }
  throw new Error(`unparsed colour ${color}`);
}

/** `top` composited over an opaque `base`. */
export function over(top        , base     )      {
  const t = parse(top);
  return [0, 1, 2].map(i => t[i]  * t[3] + base[i]  * (1 - t[3]))       ;
}

export function luminance(c     )         {
  const f = (x        ) => { x /= 255; return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(c[0]) + 0.7152 * f(c[1]) + 0.0722 * f(c[2]);
}

export function ratio(a     , b     )         {
  const x = luminance(a), y = luminance(b);
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}

/** Contrast of `fg` on `bg`, each composited over the variant's opaque background. */
export function contrast(fg        , bg        , ground = bg)         {
  const g = over(ground, [255, 255, 255]);
  const b = over(bg, g);
  return ratio(over(fg, b), b);
}

const toHex = (c     ) => '#' + c.map(x => Math.round(Math.max(0, Math.min(255, x))).toString(16).padStart(2, '0')).join('').toUpperCase();

/**
 * The colour nearest `fg` (mixed towards black or white, whichever moves away from `bg`) that
 * reaches `min` on `bg`: a suggestion when a theme fails, not used at run time.
 */
export function nudge(fg        , bg        , min        , ground = bg)         {
  const g = over(ground, [255, 255, 255]);
  const f = over(fg, g), b = over(bg, g);
  const towards      = luminance(b) > 0.18 ? [0, 0, 0] : [255, 255, 255];
  for (let t = 0; t <= 1; t += 0.01) {
    const c = f.map((x, i) => x + (towards[i]  - x) * t)       ;
    if (ratio(c, b) >= min) return toHex(c);
  }
  return toHex(towards);
}

                                                                                                                                

/** Text: WCAG AA for normal text. Marks: WCAG 1.4.11 for graphical objects and UI components. */
export const TEXT = 4.5;
export const MARK = 3;

/** Every pair an app draws, for one variant: [name, foreground, background, minimum]. */
export function pairs(c        )                                     {
  const out                                     = [];
  for (const ground of ['bg', 'surface', 'raised']         ) {
    for (const fg of ['text', 'muted', 'accent', 'link', 'error', 'warn', 'ok']         ) out.push([`${fg}/${ground}`, c[fg], c[ground], TEXT]);
  }
  out.push(['text/selection', c.text, c.selection, TEXT]);
  out.push(['accentText/accent', c.accentText, c.accent, TEXT]);
  out.push(['caret/bg', c.caret, c.bg, MARK]);
  for (const s of SYNTAX) out.push([`${s}/bg`, c[s], c.bg, TEXT]);
  out.push(['math/bg', c.math, c.bg, TEXT]);
  out.push(['ink/paper', c.ink, c.paper, TEXT]);
  for (const h of HUES) out.push([`${h}/bg`, c[h], c.bg, MARK]);
  return out;
}

export function check(theme       )            {
  const fails            = [];
  for (const variant of [theme.light, theme.dark]             ) {
    const c = variant.colors;
    for (const [pair, fg, bg, min] of pairs(c)) {
      const r = contrast(fg, bg, c.bg);
      if (r < min) fails.push({ theme: theme.id, variant: variant.appearance, pair, ratio: r, min, suggest: nudge(fg, bg, min, c.bg) });
    }
  }
  return fails;
}

// ── Styles (styles.ts): the pairs a style draws with its surfaces, on every theme ──

/** Contrast of `fg` on a stack of layers, bottom first, the bottom one over white. */
export function layered(fg        , layers          )         {
  const base = layers.reduce     ((b, l) => over(l, b), [255, 255, 255]);
  return ratio(over(fg, base), base);
}

/** `a` mixed into `b`, `t` of the way (CSS `color-mix(in srgb, a t, b)`), opaque. */
export function mix(a        , b        , t        )         {
  const x = parse(a), y = parse(b);
  return toHex([0, 1, 2].map(i => x[i]  * t + y[i]  * (1 - t))       );
}

/** What a translucent sidebar is checked over: the desktop, as an accent-tinted ground. */
export const desktop = (c        ) => mix(c.accent, c.bg, 0.3);

/** Every pair a style draws, for one variant: [name, foreground, layers bottom first, minimum]. */
export function lookPairs(style       , c        , s          )                                       {
  const side = [c.bg, s.sidebarBg];
  const bar = [c.bg, s.barBg];
  const out                                       = [
    ['selected row', s.selFg, [c.bg, s.selBg], TEXT],
    ['selected row, secondary text', s.selMuted, [c.bg, s.selBg], TEXT],
    ['selected row in a popover', s.selFg, [c.raised, s.selBg], TEXT],
    ['current item', s.currentFg, [c.bg, s.currentBg], TEXT],
    ['current item in a popover', s.currentFg, [c.raised, s.currentBg], TEXT],
    ['current item, secondary text', s.currentMuted, [c.bg, s.currentBg], TEXT],
    ['current item in a popover, secondary text', s.currentMuted, [c.raised, s.currentBg], TEXT],
    ['current item in the sidebar', s.currentFg, [...side, s.currentBg], TEXT],
    ['current item in the sidebar, secondary text', s.currentMuted, [...side, s.currentBg], TEXT],
    ['sidebar text', c.text, side, TEXT],
    ['sidebar secondary text', c.muted, side, TEXT],
    ['sidebar icons', s.navIcon, side, MARK],
    ['toolbar text', c.text, bar, TEXT],
    ['toolbar secondary text', c.muted, bar, TEXT],
    ['field placeholder', c.muted, [...bar, s.fieldBg], TEXT],
    ['field in a popover', c.muted, [c.raised, s.fieldBg], TEXT],
    ['chosen segment', c.text, [c.raised, s.fieldBg, s.segOn], TEXT],
    ['striped row, secondary text', c.muted, [c.bg, s.stripe], TEXT],
    ['hovered row, secondary text', c.muted, [c.bg, s.hover], TEXT],
    ['hovered row in a popover', c.muted, [c.raised, s.hover], TEXT],
    ['hovered sidebar item, secondary text', c.muted, [...side, s.hover], TEXT],
    ['button', c.text, [c.bg, s.buttonBg], TEXT],
  ];
  // A translucent sidebar shows what is behind the window: check it over an accent-tinted desktop too.
  if (style.metrics.sidebarFilter !== 'none') {
    const desk = [desktop(c), s.sidebarBg];
    out.push(['sidebar text over the desktop', c.text, desk, TEXT], ['sidebar secondary text over the desktop', c.muted, desk, TEXT],
      ['current item over the desktop', s.currentFg, [...desk, s.currentBg], TEXT], ['current item over the desktop, secondary text', s.currentMuted, [...desk, s.currentBg], TEXT], ['sidebar icons over the desktop', s.navIcon, desk, MARK]);
  }
  return out;
}

                                                                                                                                  

/** A style worn with a theme, in light and dark. */
export function checkLook(style       , theme       )                {
  const fails                = [];
  for (const variant of [theme.light, theme.dark]             ) {
    const c = variant.colors;
    for (const [pair, fg, layers, min] of lookPairs(style, c, style.surfaces(c, variant.appearance))) {
      const r = layered(fg, layers);
      if (r < min) fails.push({ style: style.id, theme: theme.id, variant: variant.appearance, pair, ratio: r, min });
    }
  }
  return fails;
}
