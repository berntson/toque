# Toque for iPhone

The same browser core as the Mac's, with a window made for a hand, and the ad blocker for Safari as well.
It is SwiftUI around WKWebView, in `ios/`; everything that is not a window comes from `Sources/BrowserCore`.
First built on 23 December 2026. It reaches a phone straight from Xcode's tools or through TestFlight (*Building* below); until 24 December it had run
only in Apple's simulator.

## What it does

- **Tabs.** A grid of them, private tabs, reopen closed, a swipe along the bar for the next, a swipe up for all.
  The page shrinks into its card there and grows out of the one picked (`TabZoom.swift`), as in Safari; with Reduce Motion it fades.
  They come back after iOS ends the app. A tab left alone gives its memory back and reloads when looked at.
- **Ad blocking**, by the same engine and lists: requests, boxes, smart hiding and scriptlets. All the cases in
  `test/blocking` pass here as they do on the Mac. URLhaus is left out: it is half of all the rules, for
  programs an iPhone would not run. Lists update daily when the app is opened.
- **Dark pages**, reader, find, zoom, the desktop version, tracking taken off links, a site's own choices.
- **Bookmarks** with tags, notes and summaries; history; downloads (in Files, under On My iPhone › Toque).
- **One field** for addresses, searches, keyword searches, history and open tabs, above the keyboard.
- **Handoff** to the Mac, the share sheet, and links as `toque://open?url=…` or `toque://open?search=…`.
- **Shortcuts and Siri**: Open Page, Search the Web, and *Run a Toque Command*, which is the `toque` command
  for everything that needs no window (`bookmarks find sleep`, `site example.com dark on`).

## In Safari

Settings › Blocking in Safari opens the way there. In Settings › Apps › Safari › Extensions, turn on **Toque**
(with All Websites set to Allow) and each of its blockers.

- Safari holds a content blocker to 150,000 rules, so there are eight, `Blocker0` to `Blocker7`, one for each file
  the app writes (`Blocklists.writeSafari`). They are one source file; the number at the end of the bundle
  identifier says which file. A blocker without a file blocks nothing.
- The web extension does the rest: the app's half (`ios/Safari/Handler.swift`) looks the page up in the converted
  site rules, the script half hides and runs scriptlets. All of the scriptlets are one file, made at build time by
  `scripts/ios-scriptlets.py`, because an extension may not run text as code.
- Where blocking is off for a site in Toque, it is off in Safari too.
- A page's own scripts can run before the extension is answered (some 10 ms, a second on Safari's first page), so the
  few scriptlets that must stop an inline script cannot always do it there. Toque itself has no such gap.

## With the Mac

In a copy signed for iCloud, Settings › Sync with iCloud keeps bookmarks, history, tabs and choices the same on both, and
sends pages from one to the other: [SYNC.md](SYNC.md). Without it, or to do it once, there is a file.

## From the Mac

`toque carry export FILE` writes the bookmarks, blocking rules, keyword searches and choices about sites, dark pages
and searching; AirDrop it, or use Settings › Bring In from Mac. The other way is Send to Mac, then
`toque carry import FILE` (a preview; `--apply` does it). Only what is missing is added, and nothing is changed.
No history, cookies, logins or anything about signing in goes along (`Carry.swift` has the list).

## Not there

- **An agent in the window.** iOS lets no app be driven from outside, in the background or otherwise. Shortcuts can
  open pages and run the data commands.
- **Fingerprinting protection.** The Mac turns on WebKit's own by a private method; the App Store allows only public ones,
  and there is no public one (checked in the iOS 27.3 headers). `site HOST fingerprinting` is kept and carried, but does nothing here.
- **Following the mouse** (`privacy.blockMouseMoves`): a finger only moves while it touches, so there is nothing to hide; `site HOST mousemoves` is kept and carried.
- **Saved logins** from the Mac's password manager. iPhone's own password filling works in pages.
- **Being the default browser.** Apple grants the entitlement on request
  (`com.apple.developer.web-browser`); without it Toque is not in that list. Passkeys in pages need it too.

## Building

There is no ready-made iPhone app to download, as there is for the Mac: Apple lets an app onto other people's phones only
through the App Store or TestFlight. So you build it, on a Mac, and sign it with your own Apple account. A free one will do.

You need Xcode 27 itself, not only its Command Line Tools, with its iOS part (Xcode › Settings › Components), and for a phone, iOS 26.2 or later.
The scripts use a simulator called iPhone 17; `scripts/ios.sh run "iPhone 18 Pro"` uses another (`xcrun simctl list devices available`).

```
scripts/build.sh            # the Mac side; its `toque` draws the icon
scripts/ios.sh run          # build for the simulator, install, open
scripts/ios-check.sh        # the checks, about 20 seconds
scripts/ios.sh testflight   # the last commit to TestFlight, for the account's own testers
scripts/ios.sh testflight --outside   # the same, in a build other people can be invited to
scripts/ios.sh phone        # onto your iPhone, by cable or on the same network (see below)
scripts/ios.sh phone --no-safari   # the same without the app group: everything but blocking in Safari
```

`ios/Toque.xcodeproj` is written by `scripts/ios-project.py`: change that, not the project. New files in `ios/Toque`
are picked up by themselves.

**Your own copy, on your own iPhone.** Apple lets one account sign an app ID, and the one in the code is the author's.
The simulator doesn't mind; a phone does. Once:

1. Sign in to your Apple account in Xcode (Settings › Accounts), and turn on Developer Mode on the phone
   (Settings › Privacy & Security).
2. Make `ios/Mine.xcconfig`, which Git leaves alone, so that pulling newer code never touches it:

   ```
   TOQUE_APP_ID = com.example.toque
   DEVELOPMENT_TEAM = ABCDE12345
   ```

   The extensions and the app group take their names from the app ID.
3. `scripts/ios.sh phone --no-safari` installs everything but blocking in Safari.
4. For blocking in Safari too, the app group needs registering, and `xcodebuild` won't do it: open `ios/Toque.xcodeproj`
   and, under Signing & Capabilities, tick the group for Toque, ToqueSafari and each Blocker. Or do it at
   developer.apple.com/account (Identifiers: register the App Group, then choose it in each app ID's App Groups).
   Then `scripts/ios.sh phone`.

Settle on the app ID before the first `phone`: Apple lets a free account make ten in a week, and this app with its extensions uses all ten.
With a free Apple account an app stops opening after seven days, until it is installed again; a paid membership gives a year.

**TestFlight.** `testflight` needs a paid membership. It signs with the same app ID and team as the account signed in to Xcode,
registers the app IDs with Apple by itself (not the app group: step 4), and uploads. The app needs an entry on App Store
Connect first, made once by hand, with an internal testing group. Internal builds are never reviewed and never public.
A build made with `--outside` can also go to an external group: Apple reviews the first one of each version, and wants
a description, a contact and notes for the reviewer (the app's TestFlight page, *Test Information*).
What Apple's checks want is in the project: privacy manifests (`PrivacyInfo.xcprivacy`; add a reason there before using
another of the calls Apple lists), all four ways up on iPad, an icon without transparency, and no private methods
(`testflight` looks for the WebKit one that used to be here).

`ios-check.sh booted --safari` runs the blocking cases in Safari, once the extensions are turned on in the simulator.
In the iOS 27.2 simulator the helper Safari loads content blockers with (`ContentBlockerLoader`) does not start, for
any app, so there only the web extension can be tried: 102 of 124 pass, 14 of the rest being requests the blockers
would stop and 8 the inline scripts above. The blockers' files are checked by compiling them with WebKit.

## The files

| File | Holds |
|---|---|
| `ToqueApp` | The scene, links in, Handoff |
| `Phone` | The state of it all: tabs, sheets, what is saved |
| `PhoneTab` | One web view and its answers to WebKit |
| `PhoneContent` | Rule lists, scripts and dark pages put into pages; what Safari is given |
| `BrowserScreen` | The page, the bar, the two menus, questions from pages |
| `SearchScreen`, `Screens`, `SettingsScreen` | The field; the start page, tabs, bookmarks, history, downloads; settings |
| `Shortcuts`, `Downloads`, `Icons` | As named |
| `Trial` | Debug builds only: steps from a file, for `ios-check.sh` |

What took finding out:

- A menu that opens over buttons in a `GlassEffectContainer` loses the taps on its rows above them. The bar uses plain
  glass buttons without one.
- The converted lists are in the app group, where the extensions read them. The database is not: iOS ends an app that
  goes to sleep holding a lock in a shared folder.
- WebKit's compiler takes a few hundred MB for each list, so they are prepared one at a time (423 MB at most, 50 MB after).
- A page that asks for the whole screen (`viewport-fit=cover`, as Google's results do) gets no room for the clock from
  WebKit. `PageWeb` gives it some, in two places that are both needed: `obscuredContentInsets` for where the page is laid
  out, and the scroll view's own adjustment for how far it scrolls.
