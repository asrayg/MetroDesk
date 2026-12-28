# MetroDesk

A native macOS app that puts live Washington DC trains and buses on your desktop: an animated wallpaper, WidgetKit widgets, a menu bar countdown and a commute planner.

![Departure Board wallpaper, demo data](docs/wallpaper-board.png)

Images in this README show demo mode, which is simulated and labelled as such.

## Install

**Download:** get the `.dmg` or `.zip` from [Releases](https://github.com/asrayg/MetroDesk/releases/latest) and move MetroDesk to Applications. It needs a Mac with macOS 13 or later, Apple silicon or Intel. There is no Windows or Linux version.

The download isn't notarized by Apple yet, so macOS blocks it the first time. On macOS 13 and 14, right-click the app and choose **Open**. On macOS 15 and later, try to open it once, then go to **System Settings > Privacy & Security** and click **Open Anyway**.

**Build it yourself:** you need Xcode 15.2 or later. No Apple Developer account is required.

```sh
scripts/install.sh
```

This builds the app, copies it to `/Applications` and opens it. Choose a station (Rosslyn is the default), then either paste a free key from [developer.wmata.com](https://developer.wmata.com/) or explore with demo data.

| | macOS 13 | macOS 14 and later |
|---|---|---|
| App, wallpaper, menu bar, commute | Yes | Yes |
| Desktop widgets drawn by the app | Yes | Yes |
| System widgets (WidgetKit) | No | Yes |

System widgets need macOS 14 because per-widget configuration uses App Intents. On macOS 13 the app starts with one of its own desktop widgets instead: drag to move it, right-click to change size or station.

## What it does

- **Wallpaper:** all six lines, trains, buses, favorite stations, clock and alerts, on every display. It sits behind desktop icons. Click a train to see how far away it is, or a nearby station to see its trains. *Rendered picture* mode is a fallback that updates your actual desktop picture once a minute, and puts the old one back when you turn it off or quit.
- **Widgets:** small (next three), medium (both directions with train length) and large (map, departures, alert). Each has its own stop, direction and theme.
- **Walking times:** how long it takes to walk to your station and others nearby, using Apple Maps directions, with a "Leave in 4 min" countdown. Trains you can't reach in time are dimmed. A `~` marks a straight-line estimate, used when directions aren't available.
- **Train distance:** click a train on any map for its distance along the track, stops away and WMATA's predicted arrival at your stations.
- **Menu bar:** next arrival, with a compact dashboard on click.
- **Commute:** saved places, walking time, buffer, "leave at" times and optional reminders. Trains that don't reach your destination are filtered out.
- **Themes:** Departure Board, Metro Map and Minimal.

![Widgets in three themes, demo data](docs/widgets.png)

## Where positions come from

| Marker | Source |
|---|---|
| Filled train | Coordinate WMATA reported in GTFS-Realtime |
| Hollow (dark) train | Estimated from the train's track circuit, when no coordinate was reported |
| Small square | Bus coordinate reported by WMATA |

A track circuit is placed proportionally between its two neighbouring stations, using WMATA's own `StandardRoutes` order and the GTFS track shape. Circuits that can't be mapped are not drawn. In two spot checks (about 60 trains each) the median gap between estimate and reported coordinate was 29 m and 93 m, and 90% were within about 320 m.

Trains point toward their destination along the track. Markers glide between the last two positions received, then stop. MetroDesk never projects a vehicle forward. Reports older than five minutes are dropped, and old data is labelled stale.

## Data use

| Data | Balanced | Real time | Battery saver |
|---|---|---|---|
| Train positions | 20 s | 10 s | 60 s |
| Bus positions | 20 s | 20 s | 60 s |
| Arrivals | 30 s | 20 s | 60 s |
| Alerts / outages | 90 s / 10 min | same | same |

Vehicle polling drops to every 5 minutes when nothing on screen shows it, everything stops while displays sleep, and Low Power Mode halves the rate. The app caps itself at 3 requests a second and 40,000 a day. The default tier is widely reported as 10 a second and 50,000 a day; WMATA's portal doesn't currently publish the figure.

Routes, stops and map shapes come from WMATA's current GTFS files, checked daily. Nothing is hardcoded.

**Widgets** read what the app last saved, so keep MetroDesk running (turn on *Open at login*). Each update carries a minute-by-minute countdown, because macOS limits how often widgets reload.

## Privacy and security

- The API key is stored only in your login Keychain and sent only to `api.wmata.com`, in a header.
- Your location is sent to Apple Maps to get walking directions, and to nobody else. Address search uses Apple Maps too. Turn location off under Stations & stops, or enter an address instead.
- There is no backend and no analytics.
- WMATA's certificate chains to a root that macOS 13 doesn't include. The app bundles that one public root (Sectigo R46, checked by fingerprint) and trusts it for `api.wmata.com` only. Its App Transport Security exception exists for the same reason; see `ServerTrust.swift`.

## Before you share it

- **API terms.** WMATA's [terms](https://developer.wmata.com/license) say not to "require your users to obtain their own keys". Entering your own key for your own use is one thing; ask api-support@wmata.com before distributing this app to others.
- **Signing.** Local builds are ad hoc signed. For other Macs you need a Developer ID and notarization, and on macOS 15+ an ad hoc build may ask for permission to use its shared widget folder.

### DMG

```sh
scripts/make-dmg.sh        # build/MetroDesk-<version>.dmg
```

To distribute, set `DEVELOPMENT_TEAM` in `project.yml`, then:

```sh
export SIGN_ID="Developer ID Application: Your Name (TEAMID)"
scripts/build.sh && scripts/make-dmg.sh
xcrun notarytool submit build/MetroDesk-1.0.0.dmg --keychain-profile <profile> --wait
xcrun stapler staple build/MetroDesk-1.0.0.dmg
```

## Development

| Command | Purpose |
|---|---|
| `scripts/build.sh --fast` | Debug build for this Mac |
| `scripts/test.sh` | Unit tests; set `METRODESK_LIVE_KEY` to include live feeds |
| `scripts/update-demo-map.sh` | Refresh the bundled demo map from GTFS |
| `MetroDesk --demo` / `--open live` / `--render-previews <dir>` | Launch options |

Debug builds also read `METRODESK_KEY` and `METRODESK_HOME`, for testing without touching your Keychain or settings.

`App/` is the app, `Widget/` the extension, `Packages/MetroCore` the shared logic (`MetroCore`) and views (`MetroUI`). The Xcode project is generated from `project.yml` with XcodeGen and committed, so XcodeGen is optional. To run from Xcode, pick your team under Signing & Capabilities.

---

Transit data provided by WMATA, as is and as available. MetroDesk is an independent project, not affiliated with or endorsed by WMATA. Predictions can be wrong or late.

## Live data without a personal key

`server/` is a small Cloudflare Worker that holds one WMATA key and shares each answer among all users, so requests to WMATA don't grow with the number of people using the app. Deploy it with `wrangler deploy`, add the key with `wrangler secret put WMATA_KEY`, then build with `METRODESK_SERVER=<host>`. `scripts/archive-appstore.sh` builds the sandboxed Mac App Store version this way.

See [PRIVACY.md](PRIVACY.md).
