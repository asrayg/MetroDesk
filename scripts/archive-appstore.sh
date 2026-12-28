#!/bin/bash
# Builds the sandboxed Mac App Store package and uploads it to App Store Connect.
#   TEAM_ID=XXXXXXXXXX METRODESK_SERVER=relay.example.workers.dev BUILD=1 scripts/archive-appstore.sh [--upload]
# Xcode must be signed in to the team. It creates the signing certificates and App IDs it needs.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TEAM_ID:?}" "${METRODESK_SERVER:?host name of the deployed relay, without https://}"
if [[ "${1:-}" == "--upload" ]]; then
  curl -fsS -o /dev/null "https://$METRODESK_SERVER/StationPrediction.svc/json/GetPrediction/All" || { echo "The relay isn't answering; the app would have no data." >&2; exit 1; }
fi
xcodegen generate --quiet
rm -rf build/store; mkdir -p build/store
xcodebuild archive -project MetroDesk.xcodeproj -scheme MetroDesk -configuration Release -archivePath build/store/MetroDesk.xcarchive \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM_ID" APP_ENTITLEMENTS=AppStore.entitlements \
  METRODESK_SERVER="$METRODESK_SERVER" CURRENT_PROJECT_VERSION="${BUILD:-1}" | grep -E "error:|ARCHIVE" || true
dest=export; [[ "${1:-}" == "--upload" ]] && dest=upload
plutil -create xml1 build/store/export.plist
plutil -insert method -string app-store build/store/export.plist
plutil -insert destination -string "$dest" build/store/export.plist
plutil -insert teamID -string "$TEAM_ID" build/store/export.plist
xcodebuild -exportArchive -archivePath build/store/MetroDesk.xcarchive -exportPath build/store/out -exportOptionsPlist build/store/export.plist -allowProvisioningUpdates
