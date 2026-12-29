import SwiftUI
import WatchKit

struct WatchSetEditorView: View {
    let setID: UUID
    @Environment(WatchWorkoutStore.self) private var store

    var body: some View {
        if let set = store.set(id: setID) {
            WatchSetEditorForm(set: set)
        }
    }
}

private struct WatchSetEditorForm: View {
    private enum Field: Hashable { case weight, reps, duration }

    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchRestTimer.self) private var restTimer
    @Environment(WatchRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("watch.fineWeightStep") private var usesFineStep = false
    @FocusState private var focusedField: Field?
    @State private var selectedField: Field
    @State private var draft: WatchSetPayload
    /// The weight before the last unit switch, so switching straight back restores it exactly.
    @State private var beforeConversion: (original: Double, converted: Double)?
    @State private var confirmsDelete = false
    @State private var wasCompleted: Bool

    init(set: WatchSetPayload) {
        _draft = State(initialValue: set)
        _selectedField = State(initialValue: set.exerciseType == "cardio" ? .duration : .weight)
        _wasCompleted = State(initialValue: set.isCompleted)
    }

    private var isCardio: Bool { draft.exerciseType == "cardio" }

    private var weightStep: Double {
        let coarse = draft.weightUnit == "kg" ? 2.5 : 5
        return usesFineStep ? coarse / 2 : coarse
    }

    var body: some View {
        ScrollView {
            VStack(spacing: WatchLayout.compact ? 4 : 6) {
                if isCardio {
                    card(.duration, title: "Duration",
                         value: WatchFormat.duration(TimeInterval(draft.durationSeconds ?? 0)), id: "duration")
                } else {
                    card(.weight, title: "Weight (\(draft.weightUnit))",
                         value: WatchFormat.weight(draft.weight), id: "weight")
                    card(.reps, title: draft.isIsolated ? "Reps per Side" : "Reps",
                         value: "\(draft.reps)", id: "reps")
                    HStack(spacing: 6) {
                        Button("± \(WatchFormat.weight(weightStep))") {
                            usesFineStep.toggle()
                            WatchHaptics.play(.click)
                        }
                        .accessibilityLabel("Weight step \(WatchFormat.weight(weightStep)) \(draft.weightUnit)")
                        .accessibilityIdentifier("watch.editor.step")
                        Button(draft.weightUnit, action: switchUnit)
                            .accessibilityLabel("Unit, \(draft.weightUnit)")
                            .accessibilityIdentifier("watch.editor.unit")
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .controlSize(WatchLayout.compact ? .small : .regular)
                }
                Toggle("Completed", isOn: $draft.isCompleted)
                    .padding(.top, 12)
                    .accessibilityIdentifier("watch.editor.completed")
                if !isCardio {
                    Toggle("Per Side (×2)", isOn: $draft.isIsolated)
                        .accessibilityIdentifier("watch.editor.perSide")
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("watch.editor.done")
                Button("Delete Set", role: .destructive) { confirmsDelete = true }
                    .accessibilityIdentifier("watch.editor.delete")
            }
        }
        .navigationTitle("Set \(draft.setNumber)")
        .defaultFocus($focusedField, selectedField)
        .onAppear { focusedField = selectedField }
        .onChange(of: selectedField) { _, field in
            Task { @MainActor in focusedField = field }
        }
        // Saves shortly after input settles instead of writing to disk on every Crown detent.
        .task(id: draft) {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            store.updateSet(draft)
        }
        .onChange(of: scenePhase) { store.updateSet(draft) }
        .onDisappear {
            store.updateSet(draft)
            if draft.isCompleted, !wasCompleted, store.set(id: draft.id) != nil {
                restTimer.startAutomaticallyIfEnabled()
            }
        }
        .confirmationDialog("Delete this set?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Set", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        }
    }

    private func card(_ field: Field, title: String, value: String, id: String) -> some View {
        WatchValueCard(title: title, value: value, identifier: id, isSelected: selectedField == field, focus: $focusedField, field: field) { steps in
            step(field, by: steps)
        } onSelect: {
            selectedField = field
        }
    }

    private func step(_ field: Field, by steps: Int) {
        switch field {
        case .weight:
            let value = draft.weight + Double(steps) * weightStep
            draft.weight = min(max(0, (value * 100).rounded() / 100), 2000)
        case .reps:
            draft.reps = min(max(0, draft.reps + steps), 999)
        case .duration:
            draft.durationSeconds = min(max(0, (draft.durationSeconds ?? 0) + steps * 30), 86_400)
        }
    }

    private func switchUnit() {
        let target = draft.weightUnit == "kg" ? "lbs" : "kg"
        let current = draft.weight
        let next: Double
        if let previous = beforeConversion, previous.converted == current {
            next = previous.original
        } else {
            next = WatchUnits.convert(current, from: draft.weightUnit, to: target)
        }
        beforeConversion = (original: current, converted: next)
        draft.weight = next
        draft.weightUnit = target
        WatchHaptics.play(.click)
    }

    private func delete() {
        store.deleteSet(id: draft.id)
        if store.exerciseGroup(order: draft.exerciseOrder) == nil {
            // That was the exercise's only set, so its set list has nothing left to show.
            router.path = [.activeWorkout]
        } else {
            dismiss()
        }
    }
}

/// A value with large − and + buttons. The Digital Crown drives whichever card has focus.
private struct WatchValueCard<F: Hashable>: View {
    let title: String
    let value: String
    let identifier: String
    let isSelected: Bool
    let focus: FocusState<F?>.Binding
    let field: F
    let onStep: (Int) -> Void
    let onSelect: () -> Void

    // The Crown reports relative detents rather than the value itself, so focusing a card
    // never rounds a weight like 61.25 to the nearest step.
    @State private var crown = 0.0
    @State private var lastDetent = 0

    var body: some View {
        HStack(spacing: 2) {
            stepButton("minus", label: "Decrease", steps: -1)
            VStack(spacing: 0) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .green : .secondary)
                Text(value)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, minHeight: WatchLayout.compact ? 46 : 56)
            .contentShape(.rect)
            .focusable(isSelected)
            .focused(focus, equals: field)
            .focusEffectDisabled()
            .digitalCrownRotation(
                $crown, from: -100_000, through: 100_000, by: 1,
                sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true
            )
            .onChange(of: crown) { _, position in
                let detent = Int(position.rounded())
                guard detent != lastDetent else { return }
                onStep(detent - lastDetent)
                lastDetent = detent
            }
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityAdjustableAction { onStep($0 == .increment ? 1 : -1) }
            .accessibilityIdentifier("watch.editor.\(identifier)")
            stepButton("plus", label: "Increase", steps: 1)
        }
        .padding(.horizontal, 4)
        .background(Color(white: 0.13), in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isSelected ? .green : .clear, lineWidth: 2)
        }
    }

    private func stepButton(_ symbol: String, label: String, steps: Int) -> some View {
        Button {
            onSelect()
            onStep(steps)
            WatchHaptics.play(.click)
        } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.bold))
                .frame(width: 44, height: WatchLayout.compact ? 44 : 48)
                .background(Color(white: 0.25), in: .rect(cornerRadius: 11))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel("\(label) \(title)")
        .accessibilityIdentifier("watch.editor.\(identifier).\(symbol)")
    }
}
