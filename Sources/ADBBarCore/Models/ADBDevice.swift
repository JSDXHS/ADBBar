import Foundation

public enum DeviceConnectionState: Equatable, Hashable, Sendable {
    case device
    case unauthorized
    case offline
    case recovery
    case bootloader
    case sideload
    case unknown(String)

    public init(rawToken: String) {
        switch rawToken.lowercased() {
        case "device": self = .device
        case "unauthorized": self = .unauthorized
        case "offline": self = .offline
        case "recovery": self = .recovery
        case "bootloader": self = .bootloader
        case "sideload": self = .sideload
        default: self = .unknown(rawToken)
        }
    }

    public var isOnline: Bool {
        self == .device
    }

    public var displayLabel: String {
        switch self {
        case .device: return "已连接"
        case .unauthorized: return "未授权"
        case .offline: return "离线"
        case .recovery: return "Recovery"
        case .bootloader: return "Fastboot"
        case .sideload: return "Sideload"
        case .unknown(let raw): return raw
        }
    }

    public var troubleshootingHint: String? {
        switch self {
        case .device:
            return nil
        case .unauthorized:
            return "请在手机屏幕上勾选「一律允许使用这台计算机进行调试」并点击确定"
        case .offline:
            return "设备处于离线状态，建议重新插拔 USB 线或关闭再开启「USB 调试」"
        case .recovery, .sideload:
            return "设备处于恢复模式，无法安装常规 APK"
        case .bootloader:
            return "设备处于 Bootloader 模式，仅支持 fastboot 指令"
        case .unknown(let raw):
            return "未知设备状态（\(raw)），请尝试重连或重启 ADB"
        }
    }
}

public enum ConnectionType: String, Equatable, Hashable, Sendable {
    case usb
    case wifi

    public var label: String {
        switch self {
        case .usb: return "USB"
        case .wifi: return "Wi-Fi"
        }
    }

    public var symbolName: String {
        switch self {
        case .usb: return "cable.connector"
        case .wifi: return "wifi"
        }
    }

    public static func detect(serial: String) -> ConnectionType {
        // WHY: 无线调试的 serial 通常为 `IP:PORT`（如 192.168.1.10:5555）或 mDNS 名称（如 adb-xxx._adb-tls-connect._tcp）
        if serial.contains("_adb-tls-connect") || serial.contains("_adb._tcp") {
            return .wifi
        }
        let pattern = #"^\d{1,3}(\.\d{1,3}){3}:\d+$"#
        if serial.range(of: pattern, options: .regularExpression) != nil {
            return .wifi
        }
        return .usb
    }
}

public struct ADBDevice: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { serial }
    public let serial: String
    public var state: DeviceConnectionState
    public var connectionType: ConnectionType
    public var rawModel: String?
    public var rawProduct: String?
    public var transportId: String?

    public var manufacturer: String?
    public var model: String?
    public var androidVersion: String?
    public var apiLevel: String?
    public var batteryLevel: Int?
    public var isCharging: Bool = false
    public var resolution: String?
    public var physicalResolution: String?
    public var overrideResolution: String?
    public var physicalDensity: Int?
    public var overrideDensity: Int?
    public var nightMode: DeviceNightMode?
    public var ipAddress: String?
    public var httpProxy: String?
    public var foregroundActivity: String?
    public var isScreenOn: Bool?
    public var isKeyguardLocked: Bool?
    public var isLoadingDetails: Bool = false

    public init(
        serial: String,
        state: DeviceConnectionState,
        connectionType: ConnectionType? = nil,
        rawModel: String? = nil,
        rawProduct: String? = nil,
        transportId: String? = nil,
        manufacturer: String? = nil,
        model: String? = nil,
        androidVersion: String? = nil,
        apiLevel: String? = nil,
        batteryLevel: Int? = nil,
        isCharging: Bool = false,
        resolution: String? = nil,
        physicalResolution: String? = nil,
        overrideResolution: String? = nil,
        physicalDensity: Int? = nil,
        overrideDensity: Int? = nil,
        nightMode: DeviceNightMode? = nil,
        ipAddress: String? = nil,
        httpProxy: String? = nil,
        foregroundActivity: String? = nil,
        isScreenOn: Bool? = nil,
        isKeyguardLocked: Bool? = nil,
        isLoadingDetails: Bool = false
    ) {
        self.serial = serial
        self.state = state
        self.connectionType = connectionType ?? ConnectionType.detect(serial: serial)
        self.rawModel = rawModel
        self.rawProduct = rawProduct
        self.transportId = transportId
        self.manufacturer = manufacturer
        self.model = model
        self.androidVersion = androidVersion
        self.apiLevel = apiLevel
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.resolution = resolution
        self.physicalResolution = physicalResolution
        self.overrideResolution = overrideResolution
        self.physicalDensity = physicalDensity
        self.overrideDensity = overrideDensity
        self.nightMode = nightMode
        self.ipAddress = ipAddress
        self.httpProxy = httpProxy
        self.foregroundActivity = foregroundActivity
        self.isScreenOn = isScreenOn
        self.isKeyguardLocked = isKeyguardLocked
        self.isLoadingDetails = isLoadingDetails
    }

    public var isShowingLockscreen: Bool {
        isScreenOn == true && isKeyguardLocked == true
    }

    public var hasActiveProxy: Bool {
        guard let httpProxy else { return false }
        return !httpProxy.isEmpty
    }

    public var effectiveDensity: Int? {
        overrideDensity ?? physicalDensity
    }

    public var smallestWidthDp: Int? {
        DisplayMetricsMath.computeSmallestWidthDp(
            resolution: resolution ?? physicalResolution,
            densityDpi: effectiveDensity
        )
    }

    public var hasDisplayOverride: Bool {
        overrideResolution != nil || overrideDensity != nil
    }

    public var displayOverrideSummary: String? {
        guard hasDisplayOverride else { return nil }
        var parts: [String] = []
        if let overrideResolution {
            parts.append(overrideResolution.replacingOccurrences(of: "x", with: "×"))
        }
        if let overrideDensity {
            if let sw = smallestWidthDp {
                parts.append("\(sw)dp (\(overrideDensity)dpi)")
            } else {
                parts.append("\(overrideDensity)dpi")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 从前台 Activity（`pkg/cls`）提取合法包名，过滤提示文案等非组件字符串。
    public var foregroundPackageName: String? {
        guard let foregroundActivity else { return nil }
        let trimmed = foregroundActivity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slashIndex = trimmed.firstIndex(of: "/") else { return nil }
        let pkg = String(trimmed[..<slashIndex])
        guard !pkg.isEmpty, pkg.contains("."), pkg.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        return pkg
    }

    public var canWakeOrUnlock: Bool {
        if isScreenOn == true && isKeyguardLocked == false {
            return false
        }
        return true
    }

    public var canSleepScreen: Bool {
        if isScreenOn == false {
            return false
        }
        return true
    }

    public var displayName: String {
        let mfg = manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mdl = (model ?? rawModel?.replacingOccurrences(of: "_", with: " "))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !mfg.isEmpty && !mdl.isEmpty {
            if mdl.lowercased().hasPrefix(mfg.lowercased()) {
                return mdl
            }
            return "\(normalizedBrand(mfg)) \(mdl)"
        }
        if !mdl.isEmpty { return mdl }
        if let product = rawProduct, !product.isEmpty { return product }
        return serial
    }

    public var systemBadge: String? {
        switch (androidVersion, apiLevel) {
        case let (ver?, api?) where !ver.isEmpty && !api.isEmpty:
            return "Android \(ver) · API \(api)"
        case let (ver?, _) where !ver.isEmpty:
            return "Android \(ver)"
        case let (_, api?) where !api.isEmpty:
            return "API \(api)"
        default:
            return nil
        }
    }

    public var effectiveIPAddress: String? {
        if let ipAddress, !ipAddress.isEmpty {
            return ipAddress
        }
        if connectionType == .wifi, let host = serial.split(separator: ":").first {
            let candidate = String(host)
            if candidate.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil {
                return candidate
            }
        }
        return nil
    }

    private func normalizedBrand(_ raw: String) -> String {
        let lower = raw.lowercased()
        switch lower {
        case "xiaomi": return "Xiaomi"
        case "redmi": return "Redmi"
        case "oneplus": return "OnePlus"
        case "oppo": return "OPPO"
        case "vivo": return "vivo"
        case "huawei": return "HUAWEI"
        case "honor": return "HONOR"
        case "samsung": return "Samsung"
        case "google": return "Google"
        case "realme": return "realme"
        case "meizu": return "MEIZU"
        default:
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }
}
