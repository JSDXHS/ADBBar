import Foundation

public enum DeviceToolkitTab: String, CaseIterable, Identifiable, Sendable {
    case proxy
    case deepLink
    case textInput
    case display

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .proxy: return "抓包代理"
        case .deepLink: return "路由跳转"
        case .textInput: return "文本输入"
        case .display: return "显示调节"
        }
    }

    public var shortTitle: String {
        switch self {
        case .proxy: return "代理"
        case .deepLink: return "路由"
        case .textInput: return "输入"
        case .display: return "显示"
        }
    }

    public var icon: String {
        switch self {
        case .proxy: return "network.badge.shield.half.filled"
        case .deepLink: return "link"
        case .textInput: return "keyboard"
        case .display: return "display"
        }
    }
}

public enum DeviceNightMode: String, Equatable, Hashable, CaseIterable, Identifiable, Sendable {
    case no
    case yes
    case auto

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .no: return "浅色"
        case .yes: return "深色"
        case .auto: return "自动"
        }
    }

    public var cliArgument: String { rawValue }
}

public enum DisplayResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case hdPlus = "720x1600"
    case fhd = "1080x1920"
    case fhdPlus = "1080x2400"
    case qhdPlus = "1440x3200"

    public var id: String { rawValue }

    public var width: Int {
        DisplayMetricsMath.parseResolution(rawValue)?.width ?? 1080
    }

    public var height: Int {
        DisplayMetricsMath.parseResolution(rawValue)?.height ?? 2400
    }

    public var label: String {
        "\(width)×\(height)"
    }
}

public enum SmallestWidthPreset: Int, CaseIterable, Identifiable, Sendable {
    case compact = 320
    case standard = 360
    case modern = 392
    case large = 411
    case tablet = 600

    public var id: Int { rawValue }

    public var label: String { "\(rawValue)" }

    public var helpText: String {
        switch self {
        case .compact: return "320dp（小屏紧凑机型）"
        case .standard: return "360dp（主流标准机型）"
        case .modern: return "392dp（常见全面屏）"
        case .large: return "411dp（Pixel / 大屏）"
        case .tablet: return "600dp（折叠屏展开 / 平板阈值）"
        }
    }
}

public enum DisplayMetricsMath {
    public static let minResolutionDimension = 320
    public static let maxResolutionDimension = 4320
    public static let minDensityDpi = 120
    public static let maxDensityDpi = 640
    public static let minSmallestWidthDp = 240
    public static let maxSmallestWidthDp = 1200

    public static func parseResolution(_ text: String?) -> (width: Int, height: Int)? {
        guard let text else { return nil }
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "×", with: "x")
        let parts = normalized.split(separator: "x")
        guard parts.count == 2,
              let width = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let height = Int(parts[1].trimmingCharacters(in: .whitespaces)),
              width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }

    /// 与 AOSP `DisplayMetrics` 整数截断一致：`sw = min(w, h) * 160 / densityDpi`。
    public static func computeSmallestWidthDp(width: Int, height: Int, densityDpi: Int) -> Int? {
        guard width > 0, height > 0, densityDpi > 0 else { return nil }
        return (min(width, height) * 160) / densityDpi
    }

    public static func computeSmallestWidthDp(resolution: String?, densityDpi: Int?) -> Int? {
        guard let size = parseResolution(resolution), let densityDpi else { return nil }
        return computeSmallestWidthDp(width: size.width, height: size.height, densityDpi: densityDpi)
    }

    /// 由目标最小宽度（`sw` dp）反推需要设置的 `wm density`，并钳制到安全区间防误操作锁死系统 UI。
    public static func computeTargetDensityDpi(width: Int, height: Int, smallestWidthDp: Int) -> Int? {
        guard width > 0, height > 0, (minSmallestWidthDp...maxSmallestWidthDp).contains(smallestWidthDp) else {
            return nil
        }
        let raw = (min(width, height) * 160) / smallestWidthDp
        return max(minDensityDpi, min(maxDensityDpi, raw))
    }
}

public enum ProxyPresetPort: String, CaseIterable, Identifiable, Sendable {
    case charles = "8888"
    case proxyman = "9090"
    case clash = "7890"
    case whistle = "8080"

    public var id: String { rawValue }

    public var toolName: String {
        switch self {
        case .charles: return "Charles"
        case .proxyman: return "Proxyman"
        case .clash: return "Clash"
        case .whistle: return "Whistle"
        }
    }

    public var helpText: String {
        "\(toolName) (\(rawValue))"
    }
}

public struct DeepLinkLaunchResult: Equatable, Sendable {
    public let uri: String
    public let activity: String?
    public let totalTimeMs: Int?
    public let rawOutput: String

    public init(uri: String, activity: String?, totalTimeMs: Int?, rawOutput: String) {
        self.uri = uri
        self.activity = activity
        self.totalTimeMs = totalTimeMs
        self.rawOutput = rawOutput
    }
}

public struct ExportedAPKResult: Equatable, Sendable {
    public let packageName: String
    public let savedURL: URL
    public let fileCount: Int
    public let isSplitArchive: Bool

    public init(packageName: String, savedURL: URL, fileCount: Int, isSplitArchive: Bool) {
        self.packageName = packageName
        self.savedURL = savedURL
        self.fileCount = fileCount
        self.isSplitArchive = isSplitArchive
    }
}
