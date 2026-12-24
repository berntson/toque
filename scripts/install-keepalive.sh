#!/bin/zsh
# Installs the keep-alive job for when Toque is closed (net.berntson.toque-keepalive): copies the
# wrapper to ~/.local/bin (a copy, not a link: launchd jobs may not read ~/Documents) and loads it.
set -euo pipefail
here=${0:A:h}
mkdir -p ~/.local/bin ~/Library/Logs/Toque ~/Library/LaunchAgents
cp "$here/toque-keepalive" ~/.local/bin/toque-keepalive
# launchd wants whole paths, so HOME in the template becomes this home folder.
sed "s|<string>HOME/|<string>$HOME/|" "$here/launchd/net.berntson.toque-keepalive.plist" > ~/Library/LaunchAgents/net.berntson.toque-keepalive.plist
launchctl bootout gui/$UID/net.berntson.toque-keepalive 2>/dev/null || true
launchctl bootstrap gui/$UID ~/Library/LaunchAgents/net.berntson.toque-keepalive.plist
echo "Loaded net.berntson.toque-keepalive (every 15 minutes)."
