import Foundation
import SwiftData
import os

/// The saved fields that decide whether and how a set counts, from a model or a fetched row.
protocol LoggedSet {
    var exerciseName: String? { get }
    var isCardio: Bool { get }
    var isCompleted: Bool { get }
    var reps: Int { get }
    var weight: Double { get }
    var weightUnit: String { get }
    var loadBasis: String? { get }
    var durationSeconds: Int? { get }
    var distance: Double? { get }
    var distanceUnit: String? { get }
    var actualReps: Int? { get }
    var actualWeight: Double? { get }
    var actualDurationSeconds: Double? { get }
}

protocol LoggedSession {
    var executionStatusRaw: String { get }
    var sourceTemplateID: UUID? { get }
    var coachExecutionID: UUID? { get }
    var plannedSessionID: UUID? { get }
    var completionProvenance: String? { get }
}

extension ExerciseLog: LoggedSet {}
extension WorkoutSession: LoggedSession {}

/// Read-only workout statistics. Manual entries are logged values; planned
/// targets contribute only after their set is checked. No history is rewritten.
@MainActor
enum WorkoutStatistics {
    private enum Measurement {
        case strength(reps: Int, weight: Double)
        case duration(Double)
        case distance(Double, String)
    }

    /// Value snapshot of a confirmed strength set for read-only strength estimates (e.g. Est. 1RM).
    struct ConfirmedStrengthSet: Sendable {
        let normalizedExerciseName: String
        let reps: Int
        let weight: Double
        let weightUnit: String
        let loadBasis: String?
    }

    /// Value snapshot of a confirmed workout set for read-only Recent History displays.
    struct ConfirmedHistorySet: Identifiable, Sendable {
        let id: UUID
        let setNumber: Int
        let summaryText: String
    }

    /// Read-only strength summary for an exercise in a target weight unit:
    /// Epley estimated 1RM alongside the heaviest actual weight lifted.
    struct ExerciseStrengthSummary: Sendable, Equatable {
        let estimatedOneRepMax: Double
        let maxWeight: Double
    }

    /// Most recently confirmed strength set for an exercise (used as greyed-out input hints).
    struct LatestStrengthSet: Sendable, Equatable {
        let reps: Int
        let weight: Double
        let weightUnit: String
    }

    /// Canonical exercise name normalizer shared across catalog lookup, 1RM attribution, and preferences.
    nonisolated static func normalizeExerciseName(_ raw: String) -> String {
        let alphanumerics = CharacterSet.alphanumerics
        // Legacy imports and picker preferences use grapheme-aware space collapsing.
        // Combining marks can attach to a separator, making it part of a distinct key.
        if !raw.utf8.allSatisfy({ $0 < 128 }) {
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var mapped = String(String.UnicodeScalarView(lower.unicodeScalars.map {
                alphanumerics.contains($0) ? $0 : " "
            }))
            while mapped.contains("  ") {
                mapped = mapped.replacingOccurrences(of: "  ", with: " ")
            }
            return mapped.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var key = ""
        key.reserveCapacity(raw.utf8.count)
        var pendingSpace = false
        for scalar in raw.lowercased().unicodeScalars {
            if alphanumerics.contains(scalar) {
                if pendingSpace { key.append(" ") }
                key.unicodeScalars.append(scalar)
                pendingSpace = false
            } else {
                pendingSpace = !key.isEmpty
            }
        }
        return key
    }

    nonisolated static func isAssistanceExerciseName(_ normalizedName: String) -> Bool {
        normalizedName.contains("assisted")
    }

    /// Lowercased `CoachLoadBasis` raw values that record a real external load. Only these mark a
    /// bodyweight movement's logged weight as an external load (e.g. for the picker's Est. 1RM badge);
    /// `assistance`, empty, and unrecognized values never qualify.
    nonisolated static let recognizedExternalLoadBases: Set<String> = ["totalexternal", "perimplement", "addedtobodyweight"]

    nonisolated static func isRecognizedExternalLoadBasis(_ raw: String?) -> Bool {
        let basis = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return recognizedExternalLoadBases.contains(basis)
    }

    nonisolated static func confirmedStrengthSets(in session: WorkoutSession) -> [ConfirmedStrengthSet] {
        guard let rules = SessionRules(session) else { return [] }
        var result: [ConfirmedStrengthSet] = []
        for log in session.exerciseLogs ?? [] {
            // These sets came from their own workout. Reading the parent back makes each hold the
            // other, so a background scan would never be freed.
            if let set = confirmedStrengthSet(log, requiresCheck: rules.requiresCheck, definitionName: log.exerciseDefinition?.name) {
                result.append(set)
            }
        }
        return result
    }

    /// For a set already known to belong to a workout that `countsStatus` accepts.
    nonisolated static func confirmedStrengthSet(_ log: some LoggedSet, requiresCheck: Bool,
                                                 definitionName: @autoclosure () -> String?) -> ConfirmedStrengthSet? {
        guard case let .strength(reps, weight) = measurement(log, requiresCheck: requiresCheck),
              reps > 0, weight.isFinite, weight > 0 else { return nil }
        guard let rawName = definitionName() ?? log.exerciseName else { return nil }
        let normalized = normalizeExerciseName(rawName)
        guard !normalized.isEmpty else { return nil }
        return ConfirmedStrengthSet(normalizedExerciseName: normalized, reps: reps, weight: weight,
                                    weightUnit: log.weightUnit, loadBasis: log.loadBasis)
    }

    /// Confirmed history rows for an exercise within a session using the exact same
    /// manual/planned measurement rules as volume and Est. 1RM.
    static func confirmedHistorySets(
        in session: WorkoutSession,
        normalizedExerciseName target: String
    ) -> [ConfirmedHistorySet] {
        guard !target.isEmpty, let rules = SessionRules(session) else { return [] }
        var rows: [ConfirmedHistorySet] = []
        for log in session.exerciseLogs ?? [] {
            let candidate = log.exerciseDefinition?.name ?? log.exerciseName ?? ""
            guard normalizeExerciseName(candidate) == target else { continue }
            guard let measured = rules.measurement(log) else { continue }
            let summary: String
            switch measured {
            case let .strength(reps, weight):
                let repsLabel = log.isIsolated ? "\(reps) x 2" : "\(reps) reps"
                let amount = weight.formatted(.number.grouping(.never).precision(.fractionLength(1...3)))
                summary = "\(repsLabel) @ \(amount) \(log.weightUnit)"
            case let .distance(distance, unit):
                summary = "\(distance.formatted()) \(unit)"
            case let .duration(seconds):
                guard let total = Int(exactly: seconds.rounded()) else { continue }
                let mins = total / 60
                let secs = total % 60
                summary = mins > 0 ? String(format: "%lld:%02lld", mins, secs) : "\(secs)s"
            }
            rows.append(ConfirmedHistorySet(id: log.id, setNumber: log.setNumber, summaryText: summary))
        }
        return rows.sorted { $0.setNumber < $1.setNumber }
    }

    /// Returns the most recent confirmed strength set for an exercise across sessions ordered
    /// newest-first, using the same normalized name matching and confirmed-set measurement rules
    /// as history, volume, and Est. 1RM.
    static func latestStrengthSet(
        forExerciseName rawName: String,
        excludingLogID: UUID? = nil,
        in sessions: [WorkoutSession]
    ) -> LatestStrengthSet? {
        let target = normalizeExerciseName(rawName)
        guard !target.isEmpty else { return nil }
        for session in sessions {
            guard let rules = SessionRules(session) else { continue }
            // An exercise can appear more than once in a workout, and set numbers restart
            // each time. Compare the exercise's position first so the last block wins.
            var latestPosition = (Int.min, Int.min)
            var latestInSession: LatestStrengthSet?
            for log in session.exerciseLogs ?? [] {
                if let excludingLogID, log.id == excludingLogID { continue }
                let candidate = log.exerciseDefinition?.name ?? log.exerciseName ?? ""
                guard normalizeExerciseName(candidate) == target else { continue }
                guard case let .strength(reps, weight) = rules.measurement(log),
                      reps > 0, weight.isFinite, weight >= 0 else { continue }
                let position = (log.exerciseOrder, log.setNumber)
                if latestInSession == nil || position >= latestPosition {
                    latestPosition = position
                    latestInSession = LatestStrengthSet(
                        reps: reps,
                        weight: weight,
                        weightUnit: log.weightUnit
                    )
                }
            }
            if let latestInSession {
                return latestInSession
            }
        }
        return nil
    }

    /// The answer `latestStrengthSet(forExerciseName:excludingLogID:in:)` gives for every saved
    /// workout, without loading the sets of workouts that never held the exercise.
    static func latestStrengthSet(
        forExerciseName rawName: String,
        excludingLogID: UUID? = nil,
        in context: ModelContext
    ) -> LatestStrengthSet? {
        try? newestResults(forExerciseName: rawName, limit: 1, in: context) {
            latestStrengthSet(forExerciseName: rawName, excludingLogID: excludingLogID, in: [$0])
        }.first
    }

    /// Confirmed rows from the newest workouts that have any for an exercise.
    static func recentHistory(
        forExerciseName rawName: String,
        limit: Int = 3,
        in context: ModelContext
    ) throws -> [(date: Date, sets: [ConfirmedHistorySet])] {
        let target = normalizeExerciseName(rawName)
        return try newestResults(forExerciseName: rawName, limit: limit, in: context) { session in
            let sets = confirmedHistorySets(in: session, normalizedExerciseName: target)
            return sets.isEmpty ? nil : (session.date, sets)
        }
    }

    /// The first `limit` results in newest-first workout order. `result` must return nil for a
    /// workout without the exercise.
    private static func newestResults<Result>(
        forExerciseName rawName: String,
        limit: Int,
        in context: ModelContext,
        _ result: (WorkoutSession) -> Result?
    ) throws -> [Result] {
        let target = normalizeExerciseName(rawName)
        guard !target.isEmpty else { return [] }
        func collect(_ sessions: [WorkoutSession]) -> [Result] {
            var results: [Result] = []
            for session in sessions {
                guard let value = result(session) else { continue }
                results.append(value)
                if results.count == limit { break }
            }
            return results
        }

        let newestFirst = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        // Limits and relationship predicates read the store, so unsaved edits need the full walk.
        if !context.hasChanges {
            do {
                // Most exercises were done in the last few workouts. Look further back only for one
                // that is in regular use.
                var newest = newestFirst
                for depth in [6, 18] {
                    newest.fetchLimit = depth
                    let sessions = try context.fetch(newest)
                    let recent = collect(sessions)
                    if recent.count == limit || sessions.count < depth { return recent }
                    if recent.isEmpty { break }
                }

                let saves = try latestSaves(in: context)
                if let dates = try newestDates(ofExercise: target, limit: limit, in: context, where: { result($0) != nil }) {
                    // Fetching by date keeps the full walk's order for workouts that share one.
                    var dated = newestFirst
                    dated.predicate = #Predicate { dates.contains($0.date) }
                    let results = dates.isEmpty ? [] : collect(try context.fetch(dated))
                    // These reads are separate. An iCloud import between them could hide a set from all of them.
                    if !saves.isEmpty, try latestSaves(in: context) == saves { return results }
                }
            } catch {
                logLookupFailure(error)
            }
        }
        return collect(try context.fetch(newestFirst))
    }

    /// The last save in each store, whichever context or import made it.
    static func latestSaves(in context: ModelContext) throws -> Set<DefaultHistoryToken> {
        var query = HistoryDescriptor<DefaultHistoryTransaction>(sortBy: [SortDescriptor(\.transactionIdentifier, order: .reverse)])
        query.fetchLimit = 1
        return Set(try context.fetchHistory(query).map(\.token))
    }

    private(set) static var loggedLookupFailures: [String] = []

    /// The full walk still answers, so one line per launch is enough. It never includes exercise names.
    private static func logLookupFailure(_ error: Error) {
        guard loggedLookupFailures.isEmpty else { return }
        let error = error as NSError
        let line = "Exercise lookup used the full history domain=\(error.domain) code=\(error.code)"
        loggedLookupFailures.append(line)
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.paceandplates", category: "exercise-lookup")
            .error("\(line, privacy: .public)")
    }

    /// Dates of the newest `limit` workouts that hold the exercise and pass `matches`, or nil when
    /// the library has so many names that walking the history is cheaper.
    private static func newestDates(
        ofExercise target: String,
        limit: Int,
        in context: ModelContext,
        where matches: (WorkoutSession) -> Bool
    ) throws -> [Date]? {
        let definitions = try context.fetch(FetchDescriptor<ExerciseDefinition>())
            .filter { normalizeExerciseName($0.name) == target }
            .map(\.persistentModelID)
        guard definitions.count <= 8, let unlinked = try unlinkedExerciseNames(in: context) else { return nil }
        let names: [String?] = unlinked.filter { normalizeExerciseName($0) == target }

        var found: [PersistentIdentifier: Date] = [:]
        func search(_ predicate: Predicate<ExerciseLog>) throws {
            var query = FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.workoutSession?.date, order: .reverse)])
            var pageSize = 60
            var offset = 0
            var visited = Set<PersistentIdentifier>()
            var remaining = limit
            while true {
                query.fetchLimit = pageSize
                query.fetchOffset = offset
                let logs = try context.fetch(query)
                for session in logs.compactMap(\.workoutSession) where visited.insert(session.persistentModelID).inserted {
                    guard matches(session) else { continue }
                    found[session.persistentModelID] = session.date
                    remaining -= 1
                    if remaining == 0 { return }
                }
                if logs.count < pageSize { return }
                offset += pageSize
                pageSize *= 4
            }
        }
        // One query per duplicate definition: SQLite only uses its index for a plain comparison.
        for definition in definitions {
            try search(#Predicate { $0.exerciseDefinition?.persistentModelID == definition })
        }
        if !names.isEmpty {
            try search(#Predicate { $0.exerciseDefinition == nil && names.contains($0.exerciseName) })
        }
        return Array(found.values.sorted(by: >).prefix(limit))
    }

    /// Distinct names on sets without a definition, as template and Coach workouts save them.
    /// Each pass skips the names already seen, so the number of passes stays small. Nil from 2,100 names.
    private static func unlinkedExerciseNames(in context: ModelContext) throws -> [String]? {
        // SQLite compares bytes, while Swift treats composed and decomposed accents as equal.
        var seen: [[UInt8]: String] = [:]
        var limit = 100
        while true {
            let known: [String?] = Array(seen.values)
            var query = FetchDescriptor<ExerciseLog>(predicate: #Predicate {
                $0.exerciseDefinition == nil && $0.exerciseName != nil && !known.contains($0.exerciseName)
            })
            query.fetchLimit = limit
            let names = try context.fetch(query).compactMap(\.exerciseName)
            for name in names { seen[Array(name.utf8)] = name }
            if names.count < limit { return Array(seen.values) }
            guard seen.count > known.count, seen.count <= 500 else { return nil }
            limit *= 4
        }
    }

    /// Upper sanity bound for displayed Est. 1RM values to prevent overflow traps.
    nonisolated static let maxDisplayableEstimate: Double = 1_000_000

    /// Pure value-based Epley Est. 1RM and highest actual weight projection keyed by normalized
    /// exercise name. Uses per-limb raw reps (capped at `maxEpleyReps` to avoid runaway high-rep
    /// inflation), excludes assistance loads/exercises, and suppresses ambiguous mixed load bases
    /// (including mixing an unspecified basis with an explicit basis).
    nonisolated static func strengthSummaryByExercise(
        from sets: [ConfirmedStrengthSet],
        targetUnit: String,
        maxEpleyReps: Int = 12
    ) -> [String: ExerciseStrengthSummary] {
        strengthSummaryByExercise(from: sets, targetUnit: targetUnit, maxEpleyReps: maxEpleyReps, checkCancellation: {})
    }

    nonisolated static func strengthSummaryByExercise(
        from sets: [ConfirmedStrengthSet],
        targetUnit: String,
        maxEpleyReps: Int = 12,
        checkCancellation: () throws -> Void
    ) rethrows -> [String: ExerciseStrengthSummary] {
        guard isWeightUnit(targetUnit), maxEpleyReps >= 1 else { return [:] }
        let unspecifiedBasis = "__unspecified__"
        var observedBases: [String: Set<String>] = [:]
        var bestByName: [String: ExerciseStrengthSummary] = [:]

        for set in sets {
            try checkCancellation()
            guard set.reps > 0, set.weight.isFinite, set.weight > 0, isWeightUnit(set.weightUnit) else { continue }
            if isAssistanceExerciseName(set.normalizedExerciseName) { continue }

            let trimmedBasis = set.loadBasis?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedBasis.isEmpty {
                let lowerBasis = trimmedBasis.lowercased()
                // Assistance loads (e.g. assisted pull-up counterweight) are inverse to strength.
                if lowerBasis == "assistance" { continue }
                observedBases[set.normalizedExerciseName, default: []].insert(lowerBasis)
            } else {
                observedBases[set.normalizedExerciseName, default: []].insert(unspecifiedBasis)
            }

            let converted = UnitConverter.weight(set.weight, from: set.weightUnit, to: targetUnit)
            guard converted.isFinite, converted > 0, converted <= maxDisplayableEstimate else { continue }

            let cappedReps = min(set.reps, maxEpleyReps)
            let estimate = cappedReps <= 1
                ? converted
                : converted * (1.0 + Double(cappedReps) / 30.0)
            guard estimate.isFinite, estimate > 0, estimate <= maxDisplayableEstimate else { continue }

            if let existing = bestByName[set.normalizedExerciseName] {
                bestByName[set.normalizedExerciseName] = ExerciseStrengthSummary(
                    estimatedOneRepMax: max(existing.estimatedOneRepMax, estimate),
                    maxWeight: max(existing.maxWeight, converted)
                )
            } else {
                bestByName[set.normalizedExerciseName] = ExerciseStrengthSummary(
                    estimatedOneRepMax: estimate,
                    maxWeight: converted
                )
            }
        }

        // Suppress ambiguous exercises that mix incompatible load bases (including explicit vs unspecified).
        for (name, bases) in observedBases where bases.count > 1 {
            bestByName.removeValue(forKey: name)
        }
        return bestByName
    }

    /// Pure value-based Epley Est. 1RM projection keyed by normalized exercise name.
    nonisolated static func estimatedOneRepMaxByExercise(
        from sets: [ConfirmedStrengthSet],
        targetUnit: String,
        maxEpleyReps: Int = 12
    ) -> [String: Double] {
        strengthSummaryByExercise(from: sets, targetUnit: targetUnit, maxEpleyReps: maxEpleyReps)
            .mapValues(\.estimatedOneRepMax)
    }

    nonisolated static func isPlanned(_ session: some LoggedSession) -> Bool {
        session.sourceTemplateID != nil || session.coachExecutionID != nil
            || session.plannedSessionID != nil || session.completionProvenance == "planned_workout"
    }

    nonisolated static func requiresCheckedSets(_ session: some LoggedSession) -> Bool {
        isPlanned(session) || session.completionProvenance == WatchSyncSchema.watchProvenance
    }

    nonisolated static func countsStatus(_ status: String) -> Bool {
        ["legacy_recorded", "in_progress", "completed", "partial"].contains(status)
    }

    /// Read session-wide rules once while walking its logs in the owning context.
    private struct SessionRules {
        let id: UUID
        let requiresCheck: Bool

        nonisolated init?(_ session: WorkoutSession) {
            guard countsStatus(session.executionStatusRaw) else { return nil }
            id = session.id
            requiresCheck = requiresCheckedSets(session)
        }

        nonisolated func measurement(_ log: ExerciseLog) -> Measurement? {
            guard acceptsParentMembership(ownerID: log.workoutSession?.id, sessionID: id) else { return nil }
            return memberMeasurement(log)
        }

        nonisolated func memberMeasurement(_ log: ExerciseLog) -> Measurement? {
            WorkoutStatistics.measurement(log, requiresCheck: requiresCheck)
        }
    }

    nonisolated private static func measurement(_ log: some LoggedSet, requiresCheck: Bool) -> Measurement? {
        if requiresCheck {
            guard log.isCompleted else { return nil }
            // A zero or invalid actual must never fall back to a planned target.
            if log.actualReps != nil || log.actualWeight != nil || log.actualDurationSeconds != nil {
                return explicitMeasurement(log)
            }
        }
        // Manual edits and older checked plans without actuals use the saved fields.
        return savedMeasurement(log)
    }

    static func confirmedLogs(in session: WorkoutSession) -> [ExerciseLog] {
        guard let rules = SessionRules(session) else { return [] }
        return (session.exerciseLogs ?? []).filter { rules.measurement($0) != nil }
    }

    /// Kept as an explicit value boundary: SwiftData may eagerly reconstruct
    /// inverses, while older decoded graphs can provide only parent membership.
    nonisolated static func acceptsParentMembership(ownerID: UUID?, sessionID: UUID) -> Bool {
        ownerID == nil || ownerID == sessionID
    }

    nonisolated static func hasActivity(_ session: WorkoutSession) -> Bool {
        guard let rules = SessionRules(session) else { return false }
        if session.executionStatusRaw == "legacy_recorded" && !rules.requiresCheck { return true }
        if let duration = session.healthDuration, duration.isFinite && duration > 0 { return true }
        // As in `confirmedStrengthSets`, reading the parent back would keep a throwaway context's rows alive.
        return (session.exerciseLogs ?? []).contains { rules.memberMeasurement($0) != nil }
    }

    /// History includes unchecked sets. Prefer the recorded name over a later catalog rename.
    static func historyCounts(in session: WorkoutSession) -> (exercises: Int, sets: Int) {
        let logs = session.exerciseLogs ?? []
        var names = Set<String>()
        for log in logs {
            let snapshot = (log.exerciseName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = snapshot.isEmpty
                ? (log.exerciseDefinition?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : snapshot
            if !name.isEmpty { names.insert(name) }
        }
        return (names.count, logs.count)
    }

    static func volume(for session: WorkoutSession, unit: String, category: String? = nil,
                       logIDs: Set<UUID>? = nil, onContribution: ((ExerciseLog, Double) -> Void)? = nil) -> Double {
        guard isWeightUnit(unit), let rules = SessionRules(session) else { return 0 }
        let filter = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        var total = 0.0
        for log in session.exerciseLogs ?? [] {
            if let logIDs, !logIDs.contains(log.id) { continue }
            if let filter, !filter.isEmpty, filter != "All",
               (log.exerciseDefinition?.muscleGroup ?? "").trimmingCharacters(in: .whitespacesAndNewlines) != filter {
                continue
            }
            guard case let .strength(reps, weight) = rules.measurement(log) else { continue }
            let converted = UnitConverter.weight(weight, from: log.weightUnit, to: unit)
            guard converted.isFinite && converted >= 0 else { continue }
            // Convert before multiplying so an Int.max unilateral value cannot trap.
            let repetitions = Double(reps) * (log.isIsolated ? 2 : 1)
            let contribution = repetitions * converted
            guard contribution.isFinite && contribution >= 0 else { continue }
            onContribution?(log, contribution)
            if (total + contribution).isFinite { total += contribution }
        }
        return total
    }

    /// Sessions come from a newest-first query. Keep active days with zero load
    /// (including cardio and category mismatches), but omit unstarted plans.
    static func dailyVolume(newestFirst sessions: [WorkoutSession], since start: Date, through end: Date = Date(),
                            unit: String, category: String? = nil, calendar: Calendar = .current) -> [Date: Double] {
        var totals: [Date: Double] = [:]
        for session in sessions {
            let date = session.date
            guard date >= start else { break }
            guard date <= end else { continue }
            let load = volume(for: session, unit: unit, category: category)
            guard load > 0 || hasActivity(session) else { continue }
            let day = calendar.startOfDay(for: date)
            let total = (totals[day] ?? 0) + load
            if total.isFinite { totals[day] = total }
        }
        return totals
    }

    struct ExerciseSummary: Identifiable {
        let name: String
        let sets: Int
        let volume: Double
        var id: String { name }
    }

    /// Quick View counts all rows, but only confirmed strength sets contribute volume.
    static func breakdown(for session: WorkoutSession, unit: String)
        -> (setCount: Int, totalVolume: Double, exercises: [ExerciseSummary]) {
        let logs = session.exerciseLogs ?? []
        var counts: [String: Int] = [:]
        for log in logs {
            counts[displayName(for: log), default: 0] += 1
        }

        var totals: [String: Double] = [:]
        let total = volume(for: session, unit: unit) { log, amount in
            let name = displayName(for: log)
            let next = (totals[name] ?? 0) + amount
            if next.isFinite { totals[name] = next }
        }
        var exercises: [ExerciseSummary] = counts.map { name, sets in
            ExerciseSummary(name: name, sets: sets, volume: totals[name] ?? 0)
        }
        exercises.sort { lhs, rhs in
            if lhs.sets == rhs.sets { return lhs.name < rhs.name }
            return lhs.sets > rhs.sets
        }
        return (logs.count, total, exercises)
    }

    private static func displayName(for log: ExerciseLog) -> String {
        let trimmedSnapshot = (log.exerciseName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSnapshot.isEmpty {
            return trimmedSnapshot
        }

        let trimmedDefinition = (log.exerciseDefinition?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedDefinition.isEmpty ? "Exercise" : trimmedDefinition
    }

    /// Shares the same finite, nonnegative boundary with day/chart totals.
    static func sumFiniteVolumes(_ values: [Double]) -> Double {
        values.reduce(0) { total, value in
            guard value.isFinite && value >= 0 else { return total }
            let next = total + value
            return next.isFinite ? next : total
        }
    }

    nonisolated private static func explicitMeasurement(_ log: some LoggedSet) -> Measurement? {
        if log.isCardio {
            return positiveDuration(log.actualDurationSeconds).map(Measurement.duration)
        }
        if let reps = log.actualReps {
            guard reps >= 0 else { return nil }
            if reps > 0, let weight = log.actualWeight {
                guard validWeight(weight, unit: log.weightUnit) else { return nil }
                return .strength(reps: reps, weight: weight)
            }
            // Load is optional in Coach. Recorded time is still activity when
            // reps alone cannot establish lifting volume; never invent a load.
        }
        if let weight = log.actualWeight, !validWeight(weight, unit: log.weightUnit) { return nil }
        return positiveDuration(log.actualDurationSeconds).map(Measurement.duration)
    }

    nonisolated private static func savedMeasurement(_ log: some LoggedSet) -> Measurement? {
        if log.isCardio {
            return savedCardioMeasurement(log)
        }
        guard log.reps >= 0, validWeight(log.weight, unit: log.weightUnit) else { return nil }
        if log.reps > 0 { return .strength(reps: log.reps, weight: log.weight) }
        return positiveDuration(log.durationSeconds.map(Double.init)).map(Measurement.duration)
    }

    nonisolated private static func positiveDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite && value > 0 else { return nil }
        return value
    }

    nonisolated private static func validWeight(_ value: Double, unit: String) -> Bool {
        value.isFinite && value >= 0 && isWeightUnit(unit)
    }

    nonisolated private static func savedCardioMeasurement(_ log: some LoggedSet) -> Measurement? {
        if let seconds = log.durationSeconds, seconds > 0 { return .duration(Double(seconds)) }
        guard let distance = log.distance, distance.isFinite, distance > 0,
              let unit = log.distanceUnit, unit == "mi" || unit == "km" else { return nil }
        return .distance(distance, unit)
    }

    nonisolated private static func isWeightUnit(_ unit: String) -> Bool {
        if unit == "kg" || unit == "lbs" || unit == "lb" { return true }
        return ["kg", "kgs", "kilogram", "kilograms", "lb", "lbs", "pound", "pounds"]
            .contains(unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// Saves the copied set behind "Add Set" only once the user taps Done. Until then the draft
/// belongs to no context, so closing the app mid-edit leaves nothing in history.
struct NewSetDraft {
    let log: ExerciseLog
    let definition: ExerciseDefinition?
    let session: WorkoutSession

    @MainActor
    init?(following logs: [ExerciseLog], in session: WorkoutSession) {
        guard let base = logs.last else { return nil }
        log = Self.copy(base, setNumber: (logs.map(\.setNumber).max() ?? 0) + 1)
        definition = base.exerciseDefinition
        self.session = session
    }

    private static func copy(_ source: ExerciseLog, setNumber: Int) -> ExerciseLog {
        let copy = ExerciseLog(
            reps: source.reps,
            weight: source.weight,
            weightUnit: source.weightUnit,
            setNumber: setNumber,
            exerciseName: source.exerciseName,
            exerciseOrder: source.exerciseOrder,
            exerciseType: source.exerciseType,
            durationSeconds: source.durationSeconds,
            distance: source.distance,
            distanceUnit: source.distanceUnit,
            caloriesBurned: source.caloriesBurned,
            avgHeartRate: source.avgHeartRate,
            notes: source.notes,
            isCompleted: false
        )
        copy.isIsolated = source.isIsolated
        return copy
    }

    /// Inserts a fresh record each time, so a failed save can be retried from the same draft.
    @MainActor
    func save(in context: ModelContext, save: (ModelContext) -> Bool) -> Bool {
        let record = Self.copy(log, setNumber: log.setNumber)
        context.insert(record)
        record.exerciseDefinition = definition
        record.workoutSession = session
        if var logs = session.exerciseLogs {
            if !logs.contains(where: { $0.id == record.id }) { logs.append(record) }
            session.exerciseLogs = logs
        } else {
            session.exerciseLogs = [record]
        }
        guard save(context) else {
            session.exerciseLogs?.removeAll { $0.id == record.id }
            record.workoutSession = nil
            context.delete(record)
            return false
        }
        return true
    }
}

/// Removes one `ExerciseLog` from its workout without ever leaving a pending delete (or a
/// half-applied edit) queued on the shared context when the save fails.
enum ExerciseLogRemoval {
    /// 1. Flushes unrelated pending edits first so a later rollback can only undo this removal;
    ///    if that flush fails, stops before touching `log`.
    /// 2. Detaches `log` from its session, deletes it, and saves.
    /// 3. On a failed save, rolls the (otherwise clean) context back, restoring `log` and its
    ///    session membership exactly as last saved.
    @MainActor
    static func remove(_ log: ExerciseLog, in context: ModelContext, save: (ModelContext) -> Bool) -> Bool {
        if context.hasChanges {
            guard save(context) else { return false }
        }
        if let session = log.workoutSession, var logs = session.exerciseLogs {
            logs.removeAll { $0 === log }
            session.exerciseLogs = logs
        }
        log.workoutSession = nil
        context.delete(log)
        guard save(context) else {
            context.rollback()
            return false
        }
        return true
    }
}

#if DEBUG
/// Compare SwiftData projections across independent main and background contexts.
extension WorkoutStatistics {
    nonisolated private static func parityFingerprint(_ log: ExerciseLog, _ measured: Measurement) -> String {
        switch measured {
        case let .strength(reps, weight):
            return "\(log.id.uuidString)|strength|\(reps)|\(weight.bitPattern)"
        case let .duration(seconds):
            return "\(log.id.uuidString)|duration|\(seconds.bitPattern)"
        case let .distance(distance, unit):
            return "\(log.id.uuidString)|distance|\(distance.bitPattern)|\(unit)"
        }
    }

    static func mainActorMeasurementFingerprints(in session: WorkoutSession) -> [String] {
        guard let rules = SessionRules(session) else { return [] }
        return confirmedLogs(in: session).compactMap { log in
            rules.measurement(log).map { parityFingerprint(log, $0) }
        }.sorted()
    }

    nonisolated static func backgroundMeasurementFingerprints(in session: WorkoutSession) -> [String] {
        guard let rules = SessionRules(session) else { return [] }
        return (session.exerciseLogs ?? []).compactMap { log in
            rules.measurement(log).map { parityFingerprint(log, $0) }
        }.sorted()
    }
}
#endif
