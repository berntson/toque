#!/bin/zsh
# Makes or updates a copy of Toque for other people: the committed core, without BoltOns/ and without
# this repository's history, as one commit in a Git repository of its own. Pushes nothing.
#   share.sh FOLDER
set -euo pipefail
cd "${0:A:h}/.."
[[ -n ${1:-} ]] || { echo "share.sh FOLDER"; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo "commit first: only committed files are shared"; exit 1; }
scripts/core-check.sh
DEST="${1:A}"
[[ -d $DEST/.git || ! -e $DEST ]] || { echo "$DEST exists and is not a shared copy"; exit 1; }
[[ -d $DEST/.git ]] || git init -q -b main "$DEST"
# Git otherwise signs commits with this Mac's name. Set once, e.g. to GitHub's no-reply address.
[[ -n $(git -C "$DEST" config --local user.email) ]] || { echo "set who signs it: git -C '$DEST' config user.email ADDRESS"; exit 1; }
[[ -z $(git -C "$DEST" status --porcelain) ]] || { echo "$DEST has changes of its own; commit or move them first"; exit 1; }
git -C "$DEST" rm -rqf --ignore-unmatch . 
mkdir -p "$DEST"
git archive HEAD -- . ':!BoltOns' | tar xf - -C "$DEST"
perl -0pi -e 's/\A---\n.*?\n---\n+//s' "$DEST/AGENTS.md"   # the header this folder's own catalogue reads
perl -pi -e "s/for \\w+'s apps/for the author's apps/" "$DEST"/Resources/vendor/{palette/palette.bundle.js,themes/themes.js,themes/styles.js}
echo "/BoltOns/" >> "$DEST/.gitignore"   # theirs, if they make one, is private too
# This copy's own last look, if it has one.
[[ ! -x BoltOns/share-check.sh ]] || BoltOns/share-check.sh "$DEST" || { echo "nothing committed"; exit 1; }
[[ ! -e $DEST/BoltOns ]] || { echo "BoltOns/ got in; nothing committed"; exit 1; }
git -C "$DEST" add -A
if git -C "$DEST" diff --cached --quiet; then echo "nothing new in $DEST"; exit 0; fi
git -C "$DEST" commit -qm "${2:-Toque, $(date '+%-d %B %Y')}"
echo "shared copy in $DEST ($(git -C "$DEST" ls-files | wc -l | tr -d ' ') files); push it when ready"
