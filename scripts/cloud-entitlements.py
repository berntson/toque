#!/usr/bin/env python3
"""The Mac app's entitlements with iCloud added, after checking that the provisioning profile allows it.
scripts/build.sh and release.sh use it:  cloud-entitlements.py PROFILE CONTAINER BASE.entitlements OUT
A profile lasts a year or more, and macOS will not open an app whose profile has run out, so one that
has less than a day left is refused and one with less than a month is mentioned."""
import datetime, plistlib, subprocess, sys

profile, container, base, out = sys.argv[1:]
p = plistlib.loads(subprocess.run(["security", "cms", "-D", "-i", profile], capture_output=True, check=True).stdout)
has = p["Entitlements"]
left = (p["ExpirationDate"] - datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)).days
def stop(why): sys.exit(f"warning: no syncing in this build: {why}")
if left < 1: stop("the provisioning profile has run out")
if container not in has.get("com.apple.developer.icloud-container-identifiers", []): stop(f"the provisioning profile does not allow {container}")
if left < 30: print(f"warning: the provisioning profile runs out in {left} days; make a new one (docs/SYNC.md)", file=sys.stderr)
e = plistlib.load(open(base, "rb"))
e["com.apple.application-identifier"] = has["com.apple.application-identifier"]
e["com.apple.developer.team-identifier"] = has["com.apple.developer.team-identifier"]
e["com.apple.developer.icloud-services"] = ["CloudKit"]
e["com.apple.developer.icloud-container-identifiers"] = [container]
e["com.apple.developer.icloud-container-environment"] = "Production"
push = has.get("com.apple.developer.aps-environment")
if push: e["com.apple.developer.aps-environment"] = push
plistlib.dump(e, open(out, "wb"))
