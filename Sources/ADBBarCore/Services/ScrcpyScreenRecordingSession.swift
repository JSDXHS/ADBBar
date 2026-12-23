import Foundation

/// 基于本机 `scrcpy --no-window --record` 的备用录屏会话。
/// 当设备 ROM 内置的 `screenrecord` 崩溃或缺失时自动接管，直接将 MP4 写入本机临时路径并在停止后移动到目标目录。
public final class ScrcpyScreenRecordingSession: ScreenRecordingSessionProtocol, @unchecked Sendable {
    /// `--no-window` 选项从 scrcpy 2.4 开始引入。
    public static let minimumSupportedVersion = ScrcpyVersion(major: 2, minor: 4)
    /// GOTCHA: scrcpy 4.0 在 macOS 上传入 `--time-limit` 会在 `run_timeout` 线程触发空指针崩溃（SIGSEGV）。
    public static let brokenTimeLimitVersion = ScrcpyVersion(major: 4, minor: 0)

    public let tempFileURL: URL
    public let scrcpyVersion: ScrcpyVersion
    public let skippedTimeLimitForBuggyVersion: Bool

    private let process: Process
    private let lock = NSLock()

    private var stopRequested = false
    private var cancelRequested = false
    private var shouldNotifyUnexpectedExit = false
    private var outputLines: [String] = []
    private var exitStatus: Int32?
    private var exitWaiters: [(Int32) -> Void] = []
    private var didCleanupTempFile = false

    private let onUnexpectedExit: @Sendable (Int32, String) -> Void

    private init(
        tempFileURL: URL,
        scrcpyVersion: ScrcpyVersion,
        skippedTimeLimitForBuggyVersion: Bool,
        process: Process,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) {
        self.tempFileURL = tempFileURL
        self.scrcpyVersion = scrcpyVersion
        self.skippedTimeLimitForBuggyVersion = skippedTimeLimitForBuggyVersion
        self.process = process
        self.onUnexpectedExit = onUnexpectedExit
    }

    public var disablesAutoTimeLimit: Bool {
        skippedTimeLimitForBuggyVersion
    }

    public func translateUnexpectedExitError(_ output: String, exitCode: Int32) -> String {
        Self.translateScrcpyError(output, exitCode: exitCode, version: scrcpyVersion)
    }

    /// 校验 scrcpy 可执行路径与版本输出，并返回非空路径、解析后的版本及是否需要跳过 `--time-limit`。
    static func validateScrcpyAvailability(
        scrcpyPath: String?,
        versionOutput: String?,
        versionCommandSucceeded: Bool,
        options: ScreenRecordingOptions,
        nativeErrorSummary: String
    ) throws -> (path: String, version: ScrcpyVersion, skippedTimeLimitForBuggyVersion: Bool) {
        guard let scrcpyPath, !scrcpyPath.isEmpty else {
            throw ScreenRecorderError.commandFailed(
                "\(nativeErrorSummary)；未检测到 scrcpy 备用录屏，可执行 `brew install scrcpy` 安装后重试"
            )
        }

        guard versionCommandSucceeded,
              let versionOutput,
              let version = ScreenRecorderService.parseScrcpyVersion(from: versionOutput) else {
            throw ScreenRecorderError.commandFailed(
                "\(nativeErrorSummary)；尝试切换 scrcpy 备用录屏失败（无法读取 scrcpy 版本，请检查 scrcpy 安装是否完整）"
            )
        }

        if version < minimumSupportedVersion {
            throw ScreenRecorderError.commandFailed(
                "\(nativeErrorSummary)；本机 scrcpy（v\(version.displayString)）版本过低，不支持无窗口录屏（需 >= \(minimumSupportedVersion.displayString)），请执行 `brew upgrade scrcpy` 后重试"
            )
        }

        let isBuggyTimeLimit = (version == brokenTimeLimitVersion && options.timeLimit.rawValue > 0)
        return (scrcpyPath, version, isBuggyTimeLimit)
    }

    public static func start(
        scrcpyPath: String?,
        adbPath: String,
        serial: String,
        deviceResolution: String?,
        options: ScreenRecordingOptions,
        nativeErrorSummary: String,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> ScrcpyScreenRecordingSession {
        let versionResult: ProcessResult?
        if let scrcpyPath, !scrcpyPath.isEmpty {
            versionResult = try? await ProcessRunner.run(
                executablePath: scrcpyPath,
                arguments: ["--version"],
                timeout: 5
            )
        } else {
            versionResult = nil
        }

        let (validatedPath, version, isBuggyTimeLimit) = try validateScrcpyAvailability(
            scrcpyPath: scrcpyPath,
            versionOutput: versionResult?.combinedOutput,
            versionCommandSucceeded: versionResult?.isSuccess == true,
            options: options,
            nativeErrorSummary: nativeErrorSummary
        )
        let allowTimeLimit = !isBuggyTimeLimit

        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let tempFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("adbbar_scrcpy_\(hex).mp4")
        try? FileManager.default.removeItem(at: tempFileURL)

        let args = ScreenRecorderService.buildScrcpyRecordArguments(
            serial: serial,
            options: options,
            deviceResolution: deviceResolution,
            outputPath: tempFileURL.path,
            allowTimeLimit: allowTimeLimit
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: validatedPath)
        process.arguments = args
        // GOTCHA: GUI 应用启动时 PATH 可能不含 Homebrew 路径，必须显式传入 ADB 环境变量确保 scrcpy 复用当前 adb。
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = adbPath
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let session = ScrcpyScreenRecordingSession(
            tempFileURL: tempFileURL,
            scrcpyVersion: version,
            skippedTimeLimitForBuggyVersion: isBuggyTimeLimit,
            process: process,
            onUnexpectedExit: onUnexpectedExit
        )

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let outLineBuffer = StreamLineBuffer()
        let errLineBuffer = StreamLineBuffer()

        // GOTCHA: 必须在 process.run() 之前挂载 readabilityHandler，并复用行缓冲避免跨 chunk 截断报错行。
        outHandle.readabilityHandler = { [weak session] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if let tail = outLineBuffer.flushRemaining() {
                    session?.consumeOutputLine(tail)
                }
            } else {
                for line in outLineBuffer.append(chunk) {
                    session?.consumeOutputLine(line)
                }
            }
        }

        errHandle.readabilityHandler = { [weak session] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if let tail = errLineBuffer.flushRemaining() {
                    session?.consumeOutputLine(tail)
                }
            } else {
                for line in errLineBuffer.append(chunk) {
                    session?.consumeOutputLine(line)
                }
            }
        }

        process.terminationHandler = { [weak session] proc in
            // GOTCHA: 不能调用 readDataToEndOfFile()——若 scrcpy 派生的子进程（如 adb）继承了管道写端 fd，
            // 会永久阻塞 terminationHandler；改用 O_NONBLOCK 循环排空内核缓冲区已写入的尾部字节后再 flush。
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            Self.drainRemainingNonBlocking(from: outHandle, into: outLineBuffer) { line in
                session?.consumeOutputLine(line)
            }
            Self.drainRemainingNonBlocking(from: errHandle, into: errLineBuffer) { line in
                session?.consumeOutputLine(line)
            }
            session?.handleProcessTerminated(status: proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            session.removeTempFileIfNeeded()
            throw ScreenRecorderError.commandFailed("启动 scrcpy 备用录屏失败：\(error.localizedDescription)")
        }

        // WHY: scrcpy 需要推送 scrcpy-server 并建立视频流连接，等待 800ms 观察期以尽早捕捉启动期报错或崩溃。
        try? await Task.sleep(nanoseconds: 800_000_000)

        if Task.isCancelled {
            await session.cancel()
            throw CancellationError()
        }

        if let earlyStatus = session.currentExitStatus() {
            let output = session.combinedOutput()
            session.removeTempFileIfNeeded()
            throw ScreenRecorderError.commandFailed(
                translateScrcpyError(output, exitCode: earlyStatus, version: version)
            )
        }

        session.enableUnexpectedExitNotifications()
        return session
    }

    public func stopAndPull(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        markStopRequested()

        if currentExitStatus() == nil, process.isRunning {
            // WHY: 向 scrcpy 发送 SIGINT（等同 Ctrl+C）让其优雅写入 MP4 moov 原子并正常退出。
            kill(process.processIdentifier, SIGINT)
            let exited = await waitForProcessExit(timeout: 8.0)
            if !exited, process.isRunning {
                process.terminate()
                _ = await waitForProcessExit(timeout: 2.0)
            }
        }

        try? await Task.sleep(nanoseconds: 150_000_000)
        return try finalizeOutputFile(saveDirectory: saveDirectory, deviceName: deviceName, onPulling: onPulling)
    }

    public func finishAfterNaturalExit(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        markStopRequested()
        try? await Task.sleep(nanoseconds: 150_000_000)
        return try finalizeOutputFile(saveDirectory: saveDirectory, deviceName: deviceName, onPulling: onPulling)
    }

    public func cancel() async {
        markCancelRequested()
        if currentExitStatus() == nil, process.isRunning {
            kill(process.processIdentifier, SIGINT)
            let exited = await waitForProcessExit(timeout: 2.5)
            if !exited, process.isRunning {
                process.terminate()
            }
        }
        removeTempFileIfNeeded()
    }

    public func cleanupRemoteOnly() async {
        removeTempFileIfNeeded()
    }

    public func terminateImmediatelyForAppExit() {
        lock.lock()
        cancelRequested = true
        shouldNotifyUnexpectedExit = false
        lock.unlock()

        if process.isRunning {
            process.terminate()
        }
        removeTempFileIfNeeded()
    }

    // MARK: - 内部实现

    private func finalizeOutputFile(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) throws -> (url: URL, fileSize: Int64) {
        onPulling()

        let fm = FileManager.default
        guard fm.fileExists(atPath: tempFileURL.path) else {
            throw ScreenRecorderError.emptyRecordingFile
        }

        let attrs = try? fm.attributesOfItem(atPath: tempFileURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            removeTempFileIfNeeded()
            throw ScreenRecorderError.emptyRecordingFile
        }

        let outputURL = ScreenRecorderService.makeLocalOutputURL(
            directory: saveDirectory,
            deviceName: deviceName
        )
        let dirURL = outputURL.deletingLastPathComponent()
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        do {
            try fm.moveItem(at: tempFileURL, to: outputURL)
        } catch {
            // 跨卷（如 /var/folders 到外置磁盘）时退回到 copy + remove
            try fm.copyItem(at: tempFileURL, to: outputURL)
            removeTempFileIfNeeded()
        }
        lock.withLock { didCleanupTempFile = true }

        return (outputURL, fileSize)
    }

    private func removeTempFileIfNeeded() {
        let shouldRemove: Bool = lock.withLock {
            guard !didCleanupTempFile else { return false }
            didCleanupTempFile = true
            return true
        }
        if shouldRemove {
            try? FileManager.default.removeItem(at: tempFileURL)
        }
    }

    static func translateScrcpyError(_ rawOutput: String, exitCode: Int32, version: ScrcpyVersion) -> String {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if exitCode == 139 || exitCode == 11 {
            return "scrcpy（v\(version.displayString)）录屏时发生崩溃，建议执行 `brew upgrade scrcpy` 升级后重试"
        }
        if lower.contains("unknown option") || lower.contains("unrecognized option") {
            return "本机 scrcpy（v\(version.displayString)）不支持部分录屏参数，请执行 `brew upgrade scrcpy` 升级后重试"
        }
        if !trimmed.isEmpty {
            return "scrcpy 备用录屏失败（退出码 \(exitCode)）：\(trimmed)"
        }
        return "scrcpy 备用录屏意外中止（退出码 \(exitCode)）"
    }

    private static func drainRemainingNonBlocking(
        from handle: FileHandle,
        into buffer: StreamLineBuffer,
        onLine: (String) -> Void
    ) {
        let fd = handle.fileDescriptor
        if fd >= 0 {
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            var temp = [UInt8](repeating: 0, count: 4096)
            while true {
                let bytesRead = read(fd, &temp, temp.count)
                if bytesRead > 0 {
                    for line in buffer.append(Data(temp[..<bytesRead])) {
                        onLine(line)
                    }
                } else {
                    break
                }
            }
        }
        if let tail = buffer.flushRemaining() {
            onLine(tail)
        }
    }

    private func consumeOutputLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        outputLines.append(trimmed)
        if outputLines.count > 120 {
            outputLines.removeFirst(outputLines.count - 120)
        }
        lock.unlock()
    }

    private func handleProcessTerminated(status: Int32) {
        let waiters: [(Int32) -> Void]
        let notify: Bool
        let output: String

        lock.lock()
        exitStatus = status
        waiters = exitWaiters
        exitWaiters.removeAll()
        notify = shouldNotifyUnexpectedExit && !stopRequested && !cancelRequested
        output = outputLines.joined(separator: "\n")
        lock.unlock()

        for waiter in waiters {
            waiter(status)
        }

        if notify {
            onUnexpectedExit(status, output)
        }
    }

    private func waitForProcessExit(timeout: TimeInterval) async -> Bool {
        if currentExitStatus() != nil {
            return true
        }

        return await withCheckedContinuation { continuation in
            let box = OnceContinuationBox(continuation: continuation)

            lock.lock()
            if exitStatus != nil {
                lock.unlock()
                box.resume(returning: true)
                return
            }
            exitWaiters.append { _ in
                box.resume(returning: true)
            }
            lock.unlock()

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.resume(returning: false)
            }
        }
    }

    private func currentExitStatus() -> Int32? {
        lock.withLock { exitStatus }
    }

    private func combinedOutput() -> String {
        lock.withLock { outputLines.joined(separator: "\n") }
    }

    private func enableUnexpectedExitNotifications() {
        lock.withLock { shouldNotifyUnexpectedExit = true }
    }

    private func markStopRequested() {
        lock.lock()
        stopRequested = true
        shouldNotifyUnexpectedExit = false
        lock.unlock()
    }

    private func markCancelRequested() {
        lock.lock()
        cancelRequested = true
        shouldNotifyUnexpectedExit = false
        lock.unlock()
    }
}
