import AppKit
import Foundation
import Observation

// WHY: 叠加在 NSStatusBarButton 之上的透明拦截层，
// 既不破坏按钮原有的模板图标/文字渲染，又能稳定接收来自 Finder 的文件拖拽并转发左/右键点击。
private final class StatusBarDropOverlayView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onDragEntered: (([URL]) -> Void)?
    var onDragExited: (() -> Void)?
    var onFilesDropped: (([URL]) -> Bool)?

    private var isDropHighlighted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isDropHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5)
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?()
        } else {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        isDropHighlighted = true
        onDragEntered?(urls)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        return urls.isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropHighlighted = false
        onDragExited?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        return onFilesDropped?(urls) ?? false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropHighlighted = false
    }

    private func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        guard let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return objects
    }
}

private enum StatusBarIconState: Equatable {
    case connected
    case disconnected
    case transferring
    case recording
}

private struct StatusBarSnapshot: Equatable {
    let iconState: StatusBarIconState
    let title: String
    let isBoldTitle: Bool
    let toolTip: String
}

// WHY: 使用固定 18×18pt 的安全画布手动绘制纯色模板矢量图标（isTemplate = true），并缓存静态 NSImage 实例，
// 彻底避免 macOS 活跃菜单栏裁切问题以及进度更新/录屏计时期间每帧重绘 CoreGraphics。
private enum StatusBarIconRenderer {
    private static let connectedIcon = makeIcon(state: .connected)
    private static let disconnectedIcon = makeIcon(state: .disconnected)
    private static let transferringIcon = makeIcon(state: .transferring)
    private static let recordingIcon = makeIcon(state: .recording)

    static func icon(for state: StatusBarIconState) -> NSImage {
        switch state {
        case .connected: return connectedIcon
        case .disconnected: return disconnectedIcon
        case .transferring: return transferringIcon
        case .recording: return recordingIcon
        }
    }

    private static func makeIcon(state: StatusBarIconState) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)

            switch state {
            case .connected:
                drawStandingAndroid(in: ctx, alpha: 1.0)
            case .disconnected:
                drawStandingAndroid(in: ctx, alpha: 0.42)
            case .transferring:
                drawTransferBadge(in: ctx)
            case .recording:
                drawRecordingBadge(in: ctx)
            }
            return true
        }
        // WHY: 录屏状态需要显眼的系统红色实心指示灯，不能作为单色模板图标渲染。
        image.isTemplate = (state != .recording)
        return image
    }

    private static func drawStandingAndroid(in ctx: CGContext, alpha: CGFloat) {
        let centerX: CGFloat = 9.0
        let color = NSColor.black.withAlphaComponent(alpha).cgColor

        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let headBaseY: CGFloat = 11.3
        let headRadius: CGFloat = 3.7
        let headAndEyes = CGMutablePath()
        headAndEyes.move(to: CGPoint(x: centerX - headRadius, y: headBaseY))
        headAndEyes.addArc(
            center: CGPoint(x: centerX, y: headBaseY),
            radius: headRadius,
            startAngle: .pi,
            endAngle: 0,
            clockwise: true
        )
        headAndEyes.closeSubpath()

        let eyeOffsetX: CGFloat = 1.45
        let eyeY: CGFloat = headBaseY + 1.6
        let eyeRadius: CGFloat = 0.58
        headAndEyes.addEllipse(in: CGRect(x: centerX - eyeOffsetX - eyeRadius, y: eyeY - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2))
        headAndEyes.addEllipse(in: CGRect(x: centerX + eyeOffsetX - eyeRadius, y: eyeY - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2))
        ctx.addPath(headAndEyes)
        ctx.fillPath(using: .evenOdd)

        let antennaStartRadius = headRadius - 0.2
        let antennaEndRadius = headRadius + 1.55
        let angles: [CGFloat] = [122 * .pi / 180, 58 * .pi / 180]
        ctx.setLineWidth(1.05)
        for angle in angles {
            ctx.move(to: CGPoint(
                x: centerX + cos(angle) * antennaStartRadius,
                y: headBaseY + sin(angle) * antennaStartRadius
            ))
            ctx.addLine(to: CGPoint(
                x: centerX + cos(angle) * antennaEndRadius,
                y: headBaseY + sin(angle) * antennaEndRadius
            ))
        }
        ctx.strokePath()

        let bodyRect = CGRect(x: centerX - headRadius, y: 4.6, width: headRadius * 2, height: 6.0)
        let bodyCorner: CGFloat = 1.15
        let bodyPath = CGMutablePath()
        bodyPath.move(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY))
        bodyPath.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY))
        bodyPath.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY + bodyCorner))
        bodyPath.addArc(
            tangent1End: CGPoint(x: bodyRect.maxX, y: bodyRect.minY),
            tangent2End: CGPoint(x: bodyRect.maxX - bodyCorner, y: bodyRect.minY),
            radius: bodyCorner
        )
        bodyPath.addLine(to: CGPoint(x: bodyRect.minX + bodyCorner, y: bodyRect.minY))
        bodyPath.addArc(
            tangent1End: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
            tangent2End: CGPoint(x: bodyRect.minX, y: bodyRect.minY + bodyCorner),
            radius: bodyCorner
        )
        bodyPath.closeSubpath()
        ctx.addPath(bodyPath)
        ctx.fillPath()

        let armWidth: CGFloat = 1.3
        let armHeight: CGFloat = 4.7
        let armGap: CGFloat = 0.65
        let armY: CGFloat = 5.7
        let leftArm = CGPath(roundedRect: CGRect(x: bodyRect.minX - armGap - armWidth, y: armY, width: armWidth, height: armHeight), cornerWidth: armWidth / 2, cornerHeight: armWidth / 2, transform: nil)
        let rightArm = CGPath(roundedRect: CGRect(x: bodyRect.maxX + armGap, y: armY, width: armWidth, height: armHeight), cornerWidth: armWidth / 2, cornerHeight: armWidth / 2, transform: nil)
        ctx.addPath(leftArm)
        ctx.addPath(rightArm)
        ctx.fillPath()

        let legWidth: CGFloat = 1.55
        let legRectLeft = CGRect(x: 6.35, y: 2.0, width: legWidth, height: 3.0)
        let legRectRight = CGRect(x: 10.1, y: 2.0, width: legWidth, height: 3.0)
        let leftLeg = CGPath(roundedRect: legRectLeft, cornerWidth: legWidth / 2, cornerHeight: legWidth / 2, transform: nil)
        let rightLeg = CGPath(roundedRect: legRectRight, cornerWidth: legWidth / 2, cornerHeight: legWidth / 2, transform: nil)
        ctx.addPath(leftLeg)
        ctx.addPath(rightLeg)
        ctx.fillPath()

        ctx.restoreGState()
    }

    private static func drawTransferBadge(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.cgColor)

        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: 2.2, y: 2.2, width: 13.6, height: 13.6))

        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 8.1, y: 12.6))
        arrow.addLine(to: CGPoint(x: 9.9, y: 12.6))
        arrow.addLine(to: CGPoint(x: 9.9, y: 8.6))
        arrow.addLine(to: CGPoint(x: 12.1, y: 8.6))
        arrow.addLine(to: CGPoint(x: 9.0, y: 5.1))
        arrow.addLine(to: CGPoint(x: 5.9, y: 8.6))
        arrow.addLine(to: CGPoint(x: 8.1, y: 8.6))
        arrow.closeSubpath()

        path.addPath(arrow)
        ctx.addPath(path)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    private static func drawRecordingBadge(in ctx: CGContext) {
        ctx.saveGState()
        let red = NSColor.systemRed.cgColor
        ctx.setStrokeColor(red)
        ctx.setFillColor(red)

        let center = CGPoint(x: 9.0, y: 9.0)
        let outerRadius: CGFloat = 6.0
        ctx.setLineWidth(1.5)
        ctx.addEllipse(in: CGRect(
            x: center.x - outerRadius,
            y: center.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        ))
        ctx.strokePath()

        let innerRadius: CGFloat = 3.2
        ctx.addEllipse(in: CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        ))
        ctx.fillPath()
        ctx.restoreGState()
    }
}

private final class MirrorDropCaptureView: NSView {
    var onFilesDropped: (([URL]) -> Bool)?
    var onDragExited: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // GOTCHA: WindowServer 会穿透全透明像素（alpha == 0），必须绘制轻微半透明高亮确保稳定接收拖拽松手。
        NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractFileURLs(from: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractFileURLs(from: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExited?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        return onFilesDropped?(urls) ?? false
    }

    private func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}

// WHY: macOS 多显示器开启「显示器具有单独的空间」时，非活跃显示器顶部的状态栏图标只是 WindowServer 镜像，
// 不会向原 NSStatusBarButton 投递拖拽事件。
// 采用「屏幕数量变化监听 + 全局左键拖拽事件按需激活」替代永久 80ms 轮询：空闲和单屏状态下 0 CPU 唤醒与 0 剪贴板 IPC。
@MainActor
private final class InactiveScreenDragMonitor {
    private struct ActiveMirrorSession {
        let mirrorRect: NSRect
        let hitRect: NSRect
        let screen: NSScreen
        let urls: [URL]
    }

    private weak var statusItem: NSStatusItem?
    private unowned let appState: AppState
    private unowned let panelController: FloatingPanelController

    private var screenChangeObserver: NSObjectProtocol?
    private var globalDragMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var activeSessionTimer: Timer?
    private var lastProbeTimestamp: TimeInterval = 0
    private var baselineDragChangeCount: Int
    private var activeSession: ActiveMirrorSession?
    private var capturePanel: NSPanel?
    private var captureView: MirrorDropCaptureView?

    init(statusItem: NSStatusItem, appState: AppState, panelController: FloatingPanelController) {
        self.statusItem = statusItem
        self.appState = appState
        self.panelController = panelController
        self.baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
    }

    func start() {
        stop()
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncMonitorStateForScreens()
            }
        }
        syncMonitorStateForScreens()
    }

    func stop() {
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
        teardownDragMonitors()
        stopActiveSessionTimer()
        hideCapturePanel()
        activeSession = nil
    }

    private func syncMonitorStateForScreens() {
        if NSScreen.screens.count > 1 {
            installDragMonitorsIfNeeded()
        } else {
            teardownDragMonitors()
            stopActiveSessionTimer()
            hideCapturePanel()
            activeSession = nil
        }
    }

    private func installDragMonitorsIfNeeded() {
        guard globalDragMonitor == nil else { return }
        baselineDragChangeCount = NSPasteboard(name: .drag).changeCount

        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDragged()
            }
        }

        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseUp()
            }
        }
    }

    private func teardownDragMonitors() {
        if let globalDragMonitor {
            NSEvent.removeMonitor(globalDragMonitor)
            self.globalDragMonitor = nil
        }
        if let globalMouseUpMonitor {
            NSEvent.removeMonitor(globalMouseUpMonitor)
            self.globalMouseUpMonitor = nil
        }
    }

    private func handleGlobalMouseUp() {
        if let session = activeSession {
            let mouseLoc = NSEvent.mouseLocation
            if appState.isExternalDragActive && session.hitRect.contains(mouseLoc) {
                appState.handleStatusBarDrop(urls: session.urls)
            }
            endActiveSession()
        }
        baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
    }

    private func handleGlobalMouseDragged() {
        guard activeSession == nil, !appState.isExternalDragActive else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProbeTimestamp >= 0.05 else { return }
        lastProbeTimestamp = now

        let screens = NSScreen.screens
        guard screens.count > 1 else { return }

        guard let button = statusItem?.button,
              let buttonWindow = button.window,
              let activeScreen = buttonWindow.screen else { return }

        let activeBtnRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let rightOffset = activeScreen.frame.maxX - activeBtnRect.maxX
        let btnWidth = max(activeBtnRect.width, 28)
        let mouseLoc = NSEvent.mouseLocation

        // 先做纯内存坐标命中，只有光标确实进入某块副屏镜像热区才读取 drag pasteboard，避免拖拽普通文本/窗口时产生 IPC。
        var matchedScreenRect: (mirror: NSRect, hit: NSRect, screen: NSScreen)?
        for screen in screens where screen != activeScreen {
            let menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, max(NSStatusBar.system.thickness, 24))
            let mirrorRect = NSRect(
                x: screen.frame.maxX - rightOffset - btnWidth,
                y: screen.frame.maxY - menuBarHeight,
                width: btnWidth,
                height: menuBarHeight
            )
            let hitRect = mirrorRect.insetBy(dx: -22, dy: -8)
            if hitRect.contains(mouseLoc) {
                matchedScreenRect = (mirrorRect, hitRect, screen)
                break
            }
        }

        guard let matched = matchedScreenRect else { return }

        let dragPB = NSPasteboard(name: .drag)
        guard dragPB.changeCount != baselineDragChangeCount else { return }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = dragPB.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return }

        activeSession = ActiveMirrorSession(
            mirrorRect: matched.mirror,
            hitRect: matched.hit,
            screen: matched.screen,
            urls: urls
        )
        showCapturePanel(at: matched.mirror, screen: matched.screen)
        appState.handleStatusBarDragEntered(urls: urls, openDefaultPanel: false)
        panelController.openForDrag(at: matched.mirror, on: matched.screen)
        startActiveSessionTimer()
    }

    private func startActiveSessionTimer() {
        stopActiveSessionTimer()
        activeSessionTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickActiveSession()
            }
        }
    }

    private func stopActiveSessionTimer() {
        activeSessionTimer?.invalidate()
        activeSessionTimer = nil
    }

    private func tickActiveSession() {
        guard let session = activeSession else {
            stopActiveSessionTimer()
            return
        }

        let isLeftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
        if !isLeftMouseDown {
            handleGlobalMouseUp()
            return
        }

        if !appState.isExternalDragActive {
            endActiveSession()
            return
        }

        let mouseLoc = NSEvent.mouseLocation
        if !session.hitRect.contains(mouseLoc) {
            hideCapturePanel()
            panelController.scheduleDragExitCheck(anchorRect: session.mirrorRect, on: session.screen)
        }
    }

    private func endActiveSession() {
        stopActiveSessionTimer()
        hideCapturePanel()
        activeSession = nil
    }

    private func showCapturePanel(at mirrorRect: NSRect, screen: NSScreen) {
        let panel: NSPanel
        let view: MirrorDropCaptureView
        if let existingPanel = capturePanel, let existingView = captureView {
            panel = existingPanel
            view = existingView
        } else {
            view = MirrorDropCaptureView(frame: .zero)
            panel = NSPanel(
                contentRect: mirrorRect,
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.contentView = view
            capturePanel = panel
            captureView = view
        }

        view.onFilesDropped = { [weak self] urls in
            guard let self else { return false }
            self.endActiveSession()
            self.appState.handleStatusBarDrop(urls: urls)
            return true
        }

        view.onDragExited = { [weak self] in
            guard let self, let session = self.activeSession else { return }
            self.hideCapturePanel()
            self.panelController.scheduleDragExitCheck(anchorRect: session.mirrorRect, on: session.screen)
        }

        var panelRect = mirrorRect.insetBy(dx: -6, dy: 0)
        if panelRect.maxY > screen.frame.maxY {
            panelRect.size.height = screen.frame.maxY - panelRect.minY
        }
        panel.setFrame(panelRect, display: true)
        panel.orderFrontRegardless()
    }

    private func hideCapturePanel() {
        capturePanel?.orderOut(nil)
    }
}

@MainActor
public final class StatusBarController {
    private let appState: AppState
    private let panelController: FloatingPanelController
    private let statusItem: NSStatusItem
    private let dropOverlay = StatusBarDropOverlayView(frame: .zero)
    private var inactiveMonitor: InactiveScreenDragMonitor?
    private var lastSnapshot: StatusBarSnapshot?
    private var isStopped = false

    public init(appState: AppState, panelController: FloatingPanelController) {
        self.appState = appState
        self.panelController = panelController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        configureButton()
        bindState()

        let monitor = InactiveScreenDragMonitor(statusItem: statusItem, appState: appState, panelController: panelController)
        monitor.start()
        self.inactiveMonitor = monitor
    }

    public func stop() {
        isStopped = true
        inactiveMonitor?.stop()
        inactiveMonitor = nil
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        updateButtonAppearance()

        dropOverlay.frame = button.bounds
        dropOverlay.autoresizingMask = [.width, .height]

        dropOverlay.onLeftClick = { [weak self] in
            guard let self, let btn = self.statusItem.button else { return }
            self.panelController.toggle(relativeTo: btn)
        }

        dropOverlay.onRightClick = { [weak self] in
            self?.showContextMenu()
        }

        dropOverlay.onDragEntered = { [weak self] urls in
            self?.appState.handleStatusBarDragEntered(urls: urls)
        }

        dropOverlay.onDragExited = { [weak self] in
            guard let self, let btn = self.statusItem.button else { return }
            self.panelController.scheduleDragExitCheck(relativeTo: btn)
        }

        dropOverlay.onFilesDropped = { [weak self] urls in
            guard let self else { return false }
            self.appState.handleStatusBarDrop(urls: urls)
            return true
        }

        button.addSubview(dropOverlay)
    }

    private func bindState() {
        appState.onRequestOpenPanelForDrag = { [weak self] in
            guard let self, let btn = self.statusItem.button else { return }
            self.panelController.openForDrag(relativeTo: btn)
        }

        observeStatusBarDependencies()
    }

    private func observeStatusBarDependencies() {
        guard !isStopped else { return }
        withObservationTracking {
            updateButtonAppearance()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStatusBarDependencies()
            }
        }
    }

    private func updateButtonAppearance() {
        guard let button = statusItem.button else { return }
        let snapshot = computeSnapshot()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot

        button.image = StatusBarIconRenderer.icon(for: snapshot.iconState)
        button.font = NSFont.monospacedDigitSystemFont(
            ofSize: 12,
            weight: snapshot.isBoldTitle ? .semibold : .medium
        )
        button.title = snapshot.title
        button.toolTip = snapshot.toolTip
    }

    private func computeSnapshot() -> StatusBarSnapshot {
        if let primaryRecording = appState.primaryActiveRecording {
            let activeCount = appState.activeRecordingCount
            let title: String
            switch primaryRecording.phase {
            case .starting:
                title = " 准备中"
            case .recording(let startedAt, _):
                if activeCount > 1 {
                    title = " \(activeCount) 路"
                } else {
                    let elapsed = appState.recordingTickNow.timeIntervalSince(startedAt)
                    title = " \(ScreenRecordingTask.formatDuration(elapsed))"
                }
            case .stopping, .pulling:
                title = " 导出中"
            case .completed, .failed:
                title = ""
            }

            return StatusBarSnapshot(
                iconState: .recording,
                title: title,
                isBoldTitle: true,
                toolTip: "ADBBar · 正在录制 \(primaryRecording.deviceName)（左键打开面板，右键可一键停止）"
            )
        }

        let onlineCount = appState.onlineDevices.count
        let isBusy = appState.activeTaskCount > 0

        let iconState: StatusBarIconState
        if isBusy {
            iconState = .transferring
        } else if onlineCount > 0 {
            iconState = .connected
        } else {
            iconState = .disconnected
        }

        let title: String
        if isBusy {
            title = " \(appState.activeTaskCount)"
        } else if appState.settings.showDeviceCountInMenuBar && onlineCount > 0 {
            title = " \(onlineCount)"
        } else {
            title = ""
        }

        let toolTip = onlineCount > 0
            ? "ADBBar · 已连接 \(onlineCount) 台设备（可直接拖入 APK 安装）"
            : "ADBBar · 暂无已连接设备（拖动 APK 到此处可展开列表）"

        return StatusBarSnapshot(
            iconState: iconState,
            title: title,
            isBoldTitle: false,
            toolTip: toolTip
        )
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let activeRecordings = appState.deviceRecordings.values
            .filter { $0.isRecording }
            .sorted { $0.deviceName < $1.deviceName }
        if !activeRecordings.isEmpty {
            for rec in activeRecordings {
                let stopItem = NSMenuItem(
                    title: "停止录屏：\(rec.deviceName)",
                    action: #selector(stopRecordingAction(_:)),
                    keyEquivalent: ""
                )
                stopItem.target = self
                stopItem.representedObject = rec.deviceSerial
                menu.addItem(stopItem)
            }
            menu.addItem(.separator())
        }

        let openItem = NSMenuItem(title: "打开设备面板", action: #selector(openPanelAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "刷新设备列表", action: #selector(refreshAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let restartItem = NSMenuItem(title: "重启 ADB 服务", action: #selector(restartADBAction), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ADBBar", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        guard let button = statusItem.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func stopRecordingAction(_ sender: NSMenuItem) {
        guard let serial = sender.representedObject as? String else { return }
        appState.stopScreenRecording(for: serial)
    }

    @objc private func openPanelAction() {
        guard let btn = statusItem.button else { return }
        panelController.open(relativeTo: btn, activateKey: true)
    }

    @objc private func refreshAction() {
        appState.refreshDevices(forceDetails: true)
    }

    @objc private func restartADBAction() {
        appState.restartADBServer()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}
