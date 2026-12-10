import Foundation
import UserNotifications

/// A free Apple ID signs the app for 7 days and a Mac renews it before then. One local notification a day before the
/// signing ends; scheduled again on every launch and every return to the front, so a renewed app moves it.
enum SigningReminder {
    static let identifier = "signing.reminder"
    /// The person's switch in Settings (on by default).
    static let enabledKey = "reminder.signing"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// When to remind: a day before `expiration`. Nil when off, unknown, or already inside the last day (the app says
    /// so itself then).
    nonisolated static func fireDate(expiration: Date?, now: Date, enabled: Bool) -> Date? {
        guard enabled, let expiration else { return nil }
        let date = expiration.addingTimeInterval(-86_400)
        return date > now.addingTimeInterval(60) ? date : nil
    }

    /// Honest whichever way it went: a Mac may have renewed the app already, and it only needs opening.
    nonisolated static func body(expiration: Date) -> String {
        let time = expiration.formatted(date: .omitted, time: .shortened)
        return "Blackhole's signing ends tomorrow at \(time). If a Mac has renewed it since, open Blackhole once and "
            + "you're set. If not, keep this iPhone near a Mac with Blackhole, or tap Renew Now in Settings."
    }

    /// Replaces any pending reminder with one for `expiration`.
    static func schedule(expiration: Date?) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard let expiration, let date = fireDate(expiration: expiration, now: .now, enabled: isEnabled) else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Blackhole needs renewing"
        content.body = body(expiration: expiration)
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let request = UNNotificationRequest(identifier: identifier, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        try? await center.add(request)
    }

    /// Asks once, when there's something to remind about; a no is kept and the app's own footer still warns.
    static func askIfUndecided(expiration: Date?) async {
        guard isEnabled, expiration != nil else { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await schedule(expiration: expiration)
    }
}
