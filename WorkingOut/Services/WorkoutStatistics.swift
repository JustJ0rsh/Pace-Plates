import Foundation
import SwiftData

/// Read-only workout statistics. Manual entries are logged values; planned
/// targets contribute only after their set is checked. No history is rewritten.
@MainActor
enum WorkoutStatistics {
    private enum Measurement {
        case strength(reps: Int, weight: Double)
        case duration(Double)
    }

    /// Value snapshot of a confirmed strength set for read-only strength estimates (e.g. Est. 1RM).
    struct ConfirmedStrengthSet: Sendable {
        let normalizedExerciseName: String
        let exerciseDefinitionID: UUID?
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

    /// Canonical exercise name normalizer shared across catalog lookup, 1RM attribution, and preferences.
    nonisolated static func normalizeExerciseName(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        t = t.replacingOccurrences(of: "\u{2019}", with: "'")
        t = t.replacingOccurrences(of: "\u{2018}", with: "'")
        t = t.replacingOccurrences(of: "\u{2013}", with: "-")
        t = t.replacingOccurrences(of: "\u{2014}", with: "-")
        t = t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .reduce("") { $0 + String($1) }
        while t.contains("  ") {
            t = t.replacingOccurrences(of: "  ", with: " ")
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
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
        var result: [ConfirmedStrengthSet] = []
        for log in confirmedLogsNonisolated(in: session) {
            guard case let .strength(reps, weight) = measurementNonisolated(log, in: session),
                  reps > 0, weight.isFinite, weight > 0 else { continue }
            guard let rawName = log.exerciseDefinition?.name ?? log.exerciseName else { continue }
            let normalized = normalizeExerciseName(rawName)
            guard !normalized.isEmpty else { continue }
            result.append(ConfirmedStrengthSet(
                normalizedExerciseName: normalized,
                exerciseDefinitionID: log.exerciseDefinition?.id,
                reps: reps,
                weight: weight,
                weightUnit: log.weightUnit,
                loadBasis: log.loadBasis
            ))
        }
        return result
    }

    /// Confirmed history rows for an exercise within a session using the exact same
    /// manual/planned measurement rules as volume and Est. 1RM.
    static func confirmedHistorySets(
        in session: WorkoutSession,
        normalizedExerciseName target: String
    ) -> [ConfirmedHistorySet] {
        guard !target.isEmpty else { return [] }
        var rows: [ConfirmedHistorySet] = []
        for log in confirmedLogs(in: session) {
            let candidate = log.exerciseDefinition?.name ?? log.exerciseName ?? ""
            guard normalizeExerciseName(candidate) == target else { continue }
            guard let measured = measurement(log, in: session) else { continue }
            let summary: String
            switch measured {
            case let .strength(reps, weight):
                let repsLabel = log.isIsolated ? "\(reps) x 2" : "\(reps) reps"
                summary = "\(repsLabel) @ \(String(format: "%.1f", weight)) \(log.weightUnit)"
            case let .duration(seconds):
                let total = Int(seconds.rounded())
                let mins = total / 60
                let secs = total % 60
                summary = mins > 0 ? String(format: "%d:%02d", mins, secs) : "\(secs)s"
            }
            rows.append(ConfirmedHistorySet(id: log.id, setNumber: log.setNumber, summaryText: summary))
        }
        return rows.sorted { $0.setNumber < $1.setNumber }
    }

    /// Upper sanity bound for displayed Est. 1RM values to prevent overflow traps.
    nonisolated static let maxDisplayableEstimate: Double = 1_000_000

    /// Pure value-based Epley Est. 1RM projection keyed by normalized exercise name.
    /// Uses per-limb raw reps (capped at `maxEpleyReps` to avoid runaway high-rep inflation),
    /// excludes assistance loads/exercises, and suppresses ambiguous mixed load bases
    /// (including mixing an unspecified basis with an explicit basis).
    nonisolated static func estimatedOneRepMaxByExercise(
        from sets: [ConfirmedStrengthSet],
        targetUnit: String,
        maxEpleyReps: Int = 12
    ) -> [String: Double] {
        guard isWeightUnit(targetUnit), maxEpleyReps >= 1 else { return [:] }
        let unspecifiedBasis = "__unspecified__"
        var observedBases: [String: Set<String>] = [:]
        var bestByName: [String: Double] = [:]

        for set in sets {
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
                if estimate > existing { bestByName[set.normalizedExerciseName] = estimate }
            } else {
                bestByName[set.normalizedExerciseName] = estimate
            }
        }

        // Suppress ambiguous exercises that mix incompatible load bases (including explicit vs unspecified).
        for (name, bases) in observedBases where bases.count > 1 {
            bestByName.removeValue(forKey: name)
        }
        return bestByName
    }

    static func isPlanned(_ session: WorkoutSession) -> Bool {
        session.sourceTemplateID != nil || session.coachExecutionID != nil
            || session.plannedSessionID != nil || session.completionProvenance == "planned_workout"
    }

    static func confirmedLogs(in session: WorkoutSession) -> [ExerciseLog] {
        guard isEligibleStatus(session) else { return [] }
        return (session.exerciseLogs ?? []).filter {
            // The parent array is authoritative for older rows without an
            // inverse. A conflicting explicit owner is never counted here.
            acceptsParentMembership(ownerID: $0.workoutSession?.id, sessionID: session.id)
                && measurement($0, in: session) != nil
        }
    }

    /// Kept as an explicit value boundary: SwiftData may eagerly reconstruct
    /// inverses, while older decoded graphs can provide only parent membership.
    static func acceptsParentMembership(ownerID: UUID?, sessionID: UUID) -> Bool {
        ownerID == nil || ownerID == sessionID
    }

    static func hasActivity(_ session: WorkoutSession) -> Bool {
        guard isEligibleStatus(session) else { return false }
        if session.executionStatusRaw == "legacy_recorded" && !isPlanned(session) { return true }
        if let duration = session.healthDuration, duration.isFinite && duration > 0 { return true }
        return !confirmedLogs(in: session).isEmpty
    }

    static func volume(for session: WorkoutSession, unit: String, category: String? = nil,
                       logIDs: Set<UUID>? = nil) -> Double {
        guard isWeightUnit(unit) else { return 0 }
        let filter = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        var total = 0.0
        for log in confirmedLogs(in: session) {
            if let logIDs, !logIDs.contains(log.id) { continue }
            if let filter, !filter.isEmpty, filter != "All",
               (log.exerciseDefinition?.muscleGroup ?? "").trimmingCharacters(in: .whitespacesAndNewlines) != filter {
                continue
            }
            guard case let .strength(reps, weight) = measurement(log, in: session) else { continue }
            let converted = UnitConverter.weight(weight, from: log.weightUnit, to: unit)
            guard converted.isFinite && converted >= 0 else { continue }
            // Convert before multiplying so an Int.max unilateral value cannot trap.
            let repetitions = Double(reps) * (log.isIsolated ? 2 : 1)
            let contribution = repetitions * converted
            let next = total + contribution
            guard contribution.isFinite && contribution >= 0 && next.isFinite else { continue }
            total = next
        }
        return total
    }

    /// Shares the same finite, nonnegative boundary with day/chart totals.
    static func sumFiniteVolumes(_ values: [Double]) -> Double {
        values.reduce(0) { total, value in
            guard value.isFinite && value >= 0 else { return total }
            let next = total + value
            return next.isFinite ? next : total
        }
    }

    private static func isEligibleStatus(_ session: WorkoutSession) -> Bool {
        ["legacy_recorded", "in_progress", "completed", "partial"].contains(session.executionStatusRaw)
    }

    private static func measurement(_ log: ExerciseLog, in session: WorkoutSession) -> Measurement? {
        guard isEligibleStatus(session) else { return nil }
        if isPlanned(session) {
            guard log.isCompleted else { return nil }
            // A recorded zero or invalid actual must not become the planned
            // nonzero target. Only older checked sets with no actuals use raw values.
            if log.actualReps != nil || log.actualWeight != nil || log.actualDurationSeconds != nil {
                return explicitMeasurement(log)
            }
            return savedMeasurement(log)
        }
        // The manual editor stores entered values here. Old actual fields may be
        // stale; reading raw values also keeps ordinary manual edits immediate.
        return savedMeasurement(log)
    }

    private static func explicitMeasurement(_ log: ExerciseLog) -> Measurement? {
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

    private static func savedMeasurement(_ log: ExerciseLog) -> Measurement? {
        if log.isCardio {
            return positiveDuration(log.durationSeconds.map(Double.init)).map(Measurement.duration)
        }
        guard log.reps >= 0, validWeight(log.weight, unit: log.weightUnit) else { return nil }
        if log.reps > 0 { return .strength(reps: log.reps, weight: log.weight) }
        return positiveDuration(log.durationSeconds.map(Double.init)).map(Measurement.duration)
    }

    private static func positiveDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite && value > 0 else { return nil }
        return value
    }

    private static func validWeight(_ value: Double, unit: String) -> Bool {
        value.isFinite && value >= 0 && isWeightUnit(unit)
    }

    nonisolated private static func isPlannedNonisolated(_ session: WorkoutSession) -> Bool {
        session.sourceTemplateID != nil || session.coachExecutionID != nil
            || session.plannedSessionID != nil || session.completionProvenance == "planned_workout"
    }

    nonisolated private static func confirmedLogsNonisolated(in session: WorkoutSession) -> [ExerciseLog] {
        guard isEligibleStatusNonisolated(session) else { return [] }
        return (session.exerciseLogs ?? []).filter {
            ($0.workoutSession?.id == nil || $0.workoutSession?.id == session.id)
                && measurementNonisolated($0, in: session) != nil
        }
    }

    nonisolated private static func isEligibleStatusNonisolated(_ session: WorkoutSession) -> Bool {
        ["legacy_recorded", "in_progress", "completed", "partial"].contains(session.executionStatusRaw)
    }

    nonisolated private static func measurementNonisolated(_ log: ExerciseLog, in session: WorkoutSession) -> Measurement? {
        guard isEligibleStatusNonisolated(session) else { return nil }
        if isPlannedNonisolated(session) {
            guard log.isCompleted else { return nil }
            if log.actualReps != nil || log.actualWeight != nil || log.actualDurationSeconds != nil {
                return explicitMeasurementNonisolated(log)
            }
            return savedMeasurementNonisolated(log)
        }
        return savedMeasurementNonisolated(log)
    }

    nonisolated private static func explicitMeasurementNonisolated(_ log: ExerciseLog) -> Measurement? {
        if log.isCardio {
            return positiveDurationNonisolated(log.actualDurationSeconds).map(Measurement.duration)
        }
        if let reps = log.actualReps {
            guard reps >= 0 else { return nil }
            if reps > 0 {
                guard let weight = log.actualWeight, validWeightNonisolated(weight, unit: log.weightUnit) else { return nil }
                return .strength(reps: reps, weight: weight)
            }
        }
        if let weight = log.actualWeight, !validWeightNonisolated(weight, unit: log.weightUnit) { return nil }
        return positiveDurationNonisolated(log.actualDurationSeconds).map(Measurement.duration)
    }

    nonisolated private static func savedMeasurementNonisolated(_ log: ExerciseLog) -> Measurement? {
        if log.isCardio {
            return positiveDurationNonisolated(log.durationSeconds.map(Double.init)).map(Measurement.duration)
        }
        guard log.reps >= 0, validWeightNonisolated(log.weight, unit: log.weightUnit) else { return nil }
        if log.reps > 0 { return .strength(reps: log.reps, weight: log.weight) }
        return positiveDurationNonisolated(log.durationSeconds.map(Double.init)).map(Measurement.duration)
    }

    nonisolated private static func positiveDurationNonisolated(_ value: Double?) -> Double? {
        guard let value, value.isFinite && value > 0 else { return nil }
        return value
    }

    nonisolated private static func validWeightNonisolated(_ value: Double, unit: String) -> Bool {
        value.isFinite && value >= 0 && isWeightUnit(unit)
    }

    nonisolated private static func isWeightUnit(_ unit: String) -> Bool {
        ["kg", "kgs", "kilogram", "kilograms", "lb", "lbs", "pound", "pounds"]
            .contains(unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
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
            logs.removeAll { $0.id == log.id }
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
/// Debug-only parity probes: the same per-log measurement projection computed by the
/// @MainActor path and by the nonisolated background path, so regression checks can assert
/// the duplicated implementations never drift apart. Read-only; never mutates models.
extension WorkoutStatistics {
    private static func parityFingerprint(_ log: ExerciseLog, _ measured: Measurement) -> String {
        switch measured {
        case let .strength(reps, weight):
            return "\(log.id.uuidString)|strength|\(reps)|\(weight.bitPattern)"
        case let .duration(seconds):
            return "\(log.id.uuidString)|duration|\(seconds.bitPattern)"
        }
    }

    static func mainActorMeasurementFingerprints(in session: WorkoutSession) -> [String] {
        confirmedLogs(in: session).compactMap { log in
            measurement(log, in: session).map { parityFingerprint(log, $0) }
        }.sorted()
    }

    nonisolated static func backgroundMeasurementFingerprints(in session: WorkoutSession) -> [String] {
        confirmedLogsNonisolated(in: session).compactMap { log in
            measurementNonisolated(log, in: session).map { measured -> String in
                switch measured {
                case let .strength(reps, weight):
                    return "\(log.id.uuidString)|strength|\(reps)|\(weight.bitPattern)"
                case let .duration(seconds):
                    return "\(log.id.uuidString)|duration|\(seconds.bitPattern)"
                }
            }
        }.sorted()
    }
}
#endif
