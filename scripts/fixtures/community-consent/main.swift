import Foundation
var count = 0
var failures: [String] = []
func check(_ predicate: @autoclosure () -> Bool, _ name: String) {
    count += 1
    if !predicate() { failures.append(name); print("FAIL: \(name)") }
    else { print("PASS: \(name)") }
}
let service = GameCenterService.shared
func optedInUnauthenticated() {
    service.disableCommunityAccess()
    GKLocalPlayer.local.isAuthenticated = false
    service.enableCommunityAccessAndAuthenticate()
    GKLocalPlayer.local.authenticateHandler?(nil, nil)
    GKLocalPlayer.local.authenticateHandler = nil
    GKLeaderboard.sent = []; GKAchievement.sent = []; GKAchievement.pendingLoad = nil
}
// Disabled requests cannot begin authentication or load achievements.
service.disableCommunityAccess(); GKLocalPlayer.local.authenticateHandler = nil
service.reportScore(10, to: "test")
check(GKLocalPlayer.local.authenticateHandler == nil && GKLeaderboard.sent.isEmpty, "disabled score does not authenticate or submit")
StreakService.reportAchievements(dailyStreak: 7, weeklyStreak: 4)
check(GKAchievement.pendingLoad == nil && GKAchievement.sent.isEmpty, "disabled achievement does not load or report")
// Explicit opt-in can submit new data.
optedInUnauthenticated()
service.reportScore(11, to: "test")
check(GKLocalPlayer.local.authenticateHandler != nil, "enabled score waits for authentication")
GKLocalPlayer.local.isAuthenticated = true
GKLocalPlayer.local.authenticateHandler?(nil, nil)
check(GKLeaderboard.sent == [11], "enabled authenticated score submits once")
optedInUnauthenticated()
service.reportScore(21, to: "bench")
service.reportScore(22, to: "squat")
GKLocalPlayer.local.isAuthenticated = true
GKLocalPlayer.local.authenticateHandler?(nil, nil)
GKLocalPlayer.local.authenticateHandler?(nil, nil)
check(GKLeaderboard.sent == [21, 22], "multiple scores waiting on one authentication submit once each")
let oversized = ExerciseLog()
oversized.weight = 1e20
service.reportStrengthForSession(exerciseLogs: [oversized])
check(GKLeaderboard.sent == [21, 22], "unrepresentable strength scores are skipped")
optedInUnauthenticated()
var errors = 0
service.reportScore(23, to: "bench") { if $0 != nil { errors += 1 } }
service.reportScore(24, to: "squat") { if $0 != nil { errors += 1 } }
GKLocalPlayer.local.authenticateHandler?(nil, CocoaError(.userCancelled))
check(GKLeaderboard.sent.isEmpty && errors == 2, "authentication failure rejects every pending score")
var now = ContinuousClock.now
let retryService = GameCenterService(now: { now })
retryService.reportScore(25, to: "bench")
retryService.reportScore(26, to: "squat")
let stalledAuth = GKLocalPlayer.local.authenticateHandler!
now += GameCenterService.signInTimeout
retryService.presentLeaderboards()
let retriedAuth = GKLocalPlayer.local.authenticateHandler!
retryService.presentAchievements()
GKLocalPlayer.local.isAuthenticated = true
stalledAuth(nil, nil)
check(GKLeaderboard.sent.isEmpty && GKAccessPoint.shared.presentations.isEmpty, "a timed-out handler cannot submit or present after retry")
retriedAuth(nil, nil)
retriedAuth(nil, nil)
check(GKLeaderboard.sent == [25, 26] && GKAccessPoint.shared.presentations == [.achievements], "a single retry retains both scores and opens only the latest destination once")
optedInUnauthenticated()
retryService.reportScore(27, to: "bench")
let delayedAuth = GKLocalPlayer.local.authenticateHandler!
now += GameCenterService.signInTimeout
retryService.reportScore(28, to: "squat")
GKLocalPlayer.local.isAuthenticated = true
delayedAuth(nil, nil)
check(GKLeaderboard.sent == [27, 28], "late sign-in remains valid when no explicit retry was requested")
optedInUnauthenticated()
let presenter = UIViewController()
let signIn = UIViewController()
retryService.presentLeaderboards(from: presenter)
let visibleAuth = GKLocalPlayer.local.authenticateHandler!
visibleAuth(signIn, nil)
now += GameCenterService.signInTimeout
retryService.presentAchievements(from: presenter)
GKLocalPlayer.local.authenticateHandler?(UIViewController(), nil)
check(presenter.presentedViewController === signIn, "a visible sign-in sheet cannot be replaced by another request")
presenter.presentedViewController = nil
signIn.presentingViewController = nil
GKLocalPlayer.local.isAuthenticated = true
visibleAuth(nil, nil)
check(GKAccessPoint.shared.presentations == [.achievements, .achievements], "a visible sign-in can finish after timeout and opens only the latest destination")
optedInUnauthenticated()
GKAccessPoint.shared.presentations = []
retryService.reportScore(29, to: "bench")
retryService.reportScore(30, to: "squat")
retryService.presentAchievements()
let missingAuth = GKLocalPlayer.local.authenticateHandler!
now += GameCenterService.signInTimeout
GKLocalPlayer.local.isAuthenticated = true
retryService.presentLeaderboards()
check(GKLeaderboard.sent == [29, 30] && GKAccessPoint.shared.presentations == [.leaderboards],
      "a retry after external sign-in drains queued scores without waiting for the old callback")
missingAuth(nil, nil)
check(GKLeaderboard.sent == [29, 30] && GKAccessPoint.shared.presentations == [.leaderboards],
      "the late callback cannot replay scores or reopen the dashboard")
// Pending score must be invalidated by disabling, even if reenabled later.
optedInUnauthenticated(); service.reportScore(12, to: "test")
let disabledAuth = GKLocalPlayer.local.authenticateHandler!
service.disableCommunityAccess(); GKLocalPlayer.local.isAuthenticated = true; disabledAuth(nil, nil)
check(GKLeaderboard.sent.isEmpty, "disable cancels pending score submission")
optedInUnauthenticated(); service.reportScore(13, to: "test")
let oldAuth = GKLocalPlayer.local.authenticateHandler!
service.disableCommunityAccess(); service.enableCommunityAccessAndAuthenticate()
GKLocalPlayer.local.isAuthenticated = true; oldAuth(nil, nil)
check(GKLeaderboard.sent.isEmpty, "disable and reenable never revives old score")
// Achievement computation/reporting must obey the same consent boundary.
optedInUnauthenticated(); StreakService.reportAchievements(dailyStreak: 7, weeklyStreak: 4)
check(GKAchievement.pendingLoad != nil, "enabled achievements wait for load")
let disabledLoad = GKAchievement.pendingLoad!
service.disableCommunityAccess(); disabledLoad([], nil)
check(GKAchievement.sent.isEmpty, "disable cancels pending achievement report")
optedInUnauthenticated(); StreakService.reportAchievements(dailyStreak: 7, weeklyStreak: 4)
let oldLoad = GKAchievement.pendingLoad!
service.disableCommunityAccess(); service.enableCommunityAccessAndAuthenticate(); oldLoad([], nil)
check(GKAchievement.sent.isEmpty, "disable and reenable never revives old achievements")
GKAchievement.sent = []; StreakService.reportAchievements(dailyStreak: 7, weeklyStreak: 4)
GKAchievement.pendingLoad?([], nil)
check(GKAchievement.sent.count == 1 && !GKAchievement.sent[0].isEmpty, "fresh enabled achievement report still works")
// Platform completions may be synchronous and reenter opt-out.
optedInUnauthenticated(); GKLocalPlayer.local.isAuthenticated = true
service.reportScore(14, to: "test") { _ in service.disableCommunityAccess() }
check(GKLeaderboard.sent == [14] && !service.isCommunityAccessEnabled, "synchronous completion can opt out without deadlock")
service.reportScore(15, to: "test")
check(GKLeaderboard.sent == [14], "submission stays disabled after reentrant opt-out")
// Legacy direct reporting API must also respect disabled state.
service.disableCommunityAccess(); GKAchievement.sent = []
service.updateStreakAchievements(dailyStreak: 7, weeklyStreak: 4)
check(GKAchievement.sent.isEmpty, "disabled direct achievement reporting cannot submit")
service.enableCommunityAccessAndAuthenticate(); GKAchievement.sent = []
service.updateStreakAchievements(dailyStreak: 7, weeklyStreak: 4)
check(GKAchievement.sent.count == 1 && GKAchievement.sent[0].count == StreakService.dailyThresholds.count + StreakService.weeklyThresholds.count,
      "enabled direct achievement reporting retains all thresholds")
// Finishing a workout reads history only when the result can be reported.
service.disableCommunityAccess(); GKAchievement.sent = []; GKAchievement.pendingLoad = nil
StreakService.refreshAndReport(using: ModelContext())
check(StreakService.streakReads == 0 && GKAchievement.pendingLoad == nil, "disabled finish does not read streaks")
service.enableCommunityAccessAndAuthenticate()
StreakService.refreshAndReport(using: ModelContext())
GKAchievement.pendingLoad?([], nil)
let expected = StreakService.dailyThresholds.map { min(100, 7 / Double($0) * 100) }
    + StreakService.weeklyThresholds.map { min(100, 4 / Double($0) * 100) }
check(StreakService.streakReads == 1 && GKAchievement.sent.count == 1 && GKAchievement.sent[0].map(\.percentComplete) == expected,
      "the first finish after opting in reports every threshold")
print("\(count) assertions, \(failures.count) failures")
if !failures.isEmpty { exit(1) }
