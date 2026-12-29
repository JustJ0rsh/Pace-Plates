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
        checkEveryRuleIsGrouped()
        checkGroupedMergesMatchPairwise()
        try checkImportsMatchOneAtATime()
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
        // The short session ends long before the second Oura copy starts.
        let long = [row("long", 0, duration: 36_000, source: "Oura"), row("short", 100, duration: 300, activity: "yoga"),
                    row("long copy", 1500, duration: 34_500, source: "Oura")]
        check(Service.pendingBadgeCount(for: long) == 2, "a short workout inside a long one does not hide the long one's duplicate")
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

    /// Grouping only looks at shared identifiers and nearby times. These pairs share
    /// everything else, so any rule that matches one of them needs a new grouping key.
    @MainActor static func checkEveryRuleIsGrouped() {
        let fields = Schema([Item.self]).entities.first { $0.name == "HealthWorkoutInboxItem" }?.storedProperties.map(\.name)
        check(Set(fields ?? []) == ["id", "healthWorkoutUUID", "startDate", "endDate", "activityType", "duration", "calories",
                                    "avgHeartRate", "sourceName", "sourceBundleIdentifier", "healthSyncIdentifier",
                                    "healthSyncVersion", "healthExternalUUID", "alternateHealthWorkoutUUIDsRaw",
                                    "healthDeletionObservedAt", "statusRaw", "linkedWorkoutSessionID", "createdAt"],
              "HealthWorkoutInboxItem changed: give both rows of these pairs the new field, then update this list")

        // The second row's identifiers almost match the first row's.
        let identifiers: [(String?, String?)] = [(nil, nil), ("A1b2", nil), (nil, "A1b2"), ("", "A1b2"), ("A1b2", "a1B2"), ("A1b2", "A1b2-2"), ("A1b2", "A1 b2")]
        let session = UUID()
        var pairs = 0
        for (firstSource, secondSource) in sources.flatMap({ first in sources.map { (first, $0) } }) {
            for (firstActivity, secondActivity) in [("traditionalStrengthTraining", "traditionalStrengthTraining"),
                                                    ("traditionalStrengthTraining", "functionalStrengthTraining"), ("yoga", "yoga"), ("yoga", "other")] {
                for (gap, duration) in [(120.5, 1800.0), (120.5, 0), (3600, 1800), (86_400, 1800), (86_400 * 7, 1800)] {
                    for status in [Item.Status.pending, .linked, .dismissed] {
                        let (firstID, secondID) = identifiers[pairs % identifiers.count]
                        pairs += 1
                        func item(_ start: TimeInterval, _ source: (String?, String?), _ activity: String, _ identifier: String?, _ uuid: String) -> Item {
                            let item = row(identifier.map { "uuid-" + $0 } ?? uuid, start, duration: duration, source: source.1, activity: activity)
                            item.id = session
                            item.sourceBundleIdentifier = source.0
                            item.healthSyncIdentifier = identifier.map { "sync-" + $0 }
                            item.healthExternalUUID = identifier.map { "external-" + $0 }
                            item.alternateHealthWorkoutUUIDsRaw = identifier.map { "alternate-" + $0 } ?? ""
                            item.healthSyncVersion = 1
                            item.calories = 300
                            item.avgHeartRate = 120
                            item.status = status
                            item.linkedWorkoutSessionID = status == .linked ? session : nil
                            item.createdAt = Date(timeIntervalSinceReferenceDate: 0)
                            return item
                        }
                        let pair = [item(0, firstSource, firstActivity, firstID, "first"),
                                    item(duration + gap, secondSource, secondActivity, secondID, "second")]
                        guard Service.consolidateForChecks(pair, grouped: false).isEmpty else {
                            return check(false, "a rule merges rows \(gap) seconds apart that share no identifier; teach consolidationCandidates about it (\(firstSource), \(secondSource), \(firstActivity), \(secondActivity), \(status))")
                        }
                    }
                }
            }
        }
        check(true, "every rule needs a shared identifier or nearby times")
    }

    static let sources: [(String?, String?)] = [
        ("com.apple.health", "Apple Watch"), (" COM.Apple.Health ", "Watch"), ("com.ouraring.oura", "Oura"), ("com.ouraring.beta", nil),
        (nil, " OURA Ring "), (" ", "Strong"), ("com.strong", "Oura"), (nil, nil), ("", " "),
    ]

    /// Small inboxes built from related rows. Merges, their order and every saved
    /// field must be the same whether rows are grouped or all compared.
    @MainActor static func checkGroupedMergesMatchPairwise() {
        var seen: [String: Int] = [:]
        for seed in 1...1500 {
            let grouped = relatedRows(UInt64(seed)), pairwise = relatedRows(UInt64(seed))
            func names(_ merges: [(duplicate: Item, canonical: Item)], _ rows: [Item]) -> [String] {
                merges.map { merge in "\(rows.firstIndex { $0 === merge.duplicate }!) into \(rows.firstIndex { $0 === merge.canonical }!)" }
            }
            let before = relatedRows(UInt64(seed))
            let merges = Service.consolidateForChecks(grouped, grouped: true)
            let expected = Service.consolidateForChecks(pairwise, grouped: false)
            guard names(merges, grouped) == names(expected, pairwise), grouped.map(description) == pairwise.map(description) else {
                return check(false, "seed \(seed): grouped \(names(merges, grouped)), pairwise \(names(expected, pairwise))\n"
                             + before.map(description).joined(separator: "\n"))
            }
            for merge in merges {
                let duplicate = before[grouped.firstIndex { $0 === merge.duplicate }!], canonical = before[grouped.firstIndex { $0 === merge.canonical }!]
                seen["\(duplicate.status) into \(canonical.status)", default: 0] += 1
                if (duplicate.healthDeletionObservedAt == nil) != (canonical.healthDeletionObservedAt == nil) { seen["deleted and live", default: 0] += 1 }
                if duplicate.createdAt == canonical.createdAt { seen["tie", default: 0] += 1 }
                let alone = relatedRows(UInt64(seed))
                let pair = [alone[grouped.firstIndex { $0 === merge.duplicate }!], alone[grouped.firstIndex { $0 === merge.canonical }!]]
                if Service.consolidateForChecks(pair, grouped: false).isEmpty { seen["chain", default: 0] += 1 }
            }
            if merges.count < grouped.count - 1 { seen["kept apart", default: 0] += 1 }
        }
        for kind in ["chain", "tie", "deleted and live", "kept apart", "pending into pending", "pending into linked",
                     "pending into dismissed", "dismissed into linked", "linked into linked"] {
            check(seen[kind, default: 0] >= 20, "random rows reach \(kind): \(seen)")
        }
    }

    static func description(_ item: Item) -> String {
        let values: [Any?] = [item.id, item.healthWorkoutUUID, item.alternateHealthWorkoutUUIDsRaw,
            item.startDate.timeIntervalSinceReferenceDate, item.endDate.timeIntervalSinceReferenceDate, item.duration, item.activityType,
            item.calories, item.avgHeartRate, item.sourceName, item.sourceBundleIdentifier, item.healthSyncIdentifier, item.healthSyncVersion,
            item.healthExternalUUID, item.healthDeletionObservedAt?.timeIntervalSinceReferenceDate, item.statusRaw, item.linkedWorkoutSessionID,
            item.createdAt.timeIntervalSinceReferenceDate]
        return values.map { $0.map { "\($0)" } ?? "nil" }.joined(separator: " | ").replacingOccurrences(of: "\n", with: ",")
    }

    /// Each row copies one trait of an earlier row and is otherwise unrelated to it.
    static func relatedRows(_ seed: UInt64) -> [Item] {
        var random = SeededGenerator(state: seed &* 0x9E37_79B9_7F4A_7C15)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        func pick<Value>(_ values: [Value]) -> Value { values.randomElement(using: &random)! }
        func disguised(_ text: String) -> String { pick([text, text, " \(text)", "\(text)\n", "\t\(text) "]) }
        var rows: [Item] = []
        for index in 0..<Int.random(in: 2...9, using: &random) {
            let source = pick(sources)
            let item = row("row-\(index)", Double(index) * pick([90_000, 90_000, 2000]), duration: pick([0, 600, 1800, 3600]), source: source.1,
                           activity: pick(["traditionalStrengthTraining", "traditionalStrengthTraining", "functionalStrengthTraining", "yoga"]))
            item.sourceBundleIdentifier = source.0
            item.healthSyncIdentifier = pick([nil, nil, "", "  ", "sync-\(index)"])
            item.healthExternalUUID = pick([nil, nil, nil, " ", "external-\(index)"])
            item.healthSyncVersion = pick([nil, 1, 2, 3])
            if chance(15) { item.alternateHealthWorkoutUUIDsRaw = "retired-\(index)" }
            if let relative = rows.randomElement(using: &random), chance(85) {
                if chance(60) { (item.sourceName, item.sourceBundleIdentifier) = (relative.sourceName, relative.sourceBundleIdentifier) }
                switch Int.random(in: 0..<7, using: &random) {
                case 0: item.healthWorkoutUUID = relative.healthWorkoutUUID
                case 1: item.alternateHealthWorkoutUUIDsRaw = relative.healthWorkoutUUID + "\nretired-\(index)"
                case 2:
                    let shared = "shared-\(index)"
                    for other in [item, relative] { other.alternateHealthWorkoutUUIDsRaw += (other.alternateHealthWorkoutUUIDsRaw.isEmpty ? "" : "\n") + shared }
                case 3:
                    relative.healthSyncIdentifier = relative.healthSyncIdentifier ?? "sync-shared-\(index)"
                    item.healthSyncIdentifier = disguised(relative.healthSyncIdentifier!)
                case 4:
                    relative.healthExternalUUID = relative.healthExternalUUID ?? "external-shared-\(index)"
                    item.healthExternalUUID = disguised(relative.healthExternalUUID!)
                default:
                    let limits = [0, 1, 29.999, 30, 30.001, 60, 119.999, 120, 120.001]
                    item.startDate = relative.startDate.addingTimeInterval(pick(limits) * pick([1, -1]))
                    item.endDate = relative.endDate.addingTimeInterval(pick(limits) * pick([1, -1]))
                    item.duration = relative.duration + pick([0, 0, 59.999, 60, 60.001, 120, 120.001])
                    if chance(70) { item.activityType = relative.activityType }
                    if chance(15) { item.startDate = relative.endDate.addingTimeInterval(-relative.duration * pick([0.89, 0.9, 0.91])) }
                }
            }
            item.id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            if chance(50) { item.calories = Double(100 + index) }
            if chance(50) { item.avgHeartRate = Double(120 + index) }
            item.status = pick([.pending, .pending, .linked, .dismissed])
            if item.status == .linked, chance(85) {
                item.linkedWorkoutSessionID = UUID(uuidString: "00000000-0000-0000-0001-00000000000\(pick([1, 1, 2]))")!
            }
            if chance(15) { item.healthDeletionObservedAt = Date(timeIntervalSinceReferenceDate: Double(index)) }
            item.createdAt = Date(timeIntervalSinceReferenceDate: pick([0, 0, Double(index), Double(-index)]))
            rows.append(item)
        }
        return rows.shuffled(using: &random)
    }

    /// An import matches new workouts against copies of the saved rows. Importing one
    /// workout at a time always starts from fresh copies, so both must save the same rows.
    @MainActor static func checkImportsMatchOneAtATime() throws {
        var merged = 0, inserted = 0
        for seed in 1...300 {
            var saved: [[String]] = []
            for size in [Int.max, 1] {
                let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
                let container = try ModelContainer(for: Schema(PersistenceController.legacyModelTypes), configurations: configuration)
                let context = container.mainContext
                let rows = relatedRows(UInt64(seed)), existing = rows.prefix(rows.count / 3)
                let workout = WorkoutSession()
                workout.id = UUID(uuidString: "00000000-0000-0000-0001-000000000001")!
                context.insert(workout)
                for item in existing {
                    context.insert(item)
                    try context.save()
                }
                var waiting = rows.dropFirst(existing.count).enumerated().map { index, item in
                    Service.ImportedWorkout(healthWorkoutUUID: "new-\(index)", startDate: item.startDate, endDate: item.endDate,
                        activityType: item.activityType, duration: item.duration, calories: item.calories, avgHeartRate: item.avgHeartRate,
                        sourceName: item.sourceName, sourceBundleIdentifier: item.sourceBundleIdentifier,
                        healthSyncIdentifier: item.healthSyncIdentifier, healthSyncVersion: item.healthSyncVersion,
                        healthExternalUUID: item.healthExternalUUID)
                }
                let imported = waiting.count
                while !waiting.isEmpty {
                    check(Service.reconcileForUITesting(importedWorkouts: Array(waiting.prefix(size)), deleted: [],
                                                        observedAt: Date(timeIntervalSinceReferenceDate: 0), context: context), "import saves")
                    waiting = Array(waiting.dropFirst(size))
                }
                let after = try ModelContext(container).fetch(FetchDescriptor<Item>())
                for item in after where item.healthWorkoutUUID.hasPrefix("new-") || item.createdAt.timeIntervalSinceReferenceDate > 1000 {
                    item.createdAt = .distantPast
                    if !existing.contains(where: { $0.id == item.id }) { item.id = workout.id }
                }
                saved.append(after.map(description).sorted() + ["\(workout.healthWorkoutUUID ?? "") \(workout.healthAvgHeartRate ?? 0)"])
                if size == 1 {
                    inserted += after.count - existing.count
                    merged += imported - (after.count - existing.count)
                }
            }
            guard saved[0] == saved[1] else {
                return check(false, "seed \(seed): one batch saved\n\(saved[0].joined(separator: "\n"))\none at a time saved\n\(saved[1].joined(separator: "\n"))")
            }
        }
        check(merged >= 100 && inserted >= 100, "random imports merge \(merged) and insert \(inserted)")

        // Different sync identifiers keep these rows apart, and the new workout fits both.
        for names in [["one", "two"], ["two", "one"]] {
            let container = try ModelContainer(for: Schema(PersistenceController.legacyModelTypes),
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
            for name in names {
                let item = row(name, 0, source: "Oura")
                item.healthSyncIdentifier = name
                container.mainContext.insert(item)
                try container.mainContext.save()
            }
            let start = Date(timeIntervalSinceReferenceDate: 60)
            let workout = Service.ImportedWorkout(healthWorkoutUUID: "new", startDate: start, endDate: start.addingTimeInterval(1800),
                activityType: "traditionalStrengthTraining", duration: 1800, calories: nil, avgHeartRate: nil, sourceName: "Oura",
                sourceBundleIdentifier: nil, healthSyncIdentifier: nil, healthSyncVersion: nil, healthExternalUUID: nil)
            Service.reconcileForUITesting(importedWorkouts: [workout], deleted: [], observedAt: start, context: container.mainContext)
            let changed = try container.mainContext.fetch(FetchDescriptor<Item>()).filter { $0.alternateHealthWorkoutUUIDsRaw == "new" }
            check(changed.map(\.healthWorkoutUUID) == [names[0]], "the first matching row takes a new workout")
        }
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
