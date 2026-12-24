// Vendored from Work/Software/Themes/src — do not edit here; change it there and run `npm run sync`.
// Shared colour themes for the author's apps, VS Code style.
//
// A theme is a pair: a light and a dark variant of the same palette. An app follows the system
// appearance by default and shows the matching variant; the user can pick another theme, or force
// light or dark. Each variant sets every semantic token below, as `#rrggbb` (or `#rrggbbaa` for
// translucent ones). Apps map their own CSS variables onto the tokens (`cssVars`), so a theme
// change is only a change of custom properties.
//
// This file is the whole runtime: no imports, no dependencies. Apps vendor a copy (see AGENTS.md,
// `npm run sync`); src/contrast.ts checks every variant for WCAG AA (`npm run check`).

                                          
/** What the user chose: follow the system, or force one appearance. */
                                                         

/** Surfaces, text and interaction. */
export const BASE = [
  'bg', // the main ground: editor, page, list
  'surface', // sidebars, panels, title areas a step off the ground
  'raised', // popovers, menus, cards, dialogs
  'text',
  'muted', // secondary text (still AA on every ground)
  'faint', // hairlines, subtle fills, disabled marks (decorative, not for text)
  'border',
  'accent',
  'accentText', // text on an accent fill
  'selection', // selected text's background (translucent)
  'caret',
  'link',
  'error',
  'warn',
  'ok',
  'shadow', // drop shadows (translucent)
]         ;

/** Code: Typst, TypeScript, Lean… */
export const SYNTAX = ['keyword', 'function', 'string', 'number', 'constant', 'comment', 'punctuation']         ;

/** Previews: math ink in an editor, and the paper and ink of a page preview. */
export const PREVIEW = ['math', 'paper', 'ink']         ;

/** Named hues for categories (tags, calendars, record types): marks at least 3:1 on bg. */
export const HUES = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink', 'gray']         ;

export const TOKENS = [...BASE, ...SYNTAX, ...PREVIEW, ...HUES]         ;
                                            
                                                     

                          
                                  
                          
 

                        
                      
                        
                                                       
                          
                          
                         
 

                                                                                                                                                   
                                                      

/** `#rrggbb` with an alpha (0–1) appended. */
export const alpha = (hex        , a        ) => hex.slice(0, 7) + Math.round(a * 255).toString(16).padStart(2, '0').toUpperCase();

/** Fills in the tokens a palette leaves to convention. */
function variant(appearance            , d       )          {
  const dark = appearance === 'dark';
  const colors                        = {
    accentText: dark ? d.bg : '#FFFFFF',
    selection: alpha(d.accent, dark ? 0.28 : 0.18),
    caret: d.text,
    link: d.accent,
    error: d.red,
    warn: d.orange,
    ok: d.green,
    shadow: dark ? '#00000073' : '#1C1A1629',
    keyword: d.purple,
    function: d.blue,
    string: d.green,
    number: d.orange,
    constant: d.teal,
    comment: d.muted,
    punctuation: d.muted,
    math: d.accent,
    // Dark previews are the ground itself, so a preview beside the editor reads as one surface;
    // light previews are the page as printed.
    paper: dark ? d.bg : '#FFFFFF',
    ink: dark ? d.text : '#000000',
    ...d,
  };
  return { appearance, colors };
}

function pair(id        , name        , source        , light       , dark       )        {
  return { id, name, source, light: variant('light', light), dark: variant('dark', dark) };
}

// Hues marked "AA" were darkened (light) or lightened (dark) from the published palette until the
// pairs in contrast.ts pass; everything else is the palette's own value.
export const themes                   = [
  pair('kanso', 'Kanso', "Kanso's own paper and ink (Daniel Berntson)", {
    bg: '#FBFAF7', surface: '#F3F1EC', raised: '#FFFFFF', text: '#22211E', muted: '#6A665E', faint: '#E6E2DA', border: '#DDD8CE',
    accent: '#36569A', red: '#B3261E', orange: '#9A4A12', yellow: '#8A6400', green: '#3D6E2F', teal: '#1F6F6A', blue: '#2F5F95',
    purple: '#7A3E9D', pink: '#A0336B', gray: '#6A665E', warn: '#8A5A00', constant: '#7F6232',
  }, {
    bg: '#18181B', surface: '#1F1F23', raised: '#26262A', text: '#E9E6DF', muted: '#A39E94', faint: '#2C2B2E', border: '#36353B',
    accent: '#9BB6EE', red: '#F2867E', orange: '#EBA878', yellow: '#E0B060', green: '#A6CF8C', teal: '#7FCFC4', blue: '#8DB8EA',
    purple: '#D3A6F0', pink: '#EE9CC4', gray: '#A39E94', warn: '#E0B060', constant: '#D6BC8A',
  }),
  pair('github', 'GitHub', 'GitHub Primer colours (github-vscode-theme, MIT)', {
    bg: '#FFFFFF', surface: '#F6F8FA', raised: '#FFFFFF', text: '#1F2328', muted: '#59636E', faint: '#EFF2F5', border: '#D1D9E0',
    accent: '#0969DA', red: '#CF222E', orange: '#BC4C00', yellow: '#9A6700', green: '#1A7F37', teal: '#1B7C83', blue: '#0969DA',
    purple: '#8250DF', pink: '#BF3989', gray: '#59636E',
    keyword: '#CF222E', function: '#8250DF', string: '#0A3069', number: '#0550AE', constant: '#0550AE', math: '#0550AE',
  }, {
    bg: '#0D1117', surface: '#151B23', raised: '#1C232C', text: '#E6EDF3', muted: '#9198A1', faint: '#21262D', border: '#3D444D',
    accent: '#4493F8', red: '#FF7B72', orange: '#FFA657', yellow: '#D29922', green: '#3FB950', teal: '#39C5CF', blue: '#58A6FF',
    purple: '#D2A8FF', pink: '#FF9BCE', gray: '#9198A1',
    keyword: '#FF7B72', function: '#D2A8FF', string: '#A5D6FF', number: '#79C0FF', constant: '#79C0FF', math: '#79C0FF',
  }),
  pair('solarized', 'Solarized', 'Solarized by Ethan Schoonover (MIT); accents adjusted for AA, dark muted lightened so tints keep AA on raised', {
    bg: '#FDF6E3', surface: '#EEE8D5', raised: '#FFFBF0', text: '#3D4F55', muted: '#56676C', faint: '#EEE8D5', border: '#DDD6C1',
    accent: '#1A6AA0', red: '#BF2C29', orange: '#A9400F', yellow: '#8A6800', green: '#5A6E00', teal: '#1C7770', blue: '#1A6AA0',
    purple: '#585DB0', pink: '#B02D6F', gray: '#657B83',
  }, {
    bg: '#002B36', surface: '#073642', raised: '#0B3C49', text: '#B5C2C2', muted: '#9EADAF', faint: '#073642', border: '#174A56',
    accent: '#56A7E1', red: '#F47B77', orange: '#EB8354', yellow: '#C29A1A', green: '#9BAE1A', teal: '#3DB8AD', blue: '#56A7E1',
    purple: '#9195E0', pink: '#E8679F', gray: '#93A1A1',
  }),
  pair('gruvbox', 'Gruvbox', 'Gruvbox by Pavel Pertsev (MIT)', {
    bg: '#FBF1C7', surface: '#F2E5BC', raised: '#F9F5D7', text: '#3C3836', muted: '#5F564F', faint: '#EBDBB2', border: '#D5C4A1',
    accent: '#076678', red: '#9D0006', orange: '#AF3A03', yellow: '#B57614', green: '#6D680D', teal: '#427B58', blue: '#076678',
    purple: '#8F3F71', pink: '#A8506F', gray: '#7C6F64',
    warn: '#955704', keyword: '#9D0006', function: '#6C680C', string: '#6D680D', number: '#8F3F71', constant: '#8F3F71',
  }, {
    bg: '#282828', surface: '#32302F', raised: '#3C3836', text: '#EBDBB2', muted: '#BDAE93', faint: '#3C3836', border: '#504945',
    accent: '#88A99C', red: '#FB5440', orange: '#FE8019', yellow: '#FABD2F', green: '#B8BB26', teal: '#8EC07C', blue: '#88A99C',
    purple: '#D3869B', pink: '#E395AC', gray: '#A89984',
    error: '#FC7C6D', keyword: '#FB5440', function: '#FABD2F', string: '#B8BB26', number: '#D3869B', constant: '#D3869B',
  }),
  pair('nord', 'Nord', 'Nord by Arctic Ice Studio (MIT); the light variant is Snow Storm with darkened accents', {
    bg: '#ECEFF4', surface: '#E5E9F0', raised: '#F7F8FA', text: '#2E3440', muted: '#4C566A', faint: '#D8DEE9', border: '#D0D6E1',
    accent: '#3B6496', red: '#A23B45', orange: '#9A4F2C', yellow: '#7D5F14', green: '#4B6E36', teal: '#2C6B6A', blue: '#3B6496',
    purple: '#7D5175', pink: '#8F4A7F', gray: '#5C6578',
  }, {
    bg: '#2E3440', surface: '#3B4252', raised: '#434C5E', text: '#ECEFF4', muted: '#C0C8D6', faint: '#3B4252', border: '#4C566A',
    accent: '#8FC4D3', red: '#E1878F', orange: '#E0A385', yellow: '#EBCB8B', green: '#A3BE8C', teal: '#8FBCBB', blue: '#9DB6D2',
    purple: '#C9A8C2', pink: '#D7A6CE', gray: '#A3ADBF',
    error: '#EAABB1', warn: '#E5B197', ok: '#ABC496', keyword: '#9DB6D2', function: '#88C0D0', string: '#A3BE8C', number: '#C9A8C2', constant: '#EBCB8B',
  }),
  pair('tokyo-night', 'Tokyo Night', 'Tokyo Night by enkia (MIT): Day and Night', {
    bg: '#E1E2E7', surface: '#D6D7DE', raised: '#ECEDF1', text: '#2E4F9E', muted: '#4B5785', faint: '#C8CBD8', border: '#C4C8DA',
    accent: '#1E5BB3', red: '#B51D4D', orange: '#8F4A00', yellow: '#735930', green: '#47602E', teal: '#005C7B', blue: '#1E5BB3',
    purple: '#7039C0', pink: '#A8195F', gray: '#5D6488',
  }, {
    bg: '#1A1B26', surface: '#16161E', raised: '#24283B', text: '#C0CAF5', muted: '#9AA5CE', faint: '#292E42', border: '#3B4261',
    accent: '#7AA2F7', red: '#F7768E', orange: '#FF9E64', yellow: '#E0AF68', green: '#9ECE6A', teal: '#73DACA', blue: '#7AA2F7',
    purple: '#BB9AF7', pink: '#FF7AC6', gray: '#9AA5CE',
    constant: '#E0AF68', punctuation: '#89DDFF',
  }),
  pair('catppuccin', 'Catppuccin', 'Catppuccin Latte and Mocha (MIT)', {
    bg: '#EFF1F5', surface: '#E6E9EF', raised: '#FFFFFF', text: '#4C4F69', muted: '#5C5F77', faint: '#CCD0DA', border: '#BCC0CC',
    accent: '#1E5FE0', red: '#C80E36', orange: '#B2460A', yellow: '#8F5E13', green: '#2E7520', teal: '#11706F', blue: '#1E5FE0',
    purple: '#8839EF', pink: '#B5389A', gray: '#6C6F85',
  }, {
    bg: '#1E1E2E', surface: '#181825', raised: '#313244', text: '#CDD6F4', muted: '#A6ADC8', faint: '#313244', border: '#45475A',
    accent: '#89B4FA', red: '#F38BA8', orange: '#FAB387', yellow: '#F9E2AF', green: '#A6E3A1', teal: '#94E2D5', blue: '#89B4FA',
    purple: '#CBA6F7', pink: '#F5C2E7', gray: '#9399B2',
  }),
  pair('one', 'One', 'Atom One Light and One Dark (MIT)', {
    bg: '#FAFAFA', surface: '#F0F0F1', raised: '#FFFFFF', text: '#383A42', muted: '#5F626C', faint: '#E5E5E6', border: '#DBDBDC',
    accent: '#2F62D0', red: '#C33D31', orange: '#875C01', yellow: '#946500', green: '#3A7B39', teal: '#0172A3', blue: '#2F62D0',
    purple: '#A626A4', pink: '#B3105B', gray: '#696C77',
  }, {
    bg: '#282C34', surface: '#21252B', raised: '#2C313A', text: '#ABB2BF', muted: '#9DA4B0', faint: '#2C313C', border: '#3E4451',
    accent: '#61AFEF', red: '#E06C75', orange: '#D19A66', yellow: '#E5C07B', green: '#98C379', teal: '#56B6C2', blue: '#61AFEF',
    purple: '#C678DD', pink: '#E287C9', gray: '#7F848E',
    error: '#E27981', selection: '#3E4451',
  }),
  // The palettes below were made for a style of the same name (styles.ts) and suit any style.
  pair('claude', 'Claude', 'In the spirit of the Claude desktop app: warm ivory and a clay accent (Daniel Berntson)', {
    bg: '#FAF9F5', surface: '#F0EEE6', raised: '#FFFFFF', text: '#1F1E1C', muted: '#66635B', faint: '#E6E3DA', border: '#DAD6CA',
    accent: '#A65232', red: '#B3362B', orange: '#A65232', yellow: '#866200', green: '#4A7136', teal: '#2B6F6A', blue: '#38608F',
    purple: '#76509A', pink: '#A23E6C', gray: '#66635B',
  }, {
    bg: '#262624', surface: '#1F1E1D', raised: '#30302E', text: '#EEECE6', muted: '#A9A69D', faint: '#34332F', border: '#42413C',
    accent: '#E18E72', red: '#F08A7E', orange: '#E18E72', yellow: '#DDB45E', green: '#A3C98D', teal: '#7EC8BE', blue: '#95B6E6',
    purple: '#C8A6EA', pink: '#E99DC0', gray: '#A9A69D',
  }),
  pair('apple', 'Apple', "macOS system greys and Apple's increased-contrast system colours (Human Interface Guidelines); green AA", {
    bg: '#FFFFFF', surface: '#F0F0F2', raised: '#FFFFFF', text: '#1D1D1F', muted: '#66666B', faint: '#E5E5EA', border: '#D2D2D7',
    accent: '#0064E1', red: '#D70015', orange: '#C93400', yellow: '#A05A00', green: '#217D37', teal: '#0071A4', blue: '#0040DD',
    purple: '#8944AB', pink: '#D30F45', gray: '#6C6C70',
  }, {
    bg: '#1E1E1E', surface: '#2A2A2C', raised: '#2C2C2E', text: '#F5F5F7', muted: '#A1A1A6', faint: '#333336', border: '#3D3D41',
    accent: '#409CFF', red: '#FF6961', orange: '#FFB340', yellow: '#FFD426', green: '#30DB5B', teal: '#5DE6FF', blue: '#409CFF',
    purple: '#DA8FFF', pink: '#FF6482', gray: '#AEAEB2',
  }),
  pair('swiss', 'Swiss', 'White paper, black ink and one red, after the International Typographic Style (Daniel Berntson)', {
    bg: '#FFFFFF', surface: '#F5F5F5', raised: '#FFFFFF', text: '#111111', muted: '#575757', faint: '#E6E6E6', border: '#CFCFCF',
    accent: '#D0021B', red: '#C8102E', orange: '#B04500', yellow: '#866600', green: '#2D7A32', teal: '#00776A', blue: '#004FA3',
    purple: '#6A3D9A', pink: '#AD1457', gray: '#575757',
  }, {
    bg: '#111111', surface: '#191919', raised: '#202020', text: '#F2F2F2', muted: '#A8A8A8', faint: '#262626', border: '#3A3A3A',
    accent: '#FF4F4F', red: '#FF6B6B', orange: '#FF9A52', yellow: '#E8C44A', green: '#7FD18A', teal: '#5DCFC0', blue: '#7FB2FF',
    purple: '#C39BF2', pink: '#FF8AC2', gray: '#A8A8A8',
  }),
  pair('book', 'Book', 'A printed book: cream paper, brown-black ink, red for rubrics (Daniel Berntson)', {
    bg: '#F8F4EA', surface: '#EFE9DA', raised: '#FCFAF4', text: '#2A241E', muted: '#675D50', faint: '#E4DCCB', border: '#D6CCB8',
    accent: '#9B2C1F', red: '#9B2C1F', orange: '#924A12', yellow: '#7A5E00', green: '#476A2C', teal: '#2A6862', blue: '#2F5480',
    purple: '#6C3E7C', pink: '#963A5D', gray: '#675D50',
  }, {
    bg: '#1D1A16', surface: '#24201B', raised: '#2C2822', text: '#E9E1D2', muted: '#AA9F8C', faint: '#302B24', border: '#3F3830',
    accent: '#E58B73', red: '#E58B73', orange: '#E2A06E', yellow: '#D8B866', green: '#A9C48A', teal: '#86C2B8', blue: '#97B4DA',
    purple: '#C7A5D8', pink: '#E39DB8', gray: '#AA9F8C',
  }),
];

export const DEFAULT_THEME = 'kanso';

export function findTheme(id                           )        {
  return themes.find(t => t.id === id) ?? themes.find(t => t.id === DEFAULT_THEME) ;
}

/** Whether the system is in dark mode now (false where there is no `matchMedia`). */
export function systemDark()          {
  return typeof matchMedia === 'function' && matchMedia('(prefers-color-scheme: dark)').matches;
}

export function resolveAppearance(preference                      , dark = systemDark())             {
  return preference === 'system' ? (dark ? 'dark' : 'light') : preference;
}

/** The variant to show for a theme and an appearance preference. */
export function resolve(themeId                           , preference                       = 'system', dark = systemDark())          {
  const theme = findTheme(themeId);
  return resolveAppearance(preference, dark) === 'dark' ? theme.dark : theme.light;
}

const kebab = (s        ) => s.replace(/[A-Z]/g, c => '-' + c.toLowerCase());

/** The tokens as custom properties: `--theme-bg`, `--theme-accent-text`, … */
export function cssVars(colors        , prefix = '--theme-')                         {
  const out                         = {};
  for (const token of TOKENS) out[prefix + kebab(token)] = colors[token];
  return out;
}

/** A CSS rule setting a variant's custom properties and `color-scheme`. */
export function css(v         , selector = ':root', prefix = '--theme-')         {
  return `${selector}{${Object.entries(cssVars(v.colors, prefix)).map(([k, x]) => `${k}:${x}`).join(';')};color-scheme:${v.appearance}}`;
}

/** Sets a variant's custom properties on an element (by default the document root). */
export function apply(v         , el              = document.documentElement, prefix = '--theme-')       {
  for (const [k, x] of Object.entries(cssVars(v.colors, prefix))) el.style.setProperty(k, x);
  el.style.colorScheme = v.appearance;
  el.dataset.appearance = v.appearance;
}
