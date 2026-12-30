import Foundation
import SwiftData

// No Game Center preparation or submission can run in this host fixture.
@MainActor final class GameCenterService {
    static let shared = GameCenterService()
    let isCommunityAccessEnabled = false
    func performWithCommunityConsent<Value>(prepare: (@escaping (Value) -> Void) -> Void,
                                           submit: @escaping (Value) -> Void) {}
}

@main
struct WorkoutStatisticsChecks {
    @MainActor static func main() async throws {
        var count = try WorkoutStatisticsRegressionChecks.run()
        count += try await WorkoutStatisticsRegressionChecks.runHomeRefresh()
        count += try WorkoutHistorySearchRegressionChecks.run()
        count += try await pickerChecks()
        count += try ExerciseArtChecks.run()
        count += try PlanRunChecks.run()
        print("Workout statistics: \(count) checks passed")
    }

    @MainActor private static func pickerChecks() async throws -> Int {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
                                           configurations: configuration)
        let context = container.mainContext
        let session = WorkoutSession()
        context.insert(session)
        let log = ExerciseLog(reps: 8, weight: 135, weightUnit: "lbs", exerciseName: "Bench Press")
        log.workoutSession = session
        context.insert(log)
        try context.save()

        // The child cannot start on this actor until after cancellation.
        let cancelled = Task { @MainActor in
            try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw WorkoutStatisticsRegressionChecks.Failure.failed("cancelled picker returned a result")
        } catch is CancellationError {}

        let initial = try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        guard let pounds = initial.badges(for: "bench press", preferredUnit: "lb", requiresExternalLoad: false),
              pounds.estimate.visible == "171 lbs", pounds.maximum.visible == "135 lbs" else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("picker did not read the saved set")
        }
        guard initial.badges(for: "bench press", preferredUnit: "kg", requiresExternalLoad: false) == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("pounds displayed while waiting for kilograms")
        }
        guard initial.badges(for: "bench press", preferredUnit: "lbs", requiresExternalLoad: true) == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("bodyweight badge without an explicit load")
        }
        let metric = try await ExerciseCatalogStrength.load(in: container, targetUnit: "kilograms")
        let kg = UnitConverter.weight(135, from: "lbs", to: "kg")
        guard let kilos = metric.badges(for: "bench press", preferredUnit: "kg", requiresExternalLoad: false),
              kilos.estimate.visible == "78 kg", kilos.maximum.visible == "\(WorkoutSetInput.weightLabel(kg)) kg",
              kilos.estimate.spoken == Measurement(value: 78, unit: UnitMass.kilograms)
                .formatted(.measurement(width: .wide, usage: .asProvided)),
              pounds.maximum.spoken == Measurement(value: 135, unit: UnitMass.pounds)
                .formatted(.measurement(width: .wide, usage: .asProvided)) else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("badge amounts or spoken units did not convert")
        }
        log.weight = 155
        try context.save()
        let edited = try await ExerciseCatalogStrength.load(in: container, targetUnit: "lbs")
        guard session.exerciseLogs?.count == 1, edited.summaries["bench press"]?.estimatedOneRepMax.rounded() == 196 else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("fresh picker scan missed an in-place edit")
        }
        // Reading a set's parent back during the scan would keep the whole history alive after it.
        weak var scanned: ExerciseLog?
        try autoreleasepool {
            let scan = ModelContext(container)
            let sessions = try scan.fetch(FetchDescriptor<WorkoutSession>())
            guard sessions.flatMap({ WorkoutStatistics.confirmedStrengthSets(in: $0) }).count == 1 else {
                throw WorkoutStatisticsRegressionChecks.Failure.failed("scan fixture lost its set")
            }
            scanned = sessions.first?.exerciseLogs?.first
            guard scanned != nil else {
                throw WorkoutStatisticsRegressionChecks.Failure.failed("scan fixture has no live set")
            }
        }
        guard scanned == nil else {
            throw WorkoutStatisticsRegressionChecks.Failure.failed("strength scan kept its sets in memory")
        }
        return 7
    }
}
