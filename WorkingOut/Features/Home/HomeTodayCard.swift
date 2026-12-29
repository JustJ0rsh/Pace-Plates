import SwiftData
import SwiftUI

/// The action-first surface at the top of Home.
///
/// Priority is intentionally deterministic: recoverable cardio, the active
/// plan's current/next session, a repeatable workout, then weight check-in.
struct HomeTodayCard: View {
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<RunningPlan> { $0.isActive && !$0.isArchived },
           sort: [SortDescriptor<RunningPlan>(\.updatedAt, order: .reverse)])
    private var runningPlans: [RunningPlan]
    @Query(filter: #Predicate<TrainingPlan> { $0.status == "active" },
           sort: [SortDescriptor<TrainingPlan>(\.updatedAt, order: .reverse)])
    private var trainingPlans: [TrainingPlan]

    @Query(HomeHistory.recentWorkouts) private var recentWorkouts: [WorkoutSession]
    @Query(CardioCalories.latestWeight) private var latestWeight: [WeightEntry]
    @State private var historyRevision = 0
    @State private var reconciledRunCount = 0

    let preferredWeightUnit: String
    let distanceUnit: String
    let runTracker: RunTracker
    let onStartCardio: (String, ScheduledRunTarget?) -> Void
    let onOpenWorkout: (WorkoutSession) -> Void
    let onLogWeight: () -> Void
    let onSaveError: (String) -> Void

    private enum HomePlanSessionTiming {
        case today
        case upcoming
        case overdue
        case unscheduled

        var allowsDisposition: Bool {
            switch self {
            case .today, .overdue:
                return true
            case .upcoming, .unscheduled:
                return false
            }
        }
    }

    private enum HomePlanSessionSource {
        case coach(plan: TrainingPlan, session: PlannedSession)
        case runningAssistant(plan: RunningPlan, session: RunningPlanSession)
    }

    private enum HomePlanMoveSource {
        case coach(date: Date)
        case runningAssistant(restSession: RunningPlanSession)
    }

    private struct HomePlanMoveOption: Identifiable {
        let id: UUID
        let date: Date
        let source: HomePlanMoveSource
    }

    private struct HomePlanSessionCandidate {
        let planName: String
        let sessionName: String
        let scheduleText: String
        let summaryText: String
        let timing: HomePlanSessionTiming
        let icon: String
        let primaryActionTitle: String
        let primaryActionIcon: String
        let moveOptions: [HomePlanMoveOption]
        let source: HomePlanSessionSource
    }

    private var activeRunningPlan: RunningPlan? { runningPlans.first }

    var body: some View {
        let recovering = runTracker.hasRecoverableActivity
        let hasCoach = !recovering && CoachPersistence.isLocal(modelContext)
            && trainingPlans.contains { $0.currentRevisionID != nil }
        let candidate = recovering || hasCoach ? nil : homePlanSessionCandidate
        let hasPlan = hasCoach || candidate != nil
        let _ = historyRevision
        let repeatable = recovering || hasPlan ? nil :
            HomeHistory.repeatableWorkout(recent: recentWorkouts, context: modelContext)
        let badgeText = recovering ? "In Progress" : hasPlan ? "Plan" : repeatable != nil ? "Repeat" : "Check-in"

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Today")
                    .font(.title3.weight(.bold))

                Spacer(minLength: 8)

                Text(badgeText)
                    .accessibilityIdentifier("home.today.badge")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(AppTheme.accentColor.opacity(0.16))
                    .clipShape(Capsule())
            }

            primaryContent(recovering: recovering, hasCoach: hasCoach, candidate: candidate, repeatable: repeatable)
        }
        .floatingTile()
        .task(id: activeRunningPlan?.id) {
            reconciledRunCount = runCount
            reconcileRunningPlanIfNeeded()
        }
        .onReceive(HomeHistory.changes) {
            // Redraw only when the workout to repeat comes from older history.
            if !recentWorkouts.contains(where: HomeHistory.hasSets) { historyRevision += 1 }
            guard activeRunningPlan != nil, runCount != reconciledRunCount else { return }
            reconciledRunCount = runCount
            reconcileRunningPlanIfNeeded()
        }
    }

    @ViewBuilder
    private func primaryContent(recovering: Bool, hasCoach: Bool, candidate: HomePlanSessionCandidate?,
                                repeatable: WorkoutSession?) -> some View {
        if recovering {
            hero(
                icon: activeActivity.icon,
                eyebrow: activeActivityStatus,
                title: "Resume \(activeActivity.name)",
                detail: activeActivitySummary
            )

            Button {
                onStartCardio(runTracker.activityType, nil)
            } label: {
                Label("Resume \(activeActivity.name)", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .frame(minHeight: 44)
            .accessibilityLabel(activeActivityAccessibilityLabel)
            .accessibilityHint("Opens the active activity.")
            .accessibilityIdentifier("home.activeActivity.resume")
        } else if hasCoach {
            CoachTodayView(compact: true)
        } else if let candidate {
            hero(
                icon: candidate.icon,
                eyebrow: "\(candidate.planName) • \(candidate.scheduleText)",
                title: candidate.sessionName,
                detail: candidate.summaryText
            )

            Button {
                startPlanSession(candidate)
            } label: {
                Label(candidate.primaryActionTitle, systemImage: candidate.primaryActionIcon)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("home.today.plan.start")

            if candidate.timing.allowsDisposition || !candidate.moveOptions.isEmpty {
                planOptionsMenu(candidate)
            }
        } else if let workout = repeatable {
            hero(
                icon: "figure.strengthtraining.traditional",
                eyebrow: "Last trained \(workout.date.formatted(date: .abbreviated, time: .omitted))",
                title: workout.title.isEmpty ? "Repeat Workout" : workout.title,
                detail: repeatWorkoutSummary(workout)
            )

            Button {
                repeatWorkout(workout)
            } label: {
                Label("Repeat Workout", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .frame(minHeight: 44)
            .accessibilityIdentifier("home.today.workout.repeat")
        } else {
            hero(
                icon: "scalemass",
                eyebrow: "Daily check-in",
                title: "Log Weight",
                detail: weightCheckInSummary
            )

            Button {
                Haptics.playImpact(.light)
                onLogWeight()
            } label: {
                Label("Log Weight", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .frame(minHeight: 44)
            .accessibilityIdentifier("home.today.weight.log")
        }
    }

    private func hero(
        icon: String,
        eyebrow: String,
        title: String,
        detail: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.accentColor)
                .frame(width: 44, height: 44)
                .background(AppTheme.accentColor.opacity(0.16))
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(eyebrow)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryTextColor)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(AppTheme.textColor)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryTextColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func planOptionsMenu(_ candidate: HomePlanSessionCandidate) -> some View {
        Menu {
            if candidate.timing.allowsDisposition {
                Button {
                    updatePlanSession(candidate, status: "completed")
                } label: {
                    Label("Mark Complete", systemImage: "checkmark.circle")
                }

                Button {
                    updatePlanSession(candidate, status: "skipped")
                } label: {
                    Label("Skip Session", systemImage: "forward.end")
                }
            }

            if !candidate.moveOptions.isEmpty {
                Section("Move Session") {
                    ForEach(candidate.moveOptions) { option in
                        Button {
                            movePlanSession(candidate, to: option)
                        } label: {
                            Label(
                                option.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                                systemImage: "calendar"
                            )
                        }
                    }
                }
            }
        } label: {
            Label("Plan Options", systemImage: "ellipsis.circle")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Complete, skip, or move this planned session.")
        .accessibilityIdentifier("home.today.plan.options")
    }

    // MARK: - Plan adapter

    private var homePlanSessionCandidate: HomePlanSessionCandidate? {
        if let plan = trainingPlans.first,
           let candidate = coachCandidate(for: plan) {
            return candidate
        }

        guard let plan = activeRunningPlan else { return nil }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let pendingSessions = (plan.sessions ?? [])
            .filter { $0.sessionType != "rest" && $0.status == "pending" }

        let todaysSession = pendingSessions
            .filter { session in
                guard let date = session.scheduledDate else { return false }
                return calendar.isDate(date, inSameDayAs: today)
            }
            .sorted { $0.dayIndex < $1.dayIndex }
            .first

        let upcomingSession = pendingSessions
            .filter { ($0.scheduledDate ?? .distantPast) >= tomorrow }
            .sorted { ($0.scheduledDate ?? .distantFuture) < ($1.scheduledDate ?? .distantFuture) }
            .first

        let overdueSession = pendingSessions
            .filter { ($0.scheduledDate ?? .distantFuture) < today }
            .sorted { ($0.scheduledDate ?? .distantPast) > ($1.scheduledDate ?? .distantPast) }
            .first

        let unscheduledSession = pendingSessions
            .filter { $0.scheduledDate == nil }
            .sorted {
                if $0.weekIndex == $1.weekIndex { return $0.dayIndex < $1.dayIndex }
                return $0.weekIndex < $1.weekIndex
            }
            .first

        let selection: (RunningPlanSession, HomePlanSessionTiming)? = {
            if let todaysSession { return (todaysSession, .today) }
            if let upcomingSession { return (upcomingSession, .upcoming) }
            if let overdueSession { return (overdueSession, .overdue) }
            if let unscheduledSession { return (unscheduledSession, .unscheduled) }
            return nil
        }()

        guard let (session, timing) = selection else { return nil }

        let moveOptions = (plan.sessions ?? [])
            .filter { restSession in
                guard restSession.sessionType == "rest",
                      RunAssistantService.canMove(restSession),
                      restSession.weekIndex == session.weekIndex,
                      let restDate = restSession.scheduledDate,
                      let sessionDate = session.scheduledDate
                else { return false }

                return restDate >= today && !calendar.isDate(restDate, inSameDayAs: sessionDate)
            }
            .compactMap { restSession -> HomePlanMoveOption? in
                guard let date = restSession.scheduledDate else { return nil }
                return HomePlanMoveOption(
                    id: restSession.id,
                    date: date,
                    source: .runningAssistant(restSession: restSession)
                )
            }
            .sorted { $0.date < $1.date }

        return HomePlanSessionCandidate(
            planName: plan.name,
            sessionName: planSessionName(session),
            scheduleText: planScheduleText(for: session.scheduledDate, timing: timing),
            summaryText: planSessionSummary(session),
            timing: timing,
            icon: "figure.run",
            primaryActionTitle: "Start Planned Run",
            primaryActionIcon: "play.fill",
            moveOptions: moveOptions,
            source: .runningAssistant(plan: plan, session: session)
        )
    }

    private func coachCandidate(for plan: TrainingPlan) -> HomePlanSessionCandidate? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let session = HomePlanSchedule.session(in: plan, today: today, calendar: calendar, context: modelContext)
        else { return nil }
        let timing: HomePlanSessionTiming = calendar.isDate(session.scheduledDate, inSameDayAs: today)
            ? .today : (session.scheduledDate > today ? .upcoming : .overdue)

        let moveOptions = (1...3).compactMap { offset -> HomePlanMoveOption? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today),
                  !calendar.isDate(date, inSameDayAs: session.scheduledDate) else { return nil }
            return HomePlanMoveOption(id: UUID(), date: date, source: .coach(date: date))
        }

        return HomePlanSessionCandidate(
            planName: plan.title,
            sessionName: session.title,
            scheduleText: planScheduleText(for: session.scheduledDate, timing: timing),
            summaryText: coachSessionSummary(session),
            timing: timing,
            icon: coachIcon(for: session.activityType),
            primaryActionTitle: coachActionTitle(for: session.activityType),
            primaryActionIcon: session.activityType == "recovery" ? "checkmark" : "play.fill",
            moveOptions: moveOptions,
            source: .coach(plan: plan, session: session)
        )
    }

    private func coachIcon(for activityType: String) -> String {
        switch activityType {
        case "run": return "figure.run"
        case "strength": return "dumbbell.fill"
        case "recovery": return "figure.cooldown"
        default: return "figure.mixed.cardio"
        }
    }

    private func coachActionTitle(for activityType: String) -> String {
        switch activityType {
        case "run": return "Start Planned Run"
        case "recovery": return "Finish Recovery"
        default: return "Start Workout"
        }
    }

    private func targetSummary(meters: Double?, seconds: Double?, pace: Double?) -> [String] {
        var parts: [String] = []
        if let meters, meters > 0 {
            let divisor = distanceUnit == "km" ? 1_000.0 : 1_609.344
            parts.append("\((meters / divisor).formatted(.number.precision(.fractionLength(1)))) \(distanceUnit)")
        }
        if let seconds, seconds >= 60, let minutes = Int(exactly: (seconds / 60).rounded()) {
            parts.append("\(minutes) min")
        }
        if let pace, pace > 0 {
            let converted = distanceUnit == "km" ? pace / 1.609_344 : pace
            if let totalSeconds = Int32(exactly: (converted * 60).rounded()) {
                parts.append(String(format: "%d:%02d/%@", totalSeconds / 60, totalSeconds % 60, distanceUnit))
            }
        }
        return parts
    }

    private func coachSessionSummary(_ session: PlannedSession) -> String {
        var parts = targetSummary(meters: session.targetDistanceMeters, seconds: session.targetDurationSeconds,
                                  pace: session.targetPaceMinPerMile)
        if let intensity = session.intensityLevel, !intensity.isEmpty {
            parts.append(intensity.capitalized)
        }
        if parts.isEmpty, let notes = session.notes, !notes.isEmpty {
            parts.append(notes)
        }
        return parts.isEmpty ? "Coach session" : parts.joined(separator: " • ")
    }

    private func planSessionName(_ session: RunningPlanSession) -> String {
        let name = session.sessionType
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .capitalized
        return name.lowercased().contains("run") ? name : "\(name) Run"
    }

    private func planScheduleText(for date: Date?, timing: HomePlanSessionTiming) -> String {
        switch timing {
        case .today:
            return "Scheduled today"
        case .upcoming:
            guard let date else { return "Up next" }
            return "Next • \(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))"
        case .overdue:
            guard let date else { return "Needs attention" }
            return "Overdue • \(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))"
        case .unscheduled:
            return "Up next"
        }
    }

    private func planSessionSummary(_ session: RunningPlanSession) -> String {
        var parts = targetSummary(meters: session.targetDistanceMeters, seconds: session.targetDurationSeconds,
                                  pace: session.targetPaceMinPerMile)
        if parts.isEmpty,
           let notes = session.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
           !notes.isEmpty {
            parts.append(notes)
        }

        if parts.isEmpty {
            parts.append("\(session.intensityLevel.capitalized) effort")
        }
        return parts.joined(separator: " • ")
    }

    // MARK: - Actions

    private func uniqueMatch<Model: PersistentModel>(_ predicate: Predicate<Model>) throws -> Model? {
        var descriptor = FetchDescriptor<Model>(predicate: predicate)
        descriptor.fetchLimit = 2
        let matches = try modelContext.fetch(descriptor)
        guard matches.count < 2 else { throw CoachRepositoryError.invalidValue("ambiguous planned session source") }
        return matches.first
    }

    private func startPlanSession(_ candidate: HomePlanSessionCandidate) {
        do {
            try openPlanSession(candidate)
        } catch {
            onSaveError("Couldn’t load the planned session. Please try again.")
        }
    }

    private func openPlanSession(_ candidate: HomePlanSessionCandidate) throws {
        switch candidate.source {
        case let .coach(_, session):
            switch session.activityType {
            case "run":
                let target: ScheduledRunTarget
                if let sourceID = session.runningPlanSessionID,
                   let source = try uniqueMatch(#Predicate<RunningPlanSession> { $0.id == sourceID }) {
                    target = ScheduledRunTarget(session: source)
                } else {
                    target = ScheduledRunTarget(
                        sessionID: session.id,
                        sessionType: "planned",
                        targetDistanceMeters: session.targetDistanceMeters,
                        targetDurationSeconds: session.targetDurationSeconds,
                        targetPaceMinPerMile: session.targetPaceMinPerMile,
                        intensityLevel: session.intensityLevel ?? "moderate",
                        notes: session.notes
                    )
                }
                onStartCardio("running", target)
            case "recovery":
                updatePlanSession(candidate, status: "completed")
            default:
                guard let templateID = session.workoutTemplateID,
                      let template = try uniqueMatch(#Predicate<WorkoutTemplate> { $0.id == templateID }) else {
                    onSaveError("This planned workout is missing its template. Rebuild it from Coach.")
                    return
                }
                let workout = try WorkoutTemplateService.shared.createWorkoutFromTemplate(
                    template: template,
                    context: modelContext
                )
                onOpenWorkout(workout)
            }
        case let .runningAssistant(_, session):
            onStartCardio("running", ScheduledRunTarget(session: session))
        }
    }

    private func updatePlanSession(_ candidate: HomePlanSessionCandidate, status: String) {
        let saved: Bool
        switch candidate.source {
        case let .coach(_, session):
            saved = TrainingPlanService.shared.mark(session, status: status, context: modelContext)
        case let .runningAssistant(_, session):
            saved = RunAssistantService.shared.markSession(
                session.id, status: status, completionSource: "manual",
                context: modelContext
            )
        }
        guard saved else { return onSaveError("Couldn’t update the planned session. Please try again.") }
        Haptics.notify(status == "completed" ? .success : .warning)
    }

    private func movePlanSession(
        _ candidate: HomePlanSessionCandidate,
        to option: HomePlanMoveOption
    ) {
        let saved: Bool
        switch (candidate.source, option.source) {
        case let (.coach(_, session), .coach(date)):
            saved = TrainingPlanService.shared.move(session, to: date, context: modelContext)
        case let (.runningAssistant(plan, session), .runningAssistant(restSession)):
            guard let sessionDate = session.scheduledDate,
                  let restDate = restSession.scheduledDate
            else { return }

            saved = RunAssistantService.shared.moveRestDay(
                planID: plan.id,
                weekIndex: session.weekIndex,
                fromWeekday: RunAssistantWeekday.weekday(of: restDate),
                toWeekday: RunAssistantWeekday.weekday(of: sessionDate),
                context: modelContext
            )
        default:
            return
        }
        guard saved else { return onSaveError("Couldn’t move the planned session. Please try again.") }
        Haptics.playImpact(.light)
    }

    private func repeatWorkout(_ source: WorkoutSession) {
        let session = WorkoutSession(
            date: Date(),
            notes: source.notes,
            title: source.title,
            sourceTemplateID: source.sourceTemplateID
        )
        // Repeating starts from copied targets, rather than newly entered work.
        session.completionProvenance = "planned_workout"
        modelContext.insert(session)

        let sourceLogs = (source.exerciseLogs ?? []).sorted {
            if $0.exerciseOrder == $1.exerciseOrder {
                return $0.setNumber < $1.setNumber
            }
            return $0.exerciseOrder < $1.exerciseOrder
        }

        for sourceLog in sourceLogs {
            let copy = ExerciseLog(
                reps: sourceLog.reps,
                weight: sourceLog.weight,
                weightUnit: sourceLog.weightUnit,
                setNumber: sourceLog.setNumber,
                exerciseName: sourceLog.exerciseName,
                exerciseOrder: sourceLog.exerciseOrder,
                exerciseType: sourceLog.exerciseType,
                durationSeconds: sourceLog.durationSeconds,
                distance: sourceLog.distance,
                distanceUnit: sourceLog.distanceUnit,
                caloriesBurned: nil,
                avgHeartRate: nil,
                notes: sourceLog.notes,
                isCompleted: false
            )
            copy.exerciseDefinition = sourceLog.exerciseDefinition
            copy.isIsolated = sourceLog.isIsolated
            copy.workoutSession = session
            modelContext.insert(copy)
        }

        guard PersistenceSave.commit(
            modelContext,
            action: "repeat workout",
            onFailure: onSaveError
        ) else {
            modelContext.delete(session)
            return
        }

        Haptics.notify(.success)
        onOpenWorkout(session)
    }

    private var runCount: Int {
        (try? modelContext.fetchCount(FetchDescriptor<RunningSession>())) ?? 0
    }

    private func reconcileRunningPlanIfNeeded() {
        guard let plan = activeRunningPlan else { return }
        // Runs from before the plan never complete its sessions.
        let runs = (try? modelContext.fetch(HomeHistory.runs(since: plan.startDate))) ?? []
        RunAssistantService.shared.reconcileCompletions(
            activePlan: plan,
            runs: runs,
            context: modelContext
        )
    }

    // MARK: - Formatting

    private var activeActivity: (name: String, icon: String) {
        HomeActivity.presentation(for: runTracker.activityType)
    }

    private var activeActivityStatus: String {
        runTracker.isRunning ? "Active" : "Paused"
    }

    private var activeActivityDistance: Double {
        runTracker.distance / (distanceUnit == "km" ? 1_000 : 1_609.344)
    }

    private var activeActivitySummary: String {
        let distance = activeActivityDistance.formatted(.number.precision(.fractionLength(2)))
        return "\(activeActivityStatus) • \(HomeActivity.clock(runTracker.duration)) • \(distance) \(distanceUnit)"
    }

    private var activeActivityAccessibilityLabel: String {
        let distance = activeActivityDistance.formatted(.number.precision(.fractionLength(2)))
        let distanceName = distanceUnit == "km" ? "kilometers" : "miles"
        return "Resume \(activeActivity.name), \(activeActivityStatus.lowercased()), \(accessibleActivityDuration(runTracker.duration)), \(distance) \(distanceName)"
    }

    private func accessibleActivityDuration(_ duration: TimeInterval) -> String {
        guard let totalSeconds = Int32(exactly: duration.rounded(.towardZero)), totalSeconds >= 0 else { return "—" }
        let hours = totalSeconds / 3_600
        let minutes = totalSeconds / 60 % 60
        let seconds = totalSeconds % 60
        var parts: [String] = []

        if hours > 0 {
            parts.append("\(hours) \(hours == 1 ? "hour" : "hours")")
        }
        if minutes > 0 || hours > 0 {
            parts.append("\(minutes) \(minutes == 1 ? "minute" : "minutes")")
        }
        parts.append("\(seconds) \(seconds == 1 ? "second" : "seconds")")
        return parts.joined(separator: ", ")
    }

    private var weightCheckInSummary: String {
        guard let entry = latestWeight.first else {
            return "Add a baseline so your progress has somewhere to begin."
        }

        let convertedWeight = UnitConverter.weight(
            entry.weight,
            from: entry.weightUnit,
            to: preferredWeightUnit
        )
        let weight = convertedWeight.formatted(.number.precision(.fractionLength(1)))
        if Calendar.current.isDateInToday(entry.date) {
            return "Today’s entry is \(weight) \(preferredWeightUnit). Add another measurement if needed."
        }
        return "Last entry: \(weight) \(preferredWeightUnit) on \(entry.date.formatted(date: .abbreviated, time: .omitted))."
    }

    private func repeatWorkoutSummary(_ session: WorkoutSession) -> String {
        let logs = session.exerciseLogs ?? []
        let exerciseCount = Set(logs.compactMap(\.exerciseName)).count
        let exerciseText = exerciseCount == 1 ? "1 exercise" : "\(exerciseCount) exercises"
        let setText = logs.count == 1 ? "1 set" : "\(logs.count) sets"
        return "\(exerciseText) • \(setText)"
    }
}

/// Picks the planned session the card offers: today's, else the next one, else
/// the most recent overdue one.
///
/// Each step asks the store for one row. The card redraws after every save, and
/// reading `plan.sessions` there loads every session with a query of its own.
enum HomePlanSchedule {
    @MainActor
    static func session(in plan: TrainingPlan, today: Date, calendar: Calendar, context: ModelContext) -> PlannedSession? {
        let planID = plan.persistentModelID
        let tomorrow = calendar.dateInterval(of: .day, for: today)?.end ?? today.addingTimeInterval(86_400)

        func first(from start: Date, to end: Date, by order: [SortDescriptor<PlannedSession>]) -> PlannedSession? {
            var descriptor = FetchDescriptor<PlannedSession>(predicate: #Predicate {
                $0.plan?.persistentModelID == planID && $0.status == "pending" && $0.activityType != "rest"
                    && $0.scheduledDate >= start && $0.scheduledDate < end
            }, sortBy: order)
            // The store applies the limit before unsaved edits, so an edited row could hide the next one.
            if !context.hasChanges { descriptor.fetchLimit = 1 }
            return try? context.fetch(descriptor).first
        }

        return first(from: today, to: tomorrow, by: [SortDescriptor(\.dayIndex), SortDescriptor(\.scheduledDate)])
            ?? first(from: tomorrow, to: .distantFuture, by: [SortDescriptor(\.scheduledDate), SortDescriptor(\.dayIndex)])
            ?? first(from: .distantPast, to: today, by: [SortDescriptor(\.scheduledDate, order: .reverse), SortDescriptor(\.dayIndex)])
    }
}
