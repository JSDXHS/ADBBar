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
    public let physicalResolution: String?
    public let overrideResolution: String?
    public let physicalDensity: Int?
    public let overrideDensity: Int?
    public let nightMode: DeviceNightMode?
    public let ipAddress: String?
    public let httpProxy: String?
    public let isScreenOn: Bool?
    public let isKeyguardLocked: Bool?

    public init(
        manufacturer: String?,
        model: String?,
        androidVersion: String?,
        apiLevel: String?,
        batteryLevel: Int?,
        isCharging: Bool,
        resolution: String?,
        physicalResolution: String? = nil,
        overrideResolution: String? = nil,
        physicalDensity: Int? = nil,
        overrideDensity: Int? = nil,
        nightMode: DeviceNightMode? = nil,
        ipAddress: String?,
        httpProxy: String? = nil,
        isScreenOn: Bool?,
        isKeyguardLocked: Bool?
    ) {
        self.manufacturer = manufacturer
        self.model = model
        self.androidVersion = androidVersion
        self.apiLevel = apiLevel
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.resolution = resolution
        self.physicalResolution = physicalResolution
        self.overrideResolution = overrideResolution
        self.physicalDensity = physicalDensity
        self.overrideDensity = overrideDensity
        self.nightMode = nightMode
        self.ipAddress = ipAddress
        self.httpProxy = httpProxy
        self.isScreenOn = isScreenOn
        self.isKeyguardLocked = isKeyguardLocked
    }

    /// 局部更新缓存字段，避免未来新增属性时某处手工重建遗漏导致状态被静默清空。
    public func updating(
        resolution: String?? = nil,
        overrideResolution: String?? = nil,
        overrideDensity: Int?? = nil,
        nightMode: DeviceNightMode?? = nil,
        httpProxy: String?? = nil,
        isScreenOn: Bool?? = nil,
        isKeyguardLocked: Bool?? = nil
    ) -> DeviceDetailsPayload {
        DeviceDetailsPayload(
            manufacturer: manufacturer,
            model: model,
            androidVersion: androidVersion,
            apiLevel: apiLevel,
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            resolution: resolution ?? self.resolution,
            physicalResolution: physicalResolution,
            overrideResolution: overrideResolution ?? self.overrideResolution,
            physicalDensity: physicalDensity,
            overrideDensity: overrideDensity ?? self.overrideDensity,
            nightMode: nightMode ?? self.nightMode,
            ipAddress: ipAddress,
            httpProxy: httpProxy ?? self.httpProxy,
            isScreenOn: isScreenOn ?? self.isScreenOn,
            isKeyguardLocked: isKeyguardLocked ?? self.isKeyguardLocked
        )
    }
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
    static let keyguardProbeSnippet = #"kgd=$(dumpsys window policy 2>/dev/null | grep -A 3 'KeyguardServiceDelegate'); printf '%s\n' "$kgd"; case "$kgd" in *showing=*) ;; *) dumpsys window 2>/dev/null | grep -E 'isKeyguardShowing=|mShowingLockscreen=' | head -n 4 ;; esac"#

    private static let screenshotTimestampFormatterLock = NSLock()
    private static let screenshotTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    static func formatScreenshotTimestamp(_ date: Date = Date()) -> String {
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
        echo "__WMD__"; wm density 2>/dev/null;
        echo "__UIM__"; cmd uimode night 2>/dev/null;
        echo "__BAT__"; dumpsys battery 2>/dev/null | grep -E 'level:|status:|AC powered|USB powered|Wireless powered';
        echo "__IP__"; ip -f inet addr show wlan0 2>/dev/null | grep 'inet ';
        echo "__IP2__"; ip route 2>/dev/null | grep -E 'src [0-9]' | head -n 1;
        echo "__PWR__"; dumpsys power 2>/dev/null | grep -E 'mWakefulness=|Display Power:';
        echo "__KGD__"; \(keyguardProbeSnippet);
        echo "__PRX__"; settings get global http_proxy 2>/dev/null;
        echo "__PRXH__"; settings get global global_http_proxy_host 2>/dev/null;
        echo "__PRXP__"; settings get global global_http_proxy_port 2>/dev/null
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
            "__MFG__", "__MOD__", "__VER__", "__SDK__", "__WMS__", "__WMD__", "__UIM__",
            "__BAT__", "__IP__", "__IP2__", "__PWR__", "__KGD__",
            "__PRX__", "__PRXH__", "__PRXP__"
        ])

        let mfg = cleanSingleLine(sections["__MFG__"])
        let mod = cleanSingleLine(sections["__MOD__"])
        let ver = cleanSingleLine(sections["__VER__"])
        let sdk = cleanSingleLine(sections["__SDK__"])

        let resInfo = parseResolutionInfo(from: sections["__WMS__"] ?? "")
        let densityInfo = parseDensityInfo(from: sections["__WMD__"] ?? "")
        let nightMode = parseNightMode(from: sections["__UIM__"] ?? "")
        let (batteryLevel, isCharging) = parseBattery(from: sections["__BAT__"] ?? "")
        let ip = parseIPAddress(primary: sections["__IP__"] ?? "", fallbackRoute: sections["__IP2__"] ?? "")
        let screenState = parseScreenState(
            powerOutput: sections["__PWR__"] ?? "",
            keyguardOutput: sections["__KGD__"] ?? ""
        )
        let httpProxy = parseHTTPProxy(
            httpProxy: cleanSingleLine(sections["__PRX__"]),
            host: cleanSingleLine(sections["__PRXH__"]),
            port: cleanSingleLine(sections["__PRXP__"])
        )

        return DeviceDetailsPayload(
            manufacturer: mfg,
            model: mod,
            androidVersion: ver,
            apiLevel: sdk,
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            resolution: resInfo.effective,
            physicalResolution: resInfo.physical,
            overrideResolution: resInfo.override,
            physicalDensity: densityInfo.physical,
            overrideDensity: densityInfo.override,
            nightMode: nightMode,
            ipAddress: ip,
            httpProxy: httpProxy,
            isScreenOn: screenState.isScreenOn,
            isKeyguardLocked: screenState.isKeyguardLocked
        )
    }

    public static func parseHTTPProxy(httpProxy: String?, host: String?, port: String?) -> String? {
        if let raw = httpProxy?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.lowercased() != "null",
           raw != ":0",
           raw != "0",
           let colon = raw.lastIndex(of: ":") {
            let h = String(raw[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let p = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !h.isEmpty, let portNum = Int(p), (1...65535).contains(portNum) {
                return "\(h):\(portNum)"
            }
        }

        if let h = host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !h.isEmpty,
           h.lowercased() != "null",
           let p = port?.trimmingCharacters(in: .whitespacesAndNewlines),
           let portNum = Int(p),
           (1...65535).contains(portNum) {
            return "\(h):\(portNum)"
        }

        return nil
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

    public static func parseResolutionInfo(from text: String) -> (effective: String?, physical: String?, override: String?) {
        var physical: String?
        var override: String?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = trimmed.splitPrefix("Override size:") {
                let clean = value.trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty { override = clean }
            } else if let value = trimmed.splitPrefix("Physical size:") {
                let clean = value.trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty { physical = clean }
            }
        }
        return (override ?? physical, physical, override)
    }

    public static func parseDensityInfo(from text: String) -> (physical: Int?, override: Int?) {
        var physical: Int?
        var override: Int?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = trimmed.splitPrefix("Override density:"),
               let dpi = Int(value.trimmingCharacters(in: .whitespaces)) {
                override = dpi
            } else if let value = trimmed.splitPrefix("Physical density:"),
                      let dpi = Int(value.trimmingCharacters(in: .whitespaces)) {
                physical = dpi
            }
        }
        return (physical, override)
    }

    public static func parseNightMode(from text: String) -> DeviceNightMode? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let rawValue = line.splitPrefix("night mode:")?.trimmingCharacters(in: .whitespaces) else {
                continue
            }
            if rawValue == "yes" { return .yes }
            if rawValue == "no" { return .no }
            if rawValue == "auto" || rawValue.hasPrefix("custom") { return .auto }
        }
        return nil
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

extension String {
    func splitPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
