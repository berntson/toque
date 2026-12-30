# The core and its bolt-ons

Toque is a general core plus bolt-ons. The core is what anyone could use. A bolt-on is what is
particular to one person: a site they use, an account, a preference, their password manager. Each
one can be added or taken off without editing the core.

**Where does a change go?** Ask whether a stranger's copy would want it.

- *No, it is about one site, account or person:* a bolt-on, from the table below.
- *Yes, any page or person could need it:* the core. Change anything there that needs changing.
- *Both:* split it. The core gains the general ability ("click through to a sign-in page"), and the
  particular part ("on this library's site, click My Account") is a bolt-on that uses it.
- Facts about public sites that help everyone (a tracking redirect to skip) are core. In comments and
  docs, describe the kind of site that showed a problem, not whose account it was.

| Bolt-on | For | Where it lives | On and off |
|---|---|---|---|
| Site adapter | commands that know one site | its own folder, with `adapter.json` | `toque adapter add FOLDER`, `adapter remove NAME` |
| Extension | a script on some pages, or a small command | `extensions/` in Toque's home | `toque ext add`, `ext remove`, `ext on`, `ext off`, or Settings › Extensions |
| Site style | one site's CSS or script | `sites/` | `toque styles set`, `styles remove` |
| Site settings, notes | how one site is treated | the database | `toque site`, `toque notes` |
| Blocking rule | something to hide or block | `rules.txt` | `toque rules add`, `rules remove` |
| Site list | what to block, hide or forget on many sites, in one file ([SITE-LISTS.md](SITE-LISTS.md)) | `site-lists/` | `toque lists add FILE`, `lists remove NAME` |
| Setting | a preference | `settings.json` | `toque settings set`, `unset` |
| Sign-in route | the clicks to a site's sign-in page | `signin-routes/` | `toque signin route add FILE`, `signin route remove NAME` |
| Password manager | saved logins, in place of the Mac's keychain | `BoltOns/`, compiled in | below |

Toque's home is `~/Library/Application Support/Toque/`. A default in the core suits a stranger: an
address or name of yours belongs in your settings, never in a default.

## Sign-in routes

```json
{
  "name": "Example Library",
  "signInHost": "login.example.edu",
  "signedInCookie": {"host": "library.example.edu", "name": "session"},
  "steps": [
    {"at": "https://library.example.edu/", "click": "My Account"},
    {"at": "https://library.example.edu/login*", "click": "University sign-in | Continue"}
  ]
}
```

- `at`: an https address with its path, matched without query or fragment; `*` at the end makes it a prefix.
- `click`: the whole text of a link or button; several are separated by ` | `, and the first on the page wins.
  An email address also matches that account's row in an account chooser.
- `query` (optional, per step): text the address's query must have.
- `needsLogin` (optional): false when the route ends at another site's account chooser, with no password form.

A route only clicks. It acts only while `signInHost` signs in automatically (`toque logins auto`).

## Compiled bolt-ons, and the password manager

The `BoltOns/` folder is built in when it has a `BoltOns.swift`, and Toque builds without it. The core
calls two functions there: `BoltOns.install()` as the app or `toque` starts, and `BoltOns.appStarted()`
once the app is up (true if it changed who keeps the logins). The least that works:

```swift
import BrowserCore

public enum BoltOns {
    public static func install() {}
    public static func appStarted() -> Bool { false }
}
```

`test/BoltOns/BoltOns.swift` is a fuller one, with a made-up password manager. In the public copy Git ignores `BoltOns/`, because it is
where private things go: keep it in a private repository of its own if you want its history.

Toque keeps logins in the Mac's keychain (`KeychainLogins.swift`, [LOGINS.md](LOGINS.md)) unless a password manager takes its place: `install()` may set `LoginStore.provider` to a `PasswordProvider`, a type
with a name and one function that answers requests; `Sources/BrowserCore/LoginStore.swift` lists them.
A provider must give a password only to the Toque app, never to the `toque` command, and only
once its owner has unlocked it. One that keeps no passkeys says so (`keepsPasskeys`), and sites then see no passkey support.

`install()` may also set `MessageCodes.source` to a `MessageSource`: one function that returns the messages
received since a time (`Sources/BrowserCore/MessageCodes.swift`). Toque then offers the sign-in code in one when a page asks for it.

A bolt-on that shows a window or a page goes in `BoltOns/pages/`, a target of its own (`PageBolts`) built into both apps, the
iPhone's too, but not into `toque`. Its `PageBolts.install()` may set `PageReports.reporter` to a `PageReporter`
(`Sources/BrowserCore/PageReports.swift`): a service the user has asked to be told which pages they open. It then gets each page of the
user's as it finishes loading, private ones too, and never Claude's. It is listed under Extensions in Settings, where the user sets it up and switches it: `sees` says what it is told, `isConnected` and `isOn` how it stands, and `open()` shows its sheet.

`BoltOns/build.env` may name the signing certificate (`SIGN_MATCH`, a pattern; `SIGN_FALLBACK`, a local one).

## Keeping them apart

`scripts/core-check.sh` fails when the core has your account name, full name, home folder, an email
address, or a word from `BoltOns/personal-words.txt`. With `--build` it also builds the core
without `BoltOns/`. Run it before committing.
