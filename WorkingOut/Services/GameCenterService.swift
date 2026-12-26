import Foundation
import GameKit
import UIKit

final class GameCenterService: NSObject {
    static let shared = GameCenterService(now: { .now })
    static let signInTimeout: Duration = .seconds(8)
    private static let communityAccessKey = "gameCenterCommunityAccessEnabled"
    private let communityConsent = CommunityConsent(
        readEnabled: { UserDefaults.standard.bool(forKey: GameCenterService.communityAccessKey) },
        writeEnabled: { UserDefaults.standard.set($0, forKey: GameCenterService.communityAccessKey) }
    )

    var isAuthenticated: Bool { GKLocalPlayer.local.isAuthenticated }
    private let now: () -> ContinuousClock.Instant
    private var authentication: (id: UUID, retryAt: ContinuousClock.Instant)?
    private weak var signInController: UIViewController?
    private var pendingDestination: GKGameCenterViewControllerState?
    private var authenticationCallbacks: [(Error?) -> Void] = []
    private var apObserver: NSKeyValueObservation? = nil

    init(now: @escaping () -> ContinuousClock.Instant) { self.now = now }

    var isCommunityAccessEnabled: Bool {
        communityConsent.isEnabled
    }

    /// Clears the opt-in flag and deactivates the Game Center Access Point so no
    /// further scores/achievements are uploaded and the on-screen dot is hidden.
    func disableCommunityAccess() {
        communityConsent.setEnabled(false)
        authentication = nil
        pendingDestination = nil
        authenticationCallbacks.removeAll()
        apObserver?.invalidate()
        apObserver = nil
        GKAccessPoint.shared.isActive = false
    }

    // MARK: - Authentication
    private func authenticate(
        presenting viewController: UIViewController? = nil,
        destination: GKGameCenterViewControllerState? = nil,
        completion: ((Error?) -> Void)? = nil
    ) {
        guard isCommunityAccessEnabled else { completion?(nil); return }
        if let completion { authenticationCallbacks.append(completion) }
        if let destination { pendingDestination = destination }
        // Keep a delayed sign-in valid until the user explicitly retries.
        if let authentication {
            guard destination != nil, now() >= authentication.retryAt,
                  signInController?.presentingViewController == nil else { return }
        }
        let id = UUID()
        authentication = (id, now() + Self.signInTimeout)
        GKLocalPlayer.local.authenticateHandler = { [weak self, weak viewController] authVC, error in
            guard let self, authentication?.id == id else { return }
            if let authVC, let presenter = viewController ?? GameCenterService.topViewController() {
                guard signInController?.presentingViewController == nil else { return }
                signInController = authVC
                presenter.present(authVC, animated: true)
                return
            }
            finishAuthentication(error ?? (isAuthenticated ? nil : CocoaError(.userCancelled)))
        }
    }

    private func finishAuthentication(_ error: Error?) {
        authentication = nil
        let destination = pendingDestination
        pendingDestination = nil
        let callbacks = authenticationCallbacks
        authenticationCallbacks.removeAll()
        for callback in callbacks { callback(error) }
        if let destination, error == nil, isCommunityAccessEnabled, isAuthenticated {
            presentAccessPoint(state: destination)
        }
    }

    func enableCommunityAccessAndAuthenticate(
        presenting viewController: UIViewController? = nil,
        completion: ((Error?) -> Void)? = nil
    ) {
        communityConsent.setEnabled(true)

        if isAuthenticated {
            completion?(nil)
            return
        }

        authenticate(presenting: viewController, completion: completion)
    }

    // MARK: - UI Presentation (modern: Access Point trigger, no deprecated controllers)
    func presentLeaderboards(from presenter: UIViewController? = nil) {
        present(.leaderboards, from: presenter)
    }

    func presentAchievements(from presenter: UIViewController? = nil) {
        present(.achievements, from: presenter)
    }

    private func present(_ state: GKGameCenterViewControllerState, from presenter: UIViewController?) {
        guard isCommunityAccessEnabled else { return }
        guard isAuthenticated else {
            authenticate(presenting: presenter, destination: state)
            return
        }
        // The player can sign in elsewhere before GameKit delivers our callback.
        pendingDestination = state
        finishAuthentication(nil)
    }

    // MARK: - Score Reporting
    func reportScore(_ value: Int64, to leaderboardID: String, completion: ((Error?) -> Void)? = nil) {
        performWithCommunityConsent(prepare: { ready in
            if self.isAuthenticated {
                ready(())
            } else {
                self.authenticate { error in
                    if let error { completion?(error) }
                    else if self.isAuthenticated { ready(()) }
                }
            }
        }, submit: { _ in
            GKLeaderboard.submitScore(Int(value),
                                      context: 0,
                                      player: GKLocalPlayer.local,
                                      leaderboardIDs: [leaderboardID]) { error in
                completion?(error)
            }
        })
    }

    func performWithCommunityConsent<Value>(
        prepare: (@escaping (Value) -> Void) -> Void,
        submit: @escaping (Value) -> Void
    ) {
        communityConsent.performWhenPrepared(prepare: prepare, submit: submit)
    }

    // MARK: - Helpers for specific boards
    // Note: Leaderboard vendor identifiers from GameCenterResources.gamekit
    enum Board: String {
        case bench = "Bench"
        case squat = "Squat"
        case deadlift = "Deadlift"
        case bestSessionVolume = "Best_Session_Volume"
        case longestRun = "Longest_Run"
        case fastestRun = "Fastest_Run"
    }

    // MARK: - Achievements (streaks)
    func updateStreakAchievements(dailyStreak: Int, weeklyStreak: Int) {
        performWithCommunityConsent(prepare: { ready in
            var achievements: [GKAchievement] = []

            // Daily streaks
            for t in StreakService.dailyThresholds {
                let id = String(format: "streak_days_%03d", t)
                let a = GKAchievement(identifier: id)
                let pct = min(100.0, (Double(dailyStreak) / Double(t)) * 100.0)
                a.percentComplete = pct
                a.showsCompletionBanner = true
                achievements.append(a)
            }

            // Weekly streaks
            for t in StreakService.weeklyThresholds {
                let id = String(format: "streak_weeks_%03d", t)
                let a = GKAchievement(identifier: id)
                let pct = min(100.0, (Double(weeklyStreak) / Double(t)) * 100.0)
                a.percentComplete = pct
                a.showsCompletionBanner = true
                achievements.append(a)
            }

            ready(achievements)
        }, submit: { achievements in
            GKAchievement.report(achievements) { error in
                if let error { print("GameCenter: Failed to report achievements: \(error)") }
            }
        })
    }

    private func lbs(from weight: Double, unit: String) -> Double {
        if unit.lowercased() == "kg" { return weight * 2.20462 }
        return weight
    }

    // Submit strength PRs and volume for a given session
    func reportStrengthForSession(exerciseLogs: [ExerciseLog]?) {
        guard let logs = exerciseLogs, !logs.isEmpty else { return }

        var bestBench: Double = 0
        var bestSquat: Double = 0
        var bestDeadlift: Double = 0
        var sessionVolumeLbs: Double = 0

        for log in logs where (log.isCompleted || ((log.workoutSession == nil || log.workoutSession?.executionStatusRaw == "legacy_recorded") && log.workoutSession?.sourceTemplateID == nil))
            && (log.exerciseType ?? "strength") == "strength"
            && log.reps > 0
            && log.weight > 0 {
            let name = (log.exerciseName ?? "").lowercased()
            let weightLbs = lbs(from: log.weight, unit: log.weightUnit)
            sessionVolumeLbs += Double(log.effectiveReps) * weightLbs

            if name.contains("bench") { bestBench = max(bestBench, weightLbs) }
            if name.contains("squat") { bestSquat = max(bestSquat, weightLbs) }
            if name.contains("deadlift") { bestDeadlift = max(bestDeadlift, weightLbs) }
        }

        for (value, board) in [(bestBench, Board.bench), (bestSquat, .squat), (bestDeadlift, .deadlift), (sessionVolumeLbs, .bestSessionVolume)] {
            if let score = Int64(exactly: value.rounded()), score > 0 {
                reportScore(score, to: board.rawValue)
            }
        }
    }

    /// The run boards compare running only. Rides, walks and other cardio are never submitted.
    static func countsTowardRunLeaderboards(_ activityType: String) -> Bool {
        ["run", "running"].contains(activityType.lowercased())
    }

    // Submit run stats for a saved session
    func reportRunStats(distance: Double, distanceUnit: String, duration: TimeInterval, activityType: String) {
        guard Self.countsTowardRunLeaderboards(activityType), distance > 0, duration > 0 else { return }

        // Longest run leaderboard expects miles with 2 decimals (format DECIMAL_POINT_2_PLACE)
        let miles = UnitConverter.distance(distance, from: distanceUnit, to: "mi")
        if let longestRunScaled = Int64(exactly: (miles * 100).rounded()), longestRunScaled > 0 { reportScore(longestRunScaled, to: Board.longestRun.rawValue) }

        // Fastest run leaderboard expects pace minutes per mile with 2 decimals, sorted ascending
        let minutesPerMile: Double = (duration / 60.0) / max(miles, 0.0001)
        if let fastestScaled = Int64(exactly: (minutesPerMile * 100).rounded()), fastestScaled > 0 { reportScore(fastestScaled, to: Board.fastestRun.rawValue) }
    }

    // MARK: - VC helper
    private static func topViewController(base: UIViewController? = nil) -> UIViewController? {
        if let base = base {
            if let nav = base as? UINavigationController { return topViewController(base: nav.visibleViewController) }
            if let tab = base as? UITabBarController { return topViewController(base: tab.selectedViewController) }
            if let presented = base.presentedViewController { return topViewController(base: presented) }
            return base
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }), let root = window.rootViewController {
                return topViewController(base: root)
            }
        }
        if let scene = scenes.first, let root = scene.windows.first?.rootViewController {
            return topViewController(base: root)
        }
        return nil
    }

    // Ensure Access Point dot is shown only during presentation and restored afterward
    private func presentAccessPoint(state: GKGameCenterViewControllerState) {
        let ap = GKAccessPoint.shared
        ap.location = .topTrailing
        let previous = ap.isActive
        ap.isActive = true

        apObserver?.invalidate()
        apObserver = ap.observe(\.isPresentingGameCenter, options: [.new]) { [weak self] _, change in
            guard let presenting = change.newValue else { return }
            if presenting == false {
                DispatchQueue.main.async {
                    GKAccessPoint.shared.isActive = previous
                }
                self?.apObserver?.invalidate()
                self?.apObserver = nil
            }
        }

        ap.trigger(state: state, handler: {})
    }
}
