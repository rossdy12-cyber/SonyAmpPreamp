# DukePulse v1.2.1 — KTM Duke 125 OBD2 Reader + UDS Workshop

Gothic crimson/black BLE OBD2 reader for the **KTM Duke 125** (ELM327 / VEEPEAK-style
adapters), with a Garage (GPS trip logging, fuel economy, service reminders), a
Helmet HUD, and — new in this release — a **UDS Workshop** for extended
diagnostics.

- **Bundle ID:** `com.ross.dukepulse`
- **Version:** `1.2.3` (`MARKETING_VERSION`), build `6` (`CURRENT_PROJECT_VERSION`)
- **Min iOS:** 16.0 · iPhone portrait · SwiftUI + WKWebView-free, MapKit Garage
- **Source:** `DukePulse/DukePulse/DukePulseApp.swift` (single-file app, ~2.3k lines)
- **Project generation:** `project.yml` (xcodegen) at this folder root

---

## What v1.2.1 adds — the UDS Workshop ("Shop" tab)

New 7th tab (wrench icon). It pauses the normal live PID polling while active and
switches the ELM327 into UDS diagnostic addressing (TX `7E0`, RX filter `7E8`,
headers on):

| Preset | Payload | Purpose |
|---|---|---|
| ENTER SESSION | `1003` | Extended diagnostic session |
| READ VIN | `0902` | Vehicle identification number |
| READ ECU PART NO | `22 F187` | Bosch hardware part number |
| READ CALIBRATION ID | `22 F189` | Calibration identifier |
| READ PROGRAMMING ID | `22 F190` | Programming/software identifier |
| DTC SETTING OFF/ON | `2801` / `2802` | Toggle DTC recording while working |
| SWEEP DIDs F180–F1FF | `22 F1xx` × 128 | Read-only sweep — logs every DID that answers. This is the hunt for clock/service data DIDs |
| RAW TESTER | any hex | Manual UDS frame exchange with full logging |

Behaviour notes:

- ISO-TP multiframe responses are handled automatically (flow control `30 00 00`,
  consecutive-frame reassembly, length-trimmed to the first frame's declared size)
- Negative responses are decoded (`7F` → service + NRC)
- **No security access (0x27) bypass is implemented or attempted.** Write
  services (`2E`/`31`) are only reachable manually via the raw tester, on
  explicit user action. Calibration/flash regions are not touched.
- Leaving the session restores normal live polling automatically

## Also in the app

- Dashboard: RPM/speed/temp/lambda gauges + session records
- Sensors: full KTM PID set (probes supported PIDs via `0100` bitmask)
- Faults: DTC read/clear (Mode 03/04)
- Garage: GPS trip recorder w/ track map, L/100km + UK MPG, service reminders
- Connect: BLE adapter pairing (SSIDs incl. VEEPEAK + classic ELM327 minis)

---

## Building

### Option A — the repo's Codemagic dispatcher (preferred)

The repo root has `codemagic.yaml`: on push to `main` it diffs the changed
top-level folders and runs each folder's `build-and-publish.sh`. Requirements:

- Codemagic app connected to `rossdy12-cyber/SonyAmpPreamp` (GitHub)
- Environment variable group **`sidestore`** containing `SIDESTORE_UPLOAD_TOKEN`
- Instance: `mac_mini_m2`, Xcode latest

To build **only DukePulse**, push a commit that touches `DukePulse/**`
(the dispatcher detects changed folders via `git show --name-only`).
Note: Codemagic does **not** honour `[skip ci]` commit tags; commit only what
should build.

### Option B — manual / CI script

```bash
cd DukePulse
if ! command -v xcodegen >/dev/null 2>&1; then brew install xcodegen; fi
xcodegen generate
xcodebuild clean build \
  -project DukePulse.xcodeproj \
  -target DukePulse \
  -configuration Release \
  -sdk iphoneos \
  SYMROOT="$PWD/build" \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

mkdir -p out/Payload
cp -R "build/Release-iphoneos/DukePulse.app" out/Payload/
( cd out && zip -qry DukePulse.ipa Payload )
```

**Publishing (365-day signing happens on the NAS):**

```bash
curl -fsSL -X POST \
  -H "X-Upload-Token: $SIDESTORE_UPLOAD_TOKEN" \
  -H "Content-Type: application/octet-stream" \
  -H "X-App-Subtitle: KTM Duke 125 OBD2 reader + UDS workshop" \
  --data-binary @out/DukePulse.ipa \
  "https://navidrome.nas-server.co.uk/sidestore-api/upload?bundleId=com.ross.dukepulse&version=1.2.1&name=DukePulse"
```

The NAS receiver zsigns with the 365-day certificate (team `G42YL9QS8W`),
updates the store catalog + OTA manifest, and **fires an APNs push notification
to registered phones automatically** on every upload.

**Verify the artifact before installing (embedded version + icon):**

```bash
curl -fsSL "https://navidrome.nas-server.co.uk/sidestore-api/verify-ipa?bundleId=com.ross.dukepulse"
# expect: "version": "1.2.1"
```

---

## Version pins (do not regress)

| File | Key | Value |
|---|---|---|
| `DukePulse/project.yml` | `MARKETING_VERSION` | `1.2.3` |
| `DukePulse/project.yml` | `CURRENT_PROJECT_VERSION` | `6` |
| `DukePulse/build-and-publish.sh` | `VERSION` | `1.2.3` |

(If a future change bumps these, keep all three in sync — GitHub Actions reads
project.yml, the Codemagic/NAS path reads build-and-publish.sh. An earlier
collision shipped two different "1.2.0" builds from the two repos; this README
documents the reconciled state.)

## Known issues / context

- The dash clock resetting to 01.01.2018 is likely the instrument cluster's
  internal backup battery — hardware, not fixable over OBD2. The DID sweep may
  discover an RTC DID; if a writable one appears, a clock-sync write can be added.
- GitHub Actions macOS arm64 runners were capacity-starved during this release;
  Codemagic (`mac_mini_m2`) is the fallback/primary builder when that happens.
- Two remotes exist: `github` (rossdy12-cyber/SonyAmpPreamp) is source of truth;
  `sidestore` (NAS mirror, port 18998) is what Codemagic actually clones. Keep
  both in sync after pushing.
