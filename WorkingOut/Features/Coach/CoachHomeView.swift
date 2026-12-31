import SwiftUI
import SwiftData

struct CoachHomeView: View {
    private var persistence: PersistenceController { .shared }

    var body: some View {
        Group {
            if persistence.isCoachLocal {
                CoachLocalHomeView()
            } else {
                ContentUnavailableView(
                    "Coach storage is unavailable",
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text(persistence.storageError ?? "Close and reopen the app to retry. Your existing history has been retained.")
                )
            }
        }
        .navigationTitle("Coach")
        .toolbar {
            if persistence.isCoachLocal {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Add Plan", destination: CoachAddPlanView())
                        .accessibilityIdentifier("coach.add_plan.toolbar")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { AIPlannerView() } label: {
                    Label("Ask Coach", systemImage: "sparkles").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("coach.ask")
            }
        }
    }
}

private struct CoachLocalHomeView: View {
    var body: some View {
        CoachTodayView()
            .background(AppTheme.backgroundColor)
            .accessibilityIdentifier("coach.dashboard")
    }
}

enum CoachDate {
    static func civil(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }
    static func date(_ civil: String, timeZone: TimeZone = .current) -> Date {
        let parts = civil.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard parts.count == 3 else { return calendar.startOfDay(for: Date()) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) ?? Date()
    }
}

struct CoachTodayView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TrainingPlan.updatedAt, order: .reverse) private var plans: [TrainingPlan]
    @Query private var occurrences: [PlannedSession]
    @State private var checkIn: CoachCheckInDestination?
    @State private var backupActivity = CoachBackupStatusSection.Activity()
    @AppStorage(CoachBackupReminder.lastExportKey) private var lastExportStored: Double = 0
    @State private var planFromAnotherDevice = false
    /// Plain reference box: mutating it never invalidates `body`, so re-appearance and scene
    /// activation re-checks never force an extra synchronous `today()` render.
    @State private var appearanceTracker = AppearanceTracker()
    @Environment(\.scenePhase) private var scenePhase
    var compact = false

    private final class AppearanceTracker {
        var hasAppeared = false
        /// Plan last shown with the other-device notice; re-resolved through `plans` before use.
        var currentPlanID: PersistentIdentifier?
        var refreshTask: Task<Void, Never>?
    }

    /// Changes whenever Coach records may have been added here: a session's
    /// status changes, a check-in sheet closes, or a backup is exported.
    private struct BackupRefreshKey: Hashable {
        var statuses: [String]; var checkInOpen: Bool; var lastExport: Double
    }
    var body: some View {
        let statuses = _occurrences.fetchError == nil ? occurrences.map(\.status) : []
        let result = Result {
            if let error = _plans.fetchError { throw error }
            _ = plans.map(\.updatedAt)
            return try CoachRepository.today(plans: plans) {
                if let error = _occurrences.fetchError { throw error }
                return occurrences
            }
        }
        Group {
            switch result {
            case .success(let projection):
                if compact { content(projection) }
                else { ScrollView { content(projection).padding().frame(maxWidth: 900).frame(maxWidth: .infinity) } }
            case .failure(let error):
                ContentUnavailableView("Unable to load Coach", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
            }
        }
        .sheet(item: $checkIn) { destination in CoachCheckInView(destination: destination).presentationSizing(.page) }
        .task(id: BackupRefreshKey(statuses: statuses, checkInOpen: checkIn != nil,
                                   lastExport: lastExportStored)) {
            await refreshBackupActivityAsync()
        }
        .onAppear {
            // First appearance is covered by the `.task`s; re-appearances (tab switch back,
            // Settings restore) re-check directly without invalidating `body`.
            if appearanceTracker.hasAppeared {
                scheduleRecheck()
            } else {
                appearanceTracker.hasAppeared = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { scheduleRecheck() }
        }
        .onDisappear {
            appearanceTracker.refreshTask?.cancel()
            appearanceTracker.refreshTask = nil
        }
    }

    /// Re-checks backup counts and the other-device notice; state is assigned only on change.
    private func scheduleRecheck() {
        appearanceTracker.refreshTask?.cancel()
        appearanceTracker.refreshTask = Task { @MainActor in
            await refreshBackupActivityAsync()
            guard !Task.isCancelled else { return }
            if let id = appearanceTracker.currentPlanID, let plan = plans.first(where: { $0.persistentModelID == id }) {
                refreshOtherDeviceNotice(for: plan)
            }
        }
    }

    private func refreshOtherDeviceNotice(for plan: TrainingPlan) {
        let fromOther = (try? CoachRepository(context: modelContext).isFromAnotherDevice(plan)) == true
        if planFromAnotherDevice != fromOther { planFromAnotherDevice = fromOther }
    }

    private func refreshBackupActivityAsync() async {
        guard !compact, CoachPersistence.isLocal(modelContext) else { return }
        let container = modelContext.container
        let since = CoachBackupReminder.date(fromStored: lastExportStored)
        let computed = await Self.backupCounts(in: container, since: since)
        guard !Task.isCancelled else { return }
        if backupActivity != computed {
            backupActivity = computed
        }
    }

    // Keep the caller's priority while using a separate context off the main actor.
    // These counts share the SQLite connection pool with visible Coach queries.
    @concurrent
    private static func backupCounts(in container: ModelContainer, since: Date?) async -> CoachBackupStatusSection.Activity {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return CoachBackupStatusSection.countActivity(in: context, since: since)
    }

    @ViewBuilder private var backupReminder: some View {
        if !compact, CoachBackupReminder.isDue(lastExport: CoachBackupReminder.date(fromStored: lastExportStored),
                                               hasCoachRecords: backupActivity.hasRecords,
                                               newRecordsSinceExport: backupActivity.newSinceExport) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Back up your Coach data", systemImage: "externaldrive.badge.exclamationmark").font(.headline)
                Text("Your Coach data is on this device only. Export a backup in Settings → Backup & Data to keep it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("coach.backup_reminder")
        }
    }

    private func content(_ projection: CoachTodayProjection) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            backupReminder
            if let plan = projection.plan {
                NavigationLink { CoachProgramDetailView(plan: plan) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(plan.title).font(.title2.bold()).foregroundStyle(.primary)
                        Label("View Plan", systemImage: "calendar").font(.subheadline)
                        if planFromAnotherDevice {
                            Text(CoachRepository.otherDeviceNotice).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(Date(), format: .dateTime.weekday(.wide).month().day()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    // Rechecked when the revision or backup export changes; re-appearance and scene
                    // activation re-check via `scheduleRecheck()`, so a restored backup clears the notice.
                    .task(id: "\(plan.currentRevisionID?.uuidString ?? "")-\(lastExportStored)") {
                        appearanceTracker.currentPlanID = plan.persistentModelID
                        refreshOtherDeviceNotice(for: plan)
                    }
                }
                .accessibilityIdentifier("coach.plan.current")
                Text("Today").font(.headline)
                if projection.today.isEmpty { Text("No workouts planned today. Your next sessions are below.").foregroundStyle(.secondary) }
                ForEach(projection.today, id: \.persistentModelID) { CoachSessionRow(session: $0) }
                if !projection.overdue.isEmpty {
                    DisclosureGroup("Overdue · \(projection.overdue.count)") {
                        ForEach(projection.overdue, id: \.persistentModelID) { CoachSessionRow(session: $0) }
                    }
                }
                if !compact, !projection.next.isEmpty {
                    Text("Coming up").font(.headline)
                    ForEach(projection.next, id: \.persistentModelID) { CoachSessionRow(session: $0, showDate: true) }
                }
            } else if let savedPlan = plans.first(where: { $0.currentRevisionID != nil && ["draft", "paused"].contains($0.status) }) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(savedPlan.status == "draft" ? "Your plan is saved" : "Your plan is paused").font(.title2.bold())
                    Text(savedPlan.title).font(.headline)
                    let hasLocalRevision = !planFromAnotherDevice
                    Text(hasLocalRevision
                         ? "Start your plan to see today’s workouts and runs here. You can also find them in the Workouts and Runs tabs."
                         : "This plan’s Coach details are not available on this device. Open the plan for recovery options.")
                        .foregroundStyle(.secondary)
                    NavigationLink { CoachProgramDetailView(plan: savedPlan) } label: {
                        Label(hasLocalRevision ? (savedPlan.status == "draft" ? "Review and Start Plan" : "Review and Resume Plan") : "Review Saved Plan", systemImage: hasLocalRevision ? "play.fill" : "info.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("coach.plan.saved")
                    .task(id: "\(savedPlan.currentRevisionID?.uuidString ?? "")-\(lastExportStored)") {
                        appearanceTracker.currentPlanID = savedPlan.persistentModelID
                        refreshOtherDeviceNotice(for: savedPlan)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your workouts, ready to follow").font(.title2.bold())
                    Text("Add a plan to schedule workouts and runs, then check them off as you go.")
                        .foregroundStyle(.secondary)
                    Text("Coach data is on this device only, not in iCloud or device backups. Export a backup in Settings → Backup & Data to keep it.")
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink { CoachAddPlanView() } label: { Label("Add Plan", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("coach.add_plan")
                }
            }
            if !compact {
                ViewThatFits(in: .horizontal) {
                    HStack { planLinks }
                    VStack(alignment: .leading) { planLinks }
                }
                Divider()
                Text("Daily check-in").font(.headline)
                ViewThatFits(in: .horizontal) {
                    HStack { checkInButtons }
                    VStack(alignment: .leading) { checkInButtons }
                }
                NavigationLink { CoachBodyProgressView() } label: {
                    Label("Weight, waist and photos", systemImage: "figure.stand")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private var planLinks: some View {
        NavigationLink { CoachProgramLibraryView() } label: { Label("Your Plans", systemImage: "calendar") }
            .buttonStyle(.bordered).accessibilityIdentifier("coach.plans.open")
        NavigationLink { CoachProgressView() } label: { Label("Progress", systemImage: "chart.xyaxis.line") }
            .buttonStyle(.bordered).accessibilityIdentifier("coach.progress.open")
    }

    @ViewBuilder private var checkInButtons: some View {
        Button { checkIn = .nutrition(Date()) } label: { Label("Nutrition", systemImage: "fork.knife") }
            .buttonStyle(.bordered).accessibilityIdentifier("coach.nutrition.open")
        Button { checkIn = .recovery(Date()) } label: { Label("Recovery", systemImage: "moon.zzz") }
            .buttonStyle(.bordered).accessibilityIdentifier("coach.recovery.open")
    }
}

enum CoachSessionAvailability: Equatable {
    case checking, available, unavailable(CoachExecutionRecoveryIssue)
}

/// Resolve the dependency graph when a visible row changes or a backup restores
/// local records. Running the fetch outside view construction avoids recursive
/// SwiftUI updates when a session opens its parent plan.
struct CoachSessionAvailabilityCheck: ViewModifier {
    let session: PlannedSession
    @Binding var availability: CoachSessionAvailability
    @Environment(\.modelContext) private var context

    private struct Key: Hashable {
        let sessionID: UUID
        let planID: UUID?
        let revisionID: UUID?
        let executionID: UUID?
        let phaseID: String?
        let status: String
    }

    func body(content: Content) -> some View {
        content
            .task(id: Key(sessionID: session.id, planID: session.plan?.id, revisionID: session.revisionID,
                          executionID: session.executionID, phaseID: session.phaseID, status: session.status)) {
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in
                refresh()
            }
    }

    private func refresh() {
        let result: CoachSessionAvailability
        do {
            result = try CoachRepository.executionRecoveryIssue(for: session, context: context)
                .map(CoachSessionAvailability.unavailable) ?? .available
        } catch {
            result = .unavailable(.planDetails)
        }
        if availability != result { availability = result }
    }
}

struct CoachSessionRow: View {
    @State private var availability = CoachSessionAvailability.checking
    let session: PlannedSession
    var showDate = false

    var body: some View {
        NavigationLink { CoachSessionDetailView(session: session) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).frame(width: 32).foregroundStyle(AppTheme.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title).font(.headline).foregroundStyle(.primary)
                    if showDate {
                        let zone = session.plan.map(CoachRepository.timeZone) ?? .current
                        Text(CoachDate.date(session.currentCivilDate ?? CoachDate.civil(session.scheduledDate, timeZone: zone), timeZone: zone),
                             format: Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: zone))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(status + (session.isOptional ? " · Optional" : "")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: session.status == "completed" ? "checkmark.circle.fill" : "chevron.right")
                    .font(session.status == "completed" ? .title3 : .caption)
                    .foregroundStyle(session.status == "completed" ? Color.green : Color.secondary)
            }
            .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("coach.today.session.\(session.id.uuidString)")
        .modifier(CoachSessionAvailabilityCheck(session: session, availability: $availability))
    }
    private var status: String {
        if case .unavailable = availability { return "Coach details unavailable" }
        switch session.status {
        case "pending": return "Planned"
        case "in_progress": return availability == .available ? "In progress · Resume" : "In progress"
        case "completed": return "Done"
        case "partial": return "Partly completed"
        default: return session.status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
    private var icon: String {
        switch session.activityType {
        case "strength": return "figure.strengthtraining.traditional"
        case "run", "running": return "figure.run"
        case "rest": return "bed.double"
        case "recovery": return "figure.cooldown"
        default: return "figure.mixed.cardio"
        }
    }
}
