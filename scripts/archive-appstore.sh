#!/bin/bash
# Builds the sandboxed Mac App Store package and uploads it to App Store Connect.
#   TEAM_ID=XXXXXXXXXX METRODESK_SERVER=relay.example.workers.dev BUILD=1 scripts/archive-appstore.sh [--upload]
# Sign in to the team in Xcode, or set ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH to use an App Store Connect API key.
# Needs Xcode 16 or later: older versions leave App Groups out of Mac store profiles.
# Xcode creates the signing certificates and App IDs it needs.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TEAM_ID:?}" "${METRODESK_SERVER:?host name of the deployed relay, without https://}"
if [[ "${1:-}" == "--upload" ]]; then
  curl -fsS -o /dev/null "https://$METRODESK_SERVER/StationPrediction.svc/json/GetPrediction/All" || { echo "The relay isn't answering; the app would have no data." >&2; exit 1; }
fi
auth=(-allowProvisioningUpdates)
if [[ -n "${ASC_KEY_ID:-}" ]]; then
  auth+=(-authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "${ASC_ISSUER_ID:?}" -authenticationKeyPath "${ASC_KEY_PATH:?}")
fi
xcodegen generate --quiet
rm -rf build/store; mkdir -p build/store
archive=build/store/MetroDesk.xcarchive
# The archive needs no development certificate: it is signed ad hoc to record the entitlements, and the export
# below replaces that with the App Store distribution signature.
xcodebuild archive -project MetroDesk.xcodeproj -scheme MetroDesk -configuration Release -archivePath "$archive" \
  CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM="$TEAM_ID" "ARCHS=arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  METRODESK_SERVER="$METRODESK_SERVER" CURRENT_PROJECT_VERSION="${BUILD:-1}" > build/store/archive.log 2>&1 \
  || { grep -E "error:" build/store/archive.log | sort -u >&2; exit 1; }
app="$archive/Products/Applications/MetroDesk.app"
codesign --force --options runtime --timestamp=none --sign - --entitlements Config/Widget.entitlements "$app/Contents/PlugIns/MetroDeskWidget.appex"
codesign --force --options runtime --timestamp=none --sign - --entitlements Config/AppStore.entitlements "$app"
dest=export; [[ "${1:-}" == "--upload" ]] && dest=upload
plutil -create xml1 build/store/export.plist
plutil -insert method -string app-store build/store/export.plist
plutil -insert destination -string "$dest" build/store/export.plist
plutil -insert signingStyle -string automatic build/store/export.plist
plutil -insert teamID -string "$TEAM_ID" build/store/export.plist
xcodebuild -exportArchive -archivePath "$archive" -exportPath build/store/out -exportOptionsPlist build/store/export.plist "${auth[@]}"
if [[ "$dest" == export ]]; then ls -la build/store/out; fi
