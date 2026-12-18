import AppKit
import UserNotifications

/// Sends the notifications pages show to macOS Notification Center, with the site's name as the
/// subtitle and one group per site. Clicking one brings its tab to the front and fires the page's
/// `click` event, like clicking it in the row. macOS asks once whether Skoll may notify at all;
/// each site still needs its own permission first (`NotificationBridge`). A muted site's
/// notifications only show in its row.
@Observable
final class SystemNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SystemNotifications()

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private var authorization: Task<Bool, Never>?

    // MARK: Muted sites

    private static let mutedKey = "SkollMutedNotificationSites"
    /// Origins whose notifications stay out of Notification Center.
    private(set) var mutedSites = Set(UserDefaults.standard.stringArray(forKey: mutedKey) ?? [])

    func isMuted(_ origin: String?) -> Bool { origin.map(mutedSites.contains) ?? false }

    /// Muting also takes the site's notifications already in Notification Center away.
    func toggleMute(for tab: Tab) {
        guard let origin = tab.notificationOrigin else { return }
        if mutedSites.remove(origin) == nil {
            mutedSites.insert(origin)
            for other in Browser.shared.windowControllers.flatMap(\.state.tabs) where other.notificationOrigin == origin {
                remove(other.notifications, from: other)
            }
        }
        UserDefaults.standard.set(mutedSites.sorted(), forKey: Self.mutedKey)
    }

    /// Call at launch, so clicks on notifications delivered earlier reach Skoll.
    func start() {
        center.delegate = self
    }

    func post(_ notification: WebNotification, from tab: Tab) {
        guard !tab.isPrivate, !isMuted(tab.notificationOrigin) else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.subtitle = tab.url?.host() ?? ""
        content.threadIdentifier = tab.notificationOrigin ?? ""
        content.sound = notification.silent ? nil : .default
        content.userInfo = [
            "tab": tab.id.uuidString,
            "notification": notification.id.uuidString,
            "url": tab.url?.absoluteString ?? "",
        ]
        let request = UNNotificationRequest(identifier: identifier(notification, in: tab), content: content, trigger: nil)
        let center = center
        Task {
            guard await isAuthorized() else { return }
            try? await center.add(request)
        }
    }

    func remove(_ notifications: [WebNotification], from tab: Tab) {
        guard !notifications.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: notifications.map { identifier($0, in: tab) })
    }

    /// A newer notification with the same tag from the same tab replaces the old one in Notification
    /// Center too: macOS replaces a delivered notification posted again under its identifier.
    private func identifier(_ notification: WebNotification, in tab: Tab) -> String {
        notification.tag.isEmpty ? notification.id.uuidString : "\(tab.id.uuidString)-tag-\(notification.tag)"
    }

    private func isAuthorized() async -> Bool {
        if authorization == nil {
            let center = center
            authorization = Task { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }
        }
        return await authorization?.value ?? false
    }

    // MARK: UNUserNotificationCenterDelegate

    /// While Skoll is in front showing the tab itself, the notification goes to Notification Center
    /// without a banner or sound; otherwise it shows as usual.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let tabID = notification.request.content.userInfo["tab"] as? String
        let showing = await MainActor.run { Self.isShowing(tabID: tabID) }
        return showing ? [.list] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let info = response.notification.request.content.userInfo
        let tabID = info["tab"] as? String
        let notificationID = info["notification"] as? String
        let url = (info["url"] as? String).flatMap(URL.init(string:))
        await MainActor.run { Self.open(tabID: tabID, notificationID: notificationID, url: url) }
    }

    private static func isShowing(tabID: String?) -> Bool {
        guard NSApp.isActive, let controller = Browser.shared.windowControllers.first(where: { $0.window?.isKeyWindow == true })
        else { return false }
        return controller.state.activeTab?.id.uuidString == tabID
    }

    /// Brings the tab to the front and lets its page react. If the tab was closed since, its page
    /// opens in a new tab.
    private static func open(tabID: String?, notificationID: String?, url: URL?) {
        NSApp.activate()
        for controller in Browser.shared.windowControllers {
            guard let tab = controller.state.tabs.first(where: { $0.id.uuidString == tabID }) else { continue }
            controller.state.activate(tab)
            controller.window?.makeKeyAndOrderFront(nil)
            if let notification = tab.notifications.first(where: { $0.id.uuidString == notificationID }) {
                tab.open(notification)
            }
            return
        }
        guard let url, let controller = Browser.shared.regularWindowController else { return }
        controller.state.newTab(url: url)
        controller.window?.makeKeyAndOrderFront(nil)
    }
}
