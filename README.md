<div align="center">

# ⚡ PowerScope

**A native macOS battery and USB-C Power Delivery monitor that tells you what your charger actually negotiated, and whether the numbers can be trusted.**

![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-Charts%20%7C%20Observation-0A84FF?logo=swift&logoColor=white)
![SwiftData](https://img.shields.io/badge/SwiftData-history-5E5CE6)
![IOKit](https://img.shields.io/badge/IOKit-AppleSmartBattery-555555?logo=apple&logoColor=white)
![SMC](https://img.shields.io/badge/SMC-read--only-555555?logo=apple&logoColor=white)
![USB PD](https://img.shields.io/badge/USB%20PD-3.1%20%C2%B7%20EPR-34C759)
![macOS](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)
![Xcode](https://img.shields.io/badge/Xcode-27-1575F9?logo=xcode&logoColor=white)
![Version](https://img.shields.io/badge/version-1.5.1-0A84FF)
[![Tests](https://github.com/AndyUneducated/PowerScope/actions/workflows/ci.yml/badge.svg)](https://github.com/AndyUneducated/PowerScope/actions/workflows/ci.yml)

<img src="docs/screenshots/overview.png" width="760" alt="Overview">

</div>

---

## ✨ Features

### 🧭 Overview
- 🔋 **At a glance**: a two-ring gauge (charge level outside, charging speed inside), the state, time to full or time remaining, and a power budget bar with a legend: ● Mac ● Battery ○ Spare
- 🗂️ **Three grouped cards** instead of eight tiles: charge (mAh), health (with cycles) and battery temperature (with its lifetime range); electrical details live on the Charging page

### 🔋 Battery
- 💚 **Health**: full charge ÷ design capacity, plus nominal health and Apple's 80 % service threshold
- 🔁 **Cycles**: cycle count against the rated cycle life
- 🌡️ **Battery temperature**: current, virtual and lifetime min / max / average
- 🧱 **Cells**: per cell-group voltage and Qmax, with the voltage spread between groups
- 🏷️ **Identity**: serial, gauge chip, cell vendor, manufacture code, chemistry ID, gauge firmware

### 🔌 Charging and USB-C PD
- ⚡ **Now card**: three large readings (what the charger delivers, the negotiated contract, battery power) and a **power budget bar** showing how much of the charger's contract the system and the battery use, and the headroom left; it turns amber when the battery has to help a charger that is not enough
- 🧭 **Ordered by what you check most**: Now, live voltages and PD link come first; charger, cross-check, consistency checks, ports, voltage sources and raw codes are collapsible, show a one-line status when collapsed, and remember whether they are open
- 🤝 **Negotiated contract**: the PDO actually in use (Fixed, PPS, AVS, including EPR 28 V), with voltage, current and power
- 🧮 **Source capabilities**: every PDO the charger offers, decoded per USB PD 3.1, with source flags
- ✅ **Cross-check**: the contract is compared with four other places macOS reports it
- 📡 **Voltage sources**: every voltage labeled as measured, setpoint or derived, with where it comes from
- 🩺 **Consistency checks**: pack vs cells, gauge vs SMC, telemetry vs SMC, input stability, link stability, data freshness
- 🔗 **PD link health**: reconnects, hard resets, renegotiations and rejected requests, logged even between samples. Plugging a charger in or out is not an issue: an isolated re-attach and its handshake fold into one "Charger attached" event, and only repeated re-attaches within 2 minutes count; **Clear** resets the issue counts and timeline (the chip's own totals become a baseline, since they cannot be reset)
- 🔌 **Ports**: every physical USB-C and MagSafe input with the charger actually connected, and every port controller with what its source offers, EPR support, request and power budget; cached entries from a disconnected charger are shown as not connected
- 🚀 **Charging speed**: judged by measured battery power (fast ≥ 30 W, very fast ≥ 60 W), not by the `IsCharging` flag

### 🌡️ Cooling
- 🧠 **Chip temperature**: the average of the CPU and GPU die sensors, with the hottest sensor beside it. Sensor tables are model-specific and undocumented; only `Mac17,6` (M5 Max MacBook Pro) has one so far. Other Macs show "Chip (hottest)", the highest of the CPU/GPU die-sensor groups (`Tp`, `Tg`, `Te`, `Tf`, without known fixed setpoints such as `Tf06`/`Tf16`/`TCMb`)
- 🌀 **Fans**: speed of each fan against its own minimum and maximum
- 🎛️ **Fan control**: Automatic, Manual (a speed for up to an hour) or Boost (full speed for 10 or 30 minutes, "+10 min" up to an hour); see [Fan control](#-fan-control)
- 🔎 **Sensors**: CPU and GPU averages, hottest sensor, battery sensors; "All sensors" opens Raw Data on the full temperature list
- 📈 **Last hour**: chip temperature and fan speed charts (on Macs with a battery, which is where history is recorded; the fan chart only on Macs with fans)

### 📈 History
- ⏱️ Readings every **1 s**, stored per **5 s window** with average, minimum and maximum
- 🗓️ Kept for **7 days** in SwiftData, together with the PD event log
- 📊 Charts for power, current, battery voltage, input voltage (with the negotiated contract), charge, battery temperature, chip temperature and fan speed
- 🕳️ Periods when the app was not running show as gaps, not as straight lines
- 📤 **CSV export** of the full history and the PD event log (File ▸ Export, or the History page)

### 🧭 App
- 🪟 Main window with Overview, Charging, Cooling, History, Battery Health and Raw Data pages
- 📍 Menu bar item with live power by default (battery power, system load or input power), optional percentage, time remaining and battery temperature. While PowerScope holds the fans, the item starts with the countdown ("Fans max 8:42", "Fans 60 % 52:10") whatever the options, so the fans are never left fast without a sign
- 🧭 Menu bar panel in three sections: Power (system load against the charger's budget), Battery (charge, state, health, cycles, temperature) and Cooling (chip temperature and its change over five minutes, fan speeds, "Max fans 10 min" / "30 min" or the countdown with "Back to Auto" and "+10 min"; "Set speed…" opens the Cooling page), then 30 minutes of load and chip temperature
- 📏 The menu bar item stays steady without wasting space: fixed-width digits, and each part keeps room for the widest value it showed in the last five minutes. Watts that keep crossing a digit hold one width; a value that has stayed short for five minutes takes only the room it needs. Time remaining is left out while there is no estimate (or one beyond 99 h); a Mac without a battery shows its system load
- ⚙️ Settings page at the bottom of the sidebar (⌘,): what the menu bar shows (battery temperature included, off by default), launch at login, °C or °F, and clearing the stored history
- 🚪 The Dock icon shows while a window is open and goes away when you close it, leaving the app in the menu bar; started at login, it opens straight into the menu bar
- 💤 Keeps sampling from the menu bar after the window closes, at about 1.8 % of one core

---

## 📸 Screenshots

| Charging: now, live voltages, PD link | Details collapsed with status summaries |
| :---: | :---: |
| <img src="docs/screenshots/charging.png" width="420"> | <img src="docs/screenshots/charging-details.png" width="420"> |
| **Ports** | **Raw data** |
| <img src="docs/screenshots/ports.png" width="420"> | <img src="docs/screenshots/raw.png" width="420"> |
| **Battery health** | **History** |
| <img src="docs/screenshots/battery.png" width="420"> | <img src="docs/screenshots/history.png" width="420"> |
| **Menu bar panel** | **Menu bar panel, light** |
| <img src="docs/screenshots/menubar.png" width="260"> | <img src="docs/screenshots/menubar-light.png" width="260"> |
| **Settings** | |
| <img src="docs/screenshots/settings.png" width="420"> | |

---

## 🏗️ Architecture

```mermaid
flowchart TB
    subgraph Sources["🍎 macOS data sources"]
        direction LR
        B["AppleSmartBattery<br/>Pack · Bank · Cells"]
        PC["PortControllerInfo<br/>PDOs · RDO · counters"]
        CH["AppleChargerData"]
        PS["IOPortFeaturePowerSource"]
        IOPS["IOPowerSources"]
        SMC["AppleSMC<br/>VD0R · B0AV · PDTR"]
    end

    subgraph Read["📥 Reading"]
        direction LR
        BR["BatteryReader"]
        PD["PDState + PDDecoder"]
        RES["PDContractResolver"]
        DET["PDEventDetector"]
        SR["SMCReadings"]
    end

    subgraph Core["🧠 State"]
        direction LR
        SNAP["BatterySnapshot<br/>+ cross-checks"]
        MON["BatteryMonitor<br/>@Observable · 1 Hz + IOKit notifications"]
        EV["PD event log<br/>folded per 60 s"]
        WIN["5 s window<br/>avg · min · max"]
    end

    subgraph Store["💾 SwiftData"]
        direction LR
        PSM["PowerSample"]
        PDE["PDEvent"]
    end

    subgraph UI["🖥️ SwiftUI"]
        direction LR
        MAIN["Main window<br/>5 pages"]
        MB["Menu bar<br/>label + panel"]
        TH["Theme<br/>color rules"]
        CSV["CSVExport"]
    end

    B --> BR
    CH --> BR
    IOPS --> BR
    PC --> PD
    PS --> PD
    SMC --> SR
    PD --> RES
    BR --> SNAP
    RES --> SNAP
    SR --> SNAP
    SNAP --> MON
    MON --> DET --> EV --> PDE
    MON --> WIN --> PSM
    PSM --> MON
    PDE --> MON
    MON --> MAIN
    MON --> MB
    TH -.-> MAIN
    TH -.-> MB
    MON --> CSV
```

### 🧩 Modules
- 📥 **`BatteryReader`**: copies each IOKit registry entry in one call, so all values come from the same instant
- 🔬 **`PDDecoder`**: pure USB PD 3.1 decoding of PDOs and RDOs (Fixed, Battery, Variable, PPS, EPR AVS, SPR AVS)
- 🧭 **`PDContractResolver`**: decides which contract is in use (see below)
- 🗂️ **`PDState`**: port controllers, physical ports and their sources, the source macOS elected, and the cross-checks
- 🚨 **`PDEventDetector`**: pure detection of PD link events from counter deltas and contract changes, plus the 60 s folding rule
- 📤 **`CSVExport`**: RFC 4180 CSV of history windows and PD events
- 🎛️ **`SMC`**: minimal read-only AppleSMC client (no root needed on Apple Silicon)
- 🫀 **`BatteryMonitor`**: 1 Hz polling plus battery notifications, live 3-minute buffer, 5 s windows, PD event log, retention
- 🎨 **`Theme`**: the single source of every color in the app
- ⚙️ **`Settings/`**: setting keys and the pure logic behind them; preferences live in `UserDefaults`, and launch at login is read from the system rather than stored
- 🖥️ **`Views/`**: pages (Settings among them), charts, the menu bar item and its panel; views stop observing data while their window is hidden

---

## 🎯 How accuracy works

### 🤝 Which PD contract is in use
macOS reports the contract in several places, and none is reliable alone:

| Source | What it gives | Caveat |
| --- | --- | --- |
| 🧭 Power manager (`UsbHvcHvcIndex`) | Which PDO is selected | Reads 255 while the link re-attaches |
| 📟 PMU setpoint (`IPDInputVoltage`) | The input voltage the system is configured for | Falls back to 5 V without a contract |
| 📨 Port controller RDO | The request, including operating current | Lags: kept the old 20 V request for minutes after an EPR 28 V contract started |
| 🗳️ Elected source (`WinningPowerSourceOption`) | macOS's chosen option per port | A disconnected charger's entry stays, unregistered; only registered entries are used |

`PDContractResolver` uses them in this order:
1. 🥇 The power manager's selection, on a port where that PDO agrees with the PMU setpoint
2. 🥈 Otherwise the PDO whose voltage matches the PMU setpoint
3. 🥉 Otherwise the RDO, flagged as unconfirmed

Only controllers with a charger attached (non-zero PD state or source types) are considered: a controller keeps its last charger's PDOs and RDO after it is unplugged, and those cached values must never become the contract. Without external power there is no contract at all.

Then:
- 🔢 PDO positions follow the spec: SPR objects at 1–7, EPR objects from 8
- 🧷 The RDO supplies the operating current only when it names the same PDO; otherwise the PDO limit is shown as `≤`
- 🎚️ PPS / AVS voltages come from a matching RDO or the PMU, never from the PDO maximum

### 📡 Which voltage is real
- 🔵 **Setpoints**: negotiated VBUS, elected VBUS, PMU input setpoint, charge target per cell
- 🟢 **Measured**: system input (telemetry and SMC `VD0R`), battery pack (gauge and SMC `B0AV`)
- 🔋 Battery current and power come from the SMC (`B0AC`, every second); the gauge's `Amperage` can lag by tens of seconds after a plug or unplug, so it is only a fallback, also used when the SMC's direction disagrees with input minus system load
- ⚪ **Derived**: sum of cell groups
- ℹ️ The system input is an internal rail behind the input switches, not VBUS; it reads slightly below the negotiated voltage under load
- ℹ️ This Mac does not report a measured VBUS (`ChargerVBUS` is 0), and the app says so instead of guessing

### 🩺 Consistency checks
- 🔋 Gauge pack vs sum of cells: within 30 mV + 35 mΩ × |I|
- 🔄 Gauge pack vs SMC pack: only when the gauge value is under 2 s old
- 🔌 Telemetry input vs SMC input: only while the input is steady
- 🤝 Negotiated vs elected source
- 📉 Input stability over the last 30 s
- 🔗 PD link stability over the last 10 minutes
- ⏳ Gauge data freshness

---

## 🎨 Colors

Three rules, defined in `Theme.swift`. Nothing else gets a color.

| Rule | Scale | Where |
| --- | --- | --- |
| 🔋 **Level** | 🔴 0–10 % → 🟠 20 % → 🟡 40 % → yellow-green 60 % → 🟢 100 %, interpolated | Outer ring, charge bar |
| ⚡ **Speed** | Power into the battery, 0–100 W: pale chartreuse → green 20 W → mint 40 W → teal 60 W → cyan 80 W → bright sky 100 W, interpolated | Inner ring, status badge, battery figure while charging |
| ⚠️ **Attention** | ⚪ neutral → 🟠 amber → 🔴 red | Battery assisting, ≤ 20 % / ≤ 10 % on battery, PD link problems, readings out of range |

![Ring states](docs/screenshots/ring-states.png)

- ⭕ **Two rings**: the outer ring is the charge level; the inner ring is charging speed on a fixed 100 W scale, so chargers compare directly. It is hidden when the battery is idle or discharging, and drawn backwards in amber when the battery helps a charger that is not enough
- 🚀 **Speed tiers**: trickle < 10 W, charging 10–30 W, fast 30–60 W, very fast ≥ 60 W
- 🎯 The speed scale's top is a bright sky blue kept apart from the charts' input blue
- 📊 **Chart series** are colored by source everywhere: 🔵 supply side, 🟢 battery, 🟣 system load, ⚪ temperature
- 🧮 **Metric tiles** stay neutral and only turn amber or red when a value is off (temperature ≥ 40 / 45 °C, health < 80 %, cycles past design)
- 🎛️ The app follows the system accent color

---

## ⚙️ Performance
- 📥 One full read costs under 1 ms; reading only selected keys would save about 0.07 ms and lose the single-instant snapshot
- 💤 SwiftUI keeps closed windows and the menu bar panel alive, so views stop observing data while hidden
- 🗃️ The Raw Data list is built only while that page is open
- 🌡️ Chip temperatures and fans are read every second only while the Cooling page, the open menu bar panel or Raw Data shows them, or a fan mode runs; otherwise every 5 s, for the history. On `Mac17,6` one read takes ~7 ms; on Macs without a sensor table only the die-sensor groups are read (~27 ms instead of ~70 ms for every temperature key)
- 📏 Measured on the Release build: **~1.8 %** of one core in the background, **~2.8 %** with the main window open

---

## 🧪 Tests
239 Swift Testing tests in `PowerScopeTests/`, run on every push by [GitHub Actions](https://github.com/AndyUneducated/PowerScope/actions/workflows/ci.yml). They replay PD data captured from a real Mac with Apple's 140 W adapter over three cables:
- 🔬 **Decoding**: 60 W, 94 W and 140 W PDOs, EPR AVS, PPS, source flags, EPR positions, RDOs
- 🧭 **Contract resolution**: stale RDO, RDO catching up, 5 V fallback, stale power budget, PMU vs selection, AVS, PPS, RDO-only
- 🚨 **Event detection**: counter deltas, counter resets, new ports, contract transitions, current appearing, the 60 s fold window
- ✅ **Cross-checks** for the EPR case
- 💾 **Storage**: a first-release store opening with the current models (migration), and sample round trips
- 📤 **CSV**: escaping, column values, empty unknowns, event ordering and quoting
- 🧹 **Clearing issues**: counts since the clear, no baseline, controller resets after a clear
- 🔋 **Battery current source**: SMC over a stale gauge, gauge fallback, energy-balance guard
- 🔌 **Plug-in vs flaky link**: the real 100 W plug-in folds into one non-issue event, the failing cable's repeated re-attaches all count, unplugging is not an issue
- 🎨 **Color rules**: level and speed scales at every stop, interpolation and clamping, the speed hue sweep, speed tiers, battery thresholds, battery assisting, reading levels
- ⭕ **Ring and budget bar**: inner ring scale, cap and visibility, the amber reversed ring, captions, and the Mac / Battery / Spare legend
- 🔌 **Ports and stale data**: only live (registered) sources count as in use; controllers without an attached charger are never used for the contract, and there is no contract on battery
- ⚙️ **Settings**: menu bar text for every option (signs, values near zero, missing readings, time, battery temperature in °C and °F, everything off), the fan countdown in front in Boost and Manual even with everything off, the panel's wording (contract, chip change, countdown banner), °C and °F conversion and the regional default, clearing history without touching PD events, a failed clear that reports the error and keeps the samples, the menu bar width history (grows at once, holds the widest value for five minutes, then shrinks to what is still recent; each part and format on its own, the battery symbol included) with no room beyond what was shown, a Mac without a battery, and which windows count as open for the Dock icon
- 📊 History downsampling, formatting and registry parsing

```bash
xcodebuild test -project PowerScope.xcodeproj -scheme PowerScope -destination 'platform=macOS'
```

---

## 🌀 Fan control

Reading temperatures and fans needs no password. Setting the fan speed does: macOS only lets root write to the SMC, so PowerScope installs a small root helper the first time you click **Enable fan control…** (Cooling page or Settings). macOS asks for an administrator password; PowerScope never sees it.

**What gets installed**
- 🧩 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper`: the helper, a root LaunchDaemon that only writes fan speeds and hands the fans back to macOS
- 📄 `/Library/LaunchDaemons/local.powerscope.fanhelper.plist`: starts it at boot and keeps it running
- 🔐 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client`: the one PowerScope executable allowed to talk to the helper (its path and its code signature's cdhash)
- 🧪 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method`: the write method the helper's self-test found to work on this Mac

**Trust.** The helper accepts connections only from the PowerScope executable recorded at install, matched by path *and* cdhash. Every PowerScope update changes the cdhash, so after an update the Cooling page and Settings show **Update fan control…** and macOS asks for the administrator password again. Until then fan control is unavailable; reading is not affected.

**Control always goes back to macOS** (Automatic) by itself:
- ⏲️ when the time is up (a manual speed or Boost never runs longer than an hour),
- 💓 when PowerScope stops sending its heartbeat for 10 s (it quit, crashed or hangs); quitting PowerScope normally hands the fans back right away,
- 🔥 below full speed, when the chip stays at 95 °C or more for 10 s, or its temperature cannot be read for 10 s,
- 💤 when the Mac goes to sleep, and again on wake,
- 🔄 when the helper starts (boot, or a restart after a crash) and when it is stopped.

The startup and wake reverts put **every** fan back to automatic, so they also undo a manual setting made by another fan app.

**Requirements.** Apple Silicon, and PowerScope in `/Applications` (the helper is installed from the app bundle, and only a copy there may install it). On a Mac where no write method works, the self-test fails, the Mac is marked "not supported" and the helper is removed again.

**Removing it.** Settings ▸ Fan control ▸ **Remove…** returns the fans to automatic and deletes the files above (admin password again). By hand:
```bash
sudo launchctl bootout system/local.powerscope.fanhelper
sudo rm -f /Library/PrivilegedHelperTools/local.powerscope.fanhelper /Library/PrivilegedHelperTools/local.powerscope.fanhelper.client /Library/PrivilegedHelperTools/local.powerscope.fanhelper.method /Library/LaunchDaemons/local.powerscope.fanhelper.plist
```
Stopping the helper (`bootout`) returns the fans to automatic before it exits.

---

## 📦 Install
- ⬇️ Download the latest `PowerScope-vX.Y.Z.zip` from [Releases](https://github.com/AndyUneducated/PowerScope/releases) and unzip it
- 📂 Move `PowerScope.app` to `/Applications`
- 🔓 The app is signed ad hoc, so clear the download quarantine once:
  ```bash
  xattr -dr com.apple.quarantine /Applications/PowerScope.app
  ```
- 🍏 Requires macOS 15 or later on Apple Silicon

## 🛠️ Build from source

```bash
xcodebuild -project PowerScope.xcodeproj -scheme PowerScope -configuration Release -derivedDataPath build/DerivedData build
ditto build/DerivedData/Build/Products/Release/PowerScope.app /Applications/PowerScope.app
open /Applications/PowerScope.app
```

- 🔏 Signed ad hoc ("Sign to Run Locally"); App Sandbox is off because the app reads the IOKit registry and the SMC directly
- 🧭 `open PowerScope.app --args -page charging` opens a given page (`overview`, `charging`, `history`, `battery`, `raw`)

## 🚀 Releasing
- 🏷️ Versions follow [Semantic Versioning](https://semver.org); the current version is **1.5.1**
- 📝 Bump `MARKETING_VERSION` in the project and add notes in `docs/releases/vX.Y.Z.md`
- 🔖 Push a tag `vX.Y.Z`: the [Release workflow](.github/workflows/release.yml) checks the tag matches the app version, runs the tests, builds the app and publishes `PowerScope-vX.Y.Z.zip` with its SHA-256

---

## 📁 Project structure

```
PowerScope/
├── PowerScopeApp.swift          App, window and menu bar scenes
├── BatteryMonitor.swift         Polling, live buffer, 5 s windows, PD events, persistence
├── BatteryReader.swift          IOKit and IOPowerSources reading
├── BatterySnapshot.swift        One reading and its derived values
├── PowerSample.swift            SwiftData models (PowerSample, PDEvent)
├── Theme.swift                  Color rules and scales
├── Format.swift                 Number and time formatting
├── Export/CSVExport.swift       CSV export
├── Settings/
│   ├── AppSettings.swift        Setting keys, menu bar power choice, temperature unit
│   ├── MenuBarText.swift        The text beside the menu bar icon
│   └── LoginItem.swift          Launch at login (SMAppService)
├── PowerDelivery/
│   ├── PDDecoder.swift          USB PD 3.1 PDO / RDO decoding
│   ├── PDContractResolver.swift Which contract is in use
│   ├── PDEventDetector.swift    PD link events from counter deltas
│   ├── PDState.swift            Port controllers, elected source, cross-checks
│   └── SMC.swift                Read-only AppleSMC client
└── Views/                       Pages (ChargingViews for the Charging page), charts, menu bar panel, Settings page, components
PowerScopeTests/                 Swift Testing suites
docs/releases/                   Release notes, one file per version
docs/screenshots/                Screenshots used in this README
.github/workflows/               Tests on every push, releases on tags
.github/scripts/                 xcodebuild wrapper that shows crash details when a run fails
```

---

## ⚠️ Limitations
- 🔌 The registry does not say whether the source is on USB-C or MagSafe 3, so the type reads "USB PD"
- 📏 Without a measured VBUS, the true adapter output voltage needs an external USB-C meter to verify
- 🌡️ The temperature unit applies to what the app shows; CSV exports stay in °C (`battery_temperature_c`)
- 🍎 Relies on undocumented IOKit keys and SMC keys that Apple may change between macOS releases
