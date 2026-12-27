import Combine
import CoreData
import Foundation
import SwiftData

/// Bounded reads for Home. After each save SwiftData runs every live query again
/// on the main thread and redraws the view that owns it, so each card keeps its
/// own small query and none holds the whole history.
@MainActor
enum HomeHistory {
    /// The workout Today offers to repeat is almost always among these.
    static let recentWorkoutCount = 20

    static var recentWorkouts: FetchDescriptor<WorkoutSession> { workouts(limit: recentWorkoutCount) }

    static var latestWorkout: FetchDescriptor<WorkoutSession> { workouts(limit: 1) }

    static var latestRun: FetchDescriptor<RunningSession> {
        var descriptor = FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 1
        return descriptor
    }

    /// The newest entry and the one its detail compares against.
    static var latestWeights: FetchDescriptor<WeightEntry> {
        var descriptor = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 2
        return descriptor
    }

    static func workouts(since start: Date) -> FetchDescriptor<WorkoutSession> {
        FetchDescriptor(predicate: #Predicate { $0.date >= start }, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    static func runs(since start: Date) -> FetchDescriptor<RunningSession> {
        FetchDescriptor(predicate: #Predicate { $0.date >= start }, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    static func weights(since start: Date) -> FetchDescriptor<WeightEntry> {
        FetchDescriptor(predicate: #Predicate { $0.date >= start }, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    /// The newest workout with sets. Empty quick starts can fill the recent
    /// page, so keep reading older pages until one turns up.
    static func repeatableWorkout(recent: [WorkoutSession], context: ModelContext) -> WorkoutSession? {
        if let match = recent.first(where: hasSets) { return match }
        var limit = recentWorkoutCount
        var seen = recent.count
        while seen >= limit {
            limit *= 2
            guard let page = try? context.fetch(workouts(limit: limit)) else { return nil }
            if let match = page.dropFirst(seen).first(where: hasSets) { return match }
            seen = page.count
        }
        return nil
    }

    static func hasSets(_ session: WorkoutSession) -> Bool { !(session.exerciseLogs ?? []).isEmpty }

    /// Bounded queries cannot see a change to older history. Local saves and
    /// iCloud imports both post one of these, often both for the same save.
    static let changes = NotificationCenter.default.publisher(for: ModelContext.didSave)
        .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
        .map { _ in }
        .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
        .eraseToAnyPublisher()

    private static func workouts(limit: Int) -> FetchDescriptor<WorkoutSession> {
        var descriptor = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = limit
        return descriptor
    }
}
