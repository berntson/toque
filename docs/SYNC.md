# Keeping your devices the same

Turned on, Toque keeps these the same on your Macs, iPhones and iPads, through your own iCloud: **bookmarks**, **history**,
**blocking rules**, **choices about sites and searching**, and which **tabs** are open where. A change or a deletion on one
happens on the others. And you can **send a page** to another device. Built 24 December 2026; it is off until you turn it on.

- Mac: Settings › General › Sync with your other devices. iPhone: Settings › Sync with iCloud. Turn it on in both.
- **Tabs** open elsewhere are in the Mac's History menu and at the foot of the iPhone's tab view.
- **Sending a page**: File › Send to iPhone on the Mac, the ••• menu on the iPhone. It opens in a new tab there. On the iPhone
  a notification says so if Toque is away. iOS decides when an app in the background hears from iCloud, so that
  can take minutes, or not come at all if you swiped Toque away; the page is there when you open Toque.
- `toque sync`, `sync now`, `sync tabs`, `send URL --to phone`, `sync erase`, and `settings set sync.icloud on|off`.

## What never goes

Cookies, passwords and anything about signing in; private windows; profiles' tabs; what Claude browsed or bookmarked;
page text kept for searching; downloads; settings that are about one device (`Carry.settingKeys` lists those that do go).

## Who can read it

There is no server of ours. It lies in your iCloud account's private database, which other people and this
project cannot open. Each record's content is an encrypted field, and its name says nothing. As with most of iCloud,
Apple holds a key unless Advanced Data Protection is on for your account; then only your devices do.

Turning it off leaves everything where it is and stops. **Delete from iCloud** removes what Toque keeps there and turns
syncing off on every device; bookmarks and history stay on each.

## How changes meet

- **The first time**, nothing is deleted: bookmarks, rules and history are put together, and where a choice differs the one
  in iCloud holds. A backup of the database is made just before (`toque backup`).
- **After that**, a bookmark, a site, the settings and the rules are fields, each with the time it was changed. The later
  change of a field wins, so a title changed here and a tag added there both stay. A bookmark edited after it was deleted
  elsewhere comes back. Deletions are remembered for 400 days, for a device that was away.
- **Visits** go in batches of 200 that only the device they were made on writes. **Forgetting** is a record of its own, which
  names the page or site only as a salted hash; every device obeys it and it is taken out of the batches in iCloud.
  "Keep history for" is each device's own: what is too old for one is not removed from another.
- **A sent page** is a record for one device, deleted once it has been opened, or after 30 days.

## How it is made

- `Sources/BrowserCore/Sync.swift` does the merging and knows nothing of iCloud. It compares: `sync_items` holds each thing's
  merged state and how this device last saw it, and `scan` finds what differs, whoever changed it (the window, `toque`, a
  hand in settings.json). `join` is the first meeting, `receive` takes in, `pending` and `sent` give out.
- `Sources/CloudSync` carries it: `Syncer` is what the two apps talk to, `CloudCarrier` is Apple's `CKSyncEngine`
  (one zone, `Toque`; one record type, `Item`; one field, `body`: compressed JSON, encrypted by CloudKit). The `toque` command has none of it.
- Record names are hashes made with a secret of the account's own, itself a record, sent before anything else.
- Changes go within seconds. Others' arrive when the app comes to the front, every 30 seconds while it is there, every two
  minutes while the Mac app is behind others, and by push, which on a Mac comes late or never, so nothing waits for it.
  All but the push read the zone directly: `CKSyncEngine` fetches nothing unless a push has told it that something changed.
- `scripts/sync-check.sh` tries the merging: three made-up devices, thousands of changes in any order.
  `scripts/sync-apps-check.sh [--phone]` tries whole apps against each other. Both use a folder (`TOQUE_SYNC_FOLDER`, scratch
  instances only) in place of iCloud, which a scratch instance never touches. `scripts/cloud-check.sh` tries real iCloud.

## In a copy of your own

iCloud needs a paid Apple developer membership. Without one Toque builds and works, the switch is not shown, and
[the file](IPHONE.md#from-the-mac) moves bookmarks and settings.

1. At developer.apple.com, under Identifiers, make an iCloud container (`iCloud.` and a name of your own; it can never be
   deleted). Give the iPhone's app ID iCloud (CloudKit, under Configure that container) and Push Notifications.
2. iPhone: `TOQUE_CLOUD` and `TOQUE_ENTITLEMENTS` in `ios/Mine.xcconfig`; `ios/Toque.xcconfig` shows the lines.
3. Mac: `TOQUE_TEAM=… TOQUE_CLOUD=iCloud.… scripts/provision.sh` registers the app ID, makes its provisioning profile and
   prints the path. (A download for others needs a Developer ID profile: made at developer.apple.com, or by Xcode, which puts
   one in any app with that ID and those rights that it exports with `method` `developer-id`, `signingStyle` `automatic` and
   `iCloudContainerEnvironment` `Production`. Then `release.sh --hold`, with the same two, makes a download to try.) Build with
   `TOQUE_CLOUD=iCloud.… TOQUE_PROFILE=/path/to.provisionprofile scripts/build.sh`. A development profile lasts a year, and
   macOS will not open the app after that: build again with a new one. The build warns a month ahead.
4. `scripts/cloud-check.sh`, with the same two, tries real iCloud with made-up data, on the container's Development side.
   For some minutes after a container is made, iCloud may answer "Invalid bundle ID for container".
5. That run made the record type `Item`, with `body` as Encrypted Bytes. In the CloudKit Console, deploy the schema to
   Production, which is what the builds use. What is deployed can be added to but not taken away.
