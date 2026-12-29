import SwiftUI

struct WatchExerciseSetsView: View {
    let order: Int

    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRestTimer.self) private var restTimer
    @Environment(WatchRouter.self) private var router
    @State private var showsRest = false

    var body: some View {
        if let group = store.exerciseGroup(order: order) {
            content(group)
        } else {
            ContentUnavailableView("No Sets", systemImage: "dumbbell")
        }
    }

    private func content(_ group: WatchExerciseGroup) -> some View {
        ScrollViewReader { proxy in
            List {
                ForEach(group.sets) { set in
                    row(set).id(set.id)
                }
                .onDelete { offsets in
                    let ids = offsets.map { group.sets[$0].id }
                    ids.forEach(store.deleteSet)
                    // Deleting the last set removes the exercise, so there is nothing left to show here.
                    if store.exerciseGroup(order: order) == nil { router.path.removeLast() }
                }
            }
            .environment(\.defaultMinListRowHeight, 44)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar(proxy)
                    .padding(.bottom, WatchLayout.compact ? 6 : 0)
            }
            .ignoresSafeArea(.container, edges: WatchLayout.compact ? .bottom : [])
        }
        .navigationTitle(group.name)
        .sheet(isPresented: $showsRest) { WatchRestTimerView() }
    }

    private func row(_ set: WatchSetPayload) -> some View {
        HStack(spacing: 4) {
            Button {
                if store.toggleSetCompletion(id: set.id) { restTimer.startAutomaticallyIfEnabled() }
            } label: {
                Image(systemName: set.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(set.isCompleted ? .green : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Set \(set.setNumber) completed")
            .accessibilityValue(set.isCompleted ? "On" : "Off")
            .accessibilityIdentifier("watch.set.\(set.setNumber).toggle")

            Button { router.path.append(.setEditor(set.id)) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(set.isIsolated ? "Set \(set.setNumber) · Per Side" : "Set \(set.setNumber)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(WatchFormat.set(set))
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .accessibilityHint("Edits this set")
            .accessibilityIdentifier("watch.set.\(set.setNumber).edit")
        }
        // Without a plain style, the List treats the whole row as one button.
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 8))
    }

    private func actionBar(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            Button {
                guard let id = store.addSet(toExercise: order) else { return }
                restTimer.startAutomaticallyIfEnabled()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    withAnimation { proxy.scrollTo(id, anchor: .bottom) }
                }
            } label: {
                Label("Add Set", systemImage: "plus")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(.green, in: .capsule)
            }
            .accessibilityHint("Logs another set with the same weight and reps")
            .accessibilityIdentifier("watch.addSet")

            Button { showsRest = true } label: {
                Group {
                    if restTimer.isRunning {
                        WatchRestCountdownText()
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.7)
                    } else {
                        Image(systemName: "timer").font(.title3)
                    }
                }
                .foregroundStyle(.orange)
                .frame(width: 50, height: 44)
                .background(Color(white: 0.2), in: .capsule)
            }
            .accessibilityLabel("Rest timer")
            .accessibilityIdentifier("watch.restTimer")
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .background(.black)
    }
}
