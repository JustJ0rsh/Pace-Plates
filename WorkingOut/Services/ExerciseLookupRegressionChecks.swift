#if DEBUG
import Foundation
import SQLite3
import SwiftData

/// The set editor's hint and history sheets while other contexts save, and when they must read everything.
enum ExerciseLookupRegressionChecks {
    private enum Failure: Error { case failed(String) }
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static let newestFirst = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])

    @MainActor static func run() throws -> Int {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ExerciseLookup-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure.failed(message) }
            count += 1
        }

        for linked in [true, false] {
            let kind = linked ? "linked" : "name-only"
            // A save that finishes before the lookup, as an iCloud import does.
            for (change, expected, apply) in changes {
                let container = try makeStore(in: directory, linked: linked)
                let context = Self.context(container)
                for session in try context.fetch(newestFirst) { _ = session.exerciseLogs?.map { $0.exerciseDefinition?.name } }
                try check(hint(context) == 50, "the \(kind) fixture starts from the newest recorded set")
                elsewhere { let writer = Self.context(container); apply(writer); try! writer.save() }
                for state in ["at once", "after the main run loop"] {
                    let walked = WorkoutStatistics.latestStrengthSet(forExerciseName: "Lift", in: try Self.context(container).fetch(newestFirst))
                    try check(hint(context) == walked?.reps && (expected == nil || walked?.reps == expected),
                              "\(kind) hint after \(change), \(state)")
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
            }

            // Saves landing between the lookup's own reads. Set 50 stays the right answer throughout.
            let container = try makeStore(in: directory, linked: linked)
            let saves = try WorkoutStatistics.latestSaves(in: Self.context(container))
            elsewhere { let writer = Self.context(container); set(20, writer).weight = 6; try! writer.save() }
            try check(saves.count == 2 && (try WorkoutStatistics.latestSaves(in: Self.context(container))) != saves,
                      "a history save is noticed even when the Coach store has saved more often")
            let race = Race()
            let finished = DispatchSemaphore(value: 0)
            Thread {
                let writer = Self.context(container)
                let session = workout(50, writer), log = set(50, writer)
                let first = definition("Lift", writer), twin = definition("LIFT!", writer)
                while !race.isStopped {
                    let turn = race.countSave()
                    if turn % 2 == 0 {
                        session.date = start.addingTimeInterval((50 + Double(turn % 9) / 10) * 86_400)
                    } else {
                        log.exerciseDefinition = turn % 4 == 1 ? twin : (linked ? first : nil)
                    }
                    try! writer.save()
                }
                finished.signal()
            }.start()
            var wrong = 0
            for _ in 0..<12 {
                let reader = Self.context(container)
                if hint(reader) != 50 { wrong += 1 }
                if try WorkoutStatistics.recentHistory(forExerciseName: "Lift", in: reader).count != 2 { wrong += 1 }
            }
            race.stop()
            finished.wait()
            try check(race.saves >= 12, "the \(kind) race saved during the lookups")
            try check(wrong == 0, "\(wrong) of 24 \(kind) lookups were wrong while another context saved")
        }

        // Only these states may load every set.
        func loaded(_ container: ModelContainer, prepare: (ModelContext) throws -> Void = { _ in }) throws -> (reps: Int?, all: Bool) {
            let lookup = Self.context(container)
            try prepare(lookup)
            let count = try loadedSets(in: lookup) { _ = WorkoutStatistics.latestStrengthSet(forExerciseName: "Never", in: lookup) }
            return (hint(lookup), count == (try lookup.fetchCount(FetchDescriptor<ExerciseLog>())))
        }
        for linked in [true, false] {
            let container = try makeStore(in: directory, linked: linked)
            try check(try loaded(container) == (50, false), "a saved library never needs the full walk")
            try check(try loaded(container) { definition("Filler", $0).name = "Renamed" } == (50, true), "unsaved edits use the full walk")
        }
        let duplicates = try makeStore(in: directory, linked: true) { writer in
            for index in 0..<9 { writer.insert(ExerciseDefinition(name: "Never" + String(repeating: "!", count: index), muscleGroup: "QA")) }
        }
        try check(try loaded(duplicates) == (50, true), "more than eight duplicate definitions use the full walk")
        let imported = try makeStore(in: directory, linked: false) { writer in
            for index in 0..<2_100 {
                let log = ExerciseLog(reps: 1, weight: 5, setNumber: 1, exerciseName: "Imported \(index)")
                writer.insert(log)
                log.workoutSession = workout(index % 50, writer)
            }
        }
        try check(try loaded(imported) == (50, true), "2,100 names without a definition use the full walk")

        count += try storedLookupChecks(schema: Schema(PersistenceController.legacyModelTypes), directory: directory)

        // Break one table so the lookup's query fails while the workouts stay readable.
        try check(WorkoutStatistics.loggedLookupFailures.isEmpty, "no lookup above failed: \(WorkoutStatistics.loggedLookupFailures)")
        let broken = try makeStore(in: directory, linked: false)
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try check(sqlite3_open(broken.configurations.first { $0.name != "Coach" }!.url.path, &database) == SQLITE_OK
                  && sqlite3_exec(database, "DROP TABLE ZEXERCISEDEFINITION", nil, nil, nil) == SQLITE_OK, "the failure fixture lost its definitions")
        for _ in 0..<3 { try check(hint(Self.context(broken)) == 50, "a failed query still finds the newest set") }
        let logged = WorkoutStatistics.loggedLookupFailures
        try check(logged.count == 1, "three failed lookups log once, not \(logged.count) times")
        try check(logged[0].wholeMatch(of: #/Exercise lookup used the full history domain=[\w.]+ code=-?\d+/#) != nil,
                  "the failure log holds only an error domain and code: \(logged[0])")
        return count
    }

    /// The set editor's hint and history sheets read the store directly. They must agree with a walk
    /// over every workout and load only a few of its sets.
    @MainActor private static func storedLookupChecks(schema: Schema, directory: URL) throws -> Int {
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration("StoredLookup", schema: schema,
            url: directory.appendingPathComponent("lookup.store"), cloudKitDatabase: .none)])
        let context = Self.context(container)
        let press = ExerciseDefinition(name: "Développé Couché", muscleGroup: "Chest")
        let twin = ExerciseDefinition(name: "  DE\u{301}VELOPPE\u{301}—couche\u{301} ", muscleGroup: "Chest")
        let filler = ExerciseDefinition(name: "Filler", muscleGroup: "Back")
        let never = ExerciseDefinition(name: "Never", muscleGroup: "Back")
        [press, twin, filler, never].forEach(context.insert)
        func add(_ session: WorkoutSession, _ name: String?, _ definition: ExerciseDefinition?, reps: Int, set: Int = 1) -> ExerciseLog {
            let log = ExerciseLog(reps: reps, weight: 40, setNumber: set, exerciseName: name)
            context.insert(log)
            log.exerciseDefinition = definition
            log.workoutSession = session
            return log
        }
        // Workouts 60...62 share one date. Later workouts hold only fillers and an unchecked plan.
        var sessions: [WorkoutSession] = []
        for index in 0..<120 {
            let day = (60...62).contains(index) ? 60 : index
            let session = WorkoutSession(date: start.addingTimeInterval(Double(day) * 86_400), title: "W\(index)")
            context.insert(session)
            sessions.append(session)
            for set in 1...6 { _ = add(session, "Filler", set == 1 ? nil : filler, reps: 5, set: set) }
        }
        _ = add(sessions[10], "Old", press, reps: 10)
        _ = add(sessions[60], nil, twin, reps: 11)
        let tied = add(sessions[61], "développé  couché", nil, reps: 12)
        _ = add(sessions[62], "Développé Couché", press, reps: 0)
        sessions[90].completionProvenance = "planned_workout"
        _ = add(sessions[90], "Développé Couché", press, reps: 13)
        // More empty sets than one page holds sit between today and the only real one.
        for session in sessions[20..<110] { for set in 1...2 { _ = add(session, "Paged", nil, reps: 0, set: set) } }
        _ = add(sessions[5], "Paged", nil, reps: 9)
        let draft = add(sessions[119], "Never", never, reps: 0)
        try context.save()

        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure.failed(message) }
            count += 1
        }
        func compare(_ context: ModelContext, _ state: String) throws {
            for name in ["Développé Couché", "DÉVELOPPÉ-COUCHÉ", "Developpe Couche", "Old", "Filler", "Paged", "Never", "Unknown", " - "] {
                for excluded in [nil, tied.id, draft.id] {
                    let walked = WorkoutStatistics.latestStrengthSet(forExerciseName: name, excludingLogID: excluded,
                                                                     in: try context.fetch(newestFirst))
                    try check(WorkoutStatistics.latestStrengthSet(forExerciseName: name, excludingLogID: excluded, in: context) == walked,
                              "stored hint matches the full walk for \(name), \(state)")
                }
                let target = WorkoutStatistics.normalizeExerciseName(name)
                let walked = try context.fetch(newestFirst).lazy.map {
                    WorkoutStatistics.confirmedHistorySets(in: $0, normalizedExerciseName: target).map(\.id)
                }.filter { !$0.isEmpty }.prefix(3)
                let found = try WorkoutStatistics.recentHistory(forExerciseName: name, in: context).map { $0.sets.map(\.id) }
                // With unsaved edits, iOS 26.0 reorders workouts that share a date on every fetch.
                try check(context.hasChanges ? Set(found) == Set(walked) : found == Array(walked),
                          "stored history matches the full walk for \(name), \(state)")
            }
        }
        try compare(Self.context(container), "saved")
        let edited = Self.context(container)
        let recent = try edited.fetch(newestFirst)
        recent[0].exerciseLogs?.first?.exerciseName = "Unknown"
        recent[0].exerciseLogs?.first?.exerciseDefinition = nil
        recent.first { $0.title == "W10" }?.date = start.addingTimeInterval(200 * 86_400)
        try check(edited.hasChanges, "the lookup fixture has unsaved edits")
        try compare(edited, "unsaved edits")

        let total = try context.fetchCount(FetchDescriptor<ExerciseLog>())
        for name in ["Never", "Unknown", "Développé Couché"] {
            let lookup = Self.context(container)
            let hint = try loadedSets(in: lookup) {
                _ = WorkoutStatistics.latestStrengthSet(forExerciseName: name, excludingLogID: draft.id, in: lookup)
            }
            let sheet = try loadedSets(in: lookup) { _ = try WorkoutStatistics.recentHistory(forExerciseName: name, in: lookup) }
            try check(hint < 250 && sheet < 250, "\(name) lookup loaded \(hint) then \(sheet) of \(total) sets")
        }
        return count
    }

    private static let changes: [(String, Int?, @Sendable (ModelContext) -> Void)] = [
        ("moving the workout later", 50, { workout(50, $0).date = start.addingTimeInterval(60.5 * 86_400) }),
        ("moving the workout before the older one", 20, { workout(50, $0).date = start.addingTimeInterval(5.5 * 86_400) }),
        ("deleting the workout", 20, { $0.delete(workout(50, $0)) }),
        ("deleting the set", 20, { $0.delete(set(50, $0)) }),
        ("editing the set", 51, { set(50, $0).reps = 51 }),
        ("emptying the set", 20, { set(50, $0).reps = 0 }),
        ("moving the set to an older workout", 20, { set(50, $0).workoutSession = workout(10, $0) }),
        ("merging into a duplicate definition", 50, { set(50, $0).exerciseDefinition = definition("LIFT!", $0) }),
        ("renaming the definition", nil, { definition("Lift", $0).name = "Other" }),
        ("deleting the definition", 50, { $0.delete(definition("Lift", $0)) }),
        ("adding a newer workout", 77, { context in
            let session = WorkoutSession(date: start.addingTimeInterval(200 * 86_400), title: "New")
            context.insert(session)
            let log = ExerciseLog(reps: 77, weight: 5, setNumber: 1, exerciseName: "Lift")
            context.insert(log)
            log.workoutSession = session
        }),
    ]

    /// 100 workouts, with "Lift" done in workouts 20 and 50 and left empty in later ones. A second
    /// store has saved more often, as the app's Coach store may have.
    private static func makeStore(in directory: URL, linked: Bool, extra: (ModelContext) -> Void = { _ in }) throws -> ModelContainer {
        let history = Schema(PersistenceController.legacyModelTypes), coach = Schema(CoachPersistence.modelTypes)
        let name = UUID().uuidString
        let container = try ModelContainer(for: Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes), configurations: [
            ModelConfiguration(schema: history, url: directory.appendingPathComponent("\(name).store"), cloudKitDatabase: .none),
            ModelConfiguration("Coach", schema: coach, url: directory.appendingPathComponent("\(name)-coach.store"), cloudKitDatabase: .none),
        ])
        let writer = Self.context(container)
        let lift = ExerciseDefinition(name: "Lift", muscleGroup: "QA"), filler = ExerciseDefinition(name: "Filler", muscleGroup: "QA")
        [lift, filler, ExerciseDefinition(name: "LIFT!", muscleGroup: "QA")].forEach(writer.insert)
        for index in 0..<100 {
            let session = WorkoutSession(date: start.addingTimeInterval(Double(index) * 86_400), title: "W\(index)")
            writer.insert(session)
            func add(_ name: String, _ definition: ExerciseDefinition?, reps: Int, set: Int) {
                let log = ExerciseLog(reps: reps, weight: 5, setNumber: set, exerciseName: name)
                writer.insert(log)
                log.exerciseDefinition = definition
                log.workoutSession = session
            }
            for set in 1...3 { add("Filler", linked ? filler : nil, reps: 1, set: set) }
            if index == 20 || index == 50 { add("Lift", linked ? lift : nil, reps: index, set: 1) }
            if (51..<80).contains(index) { for set in 1...3 { add("Lift", linked ? lift : nil, reps: 0, set: set) } }
        }
        try writer.save()
        extra(writer)
        try writer.save()
        for _ in 0..<5 { writer.insert(CoachPlanRevision()); try writer.save() }
        return container
    }

    private static func context(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    /// Sets a lookup leaves loaded. A context drops models nobody holds, so the workouts are held until they are counted.
    @MainActor private static func loadedSets(in context: ModelContext, by lookup: () throws -> Void) throws -> Int {
        let workouts = try context.fetch(newestFirst)
        let ids = try context.fetchIdentifiers(FetchDescriptor<ExerciseLog>())
        try lookup()
        return withExtendedLifetime(workouts) { ids.filter { (context.registeredModel(for: $0) as ExerciseLog?) != nil }.count }
    }

    @MainActor private static func hint(_ context: ModelContext) -> Int? {
        WorkoutStatistics.latestStrengthSet(forExerciseName: "Lift", in: context)?.reps
    }

    private static func workout(_ index: Int, _ context: ModelContext) -> WorkoutSession {
        let title = "W\(index)"
        return try! context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.title == title })).first!
    }

    private static func set(_ reps: Int, _ context: ModelContext) -> ExerciseLog {
        try! context.fetch(FetchDescriptor<ExerciseLog>(predicate: #Predicate { $0.reps == reps })).first!
    }

    private static func definition(_ name: String, _ context: ModelContext) -> ExerciseDefinition {
        try! context.fetch(FetchDescriptor<ExerciseDefinition>(predicate: #Predicate { $0.name == name })).first!
    }

    private static func elsewhere(_ work: @escaping @Sendable () -> Void) {
        let finished = DispatchSemaphore(value: 0)
        Thread { work(); finished.signal() }.start()
        finished.wait()
    }

    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false, count = 0
        var isStopped: Bool { lock.withLock { stopped } }
        var saves: Int { lock.withLock { count } }
        func stop() { lock.withLock { stopped = true } }
        func countSave() -> Int { lock.withLock { count += 1; return count } }
    }
}
#endif
