import Foundation

// The command catalogue: every `toque` command, whether it writes, and whether it needs the running
// app ("live") or works with the app closed ("data"). `toque help`, `toque commands` and the window's
// pages all read this list. Live commands are implemented in the app (Live.swift); data commands
// here (CoreCommands.swift).

public struct CommandInfo {
    public let name: String
    public let usage: String
    public let summary: String
    public let writes: Bool
    public let live: Bool

    public var dictionary: [String: Any] {
        ["name": name, "usage": usage, "summary": summary, "writes": writes, "live": live]
    }
}

public enum Catalogue {
    private static func data(_ name: String, _ usage: String, _ summary: String, writes: Bool = false) -> CommandInfo {
        CommandInfo(name: name, usage: usage, summary: summary, writes: writes, live: false)
    }
    private static func live(_ name: String, _ usage: String, _ summary: String, writes: Bool = false) -> CommandInfo {
        CommandInfo(name: name, usage: usage, summary: summary, writes: writes, live: true)
    }

    public static let commands: [CommandInfo] = [
        // Pages and tabs (live). Live commands act on the target tab: --tab ID|front, else the one
        // Claude last chose (Browser.target has the rules). Nothing comes to the front unless --show or `show`.
        live("open", "open ADDRESS [--new] [--show] [--for user] [--note WHY]", "Go to an address, host or search in the target tab (or, with --new, a new hidden window of Claude's own, or beside --tab ID|front); waits for the page. Tabs it opens are Claude's unless --for user; --note says why it is open. `goto` is the same."),
        live("where", "where", "Title and address of the target tab."),
        live("url", "url", "The target tab's address, alone."),
        live("tabs", "tabs [--mine] [--summary]", "Windows and tabs; * marks Claude's target, > the selected tab; [owner · note · session] on tabs not plainly the user's (--mine: only Claude's; --summary: a line about each page from Apple's on-device model, a second or two a tab the first time)."),
        live("tab", "tab ID|front [--show] [--for NAME] [--note WHY]", "Make tab ID (or the front tab) the target for later commands (and bring it forward with --show); --for and --note change whose it is and why it is open."),
        live("new", "new [ADDRESS] [--tab ID|front] [--window] [--private | --profile NAME] [--show] [--for user] [--note WHY] [--downloads DIR]", "Open a hidden window of Claude's own (or a background tab beside --tab ID|front, which may be in the user's window; --window as before; --private: a private window, its own cookies, no history; --profile NAME: a window with that profile's own cookies, kept between runs) and make it the target. --downloads DIR: this tab's downloads, and those of tabs it opens, go to DIR, not the downloads folder."),
        live("duplicate", "duplicate [--tab ID|front] [--note WHY] [--downloads DIR] [--show]", "Safari's Duplicate Tab: a copy of the tab's page in a hidden window of Claude's, starting with the tab's sessionStorage (where some sites keep a sign-in), then on its own; becomes the target. The source tab is only read. --downloads DIR: the copy's downloads go to DIR."),
        live("close", "close [ID] | close --mine [--this-session | --all-sessions]", "Close a tab, or every tab of Claude's. --this-session: only those the calling Claude session opened (an error if the session is unknown). Bare --mine refuses, naming the tabs, when other sessions' tabs would close too; --all-sessions says that is meant.", writes: true),
        live("show", "show", "Bring the target tab and the app to the front."),
        live("address", "address [TEXT] [--press tab|down|up|escape] [--enter]", "Type into the address bar as the user would; shows the suggestions (tab rows switch to an open tab) and the grey completion (--press: a key in the field, tab starting a site's own search; --enter presses Return)."),
        live("translate", "translate", "Translate the page into your language on the Mac (again for the original)."),
        live("reader", "reader", "Open or close the reader view on the page."),
        live("peek", "peek [on|off] [--here]", "Put the target tab's window behind every other window at full opacity, off the screens unless --here, drawn as active, so `screencapture -l N` shows it as the screen does (glass included); off hides it again. Never takes focus or clicks."),
        live("ghost", "ghost [on|off]", "Keep the target tab's window on screen but invisible, so the page counts as visible and draws (done for you before acting; setting drive.ghost)."),
        live("hide", "hide", "Put the target tab back out of sight, in a hidden window of its own (show brings it back)."),
        live("back", "back", "Go back."),
        live("forward", "forward", "Go forward."),
        live("reload", "reload", "Reload."),
        live("stop", "stop", "Stop loading."),
        live("home", "home", "Go to the start page."),
        live("next", "next", "Follow the page's link to its next page (rel=next, a Next or › link or button, or the page after the current one in its numbered pages); says what it clicked."),
        live("prev", "prev", "Follow the page's link to its previous page, as next does."),
        live("wait", "wait [SECONDS] [--for LOCATOR [--state visible|hidden|attached|detached]] [--text T] [--url T] [--js EXPR] [--idle] [--timeout S]",
             "Wait for the page to load, or until an element shows (or goes), text appears, the address has T, a script is true, or the network is quiet."),
        live("text", "text [--within LOCATOR] [--frame N]", "The page's visible text, or that of the parts a locator matches."),
        live("map", "map [--within LOCATOR] [--limit N] [--frame N]", "What is where on the page, without a picture: landmarks, headings, columns, lists, tables, forms, pictures and frames, nested, each with its box in the window, a selector that finds it and what it holds; says when something covers the page."),
        live("code", "code [PATTERN] [--only html,scripts,styles,data] [--context N] [--limit N] | code --source N", "Search the page's code: its HTML, inline scripts, embedded JSON, and script and style files. PATTERN is words or /a regular expression/i; without one, the sources, numbered; --source prints one whole."),
        live("read", "read [--markdown] [--section HEADING] [--frame N]", "The main text of an article page, without menus and ads (--markdown: as Markdown, with links, emphasis, code, pictures and tables; --section: only from that heading to the next of its level)."),
        live("source", "source [--frame N]", "The page's HTML as it is now (the live DOM, after scripts ran), with its doctype; with --out PATH, to a file."),
        live("snapshot", "snapshot [--within LOCATOR] [--only links,buttons,fields] [--delta] [--frame N]", "The page as an outline in reading order: headings, form sections and questions, alerts, and every control numbered for click, type and fill, with its value, menu options, required, invalid and help text; inside web components too (numbers are per frame, and a number whose element has gone asks for a new snapshot). --within: only that part of the page; --only: only those controls, with the headings; --delta: only the lines that changed since this tab's last snapshot of the page."),
        live("locate", "locate LOCATOR [--fields text,href,…] [--limit N] [--frame N]", "Every element a locator matches: role, name, box, hidden or not; with --fields, those values of each, a line each with tabs between (text, value, checked, or any attribute) (css=, xpath=, text=, role=ROLE[name=…], label=, placeholder=, alt=, title=, testid=; A >> B looks inside A)."),
        live("click", "click ID|LOCATOR | click X Y [--double] [--right] [--mods cmd,shift] [--nth N] [--frame N] [--human]", "A real mouse click on an element (snapshot number or locator) or a point. --human: the pointer moves there gradually."),
        live("hover", "hover ID|LOCATOR | hover X Y [--human]", "Move the mouse over an element (a real mouse move; --human: along a curve)."),
        live("drag", "drag FROM TO [--steps N] [--html5] [--human]", "Press on FROM, move to TO and let go (real mouse events); each an element, a locator or X,Y. --html5 plays HTML drag-and-drop events from script."),
        live("scroll", "scroll [down|up|left|right [PIXELS]] | scroll top|bottom | scroll LOCATOR [--at LOCATOR] [--human]", "Scroll with the wheel (a page, by default), to the top or bottom, or until an element is in view. --human: trackpad gestures under the pointer."),
        live("wheel", "wheel DX DY [--at LOCATOR] [--native] [--human]", "A scroll-wheel event of DX, DY pixels (falls back to script if the page did not move, unless --native)."),
        live("jsclick", "jsclick ID|LOCATOR", "Click through JavaScript (fallback)."),
        live("type", "type TEXT [ID|LOCATOR] [--clear] [--keys [--delay MS]] [--human]", "Type at the focus (clicking the element first if given, then focusing its own field when the click leaves no focus); --clear empties the field first; --keys sends a key event per character, as for a focused element that takes no text (without an element, a focus that takes no text is refused unless --keys); --human types key by key, gradually."),
        live("fill", "fill LABEL=VALUE… [--file PATH] [--frame N]", "Fill a form in one call: a label is a snapshot number or matched to a field as a person reads it; text, dates, menus, checkboxes, choices, and custom drop-downs and date pickers (role=combobox), opened and picked with real clicks. Says what found no field and which required fields are still empty. Never passwords; never submits."),
        live("choose", "choose ID|LOCATOR OPTION", "Pick an option in a drop-down menu by its text or value."),
        live("key", "key [MODS+]NAME [--human]", "Press a key: enter, tab, escape, backspace, delete, space, arrows, home, end, pageup, pagedown, f1–f12 or a character, with cmd, shift, alt, ctrl (`key cmd+a`, `key shift+tab`)."),
        live("eval", "eval JS | eval --file PATH [--isolated] [--frame N]", "Run JavaScript in the page's own world (an expression, or a body with return); --isolated in Claude's world, which the page cannot see."),
        live("frames", "frames", "The page's frames (embedded pages, cross-site ones too), numbered for --frame."),
        live("console", "console [on|off|clear] [--errors] [--limit N]", "Page errors and unhandled rejections; with `console on`, the page's console lines too (it wraps the page's console in that tab)."),
        live("network", "network [clear] [--filter TEXT] [--failed] [--limit N] [--har PATH [--values]]", "Requests the tab made: status, method, type, time, size, cache (developer.network setting; private WebKit). --har: the log as a HAR file with headers but no bodies (cookie and authorization values only with --values; written 0600)."),
        live("cookies", "cookies [--host H] [--values]", "Cookies in the tab's cookie jar (values hidden unless --values)."),
        live("cookies set", "cookies set NAME VALUE [--host H] [--path P] [--secure] [--http-only] [--days N]", "Set a cookie (the host defaults to the tab's).", writes: true),
        live("cookies clear", "cookies clear [--host H]", "Delete cookies, only in a profile or private window (never the user's own).", writes: true),
        live("storage", "storage [local|session] [get [KEY] | set KEY VALUE | remove KEY | clear] [--frame N]", "The page's local or session storage.", writes: true),
        live("state save", "state save PATH [--host H]", "Save cookies and this page's local storage (Playwright's storageState format; the file holds sign-ins, written 0600)."),
        live("state load", "state load PATH", "Load a saved state: its cookies, and local storage for the tab's origin.", writes: true),
        live("emulate", "emulate [--viewport WxH] [--ua TEXT|reset] [--appearance light|dark|auto] [--media print|screen] [--scale N|reset] [--reset]",
             "Viewport (Claude's hidden windows), user agent, light or dark, print media and pixel ratio for this tab; prints what the page sees."),
        live("profiles", "profiles", "Named profiles (`new --profile NAME`), each with its own cookies and site data."),
        live("profiles remove", "profiles remove NAME [--apply]", "Delete a profile and all its cookies and site data (previews unless --apply).", writes: true),
        live("ext reload", "ext reload", "Re-read the extensions folder (after editing a file by hand)."),
        live("ext run", "ext run NAME [ARGS…] [--frame N]", "Run a command extension in the target tab; ARGS reach it as `args`."),
        live("keepalive", "keepalive [--now]", "Sign-ins kept from going idle (session.keepAlive): when each was last asked, what, whether it was still signed in, and when it is next due (--now: ask every one now, waking hours or not)."),
        data("keepalive add", "keepalive add URL [--signed-out PATTERN] [--every 6h] [--hours 8-22] [--page] [--also \"URL URL\"] [--weight N]", "Keep a site's sign-in from going idle: URL is a page only a signed-in person can open (an account page, or an API such as /api/v1/users/self). --signed-out: a pattern matching where a signed-out visit lands, if not another site or a sign-in page. --every: this site's usual interval (each wait varies around it). --hours: ask only between those local hours. --page: load it in a hidden page of Toque's own, scripts and all, for a site that needs it. --also: other pages a signed-in person opens there (full addresses or /paths), one picked per check by weight (the URL has --weight, default 2; others 1, or N:URL). Never signs in.", writes: true),
        data("keepalive remove", "keepalive remove URL|HOST", "Stop keeping that address (or every address on HOST) alive.", writes: true),
        live("relaunch", "relaunch [--from APP]", "Quit and start again (with --from, a new build copied over this one first), putting back every window, tab and scroll position, Claude's hidden ones and the front window too, without coming forward."),
        live("shot", "shot PATH [--toolbar | --full | --el LOCATOR | --labels]", "Save a PNG of the visible page (--full: the whole page; --el: one element; --toolbar: the whole window, toolbar included; --labels: the last snapshot's numbers drawn on their elements, taking a snapshot first if there is none)."),
        live("pdf", "pdf PATH", "Save the whole page as a PDF."),
        live("update", "update [--check]", "This version, and a newer one if there is one to download (`ui run app.update` opens its page). --check: ask GitHub now. A copy built from the code never asks."),
        live("bench", "bench [--rounds N] [--look mac,safari,flat,clear]", "Time the window in each look (look.window), in hidden windows of Claude's: opening one, resizing, switching tabs, focusing the address bar, changing look (ms, main thread to drawn; glass compositing on the GPU not counted)."),
        live("find", "find TEXT [--back] | find TEXT --tabs [--mine]", "Find text in the page; again for the next match. --tabs: every tab whose page has the text, with the lines that hold it."),
        live("zoom", "zoom [in|out|reset|PERCENT]", "Page zoom for this site (remembered).", writes: true),
        live("upload", "upload PATH... [ID]", "Answer the page's next file chooser with these files (clicking ID first if given)."),
        live("dialog", "dialog [accept|dismiss] [TEXT]", "Show the page's waiting alert, confirm or prompt, or answer it."),
        live("signin", "signin [USER | lNN]", "Ask the user (Touch ID) to sign in with a saved login for this site, or use the login allowed once from the user's phone; lNN names one login when several share a username. Claude never sees the password."),
        live("pin", "pin [lNN]", "Fill this page's PIN field, or its row of one-digit boxes, with a PIN saved in the password manager for this site (a login named with the word PIN, linked to the site by the user), after Touch ID unless logins are unlocked, or the login allowed once from the user's phone; lNN names one when several. Claude never sees it; never submits."),
        live("password new", "password new [USER] [--rules RULES] [--field LOCATOR] [--replace]", "Fill this page's new-password field (a sign-up) with a strong password made by the password manager, saved there for USER first (default: the email or username on the page). It meets the field's passwordrules and RULES, the requirements read on the page in passwordrules form (\"minlength: 12; required: lower; required: upper; required: digit; required: [!#$%*@?];\"). --field: the password field, on a sign-up that looks like a sign-in. Claude never sees it; never replaces a saved login without --replace, which replaces one that never signed in (a sign-up that refused it) or one that has (a password change or reset the user asked for), the old password kept in its history; never submits.", writes: true),
        live("password change", "password change [USER | lNN] [--rules RULES] [--undo]", "On a site's change-password page: fill the current password (Touch ID), make a new one, save it over the old and fill it in. Only for a change the user asked for; Claude sees neither, and nothing is submitted. --undo: the site refused it, so the old password is the saved one again."),
        live("signin code", "signin code [fill] [--wait] [--timeout SECONDS]", "Whether a sign-in code for this site has come by email or text in the last ten minutes, and from whom; `fill` puts it in the page's code field, never submitting. --wait: look until one comes (a minute, or --timeout)."),
        live("wall", "wall [add|remove [TAB]|sound TAB|close]", "The video wall: up to four tabs' videos in one window (only the video shows; one has the sound). add takes this tab (or --tab N); with no word, lists what is there."),
        live("dark", "dark [on|off|auto] [--brightness N] [--contrast N] [--sepia N] [--reset]",
             "Dark pages for this site: on, off or following the setting, and its own brightness, contrast and sepia (a number, or `default`; --reset clears all three).", writes: true),
        live("block", "block [on|off]", "Ad blocking for this site.", writes: true),
        live("blocked", "blocked", "What blocking did on this page: requests blocked, rules matched.") ,
        live("style", "style reload", "Re-apply per-site styles to open tabs."),
        live("download", "download [URL] [--timeout S]", "Download a link (or the page itself, a PDF the tab shows, say) with the tab's cookies, as Download Linked File does, and wait for it; prints where it went."),
        live("save", "save PATH", "Save the document the tab shows (a PDF, say) as the page itself reads it, without downloading it again; prints the path, size and type."),
        live("downloads", "downloads [wait|clear|cancel [ID]|retry [ID]] [--tab ID]", "Downloads (--tab ID: only those that tab started, this run; or wait for the running ones to finish; clear empties the toolbar list, as its Clear button does; cancel stops the newest running one (that tab's, with --tab), or download ID, as its Stop button does, and it can be retried; retry tries the latest failed one on the list again, or download ID, as its Retry button does)."),
        live("ui state", "ui state", "JSON snapshot of the windows, tabs, focus, open sheets and the Window menu's list."),
        live("ui menus", "ui menus", "The menu bar as it is now: every item in order, its key, and whether it is dimmed."),
        live("ui commands", "ui commands", "The window's command table: ids, menus and keys (user-only ones marked)."),
        live("ui run", "ui run ID [VALUE]", "Run a window command by id (see `ui commands`), as its key, menu or the palette would; VALUE answers one that asks."),
        live("ui palette", "ui palette [QUERY]", "What the palette (⌘K) lists for QUERY: commands, tabs, bookmarks and history, with their keys."),
        live("ui show", "ui show start|history|bookmarks|downloads|settings|blocking|ADDRESS", "Show a page of the browser in a background tab (--show brings it forward)."),
        live("ui window", "ui window ID [--close] [--move X,Y] [--resize W,H] [--front] [--fullscreen | --windowed]", "Window geometry and full screen."),
        live("quit", "quit", "Quit the app (the session is saved)."),

        // Data (works with the app closed).
        data("history", "history [WORDS] [--limit N] [--since DAYS] [--mine] [--text]", "Visits, newest first (--mine leaves out Claude's). --text: pages the user read whose text has all the words, with the passage (kept when history.text is on)."),
        data("actions", "actions [WORDS] [--since HOURS] [--limit N]", "What Claude did in the browser, newest first: each command, the page, the session and any error. A page only read is there once. The user sees the same under History > Show What Claude Did."),
        data("history forget", "history forget [URL] [--host H] [--since HOURS] [--older-than DAYS] [--all] [--apply]", "Delete visits by page, site (--host, with its subdomains), age or all (previews unless --apply); pages left with no visit or bookmark go too, and bookmarks, site settings and notes stay.", writes: true),
        data("history import", "history import chrome [--apply]", "Import Chrome's history (previews unless --apply).", writes: true),
        data("suggest", "suggest TEXT", "What the address bar would suggest for TEXT."),
        data("keywords", "keywords", "Keyword searches: a key typed before a space in the address bar searches that site (search.keywords); and the search boxes found on sites (OpenSearch), used as `site.com words` or the site and Tab."),
        data("keywords add", "keywords add KEY URL [--name NAME] | keywords add KEY --from SITE", "Add or replace a keyword search; URL has %s where the words go (--from: the search box found on that site).", writes: true),
        data("keywords remove", "keywords remove KEY", "Remove a keyword search.", writes: true),
        data("bookmarks", "bookmarks [WORDS] [--tag T[,T…]] [--folder F] [--agent | --all]", "The user's bookmarks whose address, title, note, summary or tags hold every word (--agent: Claude's, which stay out of his views; --all: both)."),
        data("bookmarks find", "bookmarks find WORDS [--limit N] [--fast]", "Bookmarks by meaning (\"that site about sleep and memory\"), best first; Apple's on-device model picks those that fit (--fast: sentence vectors only)."),
        data("bookmarks summarize", "bookmarks summarize ID | --missing [--apply] [--replace] [--file PATH|-]", "Fetch the page (or take its text from --file) and write a 2–3 sentence summary with Apple's on-device model (previews unless --apply).", writes: true),
        data("bookmarks show", "bookmarks show ID", "One bookmark with its note and summary."),
        data("bookmarks tags", "bookmarks tags", "Every tag and how many bookmarks carry it."),
        data("bookmarks add", "bookmarks add URL [--title T] [--tags A,B] [--note TEXT] [--folder F]", "Add a bookmark.", writes: true),
        data("bookmarks edit", "bookmarks edit ID [--title T] [--note TEXT] [--summary TEXT] [--tags A,B] [--folder F] [--to URL]",
             "Change a bookmark: why it was kept (--note), what it is (--summary), more tags.", writes: true),
        data("bookmarks tag", "bookmarks tag ID TAG… [--remove]", "Add tags to a bookmark (or take them off).", writes: true),
        data("bookmarks remove", "bookmarks remove ID", "Remove a bookmark (its page stays while history has it; Claude's notes are on the site, so they stay).", writes: true),
        data("notes", "notes [SITE|URL]", "Claude's notes on how to do things on websites (an AGENTS.md for sites), kept on the site: every site with notes or an adapter, or one site's in full (with the sites above and below it)."),
        data("notes add", "notes add SITE|URL TEXT [--file PATH|-] [--adapter NAME]", "Add a paragraph to Claude's notes on a site (a URL names its site); --adapter names the site adapter that drives it.", writes: true),
        data("notes set", "notes set SITE|URL TEXT [--file PATH|-] [--adapter NAME]", "Replace Claude's notes on a site.", writes: true),
        data("notes remove", "notes remove SITE|URL", "Take Claude's notes and the adapter off a site.", writes: true),
        data("carry export", "carry export FILE", "Write bookmarks, blocking rules, and choices about sites and searching to a file for another Toque (the iPhone's). No history, cookies or logins."),
        data("carry import", "carry import FILE [--apply]", "Bring in what such a file has and this Toque hasn't (previews unless --apply); nothing already here changes.", writes: true),
        data("bookmarks import", "bookmarks import chrome [--apply]", "Import Chrome's bookmarks (previews unless --apply).", writes: true),
        data("site", "site HOST [KEY [VALUE|unset]]", "Per-site settings, for the site and its subdomains: zoom, dark (and its brightness, contrast, sepia), block, popups, camera, microphone, location, autoplay, javascript, images, version, useragent, style, window, privacy, fingerprinting, mousemoves, gpc, safari, ghost. `site keys` lists them with their values.", writes: true),
        data("sites", "sites", "Sites with their own settings."),
        live("sync", "sync", "Whether bookmarks, history, tabs and choices are kept the same through iCloud, and with which devices. `settings set sync.icloud on` turns it on."),
        live("sync now", "sync now", "Send and fetch now, and say how it went."),
        live("sync tabs", "sync tabs [DEVICE]", "The tabs open on your other devices."),
        live("sync erase", "sync erase [--apply]", "Delete what Toque keeps in iCloud and turn syncing off on every device (previews unless --apply). What is on the devices stays there."),
        live("send", "send [URL] [--to DEVICE]", "Send a page (the target tab's, without URL) to your phone or another Mac, where it opens in a new tab. Needs syncing; --to can be left out when there is only one other device."),
        data("changes", "changes [SITE | --bookmark ID] [--limit N]", "Who changed what in the browser's records (site settings, notes, adapters, bookmarks), newest first."),
        data("backup", "backup", "A consistent copy of the browser's database in backups/, then older scheduled copies thinned (App Kit DATA rule 4; the app makes one a day by itself).", writes: true),
        data("doctor", "doctor [--check]", "Check the browser's database: SQLite's quick check, and that each bookmark's search vector matches its digest (stale or orphaned vectors are rebuilt or dropped; --check only reports and fails on them).", writes: true),
        data("hats", "hats", "The hats the app icon can wear; * marks the one it has (look.hat)."),
        data("hat", "hat NAME", "Put a hat on the app icon (same as `settings set look.hat NAME`).", writes: true),
        data("hat draw", "hat draw NAME FILE.png|DIR.iconset [--size PIXELS] [--full]", "Draw a hat's icon as a PNG (512 pixels unless --size; --full: the tile fills the square, for iPhone) or an .iconset folder for iconutil."),
        data("settings", "settings [get KEY | set KEY VALUE | unset KEY | docs | schema | path | file | write TEXT --base SHA]", "Settings (settings.json).", writes: true),
        data("logins", "logins [HOST]", "Saved logins: sites and usernames (and which sign in automatically), never passwords."),
        data("logins auto", "logins auto HOST on|off", "Turn automatic sign-in on or off for a site with one saved login (logins.autoSignIn). Only when the user asks in chat; signing in still needs the user's Touch ID unless logins are unlocked.", writes: true),
        data("signin routes", "signin routes", "Sign-in routes: the clicks that take a signed-out site to its sign-in page, and whether each is on (its sign-in host signs in automatically)."),
        data("signin route add", "signin route add FILE.json", "Install a sign-in route (or replace the one of the same file name); a route only clicks toward the sign-in page, and only for a site set to sign in automatically.", writes: true),
        data("signin route remove", "signin route remove NAME", "Remove a sign-in route.", writes: true),
        data("styles", "styles [HOST]", "Per-site styles (CSS and scripts in the sites folder)."),
        data("styles set", "styles set HOST css|js (TEXT | --file PATH) [--note WHY]", "Write a site's CSS or script (replaces it).", writes: true),
        data("styles remove", "styles remove HOST [css|js]", "Delete a site's CSS or script.", writes: true),
        data("rules", "rules", "The user's own blocking rules (uBlock syntax), numbered."),
        data("rules add", "rules add RULE [--note WHY]", "Add a blocking rule; the app recompiles.", writes: true),
        data("rules remove", "rules remove N", "Remove rule N.", writes: true),
        data("paywalls add", "paywalls add SITE [--hide SELECTOR] [--note WHY]", "Add a news site to the user's rules: forget its count of articles read, or hide the box over the page. (Many sites at once: a site list, `lists add`.)", writes: true),
        data("clean", "clean URL [--from PAGE]", "What Toque would load for URL: tracking parameters removed, redirect links skipped (from the lists)."),
        data("lists", "lists", "Filter lists: which, how many rules, when updated."),
        data("ext", "ext [NAME]", "Extensions: page scripts and commands in the extensions folder (NAME shows one)."),
        data("ext add", "ext add NAME (CODE | --file PATH) [--match HOSTS] [--world page|isolated] [--run-at start|end] [--frames all] [--when KEY=V|V] [--command] [--title NAME] [--note WHY]",
             "Add or replace an extension: a script for pages on HOSTS (with --when, only where a site switch has one of those values, e.g. safari=full|plain), or with --command one to run with `ext run` (no rebuild). --title: what Settings calls it.", writes: true),
        data("ext remove", "ext remove NAME", "Remove an extension.", writes: true),
        data("ext on", "ext on NAME", "Turn an extension on again.", writes: true),
        data("ext off", "ext off NAME", "Turn an extension off and keep it. (A service the user connected, listed with these in Settings, is the user's to switch.)", writes: true),
        data("lists for", "lists for URL [--code]", "What the lists do on a page beyond blocking requests: boxes hidden there, styles, smart hiding and page scripts (--code: the script as it runs)."),
        data("lists add", "lists add FILE.txt [--check]", "Add a site list (docs/SITE-LISTS.md), or replace the one of the same file name: what to block, hide or forget on the sites it names. A file with any line Toque doesn't know is refused, with the lines. --check only reads it.", writes: true),
        data("lists remove", "lists remove NAME", "Take off a site list.", writes: true),
        data("lists update", "lists update", "Download and convert the filter lists now (the app recompiles).", writes: true),
        data("lists convert", "lists convert [--skipped]", "Convert the lists already downloaded again, fetching nothing. --skipped prints the rules Toque can't use, with why.", writes: true),
        data("batch", "batch [--file PATH] [--keep-going]", "Run several commands in one call, one a line (from --file or standard input; `#` starts a comment), stopping at the first that fails unless --keep-going; --json gives a list of results, --tab applies to each."),
        data("commands", "commands", "This catalogue (`ui commands` has the window's command table)."),
        data("adapters", "adapters", "Installed site adapters: commands that know one website (a chat, a shop, a course site…) and drive it through toque; run one as `toque NAME ARGS…`."),
        data("adapter add", "adapter add FOLDER", "Install the site adapter in FOLDER (its adapter.json names it and its command).", writes: true),
        data("adapter remove", "adapter remove NAME [--data]", "Uninstall a site adapter (its folder is left alone); --data deletes its data too.", writes: true),
        data("adapter data", "adapter data NAME [--clear]", "Where a site adapter keeps its own data (maps, cursors, short-lived copies) and what is there; --clear deletes it.", writes: true),
        data("help", "help [COMMAND]", "Usage."),
    ]

    /// The longest catalogue name that starts the argument list ("bookmarks add" before "bookmarks").
    public static func match(_ argv: [String]) -> (CommandInfo, [String])? {
        for n in [3, 2, 1] where argv.count >= n {
            let name = argv[0..<n].joined(separator: " ")
            if let c = commands.first(where: { $0.name == name }) { return (c, Array(argv[n...])) }
        }
        return nil
    }

    public static var helpText: String {
        var lines = ["usage: \(Brand.cli) COMMAND [ARGS] [--json] [--as ACTOR] [--tab ID|front] [--out PATH]", "",
                     "Live commands work in Claude's target tab (`tab`, `open`, `new` set it). Without one, `open` makes a",
                     "hidden window of Claude's own, reading commands look at the front tab, and clicks and typing refuse.",
                     "Nothing comes to the front unless --show or `show`. --out PATH writes what a command prints to a",
                     "file instead (a big page need not pass through the caller).", ""]
        func row(_ c: CommandInfo) -> String {
            c.usage.count <= 40 ? "  " + c.usage.padding(toLength: 40, withPad: " ", startingAt: 0) + " " + c.summary
                                : "  " + c.usage + "\n  " + String(repeating: " ", count: 41) + c.summary
        }
        lines.append("Live (the running app; started in the background if needed):")
        for c in commands where c.live { lines.append(row(c)) }
        lines.append("")
        lines.append("Data (works with the app closed):")
        for c in commands where !c.live { lines.append(row(c)) }
        lines += Adapters.helpLines
        return lines.joined(separator: "\n")
    }
}

/// Per-site settings and their allowed values.
public enum SiteSettings {
    public static let keys: [(String, [String], String)] = [
        ("zoom", [], "Page zoom as a percentage (25–500)."),
        ("dark", ["on", "off"], "Dark pages here regardless of the setting."),
        ("dark.brightness", [], "Dark pages brightness here (50–150)."),
        ("dark.contrast", [], "Dark pages contrast here (50–150)."),
        ("dark.sepia", [], "Dark pages sepia here (0–100)."),
        ("block", ["on", "off"], "Ad blocking here."),
        ("paywalls", ["on", "off"], "Whether paywalls are blocked here (unset: the blocking.paywalls setting). On, with the setting off, blocks them on this site alone. The lists are converted again, a few seconds; then reload the page."),
        ("agentfiles", ["allow", "block"], "Files the site writes for AI agents (llms.txt, agents.txt) in Claude's tabs (unset: the agents.ignoreFiles setting)."),
        ("text", ["keep", "never"], "Whether the text of pages read here is kept for searching history (unset: the history.text setting)."),
        ("popups", ["allow", "block"], "Pop-ups that open without a click."),
        ("camera", ["allow", "deny", "ask"], "Camera access (asked the first time if unset or ask)."),
        ("microphone", ["allow", "deny", "ask"], "Microphone access (asked the first time if unset or ask)."),
        ("location", ["allow", "deny", "ask"], "Location access (asked the first time if unset or ask)."),
        ("http", ["ask", "allow"], "Whether pages here open without encryption (plain http) unasked. Unset or ask: WebKit's warning comes first; Continue there sets allow. This Mac and the local network are never asked about."),
        ("apps", ["*"], "Kinds of address pages here hand to another app without asking, separated by spaces (mailto zoommtg). Unset: Toque asks each time."),
        ("downloads", ["allow", "deny", "ask"], "Downloads a page here starts without a click (asked the first time if unset or ask). One the user clicked for always starts."),
        ("autoplay", ["allow", "no-sound", "click"], "Video and sound here: play by themselves, play only silently, or wait for a click (unset: the autoplay setting)."),
        ("javascript", ["on", "off"], "The page's own scripts here (off: they do not run; Toque's own still do). From the next page load."),
        ("images", ["on", "off"], "Pictures here (off: not loaded). From the next page load."),
        ("version", ["desktop", "mobile"], "Which version of the site to ask for: mobile tells it this is an iPhone (unset: desktop). For sites whose desktop page is worse. From the next page load."),
        ("useragent", ["*"], "The user agent sent here, as text (unset: Toque's own, Safari's). From the next page load."),
        ("style", ["on", "off"], "The site's own CSS and script from the sites folder."),
        ("window", ["real", "plain"], "Where the page is told the window is (outerWidth, screenX…): plain (unset) gives the page's own size plus a toolbar at the screen's corner, real the true place, for sites whose checks need it."),
        ("privacy", ["safari", "private-safari"], "What pages here can read about this Mac (unset: the privacy.level setting; private windows private-safari): safari, as ordinary Safari, for a site that breaks under the protections, or private-safari, as Safari's Private Browsing. From the next page load."),
        ("fingerprinting", ["on", "off"], "WebKit's fingerprinting protection here unless the site is private-safari (noise in canvas, audio and WebGL readback, the window's size as the screen; unset: on, unless the privacy.level setting is safari). Off for a site that breaks under it. From the next page load."),
        ("mousemoves", ["allow", "block"], "Whether pages here are told when the mouse moves with no button held (unset: allowed, unless the privacy.blockMouseMoves setting is on). From the next page load."),
        ("gpc", ["on", "off"], "Global Privacy Control here (Sec-GPC and navigator.globalPrivacyControl; unset: the privacy.globalPrivacyControl setting, off as in Safari). From the next page load."),
        ("safari", ["full", "plain", "off"], "How much of Safari's own extras (window.safari, ApplePaySession) pages here get: full, plain (a simpler version, for a site that has trouble with the full one) or off, which also says Toque's name in the user agent (unset: the privacy.looksLike setting, full for safari and off for toque). From the next page load."),
        ("ghost", ["never", "act", "always"], "Whether Claude's hidden windows of this site go on screen, invisible (a ghost), so the page draws: never (unset: Claude's windows stay hidden even while it clicks and types), act (a ghost for each click, key or script, hidden again after 30 seconds idle), always (a ghost while open, for sites that stall when hidden)."),
    ]

    /// What an unset key means, where an extension's `@when` asks (hopper#2108) and for the core's own use.
    public static func fallback(_ key: String) -> String? { key == "safari" ? (Settings.string("privacy.looksLike") == "toque" ? "off" : "full") : nil }

    /// Allowed values of the numeric settings.
    public static let ranges: [String: ClosedRange<Double>] = [
        "zoom": 25...500, "dark.brightness": 50...150, "dark.contrast": 50...150, "dark.sepia": 0...100,
    ]

    public static func validate(_ key: String, _ raw: String) throws -> Any {
        guard let def = keys.first(where: { $0.0 == key }) else {
            throw CoreError("no site setting \(key); one of: \(keys.map(\.0).joined(separator: ", "))")
        }
        if def.1.isEmpty {
            let range = ranges[key] ?? 0...1000
            guard let n = Double(raw.replacingOccurrences(of: "%", with: "")), range.contains(n) else {
                throw CoreError("\(key) is a number from \(Int(range.lowerBound)) to \(Int(range.upperBound))")
            }
            return n
        }
        if def.1 == ["*"] {
            guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { throw CoreError("\(key) is text (or unset)") }
            return raw
        }
        guard def.1.contains(raw) else { throw CoreError("\(key) is one of: \(def.1.joined(separator: ", "))") }
        return raw
    }
}
