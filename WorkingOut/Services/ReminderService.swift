import Foundation
import UserNotifications

enum ReminderService {
    private static let weightReminderID = "weekly_weight_reminder"
    private static let weekdayKey = "reminderWeekday"
    private static let hourKey = "reminderHour"
    private static let minuteKey = "reminderMinute"
    private static let runningPlanPrefix = "running_plan_"
    // Notification-center calls can wait synchronously for its system service.
    private static let weeklyQueue = DispatchQueue(label: "WorkingOut.weeklyWeightReminder", qos: .utility)

    static func requestAuthorization(completion: @escaping (Bool) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                completion(true)
            case .denied:
                completion(false)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    completion(granted)
                }
            @unknown default:
                completion(false)
            }
        }
    }

    static func scheduleWeeklyWeightReminder(weekday: Int = 2, hour: Int = 9, minute: Int = 0) { // default Monday 9:00
        let defaults = UserDefaults.standard
        defaults.set(weekday, forKey: weekdayKey)
        defaults.set(hour, forKey: hourKey)
        defaults.set(minute, forKey: minuteKey)
        scheduleIfEnabled()
    }

    private static func addWeeklyRequestFromPreferences() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "enableWeeklyWeightReminder") else { return }
        let content = UNMutableNotificationContent()
        content.title = "Update Your Weight"
        content.body = "Take 30 seconds to log your current weight."
        content.sound = .default

        var comps = DateComponents()
        comps.weekday = defaults.object(forKey: weekdayKey) as? Int ?? 2
        comps.hour = defaults.object(forKey: hourKey) as? Int ?? 9
        comps.minute = defaults.object(forKey: minuteKey) as? Int ?? 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let req = UNNotificationRequest(identifier: weightReminderID, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { error in
            if let error { print("Reminder schedule error: \(error.localizedDescription)") }
        }
    }

    static func cancelWeeklyWeightReminder() {
        weeklyQueue.async {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [weightReminderID])
        }
    }

    @MainActor private static var pendingAuthorization: [UUID: UUID] = [:]

    @MainActor
    static func scheduleRunningPlanReminders(planID: UUID, weekdays: [Int], hour: Int, minute: Int, title: String) {
        let cleanedWeekdays = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        guard !cleanedWeekdays.isEmpty else {
            cancelRunningPlanReminders(planID: planID)
            return
        }

        let token = UUID()
        pendingAuthorization[planID] = token
        requestAuthorization { ok in
            Task { @MainActor in
                guard pendingAuthorization[planID] == token else { return }
                cancelRunningPlanReminders(planID: planID)
                guard ok else { return }
                addRunningPlanReminders(planID: planID, weekdays: cleanedWeekdays, hour: hour, minute: minute, title: title)
            }
        }
    }

    private static func addRunningPlanReminders(planID: UUID, weekdays: [Int], hour: Int, minute: Int, title: String) {
        let center = UNUserNotificationCenter.current()
        for weekday in weekdays {
            let content = UNMutableNotificationContent()
            content.title = "Running Assistant"
            content.body = "\(title): planned run today."
            content.sound = .default

            var comps = DateComponents()
            comps.weekday = weekday
            comps.hour = hour
            comps.minute = minute

            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let identifier = runningPlanIdentifier(planID: planID, weekday: weekday)
            let req = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            center.add(req) { error in
                if let error {
                    print("Running plan reminder error: \(error.localizedDescription)")
                }
            }
        }
    }

    @MainActor
    static func cancelAllRunningPlanReminders(planIDs: Set<UUID>) {
        pendingAuthorization.removeAll()
        for id in planIDs { cancelRunningPlanReminders(planID: id) }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix(runningPlanPrefix) })
        }
        center.getDeliveredNotifications { items in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: items.map(\.request.identifier).filter { $0.hasPrefix(runningPlanPrefix) })
        }
    }

    @MainActor
    static func cancelRunningPlanReminders(planID: UUID) {
        pendingAuthorization[planID] = nil
        let identifiers = (1...7).map { runningPlanIdentifier(planID: planID, weekday: $0) }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    static func scheduleIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "enableWeeklyWeightReminder") else {
            cancelWeeklyWeightReminder()
            return
        }
        weeklyQueue.async {
            requestAuthorization { granted in
                weeklyQueue.async {
                    if granted {
                        addWeeklyRequestFromPreferences()
                    } else {
                        UserDefaults.standard.set(false, forKey: "enableWeeklyWeightReminder")
                        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [weightReminderID])
                    }
                }
            }
        }
    }

    private static func runningPlanIdentifier(planID: UUID, weekday: Int) -> String {
        "\(runningPlanPrefix)\(planID.uuidString)_\(weekday)"
    }
}
