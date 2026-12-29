import Foundation
import SwiftData
import SQLite3

// Host-only adapters: removing duplicates never reaches runs in progress, imports or Health links.
@MainActor enum WearableWorkoutInboxService {
    static var localDataPurgeGeneration = 0
    static func isCurrentLocalDataPurgeGeneration(_ value: Int, context: ModelContext? = nil) -> Bool { value == localDataPurgeGeneration }
}
@MainActor final class RunTracker {
    static let shared = RunTracker()
    func checkpointForBackup(context: ModelContext) throws {}
}
@MainActor enum CardioWorkoutInboxService {
    static func knownHealthUUIDs(for item: CardioWorkoutInboxItem) -> Set<String> { [] }
    static func knownHealthUUIDs(for session: RunningSession) -> Set<String> { [] }
    static func setKnownHealthUUIDs(_ identifiers: Set<String>, on item: CardioWorkoutInboxItem, preferredPrimary: String? = nil) {}
    static func syncVersionLedger(_ raw: String?) -> [String: Int] { [:] }
    static func encodedSyncVersionLedger(_ ledger: [String: Int]) -> String { "" }
}
enum CoachRepositoryError: Error { case localOwnershipRequired, missingRecord, invalidValue(String) }

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func pick(_ count: Int) -> Int { Int.random(in: 0..<count, using: &self) }
}

/// One stored property: how to change it, and whether the duplicate rule must notice.
struct Field<Model> {
    let name: String
    var compared = true
    let change: (Model, ModelContext) -> Void
}

@main @MainActor enum DuplicateRemovalChecks {
    typealias Key = DataBackupService.DuplicateCandidateKey
    static var count = 0
    static func check(_ condition: Bool, _ message: @autoclosure () -> String) {
        guard condition else { print("FAILED: \(message())"); exit(1) }
        count += 1
    }

    static let schema = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
    static let start = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
    static func container(_ url: URL?) throws -> ModelContainer {
        let name = CoachPersistence.configurationName
        return try ModelContainer(for: schema, configurations: [url.map { ModelConfiguration(name, schema: schema, url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration(name, schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }
    static func manual(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst().compactMap { UInt64($0) }
        let first = arguments.first ?? 1, cases = arguments.dropFirst().first ?? 60
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DuplicateRemovalChecks-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try checkKeyFollowsRule()
        checkScanMatchesEveryPair()
        try checkSameInstant()
        try checkLatestValuesDecide(in: folder)
        for seed in first..<(first + cases) {
            try checkStore(seed: seed, in: folder)
            try checkUnsavedChanges(seed: seed)
        }
        print("Duplicate removal: \(count) checks passed (\(cases) random stores, \(removedRows) rows removed)")
    }

    // MARK: The key may only use what the rule compares

    static let runFields: [Field<RunningSession>] = [
        .init(name: "id", compared: false) { run, _ in run.id = UUID() },
        .init(name: "healthDistanceLastAttemptAt", compared: false) { run, _ in run.healthDistanceLastAttemptAt = start },
        .init(name: "canonicalPlannedSessionID") { run, _ in run.canonicalPlannedSessionID = UUID() },
        .init(name: "coachExecutionID") { run, _ in run.coachExecutionID = UUID() },
        .init(name: "executionStatusRaw") { run, _ in run.executionStatusRaw += " " },
        .init(name: "hasMeasuredDistance") { run, _ in run.hasMeasuredDistance.toggle() },
        .init(name: "intervalResultsData") { run, _ in run.intervalResultsData = Data() },
        .init(name: "date") { run, _ in run.date = Date(timeIntervalSinceReferenceDate: run.date.timeIntervalSinceReferenceDate.nextUp) },
        .init(name: "distance") { run, _ in run.distance = run.distance.nextUp },
        .init(name: "distanceUnit") { run, _ in run.distanceUnit = run.distanceUnit == "km" ? "mi" : "km" },
        .init(name: "duration") { run, _ in run.duration = run.duration.nextUp },
        .init(name: "calories") { run, _ in run.calories = 0 },
        .init(name: "notes") { run, _ in run.notes = "" },
        .init(name: "locations") { run, _ in run.locations.append(1) },
        .init(name: "healthWorkoutUUID") { run, _ in run.healthWorkoutUUID = "" },
        .init(name: "metricSourceHealthWorkoutUUID") { run, _ in run.metricSourceHealthWorkoutUUID = "" },
        .init(name: "linkedHealthWorkoutUUIDsRaw") { run, _ in run.linkedHealthWorkoutUUIDsRaw += "x" },
        .init(name: "healthMetricSourceName") { run, _ in run.healthMetricSourceName = "" },
        .init(name: "plannedSessionID") { run, _ in run.plannedSessionID = UUID() },
        .init(name: "plannedSession") { run, context in
            let slot = RunningPlanSession(weekIndex: 0, dayIndex: 0, sessionType: "easy", intensityLevel: "easy")
            context.insert(slot)
            run.plannedSession = slot
        },
        .init(name: "isSampleData") { run, _ in run.isSampleData.toggle() },
        .init(name: "activityType") { run, _ in run.activityType += "x" },
        .init(name: "avgHeartRate") { run, _ in run.avgHeartRate = 0 },
        .init(name: "maxHeartRate") { run, _ in run.maxHeartRate = 0 },
        .init(name: "minHeartRate") { run, _ in run.minHeartRate = 0 },
        .init(name: "avgCadence") { run, _ in run.avgCadence = 0 },
        .init(name: "maxCadence") { run, _ in run.maxCadence = 0 },
        .init(name: "avgStrideLength") { run, _ in run.avgStrideLength = 0 },
        .init(name: "verticalOscillation") { run, _ in run.verticalOscillation = 0 },
        .init(name: "groundContactTime") { run, _ in run.groundContactTime = 0 },
        .init(name: "totalAscent") { run, _ in run.totalAscent = 0 },
        .init(name: "totalDescent") { run, _ in run.totalDescent = 0 },
        .init(name: "minElevation") { run, _ in run.minElevation = 0 },
        .init(name: "maxElevation") { run, _ in run.maxElevation = 0 },
        .init(name: "avgPower") { run, _ in run.avgPower = 0 },
        .init(name: "maxPower") { run, _ in run.maxPower = 0 },
    ]
    static let weightFields: [Field<WeightEntry>] = [
        .init(name: "id", compared: false) { entry, _ in entry.id = UUID() },
        .init(name: "sourceHealthSampleID") { entry, _ in entry.sourceHealthSampleID = "" },
        .init(name: "sourceName") { entry, _ in entry.sourceName = "" },
        .init(name: "provenance") { entry, _ in entry.provenance += "x" },
        .init(name: "date") { entry, _ in entry.date = Date(timeIntervalSinceReferenceDate: entry.date.timeIntervalSinceReferenceDate.nextUp) },
        .init(name: "weight") { entry, _ in entry.weight = entry.weight.nextUp },
        .init(name: "weightUnit") { entry, _ in entry.weightUnit = entry.weightUnit == "kg" ? "lbs" : "kg" },
    ]
    static let workoutFields: [Field<WorkoutSession>] = [
        .init(name: "id", compared: false) { workout, _ in workout.id = UUID() },
        .init(name: "executionStatusRaw") { workout, _ in workout.executionStatusRaw += "x" },
        .init(name: "plannedSessionID") { workout, _ in workout.plannedSessionID = UUID() },
        .init(name: "coachExecutionID") { workout, _ in workout.coachExecutionID = UUID() },
        .init(name: "endedAt") { workout, _ in workout.endedAt = start },
        .init(name: "completionProvenance") { workout, _ in workout.completionProvenance = "" },
        .init(name: "date") { workout, _ in workout.date = Date(timeIntervalSinceReferenceDate: workout.date.timeIntervalSinceReferenceDate.nextUp) },
        .init(name: "title") { workout, _ in workout.title += " " },
        .init(name: "notes") { workout, _ in workout.notes = "" },
        .init(name: "exerciseLogs") { workout, context in addSet(to: workout, in: context) },
        .init(name: "generatedTemplate") { workout, context in
            let template = WorkoutTemplate(title: "Template")
            context.insert(template)
            workout.generatedTemplate = template
        },
        .init(name: "shouldSaveAsTemplate") { workout, _ in workout.shouldSaveAsTemplate.toggle() },
        .init(name: "sourceTemplateID") { workout, _ in workout.sourceTemplateID = UUID() },
        .init(name: "isSampleData") { workout, _ in workout.isSampleData.toggle() },
        .init(name: "healthWorkoutUUID") { workout, _ in workout.healthWorkoutUUID = "" },
        .init(name: "healthDuration") { workout, _ in workout.healthDuration = 0 },
        .init(name: "healthCalories") { workout, _ in workout.healthCalories = 0 },
        .init(name: "healthAvgHeartRate") { workout, _ in workout.healthAvgHeartRate = 0 },
        .init(name: "healthSourceName") { workout, _ in workout.healthSourceName = "" },
        .init(name: "healthActivityType") { workout, _ in workout.healthActivityType = "" },
    ]
    static let setFields: [Field<ExerciseLog>] = [
        .init(name: "id", compared: false) { set, _ in set.id = UUID() },
        .init(name: "coachSetResultID") { set, _ in set.coachSetResultID = "" },
        .init(name: "actualReps") { set, _ in set.actualReps = 0 },
        .init(name: "actualWeight") { set, _ in set.actualWeight = 0 },
        .init(name: "actualDurationSeconds") { set, _ in set.actualDurationSeconds = 0 },
        .init(name: "actualEffortScale") { set, _ in set.actualEffortScale = "" },
        .init(name: "actualEffort") { set, _ in set.actualEffort = 0 },
        .init(name: "performedExerciseKey") { set, _ in set.performedExerciseKey = "" },
        .init(name: "prescriptionBasis") { set, _ in set.prescriptionBasis = "" },
        .init(name: "loadBasis") { set, _ in set.loadBasis = "" },
        .init(name: "reps") { set, _ in set.reps += 1 },
        .init(name: "weight") { set, _ in set.weight = set.weight.nextUp },
        .init(name: "weightUnit") { set, _ in set.weightUnit = set.weightUnit == "kg" ? "lbs" : "kg" },
        .init(name: "durationSeconds") { set, _ in set.durationSeconds = 0 },
        .init(name: "distance") { set, _ in set.distance = 0 },
        .init(name: "distanceUnit") { set, _ in set.distanceUnit = "" },
        .init(name: "caloriesBurned") { set, _ in set.caloriesBurned = 0 },
        .init(name: "avgHeartRate") { set, _ in set.avgHeartRate = 0 },
        .init(name: "notes") { set, _ in set.notes = "" },
        .init(name: "setNumber") { set, _ in set.setNumber += 1 },
        .init(name: "exerciseOrder") { set, _ in set.exerciseOrder += 1 },
        .init(name: "exerciseName") { set, _ in set.exerciseName = "" },
        .init(name: "exerciseType") { set, _ in set.exerciseType = nil },
        .init(name: "isCompleted") { set, _ in set.isCompleted.toggle() },
        .init(name: "isIsolated") { set, _ in set.isIsolated.toggle() },
        .init(name: "exerciseDefinition") { set, context in
            let definition = ExerciseDefinition(name: "Other press", muscleGroup: "Chest")
            context.insert(definition)
            set.exerciseDefinition = definition
        },
        // Moving a set changes both workouts, so the owner is covered by "exerciseLogs".
        .init(name: "workoutSession") { set, _ in set.workoutSession = nil },
    ]

    @discardableResult
    static func addSet(to workout: WorkoutSession, in context: ModelContext) -> ExerciseLog {
        let set = ExerciseLog(reps: 5, weight: 40, weightUnit: "kg", setNumber: 1)
        context.insert(set)
        set.workoutSession = workout
        return set
    }
    static func makeRun(_ context: ModelContext, at date: Date = start) -> RunningSession {
        let run = RunningSession(date: date, distance: 5, duration: 1800)
        context.insert(run)
        return run
    }
    static func makeWeight(_ context: ModelContext, at date: Date = start) -> WeightEntry {
        let entry = WeightEntry(date: date, weight: 80, weightUnit: "kg")
        context.insert(entry)
        return entry
    }
    static func makeWorkout(_ context: ModelContext, at date: Date = start) -> WorkoutSession {
        let workout = WorkoutSession(date: date, title: "Push", executionStatus: .completed)
        context.insert(workout)
        addSet(to: workout, in: context)
        return workout
    }

    /// A field dropped from the rule, or a new stored field nobody classified, stops here. So does
    /// a key that uses something the rule ignores, which would silently leave duplicates behind.
    static func checkKeyFollowsRule() throws {
        let context = manual(try container(nil))
        func fields<Owner: PersistentModel, Model>(_ fields: [Field<Model>], of owner: Owner.Type, make: () -> Owner,
                                                   target: (Owner) -> Model, key: (Owner) -> Key, rule: (Owner, Owner) -> Bool) {
            let entity = String(describing: Model.self)
            let stored = Set(schema.entitiesByName[entity]?.storedProperties.map(\.name) ?? [])
            let listed = Set(fields.map(\.name))
            check(!stored.isEmpty && stored == listed, "\(entity): classify \(stored.symmetricDifference(listed).sorted()) as compared or ignored by the duplicate rule")
            for field in fields {
                let kept = make(), copy = make()
                check(rule(kept, copy) && key(kept) == key(copy), "\(entity): equal records are duplicates and share a key")
                field.change(target(copy), context)
                let same = rule(kept, copy)
                check(same != field.compared && rule(copy, kept) == same, "\(entity).\(field.name): the duplicate rule \(same ? "ignores" : "compares") it")
                check(!same || key(kept) == key(copy), "\(entity).\(field.name): the key separates records the rule calls duplicates")
            }
        }
        fields(runFields, of: RunningSession.self, make: { makeRun(context) }, target: { $0 }, key: Key.init, rule: DataBackupService.areRunningSessionsDefiniteDuplicates)
        fields(weightFields, of: WeightEntry.self, make: { makeWeight(context) }, target: { $0 }, key: Key.init, rule: DataBackupService.areWeightEntriesDefiniteDuplicates)
        fields(workoutFields, of: WorkoutSession.self, make: { makeWorkout(context) }, target: { $0 }, key: Key.init, rule: DataBackupService.areWorkoutSessionsDefiniteDuplicates)
        fields(setFields, of: WorkoutSession.self, make: { makeWorkout(context) }, target: { $0.exerciseLogs!.first! }, key: Key.init, rule: DataBackupService.areWorkoutSessionsDefiniteDuplicates)
    }

    // MARK: Same answer as comparing every pair

    /// The scan before candidates were grouped: every kept row is compared.
    /// The Settings action: find the copies, then delete them in the same order.
    static func removeDuplicates(in context: ModelContext) throws -> (runs: Int, weights: Int, workouts: Int) {
        let found = try DataBackupService.duplicateHistory(in: context)
        found.runs.forEach { context.delete($0) }
        found.weights.forEach { context.delete($0) }
        found.workouts.forEach { context.delete($0) }
        return (found.runs.count, found.weights.count, found.workouts.count)
    }

    /// Records that a plan points at are looked at first and only repeat a record with their own ID.
    nonisolated static func everyPairKeepingLinked<Row>(_ rows: [Row], _ id: (Row) -> UUID, _ linked: Set<UUID>, _ rule: (Row, Row) -> Bool) -> [Row] {
        everyPair(rows.filter { linked.contains(id($0)) } + rows.filter { !linked.contains(id($0)) }) {
            (!linked.contains(id($1)) || id($0) == id($1)) && rule($0, $1)
        }
    }

    static func linkedRuns(_ context: ModelContext) throws -> Set<UUID> {
        Set(try context.fetch(FetchDescriptor<RunningPlanSession>()).compactMap(\.completedRunSessionID))
    }

    nonisolated static func everyPair<Row>(_ rows: [Row], _ rule: (Row, Row) -> Bool) -> [Row] {
        var kept: [Row] = [], duplicates: [Row] = []
        for row in rows {
            if kept.contains(where: { rule($0, row) }) { duplicates.append(row) } else { kept.append(row) }
        }
        return duplicates
    }

    static func checkScanMatchesEveryPair() {
        // Chains: 1 matches 2 and 2 matches 3, but 1 does not match 3. Only kept rows may remove others.
        struct Row { let id = UUID(), index: Int, group: Int, value: Int }
        let rule = { (a: Row, b: Row) in a.group == b.group && abs(a.value - b.value) <= 1 }
        var random = Random(state: 7)
        for _ in 0..<500 {
            let rows = (0..<(random.pick(12) + 1)).map { Row(index: $0, group: random.pick(3), value: random.pick(5)) }
            let expected = everyPair(rows, rule).map(\.index)
            check(DataBackupService.definiteDuplicates(in: rows, sharing: \.group, id: \.id, references: [], areDuplicates: rule).map(\.index) == expected, "chains keep the first match")
            check(DataBackupService.definiteDuplicates(in: rows, sharing: { _ in 0 }, id: \.id, references: [], areDuplicates: rule).map(\.index) == expected, "a shared key alone never removes a row")
        }
        // Values a saved store cannot hold, or holds in more than one form.
        let numbers: [Double] = [0, -0.0, .nan, -.nan, .infinity, 1, 1.0.nextUp, .leastNonzeroMagnitude]
        let labels: [String?] = [nil, "", " ", "\u{e9}", "e\u{301}"]
        for _ in 0..<200 {
            let rows = (0..<14).map { _ in
                let entry = WeightEntry(date: Date(timeIntervalSinceReferenceDate: numbers[random.pick(8)]), weight: numbers[random.pick(8)])
                entry.sourceHealthSampleID = labels[random.pick(5)]
                return entry
            }
            let rule = DataBackupService.areWeightEntriesDefiniteDuplicates
            check(DataBackupService.definiteDuplicates(in: rows, sharing: Key.init, id: \.id, references: [], areDuplicates: rule).map(\.id) == everyPair(rows, rule).map(\.id), "unusual values")
        }
    }

    static func checkSameInstant() throws {
        let context = manual(try container(nil)), size = 400
        func comparisons<Row: PersistentModel>(_ rows: [Row], _ id: KeyPath<Row, UUID>, _ key: (Row) -> Key, _ rule: (Row, Row) -> Bool) -> (removed: Int, made: Int) {
            var made = 0
            let removed = DataBackupService.definiteDuplicates(in: rows, sharing: key, id: id, references: []) { made += 1; return rule($0, $1) }
            return (removed.count, made)
        }
        let copies = comparisons((0..<size).map { _ in makeRun(context) }, \.id, Key.init, DataBackupService.areRunningSessionsDefiniteDuplicates)
        check(copies.removed == size - 1 && copies.made == size - 1, "copies are compared once with the kept run")
        let runs = comparisons((0..<size).map { let run = makeRun(context); run.duration = Double($0); return run }, \.id, Key.init, DataBackupService.areRunningSessionsDefiniteDuplicates)
        let weights = comparisons((0..<size).map { let entry = makeWeight(context); entry.weight = Double($0); return entry }, \.id, Key.init, DataBackupService.areWeightEntriesDefiniteDuplicates)
        check(runs.removed + runs.made + weights.removed + weights.made == 0, "different records at one instant are not compared")
    }

    // MARK: Real stores

    /// Another context edits a copy after this one has read it. The edit must save that copy.
    static func checkLatestValuesDecide(in folder: URL) throws {
        let container = try container(folder.appendingPathComponent("latest.store")), writer = manual(container)
        for _ in 0..<2 { _ = makeRun(writer); _ = makeWeight(writer); _ = makeWorkout(writer) }
        try writer.save()
        let context = manual(container)
        let runs = try context.fetch(FetchDescriptor<RunningSession>()), weights = try context.fetch(FetchDescriptor<WeightEntry>())
        let workouts = try context.fetch(FetchDescriptor<WorkoutSession>())
        check(DataBackupService.areRunningSessionsDefiniteDuplicates(runs[0], runs[1]) && DataBackupService.areWeightEntriesDefiniteDuplicates(weights[0], weights[1])
            && DataBackupService.areWorkoutSessionsDefiniteDuplicates(workouts[0], workouts[1]), "copies start equal")
        try writer.fetch(FetchDescriptor<RunningSession>())[1].notes = "edited"
        try writer.fetch(FetchDescriptor<WeightEntry>())[1].sourceName = "edited"
        try writer.fetch(FetchDescriptor<WorkoutSession>())[1].exerciseLogs?.first?.reps = 9
        try writer.save()
        // Not async: nothing else on the main actor can run between the last comparison and the deletion.
        let removed = try removeDuplicates(in: context)
        check(removed == (0, 0, 0), "an edit saved elsewhere protects the copy: \(removed)")
    }

    static var removedRows = 0

    /// The same store file scanned both ways must end byte for byte alike in every table,
    /// row version included, and record the same changes for iCloud to send.
    static func checkStore(seed: UInt64, in folder: URL) throws {
        var random = Random(state: seed)
        let original = folder.appendingPathComponent("\(seed).store")
        try autoreleasepool { try fill(manual(container(original)), &random) }
        check(try query(original, "PRAGMA wal_checkpoint(TRUNCATE)")[0][0] == "1 0", "seed \(seed): the store file is complete before copying")
        var results: [(tables: [String: [String]], history: [String], counts: [Int])] = []
        for grouped in [false, true] {
            let url = folder.appendingPathComponent("\(seed)-\(grouped).store")
            try FileManager.default.copyItem(at: original, to: url)
            let earlier = try history(url).count
            let counts: [Int] = try autoreleasepool {
                let context = manual(try container(url))
                let counts: [Int]
                if grouped {
                    let removed = try removeDuplicates(in: context)
                    counts = [removed.runs, removed.weights, removed.workouts]
                } else {
                    func remove<Row: PersistentModel>(_ id: KeyPath<Row, UUID>, _ linked: Set<UUID>, _ rule: (Row, Row) -> Bool) throws -> Int {
                        let duplicates = everyPairKeepingLinked(try context.fetch(FetchDescriptor<Row>()), { $0[keyPath: id] }, linked, rule)
                        duplicates.forEach { context.delete($0) }
                        return duplicates.count
                    }
                    counts = [try remove(\RunningSession.id, linkedRuns(context), DataBackupService.areRunningSessionsDefiniteDuplicates),
                              try remove(\WeightEntry.id, [], DataBackupService.areWeightEntriesDefiniteDuplicates),
                              try remove(\WorkoutSession.id, [], DataBackupService.areWorkoutSessionsDefiniteDuplicates)]
                }
                try context.save()
                return counts
            }
            results.append((try tables(url), Array(try history(url).dropFirst(earlier)).sorted(), counts))
        }
        check(results[0].counts == results[1].counts, "seed \(seed): removed \(results[1].counts), every pair removes \(results[0].counts)")
        for (table, rows) in results[0].tables { check(results[1].tables[table] == rows, "seed \(seed): \(table) differs") }
        check(results[0].history == results[1].history, "seed \(seed): saved changes differ")
        let total = results[1].counts.reduce(0, +)
        check(results[1].history.filter { $0.hasPrefix("delete ") }.count >= total && (total == 0 || !results[1].history.isEmpty), "seed \(seed): removals are saved as deletions")
        removedRows += total
    }

    /// Half stay exact copies; the rest differ in one or two stored fields.
    static func vary<Model>(_ fields: [Field<Model>], _ model: Model, _ context: ModelContext, _ random: inout Random) {
        for _ in 0..<[0, 0, 1, 2][random.pick(4)] { fields[random.pick(fields.count)].change(model, context) }
    }

    static func fill(_ context: ModelContext, _ random: inout Random) throws {
        let definitions = ["Press", "Row"].map { ExerciseDefinition(name: $0, muscleGroup: "Chest") }
        definitions.forEach { context.insert($0) }
        // Neighbouring times: equal, one representable step apart, and a day apart.
        let next = Date(timeIntervalSinceReferenceDate: start.timeIntervalSinceReferenceDate.nextUp)
        let dates = [start, start, start, next, start.addingTimeInterval(86_400)]
        for _ in 0..<(random.pick(8) + 5) {
            let run = makeRun(context, at: dates[random.pick(5)])
            if random.pick(3) == 0 {
                let slot = RunningPlanSession(weekIndex: 0, dayIndex: 0, sessionType: "easy", intensityLevel: "easy")
                context.insert(slot)
                slot.completedRun = run
                if random.pick(2) == 0 { slot.completedRunSessionID = run.id }
            }
            vary(runFields, run, context, &random)
            let entry = makeWeight(context, at: dates[random.pick(5)])
            vary(weightFields, entry, context, &random)
            let workout = makeWorkout(context, at: dates[random.pick(5)])
            workout.exerciseLogs?.first?.exerciseDefinition = definitions[random.pick(4) / 3]
            vary(workoutFields, workout, context, &random)
            if let set = workout.exerciseLogs?.first, random.pick(3) == 0 { vary(setFields, set, context, &random) }
        }
        try context.save()
    }

    /// Edits and deletions not saved yet. SwiftData may then order rows with equal dates
    /// differently in another context, so both scans read the same rows here.
    static func checkUnsavedChanges(seed: UInt64) throws {
        var random = Random(state: seed)
        let context = manual(try container(nil))
        try fill(context, &random)
        func rows<Row: PersistentModel>() throws -> [Row] {
            try context.fetch(FetchDescriptor<Row>())
        }
        for run in try (rows() as [RunningSession]) where random.pick(4) == 0 { vary(runFields, run, context, &random) }
        for entry in try (rows() as [WeightEntry]) where random.pick(4) == 0 { vary(weightFields, entry, context, &random) }
        for workout in try (rows() as [WorkoutSession]) where random.pick(4) == 0 { vary(workoutFields, workout, context, &random) }
        if let run = try (rows() as [RunningSession]).randomElement(using: &random) { context.delete(run) }
        if let workout = try (rows() as [WorkoutSession]).randomElement(using: &random) { context.delete(workout) }
        func same<Row: PersistentModel>(_ rows: [Row], _ id: KeyPath<Row, UUID>, _ linked: Set<UUID>, _ key: (Row) -> Key, _ rule: (Row, Row) -> Bool) -> Int {
            let expected = everyPairKeepingLinked(rows, { $0[keyPath: id] }, linked, rule).map(\.persistentModelID)
            check(DataBackupService.definiteDuplicates(in: rows, sharing: key, id: id, references: linked, areDuplicates: rule).map(\.persistentModelID) == expected, "seed \(seed): unsaved \(Row.self) changes")
            return expected.count
        }
        let expected = (runs: same(try rows(), \.id, try linkedRuns(context), Key.init, DataBackupService.areRunningSessionsDefiniteDuplicates),
                        weights: same(try rows(), \.id, [], Key.init, DataBackupService.areWeightEntriesDefiniteDuplicates),
                        workouts: same(try rows(), \.id, [], Key.init, DataBackupService.areWorkoutSessionsDefiniteDuplicates))
        let removed = try removeDuplicates(in: context)
        check(removed == expected, "seed \(seed): unsaved changes remove \(removed), every pair removes \(expected)")
        let left: ([RunningSession], [WeightEntry], [WorkoutSession]) = (try rows(), try rows(), try rows())
        check(everyPairKeepingLinked(left.0, \.id, try linkedRuns(context), DataBackupService.areRunningSessionsDefiniteDuplicates).isEmpty && everyPair(left.1, DataBackupService.areWeightEntriesDefiniteDuplicates).isEmpty
            && everyPair(left.2, DataBackupService.areWorkoutSessionsDefiniteDuplicates).isEmpty, "seed \(seed): no duplicates remain")
    }

    // MARK: Raw store contents

    static func query(_ url: URL, _ sql: String) throws -> [[String]] {
        var database: OpaquePointer?, statement: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(database) }
        // SwiftData can still be tidying the file after its container is gone.
        sqlite3_busy_timeout(database, 10_000)
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CoachRepositoryError.invalidValue("\(sql): \(String(cString: sqlite3_errmsg(database)))")
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                let type = sqlite3_column_type(statement, column)
                if type == SQLITE_BLOB, let bytes = sqlite3_column_blob(statement, column) {
                    return "blob " + Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))).base64EncodedString()
                }
                if type == SQLITE_FLOAT { return "real \(sqlite3_column_double(statement, column).bitPattern)" }
                return "\(type) " + (sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "")
            })
        }
        return rows
    }
    static func tables(_ url: URL) throws -> [String: [String]] {
        let names = try query(url, "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Z%' AND name NOT IN ('Z_METADATA', 'Z_MODELCACHE')").map { String($0[0].dropFirst(2)) }
        return try Dictionary(uniqueKeysWithValues: names.map { ($0, try query(url, "SELECT * FROM \"\($0)\"").map { $0.joined(separator: "|") }.sorted()) })
    }
    /// Persistent history, which iCloud sync reads: kind, entity, row and changed columns.
    static func history(_ url: URL) throws -> [String] {
        try query(url, "SELECT CASE ZCHANGETYPE WHEN 0 THEN 'insert' WHEN 1 THEN 'update' ELSE 'delete' END, ZENTITY, ZENTITYPK, ZCOLUMNS FROM ACHANGE ORDER BY Z_PK").map { row in
            row[0].dropFirst(2) + " " + row.dropFirst().joined(separator: "|")
        }
    }
}
