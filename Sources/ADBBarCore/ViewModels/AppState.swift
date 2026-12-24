import AppKit
import Foundation
import Observation

public enum ActiveView: Equatable {
    case devices
    case history
    case settings
}

public enum DropTarget: Equatable, Hashable {
    case device(String)
    case allDevices
}

public struct ToastMessage: Identifiable, Equatable {
    public enum Style {
        case info
        case success
        case warning
        case error
    }

    public let id = UUID()
    public let style: Style
    public let text: String
    public let actionTitle: String?
    public let actionURL: URL?

    public init(style: Style, text: String, actionTitle: String? = nil, actionURL: URL? = nil) {
        self.style = style
        self.text = text
        self.actionTitle = actionTitle
        self.actionURL = actionURL
    }
}

@MainActor
@Observable
public final class AppState {
    // MARK: - 领域子 Store / Coordinator

    public let deviceStore: DeviceStore
    public let transferCoordinator: TransferCoordinator
    public let recordingCoordinator: ScreenRecordingCoordinator
    public let toolkitCoordinator: DebugToolkitCoordinator
    public let updateController: UpdateController

    // MARK: - 全局 UI & 拖拽状态

    public var isPanelOpen = false {
        didSet {
            guard oldValue != isPanelOpen else { return }
            syncDevicesViewVisibility()
        }
    }

    public var activeView: ActiveView = .devices {
        didSet {
            guard oldValue != activeView else { return }
            syncDevicesViewVisibility()
            if activeView == .history {
                transferCoordinator.refreshHistoryFileAvailability()
            }
        }
    }

    public var isExternalDragActive = false
    public var draggedFileURLs: [URL] = []
    public var pendingDroppedFiles: [URL] = []
    public var hoveredDropTarget: DropTarget?
    /// 仅记录已加密配置解锁密码的设备序列号，不在可观察状态中保存明文密码。
    public private(set) var configuredPasscodeSerials: Set<String>
    public var editingPasscodeDeviceSerial: String?

    public var toast: ToastMessage?
    public var adbPath: String?
    public var scrcpyPath: String?

    public var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }
            scheduleSettingsSave()
            if oldValue.customAdbPath != settings.customAdbPath || oldValue.customScrcpyPath != settings.customScrcpyPath {
                scheduleBinaryReprobe()
            }
        }
    }

    /// 状态栏拖拽进入时，通知控制器弹出悬浮面板
    @ObservationIgnored
    public var onRequestOpenPanelForDrag: (() -> Void)?

    // MARK: - 转发访问器（保持视图接口简洁一致）

    public var devices: [ADBDevice] { deviceStore.devices }
    public var isRefreshingDevices: Bool { deviceStore.isRefreshingDevices }
    public var adbServerError: String? { deviceStore.adbServerError }
    public var onlineDevices: [ADBDevice] { deviceStore.onlineDevices }

    public var showWirelessBar: Bool {
        get { deviceStore.showWirelessBar }
        set { deviceStore.showWirelessBar = newValue }
    }
    public var wirelessInputAddress: String {
        get { deviceStore.wirelessInputAddress }
        set { deviceStore.wirelessInputAddress = newValue }
    }
    public var isConnectingWireless: Bool { deviceStore.isConnectingWireless }

    /// 无线连接成功过的设备地址，最新在前（只读；写入统一走 rememberWirelessIP/removeWirelessIP/clearWirelessIPHistory）。
    public var wirelessIPHistory: [String] { settings.wirelessIPHistory }
    public var deepLinkHistory: [String] { settings.deepLinkHistory }

    public var expandedToolkitSerial: String? {
        get { toolkitCoordinator.expandedDeviceSerial }
        set { toolkitCoordinator.expandedDeviceSerial = newValue }
    }
    public var selectedToolkitTab: DeviceToolkitTab {
        get { toolkitCoordinator.selectedTab }
        set { toolkitCoordinator.selectedTab = newValue }
    }

    public var deviceTasks: [String: TransferTask] { transferCoordinator.deviceTasks }
    public var activeTaskCount: Int { transferCoordinator.activeTaskCount }
    public var history: [HistoryRecord] { transferCoordinator.history }

    public var deviceRecordings: [String: ScreenRecordingTask] { recordingCoordinator.deviceRecordings }
    public var recordingTickNow: Date { recordingCoordinator.recordingTickNow }
    public var activeRecordingCount: Int { recordingCoordinator.activeRecordingCount }
    public var primaryActiveRecording: ScreenRecordingTask? { recordingCoordinator.primaryActiveRecording }

    public var hasStickyPanelState: Bool {
        activeTaskCount > 0 || !pendingDroppedFiles.isEmpty || isExternalDragActive
    }

    @ObservationIgnored private var dropFrames: [DropTarget: CGRect] = [:]
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var settingsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var binaryReprobeTask: Task<Void, Never>?
    @ObservationIgnored private var binaryResolveInFlight: Task<Void, Never>?
    @ObservationIgnored private let persistSettings: (AppSettings) -> Void
    @ObservationIgnored private let passcodeStore: any UnlockPasscodeStoring

    public init(
        adbClient: any ADBClientProtocol = LiveADBClient(),
        screenRecorder: any ScreenRecorderProtocol = LiveScreenRecorder(),
        metadataExtractor: any APKMetadataExtracting = LiveAPKMetadataExtractor(),
        passcodeStore: any UnlockPasscodeStoring = UnlockPasscodeStore(),
        initialSettings: AppSettings? = nil,
        initialHistory: [HistoryRecord]? = nil,
        resolveInitialBinariesSynchronously: Bool = true,
        persistSettings: @escaping (AppSettings) -> Void = { $0.save() },
        persistHistory: @escaping ([HistoryRecord]) -> Void = { HistoryStore.save($0) }
    ) {
        let loadedSettings = initialSettings ?? AppSettings.load()
        self.settings = loadedSettings
        self.persistSettings = persistSettings
        self.passcodeStore = passcodeStore
        self.configuredPasscodeSerials = passcodeStore.configuredSerials()

        if resolveInitialBinariesSynchronously {
            self.adbPath = BinaryLocator.locateAdb(customPath: loadedSettings.customAdbPath)
            self.scrcpyPath = BinaryLocator.locateScrcpy(customPath: loadedSettings.customScrcpyPath)
        }

        // 先构造临时占位闭包，初始化结束后再由 weak self 绑定
        weak var weakSelf: AppState?

        let devStore = DeviceStore(
            adbClient: adbClient,
            adbPathProvider: { weakSelf?.adbPath },
            scrcpyPathProvider: { weakSelf?.scrcpyPath },
            ensureBinariesResolved: {
                await weakSelf?.resolveBinariesAsync()
            },
            showToast: { style, text, actionTitle, actionURL in
                weakSelf?.showToast(style, text, actionTitle: actionTitle, actionURL: actionURL)
            },
            onWirelessConnected: { address in
                weakSelf?.rememberWirelessIP(address)
            },
            onOnlineSerialsChanged: { onlineSerials in
                weakSelf?.toolkitCoordinator.collapseToolkitIfNeeded(onlineSerials: onlineSerials)
                if let editing = weakSelf?.editingPasscodeDeviceSerial, !onlineSerials.contains(editing) {
                    weakSelf?.editingPasscodeDeviceSerial = nil
                }
            }
        )

        let transCoordinator = TransferCoordinator(
            adbClient: adbClient,
            metadataExtractor: metadataExtractor,
            initialHistory: initialHistory,
            adbPathProvider: { weakSelf?.adbPath },
            settingsProvider: { weakSelf?.settings ?? loadedSettings },
            enableDowngradeOption: {
                weakSelf?.settings.installOptions.allowDowngrade = true
            },
            launchAppAction: { pkg, device in
                weakSelf?.launchApp(packageName: pkg, on: device)
            },
            showToast: { style, text, actionTitle, actionURL in
                weakSelf?.showToast(style, text, actionTitle: actionTitle, actionURL: actionURL)
            },
            persistHistory: persistHistory
        )

        let recCoordinator = ScreenRecordingCoordinator(
            recorder: screenRecorder,
            adbPathProvider: { weakSelf?.adbPath },
            scrcpyPathProvider: { weakSelf?.scrcpyPath },
            settingsProvider: { weakSelf?.settings ?? loadedSettings },
            showToast: { style, text, actionTitle, actionURL in
                weakSelf?.showToast(style, text, actionTitle: actionTitle, actionURL: actionURL)
            }
        )

        let toolCoordinator = DebugToolkitCoordinator(
            adbClient: adbClient,
            adbPathProvider: { weakSelf?.adbPath },
            settingsProvider: { weakSelf?.settings ?? loadedSettings },
            updateDeviceProxy: { proxy, serial in
                weakSelf?.deviceStore.updateDeviceProxy(proxy, for: serial)
            },
            updateDeviceNightMode: { mode, serial in
                weakSelf?.deviceStore.updateDeviceNightMode(mode, for: serial)
            },
            updateDeviceDisplayOverrides: { overrideRes, overrideDensity, serial in
                weakSelf?.deviceStore.updateDeviceDisplayOverrides(
                    overrideResolution: overrideRes,
                    overrideDensity: overrideDensity,
                    for: serial
                )
            },
            takeCleanScreenshotAction: { device in
                weakSelf?.takeCleanScreenshot(for: device)
            },
            onDeepLinkLaunched: { uri in
                weakSelf?.rememberDeepLink(uri)
            },
            showToast: { style, text, actionTitle, actionURL in
                weakSelf?.showToast(style, text, actionTitle: actionTitle, actionURL: actionURL)
            }
        )

        let updController = UpdateController(
            showToast: { style, text, actionTitle, actionURL in
                weakSelf?.showToast(style, text, actionTitle: actionTitle, actionURL: actionURL)
            }
        )

        self.deviceStore = devStore
        self.transferCoordinator = transCoordinator
        self.recordingCoordinator = recCoordinator
        self.toolkitCoordinator = toolCoordinator
        self.updateController = updController
        weakSelf = self
    }

    public func start(startTracker: Bool = true) {
        NotificationService.requestAuthorizationIfPossible()
        deviceStore.start(startTracker: startTracker)
    }

    public func stop() {
        settingsSaveTask?.cancel()
        settingsSaveTask = nil
        persistSettings(settings)

        binaryReprobeTask?.cancel()
        binaryReprobeTask = nil
        binaryResolveInFlight?.cancel()
        binaryResolveInFlight = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil

        deviceStore.stop()
        transferCoordinator.stop()
        recordingCoordinator.stop()
    }

    public func resolveBinariesAsync() async {
        if let inFlight = binaryResolveInFlight {
            await inFlight.value
            return
        }

        let customAdb = settings.customAdbPath
        let customScrcpy = settings.customScrcpyPath

        let task = Task { [weak self] in
            async let resolvedAdb = BinaryLocator.locateAdbAsync(customPath: customAdb)
            async let resolvedScrcpy = BinaryLocator.locateScrcpyAsync(customPath: customScrcpy)
            let (adb, scrcpy) = await (resolvedAdb, resolvedScrcpy)
            guard let self, !Task.isCancelled else { return }
            if self.adbPath != adb { self.adbPath = adb }
            if self.scrcpyPath != scrcpy { self.scrcpyPath = scrcpy }
        }
        binaryResolveInFlight = task
        await task.value
        binaryResolveInFlight = nil
    }

    // MARK: - 拖拽协调

    public func updateDropFrame(_ frame: CGRect, for target: DropTarget) {
        dropFrames[target] = frame
    }

    public func removeDropFrame(for target: DropTarget) {
        dropFrames.removeValue(forKey: target)
    }

    public func handlePanelDragUpdated(urls: [URL], locationInPanel: CGPoint) {
        if !urls.isEmpty && draggedFileURLs != urls {
            draggedFileURLs = urls
        }
        if !isExternalDragActive {
            isExternalDragActive = true
        }
        if activeView != .devices {
            activeView = .devices
        }
        let nextTarget = hitTestDropTarget(at: locationInPanel)
        // WHY: draggingUpdated 约 60Hz 触发，等值跳过赋值可避免鼠标在同一卡片内移动时驱动 SwiftUI 重复 diff。
        if hoveredDropTarget != nextTarget {
            hoveredDropTarget = nextTarget
        }
    }

    public func handlePanelDrop(urls: [URL], locationInPanel: CGPoint) {
        let target = hitTestDropTarget(at: locationInPanel) ?? hoveredDropTarget
        switch target {
        case .device(let serial):
            if let device = devices.first(where: { $0.serial == serial }) {
                handleDeviceDrop(urls: urls, to: device)
                return
            }
        case .allDevices:
            handleAllDevicesDrop(urls: urls)
            return
        case nil:
            break
        }
        handleStatusBarDrop(urls: urls)
    }

    public func handleStatusBarDragEntered(urls: [URL], openDefaultPanel: Bool = true) {
        if draggedFileURLs != urls {
            draggedFileURLs = urls
        }
        if !isExternalDragActive {
            isExternalDragActive = true
        }
        if activeView != .devices {
            activeView = .devices
        }
        if openDefaultPanel {
            onRequestOpenPanelForDrag?()
        }
    }

    public func handleDragExitedCleanup() {
        if isExternalDragActive { isExternalDragActive = false }
        if !draggedFileURLs.isEmpty { draggedFileURLs = [] }
        if hoveredDropTarget != nil { hoveredDropTarget = nil }
    }

    public func handleStatusBarDrop(urls: [URL]) {
        let cleanURLs = normalizeDroppedURLs(urls)
        handleDragExitedCleanup()
        guard !cleanURLs.isEmpty else { return }

        if onlineDevices.count == 1, let single = onlineDevices.first {
            transferCoordinator.startTransfer(urls: cleanURLs, to: single)
        } else if onlineDevices.isEmpty {
            pendingDroppedFiles = cleanURLs
            showToast(.warning, "当前没有可用的在线设备，连接并授权后可直接点击安装")
        } else {
            pendingDroppedFiles = cleanURLs
            showToast(.info, "已识别 \(cleanURLs.count) 个文件，请点击目标设备或「安装到全部」")
        }
    }

    public func handleDeviceDrop(urls: [URL], to device: ADBDevice) {
        let cleanURLs = normalizeDroppedURLs(urls)
        handleDragExitedCleanup()
        guard !cleanURLs.isEmpty else { return }

        guard device.state.isOnline else {
            showToast(.warning, device.state.troubleshootingHint ?? "该设备当前不可用，无法执行操作")
            return
        }

        pendingDroppedFiles = []
        transferCoordinator.startTransfer(urls: cleanURLs, to: device)
    }

    public func handleAllDevicesDrop(urls: [URL]) {
        let cleanURLs = normalizeDroppedURLs(urls)
        handleDragExitedCleanup()
        guard !cleanURLs.isEmpty else { return }

        let targets = onlineDevices
        guard !targets.isEmpty else {
            showToast(.warning, "当前没有在线设备")
            return
        }
        pendingDroppedFiles = []
        transferCoordinator.startBatchTransfer(urls: cleanURLs, to: targets)
    }

    public func applyPendingFiles(to device: ADBDevice) {
        let files = pendingDroppedFiles
        guard !files.isEmpty else { return }
        handleDeviceDrop(urls: files, to: device)
    }

    public func applyPendingFilesToAll() {
        let files = pendingDroppedFiles
        guard !files.isEmpty else { return }
        handleAllDevicesDrop(urls: files)
    }

    public func clearPendingFiles() {
        pendingDroppedFiles = []
    }

    // MARK: - 转发操作方法

    public func refreshDevices(forceDetails: Bool = true) {
        deviceStore.refreshDevices(forceDetails: forceDetails)
    }

    public func pickAndInstallAPK(to device: ADBDevice) {
        transferCoordinator.pickAndInstallAPK(to: device)
    }

    public func startTransfer(urls: [URL], to device: ADBDevice, customOptions: InstallOptions? = nil) {
        transferCoordinator.startTransfer(urls: urls, to: device, customOptions: customOptions)
    }

    public func cancelTask(for serial: String) {
        transferCoordinator.cancelTask(for: serial)
    }

    public func clearTaskBanner(for serial: String) {
        transferCoordinator.clearTaskBanner(for: serial)
    }

    public func performSuggestedAction(_ action: TransferAction, on device: ADBDevice, from task: TransferTask) {
        transferCoordinator.performSuggestedAction(action, on: device, from: task)
    }

    public func clearHistory() {
        transferCoordinator.clearHistory()
    }

    public func isHistoryRecordAvailable(_ record: HistoryRecord) -> Bool {
        transferCoordinator.isHistoryRecordAvailable(record)
    }

    public func takeScreenshot(for device: ADBDevice, cleanStatusBar: Bool? = nil) {
        deviceStore.takeScreenshot(
            for: device,
            saveDirectory: settings.screenshotDirectory,
            copyToClipboard: settings.copyScreenshotToClipboard,
            cleanStatusBar: cleanStatusBar ?? settings.cleanScreenshotByDefault
        )
    }

    public func takeCleanScreenshot(for device: ADBDevice) {
        takeScreenshot(for: device, cleanStatusBar: true)
    }

    public func startScreenRecording(for device: ADBDevice) {
        recordingCoordinator.startScreenRecording(for: device)
    }

    public func stopScreenRecording(for deviceSerial: String) {
        recordingCoordinator.stopScreenRecording(for: deviceSerial)
    }

    public func cancelScreenRecording(for deviceSerial: String) {
        recordingCoordinator.cancelScreenRecording(for: deviceSerial)
    }

    public func clearRecordingBanner(for deviceSerial: String) {
        recordingCoordinator.clearRecordingBanner(for: deviceSerial)
    }

    public func openRecordingFile(_ url: URL) {
        recordingCoordinator.openRecordingFile(url)
    }

    public func copyRecordingFileToClipboard(_ url: URL) {
        recordingCoordinator.copyRecordingFileToClipboard(url)
    }

    public func inspectForegroundActivity(for device: ADBDevice) {
        deviceStore.inspectForegroundActivity(for: device)
    }

    public func launchApp(packageName: String, on device: ADBDevice) {
        deviceStore.launchApp(packageName: packageName, on: device)
    }

    public func launchScrcpy(for device: ADBDevice) {
        deviceStore.launchScrcpy(for: device)
    }

    public func switchUSBToWireless(for device: ADBDevice) {
        deviceStore.switchUSBToWireless(for: device)
    }

    public func connectWirelessManually() {
        deviceStore.connectWirelessManually()
    }

    /// 记录一次成功连接的无线地址（去重、最新在前、限长），写入 AppSettings 自动持久化。
    public func rememberWirelessIP(_ address: String) {
        settings.wirelessIPHistory = AppSettings.appendingWirelessIPHistory(
            settings.wirelessIPHistory,
            address: address
        )
    }

    public func clearWirelessIPHistory() {
        settings.wirelessIPHistory = []
    }

    public func removeWirelessIP(_ address: String) {
        settings.wirelessIPHistory.removeAll { $0 == address }
    }

    public func rememberDeepLink(_ uri: String) {
        settings.deepLinkHistory = AppSettings.appendingDeepLinkHistory(
            settings.deepLinkHistory,
            uri: uri
        )
    }

    public func removeDeepLink(_ uri: String) {
        settings.deepLinkHistory.removeAll { $0 == uri }
    }

    public func clearDeepLinkHistory() {
        settings.deepLinkHistory = []
    }

    public func clearForegroundActivity(for serial: String) {
        deviceStore.clearForegroundActivity(for: serial)
    }

    public func toggleToolkit(for device: ADBDevice) {
        toolkitCoordinator.toggleToolkit(for: device)
    }

    public func openToolkit(for device: ADBDevice, tab: DeviceToolkitTab) {
        toolkitCoordinator.openToolkit(for: device, tab: tab)
    }

    public func toggleNightMode(for device: ADBDevice) {
        toolkitCoordinator.toggleNightMode(for: device)
    }

    public func resetDisplayOverrides(for device: ADBDevice) {
        toolkitCoordinator.resetAllDisplayOverrides(for: device)
    }

    public func forceRestartApp(packageName: String, on device: ADBDevice) {
        toolkitCoordinator.forceRestartApp(packageName: packageName, on: device)
    }

    public func clearAppData(packageName: String, on device: ADBDevice) {
        toolkitCoordinator.clearAppData(packageName: packageName, on: device)
    }

    public func openAppDetails(packageName: String, on device: ADBDevice) {
        toolkitCoordinator.openAppDetails(packageName: packageName, on: device)
    }

    public func simulateBackgroundKill(packageName: String, on device: ADBDevice) {
        toolkitCoordinator.simulateBackgroundKill(packageName: packageName, on: device)
    }

    public func exportInstalledAPK(packageName: String, on device: ADBDevice) {
        toolkitCoordinator.exportInstalledAPK(packageName: packageName, on: device)
    }

    public func clearDeviceProxy(for device: ADBDevice) {
        toolkitCoordinator.clearProxy(for: device)
    }

    public func disconnectWireless(device: ADBDevice) {
        deviceStore.disconnectWireless(device: device)
    }

    public func rebootDevice(_ device: ADBDevice, mode: String? = nil) {
        deviceStore.rebootDevice(device, mode: mode)
    }

    public func openDeviceSettings(_ device: ADBDevice) {
        deviceStore.openDeviceSettings(device)
    }

    public func openDeveloperOptions(_ device: ADBDevice) {
        deviceStore.openDeveloperOptions(device)
    }

    public func hasUnlockPasscode(for serial: String) -> Bool {
        configuredPasscodeSerials.contains(serial)
    }

    public func beginEditingUnlockPasscode(for device: ADBDevice) {
        editingPasscodeDeviceSerial = device.serial
    }

    public func cancelEditingUnlockPasscode() {
        editingPasscodeDeviceSerial = nil
    }

    @discardableResult
    public func saveUnlockPasscode(_ passcode: String, for device: ADBDevice) -> Bool {
        do {
            try passcodeStore.setPasscode(passcode, for: device.serial)
            configuredPasscodeSerials = passcodeStore.configuredSerials()
            editingPasscodeDeviceSerial = nil
            showToast(.success, "已加密保存 \(device.displayName) 的解锁密码")
            return true
        } catch {
            showToast(.warning, error.localizedDescription)
            return false
        }
    }

    public func removeUnlockPasscode(for serial: String, deviceName: String? = nil) {
        do {
            try passcodeStore.removePasscode(for: serial)
            configuredPasscodeSerials = passcodeStore.configuredSerials()
            if editingPasscodeDeviceSerial == serial {
                editingPasscodeDeviceSerial = nil
            }
            let target = deviceName ?? serial
            showToast(.info, "已清除 \(target) 的解锁密码")
        } catch {
            showToast(.error, "清除解锁密码失败：\(error.localizedDescription)")
        }
    }

    public func clearAllUnlockPasscodes() {
        do {
            try passcodeStore.removeAllPasscodes()
            configuredPasscodeSerials = []
            editingPasscodeDeviceSerial = nil
            showToast(.info, "已清空全部本地加密解锁密码")
        } catch {
            showToast(.error, "清空解锁密码失败：\(error.localizedDescription)")
        }
    }

    public func wakeAndUnlockDevice(_ device: ADBDevice) {
        let passcode = passcodeStore.passcode(for: device.serial)
        deviceStore.wakeAndUnlockDevice(device, passcode: passcode)
    }

    public func sleepDeviceScreen(_ device: ADBDevice) {
        deviceStore.sleepDeviceScreen(device)
    }

    public func restartADBServer() {
        deviceStore.restartADBServer()
    }

    public func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(.success, "已复制\(label)：\(text)")
    }

    public func showToast(_ style: ToastMessage.Style, _ text: String, actionTitle: String? = nil, actionURL: URL? = nil) {
        toastDismissTask?.cancel()
        let msg = ToastMessage(style: style, text: text, actionTitle: actionTitle, actionURL: actionURL)
        toast = msg
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self?.toast?.id == msg.id {
                    self?.toast = nil
                }
            }
        }
    }

    // MARK: - 私有辅助

    private func syncDevicesViewVisibility() {
        deviceStore.setDevicesViewVisible(isPanelOpen && activeView == .devices)
    }

    private func scheduleSettingsSave() {
        settingsSaveTask?.cancel()
        let snapshot = settings
        let saver = persistSettings
        settingsSaveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            saver(snapshot)
        }
    }

    private func scheduleBinaryReprobe() {
        binaryReprobeTask?.cancel()
        binaryReprobeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            BinaryLocator.invalidateCache()
            await self?.resolveBinariesAsync()
        }
    }

    private func hitTestDropTarget(at point: CGPoint) -> DropTarget? {
        if let allFrame = dropFrames[.allDevices], allFrame.contains(point) {
            return .allDevices
        }
        for (target, frame) in dropFrames where target != .allDevices {
            if frame.contains(point) {
                return target
            }
        }
        return nil
    }

    private func normalizeDroppedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls
            .filter { $0.isFileURL }
            .map { $0.standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .filter { seen.insert($0.path).inserted }
    }
}
