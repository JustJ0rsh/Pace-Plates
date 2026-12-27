import Foundation
import SwiftData
import UserNotifications

// Host-only adapters. These local types shadow the framework ones, so the actual
// Coach source compiles unchanged and never reaches real notifications or Calendar.
@MainActor final class UNUserNotificationCenter {
    static let fixture = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { fixture }
    var pending: [UNNotificationRequest] = [], added: [String] = []
    var granted = true
    var whileAuthorizing: () throws -> Void = {}
    var whileAdding: (Int) throws -> Void = { _ in }
    func reset() { pending = []; added = []; granted = true; whileAuthorizing = {}; whileAdding = { _ in } }
    func pendingNotificationRequests() async -> [UNNotificationRequest] { await Task.yield(); return pending }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        await Task.yield(); try whileAuthorizing(); return granted
    }
    func add(_ request: UNNotificationRequest) async throws {
        await Task.yield(); try whileAdding(added.count)
        added.append(request.identifier); pending.append(request)
    }
    func removePendingNotificationRequests(withIdentifiers ids: [String]) { pending.removeAll { ids.contains($0.identifier) } }
}
final class EKCalendar {
    let calendarIdentifier = "", title = "", allowsContentModifications = false
}
final class EKEvent {
    var eventIdentifier: String!, url: URL?, title: String!, notes: String?, calendar: EKCalendar!
    var startDate: Date!, endDate: Date!, timeZone: TimeZone?
    init(eventStore: EKEventStore) {}
}
final class EKEventStore {
    enum Entity { case event }
    enum Span { case thisEvent }
    func requestFullAccessToEvents() async throws -> Bool { false }
    func calendars(for: Entity) -> [EKCalendar] { [] }
    func calendar(withIdentifier: String) -> EKCalendar? { nil }
    func event(withIdentifier: String) -> EKEvent? { nil }
    func predicateForEvents(withStart: Date, end: Date, calendars: [EKCalendar]?) -> NSPredicate { NSPredicate(value: false) }
    func events(matching: NSPredicate) -> [EKEvent] { [] }
    func save(_: EKEvent, span: Span, commit: Bool) throws {}
    func remove(_: EKEvent, span: Span, commit: Bool) throws {}
}
enum WorkoutCalendarService { enum CalendarError: Error { case accessDenied, calendarNotFound } }
@MainActor enum WearableWorkoutInboxService {
    static var localDataPurgeGeneration = 0
    static func isCurrentLocalDataPurgeGeneration(_ value: Int, context: ModelContext? = nil) -> Bool { value == localDataPurgeGeneration }
}

@main struct CoachReminderTests {
    struct Failure: Error, CustomStringConvertible { let description: String }

    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CoachReminderChecks-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.configurationName,
            schema: schema, url: directory.appendingPathComponent("fixture.store"), cloudKitDatabase: .none)])
        let context = container.mainContext; context.autosaveEnabled = false
        let center = UNUserNotificationCenter.current(), hour = 9
        var checks = 0
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure(description: message) }
            checks += 1
        }
        func addPlan(_ name: String, sessions: Int) throws -> [PlannedSession] {
            let plan = TrainingPlan(title: name, goal: "Fixture", source: "coach", startDate: Date())
            plan.timeZoneIdentifier = "America/New_York"; context.insert(plan)
            let rows = (0..<sessions).map { index in
                let date = Date().addingTimeInterval(Double(index + 2) * 86_400)
                let row = PlannedSession(plan: plan, title: "\(name) \(index)", activityType: "strength", scheduledDate: date, weekIndex: index / 7, dayIndex: index % 7 + 1)
                row.currentCivilDate = CoachRepository.civilDate(date, timeZone: CoachRepository.timeZone(plan)); context.insert(row)
                return row
            }
            try context.save(); return rows
        }
        func identifier(_ row: PlannedSession) -> String { "coach.session.\(row.id.uuidString)" }
        func schedule(_ rows: [PlannedSession]) async throws {
            try await CoachCalendarProjection(context: context, store: EKEventStore()).reminders(rows, hour: hour)
        }
        func reject(_ rows: [PlannedSession], _ expected: String, _ message: String) async throws {
            do { try await schedule(rows) } catch {
                try require("\(error)".contains(expected), "\(message): unexpected error \(error)")
                return
            }
            throw Failure(description: "accepted " + message)
        }
        /// Edits the saved row through another context, as a sync or another screen would.
        func edit(_ row: PlannedSession, _ change: (PlannedSession, ModelContext) -> Void) throws {
            let id = row.id, other = ModelContext(container); other.autosaveEnabled = false
            for saved in try other.fetch(FetchDescriptor<PlannedSession>(predicate: #Predicate { $0.id == id })) { change(saved, other) }
            try other.save()
        }

        // The runner counts the PlannedSession rows read between these markers.
        func measured(_ rows: [PlannedSession], _ label: String) async throws {
            center.reset(); FileHandle.standardError.write(Data("BEGIN \(label)\n".utf8))
            try await schedule(rows)
            FileHandle.standardError.write(Data("END \(label)\n".utf8))
        }
        let selected = Array(try addPlan("Current", sessions: 84).prefix(60).reversed())
        try await measured(selected, "one plan")
        try require(center.added == selected.map(identifier), "all 60 reminders are added in the selected order")
        try require(zip(center.pending, selected).allSatisfy { request, row in
            guard let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats else { return false }
            let parts = trigger.dateComponents
            return request.content.title == "Training session" && request.content.body == "Open Coach to review your planned session."
                && parts.timeZone?.identifier == "America/New_York" && parts.hour == hour && parts.minute == 0
                && String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!) == row.currentCivilDate
        }, "reminders keep their text, civil date, hour and plan time zone")
        for year in 0..<4 { _ = try addPlan("Older \(year)", sessions: 364) }
        try await measured(selected, "five plans")
        try require(center.added.count == 60, "unrelated plans do not change the reminders")

        let batch = Array(selected.prefix(4)), other = UNNotificationRequest(identifier: "other", content: UNMutableNotificationContent(), trigger: nil)
        // Each kind of change is caught both while permission is pending and between additions.
        let changes: [(String, (PlannedSession, ModelContext) -> Void, (PlannedSession, ModelContext) -> Void)] = [
            ("title", { row, _ in row.title += "!" }, { row, _ in row.title.removeLast() }),
            ("date", { row, _ in row.scheduledDate += 60 }, { row, _ in row.scheduledDate -= 60 }),
            ("civil date", { row, _ in row.currentCivilDate! += "x" }, { row, _ in row.currentCivilDate!.removeLast() }),
            ("schedule revision", { row, _ in row.scheduleRevision += 1 }, { row, _ in row.scheduleRevision -= 1 }),
            ("status", { row, _ in row.status = "skipped" }, { row, _ in row.status = "pending" }),
            ("activity", { row, _ in row.activityType = "rest" }, { row, _ in row.activityType = "strength" }),
            ("provenance", { row, _ in row.completionProvenance = "recorded" }, { row, _ in row.completionProvenance = nil }),
            ("execution", { row, _ in row.executionID = UUID() }, { row, _ in row.executionID = nil }),
            ("plan status", { row, _ in row.plan?.status = "archived" }, { row, _ in row.plan?.status = "active" }),
            ("plan time zone", { row, _ in row.plan?.timeZoneIdentifier = "Asia/Tokyo" }, { row, _ in row.plan?.timeZoneIdentifier = "America/New_York" })]
        for (name, change, undo) in changes {
            center.reset(); center.pending = [other]; center.whileAuthorizing = { try edit(batch[3], change) }
            try await reject(batch, "staleSelection", "\(name) changed while permission was pending")
            try require(center.added.isEmpty, "\(name): nothing is added after a stale permission wait")
            try edit(batch[3], undo)
            center.reset(); center.pending = [other]; center.whileAdding = { if $0 == 1 { try edit(batch[3], change) } }
            try await reject(batch, "staleSelection", "\(name) changed while a reminder was being added")
            try require(center.added.count == 2 && center.pending.map(\.identifier) == ["other"], "\(name): the re-check after the wait stops there and removes only its own reminders")
            try edit(batch[3], undo)
        }
        center.reset(); center.pending = [other]; center.whileAdding = { if $0 == 3 { try edit(batch[0]) { row, _ in row.scheduleRevision += 1 } } }
        try await reject(batch, "staleSelection", "a change while the last reminder was being added")
        try require(center.added.count == 4 && center.pending.map(\.identifier) == ["other"], "the re-check after the last wait removes the whole batch")
        try edit(batch[0]) { row, _ in row.scheduleRevision -= 1 }
        center.reset(); center.pending = [other]; center.whileAdding = { if $0 == 2 { throw Failure(description: "add failed") } }
        try await reject(batch, "add failed", "a failing notification centre")
        try require(center.pending.map(\.identifier) == ["other"], "a partial failure removes the reminders added before it")
        center.reset(); center.whileAdding = { if $0 == 1 { WearableWorkoutInboxService.localDataPurgeGeneration += 1 } }
        try await reject(batch, "staleSelection", "local data purged between additions")
        center.reset(); var task: Task<Void, Error>!
        center.whileAdding = { if $0 == 1 { task.cancel() } }
        task = Task { @MainActor in try await schedule(batch) }
        do { try await task.value; throw Failure(description: "accepted a cancelled task") } catch is CancellationError { checks += 1 }
        try require(center.added.count == 2 && center.pending.isEmpty, "cancelling midway removes the reminders already added")
        center.reset(); center.granted = false
        try await reject(batch, "notification permission", "denied permission")
        try require(center.added.isEmpty, "denied permission adds nothing")
        center.reset(); center.pending = (0..<57).map { UNNotificationRequest(identifier: "other.\($0)", content: UNMutableNotificationContent(), trigger: nil) }
        try await reject(batch, "at most 60 pending", "more than 60 pending reminders")
        center.reset()
        try await reject([batch[0], batch[0]], "distinct selected sessions", "the same session twice")

        // Two saved rows sharing an ID are ambiguous, so nothing is scheduled while both exist.
        func repeatedID() -> PlannedSession {
            PlannedSession(id: batch[0].id, title: "Repeated ID", activityType: "rest", scheduledDate: Date(), weekIndex: 0, dayIndex: 1)
        }
        let copy = repeatedID()
        context.insert(copy); try context.save()
        try await reject(batch, "ambiguousRecord", "a repeated saved ID")
        try require(center.added.isEmpty, "a repeated ID schedules nothing")
        context.delete(copy); try context.save()
        center.reset(); center.pending = [other]
        center.whileAdding = { if $0 == 1 { let store = ModelContext(container); store.insert(repeatedID()); try store.save() } }
        try await reject(batch, "ambiguousRecord", "an ID repeated while a reminder was being added")
        try require(center.added.count == 2 && center.pending.map(\.identifier) == ["other"], "an ID repeated midway removes the reminders already added")
        try edit(batch[0]) { row, store in if row.title == "Repeated ID" { store.delete(row) } }
        center.reset(); try await schedule(batch)
        try require(center.added == batch.map(identifier), "scheduling works again once the ID is unique")
        center.reset(); center.whileAuthorizing = { try edit(batch[1]) { row, store in store.delete(row) } }
        try await reject(batch, "staleSelection", "a session deleted while permission was pending")
        center.reset()
        try await reject(batch, "staleSelection", "a session that is already deleted")
        print("Coach reminders: \(checks) checks passed")
    }
}
