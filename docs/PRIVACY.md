# What Toque tells websites

Reviewed 31 October 2026 (hopper#906). Two goals, in this order (31 October 2026):
**behave as Safari does**, so sites work and Toque adds nothing that would single you out, and **share as little as
Safari allows**. Where Safari or Private Safari sends less, or adds noise, Toque may do the same,
in ordinary browsing too. Toque never sends anything Safari would not. It tells sites it is
the Safari of your Mac, whose engine it shares; Settings › Websites › Look to websites like has it give its own name instead
(`privacy.looksLike`). Give up data to make a site work, never more than it needs.

Toque runs on a Mac, so it matches **Mac Safari** exactly. iPhone Safari is evidence of what Apple
thinks safe to withhold, not something to imitate: an iPhone's screen, touch and GPU would
contradict a Mac's.

## How this was measured

`test/privacy.html` reads everything a page can (window.inventory()), and `test/echo.py` serves
it and records every request's headers (`python3 -I test/echo.py 8766`, then open
`http://localhost:8766/privacy.html`; a link on it goes cross-site to `127.0.0.1` with
`utm_source`, `fbclid` and `gclid`). Run in a Claude tab of Toque, a scratch instance, and a
plain WKWebView with each of WebKit's privacy bits (the probe in `scripts/fingerprint-probe.swift`
does the canvas, audio and screen part). Safari itself was not run, to leave the user's Safari alone:
its column comes from Apple's and WebKit's documentation and WebKit's source, and the engine is the
same one. To check it: open `http://localhost:8766/privacy.html?report=1` in a Safari window and a
Private one; `GET /reports` lists both readouts.

Measured on a MacBook with macOS 27.0 and Safari 27.0.

## The signals

"Same" means the same value as the column to its left.

| Signal | Mac Safari | Private Safari | iPhone Safari | Toque now | Proposal |
|---|---|---|---|---|---|
| User agent | `Macintosh; Intel Mac OS X 10_15_7 … Version/27.0 Safari/605.1.15` (the OS version frozen) | same | `iPhone; CPU iPhone OS 18_6 like Mac OS X … Mobile/15E148 Safari/604.1` (frozen too) | identical to Mac Safari (version read from Safari.app) | keep |
| Client hints (`Sec-CH-UA*`, `navigator.userAgentData`) | none | none | none | none | keep |
| `navigator.platform`, `vendor`, `webdriver`, plugins | MacIntel, Apple Computer, Inc., false, 5 (PDF) | same | iPhone, same, false, 5 | same as Mac Safari | keep |
| Accept-Language, `navigator.languages` | `en-US,en;q=0.9`, `["en-US"]` | same | same | same | keep |
| Time zone | real | real | real | real | keep: Safari never hides it, and a wrong one breaks calendars and sign-ins |
| Screen size | real | the window's size | the phone's (few models, so little entropy) | the window's size (`protected`) | done |
| `outerWidth`, `screenX` | real | the window | the screen | plain: the page plus a toolbar, at the screen's corner (since 27 October) | keep |
| devicePixelRatio | 2 | 2 | 3 | 2 | keep |
| hardwareConcurrency | 8 (WebKit caps it; 10 real) | 8 | capped too | 8 | keep |
| deviceMemory | absent | absent | absent | absent | keep |
| WebGL vendor, renderer | WebKit / WebKit WebGL; unmasked Apple Inc. / Apple GPU (no chip model) | same, readback noised | same | same | keep |
| Canvas readback | exact | noise, new each session | exact for most scripts; known fingerprinting scripts get noise | noised, new each session (`privacy.fingerprinting`, hopper#477) | done |
| Audio readback | exact | noise | as canvas | noised (`protected`) | done |
| Known fingerprinting scripts (Apple's list) | kept from screen, canvas, audio, cores, query and referrer since Safari 26 | also from long-lived cookies and storage | as Mac | same as Mac Safari (WebKit does it; Toque gets Apple's lists, as link filtering shows) | keep |
| Fonts | only those that come with macOS | same | only iOS's | also user-installed ones (which few other people have); now system only (built) | done |
| Media devices before permission | kinds only, no labels or ids | same | same | same (one microphone, one camera) | keep |
| Permissions | "prompt" until asked | same | same | same | keep |
| `navigator.getBattery`, `navigator.privateAttribution` | absent | absent | absent | **present**: an AdGuard Tracking Protection scriptlet stubs both on every site; now dropped (built) | done |
| Referer header | full same-origin; cross-site trimmed to the origin (ITP) | same | same | same | keep |
| `document.referrer` cross-site | the origin | hidden from scripts | the origin | the origin; private windows hidden (built) | as screen |
| A link Toque cleans | — | — | — | Toque cancels and reloads, so the request has no Referer and `Sec-Fetch-Site: none`, as if typed | clean in place (agents' task, hopper#910) |
| Link tracking parameters | kept (Link Tracking Protection is for Private Browsing, Mail and Messages) | Apple's list removed (fbclid, gclid…; utm_* kept) | as Mac | AdGuard URL Tracking and uBlock lists removed in every tab (utm_* too); private windows also Apple's list (built) | keep: removing more than Safari is invisible as a browser difference |
| ITP, third-party cookies | ITP on; third-party cookies blocked; storage partitioned; script-written storage capped at 7 days | ephemeral | same as Mac | same: WebKit's defaults (ITP measured on in the data store) | keep |
| Do Not Track | none (removed in Safari 12.1) | none | none | none | keep |
| Global Privacy Control (`Sec-GPC`, `navigator.globalPrivacyControl`) | none (MDN: not supported; WebKit has a public switch since macOS 27, Safari no setting) | none as far as documented | none | was sent on every request, and `true` to scripts | **off, as Safari** (31 October 2026, hopper#908); on for a site with `toque site HOST gpc on` |
| IP address | real, or hidden by iCloud Private Relay | Private Relay also hides it from known trackers | as Mac | real; WKWebView cannot use Private Relay | note only |
| Error trackers' tracing headers (`sentry-trace`, `baggage`, added by a page's own Sentry) | sent | sent | sent | **dropped** from pages' fetch and XHR (`privacy.stripTraceHeaders`, on; Claude, 22 November 2026, hopper#1981): they link a visit across a site's servers, and they force a CORS preflight that some servers refuse, which broke one site's form in every browser | keep dropped |
| Mouse movement with no button held | every move | same | no mouse | as Safari; with `privacy.blockMouseMoves` on, **none** (hopper#2516), except on sites set to `mousemoves allow`. Entering and leaving elements (`mouseover` and the like, with the place) still reaches the page, since menus need it. A page's frames follow the page's site. A site can tell that a mouse clicks without moving, so "are you human" checks may ask more often | setting, off by default |
| Toque's own headers | — | — | — | none (measured) | keep |
| Keep-alive requests | — | — | — | Safari's own headers, read from a web view (aca18b6); a `mode=page` check runs with the tab's privacy level | keep |
| Toque's scripts | — | — | — | in their own script worlds, invisible to the page; Dark Reader's styles and cosmetic filtering change the page as the same Safari extensions would | keep |

## WebKit's own protections, and what Toque can turn on

All of Safari's Private Browsing protections sit behind one private per-page call that Safari
itself uses: `WKWebpagePreferences._networkConnectionIntegrityPolicy` (`_WKWebsiteNetworkConnectionIntegrityPolicy`
in WebKit's `WKWebpagePreferencesPrivate.h`, mapped to WebCore's `AdvancedPrivacyProtections` in
`WKWebpagePreferences.mm`). WebKit's `_setNetworkConnectionIntegrityEnabled:` turns on exactly
four of its bits, and that set is Safari's Private Browsing set:

| Bit | WebCore name | What it does (measured) | Matches Safari? |
|---|---|---|---|
| 0 Enabled | BaselineProtections | hides cross-site `document.referrer` from scripts; known fingerprinting scripts lose long-lived storage | yes, exactly |
| 6 EnhancedTelemetry | FingerprintingProtections (Advanced Fingerprinting Protection) | canvas and audio readback noised (new each session), the window's size reported as the screen | yes, exactly |
| 7 RequestValidation | EnhancedNetworkPrivacy | Safari's stronger network privacy for known trackers | yes (the Private Relay part needs Private Relay, which Toque lacks) |
| 8 SanitizeLookalikeCharacters | LinkDecorationFiltering (Link Tracking Protection) | fbclid and gclid removed from the address in place, utm_* kept (Apple's list, which WebKit fetches itself) | yes, exactly |

Bits 1–3 are https upgrades (Toque uses the public `preferredHTTPSNavigationPolicy`), 4, 9 and 10
fail closed when a host is unreachable, and 5 marks web search content; none of these is wanted.
Known-fingerprinting-script protection is on in every WKWebView by default (WebKit's
`ScriptTrackingPrivacyProtectionsEnabled`), as in Safari 26 and later. ITP and third-party cookie
blocking are on in Toque's data store by default (`_resourceLoadStatisticsEnabled`, and
`_setThirdPartyCookieBlockingMode:` exists to change it; not needed). Referrer trimming of
cross-site requests is WebKit's default; WebKit offers no per-site referrer policy, only a fixed
`overrideReferrer`. User-installed fonts are a WKPreferences switch
(`_setShouldAllowUserInstalledFonts:`), off in Safari.

So Toque can match Safari exactly on all of them, except Private Relay.

## The setting

- **`privacy.level`** (Settings › Privacy, Fingerprinting protection; one setting since 23 December
  2026, before that this and `privacy.fingerprinting`), from the next page load:
  - `protected` (Standard, the default): ordinary Mac Safari plus bit 6 alone (hopper#477), so canvas,
    audio and WebGL readback are noised and the window's size is the screen, without the referrer,
    network and link parts of Private Browsing. Per site: `toque site HOST fingerprinting off`.
  - `safari` (Off): ordinary Mac Safari.
  - `private-safari` (Strict): Safari's Private Browsing set above.
- **Private windows always use `private-safari`**, as Safari's Private Browsing does.
- **Per site**: `toque site HOST privacy safari|private-safari`, for a site that breaks under the
  protections (one that checks canvases, or wants the true screen), or one to protect more. It
  applies to the site's subdomains, and in private windows too.
- **While typing an address**, Toque opens a connection to the top hit when it is a site already
  visited, as Safari does; no request is sent, and private windows never do it.
- In every level: system fonts only, and no scriptlet that adds an API Safari lacks.

What could break under `private-safari`: sites that read a canvas or the screen to decide
something (a security check, a drawing app, a page that sizes itself to the screen), and analytics that
need `document.referrer`. Safari users meet the same, so sites generally cope.

## What Toque keeps of the pages you read

History keeps addresses, titles and times. With `history.text` on (it is off to begin with) Toque also keeps the text of pages, to
search: on this Mac only, never sent anywhere, out of Toque's backups, and gone when the page leaves the history
or after a year. It leaves out private windows, Claude's browsing, pages with a password field, and pages a site marks
`no-store`, as banks and webmail usually do; a page that is private but not marked is kept, so set such a site to never:
`toque site HOST text never`.

## Syncing

Off until you turn it on. Then bookmarks, history, open tabs, blocking rules and some choices go to your own iCloud account, and to no
server of ours: [SYNC.md](SYNC.md) lists what goes, what never does, and who can read it.

## Looking for a new version

A downloaded Toque asks GitHub once a day which version is the latest (`updates.check`; `App/Updates.swift`). GitHub sees your IP
address and the name Toque, as it would if you opened the page, and nothing else: no version, no identifier, no cookies. Turn
it off in Settings › General › Updates. A copy you built yourself never asks.

## Proposals for the user

1. **Declined** (7 November 2026: it can break sites; `protected` instead).
   **`private-safari` in all browsing** (hopper#907): Safari offers it ("Use advanced tracking
   and fingerprinting protection: in all browsing"), so it is not unusual, and since Safari 26 Apple protects all browsing, on Mac and iPhone,
   against known fingerprinting scripts (Toque has that already). It changes what
   every page sees, so it waits for the user's yes. If yes: `toque settings set privacy.level private-safari`,
   with per-site `safari` exceptions as sites break.
2. **Global Privacy Control** (hopper#908): the one thing Toque sends that Safari does not.
   It is a legal opt-out in California and elsewhere, but `Sec-GPC: 1` with a Safari user agent is
   uncommon (Safari users would need an extension to send it). Options: keep it (more legal
   protection, one bit of difference), or off by default and on per site. **Decided** (31
   October 2026): match Safari, off by default; `toque site HOST gpc on` for a site where the opt-out is wanted.
3. **A per-site mobile site mode** (hopper#909; built 23 December 2026, `toque site HOST version mobile`), only for sites whose desktop page is
   worse: the iPhone Safari user agent and `preferredContentMode = .mobile` for that site only. It
   would not fake the screen, touch or the GPU, so a site that checks those would see a Mac
   claiming to be an iPhone: use it only where a site serves a better page, never for privacy.
