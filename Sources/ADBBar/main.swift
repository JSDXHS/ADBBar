import AppKit
import ADBBarCore

// WHY: 使用手动 NSApplication 入口并在 AppDelegate 中设置 .accessory，
// 可确保无论是通过 `swift run` 还是 `.app` 启动，都不会在 Dock 中闪烁或驻留图标。
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
