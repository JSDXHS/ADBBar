# Changelog

English | [简体中文](CHANGELOG_CN.md)

All notable changes to **ADBBar** will be documented in this file.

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
