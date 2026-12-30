import SwiftUI

struct WatchActiveWorkoutView: View {
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRestTimer.self) private var restTimer
    @Environment(WatchRouter.self) private var router
    @State private var showsFinish = false
    @State private var showsRest = false
    @State private var confirmsDiscard = false
    @State private var exerciseToRemove: WatchExerciseGroup?

    var body: some View {
        // The finish sheet hangs off this container because finishing removes the workout content inside it.
        ZStack {
            if let workout = store.activeWorkout {
                content(workout)
            } else {
                ContentUnavailableView("No Active Workout", systemImage: "dumbbell")
            }
        }
        .navigationTitle("Workout")
        .sheet(isPresented: $showsFinish, onDismiss: {
            // Navigating after the sheet closes avoids removing the screen that is presenting it.
            if store.activeWorkout == nil { router.path = [] }
        }) {
            WatchFinishWorkoutView()
        }
    }

    private func content(_ workout: WatchActiveWorkout) -> some View {
        List {
            Section {
                header(workout)
                if let error = store.storageError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                if restTimer.isRunning || restTimer.didJustFinish { restBanner }
                ForEach(workout.exerciseGroups) { group in
                    exerciseRow(group)
                }
            }
            Section {
                Button { router.path.append(.exercisePicker) } label: {
                    Label("Add Exercise", systemImage: "plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .listItemTint(.accentColor)
                .accessibilityIdentifier("watch.addExercise")
            }
            Section {
                if !workout.sets.isEmpty {
                    Button { showsFinish = true } label: {
                        Label("Finish Workout", systemImage: "checkmark")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .listItemTint(.green)
                    .accessibilityIdentifier("watch.finishWorkout")
                }
                Button("Discard", role: .destructive) { confirmsDiscard = true }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("watch.discardWorkout")
            }
        }
        .sheet(isPresented: $showsRest) { WatchRestTimerView() }
        .confirmationDialog("Discard this workout?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard Workout", role: .destructive) {
                guard store.discardActiveWorkout() else { return }
                if restTimer.isRunning { restTimer.stop() }
                router.path = []
            }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text("Its \(WatchFormat.sets(workout.sets.count)) won’t be saved.")
        }
        .confirmationDialog(
            "Remove exercise?",
            isPresented: Binding(get: { exerciseToRemove != nil }, set: { if !$0 { exerciseToRemove = nil } }),
            titleVisibility: .visible,
            presenting: exerciseToRemove
        ) { group in
            Button("Remove", role: .destructive) { store.removeExercise(order: group.order) }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            Text("\(group.name) and its \(WatchFormat.sets(group.sets.count)) will be removed.")
        }
    }

    private func header(_ workout: WatchActiveWorkout) -> some View {
        Button { router.path.append(.renameWorkout) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(workout.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 4)
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                HStack {
                    WatchElapsedText(startedAt: workout.startedAt).foregroundStyle(.green)
                    Spacer()
                    Text("\(workout.completedSetCount)/\(workout.sets.count) sets").foregroundStyle(.secondary)
                }
                .font(.footnote)
            }
        }
        .accessibilityHint("Renames the workout")
        .accessibilityIdentifier("watch.workoutTitle")
    }

    private var restBanner: some View {
        Button {
            if restTimer.isRunning { showsRest = true } else { restTimer.dismissFinished() }
        } label: {
            HStack {
                Label(restTimer.isRunning ? "Rest" : "Rest Done", systemImage: "timer")
                Spacer()
                WatchRestCountdownText()
            }
            .font(.headline)
            .foregroundStyle(.orange)
        }
        .accessibilityIdentifier("watch.restBanner")
    }

    private func exerciseRow(_ group: WatchExerciseGroup) -> some View {
        NavigationLink(value: WatchRoute.exercise(group.order)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name).font(.headline).lineLimit(2)
                HStack {
                    Label("\(group.completedCount)/\(group.sets.count)",
                          systemImage: group.isFinished ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(group.isFinished ? .green : .secondary)
                        .accessibilityLabel("\(group.completedCount) of \(group.sets.count) sets completed")
                    Spacer(minLength: 4)
                    if let set = group.latestSet {
                        Text(WatchFormat.set(set))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .font(.footnote)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash") { exerciseToRemove = group }.tint(.red)
        }
        .accessibilityIdentifier("watch.exercise.\(group.name)")
    }
}

// MARK: - Finish

private struct WatchFinishWorkoutView: View {
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRestTimer.self) private var restTimer
    @Environment(\.dismiss) private var dismiss
    @State private var endedAt = Date()

    var body: some View {
        ScrollView {
            if let workout = store.activeWorkout {
                let summary = WatchWorkoutPayload(
                    title: workout.title, startedAt: workout.startedAt, endedAt: endedAt, sets: workout.sets
                )
                let unfinished = workout.sets.count - workout.completedSetCount
                VStack(alignment: .leading, spacing: 4) {
                    Text(workout.title).font(.headline)
                    LabeledContent("Duration", value: WatchFormat.duration(summary.durationSeconds))
                    LabeledContent("Exercises", value: "\(summary.uniqueExerciseCount)")
                    LabeledContent("Completed", value: WatchFormat.sets(workout.completedSetCount))
                    LabeledContent("Volume", value: WatchFormat.volume(
                        summary.totalVolume(preferredUnit: store.preferredWeightUnit), unit: store.preferredWeightUnit
                    ))
                    if unfinished > 0 {
                        Text("\(WatchFormat.sets(unfinished)) not checked off. They’ll be saved as not completed.")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if let error = store.storageError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Button {
                        guard store.finishWorkout() != nil else { return }
                        if restTimer.isRunning { restTimer.stop() }
                        dismiss()
                    } label: {
                        Text("Save & Push").font(.headline).foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("watch.saveAndPush")
                }
                .font(.footnote)
            }
        }
        .navigationTitle("Finish")
    }
}

// MARK: - Title

struct WatchWorkoutTitleView: View {
    private static let presets = ["Push", "Pull", "Legs", "Upper", "Lower", "Full Body"]

    @Environment(WatchWorkoutStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        List {
            TextField("Custom Name", text: $title)
                .onSubmit { save(title) }
                .accessibilityIdentifier("watch.title.custom")
            ForEach(Self.presets, id: \.self) { preset in
                Button(preset) { save(preset) }
                    .accessibilityIdentifier("watch.title.\(preset)")
            }
        }
        .navigationTitle("Name")
    }

    private func save(_ title: String) {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.renameActiveWorkout(title)
        dismiss()
    }
}
