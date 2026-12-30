import SwiftUI
import WatchKit

struct WatchHistoryView: View {
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchSessionClient.self) private var client

    var body: some View {
        List {
            if store.pendingSyncCount > 0 {
                Section {
                    WatchPushButton()
                } footer: {
                    if let message = client.lastPushMessage { Text(message) }
                }
            }
            Section("Workouts") {
                if store.completedWorkouts.isEmpty {
                    Text("Finished workouts appear here.").foregroundStyle(.secondary)
                }
                ForEach(store.completedWorkouts) { workout in
                    NavigationLink(value: WatchRoute.historyDetail(workout.id)) { row(workout) }
                }
            }
            Section {
                WatchConnectionLabel()
                Button {
                    WatchHaptics.play(.click)
                    client.requestCompanionContext()
                } label: {
                    Label(client.isRequestingContext ? "Refreshing…" : "Refresh Templates from iPhone",
                          systemImage: "arrow.clockwise")
                }
                .disabled(!client.isReachable || client.isRequestingContext)
                .accessibilityIdentifier("watch.refreshTemplates")
            } footer: {
                if let date = client.lastContextSyncDate {
                    Text("Templates updated \(date.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("Using starter templates until iPhone connects.")
                }
            }
        }
        .navigationTitle("History")
    }

    private func row(_ workout: WatchStoredWorkout) -> some View {
        let volume = workout.payload.totalVolume(preferredUnit: store.preferredWeightUnit)
        return VStack(alignment: .leading, spacing: 2) {
            Text(workout.payload.title).font(.headline).lineLimit(2)
            Text(workout.payload.startedAt, format: .dateTime.month().day().hour().minute())
            Text("\(WatchFormat.sets(workout.payload.completedSetCount)) · "
                 + WatchFormat.volume(volume, unit: store.preferredWeightUnit))
            WatchSyncStatusLabel(status: workout.syncStatus)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

struct WatchHistoryDetailView: View {
    let workoutID: UUID

    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchSessionClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false

    var body: some View {
        if let workout = store.completedWorkouts.first(where: { $0.id == workoutID }) {
            content(workout)
        }
    }

    private func content(_ workout: WatchStoredWorkout) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workout.payload.title).font(.headline)
                    Text(workout.payload.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                    Text(WatchFormat.duration(workout.payload.durationSeconds)).foregroundStyle(.secondary)
                    WatchSyncStatusLabel(status: workout.syncStatus)
                    if case .failed(let reason) = workout.syncStatus {
                        Text(reason).foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                if !workout.isSynced {
                    Button("Push to iPhone", systemImage: "arrow.up.circle.fill") {
                        WatchHaptics.play(.click)
                        client.pushWorkout(workout.payload)
                    }
                    .disabled(workout.syncStatus == .syncing)
                    .accessibilityIdentifier("watch.pushWorkout")
                }
            } footer: {
                if !workout.isSynced, let message = client.lastPushMessage { Text(message) }
            }
            ForEach(WatchExerciseGroup.groups(from: workout.payload.sets)) { group in
                Section(group.name) {
                    ForEach(group.sets) { set in
                        HStack {
                            Image(systemName: set.isCompleted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(set.isCompleted ? .green : .secondary)
                                .accessibilityLabel(set.isCompleted ? "Completed" : "Not completed")
                            Text(WatchFormat.set(set) + (set.isIsolated ? " per side" : ""))
                        }
                    }
                }
            }
            Section {
                Button("Delete from Watch", role: .destructive) { confirmsDelete = true }
                    .accessibilityIdentifier("watch.deleteWorkout")
                if let error = store.storageError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Details")
        .confirmationDialog("Delete this workout?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard store.deleteCompletedWorkout(id: workoutID) else { return }
                client.cancelQueuedTransfers(for: [workoutID])
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(workout.isSynced
                 ? "It stays on your iPhone."
                 : "It hasn’t been confirmed on your iPhone, so deleting it may lose it for good.")
        }
    }
}
