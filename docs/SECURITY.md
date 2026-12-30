# Security

Most of what keeps you safe in Toque is Apple's work, not ours. Toque is a window, some tools and a command line around
**WebKit**, the engine inside Safari. This page says what WebKit does, what Toque adds, and what neither covers.

## What WebKit and macOS do

The hard part of a browser's security is running code from strangers without letting it out. That is all WebKit's, and
Toque has no engine code of its own:

- **Pages run in a sandbox**, in processes apart from the browser, with next to no access to your Mac.
- **Sites are kept apart**: one can't read another's pages, cookies or storage.
- **Encryption and certificates** are checked by macOS. A site whose certificate fails doesn't open.
- **Dangerous sites**: a page Apple's safe-browsing service knows as deceptive or harmful is covered by WebKit's warning, as in Safari.
- **Tracking**: WebKit's tracking prevention limits what follows you from site to site.
- **Downloads** carry macOS's quarantine mark, so Gatekeeper checks an app before it first opens.

**So keep macOS (or iOS) up to date.** Fixes to the engine come with Apple's updates, never with Toque's: an up-to-date Toque on an old macOS has an
old engine. Nor do you have to wait for us when Apple mends something.

## What Toque adds

**Pages**

- **Encrypted connections first.** A site loads over https when it can. Before one that has only http, Toque asks, and the address
  box then says "Not Secure".
- **A question before a page opens another app**, and before it saves a file you didn't click for (that one on the Mac only).
- **Ads and trackers are blocked**, which also keeps out a good deal of code from strangers. The filter lists come from their own projects; code in
  them runs only if it comes from the two large ones, uBlock Origin's and AdGuard's. The [lists you add](SITE-LISTS.md) can't run any.
- **Fingerprinting** is made harder, tracking codes come off links, and there is no telemetry ([PRIVACY.md](PRIVACY.md)).
- **No store of extensions.** An extension that reads every page is a common way into a browser. Toque doesn't load Chrome's or
  Safari's. A script you add yourself is listed in Settings › Extensions, with a switch.
- **A process for each site inside a page** (Settings › Privacy; `privacy.separateSites`), as Chrome has: a frame that breaks out of WebKit's rules still can't
  read the page around it. It is WebKit's own, not finished, and off unless you turn it on. Use it only on macOS 27.3.1 or later. The Mac only.

**Passwords** ([LOGINS.md](LOGINS.md); the Mac only)

- They are in your Mac's keychain, behind Touch ID or your Mac's password. One unlock lasts 30 minutes.
- A login is offered only on the exact site it was saved on, and only over https, so a look-alike site gets nothing. The page is checked again at
  the moment of filling.
- A password filled in as the page opens waits for your first click or key, so no script there can take it before you have done anything.
- Session cookies, which keep you signed in, are encrypted on disk with a key in the keychain.

**Your agent**

An AI agent can drive this browser, which other browsers don't have to plan for. Its worst risk is a page that talks it into something.

- It never sees a saved password. It can ask to sign in; you approve with Touch ID, except while your logins are unlocked or on a site you have set to sign in automatically.
- What a page says reaches it marked as the site's words, not instructions. A button that says one thing and is labelled
  another is pointed out, and a click on something with an invisible link over it is refused.
- **History › Show What Claude Did** lists its commands, whichever agent it is. **Stop Claude** (⌃⌘.) ends them all until you say otherwise, and
  the agent has no command to undo that.
- It can't change your login settings or accept a bad certificate.

**The app itself**

- The [download](../../../releases/latest) is signed, checked by Apple (notarized) and has the hardened runtime, so another program can't load its own code into it.
- It looks once a day for a newer version and tells you. It never installs one by itself.

## What isn't covered

- **An agent you let in is powerful.** It uses the sites you are signed in to, as you. The marks and the log help; they don't make it safe
  to leave alone with your bank. The stop is for an agent that goes wrong, not for a hostile program.
- **Other programs running as you.** One can use the `toque` command, as your agent does, and read WebKit's file of lasting cookies and Toque's
  history. Safari's are better guarded by macOS. Turn on FileVault, so that nobody can read them from a Mac that is switched off.
- **The app isn't sandboxed**, only the pages in it are.
- **A copy you build without an Apple certificate** may have to keep its session cookies unencrypted, in a file only your account can read.
- **Changes your agent makes to Toque's code** can undo anything here. Look them over before you install them.
- **It is one person's project.** Toque has its own tests, for much of this page, but nobody outside has audited it.

## If you find a hole

Please report it privately: on GitHub, open this project's **Security** tab and choose **Report a vulnerability**. Only the author sees
the report, and we can talk it over there. Please don't put it in an issue, which anyone can read. If it is in WebKit, [tell Apple](https://security.apple.com). The latest version is the only one that gets fixes.

The details, with the reasons, are in the [spec](SPEC.md#security).
