import AppKit
import Foundation

public struct DeviceScreenState: Equatable, Sendable {
    public let isScreenOn: Bool?
    public let isKeyguardLocked: Bool?

    public init(isScreenOn: Bool?, isKeyguardLocked: Bool?) {
        self.isScreenOn = isScreenOn
        self.isKeyguardLocked = isKeyguardLocked
    }
}

public struct DeviceDetailsPayload: Equatable, Sendable {
    public let manufacturer: String?
    public let model: String?
    public let androidVersion: String?
    public let apiLevel: String?
    public let batteryLevel: Int?
    public let isCharging: Bool
    public let resolution: String?
    public let ipAddress: String?
    public let isScreenOn: Bool?
    public let isKeyguardLocked: Bool?
}

public enum ADBServiceError: LocalizedError, Sendable {
    case adbNotFound
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .adbNotFound:
            return "未找到 adb 可执行文件，请在设置中指定路径或使用 Homebrew 安装 android-platform-tools"
        case .commandFailed(let message):
            return message
        }
    }
}

public enum ADBService {
    // MARK: - 设备列表与详情解析

    public static func listDevices(adbPath: String) async throws -> [ADBDevice] {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["devices", "-l"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
        return parseDevicesListOutput(result.stdout)
    }

    public static func parseDevicesListOutput(_ output: String) -> [ADBDevice] {
        var devices: [ADBDevice] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") {
                continue
            }

            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2 else { continue }

            let serial = tokens[0]
            let state = DeviceConnectionState(rawToken: tokens[1])

            var rawModel: String?
            var rawProduct: String?
            var transportId: String?

            for token in tokens.dropFirst(2) {
                if let value = token.splitPrefix("model:") {
                    rawModel = value
                } else if let value = token.splitPrefix("product:") {
                    rawProduct = value
                } else if let value = token.splitPrefix("transport_id:") {
                    transportId = value
                }
            }

            devices.append(ADBDevice(
                serial: serial,
                state: state,
                rawModel: rawModel,
                rawProduct: rawProduct,
                transportId: transportId
            ))
        }
        return devices
    }

    // WHY: 优先查询轻量的 `dumpsys window policy` 获取 KeyguardServiceDelegate，仅当旧机型未命中 `showing=` 时才兜底扫描完整 `dumpsys window`。
    private static let keyguardProbeSnippet = #"kgd=$(dumpsys window policy 2>/dev/null | grep -A 3 'KeyguardServiceDelegate'); printf '%s\n' "$kgd"; case "$kgd" in *showing=*) ;; *) dumpsys window 2>/dev/null | grep -E 'isKeyguardShowing=|mShowingLockscreen=' | head -n 4 ;; esac"#

    private static let screenshotTimestampFormatterLock = NSLock()
    private static let screenshotTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    private static func formatScreenshotTimestamp(_ date: Date = Date()) -> String {
        screenshotTimestampFormatterLock.withLock {
            screenshotTimestampFormatter.string(from: date)
        }
    }

    public static func fetchDeviceDetails(adbPath: String, serial: String) async throws -> DeviceDetailsPayload {
        // WHY: 将多项属性合并为单次 `adb shell` 调用，避免每台设备反复创建 6~7 个子进程带来卡顿。
        let script = """
        echo "__MFG__"; getprop ro.product.manufacturer;
        echo "__MOD__"; getprop ro.product.model;
        echo "__VER__"; getprop ro.build.version.release;
        echo "__SDK__"; getprop ro.build.version.sdk;
        echo "__WMS__"; wm size 2>/dev/null;
        echo "__BAT__"; dumpsys battery 2>/dev/null | grep -E 'level:|status:|AC powered|USB powered|Wireless powered';
        echo "__IP__"; ip -f inet addr show wlan0 2>/dev/null | grep 'inet ';
        echo "__IP2__"; ip route 2>/dev/null | grep -E 'src [0-9]' | head -n 1;
        echo "__PWR__"; dumpsys power 2>/dev/null | grep -E 'mWakefulness=|Display Power:';
        echo "__KGD__"; \(keyguardProbeSnippet)
        """

        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
        return parseDeviceDetailsOutput(result.stdout)
    }

    public static func parseDeviceDetailsOutput(_ output: String) -> DeviceDetailsPayload {
        let sections = splitSections(output, markers: [
            "__MFG__", "__MOD__", "__VER__", "__SDK__", "__WMS__", "__BAT__", "__IP__", "__IP2__", "__PWR__", "__KGD__"
        ])

        let mfg = cleanSingleLine(sections["__MFG__"])
        let mod = cleanSingleLine(sections["__MOD__"])
        let ver = cleanSingleLine(sections["__VER__"])
        let sdk = cleanSingleLine(sections["__SDK__"])

        let resolution = parseResolution(from: sections["__WMS__"] ?? "")
        let (batteryLevel, isCharging) = parseBattery(from: sections["__BAT__"] ?? "")
        let ip = parseIPAddress(primary: sections["__IP__"] ?? "", fallbackRoute: sections["__IP2__"] ?? "")
        let screenState = parseScreenState(
            powerOutput: sections["__PWR__"] ?? "",
            keyguardOutput: sections["__KGD__"] ?? ""
        )

        return DeviceDetailsPayload(
            manufacturer: mfg,
            model: mod,
            androidVersion: ver,
            apiLevel: sdk,
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            resolution: resolution,
            ipAddress: ip,
            isScreenOn: screenState.isScreenOn,
            isKeyguardLocked: screenState.isKeyguardLocked
        )
    }

    public static func fetchScreenState(adbPath: String, serial: String) async throws -> DeviceScreenState {
        let script = """
        echo "__PWR__"; dumpsys power 2>/dev/null | grep -E 'mWakefulness=|Display Power:';
        echo "__KGD__"; \(keyguardProbeSnippet)
        """
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 5
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
        let sections = splitSections(result.stdout, markers: ["__PWR__", "__KGD__"])
        return parseScreenState(
            powerOutput: sections["__PWR__"] ?? "",
            keyguardOutput: sections["__KGD__"] ?? ""
        )
    }

    public static func parseScreenState(powerOutput: String, keyguardOutput: String) -> DeviceScreenState {
        var displayOn: Bool?
        var wakefulnessOn: Bool?

        for rawLine in powerOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains("Display Power:") {
                if let range = line.range(of: #"state=([A-Z_]+)"#, options: .regularExpression) {
                    let token = line[range].replacingOccurrences(of: "state=", with: "").uppercased()
                    if token == "ON" {
                        displayOn = true
                    } else if token == "OFF" || token.hasPrefix("DOZE") {
                        displayOn = false
                    }
                }
            } else if let value = line.splitPrefix("mWakefulness=")?.trimmingCharacters(in: .whitespaces).lowercased() {
                if value == "awake" {
                    wakefulnessOn = true
                } else if value == "asleep" || value == "dozing" || value == "dreaming" {
                    wakefulnessOn = false
                }
            }
        }

        var delegateShowing: Bool?
        var fallbackKeyguard: Bool?

        for rawLine in keyguardOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line == "showing=true" {
                delegateShowing = true
            } else if line == "showing=false" {
                delegateShowing = false
            } else if line.contains("isKeyguardShowing=true") || line.contains("mShowingLockscreen=true") {
                fallbackKeyguard = true
            } else if line.contains("isKeyguardShowing=false") || line.contains("mShowingLockscreen=false") {
                fallbackKeyguard = false
            }
        }

        return DeviceScreenState(
            isScreenOn: displayOn ?? wakefulnessOn,
            isKeyguardLocked: delegateShowing ?? fallbackKeyguard
        )
    }

    // MARK: - 安装与推送

    static let grantPermissionsFallbackNotice = "设备不支持 -g 自动授权，正在去掉 -g 重试安装..."

    public static func installAPK(
        adbPath: String,
        serial: String,
        apkURL: URL,
        options: InstallOptions,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        var args = ["-s", serial, "install"]
        args.append(contentsOf: options.adbFlags)
        args.append(apkURL.path)

        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: args,
            timeout: 300,
            onOutputLine: onProgressLine
        )

        // WHY: 部分厂商 ROM（如小米未开启「USB 调试（安全设置）」）禁止 shell 使用 -g 标志，
        // 会抛出 INSTALL_GRANT_RUNTIME_PERMISSIONS 的 SecurityException；此处自动去掉 -g 降级重试，避免安装直接失败。
        if !result.isSuccess,
           options.grantPermissions,
           isGrantPermissionsDeniedError(result.combinedOutput) {
            onProgressLine(grantPermissionsFallbackNotice)
            var fallbackOptions = options
            fallbackOptions.grantPermissions = false
            var retryArgs = ["-s", serial, "install"]
            retryArgs.append(contentsOf: fallbackOptions.adbFlags)
            retryArgs.append(apkURL.path)
            return try await ProcessRunner.run(
                executablePath: adbPath,
                arguments: retryArgs,
                timeout: 300,
                onOutputLine: onProgressLine
            )
        }

        return result
    }

    static func isGrantPermissionsDeniedError(_ output: String) -> Bool {
        output.contains("INSTALL_GRANT_RUNTIME_PERMISSIONS")
            || output.contains("INSTALL_GRANT_ALL_REQUESTED_PERMISSIONS")
    }

    public static func pushFile(
        adbPath: String,
        serial: String,
        fileURL: URL,
        destination: String,
        onProgressLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        let trimmedDest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDir = trimmedDest.isEmpty ? "/sdcard/Download/" : (trimmedDest.hasSuffix("/") ? trimmedDest : trimmedDest + "/")

        return try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "push", fileURL.path, normalizedDir],
            timeout: 600,
            onOutputLine: onProgressLine
        )
    }

    public static func uninstallPackage(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "uninstall", packageName],
            timeout: 30
        )
    }

    public static func launchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        // WHY: `monkey -p <pkg> 1` 在包含 LeakCanary / Chucker / Dokit 等调试库的 Debug 包中，
        // 可能命中调试库注册的额外 LAUNCHER Activity（如 LeakLauncherActivity），因此优先精准解析主入口并用 am start 启动。
        if let component = await resolveMainLauncherActivity(adbPath: adbPath, serial: serial, packageName: packageName) {
            let amResult = try await ProcessRunner.run(
                executablePath: adbPath,
                arguments: [
                    "-s", serial, "shell", "am", "start",
                    "-a", "android.intent.action.MAIN",
                    "-c", "android.intent.category.LAUNCHER",
                    "-n", component
                ],
                timeout: 15
            )
            if amResult.isSuccess && !amResult.combinedOutput.contains("Error:") {
                return amResult
            }
        }

        return try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: [
                "-s", serial, "shell", "monkey",
                "-p", packageName,
                "-c", "android.intent.category.LAUNCHER",
                "1"
            ],
            timeout: 15
        )
    }

    public static func resolveMainLauncherActivity(
        adbPath: String,
        serial: String,
        packageName: String
    ) async -> String? {
        if let queryRes = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: [
                "-s", serial, "shell", "cmd", "package", "query-activities",
                "--brief", "-a", "android.intent.action.MAIN",
                "-c", "android.intent.category.LAUNCHER", packageName
            ],
            timeout: 10
        ), queryRes.isSuccess {
            let candidates = parseLauncherActivities(fromQueryOutput: queryRes.stdout, packageName: packageName)
            if let best = selectBestLauncherActivity(candidates: candidates, packageName: packageName) {
                return best
            }
        }

        if let dumpRes = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "dumpsys", "package", packageName],
            timeout: 12
        ), dumpRes.isSuccess {
            let candidates = parseLauncherActivities(fromDumpsysOutput: dumpRes.stdout, packageName: packageName)
            return selectBestLauncherActivity(candidates: candidates, packageName: packageName)
        }

        return nil
    }

    public static func parseLauncherActivities(fromQueryOutput output: String, packageName: String) -> [String] {
        let escapedPkg = NSRegularExpression.escapedPattern(for: packageName)
        let pattern = "(\(escapedPkg)/[a-zA-Z0-9_.$]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var results: [String] = []
        var seen = Set<String>()
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsRange = NSRange(line.startIndex..., in: line)
            for match in regex.matches(in: line, range: nsRange) {
                if let range = Range(match.range(at: 1), in: line) {
                    let comp = String(line[range])
                    if seen.insert(comp).inserted {
                        results.append(comp)
                    }
                }
            }
        }
        return results
    }

    public static func parseLauncherActivities(fromDumpsysOutput output: String, packageName: String) -> [String] {
        let escapedPkg = NSRegularExpression.escapedPattern(for: packageName)
        let componentPattern = "(\(escapedPkg)/[a-zA-Z0-9_.$]+)"
        guard let componentRegex = try? NSRegularExpression(pattern: componentPattern) else { return [] }

        var inMainBlock = false
        var mainBlockIndent: Int?
        var currentComponent: String?
        var currentHasLauncher = false
        var results: [String] = []
        var seen = Set<String>()

        func flushCurrent() {
            if let comp = currentComponent, currentHasLauncher, seen.insert(comp).inserted {
                results.append(comp)
            }
            currentComponent = nil
            currentHasLauncher = false
        }

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if inMainBlock {
                    flushCurrent()
                    inMainBlock = false
                }
                continue
            }

            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count

            if !inMainBlock {
                if trimmed == "android.intent.action.MAIN:" {
                    inMainBlock = true
                    mainBlockIndent = indent
                }
                continue
            }

            if let baseIndent = mainBlockIndent, indent <= baseIndent {
                flushCurrent()
                inMainBlock = false
                continue
            }

            let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = componentRegex.firstMatch(in: trimmed, range: nsRange),
               let range = Range(match.range(at: 1), in: trimmed) {
                flushCurrent()
                currentComponent = String(trimmed[range])
                currentHasLauncher = false
            } else if currentComponent != nil && trimmed.contains("android.intent.category.LAUNCHER") {
                currentHasLauncher = true
            }
        }
        flushCurrent()

        return results
    }

    public static func selectBestLauncherActivity(candidates: [String], packageName: String) -> String? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        let debugKeywords = [
            "leakcanary", "chucker", "doraemonkit", "dokit", "hyperion",
            "stetho", "flipper", "pluto", "pandora", "debugdrawer",
            "canary", "devmenu", "debugactivity"
        ]
        let entryKeywords = ["main", "splash", "launch", "home", "welcome", "start", "index", "entry"]
        let pkgPrefixParts = packageName.split(separator: ".").prefix(2).joined(separator: ".").lowercased()

        let scored = candidates.enumerated().map { index, component -> (score: Int, index: Int, component: String) in
            let className = component.split(separator: "/", maxSplits: 1).last.map(String.init) ?? component
            let lowerClass = className.lowercased()
            let simpleName = (className.split(separator: ".").last.map(String.init) ?? className).lowercased()

            var score = 0
            let isDebugTool = debugKeywords.contains { lowerClass.contains($0) }
            if isDebugTool {
                score -= 100
            }

            if className.hasPrefix(".") || (!pkgPrefixParts.isEmpty && lowerClass.hasPrefix(pkgPrefixParts)) {
                score += 30
            }

            if !isDebugTool && entryKeywords.contains(where: { simpleName.contains($0) }) {
                score += 20
            }

            if simpleName == "mainactivity" || simpleName == "splashactivity" {
                score += 15
            }

            return (score, index, component)
        }

        return scored.min { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }?.component
    }

    // MARK: - 快捷工具

    public static func takeScreenshot(
        adbPath: String,
        serial: String,
        deviceName: String,
        saveDirectory: String,
        copyToClipboard: Bool
    ) async throws -> URL {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "exec-out", "screencap", "-p"],
            timeout: 20,
            decodeText: false
        )
        guard result.isSuccess, !result.stdoutData.isEmpty else {
            let err = result.combinedOutput.isEmpty ? "截图数据为空" : result.combinedOutput
            throw ADBServiceError.commandFailed(err)
        }

        // GOTCHA: 多屏/折叠屏设备执行 `adb exec-out screencap -p` 时，设备端会把
        // `[Warning] Multiple displays were found...` 混在 stdout 头部，随后才是 PNG 字节流；
        // 因此按 PNG 魔数定位并裁剪前缀，而非要求 stdout 必须从字节 0 开始就是 PNG。
        guard let pngData = extractPNGData(from: result.stdoutData) else {
            let preview = String(data: result.stdoutData.prefix(200), encoding: .utf8) ?? "非 PNG 输出"
            throw ADBServiceError.commandFailed("截图失败：\(preview)")
        }

        let dirPath = (saveDirectory as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let safeName = deviceName
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "-")
        let fileName = "ADBShot_\(formatScreenshotTimestamp())_\(safeName).png"
        let fileURL = dirURL.appendingPathComponent(fileName)
        try pngData.write(to: fileURL, options: .atomic)

        if copyToClipboard {
            await MainActor.run {
                Self.writeScreenshotToPasteboard(pngData, pasteboard: .general)
            }
        }

        return fileURL
    }

    /// WHY: 只放一份 PNG。`writeObjects([NSImage])` 会把图片写成 tiff + png 多种
    /// representation，剪贴板查看器据此显示成两张图；直接用 `setData(.png)` 也会被
    /// AppKit 自动桥接出 tiff。用 `NSPasteboardItem` 只声明 `.png` 一种类型，
    /// 才能确保剪贴板里始终只有一张图片。兼容绝大多数粘贴目标。
    public static func writeScreenshotToPasteboard(_ pngData: Data, pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// 从 screencap 原始输出中提取 PNG 数据，兼容多屏设备在头部输出 `[Warning] ...` 的情况。
    static func extractPNGData(from rawData: Data) -> Data? {
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        if rawData.starts(with: pngSignature) {
            return rawData
        }
        guard let range = rawData.range(of: pngSignature) else {
            return nil
        }
        return rawData.subdata(in: range.lowerBound..<rawData.endIndex)
    }

    public static func getForegroundActivity(adbPath: String, serial: String) async throws -> String {
        let cmd = """
        dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp';
        echo "__ACT__";
        dumpsys activity activities 2>/dev/null | grep -E 'topResumedActivity|mResumedActivity' | head -n 4
        """
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
        return parseForegroundActivity(from: result.stdout) ?? "未检测到前台 Activity（可能处于锁屏或桌面）"
    }

    public static func parseForegroundActivity(from output: String) -> String? {
        let pattern = #"([a-zA-Z0-9_\.]+/[a-zA-Z0-9_\.$]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.contains("=null") { continue }
            if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                return String(line[range])
            }
        }
        return nil
    }

    public static func enableWirelessDebugging(adbPath: String, serial: String, ipAddress: String, port: Int = 5555) async throws -> String {
        let tcpResult = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "tcpip", "\(port)"],
            timeout: 15
        )
        guard tcpResult.isSuccess else {
            throw ADBServiceError.commandFailed(tcpResult.combinedOutput)
        }

        // WHY: 设备切换 adbd 到 tcpip 模式需要短暂重启守护进程，立即 connect 容易偶发连接被拒。
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        let target = "\(ipAddress):\(port)"
        return try await connectWireless(adbPath: adbPath, address: target)
    }

    public static func connectWireless(adbPath: String, address: String) async throws -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ADBServiceError.commandFailed("请输入 IP 地址")
        }
        let target = trimmed.contains(":") ? trimmed : "\(trimmed):5555"
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["connect", target],
            timeout: 15
        )
        let output = result.combinedOutput
        if !result.isSuccess || output.lowercased().contains("failed") || output.lowercased().contains("cannot connect") || output.lowercased().contains("unable to connect") {
            throw ADBServiceError.commandFailed(output.isEmpty ? "无法连接到 \(target)" : output)
        }
        return target
    }

    public static func disconnectWireless(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["disconnect", serial],
            timeout: 10
        )
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
    }

    public static func launchScrcpy(adbPath: String?, scrcpyPath: String, serial: String, deviceName: String) throws {
        let env = BinaryLocator.environmentWithBinaryPaths(adbPath: adbPath, scrcpyPath: scrcpyPath)
        try ProcessRunner.launchDetached(
            executablePath: scrcpyPath,
            arguments: ["-s", serial, "--window-title", deviceName],
            environment: env
        )
    }

    public static func reboot(adbPath: String, serial: String, mode: String? = nil) async throws {
        var args = ["-s", serial, "reboot"]
        if let mode, !mode.isEmpty {
            args.append(mode)
        }
        let result = try await ProcessRunner.run(executablePath: adbPath, arguments: args, timeout: 15)
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
    }

    public static func openDeviceSettings(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "am", "start", "-a", "android.settings.SETTINGS"],
            timeout: 10
        )
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
    }

    public static func wakeAndUnlock(adbPath: String, serial: String) async throws {
        // WHY: 224 (KEYCODE_WAKEUP) 幂等唤醒屏幕，已亮屏时不会误熄屏；
        // `wm dismiss-keyguard` 在无锁屏密码时直接进入桌面，有密码时唤起解锁输入页。
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "input keyevent 224 && sleep 0.2 && (wm dismiss-keyguard 2>/dev/null || true)"],
            timeout: 10
        )
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
    }

    public static func sleepScreen(adbPath: String, serial: String) async throws {
        // WHY: 223 (KEYCODE_SLEEP) 幂等休眠熄屏，避免使用 26 (KEYCODE_POWER) 在已熄屏时误亮屏。
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "input", "keyevent", "223"],
            timeout: 10
        )
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput)
        }
    }

    public static func restartServer(adbPath: String) async throws {
        _ = try? await ProcessRunner.run(executablePath: adbPath, arguments: ["kill-server"], timeout: 8)
        let start = try await ProcessRunner.run(executablePath: adbPath, arguments: ["start-server"], timeout: 15)
        if !start.isSuccess {
            throw ADBServiceError.commandFailed(start.combinedOutput)
        }
    }

    // MARK: - 内部解析辅助

    private static func splitSections(_ text: String, markers: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var currentMarker: String?
        var buffer: [String] = []
        let markerSet = Set(markers)

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if markerSet.contains(trimmed) {
                if let currentMarker {
                    result[currentMarker] = buffer.joined(separator: "\n")
                }
                currentMarker = trimmed
                buffer.removeAll(keepingCapacity: true)
            } else if currentMarker != nil {
                buffer.append(rawLine)
            }
        }
        if let currentMarker {
            result[currentMarker] = buffer.joined(separator: "\n")
        }
        return result
    }

    private static func cleanSingleLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return value
    }

    private static func parseResolution(from text: String) -> String? {
        // 优先 Override size，否则 Physical size
        var physical: String?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = trimmed.splitPrefix("Override size:") {
                return value.trimmingCharacters(in: .whitespaces)
            }
            if let value = trimmed.splitPrefix("Physical size:") {
                physical = value.trimmingCharacters(in: .whitespaces)
            }
        }
        return physical
    }

    private static func parseBattery(from text: String) -> (Int?, Bool) {
        var level: Int?
        var charging = false
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let val = trimmed.splitPrefix("level:"), let num = Int(val.trimmingCharacters(in: .whitespaces)) {
                level = num
            } else if trimmed == "AC powered: true" || trimmed == "USB powered: true" || trimmed == "Wireless powered: true" {
                charging = true
            } else if trimmed == "status: 2" {
                charging = true
            }
        }
        return (level, charging)
    }

    private static func parseIPAddress(primary: String, fallbackRoute: String) -> String? {
        let inetPattern = #"inet\s+(\d{1,3}(?:\.\d{1,3}){3})/"#
        if let regex = try? NSRegularExpression(pattern: inetPattern),
           let match = regex.firstMatch(in: primary, range: NSRange(primary.startIndex..., in: primary)),
           let range = Range(match.range(at: 1), in: primary) {
            return String(primary[range])
        }

        let routePattern = #"src\s+(\d{1,3}(?:\.\d{1,3}){3})"#
        if let regex = try? NSRegularExpression(pattern: routePattern),
           let match = regex.firstMatch(in: fallbackRoute, range: NSRange(fallbackRoute.startIndex..., in: fallbackRoute)),
           let range = Range(match.range(at: 1), in: fallbackRoute) {
            return String(fallbackRoute[range])
        }
        return nil
    }
}

private extension String {
    func splitPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
