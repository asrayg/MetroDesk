#!/bin/bash
# Builds MetroDesk (unless already built) and installs it to /Applications, or ~/Applications if that isn't writable.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -d build/MetroDesk.app && "${1:-}" != "--rebuild" ]] || scripts/build.sh
dest=/Applications; [[ -w $dest ]] || { dest="$HOME/Applications"; mkdir -p "$dest"; }
osascript -e 'if application id "com.asray.metrodesk" is running then tell application id "com.asray.metrodesk" to quit' 2>/dev/null || true
sleep 1
rm -rf "$dest/MetroDesk.app"
ditto build/MetroDesk.app "$dest/MetroDesk.app"
open "$dest/MetroDesk.app"
echo "Installed $dest/MetroDesk.app"
