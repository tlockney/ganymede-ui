import Foundation
import OSLog
import UserNotifications

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A local notification the page asked for (#1391): the agent in a journal
/// asked the person something, or finished. The page decides when
/// (`journal-notify.ts`); the app only shows it, and routes a tap back to
/// the journal.
///
/// The page posts `{ id, title, body, path }` to the `notify` handler.
struct JournalNotification: Equatable {
    var id: String
    var title: String
    var body: String
    /// The notebook a tap opens: a path on the page's server, as
    /// `ganymede://open?path=` takes it.
    var path: String

    /// How much of a message is kept: the page is trusted to show the
    /// person what the agent said, not to fill the screen.
    static let maxTitle = 200
    static let maxBody = 500

    /// The `userInfo` key that carries the notebook's path.
    static let pathKey = "journalPath"

    init(id: String, title: String, body: String, path: String) {
        self.id = id
        self.title = title
        self.body = body
        self.path = path
    }

    /// The page's message; nil when it lacks an id, a title or a path.
    init?(body message: Any) {
        guard let fields = message as? [String: Any],
              let id = fields["id"] as? String, !id.isEmpty,
              let title = fields["title"] as? String, !title.isEmpty,
              let path = fields["path"] as? String, !path.isEmpty
        else { return nil }
        self.id = id
        self.title = String(title.prefix(Self.maxTitle))
        self.body = String((fields["body"] as? String ?? "").prefix(Self.maxBody))
        self.path = path
    }

    /// What a tap needs to find the journal again.
    var userInfo: [String: Any] { [Self.pathKey: path] }

    /// The `ganymede://open` link a tap on a notification with `userInfo`
    /// follows: the same route as any other link to a notebook, so the
    /// folder grants and the window it opens in are the link's. Nil when
    /// the notification carries no path.
    static func openURL(userInfo: [AnyHashable: Any]) -> URL? {
        guard let path = userInfo[pathKey] as? String, !path.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = AppURL.scheme
        components.host = "open"
        // `queryItems` leaves `&`, `=` and `+` as they are, which would end
        // or change the value, so the value is encoded here.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        components.percentEncodedQueryItems = [URLQueryItem(name: "path", value: encoded)]
        return components.url
    }
}

/// Shows journal notifications through UNUserNotificationCenter and opens
/// the journal when one is tapped. The first notification asks the person's
/// permission; one that is refused is logged and dropped, since the page
/// can't do anything about it and the person said no.
@MainActor
final class JournalNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = JournalNotifier()

    private let log = Logger(subsystem: "com.ganymede-server.Ganymede", category: "notifications")

    /// Receives taps (and decides how a notification shows while the app is
    /// frontmost). Called once at launch, so a tap that launched the app is
    /// delivered too.
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Shows `notification`, asking permission first if it was never asked.
    func show(_ notification: JournalNotification) {
        Task { await post(notification) }
    }

    private func post(_ notification: JournalNotification) async {
        let center = UNUserNotificationCenter.current()
        do {
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined:
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    log.notice("notifications: permission declined")
                    return
                }
            case .denied:
                log.notice("notifications: permission denied in System Settings")
                return
            default:
                break
            }
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default
            content.userInfo = notification.userInfo
            // The same id replaces the notification it was shown as.
            let request = UNNotificationRequest(identifier: notification.id, content: content, trigger: nil)
            try await center.add(request)
        } catch {
            log.error("notifications: could not show one: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A notification arriving while the app is in front still shows: the
    /// page already left out the journal the person is looking at.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// A tap opens the journal.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let userInfo = response.notification.request.content.userInfo
        await MainActor.run { open(userInfo: userInfo) }
    }

    /// Opens the journal a notification's `userInfo` names, as a link would.
    func open(userInfo: [AnyHashable: Any]) {
        guard let url = JournalNotification.openURL(userInfo: userInfo) else {
            log.error("notifications: a tapped notification named no notebook")
            return
        }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}
