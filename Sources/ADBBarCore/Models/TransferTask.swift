import Foundation

public enum TransferKind: String, Codable, Equatable, Sendable {
    case apkInstall
    case filePush

    public var actionTitle: String {
        switch self {
        case .apkInstall: return "安装 APK"
        case .filePush: return "推送文件"
        }
    }
}

public enum TransferAction: Equatable, Sendable {
    case uninstallAndRetry(packageName: String)
    case retryWithTestOnly
    case enableDowngradeAndRetry
    case launchApp(packageName: String)
    case revealFileInFinder(URL)
}

public struct TransferTask: Identifiable, Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case preparing
        case running(statusText: String, showPhonePromptHint: Bool)
        case succeeded(duration: TimeInterval, summary: String, packageName: String?)
        case failed(friendlyMessage: String, rawOutput: String, suggestedAction: TransferAction?)
        case cancelled
    }

    public let id: UUID
    public let deviceSerial: String
    public let deviceName: String
    public let fileURLs: [URL]
    public let kind: TransferKind
    public var phase: Phase
    public let startedAt: Date
    public var packageName: String?
    public var versionName: String?

    public init(
        id: UUID = UUID(),
        deviceSerial: String,
        deviceName: String,
        fileURLs: [URL],
        kind: TransferKind,
        phase: Phase = .preparing,
        startedAt: Date = Date(),
        packageName: String? = nil,
        versionName: String? = nil
    ) {
        self.id = id
        self.deviceSerial = deviceSerial
        self.deviceName = deviceName
        self.fileURLs = fileURLs
        self.kind = kind
        self.phase = phase
        self.startedAt = startedAt
        self.packageName = packageName
        self.versionName = versionName
    }

    public var primaryFileName: String {
        if fileURLs.count <= 1 {
            return fileURLs.first?.lastPathComponent ?? "未知文件"
        }
        return "\(fileURLs.first?.lastPathComponent ?? "文件") 等 \(fileURLs.count) 项"
    }

    public var isRunning: Bool {
        switch phase {
        case .preparing, .running:
            return true
        case .succeeded, .failed, .cancelled:
            return false
        }
    }
}
