import Foundation
import SwiftData

struct ExerciseBaseline {
    let name: String
    let e1rm: Double // Estimated 1RM in user's preferred weight unit
    let lastByReps: [Int: Double] // reps -> last working weight
    let occurrences: Int
}

enum ExerciseRecommendationService {
    static func isCompletedPositiveStrengthSet(_ log: ExerciseLog) -> Bool {
        log.isCompleted
            && !log.isCardio
            && isKnownExternalLoad(basis: log.loadBasis, name: log.exerciseDefinition?.name ?? log.exerciseName, unit: log.weightUnit)
            && log.reps > 0
            && log.weight.isFinite
            && log.weight > 0
    }

    private static func isKnownExternalLoad(basis: String?, name: String?, unit: String) -> Bool {
        basis?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "assistance"
            && !WorkoutStatistics.isAssistanceExerciseName((name ?? "").lowercased())
            && ["lb", "lbs", "kg"].contains(unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private struct CompletedSet {
        let name: String?
        let reps: Int
        let weight: Double
        let unit: String
        let date: Date
    }

    /// Every set `isCompletedPositiveStrengthSet` accepts. Reads columns, because loading each set,
    /// exercise and workout as a model freezes the screen on a long history.
    private static func completedSets(context: ModelContext) -> [CompletedSet] {
        let columns: [NSString] = ["exerciseDefinition.name", "exerciseName", "reps", "weight", "weightUnit", "workoutSession.date", "loadBasis"]
        // Only the models hold edits that are not saved yet.
        if !context.hasChanges, let saved = try? ExerciseCatalogStrength.storedLogs(
            in: context.container, columns: columns, distinct: false,
            matching: NSPredicate(format: "isCompleted == YES AND reps > 0 AND weight > 0 AND (exerciseType == nil OR exerciseType != 'cardio')"),
            { (row: NSDictionary) -> CompletedSet? in
                // SwiftData also skips a set that has no unit.
                guard let reps = row.object(forKey: columns[2]) as? NSNumber, let unit = row.object(forKey: columns[4]) as? String,
                      let weight = row.object(forKey: columns[3]) as? NSNumber, weight.doubleValue.isFinite else { return nil }
                let name = (row.object(forKey: columns[0]) ?? row.object(forKey: columns[1])) as? String
                guard isKnownExternalLoad(basis: row.object(forKey: columns[6]) as? String, name: name, unit: unit) else { return nil }
                return CompletedSet(name: name, reps: reps.intValue, weight: weight.doubleValue, unit: unit,
                                    date: row.object(forKey: columns[5]) as? Date ?? .distantPast)
            }) {
            return saved
        }
        return ((try? context.fetch(FetchDescriptor<ExerciseLog>())) ?? []).filter(isCompletedPositiveStrengthSet).map {
            CompletedSet(name: $0.exerciseDefinition?.name ?? $0.exerciseName, reps: $0.reps, weight: $0.weight,
                         unit: $0.weightUnit, date: $0.workoutSession?.date ?? .distantPast)
        }
    }

    // Estimate 1RM via Epley formula and find last working sets per reps count
    static func baselines(context: ModelContext, preferredUnit: String) -> [ExerciseBaseline] {
        var grouped: [String: [CompletedSet]] = [:]
        for log in completedSets(context: context) {
            guard let rawName = log.name else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            grouped[name, default: []].append(log)
        }
        var result: [ExerciseBaseline] = []
        for (name, arr) in grouped {
            var bestE1RM: Double = 0
            var lastByReps: [Int: (date: Date, weight: Double)] = [:]

            for log in arr {
                let weight = UnitConverter.weight(log.weight, from: log.unit, to: preferredUnit)
                guard weight.isFinite, weight > 0 else { continue }

                // e1RM is a per-limb strength estimate. `effectiveReps` doubles
                // unilateral work for volume accounting, which would inflate
                // the estimated max and recommended load.
                let reps = log.reps
                let e1rm = epley1RM(weight: weight, reps: reps)
                guard e1rm.isFinite, e1rm <= WorkoutStatistics.maxDisplayableEstimate else { continue }
                if e1rm > bestE1RM { bestE1RM = e1rm }

                let date = log.date
                if let existing = lastByReps[reps] {
                    if date > existing.date { lastByReps[reps] = (date, weight) }
                } else {
                    lastByReps[reps] = (date, weight)
                }
            }

            guard !lastByReps.isEmpty else { continue }
            let mapped = Dictionary(uniqueKeysWithValues: lastByReps.map { ($0.key, $0.value.weight) })
            result.append(ExerciseBaseline(name: name, e1rm: bestE1RM, lastByReps: mapped, occurrences: arr.count))
        }
        return result.sorted { lhs, rhs in
            if lhs.occurrences == rhs.occurrences { return lhs.e1rm > rhs.e1rm }
            return lhs.occurrences > rhs.occurrences
        }
    }

    // For common rep targets, suggest weights as % of 1RM
    static func suggestedLoads(e1rm: Double, unit: String, repTargets: [Int]) -> [Int: Double] {
        var dict: [Int: Double] = [:]
        for r in repTargets {
            let pct = percent(forReps: r)
            let raw = e1rm * pct
            dict[r] = roundForPlates(raw, unit: unit)
        }
        return dict
    }

    private static func epley1RM(weight: Double, reps: Int) -> Double {
        if reps <= 1 { return weight }
        return weight * (1.0 + Double(reps) / 30.0)
    }

    private static func percent(forReps reps: Int) -> Double {
        switch reps {
        case 3: return 0.90
        case 4: return 0.87
        case 5: return 0.85
        case 6: return 0.83
        case 7: return 0.80
        case 8: return 0.77
        case 9: return 0.75
        case 10: return 0.72
        case 12: return 0.67
        default:
            if reps < 3 { return 0.92 }
            if reps > 12 { return 0.60 }
            return 0.75
        }
    }

    private static func roundForPlates(_ value: Double, unit: String) -> Double {
        if unit.lowercased() == "kg" {
            return (value / 2.5).rounded() * 2.5
        } else {
            return (value / 5.0).rounded() * 5.0
        }
    }
}
