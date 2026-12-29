#if DEBUG
import Foundation
import SwiftData

/// Compares history search with the plain rule it replaces, and counts the sets it loads.
enum WorkoutHistorySearchRegressionChecks {
    enum Failure: Error { case failed(String) }

    @MainActor static func run(randomSearches: Int = 300) throws -> Int {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutHistorySearch-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
            configurations: ModelConfiguration(url: directory.appendingPathComponent("fixture.store"), cloudKitDatabase: .none))
        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure.failed(message) }
            count += 1
        }

        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let library = ["Bench Press", "Café Curl", "Row", "胸筋 Press"].map { ExerciseDefinition(name: $0, muscleGroup: "QA") }
        library.forEach(writer.insert)
        let recorded: [String?] = [nil, "Bench Press", "Old Bench", "Cafe\u{301} Imported", "50% off_day", "What?*", "ﬁtness", "Straße", "한글"]
        let notes: [String?] = [nil, nil, nil, "slow tempo", "café before", "\"quoted\" 💪🏽", "a_b%c*d?"]
        for index in 0..<120 {
            let session = WorkoutSession(date: Date(timeIntervalSinceReferenceDate: Double(index / 3) * 86_400),
                                         notes: index % 17 == 0 ? "Deload week" : nil, title: index % 11 == 0 ? "Push" : "Session")
            writer.insert(session)
            for set in 0..<3 {
                let log = ExerciseLog(setNumber: set, exerciseName: recorded[(index + set) % recorded.count],
                                      notes: notes[(index * 3 + set) % notes.count])
                writer.insert(log)
                log.exerciseDefinition = (index + set) % 3 == 0 ? library[index % library.count] : nil
                log.workoutSession = session
            }
        }
        try writer.save()

        func open() throws -> (ModelContext, [WorkoutSession]) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return (context, try context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])))
        }
        func expected(_ sessions: [WorkoutSession], _ query: String) -> [PersistentIdentifier] {
            sessions.filter { session in
                ([session.title, session.notes] + (session.exerciseLogs ?? []).flatMap {
                    [$0.exerciseName, $0.exerciseDefinition?.name, $0.notes]
                }).contains { $0?.localizedCaseInsensitiveContains(query) == true }
            }.map(\.persistentModelID)
        }
        let queries = ["zzz", "bench", "BENCH", "b", "old", "cafe", "café", "Cafe\u{301}", "tempo", "deload", "push", "50%", "%", "_", "*", "?",
                       "\"", "'", "\\", "fi", "ﬁ", "ss", "ß", "💪", "💪🏽", "胸", "한", "\u{1112}\u{1161}\u{11AB}", "\u{301}", "press"]
        for query in queries {
            let (context, sessions) = try open()
            let found = WorkoutHistorySearch.results(in: sessions, matching: query, context: context).map(\.persistentModelID)
            try check(found == expected(sessions, query), "history search changed the workouts or order for \(query)")
        }

        let logIDs = try writer.fetchIdentifiers(FetchDescriptor<ExerciseLog>())
        for query in ["zzz", "bench press", "row"] {
            let (context, sessions) = try open()
            _ = WorkoutHistorySearch.results(in: sessions, matching: query, context: context)
            let loaded = logIDs.filter { id in (context.registeredModel(for: id) as ExerciseLog?) != nil }.count
            try check(loaded == 0, "searching for \(query) loaded \(loaded) of \(logIDs.count) sets")
        }

        let (context, sessions) = try open()
        let edited = sessions[60]
        edited.exerciseLogs?.first?.notes = "unsaved phrase"
        try check(WorkoutHistorySearch.results(in: sessions, matching: "unsaved phrase", context: context).map(\.id) == [edited.id],
                  "history search missed an unsaved set edit")
        try context.save()
        try check(WorkoutHistorySearch.results(in: sessions, matching: "unsaved phrase", context: context).map(\.id) == [edited.id],
                  "history search missed a saved set edit")

        // A workout and exercise created in the context that then searches for them.
        let added = WorkoutSession(date: .distantFuture, title: "Session")
        let addedExercise = ExerciseDefinition(name: "Zercher Squat", muscleGroup: "QA")
        let addedLog = ExerciseLog(exerciseName: nil)
        context.insert(added)
        context.insert(addedExercise)
        context.insert(addedLog)
        addedLog.exerciseDefinition = addedExercise
        addedLog.workoutSession = added
        try context.save()
        try check(WorkoutHistorySearch.results(in: [added] + sessions, matching: "zercher", context: context).map(\.id) == [added.id],
                  "history search missed a workout created on this screen")

        // An import changes records this context already holds, from its own connection to the store.
        for log in sessions.flatMap({ $0.exerciseLogs ?? [] }) { _ = (log.notes, log.exerciseName, log.exerciseDefinition?.name) }
        let importContainer = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
            configurations: ModelConfiguration(url: directory.appendingPathComponent("fixture.store"), cloudKitDatabase: .none))
        let importer = ModelContext(importContainer)
        importer.autosaveEnabled = false
        // The workout added above is not among the searched sessions, so its set must stay unchanged.
        let imported = try importer.fetch(FetchDescriptor<ExerciseLog>(sortBy: [SortDescriptor(\.id)])).filter { $0.id != addedLog.id }
        func checkImport(_ query: String, _ change: String, _ apply: () throws -> Void) throws {
            try apply()
            try importer.save()
            let current = try open().1
            let found = Set(WorkoutHistorySearch.results(in: sessions, matching: query, context: context).map(\.id))
            let wanted = Set(current.filter { expected([$0], query).isEmpty == false }.map(\.id))
            try check(found == wanted, "history search was out of date after an import \(change)")
        }
        try checkImport("imported note", "added a note") { imported[0].notes = "imported note" }
        try checkImport("imported note", "removed a note") { imported[0].notes = nil }
        try checkImport("imported name", "renamed a set") { imported[1].exerciseName = "imported name" }
        try checkImport("imported exercise", "renamed an exercise") {
            try importer.fetch(FetchDescriptor<ExerciseDefinition>(predicate: #Predicate { $0.name == "Row" })).first?.name = "Imported Exercise"
        }
        try checkImport("tempo", "deleted sets") { imported.filter { $0.notes == "slow tempo" }.prefix(20).forEach(importer.delete) }

        // Searches over random text, then an empty library and a large one.
        var random = SplitMix(state: 7)
        let pieces = (recorded + notes + library.map(\.name)).compactMap { $0 }.map(Array.init) + ["\u{0}", " \n", "é", "?*"].map(Array.init)
        let (randomContext, randomSessions) = try open()
        for _ in 0..<randomSearches {
            let piece = pieces.randomElement(using: &random)!
            let start = Int.random(in: 0..<piece.count, using: &random)
            let text = String(piece[start..<min(piece.count, start + Int.random(in: 1...4, using: &random))])
            let query = (Bool.random(using: &random) ? text.uppercased() : text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { continue }
            let found = WorkoutHistorySearch.results(in: randomSessions, matching: query, context: randomContext).map(\.persistentModelID)
            try check(found == expected(randomSessions, query), "random history search differed for \(query)")
        }
        for size in [0, 2_000] {
            for exercise in try writer.fetch(FetchDescriptor<ExerciseDefinition>()) { writer.delete(exercise) }
            for index in 0..<size { writer.insert(ExerciseDefinition(name: "Lift \(index)", muscleGroup: "QA")) }
            try writer.save()
            for query in ["bench", "lift", "é", "tempo"] {
                let (context, sessions) = try open()
                let found = WorkoutHistorySearch.results(in: sessions, matching: query, context: context).map(\.persistentModelID)
                try check(found == expected(sessions, query), "history search differed for \(query) with \(size) exercises")
            }
        }

        // A refused query still gives the right answer by reading every set, so only this notices it.
        try check(!WorkoutHistorySearch.storeRefusedSearch, "this OS version refused a history search query")
        return count
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var value = (state ^ (state >> 30)) &* 0xBF58476D1CE4E5B9
            value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
            return value ^ (value >> 31)
        }
    }
}
#endif
