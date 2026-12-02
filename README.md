# Redline OBD — iOS OBD-II scanner

Redline is a native SwiftUI app for iPhone. It works with Bluetooth LE ELM327-compatible adapters and is designed for the **Hyper Tough HT500** / Innova RepairSolutions2-style dongles. It also works with Veepeak BLE, Vgate iCar Pro BLE, LELink and other BLE ELM327 adapters.

## What it reads

| Area | Details |
|---|---|
| Trouble codes | Stored (Mode 03), pending (07) and permanent (0A), per ECU. Includes offline definitions for 480+ generic codes, a severity rating and manufacturer-code detection |
| Freeze frame | Mode 02: the code that set it and every supported sensor at that moment |
| Readiness | Monitor status since codes were cleared and for this drive cycle (gasoline and diesel), with an emissions-readiness verdict |
| Live data | 160+ Mode 01 PIDs decoded (all standard SAE J1979 PIDs). Gauges, sparklines, full charts, min/avg/max |
| Speed | Requests up to 6 PIDs per message on CAN cars, and falls back to single requests automatically if the adapter can't do that |
| Recording | Records time-series data during a drive and attaches it to the next report |
| Mode 06 | On-board test results with pass/fail limits, including **misfire counts per cylinder**, catalyst, O2 sensors and EVAP, with unit/scaling conversion |
| Vehicle info | VIN (decoded: maker, year, check digit), calibration IDs, CVNs, ECU names, in-use performance counters (IUPR) |
| Adapter | Battery voltage at the OBD port, protocol detection (CAN 11/29-bit, KWP, ISO 9141, J1850), raw terminal, self-test |
| Claude | **Send to Claude** hands the full scan to the Claude app on your own Claude account (no API key): diagnosis, ranked causes, test steps, **cost estimates (DIY vs shop vs dealer) in your currency**, and follow-ups in the Claude app. JSON export too. Optional in-app chat with an API key is under Settings → Claude → Advanced |

## Get the app onto your iPhone

You need an **.ipa** to sign. There are two ways to get one.

### A) GitHub Actions (no Mac needed)
1. Push this folder to a GitHub repo. The workflow in `.github/workflows/build.yml` runs on every push to `main`.
2. When the build finishes, download `Redline-unsigned.ipa` from either:
   - **Releases → "Redline (latest build)"**, which you can download straight from your iPhone, or
   - **Actions → the run → Artifacts**.
3. Sign and install it with Sideloadly, AltStore/SideStore, eSign, Feather, or any other signer.

### B) On a Mac
```bash
brew install xcodegen
python3 -m pip install pillow && python3 scripts/make_icon.py
xcodegen generate
open Redline.xcodeproj   # pick your team under Signing & Capabilities and run
```

Requires iOS 17 or later.

## Using it with the HT500
1. Plug the HT500 into the OBD port and turn the ignition **ON**. Engine running gives the best live data.
2. **Fully close RepairSolutions2.** The adapter accepts only one app connection at a time.
3. Open Redline, tap **Find Adapter**, and pick the device named **"Dongle…"**. Don't pair it in iOS Settings.
4. Tap **Run Full Scan**. The report is saved under Reports.
5. In the report, add your symptoms and then do one of these:
   - **Send to Claude**: opens the Share menu; tap **Claude**. The analysis runs in the Claude app on your own account. Or
   - **Copy & open Claude app**: copies the message and opens Claude; touch and hold the message box, tap **Paste**, send. Or
   - **Export JSON file** to keep the raw data or attach it anywhere.

   Set your city, currency and DIY skill once in **Settings → Claude** so the cost estimates fit you. Redline can't sign in to your Claude account itself: Anthropic doesn't allow third-party apps to do that, so it hands the scan to the official Claude app instead.

If anything misbehaves, go to **Settings → Adapter Self-Test** and tap **Copy self-test report**. It shows exactly what the adapter replied.

## Project layout
```
Redline/Core/    Platform-independent engine (Foundation only, unit tested on Linux and macOS)
  ELM327.swift          command channel, prompt handling, timeouts, serialization
  ResponseParser.swift  CAN ISO-TP reassembly (11/29-bit), legacy framing, headers on/off
  PIDs.swift            Mode 01 PID table and decoders
  DTC.swift             DTC decoding and offline definitions
  Monitors.swift, VIN.swift, Mode06.swift, Report.swift
  OBDSession.swift      full scan orchestration (actor)
  Simulator.swift       software ELM327 + vehicle (demo mode and tests)
  AIAnalysis.swift      prompt and Anthropic streaming (SSE) parser
Redline/App/     BLE transport, manager, stores, API client
Redline/Views/   SwiftUI screens
Tests/           XCTest suite (`swift test`)
project.yml      XcodeGen spec
```

## JSON export format
`schema: "redline.obd.report.v1"`. Top-level keys: `vehicle` (your profile and symptoms), `adapter`, `vin`, `ecus`, `monitorStatus`, `monitorsThisDriveCycle`, `dtcs[]` (code, kind, ecu, info{description, severity, system}), `freezeFrames[]`, `liveData[]` (pid, name, ecu, values[{label, value, unit, text}], raw bytes), `mode06[]` (monitor, test, value, min, max, unit, passed), `inUsePerformance[]`, `recordings[]` (channels and samples over time), `notes[]`, `adapterLog[]` (optional). All values are metric, as reported by the car.

## Limits
Redline covers standard OBD-II emissions data. ABS, airbag (SRS), body and other manufacturer modules use proprietary protocols that generic ELM327 commands can't reach.
