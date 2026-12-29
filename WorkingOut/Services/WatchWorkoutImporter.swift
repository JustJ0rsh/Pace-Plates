import Foundation
import SwiftData

@MainActor
enum WatchWorkoutImporter {
    enum ImportResult: Equatable, Sendable {
        case imported(UUID)
        case duplicate(UUID)
        case skippedEmpty(UUID)
    }

    static func importWorkout(
        _ rawPayload: WatchWorkoutPayload,
        into context: ModelContext,
        fallbackUnit: String = "lbs"
    ) throws -> ImportResult {
        let payload = rawPayload.sanitized(fallbackUnit: fallbackUnit)
        let targetID = payload.id

        let existing = try context.fetch(
            FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == targetID })
        )
        if !existing.isEmpty {
            return .duplicate(targetID)
        }

        guard !payload.sets.isEmpty else {
            return .skippedEmpty(targetID)
        }

        let catalogByNormalized = Dictionary(
            ExerciseCatalogMetadata.entries.map { ($0.normalizedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        try PersistenceSave.transaction(context) {
            let session = WorkoutSession(
                id: payload.id,
                date: payload.startedAt,
                notes: payload.notes,
                title: payload.title,
                shouldSaveAsTemplate: false,
                sourceTemplateID: payload.sourceTemplateID,
                executionStatus: .completed
            )
            session.endedAt = payload.endedAt
            session.completionProvenance = WatchSyncSchema.watchProvenance
            context.insert(session)

            var definitionsByKey: [String: ExerciseDefinition] = [:]
            var createdLogs: [ExerciseLog] = []
            createdLogs.reserveCapacity(payload.sets.count)

            for set in payload.sets {
                let normalized = WorkoutStatistics.normalizeExerciseName(set.exerciseName)
                let definition: ExerciseDefinition
                if let cached = definitionsByKey[normalized] {
                    definition = cached
                } else {
                    let catalogEntry = catalogByNormalized[normalized]
                    let muscleGroup = catalogEntry?.muscleGroup ?? set.muscleGroup ?? "Other"
                    let isUserDefined = catalogEntry == nil
                    let resolved = ExerciseCatalogResolver.findOrCreate(
                        name: catalogEntry?.name ?? set.exerciseName,
                        muscleGroup: muscleGroup,
                        isUserDefined: isUserDefined,
                        in: context
                    )
                    definitionsByKey[normalized] = resolved.definition
                    definition = resolved.definition
                }

                let log = ExerciseLog(
                    id: set.id,
                    reps: set.reps,
                    weight: set.weight,
                    weightUnit: set.weightUnit,
                    setNumber: set.setNumber,
                    exerciseName: definition.name,
                    exerciseOrder: set.exerciseOrder,
                    exerciseType: set.exerciseType,
                    durationSeconds: set.durationSeconds,
                    notes: set.notes,
                    isCompleted: set.isCompleted
                )
                log.isIsolated = set.isIsolated
                log.exerciseDefinition = definition
                log.workoutSession = session
                context.insert(log)
                createdLogs.append(log)
            }
            session.exerciseLogs = createdLogs
        }

        StreakService.refreshAndReport(using: context)
        return .imported(targetID)
    }

    /// Builds a compact context snapshot for the Watch app (kept safely under WCSession's 65KB applicationContext limit).
    static func buildCompanionContext(
        context: ModelContext,
        preferredWeightUnit: String,
        maxTemplates: Int = 20,
        maxRecentExercises: Int = 35,
        maxCatalogExercises: Int = 250,
        maxEncodedBytes: Int = 56_000
    ) -> WatchCompanionContext {
        let unit = WatchSetPayload.normalizedUnit(preferredWeightUnit)
        let catalogByNormalized = Dictionary(
            ExerciseCatalogMetadata.entries.map { ($0.normalizedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // 1. Recent exercises with last-known weight/reps from workout history.
        // Uses WorkoutStatistics.confirmedLogs so manual iPhone sets (which start with isCompleted == false) are included.
        var recentByKey: [String: WatchExerciseSummary] = [:]
        var recentOrder: [String] = []
        var recentDescriptor = FetchDescriptor<WorkoutSession>(
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        recentDescriptor.fetchLimit = 60
        if let sessions = try? context.fetch(recentDescriptor) {
            for session in sessions {
                guard !session.isSampleData else { continue }
                let logs = WorkoutStatistics.confirmedLogs(in: session).sorted {
                    if $0.exerciseOrder != $1.exerciseOrder { return $0.exerciseOrder < $1.exerciseOrder }
                    return $0.setNumber > $1.setNumber
                }
                for log in logs {
                    let rawName = (log.exerciseDefinition?.name ?? log.exerciseName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawName.isEmpty else { continue }
                    let key = WorkoutStatistics.normalizeExerciseName(rawName)
                    guard !key.isEmpty, recentByKey[key] == nil else { continue }

                    let muscleGroup = catalogByNormalized[key]?.muscleGroup
                        ?? log.exerciseDefinition?.muscleGroup
                        ?? "Other"
                    let recordedWeight = log.actualWeight ?? log.weight
                    let recordedReps = log.actualReps ?? log.reps
                    let weight: Double? = (recordedWeight.isFinite && recordedWeight >= 0) ? recordedWeight : nil
                    let reps: Int? = recordedReps > 0 ? recordedReps : nil
                    recentByKey[key] = WatchExerciseSummary(
                        name: rawName,
                        muscleGroup: muscleGroup,
                        lastWeight: weight,
                        lastReps: reps,
                        isIsolated: log.isIsolated,
                        weightUnit: WatchSetPayload.normalizedUnit(log.weightUnit, fallback: unit)
                    )
                    recentOrder.append(key)
                    if recentOrder.count >= maxRecentExercises { break }
                }
                if recentOrder.count >= maxRecentExercises { break }
            }
        }
        let recentExercises = recentOrder.compactMap { recentByKey[$0] }

        // 2. Templates: user-created templates first, then built-ins
        var templates: [WatchTemplateSummary] = []
        if let allTemplates = try? context.fetch(FetchDescriptor<WorkoutTemplate>(
            sortBy: [SortDescriptor(\.createdDate, order: .reverse)]
        )) {
            let sorted = allTemplates.sorted { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn { return !lhs.isBuiltIn }
                return lhs.createdDate > rhs.createdDate
            }
            for template in sorted {
                let rawExercises = (template.exercises ?? []).sorted { $0.order < $1.order }
                guard !rawExercises.isEmpty else { continue }
                let mapped: [WatchTemplateExerciseSummary] = rawExercises.enumerated().map { idx, item in
                    let key = WorkoutStatistics.normalizeExerciseName(item.name)
                    let muscle = catalogByNormalized[key]?.muscleGroup ?? "Other"
                    let recent = recentByKey[key]
                    let weight: Double?
                    let exerciseUnit: String
                    if let suggested = item.suggestedWeight, suggested.isFinite, suggested >= 0 {
                        weight = suggested
                        exerciseUnit = WatchSetPayload.normalizedUnit(item.weightUnit, fallback: unit)
                    } else if let recentWeight = recent?.lastWeight {
                        weight = recentWeight
                        exerciseUnit = WatchSetPayload.normalizedUnit(recent?.weightUnit ?? unit, fallback: unit)
                    } else {
                        weight = nil
                        exerciseUnit = WatchSetPayload.normalizedUnit(item.weightUnit, fallback: unit)
                    }
                    return WatchTemplateExerciseSummary(
                        id: item.id,
                        name: item.name,
                        muscleGroup: muscle,
                        order: idx,
                        sets: max(1, item.sets),
                        reps: max(1, item.reps),
                        suggestedWeight: weight,
                        usesRecentWeight: item.suggestedWeight == nil ? true : nil,
                        weightUnit: exerciseUnit
                    )
                }
                templates.append(WatchTemplateSummary(
                    id: template.id,
                    title: template.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Workout" : template.title,
                    isBuiltIn: template.isBuiltIn,
                    exercises: mapped
                ))
                if templates.count >= maxTemplates { break }
            }
        }

        // 3. Catalog exercises: bundled primary catalog first (ensuring Core/Cardio/Forearms are never evicted),
        // followed by user-defined custom exercises up to maxCatalogExercises.
        var seenCatalog = Set<String>()
        var catalogExercises: [WatchExerciseSummary] = []
        for entry in ExerciseCatalogMetadata.entries where !entry.isOnDemandCatalogEntry {
            guard seenCatalog.insert(entry.normalizedName).inserted else { continue }
            let recent = recentByKey[entry.normalizedName]
            catalogExercises.append(WatchExerciseSummary(
                name: entry.name,
                muscleGroup: entry.muscleGroup,
                lastWeight: recent?.lastWeight,
                lastReps: recent?.lastReps,
                weightUnit: recent?.weightUnit ?? unit
            ))
            if catalogExercises.count >= maxCatalogExercises { break }
        }
        if catalogExercises.count < maxCatalogExercises,
           let definitions = try? context.fetch(FetchDescriptor<ExerciseDefinition>()) {
            let userDefs = definitions
                .filter(\.isUserDefined)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            for def in userDefs {
                let key = WorkoutStatistics.normalizeExerciseName(def.name)
                guard !key.isEmpty, seenCatalog.insert(key).inserted else { continue }
                let recent = recentByKey[key]
                catalogExercises.append(WatchExerciseSummary(
                    name: def.name,
                    muscleGroup: def.muscleGroup.isEmpty ? "Other" : def.muscleGroup,
                    lastWeight: recent?.lastWeight,
                    lastReps: recent?.lastReps,
                    weightUnit: recent?.weightUnit ?? unit
                ))
                if catalogExercises.count >= maxCatalogExercises { break }
            }
        }

        var snapshot = WatchCompanionContext(
            preferredWeightUnit: unit, templates: templates,
            recentExercises: recentExercises, catalogExercises: catalogExercises
        )
        // Budget the whole property list, including the envelope. Never send a partial template.
        func fits(_ candidate: WatchCompanionContext) -> Bool {
            guard let wire = try? WatchWireCodec.encode(candidate, kind: .companionContext),
                  let data = try? PropertyListSerialization.data(fromPropertyList: wire, format: .binary, options: 0)
            else { return false }
            return data.count <= maxEncodedBytes
        }
        if fits(snapshot) { return snapshot }

        // Keep the bundled catalog ahead of custom entries. The Watch has a local fallback.
        snapshot.templates = []
        let primaryCount = ExerciseCatalogMetadata.entries.filter { !$0.isOnDemandCatalogEntry }.count
        snapshot.catalogExercises = Array(catalogExercises.prefix(primaryCount))
        while !fits(snapshot), !snapshot.recentExercises.isEmpty {
            snapshot.recentExercises.removeLast()
        }
        if !fits(snapshot) { snapshot.catalogExercises = [] }
        // Already sorted user-first, newest-first. Skip a giant entry without evicting smaller ones.
        for template in templates {
            snapshot.templates.append(template)
            if !fits(snapshot) { snapshot.templates.removeLast() }
        }
        return snapshot
    }
}
