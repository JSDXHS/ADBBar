import AppKit
import Observation
import SwiftUI

private final class FloatingPanel: NSPanel {
    // WHY: 允许面板在用户点击内部 TextField（如手动输入 Wi-Fi IP）时成为 key window 接收键盘输入，
    // 但由于带有 .nonactivatingPanel 样式，使用 orderFrontRegardless() 弹出时不会抢占 Finder 的拖拽焦点。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class LayoutAwareHostingView<Content: View>: NSHostingView<Content> {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

@MainActor
public final class FloatingPanelController {
    // WHY: 400pt 兼顾状态栏弹层紧凑感，配合设备卡片两行分类等宽按钮网格，无需依赖单行宽度扩展功能。
    public static let panelWidth: CGFloat = 400

    private enum PanelAnchor {
        case statusButton(NSStatusBarButton)
        case screenRect(NSRect, NSScreen)
    }

    private let appState: AppState
    private let panel: FloatingPanel
    private let hostingView: LayoutAwareHostingView<AnyView>
    private let rootDropView: PanelRootDropView

    private var currentAnchor: PanelAnchor?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var dragWatchTimer: Timer?
    private var layoutRelayoutScheduled = false
    private var isTrackingLayout = false
    private var layoutTrackingGeneration: UInt64 = 0

    public init(appState: AppState, rootView: AnyView) {
        self.appState = appState
        self.hostingView = LayoutAwareHostingView(rootView: rootView)
        self.rootDropView = PanelRootDropView(appState: appState, hostingView: hostingView)

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 320)
        self.panel = FloatingPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.contentView = rootDropView

        rootDropView.onPanelDragExited = { [weak self] in
            guard let self else { return }
            if let anchor = self.currentAnchor {
                self.scheduleDragExitCheck(for: anchor)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    guard let self, NSEvent.pressedMouseButtons == 0 else { return }
                    self.appState.handleDragExitedCleanup()
                }
            }
        }

        hostingView.onLayout = { [weak self] in
            self?.scheduleRelayout()
        }
    }

    private func scheduleRelayout() {
        guard !layoutRelayoutScheduled else { return }
        layoutRelayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutRelayoutScheduled = false
            self.repositionIfVisible()
        }
    }

    private func startStructuralLayoutTracking() {
        guard !isTrackingLayout else { return }
        isTrackingLayout = true
        layoutTrackingGeneration &+= 1
        trackStructuralChanges(generation: layoutTrackingGeneration)
    }

    private func stopStructuralLayoutTracking() {
        isTrackingLayout = false
        layoutTrackingGeneration &+= 1
    }

    private func trackStructuralChanges(generation: UInt64) {
        guard isTrackingLayout, generation == layoutTrackingGeneration else { return }
        withObservationTracking {
            // WHY: 仅订阅影响面板高度的结构性状态，避免 recordingTickNow 或 hoveredDropTarget 驱动无意义的 fittingSize 重算。
            _ = appState.activeView
            _ = appState.showWirelessBar
            _ = appState.isExternalDragActive
            _ = appState.pendingDroppedFiles.count
            _ = appState.devices.count
            _ = appState.toast != nil
            _ = appState.adbServerError != nil
            _ = appState.deviceTasks.count
            _ = appState.deviceRecordings.count
            _ = appState.expandedToolkitSerial
            _ = appState.selectedToolkitTab
            _ = appState.editingPasscodeDeviceSerial
            _ = appState.devices.map { ($0.serial, $0.foregroundActivity != nil, $0.httpProxy != nil, $0.hasDisplayOverride) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.isTrackingLayout,
                      generation == self.layoutTrackingGeneration else { return }
                self.scheduleRelayout()
                self.trackStructuralChanges(generation: generation)
            }
        }
    }

    public var isVisible: Bool {
        panel.isVisible
    }

    public func toggle(relativeTo button: NSStatusBarButton) {
        if panel.isVisible {
            close()
        } else {
            open(relativeTo: button, activateKey: true)
        }
    }

    public func openForDrag(relativeTo button: NSStatusBarButton) {
        openForDrag(anchor: .statusButton(button))
    }

    public func openForDrag(at anchorRect: NSRect, on screen: NSScreen) {
        openForDrag(anchor: .screenRect(anchorRect, screen))
    }

    private func openForDrag(anchor: PanelAnchor) {
        currentAnchor = anchor
        dragWatchTimer?.invalidate()
        dragWatchTimer = nil

        if !panel.isVisible {
            open(anchor: anchor, activateKey: false)
        } else {
            updatePanelFrame(for: anchor)
        }
    }

    public func scheduleDragExitCheck(relativeTo button: NSStatusBarButton) {
        scheduleDragExitCheck(for: .statusButton(button))
    }

    public func scheduleDragExitCheck(anchorRect: NSRect, on screen: NSScreen) {
        scheduleDragExitCheck(for: .screenRect(anchorRect, screen))
    }

    private func scheduleDragExitCheck(for anchor: PanelAnchor) {
        currentAnchor = anchor
        dragWatchTimer?.invalidate()

        // WHY: 当光标从状态栏图标滑向下方悬浮面板时，状态栏按钮会触发 draggingExited。
        // 持续巡检直到鼠标松开或光标彻底离开「按钮 + 过渡缝隙 + 面板」安全区，避免中途闪关。
        dragWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if !self.appState.isExternalDragActive {
                    timer.invalidate()
                    self.dragWatchTimer = nil
                    return
                }

                let mouseLoc = NSEvent.mouseLocation
                let isDraggingMouseDown = NSEvent.pressedMouseButtons != 0
                let activeAnchor = self.currentAnchor
                let inSafeZone = activeAnchor.map { self.isPointInSafeDragCorridor(mouseLoc, anchor: $0) } ?? false

                if isDraggingMouseDown {
                    if !inSafeZone && self.appState.hoveredDropTarget == nil {
                        // 给用户一点向回拉的宽容时间，只有明显拖离区域才清理
                        let expanded = self.panel.frame.insetBy(dx: -80, dy: -80)
                        if !expanded.contains(mouseLoc) {
                            self.appState.handleDragExitedCleanup()
                            if !self.appState.hasStickyPanelState {
                                self.close()
                            }
                            timer.invalidate()
                            self.dragWatchTimer = nil
                        }
                    }
                } else {
                    // 鼠标已松开但未命中任何 drop target（说明拖到了面板外取消）
                    self.appState.handleDragExitedCleanup()
                    if !self.appState.hasStickyPanelState && !self.panel.frame.contains(mouseLoc) {
                        self.close()
                    }
                    timer.invalidate()
                    self.dragWatchTimer = nil
                }
            }
        }
    }

    public func open(relativeTo button: NSStatusBarButton, activateKey: Bool) {
        open(anchor: .statusButton(button), activateKey: activateKey)
    }

    private func open(anchor: PanelAnchor, activateKey: Bool) {
        currentAnchor = anchor
        appState.isPanelOpen = true
        updatePanelFrame(for: anchor)

        panel.orderFrontRegardless()
        if activateKey {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        }

        installMonitors()
        startStructuralLayoutTracking()
        appState.refreshDevices(forceDetails: false)
    }

    public func close() {
        stopStructuralLayoutTracking()
        dragWatchTimer?.invalidate()
        dragWatchTimer = nil
        removeMonitors()
        panel.orderOut(nil)
        appState.isPanelOpen = false
        appState.handleDragExitedCleanup()
    }

    public func repositionIfVisible() {
        guard panel.isVisible, let anchor = currentAnchor else { return }
        updatePanelFrame(for: anchor)
    }

    private func anchorGeometry(for anchor: PanelAnchor) -> (rect: NSRect, screen: NSScreen)? {
        switch anchor {
        case .statusButton(let button):
            guard let buttonWindow = button.window else { return nil }
            let rect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            guard let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
            return (rect, screen)
        case .screenRect(let rect, let screen):
            return (rect, screen)
        }
    }

    private func updatePanelFrame(for anchor: PanelAnchor) {
        let fitting = hostingView.fittingSize
        let width: CGFloat = Self.panelWidth
        let height = min(max(fitting.height, 180), 600)

        guard let geo = anchorGeometry(for: anchor) else { return }
        let visibleFrame = geo.screen.visibleFrame

        var originX = geo.rect.midX - width / 2
        let minX = visibleFrame.minX + 8
        let maxX = visibleFrame.maxX - width - 8
        originX = max(minX, min(originX, maxX))

        let originY = geo.rect.minY - height - 4
        let frame = NSRect(x: originX, y: originY, width: width, height: height)
        if abs(panel.frame.height - frame.height) > 1 || abs(panel.frame.origin.x - frame.origin.x) > 1 || abs(panel.frame.origin.y - frame.origin.y) > 1 {
            panel.setFrame(frame, display: true)
        }
    }

    private func isPointInSafeDragCorridor(_ point: NSPoint, anchor: PanelAnchor) -> Bool {
        if panel.frame.insetBy(dx: -12, dy: -12).contains(point) {
            return true
        }
        guard let geo = anchorGeometry(for: anchor) else { return false }
        let anchorRect = geo.rect
        // 覆盖图标热区本身以及图标底部到面板顶部之间的过渡缝隙
        let corridor = NSRect(
            x: min(anchorRect.minX, panel.frame.minX) - 16,
            y: panel.frame.maxY - 6,
            width: max(anchorRect.width, panel.frame.width) + 32,
            height: (anchorRect.maxY - panel.frame.maxY) + 20
        )
        return corridor.contains(point)
    }

    private func installMonitors() {
        removeMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                if self.appState.isExternalDragActive { return }

                let mouseLoc = NSEvent.mouseLocation
                if self.panel.frame.contains(mouseLoc) { return }
                if let anchor = self.currentAnchor, let geo = self.anchorGeometry(for: anchor) {
                    if geo.rect.contains(mouseLoc) { return }
                }
                self.close()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // ESC
                self?.close()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}
