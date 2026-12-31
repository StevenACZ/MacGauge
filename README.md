<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="MacGauge icon">
</p>
<h1 align="center">MacGauge</h1>
<p align="center">Fan control and live system stats in your Mac menu bar.</p>
<p align="center"><strong>English</strong> &nbsp; <a href="README.es.md">Español</a></p>
<p align="center">
  <a href="https://github.com/StevenACZ/MacGauge/releases/latest"><img src="https://img.shields.io/github/v/release/StevenACZ/MacGauge?label=release&color=2563eb" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-4b5563?logo=apple&logoColor=white" alt="macOS 13 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-16a34a" alt="MIT license"></a>
  <a href="https://github.com/StevenACZ/MacGauge"><img src="https://img.shields.io/github/stars/StevenACZ/MacGauge?label=stars&color=f59e0b" alt="GitHub stars"></a>
</p>
<p align="center">
  <a href="https://github.com/StevenACZ/MacGauge/releases/latest"><img src="https://img.shields.io/badge/Download_for_Mac-2563eb?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac"></a>
  <a href="https://macgauge.stevenacz.com/"><img src="https://img.shields.io/badge/Website-4b5563?style=for-the-badge" alt="Website"></a>
</p>

<p align="center">
  <img src="docs/images/demo.webp" width="760" alt="The MacGauge panel switching from manual control to a temperature curve">
</p>

## Features

- **Live readings:** temperature and the RPM of every fan, always in the menu bar.
- **Manual or curve:** set one percentage for all fans, or draw a temperature curve that runs by itself.
- **Daily schedule** switches between Manual and Curve at local times you choose. A guarded 0 RPM point is available on [compatible Macs](docs/how-it-works.md#scheduling-and-fan-stops).
- **CPU, memory and network:** optional menu bar modules with a live chart and a detail panel.
- **Your style:** spacing, chart length and colors for each module, with a live preview.
- **Verified control:** MacGauge reads back each change and warns you when macOS takes the fans back.
- **English and Spanish:** follows your system language, or pick one in Settings.

Macs without a fan, like the MacBook Air, are detected and shown as passively cooled.

> [!WARNING]
> Fan control can interfere with macOS thermal management and, in the worst case, damage hardware. Watch your temperatures and go back to automatic control when you finish. Use it at your own risk.

## Install

You need an Apple Silicon Mac (M1 or later) with macOS 13 or later.

**Download:** get the DMG from the [latest release](https://github.com/StevenACZ/MacGauge/releases/latest), open it and drag MacGauge to Applications. It is signed and notarized.

**Homebrew:**

```sh
brew tap stevenacz/tap
brew trust stevenacz/tap
brew install --cask macgauge
```

MacGauge looks for new versions on GitHub every 30 minutes and when your Mac wakes. You install them with one click, and you can turn the check off in Settings.

## Permissions

- **Monitoring:** none. MacGauge only reads until you decide otherwise.
- **Fan control:** authorize the helper once in Settings > Safety. macOS may ask you to allow it in Login Items.
- It never asks for Accessibility access and never stores your password.

## Privacy

No analytics and no account. MacGauge connects to the internet for two things: the update check on GitHub, and your public IP address (through ipify) when you open the network panel.

## Build from source

```sh
git clone https://github.com/StevenACZ/MacGauge.git
cd MacGauge
make stage
./scripts/build_and_run.sh run
```

`make ci-check` runs lint, build and tests. `make install-dev` installs a signed copy in `/Applications` and needs an Apple Development identity.

## Learn more

- [CLI and safety model](docs/cli-and-safety.md)
- [How it works and its limits](docs/how-it-works.md)
- [Changelog](CHANGELOG.md), [contributing](CONTRIBUTING.md) and [security](SECURITY.md)

## License

[MIT](LICENSE)
