import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class TransferCoordinator {
    public var deviceTasks: [String: TransferTask] = [:]
    public var history: [HistoryRecord] = []
    public private(set) var historyFileAvailability: [UUID: Bool] = [:]

    public var activeTaskCount: Int {
        deviceTasks.values.filter { $0.isRunning }.count
    }

    private let adbClient: any ADBClientProtocol
    private let metadataExtractor: any APKMetadataExtracting
    private let adbPathProvider: () -> String?
    private let settingsProvider: () -> AppSettings
    private let enableDowngradeOption: () -> Void
    private let launchAppAction: (String, ADBDevice) -> Void
    private let showToast: (ToastMessage.Style, String, String?, URL?) -> Void
    private let persistHistory: ([HistoryRecord]) -> Void

    private var runningJobs: [String: Task<Void, Never>] = [:]
    private var historyProbeTask: Task<Void, Never>?

    public init(
        adbClient: any ADBClientProtocol,
        metadataExtractor: any APKMetadataExtracting,
        initialHistory: [HistoryRecord]? = nil,
        adbPathProvider: @escaping () -> String?,
        settingsProvider: @escaping () -> AppSettings,
        enableDowngradeOption: @escaping () -> Void,
        launchAppAction: @escaping (String, ADBDevice) -> Void,
        showToast: @escaping (ToastMessage.Style, String, String?, URL?) -> Void,
        persistHistory: @escaping ([HistoryRecord]) -> Void = { HistoryStore.save($0) }
    ) {
        self.adbClient = adbClient
        self.metadataExtractor = metadataExtractor
        self.history = initialHistory ?? HistoryStore.load()
        self.adbPathProvider = adbPathProvider
        self.settingsProvider = settingsProvider
        self.enableDowngradeOption = enableDowngradeOption
        self.launchAppAction = launchAppAction
        self.showToast = showToast
        self.persistHistory = persistHistory
    }

    public func stop() {
        historyProbeTask?.cancel()
        historyProbeTask = nil
        for (_, job) in runningJobs {
            job.cancel()
        }
        runningJobs.removeAll()
    }

    public func isHistoryRecordAvailable(_ record: HistoryRecord) -> Bool {
        historyFileAvailability[record.id] ?? false
    }

    public func refreshHistoryFileAvailability() {
        historyProbeTask?.cancel()
        let snapshot = history.map { ($0.id, $0.filePaths) }
        guard !snapshot.isEmpty else {
            historyFileAvailability = [:]
            return
        }

        // WHY: 将历史文件存在性 stat 移至后台队列异步执行，避免 SwiftUI 渲染或外接卷卡顿时阻塞主线程。
        historyProbeTask = Task.detached(priority: .utility) { [weak self] in
            var result: [UUID: Bool] = [:]
            result.reserveCapacity(snapshot.count)
            for (id, paths) in snapshot {
                if Task.isCancelled { return }
                let exists = !paths.isEmpty && paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
                result[id] = exists
            }
            let finalMap = result
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.historyFileAvailability = finalMap
            }
        }
    }

    public func pickAndInstallAPK(to device: ADBDevice) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择要安装到 \(device.displayName) 的文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "支持选择 .apk 安装包或任意文件（非 APK 将自动推送到 \(settingsProvider().pushDestination)）"

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            startTransfer(urls: panel.urls, to: device)
        }
    }

    public func startBatchTransfer(urls: [URL], to targets: [ADBDevice], customOptions: InstallOptions? = nil) {
        let onlineTargets = targets.filter { $0.state.isOnline }
        guard !onlineTargets.isEmpty else {
            showToast(.warning, "当前没有在线设备", nil, nil)
            return
        }
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件，请先在设置中检查路径", nil, nil)
            return
        }

        if onlineTargets.count == 1, let single = onlineTargets.first {
            startTransfer(urls: urls, to: single, customOptions: customOptions)
            return
        }

        let apkURLs = urls.filter { $0.pathExtension.lowercased() == "apk" }
        let otherURLs = urls.filter { $0.pathExtension.lowercased() != "apk" }
        if !apkURLs.isEmpty && !otherURLs.isEmpty {
            showToast(.info, "已自动分流：\(apkURLs.count) 个 APK 将安装，\(otherURLs.count) 个文件将推送", nil, nil)
        }

        let effectiveKind: TransferKind = apkURLs.isEmpty ? .filePush : .apkInstall
        let options = customOptions ?? settingsProvider().installOptions
        let pushDest = settingsProvider().pushDestination

        var preparedTasks: [(device: ADBDevice, taskID: UUID)] = []
        for device in onlineTargets {
            runningJobs[device.serial]?.cancel()
            let taskID = UUID()
            deviceTasks[device.serial] = TransferTask(
                id: taskID,
                deviceSerial: device.serial,
                deviceName: device.displayName,
                fileURLs: urls,
                kind: effectiveKind,
                phase: .preparing
            )
            preparedTasks.append((device, taskID))
        }

        // WHY: 批量向多台设备安装相同 APK 时先统一提取一次二进制 Manifest 元数据，避免 N 倍重复 unzip 解析。
        let extractor = metadataExtractor
        let batchJob = Task { [weak self] in
            guard let self else { return }
            var cachedMeta: [URL: APKMetadata] = [:]
            for apkURL in apkURLs {
                if Task.isCancelled { return }
                cachedMeta[apkURL] = await extractor.extractMetadata(from: apkURL)
            }
            if Task.isCancelled { return }

            let sharedMeta = cachedMeta
            for (device, taskID) in preparedTasks {
                guard self.deviceTasks[device.serial]?.id == taskID else { continue }
                self.launchDeviceTransferJob(
                    adbPath: adbPath,
                    urls: urls,
                    apkURLs: apkURLs,
                    otherURLs: otherURLs,
                    device: device,
                    taskID: taskID,
                    effectiveKind: effectiveKind,
                    options: options,
                    pushDest: pushDest,
                    prefetchedMetadata: sharedMeta
                )
            }
        }

        for (device, _) in preparedTasks {
            runningJobs[device.serial] = batchJob
        }
    }

    public func startTransfer(urls: [URL], to device: ADBDevice, customOptions: InstallOptions? = nil) {
        guard let adbPath = adbPathProvider() else {
            showToast(.error, "未找到 adb 可执行文件，请先在设置中检查路径", nil, nil)
            return
        }
        guard device.state.isOnline else {
            showToast(.warning, device.state.troubleshootingHint ?? "设备不在线", nil, nil)
            return
        }

        let apkURLs = urls.filter { $0.pathExtension.lowercased() == "apk" }
        let otherURLs = urls.filter { $0.pathExtension.lowercased() != "apk" }

        if !apkURLs.isEmpty && !otherURLs.isEmpty {
            showToast(.info, "已自动分流：\(apkURLs.count) 个 APK 将安装，\(otherURLs.count) 个文件将推送", nil, nil)
        }

        runningJobs[device.serial]?.cancel()

        let effectiveKind: TransferKind = apkURLs.isEmpty ? .filePush : .apkInstall
        let taskID = UUID()
        deviceTasks[device.serial] = TransferTask(
            id: taskID,
            deviceSerial: device.serial,
            deviceName: device.displayName,
            fileURLs: urls,
            kind: effectiveKind,
            phase: .preparing
        )

        let options = customOptions ?? settingsProvider().installOptions
        let pushDest = settingsProvider().pushDestination

        launchDeviceTransferJob(
            adbPath: adbPath,
            urls: urls,
            apkURLs: apkURLs,
            otherURLs: otherURLs,
            device: device,
            taskID: taskID,
            effectiveKind: effectiveKind,
            options: options,
            pushDest: pushDest,
            prefetchedMetadata: [:]
        )
    }

    public func cancelTask(for serial: String) {
        runningJobs[serial]?.cancel()
        runningJobs.removeValue(forKey: serial)
        if var task = deviceTasks[serial], task.isRunning {
            task.phase = .cancelled
            deviceTasks[serial] = task
        }
    }

    public func clearTaskBanner(for serial: String) {
        guard let task = deviceTasks[serial], !task.isRunning else { return }
        deviceTasks.removeValue(forKey: serial)
    }

    public func performSuggestedAction(_ action: TransferAction, on device: ADBDevice, from task: TransferTask) {
        switch action {
        case .uninstallAndRetry(let packageName):
            uninstallAndRetry(packageName: packageName, urls: task.fileURLs, device: device)
        case .retryWithTestOnly:
            var tempOptions = settingsProvider().installOptions
            tempOptions.allowTestOnly = true
            startTransfer(urls: task.fileURLs, to: device, customOptions: tempOptions)
        case .enableDowngradeAndRetry:
            enableDowngradeOption()
            startTransfer(urls: task.fileURLs, to: device)
        case .launchApp(let packageName):
            launchAppAction(packageName, device)
        case .revealFileInFinder(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    public func clearHistory() {
        history = []
        historyFileAvailability = [:]
        persistHistory([])
    }

    // MARK: - 内部执行逻辑

    private func launchDeviceTransferJob(
        adbPath: String,
        urls: [URL],
        apkURLs: [URL],
        otherURLs: [URL],
        device: ADBDevice,
        taskID: UUID,
        effectiveKind: TransferKind,
        options: InstallOptions,
        pushDest: String,
        prefetchedMetadata: [URL: APKMetadata]
    ) {
        let client = adbClient
        let extractor = metadataExtractor
        let notifyEnabled = settingsProvider().enableNotifications

        let job = Task { [weak self] in
            guard let self else { return }
            let startedAt = Date()

            let hintTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          var current = self.deviceTasks[device.serial],
                          current.id == taskID,
                          case .running(let text, false) = current.phase else { return }
                    current.phase = .running(statusText: text, showPhonePromptHint: true)
                    self.deviceTasks[device.serial] = current
                }
            }

            defer { hintTask.cancel() }

            do {
                var lastInstalledPackage: String?
                var lastInstalledVersion: String?

                let didFallbackWithoutGrant = LockedBool()
                if !apkURLs.isEmpty {
                    for (index, apkURL) in apkURLs.enumerated() {
                        try Task.checkCancellation()
                        let meta: APKMetadata
                        if let cached = prefetchedMetadata[apkURL] {
                            meta = cached
                        } else {
                            meta = await extractor.extractMetadata(from: apkURL)
                        }
                        lastInstalledPackage = meta.packageName ?? lastInstalledPackage
                        lastInstalledVersion = meta.versionName ?? lastInstalledVersion

                        let prefix = apkURLs.count > 1 ? "(\(index + 1)/\(apkURLs.count)) " : ""
                        let pkgLabel = meta.packageName.map { " \($0)" } ?? ""
                        self.updateRunningTask(
                            serial: device.serial,
                            taskID: taskID,
                            statusText: "\(prefix)正在安装 \(apkURL.lastPathComponent)\(pkgLabel)…",
                            packageName: lastInstalledPackage,
                            versionName: lastInstalledVersion
                        )

                        let result = try await client.installAPK(
                            adbPath: adbPath,
                            serial: device.serial,
                            apkURL: apkURL,
                            options: options
                        ) { line in
                            if line == ADBService.grantPermissionsFallbackNotice {
                                didFallbackWithoutGrant.setTrue()
                            }
                            Task { @MainActor [weak self] in
                                guard let self,
                                      var task = self.deviceTasks[device.serial],
                                      task.id == taskID,
                                      case .running(_, let showHint) = task.phase else { return }
                                task.phase = .running(statusText: "\(prefix)\(line)", showPhonePromptHint: showHint)
                                self.deviceTasks[device.serial] = task
                            }
                        }

                        let combined = result.combinedOutput
                        if !result.isSuccess || combined.contains("Failure [") {
                            let translated = ADBErrorTranslator.translateInstallError(
                                rawOutput: combined,
                                knownPackageName: meta.packageName,
                                options: options
                            )
                            let finalPkg = translated.extractedPackageName ?? meta.packageName
                            let duration = Date().timeIntervalSince(startedAt)

                            self.finishTaskWithFailure(
                                serial: device.serial,
                                taskID: taskID,
                                kind: .apkInstall,
                                fileURLs: urls,
                                deviceName: device.displayName,
                                packageName: finalPkg,
                                friendlyMessage: translated.friendlyMessage,
                                rawOutput: combined,
                                suggestedAction: translated.suggestedAction,
                                duration: duration,
                                notifyEnabled: notifyEnabled
                            )
                            return
                        }
                    }

                    if options.autoLaunchAfterInstall, let pkg = lastInstalledPackage {
                        _ = try? await client.launchApp(adbPath: adbPath, serial: device.serial, packageName: pkg)
                    }
                }

                if !otherURLs.isEmpty {
                    for (index, fileURL) in otherURLs.enumerated() {
                        try Task.checkCancellation()
                        let prefix = otherURLs.count > 1 ? "(\(index + 1)/\(otherURLs.count)) " : ""
                        self.updateRunningTask(
                            serial: device.serial,
                            taskID: taskID,
                            statusText: "\(prefix)正在推送 \(fileURL.lastPathComponent) → \(pushDest)",
                            packageName: lastInstalledPackage,
                            versionName: lastInstalledVersion
                        )

                        let result = try await client.pushFile(
                            adbPath: adbPath,
                            serial: device.serial,
                            fileURL: fileURL,
                            destination: pushDest
                        ) { line in
                            Task { @MainActor [weak self] in
                                guard let self,
                                      var task = self.deviceTasks[device.serial],
                                      task.id == taskID,
                                      case .running(_, let showHint) = task.phase else { return }
                                task.phase = .running(statusText: "\(prefix)\(line)", showPhonePromptHint: showHint)
                                self.deviceTasks[device.serial] = task
                            }
                        }

                        let combined = result.combinedOutput
                        if !result.isSuccess {
                            let friendly = ADBErrorTranslator.translatePushError(rawOutput: combined)
                            let duration = Date().timeIntervalSince(startedAt)
                            self.finishTaskWithFailure(
                                serial: device.serial,
                                taskID: taskID,
                                kind: .filePush,
                                fileURLs: urls,
                                deviceName: device.displayName,
                                packageName: lastInstalledPackage,
                                friendlyMessage: friendly,
                                rawOutput: combined,
                                suggestedAction: nil,
                                duration: duration,
                                notifyEnabled: notifyEnabled
                            )
                            return
                        }
                    }
                }

                let grantSuffix = didFallbackWithoutGrant.value ? "（设备限制，未自动授权）" : ""
                let duration = Date().timeIntervalSince(startedAt)
                let summary: String
                if !apkURLs.isEmpty && !otherURLs.isEmpty {
                    summary = "已安装 \(apkURLs.count) 个 APK 并推送 \(otherURLs.count) 个文件\(grantSuffix)"
                } else if !apkURLs.isEmpty {
                    let verSuffix = lastInstalledVersion.map { " v\($0)" } ?? ""
                    let pkgSuffix = lastInstalledPackage.map { " (\($0)\(verSuffix))" } ?? ""
                    summary = apkURLs.count == 1
                        ? "安装成功\(pkgSuffix)\(grantSuffix)"
                        : "已成功安装 \(apkURLs.count) 个 APK\(grantSuffix)"
                } else {
                    summary = otherURLs.count == 1
                        ? "已推送到 \(pushDest)"
                        : "已推送 \(otherURLs.count) 个文件到 \(pushDest)"
                }

                self.finishTaskWithSuccess(
                    serial: device.serial,
                    taskID: taskID,
                    kind: effectiveKind,
                    fileURLs: urls,
                    deviceName: device.displayName,
                    packageName: lastInstalledPackage,
                    summary: summary,
                    duration: duration,
                    notifyEnabled: notifyEnabled
                )
            } catch is CancellationError {
                self.runningJobs.removeValue(forKey: device.serial)
                if var task = self.deviceTasks[device.serial], task.id == taskID {
                    task.phase = .cancelled
                    self.deviceTasks[device.serial] = task
                }
            } catch {
                let duration = Date().timeIntervalSince(startedAt)
                self.finishTaskWithFailure(
                    serial: device.serial,
                    taskID: taskID,
                    kind: effectiveKind,
                    fileURLs: urls,
                    deviceName: device.displayName,
                    packageName: nil,
                    friendlyMessage: error.localizedDescription,
                    rawOutput: error.localizedDescription,
                    suggestedAction: nil,
                    duration: duration,
                    notifyEnabled: notifyEnabled
                )
            }
        }

        runningJobs[device.serial] = job
    }

    private func uninstallAndRetry(packageName: String, urls: [URL], device: ADBDevice) {
        guard let adbPath = adbPathProvider() else { return }
        let taskID = UUID()
        deviceTasks[device.serial] = TransferTask(
            id: taskID,
            deviceSerial: device.serial,
            deviceName: device.displayName,
            fileURLs: urls,
            kind: .apkInstall,
            phase: .running(statusText: "正在卸载旧版本 \(packageName)…", showPhonePromptHint: false),
            packageName: packageName
        )

        let client = adbClient
        let notifyEnabled = settingsProvider().enableNotifications

        runningJobs[device.serial]?.cancel()
        runningJobs[device.serial] = Task { [weak self] in
            guard let self else { return }
            do {
                let res = try await client.uninstallPackage(adbPath: adbPath, serial: device.serial, packageName: packageName)
                if !res.isSuccess && !res.combinedOutput.contains("Unknown package") {
                    self.finishTaskWithFailure(
                        serial: device.serial,
                        taskID: taskID,
                        kind: .apkInstall,
                        fileURLs: urls,
                        deviceName: device.displayName,
                        packageName: packageName,
                        friendlyMessage: "卸载旧版本失败：\(res.combinedOutput)",
                        rawOutput: res.combinedOutput,
                        suggestedAction: nil,
                        duration: 0,
                        notifyEnabled: notifyEnabled
                    )
                    return
                }
                self.startTransfer(urls: urls, to: device)
            } catch {
                self.finishTaskWithFailure(
                    serial: device.serial,
                    taskID: taskID,
                    kind: .apkInstall,
                    fileURLs: urls,
                    deviceName: device.displayName,
                    packageName: packageName,
                    friendlyMessage: error.localizedDescription,
                    rawOutput: error.localizedDescription,
                    suggestedAction: nil,
                    duration: 0,
                    notifyEnabled: notifyEnabled
                )
            }
        }
    }

    private func updateRunningTask(
        serial: String,
        taskID: UUID,
        statusText: String,
        packageName: String?,
        versionName: String?
    ) {
        guard var task = deviceTasks[serial], task.id == taskID else { return }
        let oldHint: Bool
        if case .running(_, let hint) = task.phase {
            oldHint = hint
        } else {
            oldHint = false
        }
        task.packageName = packageName
        task.versionName = versionName
        task.phase = .running(statusText: statusText, showPhonePromptHint: oldHint)
        deviceTasks[serial] = task
    }

    private func finishTaskWithSuccess(
        serial: String,
        taskID: UUID,
        kind: TransferKind,
        fileURLs: [URL],
        deviceName: String,
        packageName: String?,
        summary: String,
        duration: TimeInterval,
        notifyEnabled: Bool
    ) {
        runningJobs.removeValue(forKey: serial)
        if var task = deviceTasks[serial], task.id == taskID {
            task.packageName = packageName
            task.phase = .succeeded(duration: duration, summary: summary, packageName: packageName)
            deviceTasks[serial] = task
        }

        appendHistory(
            kind: kind,
            fileURLs: fileURLs,
            packageName: packageName,
            deviceSerial: serial,
            deviceName: deviceName,
            succeeded: true,
            message: summary,
            duration: duration
        )

        let fileLabel = fileURLs.count == 1 ? (fileURLs.first?.lastPathComponent ?? "") : "\(fileURLs.count) 个文件"
        NotificationService.post(
            title: "\(deviceName) · \(kind.actionTitle)成功",
            body: "\(fileLabel) — \(summary)",
            enabled: notifyEnabled
        )
    }

    private func finishTaskWithFailure(
        serial: String,
        taskID: UUID,
        kind: TransferKind,
        fileURLs: [URL],
        deviceName: String,
        packageName: String?,
        friendlyMessage: String,
        rawOutput: String,
        suggestedAction: TransferAction?,
        duration: TimeInterval,
        notifyEnabled: Bool
    ) {
        runningJobs.removeValue(forKey: serial)
        if var task = deviceTasks[serial], task.id == taskID {
            task.packageName = packageName
            task.phase = .failed(
                friendlyMessage: friendlyMessage,
                rawOutput: rawOutput,
                suggestedAction: suggestedAction
            )
            deviceTasks[serial] = task
        }

        appendHistory(
            kind: kind,
            fileURLs: fileURLs,
            packageName: packageName,
            deviceSerial: serial,
            deviceName: deviceName,
            succeeded: false,
            message: friendlyMessage,
            duration: duration
        )

        NotificationService.post(
            title: "\(deviceName) · \(kind.actionTitle)失败",
            body: friendlyMessage,
            enabled: notifyEnabled
        )
    }

    private func appendHistory(
        kind: TransferKind,
        fileURLs: [URL],
        packageName: String?,
        deviceSerial: String,
        deviceName: String,
        succeeded: Bool,
        message: String,
        duration: TimeInterval
    ) {
        let name = fileURLs.count <= 1
            ? (fileURLs.first?.lastPathComponent ?? "未知文件")
            : "\(fileURLs.first?.lastPathComponent ?? "文件") 等 \(fileURLs.count) 项"
        let record = HistoryRecord(
            kind: kind,
            filePaths: fileURLs.map(\.path),
            fileName: name,
            packageName: packageName,
            deviceSerial: deviceSerial,
            deviceName: deviceName,
            succeeded: succeeded,
            message: message,
            duration: duration
        )
        history.insert(record, at: 0)
        if history.count > 30 {
            history = Array(history.prefix(30))
        }
        persistHistory(history)
        refreshHistoryFileAvailability()
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.withLock { flag }
    }

    func setTrue() {
        lock.withLock { flag = true }
    }
}
