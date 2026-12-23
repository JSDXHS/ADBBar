import Foundation

public struct TranslatedADBError: Equatable, Sendable {
    public let friendlyMessage: String
    public let suggestedAction: TransferAction?
    public let extractedPackageName: String?

    public init(
        friendlyMessage: String,
        suggestedAction: TransferAction? = nil,
        extractedPackageName: String? = nil
    ) {
        self.friendlyMessage = friendlyMessage
        self.suggestedAction = suggestedAction
        self.extractedPackageName = extractedPackageName
    }
}

public enum ADBErrorTranslator {
    public static func translateInstallError(
        rawOutput: String,
        knownPackageName: String? = nil,
        options: InstallOptions
    ) -> TranslatedADBError {
        let pkg = knownPackageName ?? extractPackageName(from: rawOutput)

        if rawOutput.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE")
            || rawOutput.contains("INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES") {
            let action: TransferAction? = pkg.map { .uninstallAndRetry(packageName: $0) }
            let pkgTip = pkg.map { "（\($0)）" } ?? ""
            return TranslatedADBError(
                friendlyMessage: "签名与手机已安装版本冲突\(pkgTip)，无法直接覆盖安装",
                suggestedAction: action,
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_VERSION_DOWNGRADE") {
            if !options.allowDowngrade {
                return TranslatedADBError(
                    friendlyMessage: "新包版本号低于手机已安装版本，已拦截降级安装",
                    suggestedAction: .enableDowngradeAndRetry,
                    extractedPackageName: pkg
                )
            }
            let action: TransferAction? = pkg.map { .uninstallAndRetry(packageName: $0) }
            return TranslatedADBError(
                friendlyMessage: "系统禁止降级覆盖安装（部分非 Debug 包不支持 -d 参数）",
                suggestedAction: action,
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_TEST_ONLY") {
            return TranslatedADBError(
                friendlyMessage: "这是一个 testOnly 测试包，需要附加 -t 参数才允许安装",
                suggestedAction: .retryWithTestOnly,
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_INSUFFICIENT_STORAGE") {
            return TranslatedADBError(
                friendlyMessage: "手机存储空间不足，请清理空间后重试",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_NO_MATCHING_ABIS") {
            return TranslatedADBError(
                friendlyMessage: "APK 的原生库架构（ABI）与当前设备 CPU 不兼容",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_OLDER_SDK") {
            return TranslatedADBError(
                friendlyMessage: "设备 Android 系统版本过低，低于 APK 要求的最低版本（minSdk）",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_NEWER_SDK") {
            return TranslatedADBError(
                friendlyMessage: "设备 Android 系统版本高于 APK 允许的最大版本",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_USER_RESTRICTED") {
            return TranslatedADBError(
                friendlyMessage: "被手机系统安全策略拦截，请在手机开发者选项开启「USB 安装」并在弹窗中点击允许",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_PARSE_FAILED_NO_CERTIFICATES") {
            return TranslatedADBError(
                friendlyMessage: "APK 未签名或签名信息损坏，无法安装",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_ALREADY_EXISTS") {
            return TranslatedADBError(
                friendlyMessage: "设备已存在该应用，请勾选底部的「-r 覆盖安装」开关后重试",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_INVALID_APK") || rawOutput.contains("INSTALL_PARSE_FAILED_NOT_APK") {
            return TranslatedADBError(
                friendlyMessage: "APK 文件已损坏或格式不完整，请检查安装包",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_GRANT_RUNTIME_PERMISSIONS")
            || rawOutput.contains("INSTALL_GRANT_ALL_REQUESTED_PERMISSIONS") {
            return TranslatedADBError(
                friendlyMessage: "设备禁止 -g 自动授予运行时权限，请在手机开启「USB 调试（安全设置）」或关闭 -g 开关后重试",
                extractedPackageName: pkg
            )
        }

        if rawOutput.contains("INSTALL_FAILED_INTERNAL_ERROR") {
            return TranslatedADBError(
                friendlyMessage: "系统安装器内部异常，建议重启手机调试开关或重新连接后再试",
                extractedPackageName: pkg
            )
        }

        if let common = translateCommonConnectionError(rawOutput: rawOutput) {
            return TranslatedADBError(friendlyMessage: common, extractedPackageName: pkg)
        }

        let summary = firstMeaningfulLine(from: rawOutput) ?? "安装失败，请展开查看原始日志"
        return TranslatedADBError(friendlyMessage: summary, extractedPackageName: pkg)
    }

    public static func translatePushError(rawOutput: String) -> String {
        if let common = translateCommonConnectionError(rawOutput: rawOutput) {
            return common
        }
        if rawOutput.contains("Read-only file system") {
            return "目标路径为只读文件系统，无法写入"
        }
        if rawOutput.contains("Permission denied") {
            return "没有目标目录的写入权限，请尝试推送到 /sdcard/Download/"
        }
        if rawOutput.contains("No space left on device") {
            return "设备存储空间已满，无法继续写入"
        }
        return firstMeaningfulLine(from: rawOutput) ?? "文件推送失败，请展开查看原始日志"
    }

    public static func extractPackageName(from rawOutput: String) -> String? {
        let patterns = [
            #"Package\s+([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)\s+signatures"#,
            #"package[:=\s]+([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: rawOutput, range: NSRange(rawOutput.startIndex..., in: rawOutput)),
               let range = Range(match.range(at: 1), in: rawOutput) {
                return String(rawOutput[range])
            }
        }
        return nil
    }

    private static func translateCommonConnectionError(rawOutput: String) -> String? {
        if rawOutput.contains("device unauthorized") {
            return "设备未授权，请在手机上确认「允许 USB 调试」"
        }
        if rawOutput.contains("device offline") {
            return "设备处于离线状态，请重新插拔数据线或重连 Wi-Fi"
        }
        if rawOutput.contains("not found") || rawOutput.contains("no devices") {
            return "未找到目标设备，可能已断开连接"
        }
        return nil
    }

    private static func firstMeaningfulLine(from rawOutput: String) -> String? {
        let lines = rawOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.first { $0.contains("Failure") || $0.contains("Error") || $0.contains("adb:") } ?? lines.first
    }
}
