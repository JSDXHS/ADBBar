import Foundation

extension ADBService {
    // MARK: - 前台应用治理

    public static func forceStopAndRelaunchApp(adbPath: String, serial: String, packageName: String) async throws -> ProcessResult {
        let stopResult = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "am force-stop \(shellSingleQuoted(packageName))"],
            timeout: 10
        )
        guard stopResult.isSuccess else {
            throw ADBServiceError.commandFailed(stopResult.combinedOutput.isEmpty ? "强杀进程失败" : stopResult.combinedOutput)
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        return try await launchApp(adbPath: adbPath, serial: serial, packageName: packageName)
    }

    public static func clearAppData(adbPath: String, serial: String, packageName: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "pm clear \(shellSingleQuoted(packageName))"],
            timeout: 20
        )
        let output = result.combinedOutput
        guard result.isSuccess && output.localizedCaseInsensitiveContains("success") else {
            throw ADBServiceError.commandFailed(output.isEmpty ? "清除应用数据失败" : output)
        }
    }

    public static func openAppDetailsSettings(adbPath: String, serial: String, packageName: String) async throws {
        let uri = "package:\(packageName)"
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: [
                "-s", serial, "shell",
                "am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d \(shellSingleQuoted(uri))"
            ],
            timeout: 10
        )
        if !result.isSuccess || result.combinedOutput.contains("Error:") {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "无法打开应用详情页" : result.combinedOutput)
        }
    }

    public static func simulateBackgroundProcessKill(adbPath: String, serial: String, packageName: String) async throws {
        // WHY: `am kill` 仅回收后台可安全杀死的进程；必须先发 HOME 键退后台并留出 onSaveInstanceState 时间窗口。
        let quotedPkg = shellSingleQuoted(packageName)
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "input keyevent 3 && sleep 0.35 && am kill \(quotedPkg)"],
            timeout: 10
        )
        if !result.isSuccess {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "模拟后台回收失败" : result.combinedOutput)
        }
    }

    public static func extractInstalledAPK(
        adbPath: String,
        serial: String,
        packageName: String,
        saveDirectory: String
    ) async throws -> ExportedAPKResult {
        let pathResult = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "pm path \(shellSingleQuoted(packageName))"],
            timeout: 15
        )
        guard pathResult.isSuccess else {
            throw ADBServiceError.commandFailed(pathResult.combinedOutput.isEmpty ? "读取 APK 路径失败" : pathResult.combinedOutput)
        }

        let remotePaths = parsePackagePaths(from: pathResult.stdout)
        guard !remotePaths.isEmpty else {
            throw ADBServiceError.commandFailed("未找到 \(packageName) 对应的已安装 APK 路径")
        }

        let dirPath = (saveDirectory as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let safePkg = packageName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let timestamp = formatScreenshotTimestamp()

        if remotePaths.count == 1, let remotePath = remotePaths.first {
            let destURL = dirURL.appendingPathComponent("\(safePkg)_\(timestamp).apk")
            let pullResult = try await ProcessRunner.run(
                executablePath: adbPath,
                arguments: ["-s", serial, "pull", remotePath, destURL.path],
                timeout: 120
            )
            guard pullResult.isSuccess else {
                throw ADBServiceError.commandFailed(pullResult.combinedOutput.isEmpty ? "拉取 APK 失败" : pullResult.combinedOutput)
            }
            return ExportedAPKResult(packageName: packageName, savedURL: destURL, fileCount: 1, isSplitArchive: false)
        }

        let splitDirURL = dirURL.appendingPathComponent("\(safePkg)_\(timestamp)_splits", isDirectory: true)
        try FileManager.default.createDirectory(at: splitDirURL, withIntermediateDirectories: true)

        do {
            for remotePath in remotePaths {
                let fileName = (remotePath as NSString).lastPathComponent
                let destURL = splitDirURL.appendingPathComponent(fileName)
                let pullResult = try await ProcessRunner.run(
                    executablePath: adbPath,
                    arguments: ["-s", serial, "pull", remotePath, destURL.path],
                    timeout: 120
                )
                guard pullResult.isSuccess else {
                    throw ADBServiceError.commandFailed(pullResult.combinedOutput.isEmpty ? "拉取分包 \(fileName) 失败" : pullResult.combinedOutput)
                }
            }
        } catch {
            // WHY: 分包拉取中途失败时删除残缺目录，避免在用户导出目录留下无法安装的半成品。
            try? FileManager.default.removeItem(at: splitDirURL)
            throw error
        }

        return ExportedAPKResult(
            packageName: packageName,
            savedURL: splitDirURL,
            fileCount: remotePaths.count,
            isSplitArchive: true
        )
    }

    public static func parsePackagePaths(from output: String) -> [String] {
        var paths: [String] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let path = line.splitPrefix("package:")?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                paths.append(path)
            }
        }
        return paths
    }

    // MARK: - 联调与跨端提效

    public static func setHTTPProxy(adbPath: String, serial: String, host: String, port: Int) async throws -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw ADBServiceError.commandFailed("请先输入代理主机 IP 或域名")
        }
        guard !trimmedHost.contains(":"), trimmedHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw ADBServiceError.commandFailed("代理主机只能填写 IP 或域名（请勿包含端口或空格）")
        }
        guard (1...65535).contains(port) else {
            throw ADBServiceError.commandFailed("端口号需在 1~65535 之间")
        }
        let target = "\(trimmedHost):\(port)"
        // WHY: `adb shell` 会交由设备端 `/system/bin/sh` 再次解析参数，使用单引号转义可避免主机字符串中的特殊字符被 shell 解释。
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "settings put global http_proxy \(shellSingleQuoted(target))"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "设置全局代理失败" : result.combinedOutput)
        }
        return target
    }

    public static func clearHTTPProxy(adbPath: String, serial: String) async throws {
        // GOTCHA: 真机（MIUI V140 / Android 12）实测写入 `:0` 会同步清空 global_http_proxy_host 与 port；
        // 直接 delete http_proxy 会导致读取返回字面量 "null"，因此仅当 host 仍有残留时再做兜底清理并回写 `:0`。
        let script = """
        settings put global http_proxy :0
        host=$(settings get global global_http_proxy_host 2>/dev/null)
        if [ -n "$host" ] && [ "$host" != "null" ]; then
          settings delete global global_http_proxy_host >/dev/null 2>&1 || true
          settings delete global global_http_proxy_port >/dev/null 2>&1 || true
          settings delete global global_http_proxy_exclusion_list >/dev/null 2>&1 || true
          settings put global http_proxy :0
        fi
        """
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "清除全局代理失败" : result.combinedOutput)
        }
    }

    public static func openDeepLink(adbPath: String, serial: String, uri: String) async throws -> DeepLinkLaunchResult {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ADBServiceError.commandFailed("请输入要跳转的 DeepLink / Scheme 链接")
        }
        // WHY: `adb shell` 参数会交由设备端 `/system/bin/sh` 二次解析，含 `&`/`?`/`$` 的 URL 必须单引号转义以防参数被截断。
        let cmd = "am start -W -a android.intent.action.VIEW -d \(shellSingleQuoted(trimmed))"
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 15
        )
        let output = result.combinedOutput
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(output.isEmpty ? "路由跳转命令执行失败" : output)
        }
        return try parseDeepLinkLaunchOutput(output, uri: trimmed)
    }

    public static func parseDeepLinkLaunchOutput(_ output: String, uri: String) throws -> DeepLinkLaunchResult {
        var activity: String?
        var totalTimeMs: Int?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Error:") || line.contains("Activity not started, unable to resolve Intent") {
                throw ADBServiceError.commandFailed(line)
            }
            if let value = line.splitPrefix("Activity:")?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                activity = value
            } else if let value = line.splitPrefix("TotalTime:")?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let ms = Int(value) {
                totalTimeMs = ms
            }
        }

        return DeepLinkLaunchResult(uri: uri, activity: activity, totalTimeMs: totalTimeMs, rawOutput: output)
    }

    public static func inputText(adbPath: String, serial: String, text: String, pressEnter: Bool = false) async throws {
        let script = try buildInputTextShellScript(text: text, pressEnter: pressEnter)
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 15
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "文本输入失败" : result.combinedOutput)
        }
    }

    public static func buildInputTextShellScript(text: String, pressEnter: Bool) throws -> String {
        guard !text.isEmpty else {
            throw ADBServiceError.commandFailed("请输入要发送到手机的文本")
        }

        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isPrintableASCII = (0x20...0x7E).contains(value)
            let isAllowedControl = value == 0x0A || value == 0x0D || value == 0x09
            guard isPrintableASCII || isAllowedControl else {
                throw ADBServiceError.commandFailed("暂仅支持英文、数字与常用符号直接穿透输入（Android 原生 input text 不支持中文），中文建议使用 scrcpy 投屏粘贴")
            }
        }

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
        let lines = normalized.components(separatedBy: "\n")

        var commands: [String] = []
        for (idx, line) in lines.enumerated() {
            if !line.isEmpty {
                // WHY: Android `input text` 将 `%s` 解析为空格；外层再做单引号转义避免 shell 破坏特殊符号。
                let encoded = line.replacingOccurrences(of: " ", with: "%s")
                commands.append("input text \(shellSingleQuoted(encoded))")
            }
            if idx < lines.count - 1 {
                commands.append("input keyevent 66")
            }
        }

        if pressEnter {
            commands.append("input keyevent 66")
        }

        guard !commands.isEmpty else {
            throw ADBServiceError.commandFailed("没有可输入的有效内容")
        }
        return commands.joined(separator: " && ")
    }

    public static func sendKeyEvent(adbPath: String, serial: String, keyCode: Int) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "input", "keyevent", "\(keyCode)"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "发送按键失败" : result.combinedOutput)
        }
    }

    public static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - 显示调节与深色模式

    public static func setNightMode(adbPath: String, serial: String, mode: DeviceNightMode) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "cmd", "uimode", "night", mode.cliArgument],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "切换深色模式失败" : result.combinedOutput)
        }
    }

    public static func setDisplayResolution(adbPath: String, serial: String, width: Int, height: Int) async throws -> String {
        let range = DisplayMetricsMath.minResolutionDimension...DisplayMetricsMath.maxResolutionDimension
        guard range.contains(width), range.contains(height) else {
            throw ADBServiceError.commandFailed("分辨率宽高需在 \(range.lowerBound)~\(range.upperBound) 像素之间")
        }
        let target = "\(width)x\(height)"
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "wm", "size", target],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "设置分辨率失败" : result.combinedOutput)
        }
        return target
    }

    public static func resetDisplayResolution(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "wm", "size", "reset"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "重置分辨率失败" : result.combinedOutput)
        }
    }

    public static func setDisplayDensity(adbPath: String, serial: String, densityDpi: Int) async throws -> Int {
        let range = DisplayMetricsMath.minDensityDpi...DisplayMetricsMath.maxDensityDpi
        guard range.contains(densityDpi) else {
            throw ADBServiceError.commandFailed("DPI 需在 \(range.lowerBound)~\(range.upperBound) 之间")
        }
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "wm", "density", "\(densityDpi)"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "设置显示密度失败" : result.combinedOutput)
        }
        return densityDpi
    }

    public static func resetDisplayDensity(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "wm", "density", "reset"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "重置显示密度失败" : result.combinedOutput)
        }
    }

    public static func resetDisplayOverrides(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "wm size reset && wm density reset"],
            timeout: 10
        )
        guard result.isSuccess else {
            throw ADBServiceError.commandFailed(result.combinedOutput.isEmpty ? "重置显示设置失败" : result.combinedOutput)
        }
    }
}
