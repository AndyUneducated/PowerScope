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

## As shipped in 1.6.0: differences from this document

The text above is the design as written before the work started and is left unchanged. These are the places where 1.6.0 deliberately does something else, one line each. The README and `docs/releases/v1.6.0.md` describe the shipped behaviour in full.

### Sensors and history
- **Fallback for unknown models**: not "all `T*` float keys except `TB*`" but only the die-sensor groups `Tp`, `Tg`, `Te`, `Tf`, minus `Tf06`, `Tf16` and `TCMb`; only those keys (and the battery keys) are read there.
- **Key tables**: only `Mac17,6` has one. The Stats M1–M4 tables were left out because they could not be checked on hardware.
- **Key count**: `Mac17,6` has 344 float `T` keys, not "about 250".
- **Discovery** does not run "once at start": it is retried on every read until it succeeds. The SMC connection itself is also reopened after a failed open (at most once per second), and is opened only on Apple Silicon.
- **`ThermalSnapshot`**: per fan, `isManual` and `percent` instead of `mode`; `sensors` carries a kind per key; `batteryTemperatures` was added. Only mode value 1 counts as manual (the key can read 3 under macOS's control), and the mode key may be spelled `F<n>md` or `F<n>Md`.
- **History**: fan percent is stored as the window average only (chip temperature has average, minimum and maximum). History is stored only on Macs with a battery. The hottest-sensor fallback is not stored, so there is no chip history without a sensor table.
- **History and Overview hide what cannot be recorded**: Chip Temperature without a sensor table, Fan Speed without fans; a Mac without a battery gets "No history on this Mac".
- **Clock**: sampling, the read cadence and the 7-day clean-up run on a monotonic clock, so a changed system date neither wipes the history nor freezes the readings; a window open across a pause of more than 10 s (sleep) is dropped.
- **Label fix** also covers the Charging page's Now card and the Battery Health card; the Overview caption fallback is "Current".
- **CSV**: besides the renamed column and the four new ones, the PD events file starts with a UTF-8 byte order mark.
- **Colors**: the hottest single sensor has its own thresholds (amber from 100 °C, red from 105 °C); 85 / 95 °C apply to the chip average.

### Helper, protocol, trust
- **Installed files**: four, not two: the binary, the launchd plist, the client record (`.client`) and the self-test result (`.method`).
- **Caller check**: stricter than "the executable at the recorded path". The peer's running code must be valid with PowerScope's identifier, at the recorded path, **and** have the recorded cdhash; it is identified by audit token only (no PID fallback: without a token every peer is refused). The "honest limit" note above is superseded.
- **Debugging entitlement**: a Release helper refuses a peer that carries `get-task-allow`; Release builds are signed without it and the release workflow checks that.
- **Requests**: five, not three: `setAutomatic`, `setManual`, `status`, `heartbeat`, `selfTest`. The protocol version is 3.
- **"Offers to update"** happens in more cases than a version mismatch: any new build of the app (new cdhash), a helper that does not answer, and a helper without a stored self-test result. The check at launch is repeated after 2, 5 and 10 s, and again whenever the Cooling page, Settings or the panel appears; before the first answer the UI says "Checking…".
- **Install**: the helper is first copied to a root-only staging file and its signature verified against the cdhash the app read before the password prompt (native architecture slice); the launchd plist is generated by the app, not copied from the bundle; the script waits up to 25 s for an old helper to stop and aborts before touching any file if it has not; the app must be in `/Applications`.
- **Residual risks** that the design did not list are written down in the README (any user running the installed app is accepted; the bundle can be changed by an administrator account before the password prompt).

### Safety rules
- **Timers run on a monotonic clock**, not the wall clock; time seen going backwards reverts at the next tick (reported as "no heartbeat").
- **Unreadable chip temperature** (added to rule 4): below 100 %, 10 s without a chip reading also reverts (reported as overheat), and a request below 100 % is refused outright when the chip cannot be read. Consequence: **no Manual on Macs without a sensor table**.
- **Re-sending a low speed does not restart the 10 s holds**; only a request at 100 % or Automatic clears them. Not closed: a caller alternating 100 % and a low speed.
- **Startup** (rule 5): the helper writes every fan to automatic at every start whatever it reads, and again on sleep and on wake; the reason "startup" is recorded only if a fan did read manual. These writes also undo another fan app's setting.
- **In Automatic the helper otherwise writes nothing** and leaves another app's manual fans alone, except to finish its own unconfirmed revert.
- **"Automatic: Nothing is written"** is not literally true: choosing Automatic writes the mode key back to 0 (and clears `Ftst` if it was used).
- **Reverts are verified** (not in this document): every return to automatic is read back, and the read-back decides; on failure it is retried every second for 60 tries, then every 10 s without giving up; on SIGTERM for up to 5 s. SIGINT and SIGHUP are handled like SIGTERM.
- **Refused requests**: `setManual` is refused between "will sleep" and wake, while a self-test is pending or running, and before any self-test has passed.
- **Quit**: the app hands the fans back at once and waits up to 1 s for the answer; the 10 s heartbeat timeout remains for crashes.
- **Relaunch**: the app does not just "find automatic": it sends `setAutomatic` if the helper is still in manual, and otherwise shows the helper's last revert reason.
- **Heartbeat**: every 2 s, each followed by a status poll so a revert shows within a couple of seconds; an activity assertion keeps App Nap from stretching the timer.

### Self-test and other Macs
- **Methods**: `Ftst` is tried only if the key exists; after `Ftst = 1` the mode write is retried for up to 10 s (4 s when setting a speed); 5 s of settling between methods; a method passes when fan 0 moves at least 300 rpm toward the target with the mode key reading 1 at every sample, held for up to 12 s. Only fan 0 is tested.
- **Cancelled is not failed**: a self-test interrupted by sleep, wake, `setAutomatic` or termination reports "The fan check was interrupted. Try again." and does not mark the Mac unsupported.
- **"The helper is uninstalled"** needs a second password prompt, announced on the page; if it is cancelled the helper stays and Remove is offered. The verdict is remembered (`fans.unsupported`).
- **Intel** ("on other machines the controls are hidden"): there is no architecture check in the fan UI; the SMC is simply not opened off Apple Silicon, so no fans are found and no controls are offered.
- **M1–M4**: the `Ftst` wait and the `F<n>Md` spelling are implemented from public knowledge and have not run on such a Mac.

### UI
- **Enabling**: not "offered inline the first time a fan control is clicked". The Fans card shows the explanation and "Enable fan control…" in place of the controls whenever the helper is not installed.
- **Manual**: the slider moves in steps of 5 %, sends on release, keeps the end time when the speed changes and remembers the last value. Manual has no "+10 min" (it already runs the full hour). It is not offered at all on a Mac without a chip reading; a caption says why.
- **"Another app is controlling the fans."** on the Cooling page and in the panel is not in this document.
- **Cooling page**: "Last hour" is two charts, shown only on Macs with a battery (the chip chart only with a sensor table, the fan chart only with fans); Raw Data has a segmented picker (Battery keys / Temperature sensors) with a Kind column, not a section; the CPU and GPU rows are hidden on unknown models.
- **Panel**: Power also has a Mac / Battery legend; Battery also has time until full or remaining and a level bar; the banner is two lines; "+10 min" shows in Boost only; on a Mac without a sensor table the headline is the hottest sensor, labelled "chip (hottest)", without the five-minute change, and "Set speed…" is left out; an unsupported Mac gets one line instead of buttons; the boost buttons open the Cooling page when the helper is missing or needs an update; the Battery section and the chart are hidden without a battery.
- **Progress and state lines** not in this document: "Checking fan control…", a line per phase while installing, checking the fans or removing, and messages when the helper refuses or does not answer.
- **Revert text**: "chip reached 95 °C" is shown in the user's unit.

### Testing
- **"Manual check on the owner's Mac for each of the five revert conditions"** was done in part. Checked on `Mac17,6`: Back to Automatic by hand, killing the app, quitting the app, stopping the helper, and the app's countdown agreeing with the helper's. Not checked on hardware: a full 10-minute expiry, closing the lid, a restart, and the overheat rule triggering.
- **The app under tests** is inert (in-memory history, no polling, no contact with an installed helper), which this document does not ask for.
- **README screenshots** were not retaken; the README says which ones predate 1.6.0.
