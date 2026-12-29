import SwiftUI
import HealthKit
import SwiftData
import MapKit
import CoreLocation
import Charts
import Combine
import CoreData

struct RunLogView: View {
    @Query(CardioCalories.latestWeight) private var latestWeight: [WeightEntry]
    private static let pendingForcedEnrichmentDefaultsKey =
        "healthKit.pendingForcedRunEnrichmentUUIDs"

    private struct RunTrackingRequest: Identifiable {
        let id = UUID()
        let activityType: String
    }

    private enum EnrichmentOutcome {
        case completed
        case retryLater
    }

    @AppStorage(AppTheme.storageKey) private var appTheme: AppThemeOption = .appDefault
    @AppStorage("distanceUnit") private var preferredDistanceUnit: String = "mi"
    @AppStorage("runsLastHealthImportAt") private var runsLastHealthImportAt: Double = 0
    private let launchConfiguration = AppLaunchConfiguration.current

    private struct ChartSessions<Content: View>: View {
        @Query private var sessions: [RunningSession]
        private let content: ([RunningSession]) -> Content

        init(domain: ClosedRange<Date>, activity: String?, @ViewBuilder content: @escaping ([RunningSession]) -> Content) {
            _sessions = Query(RunHistoryStore.chartDescriptor(domain: domain, activity: activity))
            self.content = content
        }

        var body: some View { content(sessions) }
    }

    private struct RunChartSelection: View {
        let daily: [DailyActivityPoint]
        let filteredSessions: [RunningSession]
        let unitLabel: String
        let domain: ClosedRange<Date>
        let yDomain: ClosedRange<Double>
        @State private var selectedChartDate: Date?
        @State private var lockedChartDate: Date?

        var body: some View {
            ActivityTrendChart(
                points: daily,
                labelUnit: "Distance (\(unitLabel))",
                xDomain: domain,
                yDomain: yDomain,
                selectedChartDate: $selectedChartDate,
                lockedChartDate: $lockedChartDate
            )
            .frame(height: 200)

            // Data summary popup when a point is locked (stays until X is clicked)
            if let lockedDate = lockedChartDate,
               let selectedPoint = daily.first(where: { Calendar.current.isDate($0.date, inSameDayAs: lockedDate) }) {
                let selectedDate = lockedDate
                let sessionsOnDay = filteredSessions.filter { Calendar.current.isDate($0.date, inSameDayAs: selectedDate) }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(selectedDate.formatted(date: .abbreviated, time: .omitted))
                            .font(.headline)
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                lockedChartDate = nil
                                selectedChartDate = nil
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(AppTheme.secondaryTextColor)
                        }
                    }

                    Divider().opacity(0.3)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Total Distance")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                            Text(String(format: "%.2f %@", selectedPoint.value, unitLabel))
                                .font(.title3.bold())
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Activities")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                            Text("\(sessionsOnDay.count)")
                                .font(.title3.bold())
                        }
                    }

                    if !sessionsOnDay.isEmpty {
                        Divider().opacity(0.3)

                        ForEach(sessionsOnDay.prefix(3)) { session in
                            let convertedDistance = UnitConverter.distance(session.distance, from: session.distanceUnit, to: unitLabel)
                            HStack(spacing: 8) {
                                Image(systemName: activityIcon(for: session.activityType))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.accentColor)
                                Text(session.hasMeasuredDistance ? "\(String(format: "%.2f", convertedDistance)) \(unitLabel)" : "Distance unavailable")
                                    .font(.subheadline)
                                Text("•")
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                                Text(runTimeText(session.duration))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                            }
                        }

                        if sessionsOnDay.count > 3 {
                            Text("+ \(sessionsOnDay.count - 3) more")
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
    }

    @Environment(\.modelContext) private var modelContext
    @Query private var plannedSessions: [PlannedSession]
    @Query private var trainingPlans: [TrainingPlan]
    @State private var historyPage: [RunningSession] = []
    @State private var locationPageStart = 0
    @State private var historyResultCount = 0
    @State private var totalRunCount = 0

    // Full history is fetched only by reconciliation/import operations, never
    // by the view's render path. Visible rows use RunHistoryStore's fetch limit.
    private func fetchRunningSessions() throws -> [RunningSession] {
        try modelContext.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
    }
    @Query(filter: #Predicate<CardioWorkoutInboxItem> {
        $0.statusRaw == "pending" && $0.healthDeletionObservedAt == nil
    })
    private var pendingCardioInboxItems: [CardioWorkoutInboxItem]
    
    @State private var isEditing: Bool = false
    @State private var locationCache: [PersistentIdentifier: String] = [:]
    @State private var runTrackingRequest: RunTrackingRequest? = nil
    @State private var stepsToday: Int? = nil
    @State private var hasScheduledInitialImport = false
    @State private var pendingEnrichmentUUIDs: Set<String> = []
    @State private var pendingForcedEnrichmentUUIDs: Set<String> = []
    @State private var activeForcedEnrichmentUUIDs: Set<String> = []
    @State private var enrichmentTask: Task<Void, Never>? = nil
    @State private var pendingDeleteSession: RunningSession? = nil
    @State private var showDeleteConfirm: Bool = false
    @State private var navigationSessionId: PersistentIdentifier? = nil
    @State private var showRunActions: Bool = false
    @State private var showPastRunLog: Bool = false
    @State private var saveErrorMessage: String? = nil
    @State private var visibleRunCount: Int = 30
    @State private var hasLoadedInitialHistory: Bool = false
    /// Set when a save/remote change requested a reload; survives disappearance so the next
    /// appearance catches up, and is cleared only by a successful `reloadHistory()`.
    @State private var hasPendingHistoryReload: Bool = false
    @State private var historyReloadTask: Task<Void, Never>? = nil
    @State private var reconcilePlanTask: Task<Void, Never>? = nil
    @State private var lastReconciledRunCount: Int = -1
    @State private var lastReconciledPlanID: UUID? = nil
    @State private var lastStepsFetchAt: Date? = nil
    @State private var healthChangeDebounceTask: Task<Void, Never>? = nil
    @State private var quickViewSession: RunningSession? = nil
    private struct HistoryFilters: Equatable {
        var search = ""
        var range: HistoryRange = .all
        var activity: String?
    }
    @State private var historyFilters = HistoryFilters()
    private let runPageSize: Int = 30
    private let defaultHealthImportLimit: Int = 10
    private let forcedHealthImportLimit: Int = 8
    
    @State private var runSelectedRange: HistoryChartRange = .days7
    @State private var runActivityFilter: String = "All"
    @State private var chartDay = Calendar.current.startOfDay(for: Date())

    private var historyActivityOptions: [HistoryFilterOption] {
        activityFilterOptions().map { label in
            HistoryFilterOption(id: keyForActivity(label), title: label)
        }
    }

    var body: some View {
        let _ = trainingPlans.map(\.updatedAt)
        let visibleHistoryRuns = historyPage
        let canLoadMoreHistoryRuns = historyResultCount > visibleHistoryRuns.count
        let planned = CoachPlannedActivities(plannedSessions, kind: .runs)

        ScrollView {
            VStack(spacing: 16) {
                
                ActiveRunBanner(activityName: activityName, activityIcon: activityIcon) { type in
                    presentRunTracking(for: type)
                }
                CoachPlannedActivityCard(kind: .runs, projection: planned)

                let domain = runSelectedRange.domain(today: chartDay)
                let activity = runActivityFilter == "All" ? nil : keyForActivity(runActivityFilter)
                ChartSessions(domain: domain, activity: activity) { filteredSessions in
                    let summary = RunHistoryStore.chartSummary(filteredSessions, unit: preferredDistanceUnit)
                    let daily = summary.daily
                    let minV = daily.lazy.map(\.value).min() ?? 0
                    let maxV = daily.lazy.map(\.value).max() ?? 0
                    let span = max(1.0, maxV - minV)
                    let pad = max(0.1, span * 0.15)
                    let yLower = max(0, minV - pad)
                    let yUpper = maxV + pad
                    let unitLabel = UnitConverter.canonicalDistanceUnit(preferredDistanceUnit)

                    VStack(alignment: .leading, spacing: 8) {
                        // Filters
                        HStack(spacing: 8) {
                            Menu {
                                Button("All") { runActivityFilter = "All" }
                                ForEach(activityFilterOptions(), id: \.self) { label in
                                    Button(label) { runActivityFilter = label }
                                        .accessibilityIdentifier("runs.chart.activity.\(keyForActivity(label))")
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "line.3.horizontal.decrease.circle")
                                    Text(runActivityFilter)
                                }
                                .padding(8)
                                .background(AppTheme.secondaryBackgroundColor)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .accessibilityIdentifier("runs.chart.activity")

                            HistoryChartMenu(selectedRange: $runSelectedRange)
                        }
                        // Header row with steps count on the right
                        HStack(spacing: 8) {
                            Text("Total Distance Per Day")
                                .font(.headline)
                            Spacer()
                            HStack(spacing: 6) {
                                Image(systemName: "figure.walk")
                                Text("Steps Today \(stepsToday.map { String($0) } ?? "—")")
                                    .monospacedDigit()
                            }
                            .foregroundStyle(AppTheme.textColor)
                        }

                        Text(runDistanceSummary(longest: summary.longest, hasSessions: !daily.isEmpty, unitLabel: unitLabel))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondaryTextColor)

                        if daily.isEmpty && !planned.sessions.isEmpty {
                            Text("No completed activities in this date range. Open a planned session above to begin.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else if daily.isEmpty {
                            VStack(spacing: 10) {
                                ContentUnavailableView(
                                    "No Runs Logged",
                                    systemImage: "figure.run",
                                    description: Text("Start tracking now, log a past activity, or import from Apple Health.")
                                )
                                .frame(maxWidth: .infinity, minHeight: 150)

                                Button {
                                    presentRunTracking(for: "running")
                                } label: {
                                    Label("Start First Run", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)

                                Button {
                                    showPastRunLog = true
                                } label: {
                                    Label("Log Past Run", systemImage: "calendar")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)

                                Button {
                                    importHealthRuns(limit: forcedHealthImportLimit, force: true)
                                } label: {
                                    Label("Check Health Inbox", systemImage: "tray.and.arrow.down")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }
                        } else {
                            RunChartSelection(daily: daily, filteredSessions: filteredSessions,
                                unitLabel: unitLabel, domain: domain,
                                yDomain: yLower <= yUpper ? yLower...yUpper : 0...1)
                        }
                    }
                    .floatingTile()
                }

                    if totalRunCount > 0 {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "figure.run")
                                    .foregroundStyle(AppTheme.textColor)
                                Text("Activity History")
                                    .font(.headline)
                            }

                            HistoryFilterBar(
                                searchText: $historyFilters.search,
                                selectedRange: $historyFilters.range,
                                selectedCategory: $historyFilters.activity,
                                resultCount: historyResultCount,
                                searchPrompt: "Search activities or notes",
                                accessibilityIdentifier: "runs.history.filters",
                                categories: historyActivityOptions
                            )

                            if historyPage.isEmpty {
                                HistoryNoResultsView(
                                    title: "No Matching Activities",
                                    message: "Try another activity, note, or date range.",
                                    accessibilityIdentifier: "runs.history.no_results",
                                    clearFilters: clearRunHistoryFilters
                                )
                            } else {
                                LazyVStack(spacing: 0) {
                                    ForEach(visibleHistoryRuns, id: \.persistentModelID) { session in
                                        let row = RunSessionRowContent(
                                            session: session,
                                            calories: CardioCalories.total(for: session, weight: latestWeight.first),
                                            preferredDistanceUnit: preferredDistanceUnit,
                                            locationName: locationCache[session.persistentModelID],
                                            isEditing: isEditing,
                                            onDelete: {
                                                pendingDeleteSession = session
                                                showDeleteConfirm = true
                                            }
                                        )
                                        Group {
                                            if isEditing {
                                                row
                                            } else {
                                                Button {
                                                    navigationSessionId = session.persistentModelID
                                                } label: {
                                                    row.contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityIdentifier("runs.history.row." + String(describing: session.persistentModelID))
                                                .accessibilityHint("Opens activity details")
                                            }
                                        }
                                        .contentShape(Rectangle())
                                        .onLongPressGesture {
                                            guard !isEditing else { return }
                                            Haptics.playImpact(.light)
                                            quickViewSession = session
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

                                if canLoadMoreHistoryRuns {
                                    Divider().padding(.top, 6).opacity(0.25)

                                    HStack(spacing: 10) {
                                        Text("Showing \(visibleHistoryRuns.count) of \(historyResultCount) activities")
                                            .font(.footnote)
                                            .foregroundStyle(AppTheme.secondaryTextColor)

                                        Spacer()

                                        Button("Load 30 More") {
                                            visibleRunCount += runPageSize
                                            reloadHistory()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .frame(minHeight: 44)
                                    }
                                    .padding(.top, 8)
                                }
                            }
                        }
                        .floatingTile(showsShadow: false)
                        .task(id: historyPage.map(\.persistentModelID)) { await prefetchLocationNames() }
                    }

                    
                }
                .padding(.horizontal, AppTheme.padding)
                .padding(.top)
            }
            .alert("Delete Run?", isPresented: $showDeleteConfirm) {
                Button("Cancel", role: .cancel) { pendingDeleteSession = nil }
                Button("Delete on Device", role: .destructive) {
                    if let session = pendingDeleteSession {
                        deleteRunningSession(session)
                    }
                    pendingDeleteSession = nil
                }
                Button("Delete on Device + Health", role: .destructive) {
                    if let session = pendingDeleteSession { deleteRunningSessionAndHealth(session) }
                    pendingDeleteSession = nil
                }
            } message: {
                Text("Also remove this workout from the Health app?")
            }
            .accessibilityIdentifier("runs.ready")
            .navigationDestination(item: $navigationSessionId) { sessionId in
                if let session = sessionForNavigation(id: sessionId) {
                    RunSessionDetailView(session: session)
                        .onDisappear {
                            navigationSessionId = nil
                        }
                }
            }
            .appBackground(AppTheme.gradientRuns)
            .foregroundColor(AppTheme.textColor)
            .navigationTitle("Runs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
            .tint(AppTheme.accentColor)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { isEditing.toggle() }) {
                        Text(isEditing ? "Done" : "Edit")
                            .font(.headline)
                            .foregroundStyle(AppTheme.toolbarButtonColor)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        NavigationLink {
                            CardioInboxView()
                        } label: {
                            Image(systemName: "tray.fill")
                                .foregroundStyle(AppTheme.toolbarButtonColor)
                                .overlay(alignment: .topTrailing) {
                                    if !pendingCardioInboxItems.isEmpty {
                                        Text("\(min(pendingCardioInboxItems.count, 99))")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(3)
                                            .frame(minWidth: 15)
                                            .background(Color.red)
                                            .clipShape(Capsule())
                                            .offset(x: 8, y: -8)
                                    }
                                }
                                .accessibilityLabel(
                                    pendingCardioInboxItems.isEmpty
                                        ? "Cardio Inbox"
                                        : "Cardio Inbox, \(pendingCardioInboxItems.count) pending"
                                )
                        }
                        .accessibilityIdentifier("runs.cardioInbox")

                        Button {
                            showRunActions = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(AppTheme.toolbarButtonColor)
                                .accessibilityLabel("Track Activity")
                        }
                    }
                }

                
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                refreshHistoryIfNeeded()
            }
            .onAppear {
                refreshHistoryIfNeeded()
                if !launchConfiguration.shouldSkipAutomationSideEffects {
                    HealthKitManager.shared.startWorkoutChangeObservationIfNeeded()
                    restorePersistedForcedEnrichment()
                    if UserDefaults.standard.bool(forKey: "runsPendingHealthImport") {
                        UserDefaults.standard.set(false, forKey: "runsPendingHealthImport")
                        importHealthRuns(limit: forcedHealthImportLimit, force: true, fromObserver: true)
                    }
                    // Permissions are requested in the tracking/import flows
                    // that need them, rather than when browsing run history.
                    fetchTodayStepsIfStale()
                    scheduleInitialHealthImportIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in scheduleDebouncedHistoryReload() }
            .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange).receive(on: RunLoop.main)) { _ in scheduleDebouncedHistoryReload() }
            .onChange(of: historyFilters) {
                visibleRunCount = runPageSize
                reloadHistory()
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthKitWorkoutsDidChange)) { _ in
                scheduleImportForHealthWorkoutUpdate()
            }
            .onDisappear {
                healthChangeDebounceTask?.cancel()
                healthChangeDebounceTask = nil
                historyReloadTask?.cancel()
                historyReloadTask = nil
                reconcilePlanTask?.cancel()
                reconcilePlanTask = nil
            }
            .sheet(item: $runTrackingRequest) { request in
                NavigationStack {
                    RunTrackingProView(activityType: request.activityType)
                        .navigationTitle(activityTitle(for: request.activityType))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
                }
                .id(request.id)
                .appBackground(AppTheme.gradientRuns)
                .foregroundColor(AppTheme.textColor)
                .tint(AppTheme.accentColor)
            }
            .sheet(isPresented: $showPastRunLog) {
                PastRunLogView()
            }
            .sheet(isPresented: $showRunActions) {
                QuickActionSheet(
                    title: "Activity Actions",
                    actions: [
                        QuickActionSheetAction(
                            id: "run.start-now",
                            title: "Start now",
                            subtitle: "Track a run with GPS.",
                            systemImage: "play.fill",
                            accessibilityIdentifier: "runs.action.start_now",
                            handler: { presentRunTracking(for: "running") }
                        ),
                        QuickActionSheetAction(
                            id: "run.log-past",
                            title: "Log past activity",
                            subtitle: "Enter distance, duration, and date manually.",
                            systemImage: "calendar",
                            accessibilityIdentifier: "runs.action.log_past",
                            handler: { showPastRunLog = true }
                        ),
                        QuickActionSheetAction(
                            id: "run.import-health",
                            title: "Check Cardio Inbox",
                            subtitle: "Review and link cardio workouts from Apple Health.",
                            systemImage: "tray.and.arrow.down",
                            accessibilityIdentifier: "runs.action.import_health",
                            handler: { importHealthRuns(limit: forcedHealthImportLimit, force: true) }
                        )
                    ]
                )
            }
            .sheet(item: $quickViewSession) { session in
                RunQuickViewSheet(
                    session: session,
                    calories: CardioCalories.total(for: session, weight: latestWeight.first),
                    preferredDistanceUnit: preferredDistanceUnit,
                    locationName: locationCache[session.persistentModelID]
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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

    private func clearRunHistoryFilters() {
        historyFilters = HistoryFilters()
    }

    private func refreshHistoryIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date())
        let dayChanged = chartDay != today
        if dayChanged { chartDay = today }
        if !hasLoadedInitialHistory || hasPendingHistoryReload || (dayChanged && historyFilters.range != .all) {
            reloadHistory()
        } else if !launchConfiguration.shouldSkipAutomationSideEffects {
            scheduleAssistantPlanReconciliationIfNeeded()
        }
    }

    private func reloadHistory() {
        do {
            let page = try RunHistoryStore.fetch(context: modelContext, search: historyFilters.search,
                range: historyFilters.range, activity: historyFilters.activity, limit: visibleRunCount)
            // Prefer newly revealed rows when extending a page, even if older lookups failed.
            locationPageStart = page.sessions.count > historyPage.count &&
                page.sessions.starts(with: historyPage, by: { $0.persistentModelID == $1.persistentModelID })
                ? historyPage.count : 0
            historyPage = page.sessions
            historyResultCount = page.matchingCount
            totalRunCount = page.totalCount
            // The limit is a requested page size, not the current number of rows.
            visibleRunCount = max(runPageSize, min(visibleRunCount, page.totalCount))
            hasLoadedInitialHistory = true
            hasPendingHistoryReload = false
            if !launchConfiguration.shouldSkipAutomationSideEffects {
                scheduleAssistantPlanReconciliationIfNeeded()
            }
        } catch {
            saveErrorMessage = "Activity history couldn't be loaded. Please try again."
        }
    }

    private func sessionForNavigation(id: PersistentIdentifier) -> RunningSession? {
        try? RunHistoryStore.session(recordID: id, context: modelContext)
    }

    private func sessionForHealthUUID(_ uuid: String) -> RunningSession? {
        try? RunHistoryStore.session(healthUUID: uuid, context: modelContext)
    }

    private func activityTitle(for type: String) -> String {
        switch type {
        case "walking":
            return "Tracking Walk"
        case "hiking":
            return "Tracking Hike"
        case "cycling":
            return "Tracking Ride"
        case "rowing":
            return "Tracking Row"
        case "elliptical":
            return "Tracking Elliptical"
        case "stairStepper", "stairClimbing":
            return "Tracking Stair Climbing"
        default:
            return "Tracking Run"
        }
    }
    
    private func activityFilterOptions() -> [String] {
        ["Running", "Walking", "Hiking", "Cycling", "Rowing", "Elliptical", "Stair Climbing"]
    }

    private func presentRunTracking(for activityType: String) {
        runTrackingRequest = RunTrackingRequest(activityType: activityType)
    }

    private func runDistanceSummary(longest: Double, hasSessions: Bool, unitLabel: String) -> String {
        guard hasSessions else {
            return "Start a run or import from Health to see your distance trend."
        }

        guard longest > 0 else {
            return "Activities logged, but no distance recorded yet."
        }

        let formatted = longest.formatted(.number.precision(.fractionLength(1)))
        return "Longest activity: \(formatted) \(unitLabel)."
    }

    private func keyForActivity(_ label: String) -> String {
        switch label.lowercased() {
        case "running": return "running"
        case "walking": return "walking"
        case "hiking": return "hiking"
        case "cycling": return "cycling"
        case "rowing": return "rowing"
        case "elliptical": return "elliptical"
        case "stair climbing": return "stairClimbing"
        default: return "running"
        }
    }

    private func activityName(for type: String) -> String {
        switch type {
        case "walking":
            return "Walk"
        case "hiking":
            return "Hike"
        case "cycling":
            return "Cycle"
        case "rowing":
            return "Row"
        case "elliptical":
            return "Elliptical"
        case "stairStepper":
            return "Stair Stepper"
        case "stairClimbing":
            return "Stair Climbing"
        default:
            return "Run"
        }
    }
    
    private func deleteRunningSession(_ session: RunningSession, healthRemoved: Bool = false) {
        do {
            try withAnimation { try CoachDeletionService.deleteRun(session, context: modelContext) }
        } catch {
            let message = healthRemoved ? "Removed from Apple Health, but the app record could not be deleted." : "The run could not be deleted."
            saveErrorMessage = "\(message) \(error.localizedDescription)"
        }
    }

    private func deleteRunningSessionAndHealth(_ session: RunningSession) {
        Task { @MainActor in
            do {
                let healthID = session.healthWorkoutUUID
                let runs = try fetchRunningSessions()
                guard !runs.contains(where: { other in
                    other.persistentModelID != session.persistentModelID &&
                    (other.id == session.id || healthID.map { CardioWorkoutInboxService.knownHealthUUIDs(for: other).contains($0) } == true)
                }) else { throw CoachRepositoryError.ambiguousRecord }
                try await HealthKitManager.shared.deleteRun(uuidString: healthID)
                guard session.modelContext != nil, !session.isDeleted, session.healthWorkoutUUID == healthID else {
                    saveErrorMessage = "Removed from Apple Health. The app record changed during deletion."
                    return
                }
                deleteRunningSession(session, healthRemoved: true)
            } catch {
                saveErrorMessage = "The app record was kept. \(error.localizedDescription)"
            }
        }
    }


    private func scheduleDebouncedHistoryReload() {
        hasPendingHistoryReload = true
        historyReloadTask?.cancel()
        historyReloadTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            reloadHistory()
        }
    }

    /// Reconciles once per (run count, active plan) pair. Keyed on the plan's identity, never its
    /// `updatedAt` (which reconciliation itself bumps), so a newly activated plan with an unchanged
    /// run count is still reconciled and reconciliation never re-triggers itself.
    private func scheduleAssistantPlanReconciliationIfNeeded() {
        guard let activePlanID = RunAssistantService.shared.activePlan(context: modelContext)?.id else {
            lastReconciledPlanID = nil
            return
        }
        guard totalRunCount != lastReconciledRunCount || activePlanID != lastReconciledPlanID else { return }
        reconcilePlanTask?.cancel()
        reconcilePlanTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            lastReconciledRunCount = totalRunCount
            lastReconciledPlanID = activePlanID
            reconcileAssistantPlanCompletions()
        }
    }

    private func reconcileAssistantPlanCompletions() {
        guard let activePlan = RunAssistantService.shared.activePlan(context: modelContext) else { return }
        if !RunAssistantService.shared.reconcileCompletions(activePlan: activePlan, context: modelContext) {
            lastReconciledPlanID = nil
        }
    }

    // MARK: - Steps and Calories helpers
    private func fetchTodayStepsIfStale() {
        let now = Date()
        if let last = lastStepsFetchAt, now.timeIntervalSince(last) < 60 { return }
        lastStepsFetchAt = now
        fetchTodaySteps()
    }

    private func fetchTodaySteps() {
        Task { @MainActor in
            do {
                let value = try await HealthKitManager.shared.todayStepCount()
                stepsToday = value
            } catch {
                stepsToday = nil
            }
        }
    }

    // MARK: - HealthKit import
    private func importHealthRuns(limit: Int? = nil, force: Bool = false, fromObserver: Bool = false) {
        guard shouldImportHealthRuns(force: force) else { return }
        let stopsWithoutChanges = fromObserver && !shouldImportHealthRuns(force: false)
        let expectedPurgeGeneration = WearableWorkoutInboxService.localDataPurgeGeneration
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
            expectedPurgeGeneration, context: modelContext
        ) else { return }
        let effectiveLimit = max(1, limit ?? defaultHealthImportLimit)

        Task { @MainActor in
            let result = await CardioWorkoutInboxService.sync(
                context: modelContext,
                pageLimit: effectiveLimit,
                requestAuthorization: force,
                stopsWithoutChanges: stopsWithoutChanges
            )
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                expectedPurgeGeneration, context: modelContext
            ) else { return }
            // Opening Runs before the first Health prompt is a normal state.
            // Leave the refresh due so it can run once the user grants access.
            if !force && result.needsHealthPermission { return }
            if let errorMessage = result.errorMessage {
                saveErrorMessage = "Cardio inbox refresh failed: \(errorMessage)"
            } else if !result.stoppedEarly {
                runsLastHealthImportAt = Date().timeIntervalSince1970
            }
        }
    }

    private func scheduleInitialHealthImportIfNeeded() {
        guard !hasScheduledInitialImport else { return }
        hasScheduledInitialImport = true

        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            importHealthRuns()
        }
    }

    private func scheduleImportForHealthWorkoutUpdate() {
        healthChangeDebounceTask?.cancel()
        healthChangeDebounceTask = Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                UserDefaults.standard.set(false, forKey: "runsPendingHealthImport")
                importHealthRuns(limit: forcedHealthImportLimit, force: true, fromObserver: true)
            }
        }
    }

    private func shouldImportHealthRuns(force: Bool) -> Bool {
        if force { return true }

        // Also due when the clock was set back, or observer syncs would keep stopping early.
        return CardioHealthRefreshPolicy.isDue(
            lastAttempt: Date(timeIntervalSince1970: runsLastHealthImportAt), now: Date(), interval: 60 * 60)
    }

    @MainActor
    private func restorePersistedForcedEnrichment() {
        let persisted = persistedForcedEnrichmentUUIDs()
        guard !persisted.isEmpty else { return }

        // A failed read must not look like "not saved", which would drop pending work.
        guard let linked = try? RunImportStore.savedHealthUUIDs(among: persisted, context: modelContext) else { return }
        if linked != persisted { updatePersistedForcedEnrichmentUUIDs(linked) }

        let retryUUIDs = linked.subtracting(activeForcedEnrichmentUUIDs)
        guard !retryUUIDs.isEmpty else { return }

        scheduleDeferredEnrichment(
            for: Array(retryUUIDs),
            forcing: retryUUIDs
        )
    }

    @MainActor
    private func removePersistedForcedEnrichmentUUID(_ uuid: String) {
        var persisted = persistedForcedEnrichmentUUIDs()
        guard persisted.remove(uuid) != nil else { return }
        updatePersistedForcedEnrichmentUUIDs(persisted)
    }

    private func persistedForcedEnrichmentUUIDs() -> Set<String> {
        Set(
            UserDefaults.standard
                .stringArray(
                    forKey: Self.pendingForcedEnrichmentDefaultsKey
                ) ?? []
        ).filter { !$0.isEmpty }
    }

    private func updatePersistedForcedEnrichmentUUIDs(
        _ uuids: Set<String>
    ) {
        let defaults = UserDefaults.standard
        if uuids.isEmpty {
            defaults.removeObject(
                forKey: Self.pendingForcedEnrichmentDefaultsKey
            )
        } else {
            defaults.set(
                uuids.sorted(),
                forKey: Self.pendingForcedEnrichmentDefaultsKey
            )
        }
    }

    @MainActor
    private func scheduleDeferredEnrichment(
        for uuids: [String],
        forcing forcedUUIDs: Set<String> = []
    ) {
        let expectedPurgeGeneration = WearableWorkoutInboxService.localDataPurgeGeneration
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
            expectedPurgeGeneration, context: modelContext
        ) else { return }
        let schedulableForcedUUIDs = forcedUUIDs
            .subtracting(activeForcedEnrichmentUUIDs)
        for uuid in uuids where
            !uuid.isEmpty &&
            (!forcedUUIDs.contains(uuid) ||
                schedulableForcedUUIDs.contains(uuid)) {
            pendingEnrichmentUUIDs.insert(uuid)
        }
        pendingForcedEnrichmentUUIDs.formUnion(schedulableForcedUUIDs)

        guard enrichmentTask == nil else { return }

        enrichmentTask = Task(priority: .utility) {
            // Let first render/nav settle before detail fetch work starts.
            try? await Task.sleep(nanoseconds: 1_500_000_000)

            let maxPerPass = 2
            var processed = 0

            while processed < maxPerPass {
                if Task.isCancelled { break }

                let next = await MainActor.run { () -> (String, Bool)? in
                    guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                        expectedPurgeGeneration, context: modelContext
                    ) else { return nil }
                    guard let uuid = pendingEnrichmentUUIDs.first else {
                        return nil
                    }
                    _ = pendingEnrichmentUUIDs.remove(uuid)
                    let forceRefresh =
                        pendingForcedEnrichmentUUIDs.remove(uuid) != nil
                    if forceRefresh {
                        activeForcedEnrichmentUUIDs.insert(uuid)
                    }
                    return (uuid, forceRefresh)
                }
                guard let (nextUUID, forceRefresh) = next else { break }

                let outcome = await enrichRunDetails(
                    forWorkoutUUID: nextUUID,
                    forceHealthMetrics: forceRefresh
                )
                if forceRefresh {
                    await MainActor.run {
                        activeForcedEnrichmentUUIDs.remove(nextUUID)
                        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                            expectedPurgeGeneration, context: modelContext
                        ) else { return }
                        switch outcome {
                        case .completed:
                            removePersistedForcedEnrichmentUUID(nextUUID)
                            // A view activation may have restored the UUID while
                            // this attempt was in flight.
                            pendingEnrichmentUUIDs.remove(nextUUID)
                            pendingForcedEnrichmentUUIDs.remove(nextUUID)
                        case .retryLater:
                            // Leave the durable entry for a later view activation.
                            break
                        }
                    }
                }
                processed += 1
            }

            await MainActor.run {
                enrichmentTask = nil
                guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                    expectedPurgeGeneration, context: modelContext
                ) else { return }
                if !pendingEnrichmentUUIDs.isEmpty {
                    scheduleDeferredEnrichment(for: [])
                }
            }
        }
    }

    private func enrichRunDetails(
        forWorkoutUUID uuid: String,
        forceHealthMetrics: Bool
    ) async -> EnrichmentOutcome {
        let expectedPurgeGeneration = await MainActor.run {
            WearableWorkoutInboxService.localDataPurgeGeneration
        }
        let needs = await MainActor.run { () -> RunEnrichmentNeeds? in
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                expectedPurgeGeneration, context: modelContext
            ) else { return nil }
            return enrichmentNeeds(
                forWorkoutUUID: uuid,
                forceHealthMetrics: forceHealthMetrics
            )
        }
        guard let needs else { return .retryLater }
        guard needs.requiresAnyFetch else { return .completed }

        let workout: HKWorkout
        do {
            guard let fetchedWorkout = try await HealthKitManager.shared
                .workoutForUUID(uuid) else {
                return .retryLater
            }
            workout = fetchedWorkout
        } catch {
            return .retryLater
        }

        var routeData: Data? = nil
        var elevationMetrics: (ascent: Double, descent: Double, min: Double, max: Double)? = nil

        if needs.needsRoute || needs.needsElevation {
            if let locs = try? await HealthKitManager.shared
                .routeLocations(for: workout), !locs.isEmpty {
                let reduced = RunTracker.downsampleRouteForStorage(locs, maxPoints: 1200, minDistance: 0)
                let coords = reduced.map {
                    RunCoordinate(
                        latitude: $0.coordinate.latitude,
                        longitude: $0.coordinate.longitude,
                        altitude: $0.altitude,
                        timestamp: $0.timestamp
                    )
                }
                routeData = try? JSONEncoder().encode(coords)
                elevationMetrics = ElevationCalculator.calculateElevationMetrics(from: coords)
            }
        }

        let calories: Double?
        let avgHeartRate: Double?
        let maxHeartRate: Double?
        let minHeartRate: Double?
        let avgCadence: Double?
        let maxCadence: Double?
        let avgStrideLength: Double?
        let verticalOscillation: Double?
        let groundContactTime: Double?
        let avgPower: Double?
        let maxPower: Double?

        if forceHealthMetrics {
            do {
                calories = try await HealthKitManager.shared
                    .activeEnergyKilocalories(for: workout)
                avgHeartRate = try await HealthKitManager.shared
                    .averageHeartRate(for: workout)
                maxHeartRate = try await HealthKitManager.shared
                    .maxHeartRate(for: workout)
                minHeartRate = try await HealthKitManager.shared
                    .minHeartRate(for: workout)
                avgCadence = try await HealthKitManager.shared
                    .averageCadence(for: workout)
                maxCadence = try await HealthKitManager.shared
                    .maxCadence(for: workout)
                avgStrideLength = try await HealthKitManager.shared
                    .averageStrideLength(for: workout)
                verticalOscillation = try await HealthKitManager.shared
                    .averageVerticalOscillation(for: workout)
                groundContactTime = try await HealthKitManager.shared
                    .averageGroundContactTime(for: workout)
                avgPower = try await HealthKitManager.shared
                    .averagePower(for: workout)
                maxPower = try await HealthKitManager.shared
                    .maxPower(for: workout)
            } catch {
                return .retryLater
            }
        } else {
            calories = needs.needsCalories
                ? (try? await HealthKitManager.shared.activeEnergyKilocalories(for: workout))
                : nil
            avgHeartRate = needs.needsHeartRate
                ? (try? await HealthKitManager.shared.averageHeartRate(for: workout))
                : nil
            maxHeartRate = needs.needsHeartRate
                ? (try? await HealthKitManager.shared.maxHeartRate(for: workout))
                : nil
            minHeartRate = needs.needsHeartRate
                ? (try? await HealthKitManager.shared.minHeartRate(for: workout))
                : nil
            avgCadence = needs.needsCadence
                ? (try? await HealthKitManager.shared.averageCadence(for: workout))
                : nil
            maxCadence = needs.needsCadence
                ? (try? await HealthKitManager.shared.maxCadence(for: workout))
                : nil
            avgStrideLength = needs.needsStrideLength
                ? (try? await HealthKitManager.shared.averageStrideLength(for: workout))
                : nil
            verticalOscillation = needs.needsVerticalOscillation
                ? (try? await HealthKitManager.shared.averageVerticalOscillation(for: workout))
                : nil
            groundContactTime = needs.needsGroundContactTime
                ? (try? await HealthKitManager.shared.averageGroundContactTime(for: workout))
                : nil
            avgPower = needs.needsPower
                ? (try? await HealthKitManager.shared.averagePower(for: workout))
                : nil
            maxPower = needs.needsPower
                ? (try? await HealthKitManager.shared.maxPower(for: workout))
                : nil
        }

        let didCommit = await MainActor.run { () -> Bool in
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                expectedPurgeGeneration, context: modelContext
            ) else { return false }
            guard let session = sessionForHealthUUID(uuid), session.persistentModelID == needs.recordID else {
                return false
            }

            if let calories, calories > 0 { session.calories = calories }

            if needs.needsRoute,
               session.locations.isEmpty,
               let routeData,
               !routeData.isEmpty {
                session.locations = routeData
            }

            if needs.needsHeartRate {
                if let avgHeartRate,
                   forceHealthMetrics || session.avgHeartRate == nil {
                    session.avgHeartRate = avgHeartRate
                }
                if let maxHeartRate,
                   forceHealthMetrics || session.maxHeartRate == nil {
                    session.maxHeartRate = maxHeartRate
                }
                if let minHeartRate,
                   forceHealthMetrics || session.minHeartRate == nil {
                    session.minHeartRate = minHeartRate
                }
            }

            if needs.needsCadence {
                if let avgCadence,
                   forceHealthMetrics || session.avgCadence == nil {
                    session.avgCadence = avgCadence
                }
                if let maxCadence,
                   forceHealthMetrics || session.maxCadence == nil {
                    session.maxCadence = maxCadence
                }
            }
            if needs.needsStrideLength,
               let avgStrideLength,
               forceHealthMetrics || session.avgStrideLength == nil {
                session.avgStrideLength = avgStrideLength
            }
            if needs.needsVerticalOscillation,
               let verticalOscillation,
               forceHealthMetrics || session.verticalOscillation == nil {
                session.verticalOscillation = verticalOscillation
            }
            if needs.needsGroundContactTime,
               let groundContactTime,
               forceHealthMetrics || session.groundContactTime == nil {
                session.groundContactTime = groundContactTime
            }

            if needs.needsPower {
                if let avgPower,
                   forceHealthMetrics || session.avgPower == nil {
                    session.avgPower = avgPower
                }
                if let maxPower,
                   forceHealthMetrics || session.maxPower == nil {
                    session.maxPower = maxPower
                }
            }

            if needs.needsElevation, let elevationMetrics {
                if session.totalAscent == nil { session.totalAscent = elevationMetrics.ascent }
                if session.totalDescent == nil { session.totalDescent = elevationMetrics.descent }
                if session.minElevation == nil { session.minElevation = elevationMetrics.min }
                if session.maxElevation == nil { session.maxElevation = elevationMetrics.max }
            }

            return PersistenceSave.commit(
                modelContext,
                action: "enrich run details"
            )
        }
        return didCommit ? .completed : .retryLater
    }

    @MainActor
    private func enrichmentNeeds(
        forWorkoutUUID uuid: String,
        forceHealthMetrics: Bool
    ) -> RunEnrichmentNeeds? {
        guard let session = sessionForHealthUUID(uuid) else { return nil }
        return RunEnrichmentNeeds(
            recordID: session.persistentModelID,
            needsCalories: forceHealthMetrics || (session.calories ?? 0) <= 0,
            needsRoute: session.locations.isEmpty,
            needsHeartRate: forceHealthMetrics || session.avgHeartRate == nil || session.maxHeartRate == nil || session.minHeartRate == nil,
            needsCadence: forceHealthMetrics || session.avgCadence == nil || session.maxCadence == nil,
            needsStrideLength: forceHealthMetrics || session.avgStrideLength == nil,
            needsVerticalOscillation: forceHealthMetrics || session.verticalOscillation == nil,
            needsGroundContactTime: forceHealthMetrics || session.groundContactTime == nil,
            needsPower: forceHealthMetrics || session.avgPower == nil || session.maxPower == nil,
            needsElevation: session.totalAscent == nil || session.totalDescent == nil || session.minElevation == nil || session.maxElevation == nil
        )
    }
    
    private func prefetchLocationNames() async {
        guard !launchConfiguration.shouldSkipAutomationSideEffects else { return }
        let sessions = RunHistoryStore.locationCandidates(historyPage.dropFirst(locationPageStart), cached: locationCache)
        await withTaskGroup(of: (PersistentIdentifier, String?).self) { group in
            for session in sessions {
                let id = session.persistentModelID
                let data = session.locations
                guard !data.isEmpty else { continue }
                // Only value snapshots leave the main actor. Validate the whole route
                // before using its first point, including on restored histories.
                group.addTask(priority: .utility) {
                    guard !Task.isCancelled,
                          let route = try? JSONDecoder().decode([RunCoordinate].self, from: data),
                          let first = route.first, !Task.isCancelled else { return (id, nil) }
                    let name = await MapSearchService.shared.reverseAddressName(near: first.cl)
                    return (id, name)
                }
            }
            for await (id, name) in group {
                guard !Task.isCancelled else { return }
                if let name { locationCache[id] = name }
            }
        }
    }
}

private struct RunEnrichmentNeeds {
    let recordID: PersistentIdentifier
    let needsCalories: Bool
    let needsRoute: Bool
    let needsHeartRate: Bool
    let needsCadence: Bool
    let needsStrideLength: Bool
    let needsVerticalOscillation: Bool
    let needsGroundContactTime: Bool
    let needsPower: Bool
    let needsElevation: Bool

    var requiresAnyFetch: Bool {
        needsCalories || needsRoute || needsHeartRate || needsCadence || needsStrideLength || needsVerticalOscillation || needsGroundContactTime || needsPower || needsElevation
    }
}

// MARK: - Optimized Run Session Row Content
private struct RunSessionRowContent: View {
    let session: RunningSession
    let calories: Double
    let preferredDistanceUnit: String
    let locationName: String?
    let isEditing: Bool
    let onDelete: () -> Void
    
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: activityIcon(for: session.activityType))
                .font(.title2)
                .foregroundStyle(AppTheme.accentColor)
                .frame(width: 32)
            
            VStack(alignment: .leading, spacing: 4) {
                Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.headline)
                let distance = session.hasMeasuredDistance ? String(format: "%.1f %@", displayDistance, preferredDistanceUnit) : "Distance unavailable"
                Text("\(distance) • \(String(format: "%.0f", calories)) kcal")
                    .font(.subheadline)
                HStack(spacing: 4) {
                    Text(runTimeText(session.duration))
                    Text("•")
                    Text(runPaceText(session, distance: displayDistance, unit: preferredDistanceUnit))
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryTextColor)
                if let place = locationName, !place.isEmpty {
                    Text(place)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
            }
            .foregroundColor(AppTheme.textColor)
            Spacer(minLength: 8)
            if isEditing {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
            }
        }
    }
    
    private var displayDistance: Double {
        UnitConverter.distance(session.distance, from: session.distanceUnit, to: preferredDistanceUnit)
    }
    
}

private struct RunQuickViewSheet: View {
    let session: RunningSession
    let calories: Double
    let preferredDistanceUnit: String
    let locationName: String?

    private var displayDistance: Double {
        UnitConverter.distance(session.distance, from: session.distanceUnit, to: preferredDistanceUnit)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: activityIcon(for: session.activityType))
                        .font(.title2)
                        .foregroundStyle(AppTheme.accentColor)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(activityTitle(for: session.activityType))
                            .font(.title3.weight(.semibold))
                        Text(session.date.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(AppTheme.secondaryTextColor)
                    }
                }

                HStack(spacing: 12) {
                    QuickMetric(title: "Distance", value: session.hasMeasuredDistance ? String(format: "%.2f %@", displayDistance, preferredDistanceUnit) : "Not available")
                    QuickMetric(title: "Time", value: runTimeText(session.duration))
                }

                HStack(spacing: 12) {
                    QuickMetric(title: "Pace", value: runPaceText(session, distance: displayDistance, unit: preferredDistanceUnit))
                    QuickMetric(title: "Calories", value: "\(String(format: "%.0f", calories)) kcal")
                }

                if let locationName, !locationName.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Location")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text(locationName)
                    }
                }

                if let notes = session.notes, !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text(notes)
                    }
                }
            }
            .padding(AppTheme.padding)
        }
        .appBackground(AppTheme.gradientRuns)
        .foregroundStyle(AppTheme.textColor)
    }

    private func activityTitle(for type: String) -> String {
        switch type {
        case "walking": return "Walk"
        case "hiking": return "Hike"
        case "cycling": return "Ride"
        case "rowing": return "Row"
        case "elliptical": return "Elliptical"
        case "stairStepper", "stairClimbing": return "Stair Climb"
        default: return "Run"
        }
    }
}

// MARK: - Elevation Calculator
struct ElevationCalculator {
    static func calculateElevationMetrics(from coordinates: [RunCoordinate]) -> (ascent: Double, descent: Double, min: Double, max: Double)? {
        calculateElevationMetrics(altitudes: coordinates.compactMap(\.altitude))
    }

    static func calculateElevationMetrics(altitudes: [Double]) -> (ascent: Double, descent: Double, min: Double, max: Double)? {
        guard altitudes.count >= 2 else { return nil }
        
        var totalAscent: Double = 0
        var totalDescent: Double = 0
        var minAlt = altitudes.first!
        var maxAlt = altitudes.first!
        
        // Calculate ascent/descent with smoothing to avoid GPS noise
        let smoothingThreshold: Double = 1.0 // Only count changes > 1m
        
        for i in 1..<altitudes.count {
            let diff = altitudes[i] - altitudes[i-1]
            
            if diff > smoothingThreshold {
                totalAscent += diff
            } else if diff < -smoothingThreshold {
                totalDescent += abs(diff)
            }
            
            minAlt = min(minAlt, altitudes[i])
            maxAlt = max(maxAlt, altitudes[i])
        }
        
        return (ascent: totalAscent, descent: totalDescent, min: minAlt, max: maxAlt)
    }
}

struct RunSessionDetailView: View {
    @Query(CardioCalories.latestWeight) private var latestWeight: [WeightEntry]
    @Environment(\.modelContext) private var modelContext
    let session: RunningSession
    @State private var selectedTab: Int = 0

    private var calories: Double { CardioCalories.total(for: session, weight: latestWeight.first) }
    private let routeDecodePrefix = "⏱️ Run detail"

    // Build map region around the route
    @State private var camera: MapCameraPosition = .automatic

    @State private var decodedCoordinates: [RunCoordinate] = []
    @State private var cachedSegments: [RouteRenderSegment] = []
    @State private var elevationProfile: ElevationProfile?
    // True from the moment a route needs decoding until the background
    // preparation lands, so the tile shows a spinner instead of flashing the
    // "No Route Recorded" empty state.
    @State private var isPreparingRoute: Bool
    @State private var routePreparationTask: Task<Void, Never>? = nil
    @State private var showMap: Bool = false
    @State private var heartRateSamples: [(timestamp: Date, bpm: Double)] = []
    @State private var isLoadingHeartRate: Bool = false
    @State private var detailAppearStart: Date? = nil
    @State private var hasLoggedFirstMapRender = false

    init(session: RunningSession) {
        self.session = session
        _isPreparingRoute = State(initialValue: !session.locations.isEmpty)
    }

    @AppStorage("measurementSystem") private var measurementSystem = "imperial"
    private var speedScale: RouteSpeedScale {
        RouteSpeedScale(activity: session.activityType, metric: measurementSystem == "metric")
    }

    private static func color(for pace: RoutePaceClass) -> Color {
        switch pace {
        case .unknown: return .gray
        case .low: return .blue
        case .medium: return .orange
        case .high: return .red
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Segmented control in glass container
            Picker("View", selection: $selectedTab.animation(.easeInOut(duration: 0.3))) {
                Text("Overview").tag(0)
                Text("Stats").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, AppTheme.padding)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) {
                Divider()
                    .opacity(0.3)
            }
            
            // Content view with animation
            Group {
                if selectedTab == 0 {
                // Overview Tab
                ScrollView {
                    VStack(spacing: 24) {
                        if session.intervalResultsData != nil {
                            NavigationLink("Review structured interval results") { CoachSavedRunResultsView(session: session) }
                        }
                        // Prominent Time & Distance Display
                        HStack(spacing: 40) {
                            VStack(spacing: 4) {
                                Text(runTimeText(session.duration))
                                    .font(.system(size: 36, weight: .bold, design: .rounded))
                                    .foregroundColor(AppTheme.textColor)
                                Text("Time")
                                    .font(.subheadline)
                                    .foregroundColor(AppTheme.textColor.opacity(0.7))
                            }
                            
                            VStack(spacing: 4) {
                                Text(session.hasMeasuredDistance ? String(format: "%.2f", session.distance) : "Not available")
                                    .font(.system(size: 36, weight: .bold, design: .rounded))
                                    .foregroundColor(AppTheme.textColor)
                                Text(session.distanceUnit.uppercased())
                                    .font(.subheadline)
                                    .foregroundColor(AppTheme.textColor.opacity(0.7))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .padding(.top, 8)
                        
                        // Details Tile
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Details")
                            .font(.headline)
                        Text("Date: \(session.date.formatted())")
                        if CardioCalories.hasRecordedValue(session) {
                            Text("Calories: \(String(format: "%.0f", calories)) kcal")
                        } else {
                            Text("Calories (est.): \(String(format: "%.0f", calories)) kcal")
                            Text("Estimates use activity, duration and your latest weight, or 70 kg if unavailable. Actual burn varies.")
                                .font(.footnote)
                                .foregroundStyle(AppTheme.secondaryTextColor)
                        }
                        if let source = session.healthMetricSourceName,
                           !source.isEmpty {
                            Label("Heart-rate data from \(source)", systemImage: "heart.text.square.fill")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.accentColor)
                        }
                        if let notes = session.notes { Text("Notes: \(notes)") }

                    }
                    .floatingTile()

                    // Route Tile (unconditional, with empty state)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Route")
                            .font(.headline)
                        if isPreparingRoute {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 260)
                        } else if !decodedCoordinates.isEmpty {
                            if showMap {
                                Map(position: $camera) {
                                    ForEach(cachedSegments) { seg in
                                        MapPolyline(coordinates: seg.points, contourStyle: .geodesic)
                                            .stroke(Self.color(for: seg.pace), lineWidth: 4)
                                    }
                                    if let start = decodedCoordinates.first?.cl {
                                        Annotation("Start", coordinate: start) { Circle().fill(Color.green).frame(width: 10, height: 10) }
                                    }
                                    if let end = decodedCoordinates.last?.cl {
                                        Annotation("End", coordinate: end) { Circle().fill(Color.red).frame(width: 10, height: 10) }
                                    }
                                }
                                .frame(height: 260)
                                .overlay(alignment: .bottomLeading) {
                                    if cachedSegments.contains(where: { $0.pace != .unknown }) {
                                        let labels = speedScale.labels
                                        HStack(spacing: 8) {
                                            paceLegendItem(color: Self.color(for: .low), label: labels.low)
                                            paceLegendItem(color: Self.color(for: .medium), label: labels.medium)
                                            paceLegendItem(color: Self.color(for: .high), label: labels.high)
                                        }
                                        .font(.caption2)
                                        .padding(8)
                                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                                        .padding(8)
                                    }
                                }
                                .onAppear {
                                    zoomToRoute()
                                    logFirstMapRenderIfNeeded()
                                }
                            } else {
                                ProgressView().frame(height: 260)
                            }
                        } else {
                            ContentUnavailableView("No Route Recorded", systemImage: "map", description: Text("This activity doesn't include route data."))
                                .frame(maxWidth: .infinity, minHeight: 180)
                        }
                    }
                    .floatingTile()
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, AppTheme.padding)
                }
            } else {
                // Stats Tab
                RunStatsView(
                    session: session,
                    calories: calories,
                    fullCoordinates: decodedCoordinates,
                    elevationProfile: elevationProfile,
                    heartRateSamples: heartRateSamples,
                    isLoadingHeartRate: isLoadingHeartRate
                )
            }
        }
        .transition(.opacity)
        }
        .appBackground(AppTheme.gradientRuns)
        .foregroundColor(AppTheme.textColor)
        .navigationTitle(session.activityType == "cycling" ? "Ride Details" : session.activityType == "rowing" ? "Row Details" : "Run Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .onAppear {
            detailAppearStart = Date()
            hasLoggedFirstMapRender = false
            refreshDecodedRouteCaches()
            DispatchQueue.main.async { showMap = true }
            // If we have a Health UUID but no stored route yet, fetch on-demand
            if (session.locations.isEmpty), let uuid = session.healthWorkoutUUID, !uuid.isEmpty {
                let expectedPurgeGeneration = WearableWorkoutInboxService.localDataPurgeGeneration
                Task { @MainActor in
                    guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                        expectedPurgeGeneration, context: modelContext
                    ) else { return }
                    if let locs = try? await HealthKitManager.shared.routeLocationsForUUID(uuid), !locs.isEmpty {
                        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
                            expectedPurgeGeneration, context: modelContext
                        ) else { return }
                        let reduced = RunTracker.downsampleRouteForStorage(locs, maxPoints: 1200, minDistance: 0)
                        guard session.modelContext != nil, !session.isDeleted, session.locations.isEmpty, session.healthWorkoutUUID == uuid else { return }
                        let coords = reduced.map {
                            RunCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                                          altitude: $0.altitude, timestamp: $0.timestamp)
                        }
                        if let data = try? JSONEncoder().encode(coords) {
                            session.locations = data
                            if let elevation = ElevationCalculator.calculateElevationMetrics(from: coords) {
                                session.totalAscent = session.totalAscent ?? elevation.ascent
                                session.totalDescent = session.totalDescent ?? elevation.descent
                                session.minElevation = session.minElevation ?? elevation.min
                                session.maxElevation = session.maxElevation ?? elevation.max
                            }
                            _ = PersistenceSave.commit(modelContext, action: "cache run route from Health")
                            refreshDecodedRouteCaches()
                        }
                    }
                }
            }
            
            // Fetch heart rate samples if this is from HealthKit
            if let uuid = session.preferredMetricWorkoutUUID,
               !uuid.isEmpty,
               heartRateSamples.isEmpty {
                isLoadingHeartRate = true
                Task { @MainActor in
                    do {
                        // Get the HKWorkout from the UUID
                        if let workout = try await HealthKitManager.shared.workoutForUUID(uuid) {
                            let samples = try await HealthKitManager.shared.heartRateSamples(for: workout)
                            heartRateSamples = ChartThinning.thin(samples, time: \.timestamp, value: \.bpm)
                        }
                    } catch {
                        print("Failed to fetch heart rate samples: \(error)")
                    }
                    isLoadingHeartRate = false
                }
            }
        }
        .onChange(of: speedScale) { _, _ in
            refreshDecodedRouteCaches()
        }
        .onChange(of: session.locations) { _, _ in
            refreshDecodedRouteCaches()
        }
        .onDisappear {
            routePreparationTask?.cancel()
        }
    }

    /// Decodes and simplifies the stored route on a background task, then applies
    /// the result on the main actor. Model access happens up front so the
    /// SwiftData object never crosses actors; a newer request cancels any
    /// in-flight one so a stale route cannot overwrite a fresh one.
    private func refreshDecodedRouteCaches() {
        routePreparationTask?.cancel()

        let locations = session.locations
        guard !locations.isEmpty else {
            decodedCoordinates = []
            cachedSegments = []
            elevationProfile = nil
            isPreparingRoute = false
            return
        }

        isPreparingRoute = true
        let startedAt = Date()
        let parameters = RouteRenderParameters(scale: speedScale)
        routePreparationTask = Task { @MainActor in
            let prepared = await Task.detached(priority: .userInitiated) {
                RouteRenderPreparation.make(from: locations, parameters: parameters)
            }.value
            guard !Task.isCancelled else { return }

            decodedCoordinates = prepared.decoded
            cachedSegments = prepared.segments
            elevationProfile = prepared.elevation
            isPreparingRoute = false

            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            print("\(routeDecodePrefix) decode/cache prep: \(elapsedMs)ms (\(prepared.decoded.count) route pts -> \(prepared.simplified.count) map pts)")
        }
    }

    private func logFirstMapRenderIfNeeded() {
        guard !hasLoggedFirstMapRender else { return }
        hasLoggedFirstMapRender = true
        if let detailAppearStart {
            let elapsedMs = Int(Date().timeIntervalSince(detailAppearStart) * 1000)
            print("\(routeDecodePrefix) first map render: \(elapsedMs)ms")
        }
    }
    
    private func zoomToRoute() {
        guard let first = decodedCoordinates.first else { return }
        var minLat = first.latitude
        var maxLat = minLat
        var minLon = first.longitude
        var maxLon = minLon
        for c in decodedCoordinates.dropFirst() {
            minLat = min(minLat, c.latitude)
            maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude)
            maxLon = max(maxLon, c.longitude)
        }
        let span = MKCoordinateSpan(latitudeDelta: max(0.002, (maxLat - minLat) * 1.4),
                                     longitudeDelta: max(0.002, (maxLon - minLon) * 1.4))
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2.0,
                                            longitude: (minLon + maxLon) / 2.0)
        camera = .region(MKCoordinateRegion(center: center, span: span))
    }

    @ViewBuilder
    private func paceLegendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(AppTheme.secondaryTextColor)
        }
    }

}

// MARK: - Run Stats View
struct RunStatsView: View {
    @AppStorage("measurementSystem") private var measurementSystem: String = "imperial"
    let session: RunningSession
    let calories: Double
    let fullCoordinates: [RunCoordinate]
    let elevationProfile: ElevationProfile?
    let heartRateSamples: [(timestamp: Date, bpm: Double)]
    let isLoadingHeartRate: Bool
    
    
    private var usesImperial: Bool { measurementSystem == "imperial" }
    
    private var runDistance: (value: Double, unit: String) {
        UnitConverter.runDistance(session.distance, unit: session.distanceUnit)
    }

    // Calculate splits per mile/km based on actual GPS data
    // Returns: (distance in units, display text, elevation in meters above sea level)
    private var splits: [(distance: Double, pace: String, elevation: Double?)] {
        // Validate basic session data first
        guard session.hasMeasuredDistance, runDistance.value > 0,
              session.duration > 0,
              runDistance.value.isFinite,
              session.duration.isFinite else {
            print("⚠️ Invalid session data - distance: \(runDistance.value), duration: \(session.duration)")
            return []
        }
        
        // For very short runs (< 30 seconds), just use fallback
        guard session.duration >= 30 else {
            print("⏱️ Run too short (<30s), using fallback splits")
            return fallbackSplits()
        }
        
        // Check if we have location data
        guard !fullCoordinates.isEmpty else {
            print("📍 No location data, using fallback splits")
            return fallbackSplits()
        }
        print("✅ Decoded \(fullCoordinates.count) coordinates for \(runDistance.value) \(runDistance.unit)")
        
        // Calculate splits from actual route with timestamps
        return calculateSplitsFromRoute(fullCoordinates)
    }
    
    // Restored distances cannot be allowed to allocate an unbounded number of split rows.
    private var completeSplitCount: Int? {
        guard (0...10_000).contains(runDistance.value) else { return nil }
        return Int(runDistance.value)
    }

    // Fallback to average pace if no GPS data available
    private func fallbackSplits() -> [(distance: Double, pace: String, elevation: Double?)] {
        guard let totalUnits = completeSplitCount else { return [] }
        guard totalUnits > 0, runDistance.value > 0, session.duration > 0 else { return [] }
        
        let pace = formatPaceTime(session.duration / runDistance.value)
        var result: [(Double, String, Double?)] = []
        
        for i in 1...totalUnits {
            result.append((Double(i), pace, nil))
        }
        
        return result
    }
    
    // Calculate splits from route coordinates with timestamps
    private func calculateSplitsFromRoute(_ coords: [RunCoordinate]) -> [(distance: Double, pace: String, elevation: Double?)] {
        guard coords.count >= 2,
              runDistance.value > 0,
              session.duration > 0 else {
            print("⚠️ Not enough coords or invalid session data")
            return fallbackSplits() 
        }
        
        let metersPerUnit = runDistance.unit == "mi" ? 1609.34 : 1000.0
        guard let completeUnits = completeSplitCount else { return [] }
        
        // Validate we have at least one complete unit to display
        guard completeUnits > 0 else {
            print("⚠️ No complete units to display")
            return fallbackSplits()
        }
        
        let hasPartial = runDistance.value - Double(completeUnits) >= 0.05 // Show if at least 0.05 units remain
        
        var result: [(Double, String, Double?)] = []
        
        // Check if we have valid timestamps
        guard let firstTimestamp = coords.first?.timestamp,
              let lastTimestamp = coords.last?.timestamp,
              lastTimestamp > firstTimestamp else {
            print("⚠️ Missing or invalid timestamps, using fallback")
            return fallbackSplits()
        }
        
        print("✅ Valid timestamps found, calculating splits for \(completeUnits) complete units")
        
        // Build cumulative distance array
        var cumulativeDistances: [(coord: RunCoordinate, distance: Double)] = [(coords[0], 0.0)]
        cumulativeDistances.reserveCapacity(coords.count)
        var totalDistance = 0.0
        
        for i in 1..<coords.count {
            let prevCoord = coords[i-1]
            let currCoord = coords[i]
            
            // Validate coordinates
            guard prevCoord.latitude.isFinite, prevCoord.longitude.isFinite,
                  currCoord.latitude.isFinite, currCoord.longitude.isFinite,
                  abs(prevCoord.latitude) <= 90, abs(prevCoord.longitude) <= 180,
                  abs(currCoord.latitude) <= 90, abs(currCoord.longitude) <= 180 else {
                print("⚠️ Invalid coordinates at index \(i), skipping")
                continue
            }
            
            let prev = CLLocation(latitude: prevCoord.latitude, longitude: prevCoord.longitude)
            let curr = CLLocation(latitude: currCoord.latitude, longitude: currCoord.longitude)
            let segmentDistance = curr.distance(from: prev)
            
            // Validate segment distance is reasonable
            guard segmentDistance.isFinite, segmentDistance >= 0, segmentDistance < 10000 else {
                print("⚠️ Invalid segment distance: \(segmentDistance)m, skipping")
                continue
            }
            
            totalDistance += segmentDistance
            cumulativeDistances.append((currCoord, totalDistance))
        }
        
        // Make sure we have enough data points
        guard cumulativeDistances.count >= 2 else {
            print("⚠️ Not enough valid coordinates after filtering")
            return fallbackSplits()
        }
        
        // Find split points at each COMPLETE mile/km marker
        var lastSplitTime: Date? = firstTimestamp
        var lastSplitDistance = 0.0
        var splitIndex = cumulativeDistances.startIndex
        
        for splitNum in 1...completeUnits {
            let targetDistance = Double(splitNum) * metersPerUnit
            
            // A sparse GPS segment can cross several markers at the same point.
            while splitIndex < cumulativeDistances.endIndex && cumulativeDistances[splitIndex].distance < targetDistance {
                splitIndex += 1
            }
            guard splitIndex < cumulativeDistances.endIndex else {
                // If we can't find this split point, use average pace
                let timePerUnit = session.duration / runDistance.value
                result.append((Double(splitNum), formatPaceTime(timePerUnit), nil))
                continue
            }
            
            let splitCoord = cumulativeDistances[splitIndex].coord
            let splitDistance = cumulativeDistances[splitIndex].distance
            
            // Calculate time for this split using timestamps
            if let splitTime = splitCoord.timestamp, let lastTime = lastSplitTime, splitTime > lastTime {
                let splitDuration = splitTime.timeIntervalSince(lastTime)
                let splitDistanceMeters = splitDistance - lastSplitDistance
                let splitDistanceUnits = splitDistanceMeters / metersPerUnit
                
                // Validate the split data
                guard splitDuration > 0, 
                      splitDuration < session.duration * 2, // Sanity check
                      splitDistanceUnits > 0,
                      splitDistanceUnits < 2, // Should be close to 1 mile/km
                      splitDuration.isFinite,
                      splitDistanceUnits.isFinite else {
                    print("⚠️ Invalid split \(splitNum): duration=\(splitDuration)s, distance=\(splitDistanceUnits)u")
                    // Use average for this split
                    let timePerUnit = session.duration / runDistance.value
                    result.append((Double(splitNum), formatPaceTime(timePerUnit), splitCoord.altitude))
                    continue
                }
                
                // Calculate pace per unit for this split
                let pacePerUnit = splitDuration / splitDistanceUnits
                result.append((Double(splitNum), formatPaceTime(pacePerUnit), splitCoord.altitude))
                
                lastSplitTime = splitTime
                lastSplitDistance = splitDistance
            } else {
                // No timestamp data for this point, use average
                let timePerUnit = session.duration / runDistance.value
                result.append((Double(splitNum), formatPaceTime(timePerUnit), nil))
            }
        }
        
        // Add partial mile/km at the end if it exists
        if hasPartial, let lastTime = lastSplitTime, let endTime = coords.last?.timestamp, endTime > lastTime {
            let partialDuration = endTime.timeIntervalSince(lastTime)
            guard partialDuration > 0 && partialDuration < session.duration else {
                // Invalid partial duration, skip it
                return result.isEmpty ? fallbackSplits() : result
            }
            let partialTimeStr = formatSplitDuration(partialDuration) // Show actual time, not pace
            
            // Distance marker for partial (e.g., 11.13 for the partial after mile 11)
            result.append((runDistance.value, partialTimeStr, coords.last?.altitude))
        }
        
        return result.isEmpty ? fallbackSplits() : result
    }
    
    private func formatPaceTime(_ seconds: Double) -> String {
        guard let total = Int32(exactly: seconds.rounded()), total >= 0 else { return "—" }
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
    
    private func formatSplitDuration(_ duration: TimeInterval) -> String {
        runTimeText(duration, padMinutes: false)
    }

    private func formatElevation(_ meters: Double) -> String {
        if usesImperial {
            return String(format: "%.0f ft", meters * 3.28084)
        }
        return String(format: "%.0f m", meters)
    }

    private var strideUnitLabel: String {
        usesImperial ? "ft" : "m"
    }

    private func formatStrideValue(_ meters: Double) -> String {
        if usesImperial {
            return String(format: "%.2f", meters * 3.28084)
        }
        return String(format: "%.2f", meters)
    }

    private var verticalOscillationUnitLabel: String {
        usesImperial ? "in" : "cm"
    }

    private func formatVerticalOscillationValue(_ centimeters: Double) -> String {
        if usesImperial {
            return String(format: "%.2f", centimeters / 2.54)
        }
        return String(format: "%.1f", centimeters)
    }
    
    // Average pace
    private var averagePace: String {
        guard session.hasMeasuredDistance, runDistance.value > 0 else { return "N/A" }
        let timePerUnit = session.duration / runDistance.value
        return formatPaceTime(timePerUnit)
    }
    
    // Average speed
    private var averageSpeed: String {
        guard session.hasMeasuredDistance, session.duration > 0 else { return "N/A" }
        let distance = UnitConverter.distance(runDistance.value, from: runDistance.unit, to: usesImperial ? "mi" : "km")
        return String(format: "%.1f %@", distance * 3600 / session.duration, usesImperial ? "mph" : "km/h")
    }
    
    // Calories per mile/km
    private var caloriesPerUnit: String {
        guard session.hasMeasuredDistance, runDistance.value > 0 else { return "N/A" }
        let perUnit = calories / runDistance.value
        return String(format: "%.0f kcal/%@", perUnit, runDistance.unit)
    }
    
    
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Timing & Distance Summary
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.fill")
                            .foregroundStyle(AppTheme.accentColor)
                        Text("Time & Distance")
                            .font(.headline)
                    }
                    
                    LazyVGrid(columns: [
                        GridItem(.flexible(minimum: 150)),
                        GridItem(.flexible(minimum: 150))
                    ], spacing: 12) {
                        StatCard(title: "Duration", value: runTimeText(session.duration), subtitle: "")
                        StatCard(title: "Distance", value: session.hasMeasuredDistance ? String(format: "%.2f", runDistance.value) : "Not available",
                                 subtitle: session.hasMeasuredDistance ? runDistance.unit : "")
                        StatCard(title: "Activity", value: session.activityType.capitalized, subtitle: "")
                        StatCard(title: "Date", value: session.date.formatted(date: .abbreviated, time: .omitted), subtitle: "")
                    }
                }
                .floatingTile()
                .padding(.top, 8)
                
                // Performance Metrics
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundStyle(AppTheme.accentColor)
                        Text("Performance")
                            .font(.headline)
                    }
                    
                    LazyVGrid(columns: [
                        GridItem(.flexible(minimum: 150)),
                        GridItem(.flexible(minimum: 150))
                    ], spacing: 12) {
                        StatCard(title: "Avg Pace", value: averagePace, subtitle: "per \(runDistance.unit)")
                        StatCard(title: "Avg Speed", value: averageSpeed, subtitle: "")
                        StatCard(title: "Calories/Unit", value: caloriesPerUnit, subtitle: "")
                        StatCard(title: "Total Calories", value: String(format: "%.0f kcal", calories), subtitle: "")
                    }
                }
                .floatingTile()
                
                // Power (for running power meters) - only show if data exists
                if session.avgPower != nil || session.maxPower != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(.yellow)
                            Text("Power")
                                .font(.headline)
                        }
                        
                        LazyVGrid(columns: [
                            GridItem(.flexible(minimum: 150)),
                            GridItem(.flexible(minimum: 150))
                        ], spacing: 12) {
                            StatCard(title: "Avg Power", 
                                   value: session.avgPower.map { String(format: "%.0f", $0) } ?? "N/A", 
                                   subtitle: "W")
                            StatCard(title: "Max Power", 
                                   value: session.maxPower.map { String(format: "%.0f", $0) } ?? "N/A", 
                                   subtitle: "W")
                        }
                        
                        Text("Power data from compatible meters (Stryd, Garmin, etc.)")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .padding(.top, 4)
                    }
                    .floatingTile()
                }
                
                // Heart Rate - only show if data exists
                if session.avgHeartRate != nil || session.maxHeartRate != nil || session.minHeartRate != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(.red)
                            Text("Heart Rate")
                                .font(.headline)
                        }
                        
                        LazyVGrid(columns: [
                            GridItem(.flexible(minimum: 150)),
                            GridItem(.flexible(minimum: 150))
                        ], spacing: 12) {
                            StatCard(title: "Avg HR", 
                                   value: session.avgHeartRate.map { String(format: "%.0f", $0) } ?? "N/A", 
                                   subtitle: "bpm")
                            StatCard(title: "Max HR", 
                                   value: session.maxHeartRate.map { String(format: "%.0f", $0) } ?? "N/A", 
                                   subtitle: "bpm")
                            StatCard(title: "Min HR", 
                                   value: session.minHeartRate.map { String(format: "%.0f", $0) } ?? "N/A", 
                                   subtitle: "bpm")
                            StatCard(title: "HR Range", 
                                   value: session.maxHeartRate != nil && session.minHeartRate != nil ? 
                                   String(format: "%.0f", session.maxHeartRate! - session.minHeartRate!) : "N/A", 
                                   subtitle: "bpm")
                        }
                        
                        Text("Heart rate from Apple Watch or compatible chest strap")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .padding(.top, 4)
                    }
                    .floatingTile()
                }
                
                // Elevation - only show if meaningful data exists (not just zeros)
                if (session.totalAscent ?? 0) > 0 || (session.totalDescent ?? 0) > 0 || 
                   (session.minElevation ?? 0) != 0 || (session.maxElevation ?? 0) != 0 {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "mountain.2.fill")
                                .foregroundStyle(AppTheme.accentColor)
                            Text("Elevation")
                                .font(.headline)
                        }
                        
                        LazyVGrid(columns: [
                            GridItem(.flexible(minimum: 150)),
                            GridItem(.flexible(minimum: 150))
                        ], spacing: 12) {
                            StatCard(title: "Total Ascent", 
                                   value: session.totalAscent.map { formatElevation($0) } ?? "N/A", 
                                   subtitle: "")
                            StatCard(title: "Total Descent", 
                                   value: session.totalDescent.map { formatElevation($0) } ?? "N/A", 
                                   subtitle: "")
                            StatCard(title: "Min Elevation", 
                                   value: session.minElevation.map { formatElevation($0) } ?? "N/A", 
                                   subtitle: "")
                            StatCard(title: "Max Elevation", 
                                   value: session.maxElevation.map { formatElevation($0) } ?? "N/A", 
                                   subtitle: "")
                        }
                        
                        Text("Elevation calculated from GPS altitude data (requires physical device with GPS)")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .padding(.top, 4)
                    }
                    .floatingTile()
                }
                
                // Running Dynamics - only show if data exists
                if session.avgCadence != nil || session.maxCadence != nil || session.avgStrideLength != nil
                    || session.verticalOscillation != nil || session.groundContactTime != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "figure.run")
                                .foregroundStyle(AppTheme.accentColor)
                            Text("Running Dynamics")
                                .font(.headline)
                        }
                        
                        VStack(alignment: .leading, spacing: 8) {
                            if let avgCadence = session.avgCadence {
                                DynamicRow(label: "Avg Cadence", value: String(format: "%.0f", avgCadence), unit: "spm")
                                Divider().opacity(0.2)
                            }
                            if let maxCadence = session.maxCadence {
                                DynamicRow(label: "Max Cadence", value: String(format: "%.0f", maxCadence), unit: "spm")
                                Divider().opacity(0.2)
                            }
                            if let avgStride = session.avgStrideLength {
                                DynamicRow(label: "Avg Stride Length", value: formatStrideValue(avgStride), unit: strideUnitLabel)
                                Divider().opacity(0.2)
                            }
                            if let vertOsc = session.verticalOscillation {
                                DynamicRow(label: "Vertical Oscillation", value: formatVerticalOscillationValue(vertOsc), unit: verticalOscillationUnitLabel)
                                Divider().opacity(0.2)
                            }
                            if let gct = session.groundContactTime {
                                DynamicRow(label: "Ground Contact Time", value: String(format: "%.0f", gct), unit: "ms")
                            }
                        }
                        
                        Text("Running dynamics from Apple Watch Series 6+ or compatible devices")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                            .padding(.top, 4)
                    }
                    .floatingTile()
                }
                
                // Elevation Chart
                if let elevationProfile {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "mountain.2.fill")
                                .foregroundStyle(.green)
                            Text("Elevation Profile")
                                .font(.headline)
                        }
                        
                        Chart {
                            ForEach(elevationProfile.points) { coord in
                                LineMark(
                                    x: .value("Time", coord.timestamp!),
                                    y: .value("Elevation", coord.altitude!)
                                )
                                .foregroundStyle(.green.gradient)
                                .interpolationMethod(.catmullRom)
                            }
                            
                            AreaMark(
                                x: .value("Time", elevationProfile.start),
                                yStart: .value("Min", elevationProfile.minimum),
                                yEnd: .value("Max", elevationProfile.maximum)
                            )
                            .foregroundStyle(.green.opacity(0.1))
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let elevation = value.as(Double.self) {
                                        Text("\(elevation.formatted(.number.precision(.fractionLength(0))))m")
                                    }
                                }
                            }
                        }
                        .chartXAxis {
                            AxisMarks { _ in
                                AxisGridLine()
                            }
                        }
                        .frame(height: 180)
                    }
                    .floatingTile()
                }
                
                // Heart Rate Chart
                if !heartRateSamples.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(.red)
                            Text("Heart Rate Profile")
                                .font(.headline)
                            Spacer()
                            if let avg = session.avgHeartRate {
                                Text("Avg: \(avg.formatted(.number.precision(.fractionLength(0)))) bpm")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Chart {
                            ForEach(Array(heartRateSamples.enumerated()), id: \.offset) { _, sample in
                                LineMark(
                                    x: .value("Time", sample.timestamp),
                                    y: .value("BPM", sample.bpm)
                                )
                                .foregroundStyle(.red.gradient)
                                .interpolationMethod(.catmullRom)
                            }
                            
                            if let minBPM = heartRateSamples.map({ $0.bpm }).min(),
                               let maxBPM = heartRateSamples.map({ $0.bpm }).max() {
                                AreaMark(
                                    x: .value("Time", heartRateSamples.first?.timestamp ?? Date()),
                                    yStart: .value("Min", minBPM),
                                    yEnd: .value("Max", maxBPM)
                                )
                                .foregroundStyle(.red.opacity(0.1))
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let bpm = value.as(Double.self) {
                                        Text("\(bpm.formatted(.number.precision(.fractionLength(0))))")
                                    }
                                }
                            }
                        }
                        .chartXAxis {
                            AxisMarks { _ in
                                AxisGridLine()
                            }
                        }
                        .frame(height: 180)
                    }
                    .floatingTile()
                } else if isLoadingHeartRate {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(.red)
                            Text("Heart Rate Profile")
                                .font(.headline)
                        }
                        ProgressView()
                            .frame(height: 180)
                    }
                    .floatingTile()
                }
                
                // Split Times
                let splitRows = splits
                if !splitRows.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "list.number")
                                .foregroundStyle(AppTheme.accentColor)
                            Text("Splits")
                                .font(.headline)
                        }
                        
                        ForEach(splitRows.indices, id: \.self) { index in
                            let split = splitRows[index]
                            SplitRow(
                                distance: split.distance,
                                timeOrPace: split.pace,
                                elevation: split.elevation,
                                distanceUnit: runDistance.unit,
                                isSlower: isSplitSlowerThanAverage(split.pace),
                                totalDistance: runDistance.value
                            )
                            
                            if index < splitRows.count - 1 {
                                Divider().opacity(0.2)
                            }
                        }
                    }
                    .floatingTile()
                    .padding(.bottom, 80) // Extra padding to avoid tab bar overlap
                }
            }
            .padding(.horizontal, AppTheme.padding)
        }
    }
    
    // Compare a split pace with the average pace
    private func isSplitSlowerThanAverage(_ paceString: String) -> Bool? {
        // Convert pace strings "MM:SS" to seconds
        let components = paceString.split(separator: ":")
        guard components.count == 2,
              let mins = Int(components[0]),
              let secs = Int(components[1]) else {
            return nil
        }
        let splitSeconds = Double(mins * 60 + secs)
        
        // Get average pace in seconds
        guard runDistance.value > 0 else { return nil }
        let avgPaceSeconds = session.duration / runDistance.value
        
        // Return true if split is slower (more seconds per unit)
        return splitSeconds > avgPaceSeconds
    }
}

// MARK: - Supporting Views
private struct StatCard: View {
    let title: String
    let value: String
    let subtitle: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryTextColor)
            
            Text(value)
                .font(.title3)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            
            // Always show subtitle space to maintain consistent height
            Group {
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                } else {
                    Text(" ")
                        .font(.caption2)
                        .foregroundStyle(.clear)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .padding(12)
        .background(AppTheme.secondaryBackgroundColor.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}


private struct DynamicRow: View {
    let label: String
    let value: String
    let unit: String
    
    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            HStack(spacing: 4) {
                Text(value)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryTextColor)
            }
        }
    }
}

private struct SplitRow: View {
    let distance: Double // Actual distance value (e.g., 1.0, 2.0, or 11.13)
    let timeOrPace: String // Either pace (MM:SS/unit) or actual time for partials
    let elevation: Double? // Altitude in meters above sea level
    let distanceUnit: String
    let isSlower: Bool?
    let totalDistance: Double
    
    // Check if this is a partial segment (last segment with fractional distance)
    private var isPartial: Bool {
        partialDistance >= 0.05 && distance >= totalDistance - 0.01
    }

    private var splitNumber: Int {
        return Int(exactly: distance.rounded(.towardZero)) ?? 0
    }
    
    private var partialDistance: Double {
        return distance - floor(distance)
    }
    
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Split number badge or partial indicator
            ZStack {
                Circle()
                    .fill(isPartial ? .orange.opacity(0.2) : AppTheme.accentColor.opacity(0.2))
                    .frame(width: 36, height: 36)
                if isPartial {
                    Text("+")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                } else {
                    Text("\(max(1, splitNumber))")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(AppTheme.accentColor)
                }
            }
            
            VStack(alignment: .leading, spacing: 2) {
                if isPartial {
                    // Show partial distance (e.g., "0.13 mi")
                    Text(String(format: "%.2f %@", partialDistance, distanceUnit))
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.orange)
                } else {
                    // Show full mile/km (e.g., "Mile 1")
                    Text("\(distanceUnit == "mi" ? "Mile" : "Km") \(splitNumber)")
                        .font(.subheadline)
                        .fontWeight(.medium)
                }
                
                if let elevation = elevation {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.caption2)
                        Text(String(format: "%.0f m", elevation))
                            .font(.caption)
                    }
                    .foregroundStyle(AppTheme.secondaryTextColor)
                }
            }
            
            Spacer()
            
            // Pace with indicator (or actual time for partials)
            HStack(spacing: 6) {
                if isPartial {
                    // Show actual time for partial segment
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(timeOrPace)
                            .font(.title3)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                        Text("time")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                    }
                } else {
                    // Show pace for full segments
                    Text(timeOrPace)
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    
                    // Indicator if faster or slower than average
                    if let isSlower = isSlower {
                        Image(systemName: isSlower ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.caption)
                            .foregroundStyle(isSlower ? .red.opacity(0.7) : .green.opacity(0.7))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private func activityIcon(for type: String) -> String {
    switch type {
    case "walking": return "figure.walk"
    case "hiking": return "figure.hiking"
    case "cycling": return "bicycle"
    case "rowing": return "figure.rower"
    case "elliptical": return "figure.core.training"
    case "stairStepper", "stairClimbing": return "figure.stairs"
    default: return "figure.run"
    }
}

private func runPaceText(_ session: RunningSession, distance: Double, unit: String) -> String {
    guard session.hasMeasuredDistance, distance > 0, session.duration > 0 else { return "—" }
    guard let total = Int32(exactly: (session.duration / distance).rounded()) else { return "—" }
    return String(format: "%d:%02d/%@", total / 60, total % 60, unit)
}

private func runTimeText(_ duration: TimeInterval, padMinutes: Bool = true) -> String {
    guard let total = Int32(exactly: duration.rounded(.towardZero)), total >= 0 else { return "—" }
    if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
    return String(format: padMinutes ? "%02d:%02d" : "%d:%02d", total / 60, total % 60)
}
