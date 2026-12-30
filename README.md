# Volt Lab

An OBD-II scanner for iPhone, made for EVs: battery health, the 12 V battery and its charger, performance timing, charge curves and trouble codes, through a Bluetooth LE or Wi-Fi ELM327 adapter. Deep data for Hyundai, Kia and Genesis E-GMP cars; standard OBD-II for any other car. No accounts, no backend, no analytics.

```
PreconditionKit/   The core in plain Swift: ELM327, decoding, diagnosis, timing, a simulated car (swift test)
EV6Precondition/   The iOS app: SwiftUI screens, Bluetooth, storage
project.yml        XcodeGen spec for the Xcode project
codemagic.yaml     Codemagic workflows: tests + simulator build, and TestFlight
docs/              APP-STORE.md (submission pack), KIA-CONNECT-ARCHIVE.md (what the app used to be)
```

The project began as EV6 Precondition, a Kia Connect app. HANDOVER.md, FUNCTIONS.md, TESTS.md, `fixtures/`, `screenshots/` and `reference-source/` belong to that version; the code is on branch `archive/kia-connect-full`.

## What the app does

- **Car:** the car drawn from its own live data, a 12 V card, gauges.
- **12 V battery:** whether the ICCU is charging it, a verdict with its reasons, live figures, a start-up test compared with the car's own earlier ones, history labelled by battery, load tests, failed starts, and PDF reports. It never judges the battery while the car is awake: a good and a brand-new battery read the same then. "Suspect" takes repeated rested lows or a failed load test (`TwelveVoltAnalysis`, `TwelveVoltLog`). The voltage at the OBD port (`ATRV`) shows even with the car asleep. Verdict thresholds are in `TwelveVoltLimits`; they are rules of thumb, not the maker's limits.
- **Battery:** state of health, every cell and module, and a PDF report.
- **Performance:** 0–60, quarter mile, in-gear, braking, and a GPS lap timer.
- **Codes:** every module's codes, OBD-II stored, pending and permanent codes, a 12 V quick scan, a dated history of every scan, save and share, clear.
- **More:** charging, live graphs and CSV recording, all sensors, raw data, modules and VIN, trip computer, and a demo car with selectable 12 V situations.

Apart from clearing trouble codes, which always asks first, the app only reads. It never requests identifiers that aren't on its known list.

## Building the iPhone app

The Xcode project is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen), so it isn't committed.

- **Codemagic:** the `ios-ci` workflow runs on every push: PreconditionKit's tests, then an unsigned simulator build. `ios-testflight` builds a signed app and uploads it to TestFlight. The App Store Connect app (Apple ID 6817129603, bundle ID `com.luciusgee.ev6precondition`) and the `shopfair-asc-key` integration are already set.
- **On a Mac:** `brew install xcodegen && xcodegen generate`, then open `EV6Precondition.xcodeproj`.
- **Core logic only (any OS):** `swift test --package-path PreconditionKit`.

To ship: `git push origin main:release` builds and uploads to TestFlight. A GitHub Actions job also builds the app on macOS for every push, with readable compiler logs.
