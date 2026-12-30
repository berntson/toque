<p align="center">
  <img src="docs/images/toque.png" width="180" alt="Toque's icon: a red knitted hat with a white pompom and a maple leaf">
</p>

<h1 align="center">Toque</h1>

<p align="center">
  A small, fast browser for you and your AI agent, on the Mac and iPhone.
  <br>
  <a href="#try-it">Try it</a> · <a href="docs/GUIDE.md">Guide</a> · <a href="docs/DRIVING.md">For agents</a> · <a href="docs/ARCHITECTURE.md">How it's built</a>
</p>

Toque is an everyday web browser with one unusual idea at its centre: **anything you can do in it, an AI
agent can do too.** You use the window. Your agent uses the command line. It's the same browser, with the same
tabs, bookmarks and sign-ins, and neither of you gets in the other's way.

We call this the parity principle, and everything else follows from it.

## Your agent gets a real browser

Ask Claude, or whichever agent you like, to book the room, find the form or read the forty-page policy. It
opens a page, reads it, clicks, types and downloads, all with a command called `toque`:

```
toque open en.wikipedia.org/wiki/Tuque
toque read
toque click text="View history"
```

It works in hidden windows of its own, so nothing jumps in front of you while you're typing. If you want to
watch, ask to see.

A few things stay yours alone. The agent can ask to sign in, but you approve it with Touch ID, and it never sees
the password.

## Make it yours

Toque has no extension store, because it doesn't need one. If you want your browser to do something new, ask
your agent to build it. It might be a tweak to one site or a change to the browser itself; all the code
is here, in plain Swift, written to be read and changed.

Your settings are a text file, and any site can be dark when your Mac is. You can even change the hat.

## Private from the start

Toque blocks ads, trackers and cookie banners out of the box, with an engine of its own, so pages are cleaner and
have less to load. It takes the tracking codes off links, makes your browser harder to fingerprint, and keeps other
sites' cookies out.

There's no account and no telemetry. Your history and bookmarks are an ordinary database on your own Mac, and your
saved passwords are in its keychain, behind Touch ID.

## Secure underneath

Most of the security is WebKit's. Pages run in Apple's sandbox, dangerous sites get the same warning as in Safari, and fixes to the
engine come with macOS, so keep your Mac up to date.

Toque adds what goes around that. Your logins work only on the site they were saved for. It asks before a page
loads without encryption, opens another app or saves a file by itself. You can see everything your agent did, and stop it with
one key. [The security page](docs/SECURITY.md) has the whole list, and what isn't covered.

## Small, and built for speed

The whole app is under 10 MB. Chrome and Firefox each take up hundreds.

That's because every Mac already comes with a very good browser engine: WebKit, the one behind Safari. Toque
uses it instead of packing its own. You get Apple's work on speed and battery life, engine updates that
arrive with macOS, and an app that is only the part you see.

## Try it

| | Ready to install | Build it from the code here |
|---|---|---|
| **Mac** | [Yes](../../releases/latest), signed and checked by Apple | Xcode 27 or its Command Line Tools; no Apple developer account |
| **iPhone** | Not yet | A Mac with Xcode 27; a free Apple account will do to put it on your own phone |

**[Download Toque](../../releases/latest)** for a Mac with Apple silicon and macOS 15 or later:
open the disk image and drag Toque to Applications. It's signed and notarized, so macOS only asks once whether you meant to open it.

**Or build it yourself**, which is the way to go if you want to change it. You need Xcode 27 or its Command Line
Tools (`xcode-select --install`), and no Apple developer account. This
builds Toque and opens a throwaway copy that leaves everything else on your Mac alone:

```
scripts/build.sh
TOQUE_HOME=/tmp/toque-try bin/toque open example.com
TOQUE_HOME=/tmp/toque-try bin/toque show
TOQUE_HOME=/tmp/toque-try bin/toque quit     # when you have seen enough
```

If you like it, [the guide](docs/GUIDE.md#installing) has the lines that install it, and how to [keep your changes](docs/GUIDE.md#changing-it-and-keeping-up)
while taking newer code. Or give this page
to your agent and ask it to set things up.

## On your iPhone

There's an iPhone version too, new and still rough: the same blocking, dark pages and bookmarks in an app made for a
hand, and the ad blocker for Safari on its own if that's all you want. There's no download for it yet, so you build it
yourself: [what you need, and how](docs/IPHONE.md#building).

The two can sync bookmarks, history, open tabs and settings through your own iCloud, and send pages to each other. That needs
copies signed with a paid Apple developer membership ([how](docs/SYNC.md)), and the ready-made Mac download doesn't have it yet. Without
it, bookmarks and settings go across [in a file](docs/IPHONE.md#from-the-mac), by AirDrop for instance.

## A word of warning

Toque is one person's daily browser, shared because the ideas might be useful. It works well, and it has quirks.
Use it, take the parts you like, or point your agent at it and say "build me something like this."

If that's what you're doing, start with [how it's built](docs/ARCHITECTURE.md), then
[the rules for agents changing the code](AGENTS.md). There are also pages on
[security](docs/SECURITY.md), [privacy](docs/PRIVACY.md), [signing in](docs/LOGINS.md), [adding your own parts](docs/BOLT-ONS.md),
[keyboard shortcuts](docs/keys.md), [how it compares with Playwright](docs/PLAYWRIGHT.md) and
[every decision so far](docs/SPEC.md).

## Licence

[MIT](LICENSE): do what you like with it, and keep the copyright line if you pass it on.

Toque was designed by Daniel Berntson and written with Claude.

It includes [Dark Reader](https://github.com/darkreader/darkreader) (MIT) and
[Readability](https://github.com/mozilla/readability) (Apache 2.0). The blocking lists are downloaded from their
own projects.
