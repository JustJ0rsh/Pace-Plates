import Foundation
import HealthKit
import SwiftData

struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = true
    let shouldSkipAutomationSideEffects = true
}

@main
struct WearableInboxChecks {
    typealias Item = HealthWorkoutInboxItem
    typealias Service = WearableWorkoutInboxService

    @MainActor static var count = 0
    @MainActor static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("FAILED: \(message)")
            exit(1)
        }
        count += 1
    }

    @MainActor static func main() async throws {
        checkBadgeWork()
        checkMergesInheritTheirGroup()
        checkGroupingMatchesPairwiseReplay()
        try await checkRepair()
        try CardioInboxRunChecks.run(check: check)
        print("Wearable inbox: \(count) checks passed")
    }

    static func row(_ uuid: String, _ start: TimeInterval, duration: TimeInterval = 1800,
                    source: String? = "Apple Watch", activity: String = "traditionalStrengthTraining") -> Item {
        let date = Date(timeIntervalSinceReferenceDate: start)
        return Item(healthWorkoutUUID: uuid, startDate: date, endDate: date.addingTimeInterval(duration),
                    activityType: activity, duration: duration, sourceName: source)
    }

    /// Separate days plus one core session that starts a minute after a lift.
    static func history(_ days: Int) -> [Item] {
        (0..<days).map { row("day-\($0)", Double($0) * 86_400) } + [row("core", 1860, activity: "coreTraining")]
    }

    @MainActor static func comparisons(_ body: () async -> Void) async -> Int {
        let before = Service.consolidationComparisons
        await body()
        return Service.consolidationComparisons - before
    }

    @MainActor static func checkBadgeWork() {
        let before = Service.consolidationComparisons
        check(Service.pendingBadgeCount(for: history(1000)) == 1001, "nearby workouts stay distinct")
        check(Service.consolidationComparisons - before == 1, "one nearby pair needs one comparison, not every pair")
        check(Service.pendingBadgeCount(for: []) == 0, "empty inbox")
    }

    @MainActor static func checkMergesInheritTheirGroup() {
        let first = row("first", 0, source: "Oura"), second = row("second", 60, source: "Oura")
        let third = row("third", 86_400 * 9)
        second.alternateHealthWorkoutUUIDsRaw = "third"
        for rows in [[first, second, third], [third, second, first], [second, third, first]] {
            check(Service.pendingBadgeCount(for: rows + [row("other", 86_400 * 20)]) == 2,
                  "an alias gained by a merge still reaches a row on another day")
        }
        let reversed = row("reversed", 60, source: "Oura")
        reversed.endDate = reversed.startDate.addingTimeInterval(-60)
        check(Service.pendingBadgeCount(for: [row("short", 0, duration: 0, source: "Oura"), reversed]) == 2,
              "a reversed end outside the tolerance stays distinct")
        reversed.duration = 0
        check(Service.pendingBadgeCount(for: [row("short", 0, duration: 0, source: "Oura"), reversed]) == 1,
              "a reversed row still matches nearby boundaries")
    }

    /// A row without a finite date turns grouping off and never matches here, so it
    /// makes the service replay the same inbox against every earlier row.
    @MainActor static func checkGroupingMatchesPairwiseReplay() {
        var random = SeededGenerator(state: 42)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        var merged = 0
        for _ in 0..<300 {
            let size = Int.random(in: 2...30, using: &random)
            let spacing = [60.0, 1500, 86_400].randomElement(using: &random)!
            func identifier() -> String { "id-\(Int.random(in: 0..<size, using: &random))" }
            let rows = (0..<size).map { index in
                let item = row(chance(20) ? identifier() : "row-\(index)",
                               Double(Int.random(in: 0..<size, using: &random)) * spacing + [0, 30, 120, 121].randomElement(using: &random)!,
                               duration: [0, 600, 1800, 1850].randomElement(using: &random)!,
                               source: ["Apple Watch", "Oura", "Strong", nil].randomElement(using: &random)!,
                               activity: ["traditionalStrengthTraining", "coreTraining"].randomElement(using: &random)!)
                if chance(20) { item.healthSyncIdentifier = " " + identifier() }
                if chance(20) { item.healthExternalUUID = identifier() }
                if chance(10) { item.alternateHealthWorkoutUUIDsRaw = identifier() + "\n" + identifier() }
                if chance(30) { item.avgHeartRate = 120 }
                item.createdAt = Date(timeIntervalSinceReferenceDate: Double(index / 3))
                return item
            }
            let unordered = row("unordered", 0, source: nil)
            unordered.startDate = Date(timeIntervalSinceReferenceDate: .infinity)
            unordered.endDate = unordered.startDate
            let grouped = Service.pendingBadgeCount(for: rows)
            check(Service.pendingBadgeCount(for: rows + [unordered]) == grouped + 1,
                  "grouped and pairwise replays keep the same number of workouts")
            merged += rows.count - grouped
        }
        check(merged > 300, "random inboxes exercise merges")
    }

    @MainActor static func checkRepair() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Schema(PersistenceController.legacyModelTypes), configurations: configuration)
        let context = container.mainContext
        for item in history(400) { context.insert(item) }
        try context.save()
        // A failed Health query leaves only the local repair, as on an offline visit.
        func sync() async {
            _ = await Service.syncForStorageRegression(context: context,
                fetchChanges: { throw CancellationError() }, persistAnchor: { _ in check(false, "failed query consumed anchor") })
        }
        for visit in 1...2 {
            let work = await comparisons(sync)
            check(work == 1, "visit \(visit) compares only the nearby pair")
            check(try context.fetchCount(FetchDescriptor<Item>()) == 401, "visit \(visit) keeps every distinct workout")
        }

        let workout = WorkoutSession()
        context.insert(workout)
        let linked = row("linked", 86_400 * 500, source: "Oura"), duplicate = row("duplicate", 86_400 * 500 + 20)
        linked.status = .linked
        linked.linkedWorkoutSessionID = workout.id
        duplicate.avgHeartRate = 131
        for item in [duplicate, linked] { context.insert(item) }
        try context.save()
        let work = await comparisons(sync)
        check(work == 2, "a duplicate adds one comparison")
        let kept = try ModelContext(container).fetch(FetchDescriptor<Item>())
        let survivor = kept.first { $0.healthWorkoutUUID == "linked" }
        check(kept.count == 402 && survivor?.alternateHealthWorkoutUUIDsRaw == "duplicate" && survivor?.avgHeartRate == 131,
              "repair saves the merged row")
        check(workout.healthWorkoutUUID == "linked" && workout.healthAvgHeartRate == 131, "repair updates the linked workout")
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
