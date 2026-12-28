#!/bin/bash
# Builds build/MetroDesk.app. No Apple Developer account needed.
#   scripts/build.sh            universal Release build
#   scripts/build.sh --fast     Debug build for this Mac's architecture
#   SIGN_ID="Developer ID Application: ..." scripts/build.sh   sign with a real identity
set -euo pipefail
cd "$(dirname "$0")/.."
config=Release; extra=(ONLY_ACTIVE_ARCH=NO "ARCHS=arm64 x86_64")
if [[ "${1:-}" == "--fast" ]]; then config=Debug; extra=(ONLY_ACTIVE_ARCH=YES "ARCHS=$(uname -m)"); fi
command -v xcodegen >/dev/null && xcodegen generate --quiet
mkdir -p build
if ! xcodebuild -project MetroDesk.xcodeproj -scheme MetroDesk -configuration "$config" -derivedDataPath build/dd \
    "${extra[@]}" CODE_SIGNING_ALLOWED=NO build > build/build.log 2>&1; then
  grep -E "error:" build/build.log | sort -u >&2 || tail -30 build/build.log >&2
  exit 1
fi
rm -rf build/MetroDesk.app
ditto "build/dd/Build/Products/$config/MetroDesk.app" build/MetroDesk.app
# Xcode refuses App Group entitlements without a certificate, so signing happens here, inside out.
id="${SIGN_ID:--}"; stamp=--timestamp=none; [[ "$id" != "-" ]] && stamp=--timestamp
appex=build/MetroDesk.app/Contents/PlugIns/MetroDeskWidget.appex
codesign --force --options runtime $stamp --sign "$id" --entitlements Config/Widget.entitlements "$appex"
codesign --force --options runtime $stamp --sign "$id" --entitlements Config/App.entitlements build/MetroDesk.app
codesign --verify --deep --strict build/MetroDesk.app
echo "Built build/MetroDesk.app ($config, $(lipo -archs build/MetroDesk.app/Contents/MacOS/MetroDesk))"
