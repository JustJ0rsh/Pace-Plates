import Foundation
import Observation
import SwiftUI
import UserNotifications
import WatchKit

/// Counts down to a fixed date, so it stays right while the Watch sleeps.
@MainActor
@Observable
final class WatchRestTimer {
    static let presets = [60, 90, 120, 180]

    private(set) var startedAt: Date?
    private(set) var endDate: Date?
    /// True for a short while after a countdown finishes, so a raised wrist shows what the tap was about.
    private(set) var didJustFinish = false
    private(set) var lastDuration: Int
    var startsAutomatically: Bool {
        didSet { defaults.set(startsAutomatically, forKey: Self.autoStartKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var countdown: Task<Void, Never>?

    private static let notificationID = "watch.restTimer"
    private static let autoStartKey = "watch.restAutoStart"
    private static let durationKey = "watch.restDuration"
    private static let startedAtKey = "watch.restStartedAt"
    private static let endDateKey = "watch.restEndDate"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        startsAutomatically = defaults.bool(forKey: Self.autoStartKey)
        let savedDuration = defaults.integer(forKey: Self.durationKey)
        lastDuration = savedDuration > 0 ? savedDuration : 90
        if let start = defaults.object(forKey: Self.startedAtKey) as? Date,
           let end = defaults.object(forKey: Self.endDateKey) as? Date,
           end > Date(), start <= end {
            startedAt = start
            endDate = end
            runCountdown(until: end)
        }
    }

    var isRunning: Bool { endDate != nil }

    func start(seconds: Int) {
        lastDuration = seconds
        defaults.set(seconds, forKey: Self.durationKey)
        let now = Date()
        schedule(from: now, until: now.addingTimeInterval(TimeInterval(seconds)))
        WatchHaptics.play(.start)
    }

    func startAutomaticallyIfEnabled() {
        if startsAutomatically { start(seconds: lastDuration) }
    }

    func adjust(by seconds: Int) {
        guard let startedAt, let endDate else { return }
        let newEnd = endDate.addingTimeInterval(TimeInterval(seconds))
        if newEnd > Date() {
            schedule(from: startedAt, until: newEnd)
            WatchHaptics.play(.click)
        } else {
            stop()
        }
    }

    func stop() {
        countdown?.cancel()
        clear()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        WatchHaptics.play(.stop)
    }

    func dismissFinished() { didJustFinish = false }

    private func schedule(from start: Date, until end: Date) {
        startedAt = start
        endDate = end
        didJustFinish = false
        defaults.set(start, forKey: Self.startedAtKey)
        defaults.set(end, forKey: Self.endDateKey)
        runCountdown(until: end)
        Task { await scheduleNotification(for: end) }
    }

    private func clear() {
        startedAt = nil
        endDate = nil
        didJustFinish = false
        defaults.removeObject(forKey: Self.startedAtKey)
        defaults.removeObject(forKey: Self.endDateKey)
    }

    private func runCountdown(until end: Date) {
        countdown?.cancel()
        countdown = Task { [weak self] in
            while end > Date() {
                do { try await Task.sleep(for: .seconds(end.timeIntervalSinceNow)) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            clear()
            didJustFinish = true
            // If the app was suspended past the end, the notification already tapped the wrist.
            if Date().timeIntervalSince(end) < 3 { WatchHaptics.play(.notification) }
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { didJustFinish = false }
        }
    }

    /// watchOS suspends the app soon after the wrist drops, so a local notification delivers the alert then.
    /// It stays silent while the app is in front, where the countdown plays its own haptic.
    private func scheduleNotification(for end: Date) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
              endDate == end, end > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rest Done"
        content.body = "Time for your next set."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, end.timeIntervalSinceNow), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: trigger))
        // The timer may have been stopped or moved while the request was being added.
        if endDate == nil {
            center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        }
    }
}

// MARK: - Views

struct WatchRestCountdownText: View {
    @Environment(WatchRestTimer.self) private var timer

    var body: some View {
        if let start = timer.startedAt, let end = timer.endDate {
            Text(timerInterval: start...end, countsDown: true)
                .monospacedDigit()
        }
    }
}

struct WatchRestTimerView: View {
    @Environment(WatchRestTimer.self) private var timer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var timer = timer
        ScrollView {
            VStack(spacing: WatchLayout.compact ? 4 : 10) {
                if timer.isRunning {
                    WatchRestCountdownText()
                        .font(.system(size: WatchLayout.compact ? 36 : 46, weight: .semibold, design: .rounded))
                        .foregroundStyle(.orange)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("watch.rest.countdown")
                    HStack {
                        Button("−15s") { timer.adjust(by: -15) }
                            .accessibilityLabel("Subtract 15 seconds")
                            .accessibilityIdentifier("watch.rest.minus15")
                        Button("+15s") { timer.adjust(by: 15) }
                            .accessibilityLabel("Add 15 seconds")
                            .accessibilityIdentifier("watch.rest.plus15")
                    }
                    Button("Stop", role: .destructive) {
                        timer.stop()
                        dismiss()
                    }
                    .accessibilityIdentifier("watch.rest.stop")
                } else {
                    LazyVGrid(columns: [GridItem(), GridItem()]) {
                        ForEach(WatchRestTimer.presets, id: \.self) { seconds in
                            Button("\(seconds)s") {
                                timer.start(seconds: seconds)
                                dismiss()
                            }
                            .tint(seconds == timer.lastDuration ? .orange : nil)
                            .accessibilityLabel("\(seconds) seconds")
                            .accessibilityIdentifier("watch.rest.\(seconds)")
                        }
                    }
                }
                Toggle("Start after each set", isOn: $timer.startsAutomatically)
                    .font(.footnote)
                    .padding(.top, 4)
                    .accessibilityIdentifier("watch.rest.autoStart")
            }
        }
        .navigationTitle("Rest")
    }
}
