# CLI and safety model

## Safety model

- Read-only commands run as the normal user.
- CLI write commands are dry-run by default; live writes require `sudo`,
  `--live`, and `--i-understand`.
- The app uses [guarded fan stops](how-it-works.md#scheduling-and-fan-stops).
- In the CLI, 0 RPM requires `--allow-zero --allow-dangerous`. Targets below the reported
  minimum, above the maximum, ≤10%, or ≥95% require `--allow-dangerous`.
- The app registers a narrow SMAppService LaunchDaemon helper only from
  Settings > Safety. It exposes only fan-control actions over XPC, verifies
  its clients' code signature, and never stores passwords.
- `curve` (CLI) restores automatic mode on exit unless `--no-restore-auto` is
  given; the app can restore automatic control on quit.

## CLI

Read-only:

```sh
.build/debug/macfan status    # model, chip, fans, representative temperature
.build/debug/macfan fans
.build/debug/macfan temps [--all]
.build/debug/macfan doctor
```

Dry-run writes (no SMC access):

```sh
.build/debug/macfan set --percent 45          # all fans
.build/debug/macfan set --fan 0 --rpm 3000    # one fan
.build/debug/macfan auto
.build/debug/macfan curve --points 40:40,60:50 --once
```

Live writes (controlled low-level testing only; the app is the normal flow):

```sh
sudo .build/debug/macfan set --percent 45 --live --i-understand
sudo .build/debug/macfan auto --live --i-understand
```

## Helper management

Authorize once from Settings > Safety. After a dev update the app detects a
stale helper and repairs it automatically; the Safety tab shows live status
and a non-destructive Fix button. To remove the helper, toggle it off in
System Settings > Login Items > Allow in Background.
