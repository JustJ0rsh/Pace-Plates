import Foundation
import SwiftData

/// The Cardio Inbox loads only the runs it can show. Suggestions and link
/// choices must match a search of the whole history.
@MainActor
enum CardioInboxRunChecks {
    typealias Item = CardioWorkoutInboxItem
    typealias Service = CardioWorkoutInboxService

    private static let window: TimeInterval = 86_400

    private static func store() throws -> ModelContext {
        let schema = Schema([RunningSession.self, RunningPlan.self, RunningPlanSession.self, Item.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        context.autosaveEnabled = false
        return context
    }

    private static func item(ending end: Date, suggesting id: UUID?) -> Item {
        Item(healthWorkoutUUID: UUID().uuidString, startDate: end.addingTimeInterval(-1800), endDate: end, activityType: "running",
             distanceMeters: 5000, duration: 1800, suggestedRunningSessionID: id)
    }

    static func run(check: (Bool, String) -> Void) throws {
        try checkRandomInboxes(check)
        try checkLargeInbox(check)
    }

    private static func checkRandomInboxes(_ check: (Bool, String) -> Void) throws {
        var g = SeededGenerator(state: 7)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &g) < percent }
        var choices = 0, suggestions = 0, edges = 0
        // Now, and the two dates near 2018 and 2035 where stored seconds lose a bit of precision.
        for base in [820_000_000.25, 536_870_912, 1_073_741_824] {
            for round in 0..<20 {
                let context = try store()
                var items: [Item] = [], dates = Set<TimeInterval>()
                func add(_ time: TimeInterval) {
                    // Runs at exactly the same time tie in either order, before and now.
                    var time = time
                    while !dates.insert(time).inserted { time = time.nextUp }
                    let run = RunningSession(id: chance(10) ? items.randomElement(using: &g)?.suggestedRunningSessionID ?? UUID() : UUID(),
                                             date: Date(timeIntervalSinceReferenceDate: time), distance: Double.random(in: 4...6, using: &g),
                                             duration: 1800, locations: Data(repeating: 7, count: 500),
                                             activityType: chance(80) ? "running" : "walking")
                    if chance(20) { run.metricSourceHealthWorkoutUUID = chance(50) ? items.randomElement(using: &g)?.healthWorkoutUUID : "other" }
                    context.insert(run)
                }
                for _ in 0..<8 {
                    let end = base + Double.random(in: -5 * window...5 * window, using: &g)
                    items.append(item(ending: Date(timeIntervalSinceReferenceDate: end), suggesting: chance(80) ? UUID() : nil))
                    context.insert(items.last!)
                    for edge in [end - window, end + window] { for time in [edge.nextDown, edge, edge.nextUp] { add(time) } }
                    // Equally good matches on both sides keep their order.
                    add(end - 30); add(end + 30)
                }
                for _ in 0..<40 { add(base + Double.random(in: -7 * window...7 * window, using: &g)) }
                try context.save()
                Service.refreshSuggestedMatches(context: context)
                func all() throws -> [RunningSession] {
                    try context.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
                }
                var history = try all()
                for item in items where chance(50) { item.suggestedRunningSessionID = chance(80) ? history.randomElement(using: &g)!.id : UUID() }
                if round % 2 == 1 {
                    // Edits that are not saved yet, including to suggested runs.
                    for run in history where chance(15) {
                        run.date = run.date.addingTimeInterval(Double.random(in: -2 * window...2 * window, using: &g))
                    }
                    for run in history where chance(5) { context.delete(run) }
                    items[0].endDate = items[0].endDate.addingTimeInterval(window)
                    items.removeLast()
                    add(items[1].endDate.timeIntervalSinceReferenceDate + 5)
                    history = try all()
                }

                let suggested = try context.fetch(Service.suggestionDescriptor(for: items))
                let ids = Set(items.compactMap(\.suggestedRunningSessionID))
                check(suggested.map(\.persistentModelID) == history.filter { ids.contains($0.id) }.map(\.persistentModelID), "only suggested runs load")
                for item in items {
                    let expected = history.first { $0.id == item.suggestedRunningSessionID }
                    check(suggested.first { $0.id == item.suggestedRunningSessionID } === expected, "the suggestion matches the whole history")
                    if expected != nil { suggestions += 1 }

                    let nearby = try context.fetch(Service.candidateDescriptor(for: item))
                    let inWindow = history.filter { abs($0.date.timeIntervalSince(item.endDate)) <= window }
                    check(nearby.filter { abs($0.date.timeIntervalSince(item.endDate)) <= window }.map(\.persistentModelID)
                          == inWindow.map(\.persistentModelID), "the link window reaches both edges")
                    // Adding a day can round the edge itself, by less than a microsecond.
                    check(nearby.allSatisfy { abs($0.date.timeIntervalSince(item.endDate)) < window + 1e-6 }, "the link window stops at both edges")
                    let expectedChoices = Service.rankedCandidates(for: item, in: history)
                    check(Service.rankedCandidates(for: item, in: nearby).map(\.persistentModelID) == expectedChoices.map(\.persistentModelID),
                          "link choices match the whole history, in order")
                    choices += expectedChoices.count
                    edges += inWindow.filter { abs($0.date.timeIntervalSince(item.endDate)) == window }.count
                }
            }
        }
        check(choices > 2000 && suggestions > 200 && edges > 300, "random inboxes have choices, suggestions and edges")
    }

    /// An ID list longer than SQLite's usual variable limit still finds every run.
    private static func checkLargeInbox(_ check: (Bool, String) -> Void) throws {
        let context = try store(), start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let runs = (0..<3000).map { RunningSession(date: start.addingTimeInterval(Double($0) * 3600), distance: 5, duration: 1800) }
        for run in runs { context.insert(run) }
        try context.save()
        let newest = runs.reversed().map(\.persistentModelID)
        check(try context.fetch(Service.suggestionDescriptor(for: [])).isEmpty, "an empty inbox loads nothing")
        for extra in [0, 2000, 37_000] {
            let items = runs.map { item(ending: $0.date, suggesting: $0.id) } + (0..<extra).map { _ in item(ending: start, suggesting: UUID()) }
            check(try context.fetch(Service.suggestionDescriptor(for: items)).map(\.persistentModelID) == newest,
                  "\(items.count) suggestions find every run")
        }
    }
}
