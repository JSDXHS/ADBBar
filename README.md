# ADBBar

English | [简体中文](README_CN.md)

A lightweight, native macOS menu bar utility for Android device management, drag-and-drop APK installation, and screen recording — built with **Swift + SwiftUI + AppKit**.

<!-- Add screenshots or demo GIFs here, e.g.:
![ADBBar Overview](docs/screenshot.png)
-->

## Features

- **Native Menu Bar Companion**: Runs cleanly in the macOS menu bar (`LSUIElement`, no Dock icon) and subscribes directly to ADB's `host:track-devices` socket protocol for instant USB & Wi-Fi plug/unplug detection.
- **Zero-Focus Drag & Drop**:
  - Drag `.apk` files onto the menu bar icon to automatically expand the device list without stealing focus from Finder;
  - Drop onto a specific device card, onto the single online device directly, or onto the batch drop zone to install in parallel;
  - Non-APK files are automatically pushed to `/sdcard/Download/` (customizable in Settings).
- **Zero-Dependency APK Inspection & Error Recovery**: Parses binary `AndroidManifest.xml` (AXML) directly in Swift (no `aapt` required), translates cryptic ADB failures (signature mismatch, version downgrade, `testOnly`, insufficient storage, etc.) into clear guidance, and offers one-click recovery buttons such as **Uninstall & Retry**, **Retry with `-t`**, or **Enable `-d` & Reinstall**.
- **Android Studio-Style Screen Recording**:
  - Records device display via `adb shell screenrecord` with configurable bit rate (`4 / 8 / 16 Mbps` or device default), resolution scaling (`100% / 75% / 50%`, 16px-aligned), time limit (including Android 14+ unlimited with automatic fallback), `--bugreport` overlay, and automatic **Show Taps** toggle & restore;
  - Clean remote `SIGINT` termination ensures valid MP4 metadata, auto-pulls to your Mac, cleans up temporary device files, and displays a live red indicator + timer in the menu bar with one-click right-click stop.
- **Foreground App Controls**: After inspecting the foreground Activity, one-click **Force Restart**, **Clear Data** (3s two-tap confirm), **Export Installed APK** (single or Split APKs directory), **App Details**, and **Simulate Background Kill** (`am kill`).
- **Inline Debug Toolkit (4 Tabs)**:
  - **Proxy**: Auto-detects same-subnet Mac LAN IPv4 (`getifaddrs`), preset ports (`8888/9090/7890/8080`), smart `host:port` splitting, and a persistent orange warning badge with one-click clear;
  - **DeepLink**: Launches Scheme/URL intents with `am start -W` timing feedback, history list, and native `CoreImage` clipboard QR code scanning;
  - **Text Input**: Direct ASCII text/clipboard injection with quick Backspace/Enter keys and optional auto-Enter;
  - **Display & Clean Screenshot**: SystemUI Demo Mode clean screenshots (auto-restores status bar), Dark/Light/Auto mode switch, resolution (`wm size`) & smallest width (`sw` dp / `wm density`) presets with a one-click reset badge.
- **Developer Quick Actions & Updates**: Per-device encrypted screen-unlock passcode (`CryptoKit` AES-GCM, `0600` permissions, two-stage keyguard check), one-click **Developer Options** shortcut in the `⋯` menu, screenshot capture (saved & copied to clipboard), one-click USB-to-Wi-Fi wireless debugging, manual Wi-Fi ADB connect, automatic `scrcpy` detection & screen mirroring, transfer history (last 30 items), native Launch at Login (`SMAppService`), and manual in-app update check with SHA-256 DMG verification.

## Requirements

- **macOS 14.0+** (Apple Silicon & Intel Universal Binary)
- **`adb`** installed on your Mac (e.g. `brew install android-platform-tools` or Android Studio SDK Platform-Tools)
- **`scrcpy`** *(optional)* for live screen mirroring (`brew install scrcpy`)

## Installation

### 1. Download Release DMG

1. Download the build for your Mac from [GitHub Releases](https://github.com/JSDXHS/ADBBar/releases):
   - Apple Silicon (M1/M2/M3/M4): `ADBBar-x.y.z-arm64.dmg`
   - Intel Mac: `ADBBar-x.y.z-x86_64.dmg`
2. Open the DMG and drag `ADBBar.app` into `/Applications`.

> [!IMPORTANT]
> **First-Time Launch Notice (Gatekeeper)**  
> Because `ADBBar` is currently ad-hoc signed (not notarized with an Apple Developer ID), macOS Gatekeeper may show *"ADBBar is damaged and can't be opened"* or *"unidentified developer"* on first launch. Run this command in Terminal after moving it to `/Applications`:
> ```bash
> xattr -cr /Applications/ADBBar.app
> ```
> Then open `ADBBar` normally (or allow it via **System Settings → Privacy & Security → Open Anyway**).

### 2. Build from Source

```bash
git clone https://github.com/JSDXHS/ADBBar.git
cd ADBBar

# Run unit tests
swift test

# Run directly from SwiftPM
swift run ADBBar

# Build per-architecture DMG (arm64 / x86_64), Universal DMG, or install to /Applications
chmod +x scripts/build_app.sh
./scripts/build_app.sh --arch arm64 --dmg
./scripts/build_app.sh --arch x86_64 --dmg
./scripts/build_app.sh --universal --dmg
./scripts/build_app.sh --install --run
```

## Contributing

Issues and Pull Requests are welcome! See [CHANGELOG.md](CHANGELOG.md) for version history.

## License

Released under the [MIT License](LICENSE). Copyright © 2026 [JSDXHS](https://github.com/JSDXHS).
