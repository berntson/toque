# Using Toque

The browser as a person uses it. Its menus and keys are in [keys.md](keys.md), saved logins in
[LOGINS.md](LOGINS.md), and what Claude does with `toque` in [DRIVING.md](DRIVING.md).

## Installing

**Downloaded:** open the disk image and drag Toque to Applications. For the `toque` command, which you and your agent use to drive it:

```
mkdir -p ~/.local/bin && ln -sfn /Applications/Toque.app/Contents/Helpers/toque ~/.local/bin/toque
```

When there is a newer version worth getting (0.4, not a small 0.3.1, which Check for Updates in the Toque menu finds), a downloaded Toque says so on the start page and in the Toque menu; get it, quit Toque, and drag
the new one over the old. Your history, bookmarks and logins stay.

**Built from the code:** after `scripts/build.sh`, put the app and its command where your Mac will find them:

```
ditto build-mac.noindex/Toque.app ~/Applications/Toque.app
mkdir -p ~/.local/bin && ln -sfn "$PWD/bin/toque" ~/.local/bin/toque
```

Keep one or the other: if you had the download, quit it and delete it from Applications first. They are the same app to macOS, so
your history, bookmarks and logins stay.

If your Mac then says `toque: command not found`, add `~/.local/bin` to the places it looks, and open a new terminal:

```
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

**If you build it often,** give it a certificate, or macOS takes each build for a new app and asks again about saved logins, the camera
and so on. A free Apple account will do: in Xcode, Settings › Accounts, add yours, then Manage Certificates › + › Apple Development. `scripts/build.sh`
finds it by itself.

**Tell your agent.** So that it reaches for Toque in any folder, put this in its general instructions (`~/.claude/CLAUDE.md` for Claude Code),
with the path to your copy:

```
For anything on the web use my browser, Toque, with the `toque` command. Read PATH/docs/DRIVING.md first; `toque help` lists the commands.
```

Saved logins are kept in your Mac's keychain (File › Saved Logins…); you can import them from Apple Passwords.

## Changing it and keeping up

Ask your agent, in the folder with the code; it will find [AGENTS.md](../AGENTS.md) there. After a change:

```
scripts/build.sh
toque relaunch --from build-mac.noindex/Toque.app
```

The second line puts the build in place of the running app and brings your windows back. To try one without touching your browser, put
`TOQUE_HOME=/tmp/toque-try` before `bin/toque` as in the README.

Commit your changes to your own copy. To take newer code, merge it, then build again:

```
git pull --no-rebase origin main
```

That is for a copy cloned straight from the original. If you made a fork on GitHub, run `git remote add upstream ADDRESS` once, with the
original's address, and pull from `upstream` instead of `origin`.

Your agent can settle a conflict. You will meet fewer if what is only yours stays out of the core: settings, site styles, extensions and
[bolt-ons](BOLT-ONS.md) are never touched by an update. A copy built from the code doesn't say when there is something newer.

## The basics

Open **Toque** from `~/Applications`. Tabs are macOS window tabs (⌘T, ⌘W, ⇧⌘T to reopen a tab or a whole window,
⌘1–9). The address bar takes an address, a host or a search, and suggests bookmarks and pages
you have visited. As in Safari, a site you have been to whose name starts with what you typed is
the top hit ("the" → theverge.com, "x" → x.com): the bar fills in the rest of its name in grey, Return opens it and
the site slides to the middle of the bar; otherwise Return searches. `toque address TEXT [--enter]`
types into the bar as you would and prints the suggestions and the grey completion. Search-result
pages are left out of the suggestions. The start page, history (⌘Y), bookmarks (⌘D adds one), downloads (⌥⌘L) and
blocking pages are the browser's own `browser://` pages. The History menu lists the ten pages you
opened last and the Bookmarks menu your bookmarks (⌘-click opens one in a new tab). Settings (⌘,) is App Kit's preferences
window: categories down the left and a search that forgives typos ("dwnload" finds Download
folder), with every command's keys under Keyboard. It edits `settings.json`, keeping its comments;
`toque settings file` and `toque settings write TEXT --base SHA` do the same from the command line.
Windows and tabs come back after quitting.

## Settings for one website

Settings › Websites sets the page zoom for all sites, and for each site its own zoom, dark pages, ad
blocking, pop-ups, autoplay, camera, microphone and location: the sites open now first, then those you
have changed. Below them, Cookies and website data lists every site that keeps something on this Mac;
Remove takes all of one site's data away, which also signs you out there.

## History

History is kept for good unless Settings › General › Keep history for says otherwise. Older visits then
go once a day, just after the daily backup, which still holds them for a while.

To find a page by what it said, turn on Settings › General › Search the text of pages you read; the history page then
also looks in the text of pages opened from then on ([PRIVACY.md](PRIVACY.md) says what is left out).

## Your other devices

In a copy signed for iCloud, Settings › General › Sync with your other devices keeps bookmarks, history, blocking rules and choices
the same on your Macs and iPhones. The History menu lists the tabs open on the others, and File › Send to opens the page you
are on over there. [SYNC.md](SYNC.md) says what goes, what never does, and what a copy of your own needs.

## New tabs

The start page shows a clock, the date and a line of text. ⌘K and "New Tab Page…" switches to a
blank page or the old one with search, links and recent pages; "New Tab Background…" picks plain
or a quiet sky that follows the time of day; "New Tab Text…" a greeting, a short quotation, one
of your own lines (`start.lines`) or nothing. `start.name` adds a name to the greeting.

## Bookmarks

Bookmarks are kept by tags and notes rather than folders (folders still work). A bookmark can carry tags,
a note on why it was kept and a summary of what it is, each marked with who wrote it, so Claude
can leave notes too. browser://bookmarks filters by tag and searches by words and by meaning:
`toque bookmarks find "that article about sleep and memory"` finds a page from a loose
description, all on the Mac: Apple's on-device model guesses what the page would say (a likely
title and its key terms), sentence vectors rank every bookmark against the description and that
guess, and the model then reads the best 30 and picks the ones that fit (`fits`). About two
seconds; `--fast` uses only the vectors (instant, much weaker). On the made-up set in
`test/bookmark-search.json` (101 bookmarks, 25 loose queries; `scripts/bookmark-eval.sh`) the
right page comes first for 19 of 25 queries and in the top three for 21 (vectors alone: 7 and 9).
`toque bookmarks summarize ID` (or `--missing`) fetches the page and has the on-device model write
a two- or three-sentence summary, marked as Toque's; it previews unless `--apply`, and never
writes over someone else's summary without `--replace`. A page you bookmark with ⌘D is summarized
by itself a few seconds later, from the tab's reader text (`bookmarks.summarize`, on by default). For a page that only loads in a tab, read
it in a tab: `toque read | toque bookmarks summarize ID --file - --apply`. Summaries are searched
too, so a summarized bookmark is much easier to find. `toque bookmarks tag ID TAG…`,
`bookmarks edit ID --note … --summary …`, `bookmarks tags`, `bookmarks show ID`.

To take bookmarks, rules and choices about sites to another Mac or [the iPhone app](IPHONE.md), `toque carry export FILE`
writes a file and `toque carry import FILE --apply` adds what is missing there. Nothing already there changes, and no
history, cookies or logins go along.

## Without an address bar

`address.bar` off (Settings › General) leaves only the tabs, and
⌘L, ⌘O or ⌘T opens a box over the page to type an address or a search, with the same suggestions.

## The toolbar

The toolbar holds only the address bar. View > Customize Toolbar… (or right-click the
toolbar) adds back, forward, reload, the bookmark star, the login key, the moon or the shield;
the choice is kept in settings.json as `toolbar` (`toque settings set toolbar "back, address, shield"`).

## Like Safari

The address bar shows just the site until you click into it (`address.full`
shows the whole address), with a thin loading line along its bottom; the link under the mouse
shows at the bottom left. Tabs show the site's icon and a speaker while they play sound (click it
to mute). Right-click a link for Open Link in New Tab or New Window, Download Linked File, Copy
Link and Share. Also: Show Reader (⇧⌘R), Show All Tabs (⇧⌘\), New Private Window (⇧⌘N; no
history, its own cookies), Pin Tab (stays at the left, keeps the site's name, opens other sites
in new tabs, ⌘W moves on), Mute Tab, Picture in Picture, Translate Page (macOS's own
translation, on the Mac; run again for the original), Copy Page Address (⇧⌘C) and Share….

## Downloads

As in Safari, a downloads button appears at the end of the toolbar once something
downloads; its circle fills as the download runs. Click it (or ⌥⌘L) for the list, laid out like Safari's: each file's icon, progress, stop,
show in Finder (double-click opens a finished file), and Clear, after which the button goes away.
The full history stays at browser://downloads; `toque downloads clear` empties the list and `toque downloads cancel [ID]` stops one, as Stop there does.
`toque download [URL]` downloads a link, or the page itself (a PDF the tab shows), with the tab's
cookies and prints where it went.

## Video wall

View › Add Video to Wall moves a tab's video into the Video Wall, an ordinary tab
(browser://wall, with its address bar; drag it out, or make it full screen with ⌃⌘F) holding up to
four videos: one fills it, two sit side by side, three as one large and two small, four as a grid.
Only the video shows, even when the site plays it inside an embedded player. One video plays with
its sound; with more, all are silent until you turn one on. Over a video, a small bar shows play or
pause, sound, only this video (and back to all), and remove; it sits just below the picture when
there is room. The tab it came from keeps a note with Bring Back and Show Wall; closing the wall's
tab, or going elsewhere in it, puts each page back. `toque wall` does the same (`wall add`,
`wall remove TAB`, `wall sound TAB`, `wall close`).
Picture in Picture also finds a video inside an embedded player; macOS allows only one at a time.
Its slider seeks through the page's Media Session, so Toque keeps a seek handler of its own that
moves the video even when a site's (X's) does not.

## Look

⌘K then "Style…", "Colours…" or "Light or Dark…": the user's shared Themes (the same
styles and colour themes as the author's other apps), shown live while you choose. Apple, the default, is
the closest to Safari; the browser's pages, the palette and the address bar follow it. "Window
Look…" changes the window around the page: Mac (the toolbar as it was), Safari (Safari 26's
buttons and address capsule), Flat (Claude's colours, no glass) or Clear (flat, with the page
blurred under the bar). `toque bench` times each.

## The hat

The icon is a toque, and it can wear another hat: ⌘K then "Hat on the Icon…" (the Dock
changes as you move through the list), Settings › Appearance, or `toque hat NAME`. Canada, Maple
Leafs, Québec, Newfoundland, Alberta, Hudson's Bay, U of T, U of A, Princeton, USA, Sweden, Norway
and Finland (`toque hats`). Most are just their colours; Canada and the Maple Leafs keep a leaf, Québec a fleur-de-lis and the USA its stars, and Princeton has a P. Blue hats sit on a paler, icy tile so they stand out. A Dock tile plug-in keeps the hat in the Dock while the app is closed.

## The palette (⌘K)

Type part of any command's name, an open tab, a bookmark or a page from your
history, and press Return. Every menu command is in it, with its key, plus a few that live only
there.

## Ad blocking

The uBlock Origin and AdGuard filter lists (ads, privacy, cookie notices and other
annoyances) are downloaded daily, and Toque's own code turns them into WebKit's rules. Each rule
says which sites it is for, so nothing is chosen by hand; `toque lists for URL` shows what applies to a page. Beyond what a Safari blocker can do,
the in-page fixes (scriptlets) run before a page's own code, and pages cannot turn them off. The
shield (in the toolbar, if you add it) or "Turn Off Blocking on This Site" (View menu) turns blocking off for a site. To get rid of something the lists miss, show
Claude a screenshot: it can add a rule, or a site's own CSS or script, and check the result.
The lists are uBlock Origin's defaults (its full lists, as uBlock itself loads them; EasyPrivacy,
Peter Lowe's servers, URLhaus malware) with AdGuard's Base, Tracking Protection, Annoyances and
Social Media lists; `toque lists` shows every list in use, and Settings > Privacy switches the optional ones.

## Privacy beyond blocking

WebKit already blocks third-party cookies and keeps each site's cache
apart. If a web app you use keeps asking you to sign in because of that (Microsoft Teams, for one), Settings ›
Advanced › Sign-ins can let its sign-in service work inside that one site. On top of that, switched in Settings › Privacy:

- **Clean links** (on). Tracking parameters come off every address before it loads (AdGuard's URL
  Tracking list and uBlock's privacy list: some 2,800 rules, from `utm_` and `fbclid` to Amazon's
  `pd_rd_r`), and redirect links go straight to their destination: Google results, Facebook,
  YouTube, Outlook safe links and the 200-odd uBlock knows. `toque clean URL` shows what Toque would
  load; a `$removeparam` rule in your own rules works too.
- **Secure connections** (on). A site loads over https when it can. Before one that has only http, Toque asks; Continue
  remembers the site. A page that came without encryption says "Not Secure" before its name in the address box. This Mac and devices on your own network
  open without the question.
- **Fingerprinting protection** (standard). Canvas, audio and WebGL readings carry a little noise, new
  each session. Strict is all of Safari's Private Browsing protections, and breaks a few sites.
- **Following the mouse** (off to begin with: "Keep sites from following the mouse"). Some sites record how you move
  the mouse, even where you never click. With this on, pages are not told the mouse moves unless a button is held.
  Clicks, dragging, drawing and most menus work; a map, chart or video player that follows the pointer may not. View › Let
  This Site Follow the Mouse allows it for one site. A page still learns which of its parts the pointer enters.
- **Private windows** keep no history, always use the strict level, and never send what you type to the
  search engine for suggestions. Zoom, dark pages, blocking and permission answers you change in one are
  forgotten when it closes (Settings, Privacy, can keep them).
- **Global Privacy Control** (off, as in Safari). Tells every site not to sell or share your data, a
  legal opt-out in some places (California, Colorado and others).

## Files for AI agents

Some sites publish instructions for AI agents (`llms.txt`, `agents.txt`). Claude's tabs do not open
them, whether by address, link, redirect or download; yours do. Settings › Advanced › "Ignore files
sites write for AI agents" turns this off, and `toque site HOST agentfiles allow` lets Claude read
one site's. An ordinary page can hold instructions too, so whatever `toque` prints from a page is
labelled as the site's words, not to be obeyed.

## Dark pages

Dark Reader is built in: pages go dark when the Mac is in dark mode (or always, or
never; a setting). ⇧⌘D (or the moon, if it is in the toolbar) overrides it for a site. Brightness, contrast and
sepia are settings, and each site can have its own: ⌘K, type "bright" (or "contrast", "sepia"),
then move through the levels and watch the page change; Return keeps one, Esc puts it back.
