# Droppy

Droppy warns you a few minutes before you drive into a cell dead zone and tells you
roughly how long you'll be without signal, so you can wrap up a call instead of being
cut off mid-sentence.

It predicts coverage along your route from two sources:

- **FCC carrier coverage claims** (National Broadband Map, per carrier).
- **Real drives**: every phone running Droppy probes its cellular connection as it
  drives and shares where the signal actually held or dropped. Your own drives count
  for more in your own predictions.

Probing speeds up near known dead zones, so each pass through one maps where it starts
and ends more precisely.

## What's here

| Path | What it is |
|------|------------|
| `ios/` | The iPhone app (SwiftUI, iOS 17+): drive screen, alerts, Live Activity, Siri shortcuts. The XcodeGen spec is `ios/project.yml`. |
| `DroppyCore/` | Swift package with the app's logic: coverage model, dead-zone detection, alert planning, probe scheduling, route matching and the local SQLite store. Builds and tests on Linux too. |
| `server/` | Backend (Node, Hono, Postgres on Vercel + Neon): takes sample uploads, serves coverage tiles, imports FCC data. See `server/README.md`. |
| `docs/API.md` | The app ↔ server contract and the coverage model. |
| `docs/SETUP.md` | One-time setup for TestFlight and the server. |

## How a drive works

1. Pick a destination, or just start driving. Droppy matches routes you drive often.
2. Coverage tiles for the whole route are fetched and cached up front, so predictions
   keep working after you lose signal.
3. Along the route, Droppy builds a coverage profile and finds stretches likely to be
   dead (at least 250 m long).
4. You get a heads-up at your chosen lead time (3 minutes by default) and a final
   warning about 30 seconds out. Each comes as a time-sensitive notification, an
   optional spoken alert, and an update to the Live Activity on the Lock Screen and
   Dynamic Island. Each warning says how long the gap should last.
5. Meanwhile the phone probes its cellular link (a TCP handshake forced onto cellular,
   plus instant path-change events) and records what it finds. Samples near where a
   trip starts and ends stay on the phone.

## Development

```sh
# Logic + store tests (macOS or Linux; Linux needs libsqlite3-dev)
swift test --package-path DroppyCore

# Server
cd server && npm install && npm run typecheck && npm test

# iOS app (macOS with Xcode 16+)
brew install xcodegen
cd ios && xcodegen generate && open Droppy.xcodeproj
```

There's a built-in demo drive (Denver → Telluride, four dead zones) under Settings →
Demo, or launch with `-simulateDrive -simTimeScale 8`. It never touches your saved
data.

CI (`.github/workflows/ci.yml`) runs the core tests, the server tests and the iOS UI
tests on a simulator. The UI tests click through onboarding, every tab, the simulated
drive, and a real MapKit search and route, saving screenshots as a build artifact.
`testflight.yml` uploads a build to TestFlight once the setup in `docs/SETUP.md` is done.
