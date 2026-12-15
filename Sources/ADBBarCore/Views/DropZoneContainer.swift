import AppKit
import SwiftUI

// WHY: 将唯一一个拖拽接收器放在面板根 NSView 上，内部只挂载一颗 NSHostingView。
// 这样彻底避免在 SwiftUI 内部嵌套 NSHostingView（macOS Tahoe 的 AttributeGraph 严禁嵌套布局重入），
// 同时无论光标从状态栏滑入还是直接从 Finder 拖入已打开面板，都能按坐标精确命中对应设备卡片。
public final class PanelRootDropView: NSView {
    public override var isFlipped: Bool { true }

    private unowned let appState: AppState
    private let hostingView: NSView
    private var cachedDragURLs: [URL] = []
    public var onPanelDragExited: (() -> Void)?

    public init(appState: AppState, hostingView: NSView) {
        self.appState = appState
        self.hostingView = hostingView
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        cachedDragURLs = urls
        let point = convert(sender.draggingLocation, from: nil)
        MainActor.assumeIsolated {
            appState.handlePanelDragUpdated(urls: urls, locationInPanel: point)
        }
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = cachedDragURLs.isEmpty ? extractFileURLs(from: sender.draggingPasteboard) : cachedDragURLs
        guard !urls.isEmpty else { return [] }
        cachedDragURLs = urls
        let point = convert(sender.draggingLocation, from: nil)
        MainActor.assumeIsolated {
            appState.handlePanelDragUpdated(urls: urls, locationInPanel: point)
        }
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        cachedDragURLs = []
        MainActor.assumeIsolated {
            appState.hoveredDropTarget = nil
            onPanelDragExited?()
        }
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = cachedDragURLs.isEmpty ? extractFileURLs(from: sender.draggingPasteboard) : cachedDragURLs
        return !urls.isEmpty
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        cachedDragURLs = []
        guard !urls.isEmpty else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        MainActor.assumeIsolated {
            appState.handlePanelDrop(urls: urls, locationInPanel: point)
        }
        return true
    }

    private func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}

public extension View {
    func trackDropFrame(_ target: DropTarget, appState: AppState) -> some View {
        background(
            GeometryReader { geo in
                let frame = geo.frame(in: .named("PanelRoot"))
                Color.clear
                    .onAppear {
                        appState.updateDropFrame(frame, for: target)
                    }
                    .onChange(of: frame) { _, newFrame in
                        appState.updateDropFrame(newFrame, for: target)
                    }
                    .onDisappear {
                        appState.removeDropFrame(for: target)
                    }
            }
        )
    }
}
