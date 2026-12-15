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
- **Developer Quick Actions**: One-click screenshot (saved & copied to clipboard), foreground Activity inspector, one-click USB-to-Wi-Fi wireless debugging, manual Wi-Fi ADB connect, automatic `scrcpy` detection & screen mirroring, screen wake/unlock/sleep controls, transfer history (last 30 items), and native Launch at Login (`SMAppService`).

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
