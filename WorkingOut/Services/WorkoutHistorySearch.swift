import Foundation
import OSLog
import SwiftData

/// Finds workouts by text without loading every recorded set.
@MainActor
enum WorkoutHistorySearch {
    /// Reading a few workouts directly is cheaper than scanning the store.
    private static let directReadLimit = 24
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.paceandplates", category: "history-search")
    /// True once the store has refused a search. Results stay correct, but every set is read again.
    private(set) static var storeRefusedSearch = false

    /// Keeps the order of `sessions`. `query` must be trimmed and not empty.
    static func results(in sessions: [WorkoutSession], matching query: String, context: ModelContext) -> [WorkoutSession] {
        let ownText = sessions.map { sessionTextMatches($0, query) }
        let undecided = ownText.lazy.filter { !$0 }.count
        guard undecided > directReadLimit, !hasUnsavedHistory(context),
              let matches = storeMatches(query, context: context) else {
            return zip(sessions, ownText).filter { $1 || setsMatch($0, query) }.map(\.0)
        }
        return zip(sessions, ownText).filter { $1 || matches.contains($0.persistentModelID) }.map(\.0)
    }

    private static func sessionTextMatches(_ session: WorkoutSession, _ query: String) -> Bool {
        session.title.localizedCaseInsensitiveContains(query) ||
            (session.notes?.localizedCaseInsensitiveContains(query) ?? false)
    }

    private static func setsMatch(_ session: WorkoutSession, _ query: String) -> Bool {
        (session.exerciseLogs ?? []).contains { log in
            recordedTextMatches(log, query) ||
                (log.exerciseDefinition?.name.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private static func recordedTextMatches(_ log: ExerciseLog, _ query: String) -> Bool {
        (log.exerciseName?.localizedCaseInsensitiveContains(query) ?? false) ||
            (log.notes?.localizedCaseInsensitiveContains(query) ?? false)
    }

    /// The store cannot see unsaved edits to sets, so those are read directly.
    private static func hasUnsavedHistory(_ context: ModelContext) -> Bool {
        guard context.hasChanges else { return false }
        return [context.insertedModelsArray, context.changedModelsArray, context.deletedModelsArray].contains { models in
            models.contains { $0 is ExerciseLog || $0 is WorkoutSession || $0 is ExerciseDefinition }
        }
    }

    private static func storeMatches(_ query: String, context: ModelContext) -> Set<PersistentIdentifier>? {
        do {
            return try sessionsWithMatchingSets(query, context: context)
        } catch {
            if !storeRefusedSearch {
                storeRefusedSearch = true
                let nsError = error as NSError
                logger.error("History search is reading every set domain=\(nsError.domain, privacy: .public) code=\(nsError.code)")
            }
            return nil
        }
    }

    /// Exercise names are few, so they are matched here and the store only compares identities.
    /// Notes and names outside the library are matched here too, after the store narrows them down.
    private static func sessionsWithMatchingSets(_ query: String, context: ModelContext) throws -> Set<PersistentIdentifier> {
        let library = try context.fetch(FetchDescriptor<ExerciseDefinition>())
        let matching = library.filter { $0.name.localizedCaseInsensitiveContains(query) }
        var sessions = Set<PersistentIdentifier>()
        if !matching.isEmpty {
            sessions.formUnion(try context.fetchIdentifiers(FetchDescriptor(predicate:
                usesExercises(named: matching.map(\.name), ids: matching.map(\.persistentModelID)))))
        }
        // The store also ignores accents, so it finds at least every printable ASCII match.
        // Other scripts can differ (composed and decomposed Hangul), so the store does not filter those.
        let isASCII = query.utf8.allSatisfy { (0x20...0x7E).contains($0) }
        let names = library.map(\.name)
        let other = isASCII ? otherText(outside: names, containing: query) : otherText(outside: names)
        for log in try context.fetch(FetchDescriptor(predicate: other)) where recordedTextMatches(log, query) {
            if let session = log.workoutSession { sessions.insert(session.persistentModelID) }
        }
        return sessions
    }

    // iOS 26 rejects force unwraps in these predicates and crashes on `??` before `contains`; macOS accepts more.
    // After changing one, run scripts/run_history_search_checks.py --ios.
    private static func usesExercises(named names: [String], ids: [PersistentIdentifier]) -> Predicate<WorkoutSession> {
        let yes: Bool? = true
        let recorded = #Expression<ExerciseLog, Bool> { log in log.exerciseName.flatMap { names.contains($0) } == yes }
        let linked = #Expression<ExerciseLog, Bool> { log in
            log.exerciseDefinition.flatMap { ids.contains($0.persistentModelID) } == yes
        }
        return #Predicate<WorkoutSession> { session in
            session.exerciseLogs?.contains(where: { log in recorded.evaluate(log) || linked.evaluate(log) }) == yes
        }
    }

    private static func otherText(outside names: [String], containing query: String) -> Predicate<ExerciseLog> {
        let yes: Bool? = true, no: Bool? = false
        return #Predicate<ExerciseLog> { log in
            (log.exerciseName.flatMap { names.contains($0) } == no
                && log.exerciseName?.localizedStandardContains(query) == yes)
                || (log.notes != nil && log.notes?.localizedStandardContains(query) == yes)
        }
    }

    private static func otherText(outside names: [String]) -> Predicate<ExerciseLog> {
        let no: Bool? = false
        return #Predicate<ExerciseLog> { log in
            log.exerciseName.flatMap { names.contains($0) } == no || log.notes != nil
        }
    }
}
