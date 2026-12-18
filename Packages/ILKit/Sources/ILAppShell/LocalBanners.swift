import AppKit
import ILCore
import UserNotifications

/// macOS banners while the app runs (SPECIFICATION.md 11.2). Remote push arrives with the signed
/// release (Phase 8); until then new notifications and DMs are shown from the realtime connection.
@MainActor
final class LocalBanners: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LocalBanners()
    private var listeners: [UUID] = []
    private weak var session: Session?
    var open: ((String) -> Void)?

    func attach(_ session: Session, open: @escaping (String) -> Void) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              !ProcessInfo.processInfo.arguments.contains("-ILMockAPI") else { return }
        if let old = self.session { listeners.forEach(old.hub.stopListening) }
        listeners = []
        self.session = session
        self.open = open
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        listeners.append(session.hub.listen("notification.created") { [weak self] _ in Task { await self?.showLatestNotification() } })
        listeners.append(session.hub.listen("dm.message.created") { [weak self] event in self?.showDirectMessage(event) })
    }

    private func showLatestNotification() async {
        guard !NSApplication.shared.isActive, let session,
              let latest = try? await session.notifications.list(unreadOnly: true).items.first else { return }
        post(id: latest.id, title: latest.title, body: latest.body ?? "", route: latest.route, category: "notification")
    }

    private func showDirectMessage(_ event: RealtimeEvent) {
        guard !NSApplication.shared.isActive, let id = event.channel.split(separator: "/").dropFirst().first else { return }
        post(id: "dm-\(event.data?["id"]?.stringValue ?? UUID().uuidString)", title: "New direct message",
             body: event.data?["preview"]?.stringValue ?? "", route: "/messages/\(id)", category: "dm")
    }

    private func post(id: String, title: String, body: String, route: String, category: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["route": route]
        content.threadIdentifier = category
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo["route"] as? String
        await MainActor.run {
            NSApplication.shared.activate()
            if let route { self.open?(route) }
        }
    }
}
