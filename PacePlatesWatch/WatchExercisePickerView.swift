import SwiftUI

struct WatchExercisePickerView: View {
    @Environment(WatchWorkoutStore.self) private var store

    var body: some View {
        List {
            if !store.recentExercises.isEmpty {
                Section("Recent") {
                    ForEach(store.recentExercises.prefix(8)) { WatchExerciseRow(exercise: $0) }
                }
            }
            Section("Custom") { WatchCustomExerciseField(muscleGroup: nil) }
            Section("Muscle Group") {
                ForEach(store.muscleGroups, id: \.self) { group in
                    NavigationLink(group, value: WatchRoute.muscleGroup(group))
                        .accessibilityIdentifier("watch.muscleGroup.\(group)")
                }
            }
        }
        .navigationTitle("Add Exercise")
    }
}

struct WatchMuscleGroupView: View {
    let group: String
    @Environment(WatchWorkoutStore.self) private var store

    var body: some View {
        List {
            ForEach(store.exercises(inMuscleGroup: group)) { WatchExerciseRow(exercise: $0) }
            WatchCustomExerciseField(muscleGroup: group)
        }
        .navigationTitle(group)
    }
}

private struct WatchExerciseRow: View {
    let exercise: WatchExerciseSummary
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRouter.self) private var router

    private var isCardio: Bool { exercise.muscleGroup.caseInsensitiveCompare("Cardio") == .orderedSame }

    var body: some View {
        Button {
            router.addExercise(exercise.name, muscleGroup: exercise.muscleGroup, to: store)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name).font(.headline).lineLimit(2)
                let detail = WatchFormat.load(
                    weight: exercise.lastWeight, unit: exercise.weightUnit, reps: exercise.lastReps
                )
                if !isCardio, !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("watch.pick.\(exercise.name)")
    }
}

private struct WatchCustomExerciseField: View {
    let muscleGroup: String?
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRouter.self) private var router
    @State private var name = ""

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        TextField("Custom Exercise", text: $name)
            .onSubmit(add)
            .accessibilityIdentifier("watch.customExercise")
        if !trimmedName.isEmpty {
            Button("Add “\(trimmedName)”", systemImage: "plus", action: add)
                .accessibilityIdentifier("watch.customExercise.add")
        }
    }

    private func add() {
        guard !trimmedName.isEmpty else { return }
        router.addExercise(trimmedName, muscleGroup: muscleGroup, to: store)
    }
}

private extension WatchRouter {
    /// Replaces the picker with the exercise's sets, so Back returns to the workout.
    func addExercise(_ name: String, muscleGroup: String?, to store: WatchWorkoutStore) {
        guard let order = store.addExercise(name: name, muscleGroup: muscleGroup) else { return }
        path = [.activeWorkout, .exercise(order)]
    }
}
