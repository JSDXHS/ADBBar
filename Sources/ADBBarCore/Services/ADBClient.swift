import Foundation

public protocol ADBClientProtocol: Sendable {
    func listDevices(adbPath: String) async throws -> [ADBDevice]
    func fetchDeviceDetails(adbPath: String, serial: String) async throws -> DeviceDetailsPayload
    func fetchScreenState(adbPath: String, serial: String) async throws -> DeviceScreenState

    func installAPK(
        adbPath: String,
        serial: String,
        apkURL: URL,
        options: InstallOptions,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult

    func pushFile(
        adbPath: String,
        serial: String,
        fileURL: URL,
        destination: String,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult

    func uninstallPackage(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult
    func launchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult

    func takeScreenshot(
        adbPath: String,
        serial: String,
        deviceName: String,
        saveDirectory: String,
        copyToClipboard: Bool
    ) async throws -> URL

    func getForegroundActivity(adbPath: String, serial: String) async throws -> String
    func enableWirelessDebugging(adbPath: String, serial: String, ipAddress: String, port: Int) async throws -> String
    func connectWireless(adbPath: String, address: String) async throws -> String
    func disconnectWireless(adbPath: String, serial: String) async throws
    func launchScrcpy(adbPath: String?, scrcpyPath: String, serial: String, deviceName: String) throws
    func reboot(adbPath: String, serial: String, mode: String?) async throws
    func openDeviceSettings(adbPath: String, serial: String) async throws
    func wakeAndUnlock(adbPath: String, serial: String) async throws
    func sleepScreen(adbPath: String, serial: String) async throws
    func restartServer(adbPath: String) async throws
}

public protocol ScreenRecordingSessionProtocol: Sendable {
    func stopAndPull(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64)

    func finishAfterNaturalExit(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64)

    func cancel() async
    func cleanupRemoteOnly() async
    func terminateImmediatelyForAppExit()

    /// 当备用录屏为规避版本 bug（如 scrcpy 4.0 的 --time-limit 崩溃）而禁用了自动时长上限时返回 true，
    /// 协调器据此将 UI 上的倒计时上限置空，避免界面与实际行为不一致。
    var disablesAutoTimeLimit: Bool { get }

    /// 按会话所属引擎将运行中意外退出的状态码与输出翻译为用户可读的错误信息。
    func translateUnexpectedExitError(_ output: String, exitCode: Int32) -> String
}

public extension ScreenRecordingSessionProtocol {
    var disablesAutoTimeLimit: Bool { false }

    func translateUnexpectedExitError(_ output: String, exitCode: Int32) -> String {
        ScreenRecorderService.translateRecordingError(output, exitCode: exitCode)
    }
}

public protocol ScreenRecorderProtocol: Sendable {
    func startSession(
        adbPath: String,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol

    func startSession(
        adbPath: String,
        scrcpyPath: String?,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onFallbackNotice: @escaping @Sendable (String) -> Void,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol
}

public extension ScreenRecorderProtocol {
    func startSession(
        adbPath: String,
        scrcpyPath: String?,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onFallbackNotice: @escaping @Sendable (String) -> Void,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol {
        try await startSession(
            adbPath: adbPath,
            serial: serial,
            deviceResolution: deviceResolution,
            apiLevel: apiLevel,
            options: options,
            onUnexpectedExit: onUnexpectedExit
        )
    }
}

public protocol APKMetadataExtracting: Sendable {
    func extractMetadata(from apkURL: URL) async -> APKMetadata
}

public struct LiveADBClient: ADBClientProtocol {
    public init() {}

    public func listDevices(adbPath: String) async throws -> [ADBDevice] {
        try await ADBService.listDevices(adbPath: adbPath)
    }

    public func fetchDeviceDetails(adbPath: String, serial: String) async throws -> DeviceDetailsPayload {
        try await ADBService.fetchDeviceDetails(adbPath: adbPath, serial: serial)
    }

    public func fetchScreenState(adbPath: String, serial: String) async throws -> DeviceScreenState {
        try await ADBService.fetchScreenState(adbPath: adbPath, serial: serial)
    }

    public func installAPK(
        adbPath: String,
        serial: String,
        apkURL: URL,
        options: InstallOptions,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        try await ADBService.installAPK(
            adbPath: adbPath,
            serial: serial,
            apkURL: apkURL,
            options: options,
            onProgressLine: onProgressLine
        )
    }

    public func pushFile(
        adbPath: String,
        serial: String,
        fileURL: URL,
        destination: String,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        try await ADBService.pushFile(
            adbPath: adbPath,
            serial: serial,
            fileURL: fileURL,
            destination: destination,
            onProgressLine: onProgressLine
        )
    }

    public func uninstallPackage(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        try await ADBService.uninstallPackage(adbPath: adbPath, serial: serial, packageName: packageName)
    }

    public func launchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        try await ADBService.launchApp(adbPath: adbPath, serial: serial, packageName: packageName)
    }

    public func takeScreenshot(
        adbPath: String,
        serial: String,
        deviceName: String,
        saveDirectory: String,
        copyToClipboard: Bool
    ) async throws -> URL {
        try await ADBService.takeScreenshot(
            adbPath: adbPath,
            serial: serial,
            deviceName: deviceName,
            saveDirectory: saveDirectory,
            copyToClipboard: copyToClipboard
        )
    }

    public func getForegroundActivity(adbPath: String, serial: String) async throws -> String {
        try await ADBService.getForegroundActivity(adbPath: adbPath, serial: serial)
    }

    public func enableWirelessDebugging(adbPath: String, serial: String, ipAddress: String, port: Int) async throws -> String {
        try await ADBService.enableWirelessDebugging(adbPath: adbPath, serial: serial, ipAddress: ipAddress, port: port)
    }

    public func connectWireless(adbPath: String, address: String) async throws -> String {
        try await ADBService.connectWireless(adbPath: adbPath, address: address)
    }

    public func disconnectWireless(adbPath: String, serial: String) async throws {
        try await ADBService.disconnectWireless(adbPath: adbPath, serial: serial)
    }

    public func launchScrcpy(adbPath: String?, scrcpyPath: String, serial: String, deviceName: String) throws {
        try ADBService.launchScrcpy(adbPath: adbPath, scrcpyPath: scrcpyPath, serial: serial, deviceName: deviceName)
    }

    public func reboot(adbPath: String, serial: String, mode: String?) async throws {
        try await ADBService.reboot(adbPath: adbPath, serial: serial, mode: mode)
    }

    public func openDeviceSettings(adbPath: String, serial: String) async throws {
        try await ADBService.openDeviceSettings(adbPath: adbPath, serial: serial)
    }

    public func wakeAndUnlock(adbPath: String, serial: String) async throws {
        try await ADBService.wakeAndUnlock(adbPath: adbPath, serial: serial)
    }

    public func sleepScreen(adbPath: String, serial: String) async throws {
        try await ADBService.sleepScreen(adbPath: adbPath, serial: serial)
    }

    public func restartServer(adbPath: String) async throws {
        try await ADBService.restartServer(adbPath: adbPath)
    }
}

public struct LiveScreenRecorder: ScreenRecorderProtocol {
    public init() {}

    public func startSession(
        adbPath: String,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol {
        try await ActiveScreenRecordingSession.start(
            adbPath: adbPath,
            serial: serial,
            deviceResolution: deviceResolution,
            apiLevel: apiLevel,
            options: options,
            onUnexpectedExit: onUnexpectedExit
        )
    }

    public func startSession(
        adbPath: String,
        scrcpyPath: String?,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onFallbackNotice: @escaping @Sendable (String) -> Void,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol {
        do {
            return try await ActiveScreenRecordingSession.start(
                adbPath: adbPath,
                serial: serial,
                deviceResolution: deviceResolution,
                apiLevel: apiLevel,
                options: options,
                onNotice: onFallbackNotice,
                onUnexpectedExit: onUnexpectedExit
            )
        } catch ScreenRecorderError.nativeScreenrecordUnavailable(_, _, let friendlyMessage) {
            let fallbackSession = try await ScrcpyScreenRecordingSession.start(
                scrcpyPath: scrcpyPath,
                adbPath: adbPath,
                serial: serial,
                deviceResolution: deviceResolution,
                options: options,
                nativeErrorSummary: friendlyMessage,
                onUnexpectedExit: onUnexpectedExit
            )
            if fallbackSession.skippedTimeLimitForBuggyVersion {
                onFallbackNotice("设备原生录屏不可用，已切换为 scrcpy 4.0 录屏（请手动停止，建议 brew upgrade scrcpy）")
            } else {
                onFallbackNotice("设备原生录屏不可用，已自动切换为 scrcpy 录屏")
            }
            return fallbackSession
        }
    }
}

public struct LiveAPKMetadataExtractor: APKMetadataExtracting {
    public init() {}

    public func extractMetadata(from apkURL: URL) async -> APKMetadata {
        await APKMetadataParser.extractMetadata(from: apkURL)
    }
}
