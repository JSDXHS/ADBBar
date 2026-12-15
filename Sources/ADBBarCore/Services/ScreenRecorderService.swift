import Foundation

public enum ScreenRecorderError: LocalizedError, Sendable {
    case commandFailed(String)
    case emptyRecordingFile

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let message):
            return message
        case .emptyRecordingFile:
            return "录屏文件为空（可能录制时间过短，或手机尚未输出任何视频帧）"
        }
    }
}

public enum ScreenRecorderService {
    public static func buildScreenrecordArguments(
        options: ScreenRecordingOptions,
        deviceResolution: String?,
        apiLevel: Int?,
        remotePath: String
    ) -> [String] {
        var args = ["screenrecord"]

        if let scaledSize = ScreenRecordingResolutionScale.scaledSize(
            from: deviceResolution,
            scale: options.resolutionScale
        ) {
            args.append(contentsOf: ["--size", scaledSize])
        }

        if let bps = options.bitRate.bitsPerSecond {
            args.append(contentsOf: ["--bit-rate", "\(bps)"])
        }

        if let limit = options.timeLimit.effectiveTimeLimitSeconds(apiLevel: apiLevel) {
            args.append(contentsOf: ["--time-limit", "\(limit)"])
        }

        if options.includeBugreportInfo {
            args.append("--bugreport")
        }

        args.append(remotePath)
        return args
    }

    public static func buildRemoteShellCommand(screenrecordArgs: [String]) -> String {
        // WHY: 先打印子 shell PID 再用 `exec` 原地替换为 screenrecord 进程，
        // 使远端 PID 精准对应本次录屏，后续 `kill -2 <pid>` 不会误杀其他设备/会话进程。
        "echo __PID__:$$; exec " + screenrecordArgs.joined(separator: " ")
    }

    public static func parseRemotePID(from line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("__PID__:") else { return nil }
        let value = String(trimmed.dropFirst("__PID__:".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pid = Int(value), pid > 0 else { return nil }
        return pid
    }

    public static func makeRemoteTempPath(sessionID: UUID = UUID()) -> String {
        // WHY: `/data/local/tmp` 归属 `shell` 用户可稳定写入且不会被系统 MediaStore 扫描污染手机相册。
        let hex = sessionID.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        return "/data/local/tmp/adbbar_rec_\(hex).mp4"
    }

    public static func makeLocalOutputURL(
        directory: String,
        deviceName: String,
        date: Date = Date()
    ) -> URL {
        let dirPath = (directory as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"

        let safeName = deviceName
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let finalName = safeName.isEmpty ? "Android" : safeName
        let fileName = "ADBRec_\(formatter.string(from: date))_\(finalName).mp4"
        return dirURL.appendingPathComponent(fileName)
    }

    public static func translateRecordingError(_ rawOutput: String, exitCode: Int32) -> String {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.contains("not found") && lower.contains("screenrecord") {
            return "当前设备系统未内置 screenrecord 命令（常见于部分精简 ROM 或旧版模拟器）"
        }
        if lower.contains("unable to get output buffers")
            || lower.contains("failed to configure")
            || lower.contains("createinputsurface")
            || lower.contains("avc encoder")
            || lower.contains("encoder") && lower.contains("fail") {
            return "手机视频编码器不支持当前分辨率或码率，请在设置中调低码率或使用「75% 缩放」后重试"
        }
        if lower.contains("time-limit") && lower.contains("invalid") {
            return "当前设备不支持不限时录屏参数，请将最大时长切换为「3 分钟」或「1 分钟」"
        }
        if lower.contains("no space left") || lower.contains("enospc") {
            return "手机存储空间不足，无法写入录屏临时文件"
        }
        if lower.contains("permission denied") || lower.contains("read-only") {
            return "无权写入手机临时目录 /data/local/tmp"
        }
        if lower.contains("device offline") || lower.contains("device not found") || lower.contains("closed") {
            return "设备连接已断开，录屏已中止"
        }
        if lower.contains("unauthorized") {
            return "设备未授权 USB 调试，请先在手机端确认授权"
        }
        if !trimmed.isEmpty {
            return "录屏失败（退出码 \(exitCode)）：\(trimmed)"
        }
        return "录屏意外中止（退出码 \(exitCode)）"
    }
}

private final class StreamLineBuffer {
    private var buffer = Data()

    func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [String] = []
        while let range = buffer.firstRange(of: Data([0x0A])) ?? buffer.firstRange(of: Data([0x0D])) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let str = String(data: lineData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !str.isEmpty {
                lines.append(str)
            }
        }
        return lines
    }

    func flushRemaining() -> String? {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll() }
        let str = String(data: buffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return str?.isEmpty == false ? str : nil
    }
}

public final class ActiveScreenRecordingSession: ScreenRecordingSessionProtocol, @unchecked Sendable {
    public let adbPath: String
    public let serial: String
    public let remotePath: String

    private let process: Process
    private let lock = NSLock()

    private var remotePID: Int?
    private var didModifyShowTouches = false
    private var previousShowTouches = "0"
    private var stopRequested = false
    private var cancelRequested = false
    private var shouldNotifyUnexpectedExit = false
    private var outputLines: [String] = []
    private var exitStatus: Int32?
    private var exitWaiters: [(Int32) -> Void] = []
    private var didCleanupRemote = false

    private let onUnexpectedExit: @Sendable (Int32, String) -> Void

    private init(
        adbPath: String,
        serial: String,
        remotePath: String,
        process: Process,
        didModifyShowTouches: Bool,
        previousShowTouches: String,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) {
        self.adbPath = adbPath
        self.serial = serial
        self.remotePath = remotePath
        self.process = process
        self.didModifyShowTouches = didModifyShowTouches
        self.previousShowTouches = previousShowTouches
        self.onUnexpectedExit = onUnexpectedExit
    }

    public static func start(
        adbPath: String,
        serial: String,
        deviceResolution: String?,
        apiLevel: Int?,
        options: ScreenRecordingOptions,
        onUnexpectedExit: @escaping @Sendable (Int32, String) -> Void
    ) async throws -> ActiveScreenRecordingSession {
        var didModifyShowTouches = false
        var previousShowTouches = "0"

        if options.showTaps {
            let current = try? await ProcessRunner.run(
                executablePath: adbPath,
                arguments: ["-s", serial, "shell", "settings", "get", "system", "show_touches"],
                timeout: 5
            )
            let rawPrev = current?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let normalizedPrev = (rawPrev.isEmpty || rawPrev.lowercased() == "null") ? "0" : rawPrev
            previousShowTouches = normalizedPrev

            if normalizedPrev != "1" {
                let putRes = try? await ProcessRunner.run(
                    executablePath: adbPath,
                    arguments: ["-s", serial, "shell", "settings", "put", "system", "show_touches", "1"],
                    timeout: 5
                )
                if putRes?.isSuccess == true {
                    didModifyShowTouches = true
                }
            }
        }

        let remotePath = ScreenRecorderService.makeRemoteTempPath()
        let args = ScreenRecorderService.buildScreenrecordArguments(
            options: options,
            deviceResolution: deviceResolution,
            apiLevel: apiLevel,
            remotePath: remotePath
        )
        let remoteCommand = ScreenRecorderService.buildRemoteShellCommand(screenrecordArgs: args)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["-s", serial, "shell", remoteCommand]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let session = ActiveScreenRecordingSession(
            adbPath: adbPath,
            serial: serial,
            remotePath: remotePath,
            process: process,
            didModifyShowTouches: didModifyShowTouches,
            previousShowTouches: previousShowTouches,
            onUnexpectedExit: onUnexpectedExit
        )

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let outLineBuffer = StreamLineBuffer()
        let errLineBuffer = StreamLineBuffer()

        // GOTCHA: 必须在 process.run() 之前挂载 readabilityHandler，避免设备日志刷屏导致 64KB 管道死锁。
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
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            session?.handleProcessTerminated(status: proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            await session.cleanupRemoteOnly()
            throw ScreenRecorderError.commandFailed("启动录屏进程失败：\(error.localizedDescription)")
        }

        // WHY: 等待短暂观察期，捕捉立即参数报错或编码器初始化失败（如不支持的分辨率/码率/time-limit）。
        try? await Task.sleep(nanoseconds: 350_000_000)

        if Task.isCancelled {
            await session.cancel()
            throw CancellationError()
        }

        if let earlyStatus = session.currentExitStatus() {
            let output = session.combinedOutput()
            await session.cleanupRemoteOnly()
            throw ScreenRecorderError.commandFailed(
                ScreenRecorderService.translateRecordingError(output, exitCode: earlyStatus)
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

        defer {
            if let cleanupInfo = claimRemoteCleanupInfo() {
                let adb = adbPath
                let devSerial = serial
                let path = remotePath
                Task.detached {
                    await Self.performRemoteCleanup(
                        adbPath: adb,
                        serial: devSerial,
                        remotePath: path,
                        restoreShowTouchesTo: cleanupInfo
                    )
                }
            }
        }

        if currentExitStatus() == nil {
            await sendRemoteSigInt()
            let exited = await waitForProcessExit(timeout: 8.0)
            if !exited {
                await sendRemoteSigInt(forcePatternOnly: true)
                if process.isRunning {
                    process.terminate()
                }
                _ = await waitForProcessExit(timeout: 2.0)
            }
        }

        // WHY: 远端收到 SIGINT 到 MP4 `moov` 原子完全 flush 落盘存在短暂尾部延迟，略作等待降低拉取到半截文件概率。
        try? await Task.sleep(nanoseconds: 250_000_000)
        return try await pullAndValidate(saveDirectory: saveDirectory, deviceName: deviceName, onPulling: onPulling)
    }

    public func finishAfterNaturalExit(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        markStopRequested()

        defer {
            if let cleanupInfo = claimRemoteCleanupInfo() {
                let adb = adbPath
                let devSerial = serial
                let path = remotePath
                Task.detached {
                    await Self.performRemoteCleanup(
                        adbPath: adb,
                        serial: devSerial,
                        remotePath: path,
                        restoreShowTouchesTo: cleanupInfo
                    )
                }
            }
        }

        try? await Task.sleep(nanoseconds: 150_000_000)
        return try await pullAndValidate(saveDirectory: saveDirectory, deviceName: deviceName, onPulling: onPulling)
    }

    public func cancel() async {
        markCancelRequested()
        if currentExitStatus() == nil {
            await sendRemoteSigInt()
            let exited = await waitForProcessExit(timeout: 2.5)
            if !exited && process.isRunning {
                process.terminate()
            }
        }
        await cleanupRemoteOnly()
    }

    public func cleanupRemoteOnly() async {
        guard let restoreValue = claimRemoteCleanupInfo() else { return }
        await Self.performRemoteCleanup(
            adbPath: adbPath,
            serial: serial,
            remotePath: remotePath,
            restoreShowTouchesTo: restoreValue
        )
    }

    public func terminateImmediatelyForAppExit() {
        lock.lock()
        cancelRequested = true
        shouldNotifyUnexpectedExit = false
        let alreadyCleaned = didCleanupRemote
        didCleanupRemote = true
        let pid = remotePID
        let restoreTouch: String? = didModifyShowTouches ? previousShowTouches : nil
        lock.unlock()

        if process.isRunning {
            process.terminate()
        }

        guard !alreadyCleaned else { return }

        // WHY: 应用退出时不能阻塞主线程 await；使用 detached 一次性 adb shell 清理远端 screenrecord、临时文件及恢复触摸点设置。
        let fileName = (remotePath as NSString).lastPathComponent
        var commands: [String] = []
        if let pid {
            commands.append("kill -2 \(pid) 2>/dev/null || true")
        } else {
            commands.append(Self.fallbackKillCommand(forFileName: fileName))
        }
        commands.append("sleep 0.2")
        commands.append("rm -f \(remotePath) 2>/dev/null || true")
        if let restoreTouch {
            commands.append("settings put system show_touches \(restoreTouch) 2>/dev/null || true")
        }
        let script = commands.joined(separator: "; ")

        try? ProcessRunner.launchDetached(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", script]
        )
    }

    // MARK: - 内部实现

    private func pullAndValidate(
        saveDirectory: String,
        deviceName: String,
        onPulling: @escaping @Sendable () -> Void
    ) async throws -> (url: URL, fileSize: Int64) {
        onPulling()

        let outputURL = ScreenRecorderService.makeLocalOutputURL(
            directory: saveDirectory,
            deviceName: deviceName
        )
        let dirURL = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let pullResult = try await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "pull", remotePath, outputURL.path],
            timeout: 180
        )

        guard pullResult.isSuccess else {
            try? FileManager.default.removeItem(at: outputURL)
            let errText = pullResult.combinedOutput
            throw ScreenRecorderError.commandFailed(
                errText.isEmpty ? "从手机导出录屏文件失败" : "导出录屏失败：\(errText)"
            )
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecorderError.emptyRecordingFile
        }

        return (outputURL, fileSize)
    }

    private func sendRemoteSigInt(forcePatternOnly: Bool = false) async {
        let pid = currentRemotePID()

        let fileName = (remotePath as NSString).lastPathComponent
        // GOTCHA: 绝不能只 terminate 本机 adb 进程而不先给远端 screenrecord 发 SIGINT，
        // 否则 Android 端进程收到 SIGHUP/强杀可能来不及写入 MP4 索引头尾，导致视频无法播放。
        let fallback = Self.fallbackKillCommand(forFileName: fileName)
        let cmd: String
        if !forcePatternOnly, let pid {
            cmd = "kill -2 \(pid) 2>/dev/null || { \(fallback); }"
        } else {
            cmd = fallback
        }

        _ = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 5
        )
    }

    private static func fallbackKillCommand(forFileName fileName: String) -> String {
        // GOTCHA: Android toybox 的 `pkill -f` 会把外层 `sh -c ...` 自己也匹配并杀掉（退出码 130），
        // 从而中断后续清理指令；改用 `pidof screenrecord` + `/proc/$p/cmdline` 精准定位目标进程。
        "for p in $(pidof screenrecord 2>/dev/null); do case \"$(tr '\\0' ' ' < /proc/$p/cmdline 2>/dev/null)\" in *\(fileName)*) kill -2 $p 2>/dev/null || true ;; esac; done"
    }

    private func currentRemotePID() -> Int? {
        lock.withLock { remotePID }
    }

    private func consumeOutputLine(_ line: String) {
        if let pid = ScreenRecorderService.parseRemotePID(from: line) {
            lock.lock()
            remotePID = pid
            lock.unlock()
            return
        }
        lock.lock()
        outputLines.append(line)
        lock.unlock()
    }

    private func handleProcessTerminated(status: Int32) {
        lock.lock()
        exitStatus = status
        let waiters = exitWaiters
        exitWaiters.removeAll()
        let notify = shouldNotifyUnexpectedExit && !stopRequested && !cancelRequested
        let output = outputLines.joined(separator: "\n")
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
            let resumeBox = OnceContinuationBox(continuation: continuation)

            let timeoutItem = DispatchWorkItem {
                resumeBox.resume(returning: false)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            let alreadyExited = registerExitWaiter {
                timeoutItem.cancel()
                resumeBox.resume(returning: true)
            }
            if alreadyExited {
                timeoutItem.cancel()
                resumeBox.resume(returning: true)
            }
        }
    }

    private func registerExitWaiter(_ waiter: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            if exitStatus != nil {
                return true
            }
            exitWaiters.append { _ in
                waiter()
            }
            return false
        }
    }

    private func currentExitStatus() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }

    private func combinedOutput() -> String {
        lock.lock()
        defer { lock.unlock() }
        return outputLines.joined(separator: "\n")
    }

    private func enableUnexpectedExitNotifications() {
        lock.lock()
        shouldNotifyUnexpectedExit = true
        lock.unlock()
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

    private func claimRemoteCleanupInfo() -> String?? {
        lock.lock()
        defer { lock.unlock() }
        guard !didCleanupRemote else { return nil }
        didCleanupRemote = true
        // GOTCHA: 外层 Optional 表示"是否需要执行清理"，内层 String? 表示"是否需要恢复 show_touches"，
        // 必须显式返回 .some(nil) 才能确保未修改 show_touches 时仍执行 rm -f 清理远端临时文件。
        return .some(didModifyShowTouches ? previousShowTouches : nil)
    }

    private static func performRemoteCleanup(
        adbPath: String,
        serial: String,
        remotePath: String,
        restoreShowTouchesTo: String?
    ) async {
        var commands = ["rm -f \(remotePath) 2>/dev/null || true"]
        if let restoreShowTouchesTo {
            commands.append("settings put system show_touches \(restoreShowTouchesTo) 2>/dev/null || true")
        }
        _ = try? await ProcessRunner.run(
            executablePath: adbPath,
            arguments: ["-s", serial, "shell", commands.joined(separator: "; ")],
            timeout: 8
        )
    }
}

private final class OnceContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        let cont: CheckedContinuation<T, Never>? = lock.withLock {
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(returning: value)
    }
}
