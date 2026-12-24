// Vendored from Work/Software/Themes/src — do not edit here; change it there and run `npm run sync`.
// Shared styles for the author's apps: the type, shape and density of the interface, as a theme
// (themes.ts) is its colours. Style and theme are chosen separately, so any style can wear any
// palette; each style names the palette it was drawn with, which it wears when no theme is chosen.
//
// A style has two halves:
// - metrics: fonts, sizes, radii, spacing and line weights, the same in light and dark;
// - surfaces: the colours a style derives from a palette (selection, sidebar, fields, stripes,
//   shadows), as a function of the variant's colours, so a style works with every theme and
//   contrast.ts can check every pair it draws (checkLook).
// Apps get both as custom properties (`--style-font-ui`, `--style-radius-m`, `--style-sel-bg`, …)
// beside the theme's `--theme-*` colours; `applyLook` sets both.
//
// A new style lists only what differs from Kanso's (BASE and baseSurfaces), as a theme lists only
// its palette. It needs no CSS of its own: parts and apps draw with the tokens.
//
// Vendored with themes.ts and contrast.ts (see AGENTS.md, `npm run sync`).

import { desktop, layered, mix, TEXT } from './contrast.js';
import { alpha, apply, findTheme, resolveAppearance, systemDark,                                                                                   } from './themes.js';

/** Type, shape and density: the same in light and dark. */
export const METRICS = [
  'fontUi', // controls, lists, labels
  'fontDisplay', // page and card titles
  'fontSerif', // reading text: names, titles of works, notes
  'fontMono',
  'text', // body size
  'textSm', // secondary text, table headers
  'textLg', // card and sheet titles
  'textXl', // page titles
  'leading', // body line height
  'displayWeight',
  'displayTracking',
  'strongWeight', // emphasis and the current breadcrumb
  'labelSize', // section labels ("MARKS", "Library")
  'labelWeight',
  'labelCase', // text-transform
  'labelTracking',
  'labelVariant', // font-variant-caps (small caps in Book)
  'nums', // font-variant-numeric for figures in tables
  'radiusS', // key caps, swatches, small bars
  'radiusM', // rows, menu items, buttons in a group
  'radiusL', // cards, popovers, sheets, the window
  'radiusControl', // fields, buttons, segmented controls, tags
  'space', // the spacing unit; paddings are multiples of it
  'rowH', // a row in a table or list
  'controlH', // a field or button
  'titlebarH',
  'hairline', // border width of rules and outlines
  'iconStroke',
  'sidebarFilter', // backdrop-filter behind a translucent sidebar
]         ;

/** Colours a style derives from the palette. Hex (`#rrggbbaa` when translucent) except shadows. */
export const SURFACES = [
  'line', // rules between rows and panes
  'barBg', // the title and tool bar
  'barEdge', // the rule under it
  'sidebarBg',
  'stripe', // alternate rows
  'hover',
  'fieldBg', // search and text fields, the track of a segmented control
  'fieldBorder',
  'buttonBg',
  'buttonBorder',
  'segOn', // the chosen segment
  'selBg', // the selected row of a focused table or list
  'selFg',
  'selMuted', // secondary text in a selected row
  'currentBg', // where you are: the sidebar item, the highlighted palette row
  'currentFg',
  'currentMuted', // secondary text in the current item
  'navIcon', // sidebar icons
  'shadowControl', // box-shadow of fields and buttons
  'shadowPopover', // box-shadow of palettes, menus and sheets
]         ;

                                              
                                                
                                                       
                                                         

                        
                      
                        
                                          
                         
                                                        
                          
                                                                   
                           
                            
                                                        
 

/** Fully transparent. */
export const NONE = '#00000000';
export { mix };

const UI = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", system-ui, sans-serif';
const IOWAN = '"Iowan Old Style", "Charter", "Palatino", Georgia, serif';
const SF_MONO = '"SF Mono", ui-monospace, Menlo, monospace';

/** Kanso's metrics, which every other style starts from. */
export const BASE          = {
  fontUi: UI, fontDisplay: IOWAN, fontSerif: IOWAN, fontMono: SF_MONO,
  text: '13.5px', textSm: '12px', textLg: '21px', textXl: '32px', leading: '1.45',
  displayWeight: '400', displayTracking: '0', strongWeight: '600',
  labelSize: '10.5px', labelWeight: '600', labelCase: 'uppercase', labelTracking: '0.14em', labelVariant: 'normal',
  nums: 'tabular-nums',
  radiusS: '4px', radiusM: '7px', radiusL: '12px', radiusControl: '8px',
  space: '4px', rowH: '28px', controlH: '30px', titlebarH: '52px',
  hairline: '1px', iconStroke: '1.6', sidebarFilter: 'none',
};

/** Kanso's surfaces: a whisper of ink for stripes and hover, the accent for selection. */
export function baseSurfaces(c        , appearance            )           {
  const dark = appearance === 'dark';
  return {
    line: c.faint, barBg: c.bg, barEdge: c.faint, sidebarBg: c.surface,
    stripe: alpha(c.text, dark ? 0.035 : 0.028), hover: alpha(c.text, dark ? 0.06 : 0.045),
    fieldBg: alpha(c.text, dark ? 0.06 : 0.045), fieldBorder: NONE,
    buttonBg: NONE, buttonBorder: c.border, segOn: c.raised,
    // As Finder: the selected row of a focused table is filled with the accent.
    selBg: c.accent, selFg: c.accentText, selMuted: c.accentText,
    currentBg: alpha(c.accent, dark ? 0.16 : 0.09), currentFg: c.text, currentMuted: c.muted, navIcon: c.muted,
    shadowControl: 'none', shadowPopover: `0 18px 50px ${c.shadow}`,
  };
}

/** A translucent `color` eased towards transparent until every `fg` keeps AA on it, on every ground. */
function ease(color        , fg          , grounds            )         {
  if (color.length !== 9) return color; // opaque: the check reports it if it fails
  for (let a = parseInt(color.slice(7), 16) / 255; a > 0.004; a -= 0.004) {
    const tint = alpha(color, a);
    if (grounds.every(g => fg.every(f => layered(f, [...g, tint]) >= TEXT))) return tint;
  }
  return NONE;
}

/**
 * A style asks for its tints ("5% ink for hover"); a palette with little room (muted text close to
 * the AA line on a dark popover, say) gets them a little fainter, so every style is AA on every theme.
 */
function fit(c        , s          , translucentSidebar         )           {
  const grounds = [[c.bg], [c.raised]];
  const side = [[c.bg, s.sidebarBg], ...(translucentSidebar ? [[desktop(c), s.sidebarBg]] : [])];
  const fieldBg = ease(s.fieldBg, [c.muted], [[c.bg, s.barBg], [c.raised]]);
  // A selection or the current item must stay visible: rather than fade it by more than half, give
  // its secondary text the primary colour, as macOS does in a selected row.
  let selBg = ease(s.selBg, [s.selFg, s.selMuted], grounds), selMuted = s.selMuted;
  if (opacity(selBg) < opacity(s.selBg) / 2) [selBg, selMuted] = [ease(s.selBg, [s.selFg], grounds), s.selFg];
  const where = [...grounds, ...side];
  let currentBg = ease(s.currentBg, [s.currentFg, s.currentMuted], where), currentMuted = s.currentMuted;
  if (opacity(currentBg) < opacity(s.currentBg) / 2) [currentBg, currentMuted] = [ease(s.currentBg, [s.currentFg], where), s.currentFg];
  return {
    ...s,
    stripe: ease(s.stripe, [c.muted], grounds),
    hover: ease(s.hover, [c.muted], [...grounds, [c.bg, s.sidebarBg]]),
    fieldBg,
    segOn: ease(s.segOn, [c.text], [[c.raised, fieldBg]]),
    selBg, selMuted, currentBg, currentMuted,
  };
}

const opacity = (color        ) => (color.length === 9 ? parseInt(color.slice(7), 16) / 255 : 1);

                                                                              

function style(id        , name        , palette        , about        , source        , metrics                  , changes          = () => ({}))        {
  const m = { ...BASE, ...metrics };
  return {
    id, name, palette, about, source, metrics: m,
    surfaces: (c, appearance) => fit(c, { ...baseSurfaces(c, appearance), ...changes(c, appearance === 'dark') }, m.sidebarFilter !== 'none'),
  };
}

const CHARTER = '"Charter", "Iowan Old Style", Georgia, serif';
const SF_DISPLAY = '-apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", system-ui, sans-serif';
const MONO = '"SF Mono", "JetBrains Mono", ui-monospace, Menlo, monospace';
const HELVETICA = '"Helvetica Neue", Helvetica, Arial, sans-serif';
const BOOK = '"Iowan Old Style", "Palatino", "Charter", Georgia, serif';

export const styles                   = [
  style('kanso', 'Kanso', 'kanso',
    'Paper and ink: Iowan for titles, quiet hairlines, a soft accent tint for where you are.',
    'other apps (Daniel Berntson); Iowan Old Style and SF are macOS system fonts',
    {}),

  style('claude', 'Claude', 'claude',
    'Warm and roomy: serif headings, pill-shaped controls, soft borders, grey selection and little shadow.',
    'In the spirit of the Claude desktop app; Charter stands in for its serif (Anthropic\'s typefaces are not licensed for this)',
    {
      fontDisplay: CHARTER, fontSerif: CHARTER,
      text: '14.5px', textSm: '12.5px', textLg: '22px', textXl: '30px', leading: '1.5',
      labelSize: '12px', labelWeight: '500', labelCase: 'none', labelTracking: '0',
      radiusS: '6px', radiusM: '10px', radiusL: '16px', radiusControl: '999px',
      space: '5px', rowH: '36px', controlH: '34px', titlebarH: '56px', iconStroke: '1.75',
    },
    (c, dark) => {
      const line = mix(c.border, c.bg, 0.75);
      return {
        line, barEdge: NONE, stripe: NONE, hover: alpha(c.text, dark ? 0.07 : 0.05),
        fieldBg: c.raised, fieldBorder: line, buttonBg: c.raised, buttonBorder: line,
        segOn: alpha(c.text, dark ? 0.12 : 0.08),
        selBg: alpha(c.text, dark ? 0.1 : 0.07), selFg: c.text, selMuted: c.muted,
        currentBg: alpha(c.text, dark ? 0.1 : 0.08),
        shadowControl: `0 1px 2px ${alpha(c.shadow, dark ? 0.3 : 0.08)}`, shadowPopover: `0 8px 28px ${c.shadow}`,
      };
    }),

  style('apple', 'Apple', 'apple',
    'Native macOS: SF Pro at 13 px, compact rows, a translucent sidebar, hairlines, rows filled with the accent.',
    'macOS Human Interface Guidelines; SF Pro, SF Mono and New York are macOS system fonts',
    {
      fontDisplay: SF_DISPLAY, fontSerif: 'ui-serif, "New York", "Iowan Old Style", Georgia, serif', fontMono: 'ui-monospace, "SF Mono", Menlo, monospace',
      text: '13px', textSm: '11px', textLg: '17px', textXl: '26px', leading: '1.38',
      displayWeight: '700', displayTracking: '-0.01em',
      labelSize: '11px', labelCase: 'none', labelTracking: '0',
      radiusS: '4px', radiusM: '6px', radiusL: '10px', radiusControl: '6px',
      rowH: '24px', controlH: '26px', hairline: '0.5px', iconStroke: '1.5', sidebarFilter: 'blur(24px) saturate(1.6)',
    },
    (c, dark) => ({
      line: c.border, barEdge: c.border, sidebarBg: alpha(c.surface, 0.8),
      stripe: alpha(c.text, dark ? 0.05 : 0.04), hover: alpha(c.text, dark ? 0.07 : 0.05),
      fieldBg: alpha(c.text, dark ? 0.1 : 0.06), buttonBg: c.raised, buttonBorder: NONE,
      currentBg: alpha(c.text, dark ? 0.12 : 0.1), navIcon: c.accent,
      shadowControl: `0 0.5px 1px ${alpha(c.shadow, dark ? 0.5 : 0.18)}, 0 0 0 0.5px ${alpha(c.text, 0.14)}`,
      shadowPopover: `0 10px 30px ${c.shadow}, 0 0 0 0.5px ${alpha(c.text, 0.16)}`,
    })),

  style('terminal', 'Terminal', 'gruvbox',
    'A text terminal: monospace throughout, square corners, ruled panes, dense rows and an inverted cursor line.',
    'Terminal programs (htop, lazygit); SF Mono and Menlo are macOS system fonts',
    {
      fontUi: MONO, fontDisplay: MONO, fontSerif: MONO, fontMono: MONO,
      text: '12.5px', textSm: '11.5px', textLg: '15px', textXl: '20px',
      displayWeight: '700', strongWeight: '700',
      labelSize: '11.5px', labelWeight: '700', labelCase: 'lowercase', labelTracking: '0',
      radiusS: '0px', radiusM: '0px', radiusL: '0px', radiusControl: '0px',
      rowH: '22px', controlH: '26px', titlebarH: '44px', iconStroke: '1.5',
    },
    (c, dark) => ({
      line: c.border, barBg: c.surface, barEdge: c.border, stripe: NONE, hover: alpha(c.accent, dark ? 0.16 : 0.1),
      fieldBg: c.bg, fieldBorder: c.border, segOn: alpha(c.accent, dark ? 0.25 : 0.16),
      selBg: c.text, selFg: c.bg, selMuted: c.bg,
      currentBg: alpha(c.accent, dark ? 0.2 : 0.14), navIcon: c.accent,
      shadowPopover: `0 0 0 1px ${c.border}`,
    })),

  style('swiss', 'Swiss', 'swiss',
    'The International Typographic Style: Helvetica, bold tight titles, square corners, black rules, one red.',
    'Swiss design (Müller-Brockmann, Vignelli); Helvetica Neue is a macOS system font',
    {
      fontUi: HELVETICA, fontDisplay: HELVETICA, fontSerif: HELVETICA,
      text: '13.5px', textSm: '11.5px', textLg: '22px', textXl: '40px', leading: '1.35',
      displayWeight: '700', displayTracking: '-0.02em', strongWeight: '700',
      labelSize: '11px', labelWeight: '700', labelTracking: '0.06em',
      radiusS: '0px', radiusM: '0px', radiusL: '0px', radiusControl: '0px', iconStroke: '2',
    },
    (c, dark) => ({
      line: c.border, barEdge: c.text, sidebarBg: c.bg, stripe: NONE, hover: alpha(c.text, dark ? 0.08 : 0.05),
      fieldBg: c.bg, fieldBorder: c.text, buttonBorder: c.text, segOn: alpha(c.text, dark ? 0.16 : 0.1),
      selBg: c.text, selFg: c.bg, selMuted: c.bg,
      currentBg: NONE, currentFg: c.accent, navIcon: c.text,
      shadowPopover: `0 0 0 1px ${c.text}`,
    })),

  style('book', 'Book', 'book',
    'A printed book: serif throughout, small capitals, old-style figures, fine rules and red rubrics.',
    'Book typography (Bringhurst); Iowan Old Style and Palatino are macOS system fonts',
    {
      fontUi: BOOK, fontDisplay: BOOK, fontSerif: BOOK,
      text: '14.5px', textSm: '12.5px', textLg: '22px', textXl: '34px', leading: '1.5',
      displayTracking: '0.01em',
      labelSize: '13.5px', labelWeight: '400', labelCase: 'lowercase', labelTracking: '0.08em', labelVariant: 'small-caps',
      nums: 'oldstyle-nums tabular-nums',
      radiusS: '2px', radiusM: '3px', radiusL: '4px', radiusControl: '3px', iconStroke: '1.3',
    },
    (c, dark) => ({
      line: c.border, barEdge: c.border, stripe: NONE, hover: alpha(c.accent, dark ? 0.1 : 0.06),
      fieldBg: alpha(c.text, dark ? 0.06 : 0.04), fieldBorder: c.faint, segOn: alpha(c.text, dark ? 0.12 : 0.08),
      selBg: alpha(c.accent, dark ? 0.2 : 0.12), selFg: c.text, selMuted: c.muted,
      // Where you are is a rubric: red ink, no fill.
      currentBg: NONE, currentFg: c.accent,
      shadowPopover: `0 6px 24px ${c.shadow}`,
    })),
];

export const DEFAULT_STYLE = 'kanso';

export function findStyle(id                           )        {
  return styles.find(s => s.id === id) ?? styles.find(s => s.id === DEFAULT_STYLE) ;
}

/** What the viewer chose. A missing theme means the style's own palette. */
                       
                        
                        
                                           
 

                               
               
               
                   
                     
 

export function resolveLook(look       = {}, dark = systemDark())               {
  const style = findStyle(look.style);
  const theme = findTheme(look.theme || style.palette);
  const variant = theme[resolveAppearance(look.appearance || 'system', dark)];
  return { style, theme, variant, surfaces: style.surfaces(variant.colors, variant.appearance) };
}

const kebab = (s        ) => s.replace(/[A-Z]/g, c => '-' + c.toLowerCase());

/** The style's tokens as custom properties: `--style-font-ui`, `--style-sel-bg`, … */
export function styleVars(r              , prefix = '--style-')                         {
  const out                         = {};
  for (const m of METRICS) out[prefix + kebab(m)] = r.style.metrics[m];
  for (const s of SURFACES) out[prefix + kebab(s)] = r.surfaces[s];
  return out;
}

/** Sets the theme's `--theme-*` and the style's `--style-*` on an element (by default the root). */
export function applyLook(look      , el              = document.documentElement, dark = systemDark())               {
  const r = resolveLook(look, dark);
  apply(r.variant, el);
  for (const [k, v] of Object.entries(styleVars(r))) el.style.setProperty(k, v);
  el.dataset.style = r.style.id;
  return r;
}
