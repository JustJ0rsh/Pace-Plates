import Foundation
import SwiftData

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    /// Seeded, so a failing round repeats.
    mutating func id() -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", next() >> 16))! }
}

/// The rule in plain Swift over every session of the plan. Sessions that tie are
/// all returned, because the plan's sessions have no order of their own.
@MainActor func allowed(_ plan: TrainingPlan, _ today: Date, _ calendar: Calendar) -> [PlannedSession] {
    let pending = (plan.sessions ?? []).filter { !$0.isDeleted && $0.status == "pending" && $0.activityType != "rest" }
    let now = pending.filter { calendar.isDate($0.scheduledDate, inSameDayAs: today) }
    if let day = now.map(\.dayIndex).min() { return now.filter { $0.dayIndex == day } }
    let later = pending.filter { $0.scheduledDate > today }
    if let date = later.map(\.scheduledDate).min() { return later.filter { $0.scheduledDate == date } }
    let earlier = pending.filter { $0.scheduledDate < today }
    guard let date = earlier.map(\.scheduledDate).max() else { return [] }
    return earlier.filter { $0.scheduledDate == date }
}

/// Zones whose clocks change at midnight, so a day can start at 01:00.
let zones = ["America/Santiago", "Asia/Beirut", "Africa/Cairo", "America/New_York", "Asia/Kolkata", "Pacific/Apia"]

@MainActor func edit(_ context: ModelContext, _ random: inout Seeded, _ today: Date, _ calendar: Calendar) throws {
    let plans = try context.fetch(FetchDescriptor<TrainingPlan>(sortBy: [SortDescriptor(\.title)]))
    let plan = plans.randomElement(using: &random)
    let row = (plan?.sessions ?? []).sorted { $0.id.uuidString < $1.id.uuidString }.randomElement(using: &random)
    let day = calendar.date(byAdding: .day, value: Int.random(in: -3...3, using: &random), to: today)!
    let nextDay = calendar.dateInterval(of: .day, for: today)!.end
    let date = [calendar.startOfDay(for: day), day.addingTimeInterval(Double(Int.random(in: 0..<86_400, using: &random))),
                nextDay, nextDay.addingTimeInterval(-1_800)].randomElement(using: &random)!
    switch Int.random(in: 0..<10, using: &random) {
    case 0, 1: row?.scheduledDate = date
    case 2: row?.status = "completed"
    case 3: row?.status = Bool.random(using: &random) ? "skipped" : "pending"
    case 4: row?.activityType = Bool.random(using: &random) ? "rest" : "run"
    case 5, 6:
        context.insert(PlannedSession(id: random.id(), plan: Int.random(in: 0..<4, using: &random) == 0 ? nil : plan, title: "Added", activityType: "run",
                                      scheduledDate: date, weekIndex: 0, dayIndex: Int.random(in: 0..<3, using: &random)))
    case 7: if let row { context.delete(row) }
    case 8: row?.plan = plans.randomElement(using: &random)
    default: if plans.count > 1, let plan { context.delete(plan) }
    }
}

/// An import reaches this context's objects a moment after it is saved.
@MainActor func settle(_ context: ModelContext, _ container: ModelContainer) throws {
    func rows(_ context: ModelContext) throws -> [String] {
        try context.fetch(FetchDescriptor<PlannedSession>()).map { "\($0.id) \($0.scheduledDate) \($0.status) \($0.activityType) \($0.dayIndex) \($0.plan?.id.uuidString ?? "")" }.sorted()
            + context.fetch(FetchDescriptor<TrainingPlan>()).map { "\($0.id) \(($0.sessions ?? []).map(\.id.uuidString).sorted())" }.sorted()
    }
    let stored = try rows(ModelContext(container)), deadline = Date().addingTimeInterval(5)
    while try rows(context) != stored {
        precondition(Date() < deadline, "an import never reached the other context")
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}

@MainActor func run() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("today-card-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let schema = Schema([TrainingPlan.self, PlannedSession.self])
    let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: folder.appendingPathComponent("plans.store"), cloudKitDatabase: .none))
    var checks = 0, ties = 0, empty = 0, seen = Set<String>()

    if CommandLine.arguments.contains("--one-row") {
        let context = ModelContext(container), calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        let plan = TrainingPlan(title: "Twelve weeks", goal: "", source: "check", status: "active", startDate: today); context.insert(plan)
        for day in 0..<84 { context.insert(PlannedSession(plan: plan, title: "Run", activityType: "run", scheduledDate: calendar.date(byAdding: .day, value: day - 84, to: today)!, weekIndex: day / 7, dayIndex: day % 7)) }
        try context.save()
        let fresh = ModelContext(container), stored = try fresh.fetch(FetchDescriptor<TrainingPlan>())[0]
        FileHandle.standardError.write(Data("BEGIN CARD\n".utf8))
        precondition(HomePlanSchedule.session(in: stored, today: today, calendar: calendar, context: fresh) != nil)
        FileHandle.standardError.write(Data("END CARD\n".utf8))
        return
    }

    // New York's 23-hour and 25-hour days: midnight tomorrow is not today, and 23:30 tonight is.
    for (day, later) in [("2027-03-14", 24.0 * 3600 - 3600), ("2027-11-07", 25 * 3600 - 1_800)] {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        let context = ModelContext(container), today = try style.parse(day), plan = TrainingPlan(title: day, goal: "", source: "check", startDate: today)
        context.insert(plan)
        context.insert(PlannedSession(plan: plan, title: "Noon", activityType: "run", scheduledDate: today.addingTimeInterval(43_200), weekIndex: 0, dayIndex: 5))
        context.insert(PlannedSession(plan: plan, title: "Edge", activityType: "run", scheduledDate: today.addingTimeInterval(later), weekIndex: 0, dayIndex: 1))
        try context.save()
        let picked = HomePlanSchedule.session(in: plan, today: today, calendar: calendar, context: context)
        guard let picked, picked.title == (day == "2027-03-14" ? "Noon" : "Edge"), allowed(plan, today, calendar).map(\.id) == [picked.id] else {
            print("Today card: wrong session on \(day)"); exit(1)
        }
        checks += 1
    }

    let rounds = Int(ProcessInfo.processInfo.environment["TODAY_CARD_ROUNDS"] ?? "") ?? 120
    for round in 1...rounds {
        var random = Seeded(state: UInt64(round) &* 0x9E37_79B9_7F4A_7C15)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zones[round % zones.count])!
        // Every third round starts on the day of a clock change.
        let start = Date(timeIntervalSince1970: 1_790_000_000 + Double(Int.random(in: 0..<31_536_000, using: &random)))
        let change = calendar.timeZone.nextDaylightSavingTimeTransition(after: start)
        var today = calendar.startOfDay(for: round % 3 == 0 ? change ?? start : start)

        let context = ModelContext(container)
        context.autosaveEnabled = false
        for plan in try context.fetch(FetchDescriptor<TrainingPlan>()) { context.delete(plan) }
        for row in try context.fetch(FetchDescriptor<PlannedSession>()) { context.delete(row) }
        for number in 0..<Int.random(in: 1...4, using: &random) {
            let plan = TrainingPlan(id: random.id(), title: "Plan \(number)", goal: "", source: "check", status: number == 0 ? "active" : ["active", "archived"][number % 2], startDate: today)
            if number % 3 == 2 { plan.currentRevisionID = UUID() }
            context.insert(plan)
            for day in 0..<Int.random(in: 0..<12, using: &random) {
                context.insert(PlannedSession(id: random.id(), plan: plan, title: "Day \(day)", activityType: day % 4 == 3 ? "rest" : "run",
                                              scheduledDate: calendar.date(byAdding: .day, value: day - 5, to: today)!, weekIndex: 0, dayIndex: day % 7,
                                              status: ["pending", "pending", "completed", "skipped"].randomElement(using: &random)!))
            }
        }
        try context.save()

        for _ in 0..<12 {
            let kind = Int.random(in: 0..<4, using: &random)
            if kind == 0 {
                // An import: another context saves while this one keeps its objects.
                try context.save()
                let other = ModelContext(container)
                try edit(other, &random, today, calendar); try other.save()
                try settle(context, container)
            } else {
                try edit(context, &random, today, calendar)
                if kind == 1 { try context.save() } else if kind == 2, Int.random(in: 0..<4, using: &random) == 0 { context.rollback() }
            }
            if Int.random(in: 0..<6, using: &random) == 0 { today = calendar.startOfDay(for: today.addingTimeInterval(30 * 3600)) }
            if Int.random(in: 0..<8, using: &random) == 0 {
                calendar.timeZone = TimeZone(identifier: zones.randomElement(using: &random)!)!
                today = calendar.startOfDay(for: today)
            }
            // The rule is read from a context with the same contents, saved or not.
            for plan in try context.fetch(FetchDescriptor<TrainingPlan>()) {
                let picked = HomePlanSchedule.session(in: plan, today: today, calendar: calendar, context: context)
                let rule = context.hasChanges ? allowed(plan, today, calendar) : try {
                    let fresh = ModelContext(container), id = plan.id
                    return allowed(try fresh.fetch(FetchDescriptor<TrainingPlan>(predicate: #Predicate { $0.id == id }))[0], today, calendar)
                }()
                guard rule.isEmpty ? picked == nil : rule.contains(where: { $0.id == picked?.id }) else {
                    print("Today card: round \(round) kind \(kind) zone \(calendar.timeZone.identifier) today \(today) picked \(String(describing: picked?.scheduledDate)) allowed \(rule.map(\.scheduledDate))")
                    exit(1)
                }
                checks += 1
                if rule.count > 1 { ties += 1 }
                if let picked { seen.insert(calendar.isDate(picked.scheduledDate, inSameDayAs: today) ? "today" : picked.scheduledDate > today ? "upcoming" : "overdue") } else { empty += 1 }
            }
        }
    }
    precondition(seen.count == 3 && ties > 0 && empty > 0, "the cases no longer reach every branch")
    print("Today card: \(checks) checks passed (\(ties) with ties, \(empty) with nothing to show)")
}
try MainActor.assumeIsolated { try run() }
