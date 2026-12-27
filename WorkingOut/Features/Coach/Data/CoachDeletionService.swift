import Foundation
import SwiftData

@MainActor
enum CoachDeletionService {
    static func deleteWorkout(_ workout: WorkoutSession, context: ModelContext) throws {
        try PersistenceSave.transaction(context) {
            let id = workout.id
            let copies = try context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == id }))
            guard workout.modelContext === context,
                  copies.contains(where: { $0.persistentModelID == workout.persistentModelID }) else {
                throw CoachRepositoryError.missingRecord
            }
            let inbox = try context.fetch(FetchDescriptor<HealthWorkoutInboxItem>(
                predicate: #Predicate { $0.linkedWorkoutSessionID == id }
            ))
            if copies.count > 1 {
                // UUID-only links cannot distinguish the restored copies. A physical
                // cascade is safe only when no shared references need detaching.
                guard inbox.isEmpty, try context.fetchCount(FetchDescriptor<PlannedSession>(
                    predicate: #Predicate { $0.completedWorkoutSessionID == id }
                )) == 0 else { throw CoachRepositoryError.ambiguousRecord }
                if CoachPersistence.isLocal(context) {
                    guard try context.fetchCount(FetchDescriptor<CoachSessionExecution>(
                        predicate: #Predicate { $0.workoutSessionID == id }
                    )) == 0 else { throw CoachRepositoryError.ambiguousRecord }
                }
            } else {
                try detachActual(workoutID: id, context: context)
                for item in inbox {
                    item.linkedWorkoutSessionID = nil
                    if item.status == .linked { item.status = .pending }
                }
            }
            context.delete(workout)
        }
    }

    static func deleteRun(_ run: RunningSession, context: ModelContext) throws {
        try PersistenceSave.transaction(context) {
            try detachActual(run: run, context: context)
            context.delete(run)
        }
    }

    /// A restored UUID may refer to more than one physical row. Only detach a
    /// link if its reverse evidence points unambiguously at the selected run.
    static func detachActual(workoutID: UUID? = nil, run: RunningSession? = nil, context: ModelContext) throws {
        var copies: [RunningSession] = []
        func selected(_ matches: (RunningSession) -> Bool) throws -> Bool {
            if copies.count == 1 { return true }
            let candidates = copies.filter(matches)
            guard candidates.count == 1 else { throw CoachRepositoryError.ambiguousRecord }
            return candidates.first?.persistentModelID == run?.persistentModelID
        }
        if let run {
            let id = run.id
            copies = try context.fetch(FetchDescriptor<RunningSession>(predicate: #Predicate { $0.id == id }))
            guard copies.contains(where: { $0.persistentModelID == run.persistentModelID }) else { throw CoachRepositoryError.missingRecord }
            for item in try context.fetch(FetchDescriptor<CardioWorkoutInboxItem>()) where item.linkedRunningSessionID == id {
                let healthIDs = CardioWorkoutInboxService.knownHealthUUIDs(for: item)
                guard try selected({ !healthIDs.isDisjoint(with: CardioWorkoutInboxService.knownHealthUUIDs(for: $0)) }) else { continue }
                item.status = .pending
                item.linkedRunningSessionID = nil
                item.suggestedRunningSessionID = nil
            }
            if let source = run.plannedSession, source.completedRun?.persistentModelID == run.persistentModelID {
                source.completedRun = nil
                source.completedRunSessionID = nil
            }
        }
        for row in try context.fetch(FetchDescriptor<PlannedSession>()) {
            if let workoutID, row.completedWorkoutSessionID == workoutID { row.completedWorkoutSessionID = nil; row.completionProvenance = "activity_deleted" }
            if let run, row.completedRunningSessionID == run.id,
               try selected({ $0.canonicalPlannedSessionID == row.id || $0.plannedSessionID == row.id || (row.executionID != nil && row.executionID == $0.coachExecutionID) }) {
                row.completedRunningSessionID = nil
                row.completionProvenance = "activity_deleted"
            }
        }
        guard CoachPersistence.isLocal(context) else { return }
        var removedEvidence = Set<UUID>()
        for execution in try context.fetch(FetchDescriptor<CoachSessionExecution>()) {
            let matchesWorkout = workoutID != nil && execution.workoutSessionID == workoutID
            let matchesRun: Bool
            if let run, execution.runSessionID == run.id {
                matchesRun = try selected {
                    $0.coachExecutionID == execution.id || (execution.plannedSessionID != nil && $0.canonicalPlannedSessionID == execution.plannedSessionID)
                }
            } else {
                matchesRun = false
            }
            guard matchesWorkout || matchesRun else { continue }
            removedEvidence.insert(execution.id)
            if matchesWorkout { execution.workoutSessionID = nil }
            if matchesRun { execution.runSessionID = nil }
            execution.provenance = "activity_deleted"
            execution.snapshotData = nil
            execution.effort = nil; execution.effortScale = nil
            if execution.statusRaw == "in_progress" {
                execution.statusRaw = "canceled"; execution.endedAt = Date()
                if let id = execution.plannedSessionID {
                    let row = try CoachRepository.uniqueOccurrence(id: id, context: context)
                    row.status = "skipped"; row.completionProvenance = "activity_deleted"
                }
            }
        }
        for suggestion in try context.fetch(FetchDescriptor<CoachProgressionSuggestion>()) where suggestion.statusRaw == "pending" {
            let evidence = (try? JSONDecoder().decode([UUID].self, from: suggestion.evidenceIDsData)) ?? []
            if !removedEvidence.isDisjoint(with: evidence) { suggestion.statusRaw = "stale" }
        }
    }

    /// Add to the existing Delete All transaction before its single save.
    static func markAllForDeletion(context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<PlannedSession>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<TrainingPlan>()) { context.delete(row) }
        guard CoachPersistence.isLocal(context) else { return }
        for row in try context.fetch(FetchDescriptor<CoachPlanRevision>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachSessionExecution>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachProgressionSuggestion>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachNutritionTargetPeriod>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachNutritionLog>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachRecoveryCheckIn>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachWaistMeasurement>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachProgressPhoto>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachPhaseReview>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<CoachCalendarMapping>()) { context.delete(row) }
    }

    /// Called only after the model deletion has saved. Preserve the local store
    /// and ownership marker; only app-owned personal assets/staging are removed.
    static func removeAssetsAfterPurge() throws {
        var failure: Error?
        for directory in [CoachPhotoStore.directory, CoachPhotoStore.stagingDirectory, CoachHistoryArchive.restoreDirectory] {
            do {
                if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
            } catch { failure = error }
        }
        do { try CoachWeightRepository.removeAnchorAfterPurge() } catch { failure = error }
        DataBackupService.removeStaleExportFiles()
        if let failure { throw failure }
    }
}
