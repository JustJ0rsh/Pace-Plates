import SwiftUI

enum WatchRoute: Hashable {
    case activeWorkout
    case renameWorkout
    case exercisePicker
    case muscleGroup(String)
    case exercise(Int)
    case setEditor(UUID)
    case templates
    case history
    case historyDetail(UUID)
}

@MainActor
@Observable
final class WatchRouter {
    var path: [WatchRoute] = []
}

struct WatchHomeView: View {
    private enum StartRequest {
        case quick
        case template(WatchTemplateSummary)
    }

    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchSessionClient.self) private var client
    @State private var router = WatchRouter()
    @State private var blockedStart: StartRequest?

    var body: some View {
        NavigationStack(path: $router.path) {
            List {
                workoutSection
                templatesSection
                syncSection
            }
            .navigationTitle("Pace & Plates")
            .navigationDestination(for: WatchRoute.self, destination: destination)
        }
        .confirmationDialog(
            "Workout in progress",
            isPresented: Binding(get: { blockedStart != nil }, set: { if !$0 { blockedStart = nil } }),
            titleVisibility: .visible,
            presenting: blockedStart
        ) { request in
            Button("Resume Workout") { router.path = [.activeWorkout] }
            Button("Discard and Start New", role: .destructive) { start(request) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Starting a new workout discards the sets in your current one.")
        }
        .environment(router)
    }

    @ViewBuilder
    private var workoutSection: some View {
        Section {
            if let workout = store.activeWorkout {
                Button { router.path = [.activeWorkout] } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Resume Workout", systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(.green)
                        Text(workout.title).lineLimit(1)
                        HStack {
                            WatchElapsedText(startedAt: workout.startedAt)
                            Spacer()
                            Text("\(workout.completedSetCount)/\(workout.sets.count) sets")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("watch.resumeWorkout")
            }
            Button { requestStart(.quick) } label: {
                Label("New Workout", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .listItemTint(store.activeWorkout == nil ? Color.accentColor : nil)
            .accessibilityIdentifier("watch.newWorkout")
            if let error = store.storageError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var templatesSection: some View {
        Section(store.isUsingStarterTemplates ? "Starter Templates" : "Templates") {
            ForEach(store.templates.prefix(3)) { template in
                WatchTemplateRow(template: template) { requestStart(.template(template)) }
            }
            if store.templates.count > 3 {
                NavigationLink("All Templates", value: WatchRoute.templates)
                    .accessibilityIdentifier("watch.allTemplates")
            }
        }
    }

    private var syncSection: some View {
        Section {
            WatchConnectionLabel()
            if store.pendingSyncCount > 0 { WatchPushButton() }
            NavigationLink(value: WatchRoute.history) {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("watch.history")
            Button { store.togglePreferredWeightUnit() } label: {
                LabeledContent("Units", value: store.preferredWeightUnit)
            }
            .accessibilityHint("Switches between pounds and kilograms")
            .accessibilityIdentifier("watch.units")
        } header: {
            Text("iPhone Sync")
        } footer: {
            if let message = client.lastPushMessage { Text(message) }
        }
    }

    @ViewBuilder
    private func destination(for route: WatchRoute) -> some View {
        switch route {
        case .activeWorkout: WatchActiveWorkoutView()
        case .renameWorkout: WatchWorkoutTitleView()
        case .exercisePicker: WatchExercisePickerView()
        case .muscleGroup(let group): WatchMuscleGroupView(group: group)
        case .exercise(let order): WatchExerciseSetsView(order: order)
        case .setEditor(let id): WatchSetEditorView(setID: id)
        case .templates: templatesList
        case .history: WatchHistoryView()
        case .historyDetail(let id): WatchHistoryDetailView(workoutID: id)
        }
    }

    private var templatesList: some View {
        List(store.templates) { template in
            WatchTemplateRow(template: template) {
                requestStart(.template(template))
            }
        }
        .navigationTitle("Templates")
    }

    private func requestStart(_ request: StartRequest) {
        if store.activeWorkout == nil {
            start(request)
        } else {
            blockedStart = request
        }
    }

    private func start(_ request: StartRequest) {
        switch request {
        case .quick: store.startQuickWorkout()
        case .template(let template): store.startWorkout(from: template)
        }
        router.path = [.activeWorkout]
    }
}

private struct WatchTemplateRow: View {
    let template: WatchTemplateSummary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(template.title).font(.headline).lineLimit(2)
                Text("\(template.exercises.count) exercise\(template.exercises.count == 1 ? "" : "s")")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHint("Starts this workout")
        .accessibilityIdentifier("watch.template.\(template.title)")
    }
}
