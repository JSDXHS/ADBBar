import Foundation
import UserNotifications

public enum NotificationService {
    private static var hasBundleIdentifier: Bool {
        // GOTCHA: 通过 `swift run` 运行裸可执行文件时 Bundle.main 不是 .app 包且无 bundleIdentifier，
        // 直接调用 UNUserNotificationCenter.current() 会抛出 NSInternalInconsistencyException 崩溃。
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public static func requestAuthorizationIfPossible() {
        guard hasBundleIdentifier else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public static func post(title: String, body: String, enabled: Bool) {
        guard enabled, hasBundleIdentifier else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
