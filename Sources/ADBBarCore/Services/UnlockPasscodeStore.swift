import CryptoKit
import Foundation

public protocol UnlockPasscodeStoring: Sendable {
    func passcode(for serial: String) -> String?
    func configuredSerials() -> Set<String>
    func setPasscode(_ passcode: String, for serial: String) throws
    func removePasscode(for serial: String) throws
    func removeAllPasscodes() throws
}

public enum UnlockPasscodeStoreError: LocalizedError, Sendable {
    case emptyPasscode
    case unsupportedCharacters
    case emptySerial
    case storageFailure(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPasscode:
            return "解锁密码不能为空"
        case .unsupportedCharacters:
            return "仅支持英文、数字及常见 ASCII 符号密码（Android 原生 input text 不支持中文或换行）"
        case .emptySerial:
            return "设备序列号为空，无法保存解锁密码"
        case .storageFailure(let detail):
            return "加密存储读写失败：\(detail)"
        }
    }
}

public final class UnlockPasscodeStore: UnlockPasscodeStoring, @unchecked Sendable {
    private static let keyFileName = "unlock.key"
    private static let payloadFileName = "unlock_passcodes.enc"

    private let directoryURL: URL
    private let lock = NSLock()

    private var keyURL: URL {
        directoryURL.appendingPathComponent(Self.keyFileName)
    }

    private var payloadURL: URL {
        directoryURL.appendingPathComponent(Self.payloadFileName)
    }

    public init(directoryURL: URL = UnlockPasscodeStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    public static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("ADBBar", isDirectory: true)
    }

    public static func validatePasscode(_ passcode: String) throws -> String {
        guard !passcode.isEmpty else {
            throw UnlockPasscodeStoreError.emptyPasscode
        }
        for scalar in passcode.unicodeScalars {
            // WHY: Android `input text` 仅支持可打印 ASCII 字符，提前拦截中文与换行避免保存无效密码。
            guard (0x20...0x7E).contains(scalar.value) else {
                throw UnlockPasscodeStoreError.unsupportedCharacters
            }
        }
        return passcode
    }

    public func passcode(for serial: String) -> String? {
        lock.withLock {
            loadDictionaryUnlocked()[serial]
        }
    }

    public func configuredSerials() -> Set<String> {
        lock.withLock {
            Set(loadDictionaryUnlocked().keys)
        }
    }

    public func setPasscode(_ passcode: String, for serial: String) throws {
        let cleanSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSerial.isEmpty else {
            throw UnlockPasscodeStoreError.emptySerial
        }
        let validated = try Self.validatePasscode(passcode)

        try lock.withLock {
            var dict = loadDictionaryUnlocked()
            dict[cleanSerial] = validated
            try saveDictionaryUnlocked(dict)
        }
    }

    public func removePasscode(for serial: String) throws {
        try lock.withLock {
            var dict = loadDictionaryUnlocked()
            guard dict.removeValue(forKey: serial) != nil else { return }
            if dict.isEmpty {
                try? FileManager.default.removeItem(at: payloadURL)
            } else {
                try saveDictionaryUnlocked(dict)
            }
        }
    }

    public func removeAllPasscodes() throws {
        try lock.withLock {
            if FileManager.default.fileExists(atPath: payloadURL.path) {
                try FileManager.default.removeItem(at: payloadURL)
            }
            if FileManager.default.fileExists(atPath: keyURL.path) {
                try FileManager.default.removeItem(at: keyURL)
            }
        }
    }

    // MARK: - 私有加解密与权限写入

    private func ensureDirectoryUnlocked() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
    }

    private func loadOrCreateKeyUnlocked(createIfMissing: Bool) throws -> SymmetricKey? {
        let fm = FileManager.default
        if fm.fileExists(atPath: keyURL.path) {
            let raw = try Data(contentsOf: keyURL)
            if raw.count == 32 {
                return SymmetricKey(data: raw)
            }
            if !createIfMissing {
                throw UnlockPasscodeStoreError.storageFailure("密钥长度异常")
            }
            // WHY: 写入时若发现旧密钥文件已损坏（长度 ≠ 32），自动重建密钥避免永久锁死无法重新保存密码。
        }

        guard createIfMissing else { return nil }

        try ensureDirectoryUnlocked()
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }
        try writeSecureFileUnlocked(keyData, to: keyURL)
        return key
    }

    private func loadDictionaryUnlocked() -> [String: String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: payloadURL.path) else {
            return [:]
        }
        do {
            guard let key = try loadOrCreateKeyUnlocked(createIfMissing: false) else {
                return [:]
            }
            let combinedData = try Data(contentsOf: payloadURL)
            let sealedBox = try AES.GCM.SealedBox(combined: combinedData)
            let plainData = try AES.GCM.open(sealedBox, using: key)
            return try JSONDecoder().decode([String: String].self, from: plainData)
        } catch {
            // GOTCHA: 密钥被外部篡改或密文损坏时安全降级为空，避免启动崩溃阻塞整个状态栏工具。
            return [:]
        }
    }

    private func saveDictionaryUnlocked(_ dict: [String: String]) throws {
        try ensureDirectoryUnlocked()
        guard let key = try loadOrCreateKeyUnlocked(createIfMissing: true) else {
            throw UnlockPasscodeStoreError.storageFailure("无法初始化加密密钥")
        }
        let plainData = try JSONEncoder().encode(dict)
        let sealedBox = try AES.GCM.seal(plainData, using: key)
        guard let combined = sealedBox.combined else {
            throw UnlockPasscodeStoreError.storageFailure("AES-GCM 封装失败")
        }
        try writeSecureFileUnlocked(combined, to: payloadURL)
    }

    private func writeSecureFileUnlocked(_ data: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")

        guard fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw UnlockPasscodeStoreError.storageFailure("无法写入临时文件")
        }
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw UnlockPasscodeStoreError.storageFailure(error.localizedDescription)
        }
    }
}
