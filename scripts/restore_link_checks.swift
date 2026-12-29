import Darwin
import CoreLocation
import Foundation
import SwiftData

// Host stand-ins for app types a restore never reaches: no Health, notification or run-tracking work.
struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = true
    let shouldSkipAutomationSideEffects = true
}
@MainActor final class RunTracker {
    static let shared = RunTracker()
    func checkpointForBackup(context: ModelContext) throws {}
    nonisolated static func downsampleRouteForStorage(_ route: [CLLocation], maxPoints: Int, minDistance: Double) -> [CLLocation] { route }
}
enum CoachRepositoryError: Error { case invalidValue(String), localOwnershipRequired }
struct ElevationCalculator {
    static func calculateElevationMetrics(from coordinates: [RunCoordinate]) -> (ascent: Double, descent: Double, min: Double, max: Double)? { nil }
}

@main
struct RestoreLinkChecks {
    @MainActor static var count = 0
    @MainActor static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("FAILED: \(message)")
            exit(1)
        }
        count += 1
    }

    @MainActor static func main() throws {
        try checkLinks()
        try checkWork()
        print("Restore links: \(count) checks passed")
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }
    static let day = Date(timeIntervalSinceReferenceDate: 780_000_000)

    @MainActor static func store() throws -> ModelContext {
        let schema = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        let context = ModelContext(try ModelContainer(for: schema, configurations:
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        context.autosaveEnabled = false
        return context
    }

    // MARK: Fixture rows

    @MainActor static func workout(_ n: Int, in context: ModelContext) -> WorkoutSession {
        let row = WorkoutSession(id: id(n), date: day.addingTimeInterval(Double(n)), title: "Workout \(n)", executionStatus: .completed)
        context.insert(row)
        return row
    }
    @MainActor static func set(_ n: Int, _ definition: ExerciseDefinition?, _ session: WorkoutSession?, name: String = "Bench Press", in context: ModelContext) {
        let row = ExerciseLog(id: id(n), reps: 5, weight: 60, setNumber: n, exerciseName: name, isCompleted: true)
        context.insert(row)
        row.exerciseDefinition = definition
        row.workoutSession = session
    }
    @MainActor static func templateExercise(_ n: Int, _ template: WorkoutTemplate?, in context: ModelContext) {
        let row = TemplateExercise(id: id(n), name: "Move \(n)", order: n, sets: 3, reps: 8)
        context.insert(row)
        row.template = template
    }
    @MainActor static func run(_ n: Int, km: Double = 5, in context: ModelContext) {
        context.insert(RunningSession(id: id(n), date: day.addingTimeInterval(Double(n) * 9000), distance: km, distanceUnit: "km",
                                      duration: 1500, healthWorkoutUUID: "health-\(n)-\(km)", activityType: "running"))
    }
    @MainActor static func plan(_ n: Int, _ title: String, in context: ModelContext) -> TrainingPlan {
        let row = TrainingPlan(id: id(n), title: title, goal: "Goal", source: "manual", status: "archived", startDate: day)
        context.insert(row)
        return row
    }
    @MainActor static func planned(_ n: Int, _ plan: TrainingPlan?, in context: ModelContext) {
        let row = PlannedSession(id: id(n), title: "Day \(n)", activityType: "run", scheduledDate: day, weekIndex: 0, dayIndex: 0)
        context.insert(row)
        row.plan = plan
    }
    /// Points a saved row at a parent the backup does not contain.
    static func relinking(_ file: BackupFile, _ list: String, _ n: Int, _ field: String, to parent: Int) throws -> BackupFile {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(file)) as! [String: Any]
        object[list] = (object[list] as! [[String: Any]]).map { row in
            row["id"] as? String == id(n).uuidString ? row.merging([field: id(parent).uuidString]) { $1 } : row
        }
        return try JSONDecoder().decode(BackupFile.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: Same links as before

    @MainActor static func checkLinks() throws {
        let source = try store()
        let bench = ExerciseDefinition(id: id(1), name: "Bench Press", muscleGroup: "Chest")
        source.insert(bench)
        let held = workout(10, in: source), added = workout(11, in: source)
        set(100, bench, held, in: source)
        set(101, bench, held, in: source); set(102, bench, added, in: source); set(103, bench, nil, in: source)
        set(104, bench, added, name: "Unknown move", in: source); set(105, bench, held, in: source)
        let template = WorkoutTemplate(id: id(20), title: "Template", createdDate: day)
        source.insert(template)
        for n in 200...203 { templateExercise(n, n == 202 ? nil : template, in: source) }
        run(30, in: source); run(31, in: source)
        let block = plan(40, "Block", in: source), next = plan(41, "Next", in: source)
        planned(400, block, in: source); planned(401, block, in: source); planned(402, next, in: source); planned(403, nil, in: source)
        try source.save()
        var file = try DataBackupService.capture(context: source)
        file = try relinking(file, "exerciseLogs", 104, "exerciseDefinitionId", to: 900)
        file = try relinking(file, "exerciseLogs", 105, "workoutSessionId", to: 901)
        file = try relinking(file, "templateExercises", 203, "templateId", to: 902)

        // The phone already holds a set, a template exercise and two runs that share one ID.
        let phone = try store()
        let localBench = ExerciseDefinition(id: id(1), name: "Bench Press", muscleGroup: "Chest")
        phone.insert(localBench)
        let localHeld = workout(10, in: phone)
        set(100, localBench, localHeld, in: phone); set(150, localBench, localHeld, in: phone)
        let localTemplate = WorkoutTemplate(id: id(20), title: "Template", createdDate: day)
        phone.insert(localTemplate)
        templateExercise(200, localTemplate, in: phone)
        run(30, in: phone); run(30, km: 7, in: phone)
        try phone.save()
        let firstTwin = try phone.fetch(FetchDescriptor<RunningSession>()).first!

        try DataBackupService.restoreLegacy(file, context: phone, save: false)
        try checkRestored(phone, "before save")
        try phone.save()
        try checkRestored(phone, "after save")
        try checkRestored(ModelContext(phone.container), "in a new context")
        let merged = try phone.fetch(FetchDescriptor<RunningSession>()).filter { $0.linkedHealthWorkoutUUIDsRaw.contains("health-30-5.0") && !$0.linkedHealthWorkoutUUIDsRaw.isEmpty }
        check(merged.count == 1 && merged[0] === firstTwin, "a run ID held twice merges into the first fetched row")

        try DataBackupService.restoreLegacy(file, context: phone)
        try checkRestored(phone, "after restoring twice")
    }

    @MainActor static func checkRestored(_ context: ModelContext, _ stage: String) throws {
        func ids<Row: PersistentModel>(_ rows: [Row]?, _ key: KeyPath<Row, UUID>) -> [UUID] { (rows ?? []).map { $0[keyPath: key] }.sorted { $0.uuidString < $1.uuidString } }
        let definitions = try context.fetch(FetchDescriptor<ExerciseDefinition>())
        check(definitions.count == 1 && ids(definitions[0].logs, \.id) == [100, 101, 102, 103, 105, 150].map(id), "an exercise lists each set once \(stage)")
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date)]))
        check(sessions.map { ids($0.exerciseLogs, \.id) } == [[100, 101, 150], [102, 104]].map { $0.map(id) }, "a workout keeps its own sets and gains the restored ones \(stage)")
        for set in try context.fetch(FetchDescriptor<ExerciseLog>()) {
            check(set.exerciseDefinition === (set.id == id(104) ? nil : definitions[0]), "a set finds its exercise \(stage)")
            check(set.workoutSession.map { $0.exerciseLogs?.filter { $0 === set }.count == 1 } ?? [id(103), id(105)].contains(set.id), "a set and its workout agree \(stage)")
        }
        let templates = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        check(templates.count == 1 && ids(templates[0].exercises, \.id) == [200, 201].map(id), "a template lists each exercise once \(stage)")
        for exercise in try context.fetch(FetchDescriptor<TemplateExercise>()) {
            check(exercise.template === ([id(200), id(201)].contains(exercise.id) ? templates[0] : nil), "a template exercise finds its template \(stage)")
        }
        let plans = try context.fetch(FetchDescriptor<TrainingPlan>(sortBy: [SortDescriptor(\.title)]))
        check(plans.map { ids($0.sessions, \.id) } == [[400, 401], [402]].map { $0.map(id) }, "a program lists its sessions \(stage)")
        let loose = try context.fetch(FetchDescriptor<PlannedSession>()).filter { $0.plan == nil }
        check(loose.map(\.id) == [id(403)], "a session without a program stays loose \(stage)")
    }

    // MARK: Work per row

    /// Instructions this process has executed: unlike time, almost independent of how busy the Mac is.
    static func instructions() -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        precondition(result == 0 && usage.ri_instructions > 0, "this Mac does not count instructions")
        return usage.ri_instructions
    }

    /// Restoring twice the rows must cost about twice as much. Rereading every earlier row
    /// for each new one costs about four times as much.
    @MainActor static func checkWork() throws {
        func work(_ rows: Int, ontoItself: Bool = false, _ fill: (ModelContext, Int) -> Void) throws -> Double {
            let source = try store()
            fill(source, rows)
            try source.save()
            let file = try DataBackupService.capture(context: source)
            let destination = ontoItself ? source : try store()
            let before = instructions()
            try DataBackupService.restoreLegacy(file, context: destination, save: false)
            return Double(instructions() - before)
        }
        func checkGrowth(_ name: String, _ rows: Int, ontoItself: Bool = false, _ fill: (ModelContext, Int) -> Void) throws {
            _ = try work(10, ontoItself: ontoItself, fill) // first-use setup is not part of the comparison
            let small = try work(rows, ontoItself: ontoItself, fill), large = try work(rows * 2, ontoItself: ontoItself, fill)
            print(String(format: "%@: %d rows %.0fM, %d rows %.0fM instructions, %.2fx", name, rows, small / 1e6, rows * 2, large / 1e6, large / small))
            check(large / small < 3, "\(name): cost per row grows with the number of rows")
        }
        try checkGrowth("Sets", 1000) { context, rows in
            let definition = ExerciseDefinition(id: id(1), name: "Bench Press", muscleGroup: "Chest"), session = workout(2, in: context)
            context.insert(definition)
            for n in 0..<rows { set(1000 + n, definition, session, in: context) }
        }
        try checkGrowth("Template exercises", 1000) { context, rows in
            let template = WorkoutTemplate(id: id(1), title: "Template", createdDate: day)
            context.insert(template)
            for n in 0..<rows { templateExercise(1000 + n, template, in: context) }
        }
        try checkGrowth("Runs already on the phone", 1000, ontoItself: true) { context, rows in
            for n in 0..<rows { run(1000 + n, in: context) }
        }
        try checkGrowth("Planned sessions", 200) { context, rows in
            for n in 0..<rows { planned(1000 + n, plan(10_000 + n, "Plan \(n)", in: context), in: context) }
        }
    }
}
