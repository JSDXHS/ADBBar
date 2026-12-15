import AppKit
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState?
    private var panelController: FloatingPanelController?
    private var statusBarController: StatusBarController?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let state = AppState()
        let rootView = AnyView(PopoverRootView(appState: state))
        let panel = FloatingPanelController(appState: state, rootView: rootView)
        let statusBar = StatusBarController(appState: state, panelController: panel)

        self.appState = state
        self.panelController = panel
        self.statusBarController = statusBar

        state.start()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.stop()
        appState?.stop()
    }
}
