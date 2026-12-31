# How MacGauge works

Apple does not publish a fan-control API for macOS. MacGauge talks to the
private `AppleSMC` IOKit service:

- Fan state lives in per-fan four-character keys (`F0Ac`, `F0Tg`, `F0Mn`,
  `F0Mx`, `F0Md`, …) discovered through `FNum`.
- On recent Apple Silicon (observed on M3/M4), `thermalmonitord` can hold
  fans in system mode and block manual writes until `Ftst = 1` lets the
  system yield control; it can also reclaim control under heavy thermal
  load. MacGauge detects this, warns, and re-asserts the target, but cannot
  guarantee the firmware never wins.
- The representative temperature uses a trimmed mean over stable die-level
  thermal-mass sensors, with a broad plausible-key fallback for hardware
  where the preferred sensors are missing.

Useful references: [macos-smc-fan](https://github.com/agoodkind/macos-smc-fan),
[exelban/stats#2928](https://github.com/exelban/stats/issues/2928),
[Asahi Linux SMC docs](https://asahilinux.org/docs/hw/soc/smc/),
[SMCKit](https://github.com/beltex/SMCKit),
[iSMC](https://github.com/dkorunic/iSMC).

## Scheduling and fan stops

In Settings > Control, set the two start times and turn on **Daily schedule**.
For example, set Manual to 22:00 and Curve to 08:00 to use the saved manual
speed overnight. The current interval takes effect immediately. MacGauge
checks local time while open, including on relaunch and after sleep. A time
change uses the new local interval. Equal times turn scheduling off.
Selecting a mode yourself or restoring automatic control also turns it off.

After unlocking extreme ranges in Safety, click a curve point and choose
**Set point to 0 RPM**. This is available only when every fan reports a
zero minimum, a positive maximum and readable speed, target and mode.
A positive hardware minimum still applies. Interpolation out of a stop
uses a running floor of at least 20% on fans with a zero minimum. The
curve shows requested values. The measured RPM can differ.

For both Manual and Curve, a stop requires nominal thermal state and
valid sensor readings from 20°C to below 45°C. This is a conservative
application limit. The app and the helper judge it with the same rule:

- At least four of the preferred die sensors, or at least eight other chip
  sensors when those are missing. Otherwise there is no stop.
- Every one of those sensors stays below 45°C and every other mapped chip
  sensor stays below 60°C. Cores that are powered down read below 20°C and
  are ignored there.

The helper checks these readings before writing, never forces a stop
through a firmware veto and verifies the target. During a stop it rechecks
every second. A hot or missing sensor, lost fan control, a missed renewal
for 15 seconds or quitting returns control to macOS, even with restore on
quit disabled. Health pings cannot extend the stop. A failed handoff is
retried. macOS counts as in control once every fan reports a mode other
than manual, including the system mode above.

The helper also returns control when macOS asks it to end, for example
after you turn MacGauge off in Login Items, and a helper restart checks for
an interrupted stop. If the helper is killed outright and never starts
again, nothing in MacGauge is left to release a stopped fan.

To avoid stopping and starting over and over, a new stop waits at least
60 seconds:

- After the curve ran the fans, they stay at the running floor until the
  curve would still ask for 0 RPM at 5°C more. They then stop if the sensors
  are also below 40°C.
- After thermal protection, macOS keeps control until the same two
  conditions are met.
- After sleep, a missing reading or a lost connection, the stop is requested
  again by itself.

If the firmware refuses a stop, MacGauge does not insist until the target or
the mode changes. Always check the actual RPM, and inspect cooling before
retrying.

## Limitations

- Sensor names differ between chip generations and are not fully mapped;
  MacGauge falls back to broad plausible thermal-mass keys when the preferred
  set is missing.
- Reported fan minimum/maximum values are guidelines, not guaranteed physical
  limits.
- `thermalmonitord` and firmware behavior vary by model and macOS release.
- A production-grade distribution needs a stable Developer ID identity and a
  notarized bundle; local script builds are ad-hoc signed.

## The MacFan name

MacGauge was previously published as **MacFan** and, before that, M4FanControl. Internal identifiers (the SwiftPM package and products, the `com.stevenacz.MacFan` bundle ID and the helper label) keep the MacFan prefix so existing installs, helper authorizations and settings keep working.
