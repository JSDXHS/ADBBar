import Foundation
import ServiceManagement

public enum LaunchAtLoginService {
    private static let legacyLabel = "com.adbbar.app"

    private static var legacyPlistURL: URL {
        let agents = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        return agents.appendingPathComponent("\(legacyLabel).plist")
    }

    public static var canConfigure: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public static var isEnabled: Bool {
        guard canConfigure else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    public static func setEnabled(_ enabled: Bool) throws {
        guard canConfigure else {
            throw NSError(
                domain: "LaunchAtLogin",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "仅在打包后的 ADBBar.app 中支持配置开机自启"]
            )
        }

        // WHY: 清理早期版本写入的 LaunchAgent plist，避免迁移到 SMAppService.mainApp 后出现双重自启。
        if FileManager.default.fileExists(atPath: legacyPlistURL.path) {
            try? FileManager.default.removeItem(at: legacyPlistURL)
        }

        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}
