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
    public var showDeviceCountInMenuBar: Bool
    public var enableNotifications: Bool
    public var installOptions: InstallOptions
    public var recordingOptions: ScreenRecordingOptions
    /// 无线连接成功过的设备地址，最新使用的排在最前，最多保留 `wirelessIPHistoryLimit` 条。
    public var wirelessIPHistory: [String]

    public static let wirelessIPHistoryLimit = 10

    public init(
        customAdbPath: String = "",
        customScrcpyPath: String = "",
        pushDestination: String = "/sdcard/Download/",
        screenshotDirectory: String = AppSettings.defaultScreenshotDirectory,
        recordingDirectory: String = AppSettings.defaultScreenshotDirectory,
        copyScreenshotToClipboard: Bool = true,
        showDeviceCountInMenuBar: Bool = true,
        enableNotifications: Bool = true,
        installOptions: InstallOptions = InstallOptions(),
        recordingOptions: ScreenRecordingOptions = ScreenRecordingOptions(),
        wirelessIPHistory: [String] = []
    ) {
        self.customAdbPath = customAdbPath
        self.customScrcpyPath = customScrcpyPath
        self.pushDestination = pushDestination
        self.screenshotDirectory = screenshotDirectory
        self.recordingDirectory = recordingDirectory
        self.copyScreenshotToClipboard = copyScreenshotToClipboard
        self.showDeviceCountInMenuBar = showDeviceCountInMenuBar
        self.enableNotifications = enableNotifications
        self.installOptions = installOptions
        self.recordingOptions = recordingOptions
        self.wirelessIPHistory = wirelessIPHistory
    }

    enum CodingKeys: String, CodingKey {
        case customAdbPath
        case customScrcpyPath
        case pushDestination
        case screenshotDirectory
        case recordingDirectory
        case copyScreenshotToClipboard
        case showDeviceCountInMenuBar
        case enableNotifications
        case installOptions
        case recordingOptions
        case wirelessIPHistory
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
        self.showDeviceCountInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showDeviceCountInMenuBar) ?? true
        self.enableNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableNotifications) ?? true
        self.installOptions = try container.decodeIfPresent(InstallOptions.self, forKey: .installOptions) ?? InstallOptions()
        self.recordingOptions = try container.decodeIfPresent(ScreenRecordingOptions.self, forKey: .recordingOptions) ?? ScreenRecordingOptions()
        self.wirelessIPHistory = try container.decodeIfPresent([String].self, forKey: .wirelessIPHistory) ?? []
    }

    /// 纯函数：把一次成功连接的地址并入历史。去除首尾空白、去重（最新在前）、限制条数。
    /// - Parameters:
    ///   - history: 现有历史
    ///   - address: 本次连接目标（IP 或 IP:端口）
    ///   - limit: 最多保留条数
    /// - Returns: 更新后的历史数组
    public static func appendingWirelessIPHistory(
        _ history: [String],
        address: String,
        limit: Int = wirelessIPHistoryLimit
    ) -> [String] {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return history }
        var result = history.filter { $0 != trimmed }
        result.insert(trimmed, at: 0)
        return Array(result.prefix(limit))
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
