# Changelog

All notable changes to **ADBBar** will be documented in this file.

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
