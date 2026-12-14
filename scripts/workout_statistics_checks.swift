import Foundation

// No Game Center preparation or submission can run in this host fixture.
@MainActor final class GameCenterService {
    static let shared = GameCenterService()
    func performWithCommunityConsent<Value>(prepare: (@escaping (Value) -> Void) -> Void,
                                           submit: @escaping (Value) -> Void) {}
}

@main
struct WorkoutStatisticsChecks {
    @MainActor static func main() throws {
        let count = try WorkoutStatisticsRegressionChecks.run()
        print("Workout statistics: \(count) checks passed")
    }
}
