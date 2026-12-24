# Changelog

English | [简体中文](CHANGELOG_CN.md)

All notable changes to **ADBBar** will be documented in this file.

## [1.2.0] - 2026-12-25

### Added
- **In-App Update Check & DMG Installer**: Added manual GitHub release check in Settings (with `/releases/latest` 302 redirect fallback under API rate limits), architecture-matched DMG download, SHA-256 checksum verification, and one-click install & relaunch.
- **Foreground App Controls**: Enhanced the foreground Activity card with one-click **Force Restart**, **Clear Data** (3s two-tap confirmation), **Export Installed APK** (supports single APK and Split APKs directory with customizable export folder and failure cleanup), **App Details**, and **Simulate Background Kill** (`am kill`).
- **Inline Debug Toolkit (Proxy / DeepLink / Text Input)**:
  - **Global HTTP Proxy**: Auto-detects the best same-subnet Mac LAN IPv4 via `getifaddrs`, adds preset ports (`8888` Charles / `9090` Proxyman / `7890` Clash / `8080` Whistle), splits pasted `host:port`, and shows a persistent orange badge on the device card for one-click disable.
  - **DeepLink / Scheme Launcher**: Safely shell-quotes URIs, reports `am start -W` launch timing & target Activity, persists up to 10 history entries, and adds native `CoreImage` clipboard QR code scanning to open URLs directly on the device.
  - **ASCII Text Input**: Sends typed or clipboard ASCII text (plus Backspace/Enter keys and optional auto-Enter) straight to the focused field on Android.
- **Display Controls, Dark Mode & Clean Screenshot**:
  - **Clean Screenshot (SystemUI Demo Mode)**: Temporarily shows 12:00, 100% battery, full signal, and zero notifications during capture, restoring `sysui_demo_allowed` safely on success or error (with per-device concurrency guard and optional default toggle in Settings).
  - **Dark Mode Switch**: Reads and toggles `cmd uimode night` (`Light / Dark / Auto`).
  - **Resolution & Smallest Width (`sw` dp)**: Supports `wm size` and `wm density` overrides with live `sw dp -> dpi` preview, safe clamping, presets, individual/combined reset, and a persistent indigo override badge on the device card.
- **Per-Device Encrypted Auto-Unlock & Menu Optimization**: Stores per-device unlock passcodes locally using `CryptoKit` AES-GCM (`0600` file permissions, no Keychain prompt on ad-hoc builds), runs a two-stage keyguard check to prevent typing into unlocked apps, translates `INJECT_EVENTS` errors into actionable guidance, and adds **Open Developer Options** to the `⋯` menu.

### Changed
- **Code Structure Refactor**: Split `ADBService` into core, `ADBService+DeviceControls`, and `ADBService+Toolkit`; extracted `DeviceInlineBannersView` and shared `adbInlineInputContainer` styling; deduplicated `smallestWidthInput` sync logic; and expanded unit test coverage to 56 tests.

## [1.1.1] - 2026-12-23

### Added
- **Wireless IP History** (thanks @lixiangyi): Remembers up to 10 recently connected wireless device addresses (deduplicated, latest first, persisted with backward-compatible decoding), with an inline toggle button inside the address field, click-to-fill, copy IP, single-item remove (`×`), clear all, and smooth expand/collapse animation.
- **`scrcpy` Screen Recording Fallback**: Automatically falls back to headless `scrcpy --no-window --record` when device-side `screenrecord` is unavailable or crashes (with version check and `scrcpy` 4.0 `--time-limit` workaround).
- **Show Taps Permission Notice**: Displays a non-blocking toast hint when the device denies `shell` permission to enable `show_touches` (e.g. Xiaomi without USB debugging security settings).

### Fixed
- **Duplicate Screenshot in Clipboard** (thanks @lixiangyi): Writes a single `.png` `NSPasteboardItem` so screenshots paste as one image instead of two.
- **Multi-display Screenshot Parsing**: Locates the PNG magic header to skip `[Warning]` prefixes from `adb exec-out screencap -p`.
- **APK Install `-g` Fallback**: Retries installation without `-g` when the device denies `INSTALL_GRANT_RUNTIME_PERMISSIONS`.
- **Menu Bar TextField Shortcuts**: Added an `Edit` menu to `NSApp.mainMenu` so `Cmd+C/V/X/A/Z` work across all input fields.
- **Device Card Corner Clipping**: Clipped card backgrounds to their rounded rectangle to eliminate white corner artifacts.
- **Packaging Script Compatibility**: Fixed `scripts/build_app.sh` empty array expansion under macOS bash 3.2 (`set -u`).

## [1.1.0] - 2026-12-15

### Added
- **Record Screen**: Integrated Android Studio-style device screen recording (`adb shell screenrecord`) with configurable bit rate (`4/8/16 Mbps` or device default), resolution scaling (`100% / 75% / 50%` 16px-aligned), time limit (including Android 14+ unlimited fallback), Show Taps auto-restore, `--bugreport` overlay, clean `SIGINT` MP4 finalization, live menu bar recording indicator & timer, and right-click quick stop.
- **Architecture & Performance**: Migrated to macOS 14 `@Observable` domain stores (`DeviceStore`, `TransferCoordinator`, `ScreenRecordingCoordinator`), event-driven non-blocking `ProcessRunner`, `BinaryLocator` negative caching & async probing, zero-idle-wake multi-screen drag monitor, and `SMAppService.mainApp` launch-at-login.
- **Compact Two-Row Device Actions**: Redesigned device card buttons into two categorized equal-width rows (`Install / Screenshot / Record` and `Activity / Mirror / Wireless`) in a compact `400pt` panel.

### Fixed
- Restored one-click USB-to-Wi-Fi wireless ADB toggle visibility for all USB devices regardless of screen mirroring (`scrcpy`) availability or delayed IP fetch.

## [1.0.0] - 2026-12-14

### Added
- Initial release of **ADBBar**: macOS menu bar ADB manager with `host:track-devices` live monitoring, drag-and-drop APK install & file push, human-readable ADB error translator with one-click recovery actions, screenshot capture, foreground Activity inspection, wireless debugging, `scrcpy` integration, and recent transfer history.
