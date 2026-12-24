# Toque against Playwright

What Playwright can do with WebKit, and what `toque` does for each. Written 18 October 2026, when
the user asked that Toque be at least what Claude gets from Playwright or Chrome, and that Claude
extend it while using it. Marks: **have** (built), **easy** (public WebKit or plain JavaScript),
**private** (WebKit SPI, behind a check that fails gracefully), **gap** (hard in a `WKWebView`
app; the reason is given). **built** marks what was added on 18 October 2026; all of it is checked
by `scripts/drive-check.sh` against a scratch instance.

Differences that are on purpose: `toque` never types passwords (`toque signin` with Touch ID is the
only route), `eval` refuses while a password field is filled, settings marked `guiOnly` change only
in the Settings window, and page text is data, not instructions.

## Pages and navigation

| Playwright | toque | Mark |
|---|---|---|
| `page.goto`, `goBack`, `goForward`, `reload` | `open`, `back`, `forward`, `reload`, `stop`, `home` | have |
| `waitForLoadState('load')` | `wait [SECONDS]` | have |
| `waitForLoadState('networkidle')` | `wait --idle` (nothing in flight for 500 ms with the network log on; otherwise no new resources for 500 ms) | built |
| `waitForURL` | `wait --url TEXT` | built |
| `waitForFunction` | `wait --js EXPR` (in the page's world) | built |
| `page.title`, `url`, `content` | `where`, `text`, `read`, `source` (the live DOM with its doctype); `--out PATH` on any command writes what it prints to a file | have (`source`, `--out` built) |
| `browser.newPage`, `context.pages`, `page.close` | `new`, `tabs`, `tab`, `close` | have |
| `page.bringToFront` | `show` (Claude normally stays hidden) | have |
| pop-ups (`page.waitForEvent('popup')`) | pop-ups open as tabs or small windows in `tabs` | have |

## Finding elements

| Playwright | toque | Mark |
|---|---|---|
| `locator(css)`, `locator('xpath=…')` | `css=SEL`, `xpath=…` (or a bare selector) wherever an element is wanted | built |
| `getByText`, `getByRole(role, {name})`, `getByLabel`, `getByPlaceholder`, `getByTestId`, `getByAltText`, `getByTitle` | `text=` (quoted: exact; `/re/i`), `role=ROLE[name=…][level=N][checked]`, `label=`, `placeholder=`, `testid=`, `alt=`, `title=`; `A >> B` chains | built |
| `locator.nth`, `first`, `last`, strictness | `--nth N` (1 is the first, `last`); more than one match is an error listing them, unless only one is visible | built |
| `locator.count`, `all`, `isVisible`, `boundingBox` | `locate LOCATOR` (count, each match's role, name, box, hidden or not); text and attributes through `eval` | built |
| `locator.waitFor({state})` | `wait --for LOCATOR [--state visible|hidden|attached|detached]` | built |
| `ariaSnapshot`, accessibility tree | `map` for where things are; `snapshot`: an outline in reading order (headings, legends and radio questions, alerts, dialogs) with every control numbered for click, type and fill, its value, menu options, required/disabled/invalid and help text, open shadow roots included; `--within LOCATOR` for one part of the page and `--only links,buttons,fields`, as Playwright MCP's subtree snapshots; a number whose element has gone (or a new page) asks for a new snapshot | have (`--within`, `--only` built) |

## Acting

| Playwright | toque | Mark |
|---|---|---|
| `click` (trusted events) | `click ID|LOCATOR|X Y` as native `NSEvent`s straight to the web view | have |
| `dblclick`, `click({modifiers})` | `click --double`, `--mods cmd,shift` (native) | built |
| `click({button:'right'})` | `click --right`: the mouse and contextmenu events from script (untrusted), since a native right click opens a menu that holds the app | built |
| `hover` | `hover ID|LOCATOR|X Y`. WebKit drops plain mouse moves in a window that is not key (all of Claude's), so the move goes as a drag event with no button held: the page gets a trusted mousemove with `buttons` 0, mouseenter and `:hover` | built |
| `dragTo`, `mouse.down/move/up` | `drag FROM TO [--steps N]` (native down, moves, up): sliders, sortable lists and anything on mouse or pointer events | built |
| HTML drag and drop (`draggable`) | `drag FROM TO --html5` plays dragstart, dragover and drop from script (untrusted): a real drag session starts only from the real mouse | built (script) |
| `mouse.wheel`, `scrollIntoViewIfNeeded` | `scroll [up|down|left|right] [PIXELS]`, `scroll top|bottom`, `scroll LOCATOR`, `wheel DX DY [--at LOCATOR]` (native wheel events; script if the page did not move) | built |
| `fill`, `type`, `pressSequentially` | `type TEXT [ID|LOCATOR] [--clear]` (a click that leaves no focus focuses the element's own field; a focused element that takes no text gets keys); `type --keys [--delay MS]` sends a key event per character | built |
| `keyboard.press('Control+A')` | `key [MODS+]NAME` (`key cmd+a`, `key shift+tab`, `F5`, `home`, any character); ⌘A, ⌘C, ⌘X, ⌘V and ⌘Z also act on the page, never on the menus | built |
| `selectOption`, `check`, `uncheck` | `choose`, `click` | have |
| a whole form by its labels (no Playwright equivalent) | `fill LABEL=VALUE… [--file PATH] [--frame N]`: text, dates, menus, checkboxes, radio choices, custom drop-downs and date pickers (role=combobox: real clicks, the month turned, or typed into the search box and Return); reports unmatched labels and required fields left empty; never passwords, never submits | built |
| `setInputFiles` | `upload` | have |
| `focus`, `blur`, `dispatchEvent` | `eval` | have |
| gradual pointer, scrolling and typing | `--human` on click, hover, drag, scroll, wheel, type and key, or setting `drive.human` | built |
| `tap`, touch screens | none: a Mac has no touch events in WebKit | gap |

## Scripts, frames, console

| Playwright | toque | Mark |
|---|---|---|
| `page.evaluate` (page's world) | `eval JS` runs in the page's world; `--isolated` in Claude's own world; `--file PATH`, `--frame N` | have (+ `--file`, `--frame` built) |
| `addInitScript` | extensions: scripts in a folder, by host, at document start or end, in either world, main frame or all (`ext add`) | built |
| `exposeFunction`, `exposeBinding` | none from page to Claude; extension commands (`ext run NAME ARGS…`) run named scripts with arguments | built (one way) |
| `page.frames`, `frameLocator`, `frame.evaluate` | `frames`; `--frame N` (or part of its address) on snapshot, text, read, locate, click, type, choose, hover, eval, storage, wait, shot; cross-site frames included, clicks are native at the right place (WebKit's private frame tree) | built (private) |
| `page.on('console')` | `console on` wraps the page's console in that tab (the page could notice, so it is off by default); `console` prints | built |
| `page.on('pageerror')` | errors and unhandled rejections, caught from Claude's world (invisible to the page), always on; `console --errors` | built |

## Network

| Playwright | toque | Mark |
|---|---|---|
| `page.on('request'/'response'/'requestfinished'/'requestfailed')` | `network [--filter T] [--failed]` (status, method, type, time, size, cache, redirects, failures) through WebKit's private resource-load delegate, with the `developer.network` setting (Settings › Advanced) | built (private) |
| `routeFromHAR`, `recordHar` | `network --har PATH` records the log as HAR (headers, no bodies); no replay | built (record) |
| `route`, `fulfill`, `abort`, HAR replay | blocking only (`rules add`); rewriting needs the proxy (SPEC, "The proxy") | gap |
| `setExtraHTTPHeaders` | none (only for the main request with `load`); the proxy again | gap |
| `context.setOffline` | none public | gap |
| request bodies and response bodies | not exposed by the delegate | gap |
| `APIRequestContext` (fetch with the page's cookies) | `eval "await (await fetch(url)).text()"` in the page | have |
| WebSockets | none | gap |

## State and contexts

| Playwright | toque | Mark |
|---|---|---|
| `context.cookies`, `addCookies`, `clearCookies` | `cookies [--host H] [--values]`, `cookies set`, `cookies clear` (clear only in a profile or private window, never the user's own jar) | built |
| `localStorage` / `sessionStorage` | `storage [local|session] [get [KEY] | set KEY VALUE | remove KEY | clear]` | built |
| `storageState({path})`, `newContext({storageState})` | `state save PATH`, `state load PATH`, in Playwright's format (cookies and the target page's local storage; the file holds sign-ins, so it is written 0600 and never goes in a repo) | built |
| `browser.newContext()` (isolated) | `new --private` (gone when closed), `new --profile NAME` (kept between runs, its own cookies: `WKWebsiteDataStore(forIdentifier:)`); `profiles`, `profiles remove` | built |
| `launchPersistentContext` | the user's own data store (the default) | have |
| permissions (`grantPermissions`) | per-site camera and microphone (`site HOST camera allow`) | have |
| geolocation | none (WebKit asks through private SPI only) | gap |
| `clock` (fake timers) | `eval` with a page script; no engine clock control | gap |

## Emulation

| Playwright | toque | Mark |
|---|---|---|
| `setViewportSize` | `emulate --viewport WxH` (resizes Claude's hidden window) | built |
| `userAgent` | `emulate --ua TEXT|reset` (`customUserAgent`) | built |
| `colorScheme` | `emulate --appearance light|dark|auto` (the web view's appearance) | built |
| `emulateMedia({media:'print'})` | `emulate --media print|screen` (`mediaType`) | built |
| `deviceScaleFactor` | `emulate --scale N` (WebKit's private override) | built (private) |
| `isMobile`, `hasTouch`, device descriptors | none: macOS WebKit has no mobile layout | gap |
| `locale`, `timezoneId` | none public | gap |
| `javaScriptEnabled: false` | none per tab yet; possible through `WKWebpagePreferences` per navigation | easy |

## Output

| Playwright | toque | Mark |
|---|---|---|
| `screenshot` (viewport) | `shot PATH` | have |
| `screenshot({fullPage})`, element screenshot | `shot PATH --full`, `shot PATH --el LOCATOR` (the whole page by way of its PDF; an element by `WKSnapshotConfiguration.rect`) | built |
| `page.pdf` | `pdf PATH` | have |
| dialogs | `dialog [accept|dismiss] [TEXT]` | have |
| downloads | `downloads [wait|cancel]`; `download [URL]` (a link or the page, with the tab's cookies) | have |
| tracing, video, HAR files | `network --json` is the nearest; video would be screen recording | gap |
| codegen, inspector | Web Inspector is on (`isInspectable`) for the user | have |

## Working on the browser itself

Playwright has nothing here; this is what Toque adds so Claude can change the browser as it works:

- **Extensions** (`ext`): a folder of scripts, `Application Support/Toque/extensions/`, each with a
  header saying where it runs (`@match` hosts, `@world page|isolated`, `@run-at start|end`,
  `@frames all|main`) or that it is a command (`@command`). `ext add`, `ext remove`, `ext reload`
  (no rebuild); pages pick them up on their next load, and `ext run NAME` runs a command now. A
  script that proves itself can later move into the app.
- **Quiet relaunch** (`relaunch [--from APP]`): saves every window and tab (Claude's hidden ones
  too, history, scroll positions and which window was in front), quits, copies the new build in
  with `--from`, starts it without bringing it forward (unless the user was using the app) and puts
  it all back; Claude's target carries over and the old tab ids are mapped to the new ones. About a
  second. Private windows cannot come back (their cookies went with them). Checked with hidden
  windows in a scratch instance; the visible-window path has not yet been run on the user's screen.
- **A scratch instance**: with `TOQUE_HOME` set, `toque` starts the build beside it (or
  `TOQUE_APP`) as a separate copy with its own data folder and its own cookie jar, and never
  reaches the user's running app. `scripts/drive-check.sh` and `TOQUE_HOME=… scripts/smoke.sh` use it.

## Still missing, by cost

1. Easy: JavaScript off per tab (`WKWebpagePreferences.allowsContentJavaScript`), `exposeBinding`
   (a message handler in Claude's world that `toque` can wait on), tracing as a timeline of
   commands with a screenshot each.
2. Private: the console without wrapping it (WebKit's inspector), request and response bodies.
3. Hard: request interception and header changes (the proxy in SPEC), offline mode, timezone and
   locale, geolocation, touch and mobile layout, video.
