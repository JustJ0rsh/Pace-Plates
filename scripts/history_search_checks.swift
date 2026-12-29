import Foundation

@main
struct HistorySearchChecks {
    @MainActor static func main() throws {
        print("History search: \(try WorkoutHistorySearchRegressionChecks.run(randomSearches: 3_000)) checks passed")
    }
}
