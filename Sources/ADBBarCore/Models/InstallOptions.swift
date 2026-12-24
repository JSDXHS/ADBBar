import Foundation

public struct InstallOptions: Codable, Equatable, Sendable {
    public var replaceExisting: Bool
    public var allowDowngrade: Bool
    public var grantPermissions: Bool
    public var allowTestOnly: Bool
    public var autoLaunchAfterInstall: Bool

    public init(
        replaceExisting: Bool = true,
        allowDowngrade: Bool = true,
        grantPermissions: Bool = true,
        allowTestOnly: Bool = false,
        autoLaunchAfterInstall: Bool = false
    ) {
        self.replaceExisting = replaceExisting
        self.allowDowngrade = allowDowngrade
        self.grantPermissions = grantPermissions
        self.allowTestOnly = allowTestOnly
        self.autoLaunchAfterInstall = autoLaunchAfterInstall
    }

    public var adbFlags: [String] {
        var flags: [String] = []
        if replaceExisting { flags.append("-r") }
        if allowDowngrade { flags.append("-d") }
        if grantPermissions { flags.append("-g") }
        if allowTestOnly { flags.append("-t") }
        return flags
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var customAdbPath: String
    public var customScrcpyPath: String
    public var pushDestination: String
    public var screenshotDirectory: String
    public var recordingDirectory: String
    public var copyScreenshotToClipboard: Bool
    /// 截图时默认启用纯净状态栏（SystemUI Demo Mode），截完自动恢复。
    public var cleanScreenshotByDefault: Bool
    public var showDeviceCountInMenuBar: Bool
    public var enableNotifications: Bool
    public var installOptions: InstallOptions
    public var recordingOptions: ScreenRecordingOptions
    /// 无线连接成功过的设备地址，最新使用的排在最前，最多保留 `wirelessIPHistoryLimit` 条。
    public var wirelessIPHistory: [String]
    /// 全局抓包代理默认端口（如 Charles 8888 / Proxyman 9090）。
    public var proxyPort: String
    /// 路由跳转（DeepLink / Scheme）历史记录，最新在前。
    public var deepLinkHistory: [String]
    /// 从手机提取已安装 APK 的默认保存目录。
    public var apkExportDirectory: String

    public static let wirelessIPHistoryLimit = 10
    public static let deepLinkHistoryLimit = 10

    public init(
        customAdbPath: String = "",
        customScrcpyPath: String = "",
        pushDestination: String = "/sdcard/Download/",
        screenshotDirectory: String = AppSettings.defaultScreenshotDirectory,
        recordingDirectory: String = AppSettings.defaultScreenshotDirectory,
        copyScreenshotToClipboard: Bool = true,
        cleanScreenshotByDefault: Bool = false,
        showDeviceCountInMenuBar: Bool = true,
        enableNotifications: Bool = true,
        installOptions: InstallOptions = InstallOptions(),
        recordingOptions: ScreenRecordingOptions = ScreenRecordingOptions(),
        wirelessIPHistory: [String] = [],
        proxyPort: String = "8888",
        deepLinkHistory: [String] = [],
        apkExportDirectory: String = AppSettings.defaultScreenshotDirectory
    ) {
        self.customAdbPath = customAdbPath
        self.customScrcpyPath = customScrcpyPath
        self.pushDestination = pushDestination
        self.screenshotDirectory = screenshotDirectory
        self.recordingDirectory = recordingDirectory
        self.copyScreenshotToClipboard = copyScreenshotToClipboard
        self.cleanScreenshotByDefault = cleanScreenshotByDefault
        self.showDeviceCountInMenuBar = showDeviceCountInMenuBar
        self.enableNotifications = enableNotifications
        self.installOptions = installOptions
        self.recordingOptions = recordingOptions
        self.wirelessIPHistory = wirelessIPHistory
        self.proxyPort = proxyPort
        self.deepLinkHistory = deepLinkHistory
        self.apkExportDirectory = apkExportDirectory
    }

    enum CodingKeys: String, CodingKey {
        case customAdbPath
        case customScrcpyPath
        case pushDestination
        case screenshotDirectory
        case recordingDirectory
        case copyScreenshotToClipboard
        case cleanScreenshotByDefault
        case showDeviceCountInMenuBar
        case enableNotifications
        case installOptions
        case recordingOptions
        case wirelessIPHistory
        case proxyPort
        case deepLinkHistory
        case apkExportDirectory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaultDir = AppSettings.defaultScreenshotDirectory
        // GOTCHA: 保留既有 UserDefaults 存储 key (`com.adbbar.settings.v1`) 时必须对所有字段使用 decodeIfPresent，
        // 否则老版本配置因缺少新增字段会导致整个 JSON 解码失败，静默重置用户原有的设置。
        self.customAdbPath = try container.decodeIfPresent(String.self, forKey: .customAdbPath) ?? ""
        self.customScrcpyPath = try container.decodeIfPresent(String.self, forKey: .customScrcpyPath) ?? ""
        self.pushDestination = try container.decodeIfPresent(String.self, forKey: .pushDestination) ?? "/sdcard/Download/"
        self.screenshotDirectory = try container.decodeIfPresent(String.self, forKey: .screenshotDirectory) ?? defaultDir
        self.recordingDirectory = try container.decodeIfPresent(String.self, forKey: .recordingDirectory) ?? defaultDir
        self.copyScreenshotToClipboard = try container.decodeIfPresent(Bool.self, forKey: .copyScreenshotToClipboard) ?? true
        self.cleanScreenshotByDefault = try container.decodeIfPresent(Bool.self, forKey: .cleanScreenshotByDefault) ?? false
        self.showDeviceCountInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showDeviceCountInMenuBar) ?? true
        self.enableNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableNotifications) ?? true
        self.installOptions = try container.decodeIfPresent(InstallOptions.self, forKey: .installOptions) ?? InstallOptions()
        self.recordingOptions = try container.decodeIfPresent(ScreenRecordingOptions.self, forKey: .recordingOptions) ?? ScreenRecordingOptions()
        self.wirelessIPHistory = try container.decodeIfPresent([String].self, forKey: .wirelessIPHistory) ?? []
        self.proxyPort = try container.decodeIfPresent(String.self, forKey: .proxyPort) ?? "8888"
        self.deepLinkHistory = try container.decodeIfPresent([String].self, forKey: .deepLinkHistory) ?? []
        self.apkExportDirectory = try container.decodeIfPresent(String.self, forKey: .apkExportDirectory) ?? defaultDir
    }

    /// 纯函数：将新条目并入历史列表（去除首尾空白、去重、最新置顶、限制条数）。
    public static func appendingHistory(
        _ history: [String],
        item: String,
        limit: Int
    ) -> [String] {
        let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return history }
        var result = history.filter { $0 != trimmed }
        result.insert(trimmed, at: 0)
        return Array(result.prefix(limit))
    }

    /// 纯函数：把一次成功连接的地址并入历史。去除首尾空白、去重（最新在前）、限制条数。
    public static func appendingWirelessIPHistory(
        _ history: [String],
        address: String,
        limit: Int = wirelessIPHistoryLimit
    ) -> [String] {
        appendingHistory(history, item: address, limit: limit)
    }

    /// 纯函数：把一次成功发起的 DeepLink / Scheme 并入历史。
    public static func appendingDeepLinkHistory(
        _ history: [String],
        uri: String,
        limit: Int = deepLinkHistoryLimit
    ) -> [String] {
        appendingHistory(history, item: uri, limit: limit)
    }

    public static var defaultScreenshotDirectory: String {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
        return desktop ?? (NSHomeDirectory() + "/Desktop")
    }

    private static let storageKey = "com.adbbar.settings.v1"

    public static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
