#!/bin/zsh
# Packages build/MechKeys.app into dist/ as a .zip and a .dmg.
# Run macos/build.sh first. Usage: VERSION=1.2.0 scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
VERSION="${VERSION#v}"
APP=build/MechKeys.app
[[ -d "$APP" ]] || { echo "Missing $APP, run macos/build.sh first" >&2; exit 1; }

mkdir -p dist
find dist -name 'MechKeys-*-macos.*' -delete

# ditto keeps the bundle's symlinks, permissions and code signature intact.
ditto -c -k --sequesterRsrc --keepParent "$APP" "dist/MechKeys-$VERSION-macos.zip"

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "MechKeys $VERSION" -srcfolder "$STAGE" -ov -format UDZO "dist/MechKeys-$VERSION-macos.dmg" >/dev/null
rm -rf "$STAGE"

ls -lh dist
