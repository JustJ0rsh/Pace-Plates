import SwiftUI
import SwiftData

/// Workout entry point for the shared `ExerciseCatalogSheet`.
/// - Single tap: adds one placeholder set and reports it through `onAdd` so the caller opens
///   `EditExerciseLogView` for it.
/// - Multi-select ("Add (n)"): adds one placeholder set per picked exercise directly, without
///   opening the set editor.
struct AddExerciseView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage("weightUnit") private var preferredWeightUnit = "lbs"

    let workoutSession: WorkoutSession
    let onAdd: ((ExerciseLog) -> Void)?

    init(workoutSession: WorkoutSession, onAdd: ((ExerciseLog) -> Void)? = nil) {
        self.workoutSession = workoutSession
        self.onAdd = onAdd
    }

    var body: some View {
        ExerciseCatalogSheet(
            mode: .single,
            context: .workout,
            allowsMultiSelectToggle: true,
            estimateRefreshKey: workoutSession.exerciseLogs?.count ?? 0
        ) { selections, mode in
            addToWorkout(selections, mode: mode)
        }
    }

    // MARK: - Workout log creation (single atomic commit with scoped rollback)

    private func addToWorkout(
        _ selections: [ExerciseCatalogSelection],
        mode: ExerciseCatalogSheet.Mode
    ) -> ExerciseCatalogCommitOutcome {
        guard !selections.isEmpty else { return .committed }

        // Re-resolve each pure-value selection in this context (includes the sheet's pending inserts).
        let definitions = (try? modelContext.fetch(FetchDescriptor<ExerciseDefinition>())) ?? []
        var resolved: [ExerciseDefinition] = []
        for selection in selections {
            let match = selection.definitionID.flatMap { id in definitions.first { $0.id == id } }
                ?? ExerciseCatalogResolver.existingDefinition(named: selection.name, in: definitions)
            guard let match else {
                return .failed("Couldn't find \"\(selection.name)\" in your exercise library. Nothing was added.")
            }
            resolved.append(match)
        }

        let bodyWeight = latestBodyWeight(preferredUnit: preferredWeightUnit)
        var created: [ExerciseLog] = []
        for (selection, exercise) in zip(selections, resolved) {
            let allLogs = workoutSession.exerciseLogs ?? []
            let nextSetNumber = (allLogs
                .filter { ($0.exerciseName ?? "") == exercise.name }
                .map(\.setNumber)
                .max() ?? 0) + 1

            let exerciseOrder: Int
            if let existingLog = allLogs.first(where: { ($0.exerciseName ?? "") == exercise.name }) {
                exerciseOrder = existingLog.exerciseOrder
            } else {
                exerciseOrder = (allLogs.map(\.exerciseOrder).max() ?? -1) + 1
            }

            // The selection carries the display group (catalog group for legacy "Other" rows) and
            // the resolved equipment including this device's equipment tag.
            let isCardio = selection.muscleGroup.caseInsensitiveCompare("Cardio") == .orderedSame
            var defaultWeight: Double = 0
            if ExerciseCatalogMetadata.usesBodyweightPrefill(
                name: exercise.name,
                muscleGroup: selection.muscleGroup,
                equipmentOverride: selection.equipment
            ), let bodyWeight {
                defaultWeight = bodyWeight
            }

            let log = ExerciseLog(
                reps: 0,
                weight: defaultWeight,
                weightUnit: preferredWeightUnit,
                setNumber: nextSetNumber,
                exerciseName: exercise.name,
                exerciseOrder: exerciseOrder,
                exerciseType: isCardio ? "cardio" : "strength"
            )
            log.exerciseDefinition = exercise
            log.workoutSession = workoutSession
            if var arr = workoutSession.exerciseLogs {
                arr.append(log)
                workoutSession.exerciseLogs = arr
            } else {
                workoutSession.exerciseLogs = [log]
            }
            created.append(log)
        }

        var failureMessage = "Couldn’t save your changes. Please try again."
        let saved = PersistenceSave.commit(modelContext, action: "add exercise to workout") { message in
            failureMessage = message
        }

        guard saved else {
            // Roll back only this picker's pending insertions without disturbing unrelated session edits.
            let createdIDs = Set(created.map(\.id))
            if var arr = workoutSession.exerciseLogs {
                arr.removeAll { createdIDs.contains($0.id) }
                workoutSession.exerciseLogs = arr
            }
            for log in created {
                log.workoutSession = nil
                modelContext.delete(log)
            }
            return .failed(failureMessage)
        }

        // Only a single quick-add opens the set editor; a multi-select batch is added directly.
        if mode == .single, created.count == 1, let log = created.first {
            onAdd?(log)
        }
        return .committed
    }

    private func latestBodyWeight(preferredUnit: String) -> Double? {
        var fd = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        fd.fetchLimit = 1
        if let entry = try? modelContext.fetch(fd).first {
            return UnitConverter.weight(entry.weight, from: entry.weightUnit, to: preferredUnit)
        }
        return nil
    }
}
