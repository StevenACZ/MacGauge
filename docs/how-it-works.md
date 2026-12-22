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
