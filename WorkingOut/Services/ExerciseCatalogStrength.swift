import Foundation
import SwiftData

struct ExerciseCatalogStrength: Sendable {
    let unit: String
    let summaries: [String: WorkoutStatistics.ExerciseStrengthSummary]
    let explicitLoadNames: Set<String>

    struct Amount {
        let visible: String
        let spoken: String

        init(_ value: Double, unit: String) {
            let number = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...3))
            visible = "\(value.formatted(number)) \(unit)"
            let mass = Measurement(value: value, unit: unit == "kg" ? UnitMass.kilograms : .pounds)
            spoken = mass.formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: number))
        }
    }

    struct Badges {
        let estimate: Amount
        let maximum: Amount
    }

    func badges(for name: String, preferredUnit: String, requiresExternalLoad: Bool) -> Badges? {
        // AppStorage can update before the new scan starts. Never relabel the previous result.
        guard unit == UnitConverter.canonicalWeightUnit(preferredUnit),
              let summary = summaries[name],
              !requiresExternalLoad || explicitLoadNames.contains(name),
              summary.estimatedOneRepMax.isFinite, summary.estimatedOneRepMax > 0,
              summary.estimatedOneRepMax <= WorkoutStatistics.maxDisplayableEstimate,
              summary.maxWeight.isFinite, summary.maxWeight > 0,
              summary.maxWeight <= WorkoutStatistics.maxDisplayableEstimate else { return nil }
        return Badges(estimate: Amount(summary.estimatedOneRepMax.rounded(), unit: unit),
                      maximum: Amount(summary.maxWeight, unit: unit))
    }

    // Stay in the sheet's task so dismissal and task-ID changes cancel the off-main scan.
    @concurrent
    static func load(in container: ModelContainer, targetUnit: String) async throws -> Self {
        try Task.checkCancellation()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        try Task.checkCancellation()

        var sets: [WorkoutStatistics.ConfirmedStrengthSet] = []
        sets.reserveCapacity(sessions.count * 6)
        var explicit: Set<String> = []
        for session in sessions {
            try Task.checkCancellation()
            for set in WorkoutStatistics.confirmedStrengthSets(in: session) {
                try Task.checkCancellation()
                sets.append(set)
                if WorkoutStatistics.isRecognizedExternalLoadBasis(set.loadBasis) {
                    explicit.insert(set.normalizedExerciseName)
                }
            }
        }
        try Task.checkCancellation()
        let summaries = try WorkoutStatistics.strengthSummaryByExercise(
            from: sets, targetUnit: targetUnit, checkCancellation: Task.checkCancellation
        )
        try Task.checkCancellation()
        return Self(unit: UnitConverter.canonicalWeightUnit(targetUnit), summaries: summaries, explicitLoadNames: explicit)
    }
}
