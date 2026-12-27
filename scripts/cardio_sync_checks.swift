import CoreData
import CoreLocation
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
        try await checkHealthReadsPerItem()
        try await checkSkippedReadsSaveTheSameRows(seed: CommandLine.arguments.count > 2 ? UInt64(CommandLine.arguments[2])! : 10)
        try await checkChangesDuringHealthReads()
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
            details: { item, _ in detailIDs.append(item.id); return details },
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

// MARK: Health reads

/// Replaces `HealthKitManager.shared` in the service under test. Answers slowly enough for
/// overlapping reads to meet, and records every query.
@MainActor final class HealthStandIn {
    typealias Summary = HealthKitManager.WorkoutHeartRateSummary
    struct Unavailable: Error {}
    struct Record {
        let workout: HKWorkout
        var calories = 310.0, heartRate = Summary(average: 145, maximum: 175, minimum: 95, sampleCount: 9, coveredDuration: 900)
        var metric: Double? = 100
        var route = (0..<30).map { CLLocation(coordinate: .init(latitude: 37 + Double($0) / 1000, longitude: -122), altitude: Double($0 % 7),
                                              horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date(timeIntervalSince1970: Double($0))) }
        var failing: Set<String> = []
    }
    static let shared = HealthStandIn()
    /// Turns on the rule from before unused reads were skipped.
    nonisolated(unsafe) static var readsEverything = false
    var records: [String: Record] = [:], isLocked = false
    var asked: [(kind: String, workout: String)] = [], running: [String] = [], peak = 0, peakWorkouts = 0
    var onQuery: @MainActor (String) async -> Void = { _ in }

    func reset() {
        Self.readsEverything = false; records = [:]; isLocked = false; onQuery = { _ in }; clearLog()
    }
    func clearLog() { asked = []; peak = 0; peakWorkouts = 0 }
    func add(_ workout: HKWorkout, _ change: (inout Record) -> Void = { _ in }) {
        var record = Record(workout: workout)
        change(&record)
        records[workout.uuid.uuidString] = record
    }

    private func read<Value>(_ kind: String, _ workout: String, _ value: (Record?) -> Value) async throws -> Value {
        asked.append((kind, workout)); running.append(workout)
        peak = max(peak, running.count); peakWorkouts = max(peakWorkouts, Set(running).count)
        defer { running.remove(at: running.firstIndex(of: workout)!) }
        await onQuery(kind)
        for _ in 0..<5 { await Task.yield() }
        let record = records[workout]
        guard !isLocked, record?.failing.contains(kind) != true else { throw Unavailable() }
        return value(record)
    }
    private func metric(_ kind: String, _ workout: HKWorkout, _ offset: Double) async throws -> Double? {
        try await read(kind, workout.uuid.uuidString) { $0?.metric.map { $0 + offset } }
    }

    func workoutForUUID(_ uuid: String) async throws -> HKWorkout? { try await read("workout", uuid) { $0?.workout } }
    func activeEnergyKilocalories(for workout: HKWorkout) async throws -> Double { try await read("energy", workout.uuid.uuidString) { $0?.calories ?? 0 } }
    func heartRateSummary(for workout: HKWorkout) async throws -> Summary {
        try await read("heartRate", workout.uuid.uuidString) { $0?.heartRate ?? Summary(average: nil, maximum: nil, minimum: nil) }
    }
    func cadenceStats(for workout: HKWorkout) async throws -> (average: Double?, maximum: Double?) {
        let value = try await metric("cadence", workout, 0)
        return (value, value.map { $0 + 9 })
    }
    func averageStrideLength(for workout: HKWorkout) async throws -> Double? { try await metric("stride", workout, 1) }
    func averageVerticalOscillation(for workout: HKWorkout) async throws -> Double? { try await metric("oscillation", workout, 2) }
    func averageGroundContactTime(for workout: HKWorkout) async throws -> Double? { try await metric("contact", workout, 3) }
    func averagePower(for workout: HKWorkout) async throws -> Double? { try await metric("power", workout, 4) }
    func maxPower(for workout: HKWorkout) async throws -> Double? { try await metric("maxPower", workout, 5) }
    func routeLocations(for workout: HKWorkout) async throws -> [CLLocation] { try await read("route", workout.uuid.uuidString) { $0?.route ?? [] } }
    // Used only by the live sync, which these checks never start.
    func requestAuthorization() async throws { fatalError() }
    func fetchCardioWorkoutChanges(resetAnchor: Bool, limit: Int, since: Date?) async throws -> HealthKitManager.CardioWorkoutChanges { fatalError() }
    func workoutsForUUIDs(_ uuids: Set<UUID>) async throws -> [HKWorkout] { fatalError() }
    func persistCardioWorkoutAnchor(_ anchor: HKQueryAnchor?) { fatalError() }
}

extension CardioSyncChecks {
    static var health: HealthStandIn { .shared }
    static let summaryReads = ["energy", "heartRate", "workout"]
    static let metricReads = ["cadence", "contact", "maxPower", "oscillation", "power", "stride"]

    /// A sync whose details come from the real loader and the stand-in.
    @discardableResult
    static func healthSync(_ store: Store, _ attempts: CardioHealthAttemptStore, force: Bool = true, now: Date = Date(),
                           added: [HKWorkout] = []) async -> (result: Service.SyncResult, anchors: Int) {
        var anchors = 0
        let result = await Service.syncForStorageRegression(
            context: store.context, authorize: force ? {} : nil,
            fetchChanges: { .init(added: added, deleted: [], newAnchor: nil) },
            details: { await Service.loadDetails(for: $0, reading: $1) },
            workouts: { ids in health.isLocked ? nil : health.records.values.map(\.workout).filter { ids.contains($0.uuid) } },
            attempts: attempts, now: { now }, persistAnchor: { _ in anchors += 1 })
        return (result, anchors)
    }

    /// Every saved field a sync can change. Runs are named by date, because a created run gets a random ID.
    static func rows(_ store: Store) throws -> [String] {
        let reader = ModelContext(store.container)
        let runs = try reader.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date)]))
        func name(_ id: UUID?) -> String { id.map { id in runs.first { $0.id == id }.map { "\($0.date.timeIntervalSince1970)" } ?? "gone" } ?? "none" }
        return try runs.map { run in
            let points = (try? JSONDecoder().decode([RunCoordinate].self, from: run.locations))?
                .map { "\($0.latitude) \($0.longitude) \($0.altitude ?? -1) \($0.timestamp?.timeIntervalSince1970 ?? -1)" }
            let numbers = [run.calories, run.avgHeartRate, run.maxHeartRate, run.minHeartRate, run.avgCadence, run.maxCadence, run.avgStrideLength,
                           run.verticalOscillation, run.groundContactTime, run.avgPower, run.maxPower, run.totalAscent, run.totalDescent, run.minElevation, run.maxElevation]
            return "run \(run.date.timeIntervalSince1970) \(run.distance) \(numbers) \(points ?? ["\(run.locations.count) bytes"]) " +
                "\(run.healthWorkoutUUID ?? "") \(run.metricSourceHealthWorkoutUUID ?? "") \(run.linkedHealthWorkoutUUIDsRaw) \(run.healthMetricSourceName ?? "")"
        } + reader.fetch(FetchDescriptor<Item>(sortBy: [SortDescriptor(\.endDate), SortDescriptor(\.healthWorkoutUUID)])).map { item in
            "item \(item.endDate.timeIntervalSince1970) \(item.distanceMeters) \([item.calories, item.avgHeartRate, item.maxHeartRate, item.minHeartRate]) \(item.statusRaw) " +
                "\(item.healthWorkoutUUID) \(item.alternateHealthWorkoutUUIDsRaw) \(item.metricSourceHealthWorkoutUUID ?? "") \(item.metricSourceName ?? "") " +
                "\(name(item.linkedRunningSessionID)) \(name(item.suggestedRunningSessionID)) \(item.healthDeletionObservedAt != nil)"
        }
    }

    static func fill(_ run: RunningSession) {
        run.totalAscent = 1; run.totalDescent = 2; run.minElevation = 3; run.maxElevation = 4
    }

    static func checkHealthReadsPerItem() async throws {
        /// Runs one refresh of one item and compares the queries it made.
        func expect(_ label: String, _ reads: [String], most: Int, _ prepare: (Store, HKWorkout, Item) throws -> Void) async throws {
            health.reset()
            let store = try Store("reads-" + label.replacingOccurrences(of: " ", with: "-")), date = Date().addingTimeInterval(-9 * day)
            let recorded = workout(5000, date), row = item(recorded.uuid, date)
            health.add(recorded)
            store.context.insert(row)
            try prepare(store, recorded, row)
            try store.context.save()
            await healthSync(store, CardioHealthAttemptStore(url: nil))
            check(health.asked.map(\.kind).sorted() == reads.sorted(), "\(label) asks for \(reads.sorted()), not \(health.asked.map(\.kind).sorted())")
            check(health.peak <= most && health.peakWorkouts <= 1, "\(label) has at most \(most) queries of one workout in flight, not \(health.peak) of \(health.peakWorkouts)")
        }
        func link(_ store: Store, _ row: Item, _ change: (RunningSession) -> Void = { _ in }) {
            let session = run(nil, row.endDate)
            fill(session); change(session)
            row.status = .linked; row.linkedRunningSessionID = session.id
            store.context.insert(session)
        }
        try await expect("a waiting item", summaryReads, most: 2) { _, _, _ in }
        try await expect("a waiting item whose Health workout a run already has", summaryReads, most: 2) { store, recorded, row in
            store.context.insert(run(recorded.uuid, row.endDate))
        }
        try await expect("an item whose run was deleted", summaryReads, most: 2) { _, _, row in row.status = .linked; row.linkedRunningSessionID = UUID() }
        try await expect("a dismissed item", [], most: 0) { _, _, row in row.status = .dismissed }
        try await expect("a complete run", summaryReads + metricReads, most: 6) { store, _, row in link(store, row) }
        let gaps: [(String, (RunningSession) -> Void)] = [
            ("route", { $0.locations = Data() }), ("ascent", { $0.totalAscent = nil }), ("descent", { $0.totalDescent = nil }),
            ("lowest point", { $0.minElevation = nil }), ("highest point", { $0.maxElevation = nil })]
        for (name, gap) in gaps {
            try await expect("a run without its \(name)", summaryReads + metricReads + ["route"], most: 7) { store, _, row in link(store, row, gap) }
        }
        // The extra metrics come only from the workout with the best heart rate.
        try await expect("a run recorded by two devices", summaryReads + summaryReads + metricReads, most: 6) { store, _, row in
            let ring = workout(5100, row.endDate)
            health.add(ring) { $0.heartRate = .init(average: 150, maximum: 180, minimum: 80, sampleCount: 900, coveredDuration: 1800); $0.metric = 200 }
            row.alternateHealthWorkoutUUIDsRaw = ring.uuid.uuidString
            link(store, row)
        }
        let chosen = try ModelContext(try Store("reads-a-run-recorded-by-two-devices").container).fetch(FetchDescriptor<RunningSession>()).first
        check(chosen?.avgHeartRate == 150 && chosen?.avgCadence == 200 && abs((chosen?.distance ?? 0) - 5) < 0.0001, "the best heart rate decides where metrics come from")

        // A duplicate that arrives for a saved item uses the same rule before and during the refresh.
        health.reset()
        let store = try Store("reads-duplicate"), date = Date().addingTimeInterval(-9 * day)
        let first = workout(5000, date), second = workout(5005, date)
        health.add(first); health.add(second)
        store.context.insert(item(first.uuid, date))
        try store.context.save()
        let merged = await healthSync(store, CardioHealthAttemptStore(url: nil), added: [second])
        let kept = try ModelContext(store.container).fetch(FetchDescriptor<Item>())
        check(kept.count == 1 && [kept[0].calories, kept[0].avgHeartRate, kept[0].maxHeartRate, kept[0].minHeartRate] == [310, 145, 175, 95] && kept[0].distanceMeters == 5005,
              "a waiting item saves calories, heart rate and distance")
        check(merged.result.inserted == 0 && health.asked.map(\.kind).sorted() == Array(repeating: summaryReads, count: 4).flatMap { $0 }.sorted(),
              "a duplicate of a waiting item skips metrics and routes")

        // Actions the user takes in the inbox.
        for (label, hasRun, isComplete) in [("creating a run", false, false), ("linking an empty run", true, false), ("linking a complete run", true, true)] {
            health.reset()
            let store = try Store("reads-" + label.replacingOccurrences(of: " ", with: "-"))
            let recorded = workout(5000, date), row = item(recorded.uuid, date), session = run(nil, date)
            health.add(recorded)
            store.context.insert(row)
            if isComplete { fill(session) } else { session.locations = Data() }
            if hasRun { store.context.insert(session) }
            try store.context.save()
            let saved = hasRun ? (await Service.link(row, to: session, context: store.context) ? session : nil)
                : await Service.createSession(from: row, context: store.context)
            check(health.asked.map(\.kind).sorted() == (summaryReads + metricReads + ["route"]).sorted(), "\(label) reads everything")
            check(saved?.avgCadence == 100 && saved?.maxCadence == 109 && saved?.avgStrideLength == 101 && saved?.verticalOscillation == 102 &&
                  saved?.groundContactTime == 103 && saved?.avgPower == 104 && saved?.maxPower == 105, "\(label) saves each metric in its own field")
            check([saved?.calories, saved?.avgHeartRate, saved?.maxHeartRate, saved?.minHeartRate] == [310, 145, 175, 95], "\(label) saves calories and heart rate")
            let points = saved.flatMap { try? JSONDecoder().decode([RunCoordinate].self, from: $0.locations) }?.count
            check(isComplete ? points == nil && saved?.totalAscent == 1 : points == 30 && saved?.maxElevation == 6, "\(label) fills only a missing route and climb")
        }
    }

    /// Plays the same random days twice, once with every read of the old rule, and compares all rows.
    static func checkSkippedReadsSaveTheSameRows(seed: UInt64) async throws {
        var skipped = 0, total = 0, seen: Set<String> = []
        for round in 0..<30 {
            var outcomes: [[String]] = [[], []]
            // Both passes share the workouts, because their random UUIDs decide ties.
            var recorded: [HKWorkout] = []
            for (pass, everything) in [true, false].enumerated() {
                health.reset()
                HealthStandIn.readsEverything = everything
                var random = SeededGenerator(state: seed &* 1000 &+ UInt64(round))
                func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
                func id() -> UUID { UUID(uuid: (0..<4).reduce(into: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) as uuid_t) { bytes, index in
                    withUnsafeMutableBytes(of: &bytes) { $0.storeBytes(of: UInt32.random(in: 0...UInt32.max, using: &random), toByteOffset: index * 4, as: UInt32.self) }
                }) }
                let store = try Store("same-\(round)-\(pass)"), attempts = CardioHealthAttemptStore(url: nil)
                let base = Date(timeIntervalSince1970: 1_790_000_000)
                var now = base, workouts: [HKWorkout] = []
                func record(_ date: Date) -> HKWorkout {
                    let meters = chance(15) ? 0 : 5000 + Double(Int.random(in: 0...200, using: &random))
                    if workouts.count == recorded.count { recorded.append(workout(meters, date)) }
                    workouts.append(recorded[workouts.count])
                    return workouts.last!
                }
                /// Health's answers change between refreshes: values arrive late, or a read fails.
                func shuffleHealth() {
                    for made in workouts where !chance(5) {
                        health.add(made) {
                            $0.calories = chance(25) ? 0 : Double(Int.random(in: 100...900, using: &random))
                            let rate = Double(Int.random(in: 100...160, using: &random)), shape = Int.random(in: 0..<4, using: &random)
                            $0.heartRate = .init(average: shape == 0 ? nil : rate, maximum: shape == 0 ? nil : rate + 20, minimum: shape < 2 ? nil : rate - 20,
                                                 sampleCount: shape == 0 ? 0 : Int.random(in: 1...3, using: &random), coveredDuration: 60)
                            $0.metric = chance(20) ? nil : rate * 2
                            if chance(25) { $0.route = [] }
                            for kind in (summaryReads + metricReads + ["route"]).sorted() where chance(6) { $0.failing.insert(kind) }
                        }
                    }
                    health.isLocked = chance(8)
                }
                for index in 0..<Int.random(in: 1...16, using: &random) {
                    let date = base.addingTimeInterval(-Double(index) * day * 0.7 - 7200), first = record(date)
                    let row = Item(id: id(), healthWorkoutUUID: first.uuid.uuidString, startDate: date.addingTimeInterval(-1800), endDate: date, activityType: "running",
                                   distanceMeters: chance(20) ? 0 : 5000, duration: 1800, calories: chance(50) ? 250 : nil, avgHeartRate: chance(50) ? 130 : nil,
                                   sourceName: "Watch", metricSourceHealthWorkoutUUID: chance(50) ? first.uuid.uuidString : nil)
                    if chance(30) { row.alternateHealthWorkoutUUIDsRaw = record(date).uuid.uuidString }
                    if chance(10) { row.status = .dismissed }
                    if chance(5) { row.healthDeletionObservedAt = Date() }
                    store.context.insert(row)
                    // Saved one by one, so both stores return their rows in the same order.
                    try store.context.save()
                    guard chance(70) else { continue }
                    let session = RunningSession(id: id(), date: date.addingTimeInterval(1), distance: 5, duration: 1800, locations: chance(50) ? Data(repeating: 7, count: 90) : nil,
                                                 healthWorkoutUUID: chance(50) ? first.uuid.uuidString : nil)
                    if chance(60) { fill(session) }
                    if chance(20) { session.totalDescent = nil }
                    if chance(60) { row.status = .linked; row.linkedRunningSessionID = chance(90) ? session.id : id() }
                    store.context.insert(session)
                    try store.context.save()
                }
                try store.context.save()
                for _ in 0..<5 {
                    now += [60, 1200, 90_000].randomElement(using: &random)!
                    shuffleHealth()
                    health.clearLog()
                    let late = chance(30) ? [record((workouts.randomElement(using: &random)!).endDate)] : []
                    let force = chance(50), action = Int.random(in: 0..<5, using: &random)
                    let synced = await healthSync(store, attempts, force: force, now: now, added: late)
                    let items = try store.context.fetch(FetchDescriptor<Item>(sortBy: [SortDescriptor(\.endDate), SortDescriptor(\.id)]))
                    let waiting = items.filter { $0.status == .pending && $0.healthDeletionObservedAt == nil }
                    if let row = waiting.randomElement(using: &random) {
                        let runs = try store.context.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date)]))
                        if action == 0 { _ = await Service.createSession(from: row, context: store.context) }
                        if action == 1, let session = runs.randomElement(using: &random) { _ = await Service.link(row, to: session, context: store.context) }
                        if action == 2 { Service.dismiss(row, context: store.context) }
                    }
                    if everything { total += health.asked.count } else { skipped -= health.asked.count }
                    let text = "\(try rows(store).joined(separator: "\n"))\n\(attempts.attempts.itemDetails.count) \(attempts.attempts.itemDistances.count) \(attempts.attempts.runDistances.count) " +
                        "\(synced.result.inserted) \(synced.anchors) \(synced.result.errorMessage ?? "")\n" +
                        items.map { "\(attempts.attempts.itemDetails[$0.id]?.timeIntervalSince1970 ?? 0)" }.joined(separator: " ")
                    outcomes[pass].append(text)
                    seen.formUnion(items.map { $0.statusRaw })
                }
            }
            for step in outcomes[0].indices {
                check(outcomes[0][step] == outcomes[1][step], "skipping unused reads saves the same rows and attempts (seed \(seed), \(round).\(step))")
            }
        }
        skipped += total
        check(total > 3000 && skipped > total / 5 && seen.count == 3, "random days exercise skipping (\(skipped) of \(total) queries skipped)")
        health.reset()
    }

    /// The user acts, or a second refresh starts, while Health is answering. The refresh reads its rows
    /// first and saves them last, so it can still write over a choice made in between. Skipping reads
    /// shortens that time and must not change the outcome.
    static func checkChangesDuringHealthReads() async throws {
        enum Change: String, CaseIterable { case none, dismiss, link, create, deleteItem, deleteRun, purge, secondRefresh, cancel, lock }
        for change in Change.allCases {
            for moment in ["workout", "heartRate", "maxPower", "route"] {
                var outcomes: [[String]] = []
                for everything in [true, false] {
                    health.reset()
                    HealthStandIn.readsEverything = everything
                    let label = "\(change) during \(moment)" + (everything ? " (old rule)" : "")
                    let store = try Store("during-\(change)-\(moment)-\(everything)"), attempts = CardioHealthAttemptStore(url: nil)
                    let base = Date(timeIntervalSince1970: 1_790_000_000)
                    var names: [String: String] = [:], items: [Item] = [], runs: [RunningSession] = []
                    // Two waiting items, then two linked runs. The second run lacks its route.
                    for index in 0..<4 {
                        let date = base.addingTimeInterval(-Double(index) * day), recorded = workout(5000 + Double(index), date)
                        health.add(recorded) { $0.calories = 400 + Double(index) }
                        names[recorded.uuid.uuidString] = "health-\(index)"
                        let session = run(nil, date)
                        if index != 3 { fill(session) } else { session.locations = Data() }
                        items.append(item(recorded.uuid, date, linkedTo: index < 2 ? nil : session)); runs.append(session)
                        store.context.insert(items[index])
                        if index != 0 { store.context.insert(session) }
                    }
                    try store.context.save()
                    let before = try rows(store)
                    let target = change == .deleteRun ? 3 : change == .link ? 1 : 0
                    var didChange = false, second: (result: Service.SyncResult, anchors: Int)?, refresh: Task<(result: Service.SyncResult, anchors: Int), Never>?
                    health.onQuery = { kind in
                        // The old rule asks for metrics and a route earlier, so wait for a linked run in both.
                        guard !didChange, kind == moment, ["workout", "heartRate"].contains(kind) || health.asked.last?.workout == items[kind == "route" ? 3 : 2].healthWorkoutUUID else { return }
                        didChange = true
                        switch change {
                        case .none: break
                        case .dismiss: Service.dismiss(items[target], context: store.context)
                        case .link: _ = await Service.link(items[target], to: runs[target], context: store.context)
                        case .create: _ = await Service.createSession(from: items[target], context: store.context)
                        case .deleteItem: store.context.delete(items[target]); try! store.context.save()
                        case .deleteRun: store.context.delete(runs[target]); try! store.context.save()
                        case .purge: WearableWorkoutInboxService.prepareForLocalDataPurge()
                        case .secondRefresh: second = await healthSync(store, attempts, now: base)
                        case .cancel: refresh?.cancel()
                        case .lock: health.isLocked = true
                        }
                    }
                    refresh = Task { await healthSync(store, attempts, now: base) }
                    let synced = await refresh!.value
                    let after = try rows(store)
                    check(didChange, "\(label) happens")
                    if change == .none { check(health.peakWorkouts == 1 && health.peak <= 7, "a refresh asks about one workout at a time, at most seven queries at once") }
                    var text = after.joined(separator: "\n") + "\n\(synced.anchors) \(synced.result.errorMessage ?? "") \(items.map { attempts.attempts.itemDetails[$0.id] == base })"
                    for (uuid, name) in names { text = text.replacingOccurrences(of: uuid, with: name) }
                    outcomes.append([text])
                    let reader = ModelContext(store.container), id = items[target].id
                    let saved = try reader.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })).first
                    let savedRuns = try reader.fetch(FetchDescriptor<RunningSession>())
                    switch change {
                    case .none, .cancel, .lock:
                        check(synced.anchors == 1 && attempts.attempts.itemDetails.count == 4, "\(label) records one attempt per item")
                        let values = try reader.fetch(FetchDescriptor<Item>()).map { [$0.calories, $0.avgHeartRate, $0.maxHeartRate, $0.minHeartRate] }
                        check(values.count == 4 && !values.joined().contains(nil), "\(label) erases no saved value")
                    case .dismiss: check(savedRuns.count == 3, "\(label) creates no run")
                    case .link: check(savedRuns.first { $0.id == runs[target].id }?.avgCadence == 100, "\(label) keeps the run's metrics")
                    case .create:
                        let made = savedRuns.filter { $0.healthWorkoutUUID == items[target].healthWorkoutUUID }
                        check(savedRuns.count == 4 && made.count == 1 && made[0].avgPower == 104 && !made[0].locations.isEmpty, "\(label) keeps the new run complete")
                    case .deleteItem: check(saved == nil, "\(label) does not bring the item back")
                    case .deleteRun: check(!savedRuns.contains { $0.id == runs[target].id }, "\(label) does not bring the run back")
                    case .purge: check(after == before && synced.anchors == 0 && attempts.attempts == .init(), "\(label) saves nothing, no attempts and no anchor")
                    case .secondRefresh: check(second?.anchors == 0 && second?.result.stoppedEarly == false && synced.anchors == 1, "\(label) joins the running refresh")
                    }
                }
                // Which answers arrive before a lock depends on the order of the queries.
                if change != .lock { check(outcomes[0] == outcomes[1], "\(change) during \(moment) ends with the rows and attempts of the old rule") }
            }
        }
        health.reset()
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
