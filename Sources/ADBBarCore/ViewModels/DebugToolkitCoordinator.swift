import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class DebugToolkitCoordinator {
    /// 同一时刻仅展开一台设备的联调抽屉，防止多台设备同时展开撑高状态栏弹层。
    public var expandedDeviceSerial: String?
    public var selectedTab: DeviceToolkitTab = .proxy
    public var proxyHostInput = ""
    public var deepLinkInput = ""
    public var textInput = ""
    public var pressEnterAfterTextInput = false
    public var resolutionWidthInput = ""
    public var resolutionHeightInput = ""
    public var smallestWidthInput = ""
    public var lastDeepLinkResults: [String: DeepLinkLaunchResult] = [:]
    public var busyActionKeys: Set<String> = []

    private let adbClient: any ADBClientProtocol
    private let adbPathProvider: () -> String?
    private let settingsProvider: () -> AppSettings
    private let updateDeviceProxy: (String?, String) -> Void
    private let updateDeviceNightMode: (DeviceNightMode, String) -> Void
    private let updateDeviceDisplayOverrides: (String??, Int??, String) -> Void
    private let takeCleanScreenshotAction: (ADBDevice) -> Void
    private let onDeepLinkLaunched: (String) -> Void
    private let showToast: (ToastMessage.Style, String, String?, URL?) -> Void
    private let hostIPDetector: (String?) -> String?

    public init(
        adbClient: any ADBClientProtocol,
        adbPathProvider: @escaping () -> String?,
        settingsProvider: @escaping () -> AppSettings,
        updateDeviceProxy: @escaping (String?, String) -> Void,
        updateDeviceNightMode: @escaping (DeviceNightMode, String) -> Void = { _, _ in },
        updateDeviceDisplayOverrides: @escaping (String??, Int??, String) -> Void = { _, _, _ in },
        takeCleanScreenshotAction: @escaping (ADBDevice) -> Void = { _ in },
        onDeepLinkLaunched: @escaping (String) -> Void,
        showToast: @escaping (ToastMessage.Style, String, String?, URL?) -> Void,
        hostIPDetector: @escaping (String?) -> String? = { LocalNetworkService.detectBestHostIPv4(preferredDeviceIP: $0) }
    ) {
        self.adbClient = adbClient
        self.adbPathProvider = adbPathProvider
        self.settingsProvider = settingsProvider
        self.updateDeviceProxy = updateDeviceProxy
        self.updateDeviceNightMode = updateDeviceNightMode
        self.updateDeviceDisplayOverrides = updateDeviceDisplayOverrides
        self.takeCleanScreenshotAction = takeCleanScreenshotAction
        self.onDeepLinkLaunched = onDeepLinkLaunched
        self.showToast = showToast
        self.hostIPDetector = hostIPDetector
    }

    public func isBusy(_ key: String) -> Bool {
        busyActionKeys.contains(key)
    }

    public func toggleToolkit(for device: ADBDevice) {
        if expandedDeviceSerial == device.serial {
            expandedDeviceSerial = nil
            return
        }
        openToolkit(for: device, tab: selectedTab)
    }

    public func openToolkit(for device: ADBDevice, tab: DeviceToolkitTab) {
        let switchedDevice = expandedDeviceSerial != device.serial
        expandedDeviceSerial = device.serial
        selectedTab = tab
        if proxyHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let detected = hostIPDetector(device.effectiveIPAddress) {
            proxyHostInput = detected
        }
        if switchedDevice {
            prefillDisplayInputs(from: device, clearIfMissing: true)
        } else if resolutionWidthInput.isEmpty || resolutionHeightInput.isEmpty || smallestWidthInput.isEmpty {
            prefillDisplayInputs(from: device, clearIfMissing: false)
        }
    }

    public func prefillDisplayInputs(from device: ADBDevice, clearIfMissing: Bool = false) {
        if let size = DisplayMetricsMath.parseResolution(device.resolution ?? device.physicalResolution) {
            resolutionWidthInput = "\(size.width)"
            resolutionHeightInput = "\(size.height)"
        } else if clearIfMissing {
            resolutionWidthInput = ""
            resolutionHeightInput = ""
        }
        if let sw = device.smallestWidthDp {
            smallestWidthInput = "\(sw)"
        } else if clearIfMissing {
            smallestWidthInput = ""
        }
    }

    public func collapseToolkitIfNeeded(onlineSerials: Set<String>) {
        if let serial = expandedDeviceSerial, !onlineSerials.contains(serial) {
            expandedDeviceSerial = nil
        }
    }

    public func refreshHostIP(for device: ADBDevice) {
        if let detected = hostIPDetector(device.effectiveIPAddress) {
            proxyHostInput = detected
            showToast(.info, "已识别本机局域网 IP：\(detected)", nil, nil)
        } else {
            showToast(.warning, "未检测到可用的 Mac 局域网 IPv4 地址", nil, nil)
        }
    }

    // MARK: - 抓包代理

    public func enableProxy(for device: ADBDevice, host: String? = nil, port: String? = nil) {
        guard let adbPath = requireADBPath() else { return }
        var resolvedHost = (host ?? proxyHostInput).trimmingCharacters(in: .whitespacesAndNewlines)
        var rawPort = (port ?? settingsProvider().proxyPort).trimmingCharacters(in: .whitespacesAndNewlines)

        // WHY: 若用户直接粘贴 `192.168.1.10:8888` 到主机输入框，自动拆分避免拼出非法 `host:8888:8888`。
        if let colon = resolvedHost.firstIndex(of: ":"),
           resolvedHost.lastIndex(of: ":") == colon {
            let splitHost = String(resolvedHost[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let splitPort = String(resolvedHost[resolvedHost.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !splitHost.isEmpty, let parsed = Int(splitPort), (1...65535).contains(parsed) {
                resolvedHost = splitHost
                if port == nil {
                    rawPort = "\(parsed)"
                }
            }
        }

        if resolvedHost.isEmpty {
            resolvedHost = hostIPDetector(device.effectiveIPAddress) ?? ""
        }
        guard !resolvedHost.isEmpty else {
            showToast(.warning, "未获取到本机局域网 IP，请手动输入代理主机地址", nil, nil)
            return
        }
        guard !resolvedHost.contains(":"), resolvedHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            showToast(.warning, "代理主机只能填写 IP 或域名（请勿包含端口或空格）", nil, nil)
            return
        }
        guard let portInt = Int(rawPort), (1...65535).contains(portInt) else {
            showToast(.warning, "请输入有效端口号（1~65535）", nil, nil)
            return
        }

        proxyHostInput = resolvedHost
        let busyKey = "proxy:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                let applied = try await client.setHTTPProxy(
                    adbPath: adbPath,
                    serial: device.serial,
                    host: resolvedHost,
                    port: portInt
                )
                self.updateDeviceProxy(applied, device.serial)
                self.showToast(.success, "已开启全局代理：\(applied)", nil, nil)
            } catch {
                self.showToast(.error, "设置代理失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func clearProxy(for device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "proxy:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.clearHTTPProxy(adbPath: adbPath, serial: device.serial)
                self.updateDeviceProxy(nil, device.serial)
                self.showToast(.success, "已关闭 \(device.displayName) 的全局代理", nil, nil)
            } catch {
                self.showToast(.error, "关闭代理失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    // MARK: - 路由跳转（DeepLink / Scheme）

    public func openDeepLink(for device: ADBDevice, uri: String? = nil) {
        guard let adbPath = requireADBPath() else { return }
        let targetURI = (uri ?? deepLinkInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetURI.isEmpty else {
            showToast(.warning, "请输入 DeepLink / Scheme 或网址", nil, nil)
            return
        }
        deepLinkInput = targetURI

        let busyKey = "deeplink:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                let result = try await client.openDeepLink(adbPath: adbPath, serial: device.serial, uri: targetURI)
                self.lastDeepLinkResults[device.serial] = result
                self.onDeepLinkLaunched(targetURI)
                if let ms = result.totalTimeMs {
                    self.showToast(.success, "路由已拉起（耗时 \(ms)ms）", nil, nil)
                } else {
                    self.showToast(.success, "路由跳转指令已发送", nil, nil)
                }
            } catch {
                self.showToast(.error, "路由跳转失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func scanClipboardQRCodeAndOpen(for device: ADBDevice) {
        switch QRCodeScannerService.scanClipboard() {
        case .qrText(let text):
            deepLinkInput = text
            if text.contains("://") {
                openDeepLink(for: device, uri: text)
            } else {
                showToast(.info, "已识别二维码内容（非 URL），已填入输入框", nil, nil)
            }
        case .plainTextURL(let url):
            deepLinkInput = url
            showToast(.info, "剪贴板不是二维码图片，已填入链接，可点击跳转", nil, nil)
        case .noQRCodeFound:
            showToast(.warning, "剪贴板图片中未识别到二维码", nil, nil)
        case .noImageInClipboard:
            showToast(.warning, "剪贴板暂无二维码截图或链接", nil, nil)
        }
    }

    public func pasteClipboardToDeepLink() {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            showToast(.warning, "剪贴板没有可粘贴的文本", nil, nil)
            return
        }
        deepLinkInput = text
    }

    // MARK: - 文本输入

    public func sendTextInput(for device: ADBDevice, text: String? = nil, pressEnter: Bool? = nil) {
        guard let adbPath = requireADBPath() else { return }
        let payload = text ?? textInput
        guard !payload.isEmpty else {
            showToast(.warning, "请输入要发送到手机的文本", nil, nil)
            return
        }
        let shouldEnter = pressEnter ?? pressEnterAfterTextInput

        let busyKey = "text:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.inputText(adbPath: adbPath, serial: device.serial, text: payload, pressEnter: shouldEnter)
                let tip = shouldEnter ? "已输入文本并发送回车" : "已输入文本到手机焦点框"
                self.showToast(.success, tip, nil, nil)
            } catch {
                self.showToast(.warning, error.localizedDescription, nil, nil)
            }
        }
    }

    public func sendClipboardText(for device: ADBDevice) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            showToast(.warning, "剪贴板中没有文本内容", nil, nil)
            return
        }
        sendTextInput(for: device, text: text, pressEnter: pressEnterAfterTextInput)
    }

    public func sendKeyEvent(_ keyCode: Int, for device: ADBDevice, label: String) {
        guard let adbPath = requireADBPath() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.sendKeyEvent(adbPath: adbPath, serial: device.serial, keyCode: keyCode)
            } catch {
                self.showToast(.error, "发送\(label)失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    // MARK: - 前台应用治理

    public func forceRestartApp(packageName: String, on device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "restart:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                let res = try await client.forceStopAndRelaunchApp(adbPath: adbPath, serial: device.serial, packageName: packageName)
                if res.isSuccess {
                    self.showToast(.success, "已强杀并重启 \(packageName)", nil, nil)
                } else {
                    self.showToast(.warning, "重启返回：\(res.combinedOutput)", nil, nil)
                }
            } catch {
                self.showToast(.error, "强杀重启失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func clearAppData(packageName: String, on device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "clear:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.clearAppData(adbPath: adbPath, serial: device.serial, packageName: packageName)
                self.showToast(.success, "已清除 \(packageName) 的应用数据", nil, nil)
            } catch {
                self.showToast(.error, "清除数据失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func openAppDetails(packageName: String, on device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.openAppDetailsSettings(adbPath: adbPath, serial: device.serial, packageName: packageName)
                self.showToast(.info, "已在手机打开应用详情页", nil, nil)
            } catch {
                self.showToast(.error, "打开应用详情失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func simulateBackgroundKill(packageName: String, on device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "bgkill:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.simulateBackgroundProcessKill(adbPath: adbPath, serial: device.serial, packageName: packageName)
                self.showToast(.info, "已退后台并触发 \(packageName) 进程回收", nil, nil)
            } catch {
                self.showToast(.error, "模拟后台回收失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func exportInstalledAPK(packageName: String, on device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "extract:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let saveDirectory = settingsProvider().apkExportDirectory
        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                self.showToast(.info, "正在从手机提取 \(packageName)…", nil, nil)
                let result = try await client.extractInstalledAPK(
                    adbPath: adbPath,
                    serial: device.serial,
                    packageName: packageName,
                    saveDirectory: saveDirectory
                )
                let message = result.isSplitArchive
                    ? "已导出 \(result.fileCount) 个 Split APK 分包到目录"
                    : "已导出 APK：\(result.savedURL.lastPathComponent)"
                self.showToast(.success, message, "在 Finder 中显示", result.savedURL)
            } catch {
                self.showToast(.error, "提取 APK 失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    // MARK: - 显示调节、深色模式与纯净截图

    public func takeCleanScreenshot(for device: ADBDevice) {
        takeCleanScreenshotAction(device)
    }

    public func setNightMode(_ mode: DeviceNightMode, for device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "night:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.setNightMode(adbPath: adbPath, serial: device.serial, mode: mode)
                self.updateDeviceNightMode(mode, device.serial)
                self.showToast(.success, "已切换为\(mode.title)模式", nil, nil)
            } catch {
                self.showToast(.error, "切换深色模式失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func toggleNightMode(for device: ADBDevice) {
        let next: DeviceNightMode = (device.nightMode == .yes) ? .no : .yes
        setNightMode(next, for: device)
    }

    public func previewTargetDensityDpi(for device: ADBDevice, swText: String? = nil) -> Int? {
        let rawSW = (swText ?? smallestWidthInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetSW = Int(rawSW),
              let size = DisplayMetricsMath.parseResolution(device.resolution ?? device.physicalResolution) else {
            return nil
        }
        return DisplayMetricsMath.computeTargetDensityDpi(width: size.width, height: size.height, smallestWidthDp: targetSW)
    }

    public func applyResolution(for device: ADBDevice, widthText: String? = nil, heightText: String? = nil) {
        guard let adbPath = requireADBPath() else { return }
        let wStr = (widthText ?? resolutionWidthInput).trimmingCharacters(in: .whitespacesAndNewlines)
        let hStr = (heightText ?? resolutionHeightInput).trimmingCharacters(in: .whitespacesAndNewlines)
        let range = DisplayMetricsMath.minResolutionDimension...DisplayMetricsMath.maxResolutionDimension
        guard let width = Int(wStr), let height = Int(hStr), range.contains(width), range.contains(height) else {
            showToast(.warning, "请输入有效分辨率（宽高需在 \(range.lowerBound)~\(range.upperBound) 之间）", nil, nil)
            return
        }

        resolutionWidthInput = "\(width)"
        resolutionHeightInput = "\(height)"
        let busyKey = "display:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                let applied = try await client.setDisplayResolution(adbPath: adbPath, serial: device.serial, width: width, height: height)
                self.updateDeviceDisplayOverrides(.some(applied), nil, device.serial)
                self.syncSmallestWidthInput(width: width, height: height, densityDpi: device.effectiveDensity)
                self.showToast(.success, "分辨率已设置为 \(width)×\(height)", nil, nil)
            } catch {
                self.showToast(.error, "设置分辨率失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func resetResolution(for device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "display:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.resetDisplayResolution(adbPath: adbPath, serial: device.serial)
                self.updateDeviceDisplayOverrides(.some(nil), nil, device.serial)
                if let physical = DisplayMetricsMath.parseResolution(device.physicalResolution) {
                    self.resolutionWidthInput = "\(physical.width)"
                    self.resolutionHeightInput = "\(physical.height)"
                    self.syncSmallestWidthInput(width: physical.width, height: physical.height, densityDpi: device.effectiveDensity)
                }
                self.showToast(.success, "已重置为物理分辨率", nil, nil)
            } catch {
                self.showToast(.error, "重置分辨率失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func applySmallestWidth(for device: ADBDevice, swText: String? = nil) {
        guard let adbPath = requireADBPath() else { return }
        let rawSW = (swText ?? smallestWidthInput).trimmingCharacters(in: .whitespacesAndNewlines)
        let swRange = DisplayMetricsMath.minSmallestWidthDp...DisplayMetricsMath.maxSmallestWidthDp
        guard let targetSW = Int(rawSW), swRange.contains(targetSW) else {
            showToast(.warning, "请输入有效最小宽度（\(swRange.lowerBound)~\(swRange.upperBound) dp）", nil, nil)
            return
        }
        guard let size = DisplayMetricsMath.parseResolution(device.resolution ?? device.physicalResolution),
              let targetDpi = DisplayMetricsMath.computeTargetDensityDpi(width: size.width, height: size.height, smallestWidthDp: targetSW) else {
            showToast(.warning, "尚未获取到设备分辨率，请先刷新设备信息", nil, nil)
            return
        }

        smallestWidthInput = "\(targetSW)"
        let busyKey = "display:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                let appliedDpi = try await client.setDisplayDensity(adbPath: adbPath, serial: device.serial, densityDpi: targetDpi)
                self.updateDeviceDisplayOverrides(nil, .some(appliedDpi), device.serial)
                let actualSW = DisplayMetricsMath.computeSmallestWidthDp(width: size.width, height: size.height, densityDpi: appliedDpi) ?? targetSW
                self.smallestWidthInput = "\(actualSW)"
                self.showToast(.success, "最小宽度已设为 \(actualSW)dp（\(appliedDpi)dpi）", nil, nil)
            } catch {
                self.showToast(.error, "设置最小宽度失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func resetDensity(for device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "display:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.resetDisplayDensity(adbPath: adbPath, serial: device.serial)
                self.updateDeviceDisplayOverrides(nil, .some(nil), device.serial)
                if let physicalSW = DisplayMetricsMath.computeSmallestWidthDp(
                    resolution: device.resolution ?? device.physicalResolution,
                    densityDpi: device.physicalDensity
                ) {
                    self.smallestWidthInput = "\(physicalSW)"
                }
                self.showToast(.success, "已重置为默认显示密度", nil, nil)
            } catch {
                self.showToast(.error, "重置最小宽度失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func resetAllDisplayOverrides(for device: ADBDevice) {
        guard let adbPath = requireADBPath() else { return }
        let busyKey = "display:\(device.serial)"
        guard busyActionKeys.insert(busyKey).inserted else { return }

        let client = adbClient
        Task { [weak self] in
            guard let self else { return }
            defer { self.busyActionKeys.remove(busyKey) }
            do {
                try await client.resetDisplayOverrides(adbPath: adbPath, serial: device.serial)
                self.updateDeviceDisplayOverrides(.some(nil), .some(nil), device.serial)
                if let physical = DisplayMetricsMath.parseResolution(device.physicalResolution) {
                    self.resolutionWidthInput = "\(physical.width)"
                    self.resolutionHeightInput = "\(physical.height)"
                    self.syncSmallestWidthInput(width: physical.width, height: physical.height, densityDpi: device.physicalDensity)
                }
                self.showToast(.success, "已重置分辨率与最小宽度", nil, nil)
            } catch {
                self.showToast(.error, "重置显示设置失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    private func syncSmallestWidthInput(width: Int, height: Int, densityDpi: Int?) {
        guard let densityDpi,
              let sw = DisplayMetricsMath.computeSmallestWidthDp(width: width, height: height, densityDpi: densityDpi) else {
            return
        }
        smallestWidthInput = "\(sw)"
    }

    private func requireADBPath() -> String? {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return nil
        }
        return adbPath
    }
}
