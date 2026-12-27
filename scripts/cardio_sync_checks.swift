import CoreData
import Foundation
import HealthKit
import SQLite3
import SwiftData

struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = true
    let shouldSkipAutomationSideEffects = true
}

/// Usage: cardio-sync-checks <empty directory> [seed]
@main
@MainActor
struct CardioSyncChecks {
    typealias Item = CardioWorkoutInboxItem
    typealias Service = CardioWorkoutInboxService

    static var count = 0
    static var failures = 0
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let day: TimeInterval = 86_400

    static func check(_ condition: Bool, _ message: String) {
        count += 1
        if !condition { failures += 1; print("FAILED: \(message)") }
    }

    static func main() async throws {
        try await checkNoNewsChangesNoRows()
        try await checkEveryRowIsReached()
        try await checkSelectionMatchesRowStamps(seed: CommandLine.arguments.count > 2 ? UInt64(CommandLine.arguments[2])! : 10)
        try await checkHealthChangesStillSave()
        try await checkDeletionsAndPruning()
        try await checkFailedAndInterruptedSyncs()
        try await checkAttemptFile()
        try await checkObserverSyncStopsEarly()
        try await checkObserverSyncStaysComplete()
        try await checkOverlappingRequests()
        print(failures == 0 ? "Cardio sync: \(count) checks passed" : "Cardio sync: \(failures) of \(count) checks failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Fixtures

    /// A disposable on-disk store, so persistent history can be counted.
    @MainActor final class Store {
        let url: URL
        let container: ModelContainer
        var context: ModelContext { container.mainContext }

        init(_ name: String, readOnly: Bool = false) throws {
            url = root.appendingPathComponent(name + ".store")
            let schema = Schema(PersistenceController.legacyModelTypes)
            container = try ModelContainer(for: schema, configurations: [
                ModelConfiguration(name, schema: schema, url: url, allowsSave: !readOnly, cloudKitDatabase: .none)])
            container.mainContext.autosaveEnabled = false
        }

        /// Rows recorded in persistent history, which is what CloudKit exports from.
        func changedRows() -> Int {
            var database: OpaquePointer?, statement: OpaquePointer?
            defer { sqlite3_finalize(statement); sqlite3_close(database) }
            guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(database, "SELECT count(*) FROM ACHANGE", -1, &statement, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW else { fatalError("history is unreadable") }
            return Int(sqlite3_column_int(statement, 0))
        }
    }

    static func file(_ name: String) -> URL { root.appendingPathComponent(name + "/attempts.plist") }

    static func run(_ health: UUID?, _ date: Date, meters: Double = 5000) -> RunningSession {
        RunningSession(date: date, distance: meters / 1000, duration: 1800, locations: Data(repeating: 7, count: 2000),
                       healthWorkoutUUID: health?.uuidString)
    }

    static func item(_ health: UUID, _ date: Date, linkedTo session: RunningSession? = nil) -> Item {
        let item = Item(healthWorkoutUUID: health.uuidString, startDate: date.addingTimeInterval(-1800), endDate: date,
                        activityType: "running", distanceMeters: 5000, duration: 1800, calories: 300, avgHeartRate: 140,
                        maxHeartRate: 170, minHeartRate: 90, sourceName: "Watch", metricSourceHealthWorkoutUUID: health.uuidString)
        if let session { item.status = .linked; item.linkedRunningSessionID = session.id }
        return item
    }

    static func workout(_ meters: Double, _ date: Date) -> HKWorkout {
        HKWorkout(activityType: .running, start: date.addingTimeInterval(-1800), end: date, duration: 1800,
                  totalEnergyBurned: nil, totalDistance: HKQuantity(unit: .meter(), doubleValue: meters), metadata: nil)
    }

    /// Runs one sync and records which records it asked Health about.
    @discardableResult
    static func sync(_ store: Store, _ attempts: CardioHealthAttemptStore, force: Bool = true, now: Date = Date(),
                     observer: Bool = false, added: [[HKWorkout]] = [],
                     deleted: [UUID] = [], details: Service.WorkoutDetails? = nil,
                     whileFetching: @escaping @MainActor () async throws -> Void = {},
                     whileReading: @escaping @MainActor () -> Void = {},
                     workouts: [HKWorkout]? = []) async
        -> (details: [UUID], workouts: Set<UUID>, error: String?, anchors: Int, stoppedEarly: Bool, inserted: Int) {
        var detailIDs: [UUID] = [], workoutIDs: Set<UUID> = [], anchors = 0, pages = added.makeIterator()
        let authorize: (@MainActor () async throws -> Void)? = force ? {} : nil
        let result = await Service.syncForStorageRegression(
            context: store.context, stopsWithoutChanges: observer, authorize: authorize,
            fetchChanges: { try await whileFetching(); return .init(added: pages.next() ?? [], deleted: deleted.map { .init(uuid: $0.uuidString, syncIdentifier: nil, syncVersion: nil) }, newAnchor: nil) },
            details: { detailIDs.append($0.id); return details },
            workouts: { workoutIDs.formUnion($0); whileReading(); return workouts },
            attempts: attempts, now: { now }, persistAnchor: { _ in anchors += 1 })
        return (detailIDs, workoutIDs, result.errorMessage, anchors, result.stoppedEarly, result.inserted)
    }

    static func history(_ store: Store, _ size: Int) throws -> [(run: RunningSession, item: Item, health: UUID)] {
        let rows = (0..<size).map { index in
            let health = UUID(), date = Date().addingTimeInterval(-Double(index + 3) * day)
            let session = run(health, date)
            return (session, item(health, date, linkedTo: session), health)
        }
        for row in rows { store.context.insert(row.0); store.context.insert(row.1) }
        try store.context.save()
        return rows
    }

    // MARK: Checks

    static func checkNoNewsChangesNoRows() async throws {
        let store = try Store("quiet"), attempts = CardioHealthAttemptStore(url: file("quiet"))
        _ = try history(store, 120)
        let before = store.changedRows()
        for (label, force, workouts) in [("a forced sync", true, []), ("Health being unreadable", true, nil),
                                         ("an hourly sync", false, [])] as [(String, Bool, [HKWorkout]?)] {
            let asked = await sync(store, attempts, force: force, workouts: workouts)
            check(!asked.workouts.isEmpty && asked.anchors == 1, "\(label) still asks Health and advances the anchor")
            check(store.changedRows() == before, "\(label) with no news changes 0 synced rows, not \(store.changedRows() - before)")
        }
    }

    static func checkEveryRowIsReached() async throws {
        for workouts in [[], nil] as [[HKWorkout]?] {
            let name = workouts == nil ? "reach-unreadable" : "reach"
            let store = try Store(name)
            let rows = try history(store, 151)
            var runs: Set<UUID> = [], items: Set<UUID> = []
            for pass in 0..<16 {
                // A new attempt store each time is an app relaunch.
                let asked = await sync(store, CardioHealthAttemptStore(url: file(name)),
                                       now: Date().addingTimeInterval(Double(pass)), workouts: workouts)
                if pass < 4 { runs.formUnion(asked.workouts) }
                items.formUnion(asked.details)
            }
            check(runs == Set(rows.map(\.health)), "four relaunches reach every workout (\(name))")
            check(items == Set(rows.map(\.item.id)), "sixteen relaunches reach every inbox item (\(name))")
        }
    }

    /// Replays the rule from before attempts moved out of the rows, one date per row and field,
    /// next to the service over random histories.
    static func checkSelectionMatchesRowStamps(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        var compared = 0, rechecked = 0, asked: Set<UUID> = []
        for round in 0..<12 {
            let store = try Store("random-\(round)"), url = file("random-\(round)")
            var attempts = CardioHealthAttemptStore(url: url)
            var now = Date()
            var runStamps: [UUID: Date] = [:], distanceStamps: [UUID: Date] = [:], detailStamps: [UUID: Date] = [:]
            func addRows(_ total: Int) {
                func stamp() -> Date? {
                    chance(40) ? nil : now.addingTimeInterval(-Double(Int.random(in: -600...200_000, using: &random)))
                }
                for _ in 0..<total {
                    let date = now.addingTimeInterval(-Double(Int.random(in: 0...(chance(30) ? 200_000 : 40_000_000), using: &random)))
                    let session = run(chance(90) ? UUID() : nil, date)
                    session.activityType = chance(90) ? "running" : "elliptical"
                    session.healthDistanceLastAttemptAt = stamp()
                    runStamps[session.id] = session.healthDistanceLastAttemptAt
                    store.context.insert(session)
                    guard chance(80) else { continue }
                    let row = item(UUID(), date, linkedTo: chance(70) ? session : nil)
                    if chance(40) { row.avgHeartRate = nil }
                    if chance(10) { row.status = .dismissed }
                    if chance(10) { row.healthDeletionObservedAt = Date() }
                    if chance(20) { row.alternateHealthWorkoutUUIDsRaw = UUID().uuidString }
                    row.healthDistanceLastAttemptAt = stamp(); row.healthDetailsLastAttemptAt = stamp()
                    distanceStamps[row.id] = row.healthDistanceLastAttemptAt
                    detailStamps[row.id] = row.healthDetailsLastAttemptAt
                    store.context.insert(row)
                }
            }
            addRows([3, 40, 90, 140].randomElement(using: &random)!)
            try store.context.save()
            for step in 0..<12 {
                // Minutes, hours or days pass; sometimes the clock is set back.
                now += [1, 600, 3600, 90_000, 200_000, -50_000].randomElement(using: &random)!
                if chance(30) { attempts = CardioHealthAttemptStore(url: url) }
                if chance(25) {
                    if let gone = try store.context.fetch(FetchDescriptor<RunningSession>()).randomElement(using: &random) { store.context.delete(gone) }
                    if let gone = try store.context.fetch(FetchDescriptor<Item>()).randomElement(using: &random) { store.context.delete(gone) }
                    addRows(4)
                    try store.context.save()
                }
                let force = chance(40)
                let reader = ModelContext(store.container)
                let runs = try reader.fetch(FetchDescriptor<RunningSession>()), items = try reader.fetch(FetchDescriptor<Item>())
                func due(_ last: Date?, _ interval: TimeInterval) -> Bool {
                    force || last == nil || last! > now || now.timeIntervalSince(last!) >= interval
                }
                func batch(_ rows: [(id: UUID, date: Date, last: Date?)], _ limit: Int) -> Set<UUID> {
                    Set(rows.sorted { ($0.last ?? .distantPast, $1.date, $0.id.uuidString) < ($1.last ?? .distantPast, $0.date, $1.id.uuidString) }
                        .prefix(limit).map(\.id))
                }
                let active = items.filter { $0.status != .dismissed && $0.healthDeletionObservedAt == nil }
                let detailBatch = batch(active.filter {
                    let recent = now.timeIntervalSince($0.endDate) < 48 * 3600
                    return (force || recent || $0.avgHeartRate == nil) && due(detailStamps[$0.id], recent ? 900 : day)
                }.map { ($0.id, $0.endDate, detailStamps[$0.id]) }, 10)
                let runBatch = batch(runs.filter {
                    $0.healthWorkoutUUID != nil && $0.activityType == "running" && due(runStamps[$0.id], day)
                }.map { ($0.id, $0.date, runStamps[$0.id]) }, 50)
                let itemBatch = batch(active.filter { due(distanceStamps[$0.id], day) }
                    .map { ($0.id, $0.endDate, distanceStamps[$0.id]) }, 50)
                let expected = Set(runs.filter { runBatch.contains($0.id) }.compactMap(\.healthWorkoutUUID) +
                    items.filter { itemBatch.contains($0.id) }.flatMap(Service.knownHealthUUIDs(for:))).map { UUID(uuidString: $0)! }

                let actual = await sync(store, attempts, force: force, now: now, workouts: chance(20) ? nil : [])
                check(actual.details == items.map(\.id).filter(detailBatch.contains), "same items in the same order (seed \(seed), \(round).\(step))")
                check(actual.workouts == Set(expected), "same workouts (seed \(seed), \(round).\(step))")
                compared += expected.count + detailBatch.count
                rechecked += asked.intersection(expected).count
                asked.formUnion(expected)
                for id in detailBatch { detailStamps[id] = now }
                for id in runBatch { runStamps[id] = now }
                for id in itemBatch { distanceStamps[id] = now }
            }
        }
        check(compared > 3000 && rechecked > 1000, "random histories exercise repeated selection (\(compared), \(rechecked))")
    }

    static func checkHealthChangesStillSave() async throws {
        let store = try Store("news"), attempts = CardioHealthAttemptStore(url: file("news"))
        let rows = try history(store, 30)
        let date = Date().addingTimeInterval(-40 * day)
        let longer = workout(6200, date), same = workout(5000, date)
        let imported = run(longer.uuid, date), unchanged = run(same.uuid, date), empty = run(UUID(), date.addingTimeInterval(39 * day))
        empty.locations = Data()
        let linked = item(UUID(uuidString: empty.healthWorkoutUUID!)!, empty.date, linkedTo: empty)
        for session in [imported, unchanged, empty] { store.context.insert(session) }
        store.context.insert(linked)
        try store.context.save()

        var before = store.changedRows()
        _ = await sync(store, attempts, workouts: [longer, same])
        let reader = ModelContext(store.container)
        func stored(_ session: RunningSession) throws -> RunningSession {
            let id = session.id
            return try reader.fetch(FetchDescriptor<RunningSession>(predicate: #Predicate { $0.id == id })).first!
        }
        check(try abs(stored(imported).distance - 6.2) < 0.0001, "a longer Health distance is saved")
        check(store.changedRows() - before == 1, "only the run Health corrected changes, not \(store.changedRows() - before) rows")

        // Metrics and a route for one inbox item also reach its linked run.
        for row in rows { row.item.status = .dismissed }
        try store.context.save()
        before = store.changedRows()
        let route = Data(repeating: 9, count: 500)
        let details = Service.WorkoutDetails(
            healthWorkoutUUID: empty.healthWorkoutUUID!, sourceName: "Ring", sourceBundleIdentifier: "test.ring", distanceMeters: 5400,
            calories: 411, heartRate: .init(average: 151, maximum: 181, minimum: 91), avgCadence: 170, maxCadence: nil, avgStrideLength: nil,
            verticalOscillation: nil, groundContactTime: nil, avgPower: nil, maxPower: nil, routeData: route, elevation: (12, 9, 1, 30))
        for pass in 0..<2 {
            _ = await sync(store, attempts, details: details)
            check(store.changedRows() - before == 2, "an item and its run save new metrics once (pass \(pass), \(store.changedRows() - before) rows)")
        }
        let saved = try stored(empty)
        check(saved.calories == 411 && saved.avgHeartRate == 151 && saved.avgCadence == 170 && saved.totalAscent == 12, "Health metrics reach the run")
        check(saved.locations == route && abs(saved.distance - 5.4) < 0.0001, "the route and distance reach the run")
        check(saved.metricSourceHealthWorkoutUUID == empty.healthWorkoutUUID && saved.healthMetricSourceName == "Ring", "the metric link reaches the run")
    }

    static func checkDeletionsAndPruning() async throws {
        let store = try Store("deletions"), url = file("deletions"), attempts = CardioHealthAttemptStore(url: url)
        let rows = try history(store, 20)
        _ = await sync(store, attempts)
        _ = await sync(store, attempts, deleted: [rows[0].health])
        var reader = ModelContext(store.container)
        let deleted = rows[0].item.id, itemQuery = FetchDescriptor<Item>(predicate: #Predicate { $0.id == deleted })
        let unlinked = rows[0].run.id, runQuery = FetchDescriptor<RunningSession>(predicate: #Predicate { $0.id == unlinked })
        check(try reader.fetch(itemQuery).first?.healthDeletionObservedAt != nil, "a Health deletion leaves a tombstone")
        check(try reader.fetch(runQuery).first?.healthWorkoutUUID == nil, "a Health deletion unlinks the run")

        rows[0].item.healthDeletionObservedAt = Date().addingTimeInterval(-2 * day)
        store.context.delete(rows[1].run)
        try store.context.save()
        _ = await sync(store, attempts)
        reader = ModelContext(store.container)
        check(try reader.fetch(itemQuery).isEmpty, "an expired tombstone is removed")
        for (label, kept) in [("memory", attempts.attempts), ("the file", CardioHealthAttemptStore(url: url).attempts)] {
            check(kept.itemDetails[deleted] == nil && kept.itemDistances[deleted] == nil && kept.runDistances[rows[1].run.id] == nil,
                  "deleted records leave no attempt in \(label)")
            check(kept.runDistances.count == 19 && kept.itemDistances.count == 19, "remaining records keep theirs in \(label)")
        }

        // Another store with none of these records, as after a storage switch.
        let other = try Store("deletions-other")
        let otherRows = try history(other, 3)
        _ = await sync(other, attempts)
        check(Set(attempts.attempts.runDistances.keys) == Set(otherRows.map(\.run.id)), "a second store replaces the old attempts instead of adding to them")
        let back = await sync(store, attempts)
        check(back.workouts.count == 19, "returning to the first store checks its records again")
        attempts.clear()
        check(attempts.attempts == .init() && !FileManager.default.fileExists(atPath: url.path), "Delete All Data removes the file")
    }

    static func checkFailedAndInterruptedSyncs() async throws {
        let date = Date().addingTimeInterval(-3 * day), longer = workout(9000, date), url = file("failure")
        var writable: Store? = try Store("failure")
        writable!.context.insert(run(longer.uuid, date))
        try writable!.context.save()
        writable = nil

        let locked = try Store("failure", readOnly: true), attempts = CardioHealthAttemptStore(url: url)
        let failed = await sync(locked, attempts, workouts: [longer])
        check(failed.error != nil && failed.anchors == 0, "a failed save reports an error and keeps the anchor")
        check(attempts.attempts == .init() && !FileManager.default.fileExists(atPath: url.path), "a failed save records no attempts")

        let store = try Store("failure")
        let cancelled = await sync(store, attempts, whileReading: { WearableWorkoutInboxService.prepareForLocalDataPurge() }, workouts: [longer])
        check(cancelled.anchors == 0 && attempts.attempts == .init() && !FileManager.default.fileExists(atPath: url.path),
              "a sync cancelled by a purge records no attempts")
        // Not due again for a day if either sync above had recorded an attempt.
        let retried = await sync(store, attempts, force: false, workouts: [longer])
        let saved = try ModelContext(store.container).fetch(FetchDescriptor<RunningSession>()).first
        check(retried.workouts == [longer.uuid] && abs((saved?.distance ?? 0) - 9) < 0.0001, "the next hourly sync retries and saves the Health value")
    }

    static func checkAttemptFile() async throws {
        let store = try Store("file"), url = file("file")
        let rows = try history(store, 60), old = Date().addingTimeInterval(-2 * day)
        for row in rows.prefix(10) { row.run.healthDistanceLastAttemptAt = Date(); row.item.healthDistanceLastAttemptAt = Date() }
        for row in rows.dropFirst(10) { row.run.healthDistanceLastAttemptAt = old; row.item.healthDistanceLastAttemptAt = old }
        try store.context.save()
        let upgraded = await sync(store, CardioHealthAttemptStore(url: url), force: false)
        check(upgraded.workouts == Set(rows.dropFirst(10).map(\.health)), "after upgrading, only records already due are checked")

        let reopened = CardioHealthAttemptStore(url: url).attempts
        check(reopened.runDistances.count == 50 && reopened.itemDistances.count == 50, "attempts survive a relaunch")
        let excluded = try? url.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        check(excluded == true, "attempts stay out of device backups")

        let whole = (try? Data(contentsOf: url)) ?? Data()
        for contents in [Data(), Data("not a property list".utf8), whole.dropLast(40)] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url)
            let damaged = CardioHealthAttemptStore(url: url)
            check(damaged.attempts == .init(), "a damaged file reads as empty")
            let asked = await sync(store, damaged, force: false)
            check(asked.workouts == upgraded.workouts, "a damaged file falls back to the row dates")
            check(CardioHealthAttemptStore(url: url).attempts == damaged.attempts && damaged.attempts.runDistances.count == 50, "a damaged file is replaced")
        }

        // A file that cannot be written: its folder is a regular file.
        let blocked = root.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let memory = CardioHealthAttemptStore(url: blocked.appendingPathComponent("attempts.plist"))
        let first = await sync(store, memory), second = await sync(store, memory, now: Date().addingTimeInterval(60))
        check(first.anchors == 1 && first.workouts.union(second.workouts).count == 60, "batches still rotate when the file cannot be written")
    }

    // MARK: Observer syncs, which the user did not ask for

    static func checkObserverSyncStopsEarly() async throws {
        let store = try Store("observer"), url = file("observer"), attempts = CardioHealthAttemptStore(url: url)
        let rows = try history(store, 20)
        let before = store.changedRows()
        let quiet = await sync(store, attempts, observer: true)
        check(quiet.stoppedEarly && quiet.error == nil && quiet.workouts.isEmpty && quiet.details.isEmpty,
              "an observer sync with no workout changes asks Health about no saved records")
        check(quiet.anchors == 1, "stopping early still advances the anchor")
        check(store.changedRows() == before && attempts.attempts == .init(), "stopping early records no attempts, so nothing becomes less due")
        for force in [true, false] {
            let asked = await sync(store, attempts, force: force, now: Date().addingTimeInterval(force ? 0 : 2 * day))
            check(!asked.stoppedEarly && asked.workouts == Set(rows.map(\.health)), "a refresh the user asked for never stops early (force \(force))")
        }
    }

    static func checkObserverSyncStaysComplete() async throws {
        let store = try Store("observer-full"), attempts = CardioHealthAttemptStore(url: nil)
        let rows = try history(store, 60)
        let removed = await sync(store, attempts, observer: true, deleted: [rows[0].health])
        let id = rows[0].item.id
        let marked = try ModelContext(store.container).fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })).first
        check(!removed.stoppedEarly && !removed.workouts.isEmpty && marked?.healthDeletionObservedAt != nil, "a deleted workout gets a full sync")

        // 50 workouts fill the first page. The empty second page behaves as it did before.
        let page = (0..<50).map { workout(5000, Date().addingTimeInterval(-Double($0 + 100) * day)) }
        let paged = await sync(store, attempts, observer: true, added: [page])
        check(!paged.stoppedEarly && paged.inserted == 50 && paged.anchors == 2, "new workouts are all imported and the backlog is drained")

        let recent = item(UUID(), Date().addingTimeInterval(-3600))
        store.context.insert(recent)
        let complete: (Item) -> Void = { $0.avgHeartRate = 140; $0.maxHeartRate = 170; $0.minHeartRate = 90; $0.calories = 300; $0.distanceMeters = 5000 }
        let gaps: [(String, (Item) -> Void)] = [
            ("average heart rate", { $0.avgHeartRate = nil }), ("maximum heart rate", { $0.maxHeartRate = nil }),
            ("minimum heart rate", { $0.minHeartRate = nil }), ("calories", { $0.calories = nil }), ("distance", { $0.distanceMeters = 0 })]
        for (name, gap) in gaps {
            complete(recent); gap(recent)
            try store.context.save()
            let asked = await sync(store, attempts, observer: true)
            check(!asked.stoppedEarly && !asked.workouts.isEmpty, "a recent workout without \(name) keeps getting checked")
        }
        recent.status = .dismissed
        try store.context.save()
        var asked = await sync(store, attempts, observer: true)
        check(asked.stoppedEarly, "a dismissed workout does not keep the sync running")
        recent.status = .pending
        try store.context.save()
        asked = await sync(store, attempts, now: Date().addingTimeInterval(3 * day), observer: true)
        check(asked.stoppedEarly, "a workout that never gets metrics stops counting after two days")

        struct Unavailable: Error {}
        let failed = await sync(store, attempts, observer: true, whileFetching: { throw Unavailable() })
        check(failed.error != nil && !failed.stoppedEarly && failed.anchors == 0, "a failed Health query is still reported")
        let purged = await sync(store, attempts, observer: true, whileFetching: { WearableWorkoutInboxService.prepareForLocalDataPurge() })
        check(purged.anchors == 0 && purged.workouts.isEmpty, "a purge during the query keeps the anchor")
    }

    static func checkOverlappingRequests() async throws {
        let store = try Store("overlap"), attempts = CardioHealthAttemptStore(url: nil)
        _ = try history(store, 20)
        for force in [true, false] {
            var second: (stoppedEarly: Bool, anchors: Int)?
            let first = await sync(store, attempts, observer: true, whileFetching: {
                let asked = await sync(store, attempts, force: force)
                second = (asked.stoppedEarly, asked.anchors)
            })
            check(second?.stoppedEarly == false && second?.anchors == 0 && !first.stoppedEarly && !first.workouts.isEmpty,
                  "a refresh asked for during an observer sync makes that sync complete (force \(force))")
        }
        var second: Bool?
        let first = await sync(store, attempts, observer: true, whileFetching: { second = await sync(store, attempts, observer: true).stoppedEarly })
        check(first.stoppedEarly && second == true, "two observer syncs both report that no full refresh ran")
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
