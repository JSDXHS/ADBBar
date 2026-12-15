import SwiftUI

public struct WirelessConnectBar: View {
    @Bindable var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi")
                .font(.system(size: 12))
                .foregroundStyle(.teal)

            TextField("输入 IP 或 IP:端口（默认 5555）", text: $appState.wirelessInputAddress)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .onSubmit {
                    appState.connectWirelessManually()
                }

            Button {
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
