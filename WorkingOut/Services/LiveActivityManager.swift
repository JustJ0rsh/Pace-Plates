import Foundation

import ActivityKit

final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private var activity: Activity<RunningActivityAttributes>?
    private var canAdoptPreviousActivity = true

    private init() {}

    private var activeActivities: [Activity<RunningActivityAttributes>] {
        var activities = Activity<RunningActivityAttributes>.activities
        if let activity, !activities.contains(where: { $0.id == activity.id }) {
            activities.append(activity)
        }
        return activities
    }

    private func adoptSystemActivityIfNeeded() {
        guard canAdoptPreviousActivity, activity == nil else { return }
        activity = Activity<RunningActivityAttributes>.activities.first
    }

    func start(startDate: Date, distanceMeters: Double = 0, paceSecondsPerUnit: Double? = nil,
               distanceUnit: String, activityType: String, duration: TimeInterval = 0) {
        // End any existing activity first
        end()
        guard !AppLaunchConfiguration.current.isUITest else { return }
        
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("⚠️ Live Activities are not enabled")
            return
        }
        
        let attributes = RunningActivityAttributes(activityType: activityType)
        let content = RunningActivityAttributes.ContentState(
            startDate: startDate,
            duration: duration,
            distanceMeters: distanceMeters,
            paceSecondsPerUnit: paceSecondsPerUnit,
            distanceUnit: distanceUnit,
            isPaused: false,
            timerReferenceDate: Date().addingTimeInterval(-duration)
        )
        
        do {
            let staleDate = Date().addingTimeInterval(3600) // 1 hour from now
            let activityContent = ActivityContent(state: content, staleDate: staleDate)
            activity = try Activity.request(attributes: attributes, content: activityContent, pushType: nil)
            print("✅ Live Activity started successfully")
        } catch {
            print("❌ Failed to start Live Activity: \(error.localizedDescription)")
        }
    }

    func update(startDate: Date, duration: TimeInterval, distanceMeters: Double, paceSecondsPerUnit: Double?, distanceUnit: String, isPaused: Bool = false, resumeActivityType: String? = nil) {
        guard !AppLaunchConfiguration.current.isUITest else { return }

        if let resumeActivityType, activity == nil || activity?.activityState == .ended || activity?.activityState == .dismissed {
            start(startDate: startDate, distanceMeters: distanceMeters, paceSecondsPerUnit: paceSecondsPerUnit,
                  distanceUnit: distanceUnit, activityType: resumeActivityType, duration: duration)
            return
        }
        adoptSystemActivityIfNeeded()
        guard let activity else {
            print("⚠️ No active Live Activity to update")
            return
        }

        let content = RunningActivityAttributes.ContentState(
            startDate: startDate,
            duration: duration,
            distanceMeters: distanceMeters,
            paceSecondsPerUnit: paceSecondsPerUnit,
            distanceUnit: distanceUnit,
            isPaused: isPaused,
            timerReferenceDate: Date().addingTimeInterval(-duration)
        )
        
        Task {
            let staleDate = Date().addingTimeInterval(3600) // 1 hour from now
            await activity.update(ActivityContent(state: content, staleDate: staleDate))
        }
    }

    func end() {
        guard !AppLaunchConfiguration.current.isUITest else {
            activity = nil
            return
        }

        // Ending is asynchronous. A foreground event must not re-adopt a retiring activity.
        canAdoptPreviousActivity = false
        let activitiesToEnd = activeActivities
        guard !activitiesToEnd.isEmpty else {
            activity = nil
            return
        }

        Task {
            for activity in activitiesToEnd {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            print("✅ Live Activity ended immediately")
        }
        
        self.activity = nil
    }

    func reconcileActivities(hasRecoverableRun: Bool) {
        guard !AppLaunchConfiguration.current.isUITest else {
            activity = nil
            return
        }

        if hasRecoverableRun {
            adoptSystemActivityIfNeeded()
            return
        }

        end()
    }
    
    var isActive: Bool {
        guard !AppLaunchConfiguration.current.isUITest else { return false }
        adoptSystemActivityIfNeeded()
        return activity != nil
    }
}
