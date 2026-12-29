import Foundation
import SwiftData

/// Centralized weekday <-> date math for running plans.
///
/// Sessions store `weekday` as a locale-independent number (1=Sun ... 7=Sat).
/// A plan uses a rolling seven-day week anchored to `startDate`, rather than the
/// locale's calendar week. Week 0 therefore spans the start date through the next
/// six days and can never contain a session before the plan begins.
enum RunAssistantWeekday {
    /// Resolves a stored weekday (1=Sun ... 7=Sat) to a concrete date within the
    /// rolling week `weekOffset` after `startDate`.
    static func scheduledDate(startDate: Date, weekOffset: Int, weekday: Int) -> Date {
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: startDate)
        let anchorWeekday = calendar.component(.weekday, from: anchor)
        let clampedWeekday = min(max(weekday, 1), 7)
        let weekdayOffset = ((clampedWeekday - anchorWeekday) + 7) % 7
        let dayOffset = (max(0, weekOffset) * 7) + weekdayOffset
        let candidate = calendar.date(byAdding: .day, value: dayOffset, to: anchor) ?? anchor

        // Older plans may retain a time component in startDate. Preserve the
        // invariant that no week-0 session predates that exact timestamp.
        if weekOffset <= 0, candidate < startDate {
            return startDate
        }
        return candidate
    }

    /// Reads the stored weekday number (1=Sun ... 7=Sat) from a scheduled date.
    /// `.weekday` is already locale-independent, so this is a straight component read.
    static func weekday(of date: Date) -> Int {
        Calendar.current.component(.weekday, from: date)
    }

    /// Returns the zero-based rolling week containing `referenceDate`.
    static func rollingWeekIndex(startDate: Date, referenceDate: Date) -> Int {
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: startDate)
        let reference = calendar.startOfDay(for: referenceDate)
        guard reference >= anchor else { return 0 }
        let elapsedDays = calendar.dateComponents([.day], from: anchor, to: reference).day ?? 0
        return max(0, elapsedDays / 7)
    }
}

@MainActor
final class RunAssistantService {
    static let shared = RunAssistantService()

    private init() {}

    // MARK: - Public API

    func recommendedTemplates(for profile: RunAssistantProfile) -> [RunPlanTemplateDescriptor] {
        RunPlanCatalog.allTemplates
            .map { template in
                (template, score(template: template, profile: profile))
            }
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 {
                    return lhs.0.name < rhs.0.name
                }
                return lhs.1 > rhs.1
            }
            .map { $0.0 }
    }

    @discardableResult
    func createPlan(
        from template: RunPlanTemplateDescriptor,
        profile: RunAssistantProfile,
        startDate: Date,
        context: ModelContext,
        activate: Bool
    ) -> RunningPlan? {
        let now = Date()
        let normalizedStartDate = Calendar.current.startOfDay(for: startDate)
        let plan = RunningPlan(
            name: template.name,
            source: template.source,
            style: template.style,
            targetDistanceMeters: template.targetDistanceMeters,
            primaryGoal: template.primaryGoal,
            durationWeeks: template.durationWeeks,
            daysPerWeek: profile.daysPerWeek,
            startDate: normalizedStartDate,
            isActive: false,
            isArchived: false,
            createdAt: now,
            updatedAt: now,
            profileSnapshotJSON: profile.asJSONString(),
            aiPrompt: nil
        )

        let blueprints = blueprintsForTemplate(template, profile: profile, context: context)
        return savePlan(plan, inserting: blueprints, activate: activate, context: context) ? plan : nil
    }

    /// Creation and activation share one commit. Reminders follow only a successful save.
    func savePlan(
        _ plan: RunningPlan, inserting blueprints: [RunPlanSessionBlueprint]? = nil,
        activate: Bool, context: ModelContext,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) -> Bool {
        var deactivated: [UUID] = []
        do {
            try PersistenceSave.transaction(context, save: save) {
                if activate {
                    for other in try context.fetch(FetchDescriptor<RunningPlan>()) where other !== plan && other.isActive {
                        other.isActive = false
                        other.updatedAt = Date()
                        deactivated.append(other.id)
                    }
                }
                if let blueprints {
                    context.insert(plan)
                    for item in blueprints {
                        context.insert(RunningPlanSession(
                            plan: plan, weekIndex: item.weekIndex, dayIndex: item.dayIndex,
                            scheduledDate: RunAssistantWeekday.scheduledDate(startDate: plan.startDate, weekOffset: item.weekIndex, weekday: item.scheduledWeekday),
                            sessionType: item.sessionType, targetDistanceMeters: item.targetDistanceMeters,
                            targetDurationSeconds: item.targetDurationSeconds, targetPaceMinPerMile: item.targetPaceMinPerMile,
                            intensityLevel: item.intensityLevel, notes: item.notes
                        ))
                    }
                }
                if activate {
                    plan.isArchived = false
                    plan.isActive = true
                    plan.updatedAt = Date()
                }
            }
        } catch { return false }
        if activate {
            for id in deactivated { ReminderService.cancelRunningPlanReminders(planID: id) }
            reschedulePlanRemindersIfNeeded(for: plan)
        }
        return true
    }

    @discardableResult
    func setActivePlan(_ planID: UUID, context: ModelContext) -> Bool {
        guard let plan = fetchPlan(id: planID, context: context) else { return false }
        return savePlan(plan, activate: true, context: context)
    }

    func updateProfile(_ profile: RunAssistantProfile, for plan: RunningPlan, context: ModelContext) -> Bool {
        guard fetchPlan(id: plan.id, context: context) === plan, let snapshot = profile.asJSONString() else { return false }
        do {
            try PersistenceSave.transaction(context) {
                plan.profileSnapshotJSON = snapshot
                plan.updatedAt = Date()
            }
        } catch { return false }
        reschedulePlanRemindersIfNeeded(for: plan)
        return true
    }

    @discardableResult
    func archivePlan(_ planID: UUID, context: ModelContext) -> Bool {
        guard let plan = fetchPlan(id: planID, context: context) else { return false }
        do {
            try PersistenceSave.transaction(context) {
                plan.isArchived = true
                plan.isActive = false
                plan.updatedAt = Date()
            }
        } catch { return false }
        ReminderService.cancelRunningPlanReminders(planID: planID)
        return true
    }

    func markSession(
        _ sessionID: UUID,
        status: String,
        completionSource: String?,
        context: ModelContext
    ) -> Bool {
        guard let session = fetchSession(id: sessionID, context: context) else { return false }
        do {
            try PersistenceSave.transaction(context) {
                updateStatus(session, status: status, completionSource: completionSource)
            }
            return true
        } catch { return false }
    }

    /// Caller saves this change with its projected Coach occurrence, if present.
    func updateStatus(_ session: RunningPlanSession, status: String, completionSource: String?) {
        if status != "completed" {
            unlinkCompletedRun(from: session)
        }
        session.status = status
        session.completionSource = completionSource
        session.completedRunSessionID = nil
        session.completedAt = (status == "completed" || status == "skipped") ? Date() : nil
        session.plan?.updatedAt = Date()
    }

    /// Associates a newly tracked run with the exact scheduled session that
    /// launched tracking. This only mutates the context so the run and plan
    /// completion can be saved atomically by the caller.
    @discardableResult
    func completeScheduledSession(
        _ sessionID: UUID,
        with run: RunningSession,
        context: ModelContext
    ) -> Bool {
        guard run.canonicalPlannedSessionID == nil,
              let session = fetchSession(id: sessionID, context: context) else {
            return false
        }

        associate(run, with: session, recordsLaunchIdentity: true)
        session.status = "completed"
        session.completionSource = "tracked"
        session.completedAt = run.date
        session.completedRunSessionID = run.id
        session.plan?.updatedAt = Date()
        return true
    }

    func updateSessionIntensity(_ sessionID: UUID, intensityLevel: String, context: ModelContext) -> Bool {
        guard let session = fetchSession(id: sessionID, context: context) else { return false }
        do {
            try PersistenceSave.transaction(context) {
                session.intensityLevel = intensityLevel
                session.plan?.updatedAt = Date()
            }
            return true
        } catch { return false }
    }

    static func canMove(_ session: RunningPlanSession) -> Bool {
        session.status == "pending" && session.completedRun == nil && session.completedRunSessionID == nil
    }

    func moveRestDay(
        planID: UUID,
        weekIndex: Int,
        fromWeekday: Int,
        toWeekday: Int,
        context: ModelContext
    ) -> Bool {
        guard let plan = fetchPlan(id: planID, context: context),
              let sessions = plan.sessions else { return false }

        let byDay = RecordIdentityLookup.uniqueIndex(sessions.filter { $0.weekIndex == weekIndex }) {
            RunAssistantWeekday.weekday(of: $0.scheduledDate ?? plan.startDate)
        }
        guard let restToMove = byDay[fromWeekday], restToMove.sessionType == "rest", Self.canMove(restToMove),
              let sessionToSwap = byDay[toWeekday], sessionToSwap.sessionType != "rest", Self.canMove(sessionToSwap)
        else { return false }
        do {
            try PersistenceSave.transaction(context) {
                swapRestDay(restToMove, with: sessionToSwap)
                plan.updatedAt = Date()
            }
        } catch { return false }
        reschedulePlanRemindersIfNeeded(for: plan)
        return true
    }

    private func swapRestDay(_ restToMove: RunningPlanSession, with sessionToSwap: RunningPlanSession) {
        restToMove.sessionType = sessionToSwap.sessionType
        restToMove.intensityLevel = sessionToSwap.intensityLevel
        restToMove.targetDistanceMeters = sessionToSwap.targetDistanceMeters
        restToMove.targetDurationSeconds = sessionToSwap.targetDurationSeconds
        restToMove.targetPaceMinPerMile = sessionToSwap.targetPaceMinPerMile
        restToMove.notes = sessionToSwap.notes

        sessionToSwap.sessionType = "rest"
        sessionToSwap.intensityLevel = "easy"
        sessionToSwap.targetDistanceMeters = nil
        sessionToSwap.targetDurationSeconds = nil
        sessionToSwap.targetPaceMinPerMile = nil
        sessionToSwap.notes = "Moved to rest day"
    }

    /// Loads only runs since the plan started. Older ones never match, and each row can carry
    /// its whole route. Returns false, changing nothing, when the runs cannot be read.
    @discardableResult
    func reconcileCompletions(activePlan: RunningPlan, context: ModelContext) -> Bool {
        let start = activePlan.startDate
        guard let runs = try? context.fetch(HomeHistory.runs(since: start)) else { return false }
        // A repeated ID disqualifies a run, even when the other copy is older than the plan.
        let ids = runs.map(\.id)
        guard let olderCopies = try? context.fetch(FetchDescriptor<RunningSession>(predicate: #Predicate {
            ids.contains($0.id) && $0.date < start
        })) else { return false }
        reconcileCompletions(activePlan: activePlan, runs: runs + olderCopies, context: context)
        return true
    }

    func reconcileCompletions(activePlan: RunningPlan, runs: [RunningSession], context: ModelContext) {
        guard let sessions = activePlan.sessions, !sessions.isEmpty,
              fetchPlan(id: activePlan.id, context: context) === activePlan,
              let allSessions = try? context.fetch(FetchDescriptor<RunningPlanSession>()) else { return }
        let uniqueSessions = RecordIdentityLookup.uniqueIndex(allSessions, by: \.id)
        let uniqueRuns = RecordIdentityLookup.uniqueIndex(runs, by: \.id)
        let unambiguous = sessions.filter { uniqueSessions[$0.id] === $0 }
        guard !unambiguous.isEmpty else { return }
        var didMutate = false

        // Heal previously auto-completed sessions that were matched before the plan started.
        for session in unambiguous where session.status == "completed" && session.completionSource == "auto" {
            if let completedAt = session.completedAt, completedAt < activePlan.startDate {
                unlinkCompletedRun(from: session)
                session.status = "pending"
                session.completionSource = nil
                session.completedAt = nil
                session.completedRunSessionID = nil
                didMutate = true
            }
        }

        let eligibleRuns = runs
            .filter { uniqueRuns[$0.id] === $0 && $0.canonicalPlannedSessionID == nil && ["running", "walking", "hiking"].contains($0.activityType) && $0.date >= activePlan.startDate }
            .sorted { $0.date < $1.date }

        var pendingSessions = unambiguous
            .filter { $0.status == "pending" }
            .sorted { lhs, rhs in
                if lhs.weekIndex == rhs.weekIndex {
                    return lhs.dayIndex < rhs.dayIndex
                }
                return lhs.weekIndex < rhs.weekIndex
            }

        var usedRunIDs = Set(sessions.compactMap { $0.completedRunSessionID })

        // A run launched from a plan carries an explicit session identity. Heal
        // that exact relationship before considering legacy heuristic matches.
        for run in eligibleRuns {
            guard let plannedSessionID = run.plannedSessionID,
                  let session = uniqueSessions[plannedSessionID], session.plan === activePlan else {
                continue
            }

            let needsAssociation = run.plannedSession !== session
                || session.completedRun !== run
            associate(run, with: session, recordsLaunchIdentity: true)
            if needsAssociation
                || session.status != "completed"
                || session.completedRunSessionID != run.id
                || session.completionSource != "tracked" {
                session.status = "completed"
                session.completionSource = "tracked"
                session.completedAt = run.date
                session.completedRunSessionID = run.id
                didMutate = true
            }
            usedRunIDs.insert(run.id)
            pendingSessions.removeAll { $0.id == session.id }
        }

        for run in eligibleRuns {
            // Never let a directly-linked run complete a different session.
            guard run.plannedSessionID == nil else { continue }
            guard !usedRunIDs.contains(run.id) else { continue }

            let runDistanceMeters = UnitConverter.distance(run.distance, from: run.distanceUnit, to: "m")
            var bestMatchIndex: Int? = nil
            var bestScore: Double = .greatestFiniteMagnitude

            for (idx, session) in pendingSessions.enumerated() {
                guard session.status == "pending" else { continue }
                guard matches(run: run, runDistanceMeters: runDistanceMeters, session: session) else { continue }

                let dateScore: Double
                if let scheduled = session.scheduledDate {
                    dateScore = abs(scheduled.timeIntervalSince(run.date))
                } else {
                    dateScore = 0
                }

                if dateScore < bestScore {
                    bestScore = dateScore
                    bestMatchIndex = idx
                }
            }

            guard let bestMatchIndex else { continue }
            let session = pendingSessions.remove(at: bestMatchIndex)
            session.status = "completed"
            session.completionSource = "auto"
            session.completedAt = run.date
            session.completedRunSessionID = run.id
            associate(run, with: session, recordsLaunchIdentity: false)
            usedRunIDs.insert(run.id)
            didMutate = true
        }

        if didMutate {
            activePlan.updatedAt = Date()
            _ = PersistenceSave.commit(context, action: "save changes")
        }
    }

    // MARK: - Shared helpers for UI

    func activePlan(context: ModelContext) -> RunningPlan? {
        let descriptor = FetchDescriptor<RunningPlan>(
            predicate: #Predicate { $0.isActive == true && $0.isArchived == false }
        )
        guard let active = try? context.fetch(descriptor), active.count == 1 else { return nil }
        return active.first
    }

    func sessionsForWeek(plan: RunningPlan, weekIndex: Int) -> [RunningPlanSession] {
        guard let sessions = plan.sessions, !sessions.isEmpty else { return [] }
        let clampedWeek = clampedWeekIndex(weekIndex, plan: plan)

        return sessions
            .filter { $0.weekIndex == clampedWeek }
            .sorted { lhs, rhs in
                let leftWeekday = weekdayNumber(for: lhs)
                let rightWeekday = weekdayNumber(for: rhs)
                if leftWeekday == rightWeekday {
                    return lhs.dayIndex < rhs.dayIndex
                }
                return leftWeekday < rightWeekday
            }
    }

    func isWeekComplete(plan: RunningPlan, weekIndex: Int) -> Bool {
        let weekSessions = sessionsForWeek(plan: plan, weekIndex: weekIndex)
        guard !weekSessions.isEmpty else { return false }
        return weekSessions.allSatisfy { $0.status != "pending" }
    }

    func calendarWeekIndex(plan: RunningPlan, referenceDate: Date = Date()) -> Int {
        let raw = RunAssistantWeekday.rollingWeekIndex(
            startDate: plan.startDate,
            referenceDate: referenceDate
        )
        return clampedWeekIndex(max(0, raw), plan: plan)
    }

    func autoDisplayWeekIndex(plan: RunningPlan, referenceDate: Date = Date()) -> Int {
        let baseWeek = calendarWeekIndex(plan: plan, referenceDate: referenceDate)
        let lastWeek = max(1, plan.durationWeeks) - 1

        guard isWeekComplete(plan: plan, weekIndex: baseWeek), baseWeek < lastWeek else {
            return baseWeek
        }
        return baseWeek + 1
    }

    func clampedWeekIndex(_ weekIndex: Int, plan: RunningPlan) -> Int {
        let maxWeek = max(1, plan.durationWeeks) - 1
        return min(max(0, weekIndex), maxWeek)
    }

    func totalWeekCount(plan: RunningPlan) -> Int {
        max(1, plan.durationWeeks)
    }

    // MARK: - Private

    private func fetchPlan(id: UUID, context: ModelContext) -> RunningPlan? {
        let plans = (try? context.fetch(FetchDescriptor<RunningPlan>())) ?? []
        return RecordIdentityLookup.uniqueIndex(plans, by: \.id)[id]
    }

    private func fetchSession(id: UUID, context: ModelContext) -> RunningPlanSession? {
        let sessions = (try? context.fetch(FetchDescriptor<RunningPlanSession>())) ?? []
        return RecordIdentityLookup.uniqueIndex(sessions, by: \.id)[id]
    }

    private func unlinkCompletedRun(from session: RunningPlanSession) {
        if let linkedRun = session.completedRun, linkedRun.plannedSession === session {
            linkedRun.plannedSession = nil
            linkedRun.plannedSessionID = nil
        }
        session.completedRun = nil
    }

    private func associate(
        _ run: RunningSession,
        with session: RunningPlanSession,
        recordsLaunchIdentity: Bool
    ) {
        if let previousRun = session.completedRun, previousRun !== run {
            previousRun.plannedSession = nil
            previousRun.plannedSessionID = nil
        }
        if let previousSession = run.plannedSession, previousSession !== session {
            previousSession.completedRun = nil
            previousSession.completedRunSessionID = nil
        }

        if recordsLaunchIdentity {
            run.plannedSessionID = session.id
        }
        run.plannedSession = session
        session.completedRun = run
    }

    private func score(template: RunPlanTemplateDescriptor, profile: RunAssistantProfile) -> Int {
        var result = 0

        if abs(template.targetDistanceMiles - profile.targetDistanceMiles) < 0.01 { result += 80 }
        if template.primaryGoal == profile.goalFocus { result += 60 }
        if template.style == "hybrid" && profile.goalFocus == "hybrid" { result += 20 }
        if template.recommendedAbilityLevels.contains(profile.abilityLevel) { result += 35 }

        if profile.abilityLevel == "brand_new" && template.style.contains("intermediate") {
            result -= 30
        }

        // small tie-breaker favoring duration close to distance expectation
        result -= abs(template.durationWeeks - RunPlanCatalog.durationWeeks(targetMiles: profile.targetDistanceMiles, style: template.style))
        return result
    }

    func blueprintsForTemplate(
        _ template: RunPlanTemplateDescriptor,
        profile: RunAssistantProfile,
        context: ModelContext
    ) -> [RunPlanSessionBlueprint] {
        let longRunWeekday = min(max(profile.longRunWeekday, 1), 7)
        let weekdays = trainingWeekdays(daysPerWeek: profile.daysPerWeek, longRunWeekday: longRunWeekday)
        let baselinePace = baselinePaceMinPerMile(profile: profile, context: context)
        let targetMiles = template.targetDistanceMiles

        var output: [RunPlanSessionBlueprint] = []

        for week in 0..<template.durationWeeks {
            let weeklyFactor = weeklyProgressFactor(weekIndex: week, totalWeeks: template.durationWeeks)

            for (dayIdx, weekday) in weekdays.enumerated() {
                let sessionType = sessionTypeForDay(
                    style: template.style,
                    dayPosition: dayIdx - (weekday > longRunWeekday ? 1 : 0),
                    dayCount: weekdays.count,
                    weekday: weekday,
                    longRunWeekday: longRunWeekday
                )

                let distanceMiles = targetMilesForSession(
                    sessionType: sessionType,
                    weekIndex: week,
                    totalWeeks: template.durationWeeks,
                    targetMiles: targetMiles,
                    weeklyFactor: weeklyFactor,
                    abilityLevel: profile.abilityLevel
                )

                let paceMinPerMile = paceForSession(sessionType: sessionType, baselinePaceMinPerMile: baselinePace)

                let notes = notesForSession(
                    sessionType: sessionType,
                    weekIndex: week,
                    totalWeeks: template.durationWeeks,
                    targetMiles: targetMiles
                )

                let distanceMeters = distanceMiles * 1609.34
                let durationSeconds = max(0, distanceMiles * paceMinPerMile * 60.0)
                output.append(
                    RunPlanSessionBlueprint(
                        weekIndex: week,
                        dayIndex: dayIdx,
                        scheduledWeekday: weekday,
                        sessionType: sessionType,
                        targetDistanceMeters: distanceMeters,
                        targetDurationSeconds: durationSeconds,
                        targetPaceMinPerMile: paceMinPerMile,
                        intensityLevel: intensityForSession(sessionType),
                        notes: notes
                    )
                )
            }

            // Add passive rest days so week cards show full week context
            let planned = Set(weekdays)
            for weekday in 1...7 where !planned.contains(weekday) {
                output.append(
                    RunPlanSessionBlueprint(
                        weekIndex: week,
                        dayIndex: weekday + 100,
                        scheduledWeekday: weekday,
                        sessionType: "rest",
                        targetDistanceMeters: nil,
                        targetDurationSeconds: nil,
                        targetPaceMinPerMile: nil,
                        intensityLevel: "easy",
                        notes: "Recovery day"
                    )
                )
            }
        }

        return output.sorted {
            if $0.weekIndex == $1.weekIndex {
                if $0.scheduledWeekday == $1.scheduledWeekday {
                    return $0.dayIndex < $1.dayIndex
                }
                return $0.scheduledWeekday < $1.scheduledWeekday
            }
            return $0.weekIndex < $1.weekIndex
        }
    }

    func baselinePaceMinPerMile(profile: RunAssistantProfile, context: ModelContext) -> Double {
        let currentPace = profile.currentAveragePaceMinPerMile
        if currentPace.isFinite, (5.0...20.0).contains(currentPace) {
            return currentPace
        }

        let now = Date()
        let runs = ((try? context.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\RunningSession.date, order: .reverse)]))) ?? [])
            .filter { $0.isRunningActivity && $0.date <= now && $0.duration.isFinite && $0.duration > 0 && $0.distance.isFinite && $0.distance > 0 }
            .prefix(20)

        var paces: [Double] = []
        for run in runs {
            let distanceMiles = UnitConverter.distance(run.distance, from: run.distanceUnit, to: "mi")
            guard distanceMiles > 0 else { continue }
            paces.append((run.duration / 60.0) / distanceMiles)
        }

        if !paces.isEmpty {
            let sorted = paces.sorted()
            return sorted[sorted.count / 2]
        }

        switch profile.abilityLevel {
        case "brand_new": return 13.5
        case "continuous": return 10.5
        default: return 12.0
        }
    }

    private func weeklyProgressFactor(weekIndex: Int, totalWeeks: Int) -> Double {
        let baseGrowth = pow(1.09, Double(weekIndex))
        var factor = baseGrowth

        let weekNumber = weekIndex + 1
        if weekNumber % 4 == 0 {
            factor *= 0.85
        }

        if weekIndex == totalWeeks - 1 {
            factor *= 0.90
        }

        return factor
    }

    private func trainingWeekdays(daysPerWeek: Int, longRunWeekday: Int) -> [Int] {
        let validDays = min(max(daysPerWeek, 3), 6)
        let clampedLong = min(max(longRunWeekday, 1), 7)

        let otherDays = (2...7).filter { $0 != clampedLong }
        return ([clampedLong] + otherDays.prefix(validDays - 1)).sorted()
    }

    private func sessionTypeForDay(
        style: String,
        dayPosition: Int,
        dayCount: Int,
        weekday: Int,
        longRunWeekday: Int
    ) -> String {
        if weekday == longRunWeekday {
            return "long"
        }

        let nonLongDayCount = max(1, dayCount - 1)
        let idx = min(dayPosition, nonLongDayCount - 1)

        switch style {
        case "endurance_beginner":
            let sequence = ["easy", "recovery", "easy", "tempo", "easy"]
            return sequence[min(idx, sequence.count - 1)]
        case "endurance_intermediate":
            let sequence = ["easy", "tempo", "easy", "recovery", "tempo"]
            return sequence[min(idx, sequence.count - 1)]
        case "speed_beginner":
            let sequence = ["easy", "interval", "easy", "tempo", "recovery"]
            return sequence[min(idx, sequence.count - 1)]
        case "speed_intermediate":
            let sequence = ["interval", "easy", "tempo", "interval", "recovery"]
            return sequence[min(idx, sequence.count - 1)]
        default: // hybrid
            let sequence = ["easy", "interval", "tempo", "easy", "recovery"]
            return sequence[min(idx, sequence.count - 1)]
        }
    }

    private func targetMilesForSession(
        sessionType: String,
        weekIndex: Int,
        totalWeeks: Int,
        targetMiles: Double,
        weeklyFactor: Double,
        abilityLevel: String
    ) -> Double {
        let abilityBase: Double
        switch abilityLevel {
        case "brand_new": abilityBase = 0.45
        case "continuous": abilityBase = 0.72
        default: abilityBase = 0.58
        }

        let sessionFraction: Double
        switch sessionType {
        case "long": sessionFraction = 1.0
        case "tempo": sessionFraction = 0.72
        case "interval": sessionFraction = 0.62
        case "easy": sessionFraction = 0.58
        case "recovery": sessionFraction = 0.45
        default: sessionFraction = 0
        }

        if sessionType == "long" && weekIndex == totalWeeks - 1 {
            return targetMiles
        }

        let value = max(0.4, targetMiles * abilityBase * weeklyFactor * sessionFraction)
        return min(max(value, 0.35), targetMiles)
    }

    private func paceForSession(sessionType: String, baselinePaceMinPerMile: Double) -> Double {
        switch sessionType {
        case "interval":
            return max(6.0, baselinePaceMinPerMile - 0.9)
        case "tempo":
            return max(6.0, baselinePaceMinPerMile - 0.5)
        case "easy":
            return baselinePaceMinPerMile + 0.8
        case "recovery":
            return baselinePaceMinPerMile + 1.2
        case "long":
            return baselinePaceMinPerMile + 0.5
        default:
            return baselinePaceMinPerMile
        }
    }

    private func intensityForSession(_ type: String) -> String {
        switch type {
        case "interval", "tempo": return "hard"
        case "long", "easy": return "moderate"
        case "recovery", "rest": return "easy"
        default: return "moderate"
        }
    }

    private func notesForSession(
        sessionType: String,
        weekIndex: Int,
        totalWeeks: Int,
        targetMiles: Double
    ) -> String {
        if weekIndex == totalWeeks - 1 && sessionType == "long" {
            return "Target test run: \(String(format: "%.1f", targetMiles)) mile goal effort"
        }

        switch sessionType {
        case "interval": return "Warm up 10 minutes, keep repeats controlled"
        case "tempo": return "Sustain comfortably hard effort"
        case "long": return "Keep effort conversational and steady"
        case "recovery": return "Very easy aerobic recovery"
        default: return "Easy aerobic session"
        }
    }

    private func sessionWeekdays(for plan: RunningPlan) -> [Int] {
        guard let sessions = plan.sessions else { return [] }
        let currentWeek = calendarWeekIndex(plan: plan)

        let inCurrentWeek = sessions.filter { $0.weekIndex == currentWeek && $0.sessionType != "rest" }
        let currentWeekdays = inCurrentWeek.compactMap { $0.scheduledDate.map { RunAssistantWeekday.weekday(of: $0) } }
        if !currentWeekdays.isEmpty {
            return Array(Set(currentWeekdays)).sorted()
        }

        let week0 = sessions.filter { $0.weekIndex == 0 && $0.sessionType != "rest" }
        let fallback = week0.compactMap { $0.scheduledDate.map { RunAssistantWeekday.weekday(of: $0) } }
        return Array(Set(fallback)).sorted()
    }

    private func reschedulePlanRemindersIfNeeded(for plan: RunningPlan) {
        guard let profile = RunAssistantProfile.fromJSONString(plan.profileSnapshotJSON) else {
            ReminderService.cancelRunningPlanReminders(planID: plan.id)
            return
        }

        if profile.reminderEnabled && plan.isActive && !plan.isArchived {
            ReminderService.scheduleRunningPlanReminders(
                planID: plan.id,
                weekdays: sessionWeekdays(for: plan),
                hour: profile.reminderHour,
                minute: profile.reminderMinute,
                title: plan.name
            )
        } else {
            ReminderService.cancelRunningPlanReminders(planID: plan.id)
        }
    }

    private func matches(run: RunningSession, runDistanceMeters: Double, session: RunningPlanSession) -> Bool {
        if let scheduled = session.scheduledDate {
            let dateDistance = abs(scheduled.timeIntervalSince(run.date))
            if dateDistance > 3 * 24 * 60 * 60 { return false }
        }

        if let targetDistance = session.targetDistanceMeters, targetDistance > 0 {
            let tolerance = targetDistance * 0.10
            return abs(runDistanceMeters - targetDistance) <= tolerance
        }

        if let targetDuration = session.targetDurationSeconds, targetDuration > 0 {
            let tolerance = targetDuration * 0.10
            return abs(run.duration - targetDuration) <= tolerance
        }

        return false
    }

    private func weekdayNumber(for session: RunningPlanSession) -> Int {
        guard let date = session.scheduledDate else { return 8 }
        return RunAssistantWeekday.weekday(of: date)
    }
}
