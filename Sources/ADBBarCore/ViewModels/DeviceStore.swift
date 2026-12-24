import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class DeviceStore {
    public var devices: [ADBDevice] = []
    public var isRefreshingDevices = false
    public var adbServerError: String?

    public var showWirelessBar = false
    public var wirelessInputAddress = ""
    public var isConnectingWireless = false

    public var onlineDevices: [ADBDevice] {
        devices.filter { $0.state.isOnline }
    }

    private let adbClient: any ADBClientProtocol
    private let adbPathProvider: () -> String?
    private let scrcpyPathProvider: () -> String?
    private let ensureBinariesResolved: () async -> Void
    private let showToast: (ToastMessage.Style, String, String?, URL?) -> Void
    /// 无线连接成功过的设备地址回调，用于记录历史 IP（由 AppState 注入持久化）。
    private let onWirelessConnected: (String) -> Void
    /// 在线设备集合变化回调，用于收起已离线设备的内联抽屉或密码编辑条。
    private let onOnlineSerialsChanged: (Set<String>) -> Void

    private var tracker: ADBTracker?
    private var refreshTask: Task<Void, Never>?
    private var screenStateTask: Task<Void, Never>?
    private var periodicTimer: Timer?
    private var screenStateTimer: Timer?
    private var detailCache: [String: DeviceDetailsPayload] = [:]
    private var lastDetailFetchAt: [String: Date] = [:]
    private var screenshotInFlightSerials: Set<String> = []
    private var isDevicesViewVisible = false

    public init(
        adbClient: any ADBClientProtocol,
        adbPathProvider: @escaping () -> String?,
        scrcpyPathProvider: @escaping () -> String?,
        ensureBinariesResolved: @escaping () async -> Void,
        showToast: @escaping (ToastMessage.Style, String, String?, URL?) -> Void,
        onWirelessConnected: @escaping (String) -> Void = { _ in },
        onOnlineSerialsChanged: @escaping (Set<String>) -> Void = { _ in }
    ) {
        self.adbClient = adbClient
        self.adbPathProvider = adbPathProvider
        self.scrcpyPathProvider = scrcpyPathProvider
        self.ensureBinariesResolved = ensureBinariesResolved
        self.showToast = showToast
        self.onWirelessConnected = onWirelessConnected
        self.onOnlineSerialsChanged = onOnlineSerialsChanged
    }

    public func start(startTracker: Bool = true) {
        if startTracker {
            let tracker = ADBTracker(
                adbPathProvider: {
                    // WHY: 仅使用不阻塞的快速探测，避免后台队列因未安装路径反复起 shell。
                    BinaryLocator.locateAdb(customPath: AppSettings.load().customAdbPath)
                },
                onUpdate: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.refreshDevices(forceDetails: false)
                    }
                },
                onError: { [weak self] errorMessage in
                    Task { @MainActor [weak self] in
                        self?.adbServerError = errorMessage
                    }
                }
            )
            self.tracker = tracker
            tracker.start()
        }

        Task { [weak self] in
            await self?.ensureBinariesResolved()
            self?.refreshDevices(forceDetails: true)
        }
    }

    public func stop() {
        stopTimers()
        tracker?.stop()
        tracker = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    public func setDevicesViewVisible(_ visible: Bool) {
        guard isDevicesViewVisible != visible else { return }
        isDevicesViewVisible = visible
        if visible {
            startTimers()
            refreshDevices(forceDetails: false)
        } else {
            stopTimers()
        }
    }

    public func refreshDevices(forceDetails: Bool = true) {
        guard let adbPath = adbPathProvider() else {
            Task { [weak self] in
                guard let self else { return }
                await self.ensureBinariesResolved()
                guard let resolved = self.adbPathProvider() else {
                    self.devices = []
                    self.adbServerError = "未检测到 adb 工具，请在设置中配置路径"
                    self.onOnlineSerialsChanged([])
                    return
                }
                self.performRefresh(adbPath: resolved, forceDetails: forceDetails)
            }
            return
        }
        performRefresh(adbPath: adbPath, forceDetails: forceDetails)
    }

    private func performRefresh(adbPath: String, forceDetails: Bool) {
        refreshTask?.cancel()
        isRefreshingDevices = true

        refreshTask = Task { [weak self] in
            guard let self else { return }
            do {
                var listed = try await self.adbClient.listDevices(adbPath: adbPath)
                if Task.isCancelled { return }

                // 保留已有缓存详情，避免每次刷新界面闪烁
                for idx in listed.indices {
                    let serial = listed[idx].serial
                    if listed[idx].state.isOnline {
                        let cached = self.detailCache[serial]
                        if let cached {
                            self.applyDetails(cached, to: &listed[idx])
                        }
                        if let existing = self.devices.first(where: { $0.serial == serial }) {
                            // foregroundActivity 不在 detailCache 中，始终保留避免闪烁
                            listed[idx].foregroundActivity = existing.foregroundActivity
                            // WHY: 仅当 detailCache 缺失时才从旧列表回填详情字段；
                            // 否则已通过 clearProxy/resetDisplay 主动置空的缓存值会被旧 existing 重新写活。
                            if cached == nil {
                                listed[idx].httpProxy = existing.httpProxy
                                listed[idx].physicalResolution = existing.physicalResolution
                                listed[idx].overrideResolution = existing.overrideResolution
                                listed[idx].physicalDensity = existing.physicalDensity
                                listed[idx].overrideDensity = existing.overrideDensity
                                listed[idx].nightMode = existing.nightMode
                                listed[idx].isScreenOn = existing.isScreenOn
                                listed[idx].isKeyguardLocked = existing.isKeyguardLocked
                            }
                        }
                    } else {
                        self.detailCache.removeValue(forKey: serial)
                        self.lastDetailFetchAt.removeValue(forKey: serial)
                    }
                }

                self.devices = listed
                self.adbServerError = nil
                self.isRefreshingDevices = false
                self.onOnlineSerialsChanged(Set(listed.filter(\.state.isOnline).map(\.serial)))

                await self.fetchMissingOrStaleDetails(adbPath: adbPath, force: forceDetails)
            } catch is CancellationError {
                self.isRefreshingDevices = false
            } catch {
                self.isRefreshingDevices = false
                self.adbServerError = error.localizedDescription
            }
        }
    }

    // MARK: - 设备快捷操作

    public func takeScreenshot(
        for device: ADBDevice,
        saveDirectory: String,
        copyToClipboard: Bool,
        cleanStatusBar: Bool = false
    ) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return
        }
        // WHY: 同一设备并发截图（尤其纯净截图 Demo Mode）会互相覆盖 sysui_demo_allowed 原值并提前退出。
        guard screenshotInFlightSerials.insert(device.serial).inserted else {
            showToast(.info, "\(device.displayName) 正在截图中，请稍候…", nil, nil)
            return
        }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.screenshotInFlightSerials.remove(device.serial) }
            do {
                if cleanStatusBar {
                    self.showToast(.info, "正在切换纯净状态栏并截图…", nil, nil)
                }
                let fileURL = try await client.takeScreenshot(
                    adbPath: adbPath,
                    serial: device.serial,
                    deviceName: device.displayName,
                    saveDirectory: saveDirectory,
                    copyToClipboard: copyToClipboard,
                    cleanStatusBar: cleanStatusBar
                )
                let prefix = cleanStatusBar ? "已纯净截图" : "已截图"
                let tip = copyToClipboard
                    ? "\(prefix)并复制到剪贴板：\(fileURL.lastPathComponent)"
                    : "\(prefix)并保存：\(fileURL.lastPathComponent)"
                self.showToast(.success, tip, "在 Finder 中显示", fileURL)
            } catch {
                self.showToast(.error, "截图失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func inspectForegroundActivity(for device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                let activity = try await client.getForegroundActivity(adbPath: adbPath, serial: device.serial)
                if let idx = self.devices.firstIndex(where: { $0.serial == device.serial }) {
                    self.devices[idx].foregroundActivity = activity
                }
                if activity.contains("/") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activity, forType: .string)
                    self.showToast(.success, "前台页面已复制到剪贴板：\(activity)", nil, nil)
                } else {
                    self.showToast(.info, activity, nil, nil)
                }
            } catch {
                self.showToast(.error, "读取前台 Activity 失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func launchApp(packageName: String, on device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                let res = try await client.launchApp(adbPath: adbPath, serial: device.serial, packageName: packageName)
                if res.isSuccess {
                    self.showToast(.success, "已尝试启动 \(packageName)", nil, nil)
                } else {
                    self.showToast(.warning, "启动命令返回：\(res.combinedOutput)", nil, nil)
                }
            } catch {
                self.showToast(.error, "启动失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func launchScrcpy(for device: ADBDevice) {
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            if self.scrcpyPathProvider() == nil {
                await self.ensureBinariesResolved()
            }
            guard let scrcpyPath = self.scrcpyPathProvider() else {
                self.showToast(.warning, "未检测到 scrcpy，可执行 brew install scrcpy 安装后使用投屏", nil, nil)
                return
            }
            do {
                try client.launchScrcpy(
                    adbPath: self.adbPathProvider(),
                    scrcpyPath: scrcpyPath,
                    serial: device.serial,
                    deviceName: device.displayName
                )
                self.showToast(.success, "已打开 \(device.displayName) 的 scrcpy 投屏窗口", nil, nil)
            } catch {
                self.showToast(.error, "启动 scrcpy 失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func switchUSBToWireless(for device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        guard let ip = device.effectiveIPAddress else {
            showToast(.warning, "未获取到设备 Wi-Fi IP，请确认手机与 Mac 处于同一局域网", nil, nil)
            return
        }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                self.showToast(.info, "正在为 \(device.displayName) 开启无线调试…", nil, nil)
                let target = try await client.enableWirelessDebugging(
                    adbPath: adbPath,
                    serial: device.serial,
                    ipAddress: ip,
                    port: 5555
                )
                self.onWirelessConnected(target)
                self.showToast(.success, "无线连接成功：\(target)，现在可安全拔掉数据线", nil, nil)
                self.refreshDevices(forceDetails: true)
            } catch {
                self.showToast(.error, "切换无线调试失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func connectWirelessManually() {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb", nil, nil)
            return
        }
        let address = wirelessInputAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            showToast(.warning, "请输入设备 IP（如 192.168.1.25 或 IP:端口）", nil, nil)
            return
        }
        isConnectingWireless = true
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.isConnectingWireless = false }
            do {
                let connectedTarget = try await client.connectWireless(adbPath: adbPath, address: address)
                self.onWirelessConnected(connectedTarget)
                self.wirelessInputAddress = ""
                self.showWirelessBar = false
                self.showToast(.success, "已连接无线设备：\(connectedTarget)", nil, nil)
                self.refreshDevices(forceDetails: true)
            } catch {
                self.showToast(.error, "无线连接失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func disconnectWireless(device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.disconnectWireless(adbPath: adbPath, serial: device.serial)
                self.showToast(.info, "已断开无线设备 \(device.displayName)", nil, nil)
                self.refreshDevices(forceDetails: false)
            } catch {
                self.showToast(.error, "断开失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func rebootDevice(_ device: ADBDevice, mode: String? = nil) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.reboot(adbPath: adbPath, serial: device.serial, mode: mode)
                self.showToast(.info, "已向 \(device.displayName) 发送重启指令", nil, nil)
            } catch {
                self.showToast(.error, "重启失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func openDeviceSettings(_ device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            do {
                try await client.openDeviceSettings(adbPath: adbPath, serial: device.serial)
            } catch {
                self?.showToast(.error, "打开设备设置失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func openDeveloperOptions(_ device: ADBDevice) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return
        }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.openDeveloperOptions(adbPath: adbPath, serial: device.serial)
                self.showToast(.info, "已在 \(device.displayName) 打开开发者选项", nil, nil)
            } catch {
                self.showToast(.warning, "打开开发者选项失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func wakeAndUnlockDevice(_ device: ADBDevice, passcode: String? = nil) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return
        }
        let client = adbClient
        let hasPasscode = passcode?.isEmpty == false
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.wakeAndUnlock(adbPath: adbPath, serial: device.serial, passcode: passcode)
                let delayNs: UInt64 = hasPasscode ? 500_000_000 : 350_000_000
                try? await Task.sleep(nanoseconds: delayNs)
                if let state = try? await client.fetchScreenState(adbPath: adbPath, serial: device.serial) {
                    self.applyScreenState(state, toSerial: device.serial)
                    if hasPasscode {
                        if state.isKeyguardLocked == true {
                            self.showToast(.warning, "已尝试输入密码，但 \(device.displayName) 仍处于锁屏（请核对密码或开启「USB 调试（安全设置）」）", nil, nil)
                        } else {
                            self.showToast(.success, "已亮屏并自动解锁 \(device.displayName)", nil, nil)
                        }
                    } else {
                        self.showToast(.success, "已亮屏并尝试解锁 \(device.displayName)", nil, nil)
                    }
                } else {
                    self.showToast(.success, hasPasscode ? "已亮屏并尝试自动解锁 \(device.displayName)" : "已亮屏并尝试解锁 \(device.displayName)", nil, nil)
                }
            } catch {
                self.showToast(.error, "亮屏解锁失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func sleepDeviceScreen(_ device: ADBDevice) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return
        }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.sleepScreen(adbPath: adbPath, serial: device.serial)
                self.showToast(.info, "已熄屏 \(device.displayName)", nil, nil)
                try? await Task.sleep(nanoseconds: 350_000_000)
                self.refreshScreenState(for: device.serial)
            } catch {
                self.showToast(.error, "熄屏失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func restartADBServer() {
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            await self.ensureBinariesResolved()
            guard let adbPath = self.adbPathProvider() else {
                self.showToast(.error, "未找到 adb 可执行文件", nil, nil)
                return
            }
            do {
                self.showToast(.info, "正在重启 ADB 服务…", nil, nil)
                try await client.restartServer(adbPath: adbPath)
                self.tracker?.reconnectNow()
                self.refreshDevices(forceDetails: true)
                self.showToast(.success, "ADB 服务已重启", nil, nil)
            } catch {
                self.showToast(.error, "重启 ADB 失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    // MARK: - 私有详情与屏幕状态轮询

    private func fetchMissingOrStaleDetails(adbPath: String, force: Bool) async {
        let now = Date()
        let targets = devices.filter { dev in
            guard dev.state.isOnline else { return false }
            if force { return true }
            if detailCache[dev.serial] == nil { return true }
            if let last = lastDetailFetchAt[dev.serial], now.timeIntervalSince(last) > 20 { return true }
            return false
        }
        guard !targets.isEmpty else { return }

        for dev in targets {
            if let idx = devices.firstIndex(where: { $0.serial == dev.serial }) {
                devices[idx].isLoadingDetails = detailCache[dev.serial] == nil
            }
        }

        let client = adbClient
        await withTaskGroup(of: (String, DeviceDetailsPayload?).self) { group in
            for dev in targets {
                group.addTask {
                    let details = try? await client.fetchDeviceDetails(adbPath: adbPath, serial: dev.serial)
                    return (dev.serial, details)
                }
            }

            for await (serial, payload) in group {
                if Task.isCancelled { break }
                if let payload {
                    self.detailCache[serial] = payload
                    self.lastDetailFetchAt[serial] = Date()
                }
                if let idx = self.devices.firstIndex(where: { $0.serial == serial }) {
                    self.devices[idx].isLoadingDetails = false
                    if let payload {
                        self.applyDetails(payload, to: &self.devices[idx])
                    }
                }
            }
        }
    }

    public func updateDeviceProxy(_ proxy: String?, for serial: String) {
        if let idx = devices.firstIndex(where: { $0.serial == serial }) {
            devices[idx].httpProxy = proxy
        }
        if let old = detailCache[serial] {
            detailCache[serial] = old.updating(httpProxy: .some(proxy))
        }
    }

    public func updateDeviceNightMode(_ mode: DeviceNightMode, for serial: String) {
        if let idx = devices.firstIndex(where: { $0.serial == serial }) {
            devices[idx].nightMode = mode
        }
        if let old = detailCache[serial] {
            detailCache[serial] = old.updating(nightMode: .some(mode))
        }
    }

    public func updateDeviceDisplayOverrides(
        overrideResolution: String?? = nil,
        overrideDensity: Int?? = nil,
        for serial: String
    ) {
        if let idx = devices.firstIndex(where: { $0.serial == serial }) {
            if let overrideResolution {
                devices[idx].overrideResolution = overrideResolution
                devices[idx].resolution = overrideResolution ?? devices[idx].physicalResolution
            }
            if let overrideDensity {
                devices[idx].overrideDensity = overrideDensity
            }
        }
        if let old = detailCache[serial] {
            let nextRes: String?? = overrideResolution.map { $0 ?? old.physicalResolution }
            detailCache[serial] = old.updating(
                resolution: nextRes,
                overrideResolution: overrideResolution,
                overrideDensity: overrideDensity
            )
        }
    }

    public func clearForegroundActivity(for serial: String) {
        if let idx = devices.firstIndex(where: { $0.serial == serial }) {
            devices[idx].foregroundActivity = nil
        }
    }

    private func applyDetails(_ payload: DeviceDetailsPayload, to device: inout ADBDevice) {
        device.manufacturer = payload.manufacturer
        device.model = payload.model
        device.androidVersion = payload.androidVersion
        device.apiLevel = payload.apiLevel
        device.batteryLevel = payload.batteryLevel
        device.isCharging = payload.isCharging
        device.resolution = payload.resolution
        device.physicalResolution = payload.physicalResolution
        device.overrideResolution = payload.overrideResolution
        device.physicalDensity = payload.physicalDensity
        device.overrideDensity = payload.overrideDensity
        device.nightMode = payload.nightMode
        device.ipAddress = payload.ipAddress
        device.httpProxy = payload.httpProxy
        device.isScreenOn = payload.isScreenOn
        device.isKeyguardLocked = payload.isKeyguardLocked
    }

    private func startTimers() {
        stopTimers()
        // WHY: 仅在设备面板实际可见时轮询；屏幕状态间隔拉长至 4 秒以降低无线调试与设备端 dumpsys 负担。
        screenStateTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDevicesViewVisible else { return }
                self.refreshScreenStates()
            }
        }

        periodicTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDevicesViewVisible else { return }
                self.refreshDevices(forceDetails: true)
            }
        }
    }

    private func stopTimers() {
        screenStateTimer?.invalidate()
        screenStateTimer = nil
        screenStateTask?.cancel()
        screenStateTask = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
    }

    private func refreshScreenStates() {
        guard let adbPath = adbPathProvider() else { return }
        let targets = onlineDevices
        guard !targets.isEmpty else { return }

        screenStateTask?.cancel()
        let client = adbClient
        screenStateTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: (String, DeviceScreenState?).self) { group in
                for dev in targets {
                    group.addTask {
                        let state = try? await client.fetchScreenState(adbPath: adbPath, serial: dev.serial)
                        return (dev.serial, state)
                    }
                }
                for await (serial, state) in group {
                    if Task.isCancelled { break }
                    if let state {
                        self.applyScreenState(state, toSerial: serial)
                    }
                }
            }
        }
    }

    private func refreshScreenState(for serial: String) {
        guard let adbPath = adbPathProvider() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            if let state = try? await client.fetchScreenState(adbPath: adbPath, serial: serial) {
                self.applyScreenState(state, toSerial: serial)
            }
        }
    }

    private func applyScreenState(_ state: DeviceScreenState, toSerial serial: String) {
        if let idx = devices.firstIndex(where: { $0.serial == serial }) {
            if devices[idx].isScreenOn != state.isScreenOn {
                devices[idx].isScreenOn = state.isScreenOn
            }
            if devices[idx].isKeyguardLocked != state.isKeyguardLocked {
                devices[idx].isKeyguardLocked = state.isKeyguardLocked
            }
        }
        if let old = detailCache[serial] {
            detailCache[serial] = old.updating(
                isScreenOn: .some(state.isScreenOn),
                isKeyguardLocked: .some(state.isKeyguardLocked)
            )
        }
    }
}
