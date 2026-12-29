#!/bin/bash
# Builds dist/: the app and a disk image. The family's script does the work; this one takes everything private out of it.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
source ./app.env
../../novrin-kit/scripts/package-app.sh "$PWD" --app-only >/dev/null
app="dist/$NAME.app"
/usr/libexec/PlistBuddy -c "Set :NSHumanReadableCopyright Copyright © 2026 Novrin. MIT licence." "$app/Contents/Info.plist"
# The compiler leaves the folders of this computer in the program, and with them the user's name
strip -S "$app/Contents/MacOS/$EXECUTABLE"
if LC_ALL=C grep -raqiF -e "$HOME" -e "$(id -un)" "$app"; then echo "A path or user name of this computer is still in the app." >&2; exit 1; fi
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
work=$(mktemp -d "${TMPDIR:-/tmp}/novrin-package.XXXXXX")
trap 'rm -r "$work"' EXIT
ditto "$app" "$work/$NAME.app"
ln -s /Applications "$work/Applications"
hdiutil create -quiet -ov -volname "$NAME" -srcfolder "$work" -format UDZO "dist/$SLUG-$(cat VERSION)-$(uname -m).dmg"
ls -d "$PWD"/dist/*
