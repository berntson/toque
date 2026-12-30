# Keys and commands

The window's command table (`Sources/ToqueApp/App/UICommands.swift`) drives the menus, the keys, the
toolbar and the palette (⌘K). `toque ui commands` prints it, and `toque ui run ID [VALUE]` runs any
command as its key would, and `toque ui menus` prints the menu bar as it stands, dimmed items marked, except the ones marked "user only". Change a key in `settings.json`:

```
toque settings set keys '{"dark.toggle": "cmd+shift+k"}'
```

Keys are written `cmd`, `shift`, `alt` and `ctrl` joined with `+`, then the key.

In the palette, a prefix narrows the list: `>` commands, `#` open tabs, `*` bookmarks and history,
`@` the headings on this page (choose one to scroll to it).

## App

| Command | Id | Key |
|---|---|---|
| Settings… | `app.settings` | ⌘, |
| Check for Updates, or Get Toque VERSION… (a downloaded copy only) | `app.update` | |
| Set as Default Browser… (user only; gone once it is) | `app.default` | |
| Quit Toque | `app.quit` | ⌘Q |

## File

| Command | Id | Key |
|---|---|---|
| New Tab | `tab.new` | ⌘T |
| New Window | `window.new` | ⌘N |
| New Private Window | `window.private` | ⇧⌘N |
| Open Location… | `address.focus` | ⌘L |
| Open Location (second key) | `address.open` | ⌘O |
| Close Tab (a pinned tab moves on instead) | `tab.close` | ⌘W |
| Share… | `page.share` | |
| Close Window | `window.close` | ⇧⌘W |
| Export as PDF… | `page.pdf` | ⌥⌘P |
| Print… | `page.print` | ⌘P |
| Sign In… (user only) | `login.signin` | ⌥⌘A |
| Unlock Logins (user only) | `login.unlock` | |
| Lock Logins (user only) | `login.lock` | |
| Saved Logins… (user only; without a password manager) | `login.saved` | |

## Edit

| Command | Id | Key |
|---|---|---|
| Find… | `find.show` | ⌘F |
| Find Next | `find.next` | ⌘G |
| Find Previous | `find.previous` | ⇧⌘G |
| Copy Page Address | `page.copyAddress` | ⇧⌘C |

## View

| Command | Id | Key |
|---|---|---|
| Search and Commands… (the palette) | `palette.show` | ⌘K |
| Reload Page | `page.reload` | ⌘R |
| Show Reader | `page.reader` | ⇧⌘R |
| Translate Page | `page.translate` | |
| Picture in Picture | `video.pip` | |
| Add Video to Wall | `video.wall.add` | |
| Remove from Video Wall | `video.wall.remove` | |
| Stop | `page.stop` | ⌘. |
| Zoom In | `zoom.in` | ⌘= |
| Zoom Out | `zoom.out` | ⌘- |
| Actual Size | `zoom.reset` | ⌘0 |
| Turn On/Off Dark Pages on This Site | `dark.toggle` | ⇧⌘D |
| Turn On/Off Blocking on This Site | `block.toggle` | |
| Show the Mobile/Desktop Version of This Site | `mobile.toggle` | |
| Blocking and Lists | `show.blocking` | |
| Customize Toolbar… | `toolbar.customize` | |

## History

| Command | Id | Key |
|---|---|---|
| Back | `history.back` | ⌘[ |
| Forward | `history.forward` | ⌘] |
| Reopen Closed Tab | `tab.reopen` | ⇧⌘T |
| Start Page | `page.home` | ⇧⌘H |
| The ten pages opened last | | |
| Show All History | `show.history` | ⌘Y |
| Show What Claude Did | `show.actions` | |
| Stop Claude, or Let Claude Continue (user only) | `claude.stop` | ⌃⌘. |

## Bookmarks

| Command | Id | Key |
|---|---|---|
| Bookmark This Page | `bookmark.toggle` | ⌘D |
| Show Bookmarks | `show.bookmarks` | ⌥⌘B |
| Your bookmarks, folders as submenus | | |

## Window

| Command | Id | Key |
|---|---|---|
| Show Next Tab | `tab.next` | ⇧⌘] |
| Show Previous Tab | `tab.previous` | ⇧⌘[ |
| Show Next Tab (second key) | `tab.next.arrow` | ⌥⌘→ |
| Show Previous Tab (second key) | `tab.previous.arrow` | ⌥⌘← |
| Downloads | `show.downloads` | ⌥⌘L |
| Show All Tabs | `tab.overview` | ⇧⌘\\ |
| Pin Tab (again to unpin) | `tab.pin` | |
| Mute Tab (again to unmute) | `tab.mute` | |

## Help

| Command | Id |
|---|---|
| Toque Guide (these pages, in the browser) | `help.guide` |
| Keyboard Shortcuts | `help.keys` |

## In the palette only

Type part of a name after ⌘K. The ones with "…" ask for a choice and show it while you move
through the choices (dark levels on the page, new-tab choices on a new tab); Esc puts it back.

| Command | Id |
|---|---|
| Dark Pages: On for This Site | `dark.site.on` |
| Dark Pages: Off for This Site | `dark.site.off` |
| Dark Pages: Follow the Setting on This Site | `dark.site.auto` |
| Dark Pages: Brightness on This Site… | `dark.site.brightness` |
| Dark Pages: Contrast on This Site… | `dark.site.contrast` |
| Dark Pages: Sepia on This Site… | `dark.site.sepia` |
| Dark Pages: Reset This Site's Brightness, Contrast and Sepia | `dark.site.reset` |
| Style… (Apple, Kanso, Claude, Terminal, Swiss, Book) | `look.style` |
| Colours… (the style's own, or any theme) | `look.theme` |
| Window Look… (Mac, Safari, Flat, Clear) | `look.window` |
| Light or Dark… | `look.appearance` |
| New Tab Page… (clock, blank, links) | `newtab.style` |
| New Tab Background… (plain, sky) | `newtab.background` |
| New Tab Text… (greeting, quote, lines, none) | `newtab.text` |
| New Tab Opacity… (0–100) | `newtab.opacity` |
| Hat on the Icon… | `look.hat` |
| Send to Device… (only with syncing on) | `page.send` |

The palette also finds open tabs, bookmarks and history.

## Not in a menu

| Command | Id | Key |
|---|---|---|
| Select Tab 1–8 | `tab.1` … `tab.8` | ⌘1 … ⌘8 |
| Select Last Tab | `tab.9` | ⌘9 |

In the address bar, ↑ and ↓ move through the suggestions, Return opens one, Esc closes them.
