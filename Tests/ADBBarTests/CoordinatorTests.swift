import Foundation
import Observation
import XCTest
@testable import ADBBarCore

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.withLock { _value }
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            _value += 1
            return _value
        }
    }
}

private final class MockADBClient: ADBClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var installHandler: (@Sendable (String, URL, InstallOptions) -> ProcessResult)?
    var uninstallHandler: (@Sendable (String, String) -> ProcessResult)?

    private(set) var installedSerials: [String] = []
    private(set) var uninstalledPackages: [String] = []
    private(set) var lastSetProxy: (host: String, port: Int)?
    private(set) var clearProxyCallCount = 0
    private(set) var launchedDeepLinks: [String] = []
    private(set) var sentTexts: [(text: String, pressEnter: Bool)] = []
    private(set) var forceRestartedPackages: [String] = []
    private(set) var clearedDataPackages: [String] = []
    private(set) var openedDetailsPackages: [String] = []
    private(set) var bgKilledPackages: [String] = []
    private(set) var extractedAPKPackages: [String] = []
    private(set) var lastScreenshotCleanFlag: Bool?
    private(set) var openDeveloperOptionsCallCount = 0
    private(set) var lastNightMode: DeviceNightMode?
    private(set) var lastSetResolution: (width: Int, height: Int)?
    private(set) var resetResolutionCallCount = 0
    private(set) var lastSetDensity: Int?
    private(set) var resetDensityCallCount = 0
    private(set) var resetDisplayOverridesCallCount = 0
    private(set) var lastWakePasscodes: [String: String?] = [:]
    var fetchScreenStateOverride: (@Sendable (String) -> DeviceScreenState)?
    var listDevicesHandler: (@Sendable () -> [ADBDevice])?

    func listDevices(adbPath: String) async throws -> [ADBDevice] {
        if let handler = lock.withLock({ listDevicesHandler }) {
            return handler()
        }
        return []
    }
    func fetchDeviceDetails(adbPath: String, serial: String) async throws -> DeviceDetailsPayload {
        DeviceDetailsPayload(
            manufacturer: "Mock",
            model: "Phone",
            androidVersion: "14",
            apiLevel: "34",
            batteryLevel: 80,
            isCharging: false,
            resolution: "1080x2400",
            ipAddress: nil,
            isScreenOn: true,
            isKeyguardLocked: false
        )
    }
    func fetchScreenState(adbPath: String, serial: String) async throws -> DeviceScreenState {
        if let override = lock.withLock({ fetchScreenStateOverride }) {
            return override(serial)
        }
        return DeviceScreenState(isScreenOn: true, isKeyguardLocked: false)
    }

    func installAPK(
        adbPath: String,
        serial: String,
        apkURL: URL,
        options: InstallOptions,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        lock.withLock {
            installedSerials.append(serial)
        }
        onProgressLine("Performing Streamed Install")
        if let handler = lock.withLock({ installHandler }) {
            return handler(serial, apkURL, options)
        }
        return ProcessResult(terminationStatus: 0, stdout: "Success", stderr: "", stdoutData: Data())
    }

    func pushFile(
        adbPath: String,
        serial: String,
        fileURL: URL,
        destination: String,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        ProcessResult(terminationStatus: 0, stdout: "1 file pushed", stderr: "", stdoutData: Data())
    }

    func uninstallPackage(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        lock.withLock {
            uninstalledPackages.append(packageName)
        }
        if let handler = lock.withLock({ uninstallHandler }) {
            return handler(serial, packageName)
        }
        return ProcessResult(terminationStatus: 0, stdout: "Success", stderr: "", stdoutData: Data())
    }

    func launchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        ProcessResult(terminationStatus: 0, stdout: "Starting", stderr: "", stdoutData: Data())
    }

    func takeScreenshot(
        adbPath: String,
        serial: String,
        deviceName: String,
        saveDirectory: String,
        copyToClipboard: Bool,
        cleanStatusBar: Bool
    ) async throws -> URL {
        lock.withLock { lastScreenshotCleanFlag = cleanStatusBar }
        return URL(fileURLWithPath: "/tmp/mock.png")
    }

    func getForegroundActivity(adbPath: String, serial: String) async throws -> String { "com.mock/.MainActivity" }
    func enableWirelessDebugging(adbPath: String, serial: String, ipAddress: String, port: Int) async throws -> String { "127.0.0.1:5555" }
    func connectWireless(adbPath: String, address: String) async throws -> String { address }
    func disconnectWireless(adbPath: String, serial: String) async throws {}
    func launchScrcpy(adbPath: String?, scrcpyPath: String, serial: String, deviceName: String) throws {}
    func reboot(adbPath: String, serial: String, mode: String?) async throws {}
    func openDeviceSettings(adbPath: String, serial: String) async throws {}
    func openDeveloperOptions(adbPath: String, serial: String) async throws {
        lock.withLock { openDeveloperOptionsCallCount += 1 }
    }
    func wakeAndUnlock(adbPath: String, serial: String, passcode: String?) async throws {
        lock.withLock { lastWakePasscodes[serial] = passcode }
    }
    func sleepScreen(adbPath: String, serial: String) async throws {}
    func restartServer(adbPath: String) async throws {}

    func forceStopAndRelaunchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        lock.withLock { forceRestartedPackages.append(packageName) }
        return ProcessResult(terminationStatus: 0, stdout: "Starting", stderr: "", stdoutData: Data())
    }

    func clearAppData(adbPath: String, serial: String, packageName: String) async throws {
        lock.withLock { clearedDataPackages.append(packageName) }
    }

    func openAppDetailsSettings(adbPath: String, serial: String, packageName: String) async throws {
        lock.withLock { openedDetailsPackages.append(packageName) }
    }

    func simulateBackgroundProcessKill(adbPath: String, serial: String, packageName: String) async throws {
        lock.withLock { bgKilledPackages.append(packageName) }
    }

    func extractInstalledAPK(adbPath: String, serial: String, packageName: String, saveDirectory: String) async throws -> ExportedAPKResult {
        lock.withLock { extractedAPKPackages.append(packageName) }
        return ExportedAPKResult(
            packageName: packageName,
            savedURL: URL(fileURLWithPath: "/tmp/\(packageName).apk"),
            fileCount: 1,
            isSplitArchive: false
        )
    }

    func setHTTPProxy(adbPath: String, serial: String, host: String, port: Int) async throws -> String {
        lock.withLock { lastSetProxy = (host, port) }
        return "\(host):\(port)"
    }

    func clearHTTPProxy(adbPath: String, serial: String) async throws {
        lock.withLock { clearProxyCallCount += 1 }
    }

    func openDeepLink(adbPath: String, serial: String, uri: String) async throws -> DeepLinkLaunchResult {
        lock.withLock { launchedDeepLinks.append(uri) }
        return DeepLinkLaunchResult(
            uri: uri,
            activity: "com.mock.app/.SchemeActivity",
            totalTimeMs: 186,
            rawOutput: "Status: ok\nActivity: com.mock.app/.SchemeActivity\nTotalTime: 186"
        )
    }

    func inputText(adbPath: String, serial: String, text: String, pressEnter: Bool) async throws {
        lock.withLock { sentTexts.append((text, pressEnter)) }
    }

    func sendKeyEvent(adbPath: String, serial: String, keyCode: Int) async throws {}

    func setNightMode(adbPath: String, serial: String, mode: DeviceNightMode) async throws {
        lock.withLock { lastNightMode = mode }
    }

    func setDisplayResolution(adbPath: String, serial: String, width: Int, height: Int) async throws -> String {
        lock.withLock { lastSetResolution = (width, height) }
        return "\(width)x\(height)"
    }

    func resetDisplayResolution(adbPath: String, serial: String) async throws {
        lock.withLock { resetResolutionCallCount += 1 }
    }

    func setDisplayDensity(adbPath: String, serial: String, densityDpi: Int) async throws -> Int {
        lock.withLock { lastSetDensity = densityDpi }
        return densityDpi
    }

    func resetDisplayDensity(adbPath: String, serial: String) async throws {
        lock.withLock { resetDensityCallCount += 1 }
    }

    func resetDisplayOverrides(adbPath: String, serial: String) async throws {
        lock.withLock { resetDisplayOverridesCallCount += 1 }
    }
}

private final class MockAPKMetadataExtractor: APKMetadataExtracting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var extractCallCount = 0
    let metadata: APKMetadata

    init(metadata: APKMetadata = APKMetadata(packageName: "com.mock.app", versionName: "1.0.0")) {
        self.metadata = metadata
    }

    func extractMetadata(from apkURL: URL) async -> APKMetadata {
        lock.withLock { extractCallCount += 1 }
        return metadata
    }
}

private final class MockRecordingSession: ScreenRecordingSessionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var stopAndPullCalled = false
    private(set) var finishNaturalCalled = false
    private(set) var cleanupOnlyCalled = false
    private(set) var cancelCalled = false
    private(set) var terminateAppExitCalled = false

    let outputURL: URL
    let fileSize: Int64

    init(outputURL: URL = URL(fileURLWithPath: "/tmp/mock_rec.mp4"), fileSize: Int64 = 123_456) {
        self.outputURL = outputURL
        self.fileSize = fileSize
    }

    func stopAndPull(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        lock.withLock { stopAndPullCalled = true }
        onPulling()
        return (outputURL, fileSize)
    }

    func finishAfterNaturalExit(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        lock.withLock { finishNaturalCalled = true }
        onPulling()
        return (outputURL, fileSize)
    }

    func cancel() async {
        lock.withLock { cancelCalled = true }
    }

    func cleanupRemoteOnly() async {
        lock.withLock { cleanupOnlyCalled = true }
    }

    func terminateImmediatelyForAppExit() {
        lock.withLock { terminateAppExitCalled = true }
    }
}

private final class MockScreenRecorder: ScreenRecorderProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var lastOnUnexpectedExit: (@Sendable (Int32, String) -> Void)?
    let session: MockRecordingSession

    init(session: MockRecordingSession = MockRecordingSession()) {
        self.session = session
    }

    func startSession(
        adbPath: String,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> any ScreenRecordingSessionProtocol {
        lock.withLock {
            lastOnUnexpectedExit = onUnexpectedExit
        }
        return session
    }

    func triggerUnexpectedExit(code: Int32, output: String) {
        let cb = lock.withLock { lastOnUnexpectedExit }
        cb?(code, output)
    }
}

@MainActor
final class CoordinatorTests: XCTestCase {
    private func makeTestAppState(
        adbClient: MockADBClient = MockADBClient(),
        recorder: MockScreenRecorder = MockScreenRecorder(),
        extractor: MockAPKMetadataExtractor = MockAPKMetadataExtractor(),
        passcodeStore: any UnlockPasscodeStoring = InMemoryPasscodeStore()
    ) -> AppState {
        let state = AppState(
            adbClient: adbClient,
            screenRecorder: recorder,
            metadataExtractor: extractor,
            passcodeStore: passcodeStore,
            initialSettings: AppSettings(enableNotifications: false),
            initialHistory: [],
            resolveInitialBinariesSynchronously: false,
            persistSettings: { _ in },
            persistHistory: { _ in }
        )
        state.adbPath = "/usr/bin/true"
        return state
    }

    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testBatchTransferExtractsAPKMetadataOnlyOnce() async {
        let adbClient = MockADBClient()
        let extractor = MockAPKMetadataExtractor()
        let state = makeTestAppState(adbClient: adbClient, extractor: extractor)
        defer { state.stop() }

        let d1 = ADBDevice(serial: "dev-1", state: .device, model: "One")
        let d2 = ADBDevice(serial: "dev-2", state: .device, model: "Two")
        let d3 = ADBDevice(serial: "dev-3", state: .device, model: "Three")
        state.deviceStore.devices = [d1, d2, d3]

        let apkURL = URL(fileURLWithPath: "/tmp/batch-demo.apk")
        state.transferCoordinator.startBatchTransfer(urls: [apkURL], to: [d1, d2, d3])

        await waitUntil {
            state.deviceTasks.count == 3 && state.deviceTasks.values.allSatisfy { !$0.isRunning }
        }

        XCTAssertEqual(extractor.extractCallCount, 1)
        XCTAssertEqual(Set(adbClient.installedSerials), Set(["dev-1", "dev-2", "dev-3"]))
        for dev in [d1, d2, d3] {
            if case .succeeded(_, _, let pkg) = state.deviceTasks[dev.serial]?.phase {
                XCTAssertEqual(pkg, "com.mock.app")
            } else {
                XCTFail("设备 \(dev.serial) 未成功完成安装")
            }
        }
    }

    func testTransferSignatureConflictUninstallAndRetryFlow() async {
        let adbClient = MockADBClient()
        let attemptCounter = AtomicCounter()
        adbClient.installHandler = { _, _, _ in
            let current = attemptCounter.increment()
            if current == 1 {
                return ProcessResult(
                    terminationStatus: 1,
                    stdout: "",
                    stderr: "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Package com.conflict.demo signatures do not match]",
                    stdoutData: Data()
                )
            }
            return ProcessResult(terminationStatus: 0, stdout: "Success", stderr: "", stdoutData: Data())
        }

        let extractor = MockAPKMetadataExtractor(metadata: APKMetadata(packageName: "com.conflict.demo", versionName: "2.0"))
        let state = makeTestAppState(adbClient: adbClient, extractor: extractor)
        defer { state.stop() }

        let dev = ADBDevice(serial: "usb-1", state: .device, model: "Pixel")
        state.deviceStore.devices = [dev]
        let apkURL = URL(fileURLWithPath: "/tmp/conflict.apk")

        state.startTransfer(urls: [apkURL], to: dev)
        await waitUntil {
            if case .failed = state.deviceTasks[dev.serial]?.phase { return true }
            return false
        }

        guard let failedTask = state.deviceTasks[dev.serial],
              case .failed(_, _, let action) = failedTask.phase else {
            XCTFail("首次安装应当进入 failed 状态")
            return
        }
        XCTAssertEqual(action, .uninstallAndRetry(packageName: "com.conflict.demo"))

        state.performSuggestedAction(action!, on: dev, from: failedTask)
        await waitUntil {
            if case .succeeded = state.deviceTasks[dev.serial]?.phase { return true }
            return false
        }

        XCTAssertEqual(adbClient.uninstalledPackages, ["com.conflict.demo"])
        XCTAssertEqual(state.history.count, 2)
        XCTAssertTrue(state.history.first?.succeeded == true)
    }

    func testScreenRecordingFullLifecycleStopAndPull() async {
        let session = MockRecordingSession(outputURL: URL(fileURLWithPath: "/tmp/final.mp4"), fileSize: 4096)
        let recorder = MockScreenRecorder(session: session)
        let state = makeTestAppState(recorder: recorder)
        defer { state.stop() }

        let dev = ADBDevice(serial: "rec-1", state: .device, model: "Nexus", apiLevel: "34", resolution: "1080x2400")
        state.startScreenRecording(for: dev)

        await waitUntil {
            state.deviceRecordings[dev.serial]?.isRecording == true
        }
        XCTAssertEqual(state.activeRecordingCount, 1)

        state.stopScreenRecording(for: dev.serial)
        await waitUntil {
            if case .completed = state.deviceRecordings[dev.serial]?.phase { return true }
            return false
        }

        XCTAssertTrue(session.stopAndPullCalled)
        XCTAssertEqual(state.activeRecordingCount, 0)
        if case .completed(let url, _, let size) = state.deviceRecordings[dev.serial]?.phase {
            XCTAssertEqual(url.path, "/tmp/final.mp4")
            XCTAssertEqual(size, 4096)
        } else {
            XCTFail("录屏停止后应处于 completed 状态")
        }
    }

    func testScreenRecordingNaturalTimeLimitAutoSaves() async {
        let session = MockRecordingSession(outputURL: URL(fileURLWithPath: "/tmp/auto.mp4"), fileSize: 2048)
        let recorder = MockScreenRecorder(session: session)
        let state = makeTestAppState(recorder: recorder)
        defer { state.stop() }

        let dev = ADBDevice(serial: "rec-2", state: .device, model: "OnePlus", apiLevel: "33")
        state.startScreenRecording(for: dev)
        await waitUntil { state.deviceRecordings[dev.serial]?.isRecording == true }

        recorder.triggerUnexpectedExit(code: 0, output: "")
        await waitUntil {
            if case .completed = state.deviceRecordings[dev.serial]?.phase { return true }
            return false
        }

        XCTAssertTrue(session.finishNaturalCalled)
        XCTAssertFalse(session.cleanupOnlyCalled)
    }

    func testScreenRecordingUnexpectedErrorCleansUpRemote() async {
        let session = MockRecordingSession()
        let recorder = MockScreenRecorder(session: session)
        let state = makeTestAppState(recorder: recorder)
        defer { state.stop() }

        let dev = ADBDevice(serial: "rec-3", state: .device, model: "Mi", apiLevel: "33")
        state.startScreenRecording(for: dev)
        await waitUntil { state.deviceRecordings[dev.serial]?.isRecording == true }

        recorder.triggerUnexpectedExit(code: 1, output: "ERROR: unable to get output buffers")
        await waitUntil {
            if case .failed = state.deviceRecordings[dev.serial]?.phase { return true }
            return false
        }

        await waitUntil { session.cleanupOnlyCalled }
        if case .failed(let msg, _) = state.deviceRecordings[dev.serial]?.phase {
            XCTAssertTrue(msg.contains("编码器"))
        } else {
            XCTFail("异常退出应进入 failed 状态")
        }
    }

    func testBinaryLocatorNegativeCacheAndInvalidation() {
        BinaryLocator.invalidateCache()
        let missingName = "__adbbar_missing_binary__"
        BinaryLocator.setCachedNotFoundForTesting(name: missingName)
        XCTAssertTrue(BinaryLocator.hasCachedEntryForTesting(name: missingName))

        BinaryLocator.invalidateCache()
        XCTAssertFalse(BinaryLocator.hasCachedEntryForTesting(name: missingName))
    }

    func testProcessRunnerBinaryModeAndTimeout() async throws {
        // 1. decodeText: false 应返回原始 stdoutData 而跳过 UTF-8 文本解码
        let binaryResult = try await ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "printf '\\211PNG\\r\\n\\032\\n'"],
            timeout: 5,
            decodeText: false
        )
        XCTAssertTrue(binaryResult.isSuccess)
        XCTAssertEqual(binaryResult.stdout, "")
        XCTAssertTrue(binaryResult.stdoutData.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))

        // 2. 超时进程应及时中止并抛出 ProcessRunnerError.timedOut
        do {
            _ = try await ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["5"],
                timeout: 0.25
            )
            XCTFail("预期超时但命令正常返回")
        } catch let error as ProcessRunnerError {
            if case .timedOut = error {
                // expected
            } else {
                XCTFail("预期 timedOut 错误，实际为 \(error)")
            }
        }
    }

    func testHoveredDropTargetDeduplication() {
        let state = makeTestAppState()
        defer { state.stop() }

        let targetFrame = CGRect(x: 10, y: 10, width: 200, height: 80)
        state.updateDropFrame(targetFrame, for: .device("dev-1"))

        let fileURL = URL(fileURLWithPath: "/tmp/demo.apk")
        state.handlePanelDragUpdated(urls: [fileURL], locationInPanel: CGPoint(x: 50, y: 40))
        XCTAssertEqual(state.hoveredDropTarget, .device("dev-1"))

        let changeCounter = AtomicCounter()
        withObservationTracking {
            _ = state.hoveredDropTarget
        } onChange: {
            changeCounter.increment()
        }

        // 在同一目标区域内继续移动鼠标不应再次触发 hoveredDropTarget 变更通知
        state.handlePanelDragUpdated(urls: [fileURL], locationInPanel: CGPoint(x: 80, y: 50))
        XCTAssertEqual(changeCounter.value, 0)

        // 离开目标区域时应正常触发变更
        state.handlePanelDragUpdated(urls: [fileURL], locationInPanel: CGPoint(x: 300, y: 300))
        XCTAssertEqual(changeCounter.value, 1)
        XCTAssertNil(state.hoveredDropTarget)
    }

    func testToolkitProxyEnableAndClearSyncsDeviceState() async {
        let adbClient = MockADBClient()
        let state = makeTestAppState(adbClient: adbClient)
        defer { state.stop() }

        let dev = ADBDevice(serial: "proxy-1", state: .device, model: "Mi", ipAddress: "192.168.31.25")
        state.deviceStore.devices = [dev]

        state.toolkitCoordinator.enableProxy(for: dev, host: "192.168.31.136", port: "8888")
        await waitUntil { state.deviceStore.devices.first?.httpProxy == "192.168.31.136:8888" }
        XCTAssertEqual(adbClient.lastSetProxy?.host, "192.168.31.136")
        XCTAssertEqual(adbClient.lastSetProxy?.port, 8888)

        state.clearDeviceProxy(for: state.deviceStore.devices[0])
        await waitUntil { state.deviceStore.devices.first?.httpProxy == nil }
        XCTAssertEqual(adbClient.clearProxyCallCount, 1)
    }

    func testToolkitDeepLinkRecordsHistoryAndTiming() async {
        let adbClient = MockADBClient()
        let state = makeTestAppState(adbClient: adbClient)
        defer { state.stop() }

        let dev = ADBDevice(serial: "dl-1", state: .device, model: "Pixel")
        state.deviceStore.devices = [dev]

        state.toolkitCoordinator.openDeepLink(for: dev, uri: "myapp://detail?id=42&from=push")
        await waitUntil { state.toolkitCoordinator.lastDeepLinkResults["dl-1"] != nil }

        XCTAssertEqual(adbClient.launchedDeepLinks, ["myapp://detail?id=42&from=push"])
        XCTAssertEqual(state.deepLinkHistory, ["myapp://detail?id=42&from=push"])
        XCTAssertEqual(state.toolkitCoordinator.lastDeepLinkResults["dl-1"]?.totalTimeMs, 186)
        XCTAssertEqual(state.toolkitCoordinator.lastDeepLinkResults["dl-1"]?.activity, "com.mock.app/.SchemeActivity")
    }

    func testToolkitForegroundAppActions() async {
        let adbClient = MockADBClient()
        let state = makeTestAppState(adbClient: adbClient)
        defer { state.stop() }

        let dev = ADBDevice(serial: "fg-1", state: .device, model: "OnePlus", foregroundActivity: "com.demo.app/.MainActivity")
        state.deviceStore.devices = [dev]
        guard let pkg = dev.foregroundPackageName else {
            XCTFail("应提取出前台包名")
            return
        }

        state.forceRestartApp(packageName: pkg, on: dev)
        state.clearAppData(packageName: pkg, on: dev)
        state.openAppDetails(packageName: pkg, on: dev)
        state.simulateBackgroundKill(packageName: pkg, on: dev)
        state.exportInstalledAPK(packageName: pkg, on: dev)

        await waitUntil {
            adbClient.forceRestartedPackages.count == 1 &&
            adbClient.clearedDataPackages.count == 1 &&
            adbClient.openedDetailsPackages.count == 1 &&
            adbClient.bgKilledPackages.count == 1 &&
            adbClient.extractedAPKPackages.count == 1
        }

        XCTAssertEqual(adbClient.forceRestartedPackages, ["com.demo.app"])
        XCTAssertEqual(adbClient.clearedDataPackages, ["com.demo.app"])
        XCTAssertEqual(adbClient.openedDetailsPackages, ["com.demo.app"])
        XCTAssertEqual(adbClient.bgKilledPackages, ["com.demo.app"])
        XCTAssertEqual(adbClient.extractedAPKPackages, ["com.demo.app"])
    }

    func testDisplayMetricsNightModeCleanScreenshotAndDeveloperOptions() async {
        let adbClient = MockADBClient()
        let state = makeTestAppState(adbClient: adbClient)
        defer { state.stop() }

        let dev = ADBDevice(
            serial: "disp-1",
            state: .device,
            model: "Xiaomi",
            resolution: "1080x2400",
            physicalResolution: "1080x2400",
            physicalDensity: 440,
            nightMode: .no
        )
        state.deviceStore.devices = [dev]

        // 1. 深色模式切换
        state.toggleNightMode(for: dev)
        await waitUntil { state.deviceStore.devices.first?.nightMode == .yes }
        XCTAssertEqual(adbClient.lastNightMode, .yes)

        // 2. 分辨率 & 最小宽度设置与一键重置
        state.toolkitCoordinator.applyResolution(for: state.deviceStore.devices[0], widthText: "1080", heightText: "1920")
        await waitUntil { state.deviceStore.devices.first?.overrideResolution == "1080x1920" }
        XCTAssertEqual(adbClient.lastSetResolution?.width, 1080)
        XCTAssertEqual(adbClient.lastSetResolution?.height, 1920)
        XCTAssertEqual(state.deviceStore.devices.first?.resolution, "1080x1920")

        state.toolkitCoordinator.applySmallestWidth(for: state.deviceStore.devices[0], swText: "360")
        await waitUntil { state.deviceStore.devices.first?.overrideDensity == 480 }
        XCTAssertEqual(adbClient.lastSetDensity, 480)
        XCTAssertTrue(state.deviceStore.devices.first?.hasDisplayOverride == true)

        state.resetDisplayOverrides(for: state.deviceStore.devices[0])
        await waitUntil { state.deviceStore.devices.first?.hasDisplayOverride == false }
        XCTAssertEqual(adbClient.resetDisplayOverridesCallCount, 1)
        XCTAssertEqual(state.deviceStore.devices.first?.resolution, "1080x2400")

        // 3. 纯净截图与开发者选项
        state.takeCleanScreenshot(for: state.deviceStore.devices[0])
        state.openDeveloperOptions(state.deviceStore.devices[0])
        await waitUntil {
            adbClient.lastScreenshotCleanFlag == true && adbClient.openDeveloperOptionsCallCount == 1
        }
        XCTAssertEqual(adbClient.lastScreenshotCleanFlag, true)
        XCTAssertEqual(adbClient.openDeveloperOptionsCallCount, 1)
    }

    func testPerDeviceUnlockPasscodeIsolationAndNoPlaintextToast() async {
        let adbClient = MockADBClient()
        let store = InMemoryPasscodeStore()
        let state = makeTestAppState(adbClient: adbClient, passcodeStore: store)
        defer { state.stop() }

        let devA = ADBDevice(serial: "dev-a", state: .device, model: "PhoneA", isScreenOn: false, isKeyguardLocked: true)
        let devB = ADBDevice(serial: "dev-b", state: .device, model: "PhoneB", isScreenOn: false, isKeyguardLocked: true)
        state.deviceStore.devices = [devA, devB]

        let secret = "739154"
        XCTAssertTrue(state.saveUnlockPasscode(secret, for: devA))
        XCTAssertTrue(state.hasUnlockPasscode(for: "dev-a"))
        XCTAssertFalse(state.hasUnlockPasscode(for: "dev-b"))
        XCTAssertFalse(state.toast?.text.contains(secret) ?? false)

        // devA 应带上密码，devB 未配置密码应传 nil（A3 隔离）
        state.wakeAndUnlockDevice(devA)
        state.wakeAndUnlockDevice(devB)
        await waitUntil {
            adbClient.lastWakePasscodes.keys.contains("dev-a") &&
            adbClient.lastWakePasscodes.keys.contains("dev-b")
        }
        XCTAssertEqual(adbClient.lastWakePasscodes["dev-a"] ?? nil, secret)
        XCTAssertNil(adbClient.lastWakePasscodes["dev-b"] ?? nil)
        XCTAssertFalse(state.toast?.text.contains(secret) ?? false)

        // 移除密码后不再传入
        state.removeUnlockPasscode(for: "dev-a", deviceName: devA.displayName)
        XCTAssertFalse(state.hasUnlockPasscode(for: "dev-a"))
        state.wakeAndUnlockDevice(devA)
        await waitUntil {
            (adbClient.lastWakePasscodes["dev-a"] ?? "sentinel") == nil
        }
        XCTAssertNil(adbClient.lastWakePasscodes["dev-a"] ?? nil)
    }

    func testReviewRegressionsProxySplitSwitchDeviceAndOfflineCollapse() async {
        let adbClient = MockADBClient()
        let state = makeTestAppState(adbClient: adbClient)
        defer { state.stop() }

        let devA = ADBDevice(
            serial: "reg-a",
            state: .device,
            model: "A",
            resolution: "1080x2400",
            physicalResolution: "1080x2400",
            physicalDensity: 440
        )
        let devB = ADBDevice(serial: "reg-b", state: .device, model: "B")
        state.deviceStore.devices = [devA, devB]

        // 1. 代理 host 含 host:port 自动拆分避免双冒号
        state.toolkitCoordinator.enableProxy(for: devA, host: "192.168.31.136:9090", port: nil)
        await waitUntil { state.deviceStore.devices.first?.httpProxy == "192.168.31.136:9090" }
        XCTAssertEqual(adbClient.lastSetProxy?.host, "192.168.31.136")
        XCTAssertEqual(adbClient.lastSetProxy?.port, 9090)

        // 2. 切换至暂无分辨率详情的设备 B 时应清空旧输入
        state.openToolkit(for: devA, tab: .display)
        XCTAssertEqual(state.toolkitCoordinator.resolutionWidthInput, "1080")
        XCTAssertEqual(state.toolkitCoordinator.smallestWidthInput, "392")
        state.openToolkit(for: devB, tab: .display)
        XCTAssertEqual(state.toolkitCoordinator.resolutionWidthInput, "")
        XCTAssertEqual(state.toolkitCoordinator.resolutionHeightInput, "")
        XCTAssertEqual(state.toolkitCoordinator.smallestWidthInput, "")

        // 3. 设备离线刷新后自动收起展开的抽屉和密码编辑条
        state.beginEditingUnlockPasscode(for: devB)
        XCTAssertEqual(state.expandedToolkitSerial, "reg-b")
        XCTAssertEqual(state.editingPasscodeDeviceSerial, "reg-b")

        adbClient.listDevicesHandler = { [devA] }
        state.refreshDevices(forceDetails: false)
        await waitUntil {
            state.expandedToolkitSerial == nil && state.editingPasscodeDeviceSerial == nil
        }
        XCTAssertNil(state.expandedToolkitSerial)
        XCTAssertNil(state.editingPasscodeDeviceSerial)
    }
}

private final class InMemoryPasscodeStore: UnlockPasscodeStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func passcode(for serial: String) -> String? {
        lock.withLock { storage[serial] }
    }

    func configuredSerials() -> Set<String> {
        lock.withLock { Set(storage.keys) }
    }

    func setPasscode(_ passcode: String, for serial: String) throws {
        let valid = try UnlockPasscodeStore.validatePasscode(passcode)
        lock.withLock { storage[serial] = valid }
    }

    func removePasscode(for serial: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: serial) }
    }

    func removeAllPasscodes() throws {
        lock.withLock { storage.removeAll() }
    }
}
