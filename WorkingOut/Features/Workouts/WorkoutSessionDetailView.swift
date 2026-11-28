// MARK: - WorkoutSessionDetailView

import SwiftData
import SwiftUI

// MARK: - View

struct WorkoutSessionDetailView: View {
    // MARK: Properties
    
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let session: WorkoutSession
    let allowDateEdit: Bool
    let isNewSession: Bool
    @State private var closeSave = WorkoutSaveBoundary()
    @State private var finishError: String?
    @State private var plannedSessionToOpen: WorkoutSession?
    @State private var coachExecution: CoachSessionExecution?
    @State private var coachPrescription: CoachStrengthSession?
    @State private var notes: String
    @State private var titleText: String
    @State private var notesBuffer: String
    @State private var editingLog: ExerciseLog? = nil
    @State private var editingLogIsNew: Bool = false
    @State private var pendingAddedLog: ExerciseLog? = nil
    @State private var saveWorkItem: DispatchWorkItem? = nil
    @State private var titleSaveWorkItem: DispatchWorkItem? = nil
    @State private var showingAddExercise: Bool = false
    @State private var showingDatePicker: Bool = false
    @State private var sharePayload: ShareSheetPayload? = nil
    @State private var shareErrorMessage: String? = nil
    @FocusState private var notesFocused: Bool
    @FocusState private var titleFocused: Bool
    @State private var didEditTitle: Bool = false
    // Removed local saveAsTemplate state in favor of session property
    @AppStorage("weightUnit") private var weightUnit: String = "lbs"
    // Avoid storing/staging ExerciseDefinition references for UI
    
    init(session: WorkoutSession, allowDateEdit: Bool = false, isNewSession: Bool = false) {
        self.session = session
        self.allowDateEdit = allowDateEdit
        self.isNewSession = isNewSession
        let initialNotes = session.notes ?? ""
        _notes = State(initialValue: initialNotes)
        _notesBuffer = State(initialValue: initialNotes)
        // Default title falls back to formatted date when empty
        let titleFallback: String = {
            if !session.title.isEmpty { return session.title }
            return "Gym Session"
        }()
        _titleText = State(initialValue: titleFallback)
    }
    
    // MARK: Body
    
    var body: some View {
        Group {
            if let coachExecution, let coachPrescription {
                CoachStrengthExecutionView(execution: coachExecution, prescription: coachPrescription)
                    .navigationTitle(session.title)
            } else if session.coachExecutionID != nil {
                ContentUnavailableView("Loading Coach workout", systemImage: "dumbbell", description: Text("Opening the saved prescription and actual results."))
            } else { legacyBody }
        }
        .task {
            guard CoachPersistence.isLocal(modelContext), let id = session.coachExecutionID else { return }
            if let record = try? modelContext.fetch(FetchDescriptor<CoachSessionExecution>(predicate: #Predicate { $0.id == id })).first,
               let data = record.prescriptionData,
               case let .strength(prescription) = try? JSONDecoder().decode(CoachSessionTemplate.self, from: data) {
                coachExecution = record; coachPrescription = prescription
            }
        }
    }

    private var legacyBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                if session.executionStatusRaw != "legacy_recorded" {
                    Text(WorkoutStatistics.isPlanned(session) ? "Planned workout" : "Manual workout")
                        .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                }
                // Details Tile
                WorkoutDetailsTile(
                    session: session,
                    allowDateEdit: allowDateEdit,
                    titleText: $titleText,
                    notesBuffer: $notesBuffer,
                    showingDatePicker: $showingDatePicker,
                    titleFocused: $titleFocused,
                    notesFocused: $notesFocused,
                    onSelectAllTitle: selectAllText
                )

                if session.healthWorkoutUUID != nil {
                    WearableMetricsTile(session: session)
                }

                // Exercises Tile
                WorkoutExercisesTile(
                    session: session,
                    showingAddExercise: $showingAddExercise,
                    editingLog: $editingLog,
                    editingLogIsNew: $editingLogIsNew,
                    onStartPlan: startPlannedWorkout,
                    onDeleteLog: deleteExerciseLog,
                    onDuplicateLog: duplicateExerciseLog
                )
            }
            .padding(.horizontal, AppTheme.padding)
            .padding(.top)
        }
        .onChange(of: titleText) { _, newValue in
            didEditTitle = true
            scheduleTitleSave(newValue)
        }
        .onTapGesture { notesFocused = false; dismissKeyboard() }
        .sheet(isPresented: $showingDatePicker) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Select Workout Date").font(.headline)
                DatePicker("Date", selection: Binding(get: { session.date }, set: { newValue in
                    session.date = newValue
                    _ = PersistenceSave.commit(modelContext, action: "save changes")
                }), displayedComponents: [.date])
                .datePickerStyle(.graphical)
                .tint(AppTheme.accentColor)
                HStack {
                    Spacer()
                    Button("Done") { showingDatePicker = false }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .presentationDetents([.medium])
            .presentationBackground(AppTheme.backgroundColor)
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: payload.items)
        }
        .alert("Unable to Share", isPresented: Binding(
            get: { shareErrorMessage != nil },
            set: { if !$0 { shareErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(shareErrorMessage ?? "An unknown error occurred.")
        }

        .background {
            AppTheme.gradientWorkouts
                .ignoresSafeArea()
        }
        // Removed .ignoresSafeArea(.keyboard) to allow view to resize
        .scrollDismissesKeyboard(.immediately)
        .gesture(DragGesture().onChanged { _ in dismissKeyboard() })
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(AppTheme.toolbarColorScheme, for: .navigationBar)
        .scrollContentBackground(.hidden)
        .foregroundColor(AppTheme.textColor)
        .navigationTitle(titleText.isEmpty ? "Workout Details" : titleText)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 8) {
                    shareMenu
                    Button("Finish") {
                        saveAndClose(.finish)
                    }
                    .accessibilityIdentifier("workout.finish")
                    .fontWeight(.semibold)
                }
                .padding(.leading, 12)
            }
        }
        .alert("Unable to Save", isPresented: Binding(get: { finishError != nil }, set: { if !$0 { finishError = nil } })) {
            Button("OK") {}
        } message: { Text(finishError ?? "") }
        .sheet(isPresented: $showingAddExercise, onDismiss: {
            if let log = pendingAddedLog {
                pendingAddedLog = nil
                editingLogIsNew = true
                editingLog = log
            }
        }) {
            AddExerciseView(workoutSession: session, onAdd: { log in
                pendingAddedLog = log
            })
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
        .fullScreenCover(item: $editingLog) { log in
            EditExerciseLogView(log: log, isNew: editingLogIsNew)
        }
        .fullScreenCover(item: $plannedSessionToOpen) { planned in
            NavigationStack {
                WorkoutSessionDetailView(session: planned, allowDateEdit: true, isNewSession: true)
            }
        }
        .onAppear {
            closeSave.beginPresentation()
            if editingLog == nil || !((session.exerciseLogs ?? []).contains { $0.id == editingLog?.id }) {
                editingLog = nil
            }
            // Clean up any empty sets that may have slipped through
            cleanupEmptySets()
        }
        .onChange(of: notesBuffer) {
            saveWorkItem?.cancel()
            let work = DispatchWorkItem { [session, modelContext] in
                if session.notes != notesBuffer {
                    session.notes = notesBuffer
                    _ = PersistenceSave.commit(modelContext, action: "save changes")
                }
            }
            saveWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
        .onDisappear {
            if persistDetailChangesBeforeDismiss(.dismissal) {
                schedulePostDismissMaintenance()
            }
        }
    }
    
    // MARK: Actions

    private func startPlannedWorkout() {
        // Choosing Plan on a new, empty editor can reuse that draft. Starting a
        // plan from recorded history must never reclassify the recorded workout.
        if isNewSession, (session.exerciseLogs ?? []).isEmpty,
           !WorkoutStatistics.isPlanned(session) {
            let previous = session.completionProvenance
            session.completionProvenance = "planned_workout"
            do {
                try modelContext.save()
                showingAddExercise = true
            } catch {
                session.completionProvenance = previous
                finishError = error.localizedDescription
            }
            return
        }
        let planned = WorkoutSession(date: Date(), title: "Planned Workout")
        planned.completionProvenance = "planned_workout"
        modelContext.insert(planned)
        do {
            try modelContext.save()
            plannedSessionToOpen = planned
        } catch {
            modelContext.delete(planned)
            finishError = error.localizedDescription
        }
    }

    private func saveAndClose(_ trigger: WorkoutSaveBoundary.Trigger) {
        dismissKeyboard()
        if persistDetailChangesBeforeDismiss(trigger) { dismiss() }
    }

    private func scheduleTitleSave(_ newValue: String) {
        titleSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [session, modelContext] in
            if session.title != newValue {
                session.title = newValue
                _ = PersistenceSave.commit(modelContext, action: "save changes")
            }
        }
        titleSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @discardableResult
    private func persistDetailChangesBeforeDismiss(_ trigger: WorkoutSaveBoundary.Trigger) -> Bool {
        saveWorkItem?.cancel()
        titleSaveWorkItem?.cancel()
        titleSaveWorkItem = nil

        if session.notes != notesBuffer {
            session.notes = notesBuffer
        }
        if didEditTitle, session.title != titleText {
            session.title = titleText
        }
        let saved = closeSave.save(trigger, persist: {
            try modelContext.save()
        }, onFailure: { error in
            finishError = error.localizedDescription
            if case .dismissal = trigger {
                let recovery = WorkoutSaveRecovery(id: session.id, title: titleText, message: error.localizedDescription) {
                    if persistDetailChangesBeforeDismiss(.dismissal) {
                        schedulePostDismissMaintenance()
                        return true
                    }
                    return false
                }
                recovery.publish()
            }
        })
        if saved { WorkoutSaveRecoveryStore.shared.didSave(id: session.id) }
        return saved
    }

    private func schedulePostDismissMaintenance() {
        guard closeSave.claimMaintenance() else { return }
        let shouldDeleteEmptyNewSession = isNewSession && isEffectivelyEmptyNewSession

        Task { @MainActor in
            await Task.yield()

            if shouldDeleteEmptyNewSession, session.coachExecutionID == nil {
                modelContext.delete(session)
                _ = PersistenceSave.commit(modelContext, action: "save changes")
                return
            }

            if session.shouldSaveAsTemplate && !session.isDeleted {
                updateGeneratedTemplateIfNeeded()
            }

            GameCenterService.shared.reportStrengthForSession(
                exerciseLogs: session.exerciseLogs,
                preferredWeightUnit: weightUnit
            )
            StreakService.refreshAndReport(using: modelContext)
        }
    }

    private var isEffectivelyEmptyNewSession: Bool {
        let hasExercises = !((session.exerciseLogs ?? []).isEmpty)
        let hasNotes = !(notesBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let titleTrim = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTitle = didEditTitle && !titleTrim.isEmpty
        let hasWearableData = session.healthWorkoutUUID != nil
            || session.healthDuration != nil
            || session.healthCalories != nil
            || session.healthAvgHeartRate != nil
            || session.healthSourceName != nil
            || session.healthActivityType != nil
        return !(hasExercises || hasNotes || hasTitle || hasWearableData)
    }

    private func updateGeneratedTemplateIfNeeded() {
        let hasExercises = !((session.exerciseLogs ?? []).isEmpty)
        guard hasExercises else { return }

        if let existingTemplate = session.generatedTemplate {
            WorkoutTemplateService.shared.updateTemplate(template: existingTemplate, from: session, context: modelContext)
        } else {
            let newTemplate = WorkoutTemplateService.shared.createTemplateFromWorkout(session: session, context: modelContext)
            session.generatedTemplate = newTemplate
            _ = PersistenceSave.commit(modelContext, action: "save changes")
        }
    }
    
    private func deleteExerciseLogs(offsets: IndexSet) {
        guard var logs = session.exerciseLogs else { return }
        for index in offsets { modelContext.delete(logs[index]) }
        logs.remove(atOffsets: offsets)
        session.exerciseLogs = logs
        _ = PersistenceSave.commit(modelContext, action: "save changes")
    }
    
    private func deleteExerciseLog(_ log: ExerciseLog) {
        let name = log.exerciseName
        modelContext.delete(log)
        renumberSets(for: name)
        _ = PersistenceSave.commit(modelContext, action: "save changes")
    }
    
    private func duplicateExerciseLog(_ log: ExerciseLog) {
        let nextSetNumber = ((session.exerciseLogs ?? [])
            .filter { $0.exerciseName == log.exerciseName }
            .map(\.setNumber)
            .max() ?? 0) + 1
        let copy = ExerciseLog(
            reps: log.reps,
            weight: log.weight,
            weightUnit: log.weightUnit,
            setNumber: nextSetNumber,
            exerciseName: log.exerciseName,
            exerciseOrder: log.exerciseOrder,
            exerciseType: log.exerciseType,
            durationSeconds: log.durationSeconds,
            distance: log.distance,
            distanceUnit: log.distanceUnit,
            caloriesBurned: log.caloriesBurned,
            avgHeartRate: log.avgHeartRate,
            notes: log.notes,
            isCompleted: false
        )
        copy.exerciseDefinition = log.exerciseDefinition
        copy.workoutSession = session
        copy.isIsolated = log.isIsolated
        if var arr = session.exerciseLogs { arr.append(copy); session.exerciseLogs = arr } else { session.exerciseLogs = [copy] }
        _ = PersistenceSave.commit(modelContext, action: "save changes")
    }

    // Renumber setNumber for an exercise so they stay 1..N in order
    private func renumberSets(for exerciseName: String?) {
        guard let exerciseName else { return }
        var group = (session.exerciseLogs ?? []).filter { ($0.exerciseName ?? "") == exerciseName }
        group.sort { $0.setNumber < $1.setNumber }
        for (idx, item) in group.enumerated() { item.setNumber = idx + 1 }
    }
    
    private func saveNotes(_ newValue: String) {
        if session.notes != newValue {
            session.notes = newValue
            _ = PersistenceSave.commit(modelContext, action: "save changes")
        }
    }
    
    private func deleteExerciseByName(_ name: String) {
        let toDelete = (session.exerciseLogs ?? []).filter { ($0.exerciseName ?? "") == name }
        for item in toDelete { modelContext.delete(item) }
        if var arr = session.exerciseLogs { arr.removeAll { ($0.exerciseName ?? "") == name }; session.exerciseLogs = arr }
        _ = PersistenceSave.commit(modelContext, action: "save changes")
    }
    
    /// Removes any empty sets (0 reps for strength, 0 duration for cardio)
    private func cleanupEmptySets() {
        guard let logs = session.exerciseLogs else { return }
        
        var needsSave = false
        for log in logs {
            let isEmpty: Bool
            
            // Check if it's a cardio exercise
            let isCardio = log.exerciseType == "cardio" || 
                          log.exerciseDefinition?.muscleGroup.lowercased() == "cardio"
            
            if isCardio {
                // Cardio set is empty if duration is 0
                isEmpty = (log.durationSeconds ?? 0) == 0
            } else {
                // Strength set is empty if reps is 0
                isEmpty = log.reps == 0
            }
            
            if isEmpty {
                modelContext.delete(log)
                needsSave = true
            }
        }
        
        if needsSave {
            // Update the session's exerciseLogs array
            if var arr = session.exerciseLogs {
                arr.removeAll { log in
                    let isCardio = log.exerciseType == "cardio" || 
                                  log.exerciseDefinition?.muscleGroup.lowercased() == "cardio"
                    if isCardio {
                        return (log.durationSeconds ?? 0) == 0
                    } else {
                        return log.reps == 0
                    }
                }
                session.exerciseLogs = arr
            }
            _ = PersistenceSave.commit(modelContext, action: "save changes")
        }
    }

    private func generateShareText(includeData: Bool) -> String {
        var text = ""
        
        // Header
        let title = session.title.isEmpty ? "Gym Session" : session.title
        text += "\(title)\n"
        text += "\(session.date.formatted(date: .long, time: .shortened))\n"
        
        if let notes = session.notes, !notes.isEmpty {
            text += "\nNotes: \(notes)\n"
        }
        
        text += "\n"
        
        // Exercises
        let logs = session.exerciseLogs ?? []
        let groups = Dictionary(grouping: logs) { $0.exerciseName ?? "Exercise" }
        
        // Sort by exerciseOrder
        let sortedNames = groups.keys.sorted { name1, name2 in
            let order1 = groups[name1]?.map { $0.exerciseOrder }.min() ?? Int.min
            let order2 = groups[name2]?.map { $0.exerciseOrder }.min() ?? Int.min
            // Same sort logic as view: higher order first (reversed in view logic? wait, let's check view logic)
            // View logic: return order1 > order2. So higher order is first.
            if order1 != order2 {
                return order1 > order2
            } else {
                return name1 < name2
            }
        }
        
        for name in sortedNames {
            text += "• \(name)\n"
            let exerciseLogs = (groups[name] ?? []).sorted { $0.setNumber < $1.setNumber }
            
            for log in exerciseLogs {
                text += "  Set \(log.setNumber): "
                
                if includeData {
                    if log.isCardio {
                        var parts: [String] = []
                        if let duration = log.formattedDuration { parts.append(duration) }
                        if let distance = log.distance, let unit = log.distanceUnit {
                            parts.append("\(String(format: "%.2f", distance)) \(unit)")
                        }
                        text += parts.joined(separator: " | ")
                    } else {
                        let repsText = "\(log.displayRepsText) @ \(String(format: "%.1f", log.weight)) \(log.weightUnit)"
                        text += log.isIsolated ? "\(repsText)" : repsText
                    }
                } else {
                    // Structure only
                    text += "____"
                }
                text += "\n"
            }
            text += "\n"
        }
        
        return text
        }
    
    private func selectAllText() {
        #if os(iOS)
        DispatchQueue.main.async {
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
        #endif
    }
    
    private var shareMenu: some View {
        Menu {
            Button {
                shareWorkoutFile()
            } label: {
                Label("Share Workout File", systemImage: "square.and.arrow.up")
            }
            
            Button {
                shareTextSummary(includeData: true)
            } label: {
                Label("Share Text Summary", systemImage: "doc.text")
            }
            
            Button {
                shareTextSummary(includeData: false)
            } label: {
                Label("Share Structure Only", systemImage: "list.bullet")
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
    }

    private func shareWorkoutFile() {
        guard let fileURL = WorkoutSharingService.shared.exportWorkout(session: session) else {
            shareErrorMessage = "Could not create a workout file to share."
            return
        }

        presentShareSheet(with: [fileURL])
    }

    private func shareTextSummary(includeData: Bool) {
        let text = generateShareText(includeData: includeData)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            shareErrorMessage = "There is no workout content to share yet."
            return
        }
        presentShareSheet(with: [text])
    }

    private func presentShareSheet(with items: [Any]) {
        sharePayload = ShareSheetPayload(items: items)
    }
}

// MARK: - Subviews

private struct ShareSheetPayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ExerciseLogRow: View {
    @Environment(\.modelContext) private var modelContext
    let log: ExerciseLog
    let onEdit: (ExerciseLog) -> Void
    
    init(log: ExerciseLog, onEdit: @escaping (ExerciseLog) -> Void) {
        self.log = log
        self.onEdit = onEdit
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(log.exerciseName ?? "Exercise")
                    .font(.headline)
                Spacer()
                Button {
                    onEdit(log)
                } label: {
                    Image(systemName: "pencil.circle.fill")
                        .foregroundStyle(AppTheme.accentColor)
                }
                .accessibilityLabel("Edit set")
            }
            
            if log.isCardio {
                HStack(spacing: 8) {
                    if let duration = log.formattedDuration {
                        Text(duration)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let distance = log.distance, let unit = log.distanceUnit {
                        Text("• \(String(format: "%.2f", distance)) \(unit)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("\(log.displayRepsText) @ \(String(format: "%.1f", log.weight)) \(log.weightUnit)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            // Display notes if present
            if let notes = log.notes, !notes.isEmpty {
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .italic()
                    .padding(.top, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onEdit(log) }
    }
}
