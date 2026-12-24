import SwiftUI

public struct WirelessConnectBar: View {
    @Bindable var appState: AppState
    @State private var showIPHistory = false

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .font(.system(size: 12))
                    .foregroundStyle(.teal)

                wirelessAddressField

                Button {
                    showIPHistory = false
                    appState.connectWirelessManually()
                } label: {
                    if appState.isConnectingWireless {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("连接")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(appState.isConnectingWireless)
            }
            .padding(8)
            .background(Color.teal.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.teal.opacity(0.25), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            // WHY: 面板本身是 NSPanel，内部再弹 SwiftUI popover 在 macOS 上无法显示，
            // 因此历史列表作为内联内容展开，面板高度由 hostingView.onLayout 自动自适应。
            if showIPHistory {
                ipHistoryList
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showIPHistory)
        .onChange(of: appState.wirelessIPHistory.isEmpty) { _, isEmpty in
            if isEmpty {
                showIPHistory = false
            }
        }
    }

    /// 与系统圆角输入框视觉接近；历史下拉放在边框内侧右侧（macOS `.roundedBorder` 的 overlay 会落在外侧）。
    private var wirelessAddressField: some View {
        HStack(spacing: 2) {
            TextField("输入 IP 或 IP:端口（默认 5555）", text: $appState.wirelessInputAddress)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .onSubmit {
                    showIPHistory = false
                    appState.connectWirelessManually()
                }

            if !appState.wirelessIPHistory.isEmpty {
                Button {
                    showIPHistory.toggle()
                } label: {
                    Image(systemName: showIPHistory ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(showIPHistory ? .teal : .secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showIPHistory ? "收起历史记录" : "展开历史记录")
            }
        }
        // WHY: 右侧下拉按钮固定 20pt 高，统一 minHeight 确保无历史隐藏按钮时输入框高度不变。
        .frame(minHeight: 20)
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    private var ipHistoryList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12))
                    .foregroundStyle(.teal)
                Text("历史无线设备")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button("清空") {
                    appState.clearWirelessIPHistory()
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(appState.wirelessIPHistory, id: \.self) { address in
                        ipHistoryRow(address)
                    }
                }
            }
            .frame(maxHeight: 200)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.teal.opacity(0.25), lineWidth: 1)
        )
    }

    private func ipHistoryRow(_ address: String) -> some View {
        HStack(spacing: 0) {
            Button {
                fillInput(with: address)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(address)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .contentShape(Rectangle())
                .padding(.vertical, 7)
                .padding(.leading, 10)
            }
            .buttonStyle(.plain)

            Button {
                appState.copyToClipboard(address, label: "IP 地址")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("复制 IP 到剪贴板")

            Button {
                appState.removeWirelessIP(address)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("从历史中移除")
        }
        .padding(.trailing, 4)
        .contextMenu {
            Button("填入输入框") {
                fillInput(with: address)
            }
            Button("复制 IP 地址") {
                appState.copyToClipboard(address, label: "IP 地址")
            }
            Button("从历史中移除") {
                appState.removeWirelessIP(address)
            }
        }
    }

    /// 点击历史项：把地址写入输入框；用户可继续编辑端口或直接点连接。
    private func fillInput(with address: String) {
        showIPHistory = false
        appState.wirelessInputAddress = address
    }
}

public struct HistoryView: View {
    let appState: AppState

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最近操作记录（最多 30 条）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if !appState.history.isEmpty {
                    Button("清空") {
                        appState.clearHistory()
                    }
                    .controlSize(.mini)
                }
                Button("返回设备") {
                    appState.activeView = .devices
                }
                .controlSize(.mini)
            }

            if appState.history.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("暂无安装或文件推送记录")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.history) { record in
                            historyRow(record)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .onAppear {
            appState.transferCoordinator.refreshHistoryFileAvailability()
        }
    }

    private func historyRow(_ record: HistoryRecord) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: record.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(record.succeeded ? .green : .red)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(record.fileName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(Self.timeFormatter.string(from: record.timestamp))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Text("\(record.deviceName) · \(record.message)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if let pkg = record.packageName {
                    Text(pkg)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            if appState.isHistoryRecordAvailable(record) && !appState.onlineDevices.isEmpty {
                Menu {
                    ForEach(appState.onlineDevices) { dev in
                        Button("再次\(record.kind == .apkInstall ? "安装" : "推送")到 \(dev.displayName)") {
                            appState.activeView = .devices
                            appState.startTransfer(urls: record.fileURLs, to: dev)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("重新安装或推送到在线设备")
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

public struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var launchAtLogin = LaunchAtLoginService.isEnabled

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("偏好设置")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button("返回设备") {
                        appState.activeView = .devices
                    }
                    .controlSize(.mini)
                }

                sectionBox(title: "工具路径检测") {
                    binaryStatusRow(title: "ADB", path: appState.adbPath, installTip: "brew install android-platform-tools")
                    TextField("自定义 adb 路径（留空则自动探测）", text: $appState.settings.customAdbPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))

                    Divider().padding(.vertical, 2)

                    binaryStatusRow(title: "scrcpy", path: appState.scrcpyPath, installTip: "brew install scrcpy")
                    TextField("自定义 scrcpy 路径（留空则自动探测）", text: $appState.settings.customScrcpyPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                }

                sectionBox(title: "文件推送与截图") {
                    HStack {
                        Text("非 APK 默认推送目录")
                            .font(.system(size: 11))
                        Spacer()
                    }
                    TextField("/sdcard/Download/", text: $appState.settings.pushDestination)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                    HStack {
                        Text("截图保存目录")
                            .font(.system(size: 11))
                        Spacer()
                        Button("选目录") {
                            pickDirectory { path in
                                appState.settings.screenshotDirectory = path
                            }
                        }
                        .controlSize(.mini)
                    }
                    TextField("~/Desktop", text: $appState.settings.screenshotDirectory)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                    Toggle("截图同时写入剪贴板", isOn: $appState.settings.copyScreenshotToClipboard)
                        .font(.system(size: 11.5))

                    Toggle("截图默认开启纯净状态栏（Demo Mode）", isOn: $appState.settings.cleanScreenshotByDefault)
                        .font(.system(size: 11.5))

                    Text("部分定制 ROM 可能忽略系统 Demo Mode 广播，不影响正常截图。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)

                    Divider().padding(.vertical, 2)

                    HStack {
                        Text("APK 提取保存目录")
                            .font(.system(size: 11))
                        Spacer()
                        Button("选目录") {
                            pickDirectory { path in
                                appState.settings.apkExportDirectory = path
                            }
                        }
                        .controlSize(.mini)
                    }
                    TextField("~/Desktop", text: $appState.settings.apkExportDirectory)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                }

                sectionBox(title: "屏幕录制 (Record Screen)") {
                    HStack {
                        Text("录屏保存目录")
                            .font(.system(size: 11))
                        Spacer()
                        Button("选目录") {
                            pickDirectory { path in
                                appState.settings.recordingDirectory = path
                            }
                        }
                        .controlSize(.mini)
                    }
                    TextField("~/Desktop", text: $appState.settings.recordingDirectory)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                    HStack {
                        Text("视频码率")
                            .font(.system(size: 11))
                        Spacer()
                        Picker("", selection: $appState.settings.recordingOptions.bitRate) {
                            ForEach(ScreenRecordingBitRate.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 170)
                    }

                    HStack {
                        Text("分辨率")
                            .font(.system(size: 11))
                        Spacer()
                        Picker("", selection: $appState.settings.recordingOptions.resolutionScale) {
                            ForEach(ScreenRecordingResolutionScale.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 170)
                    }

                    HStack {
                        Text("最大时长")
                            .font(.system(size: 11))
                        Spacer()
                        Picker("", selection: $appState.settings.recordingOptions.timeLimit) {
                            ForEach(ScreenRecordingTimeLimit.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 170)
                    }

                    Toggle("录屏时显示触摸点（Show Taps）", isOn: $appState.settings.recordingOptions.showTaps)
                        .font(.system(size: 11.5))
                    Toggle("附加 Bugreport 信息（--bugreport）", isOn: $appState.settings.recordingOptions.includeBugreportInfo)
                        .font(.system(size: 11.5))
                }

                sectionBox(title: "界面与系统") {
                    Toggle("菜单栏图标旁显示在线设备数量", isOn: $appState.settings.showDeviceCountInMenuBar)
                        .font(.system(size: 11.5))
                    Toggle("安装完成发送系统通知", isOn: $appState.settings.enableNotifications)
                        .font(.system(size: 11.5))
                    Toggle("开机自动启动 ADBBar", isOn: Binding(
                        get: { launchAtLogin },
                        set: { newValue in
                            do {
                                try LaunchAtLoginService.setEnabled(newValue)
                                launchAtLogin = newValue
                                appState.showToast(.success, newValue ? "已开启开机自启" : "已关闭开机自启")
                            } catch {
                                launchAtLogin = LaunchAtLoginService.isEnabled
                                appState.showToast(.warning, error.localizedDescription)
                            }
                        }
                    ))
                    .font(.system(size: 11.5))
                    .disabled(!LaunchAtLoginService.canConfigure)
                }

                sectionBox(title: "设备解锁密码") {
                    HStack(spacing: 8) {
                        let count = appState.configuredPasscodeSerials.count
                        Text(count > 0 ? "已为 \(count) 台设备配置本地加密密码" : "尚未配置设备解锁密码")
                            .font(.system(size: 11))
                            .foregroundStyle(count > 0 ? .primary : .secondary)
                        Spacer()
                        if count > 0 {
                            Button("清空全部") {
                                appState.clearAllUnlockPasscodes()
                            }
                            .controlSize(.mini)
                        }
                    }
                    Text("按设备序列号独立保存，使用 CryptoKit AES-GCM 加密写入本机 Application Support/ADBBar（权限 0600）。请在设备卡片「亮屏」右键或「⋯」菜单中设置。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                sectionBox(title: "版本与更新") {
                    updateSectionContent
                }

                HStack(spacing: 8) {
                    Button("重启 ADB 服务") {
                        appState.restartADBServer()
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("退出 ADBBar") {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxHeight: 390)
    }

    private var updateSectionContent: some View {
        let controller = appState.updateController
        let currentLabel = UpdateService.currentVersionString.map { "v\($0)" } ?? "开发版"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("当前版本：\(currentLabel)")
                    .font(.system(size: 11, design: .monospaced))
                Spacer()
                Button("检查更新") {
                    controller.checkForUpdates()
                }
                .controlSize(.mini)
                .disabled(controller.isBusy)
            }

            switch controller.phase {
            case .idle:
                EmptyView()
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在检查 GitHub 最新版本…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            case .upToDate(let ver):
                Label("已是最新版本（v\(ver)）", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
            case .available(let release):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("发现新版本 v\(release.version.displayString)")
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                    }
                    if let summary = release.briefSummary {
                        Text(summary)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    HStack(spacing: 6) {
                        if release.dmgURL != nil {
                            Button("下载并安装") {
                                controller.downloadAndInstall(release)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        Button("查看更新说明") {
                            controller.openReleasePage(release)
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
            case .downloading(let release, let progress):
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: progress)
                        .controlSize(.small)
                    Text("正在下载 v\(release.version.displayString)… \(Int(progress * 100))%")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            case .verifying:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 SHA-256…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            case .installing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在安装并准备重启…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            case .openedDMG(let release, _):
                Label("已打开 v\(release.version.displayString) DMG，请拖入「应用程序」覆盖安装", systemImage: "externaldrive")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
    }

    private func sectionBox<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            .padding(9)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func binaryStatusRow(title: String, path: String?, installTip: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(path != nil ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            Spacer()
            Text(path ?? "未找到（\(installTip)）")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func pickDirectory(onPicked: (String) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            onPicked(url.path)
        }
    }
}
