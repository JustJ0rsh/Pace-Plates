import CoreData
import Foundation
import OSLog
import SQLite3
import SwiftData

// No Game Center preparation or submission can run in this host fixture.
@MainActor final class GameCenterService {
    static let shared = GameCenterService()
    let isCommunityAccessEnabled = false
    func performWithCommunityConsent<Value>(prepare: (@escaping (Value) -> Void) -> Void,
                                           submit: @escaping (Value) -> Void) {}
}

@main
struct WorkoutStatisticsChecks {
    @MainActor static func main() async throws {
        var count = try WorkoutStatisticsRegressionChecks.run()
        count += try await WorkoutStatisticsRegressionChecks.runHomeRefresh()
        count += try WorkoutHistorySearchRegressionChecks.run()
        count += try await pickerChecks()
        count += try await pickerStoreChecks()
        count += try ExerciseArtChecks.run()
        count += try PlanRunChecks.run()
        print("Workout statistics: \(count) checks passed")
    }

    @MainActor private static func pickerChecks() async throws -> Int {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
                                           configurations: configuration)
        let context = container.mainContext
        let session = WorkoutSession()
        context.insert(session)
        let log = ExerciseLog(reps: 8, weight: 135, weightUnit: "lbs", exerciseName: "Bench Press")
        log.workoutSession = session
        context.insert(log)
        try context.save()

        // The child cannot start on this actor until after cancellation.
        let cancelled = Task { @MainActor in
            try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw WorkoutStatisticsRegressionChecks.Failure.failed("cancelled picker returned a result")
        } catch is CancellationError {}

        let initial = try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        guard let pounds = initial.badges(for: "bench press", preferredUnit: "lb", requiresExternalLoad: false),
              pounds.estimate.visible == "171 lbs", pounds.maximum.visible == "135 lbs" else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("picker did not read the saved set")
        }
        guard initial.badges(for: "bench press", preferredUnit: "kg", requiresExternalLoad: false) == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("pounds displayed while waiting for kilograms")
        }
        guard initial.badges(for: "bench press", preferredUnit: "lbs", requiresExternalLoad: true) == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("bodyweight badge without an explicit load")
        }
        let metric = try await ExerciseCatalogStrength.load(in: container, targetUnit: "kilograms")
        let kg = UnitConverter.weight(135, from: "lbs", to: "kg")
        guard let kilos = metric.badges(for: "bench press", preferredUnit: "kg", requiresExternalLoad: false),
              kilos.estimate.visible == "78 kg", kilos.maximum.visible == "\(WorkoutSetInput.weightLabel(kg)) kg",
              kilos.estimate.spoken == Measurement(value: 78, unit: UnitMass.kilograms)
                .formatted(.measurement(width: .wide, usage: .asProvided)),
              pounds.maximum.spoken == Measurement(value: 135, unit: UnitMass.pounds)
                .formatted(.measurement(width: .wide, usage: .asProvided)) else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("badge amounts or spoken units did not convert")
        }
        log.weight = 155
        try context.save()
        let edited = try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        guard session.exerciseLogs?.count == 1, edited.summaries["bench press"]?.estimatedOneRepMax.rounded() == 196 else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("fresh picker scan missed an in-place edit")
        }
        // Reading a set's parent back during the scan would keep the whole history alive after it.
        weak var scanned: ExerciseLog?
        try autoreleasepool {
            let scan = ModelContext(container)
            let sessions = try scan.fetch(FetchDescriptor<WorkoutSession>())
            guard sessions.flatMap({ WorkoutStatistics.confirmedStrengthSets(in: $0) }).count == 1 else {
                throw WorkoutStatisticsRegressionChecks.Failure.failed("scan fixture lost its set")
            }
            scanned = sessions.first?.exerciseLogs?.first
            guard scanned != nil else {
                throw WorkoutStatisticsRegressionChecks.Failure.failed("scan fixture has no live set")
            }
        }
        guard scanned == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("strength scan kept its sets in memory")
        }
        return 7
    }

    /// Two stores in one container, as CloudSyncRestoration.makeContainer opens them.
    private static func openHistory(_ url: URL) throws -> ModelContainer {
        let coach = url.deletingLastPathComponent().appendingPathComponent("coach-" + url.lastPathComponent)
        return try ModelContainer(for: Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes), configurations: [
            ModelConfiguration(schema: Schema(PersistenceController.legacyModelTypes), url: url, cloudKitDatabase: .none),
            ModelConfiguration(CoachPersistence.configurationName, schema: Schema(CoachPersistence.modelTypes), url: coach, cloudKitDatabase: .none)
        ])
    }

    private static func bestWeight(_ name: String, in container: ModelContainer) async throws -> Double? {
        try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs").summaries[name]?.maxWeight
    }

    /// The picker's column query uses its own read-only connection to a store that is open and syncing.
    @MainActor private static func pickerStoreChecks() async throws -> Int {
        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw WorkoutStatisticsRegressionChecks.Failure.failed(message) }
            count += 1
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PickerStore-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("default.store")

        // A store from an older app version, before Coach columns, is migrated when it opens.
        guard let current = NSManagedObjectModel.makeManagedObjectModel(for: PersistenceController.legacyModelTypes),
              let old = current.copy() as? NSManagedObjectModel, let oldLog = old.entitiesByName["ExerciseLog"],
              let oldSession = old.entitiesByName["WorkoutSession"] else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("no model for the older store")
        }
        let added: Set = ["loadBasis", "actualReps", "actualWeight", "actualDurationSeconds", "executionStatusRaw",
                          "completionProvenance", "coachExecutionID", "plannedSessionID"]
        for entity in [oldLog, oldSession] { entity.properties.removeAll { added.contains($0.name) } }
        do {
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: old)
            let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                                                           options: [NSPersistentHistoryTrackingKey: true])
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = coordinator
            try context.performAndWait {
                let session = NSManagedObject(entity: oldSession, insertInto: context)
                let log = NSManagedObject(entity: oldLog, insertInto: context)
                log.setValuesForKeys(["exerciseName": "Old Press", "reps": 1, "weight": 95.0, "workoutSession": session])
                try context.save()
            }
            try coordinator.remove(store)
        }
        let container = try openHistory(url)
        try check(try ExerciseCatalogStrength.storedSets(in: container)?.map(\.weight) == [95],
                  "a migrated store is read by column")
        try check(try ExerciseCatalogStrength.modelSets(in: container).map(\.weight) == [95], "a migrated store keeps its sets")

        let context = container.mainContext
        let session = WorkoutSession()
        context.insert(session)
        let swaps = (0..<40).map { _ in ExerciseLog(reps: 1, weight: 1, weightUnit: "lbs", exerciseName: "Swap Press") }
        for log in swaps { context.insert(log); log.workoutSession = session }
        try context.save()
        try check(try await bestWeight("swap press", in: container) == 1, "a save made just before the scan is read")

        // Scans leave the database, its WAL and the sync history exactly as they were.
        var raw: OpaquePointer?
        guard sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("fixture store did not open")
        }
        defer { sqlite3_close(raw) }
        func files() throws -> [Data] {
            try ["", "-wal"].map { try Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
        }
        func transactions() throws -> Int {
            let reader = ModelContext(container)
            return try reader.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count
        }
        let before = (try files(), try transactions())
        try check(before.0[1].count > 0 && before.1 > 0, "the fixture has a WAL and sync history")
        for _ in 0..<20 { _ = try ExerciseCatalogStrength.storedSets(in: container) }
        try check(try files() == before.0, "scans do not write or checkpoint the store")
        try check(try transactions() == before.1, "scans do not add or remove sync history")

        // An open write neither delays a scan nor shows through it.
        try check(sqlite3_exec(raw, "BEGIN EXCLUSIVE; UPDATE ZEXERCISELOG SET ZWEIGHT = 900", nil, nil, nil) == SQLITE_OK,
                  "fixture write lock")
        let duringWrite = try ExerciseCatalogStrength.storedSets(in: container)
        sqlite3_exec(raw, "ROLLBACK", nil, nil, nil)
        try check(duringWrite.map { Set($0.map(\.weight)) } == [1, 95], "a scan during a write reads the last saved sets")

        // Each save changes all 40 sets together, as an import does. No scan may see part of one.
        // The last save waits for the first scan, so the two overlap on a busy machine too.
        let scanned = OSAllocatedUnfairLock(initialState: false)
        let writer = Task.detached {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let logs = try context.fetch(FetchDescriptor<ExerciseLog>()).filter { $0.exerciseName == "Swap Press" }
            for step in 2...150 {
                while step == 150, !scanned.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
                for log in logs { log.weight = Double(step) }
                try context.save()
            }
        }
        let scans = Task.detached {
            var latest = 0.0, scans = 0
            while latest < 150 {
                defer { scanned.withLock { $0 = true } }
                guard let sets = try ExerciseCatalogStrength.storedSets(in: container)?.filter({ $0.normalizedExerciseName == "swap press" }),
                      sets.count == 1, sets[0].weight >= latest else { return -1 }
                latest = sets[0].weight
                scans += 1
            }
            return scans
        }
        do { try await writer.value } catch { scans.cancel(); throw error }
        try check(try await scans.value > 1, "scans during 149 saves always see one whole save")

        // A restore puts another store at the same path and opens a new container.
        let restored = directory.appendingPathComponent("restored.store")
        do {
            let other = try openHistory(restored)
            let session = WorkoutSession(), log = ExerciseLog(reps: 1, weight: 210, weightUnit: "lbs", exerciseName: "Restored Press")
            other.mainContext.insert(session)
            other.mainContext.insert(log)
            log.workoutSession = session
            try other.mainContext.save()
            try check(try await bestWeight("restored press", in: other) == 210, "another store gives its own badges")
            try check(try await bestWeight("swap press", in: other) == nil, "another store shows nothing from the first")
        }
        for suffix in ["", "-wal", "-shm"] {
            let target = URL(fileURLWithPath: url.path + suffix), source = URL(fileURLWithPath: restored.path + suffix)
            try? FileManager.default.moveItem(at: target, to: directory.appendingPathComponent("replaced.store" + suffix))
            if FileManager.default.fileExists(atPath: source.path) { try FileManager.default.copyItem(at: source, to: target) }
        }
        let reopened = try openHistory(url)
        try check(try await bestWeight("restored press", in: reopened) == 210, "a store replaced at the same path is read")
        try check(try await bestWeight("swap press", in: reopened) == nil, "the replaced store is no longer read")

        // Models outside the app's list cannot be read by column. Badges stay right and it is logged once.
        let started = Date()
        let partial = Schema([WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self])
        let unknown = try ModelContainer(for: partial, configurations: [
            ModelConfiguration(schema: partial, url: directory.appendingPathComponent("unknown.store"), cloudKitDatabase: .none)])
        let unknownSession = WorkoutSession(), unknownLog = ExerciseLog(reps: 1, weight: 45, weightUnit: "lbs", exerciseName: "Unknown Press")
        unknown.mainContext.insert(unknownSession)
        unknown.mainContext.insert(unknownLog)
        unknownLog.workoutSession = unknownSession
        try unknown.mainContext.save()
        try check(try ExerciseCatalogStrength.storedSets(in: unknown) == nil, "an unknown schema is not read by column")
        for _ in 0..<3 { try check(try await bestWeight("unknown press", in: unknown) == 45, "the slow scan still gives the badge") }
        let log = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try log.getEntries(at: log.position(date: started)).compactMap { $0 as? OSLogEntryLog }
            .filter { $0.category == "picker-strength" }.map(\.composedMessage)
        try check(entries.count == 1 && !entries[0].contains("/") && !entries[0].contains("Press"),
                  "the slow scan is logged once, without paths or history")
        return count
    }
}
