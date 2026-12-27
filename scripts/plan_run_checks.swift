import Foundation
import SQLite3
import SwiftData

/// Matching a plan against only the runs since it started must leave the same
/// plan, sessions and runs as matching it against the whole history.
@MainActor
enum PlanRunChecks {
    private static let day: TimeInterval = 86_400

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func uuid() -> UUID {
            let a = next(), b = next()
            return withUnsafeBytes(of: (a, b)) { UUID(uuid: $0.load(as: uuid_t.self)) }
        }
        mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
    }

    private static func context(_ url: URL) throws -> ModelContext {
        let schema = Schema([RunningPlan.self, RunningPlanSession.self, RunningSession.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        context.autosaveEnabled = false
        return context
    }

    private static func build(_ g: inout Random, in context: ModelContext) throws {
        // Monday 2 March 2026. The plan crosses the US and European clock changes.
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 2))!
        let start = g.chance(40) ? base : base.addingTimeInterval(Double.random(in: 0..<day, using: &g))
        let plan = RunningPlan(name: "Plan", style: "hybrid", targetDistanceMeters: 10_000, primaryGoal: "hybrid", durationWeeks: 4,
                               daysPerWeek: 4, startDate: start, isActive: true, updatedAt: .distantPast)
        context.insert(plan)

        var runs: [RunningSession] = []
        for _ in 0..<Int.random(in: 0...30, using: &g) {
            var date: Date
            switch Int.random(in: 0..<10, using: &g) {
            case 0: date = start
            case 1: date = Date(timeIntervalSinceReferenceDate: start.timeIntervalSinceReferenceDate.nextDown)
            case 2: date = Date(timeIntervalSinceReferenceDate: start.timeIntervalSinceReferenceDate.nextUp)
            case 3: date = base.addingTimeInterval(Double.random(in: 0..<day, using: &g))
            default: date = start.addingTimeInterval(Double.random(in: -10 * day...30 * day, using: &g))
            }
            // Runs at exactly the same time match in either order, before and now.
            while runs.contains(where: { $0.date == date }) {
                date = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.nextUp)
            }
            let miles = g.chance(30)
            let run = RunningSession(id: g.uuid(), date: date, distance: Double([3, 5, 8].randomElement(using: &g)!) / (miles ? 1.60934 : 1),
                                     distanceUnit: miles ? "mi" : "km", duration: 1800, locations: Data(repeating: 7, count: 500),
                                     activityType: ["running", "running", "walking", "hiking", "cycling"].randomElement(using: &g)!)
            if g.chance(8) { run.canonicalPlannedSessionID = g.uuid() }
            context.insert(run)
            runs.append(run)
        }
        for index in 0..<28 {
            var scheduled: Date? = RunAssistantWeekday.scheduledDate(startDate: start, weekOffset: index / 7, weekday: index % 7 + 1)
            if g.chance(10) { scheduled = scheduled!.addingTimeInterval(Double(Int.random(in: -3...3, using: &g)) * day) } // moved
            if g.chance(5) { scheduled = nil }
            let timed = g.chance(20)
            let session = RunningPlanSession(id: g.uuid(), weekIndex: index / 7, dayIndex: index % 7, scheduledDate: scheduled, sessionType: "easy",
                                             targetDistanceMeters: timed ? nil : Double([3000, 5000, 8000].randomElement(using: &g)!),
                                             targetDurationSeconds: timed ? 1800 : nil, intensityLevel: "easy")
            context.insert(session)
            session.plan = plan
            // Some sessions already point at a run, which can be older than the plan.
            guard g.chance(35), let run = runs.randomElement(using: &g) else { continue }
            session.status = ["completed", "completed", "skipped", "pending"].randomElement(using: &g)!
            session.completionSource = ["auto", "auto", "manual", "tracked"].randomElement(using: &g)!
            session.completedAt = g.chance(80) ? run.date : nil
            if g.chance(80) { session.completedRunSessionID = run.id }
            if g.chance(70) { run.plannedSession = session }
            if g.chance(40) { run.plannedSessionID = session.id }
        }
        try context.save()
    }

    /// Matching also runs with edits that are not saved yet.
    private static func open(_ url: URL, edits: Random) throws -> (RunningPlan, ModelContext) {
        var g = edits
        let context = try context(url), plan = try context.fetch(FetchDescriptor<RunningPlan>())[0], start = plan.startDate
        guard g.chance(50) else { return (plan, context) }
        let runs = try context.fetch(FetchDescriptor<RunningSession>()).sorted { $0.id.uuidString < $1.id.uuidString }
        for run in runs where g.chance(20) { run.date = start.addingTimeInterval(Double.random(in: -3 * day...20 * day, using: &g)) }
        if g.chance(50), let run = runs.randomElement(using: &g) { context.delete(run) }
        context.insert(RunningSession(id: g.uuid(), date: start.addingTimeInterval(Double.random(in: -day...20 * day, using: &g)),
                                      distance: 5, duration: 1800))
        return (plan, context)
    }

    private static func state(_ plan: RunningPlan, _ context: ModelContext) throws -> [String] {
        let sessions = try context.fetch(FetchDescriptor<RunningPlanSession>()).map {
            "\($0.id) \($0.status) \($0.completionSource ?? "-") \($0.completedAt?.timeIntervalSinceReferenceDate ?? -1) "
                + "\($0.completedRunSessionID?.uuidString ?? "-") \($0.completedRun?.id.uuidString ?? "-")"
        }
        let runs = try context.fetch(FetchDescriptor<RunningSession>()).map {
            "\($0.id) \($0.date.timeIntervalSinceReferenceDate) \($0.plannedSessionID?.uuidString ?? "-") \($0.plannedSession?.id.uuidString ?? "-")"
        }
        return sessions.sorted() + runs.sorted() + ["changed \(plan.updatedAt != .distantPast)"]
    }

    static func run() throws -> Int {
        var count = 0
        func check(_ condition: Bool, _ message: String) throws {
            count += 1
            if !condition { throw NSError(domain: "PlanRunChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let service = RunAssistantService.shared, zone = NSTimeZone.default, files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("plan-runs-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { NSTimeZone.default = zone; try? files.removeItem(at: directory) }
        var changed = 0
        for (index, name) in ["America/New_York", "Europe/Berlin", "Asia/Kolkata", "Pacific/Auckland"].enumerated() {
            NSTimeZone.default = TimeZone(identifier: name)!
            try check(Calendar.current.timeZone.identifier == name, "the calendar follows the time zone")
            for seed in 0..<40 {
                let seed = UInt64(index * 1000 + seed)
                var g = Random(state: seed)
                // Copy one saved store. Building twice would store the rows in a different order.
                let urls = ["old", "new"].map { directory.appendingPathComponent("\(seed)-\($0).store") }
                try autoreleasepool { try build(&g, in: context(urls[0])) }
                for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: urls[0].path + suffix) {
                    try files.copyItem(atPath: urls[0].path + suffix, toPath: urls[1].path + suffix)
                }
                let (oldPlan, old) = try open(urls[0], edits: g), (newPlan, new) = try open(urls[1], edits: g)
                let before = try state(newPlan, new)
                try check(try state(oldPlan, old) == before, "seed \(seed) builds two equal copies")
                let everyRun = try old.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
                service.reconcileCompletions(activePlan: oldPlan, runs: everyRun, context: old)
                try check(service.reconcileCompletions(activePlan: newPlan, context: new), "seed \(seed) reads its runs")
                let after = try state(newPlan, new)
                try check(try state(oldPlan, old) == after, "seed \(seed) in \(name) matches the full history")
                if after != before { changed += 1 }
            }
        }
        try check(changed > 120, "most random plans change, got \(changed)")
        try checkFailedReads(directory.appendingPathComponent("failed.store"), check)
        return count
    }

    /// Reads that fail must change nothing, even where an old completion would be cleared.
    private static func checkFailedReads(_ url: URL, _ check: (Bool, String) throws -> Void) throws {
        let live = try context(url), start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let plan = RunningPlan(name: "Plan", style: "hybrid", targetDistanceMeters: 10_000, primaryGoal: "hybrid", durationWeeks: 1,
                               daysPerWeek: 1, startDate: start, isActive: true)
        let session = RunningPlanSession(weekIndex: 0, dayIndex: 0, sessionType: "easy", intensityLevel: "easy", status: "completed",
                                         completionSource: "auto", completedAt: start.addingTimeInterval(-day))
        let saved = UUID().uuidString, missing = UUID().uuidString
        live.insert(plan); live.insert(session); session.plan = plan
        live.insert(RunningSession(date: start, distance: 5, duration: 1800, healthWorkoutUUID: saved))
        live.insert(RunningSession(date: start, distance: 5, duration: 1800))
        try live.save()
        try check(try RunImportStore.savedHealthUUIDs(among: [saved, missing], context: live) == [saved], "only the saved Health workout is linked")
        try check(try RunImportStore.savedHealthUUIDs(among: [], context: live).isEmpty, "nothing to look up")
        let unsaved = UUID().uuidString, extra = RunningSession(date: start, distance: 5, duration: 1800, healthWorkoutUUID: unsaved)
        live.insert(extra)
        try check(try RunImportStore.savedHealthUUIDs(among: [saved, unsaved], context: live) == [saved, unsaved], "an unsaved run counts")
        live.delete(extra)
        try check(try RunImportStore.savedHealthUUIDs(among: [saved, unsaved], context: live) == [saved], "a deleted run does not")
        try live.save()

        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try check(sqlite3_open(url.path, &database) == SQLITE_OK
                  && sqlite3_exec(database, "ALTER TABLE ZRUNNINGSESSION RENAME TO ZGONE", nil, nil, nil) == SQLITE_OK, "the run table is hidden")
        try check(!RunAssistantService.shared.reconcileCompletions(activePlan: plan, context: live), "a failed read is reported")
        try check(session.status == "completed" && !live.hasChanges, "a failed read changes no session")
        try check((try? RunImportStore.savedHealthUUIDs(among: [saved], context: live)) == nil, "a failed lookup is not an empty answer")
    }
}
