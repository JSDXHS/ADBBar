import AppKit
import CryptoKit
import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V"))
            ? String(trimmed.dropFirst())
            : trimmed
        // 去掉 -beta.1 / +build 等后缀，只比较数字核心版本号。
        let core = stripped.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3,
              parts.count == core.split(separator: ".").count else {
            return nil
        }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var displayString: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let htmlURL: URL
    public let dmgURL: URL?
    public let dmgFileName: String?
    public let checksumsURL: URL?
    public let body: String?

    public init(
        version: SemanticVersion,
        tagName: String,
        htmlURL: URL,
        dmgURL: URL?,
        dmgFileName: String?,
        checksumsURL: URL?,
        body: String?
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.dmgURL = dmgURL
        self.dmgFileName = dmgFileName
        self.checksumsURL = checksumsURL
        self.body = body
    }

    /// 提取更新说明的前几行纯文本摘要，用于设置页紧凑展示。
    public var briefSummary: String? {
        guard let body else { return nil }
        let lines = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !lines.isEmpty else { return nil }
        return lines.prefix(3).joined(separator: "\n")
    }
}

public enum UpdateError: LocalizedError, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case rateLimited
    case noReleaseFound
    case invalidVersionTag(String)
    case missingDMGAsset(String)
    case checksumMismatch
    case mountFailed(String)
    case appBundleNotFoundInDMG
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "无法解析 GitHub Release 响应"
        case .httpStatus(let code):
            return "检查更新失败（HTTP \(code)）"
        case .rateLimited:
            return "GitHub API 请求频率受限，请稍后再试"
        case .noReleaseFound:
            return "暂未找到已发布的正式版本"
        case .invalidVersionTag(let tag):
            return "无法识别的版本号：\(tag)"
        case .missingDMGAsset(let arch):
            return "该版本未找到适配 \(arch) 的 DMG 安装包"
        case .checksumMismatch:
            return "安装包 SHA-256 校验未通过，已取消安装并删除文件"
        case .mountFailed(let detail):
            return "挂载 DMG 失败：\(detail)"
        case .appBundleNotFoundInDMG:
            return "DMG 中未找到 ADBBar.app"
        case .installFailed(let detail):
            return "自动安装失败：\(detail)"
        }
    }
}

public enum UpdateInstallOutcome: Equatable, Sendable {
    /// 已拉起后台替换脚本并准备重启当前应用。
    case scheduledRelaunch
    /// 当前运行路径不可原地替换（如开发版或无写权限），已改为打开 DMG 供手动拖入安装。
    case openedDMG(URL)
}

public enum UpdateService {
    public static let repositoryOwner = "JSDXHS"
    public static let repositoryName = "ADBBar"

    public static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repositoryOwner)/\(repositoryName)/releases/latest")!
    }

    public static var latestReleaseWebURL: URL {
        URL(string: "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/latest")!
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public static var isPackagedApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public static var currentVersionString: String? {
        guard isPackagedApp,
              let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static var currentVersion: SemanticVersion {
        currentVersionString.flatMap { SemanticVersion(parsing: $0) }
            ?? SemanticVersion(major: 0, minor: 0, patch: 0)
    }

    // MARK: - 检查更新

    public static func checkForUpdates(
        session: URLSession = .shared,
        targetArch: String = currentArch
    ) async throws -> ReleaseInfo {
        var request = URLRequest(url: latestReleaseAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ADBBar/\(currentVersion.displayString)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            return try parseLatestRelease(data: data, targetArch: targetArch)
        case 404:
            throw UpdateError.noReleaseFound
        case 403, 429:
            // WHY: 共享出口 IP / 代理容易触发 api.github.com 匿名 60 次/小时限流；
            // 回退到网页 /releases/latest 的 302 Location 仍可拿到最新 tag 与确定性下载链接。
            return try await fetchLatestReleaseViaRedirect(session: session, targetArch: targetArch)
        default:
            throw UpdateError.httpStatus(http.statusCode)
        }
    }

    public static func parseTagFromRedirectLocation(_ location: String) -> String? {
        guard let markerRange = location.range(of: "/releases/tag/") else { return nil }
        let tagPart = location[markerRange.upperBound...]
            .split(whereSeparator: { $0 == "?" || $0 == "#" || $0 == "/" })
            .first
            .map(String.init)
        guard let tag = tagPart, !tag.isEmpty else { return nil }
        return tag.removingPercentEncoding ?? tag
    }

    private static func fetchLatestReleaseViaRedirect(
        session: URLSession,
        targetArch: String
    ) async throws -> ReleaseInfo {
        let delegate = NoRedirectDelegate()
        let noRedirectSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { noRedirectSession.invalidateAndCancel() }

        var request = URLRequest(url: latestReleaseWebURL)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        request.setValue("ADBBar/\(currentVersion.displayString)", forHTTPHeaderField: "User-Agent")

        let (_, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.rateLimited
        }
        guard (300...399).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let tag = parseTagFromRedirectLocation(location) else {
            if http.statusCode == 404 {
                throw UpdateError.noReleaseFound
            }
            throw UpdateError.rateLimited
        }

        guard let version = SemanticVersion(parsing: tag) else {
            throw UpdateError.invalidVersionTag(tag)
        }

        let cleanVersion = version.displayString
        let dmgFileName = "ADBBar-\(cleanVersion)-\(targetArch).dmg"
        let baseDownload = "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/download/\(tag)"
        return ReleaseInfo(
            version: version,
            tagName: tag,
            htmlURL: URL(string: "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/tag/\(tag)")!,
            dmgURL: URL(string: "\(baseDownload)/\(dmgFileName)"),
            dmgFileName: dmgFileName,
            checksumsURL: URL(string: "\(baseDownload)/SHA256SUMS.txt"),
            body: nil
        )
    }

    public static func parseLatestRelease(data: Data, targetArch: String) throws -> ReleaseInfo {
        struct AssetDTO: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        struct ReleaseDTO: Decodable {
            let tagName: String
            let htmlURL: String
            let body: String?
            let assets: [AssetDTO]

            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
                case htmlURL = "html_url"
                case body
                case assets
            }
        }

        guard let dto = try? JSONDecoder().decode(ReleaseDTO.self, from: data),
              let htmlURL = URL(string: dto.htmlURL) else {
            throw UpdateError.invalidResponse
        }

        guard let version = SemanticVersion(parsing: dto.tagName) else {
            throw UpdateError.invalidVersionTag(dto.tagName)
        }

        let archSuffix = "-\(targetArch).dmg"
        let matchedDMG = dto.assets.first { $0.name.hasSuffix(archSuffix) }
            ?? dto.assets.first { $0.name.lowercased().hasSuffix(".dmg") }
        let checksumsAsset = dto.assets.first { $0.name == "SHA256SUMS.txt" }

        return ReleaseInfo(
            version: version,
            tagName: dto.tagName,
            htmlURL: htmlURL,
            dmgURL: matchedDMG.flatMap { URL(string: $0.browserDownloadURL) },
            dmgFileName: matchedDMG?.name,
            checksumsURL: checksumsAsset.flatMap { URL(string: $0.browserDownloadURL) },
            body: dto.body
        )
    }

    // MARK: - 下载与 SHA-256 校验

    public static func parseSHA256Checksum(from content: String, fileName: String) -> String? {
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let digest = String(parts[0]).lowercased()
            guard digest.count == 64 else { continue }
            var name = parts[1...].joined(separator: " ")
            if name.hasPrefix("*") {
                name.removeFirst()
            }
            if name == fileName {
                return digest
            }
        }
        return nil
    }

    public static func computeSHA256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func downloadAndVerifyDMG(
        release: ReleaseInfo,
        targetArch: String = currentArch,
        onProgress: @escaping @Sendable (Double) -> Void,
        onVerifying: @escaping @Sendable () -> Void
    ) async throws -> URL {
        guard let dmgURL = release.dmgURL, let fileName = release.dmgFileName else {
            throw UpdateError.missingDMGAsset(targetArch)
        }

        let updatesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.adbbar.app/updates", isDirectory: true)
        try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)

        let destinationURL = updatesDir.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destinationURL)

        let downloader = DMGDownloader(onProgress: onProgress)
        let downloadedTempURL = try await downloader.download(from: dmgURL)
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: downloadedTempURL, to: destinationURL)

        if let checksumsURL = release.checksumsURL {
            onVerifying()
            var req = URLRequest(url: checksumsURL)
            req.timeoutInterval = 15
            req.setValue("ADBBar/\(currentVersion.displayString)", forHTTPHeaderField: "User-Agent")
            let (sumsData, sumsResp) = try await URLSession.shared.data(for: req)
            if let http = sumsResp as? HTTPURLResponse, http.statusCode == 200,
               let sumsText = String(data: sumsData, encoding: .utf8),
               let expected = parseSHA256Checksum(from: sumsText, fileName: fileName) {
                let actual = try computeSHA256(fileURL: destinationURL)
                guard actual == expected else {
                    try? FileManager.default.removeItem(at: destinationURL)
                    throw UpdateError.checksumMismatch
                }
            }
        }

        return destinationURL
    }

    // MARK: - 挂载、替换并重启

    public static func canReplaceInPlace(appBundleURL: URL) -> Bool {
        guard appBundleURL.pathExtension == "app" else { return false }
        let parentDir = appBundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parentDir)
    }

    public static func installOrOpenDMG(
        dmgURL: URL,
        targetAppURL: URL = Bundle.main.bundleURL
    ) async throws -> UpdateInstallOutcome {
        guard canReplaceInPlace(appBundleURL: targetAppURL) else {
            NSWorkspace.shared.open(dmgURL)
            return .openedDMG(dmgURL)
        }

        let mountPoint = try await attachDMG(dmgURL)
        let sourceAppURL = mountPoint.appendingPathComponent("ADBBar.app")
        guard FileManager.default.fileExists(atPath: sourceAppURL.path) else {
            await detachDMG(mountPoint)
            throw UpdateError.appBundleNotFoundInDMG
        }

        // WHY: 正在运行的进程无法安全覆盖自身 bundle，因此写一个独立后台脚本，
        // 等待当前 PID 退出后再用 ditto 替换并重启，失败时自动从 backup 回滚。
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("adbbar_update_\(UUID().uuidString.prefix(8)).sh")
        let script = """
        #!/bin/sh
        PID="$1"
        SOURCE_APP="$2"
        TARGET_APP="$3"
        MOUNT_POINT="$4"
        DMG_PATH="$5"
        SCRIPT_PATH="$6"

        i=0
        while kill -0 "$PID" 2>/dev/null && [ $i -lt 50 ]; do
            sleep 0.2
            i=$((i + 1))
        done

        STAGING_APP="${TARGET_APP}.new"
        BACKUP_APP="${TARGET_APP}.bak"
        rm -rf "$STAGING_APP" "$BACKUP_APP"

        if /usr/bin/ditto "$SOURCE_APP" "$STAGING_APP"; then
            if [ -e "$TARGET_APP" ]; then
                mv "$TARGET_APP" "$BACKUP_APP" || {
                    rm -rf "$STAGING_APP"
                    /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
                    rm -f "$SCRIPT_PATH"
                    exit 1
                }
            fi
            if mv "$STAGING_APP" "$TARGET_APP"; then
                rm -rf "$BACKUP_APP"
            else
                if [ -e "$BACKUP_APP" ]; then
                    mv "$BACKUP_APP" "$TARGET_APP"
                fi
                rm -rf "$STAGING_APP"
                /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
                rm -f "$SCRIPT_PATH"
                exit 1
            fi
        else
            rm -rf "$STAGING_APP"
            /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
            rm -f "$SCRIPT_PATH"
            exit 1
        fi

        /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
        rm -f "$DMG_PATH" "$SCRIPT_PATH"
        /usr/bin/open "$TARGET_APP"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                scriptURL.path,
                "\(ProcessInfo.processInfo.processIdentifier)",
                sourceAppURL.path,
                targetAppURL.path,
                mountPoint.path,
                dmgURL.path,
                scriptURL.path
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return .scheduledRelaunch
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            await detachDMG(mountPoint)
            throw UpdateError.installFailed(error.localizedDescription)
        }
    }

    private static func attachDMG(_ dmgURL: URL) async throws -> URL {
        let result = try await ProcessRunner.run(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path],
            timeout: 30,
            decodeText: false
        )
        guard result.isSuccess else {
            throw UpdateError.mountFailed(result.combinedOutput)
        }
        guard let plist = try? PropertyListSerialization.propertyList(
            from: result.stdoutData,
            options: [],
            format: nil
        ) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw UpdateError.mountFailed("无法解析挂载信息")
        }
        for entity in entities {
            if let mountPath = entity["mount-point"] as? String, !mountPath.isEmpty {
                return URL(fileURLWithPath: mountPath, isDirectory: true)
            }
        }
        throw UpdateError.mountFailed("未找到挂载点")
    }

    private static func detachDMG(_ mountPoint: URL) async {
        _ = try? await ProcessRunner.run(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["detach", mountPoint.path, "-quiet"],
            timeout: 15
        )
    }
}

/// 阻止自动跟随 302 重定向，用于读取 `/releases/latest` 的 `Location` 头提取最新 tag。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// 负责在下载 DMG 时上报实时进度。
private final class DMGDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private let lock = NSLock()

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func download(from url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("ADBBar/\(UpdateService.currentVersion.displayString)", forHTTPHeaderField: "User-Agent")

        return try await withCheckedThrowingContinuation { continuation in
            self.lock.withLock {
                self.continuation = continuation
            }
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    private func finish(with result: Result<URL, Error>) {
        let cont: CheckedContinuation<URL, Error>? = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        session?.invalidateAndCancel()
        session = nil
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        onProgress(ratio)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(with: .failure(UpdateError.httpStatus(http.statusCode)))
            return
        }
        // GOTCHA: URLSession 会在 delegate 返回后立即清理 location，必须同步移动到自有临时文件。
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("adbbar_dl_\(UUID().uuidString.prefix(8)).dmg")
        do {
            try? FileManager.default.removeItem(at: tempCopy)
            try FileManager.default.moveItem(at: location, to: tempCopy)
            finish(with: .success(tempCopy))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }
}
