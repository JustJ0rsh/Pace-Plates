import SwiftUI
import SwiftData

struct EditExerciseLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let log: ExerciseLog
    let isNew: Bool

    // Strength fields
    @State private var repsText: String
    @State private var weightText: String
    @State private var weightUnit: String
    
    // Cardio fields
    @State private var durationMinutes: Int
    @State private var durationSeconds: Int
    @State private var distanceText: String
    @State private var distanceUnit: String
    @State private var caloriesText: String
    @State private var heartRateText: String
    
    // Notes field
    @State private var notesText: String
    // Isolation toggle for unilateral work
    @State private var isIsolated: Bool
    
    @State private var historyExerciseName: String? = nil
    @State private var lastPerformedSet: WorkoutStatistics.LatestStrengthSet? = nil
    @State private var didLoadStrengthHints = false

    @FocusState private var repsFocused: Bool
    @FocusState private var weightFocused: Bool
    @FocusState private var durationFocused: Bool
    @FocusState private var distanceFocused: Bool
    @FocusState private var notesFocused: Bool

    init(log: ExerciseLog, isNew: Bool = false) {
        self.log = log
        self.isNew = isNew
        
        // Initialize strength fields (leave empty when zero so placeholders show without select-all chrome)
        _repsText = State(initialValue: log.reps > 0 ? String(log.reps) : "")
        _weightText = State(initialValue: log.weight > 0 ? WorkoutSetInput.editableDecimal(log.weight) : "")
        _weightUnit = State(initialValue: log.weightUnit)
        
        // Initialize cardio fields
        let totalSeconds = log.durationSeconds ?? 0
        _durationMinutes = State(initialValue: totalSeconds / 60)
        _durationSeconds = State(initialValue: totalSeconds % 60)
        _distanceText = State(initialValue: WorkoutSetInput.editableDecimal(WorkoutSetInput.positive(log.distance)))
        _distanceUnit = State(initialValue: log.distanceUnit ?? "mi")
        _caloriesText = State(initialValue: WorkoutSetInput.positive(log.caloriesBurned).map(String.init) ?? "")
        _heartRateText = State(initialValue: WorkoutSetInput.positive(log.avgHeartRate).map(String.init) ?? "")
        
        // Initialize notes field
        _notesText = State(initialValue: log.notes ?? "")
        _isIsolated = State(initialValue: log.isIsolated)
    }

    private var repsPlaceholder: String {
        if let last = lastPerformedSet, last.reps > 0 {
            return String(last.reps)
        }
        return "0"
    }

    private var weightPlaceholder: String {
        if let last = lastPerformedSet, last.weight > 0 {
            let converted = UnitConverter.weight(last.weight, from: last.weightUnit, to: weightUnit)
            if converted.isFinite && converted > 0 {
                return WorkoutSetInput.weightLabel(converted)
            }
        }
        return "0.0"
    }
    
    @AppStorage("weightUnit") private var preferredWeightUnit = "lbs"
    
    private func latestBodyWeight(preferredUnit: String) -> Double? {
        var fd = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        fd.fetchLimit = 1
        if let entry = try? modelContext.fetch(fd).first {
            let kg = entry.weightUnit == "kg" ? entry.weight : (entry.weight / 2.20462)
            return preferredUnit == "kg" ? kg : kg * 2.20462
        }
        return nil
    }
    
    /// Same catalog-backed rule as the picker: bodyweight-equipment movements (honoring this
    /// device's equipment tag), never assistance or cardio entries.
    private var usesBodyweightPrefill: Bool {
        let name = log.exerciseName ?? log.exerciseDefinition?.name ?? ""
        let group = ExerciseCatalogMetadata.displayMuscleGroup(
            name: name,
            storedGroup: log.exerciseDefinition?.muscleGroup ?? ""
        )
        let override = ExerciseCatalogPreferencesStore.shared.equipmentOverride(for: ExerciseCatalogMetadata.normalize(name))
        return ExerciseCatalogMetadata.usesBodyweightPrefill(name: name, muscleGroup: group, equipmentOverride: override)
    }
    
    private var isCardioExercise: Bool { WorkoutSetInput.isCardio(log) }

    private var shouldShowIsolationControl: Bool {
        !isCardioExercise
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Exercise Details") {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(log.exerciseName ?? "Exercise")
                                .foregroundColor(AppTheme.textColor)
                            Text(isCardioExercise ? "Cardio" : "Strength")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let name = log.exerciseName, !name.isEmpty {
                            Button {
                                showHistoryForExercise(name: name)
                            } label: {
                                Image(systemName: "clock.arrow.circlepath")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("History")
                        }
                    }
                }

                if isCardioExercise {
                    // Cardio fields
                    Section("Duration") {
                        HStack {
                            Text("Minutes")
                            Spacer()
                            Picker("Minutes", selection: $durationMinutes) {
                                ForEach(0..<120, id: \.self) { min in
                                    Text("\(min)").tag(min)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        
                        HStack {
                            Text("Seconds")
                            Spacer()
                            Picker("Seconds", selection: $durationSeconds) {
                                ForEach(0..<60, id: \.self) { sec in
                                    Text("\(sec)").tag(sec)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    
                    Section("Distance (Optional)") {
                        HStack {
                            Text("Distance")
                            Spacer()
                            TextField("0.00", text: $distanceText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($distanceFocused)
                        }
                        
                        Picker("Unit", selection: $distanceUnit) {
                            Text("miles").tag("mi")
                            Text("km").tag("km")
                        }
                    }
                    
                    Section("Additional (Optional)") {
                        HStack {
                            Text("Calories")
                            Spacer()
                            TextField("0", text: $caloriesText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                        
                        HStack {
                            Text("Avg Heart Rate")
                            Spacer()
                            TextField("0", text: $heartRateText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } else {
                    // Strength fields
                    Section("Set Details") {
                        HStack {
                            Text("Reps")
                            Spacer()
                            TextField(repsPlaceholder, text: $repsText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .focused($repsFocused)
                                .accessibilityLabel("Reps")
                                .onChange(of: repsFocused) { _, isFocused in
                                    if isFocused && repsText.trimmingCharacters(in: .whitespacesAndNewlines) == "0" {
                                        repsText = ""
                                    }
                                }
                        }

                        HStack {
                            Text("Weight")
                            Spacer()
                            TextField(weightPlaceholder, text: $weightText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($weightFocused)
                                .accessibilityLabel("Weight")
                                .onChange(of: weightFocused) { _, isFocused in
                                    let trimmed = weightText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if isFocused && (trimmed == "0" || trimmed == "0.0") {
                                        weightText = ""
                                    }
                                }
                        }

                        Picker("Unit", selection: $weightUnit) {
                            Text("lbs").tag("lbs")
                            Text("kg").tag("kg")
                        }

                        if shouldShowIsolationControl {
                            Button {
                                isIsolated.toggle()
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: isIsolated ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isIsolated ? .green : .secondary)
                                        .font(.title3)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(isIsolated ? "Double reps active (x2)" : "Double reps (x2)")
                                            .foregroundColor(AppTheme.textColor)
                                        Text("Use this for unilateral or alternating movements so each rep counts both sides (example: 10 reps logs as 20 total).")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    if isIsolated {
                                        Text("x2")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(AppTheme.secondaryBackgroundColor.opacity(0.8))
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                
                // Notes section (shared for both cardio and strength)
                Section("Notes (Optional)") {
                    TextEditor(text: $notesText)
                        .frame(minHeight: 80)
                        .focused($notesFocused)
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                }
            }
            .navigationTitle("Edit Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancelAndDismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { saveAndDismiss() }
                }
            }
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(AppTheme.toolbarColorScheme, for: .navigationBar)
            .background {
                AppTheme.gradientWorkouts
                    .ignoresSafeArea()
            }
            // Removed .ignoresSafeArea(.keyboard) to allow view to resize
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .gesture(DragGesture().onChanged { _ in dismissKeyboard() })
            // Reps/weight/distance use number pads, which have no return key.
            .keyboardToolbar {
                repsFocused = false
                weightFocused = false
                durationFocused = false
                distanceFocused = false
                notesFocused = false
                dismissKeyboard()
            }
            .onAppear {
                if isCardioExercise {
                    // Focus on duration for cardio
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        durationFocused = false  // Don't auto-focus for picker-based fields
                    }
                } else {
                    repsFocused = true
                }
                // Auto-fill bodyweight for calisthenics sets with empty weight
                if isNew, !isCardioExercise, weightText.isEmpty, usesBodyweightPrefill {
                    if let bw = latestBodyWeight(preferredUnit: preferredWeightUnit) {
                        weightText = WorkoutSetInput.weightLabel(bw)
                        weightUnit = preferredWeightUnit
                    }
                }
            }
            .onChange(of: repsText.isEmpty || weightText.isEmpty, initial: true) { _, needsHint in
                guard needsHint, !isCardioExercise, !didLoadStrengthHints else { return }
                didLoadStrengthHints = true
                lastPerformedSet = fetchLatestStrengthSet()
            }
            .sheet(isPresented: Binding(get: { historyExerciseName != nil }, set: { if !$0 { historyExerciseName = nil } })) {
                if let name = historyExerciseName {
                    VStack(spacing: 16) {
                        Text("History for \(name)")
                            .font(.title2)
                            .bold()
                            .foregroundColor(AppTheme.textColor)
                            .padding(.top)
                        ScrollView {
                            VStack(spacing: 12) {
                                let recent = lastThreeWorkouts(forExerciseName: name)

                                if recent.isEmpty {
                                    ContentUnavailableView(
                                        "No History recorded yet",
                                        systemImage: "clock.arrow.circlepath",
                                        description: Text("Start logging sets to see history here.")
                                    )
                                    .padding(.top, 20)
                                } else {
                                    ForEach(Array(recent.enumerated()), id: \.offset) { _, workout in
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(workout.date, style: .date)
                                                .font(.headline)
                                                .foregroundColor(AppTheme.textColor)
                                            ForEach(workout.sets) { set in
                                                HStack(spacing: 8) {
                                                    Text("Set \(set.setNumber)")
                                                        .foregroundColor(AppTheme.textColor)
                                                    Spacer()
                                                    Text(set.summaryText)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                        .padding()
                                        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.secondaryBackgroundColor))
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                        Button("Close") { historyExerciseName = nil }
                        .padding(.bottom)
                        .foregroundColor(AppTheme.accentColor)
                    }
                    .appBackground(AppTheme.gradientWorkouts)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .alert("Unable to Save", isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )) {
                Button("OK") { saveErrorMessage = nil }
            } message: {
                Text(saveErrorMessage ?? "")
            }
            .onDisappear {
                // Clear focus and dismiss keyboard before saving edits
                repsFocused = false
                weightFocused = false
                durationFocused = false
                distanceFocused = false
                notesFocused = false
                dismissKeyboard()
                if didCancelExplicitly {
                    // Draft fields are local state. Explicit cancellation of an
                    // existing set must leave the persisted model untouched.
                    // A newly inserted set is removed via deleteDraftLogIfNeeded().
                    if isNew && !didDeleteNewDraft {
                        _ = removeLogFromSessionAndDelete(action: "cancel new set")
                    }
                } else if isNew && !didSaveExplicitly {
                    // User dismissed without tapping Done; remove the newly created set.
                    if !didDeleteNewDraft {
                        _ = removeLogFromSessionAndDelete(action: "cancel new set")
                    }
                } else if !didSaveExplicitly {
                    // Persist current edits when dismissed without tapping Done. Only a brand-new
                    // empty draft is ever removed automatically; existing sets are always kept.
                    guard validationError == nil else { return }
                    if shouldRemoveEmptyDraft {
                        _ = removeLogFromSessionAndDelete(action: isCardioExercise ? "remove empty cardio set" : "remove empty strength set")
                        return
                    }
                    let snapshot = LogFieldSnapshot(log)
                    applyDraftFields()
                    if !PersistenceSave.commit(modelContext, action: "save changes") {
                        // Never leave unsaved field edits queued on the shared context.
                        snapshot.restore(to: log)
                    }
                }
            }
        }
    }

    @discardableResult
    private func removeLogFromSessionAndDelete(action: String) -> Bool {
        let removed = ExerciseLogRemoval.remove(log, in: modelContext) { context in
            PersistenceSave.commit(context, action: action) { message in
                saveErrorMessage = message
            }
        }
        if removed { didDeleteNewDraft = true }
        return removed
    }

    /// True only for a brand-new draft that holds no data, decided from local state before any
    /// field is written. Existing sets (zero-rep timed holds, notes, cardio with distance or
    /// calories) are never removed except by an explicit delete.
    private var shouldRemoveEmptyDraft: Bool {
        guard isNew else { return false }
        if isCardioExercise {
            return WorkoutSetInput.isEmptyCardio(
                duration: durationMinutes * 60 + durationSeconds, distance: distanceText,
                calories: caloriesText, heartRate: heartRateText, notes: notesText
            )
        }
        let (reps, _) = resolvedStrengthValues()
        return reps == 0 && (log.durationSeconds ?? 0) == 0
    }

    /// Writes the editor's local fields onto `log`. Callers snapshot first and restore on a failed save.
    private func applyDraftFields() {
        if isCardioExercise {
            log.exerciseType = "cardio"
            let duration = durationMinutes * 60 + durationSeconds
            log.durationSeconds = duration > 0 ? duration : nil
            log.distance = WorkoutSetInput.positive(WorkoutSetInput.decimal(distanceText))
            log.distanceUnit = log.distance == nil ? nil : distanceUnit
            log.caloriesBurned = WorkoutSetInput.positive(WorkoutSetInput.wholeNumber(caloriesText))
            log.avgHeartRate = WorkoutSetInput.positive(WorkoutSetInput.wholeNumber(heartRateText))
            // Default values for strength fields
            log.reps = 1
            log.weight = 0
        } else {
            log.exerciseType = "strength"
            let (reps, weight) = resolvedStrengthValues()
            log.reps = reps
            log.weight = weight
            log.weightUnit = weightUnit
        }
        // Isolation applies only to strength work; store nil notes when empty.
        log.isIsolated = isCardioExercise ? false : isIsolated
        log.notes = notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notesText
    }

    /// Strength values to persist from the text fields.
    /// - Existing (synced) sets: an empty field keeps the stored value, so clearing a field
    ///   never saves `0` and never silently deletes a set that already has data.
    /// - Brand-new drafts: an empty reps field resolves to `0`, so the unused draft is removed.
    private func resolvedStrengthValues() -> (reps: Int, weight: Double) {
        let trimmedReps = repsText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedWeight = weightText.trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyReps = isNew ? 0 : log.reps
        let emptyWeight = isNew ? 0 : log.weight
        let reps = trimmedReps.isEmpty ? emptyReps : (WorkoutSetInput.wholeNumber(trimmedReps) ?? log.reps)
        let weight = trimmedWeight.isEmpty ? emptyWeight : (WorkoutSetInput.decimal(trimmedWeight) ?? log.weight)
        return (reps, weight)
    }

    /// Value snapshot of every field this editor can change, used to revert in-memory
    /// edits when a save fails so nothing half-applied stays queued on the shared context.
    private struct LogFieldSnapshot {
        let exerciseType: String?
        let durationSeconds: Int?
        let distance: Double?
        let distanceUnit: String?
        let caloriesBurned: Int?
        let avgHeartRate: Int?
        let reps: Int
        let weight: Double
        let weightUnit: String
        let notes: String?
        let isIsolated: Bool

        init(_ log: ExerciseLog) {
            exerciseType = log.exerciseType
            durationSeconds = log.durationSeconds
            distance = log.distance
            distanceUnit = log.distanceUnit
            caloriesBurned = log.caloriesBurned
            avgHeartRate = log.avgHeartRate
            reps = log.reps
            weight = log.weight
            weightUnit = log.weightUnit
            notes = log.notes
            isIsolated = log.isIsolated
        }

        func restore(to log: ExerciseLog) {
            log.exerciseType = exerciseType
            log.durationSeconds = durationSeconds
            log.distance = distance
            log.distanceUnit = distanceUnit
            log.caloriesBurned = caloriesBurned
            log.avgHeartRate = avgHeartRate
            log.reps = reps
            log.weight = weight
            log.weightUnit = weightUnit
            log.notes = notes
            log.isIsolated = isIsolated
        }
    }

    private var validationError: String? {
        let decimalText = (isCardioExercise ? distanceText : weightText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !decimalText.isEmpty && WorkoutSetInput.decimal(decimalText) == nil {
            return isCardioExercise ? "Enter a valid distance." : "Enter a valid weight."
        }
        let integers = isCardioExercise ? [caloriesText, heartRateText] : [repsText]
        if integers.contains(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && WorkoutSetInput.wholeNumber($0) == nil
        }) {
            return isCardioExercise ? "Use whole numbers for calories and heart rate." : "Enter a whole number of reps."
        }
        return nil
    }

    private func saveAndDismiss() {
        if let validationError {
            saveErrorMessage = validationError
            return
        }
        if shouldRemoveEmptyDraft {
            // Nothing was written to `log`; a failed removal leaves it exactly as saved.
            guard removeLogFromSessionAndDelete(action: isCardioExercise ? "remove empty cardio set" : "remove empty strength set") else {
                return
            }
            finishAndDismiss()
            return
        }

        let snapshot = LogFieldSnapshot(log)
        applyDraftFields()
        let saved = PersistenceSave.commit(modelContext, action: "save changes") { message in
            saveErrorMessage = message
        }
        guard saved else {
            snapshot.restore(to: log)
            return
        }
        finishAndDismiss()
    }

    private func finishAndDismiss() {
        didSaveExplicitly = true
        repsFocused = false
        weightFocused = false
        durationFocused = false
        distanceFocused = false
        notesFocused = false
        dismissKeyboard()
        dismiss()
    }

    @State private var didSaveExplicitly: Bool = false
    @State private var didCancelExplicitly: Bool = false
    @State private var didDeleteNewDraft: Bool = false
    @State private var saveErrorMessage: String? = nil

    private func cancelAndDismiss() {
        didCancelExplicitly = true
        if isNew && !didDeleteNewDraft {
            guard removeLogFromSessionAndDelete(action: "cancel new set") else {
                didCancelExplicitly = false
                return
            }
        }
        repsFocused = false
        weightFocused = false
        durationFocused = false
        distanceFocused = false
        notesFocused = false
        dismissKeyboard()
        dismiss()
    }

    private func showHistoryForExercise(name: String) { historyExerciseName = name }

    private func fetchLatestStrengthSet() -> WorkoutStatistics.LatestStrengthSet? {
        let rawName = log.exerciseDefinition?.name ?? log.exerciseName ?? ""
        guard !WorkoutStatistics.normalizeExerciseName(rawName).isEmpty else { return nil }
        let descriptor = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        let sessions = (try? modelContext.fetch(descriptor)) ?? []
        return WorkoutStatistics.latestStrengthSet(
            forExerciseName: rawName,
            excludingLogID: log.id,
            in: sessions
        )
    }

    private func lastThreeWorkouts(forExerciseName name: String) -> [(date: Date, sets: [WorkoutStatistics.ConfirmedHistorySet])] {
        let normalizedTarget = WorkoutStatistics.normalizeExerciseName(name)
        let descriptor = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        let sessions = (try? modelContext.fetch(descriptor)) ?? []
        var result: [(Date, [WorkoutStatistics.ConfirmedHistorySet])] = []
        for s in sessions {
            let sets = WorkoutStatistics.confirmedHistorySets(in: s, normalizedExerciseName: normalizedTarget)
            if !sets.isEmpty {
                result.append((s.date, sets))
            }
            if result.count >= 3 { break }
        }
        return result
    }
}

#Preview {
    EditExerciseLogView(log: ExerciseLog(reps: 10, weight: 100, setNumber: 1))
        .modelContainer(PersistenceController.preview.container)
}
