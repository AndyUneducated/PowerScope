# Cooling: chip temperature, fan control and a new menu bar panel

Date: 2026-12-21 · Status: approved 2026-12-21
Mockups: https://claude.ai/artifact/3XR7VLGENZuhN9tqtWhFij (artboards **B** and **M2**)

## Why

On 2026-12-21 the fans on the owner's MacBook Pro (M5 Max, `Mac17,6`) ran at about 77 % while
PowerScope showed "Temperature 31 °C". The reading was right but it is the *battery*
temperature; chip sensors were at 78–99 °C. The label misled, the app could not show why the
fans were loud, and it offered no way to act on it.

## Goals

1. Say which temperature is which. Every place that shows the battery temperature calls it
   "Battery temperature".
2. Show chip temperature and fan speeds in the main window.
3. Let the user take over the fans: a manual speed from the main window, and one-click
   "full speed for N minutes" from both the main window and the menu bar panel.
4. The Mac never stays stuck in manual. Control returns to macOS on its own.
5. Rebuild the menu bar panel into three sections (Power, Battery, Cooling).

## Non-goals

- Fan curves, per-fan speeds, or rules that start a boost automatically (later; see Follow-ups).
- Charge limiting, per-process power, notifications (later).
- Intel Macs. Fan control targets Apple Silicon; on other machines the controls are hidden.
- Mac App Store distribution.
- Redesigning Overview, Charging, History, Battery Health or Raw Data beyond the label fix and
  what is listed below.

## Anti-goals

- A Mac left in manual fan mode after PowerScope quits, crashes, or the Mac sleeps.
- Manual speeds that let the chip cook: manual mode must not hold a low speed through a
  temperature spike.
- Anything that needs the admin password before the user asks for fan control. Reading stays
  password-free.

## Constraints found in the project

- Ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`, no team), sandbox off, hardened runtime on.
- `PowerDelivery/SMC.swift` is a read-only AppleSMC client (commands 5 and 9, little-endian
  `flt`/`ui*`/`si*`). Reading works unprivileged; writing needs root.
- On this Mac: `FNum = 2`; per fan `F<n>Ac` actual, `F<n>Tg` target, `F<n>Mn`/`F<n>Mx` limits
  (1350–5349 and 1350–5777 rpm), `F<n>md` mode (0 = automatic). About 250 `T*` float keys;
  `TB0T`/`TB1T`/`TB2T` are the battery. Key names are undocumented by Apple.
- The key count `#KEY` is big-endian even on Apple Silicon (found while probing).
- `BatteryMonitor` polls at 1 Hz, stores 5 s windows in SwiftData (`PowerSample`), 7 days.
- Views read live data only while visible (`WindowVisibilityReader`); keep that.

## Approaches considered

**Main window**
- A. Add a Cooling card to Overview. Smallest change; Overview grows and manual speed needs a
  popover.
- **B. A new Cooling page in the sidebar. Chosen:** data and control in one place, Overview
  stays short.
- C. Replace the sidebar with a three-column dashboard. Rewrites navigation for little gain.

**Menu bar panel**
- M1. Keep the two-column grid, fix labels, add rows. Ten flat numbers with no hierarchy.
- **M2. Three sections with one large number each. Chosen:** the boost state is visible at a
  glance.

**Privileged writes** (my call; the owner handed me the how)
- `SMAppService.daemon`: the sanctioned route, but needs a Developer ID signature. Ruled out by
  ad-hoc signing.
- Run the whole app as root: no.
- **A small root helper installed as a LaunchDaemon after one admin-password prompt. Chosen.**

## Design

### 1. Sensors (read-only, ships first)

- Extend `SMC` with key enumeration (`#KEY`, read-by-index command 8) and a `ThermalReader`
  that runs once at start to find fan keys and temperature keys, then reads only those at 1 Hz
  while a view needs them and every 5 s for history.
- `ThermalSnapshot`: `chipTemperature`, `hottestTemperature`, `cpuAverage`, `gpuAverage`,
  per-fan `{actual, target, min, max, mode}`.
- **Chip temperature (the headline number)** = the average of the sensors classified as CPU
  and GPU die sensors. "Hottest sensor" = the maximum over the same set. Battery keys (`TB*`)
  and anything outside 1–130 °C are excluded.
- Which keys are CPU/GPU die sensors on M5 is not known yet. Builder: start from the
  per-generation key tables in the open-source Stats app, check them against this Mac under
  load, and fall back to "all `T*` float keys except `TB*`" with only "Chip (hottest)" shown
  when a model is not in the table. *(my call)*
- Label fix: Overview card, menu bar panel, History metric and CSV header say
  "Battery temperature". The CSV column name changing is acceptable. *(my call)*
- History: add `chipTemperature` and `fanPercent` (mean of the fans, 0–100 of each fan's
  min–max range) to `PowerSample` with avg/min/max like the existing metrics, as optional
  fields so old stores still open. Add both to History charts and CSV export.

### 2. Fan control

**Helper.** A command-line tool `PowerScopeFanHelper`, built as a second target and embedded
in the app bundle. On "Enable fan control" (Settings, and offered inline the first time a fan
control is clicked) the app asks for the admin password once and installs:
`/Library/PrivilegedHelperTools/local.powerscope.fanhelper` and
`/Library/LaunchDaemons/local.powerscope.fanhelper.plist`. "Remove fan control" in Settings
uninstalls both and restores automatic first. The app compares the installed helper's version
with the embedded one and offers to update it.

**Protocol.** XPC over a Mach service. The helper accepts three requests only:
`setAutomatic`, `setManual(percent, seconds)`, `status`. `percent` is 0–100 of each fan's own
min–max range, applied to all fans. The helper clamps everything itself and never trusts the
caller. The helper checks that the caller is the PowerScope executable at the path recorded at
install time. *(my call: with ad-hoc signing there is no team identity to pin; this is the
honest limit, and the three commands cannot do worse than run the fans slow for a bounded
time under the guards below.)*

**The helper owns safety.** It returns the fans to automatic (`F<n>md = 0`) when any of these
happens:
1. the requested duration ends;
2. no heartbeat from the app for 10 s (app quit, crash, hang);
3. the Mac is about to sleep, and again on wake;
4. the chip temperature (the CPU/GPU average from section 1, read by the helper itself, not
   the hottest single sensor, which sits near 99 °C under any heavy load on this Mac) stays at
   or above 95 °C for 10 s while the requested speed is below 100 %. The helper hands back to
   automatic rather than forcing full speed: macOS's own control is the safe state by
   definition, even when it is slower than the manual setting was. There is no cool-down; the
   user may choose Manual again, and it trips again if the chip is still that hot. The UI
   shows why control went back ("Returned to Automatic: chip reached 95 °C"). *(my call)*;
5. the helper receives SIGTERM, or starts up and finds a fan in manual mode.

**Modes in the UI.**
- *Automatic*: default. Nothing is written.
- *Manual*: a slider, 0–100 %. Lasts 60 minutes, then automatic. *(my call)*
- *Boost*: 100 % for 10 or 30 minutes; "+10 min" extends up to 60 minutes total. *(my call)*
- "Back to Automatic" is always one click in both the Cooling page and the panel.
- State does not survive an app relaunch: a relaunched app finds automatic.

**Apple Silicon write quirk.** Some machines revert `F<n>md` unless a test-mode key (`Ftst`)
is set first. Whether M5 Max needs it is unknown. This is settled by a spike before any helper
code: a throwaway script, run by the owner with `sudo`, that sets one fan to manual for 10 s,
reads back `F0Ac`, and restores automatic. If no write method works on this Mac, sections 2
and the control parts of 3–4 are dropped and only the read-only parts ship.

**Spike result (2026-12-21, Mac17,6 M5 Max, macOS 27.3).** The plain method works: writing
`F0md = 1` then `F0Tg` (as `flt`) took fan 0 from 0 rpm to the 4349 rpm target, and `F0md`
stayed 1 for the whole 10 s. `Ftst` does not exist on this Mac. Two things the helper must
allow for:
- In automatic mode an idle fan can sit at **0 rpm**, below `F<n>Mn` (1350). So "Automatic"
  can be quieter than Manual 0 %, which means `F<n>Mn`, not off.
- A stopped fan took **about 7 s** to start turning. The self-test must therefore aim at a
  target far from the current speed (25 % or 75 % of the range, whichever is farther) and wait
  up to 12 s, not "a small step for a few seconds".

**Other Macs.** PowerScope is released publicly, and the spike covers one model. So there is
no model allow-list: when fan control is enabled, the helper runs a self-test (set manual at
25 % or 75 % of the range, whichever is farther from the current speed, for up to 12 s, read back, restore automatic), trying
the plain method first and the test-mode method second, and remembers which worked. If neither
does, the controls are replaced by "Fan control is not supported on this Mac" and the helper
is uninstalled. *(my call)*

### 3. Cooling page (mockup B)

New sidebar page "Cooling" between Charging and History.
- Three tiles: Chip (with hottest sensor), Battery temperature (with lifetime range), System
  load in watts.
- Fans card: Automatic / Manual / Boost segmented control; a bar and rpm per fan with its
  range; below it, per mode: boost buttons (automatic), slider and countdown banner (manual),
  countdown banner with "+10 min" (boost). Without the helper the card shows the fans
  read-only plus "Enable fan control…".
- Sensors card: CPU average, GPU average, hottest, battery range, and a link to Raw Data,
  which gains a "Temperature sensors" section listing every key.
- Last hour chart: chip temperature and fan percent.
- On a Mac with no fans the Fans card is replaced by one line saying so.

Overview: the Temperature card is renamed "Battery temperature"; nothing else changes.

### 4. Menu bar (mockup M2)

- Panel: three sections. Power (system load, contract, budget bar), Battery (percent, state,
  health, cycles, battery temperature), Cooling (chip temperature, fan rpm, and either boost
  buttons or the countdown banner with "Back to Auto" and "+10 min"; in Manual the banner
  reads "Fans at 60 % · 52:10 left"). "Set speed…" opens the main window on the Cooling page;
  the panel has no slider. If fan control is not enabled yet, the boost buttons open the
  Cooling page too, where it is enabled. *(my call)* Then a 30-minute chart
  of load and chip temperature, then Open PowerScope / Quit. Voltage, current, input power and
  PD link issues leave the panel; they stay on the Charging page. *(my call)*
- Menu bar text: a new optional segment "Battery temperature" (off by default, so existing
  users see no change). While the fans are under manual control a segment "Fans max 8:42" or
  "Fans 60 % 52:10" is put in front of the usual text (as in mockup M2), whatever the options,
  so the state is never hidden. Width handling follows
  the existing per-segment rules.

### Testing

- Unit tests for: SMC value decoding incl. big-endian `#KEY`, sensor classification and the
  chip-temperature average, percent ↔ rpm mapping and clamping, countdown/extend rules, menu
  bar text in each mode, store migration with the new optional fields.
- The helper's safety rules are written as a pure state machine (inputs: time, heartbeat,
  sleep, temperature; output: automatic or a target) and tested without hardware.
- Manual check on the owner's Mac for each of the five revert conditions.

## Order of work

1. Label fix + sensors + Cooling page read-only + history fields. Shippable alone.
2. Fan-write spike (needs the owner and `sudo`).
3. Helper + fan controls on the Cooling page.
4. New menu bar panel and menu bar text.

## Left to the builder

File layout, view decomposition, exact spacing and colors within the existing `Theme` rules
(chip temperature uses the attention tones: amber from 85 °C, red from 95 °C), XPC plumbing,
install script details, README and screenshot updates.

## Follow-ups (not in this work)

Heat notifications naming the top process; automatic boost rules; per-process power; charge
limit via the same helper; a global shortcut for boost.
