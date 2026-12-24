import SwiftUI

// MARK: - 全局代理警示徽章

public struct DeviceProxyBadgeRow: View {
    let appState: AppState
    let device: ADBDevice
    let proxy: String

    private var isBusy: Bool {
        appState.toolkitCoordinator.isBusy("proxy:\(device.serial)")
    }

    public init(appState: AppState, device: ADBDevice, proxy: String) {
        self.appState = appState
        self.device = device
        self.proxy = proxy
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "network.badge.shield.half.filled")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.orange)

            Text("全局代理 \(proxy)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            Button {
                appState.clearDeviceProxy(for: device)
            } label: {
                HStack(spacing: 3) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9.5))
                    }
                    Text("关闭代理")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.orange)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help("一键清除全局代理（防止拔线后手机断网）")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(Color.orange.opacity(0.11))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - 显示覆写警示徽章

public struct DeviceDisplayOverrideBadgeRow: View {
    let appState: AppState
    let device: ADBDevice
    let summary: String

    private var isBusy: Bool {
        appState.toolkitCoordinator.isBusy("display:\(device.serial)")
    }

    public init(appState: AppState, device: ADBDevice, summary: String) {
        self.appState = appState
        self.device = device
        self.summary = summary
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.indigo)

            Text("已改显示 \(summary)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.indigo)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            Button {
                appState.resetDisplayOverrides(for: device)
            } label: {
                HStack(spacing: 3) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .font(.system(size: 9.5))
                    }
                    Text("一键重置")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.indigo)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help("同时重置分辨率（wm size reset）与最小宽度（wm density reset）")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(Color.indigo.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.indigo.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - 设备解锁密码内联编辑条（按设备独立、AES-GCM 加密存储）

public struct DevicePasscodeEditorRow: View {
    let appState: AppState
    let device: ADBDevice

    @State private var passcodeDraft = ""
    @State private var isRevealed = false

    private var hasExistingPasscode: Bool {
        appState.hasUnlockPasscode(for: device.serial)
    }

    public init(appState: AppState, device: ADBDevice) {
        self.appState = appState
        self.device = device
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "key.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("解锁密码（AES-GCM 本地加密）")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Button {
                    passcodeDraft = ""
                    appState.cancelEditingUnlockPasscode()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("取消并收起")
            }

            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    Group {
                        if isRevealed {
                            TextField("输入数字 PIN 或 ASCII 密码", text: $passcodeDraft)
                        } else {
                            SecureField("输入数字 PIN 或 ASCII 密码", text: $passcodeDraft)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .onSubmit {
                        submit()
                    }

                    Button {
                        isRevealed.toggle()
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isRevealed ? "隐藏密码" : "临时明文核对")
                }
                .adbInlineInputContainer(leading: 6, trailing: 3)
                .frame(maxWidth: .infinity)

                Button("保存") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(passcodeDraft.isEmpty)

                if hasExistingPasscode {
                    Button("清除") {
                        passcodeDraft = ""
                        appState.removeUnlockPasscode(for: device.serial, deviceName: device.displayName)
                    }
                    .controlSize(.small)
                    .foregroundStyle(.red)
                }
            }

            Text("仅作用于当前设备（\(device.serial)）；MIUI 等机型需开启「USB 调试（安全设置）」。")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(Color.orange.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onDisappear {
            passcodeDraft = ""
            isRevealed = false
        }
    }

    private func submit() {
        if appState.saveUnlockPasscode(passcodeDraft, for: device) {
            passcodeDraft = ""
            isRevealed = false
        }
    }
}

// MARK: - 前台应用增强卡片

public struct ForegroundAppCardView: View {
    let appState: AppState
    let device: ADBDevice
    let activity: String

    @State private var confirmClearData = false
    @State private var confirmResetTask: Task<Void, Never>?

    private var packageName: String? {
        device.foregroundPackageName
    }

    private var isRestarting: Bool {
        appState.toolkitCoordinator.isBusy("restart:\(device.serial)")
    }

    private var isClearing: Bool {
        appState.toolkitCoordinator.isBusy("clear:\(device.serial)")
    }

    private var isExtracting: Bool {
        appState.toolkitCoordinator.isBusy("extract:\(device.serial)")
    }

    private var isBgKilling: Bool {
        appState.toolkitCoordinator.isBusy("bgkill:\(device.serial)")
    }

    public init(appState: AppState, device: ADBDevice, activity: String) {
        self.appState = appState
        self.device = device
        self.activity = activity
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "app.dashed")
                    .font(.system(size: 10))
                    .foregroundStyle(.blue)
                Text(activity)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    tinyIconButton(icon: "doc.on.doc", help: "复制前台 Activity") {
                        appState.copyToClipboard(activity, label: "Activity")
                    }
                    tinyIconButton(icon: "arrow.clockwise", help: "重新读取前台 Activity") {
                        appState.inspectForegroundActivity(for: device)
                    }
                    tinyIconButton(icon: "xmark", help: "收起前台应用信息") {
                        appState.clearForegroundActivity(for: device.serial)
                    }
                }
            }

            if let pkg = packageName {
                HStack(spacing: 4) {
                    miniAppActionButton(
                        title: "重启",
                        icon: "arrow.clockwise",
                        tint: .blue,
                        isBusy: isRestarting
                    ) {
                        appState.forceRestartApp(packageName: pkg, on: device)
                    }
                    .help("强杀进程并冷启动 \(pkg)")

                    miniAppActionButton(
                        title: confirmClearData ? "确认?" : "清数据",
                        icon: confirmClearData ? "exclamationmark.triangle.fill" : "trash",
                        tint: confirmClearData ? .red : .orange,
                        background: confirmClearData ? Color.red.opacity(0.16) : Color.primary.opacity(0.05),
                        isBusy: isClearing
                    ) {
                        handleClearDataTap(packageName: pkg)
                    }
                    .help(confirmClearData ? "再次点击立即执行 pm clear（不可撤销）" : "清除 \(pkg) 全部本地数据（需二次点击确认）")

                    miniAppActionButton(
                        title: "提APK",
                        icon: "arrow.down.doc",
                        tint: .teal,
                        isBusy: isExtracting
                    ) {
                        appState.exportInstalledAPK(packageName: pkg, on: device)
                    }
                    .help("导出 \(pkg) 的安装包到 Mac（兼容 Split APKs）")

                    miniAppActionButton(
                        title: "详情",
                        icon: "info.circle",
                        tint: .secondary
                    ) {
                        appState.openAppDetails(packageName: pkg, on: device)
                    }
                    .help("在手机中打开 \(pkg) 系统应用详情页")

                    miniAppActionButton(
                        title: "杀后台",
                        icon: "bolt.slash",
                        tint: .purple,
                        isBusy: isBgKilling
                    ) {
                        appState.simulateBackgroundKill(packageName: pkg, on: device)
                    }
                    .help("退桌面并执行 am kill 模拟系统回收进程")
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(Color.blue.opacity(0.07))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onChange(of: activity) { _, _ in
            resetClearConfirmation()
        }
        .onDisappear {
            confirmResetTask?.cancel()
            confirmResetTask = nil
        }
    }

    private func handleClearDataTap(packageName: String) {
        if confirmClearData {
            resetClearConfirmation()
            appState.clearAppData(packageName: packageName, on: device)
            return
        }
        confirmClearData = true
        confirmResetTask?.cancel()
        confirmResetTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                confirmClearData = false
            }
        }
    }

    private func resetClearConfirmation() {
        confirmResetTask?.cancel()
        confirmResetTask = nil
        confirmClearData = false
    }

    private func tinyIconButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func miniAppActionButton(
        title: String,
        icon: String,
        tint: Color,
        background: Color = Color.primary.opacity(0.05),
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 10, height: 10)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 8.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 3)
            .padding(.vertical, 3.5)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

extension View {
    /// 统一设备卡片与联调抽屉内圆角输入容器的高度、内边距、背景与边框样式。
    func adbInlineInputContainer(leading: CGFloat = 6, trailing: CGFloat = 6) -> some View {
        self
            .frame(minHeight: 19)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }
}
