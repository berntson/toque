# How Toque is built

For whoever, or whatever, reads the code: the shape, where things are, the parts worth taking for
something else, and what took longest to learn. Reasons behind decisions are in [SPEC.md](SPEC.md).

## The shape

```
 person ── window, menus, keys, ⌘K ──┐
                                     ├── one table of window commands (UICommands)
 agent ─── toque ──┬── live command ─┴── Unix socket ── Toque.app ── WKWebView tabs
                   └── data command ─── BrowserCore ─── settings.json, browser.sqlite
                                             │
 browser:// pages ── script bridge ──────────┘   (the same commands again)
```

1. **The parity principle: one catalogue, three callers.** Anything a person can do in the browser, an agent can
   do from the command line. A command is written once and reached from the shell, from the
   window and from the browser's own pages. That is how the agent can do everything the person can.
2. **Data commands need no app.** History, bookmarks, settings, rules and styles are plain files that `toque`
   reads and writes itself, telling a running app what changed. Live commands need a page.
3. **A tab is a Mac window.** macOS groups windows into tabs, so dragging, merging and full screen come
   free. The agent's tabs are ordinary windows never put on screen.
4. **One cookie jar** for every window, except private windows and named profiles.
5. **Scripts run in separate worlds.** WebKit lets an app run JavaScript that sees the page's elements while the
   page cannot see it. The agent's tools, dark mode, blocking and the login watcher each have their own.

## Follow one command

`toque click 4`:

1. `Sources/toque/main.swift` finds `click` in `Catalogue.swift`, sees it is live, and sends one line of JSON
   down the socket (starting the app unseen if need be).
2. `App/Control.swift` receives it; `Driving/Live.swift` picks the tab (`Browser.target`: never the
   person's own unless told).
3. `React.mark` notes the page's state. The element numbered 4 in the last snapshot is found, scrolled to,
   and given a real mouse event.
4. `React.react` waits until the page has answered and gone quiet, using a small observer of page changes and
   the count of open requests.
5. `React.report` compares the outline with the one before and returns only the lines that changed.

## The files

`Sources/BrowserCore/`, everything that works without a window (no AppKit):

| File | Holds |
|---|---|
| `Catalogue` | Every `toque` command: usage, whether it writes, live or data |
| `CoreCommands` | The data commands |
| `Core` | Names, paths, arguments, replies, errors |
| `Settings` | One table drives defaults, docs, the JSON schema and the settings window |
| `Store`, `Database`, `Backups` | The SQLite data, built around the site; a thin wrapper; thinning of backups |
| `Blocking/` | `Blocklists` (which lists, fetching them); `SiteLists` (the user's own lists, in our format, [SITE-LISTS.md](SITE-LISTS.md)); `FilterCompiler` (all of them into WebKit's rules, about 2 s); `SiteRules` (what else to do on one site, a lookup); `PageSelector` (hiding rules beyond CSS); `Scriptlets` |
| `PageScripts` | The scripts put into pages (hiding, dark pages, reader), for the Mac and the iPhone |
| `PlainHTTP` | Which addresses are this Mac's or the local network's |
| `KeptSet` | A small set kept in a file with Toque's data, not in preferences every copy shares |
| `Carry` | Bookmarks, rules and choices as a file for another Toque |
| `Sync` | Keeping devices the same: what changed here, what came from elsewhere, how the two meet ([SYNC.md](SYNC.md)) |
| `URLCleaner` | Tracking taken off addresses |
| `BookmarkSearch`, `BookmarkSummary`, `LocalModel` | Search by meaning, and summaries, with Apple's on-device model |
| `Extensions`, `Adapters`, `SiteSearch`, `HatList` | Scripts and commands added without a rebuild; sites' own search boxes; the icon's hats |
| `AgentFiles` | Two guards on what a page can say to the agent |
| `LoginStore`, `KeychainLogins`, `SignInRoutes`, `StrongPassword` | The seam a password manager plugs into; logins in the Mac's keychain without one; clicks to a sign-in page |

`Sources/ToqueApp/`, the app:

| Folder | Holds |
|---|---|
| `App/` | `main`; `Browser` (all tabs, the session, whose tab is whose); `UICommands` and `Menus`; `Palette`; `Pages` (`browser://`); `Control` (the socket); `Relaunch` (swap in a build, keep every tab); `WebsiteData`; `DevIcon` |
| `Window/` | `AddressBar`, `Suggest`, `OpenBox`; `WindowLook`, `SafariTabs`, `Look` (themes); `Chrome` (right-click menus, link under the mouse); `FindBar`; `LockButton` |
| `Page/` | `Tab` (one web view and its answers to WebKit); `Content` (blocking, dark pages, styles); `Privacy`; `Downloads`; `Reader`; `VideoWall`; `Extras` (icons, pinned tabs, picture in picture, translation); `DisplayAwake`; `Lookup`; `CertificateChoice`; `AskToSave` (the question before a page downloads by itself); `OtherApps` (the question before a page opens another app; WebKit's warnings) |
| `Driving/` | `Live` (dispatch) and `LiveScripts` (the snapshot); `React` (waiting, and what changed); `Locate` (Playwright-style locators); `Inspect` (`map`, `code`); `Fill` (whole forms); `Drive` (frames, console, cookies, emulation); `Network`; `Human` (gradual pointer and typing); `GhostKeeper` (invisible windows that count as visible) |
| `Logins/` | `SignIn`, `Passwords`, `StrongPasswords`, `PasswordChange`, `OneTimeCodes`, `MessageCodeMenu` (codes from email and texts), `PIN`, `IdentityFill`, `Passkeys`; `SessionCookies`, `CookieSeal` and `KeepAlive` (staying signed in); `CryptoKey` |

`Sources/CloudSync` carries `Sync`'s records through iCloud, for both apps.

`ios/` is the iPhone app and its Safari extensions, over the same BrowserCore ([IPHONE.md](IPHONE.md)).

Elsewhere: `Sources/toque` is the command line, `Sources/Hats` draws the icon in code, `Sources/ToqueDock` keeps
it in the Dock while the app is closed, `Resources/pages` are the browser's own pages in plain HTML and JavaScript,
`Resources/blocking` the scripts ad blocking puts in pages, `Resources/vendor` is other people's code, `test/` holds the pages the checks drive, and `scripts/` the build and checks.

## Parts worth taking

Roughly in order of how useful they are away from Toque:

| Part | Where | What it takes with it |
|---|---|---|
| **Act, then say what changed.** One reply tells the agent what its click did, with no second look | `React.swift` | `Drive.call`, the outline in `LiveScripts.swift` |
| **A page as a numbered outline**, small enough for a prompt; numbers stay with their elements | `LiveScripts.swift`, `Live.snapshot…` | plain JavaScript; works in any browser |
| **Locators and form filling** by what a person would read | `Locate.swift`, `Fill.swift` | plain JavaScript plus native clicks |
| **One command table** for menu, keys, palette and command line | `UICommands.swift`, `Menus.swift` | nothing |
| **An app a command line can drive**: a socket, JSON lines, exit codes | `Control.swift`, `Sources/toque` | `Catalogue`, `Core` |
| **Saying where the app was when it hung**, hardened runtime and all | `HangWatch.swift` | `Paths` |
| **Relaunch into a new build**, everything back in place: what makes building it with an agent pleasant | `Relaunch.swift` | the session code in `Browser` |
| **Ad blocking in a WKWebView**, including what Safari's blockers can't do | `BrowserCore/Blocking/`, `Resources/blocking`, `Content.swift` | nothing |
| **A password fill an agent can ask for and never see** | `LoginStore.swift`, `SignIn.swift` | your own provider |
| **Search by loose description, on the Mac** | `BookmarkSearch.swift` | macOS 26 |

## What took longest to learn

- **Hidden windows are cheap but frozen.** An off-screen page gets no animation frames, so some menus never
  open. A *ghost* (on screen, fully transparent, clicks pass through) behaves like a visible page and costs far more
  processor time. Hidden is the default; a site that needs a ghost says so in its settings.
- **Never sleep a fixed time.** Watch the page for changes and for quiet. It is faster and more reliable at once.
- **A navigation has more endings than "finished".** It can become a download, move within the page, be cancelled,
  or fail and need an error page. Each once left a command waiting 20 seconds.
- **WebKit names the next address while the last page is still showing.** A script that fills a
  password must itself check which site it is in; the app's check of the address is not enough.
- **AppKit takes a tab out of its window before saying the window is closing.** Note a window's tabs beforehand.
- **Test copies share more than you think.** Compiled block lists and window sizes belong to the bundle id, not to
  your data folder. Scratch copies once deleted the real copy's lists.
- **Some of WebKit is private.** Muting, the per-page user agent, autoplay, frames, the network log and
  fingerprinting protection use undocumented calls (search `NSSelectorFromString` and `@objc(_webView`). Each is
  checked for first and does without if missing. The Mac App Store would refuse them.
- **Separate what is yours from the start.** Site names, accounts and habits creep into defaults and comments.
  `scripts/core-check.sh` fails when they do ([BOLT-ONS.md](BOLT-ONS.md)).

## Checks

Every check starts a copy of its own with its own data, and cleans up. `drive-check` (driving), `bugs-check` (one
check for each old bug), `login-check` (signing in with made-up logins), `jar-check` (cookies), `cert-check`,
`identity-check`, `lists-check`, `agent-files-check`, `ios-check` (the iPhone app, in the simulator), `smoke` and `core-check --build`; all are in `scripts/`, and all but the first,
fourth and last take well under a minute or so. `scripts/smoke.sh` drives the *installed* app unless `TOQUE_HOME` is set.

## Reading these notes

`hopper#123` and `docket#123` in comments and docs are numbers in the author's private issue tracker; the
sentence beside them says what matters. "App Kit" is the author's shared design system; the two parts used here
(the palette and the settings window) are included in `Resources/vendor`. Rules cited as INTERFACE, ICONS, STANDARD or DATA are
from its specs, which are not. "Claude" means whichever agent drives
`toque`; nothing depends on the model.
