import SwiftUI

public struct DeviceCardView: View {
    let appState: AppState
    let device: ADBDevice

    @State private var showRawError = false
    @State private var showRecordingRawError = false

    private var isDropTargeted: Bool {
        appState.hoveredDropTarget == .device(device.serial)
    }

    private var task: TransferTask? {
        appState.deviceTasks[device.serial]
    }

    private var recordingTask: ScreenRecordingTask? {
        appState.deviceRecordings[device.serial]
    }

    public init(appState: AppState, device: ADBDevice) {
        self.appState = appState
        self.device = device
    }

    public var body: some View {
        cardContent
            .trackDropFrame(.device(device.serial), appState: appState)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow

            if device.state.isOnline {
                metadataRow
                if let proxy = device.httpProxy, !proxy.isEmpty {
                    DeviceProxyBadgeRow(appState: appState, device: device, proxy: proxy)
                }
                if let displaySummary = device.displayOverrideSummary {
                    DeviceDisplayOverrideBadgeRow(appState: appState, device: device, summary: displaySummary)
                }
                if appState.editingPasscodeDeviceSerial == device.serial {
                    DevicePasscodeEditorRow(appState: appState, device: device)
                }
                if let activity = device.foregroundActivity {
                    ForegroundAppCardView(appState: appState, device: device, activity: activity)
                }
                if !appState.pendingDroppedFiles.isEmpty {
                    pendingActionBanner
                }
                actionButtonsGrid
                if appState.expandedToolkitSerial == device.serial {
                    DeviceToolkitDrawerView(appState: appState, device: device)
                }
            } else {
                offlineGuidanceRow
            }

            if let recordingTask {
                recordingStatusSection(recordingTask)
            }

            if let task {
                taskStatusSection(task)
            }

            if isDropTargeted {
                dropHintOverlayBar
            }
        }
        .padding(11)
        .background(cardBackground)
        // WHY: 不加 clipShape 时，controlBackgroundColor 会按矩形填充，导致圆角边框外侧露出直角白边。
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isDropTargeted ? 2 : 1)
        )
        .animation(.easeOut(duration: 0.14), value: isDropTargeted)
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: device.state.isOnline ? "iphone.gen3" : "iphone.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(device.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    connectionBadge

                    if !device.state.isOnline {
                        Text(device.state.displayLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(statusColor.opacity(0.16))
                            .foregroundStyle(statusColor)
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        appState.copyToClipboard(device.serial, label: "序列号")
                    } label: {
                        Text(device.serial)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("点击复制设备序列号")

                    if let sys = device.systemBadge {
                        Text("· \(sys)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                if let battery = device.batteryLevel {
                    batteryPill(level: battery, charging: device.isCharging)
                } else if device.isLoadingDetails {
                    ProgressView()
                        .controlSize(.mini)
                }

                if device.state.isOnline {
                    moreActionsMenu
                }
            }
        }
    }

    private var connectionBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: device.connectionType.symbolName)
                .font(.system(size: 9))
            Text(device.connectionType.label)
                .font(.system(size: 9.5, weight: .medium))
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(device.connectionType == .wifi ? Color.teal.opacity(0.14) : Color.secondary.opacity(0.12))
        .foregroundStyle(device.connectionType == .wifi ? Color.teal : Color.secondary)
        .clipShape(Capsule())
    }

    private func batteryPill(level: Int, charging: Bool) -> some View {
        let color: Color = level <= 15 && !charging ? .red : (charging ? .green : .secondary)
        let icon: String = {
            if charging { return "battery.100percent.bolt" }
            switch level {
            case 80...100: return "battery.100percent"
            case 55..<80: return "battery.75percent"
            case 30..<55: return "battery.50percent"
            case 15..<30: return "battery.25percent"
            default: return "battery.0percent"
            }
        }()

        return HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 11))
            Text("\(level)%")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.1))
        .clipShape(Capsule())
    }

    private var metadataRow: some View {
        HStack(spacing: 8) {
            if let res = device.resolution {
                Label(res, systemImage: "aspectratio")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let ip = device.effectiveIPAddress {
                Button {
                    appState.copyToClipboard(ip, label: "IP 地址")
                } label: {
                    Label(ip, systemImage: "network")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("点击复制设备 IP")
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                let hasPasscode = appState.hasUnlockPasscode(for: device.serial)
                let wakeTitle = device.isShowingLockscreen ? "解锁" : "亮屏"
                let wakeIcon: String = {
                    if device.isShowingLockscreen {
                        return hasPasscode ? "key.fill" : "lock.open"
                    }
                    return "sun.max"
                }()
                let wakeHelp: String = {
                    if !device.canWakeOrUnlock {
                        return "设备当前已亮屏且已解锁（右键可配置解锁密码）"
                    }
                    if hasPasscode {
                        return device.isShowingLockscreen
                            ? "屏幕已锁屏，点击自动输入本地加密密码解锁（右键可修改）"
                            : "一键亮屏并自动输入本地加密密码解锁（右键可修改）"
                    }
                    return device.isShowingLockscreen
                        ? "屏幕已亮但处于锁屏页，点击尝试无密码解锁（右键可配置解锁密码）"
                        : "一键亮屏（无密码时自动解锁；右键可配置解锁密码）"
                }()

                screenPowerPill(
                    title: wakeTitle,
                    icon: wakeIcon,
                    tint: .orange,
                    isEnabled: device.canWakeOrUnlock
                ) {
                    appState.wakeAndUnlockDevice(device)
                }
                .help(wakeHelp)
                .contextMenu {
                    Button(hasPasscode ? "修改解锁密码…" : "设置解锁密码…") {
                        appState.beginEditingUnlockPasscode(for: device)
                    }
                    if hasPasscode {
                        Button("清除解锁密码") {
                            appState.removeUnlockPasscode(for: device.serial, deviceName: device.displayName)
                        }
                    }
                }

                screenPowerPill(
                    title: "熄屏",
                    icon: "moon",
                    tint: .indigo,
                    isEnabled: device.canSleepScreen
                ) {
                    appState.sleepDeviceScreen(device)
                }
                .help(device.canSleepScreen ? "一键熄屏" : "设备当前已处于熄屏状态")
            }
        }
    }

    private func screenPowerPill(
        title: String,
        icon: String,
        tint: Color,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(isEnabled ? AnyShapeStyle(tint) : AnyShapeStyle(Color.secondary.opacity(0.45)))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(isEnabled ? tint.opacity(0.11) : Color.primary.opacity(0.04))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .fixedSize()
    }

    private var pendingActionBanner: some View {
        Button {
            appState.applyPendingFiles(to: device)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 11))
                Text("点击立即安装/推送到这台设备")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.accentColor)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var actionButtonsGrid: some View {
        // WHY: 按「安装与采集」「调试与连接」分为两行等宽网格，既保持 400pt 紧凑面板宽度，又让后续扩展按钮不再挤占裁切。
        VStack(spacing: 6) {
            primaryActionRow
            secondaryActionRow
        }
    }

    private var primaryActionRow: some View {
        HStack(spacing: 6) {
            gridActionButton(title: "安装", icon: "square.and.arrow.down", tint: .accentColor) {
                appState.pickAndInstallAPK(to: device)
            }
            .help("选择 APK 安装或普通文件推送")

            gridActionButton(title: "截图", icon: "camera", tint: .primary) {
                appState.takeScreenshot(for: device)
            }
            .help("截屏保存并复制到剪贴板")

            recordingActionButton
        }
    }

    private var secondaryActionRow: some View {
        let isToolkitOpen = appState.expandedToolkitSerial == device.serial

        return HStack(spacing: 5) {
            gridActionButton(title: "前台", icon: "eye", tint: .primary) {
                appState.inspectForegroundActivity(for: device)
            }
            .help("获取当前前台 Activity 与快捷操作")

            if appState.scrcpyPath != nil {
                gridActionButton(title: "投屏", icon: "play.display", tint: .primary) {
                    appState.launchScrcpy(for: device)
                }
                .help("使用 scrcpy 打开屏幕镜像")
            }

            if device.connectionType == .usb {
                // WHY: USB 设备始终展示「无线调试」入口，避免详情尚未返回或暂未获取到 IP 时按钮消失让用户误以为功能被移除。
                let hasIP = device.effectiveIPAddress != nil
                gridActionButton(title: "无线", icon: "wifi", tint: .teal) {
                    appState.switchUSBToWireless(for: device)
                }
                .opacity(hasIP ? 1.0 : 0.65)
                .help(hasIP ? "开启无线调试并连接（连接成功后即可拔线）" : "开启无线调试（正在读取 IP 或请先连接同一 Wi-Fi）")
            } else if device.connectionType == .wifi {
                gridActionButton(title: "断开", icon: "wifi.slash", tint: .orange) {
                    appState.disconnectWireless(device: device)
                }
                .help("断开无线 ADB 连接")
            }

            gridActionButton(
                title: "联调",
                icon: "wrench.and.screwdriver",
                tint: isToolkitOpen ? .accentColor : .primary,
                background: isToolkitOpen ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06),
                isBold: isToolkitOpen
            ) {
                appState.toggleToolkit(for: device)
            }
            .help(isToolkitOpen ? "收起联调工具抽屉" : "展开抓包代理、路由跳转与文本输入工具")
        }
    }

    private var moreActionsMenu: some View {
        Menu {
            Button("纯净截图（伪装满电状态栏）") {
                appState.takeCleanScreenshot(for: device)
            }
            Button(device.nightMode == .yes ? "切换为浅色模式" : "切换为深色模式") {
                appState.toggleNightMode(for: device)
            }
            Button("分辨率与最小宽度…") {
                appState.openToolkit(for: device, tab: .display)
            }
            if device.hasDisplayOverride {
                Button("重置分辨率与最小宽度") {
                    appState.resetDisplayOverrides(for: device)
                }
            }
            Button(appState.hasUnlockPasscode(for: device.serial) ? "修改 / 清除解锁密码…" : "设置解锁密码…") {
                appState.beginEditingUnlockPasscode(for: device)
            }
            Divider()
            if device.connectionType == .usb {
                Button("一键切换无线 ADB 调试") {
                    appState.switchUSBToWireless(for: device)
                }
                Divider()
            } else if device.connectionType == .wifi {
                Button("断开无线 ADB 连接") {
                    appState.disconnectWireless(device: device)
                }
                Divider()
            }
            Button(appState.settings.recordingOptions.showTaps ? "✓ 录屏显示触摸点（已开启）" : "录屏显示触摸点（已关闭）") {
                appState.settings.recordingOptions.showTaps.toggle()
            }
            Button("录屏参数设置…") {
                appState.activeView = .settings
            }
            Divider()
            Button("打开开发者选项") {
                appState.openDeveloperOptions(device)
            }
            Button("打开手机系统设置") {
                appState.openDeviceSettings(device)
            }
            Button("刷新设备信息") {
                appState.refreshDevices(forceDetails: true)
            }
            Divider()
            Button("重启设备") {
                appState.rebootDevice(device, mode: nil)
            }
            Button("重启到 Recovery") {
                appState.rebootDevice(device, mode: "recovery")
            }
            Button("重启到 Bootloader") {
                appState.rebootDevice(device, mode: "bootloader")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多设备操作")
    }

    @ViewBuilder
    private var recordingActionButton: some View {
        let isRecording = recordingTask?.isRecording == true
        let isBusy = recordingTask?.isBusyFinalizing == true

        gridActionButton(
            title: isRecording ? "停止录屏" : "录屏",
            icon: isRecording ? "stop.circle.fill" : "record.circle",
            tint: isRecording ? .red : .primary,
            background: isRecording ? Color.red.opacity(0.14) : Color.primary.opacity(0.06),
            isBold: isRecording
        ) {
            if isRecording {
                appState.stopScreenRecording(for: device.serial)
            } else {
                appState.startScreenRecording(for: device)
            }
        }
        .opacity(isBusy ? 0.55 : 1.0)
        .disabled(isBusy)
        .help(isRecording ? "停止录屏并保存 MP4 视频" : "开始屏幕录制（\(appState.settings.recordingOptions.summaryLabel)）")
    }

    private var offlineGuidanceRow: some View {
        HStack(spacing: 8) {
            Text(device.state.troubleshootingHint ?? "设备暂不可用")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("重试") {
                appState.refreshDevices(forceDetails: true)
            }
            .controlSize(.small)
        }
        .padding(7)
        .background(statusColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder
    private func recordingStatusSection(_ recording: ScreenRecordingTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch recording.phase {
            case .starting:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在启动录屏…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") {
                        appState.cancelScreenRecording(for: device.serial)
                    }
                    .controlSize(.mini)
                }

            case .recording(let startedAt, let maxDuration):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                        Text("正在录屏")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.red)
                        RecordingElapsedLabel(
                            appState: appState,
                            startedAt: startedAt,
                            maxDuration: maxDuration
                        )
                        Spacer()
                        Button("停止并保存") {
                            appState.stopScreenRecording(for: device.serial)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.mini)

                        Button("取消") {
                            appState.cancelScreenRecording(for: device.serial)
                        }
                        .controlSize(.mini)
                    }

                    Text(recording.options.summaryLabel)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }

            case .stopping:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在封装 MP4 视频…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

            case .pulling:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在从手机导出 MP4…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

            case .completed(let fileURL, let duration, let fileSizeBytes):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fileURL.lastPathComponent)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("时长 \(ScreenRecordingTask.formatDuration(duration)) · \(ScreenRecordingTask.formatFileSize(fileSizeBytes))")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            appState.clearRecordingBanner(for: device.serial)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5))
                        }
                        .buttonStyle(.borderless)
                    }

                    HStack(spacing: 6) {
                        Button("播放") {
                            appState.openRecordingFile(fileURL)
                        }
                        .controlSize(.mini)

                        Button("Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                        .controlSize(.mini)

                        Button("复制文件") {
                            appState.copyRecordingFileToClipboard(fileURL)
                        }
                        .controlSize(.mini)
                    }
                }

            case .failed(let message, let rawOutput):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .padding(.top, 1)
                        Text(message)
                            .font(.system(size: 11, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button {
                            appState.clearRecordingBanner(for: device.serial)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5))
                        }
                        .buttonStyle(.borderless)
                    }

                    HStack(spacing: 6) {
                        Button("重试") {
                            showRecordingRawError = false
                            appState.startScreenRecording(for: device)
                        }
                        .controlSize(.mini)

                        if !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(showRecordingRawError ? "收起日志" : "查看日志") {
                                showRecordingRawError.toggle()
                            }
                            .controlSize(.mini)
                        }
                    }

                    if showRecordingRawError {
                        Text(rawOutput)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .padding(8)
        .background(recordingBannerBackground(recording.phase))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(recordingBannerBorder(recording.phase), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func taskStatusSection(_ task: TransferTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch task.phase {
            case .preparing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("准备中：\(task.primaryFileName)…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { appState.cancelTask(for: device.serial) }
                        .controlSize(.mini)
                }

            case .running(let statusText, let showPhoneHint):
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(statusText)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(2)
                        Spacer()
                        Button("取消") { appState.cancelTask(for: device.serial) }
                            .controlSize(.mini)
                    }
                    if showPhoneHint {
                        Label("安装耗时较长，请留意手机是否弹出「USB 安装」确认弹窗", systemImage: "hand.tap")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }

            case .succeeded(let duration, let summary, let pkg):
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(task.primaryFileName) · \(summary)")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(2)
                        Text(String(format: "耗时 %.1f 秒", duration))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let pkg {
                        Button("打开 App") {
                            appState.launchApp(packageName: pkg, on: device)
                        }
                        .controlSize(.mini)
                    }
                    Button {
                        appState.clearTaskBanner(for: device.serial)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5))
                    }
                    .buttonStyle(.borderless)
                }

            case .failed(let friendly, let rawOutput, let suggestedAction):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .padding(.top, 1)
                        Text(friendly)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button {
                            appState.clearTaskBanner(for: device.serial)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5))
                        }
                        .buttonStyle(.borderless)
                    }

                    HStack(spacing: 6) {
                        if let suggestedAction {
                            suggestedActionButton(suggestedAction, task: task)
                        }
                        Button("重新尝试") {
                            appState.startTransfer(urls: task.fileURLs, to: device)
                        }
                        .controlSize(.mini)

                        if !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(showRawError ? "收起日志" : "查看日志") {
                                showRawError.toggle()
                            }
                            .controlSize(.mini)
                        }
                    }

                    if showRawError {
                        Text(rawOutput)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }

            case .cancelled:
                HStack(spacing: 6) {
                    Image(systemName: "slash.circle")
                        .foregroundStyle(.secondary)
                    Text("已取消传输：\(task.primaryFileName)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        appState.clearTaskBanner(for: device.serial)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(8)
        .background(taskBannerBackground(task.phase))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func suggestedActionButton(_ action: TransferAction, task: TransferTask) -> some View {
        switch action {
        case .uninstallAndRetry:
            Button("卸载旧版并重装") {
                appState.performSuggestedAction(action, on: device, from: task)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        case .retryWithTestOnly:
            Button("使用 -t 参数重装") {
                appState.performSuggestedAction(action, on: device, from: task)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        case .enableDowngradeAndRetry:
            Button("开启 -d 降级并重装") {
                appState.performSuggestedAction(action, on: device, from: task)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        case .launchApp:
            Button("打开 App") {
                appState.performSuggestedAction(action, on: device, from: task)
            }
            .controlSize(.mini)
        case .revealFileInFinder:
            Button("在 Finder 中查看") {
                appState.performSuggestedAction(action, on: device, from: task)
            }
            .controlSize(.mini)
        }
    }

    private var dropHintOverlayBar: some View {
        let files = appState.draggedFileURLs
        let allAPK = !files.isEmpty && files.allSatisfy { $0.pathExtension.lowercased() == "apk" }
        let hintText: String = {
            if !device.state.isOnline {
                return "设备未就绪（\(device.state.displayLabel)），无法安装"
            }
            if allAPK {
                return "松手安装到 \(device.displayName)"
            }
            return "松手处理文件到 \(device.displayName)"
        }()

        return HStack(spacing: 6) {
            Image(systemName: device.state.isOnline ? "arrow.down.circle.fill" : "exclamationmark.circle.fill")
            Text(hintText)
                .font(.system(size: 11, weight: .semibold))
            Spacer()
        }
        .foregroundStyle(device.state.isOnline ? Color.accentColor : Color.orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background((device.state.isOnline ? Color.accentColor : Color.orange).opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func gridActionButton(
        title: String,
        icon: String,
        tint: Color,
        background: Color = Color.primary.opacity(0.06),
        isBold: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 10.5, weight: isBold ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .padding(.vertical, 5.5)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch device.state {
        case .device: return .green
        case .unauthorized: return .orange
        case .offline: return .gray
        default: return .yellow
        }
    }

    private var cardBackground: some ShapeStyle {
        if isDropTargeted {
            return AnyShapeStyle(Color.accentColor.opacity(0.11))
        }
        return AnyShapeStyle(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private var borderColor: Color {
        if isDropTargeted {
            return device.state.isOnline ? .accentColor : .orange
        }
        return Color.primary.opacity(0.08)
    }

    private func taskBannerBackground(_ phase: TransferTask.Phase) -> Color {
        switch phase {
        case .succeeded: return Color.green.opacity(0.10)
        case .failed: return Color.red.opacity(0.10)
        case .preparing, .running: return Color.accentColor.opacity(0.08)
        case .cancelled: return Color.secondary.opacity(0.08)
        }
    }

    private func recordingBannerBackground(_ phase: ScreenRecordingTask.Phase) -> Color {
        switch phase {
        case .starting, .stopping, .pulling:
            return Color.accentColor.opacity(0.08)
        case .recording, .failed:
            return Color.red.opacity(0.10)
        case .completed:
            return Color.green.opacity(0.10)
        }
    }

    private func recordingBannerBorder(_ phase: ScreenRecordingTask.Phase) -> Color {
        if case .recording = phase {
            return Color.red.opacity(0.25)
        }
        return .clear
    }
}

private struct RecordingElapsedLabel: View {
    let appState: AppState
    let startedAt: Date
    let maxDuration: Int?

    var body: some View {
        // WHY: 将对 recordingTickNow 的观察隔离在独立叶节点视图内，避免每秒计时触发整张 DeviceCardView 重绘。
        let elapsed = max(0, appState.recordingTickNow.timeIntervalSince(startedAt))
        let currentText = ScreenRecordingTask.formatDuration(elapsed)
        let label = maxDuration.map {
            "\(currentText) / \(ScreenRecordingTask.formatDuration(TimeInterval($0)))"
        } ?? currentText

        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(.primary)
    }
}
