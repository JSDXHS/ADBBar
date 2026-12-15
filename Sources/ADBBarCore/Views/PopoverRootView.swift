import SwiftUI

public struct PopoverRootView: View {
    @Bindable var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topHeaderBar

            if appState.showWirelessBar && appState.activeView == .devices {
                WirelessConnectBar(appState: appState)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let serverError = appState.adbServerError {
                adbErrorBanner(serverError)
            }

            if appState.isExternalDragActive {
                activeDragBanner
            } else if !appState.pendingDroppedFiles.isEmpty {
                pendingFilesBanner
            }

            if let toast = appState.toast {
                toastBanner(toast)
            }

            mainContentArea

            if appState.activeView == .devices {
                if (appState.isExternalDragActive || !appState.pendingDroppedFiles.isEmpty) && appState.onlineDevices.count >= 2 {
                    allDevicesDropZone
                }
                bottomOptionsBar
            }
        }
        .padding(12)
        .frame(width: FloatingPanelController.panelWidth)
        .coordinateSpace(name: "PanelRoot")
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.16), value: appState.activeView)
        .animation(.easeOut(duration: 0.16), value: appState.isExternalDragActive)
        .animation(.easeOut(duration: 0.16), value: appState.showWirelessBar)
    }

    // MARK: - 顶栏

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("ADBBar")
                    .font(.system(size: 13.5, weight: .bold))
            }

            statusCountPill

            Spacer()

            HStack(spacing: 4) {
                headerIconButton(
                    icon: "wifi",
                    isActive: appState.showWirelessBar,
                    help: "连接无线调试设备"
                ) {
                    appState.activeView = .devices
                    appState.showWirelessBar.toggle()
                }

                headerIconButton(
                    icon: "arrow.clockwise",
                    isActive: false,
                    isSpinning: appState.isRefreshingDevices,
                    help: "刷新设备列表与详情"
                ) {
                    appState.refreshDevices(forceDetails: true)
                }

                headerIconButton(
                    icon: "clock.arrow.circlepath",
                    isActive: appState.activeView == .history,
                    help: "查看安装与推送历史"
                ) {
                    appState.activeView = appState.activeView == .history ? .devices : .history
                }

                headerIconButton(
                    icon: "gearshape",
                    isActive: appState.activeView == .settings,
                    help: "偏好设置"
                ) {
                    appState.activeView = appState.activeView == .settings ? .devices : .settings
                }
            }
        }
    }

    private var statusCountPill: some View {
        let online = appState.onlineDevices.count
        let total = appState.devices.count
        let text: String = {
            if total == 0 { return "无设备" }
            if online == total { return "\(online) 台在线" }
            return "\(online)/\(total) 在线"
        }()

        return HStack(spacing: 4) {
            Circle()
                .fill(online > 0 ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.06))
        .clipShape(Capsule())
    }

    private func headerIconButton(
        icon: String,
        isActive: Bool,
        isSpinning: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.75))
                .frame(width: 26, height: 24)
                .background(isActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(isSpinning ? 0.5 : 1.0)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - 提示横幅

    private func adbErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("重启 ADB") {
                appState.restartADBServer()
            }
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color.red.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var activeDragBanner: some View {
        let files = appState.draggedFileURLs
        let summary = describeDraggedFiles(files)

        return HStack(spacing: 7) {
            Image(systemName: "hand.point.down.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("拖到下方任意在线设备卡片上松手即可执行")
                    .font(.system(size: 11, weight: .semibold))
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var pendingFilesBanner: some View {
        let files = appState.pendingDroppedFiles
        let summary = describeDraggedFiles(files)

        return HStack(spacing: 7) {
            Image(systemName: "doc.badge.arrow.up")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("待处理：\(summary)")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Text(appState.onlineDevices.isEmpty ? "请先连接并授权设备" : "请点击下方设备上的安装按钮，或选全部安装")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") {
                appState.clearPendingFiles()
            }
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func toastBanner(_ toast: ToastMessage) -> some View {
        let tint: Color = {
            switch toast.style {
            case .info: return .blue
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }()
        let icon: String = {
            switch toast.style {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.circle.fill"
            }
        }()

        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(tint)
            Text(toast.text)
                .font(.system(size: 11))
                .lineLimit(2)
            Spacer(minLength: 2)
            if let title = toast.actionTitle, let url = toast.actionURL {
                Button(title) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .controlSize(.mini)
            }
            Button {
                appState.toast = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9))
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 主内容区

    @ViewBuilder
    private var mainContentArea: some View {
        switch appState.activeView {
        case .devices:
            devicesListView
        case .history:
            HistoryView(appState: appState)
        case .settings:
            SettingsView(appState: appState)
        }
    }

    @ViewBuilder
    private var devicesListView: some View {
        if appState.devices.isEmpty {
            emptyDevicesView
        } else if appState.devices.count <= 2 {
            VStack(spacing: 8) {
                ForEach(appState.devices) { device in
                    DeviceCardView(appState: appState, device: device)
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(appState.devices) { device in
                        DeviceCardView(appState: appState, device: device)
                    }
                }
            }
            .frame(height: 360)
        }
    }

    private var emptyDevicesView: some View {
        VStack(spacing: 8) {
            Image(systemName: "cable.connector.slash")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("暂未检测到 Android 设备")
                .font(.system(size: 12.5, weight: .semibold))
            Text("请通过 USB 连接手机并开启「开发者选项 → USB 调试」，\n或点击右上角 Wi-Fi 按钮连接局域网无线调试设备。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("刷新检测") {
                    appState.refreshDevices(forceDetails: true)
                }
                .controlSize(.small)

                Button("无线连接") {
                    appState.showWirelessBar = true
                }
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 全部设备并行区 & 底部安装选项

    private var allDevicesDropZone: some View {
        let isTargeted = appState.hoveredDropTarget == .allDevices
        let count = appState.onlineDevices.count

        return Button {
            if !appState.pendingDroppedFiles.isEmpty {
                appState.applyPendingFilesToAll()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.down.forward.fill")
                    .font(.system(size: 13))
                Text(isTargeted ? "松手并行安装/推送到全部 \(count) 台设备" : "全部 \(count) 台在线设备并行安装 / 推送")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if !appState.pendingDroppedFiles.isEmpty {
                    Text("点击执行")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.2))
                        .clipShape(Capsule())
                }
            }
            .foregroundStyle(isTargeted ? .white : Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(isTargeted ? Color.accentColor : Color.accentColor.opacity(0.11))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isTargeted ? 1 : 0.45), style: StrokeStyle(lineWidth: 1.5, dash: isTargeted ? [] : [5, 3]))
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .trackDropFrame(.allDevices, appState: appState)
    }

    private var bottomOptionsBar: some View {
        HStack(spacing: 5) {
            optionTogglePill(
                title: "-r 覆盖",
                isOn: $appState.settings.installOptions.replaceExisting,
                help: "允许覆盖安装已有应用 (-r)"
            )
            optionTogglePill(
                title: "-d 降级",
                isOn: $appState.settings.installOptions.allowDowngrade,
                help: "允许低版本 Debug 包覆盖高版本 (-d)"
            )
            optionTogglePill(
                title: "-g 授权",
                isOn: $appState.settings.installOptions.grantPermissions,
                help: "安装后自动授予全部运行时权限 (-g)"
            )
            optionTogglePill(
                title: "装完启动",
                isOn: $appState.settings.installOptions.autoLaunchAfterInstall,
                help: "APK 安装成功后自动启动应用"
            )

            Spacer(minLength: 2)

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("退出 ADBBar")
        }
        .padding(.top, 2)
    }

    private func optionTogglePill(title: String, isOn: Binding<Bool>, help: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 10, weight: isOn.wrappedValue ? .semibold : .regular))
                .foregroundStyle(isOn.wrappedValue ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(isOn.wrappedValue ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isOn.wrappedValue ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func describeDraggedFiles(_ urls: [URL]) -> String {
        guard !urls.isEmpty else { return "" }
        let apkCount = urls.filter { $0.pathExtension.lowercased() == "apk" }.count
        let firstName = urls[0].lastPathComponent
        if urls.count == 1 {
            let tag = apkCount == 1 ? "APK 安装" : "推送到 \(appState.settings.pushDestination)"
            return "\(firstName)（\(tag)）"
        }
        if apkCount == urls.count {
            return "\(firstName) 等 \(urls.count) 个 APK"
        }
        if apkCount == 0 {
            return "\(firstName) 等 \(urls.count) 个文件（将推送到 \(appState.settings.pushDestination)）"
        }
        return "\(urls.count) 项（含 \(apkCount) 个 APK 与 \(urls.count - apkCount) 个普通文件）"
    }
}
