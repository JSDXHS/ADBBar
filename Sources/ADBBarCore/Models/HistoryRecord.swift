import Foundation

public struct HistoryRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let kind: TransferKind
    public let filePaths: [String]
    public let fileName: String
    public let packageName: String?
    public let deviceSerial: String
    public let deviceName: String
    public let succeeded: Bool
    public let message: String
    public let duration: TimeInterval

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: TransferKind,
        filePaths: [String],
        fileName: String,
        packageName: String?,
        deviceSerial: String,
        deviceName: String,
        succeeded: Bool,
        message: String,
        duration: TimeInterval
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.filePaths = filePaths
        self.fileName = fileName
        self.packageName = packageName
        self.deviceSerial = deviceSerial
        self.deviceName = deviceName
        self.succeeded = succeeded
        self.message = message
        self.duration = duration
    }

    public var fileURLs: [URL] {
        filePaths.map { URL(fileURLWithPath: $0) }
    }

    public var allFilesExist: Bool {
        !filePaths.isEmpty && filePaths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
    }
}

public enum HistoryStore {
    private static let maxCount = 30

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("ADBBar", isDirectory: true)
        return dir.appendingPathComponent("history.json")
    }

    public static func load() -> [HistoryRecord] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryRecord].self, from: data)) ?? []
    }

    public static func save(_ records: [HistoryRecord]) {
        let trimmed = Array(records.prefix(maxCount))
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(trimmed) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
