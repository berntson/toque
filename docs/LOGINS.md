# Signing in

Saved logins, automatic sign-in, PINs, and what keeps them safe.

## Where logins are kept

Toque keeps them in your Mac's keychain, behind Touch ID (or your Mac's password). One unlock lasts 30 minutes.

- **See them.** File › Saved Logins… finds, shows, copies and deletes them. Right-click one for an earlier password.
- **Bring yours.** In Apple's Passwords app, export your passwords to a file, then choose Import… in Saved Logins. Files
  from Chrome and Firefox work too, and Apple's two-factor codes come along. A login Toque already has is left alone.
  The file can be read by anyone, so Toque offers to delete it afterwards.
- **Take them out.** Export… writes a file Apple Passwords can import.
- They stay on this Mac: they don't sync, and Apple Passwords doesn't see them. Passkeys aren't kept.
- **Apple Passwords** fills only in browsers Apple has approved, and Toque isn't one.
- macOS lets only the app that made the keychain item read it. If you build Toque without an Apple developer certificate, each
  build counts as a new app: macOS asks once, for all your logins, and **Always Allow** settles it until the next build.
- An agent that rewrites Toque's own code could change what guards your logins. Look over such changes before you install them.

A password manager of your own can take the keychain's place ([BOLT-ONS.md](BOLT-ONS.md)).

## Saving and filling

Much as in Safari:

- **Saving.** Sign in to a site as usual. When the browser does not know that login (or you used a
  new password), a sheet asks **Save** (or **Update**), **Not Now** or **Never for
  This Site**. Nothing is kept until you answer. The sheet comes on the page after you sign in,
  even when the sign-in went straight on to another site (as single sign-on does).
- **As the page opens.** A sign-in page with one saved login comes up with your username in it. The password goes in at your first
  click or key on the page, so pressing Sign In works as if it had been there; until then no script on the page can read it.
- **Filling.** Click a username or password field on a site with one saved login: Touch ID comes
  up at once, and the form is filled and submitted. With several saved logins they appear under the
  field; pick one, give Touch ID, and it signs in. Cancel Touch ID (or click again within 30 seconds,
  after a sign-in that failed) for the list, whose **Other Login…** opens the sign-in sheet. Turn
  **Sign in with one click** off in Settings to get the list every time and fill without submitting.
- The sheet is also on ⌥⌘A (or the key, if it is in the toolbar; it turns solid when the page has
  a login form): pick a saved login, or type one and tick **Remember for this site**; **Sign In**
  fills and submits, **Fill** only fills, **Forget** deletes.
- One Touch ID unlocks every login for 30 minutes (or as your password manager says). The padlock beside the
  downloads button shows whether they are unlocked; its menu unlocks, keeps them unlocked for
  30 minutes to 8 hours more, or locks. It may also lock by itself. While unlocked, a
  click on the key signs in at once when the site has one saved login (Shift-click opens the
  sheet). **File > Lock Logins** locks at once. Turning the field suggestions and the offer to save
  off is in the Settings window.
- For sign-ins that ask for the email first (Microsoft), the email from the first page goes with
  the password from the next; each page's host has its own entry. When the sign-in goes on at
  another site instead (Microsoft sending a work account to its organization's page), Toque offers
  to save the username alone; picking it later fills the field without Touch ID.
- **Signing in automatically.** For a site you only ever visit to sign in (a university's single sign-on),
  ask Claude to turn it on (`toque logins auto HOST on`), or open the sign-in sheet there with its saved login picked and tick **Sign in automatically on this
  site** (the list is also in Settings, under Logins). From then on, whenever that exact site shows
  its login page, in your tabs or Claude's, the username goes in, Touch ID comes up (or nothing,
  while logins are unlocked), and it signs in. While logins are unlocked, the site just signs
  itself back in. If the login page comes straight back (a wrong or changed password), it stops
  rather than trying again; if you cancel Touch ID, it waits ten minutes before asking again. It
  works only for a site with one saved login, and a second step (Duo) is still yours.
- **Getting to the sign-in page.** Some sites need a click or two before their login page shows
  (a library: My Account, then Sign in with your university). A *sign-in route* does those
  clicks for you when the site is signed out: open the library signed out and it goes on to
  the sign-in page, where automatic sign-in takes over. A route only clicks, and only while its
  sign-in site is ticked to sign in automatically.
  `toque signin routes` lists the routes; `toque signin route add FILE` installs one (docs/BOLT-ONS.md).

## Letting Claude ask

Claude may ask to use any saved login (19 October 2026: asking is
the safeguard, and closing the dialog says no). On that site Claude can run `toque signin`: only macOS's Touch ID dialog appears ("let Claude sign in
to … as …"), over whatever you are working in; the browser stays where it is. Approve and the app
fills and submits; Claude gets back only "signed in" or "declined". While logins are unlocked it
signs in without asking (27 October 2026), so "keep it unlocked for 3 hours" covers Claude's
sign-ins too. A site you have set to sign in automatically (above) does so in Claude's tabs as in yours. A second step
(a code, a phone approval) is still yours.

## PINs

A PIN a site asks for (a chat app's history PIN, say, in six one-digit boxes) lives in
the password manager as a login named with the word PIN, its password the PIN. Link it to the site once
in the password manager; then `toque pin` fills it into the page's PIN
boxes behind the same Touch ID as `toque signin`, and never sends it. PINs are never offered for
signing in.

## What keeps logins safe

- Each login is in the password manager, which must give passwords only to the Toque app; the
  `toque` command and other apps get none.
- A login is tied to the exact host it was saved on and offered only over HTTPS, so a look-alike
  site gets nothing. The script that fills a login first checks that the page it is in is the one the
  login was approved for, so a page that changes in the meantime gets nothing.
- A filled password stays hidden from Claude even when the page shows it as text ("Show password").
- The field suggestions and the offer to save answer only your own clicks and keys: their script
  runs in its own world, which pages and `toque eval` cannot reach, and `toque click`/`toque key`
  do not count. The password to save waits in memory until you answer.
- `toque` cannot open the sheet, change logins or their settings; `toque logins` shows sites and
  usernames (and which sign in automatically) only; only you can add a site to sign in automatically. `snapshot` never prints password values, and `toque eval` refuses to run while any
  password field on the page holds a value.

## Changing a password

On a site's change-password page, ask Claude to change it. `toque password change` fills your current password (Touch ID, as
for a sign-in), makes a new one, saves it and fills it in; Claude sees neither, and the site's own button is still to be pressed. If the
site refuses the new password, `toque password change --undo` makes the old one the saved one again.

## Codes sent by email or text

With a bolt-on that can read your messages ([BOLT-ONS.md](BOLT-ONS.md)), clicking a field that asks for a code offers the one
that just came, with who sent it. Click it to fill the field; nothing is sent. Read the sender: a page posing as
your bank can ask for your bank's code. Settings › Logins › Offer codes from email and texts turns it off. For Claude,
`toque signin code` says whether a code for this site has come, and `toque signin code fill` fills it.
