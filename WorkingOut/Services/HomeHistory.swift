import Combine
import CoreData
import Foundation
import Observation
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
    /// One refresh covers each 50 ms, so a long import cannot hold it off.
    static let changes = Deferred {
        var isWaiting = false
        return NotificationCenter.default.publisher(for: ModelContext.didSave)
            .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
            .map { _ in }
            .receive(on: DispatchQueue.main)
            .filter { defer { isWaiting = true }; return !isWaiting }
            .delay(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .handleEvents(receiveOutput: { isWaiting = false })
    }
    .eraseToAnyPublisher()

    private static func workouts(limit: Int) -> FetchDescriptor<WorkoutSession> {
        var descriptor = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = limit
        return descriptor
    }
}

/// Recounts Home's streak off the main thread, one count at a time. A change
/// during a count starts another after it, so the last count always reads the
/// last change and an older result can never replace a newer one.
@MainActor
@Observable
final class HomeStreakCounter {
    struct Request: Equatable {
        let container: ModelContainer
        let weekly: Bool
        let today: Date
    }

    private(set) var counted: (request: Request, count: Int)?
    @ObservationIgnored private var latest: Request?
    @ObservationIgnored private var isOutdated = false
    @ObservationIgnored private var isCounting = false

    func recount(_ request: Request) async {
        latest = request
        isOutdated = true
        guard !isCounting else { return }
        isCounting = true
        defer { isCounting = false }
        while isOutdated, let request = latest {
            isOutdated = false
            let count = await Task.detached(priority: .userInitiated) {
                try? StreakService.homeStreak(using: ModelContext(request.container), weekly: request.weekly)
            }.value
            if let count, request == latest { counted = (request, count) }
        }
    }
}
