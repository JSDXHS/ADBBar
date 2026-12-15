import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public let terminationStatus: Int32
    public let stdout: String
    public let stderr: String
    public let stdoutData: Data

    public var combinedOutput: String {
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { return err }
        if err.isEmpty { return out }
        return out + "\n" + err
    }

    public var isSuccess: Bool {
        terminationStatus == 0
    }
}

public enum ProcessRunnerError: LocalizedError, Sendable {
    case launchFailed(String)
    case timedOut(TimeInterval)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let msg): return "启动进程失败：\(msg)"
        case .timedOut(let sec): return "命令执行超时（>\(Int(sec)) 秒）"
        }
    }
}

private final class DataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var lineBuffer = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)? = nil) {
        self.onLine = onLine
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        var linesToEmit: [String] = []

        lock.withLock {
            data.append(chunk)
            if onLine != nil {
                lineBuffer.append(chunk)
                // 同时按 \n 与 \r 切分，实时捕捉 adb push/install 的百分比刷屏进度
                while let range = lineBuffer.firstRange(of: Data([0x0A])) ?? lineBuffer.firstRange(of: Data([0x0D])) {
                    let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
                    lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
                    if let str = String(data: lineData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !str.isEmpty {
                        linesToEmit.append(str)
                    }
                }
            }
        }

        if let onLine {
            for line in linesToEmit {
                onLine(line)
            }
        }
    }

    func finalize() -> Data {
        var remainingLine: String?
        let result: Data = lock.withLock {
            if onLine != nil && !lineBuffer.isEmpty {
                let str = String(data: lineBuffer, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let str, !str.isEmpty {
                    remainingLine = str
                }
                lineBuffer.removeAll()
            }
            return data
        }

        if let remainingLine, let onLine {
            onLine(remainingLine)
        }
        return result
    }
}

// WHY: 事件驱动的异步进程运行协调器：使用 DispatchSource 异步读取管道与 terminationHandler 接收退出事件，
// 彻底避免同步 waitUntilExit() 在并发设备操作时占用 GCD 工作线程。
private final class AsyncProcessCoordinator: @unchecked Sendable {
    private let ioQueue = DispatchQueue(label: "com.adbbar.process-runner.io", qos: .userInitiated)
    private let lock = NSLock()

    private let process: Process
    private let stdoutPipe: Pipe
    private let stderrPipe: Pipe
    private let outCollector: DataCollector
    private let errCollector: DataCollector
    private let decodeText: Bool
    private let timeout: TimeInterval?

    private var outSource: DispatchSourceRead?
    private var errSource: DispatchSourceRead?
    private var outEOF = false
    private var errEOF = false
    private var processExited = false
    private var terminationStatus: Int32 = -1
    private var didCancel = false
    private var didTimeout = false
    private var finished = false
    private var timeoutWorkItem: DispatchWorkItem?
    private var graceWorkItem: DispatchWorkItem?
    private var continuation: CheckedContinuation<ProcessResult, Error>?

    init(
        process: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        decodeText: Bool,
        timeout: TimeInterval?,
        onOutputLine: (@Sendable (String) -> Void)?
    ) {
        self.process = process
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        self.decodeText = decodeText
        self.timeout = timeout
        self.outCollector = DataCollector(onLine: onOutputLine)
        self.errCollector = DataCollector(onLine: onOutputLine)
    }

    func start(continuation: CheckedContinuation<ProcessResult, Error>) {
        let alreadyCancelled: Bool = lock.withLock {
            if didCancel {
                return true
            }
            self.continuation = continuation
            return false
        }

        if alreadyCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }

        let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let errFD = stderrPipe.fileHandleForReading.fileDescriptor
        setNonBlocking(fd: outFD)
        setNonBlocking(fd: errFD)

        let outSrc = makeReadSource(fd: outFD, collector: outCollector) { [weak self] in
            self?.markPipeEOF(isStdout: true)
        }
        let errSrc = makeReadSource(fd: errFD, collector: errCollector) { [weak self] in
            self?.markPipeEOF(isStdout: false)
        }

        lock.withLock {
            self.outSource = outSrc
            self.errSource = errSrc
        }

        process.terminationHandler = { [weak self] proc in
            self?.handleTermination(status: proc.terminationStatus)
        }

        outSrc.resume()
        errSrc.resume()

        do {
            try process.run()
        } catch {
            lock.withLock {
                outEOF = true
                errEOF = true
                processExited = true
            }
            outSrc.cancel()
            errSrc.cancel()
            finish(result: .failure(ProcessRunnerError.launchFailed(error.localizedDescription)))
            return
        }

        if let timeout, timeout > 0 {
            let item = DispatchWorkItem { [weak self] in
                self?.handleTimeout()
            }
            lock.withLock {
                self.timeoutWorkItem = item
            }
            ioQueue.asyncAfter(deadline: .now() + timeout, execute: item)
        }
    }

    func cancel() {
        let shouldTerminate: Bool = lock.withLock {
            guard !finished else { return false }
            didCancel = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            return true
        }
        guard shouldTerminate else { return }

        if process.isRunning {
            process.terminate()
        }
        scheduleForceFinishIfStuck(reasonTimeout: false)
    }

    private func handleTimeout() {
        let shouldTerminate: Bool = lock.withLock {
            guard !finished else { return false }
            didTimeout = true
            return true
        }
        guard shouldTerminate else { return }

        if process.isRunning {
            process.terminate()
        }
        scheduleForceFinishIfStuck(reasonTimeout: true)
    }

    private func scheduleForceFinishIfStuck(reasonTimeout: Bool) {
        ioQueue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self else { return }
            let stillPending = self.lock.withLock { !self.finished }
            guard stillPending else { return }

            if self.process.isRunning {
                kill(self.process.processIdentifier, SIGKILL)
            }
            self.drainAndCancelPipes()
            if reasonTimeout, let timeout = self.timeout {
                self.finish(result: .failure(ProcessRunnerError.timedOut(timeout)))
            } else {
                self.finish(result: .failure(CancellationError()))
            }
        }
    }

    private func makeReadSource(
        fd: Int32,
        collector: DataCollector,
        onEOF: @escaping @Sendable () -> Void
    ) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak source] in
            guard let source else { return }
            Self.readAvailableBytes(fd: fd, collector: collector) { hitEOF in
                if hitEOF {
                    source.cancel()
                    onEOF()
                }
            }
        }
        return source
    }

    private static func readAvailableBytes(
        fd: Int32,
        collector: DataCollector,
        onDone: (Bool) -> Void
    ) {
        let bufferSize = 32_768
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var aggregated = Data()

        while true {
            let count = Darwin.read(fd, &buffer, bufferSize)
            if count > 0 {
                aggregated.append(buffer, count: count)
            } else if count == 0 {
                if !aggregated.isEmpty { collector.append(aggregated) }
                onDone(true)
                return
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    if !aggregated.isEmpty { collector.append(aggregated) }
                    onDone(false)
                    return
                }
                if !aggregated.isEmpty { collector.append(aggregated) }
                onDone(true)
                return
            }
        }
    }

    private func setNonBlocking(fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private func markPipeEOF(isStdout: Bool) {
        let readyToFinish: Bool = lock.withLock {
            if isStdout {
                outEOF = true
            } else {
                errEOF = true
            }
            return processExited && outEOF && errEOF
        }
        if readyToFinish {
            completeAfterExit()
        }
    }

    private func handleTermination(status: Int32) {
        let (readyNow, timeoutItem) = lock.withLock { () -> (Bool, DispatchWorkItem?) in
            processExited = true
            terminationStatus = status
            let item = timeoutWorkItem
            timeoutWorkItem = nil
            return (outEOF && errEOF, item)
        }
        timeoutItem?.cancel()

        if readyNow {
            completeAfterExit()
            return
        }

        // GOTCHA: 若子进程派生了持有继承 fd 的后台进程，管道可能不会立刻 EOF；
        // 等待短暂宽限期排空管道后主动结束读取，防止任务无限挂起。
        let grace = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.drainAndCancelPipes()
            self.completeAfterExit()
        }
        lock.withLock {
            self.graceWorkItem = grace
        }
        ioQueue.asyncAfter(deadline: .now() + .milliseconds(200), execute: grace)
    }

    private func drainAndCancelPipes() {
        let (outS, errS, outAlreadyEOF, errAlreadyEOF) = lock.withLock {
            (outSource, errSource, outEOF, errEOF)
        }
        if !outAlreadyEOF {
            Self.readAvailableBytes(fd: stdoutPipe.fileHandleForReading.fileDescriptor, collector: outCollector) { _ in }
            outS?.cancel()
        }
        if !errAlreadyEOF {
            Self.readAvailableBytes(fd: stderrPipe.fileHandleForReading.fileDescriptor, collector: errCollector) { _ in }
            errS?.cancel()
        }
        lock.withLock {
            outEOF = true
            errEOF = true
        }
    }

    private func completeAfterExit() {
        let snapshot: (cancelled: Bool, timedOut: Bool, status: Int32, alreadyFinished: Bool) = lock.withLock {
            guard !finished else { return (false, false, 0, true) }
            graceWorkItem?.cancel()
            graceWorkItem = nil
            return (didCancel, didTimeout, terminationStatus, false)
        }
        guard !snapshot.alreadyFinished else { return }

        if snapshot.cancelled {
            finish(result: .failure(CancellationError()))
            return
        }
        if snapshot.timedOut, let timeout {
            finish(result: .failure(ProcessRunnerError.timedOut(timeout)))
            return
        }

        let outData = outCollector.finalize()
        let errData = errCollector.finalize()
        let outText = decodeText ? (String(data: outData, encoding: .utf8) ?? "") : ""
        let errText = String(data: errData, encoding: .utf8) ?? ""

        finish(result: .success(ProcessResult(
            terminationStatus: snapshot.status,
            stdout: outText,
            stderr: errText,
            stdoutData: outData
        )))
    }

    private func finish(result: Result<ProcessResult, Error>) {
        let cont: CheckedContinuation<ProcessResult, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            graceWorkItem?.cancel()
            graceWorkItem = nil
            let c = continuation
            continuation = nil
            return c
        }
        guard let cont else { return }
        switch result {
        case .success(let value):
            cont.resume(returning: value)
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }
}

public enum ProcessRunner {
    public static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval? = 30,
        decodeText: Bool = true,
        onOutputLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let coordinator = AsyncProcessCoordinator(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            decodeText: decodeText,
            timeout: timeout,
            onOutputLine: onOutputLine
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                coordinator.start(continuation: continuation)
            }
        } onCancel: {
            coordinator.cancel()
        }
    }

    public static func launchDetached(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
