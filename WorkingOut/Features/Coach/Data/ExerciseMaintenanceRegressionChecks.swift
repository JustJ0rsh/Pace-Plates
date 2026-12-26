#if DEBUG
import Foundation
import SwiftData

@MainActor
enum ExerciseMaintenanceRegressionChecks {
    static func run() throws -> Int {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Catalog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        var count = 0
        func require(_ condition: Bool, _ message: String) throws {
            count += 1
            guard condition else { throw CoachRepositoryError.invalidValue("Exercise maintenance: " + message) }
        }

        let url = root.appendingPathComponent("preferences.json")
        let preferences = ExerciseCatalogPreferencesStore(fileURL: url)
        preferences.setSaved(true, for: "rows")
        let reopened = ExerciseCatalogPreferencesStore(fileURL: url)
        try require(reopened.isSaved(normalizedName: "rows"), "bookmarks reopen after a successful save")
        let valid = try Data(contentsOf: url)
        let future = try JSONEncoder().encode(ExerciseCatalogPreferencesStore.Payload(version: 2))
        for bytes in [future, Data("malformed".utf8)] {
            try bytes.write(to: url)
            reopened.setHidden(true, for: "rows")
            let blocked = ExerciseCatalogPreferencesStore(fileURL: url)
            blocked.setSaved(false, for: "rows")
            try require(try Data(contentsOf: url) == bytes && blocked.errorMessage != nil && !reopened.isHidden(normalizedName: "rows"),
                        "unsupported or unreadable preferences survive edits")
            try valid.write(to: url)
            reopened.reload()
        }

        let schema = PersistenceController.coachSchema
        let configuration = ModelConfiguration(CoachPersistence.configurationName, schema: schema,
            url: root.appendingPathComponent("maintenance.store"), cloudKitDatabase: .none)
        let store = try ModelContainer(for: schema, configurations: [configuration])
        let context = store.mainContext
        let id = UUID()
        let cycling = ExerciseDefinition(id: id, name: "Cycling", muscleGroup: "Cardio")
        let rows = ExerciseDefinition(id: id, name: "Rows", muscleGroup: "Back")
        let duplicate = ExerciseDefinition(id: id, name: "Rows", muscleGroup: "Back", isUserDefined: true)
        let chestRows = ExerciseDefinition(id: id, name: "Rows", muscleGroup: "Chest", isUserDefined: true)
        context.insert(ExerciseDefinition(name: "Flat Bench Press", muscleGroup: "Chest"))
        context.insert(ExerciseDefinition(name: "Incline Bench", muscleGroup: "Chest"))
        context.insert(ExerciseDefinition(name: "Romanian Deadlifts (RDLs)", muscleGroup: "Back"))
        let sample = WorkoutSession(title: "Sample")
        sample.isSampleData = true
        let real = WorkoutSession(id: sample.id, title: "Real")
        context.insert(real)
        context.insert(sample)
        for definition in [cycling, rows, duplicate, chestRows] {
            context.insert(definition)
            let log = ExerciseLog(exerciseName: definition.name)
            log.exerciseDefinition = definition
            log.workoutSession = definition === duplicate ? sample : real
            context.insert(log)
        }
        try context.save()
        let maintenance = ModelContext(store)
        maintenance.autosaveEnabled = false
        try require(try PersistenceController.deduplicateExerciseDefinitions(in: maintenance) == 1,
                    "one duplicate physical definition removed")
        try PersistenceController.unifySynonymousExerciseDefinitions(in: maintenance)
        try maintenance.save()
        let checkedContext = ModelContext(store)
        let definitions = try checkedContext.fetch(FetchDescriptor<ExerciseDefinition>())
        try require(definitions.map { $0.muscleGroup + "/" + $0.name }.sorted() == [
            "Back/Barbell Rows", "Back/Romanian Deadlifts", "Cardio/Cycling",
            "Chest/Bench Press", "Chest/Incline Bench Press", "Chest/Rows"
        ], "apply all four launch renames only in the matching muscle group")
        let checked = try checkedContext.fetch(FetchDescriptor<ExerciseLog>())
        try require(checked.filter { $0.exerciseDefinition?.name == "Barbell Rows" }.count == 2
                    && checked.filter { $0.exerciseDefinition?.name == "Cycling" }.count == 1
                    && checked.filter { $0.exerciseDefinition?.name == "Rows"
                        && $0.exerciseDefinition?.muscleGroup == "Chest" && $0.exerciseName == "Rows" }.count == 1,
                    "only logs linked to the physical source rows move")

        let suite = "ExerciseMaintenance-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        defer { defaults.removePersistentDomain(forName: suite) }
        try DebugDataGenerator.removeSampleData(context: context, defaults: defaults)
        let remainingContext = ModelContext(store)
        let remaining = try remainingContext.fetch(FetchDescriptor<ExerciseLog>())
        try require(remaining.count == 3 && remaining.allSatisfy { $0.workoutSession?.title == "Real" },
                    "sample cleanup retains real sessions and sets with colliding UUIDs")

        let legacy = """
        {"formatVersion":1,"exportedAt":0,"exerciseDefinitions":[{"id":"\(UUID())","name":"Bench Press","muscleGroup":"Chest","isUserDefined":false}],
         "workoutSessions":[],"exerciseLogs":[{"id":"\(UUID())","exerciseName":"Bench Press","reps":8,"setNumber":1,"weight":100,"weightUnit":"lbs"}],
         "runningSessions":[],"weightEntries":[]}
        """
        let file = try JSONDecoder().decode(BackupFile.self, from: Data(legacy.utf8))
        try DataBackupService.restore(file, context: ModelContext(store))
        let restoredContext = ModelContext(store)
        let restored = try restoredContext.fetch(FetchDescriptor<ExerciseLog>())
        try require(restored.first { $0.exerciseName == "Bench Press" }?.exerciseDefinition?.muscleGroup == "Chest",
                    "a legacy set without a definition ID still links by normalized name and group")
        return count
    }
}
#endif
