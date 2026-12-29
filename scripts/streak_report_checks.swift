import Foundation
import SwiftData

// Compares what finishing a workout sends to Game Center with what it sent before streaks stopped reading all history.
// The runner compiles the app's StreakService against the stand-ins here, so this always tests the shipped code.

/// Stands in for the main context so a check can count reads or make chosen ones fail.
final class CheckedContext {
    struct Failure: Error {}
    let real: ModelContext
    var fails: (_ type: Any.Type, _ read: Int) -> Bool = { _, _ in false }
    var reads = 0, runsLoaded = 0, runsAtOnce = 0, workoutsLoaded = 0

    init(_ real: ModelContext) { self.real = real; real.autosaveEnabled = false }

    var hasChanges: Bool { real.hasChanges }
    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
        reads += 1
        if fails(T.self, reads) { throw Failure() }
        let rows = try real.fetch(descriptor)
        if T.self == RunningSession.self {
            runsLoaded += rows.count
            runsAtOnce = max(runsAtOnce, rows.count)
        } else { workoutsLoaded += rows.count }
        return rows
    }
    func fetchCount<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> Int {
        reads += 1
        if fails(T.self, reads) { throw Failure() }
        return try real.fetchCount(descriptor)
    }
}

/// Game Center, without an account or the network. Its consent rules have their own check, community_consent_tests.py.
@MainActor final class GameCenterService {
    static let shared = GameCenterService()
    var isCommunityAccessEnabled = true
    func performWithCommunityConsent<Value>(prepare: (@escaping (Value) -> Void) -> Void, submit: @escaping (Value) -> Void) {
        if isCommunityAccessEnabled { prepare(submit) }
    }
}
final class GKAchievement {
    nonisolated(unsafe) static var existing: [GKAchievement]? = []
    nonisolated(unsafe) static var loads = 0
    nonisolated(unsafe) static var reported: [GKAchievement] = []
    let identifier: String
    var percentComplete = 0.0, showsCompletionBanner = false
    var isCompleted: Bool { percentComplete >= 100 }
    init(identifier: String) { self.identifier = identifier }
    static func loadAchievements(completionHandler: ([GKAchievement]?, Error?) -> Void) {
        loads += 1
        completionHandler(existing, existing == nil ? CheckedContext.Failure() : nil)
    }
    static func report(_ achievements: [GKAchievement], withCompletionHandler: (Error?) -> Void) { reported += achievements }
}

/// StreakService before this change, frozen for comparison. Not used by the app.
@MainActor
enum OldStreakService {
    // Daily streak thresholds: 7, 14, 30, 60, 90, 120, ... up to 365
    nonisolated static let dailyThresholds: [Int] = [7, 14, 30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330, 365]
    // Weekly streak thresholds up to 54 weeks
    nonisolated static let weeklyThresholds: [Int] = [4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48, 52, 54]

    static func refreshAndReport(using context: CheckedContext) {
        // Streaks are read only to report them. Opting in later loses nothing,
        // because the next finish counts them again from saved history.
        guard GameCenterService.shared.isCommunityAccessEnabled else { return }
        let counts = streaks(using: context)
        reportAchievements(dailyStreak: counts.daily, weeklyStreak: counts.weekly)
    }

    /// Home shows a live streak only. Walk back from now and stop at the first gap.
    /// Runs are counted, never loaded, because their rows can carry a whole route.
    /// Workouts load in windows that double, and only from a period without runs.
    nonisolated static func homeStreak(using context: CheckedContext, weekly: Bool, now: Date = Date(),
                                       calendar: Calendar = .current, onLoad: ((Int) -> Void)? = nil) throws -> Int {
        let component: Calendar.Component = weekly ? .weekOfYear : .day
        guard let current = calendar.dateInterval(of: component, for: now) else { return 0 }
        var period = current
        var workouts: [WorkoutSession] = []
        var loadedFrom = Date.distantFuture
        var window = 8, count = 0
        while true {
            let start = period.start, end = period.end
            var active = try context.fetchCount(FetchDescriptor<RunningSession>(
                predicate: #Predicate { $0.date >= start && $0.date < end })) > 0
            if !active {
                if start < loadedFrom {
                    let lower = calendar.date(byAdding: component, value: -window, to: start) ?? .distantPast
                    workouts = try context.fetch(FetchDescriptor<WorkoutSession>(
                        predicate: #Predicate { $0.date >= lower && $0.date < end }))
                    onLoad?(workouts.count)
                    loadedFrom = lower
                    window *= 2
                }
                active = workouts.contains { $0.date >= start && $0.date < end && WorkoutStatistics.hasActivity($0) }
            }
            if active { count += 1 }
            else if start != current.start { break }
            guard let previous = calendar.dateInterval(of: component, for: start.addingTimeInterval(-1)),
                  previous.start < start else { break }
            period = previous
        }
        return count
    }

    /// Both streaks start at the most recent recorded activity, even after a gap.
    static func streaks(using context: CheckedContext, calendar: Calendar = .current) -> (daily: Int, weekly: Int) {
        var days = Set<Date>()
        var weeks = Set<DateComponents>()
        var latest: Date?
        func week(of date: Date) -> DateComponents {
            calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        }
        func record(_ date: Date) {
            if days.insert(calendar.startOfDay(for: date)).inserted {
                weeks.insert(week(of: date))
            }
            latest = max(latest ?? date, date)
        }

        if let workouts = try? context.fetch(FetchDescriptor<WorkoutSession>()) {
            for workout in workouts where WorkoutStatistics.hasActivity(workout) {
                record(workout.date)
            }
        }
        if let runs = try? context.fetch(FetchDescriptor<RunningSession>()) {
            for run in runs { record(run.date) }
        }
        guard let latest else { return (0, 0) }

        var daily = 0
        var day = calendar.startOfDay(for: latest)
        while days.contains(day) {
            daily += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        var weekly = 0
        var cursor = latest
        while weeks.contains(week(of: cursor)) {
            weekly += 1
            guard let previous = calendar.date(byAdding: .weekOfYear, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return (daily, weekly)
    }
}

extension OldStreakService {
    static func reportAchievements(dailyStreak: Int, weeklyStreak: Int) {
        // Load existing player achievement states so we only report improvements
        GameCenterService.shared.performWithCommunityConsent(prepare: { ready in
            GKAchievement.loadAchievements { existing, error in
                ready((existing, error))
            }
        }, submit: { (result: ([GKAchievement]?, Error?)) in
            let (existing, error) = result
            if let error { print("GameCenter: Load achievements failed: \(error)") }
            let map: [String: GKAchievement] = Dictionary(uniqueKeysWithValues: (existing ?? []).map { ach in
                (ach.identifier, ach)
            })

            var toReport: [GKAchievement] = []

            func consider(id: String, percent: Double) {
                let clamped = max(0.0, min(100.0, percent))
                let current = map[id]?.percentComplete ?? 0.0
                let alreadyCompleted = map[id]?.isCompleted ?? false
                // Only report if progress increased
                if clamped > current + 0.001 {
                    let a = GKAchievement(identifier: id)
                    a.percentComplete = clamped
                    // Only show banner when transitioning to 100% for the first time
                    a.showsCompletionBanner = (!alreadyCompleted && current < 100.0 && clamped >= 100.0)
                    toReport.append(a)
                }
            }

            for t in dailyThresholds {
                let id = String(format: "streak_days_%03d", t)
                consider(id: id, percent: (Double(dailyStreak) / Double(t)) * 100.0)
            }

            for t in weeklyThresholds {
                let id = String(format: "streak_weeks_%03d", t)
                consider(id: id, percent: (Double(weeklyStreak) / Double(t)) * 100.0)
            }

            if !toReport.isEmpty {
                GKAchievement.report(toReport) { error in
                    if let error { print("GameCenter: Failed to report streak achievements: \(error)") }
                }
            }
        })
    }
}

@main @MainActor struct StreakReportChecks {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static var checks = 0
    static func check(_ value: Bool, _ message: @autoclosure () -> String) throws {
        checks += 1
        guard value else { throw Failure(description: message()) }
    }

    static var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    static func random(_ bound: Int) -> Int {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Int(seed % UInt64(bound))
    }

    /// The runner starts one process per part, so they can run side by side.
    static func main() throws {
        let part = CommandLine.arguments[1]
        let shard = Int(part.suffix(1)) ?? 0
        seed = seed &* UInt64(2 * shard + 1)
        switch part.prefix { $0 != "-" } {
        case "lengths": try streakLengths(shard)
        case "random": try randomHistories(shard)
        case "dates": try unusualDates()
        case "edges": try pageEdges()
        default:
            try boundedReads()
            try failedReads()
            try consent()
        }
        print("Streak report: \(checks) checks passed")
    }

    // MARK: Histories

    static func store() throws -> CheckedContext {
        let schema = Schema([WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self, RunningSession.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return CheckedContext(ModelContext(try ModelContainer(for: schema, configurations: [configuration])))
    }
    static func reopened(_ context: CheckedContext) -> CheckedContext { CheckedContext(ModelContext(context.real.container)) }

    static func calendar(_ zone: String, firstWeekday: Int = 1, minimumDays: Int = 1,
                         _ identifier: Calendar.Identifier = .gregorian) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        calendar.minimumDaysInFirstWeek = minimumDays
        return calendar
    }
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, in calendar: Calendar) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    enum Kind: CaseIterable { case run, legacy, checked, plannedChecked, timed, watch, empty, unchecked, canceled, untouched }
    static let active: [Kind] = [.run, .legacy, .checked, .plannedChecked, .timed, .watch]
    static let inactive: [Kind] = [.empty, .unchecked, .canceled, .untouched]

    static func add(_ kind: Kind, _ date: Date, to context: CheckedContext) {
        let real = context.real
        if kind == .run {
            real.insert(RunningSession(date: date, distance: 2, duration: 600, locations: Data(repeating: 7, count: 200)))
            return
        }
        let workout = WorkoutSession(date: date, executionStatus: kind == .legacy ? .legacyRecorded : kind == .canceled ? .canceled : .completed)
        real.insert(workout)
        if [.plannedChecked, .unchecked].contains(kind) { workout.completionProvenance = "planned_workout" }
        if kind == .watch { workout.healthDuration = 1_800 }
        if [.legacy, .empty, .watch].contains(kind) { return }
        let set = ExerciseLog(reps: kind == .untouched ? 0 : 5, weight: 20, exerciseName: "Squat", isCompleted: kind != .unchecked)
        if kind == .timed { workout.coachExecutionID = UUID(); set.actualDurationSeconds = 45 }
        real.insert(set)
        set.workoutSession = workout
    }

    // MARK: Comparison

    static func reports(_ existing: [String: Double]?, _ body: () -> Void) -> [String] {
        GKAchievement.existing = existing?.map { let a = GKAchievement(identifier: $0.key); a.percentComplete = $0.value; return a }
        GKAchievement.reported = []
        body()
        return GKAchievement.reported.map { "\($0.identifier) \($0.percentComplete) \($0.showsCompletionBanner)" }
    }

    /// Both versions must send the same achievements, percentages and banners, and Home must show the same streak.
    @discardableResult
    static func compare(_ context: CheckedContext, _ calendar: Calendar, _ name: @autoclosure () -> String) throws -> (daily: Int, weekly: Int) {
        let old = OldStreakService.streaks(using: context, calendar: calendar)
        let new = StreakService.streaks(using: context, calendar: calendar)
        // Neither count matters past the longest achievement.
        try check((min(new.daily, 365), min(new.weekly, 54)) == (min(old.daily, 365), min(old.weekly, 54)),
                  "\(name()): counted \(new), was \(old)")
        let ids = StreakService.dailyThresholds.map { String(format: "streak_days_%03d", $0) }
            + StreakService.weeklyThresholds.map { String(format: "streak_weeks_%03d", $0) }
        let partial = Dictionary(uniqueKeysWithValues: ids.filter { _ in random(2) == 0 }.map { ($0, Double(random(5)) * 25) })
        for existing in [[:], partial, nil] {
            let before = reports(existing) { OldStreakService.reportAchievements(dailyStreak: old.daily, weeklyStreak: old.weekly) }
            let after = reports(existing) { StreakService.reportAchievements(dailyStreak: new.daily, weeklyStreak: new.weekly) }
            try check(before == after, "\(name()): reported \(after), was \(before)")
        }
        let latest = try context.real.fetch(FetchDescriptor<RunningSession>()).map(\.date).max() ?? Date()
        for (weekly, now) in [(false, latest), (true, latest), (random(2) == 0, latest.addingTimeInterval(Double(random(9)) * 86_400))] {
            let before = try OldStreakService.homeStreak(using: context, weekly: weekly, now: now, calendar: calendar)
            let after = try StreakService.homeStreak(using: context, weekly: weekly, now: now, calendar: calendar)
            try check(before == after, "\(name()): Home shows \(after), was \(before)")
        }
        return old
    }

    /// Streaks just below, at and above achievements, made of runs, workouts or both, with and without older history.
    static func streakLengths(_ shard: Int) throws {
        let calendar = calendar("America/New_York")
        let end = date(2026, 3, 11, in: calendar)
        for (component, lengths) in [(Calendar.Component.day, [1, 2, 6, 7, 8, 29, 30, 31, 329, 330, 331, 364, 365, 366, 400, 731]),
                                     (.weekOfYear, [3, 4, 5, 51, 52, 53, 54, 55, 56, 110])] {
            for (index, length) in lengths.enumerated() where index % 3 == shard {
                for kinds in [[.run], [.checked], [.legacy], active] as [[Kind]] {
                    let context = try store()
                    for offset in 0..<length {
                        add(kinds[random(kinds.count)], calendar.date(byAdding: component, value: -offset, to: end)!, to: context)
                    }
                    for offset in 0..<random(60) { // Past a gap, so none of it may count.
                        add(active[random(active.count)], calendar.date(byAdding: component, value: -length - 1 - offset, to: end)!, to: context)
                    }
                    try context.real.save()
                    let counts = try compare(reopened(context), calendar, "\(length) \(component) streak of \(kinds)")
                    try check((component == .day ? counts.daily : counts.weekly) == length, "the \(length) \(component) fixture has its streak")
                }
            }
        }
    }

    static func randomHistories(_ shard: Int) throws {
        // Clocks skip midnight in Santiago, Havana, Beirut and Cairo. Apia skipped 30 December 2011.
        let zones = ["America/New_York", "UTC", "Europe/London", "Asia/Kolkata", "Australia/Lord_Howe", "Pacific/Kiritimati",
                     "America/Santiago", "America/Havana", "Asia/Beirut", "Africa/Cairo", "Pacific/Apia", "Africa/Casablanca"]
        let identifiers: [Calendar.Identifier] = [.gregorian, .gregorian, .gregorian, .iso8601, .buddhist, .japanese, .persian, .hebrew, .islamicUmmAlQura]
        for round in shard * 120..<(shard + 1) * 120 {
            let zone = zones[round % zones.count]
            let calendar = calendar(zone, firstWeekday: [1, 2, 7][random(3)], minimumDays: [1, 4][random(2)],
                                    identifiers[random(identifiers.count)])
            let ends = zone == "Pacific/Apia" ? [date(2012, 1, 6, in: calendar)]
                : [date(2026, 1, 3, in: calendar), date(2026, 3, 31, in: calendar), date(2026, 5, 2, in: calendar),
                   date(2026, 9, 12, in: calendar), date(2026, 11, 9, in: calendar), date(2021, 1, 5, in: calendar)]
            let end = ends[random(ends.count)]
            let weekly = random(3) == 0, span = [3, 12, 60, 420][random(4)]
            func anyDate() -> Date {
                let day = calendar.date(byAdding: .day, value: -random(span) * (weekly ? 7 : 1), to: end)!
                return calendar.startOfDay(for: day).addingTimeInterval([0, -0.001, 1_800, 3_600, 43_200, 84_000][random(6)])
            }
            let context = try store()
            let kinds = random(2) == 0 ? Kind.allCases : active, most = random(2) == 0 ? span / 4 : span * 2
            for _ in 0..<min(500, most) { add(kinds[random(kinds.count)], anyDate(), to: context) }
            if random(2) == 0 { // An unbroken stretch, so long streaks also occur.
                for offset in 0..<random(span) {
                    add(active[random(active.count)], calendar.date(byAdding: weekly ? .weekOfYear : .day, value: -offset, to: end)!, to: context)
                }
            }
            for offset in 0..<random(45) { add(inactive[random(4)], end.addingTimeInterval(Double(offset + 1) * 40_000), to: context) }
            if random(3) == 0 { add(active[random(active.count)], end.addingTimeInterval(Double(random(400)) * 86_400), to: context) }
            try context.real.save()
            let name = "history \(round) in \(zone), \(calendar.identifier), week starts \(calendar.firstWeekday)"
            try compare(reopened(context), calendar, name)
            guard round % 2 == 0 else { continue }

            // Unsaved changes, then the same changes saved.
            let edited = reopened(context)
            for run in try edited.real.fetch(FetchDescriptor<RunningSession>()) where random(4) == 0 {
                if random(2) == 0 { run.date = anyDate() } else { edited.real.delete(run) }
            }
            for workout in try edited.real.fetch(FetchDescriptor<WorkoutSession>()) where random(4) == 0 {
                switch random(3) {
                case 0: workout.date = anyDate()
                case 1: edited.real.delete(workout)
                default: workout.exerciseLogs?.forEach { $0.isCompleted.toggle() }
                }
            }
            for _ in 0..<random(6) { add(kinds[random(kinds.count)], anyDate(), to: edited) }
            try compare(edited, calendar, "unsaved \(name)")
            try edited.real.save()
            try compare(edited, calendar, "resaved \(name)")
        }
    }

    static func unusualDates() throws {
        for zone in ["UTC", "America/New_York", "Asia/Tokyo"] {
            let calendar = calendar(zone, firstWeekday: 2, minimumDays: 4)
            let end = date(2026, 1, 1, in: calendar)
            for kind in active {
                for unusual in [Date.distantFuture, .distantPast, date(2041, 7, 1, in: calendar), date(1999, 12, 31, in: calendar)] {
                    let context = try store()
                    try compare(context, calendar, "no history")
                    add(kind, unusual, to: context)
                    try context.real.save()
                    try compare(reopened(context), calendar, "only \(kind) on \(unusual)")
                    for offset in 0..<9 { add(kind, calendar.date(byAdding: .day, value: -offset, to: end)!, to: context) }
                    try context.real.save()
                    try compare(reopened(context), calendar, "\(kind) on \(unusual) and nine days")
                }
            }
            for count in [7, 8, 9, 40, 41, 200] { // Pages of the newest workouts end at 8, 32, 128 and 512.
                let context = try store()
                for offset in 0..<count { add(inactive[offset % 4], end.addingTimeInterval(Double(offset % 5) * 86_400), to: context) }
                try context.real.save()
                try check(try compare(reopened(context), calendar, "\(count) empty workouts") == (0, 0), "empty workouts are no streak")
                add(.checked, calendar.date(byAdding: .day, value: -400, to: end)!, to: context)
                try context.real.save()
                try check(try compare(reopened(context), calendar, "an old workout before \(count) empty ones") == (1, 1), "the old workout counts")
                add(.run, end, to: context)
                add(.checked, end, to: context)
                try context.real.save()
                try compare(reopened(context), calendar, "a run among \(count) empty workouts")
            }
            // Only the newest rows are read, so an unsaved deletion or move of exactly those must still be seen.
            for kind in [Kind.run, .checked] {
                let context = try store()
                for offset in 0..<40 { add(kind, calendar.date(byAdding: .day, value: -offset * 2, to: end)!, to: context) }
                for offset in [81, 82, 83] { add(kind, calendar.date(byAdding: .day, value: -offset, to: end)!, to: context) }
                try context.real.save()
                for delete in [true, false] {
                    let edited = reopened(context)
                    for run in try edited.real.fetch(FetchDescriptor<RunningSession>()) where run.date > end.addingTimeInterval(-80 * 86_400) {
                        if delete { edited.real.delete(run) } else { run.date = .distantPast }
                    }
                    for workout in try edited.real.fetch(FetchDescriptor<WorkoutSession>()) where workout.date > end.addingTimeInterval(-80 * 86_400) {
                        if delete { edited.real.delete(workout) } else { workout.date = .distantPast }
                    }
                    try check(try compare(edited, calendar, "unsaved edits to the newest \(kind)s").daily == 3, "the older streak is left")
                }
            }
        }
        // The app's own path, with this Mac's or phone's calendar.
        for zone in ["America/New_York", "Asia/Beirut", "Pacific/Auckland"] {
            NSTimeZone.default = TimeZone(identifier: zone)!
            let context = try store()
            for offset in 0..<40 where offset != 33 { add(active[offset % 6], Date().addingTimeInterval(Double(-offset) * 86_400), to: context) }
            try context.real.save()
            let before = reports([:]) { OldStreakService.refreshAndReport(using: reopened(context)) }
            let after = reports([:]) { StreakService.refreshAndReport(using: reopened(context)) }
            try check(before.count == 28 && before == after, "finishing in \(zone) reported \(after), was \(before)")
        }
        NSTimeZone.resetSystemTimeZone()
        NSTimeZone.default = NSTimeZone.system
    }

    /// The point of the change: how much is read depends on the streak, not on how long the history is.
    static func boundedReads() throws {
        let calendar = calendar("America/New_York"), end = date(2026, 3, 11, in: calendar)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: -offset, to: end)! }
        func read(_ context: CheckedContext) throws -> CheckedContext {
            try context.real.save()
            let reader = reopened(context)
            _ = StreakService.streaks(using: reader, calendar: calendar)
            return reader
        }
        // Four years of daily runs and workouts lie behind each streak.
        let runs = try store()
        for offset in 0..<30 { add(.run, day(offset), to: runs) }
        for offset in 50..<1_500 { add(.run, day(offset), to: runs); add(.checked, day(offset), to: runs) }
        var reader = try read(runs)
        try check(reader.runsLoaded < 65 && reader.runsAtOnce <= 29 && reader.workoutsLoaded < 400 && reader.reads < 8,
                  "a 30-day run streak read \(reader.reads) times, \(reader.runsLoaded) runs and \(reader.workoutsLoaded) workouts")
        let both = try store()
        for offset in 0..<1_500 { add(.checked, day(offset), to: both); add(.run, day(offset), to: both) }
        reader = try read(both)
        try check(reader.runsLoaded == 1 && reader.workoutsLoaded < 400 && reader.reads < 5,
                  "days with a workout still read \(reader.runsLoaded) runs and \(reader.workoutsLoaded) workouts")
        let ended = try store() // Workouts carry the weekly streak, so only the days and weeks around its gap need runs.
        for offset in stride(from: 0, to: 280, by: 2) { add(.checked, day(offset), to: ended) }
        for offset in stride(from: 1, to: 280, by: 2) where offset > 2 { add(.run, day(offset), to: ended) }
        reader = try read(ended)
        try check(reader.runsLoaded < 45 && reader.reads < 8, "an ended streak read \(reader.runsLoaded) of 139 runs in \(reader.reads) reads")
        weak var counted: ExerciseLog?
        try autoreleasepool {
            counted = try reader.real.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])).first?.exerciseLogs?.first
            _ = StreakService.streaks(using: reader, calendar: calendar)
        }
        try check(counted == nil, "counting a streak keeps no sets in memory")
        // Only the first three days need a workout's sets. The rest are covered by runs or lie past the gap.
        let few = try store()
        for offset in 0..<3 { add(.checked, day(offset), to: few) }
        for offset in 3..<20 { add(.run, day(offset), to: few) }
        for offset in 35..<300 { add(.checked, day(offset), to: few) }
        reader = try read(few)
        let sets = try few.real.fetch(FetchDescriptor<ExerciseLog>()).map(\.persistentModelID)
        let live = reopened(few), held = try live.real.fetch(FetchDescriptor<WorkoutSession>())
        _ = StreakService.streaks(using: live, calendar: calendar)
        let loaded = sets.filter { (live.real.registeredModel(for: $0) as ExerciseLog?) != nil }.count
        try check(held.count == 268 && loaded <= 5, "a short streak read \(loaded) of \(sets.count) workouts' sets")
        let long = try store()
        for offset in 0..<1_500 { add(.run, day(offset), to: long) }
        reader = try read(long)
        try check(reader.runsLoaded < 420 && reader.runsAtOnce <= 29 && reader.reads < 20,
                  "a streak past every achievement read \(reader.reads) times and \(reader.runsLoaded) runs, \(reader.runsAtOnce) at once")
    }

    /// Main reported what it could read. So does this: never more than was earned, and all of it once reads work again.
    static func failedReads() throws {
        let calendar = calendar("Europe/London", firstWeekday: 2, minimumDays: 4), end = date(2026, 1, 9, in: calendar)
        func all(_ type: Any.Type) -> (Any.Type, Int) -> Bool { { failing, _ in failing == type } }
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: -offset, to: end)! }
        let long = try store()
        for offset in 0..<100 { add(.run, day(offset), to: long) }
        try long.real.save()
        let middle = reopened(long)
        middle.fails = { _, read in read == 6 } // The third page of runs: days 56 to 84.
        try check(StreakService.streaks(using: middle, calendar: calendar).daily == 57, "days read before a failed page still count")
        try check(StreakService.streaks(using: middle, calendar: calendar).daily == 100, "the next finish counts all of them")
        // A run or workout today, then an older streak made of both. It must not pass for the current one.
        for (newest, failing) in [(Kind.run, 1), (.checked, 2)] {
            let context = try store()
            add(newest, end, to: context)
            for offset in 10..<40 { add(offset % 2 == 0 ? .run : .checked, day(offset), to: context) }
            try context.real.save()
            let reader = reopened(context)
            reader.fails = { _, read in read == failing }
            let partial = StreakService.streaks(using: reader, calendar: calendar)
            try check(partial == only(failing, context, calendar) && partial.daily == 1, "a failed newest read reported an older streak: \(partial)")
        }
        for round in 0..<40 {
            let context = try store()
            for offset in 0..<(5 + random(40)) where random(12) != 0 {
                add(active[random(active.count)], calendar.date(byAdding: .day, value: -offset, to: end)!, to: context)
                if random(3) == 0 { add(.run, calendar.date(byAdding: .day, value: -offset * 5, to: end)!, to: context) }
            }
            try context.real.save()
            let truth = OldStreakService.streaks(using: reopened(context), calendar: calendar)
            for fails in [all(RunningSession.self), all(WorkoutSession.self), { _, _ in true }] {
                let old = reopened(context), new = reopened(context)
                old.fails = fails; new.fails = fails
                let before = reports([:]) { let s = OldStreakService.streaks(using: old, calendar: calendar)
                    OldStreakService.reportAchievements(dailyStreak: s.daily, weeklyStreak: s.weekly) }
                let after = reports([:]) { let s = StreakService.streaks(using: new, calendar: calendar)
                    StreakService.reportAchievements(dailyStreak: s.daily, weeklyStreak: s.weekly) }
                try check(before == after, "with a kind of record unreadable, reported \(after), was \(before)")
            }
            let clean = reopened(context)
            _ = StreakService.streaks(using: clean, calendar: calendar)
            for failing in 1...clean.reads {
                let reader = reopened(context)
                reader.fails = { _, read in read == failing }
                let partial = StreakService.streaks(using: reader, calendar: calendar)
                try check(partial.daily <= truth.daily && partial.weekly <= truth.weekly || failing <= 2 && partial == only(failing, context, calendar),
                          "read \(failing) failed and \(partial) was more than \(truth)")
                // Game Center keeps the better of the two, and the next finish makes up the rest.
                let first = reports([:]) { StreakService.reportAchievements(dailyStreak: partial.daily, weeklyStreak: partial.weekly) }
                let kept = Dictionary(uniqueKeysWithValues: GKAchievement.reported.map { ($0.identifier, $0.percentComplete) })
                _ = reports(kept) { let s = StreakService.streaks(using: reopened(context), calendar: calendar)
                    StreakService.reportAchievements(dailyStreak: s.daily, weeklyStreak: s.weekly) }
                let final = kept.merging(GKAchievement.reported.map { ($0.identifier, $0.percentComplete) }) { $1 }
                try check(GKAchievement.reported.allSatisfy { $0.percentComplete > kept[$0.identifier] ?? 0 }, "nothing goes down after \(first)")
                _ = reports([:]) { OldStreakService.reportAchievements(dailyStreak: truth.daily, weeklyStreak: truth.weekly) }
                try check(GKAchievement.reported.allSatisfy { final[$0.identifier] ?? 0 >= $0.percentComplete - 0.001 }, "nothing is lost after a failed read")
            }
        }
    }

    /// What main reported when it could read only the other kind of record: 1 is the newest run, 2 the newest workout.
    static func only(_ failing: Int, _ context: CheckedContext, _ calendar: Calendar) -> (daily: Int, weekly: Int) {
        let old = reopened(context)
        old.fails = { type, _ in type == (failing == 1 ? RunningSession.self : WorkoutSession.self) as Any.Type }
        return OldStreakService.streaks(using: old, calendar: calendar)
    }

    /// Runs are read in 28-day pages back from the newest activity. Put activity exactly on, just inside and just past each edge.
    static func pageEdges() throws {
        for (zone, year) in [("UTC", 2026), ("America/New_York", 2026), ("Australia/Lord_Howe", 2026), ("America/Santiago", 2026), ("Europe/London", 1999)] {
            let calendar = calendar(zone, firstWeekday: 2)
            // Each streak crosses both clock changes, so some of its days have 23 or 25 hours.
            for seconds in [0, 0.123_456_7, 1_800, 43_200, 86_399.999] {
                let end = calendar.startOfDay(for: date(year, 11, 20, in: calendar)).addingTimeInterval(seconds)
                for shift in [0, -0.001, 0.001, -3_600, 3_600] {
                    for missing in [nil, 27, 28, 29, 56, 84, 140, 224] as [Int?] {
                        let context = try store()
                        add(.run, end, to: context)
                        for offset in 1..<240 where offset != missing {
                            // The weeks beyond a missing day depend on the runs on the edges alone.
                            guard missing == nil || offset < missing! || offset % 28 == 0 || offset % 7 == 3 else { continue }
                            add(.run, end.addingTimeInterval(Double(-offset) * 86_400 + shift), to: context)
                        }
                        try context.real.save()
                        try compare(reopened(context), calendar, "edges in \(zone) at \(seconds) shifted \(shift) without day \(missing ?? 0)")
                    }
                }
            }
        }
    }

    static func consent() throws {
        let context = try store()
        add(.run, Date(), to: context)
        try context.real.save()
        GameCenterService.shared.isCommunityAccessEnabled = false
        GKAchievement.loads = 0
        let reader = reopened(context)
        let sent = reports([:]) { StreakService.refreshAndReport(using: reader) }
        try check(sent.isEmpty && reader.reads == 0 && GKAchievement.loads == 0, "nothing is read or sent without opting in")
        GameCenterService.shared.isCommunityAccessEnabled = true
        try check(reports([:]) { StreakService.refreshAndReport(using: reader) }.count == 28 && reader.reads > 0, "opting in reports the saved streak")
    }
}
