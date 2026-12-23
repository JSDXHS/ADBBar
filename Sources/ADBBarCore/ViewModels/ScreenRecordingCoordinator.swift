import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class ScreenRecordingCoordinator {
    public var deviceRecordings: [String: ScreenRecordingTask] = [:]
    public var recordingTickNow: Date = Date()

    public var activeRecordingCount: Int {
        deviceRecordings.values.filter { $0.isActive }.count
    }

    public var primaryActiveRecording: ScreenRecordingTask? {
        let active = deviceRecordings.values.filter { $0.isActive }
        guard !active.isEmpty else { return nil }
        let recordingOnes = active.compactMap { task -> (ScreenRecordingTask, Date)? in
            if case .recording(let startedAt, _) = task.phase {
                return (task, startedAt)
            }
            return nil
        }
        if let earliest = recordingOnes.min(by: { $0.1 < $1.1 }) {
            return earliest.0
        }
        return active.first
    }

    private let recorder: any ScreenRecorderProtocol
    private let adbPathProvider: () -> String?
    private let scrcpyPathProvider: () -> String?
    private let settingsProvider: () -> AppSettings
    private let showToast: (ToastMessage.Style, String, String?, URL?) -> Void

    private var recordingSessions: [String: any ScreenRecordingSessionProtocol] = [:]
    private var recordingStartTasks: [String: Task<Void, Never>] = [:]
    private var recordingTimer: Timer?

    public init(
        recorder: any ScreenRecorderProtocol,
        adbPathProvider: @escaping () -> String?,
        scrcpyPathProvider: @escaping () -> String? = { nil },
        settingsProvider: @escaping () -> AppSettings,
        showToast: @escaping (ToastMessage.Style, String, String?, URL?) -> Void
    ) {
        self.recorder = recorder
        self.adbPathProvider = adbPathProvider
        self.scrcpyPathProvider = scrcpyPathProvider
        self.settingsProvider = settingsProvider
        self.showToast = showToast
    }

    public func stop() {
        stopRecordingTimer()
        for (_, task) in recordingStartTasks {
            task.cancel()
        }
        recordingStartTasks.removeAll()
        for (_, session) in recordingSessions {
            session.terminateImmediatelyForAppExit()
        }
        recordingSessions.removeAll()
    }

    public func startScreenRecording(for device: ADBDevice) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件", nil, nil)
            return
        }
        guard device.state.isOnline else {
            showToast(.warning, device.state.troubleshootingHint ?? "设备不在线，无法开始录屏", nil, nil)
            return
        }
        if let existing = deviceRecordings[device.serial], existing.isActive {
            showToast(.info, "\(device.displayName) 正在录屏中", nil, nil)
            return
        }

        let options = settingsProvider().recordingOptions
        let apiInt = device.apiLevel.flatMap(Int.init)
        let maxDuration = options.timeLimit.displayMaxDurationSeconds(apiLevel: apiInt)
        let taskID = UUID()
        let serial = device.serial
        let deviceName = device.displayName

        deviceRecordings[serial] = ScreenRecordingTask(
            id: taskID,
            deviceSerial: serial,
            deviceName: deviceName,
            options: options,
            phase: .starting
        )

        recordingStartTasks[serial]?.cancel()
        let scrcpyPath = scrcpyPathProvider()
        let recorder = self.recorder
        let startTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.recordingStartTasks.removeValue(forKey: serial)
            }
            do {
                let session = try await recorder.startSession(
                    adbPath: adbPath,
                    scrcpyPath: scrcpyPath,
                    serial: serial,
                    deviceResolution: device.resolution,
                    apiLevel: apiInt,
                    options: options,
                    onFallbackNotice: { [weak self] notice in
                        Task { @MainActor [weak self] in
                            self?.showToast(.info, notice, nil, nil)
                        }
                    },
                    onUnexpectedExit: { [weak self] exitCode, output in
                        Task { @MainActor [weak self] in
                            self?.handleRecordingUnexpectedExit(
                                serial: serial,
                                taskID: taskID,
                                exitCode: exitCode,
                                output: output
                            )
                        }
                    }
                )

                guard !Task.isCancelled else {
                    await session.cancel()
                    return
                }
                guard let current = self.deviceRecordings[serial], current.id == taskID else {
                    await session.cancel()
                    return
                }

                self.recordingSessions[serial] = session
                self.recordingTickNow = Date()
                var updated = current
                let effectiveMaxDuration = session.disablesAutoTimeLimit ? nil : maxDuration
                updated.phase = .recording(startedAt: Date(), maxDuration: effectiveMaxDuration)
                self.deviceRecordings[serial] = updated
                self.syncRecordingTimer()
            } catch is CancellationError {
                if self.deviceRecordings[serial]?.id == taskID {
                    self.deviceRecordings.removeValue(forKey: serial)
                }
                self.syncRecordingTimer()
            } catch {
                guard var current = self.deviceRecordings[serial], current.id == taskID else { return }
                current.phase = .failed(
                    message: error.localizedDescription,
                    rawOutput: error.localizedDescription
                )
                self.deviceRecordings[serial] = current
                self.syncRecordingTimer()
                self.showToast(.error, "启动录屏失败：\(error.localizedDescription)", nil, nil)
            }
        }
        recordingStartTasks[serial] = startTask
    }

    public func stopScreenRecording(for deviceSerial: String) {
        guard var current = deviceRecordings[deviceSerial] else { return }
        guard case .recording(let startedAt, _) = current.phase,
              let session = recordingSessions[deviceSerial] else {
            return
        }

        let taskID = current.id
        let deviceName = current.deviceName
        let currentSettings = settingsProvider()
        let saveDir = currentSettings.recordingDirectory
        let notifyEnabled = currentSettings.enableNotifications
        let recordedDuration = max(0, Date().timeIntervalSince(startedAt))

        current.phase = .stopping
        deviceRecordings[deviceSerial] = current
        syncRecordingTimer()

        Task { [weak self] in
            guard let self else { return }
            do {
                let (fileURL, fileSize) = try await session.stopAndPull(
                    saveDirectory: saveDir,
                    deviceName: deviceName,
                    onPulling: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  var task = self.deviceRecordings[deviceSerial],
                                  task.id == taskID else { return }
                            task.phase = .pulling
                            self.deviceRecordings[deviceSerial] = task
                        }
                    }
                )

                self.recordingSessions.removeValue(forKey: deviceSerial)
                if var task = self.deviceRecordings[deviceSerial], task.id == taskID {
                    task.phase = .completed(
                        fileURL: fileURL,
                        duration: recordedDuration,
                        fileSizeBytes: fileSize
                    )
                    self.deviceRecordings[deviceSerial] = task
                }
                self.syncRecordingTimer()
                self.showToast(
                    .success,
                    "录屏已保存：\(fileURL.lastPathComponent)",
                    "在 Finder 中显示",
                    fileURL
                )
                NotificationService.post(
                    title: "\(deviceName) · 录屏已保存",
                    body: "\(fileURL.lastPathComponent)（\(ScreenRecordingTask.formatDuration(recordedDuration)) · \(ScreenRecordingTask.formatFileSize(fileSize))）",
                    enabled: notifyEnabled
                )
            } catch {
                self.recordingSessions.removeValue(forKey: deviceSerial)
                if var task = self.deviceRecordings[deviceSerial], task.id == taskID {
                    task.phase = .failed(
                        message: error.localizedDescription,
                        rawOutput: error.localizedDescription
                    )
                    self.deviceRecordings[deviceSerial] = task
                }
                self.syncRecordingTimer()
                self.showToast(.error, "保存录屏失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func cancelScreenRecording(for deviceSerial: String) {
        recordingStartTasks[deviceSerial]?.cancel()
        recordingStartTasks.removeValue(forKey: deviceSerial)

        let session = recordingSessions.removeValue(forKey: deviceSerial)
        deviceRecordings.removeValue(forKey: deviceSerial)
        syncRecordingTimer()

        if let session {
            Task {
                await session.cancel()
            }
        }
        showToast(.info, "已取消录屏", nil, nil)
    }

    public func clearRecordingBanner(for deviceSerial: String) {
        guard let task = deviceRecordings[deviceSerial], !task.isActive else { return }
        deviceRecordings.removeValue(forKey: deviceSerial)
    }

    public func openRecordingFile(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public func copyRecordingFileToClipboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        showToast(.success, "已复制视频文件到剪贴板：\(url.lastPathComponent)", nil, nil)
    }

    private func handleRecordingUnexpectedExit(
        serial: String,
        taskID: UUID,
        exitCode: Int32,
        output: String
    ) {
        guard var current = deviceRecordings[serial],
              current.id == taskID,
              case .recording(let startedAt, _) = current.phase,
              let session = recordingSessions[serial] else {
            return
        }

        let deviceName = current.deviceName
        let currentSettings = settingsProvider()
        let saveDir = currentSettings.recordingDirectory
        let notifyEnabled = currentSettings.enableNotifications
        let recordedDuration = max(0, Date().timeIntervalSince(startedAt))

        if exitCode == 0 {
            // WHY: 达到 --time-limit 上限时 screenrecord 会以状态码 0 自动退出并写入 MP4 索引，此时应自动拉取保存。
            current.phase = .pulling
            deviceRecordings[serial] = current
            syncRecordingTimer()

            Task { [weak self] in
                guard let self else { return }
                do {
                    let (fileURL, fileSize) = try await session.finishAfterNaturalExit(
                        saveDirectory: saveDir,
                        deviceName: deviceName,
                        onPulling: {}
                    )
                    self.recordingSessions.removeValue(forKey: serial)
                    if var task = self.deviceRecordings[serial], task.id == taskID {
                        task.phase = .completed(
                            fileURL: fileURL,
                            duration: recordedDuration,
                            fileSizeBytes: fileSize
                        )
                        self.deviceRecordings[serial] = task
                    }
                    self.syncRecordingTimer()
                    self.showToast(
                        .success,
                        "录屏已达时长上限并自动保存：\(fileURL.lastPathComponent)",
                        "在 Finder 中显示",
                        fileURL
                    )
                    NotificationService.post(
                        title: "\(deviceName) · 录屏已完成",
                        body: "已达时长上限并自动保存：\(fileURL.lastPathComponent)",
                        enabled: notifyEnabled
                    )
                } catch {
                    self.recordingSessions.removeValue(forKey: serial)
                    if var task = self.deviceRecordings[serial], task.id == taskID {
                        task.phase = .failed(
                            message: error.localizedDescription,
                            rawOutput: output.isEmpty ? error.localizedDescription : output
                        )
                        self.deviceRecordings[serial] = task
                    }
                    self.syncRecordingTimer()
                    self.showToast(.error, "自动保存录屏失败：\(error.localizedDescription)", nil, nil)
                }
            }
            return
        }

        recordingSessions.removeValue(forKey: serial)
        let friendly = session.translateUnexpectedExitError(output, exitCode: exitCode)
        current.phase = .failed(message: friendly, rawOutput: output)
        deviceRecordings[serial] = current
        syncRecordingTimer()
        showToast(.error, friendly, nil, nil)

        Task {
            await session.cleanupRemoteOnly()
        }
    }

    private func syncRecordingTimer() {
        let hasActiveRecording = deviceRecordings.values.contains { $0.isRecording }
        if hasActiveRecording {
            guard recordingTimer == nil else { return }
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.deviceRecordings.values.contains(where: { $0.isRecording }) {
                        self.recordingTickNow = Date()
                    } else {
                        self.stopRecordingTimer()
                    }
                }
            }
        } else {
            stopRecordingTimer()
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }
}
