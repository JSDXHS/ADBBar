import Foundation
import Network

// WHY: 直接通过 ADB daemon 的控制端口订阅 `host:track-devices` 推送流，
// 能够在设备插拔或授权状态改变时毫秒级触发刷新，避免高频轮询耗电或拉起过多 adb 子进程。
public final class ADBTracker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.adbbar.adb-tracker", qos: .utility)
    private var connection: NWConnection?
    private var isRunning = false
    private var reconnectWorkItem: DispatchWorkItem?
    private var updateDebounceWorkItem: DispatchWorkItem?
    private var retryAttempt = 0
    private var receiveBuffer = Data()
    private var handshakeCompleted = false

    private let adbPathProvider: @Sendable () -> String?
    private let onUpdate: @Sendable () -> Void
    private let onError: @Sendable (String?) -> Void

    public init(
        adbPathProvider: @escaping @Sendable () -> String?,
        onUpdate: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (String?) -> Void
    ) {
        self.adbPathProvider = adbPathProvider
        self.onUpdate = onUpdate
        self.onError = onError
    }

    public static func resolvedServerPort(environment: [String: String] = ProcessInfo.processInfo.environment) -> UInt16 {
        if let raw = environment["ANDROID_ADB_SERVER_PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let port = UInt16(raw),
           port > 0 {
            return port
        }
        return 5037
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            self.retryAttempt = 0
            self.connectNow()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.updateDebounceWorkItem?.cancel()
            self.updateDebounceWorkItem = nil
            self.connection?.cancel()
            self.connection = nil
        }
    }

    public func reconnectNow() {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.updateDebounceWorkItem?.cancel()
            self.updateDebounceWorkItem = nil
            self.connection?.cancel()
            self.connection = nil
            self.retryAttempt = 0
            self.connectNow()
        }
    }

    private func connectNow() {
        guard isRunning else { return }

        receiveBuffer.removeAll(keepingCapacity: true)
        handshakeCompleted = false

        let port = NWEndpoint.Port(rawValue: Self.resolvedServerPort()) ?? 5037
        let conn = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, self.connection === conn else { return }
            switch state {
            case .ready:
                self.retryAttempt = 0
                self.onError(nil)
                self.sendTrackRequest(on: conn)
                self.receiveLoop(on: conn)
            case .failed(let error):
                self.handleDisconnect(reason: error.localizedDescription, kickServer: true)
            case .waiting(let error):
                // GOTCHA: 当本机尚未启动 adb server 时，控制端口会 connectionRefused 并进入 waiting。
                // 此时主动尝试拉起 adb start-server 并退避重连，让开箱体验无需用户先手敲 adb 命令。
                conn.cancel()
                self.handleDisconnect(reason: error.localizedDescription, kickServer: true)
            case .cancelled:
                break
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func sendTrackRequest(on conn: NWConnection) {
        let command = "host:track-devices"
        let lengthHex = String(format: "%04x", command.utf8.count)
        let payload = Data((lengthHex + command).utf8)
        conn.send(content: payload, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.handleDisconnect(reason: error.localizedDescription, kickServer: false)
            }
        })
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn, self.connection === conn, self.isRunning else { return }

            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.processBuffer()
            }

            if let error {
                self.handleDisconnect(reason: error.localizedDescription, kickServer: false)
                return
            }

            if isComplete {
                self.handleDisconnect(reason: "ADB 守护进程连接已断开", kickServer: true)
                return
            }

            self.receiveLoop(on: conn)
        }
    }

    private func processBuffer() {
        if !handshakeCompleted {
            guard receiveBuffer.count >= 4 else { return }
            let statusData = receiveBuffer.prefix(4)
            let status = String(data: statusData, encoding: .ascii) ?? ""
            receiveBuffer.removeFirst(4)

            if status == "OKAY" {
                handshakeCompleted = true
                scheduleDebouncedUpdate()
            } else {
                handleDisconnect(reason: "ADB 握手失败：\(status)", kickServer: true)
                return
            }
        }

        while receiveBuffer.count >= 4 {
            let lenData = receiveBuffer.prefix(4)
            guard let lenString = String(data: lenData, encoding: .ascii),
                  let payloadLength = Int(lenString, radix: 16),
                  payloadLength >= 0 else {
                handleDisconnect(reason: "ADB 推送帧格式异常", kickServer: false)
                return
            }

            guard receiveBuffer.count >= 4 + payloadLength else {
                // 半包，等待后续字节
                return
            }

            receiveBuffer.removeFirst(4)
            if payloadLength > 0 {
                receiveBuffer.removeFirst(payloadLength)
            }
            scheduleDebouncedUpdate()
        }
    }

    private func scheduleDebouncedUpdate() {
        // WHY: 握手 OKAY 与首帧设备列表通常背靠背到达，USB 插拔也常伴随状态抖动；
        // 150ms 防抖可合并突发帧为单次 `adb devices -l` 查询。
        updateDebounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.onUpdate()
        }
        updateDebounceWorkItem = item
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: item)
    }

    private func handleDisconnect(reason: String, kickServer: Bool) {
        guard isRunning else { return }
        connection?.cancel()
        connection = nil

        if kickServer, let adbPath = adbPathProvider() {
            // 在低优先队列尝试拉起 adb daemon，不阻塞 tracker 队列
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: adbPath)
                proc.arguments = ["start-server"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                proc.waitUntilExit()
            }
        }

        retryAttempt += 1
        let delay = min(pow(1.6, Double(min(retryAttempt, 5))), 10.0)
        if retryAttempt >= 2 {
            onError("等待 ADB 服务就绪（\(reason)）")
        }

        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.connectNow()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
