import Foundation
import SwiftData

/// The "Previous comparable" sets beside each prescribed exercise: all matching
/// sets from the newest earlier completed session that has any.
struct CoachPreviousResults: Sendable {
    /// Sessions read on the main actor before the screen can respond.
    static let recentLimit = 8

    let exercises: [CoachStrengthExercise]
    let before: Date

    static func comparable(_ result: CoachSetResult, to exercise: CoachStrengthExercise) -> Bool {
        result.state == .completed && result.performedExerciseID == exercise.exercise.key
            && result.equipment == exercise.exercise.equipment.sorted().joined(separator: ",")
            && result.repCounting == exercise.prescriptionBasis.rawValue && result.loadBasis == exercise.loadBasis.rawValue
    }

    /// Shows what the newest sessions answer, then the complete result once all of
    /// history is read off the main actor.
    @MainActor func load(in context: ModelContext, show: ([CoachSetResult]) -> Void) async throws {
        // Another context cannot see unsaved sessions, so read everything in this one.
        if Self.hasUnsavedSessions(in: context) { return show(try all(in: context)) }
        let recent = try recent(in: context)
        show(recent)
        let complete = try await all(in: context.container)
        if complete != recent { show(complete) }
    }

    private static func hasUnsavedSessions(in context: ModelContext) -> Bool {
        context.hasChanges && [context.insertedModelsArray, context.changedModelsArray, context.deletedModelsArray]
            .contains { $0.contains { $0 is CoachSessionExecution } }
    }

    /// Stops at the first session that completes the answer, or after `recentLimit`.
    func recent(in context: ModelContext) throws -> [CoachSetResult] {
        let before = before
        var descriptor = FetchDescriptor<CoachSessionExecution>(
            predicate: #Predicate { $0.statusRaw == "completed" && $0.startedAt < before },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = Self.recentLimit
        var matches = Matches(exercises)
        for session in try context.fetch(descriptor) {
            matches.add(try CoachExecutionSnapshot(storedData: session.snapshotData).setResults)
            if matches.isComplete { break }
        }
        return matches.results
    }

    /// Reads every earlier session, so one unreadable snapshot anywhere is still an error.
    func all(in context: ModelContext) throws -> [CoachSetResult] {
        let descriptor = FetchDescriptor<CoachSessionExecution>(
            predicate: #Predicate { $0.statusRaw == "completed" },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        // Copy the data out at once: a session can be deleted while the snapshots are decoded.
        let snapshots = try context.fetch(descriptor).filter { $0.startedAt < before }.map(\.snapshotData)
        var matches = Matches(exercises)
        for data in snapshots {
            try Task.checkCancellation()
            matches.add(try CoachExecutionSnapshot(storedData: data).setResults)
        }
        return matches.results
    }

    @concurrent func all(in container: ModelContainer) async throws -> [CoachSetResult] {
        try all(in: ModelContext(container))
    }

    private struct Matches {
        private let exercises: [CoachStrengthExercise]
        private var found: [[CoachSetResult]]

        init(_ exercises: [CoachStrengthExercise]) {
            self.exercises = exercises
            found = Array(repeating: [], count: exercises.count)
        }
        var isComplete: Bool { !found.contains(where: \.isEmpty) }
        var results: [CoachSetResult] { found.flatMap { $0 } }
        mutating func add(_ results: [CoachSetResult]) {
            for index in exercises.indices where found[index].isEmpty {
                found[index] = results.filter { CoachPreviousResults.comparable($0, to: exercises[index]) }
            }
        }
    }
}
