import SwiftData

enum ExerciseLibrary {
    static func populateInitialExercises(context: ModelContext) throws {
        let existing = try context.fetch(FetchDescriptor<ExerciseDefinition>())
        var seen = Set(existing.map { WorkoutStatistics.normalizeExerciseName($0.name) })
        var addedCount = 0
        for entry in ExerciseCatalogMetadata.entries where !entry.isOnDemandCatalogEntry {
            guard seen.insert(entry.normalizedName).inserted else { continue }
            context.insert(ExerciseDefinition(name: entry.name, muscleGroup: entry.muscleGroup, isUserDefined: false))
            addedCount += 1
        }
        if addedCount > 0 {
            print("✅ Added \(addedCount) new exercises to library")
        }
    }
}
