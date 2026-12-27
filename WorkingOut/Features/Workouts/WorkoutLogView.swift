// MARK: - WorkoutLogView

import SwiftData
import SwiftUI

// MARK: - View

struct WorkoutLogView: View {
    // MARK: Properties

    @Environment(\.modelContext) private var modelContext
    @AppStorage(AppTheme.storageKey) private var appTheme: AppThemeOption = .appDefault
    @Query(sort: [SortDescriptor<WorkoutSession>(\.date, order: .reverse)]) private var workoutSessions: [WorkoutSession]
    @Query private var plannedSessions: [PlannedSession]
    @Query private var trainingPlans: [TrainingPlan]
    @State private var newSessionToOpen: WorkoutSession? = nil
    @State private var pastSessionID: UUID? = nil
    @State private var newlyCreatedSessionID: UUID? = nil
    @State private var isEditing: Bool = false
    @State private var showTemplates: Bool = false
    @State private var showWorkoutActions: Bool = false
    @AppStorage("weightUnit") private var preferredWeightUnit = "lbs"
    
    // Filters
    private enum TimeRange: String, CaseIterable, Identifiable {
        case days7 = "7 Days"
        case month1 = "1 Month"
        case months6 = "6 Months"
        case year1 = "1 Year"
        var id: String { rawValue }
        var days: Int {
            switch self {
            case .days7: return 7
            case .month1: return 30
            case .months6: return 180
            case .year1: return 365
            }
        }
    }
    @State private var selectedCategory: String = "All"
    @State private var selectedRange: TimeRange = .days7
    @State private var selectedChartDate: Date? = nil
    @State private var lockedChartDate: Date? = nil // Keeps summary open until X is clicked
    @State private var pendingDeleteSession: WorkoutSession? = nil
    @State private var showDeleteConfirm: Bool = false
    @State private var saveErrorMessage: String? = nil
    @State private var quickViewSession: WorkoutSession? = nil
    @State private var historySearchText: String = ""
    @State private var historyRange: HistoryRange = .all
    @State private var historyCategory: String? = nil
    @State private var historyRevision = 0
    @State private var lastWearableSyncAt: Date? = nil
    
    // Dynamic chart domain
    private var last7DaysDomain: ClosedRange<Date> {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let days = max(1, selectedRange.days - 1)
        let start = cal.date(byAdding: .day, value: -days, to: todayStart) ?? todayStart
        let end = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
        return start...end
    }

    // MARK: Body

    var body: some View {
        let _ = trainingPlans.map(\.updatedAt)
        let historySessions = filteredWorkoutSessions
        let planned = CoachPlannedActivities(plannedSessions, kind: .workouts)

        ScrollView {
            VStack(spacing: 16) {
                    CoachPlannedActivityCard(kind: .workouts, projection: planned)
                    // Empty-state tile similar to Weight tab
                    if workoutSessions.isEmpty && planned.sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ContentUnavailableView(
                                "No workouts yet",
                                systemImage: "dumbbell.fill",
                                description: Text("Start from scratch or choose a saved template.")
                            )
                            .frame(maxWidth: .infinity, minHeight: 180)

                            Button {
                                addWorkoutSession()
                            } label: {
                                Label("Start First Workout", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                showTemplates = true
                            } label: {
                                Label("Choose Template", systemImage: "doc.text")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .floatingTile()
                    }
                    // Total Weight Lifted per Day Chart Tile
                    if !workoutSessions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            // Filters above the chart
                            HStack(spacing: 8) {
                                Menu {
                                    WorkoutCategoryOptions(selection: $selectedCategory)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "line.3.horizontal.decrease.circle")
                                        Text(selectedCategory)
                                    }
                                    .padding(8)
                                    .background(AppTheme.secondaryBackgroundColor)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }

                                Menu {
                                    ForEach(TimeRange.allCases) { r in
                                        Button(r.rawValue) { selectedRange = r }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "calendar")
                                        Text(selectedRange.rawValue)
                                    }
                                    .padding(8)
                                    .background(AppTheme.secondaryBackgroundColor)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                            Text("Total Weight Lifted per Day")
                                .font(.headline)
                                .foregroundStyle(AppTheme.textColor)
                            WorkoutVolumeChartSection(
                                preferredWeightUnit: preferredWeightUnit,
                                xDomain: last7DaysDomain,
                                selectedCategory: selectedCategory,
                                rangeDescription: rangeDescription,
                                selectedChartDate: $selectedChartDate,
                                lockedChartDate: $lockedChartDate,
                                workoutSessions: workoutSessions
                            )
                        }
                        .floatingTile()
                    }

                    if !workoutSessions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "figure.strengthtraining.traditional")
                                    .foregroundStyle(AppTheme.textColor)
                                Text("Workout History")
                                    .font(.headline)
                            }

                            HistoryFilterBar(
                                searchText: $historySearchText,
                                selectedRange: $historyRange,
                                selectedCategory: $historyCategory,
                                resultCount: historySessions.count,
                                searchPrompt: "Search workouts or exercises",
                                accessibilityIdentifier: "workouts.history.filters"
                            )

                            if historySessions.isEmpty {
                                HistoryNoResultsView(
                                    title: "No Matching Workouts",
                                    message: "Try another exercise, title, or date range.",
                                    accessibilityIdentifier: "workouts.history.no_results",
                                    clearFilters: clearWorkoutHistoryFilters
                                )
                            } else {
                                // Keep the first swipe from faulting in exercise logs during layout.
                                // Only the first screenful is eager, even with years of history.
                                let firstPage = historySessions.prefix(12)
                                VStack(spacing: 0) {
                                    historyRows(firstPage)
                                    LazyVStack(spacing: 0) {
                                        historyRows(historySessions.dropFirst(firstPage.count))
                                    }
                                }
                            }
                        }
                        .floatingTile(showsShadow: false)
                    }
                }
                .padding(.horizontal, AppTheme.padding)
                .padding(.top)
        }
        .accessibilityIdentifier("workouts.ready")
        .task {
            let now = Date()
            if let last = lastWearableSyncAt, now.timeIntervalSince(last) < 60 { return }
            lastWearableSyncAt = now
            await WearableWorkoutInboxService.sync(context: modelContext)
        }
        .onReceive(NotificationCenter.default.publisher(for: .healthKitWorkoutsDidChange)) { _ in
            Task { await WearableWorkoutInboxService.sync(context: modelContext) }
        }
        .onAppear(perform: refreshActiveHistorySearch)
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in refreshActiveHistorySearch() }
        .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange).receive(on: RunLoop.main)) { _ in refreshActiveHistorySearch() }
        .appBackground(AppTheme.gradientWorkouts)
            .foregroundColor(AppTheme.textColor)
            .navigationTitle("Workouts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(AppTheme.toolbarColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        NavigationLink {
                            WearableInboxView()
                        } label: {
                            WearableInboxLabel()
                        }
                        .accessibilityIdentifier("workouts.wearableInbox")

                        Button(action: { showTemplates = true }) {
                            Label("Templates", systemImage: "doc.text.fill")
                                .foregroundStyle(AppTheme.toolbarButtonColor)
                        }

                        Button {
                            showWorkoutActions = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .imageScale(.large)
                                .foregroundStyle(AppTheme.toolbarButtonColor)
                                .accessibilityLabel("Add Workout")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { isEditing.toggle() }) {
                        Text(isEditing ? "Done" : "Edit")
                            .font(.headline)
                            .foregroundStyle(AppTheme.toolbarButtonColor)
                    }
                }
            }
            .sheet(isPresented: $showTemplates) {
                NavigationStack {
                    WorkoutTemplateListView { session in
                        newlyCreatedSessionID = session.id
                        pastSessionID = nil
                        newSessionToOpen = session
                    }
                }
            }
            .sheet(isPresented: $showWorkoutActions) {
                QuickActionSheet(
                    title: "Workout Actions",
                    actions: [
                        QuickActionSheetAction(
                            id: "workout.start-now",
                            title: "Start now",
                            subtitle: "Create a new workout session.",
                            systemImage: "play.fill",
                            accessibilityIdentifier: "workouts.action.start_now",
                            handler: addWorkoutSession
                        ),
                        QuickActionSheetAction(
                            id: "workout.log-past",
                            title: "Log past activity",
                            subtitle: "Create a workout with an editable date.",
                            systemImage: "calendar",
                            accessibilityIdentifier: "workouts.action.log_past",
                            handler: addPastWorkoutSession
                        ),
                        QuickActionSheetAction(
                            id: "workout.use-template",
                            title: "Use template",
                            subtitle: "Choose from saved workout templates.",
                            systemImage: "doc.text",
                            accessibilityIdentifier: "workouts.action.use_template",
                            handler: { showTemplates = true }
                        )
                    ]
                )
            }
            .sheet(item: $quickViewSession) { session in
                WorkoutQuickViewSheet(
                    session: session,
                    preferredWeightUnit: preferredWeightUnit
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .navigationDestination(for: WorkoutSession.self) { session in
                WorkoutSessionDetailView(session: session)
            }
            .navigationDestination(item: $newSessionToOpen) { session in
                WorkoutSessionDetailView(
                    session: session,
                    allowDateEdit: session.id == pastSessionID,
                    isNewSession: session.id == newlyCreatedSessionID
                )
            }
            .alert("Delete Workout?", isPresented: $showDeleteConfirm) {
                Button("Cancel", role: .cancel) { pendingDeleteSession = nil }
                Button("Delete", role: .destructive) {
                    if let session = pendingDeleteSession {
                        withAnimation {
                            do { try CoachDeletionService.detachActual(workoutID: session.id, context: modelContext) }
                            catch { saveErrorMessage = error.localizedDescription; return }
                            modelContext.delete(session)
                            _ = PersistenceSave.commit(
                                modelContext,
                                action: "delete workout session",
                                onFailure: { message in saveErrorMessage = message }
                            )
                        }
                    }
                    pendingDeleteSession = nil
                }
            } message: {
                if let session = pendingDeleteSession {
                    let title = session.title.isEmpty ? session.date.formatted(date: .abbreviated, time: .shortened) : session.title
                    Text("Delete \"\(title)\" and all its exercise logs?")
                }
            }
            .background {
                Color.clear.alert("Save Failed", isPresented: Binding(
                    get: { saveErrorMessage != nil },
                    set: { if !$0 { saveErrorMessage = nil } }
                )) {
                    Button("OK", role: .cancel) { saveErrorMessage = nil }
                } message: {
                    Text(saveErrorMessage ?? "Couldn’t save your changes. Please try again.")
                }
            }
            .id(appTheme) // Force rebuild when theme changes
    }

    // MARK: Actions

    private func addWorkoutSession() {
        let newSession = WorkoutSession()
        modelContext.insert(newSession)
        guard PersistenceSave.commit(
            modelContext,
            action: "create workout session",
            onFailure: { message in saveErrorMessage = message }
        ) else {
            modelContext.delete(newSession)
            return
        }
        // Trigger navigation to the new session's detail view
        newlyCreatedSessionID = newSession.id
        pastSessionID = nil
        newSessionToOpen = newSession
    }

    private func addPastWorkoutSession() {
        let newSession = WorkoutSession()
        modelContext.insert(newSession)
        guard PersistenceSave.commit(
            modelContext,
            action: "create past workout session",
            onFailure: { message in saveErrorMessage = message }
        ) else {
            modelContext.delete(newSession)
            return
        }
        newlyCreatedSessionID = newSession.id
        pastSessionID = newSession.id
        newSessionToOpen = newSession
    }

    private func deleteWorkoutSessions(offsets: IndexSet) {
        withAnimation {
            do {
                for session in offsets.map({ workoutSessions[$0] }) {
                    try CoachDeletionService.detachActual(workoutID: session.id, context: modelContext)
                    modelContext.delete(session)
                }
            } catch { saveErrorMessage = error.localizedDescription; return }
            _ = PersistenceSave.commit(
                modelContext,
                action: "delete workout sessions",
                onFailure: { message in saveErrorMessage = message }
            )
        }
    }

    // MARK: Helpers

    private func historyRows(_ sessions: ArraySlice<WorkoutSession>) -> some View {
        ForEach(sessions) { session in
            let row = WorkoutSessionRowContent(session: session, isEditing: isEditing) {
                pendingDeleteSession = session
                showDeleteConfirm = true
            }
            Group {
                if isEditing {
                    row
                } else {
                    NavigationLink(value: session) { row }
                }
            }
            .padding(.vertical, 8)
            .contextMenu {
                Button {
                    quickViewSession = session
                } label: {
                    Label("Quick View", systemImage: "eye")
                }

                Button(role: .destructive) {
                    pendingDeleteSession = session
                    showDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    pendingDeleteSession = session
                    showDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private var filteredWorkoutSessions: [WorkoutSession] {
        let query = historySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && historyRange == .all {
            return workoutSessions
        }

        let sessions = historyRange == .all ? workoutSessions : workoutSessions.filter { historyRange.contains($0.date) }
        guard !query.isEmpty else { return sessions }
        _ = historyRevision
        return WorkoutHistorySearch.results(in: sessions, matching: query, context: modelContext)
    }

    /// Search asks the store about sets instead of observing each one, so it reruns when history changes.
    private func refreshActiveHistorySearch() {
        guard !historySearchText.isEmpty else { return }
        historyRevision += 1
    }

    private func clearWorkoutHistoryFilters() {
        historySearchText = ""
        historyRange = .all
        historyCategory = nil
    }

    private var rangeDescription: String {
        switch selectedRange {
        case .days7: return "the last 7 days"
        case .month1: return "the last month"
        case .months6: return "the last 6 months"
        case .year1: return "the last year"
        }
    }
}

// Catalog changes only affect the menu. Its labels are sorted after deduplication.
private struct WorkoutCategoryOptions: View {
    @Query private var exerciseDefinitions: [ExerciseDefinition]
    @Binding var selection: String

    var body: some View {
        let groups = Set(exerciseDefinitions.map { $0.muscleGroup.trimmingCharacters(in: .whitespacesAndNewlines) })
        Button("All") { selection = "All" }
        ForEach(groups.filter { !$0.isEmpty }.sorted(), id: \.self) { group in
            Button(group) { selection = group }
        }
    }
}

// Keep inbox observation separate from the workout chart and history filters.
private struct WearableInboxLabel: View {
    @Query(filter: #Predicate<HealthWorkoutInboxItem> {
        $0.statusRaw == "pending" && $0.healthDeletionObservedAt == nil
    })
    private var pendingInboxItems: [HealthWorkoutInboxItem]

    var body: some View {
        let pendingCount = WearableWorkoutInboxService.pendingBadgeCount(for: pendingInboxItems)
        Image(systemName: "tray.fill")
            .foregroundStyle(AppTheme.toolbarButtonColor)
            .overlay(alignment: .topTrailing) {
                if pendingCount > 0 {
                    Text("\(min(pendingCount, 99))")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .frame(minWidth: 15)
                        .background(Color.red)
                        .clipShape(Capsule())
                        .offset(x: 8, y: -8)
                }
            }
            .accessibilityLabel(pendingCount == 0
                ? "Workout Inbox"
                : "Workout Inbox, \(pendingCount) pending")
    }
}

// MARK: - Optimized Workout Session Row Content
private struct WorkoutSessionRowContent: View {
    let session: WorkoutSession
    let isEditing: Bool
    let onDelete: () -> Void

    var body: some View {
        let (exerciseCount, setCount) = WorkoutStatistics.historyCounts(in: session)
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title.isEmpty ? "Workout" : session.title)
                    .font(.headline)
                Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryTextColor)
                if let notes = session.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                        .lineLimit(1)
                }
                Text(
                    "\(exerciseCount) exercise\(exerciseCount == 1 ? "" : "s") • " +
                        "\(setCount) set\(setCount == 1 ? "" : "s")"
                )
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryTextColor)
            }
            .foregroundColor(AppTheme.textColor)
            Spacer(minLength: 8)
            if isEditing {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct WorkoutQuickViewSheet: View {
    let session: WorkoutSession
    let preferredWeightUnit: String

    var body: some View {
        let breakdown = WorkoutStatistics.breakdown(for: session, unit: preferredWeightUnit)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title.isEmpty ? "Workout" : session.title)
                        .font(.title3.weight(.semibold))
                    Text(session.date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }

                HStack(spacing: 12) {
                    quickMetric(title: "Sets", value: "\(breakdown.setCount)")
                    quickMetric(title: "Exercises", value: "\(breakdown.exercises.count)")
                }

                quickMetric(
                    title: "Total Volume",
                    value: String(format: "%.0f %@", breakdown.totalVolume, preferredWeightUnit)
                )

                if let notes = session.notes, !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text(notes)
                    }
                }

                if !breakdown.exercises.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Exercise Breakdown")
                            .font(.headline)

                        ForEach(breakdown.exercises.prefix(6)) { summary in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(summary.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(summary.sets) set\(summary.sets == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondaryTextColor)
                                }

                                Spacer()

                                Text(String(format: "%.0f %@", summary.volume, preferredWeightUnit))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                            }
                            .padding(12)
                            .background(AppTheme.secondaryBackgroundColor)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
            .padding(AppTheme.padding)
        }
        .appBackground(AppTheme.gradientWorkouts)
        .foregroundStyle(AppTheme.textColor)
    }

    @ViewBuilder
    private func quickMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryTextColor)
            Text(value)
                .font(.headline)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.secondaryBackgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Extracted subview to lower type-checking complexity
private struct WorkoutVolumeChartSection: View {
    let preferredWeightUnit: String
    let xDomain: ClosedRange<Date>
    let selectedCategory: String
    let rangeDescription: String
    @Binding var selectedChartDate: Date?
    @Binding var lockedChartDate: Date?
    let workoutSessions: [WorkoutSession]

    private var chartData: (dailyVolume: [(date: Date, value: Double)], groupedVolume: [Date: Double]) {
        let groupedVolume = WorkoutStatistics.dailyVolume(
            newestFirst: workoutSessions, since: xDomain.lowerBound,
            unit: preferredWeightUnit, category: selectedCategory == "All" ? nil : selectedCategory
        )
        let dailyVolume = groupedVolume.map { (date: $0.key, value: $0.value) }.sorted { $0.date < $1.date }
        return (dailyVolume, groupedVolume)
    }

    private func workoutVolumeSummary(dailyVolume: [(date: Date, value: Double)]) -> String {
        let total = WorkoutStatistics.sumFiniteVolumes(dailyVolume.map(\.value))
        guard total > 0 else { return "Log a workout to see your volume trend." }
        let formatted = total.formatted(.number.precision(.fractionLength(0)).grouping(.automatic))
        return "You lifted \(formatted) \(preferredWeightUnit) in \(rangeDescription)."
    }

    var body: some View {
        let data = chartData
        let dailyVolume = data.dailyVolume
        let groupedVolume = data.groupedVolume
        let minV = dailyVolume.lazy.map { $0.value }.min() ?? 0
        let maxV = dailyVolume.lazy.map { $0.value }.max() ?? 0
        let spanV = max(1.0, maxV - minV)
        let padV = max(0.1, spanV * 0.15)
        let yLowerV = max(0, minV - padV)
        let yUpperV = maxV + padV
        let yDomain: ClosedRange<Double> = (yLowerV <= yUpperV) ? (yLowerV...yUpperV) : (0...1)
        let calendar = Calendar.current
        let labelUnit = "Total (\(preferredWeightUnit))"
        let points = dailyVolume.map { DailyActivityPoint(date: $0.date, value: $0.value) }

        VStack(alignment: .leading, spacing: 8) {
            Text(workoutVolumeSummary(dailyVolume: dailyVolume))
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryTextColor)
            ActivityTrendChart(points: points, labelUnit: labelUnit, xDomain: xDomain, yDomain: yDomain,
                               selectedChartDate: $selectedChartDate, lockedChartDate: $lockedChartDate)
                .frame(height: 180)

            // Use locked date to keep summary open until X is clicked
            if let lockedDate = lockedChartDate,
               let selectedPoint = points.first(where: { calendar.isDate($0.date, inSameDayAs: lockedDate) }) {
                let sessionsOnDay = workoutSessions.filter { calendar.isDate($0.date, inSameDayAs: lockedDate) }
                let counts = countsForSessions(sessionsOnDay)

                SelectionSummary(
                    date: lockedDate,
                    valueText: String(format: "%.0f %@", selectedPoint.value, preferredWeightUnit),
                    sessionsOnDay: sessionsOnDay,
                    exerciseCount: counts.exercises,
                    setCount: counts.sets,
                    onClose: { withAnimation(.easeOut(duration: 0.2)) { lockedChartDate = nil; selectedChartDate = nil } }
                )
            }

            let today = calendar.startOfDay(for: Date())
            if let todayVolume = groupedVolume[today] {
                HStack(spacing: 8) {
                    Text(String(format: "%.0f", todayVolume))
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(preferredWeightUnit)
                        .font(.headline)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                    Spacer()
                }
                .padding(.top, 4)
            }
        }
    }

    // Precompute simple counts without nested reduces for better type-checking
    private func countsForSessions(_ sessions: [WorkoutSession]) -> (exercises: Int, sets: Int) {
        var exerciseCount = 0
        var setCount = 0
        for s in sessions {
            let logs = s.exerciseLogs ?? []
            let exerciseNames = Set(logs.map {
                ($0.exerciseName ?? $0.exerciseDefinition?.name ?? "Exercise")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
            })
            exerciseCount += exerciseNames.count
            // Each ExerciseLog represents a single set
            setCount += logs.count
        }
        return (exerciseCount, setCount)
    }
}

// Selection summary view to avoid large inline ViewBuilder
private struct SelectionSummary: View {
    let date: Date
    let valueText: String
    let sessionsOnDay: [WorkoutSession]
    let exerciseCount: Int
    let setCount: Int
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
            }

            Divider().opacity(0.3)

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total Volume")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                    Text(valueText)
                        .font(.title3.bold())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Workouts")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                    Text("\(sessionsOnDay.count)")
                        .font(.title3.bold())
                }
            }

            if !sessionsOnDay.isEmpty {
                Divider().opacity(0.3)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Exercises")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text("\(exerciseCount)")
                            .font(.subheadline.bold())
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total Sets")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text("\(setCount)")
                            .font(.subheadline.bold())
                    }
                }

                ForEach(sessionsOnDay.prefix(2)) { session in
                    HStack(spacing: 8) {
                        Image(systemName: "figure.strengthtraining.traditional")
                            .font(.caption)
                            .foregroundStyle(AppTheme.accentColor)
                        Text(session.title.isEmpty ? session.date.formatted(date: .omitted, time: .shortened) : session.title)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                }

                if sessionsOnDay.count > 2 {
                    Text("+ \(sessionsOnDay.count - 2) more")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
            }
        }
        .padding(12)
        .background(AppTheme.secondaryBackgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .motionAwareTransition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
