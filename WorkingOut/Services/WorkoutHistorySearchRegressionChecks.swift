#if DEBUG
import Foundation
import SwiftData

/// Compares history search with the plain rule it replaces, and counts the sets it loads.
enum WorkoutHistorySearchRegressionChecks {
    @MainActor static func run() throws -> Int {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutHistorySearch-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
            configurations: ModelConfiguration(url: directory.appendingPathComponent("fixture.store"), cloudKitDatabase: .none))
        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw WorkoutStatisticsRegressionChecks.Failure.failed(message) }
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
        return count
    }
}
#endif
