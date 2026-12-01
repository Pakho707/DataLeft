# DataLeft — eSIM data tracker widget for iPhone

> **For Claude Code:** this README is the full spec. Read it top to bottom, then build the project described here. Ask me before changing any decision in "Constraints & decisions".

## The problem

I use a **Revolut eSIM** (data-only travel plan, provided by 1GLOBAL) on an **iPhone 16**. To see how much data I have left, I have to open Revolut → RevPoints → eSIM → my plan. Revolut has no widget and no public API.

## The solution

A small SwiftUI app plus a home screen widget that **counts cellular bytes on the phone itself** and shows:

```
Revolut eSIM
3.42 GB left
of 10 GB · 66% used
[ ↻ ]
```

The app doesn't connect to Revolut. It reads the iPhone's cellular interface counters, subtracts usage since the plan started, and shows what's left.

## How it works

1. **Read counters.** Use `getifaddrs()` and loop over interfaces whose name starts with `pdp_ip` (cellular). For `AF_LINK` entries, cast `ifa_data` to `if_data` and read `ifi_ibytes` + `ifi_obytes`. Sum across all `pdp_ip*` interfaces.
2. **Handle the gotchas:**
   - **Counters reset on reboot.** Store the last snapshot. If the current value is lower than the last snapshot, or `sysctl kern.boottime` changed, treat it as a reboot: add the stored total to the accumulated usage and start counting again from 0.
   - **32-bit wraparound.** `if_data` counters are `UInt32` and wrap at 4 GiB. If the delta is negative and no reboot happened, add `2^32`.
   - Take snapshots often (on every app open, widget refresh and intent run), so a reboot or a wrap loses as little as possible.
3. **Store state** in a shared App Group `UserDefaults` (`group.<bundle-id>.dataleft`) so the app and the widget see the same numbers:
   - `planSizeBytes`, `planStartDate`, `accumulatedBytes`, `lastRawCounter`, `lastBootTime`, `lastUpdated`
4. **Compute** `used = accumulatedBytes + (currentRaw - lastRaw)` and `left = planSizeBytes - used - calibrationOffset`.

## Features (MVP, in this order)

1. **App screen**
   - Big "GB left" number with a progress ring, refreshed **every second while the app is open** (this is the truly real-time view).
   - "New plan" button: enter plan size (GB). This resets the counters to the current baseline.
   - "Calibrate" button: I type the exact "remaining" number shown in the Revolut app, and the app stores the difference as `calibrationOffset`.
2. **Home screen widget** (WidgetKit, small and medium sizes)
   - Shows GB left, % used, and "updated X min ago".
   - **Interactive refresh button** (iOS 17+ `Button(intent:)` with an `AppIntent`): tapping it reads the counters right away and reloads the timeline. This is how the widget gets as close to real time as iOS allows.
   - Timeline policy: request refreshes about every 15 minutes (iOS decides the real interval).
   - Color: green > 30%, orange 10–30%, red < 10%.
3. **Lock screen widget** (`accessoryCircular` gauge + `accessoryInline` "3.4 GB left").
4. **Low-data notification** at 20% and 5% left, checked whenever counters are read.

## Constraints & decisions

- **Real time = in the app and on tap.** iOS throttles widget refreshes (roughly 40–70 per day). The widget can't tick live; the refresh button and the open app cover that. Don't try background-fetch hacks or a fake keep-alive to get around it.
- **No Revolut login and no scraping.** Never ask for Revolut credentials and never call Revolut's private API.
- **Counts all cellular data.** Assume the Revolut eSIM is the only line with cellular data turned on (physical SIM data off). iOS doesn't let apps tell which SIM a `pdp_ip` interface belongs to. Show this as a one-line note in the app.
- **Expect a small overcount.** Revolut doesn't charge for traffic from the Revolut app itself, but this counter includes it. Calibration fixes the drift.
- **No network access, no analytics, no third-party dependencies.** Everything stays on the device.
- **Tech:** Swift 5.10+, SwiftUI, WidgetKit, AppIntents, minimum iOS 17. A bit of C interop for `getifaddrs` is fine (or use the Darwin module directly from Swift).

## Project structure

```
DataLeft/
├── DataLeft/                  # App target
│   ├── DataLeftApp.swift
│   ├── ContentView.swift      # big number, ring, buttons
│   └── PlanSetupView.swift    # new plan + calibrate sheets
├── Shared/                    # added to BOTH targets
│   ├── CellularCounter.swift  # getifaddrs + reboot/wrap logic
│   ├── UsageStore.swift       # App Group UserDefaults
│   └── Formatters.swift       # bytes → "3.42 GB"
├── DataLeftWidget/            # Widget extension target
│   ├── DataLeftWidget.swift   # provider, entry, views (home + lock screen)
│   └── RefreshIntent.swift    # AppIntent for the refresh button
└── DataLeftTests/
    └── CellularCounterTests.swift  # reboot + wraparound math with fake values
```

## Setup steps (for me, on the Mac)

1. Xcode → new iOS App project "DataLeft" (SwiftUI). Add a **Widget Extension** target (include no Live Activity).
2. Signing & Capabilities: add the **App Groups** capability to *both* targets with the same group ID.
   - With a free Apple ID, the app expires after 7 days and has to be reinstalled from Xcode. A paid account ($99/yr) removes that limit. If the free personal team rejects App Groups, tell me.
3. Plug in the iPhone, enable Developer Mode (Settings → Privacy & Security), then build and run.
4. Long-press the home screen → add the DataLeft widget.

## Definition of done

- [ ] Unit tests pass for: normal delta, reboot (counter drops), 32-bit wrap, plan reset, calibration.
- [ ] On a real iPhone, streaming a ~50 MB video over cellular raises "used" by about 50 MB in the app.
- [ ] After a phone restart, accumulated usage is kept (not lost or doubled).
- [ ] Tapping the widget refresh button updates the number within about 1 s.
- [ ] Result matches the Revolut app's "remaining" within about 5% after a day of normal use.

## Out of scope (for now)

Live Activities / Dynamic Island, Apple Watch, multiple plans, per-app breakdown, Android.
