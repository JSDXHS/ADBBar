import SwiftUI

// MARK: - 联调工具抽屉（代理 / 路由 / 文本输入）

public struct DeviceToolkitDrawerView: View {
    @Bindable var appState: AppState
    let device: ADBDevice

    @State private var showDeepLinkHistory = false

    private var toolkit: DebugToolkitCoordinator {
        appState.toolkitCoordinator
    }

    public init(appState: AppState, device: ADBDevice) {
        self.appState = appState
        self.device = device
    }

    public var body: some View {
        @Bindable var bindableToolkit = toolkit

        VStack(alignment: .leading, spacing: 7) {
            tabBar(selection: $bindableToolkit.selectedTab)

            switch toolkit.selectedTab {
            case .proxy:
                proxyTabContent(toolkit: bindableToolkit)
            case .deepLink:
                deepLinkTabContent(toolkit: bindableToolkit)
            case .textInput:
                textInputTabContent(toolkit: bindableToolkit)
            case .display:
                displayTabContent(toolkit: bindableToolkit)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onChange(of: appState.deepLinkHistory.isEmpty) { _, isEmpty in
            if isEmpty {
                showDeepLinkHistory = false
            }
        }
        .onChange(of: toolkit.selectedTab) { _, newTab in
            showDeepLinkHistory = false
            if newTab == .display && (toolkit.resolutionWidthInput.isEmpty || toolkit.resolutionHeightInput.isEmpty || toolkit.smallestWidthInput.isEmpty) {
                toolkit.prefillDisplayInputs(from: device, clearIfMissing: false)
            }
        }
    }

    private func tabBar(selection: Binding<DeviceToolkitTab>) -> some View {
        HStack(spacing: 4) {
            ForEach(DeviceToolkitTab.allCases) { tab in
                let isSelected = selection.wrappedValue == tab
                Button {
                    selection.wrappedValue = tab
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 9.5, weight: .medium))
                        Text(tab.shortTitle)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
        .padding(2.5)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: Tab 1 - 抓包代理

    private func proxyTabContent(toolkit: DebugToolkitCoordinator) -> some View {
        @Bindable var bindableToolkit = toolkit
        let isBusy = toolkit.isBusy("proxy:\(device.serial)")
        let hasActiveProxy = device.hasActiveProxy
        let currentTarget = "\(toolkit.proxyHostInput.trimmingCharacters(in: .whitespacesAndNewlines)):\(appState.settings.proxyPort.trimmingCharacters(in: .whitespacesAndNewlines))"
        let isSameAsActive = hasActiveProxy && device.httpProxy == currentTarget

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    TextField("Mac 局域网 IP", text: $bindableToolkit.proxyHostInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .onSubmit {
                            toolkit.enableProxy(for: device)
                        }

                    Button {
                        toolkit.refreshHostIP(for: device)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("重新自动获取 Mac 局域网 IP")
                }
                .frame(maxWidth: .infinity)
                .adbInlineInputContainer(leading: 6, trailing: 3)

                Text(":")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                TextField("端口", text: $appState.settings.proxyPort)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .frame(width: 48)
                    .adbInlineInputContainer(leading: 4, trailing: 4)
                    .onSubmit {
                        toolkit.enableProxy(for: device)
                    }

                if isSameAsActive {
                    Button {
                        toolkit.clearProxy(for: device)
                    } label: {
                        if isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("关闭")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(isBusy)
                } else {
                    Button {
                        toolkit.enableProxy(for: device)
                    } label: {
                        if isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text(hasActiveProxy ? "更新" : "开启")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
            }

            HStack(spacing: 4) {
                ForEach(ProxyPresetPort.allCases) { preset in
                    let isSelected = appState.settings.proxyPort.trimmingCharacters(in: .whitespacesAndNewlines) == preset.rawValue
                    Button {
                        appState.settings.proxyPort = preset.rawValue
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(preset.helpText)
                }

                Spacer(minLength: 4)

                subnetIndicator
            }
        }
    }

    @ViewBuilder
    private var subnetIndicator: some View {
        if let deviceIP = device.effectiveIPAddress, !toolkit.proxyHostInput.isEmpty {
            let same = LocalNetworkService.isSameSubnet24(deviceIP, toolkit.proxyHostInput)
            HStack(spacing: 3) {
                Circle()
                    .fill(same ? Color.green : Color.orange)
                    .frame(width: 5.5, height: 5.5)
                Text(same ? "同网段" : "异网段")
                    .font(.system(size: 9.5))
                    .foregroundStyle(same ? Color.secondary : Color.orange)
            }
            .help(same ? "手机 (\(deviceIP)) 与 Mac 处于同一网段" : "手机 IP (\(deviceIP)) 与当前代理主机可能不在同一局域网")
        }
    }

    // MARK: Tab 2 - 路由跳转

    private func deepLinkTabContent(toolkit: DebugToolkitCoordinator) -> some View {
        @Bindable var bindableToolkit = toolkit
        let isBusy = toolkit.isBusy("deeplink:\(device.serial)")
        let lastResult = toolkit.lastDeepLinkResults[device.serial]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    TextField("输入 scheme:// 或 https:// 链接", text: $bindableToolkit.deepLinkInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .onSubmit {
                            showDeepLinkHistory = false
                            toolkit.openDeepLink(for: device)
                        }

                    if !appState.deepLinkHistory.isEmpty {
                        Button {
                            showDeepLinkHistory.toggle()
                        } label: {
                            Image(systemName: showDeepLinkHistory ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(showDeepLinkHistory ? Color.accentColor : .secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showDeepLinkHistory ? "收起历史路由" : "展开历史路由")
                    }
                }
                .frame(maxWidth: .infinity)
                .adbInlineInputContainer(leading: 6, trailing: 3)

                Button {
                    showDeepLinkHistory = false
                    toolkit.openDeepLink(for: device)
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("跳转")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }

            HStack(spacing: 5) {
                compactPillButton(icon: "qrcode.viewfinder", title: "扫剪贴板码", tint: .teal) {
                    showDeepLinkHistory = false
                    toolkit.scanClipboardQRCodeAndOpen(for: device)
                }
                .help("识别 Mac 剪贴板中的二维码图片并直接在手机上拉起 URL")

                compactPillButton(icon: "doc.on.clipboard", title: "贴剪贴板", tint: .secondary) {
                    toolkit.pasteClipboardToDeepLink()
                }
                .help("将剪贴板文本填入输入框")

                Spacer(minLength: 4)

                if let result = lastResult {
                    Button {
                        if let act = result.activity {
                            appState.copyToClipboard(act, label: "跳转页面")
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9))
                            Text(result.totalTimeMs.map { "\($0)ms" } ?? "已拉起")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        }
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.green.opacity(0.11))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(result.activity.map { "最近拉起：\($0)（点击复制）" } ?? result.uri)
                }
            }

            if showDeepLinkHistory {
                deepLinkHistoryList(toolkit: toolkit)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func deepLinkHistoryList(toolkit: DebugToolkitCoordinator) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("历史路由")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空") {
                    appState.clearDeepLinkHistory()
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(appState.deepLinkHistory, id: \.self) { uri in
                        HStack(spacing: 0) {
                            Button {
                                toolkit.deepLinkInput = uri
                                showDeepLinkHistory = false
                            } label: {
                                Text(uri)
                                    .font(.system(size: 10, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 5.5)
                                    .padding(.leading, 8)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                appState.copyToClipboard(uri, label: "链接")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("复制链接")

                            Button {
                                appState.removeDeepLink(uri)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("从历史移除")
                        }
                        .padding(.trailing, 2)
                    }
                }
            }
            .frame(maxHeight: 120)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: Tab 3 - 文本输入

    private func textInputTabContent(toolkit: DebugToolkitCoordinator) -> some View {
        @Bindable var bindableToolkit = toolkit
        let isBusy = toolkit.isBusy("text:\(device.serial)")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                TextField("输入英文 / 数字 / 符号穿透到手机", text: $bindableToolkit.textInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .frame(maxWidth: .infinity)
                    .adbInlineInputContainer()
                    .onSubmit {
                        toolkit.sendTextInput(for: device)
                    }

                Button {
                    toolkit.sendTextInput(for: device)
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("发送")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }

            HStack(spacing: 5) {
                compactPillButton(icon: "doc.on.clipboard", title: "发剪贴板", tint: .accentColor) {
                    toolkit.sendClipboardText(for: device)
                }
                .help("直接将 Mac 剪贴板文本输入到手机当前焦点框")

                compactPillButton(icon: "delete.left", title: "退格", tint: .secondary) {
                    toolkit.sendKeyEvent(67, for: device, label: "退格键")
                }
                .help("发送一次退格键 (KEYCODE_DEL)")

                compactPillButton(icon: "return", title: "回车", tint: .secondary) {
                    toolkit.sendKeyEvent(66, for: device, label: "回车键")
                }
                .help("发送一次回车键 (KEYCODE_ENTER)")

                Spacer(minLength: 4)

                Button {
                    toolkit.pressEnterAfterTextInput.toggle()
                } label: {
                    Text("自动回车")
                        .font(.system(size: 9.5, weight: toolkit.pressEnterAfterTextInput ? .semibold : .regular))
                        .foregroundStyle(toolkit.pressEnterAfterTextInput ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(toolkit.pressEnterAfterTextInput ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("发送文本后自动补一次回车键")
            }

            Text("提示：原生 input text 仅支持 ASCII 字符；中文建议使用 scrcpy 投屏粘贴。")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Tab 4 - 显示调节、深色模式与纯净截图

    private func displayTabContent(toolkit: DebugToolkitCoordinator) -> some View {
        @Bindable var bindableToolkit = toolkit
        let isNightBusy = toolkit.isBusy("night:\(device.serial)")
        let isDisplayBusy = toolkit.isBusy("display:\(device.serial)")
        let previewDpi = toolkit.previewTargetDensityDpi(for: device)

        return VStack(alignment: .leading, spacing: 8) {
            // 外观（深色模式） + 纯净截图
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(DeviceNightMode.allCases) { mode in
                        let isSelected = device.nightMode == mode
                        Button {
                            toolkit.setNightMode(mode, for: device)
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3.5)
                                .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isNightBusy)
                        .help("切换为\(mode.title)模式（cmd uimode night \(mode.cliArgument)）")
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))

                compactPillButton(icon: "sparkles", title: "纯净截图", tint: .teal) {
                    toolkit.takeCleanScreenshot(for: device)
                }
                .help("临时开启 SystemUI Demo Mode 伪装 12:00 / 满电 / 满信号 / 零通知截图，截完自动恢复")
            }

            Divider().opacity(0.5)

            // 分辨率（wm size）
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text("分辨率")
                        .font(.system(size: 10, weight: .semibold))
                    if let cur = device.resolution {
                        Text(cur.replacingOccurrences(of: "x", with: "×"))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(device.overrideResolution != nil ? Color.indigo : Color.secondary)
                    }
                    if device.overrideResolution != nil {
                        Text("已改")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.indigo)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    Spacer()
                    if device.overrideResolution != nil {
                        Button("重置") {
                            toolkit.resetResolution(for: device)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.indigo)
                        .buttonStyle(.plain)
                        .disabled(isDisplayBusy)
                    }
                }

                HStack(spacing: 5) {
                    TextField("宽", text: $bindableToolkit.resolutionWidthInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .adbInlineInputContainer()
                        .onSubmit { toolkit.applyResolution(for: device) }

                    Text("×")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("高", text: $bindableToolkit.resolutionHeightInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .adbInlineInputContainer()
                        .onSubmit { toolkit.applyResolution(for: device) }

                    Button {
                        toolkit.applyResolution(for: device)
                    } label: {
                        if isDisplayBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("应用")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDisplayBusy)
                }

                HStack(spacing: 4) {
                    ForEach(DisplayResolutionPreset.allCases) { preset in
                        let isActive = device.resolution == preset.rawValue
                        Button {
                            toolkit.resolutionWidthInput = "\(preset.width)"
                            toolkit.resolutionHeightInput = "\(preset.height)"
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 9, weight: isActive ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(isActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("填入 \(preset.label) 后点击「应用」")
                    }
                    Spacer(minLength: 0)
                }
            }

            Divider().opacity(0.5)

            // 最小宽度（sw dp / wm density）
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text("最小宽度")
                        .font(.system(size: 10, weight: .semibold))
                    if let sw = device.smallestWidthDp, let dpi = device.effectiveDensity {
                        Text("\(sw)dp · \(dpi)dpi")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(device.overrideDensity != nil ? Color.indigo : Color.secondary)
                    }
                    if device.overrideDensity != nil {
                        Text("已改")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.indigo)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    Spacer()
                    if device.overrideDensity != nil {
                        Button("重置") {
                            toolkit.resetDensity(for: device)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.indigo)
                        .buttonStyle(.plain)
                        .disabled(isDisplayBusy)
                    }
                }

                HStack(spacing: 5) {
                    HStack(spacing: 3) {
                        TextField("如 360", text: $bindableToolkit.smallestWidthInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit { toolkit.applySmallestWidth(for: device) }
                        Text("dp")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .adbInlineInputContainer()

                    if let previewDpi {
                        Text("→ \(previewDpi)dpi")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }

                    Button {
                        toolkit.applySmallestWidth(for: device)
                    } label: {
                        if isDisplayBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("应用")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDisplayBusy)
                }

                HStack(spacing: 4) {
                    ForEach(SmallestWidthPreset.allCases) { preset in
                        let isActive = device.smallestWidthDp == preset.rawValue
                        Button {
                            toolkit.smallestWidthInput = "\(preset.rawValue)"
                        } label: {
                            Text("\(preset.label)dp")
                                .font(.system(size: 9, weight: isActive ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(isActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(preset.helpText)
                    }

                    Spacer(minLength: 0)

                    if device.hasDisplayOverride {
                        Button("全部重置") {
                            toolkit.resetAllDisplayOverrides(for: device)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.indigo)
                        .buttonStyle(.plain)
                        .disabled(isDisplayBusy)
                    }
                }
            }
        }
    }

    private func compactPillButton(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.055))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
