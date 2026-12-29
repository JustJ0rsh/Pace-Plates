import CoreData
import Foundation
import SwiftData
import os

struct ExerciseCatalogStrength: Sendable {
    let unit: String
    let summaries: [String: WorkoutStatistics.ExerciseStrengthSummary]
    let explicitLoadNames: Set<String>

    struct Amount {
        let visible: String
        let spoken: String

        init(_ value: Double, unit: String) {
            let number = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...3))
            visible = "\(value.formatted(number)) \(unit)"
            let mass = Measurement(value: value, unit: unit == "kg" ? UnitMass.kilograms : .pounds)
            spoken = mass.formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: number))
        }
    }

    struct Badges {
        let estimate: Amount
        let maximum: Amount
    }

    func badges(for name: String, preferredUnit: String, requiresExternalLoad: Bool) -> Badges? {
        // AppStorage can update before the new scan starts. Never relabel the previous result.
        guard unit == UnitConverter.canonicalWeightUnit(preferredUnit),
              let summary = summaries[name],
              !requiresExternalLoad || explicitLoadNames.contains(name),
              summary.estimatedOneRepMax.isFinite, summary.estimatedOneRepMax > 0,
              summary.estimatedOneRepMax <= WorkoutStatistics.maxDisplayableEstimate,
              summary.maxWeight.isFinite, summary.maxWeight > 0,
              summary.maxWeight <= WorkoutStatistics.maxDisplayableEstimate else { return nil }
        return Badges(estimate: Amount(summary.estimatedOneRepMax.rounded(), unit: unit),
                      maximum: Amount(summary.maxWeight, unit: unit))
    }

    // Stay in the sheet's task so dismissal and task-ID changes cancel the off-main scan.
    @concurrent
    static func load(in container: ModelContainer, targetUnit: String) async throws -> Self {
        try Task.checkCancellation()
        let sets = try storedSets(in: container) ?? modelSets(in: container)
        var explicit: Set<String> = []
        for set in sets where WorkoutStatistics.isRecognizedExternalLoadBasis(set.loadBasis) {
            try Task.checkCancellation()
            explicit.insert(set.normalizedExerciseName)
        }
        try Task.checkCancellation()
        let summaries = try WorkoutStatistics.strengthSummaryByExercise(
            from: sets, targetUnit: targetUnit, checkCancellation: Task.checkCancellation
        )
        try Task.checkCancellation()
        return Self(unit: UnitConverter.canonicalWeightUnit(targetUnit), summaries: summaries, explicitLoadNames: explicit)
    }

    /// Confirmed sets as SwiftData models. Reads any store, including one kept in memory.
    static func modelSets(in container: ModelContainer) throws -> [WorkoutStatistics.ConfirmedStrengthSet] {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        var sets: [WorkoutStatistics.ConfirmedStrengthSet] = []
        sets.reserveCapacity(sessions.count * 6)
        for session in sessions {
            try Task.checkCancellation()
            sets += WorkoutStatistics.confirmedStrengthSets(in: session)
        }
        return sets
    }

    /// The same sets from a read-only query for just the columns the rules use, which avoids
    /// building every workout and set as a model. Identical sets are returned once. Returns nil
    /// when `storedLogs` cannot read the store.
    static func storedSets(in container: ModelContainer) throws -> [WorkoutStatistics.ConfirmedStrengthSet]? {
        try storedLogs(in: container, columns: StoredSet.columns, distinct: true,
                       matching: NSPredicate(format: "workoutSession != nil")) {
            try Task.checkCancellation()
            let row = StoredSet($0)
            guard WorkoutStatistics.countsStatus(row.executionStatusRaw) else { return nil }
            return WorkoutStatistics.confirmedStrengthSet(
                row, requiresCheck: WorkoutStatistics.requiresCheckedSets(row), definitionName: row.definitionName)
        }
    }

    /// Chosen columns of the saved sets, in the order they were stored. Edits that are not saved yet
    /// are missing. Returns nil when the store is in memory or cannot be opened this way.
    static func storedLogs<Value>(in container: ModelContainer, columns: [NSString], distinct: Bool, matching predicate: NSPredicate,
                                  _ value: (NSDictionary) throws -> Value?) throws -> [Value]? {
        let histories = container.configurations.filter {
            ($0.schema ?? container.schema).entitiesByName["ExerciseLog"] != nil
        }
        if histories.allSatisfy(\.isStoredInMemoryOnly) { return nil }
        guard histories.count == 1, let history = histories.first else {
            noteSlowScan("stores=\(histories.count)")
            return nil
        }
        // SwiftData stamps every store in a container with the whole container's schema.
        let types = PersistenceController.legacyModelTypes
            + (container.schema.entitiesByName["CoachPlanRevision"] == nil ? [] : CoachPersistence.modelTypes)
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: types) else {
            noteSlowScan("no model")
            return nil
        }
        do {
            return try autoreleasepool {
                let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
                let store = try coordinator.addPersistentStore(
                    ofType: NSSQLiteStoreType, configurationName: nil, at: history.url,
                    options: [NSReadOnlyPersistentStoreOption: true, NSPersistentHistoryTrackingKey: true])
                defer { try? coordinator.remove(store) }
                let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
                context.persistentStoreCoordinator = coordinator
                return try context.performAndWait {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ExerciseLog")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = columns
                    request.returnsDistinctResults = distinct
                    request.predicate = predicate
                    return try context.fetch(request).compactMap(value)
                }
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            let nsError = error as NSError
            noteSlowScan("domain=\(nsError.domain) code=\(nsError.code)")
            return nil
        }
    }

    private static let slowScanNoted = OSAllocatedUnfairLock(initialState: false)

    /// Badges stay correct without the column query, only later. Say so once per launch; a reason
    /// holds no paths or history.
    private static func noteSlowScan(_ reason: String) {
        guard slowScanNoted.withLock({ noted in defer { noted = true }; return !noted }) else { return }
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.paceandplates", category: "picker-strength")
            .error("Reading strength from full workouts \(reason, privacy: .public)")
    }

    /// One fetched row. Missing numbers and flags read as SwiftData reads them: zero and false.
    private struct StoredSet: LoggedSet, LoggedSession {
        // Keys are built once: a Swift string would be bridged again for every value read.
        static let columns: [NSString] = [
            "exerciseName", "exerciseType", "isCompleted", "reps", "weight", "weightUnit", "loadBasis",
            "durationSeconds", "distance", "distanceUnit", "actualReps", "actualWeight", "actualDurationSeconds",
            "exerciseDefinition.name", "workoutSession.executionStatusRaw", "workoutSession.sourceTemplateID",
            "workoutSession.coachExecutionID", "workoutSession.plannedSessionID", "workoutSession.completionProvenance"
        ]

        let exerciseName: String?
        let isCardio: Bool
        let isCompleted: Bool
        let reps: Int
        let weight: Double
        let weightUnit: String
        let loadBasis: String?
        let durationSeconds: Int?
        let distance: Double?
        let distanceUnit: String?
        let actualReps: Int?
        let actualWeight: Double?
        let actualDurationSeconds: Double?
        let definitionName: String?
        let executionStatusRaw: String
        let sourceTemplateID: UUID?
        let coachExecutionID: UUID?
        let plannedSessionID: UUID?
        let completionProvenance: String?

        /// Reads the values in the order of `columns`.
        init(_ row: NSDictionary) {
            var next = Self.columns.makeIterator()
            func value() -> Any? { next.next().flatMap { row.object(forKey: $0) } }
            func number() -> NSNumber? { value() as? NSNumber }
            exerciseName = value() as? String
            isCardio = value() as? String == "cardio"
            isCompleted = number()?.boolValue ?? false
            reps = number()?.intValue ?? 0
            weight = number()?.doubleValue ?? 0
            weightUnit = value() as? String ?? ""
            loadBasis = value() as? String
            durationSeconds = number()?.intValue
            distance = number()?.doubleValue
            distanceUnit = value() as? String
            actualReps = number()?.intValue
            actualWeight = number()?.doubleValue
            actualDurationSeconds = number()?.doubleValue
            definitionName = value() as? String
            executionStatusRaw = value() as? String ?? ""
            sourceTemplateID = value() as? UUID
            coachExecutionID = value() as? UUID
            plannedSessionID = value() as? UUID
            completionProvenance = value() as? String
        }
    }
}
