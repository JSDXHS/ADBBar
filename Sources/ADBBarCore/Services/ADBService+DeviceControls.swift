import AppKit
import Foundation

extension ADBService {
    // MARK: - 快捷工具

    public static func takeScreenshot(
        adbPath: String,
        serial: String,
        deviceName: String,
        saveDirectory: String,
        copyToClipboard: Bool,
        cleanStatusBar: Bool = false
    ) async throws -> URL {
        var previousDemoAllowed: String?
        if cleanStatusBar {
            previousDemoAllowed = await enterStatusBarDemoMode(adbPath: adbPath, serial: serial)
            // WHY: 等待 SystemUI 处理 Demo Mode 广播并完成状态栏重绘后再抓帧，避免截到切换中途的旧图标。
            try? await Task.sleep(nanoseconds: 350_000_000)
        }

        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(
                executablePath: adbPath,
                arguments: ["-s", serial, "exec-out", "screencap", "-p"],
                timeout: 20,
                decodeText: false
            )
        } catch {
            if cleanStatusBar {
                await exitStatusBarDemoMode(adbPath: adbPath, serial: serial, previousDemoAllowed: previousDemoAllowed)
            }
            throw error
        }

        if cleanStatusBar {
            await exitStatusBarDemoMode(adbPath: adbPath, serial: serial, previousDemoAllowed: previousDemoAllowed)
        }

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

    private static func enterStatusBarDemoMode(adbPath: String, serial: String) async -> String? {
        let script = """
        prev=$(settings get global sysui_demo_allowed 2>/dev/null)
        printf '__PREV__%s\\n' "$prev"
        settings put global sysui_demo_allowed 1 >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command enter >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1200 >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command battery -e level 100 -e plugged false >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command network -e wifi show -e level 4 >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command network -e mobile show -e datatype none -e level 4 >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command notifications -e visible false >/dev/null 2>&1 || true
        am broadcast -a com.android.systemui.demo -e command status -e volume hide -e bluetooth hide -e location hide -e alarm hide -e sync hide -e tty hide -e eri hide -e mute hide -e speakerphone hide -e zen hide >/dev/null 2>&1 || true
        """
        guard let result = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 8
        ) else {
            return nil
        }
        for line in result.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = trimmed.splitPrefix("__PREV__") {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func exitStatusBarDemoMode(adbPath: String, serial: String, previousDemoAllowed: String?) async {
        // GOTCHA: 必须在退出 Demo Mode 后按原值还原 sysui_demo_allowed，避免破坏用户原本未开启的开发者选项状态。
        let restoreCommand: String = {
            let prev = previousDemoAllowed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if prev.isEmpty || prev.lowercased() == "null" {
                return "settings delete global sysui_demo_allowed >/dev/null 2>&1 || true"
            }
            return "settings put global sysui_demo_allowed \(shellSingleQuoted(prev)) >/dev/null 2>&1 || true"
        }()
        let script = """
        am broadcast -a com.android.systemui.demo -e command exit >/dev/null 2>&1 || true
        \(restoreCommand)
        """
        _ = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 6
        )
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

    public static func openDeveloperOptions(adbPath: String, serial: String) async throws {
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", "am", "start", "-a", "android.settings.APPLICATION_DEVELOPMENT_SETTINGS"],
            timeout: 10
        )
        let output = result.combinedOutput
        if !result.isSuccess || output.contains("Error:") || output.contains("unable to resolve Intent") {
            let fallbackTip = output.isEmpty
                ? "无法直接打开开发者选项，请先在手机「关于手机」中连续点击版本号开启开发者模式"
                : output
            throw ADBServiceError.commandFailed(fallbackTip)
        }
    }

    public static func buildWakeAndUnlockScript(passcode: String?) throws -> String {
        guard let passcode, !passcode.isEmpty else {
            // WHY: 224 (KEYCODE_WAKEUP) 幂等唤醒屏幕，已亮屏时不会误熄屏；
            // `wm dismiss-keyguard` 在无锁屏密码时直接进入桌面，有密码时唤起解锁输入页。
            return "input keyevent 224 && sleep 0.2 && (wm dismiss-keyguard 2>/dev/null || true)"
        }

        let validated = try UnlockPasscodeStore.validatePasscode(passcode)
        let encoded = validated.replacingOccurrences(of: " ", with: "%s")
        let quotedPasscode = shellSingleQuoted(encoded)

        // WHY: 采用两段锁屏检测，严防对已解锁设备的前台 App 误输入密码；
        // 多行输出可能同时包含 `=true` 与 `=false`，因此必须优先匹配 `=true`（命中即继续解锁），仅在无 `=true` 且明确 `=false` 时退出。
        // 用 `&&` 串联 input text / sleep / 回车，避免 `sleep` 吞掉 `input text` 失败退出码。
        return """
        input keyevent 224 && sleep 0.3
        kg1=$(\(keyguardProbeSnippet))
        case "$kg1" in
          *showing=true*|*isKeyguardShowing=true*|*mShowingLockscreen=true*) ;;
          *showing=false*|*isKeyguardShowing=false*|*mShowingLockscreen=false*) exit 0 ;;
        esac
        wm dismiss-keyguard 2>/dev/null || true
        sleep 0.45
        kg2=$(\(keyguardProbeSnippet))
        case "$kg2" in
          *showing=true*|*isKeyguardShowing=true*|*mShowingLockscreen=true*) ;;
          *showing=false*|*isKeyguardShowing=false*|*mShowingLockscreen=false*) exit 0 ;;
        esac
        input text \(quotedPasscode) && sleep 0.15 && input keyevent 66
        """
    }

    public static func wakeAndUnlock(adbPath: String, serial: String, passcode: String? = nil) async throws {
        let script = try buildWakeAndUnlockScript(passcode: passcode)
        let result = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 12
        )
        if !result.isSuccess {
            let output = result.combinedOutput
            if output.contains("INJECT_EVENTS") || output.contains("SecurityException") {
                throw ADBServiceError.commandFailed("设备拒绝模拟输入，请在手机「开发者选项」中开启「USB 调试（安全设置）」")
            }
            // GOTCHA: 错误兜底绝不回显包含密码的命令脚本。
            throw ADBServiceError.commandFailed(output.isEmpty ? "亮屏解锁失败" : "亮屏解锁失败：\(output)")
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
}
