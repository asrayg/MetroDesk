#!/bin/bash
# Packages build/MetroDesk.app as build/MetroDesk-<version>.dmg and .zip using only macOS tools.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -d build/MetroDesk.app ]] || scripts/build.sh
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" build/MetroDesk.app/Contents/Info.plist)
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
ditto build/MetroDesk.app "$stage/MetroDesk.app"
ln -s /Applications "$stage/Applications"
dmg="build/MetroDesk-$version.dmg"
hdiutil create -quiet -ov -volname MetroDesk -srcfolder "$stage" -format UDZO "$dmg"
[[ -n "${SIGN_ID:-}" ]] && codesign --sign "$SIGN_ID" --timestamp "$dmg"
hdiutil verify -quiet "$dmg"
zip="build/MetroDesk-$version-mac.zip"; rm -f "$zip"
ditto -c -k --keepParent build/MetroDesk.app "$zip"
echo "Created $dmg and $zip"
