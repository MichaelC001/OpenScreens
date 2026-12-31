#if os(iOS)
import Foundation
import Observation
import UserNotifications

/// A word two days before the free days of a subscription are over, for
/// whoever asks for one. It comes from the device itself, and is the only
/// notification this app has: nobody is asked whether it may send any before
/// they want this one.
@Observable
final class ProReminder {
    /// How many days before the end it comes.
    static let daysBefore = 2
    private static let identifier = "openscreens-pro-free-days"

    /// Whether it is going to come.
    private(set) var isOn = false
    /// Whether it cannot, because the person has turned this app's
    /// notifications off.
    private(set) var isRefused = false

    /// When it comes, for a subscription in its free days that goes on after
    /// them. Nil once it is too late for one.
    static func date(for renewal: ProRenewal?) -> Date? {
        renewal?.reminder(daysBefore: daysBefore)
    }

    /// Looks up whether it is going to come, and calls it off where there is
    /// nothing left to say.
    func look(_ renewal: ProRenewal?) async {
        let center = UNUserNotificationCenter.current()
        let isWaiting = await center.pendingNotificationRequests().contains { $0.identifier == Self.identifier }
        if isWaiting, Self.date(for: renewal) == nil {
            center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
            isOn = false
        } else {
            isOn = isWaiting
        }
    }

    func turn(_ wanted: Bool, for renewal: ProRenewal?) async {
        let center = UNUserNotificationCenter.current()
        isRefused = false
        guard wanted, let date = Self.date(for: renewal), let end = renewal?.date else {
            center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
            isOn = false
            return
        }
        // Shown as it was tapped while the system asks.
        isOn = true
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
            isOn = false
            isRefused = true
            return
        }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Your free days of OpenScreens Pro are nearly over")
        content.body = Self.body(end: end, amount: renewal?.amount)
        content.sound = .default
        let moment = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let request = UNNotificationRequest(
            identifier: Self.identifier, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: moment, repeats: false))
        do {
            try await center.add(request)
        } catch {
            isOn = false
        }
    }

    /// True for whoever has cancelled by then as well: the app may not have
    /// been opened since, and does not know.
    private static func body(end: Date, amount: String?) -> String {
        let day = end.formatted(date: .long, time: .omitted)
        guard let amount else {
            return String(localized: "They end on \(day). Unless you have cancelled, it is paid for from then on.")
        }
        return String(localized: "They end on \(day). Unless you have cancelled, \(amount) is charged then.")
    }
}
#endif
