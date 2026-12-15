import Foundation

public enum ScreenRecordingBitRate: Int, Codable, CaseIterable, Identifiable, Sendable {
    case standard = 4
    case high = 8
    case ultra = 16
    case deviceDefault = 0

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .standard: return "4 Mbps (标准)"
        case .high: return "8 Mbps (高清)"
        case .ultra: return "16 Mbps (超清)"
        case .deviceDefault: return "设备默认"
        }
    }

    public var shortLabel: String {
        switch self {
        case .standard: return "4 Mbps"
        case .high: return "8 Mbps"
        case .ultra: return "16 Mbps"
        case .deviceDefault: return "默认码率"
        }
    }

    public var bitsPerSecond: Int? {
        rawValue > 0 ? rawValue * 1_000_000 : nil
    }
}

public enum ScreenRecordingResolutionScale: Int, Codable, CaseIterable, Identifiable, Sendable {
    case original = 100
    case percent75 = 75
    case percent50 = 50

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .original: return "原始分辨率"
        case .percent75: return "75% 缩放"
        case .percent50: return "50% 缩放"
        }
    }

    public var shortLabel: String {
        switch self {
        case .original: return "原画"
        case .percent75: return "75%"
        case .percent50: return "50%"
        }
    }

    public static func scaledSize(from resolution: String?, scale: ScreenRecordingResolutionScale) -> String? {
        guard scale != .original, let resolution else { return nil }
        let parts = resolution
            .lowercased()
            .split(separator: "x", maxSplits: 1)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2,
              let width = Int(parts[0]),
              let height = Int(parts[1]),
              width > 0,
              height > 0 else {
            return nil
        }

        // WHY: Android MediaCodec AVC 编码器要求视频宽高对齐，按 16 像素向下对齐可避免部分芯片花屏或启动失败。
        let align16: (Int) -> Int = { raw in
            let scaled = (raw * scale.rawValue) / 100
            let aligned = (scaled / 16) * 16
            return max(16, aligned)
        }

        return "\(align16(width))x\(align16(height))"
    }
}

public enum ScreenRecordingTimeLimit: Int, Codable, CaseIterable, Identifiable, Sendable {
    case oneMinute = 60
    case threeMinutes = 180
    case unlimited = 0

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .oneMinute: return "1 分钟"
        case .threeMinutes: return "3 分钟（默认）"
        case .unlimited: return "不限时（Android 14+）"
        }
    }

    public func effectiveTimeLimitSeconds(apiLevel: Int?) -> Int? {
        switch self {
        case .oneMinute, .threeMinutes:
            return rawValue
        case .unlimited:
            // GOTCHA: Android 14 (API 34) 以下版本的 screenrecord 传入 `--time-limit 0` 会直接报错退出，必须回退到 180 秒。
            if let apiLevel, apiLevel >= 34 {
                return 0
            }
            return 180
        }
    }

    public func displayMaxDurationSeconds(apiLevel: Int?) -> Int? {
        guard let effective = effectiveTimeLimitSeconds(apiLevel: apiLevel), effective > 0 else {
            return nil
        }
        return effective
    }
}

public struct ScreenRecordingOptions: Codable, Equatable, Sendable {
    public var bitRate: ScreenRecordingBitRate
    public var resolutionScale: ScreenRecordingResolutionScale
    public var timeLimit: ScreenRecordingTimeLimit
    public var showTaps: Bool
    public var includeBugreportInfo: Bool

    public init(
        bitRate: ScreenRecordingBitRate = .high,
        resolutionScale: ScreenRecordingResolutionScale = .original,
        timeLimit: ScreenRecordingTimeLimit = .threeMinutes,
        showTaps: Bool = false,
        includeBugreportInfo: Bool = false
    ) {
        self.bitRate = bitRate
        self.resolutionScale = resolutionScale
        self.timeLimit = timeLimit
        self.showTaps = showTaps
        self.includeBugreportInfo = includeBugreportInfo
    }

    enum CodingKeys: String, CodingKey {
        case bitRate
        case resolutionScale
        case timeLimit
        case showTaps
        case includeBugreportInfo
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bitRate = try container.decodeIfPresent(ScreenRecordingBitRate.self, forKey: .bitRate) ?? .high
        self.resolutionScale = try container.decodeIfPresent(ScreenRecordingResolutionScale.self, forKey: .resolutionScale) ?? .original
        self.timeLimit = try container.decodeIfPresent(ScreenRecordingTimeLimit.self, forKey: .timeLimit) ?? .threeMinutes
        self.showTaps = try container.decodeIfPresent(Bool.self, forKey: .showTaps) ?? false
        self.includeBugreportInfo = try container.decodeIfPresent(Bool.self, forKey: .includeBugreportInfo) ?? false
    }

    public var summaryLabel: String {
        var parts = [bitRate.shortLabel, resolutionScale.shortLabel]
        if showTaps {
            parts.append("触摸点")
        }
        if includeBugreportInfo {
            parts.append("Bugreport")
        }
        return parts.joined(separator: " · ")
    }
}

public struct ScreenRecordingTask: Identifiable, Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case starting
        case recording(startedAt: Date, maxDuration: Int?)
        case stopping
        case pulling
        case completed(fileURL: URL, duration: TimeInterval, fileSizeBytes: Int64)
        case failed(message: String, rawOutput: String)
    }

    public let id: UUID
    public let deviceSerial: String
    public let deviceName: String
    public let options: ScreenRecordingOptions
    public var phase: Phase

    public init(
        id: UUID = UUID(),
        deviceSerial: String,
        deviceName: String,
        options: ScreenRecordingOptions,
        phase: Phase = .starting
    ) {
        self.id = id
        self.deviceSerial = deviceSerial
        self.deviceName = deviceName
        self.options = options
        self.phase = phase
    }

    public var isActive: Bool {
        switch phase {
        case .starting, .recording, .stopping, .pulling:
            return true
        case .completed, .failed:
            return false
        }
    }

    public var isRecording: Bool {
        if case .recording = phase {
            return true
        }
        return false
    }

    public var isBusyFinalizing: Bool {
        switch phase {
        case .starting, .stopping, .pulling:
            return true
        case .recording, .completed, .failed:
            return false
        }
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public static func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
