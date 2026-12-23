<div align="center">

# ⚡ PowerScope

**A native macOS battery and USB-C Power Delivery monitor that tells you what your charger actually negotiated, and whether the numbers can be trusted. It also shows chip temperature and fan speed, and can take over the fans for a while.**

![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-Charts%20%7C%20Observation-0A84FF?logo=swift&logoColor=white)
![SwiftData](https://img.shields.io/badge/SwiftData-history-5E5CE6)
![IOKit](https://img.shields.io/badge/IOKit-AppleSmartBattery-555555?logo=apple&logoColor=white)
![SMC](https://img.shields.io/badge/SMC-sensors%20%C2%B7%20fans-555555?logo=apple&logoColor=white)
![USB PD](https://img.shields.io/badge/USB%20PD-3.1%20%C2%B7%20EPR-34C759)
![macOS](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)
![Xcode](https://img.shields.io/badge/Xcode-27-1575F9?logo=xcode&logoColor=white)
![Version](https://img.shields.io/badge/version-1.6.0-0A84FF)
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
- 🧠 **Chip temperature**: the average of the CPU and GPU die sensors, with the hottest sensor beside it. Sensor tables are model-specific and undocumented; only `Mac17,6` (M5 Max MacBook Pro) has one so far. Every other Mac shows **"Chip (hottest)"** instead, on the Cooling page and in the menu bar panel: the highest reading of the CPU/GPU die-sensor groups (`Tp`, `Tg`, `Te`, `Tf`, without `Tf06`/`Tf16`/`TCMb`, which are not live sensors on `Mac17,6`). There is no average on those Macs, so no chip temperature is recorded in History and no five-minute change is shown
- 🌀 **Fans**: speed of each fan against its own minimum and maximum
- 🎛️ **Fan control**: Automatic, Manual (a speed you pick, for 60 minutes) or Boost (full speed for 10 or 30 minutes, "+10 min" up to 60 minutes in all). "Back to Automatic" is always one click away. It needs a root helper and an administrator password once, and Manual is offered only where the chip average can be read; see [Fan control](#-fan-control)
- ⚠️ **"Another app is controlling the fans."** appears when a fan is in manual mode and PowerScope did not put it there
- 🔎 **Sensors**: CPU and GPU averages (on a Mac with a sensor table), hottest sensor, battery sensors; "All sensors" opens Raw Data on the full temperature list (Raw Data has two lists: Battery keys and Temperature sensors)
- 📈 **Last hour**: chip temperature and fan speed charts. History is recorded only on Macs with a battery, so both need one; the chip chart also needs a sensor table, the fan chart needs fans

### 📈 History
- ⏱️ Battery and power readings every **1 s**, chip temperature and fans every 1–5 s (every second only while something shows them live), stored per **5 s window** with average, minimum and maximum (fan speed: average only)
- 🗓️ Kept for **7 days** in SwiftData, together with the PD event log
- 📊 Charts for power, current, battery voltage, input voltage (with the negotiated contract), charge, battery temperature, chip temperature and fan speed. A chart that can never have data on this Mac is left out, on the History page and in the Overview picker: Chip Temperature without a sensor table (every Mac except `Mac17,6`), Fan Speed without fans. A Mac without a battery records no history and says so
- 🕳️ Periods when the app was not running show as gaps, not as straight lines; readings collected before a sleep are dropped, not stored as a reading of the moment the Mac woke
- 🕰️ Sampling and the 7-day clean-up run on a clock that ignores changes to the system date: setting the date ahead in a running app no longer wipes the history, and setting it back no longer freezes the readings (the one case left is under Limitations)
- 📤 **CSV export** of the full history and the PD event log (File ▸ Export, or the History page); see [CSV export](#-csv-export) for the columns

### 🧭 App
- 🪟 Main window with Overview, Charging, Cooling, History, Battery Health and Raw Data pages, and Settings at the bottom of the sidebar
- 📍 Menu bar item with live power by default (battery power, system load or input power), optional percentage, time remaining and battery temperature (off by default). While PowerScope holds the fans, the item starts with the countdown ("Fans max 8:42" in Boost, "Fans 60 % 52:10" in Manual) whatever the options, so the fans are never held at a speed without a sign
- 🧭 Menu bar panel in three sections, then a chart:
  - **Power**: system load against the charger's budget, the adapter and the contract ("28 V · ≤ 5 A contract"), and a bar with a Mac / Battery legend
  - **Battery**: charge, state and battery temperature, time until full or remaining, a level bar, health and cycles. Left out on a Mac without a battery
  - **Cooling**: chip temperature with its change over five minutes (or the hottest sensor, labelled "chip (hottest)"), fan speeds, and "Max fans 10 min" / "30 min" / "Set speed…" (which opens the Cooling page). While a mode runs: the countdown with "Back to Auto", and "+10 min" in Boost. If fan control is not enabled yet or needs an update, the buttons open the Cooling page; a Mac where fan control is not supported gets one line saying so
  - **30 minutes** of system load and chip temperature (Macs with a battery; the chip line only where chip history exists)
  - Voltage, current, input power and PD link issues are no longer in the panel; they are on the Charging page
- 📏 The menu bar item stays steady without wasting space: fixed-width digits, and each part keeps room for the widest value it showed in the last five minutes. Watts that keep crossing a digit hold one width; a value that has stayed short for five minutes takes only the room it needs. Time remaining is left out while there is no estimate (or one beyond 99 h); a Mac without a battery shows its system load
- ⚙️ Settings page at the bottom of the sidebar (⌘,): what the menu bar shows (battery temperature included, off by default), launch at login, °C or °F, fan control (its state, and Enable… / Update… / Remove…), and clearing the stored history
- 🚪 The Dock icon shows while a window is open and goes away when you close it, leaving the app in the menu bar; started at login, it opens straight into the menu bar
- 💤 Keeps sampling from the menu bar after the window closes (about 1.8 % of one core when last measured, before 1.6.0; see Performance)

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

> Only the two menu bar panel pictures were taken during 1.6.0. Every picture of the main window, the Overview at the top included, predates it: the sidebar has no Cooling page, "Temperature" is now "Battery temperature" (Overview, Charging, Battery health), Raw data has no Temperature sensors list, History lacks the two new charts, and Settings lacks "Show battery temperature" and the Fan control section. The ring states picture under Colors is older too, but nothing in it changed. There is no picture of the Cooling page yet.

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
        SMC["AppleSMC<br/>VD0R · B0AV · PDTR<br/>T* sensors · F* fans"]
    end

    subgraph Read["📥 Reading"]
        direction LR
        BR["BatteryReader"]
        PD["PDState + PDDecoder"]
        RES["PDContractResolver"]
        DET["PDEventDetector"]
        SR["SMCReadings"]
        TR["ThermalReader<br/>+ SensorTable"]
    end

    subgraph Core["🧠 State"]
        direction LR
        SNAP["BatterySnapshot<br/>+ cross-checks"]
        MON["BatteryMonitor<br/>@Observable · 1 Hz + IOKit notifications<br/>chip and fans every 1–5 s"]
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
        MAIN["Main window<br/>6 pages + Settings"]
        MB["Menu bar<br/>label + panel"]
        TH["Theme<br/>color rules"]
        CSV["CSVExport"]
        FC["FanController<br/>countdown · heartbeat · install"]
    end

    subgraph Helper["🔐 Root helper (LaunchDaemon, optional)"]
        direction LR
        PV["PeerValidator<br/>path + cdhash"]
        FE["FanEngine + FanSafety<br/>revert rules · self-test"]
        SW["SMCWriter<br/>fan mode and target"]
    end

    B --> BR
    CH --> BR
    IOPS --> BR
    PC --> PD
    PS --> PD
    SMC --> SR
    SMC --> TR
    TR --> MON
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
    MAIN --> FC
    MB --> FC
    FC -- "XPC" --> PV --> FE --> SW --> SMC
    TR -. "chip average" .-> FE
```

### 🧩 Modules
- 📥 **`BatteryReader`**: copies each IOKit registry entry in one call, so all values come from the same instant
- 🔬 **`PDDecoder`**: pure USB PD 3.1 decoding of PDOs and RDOs (Fixed, Battery, Variable, PPS, EPR AVS, SPR AVS)
- 🧭 **`PDContractResolver`**: decides which contract is in use (see below)
- 🗂️ **`PDState`**: port controllers, physical ports and their sources, the source macOS elected, and the cross-checks
- 🚨 **`PDEventDetector`**: pure detection of PD link events from counter deltas and contract changes, plus the 60 s folding rule
- 📤 **`CSVExport`**: RFC 4180 CSV of history windows and PD events
- 🎛️ **`SMC`** (`Shared/`): minimal read-only AppleSMC client (no root needed on Apple Silicon); opened only on Apple Silicon, and a failed open is tried again later. The app itself never writes to the SMC
- 🌡️ **`ThermalReader`** and **`SensorTable`** (`Shared/Thermal/`): find the temperature and fan keys once, then read the chip, battery and fan keys; the table says which keys are CPU or GPU die sensors per Mac model
- ⏱️ **`SamplingClock`** and **`ThermalDemand`** (`ThermalCadence.swift`): when to read the chip and fans (every second only while something shows them) and when to close a history window, on a monotonic clock
- 🫀 **`BatteryMonitor`**: 1 Hz polling plus battery notifications, live 3-minute buffer, 5 s windows, PD event log, retention
- 🌀 **`FanController`** (`Fans/`): the app side of fan control: mode, countdown, heartbeat, and installing or removing the helper. **`FanHelperClient`** is its XPC connection, **`HelperInstaller`** builds the install and uninstall scripts and reads code signatures
- 🛟 **`FanSafety`** (`Shared/`): the helper's safety rules as a pure state machine (time, heartbeat, sleep, chip temperature in; "keep going" or a reason to return to automatic out)
- ⚙️ **`FanEngine`** (`Shared/`): applies a request to the fans, makes sure every return to automatic is read back and retried until confirmed, and runs the self-test. Compiled into the app only so it can be tested; only the helper drives fans with it
- 🔐 **`PowerScopeFanHelper/`**: the root helper, a second build target embedded in the app bundle: `main.swift` (XPC listener, 1 Hz tick, sleep / wake, signals), **`PeerValidator`** (who may connect; the rule itself is `FanClientRecord` in `Shared/`) and **`SMCWriter`**, the only code that writes to the SMC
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
- 📊 **Chart series** are colored by source everywhere: 🔵 supply side, 🟢 battery, 🟣 system load, ⚪ temperatures and fan speed
- 🧮 **Metric tiles** stay neutral and only turn amber or red when a value is off (battery temperature ≥ 40 / 45 °C, chip temperature ≥ 85 / 95 °C, the hottest single sensor ≥ 100 / 105 °C since it runs well above the average, health < 80 %, cycles past design)
- 🎛️ The app follows the system accent color

---

## ⚙️ Performance
- 📥 One full read costs under 1 ms; reading only selected keys would save about 0.07 ms and lose the single-instant snapshot
- 💤 SwiftUI keeps closed windows and the menu bar panel alive, so views stop observing data while hidden
- 🗃️ The Raw Data list is built only while that page is open
- 🌡️ Chip temperatures and fans are read every second only while the Cooling page, the open menu bar panel or Raw Data shows them, or a fan mode runs; otherwise every 5 s, for the history. On `Mac17,6` one read takes ~7 ms; on Macs without a sensor table only the die-sensor groups are read (~27 ms instead of ~70 ms for every temperature key)
- 📏 Measured on a Release build before 1.6.0: **~1.8 %** of one core in the background, **~2.8 %** with the main window open. Not measured again for 1.6.0, which adds one chip and fan read every 5 s in the background and one per second while the Cooling page, the panel or Raw Data is open or a fan mode runs

---

## 🧪 Tests
333 Swift Testing tests in 40 suites in `PowerScopeTests/`, run by [GitHub Actions](https://github.com/AndyUneducated/PowerScope/actions/workflows/ci.yml) on every pull request and every push to `main`. The PD tests replay data captured from a real Mac with Apple's 140 W adapter over three cables; the fan tests drive the helper's own code against a fake SMC and a fake clock, so no test touches real fans:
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
- 🌡️ **Sensors**: SMC value decoding, classification per model, the chip average and the hottest-sensor fallback, fan percent, only mode value 1 counting as manual, either spelling of the fan mode key, an absurd fan count, and an SMC that cannot be opened at first
- ⏱️ **Sampling**: the 1 s / 5 s cadence, a window dropped after a long pause, and a system date set ahead or back that neither wipes the history nor freezes the readings
- 🛟 **Fan safety rules**: time up, missing heartbeat, sleep, a hot chip, an unreadable chip sensor, re-sending a low speed (which does not restart the hold), a date change, and time seen going backwards
- ⚙️ **Fan engine**: every return to automatic read back and retried, startup, sleep and wake, termination, a request that fails half-way, the self-test with both write methods, its cancellation, and requests refused while the Mac goes to sleep or a self-test is pending
- 🌀 **Fan controller**: modes, the countdown and "+10 min" cap, heartbeat, following the helper's reverts, a helper that is missing, outdated, slow to start or lost mid-session, quitting, install, update, the "not supported" path and removal
- 🔐 **Helper install and trust**: the install and uninstall scripts (also parsed as shell), quoting, the `/Applications` rule, the path + cdhash record, signature checks against the helper embedded in the built app, and the rule that a Release helper refuses a debuggable peer
- 🧪 **Hosted test run**: under tests the app keeps its history in memory, does not poll and does not contact an installed helper

```bash
xcodebuild test -project PowerScope.xcodeproj -scheme PowerScope -destination 'platform=macOS'
```

Not covered by any test, because they need hardware or root: `SMCWriter` (the real SMC writes), `PeerValidator`'s calls into the Security framework, and running the install script.

---

## 🌀 Fan control

Reading temperatures and fans needs no password. Setting the fan speed does: macOS only lets root write fan speeds to the SMC, so PowerScope installs a small root helper when you click **Enable fan control…** (Cooling page, or Settings ▸ Fan control ▸ **Enable…**). macOS asks for an administrator password once; PowerScope never sees it. Nothing is installed until you click that button.

**Modes**
- 🍃 **Automatic**: macOS controls the fans. This is the default and where every other mode ends.
- 🎚️ **Manual**: a slider from each fan's minimum to its maximum speed (in steps of 5 %; "Min" is the fan's lowest running speed, not off), for 60 minutes. Changing the speed keeps the end time.
- 🚀 **Boost**: full speed for 10 or 30 minutes. "+10 min" adds time, up to 60 minutes from the start.
- ↩️ "Back to Automatic" (Cooling page) and "Back to Auto" (menu bar panel) end either mode at once. No mode survives a relaunch of PowerScope.

**Requirements**
- 🍏 Apple Silicon, and a Mac with fans.
- 📂 PowerScope in `/Applications`. A copy anywhere else (Downloads, `~/Applications`, a translocated copy) cannot enable fan control and says so.
- 🔐 An administrator password, once per install or update of the helper.
- 🌡️ **Manual needs a chip temperature reading**, because its overheat rule watches the chip average. Only `Mac17,6` has one so far (see Cooling above), so on every other Mac Manual is not offered and only Boost is available.

**After updating PowerScope, click "Update fan control…" once.** The helper only accepts the exact build of PowerScope it was installed from. A new version (or a rebuild) is a different build, so the Cooling page and Settings show **Update fan control…** / **Needs update**, and macOS asks for the administrator password again. Until then fan control is off; everything else works. Quit and reopen PowerScope after replacing the app, before you click it. The same button appears when the helper is installed but does not answer; if it turns out to be running and current after all, no password is asked.

**The self-test.** Right after installing, the helper checks that it can really drive the fans on this Mac: it moves one fan to 25 % or 75 % of its range (whichever is farther from the current speed), watches for up to 12 seconds whether the fan follows, and hands it back. It tries the plain write first, then a second method for Macs that need a test-mode key (`Ftst`) set first. This takes about half a minute. Until a method has passed, the helper refuses every speed request.
- ✅ A method works: fan control is on, and the method is remembered.
- ❌ None works: the Mac is marked "Fan control is not supported on this Mac" and the helper is removed again, for which macOS asks for the password a second time (the page says so first). If you cancel that prompt the helper stays, and **Remove fan control…** is offered.
- 💤 Interrupted (the Mac went to sleep, for example): "The fan check was interrupted. Try again." The Mac is not marked unsupported.

**Which Macs this was verified on.** One model: MacBook Pro with M5 Max (`Mac17,6`), where the plain method works. On every other Mac the self-test decides. For M1–M4 Macs, which are reported to need the `Ftst` method, a wait for macOS to let go of the fans, and on some models a differently spelled mode key (`F<n>Md`), all three are implemented from what is publicly known (mainly the open-source Stats app), and **none of it has run on such a Mac**. If the self-test fails there, PowerScope says fan control is not supported and controls nothing.

**Control always goes back to macOS** (Automatic) by itself. The helper decides this, not the app:
- ⏲️ when the time is up (never more than 60 minutes from the start),
- 🚪 when you quit PowerScope: it hands the fans back before it exits,
- 💓 when the helper has not heard from PowerScope for 10 seconds (it crashed, hangs or was killed),
- 💤 when the Mac goes to sleep, and again on wake,
- 🔄 when the helper starts (boot, or a restart after a crash) and when it is stopped or removed,
- 🔥 below full speed, when the chip average stays at 95 °C or more for 10 seconds. It hands back to macOS; it does not force full speed. Sending the same or another low speed again does not restart the 10 seconds,
- 🙈 below full speed, when the chip temperature cannot be read for 10 seconds. A speed below 100 % is refused outright while it cannot be read at all.

The Cooling page and the panel then say why ("Returned to Automatic: time is up", "… chip reached 95 °C", "… the Mac went to sleep", "… PowerScope stopped responding", "… the helper restarted"). An unreadable chip sensor is reported with the same words as a hot chip.

Every return to automatic is read back from the fans. If it cannot be confirmed, the helper retries every second for a minute, then every 10 seconds, for as long as it runs; when it is being stopped it keeps trying for up to 5 seconds. These timers run on a clock that only moves forward, so changing the system date neither shortens nor prolongs a mode.

At startup, on sleep and on wake the helper writes **every** fan back to automatic, so these also undo a manual setting made by another fan app. Otherwise, while in Automatic, it writes nothing and leaves another app's fans alone; PowerScope then shows "Another app is controlling the fans."

**What gets installed**
- 🧩 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper`: the helper, a LaunchDaemon that runs as root. Its XPC interface has five requests: return to automatic, set a speed for a time, status, heartbeat, self-test. It clamps every value itself (0–100 % of each fan's own minimum–maximum range, at most an hour). It writes only the fan mode, the fan target speed and the `Ftst` key
- 📄 `/Library/LaunchDaemons/local.powerscope.fanhelper.plist`: starts it at boot and keeps it running
- 🔐 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client`: the one PowerScope executable allowed to talk to the helper: its path and the hash of its code signature (cdhash). Owned by root
- 🧪 `/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method`: the write method the self-test found to work on this Mac

The helper is copied out of the app bundle. Before it replaces anything, the install script copies it to a root-only file and checks its code signature against the hash PowerScope read before the password prompt; a helper that changed in between aborts the install.

**Who may talk to the helper.** PowerScope is signed ad hoc, so there is no developer identity to check. The helper accepts a connection only when all of this holds:
- the caller's running code is validly signed with PowerScope's identifier,
- its executable is at the path recorded at install, **and** its code signature hash is the recorded one,
- it does not carry the debugging entitlement (`get-task-allow`), which would let other processes of the same user run their own code inside it. Release builds are signed without it, and the release workflow fails if it finds it. (A Debug build of the helper accepts a Debug build of the app.)

The caller is identified by its audit token; if macOS does not provide one, every caller is refused.

**What this does not protect against**
- 👥 The check is about *which program* calls, not *which user* runs it. Any account on the Mac that runs the installed `/Applications/PowerScope.app` may control the fans, and two copies running at once (fast user switching) interfere: one starting up cancels the other's Boost.
- 🧰 The helper and the recorded app both come from an app bundle that an administrator account can change without a password. Software already running as that user could replace the helper inside the bundle and wait for your next **Enable…** / **Update fan control…** password prompt. This is the limit of ad-hoc signing; keep that in mind before you type the password on a Mac you do not trust.
- 🔥 A caller that passes the checks can ask for a low speed, then full speed, then a low speed again; each full-speed request clears the 10-second overheat count, so the 95 °C rule can be held off that way. PowerScope itself does not do this. The interface offers nothing beyond fan speeds within each fan's own range, so the worst such a caller can do is hold the fans slow while the chip is hot (macOS still throttles the chip by itself); the helper cannot be asked to run anything else as root.

**Removing it.** Settings ▸ Fan control ▸ **Remove…** returns the fans to automatic and deletes the four files above (administrator password again). By hand:
```bash
sudo launchctl bootout system/local.powerscope.fanhelper
sudo rm -f /Library/PrivilegedHelperTools/local.powerscope.fanhelper /Library/PrivilegedHelperTools/local.powerscope.fanhelper.client /Library/PrivilegedHelperTools/local.powerscope.fanhelper.method /Library/LaunchDaemons/local.powerscope.fanhelper.plist
```
Stopping the helper (`bootout`) returns the fans to automatic before it exits. Deleting PowerScope.app does not remove the helper; remove it first, or use the two commands.

---

## 📤 CSV export

Two files, from File ▸ Export or the History page. Timestamps are ISO 8601 in UTC and the decimal separator is always a point. A value that was not read is left empty (five columns are the exception, see Limitations).

**History**, one row per 5 s window, plain ASCII:

```
timestamp, charge_percent,
battery_voltage_v, battery_voltage_min_v, battery_voltage_max_v,
battery_current_a, battery_power_w, input_power_w, system_load_w,
input_voltage_v, input_voltage_min_v, input_voltage_max_v,
negotiated_voltage_v, negotiated_current_a,
battery_temperature_c,
chip_temperature_c, chip_temperature_min_c, chip_temperature_max_c, fan_percent,
charging, external_power
```

- 🔁 **Changed in 1.6.0**: `temperature_c` is now `battery_temperature_c`, and the four columns after it are new, so `charging` and `external_power` moved four places to the right. Anything that reads the file by the old name or by position needs updating
- 🧠 The three chip columns are empty on a Mac without a sensor table (every Mac except `Mac17,6`), and in rows stored by earlier versions
- 🌀 `fan_percent` is the average position of the fans within their own minimum–maximum range (0–100); empty without fans
- 🌡️ All temperatures are in °C whatever unit the app shows

**PD events**: `first_seen, last_seen, event, port, count, detail, voltage_v, current_a`. Since 1.6.0 this file starts with a UTF-8 byte order mark, so that Excel shows the "→", "≤" and "×" in `detail` correctly; a parser that does not expect one will see it glued to the first column name.

---

## 📦 Install
- ⬇️ Download the latest `PowerScope-vX.Y.Z.zip` from [Releases](https://github.com/AndyUneducated/PowerScope/releases) and unzip it
- 📂 Move `PowerScope.app` to `/Applications`
- 🔓 The app is signed ad hoc, so clear the download quarantine once:
  ```bash
  xattr -dr com.apple.quarantine /Applications/PowerScope.app
  ```
- 🍏 Requires macOS 15 or later on Apple Silicon. The app is a universal build and also starts on an Intel Mac, but that is neither supported nor tested: PowerScope does not open the SMC there, so there are no chip temperatures, no fan readings and no fan control, and battery current and power fall back to the slower gauge values
- 🔄 Updating: replace the app, reopen it, and if you use fan control click **Update fan control…** once (see [Fan control](#-fan-control))

## 🛠️ Build from source

```bash
xcodebuild -project PowerScope.xcodeproj -scheme PowerScope -configuration Release -derivedDataPath build/DerivedData build
ditto build/DerivedData/Build/Products/Release/PowerScope.app /Applications/PowerScope.app
open /Applications/PowerScope.app
```

- 🔏 Signed ad hoc ("Sign to Run Locally"); App Sandbox is off because the app reads the IOKit registry and the SMC directly. The Release configuration is signed without Xcode's debugging entitlement (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`), which a Release helper requires of the app
- 🧩 The build has two products: the app, and the fan helper embedded at `Contents/Library/LaunchServices/local.powerscope.fanhelper`
- 🔄 Every build has a new code signature hash, so an installed helper refuses a rebuilt app until you click **Update fan control…** again
- 🧭 `open PowerScope.app --args -page charging` opens a given page (`overview`, `charging`, `cooling`, `history`, `battery`, `raw`, `settings`)
- 🎭 Debug builds only: `-fanPreview YES` replaces the helper with an in-memory stand-in that touches nothing (`-fanPreviewMode boost` or `manual` starts in that mode), and `-panelPreview YES` shows the menu bar panel in an ordinary window (`-panelPreviewScheme dark` or `light`)
- 🔬 `scripts/fan-spike.swift` is the diagnostic used to find the write method: `swift scripts/fan-spike.swift --read-only` prints the fan keys without root or writes; `sudo swift scripts/fan-spike.swift --restore` forces every fan back to automatic

## 🚀 Releasing
- 🏷️ Versions follow [Semantic Versioning](https://semver.org); the current version is **1.6.0**
- 📝 Bump `MARKETING_VERSION` in the project, in all six places (three targets, Debug and Release), and add notes in `docs/releases/vX.Y.Z.md`. The notes should remind users of fan control to click **Update fan control…**
- 🔢 Bump `FanHelperProtocol.version` whenever the helper's interface or behaviour changes (it is 3 in 1.6.0)
- 🔖 Push a tag `vX.Y.Z`: the [Release workflow](.github/workflows/release.yml) checks the tag matches the app version, runs the tests, builds the app, verifies its signature, fails if the app or the embedded helper carries `get-task-allow`, and publishes `PowerScope-vX.Y.Z.zip` with its SHA-256

---

## 📁 Project structure

```
PowerScope/
├── PowerScopeApp.swift          App, window and menu bar scenes; inert under a hosted test run
├── BatteryMonitor.swift         Polling, live buffer, 5 s windows, PD events, persistence
├── BatteryReader.swift          IOKit and IOPowerSources reading
├── BatterySnapshot.swift        One reading and its derived values
├── PowerSample.swift            SwiftData models (PowerSample, PDEvent)
├── ThermalCadence.swift         When chip and fans are read, when a window closes (monotonic clock)
├── Theme.swift                  Color rules and scales
├── Format.swift                 Number and time formatting
├── Export/CSVExport.swift       CSV export
├── Fans/
│   ├── FanController.swift      Modes, countdown, heartbeat, install and removal; FanUI decisions
│   ├── FanHelperClient.swift    XPC connection to the helper
│   └── HelperInstaller.swift    Install / uninstall scripts, code signature hashes, password prompt
├── Settings/
│   ├── AppSettings.swift        Setting keys, menu bar power choice, temperature unit
│   ├── MenuBarText.swift        The text beside the menu bar icon
│   └── LoginItem.swift          Launch at login (SMAppService)
├── PowerDelivery/
│   ├── PDDecoder.swift          USB PD 3.1 PDO / RDO decoding
│   ├── PDContractResolver.swift Which contract is in use
│   ├── PDEventDetector.swift    PD link events from counter deltas
│   ├── PDLinkClassifier.swift   Plug-in versus flaky link
│   └── PDState.swift            Port controllers, elected source, cross-checks
└── Views/                       Pages (ChargingViews for the Charging page, CoolingPage), charts, menu bar panel, Settings page, components
Shared/                          Compiled into both the app and the helper
├── SMC.swift                    Read-only AppleSMC client
├── FanSafety.swift              The helper's safety rules, a pure state machine
├── FanEngine.swift              Applies requests, confirms every revert, self-test
├── FanHelperProtocol.swift      XPC interface, installed paths, protocol version
├── FanClientRecord.swift        Who may connect: path + cdhash, debugging rule
└── Thermal/                     ThermalReader, SensorTable, ThermalSnapshot
PowerScopeFanHelper/             The root helper (second target, embedded in the app)
├── main.swift                   XPC listener, 1 Hz tick, sleep / wake, signals
├── PeerValidator.swift          Checks each caller against the client record
├── SMCWriter.swift              AppleSMC client that writes the fan keys
├── FanEngine+Helper.swift       The helper's engine and the stored write method
└── local.powerscope.fanhelper.plist  LaunchDaemon plist (the installer writes the same content)
PowerScopeTests/                 Swift Testing suites
scripts/fan-spike.swift          Fan-write diagnostic (see Build from source)
docs/releases/                   Release notes, one file per version
docs/screenshots/                Screenshots used in this README
docs/superpowers/                Design spec and implementation plan for Cooling, with what shipped differently
.github/workflows/               Tests on pull requests and pushes to main, releases on tags
.github/scripts/                 xcodebuild wrapper that shows crash details when a run fails
```

---

## ⚠️ Limitations
- 🔌 The registry does not say whether the source is on USB-C or MagSafe 3, so the type reads "USB PD"
- 📏 Without a measured VBUS, the true adapter output voltage needs an external USB-C meter to verify
- 🌡️ The temperature unit applies to what the app shows; every temperature column in the CSV stays in °C
- 🧠 The chip average, chip history and Manual fan speed exist only on `Mac17,6`; other Macs get "Chip (hottest)" and Boost. On `Mac17,6` the GPU part of the average uses 7 of the 84 GPU sensors; they moved together in testing
- 🌀 Fan control was checked on real fans on one model, `Mac17,6`. Checked there: setting a speed and Boost, Back to Automatic, killing PowerScope, quitting it, stopping the helper, and the countdown agreeing between app and helper. Not checked on hardware, only by tests: a full 10-minute Boost running out, closing the lid, a restart, and the 95 °C rule actually triggering. M1–M4 support has never run on such a Mac
- 🔋 History is recorded only on a Mac with a battery; a desktop Mac shows live values and no charts
- 🕰️ If PowerScope is started (or the Mac restarted) while the system date is set 8 or more days ahead, the launch clean-up still deletes the history: from the stored data alone that looks the same as a Mac that was off for 8 days. A date change while the app runs is harmless
- 0️⃣ Battery voltage, battery current, battery power, input power and system load are stored and exported as 0 for a 5 s window in which they could not be read, not as empty (every other column is left empty)
- 💾 If the history store cannot be opened or written, the app keeps running without saying so, and nothing is kept for the next launch
- 🍎 Relies on undocumented IOKit keys and SMC keys that Apple may change between macOS releases
