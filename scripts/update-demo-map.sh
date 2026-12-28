#!/bin/bash
# Regenerates the bundled demo map from current WMATA GTFS. Usage: WMATA_KEY=... scripts/update-demo-map.sh
set -euo pipefail
: "${WMATA_KEY:?set WMATA_KEY}"
cd "$(dirname "$0")/../Packages/MetroCore"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for f in rail bus; do
  printf 'header = "api_key: %s"\n' "$WMATA_KEY" | curl -fsS -K - -o "$tmp/$f.zip" "https://api.wmata.com/gtfs/$f-gtfs-static.zip"
done
swift run -c release netgen "$tmp/rail.zip" "$tmp/bus.zip" Sources/MetroCore/Resources
