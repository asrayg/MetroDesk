#!/bin/bash
# Unit tests. Set METRODESK_LIVE_KEY to also check decoding against the real WMATA feeds.
set -euo pipefail
cd "$(dirname "$0")/../Packages/MetroCore"
swift test
