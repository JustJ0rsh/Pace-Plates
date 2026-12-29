import CoreLocation
import Foundation
import SwiftData

@MainActor final class RunTracker {
    static let shared = RunTracker()
    func checkpointForBackup(context: ModelContext) throws {}
    nonisolated static func downsampleRouteForStorage(_ route: [CLLocation], maxPoints: Int, minDistance: Double) -> [CLLocation] { route }
}
struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = true
    let shouldSkipAutomationSideEffects = true
}
/// Shadows the system type: these checks must not reach this Mac's notifications.
final class UNUserNotificationCenter {
    static func current() -> UNUserNotificationCenter { UNUserNotificationCenter() }
    func removePendingNotificationRequests(withIdentifiers: [String]) {}
}
struct ElevationCalculator {
    static func calculateElevationMetrics(from: [RunCoordinate]) -> (ascent: Double, descent: Double, min: Double, max: Double)? { nil }
}

/// Gives every restore the stored rows in the order they were saved.
enum InboxFetchOrder {
    nonisolated(unsafe) static var ranks: [PersistentIdentifier: Int] = [:]
    static func apply<Row: PersistentModel>(_ rows: [Row]) -> [Row] {
        rows.sorted { ranks[$0.persistentModelID]! < ranks[$1.persistentModelID]! }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// One inbox record, used for both a stored row and a backup item.
struct Record {
    var id = UUID()
    var uuid = ""
    var alternates: String?
    var start = 0.0
    var duration = 1800.0
    var distance = 5000.0
    var activity = "running"
    var calories: Double?
    var avg: Double?
    var peak: Double?
    var low: Double?
    var name: String?
    var bundle: String?
    var sync: String?
    var version: Int?
    var external: String?
    var ledger: String?
    var metricUUID: String?
    var metricName: String?
    var status = "pending"
    var linked: UUID?
    var suggested: UUID?
    var created = 0.0
    var deleted: Double?

    private func date(_ value: Double) -> Date { Date(timeIntervalSinceReferenceDate: value) }
    var watchDTO: BackupFile.HealthWorkoutInboxItemDTO {
        .init(id: id, healthWorkoutUUID: uuid, startDate: date(start), endDate: date(start + duration), activityType: activity,
              duration: duration, calories: calories, avgHeartRate: avg, sourceName: name, sourceBundleIdentifier: bundle,
              healthSyncIdentifier: sync, healthSyncVersion: version, healthExternalUUID: external,
              alternateHealthWorkoutUUIDsRaw: alternates, statusRaw: status, linkedWorkoutSessionID: linked, createdAt: date(created))
    }
    var cardioDTO: BackupFile.CardioWorkoutInboxItemDTO {
        .init(id: id, healthWorkoutUUID: uuid, alternateHealthWorkoutUUIDsRaw: alternates, startDate: date(start),
              endDate: date(start + duration), activityType: activity, distanceMeters: distance, duration: duration, calories: calories,
              avgHeartRate: avg, maxHeartRate: peak, minHeartRate: low, sourceName: name, sourceBundleIdentifier: bundle,
              healthSyncIdentifier: sync, healthSyncVersion: version, healthExternalUUID: external,
              healthSyncVersionsByStableIdentityRaw: ledger, metricSourceHealthWorkoutUUID: metricUUID, metricSourceName: metricName,
              metricSourceBundleIdentifier: bundle, statusRaw: status, linkedRunningSessionID: linked,
              suggestedRunningSessionID: suggested, createdAt: date(created))
    }
    var watchRow: HealthWorkoutInboxItem {
        let row = HealthWorkoutInboxItem(id: id, healthWorkoutUUID: uuid, startDate: date(start), endDate: date(start + duration),
            activityType: activity, duration: duration, calories: calories, avgHeartRate: avg, sourceName: name,
            sourceBundleIdentifier: bundle, healthSyncIdentifier: sync, healthSyncVersion: version, healthExternalUUID: external,
            alternateHealthWorkoutUUIDsRaw: alternates ?? "")
        row.statusRaw = status; row.linkedWorkoutSessionID = linked
        row.createdAt = date(created); row.healthDeletionObservedAt = deleted.map(date)
        return row
    }
    var cardioRow: CardioWorkoutInboxItem {
        let row = CardioWorkoutInboxItem(id: id, healthWorkoutUUID: uuid, startDate: date(start), endDate: date(start + duration),
            activityType: activity, distanceMeters: distance, duration: duration, calories: calories, avgHeartRate: avg,
            maxHeartRate: peak, minHeartRate: low, sourceName: name, sourceBundleIdentifier: bundle, healthSyncIdentifier: sync,
            healthSyncVersion: version, healthExternalUUID: external, healthSyncVersionsByStableIdentityRaw: ledger ?? "",
            metricSourceHealthWorkoutUUID: metricUUID, metricSourceName: metricName, metricSourceBundleIdentifier: bundle,
            alternateHealthWorkoutUUIDsRaw: alternates ?? "", suggestedRunningSessionID: suggested)
        row.statusRaw = status; row.linkedRunningSessionID = linked
        row.createdAt = date(created); row.healthDeletionObservedAt = deleted.map(date)
        row.healthDetailsLastAttemptAt = date(created + 1); row.healthDistanceLastAttemptAt = date(created + 2)
        return row
    }
}

struct Scenario {
    var stored: [Record] = []
    var backup: [Record] = []
}

struct ScenarioMaker {
    var random: SeededGenerator
    let sessions: [UUID]
    let sharedIDs = (0..<4).map { _ in UUID() }

    mutating func pick<T>(_ values: [T]) -> T { values.randomElement(using: &random)! }
    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }

    /// Small pools on purpose, so any field can repeat, conflict, differ only by case, or be blank.
    mutating func record() -> Record {
        var r = Record()
        if chance(20) { r.id = pick(sharedIDs) }
        r.uuid = chance(30) ? UUID().uuidString : pick(["A", "a", "B", " B ", "C", "D\n", "E", "F", "", " ", "G\nH", "H"])
        r.alternates = pick([nil, "", "", "\n \n", "A", "b", "B\nC", " C \r\nE", "D\n\nF", "a\ne", "G", "J\nK", "K"])
        r.start = Double(Int.random(in: 0..<40, using: &random)) * 3600
        r.duration = pick([0, 600, 1800, 1801])
        r.distance = pick([0, 5000, 5001])
        r.activity = pick(["running", "walking"])
        r.calories = pick([nil, 0, 100, 200]); r.avg = pick([nil, nil, 120, 140]); r.peak = pick([nil, 170, 180]); r.low = pick([nil, 60, 70])
        r.name = pick([nil, "", " ", "Oura", " oura RING ", "Apple Watch", "apple watch", "Garmin"])
        r.bundle = pick([nil, nil, "", " ", "com.ouraring.oura", "COM.ouraring.App", "com.apple.health", " com.Apple.Health", "com.garmin"])
        r.sync = pick([nil, nil, "", " ", "s1", "S1", " s1 ", "s2", "s3"])
        r.version = pick([nil, 1, 2, 3])
        r.external = pick([nil, nil, "", " ", "x1", "X1", "x1 ", "x2"])
        r.ledger = pick([nil, "", "", "not json", "{}", #"{"k1":1}"#, #"{"K1":2}"#, #"{"k1":3,"k2":1}"#, #"{"k2":2}"#, #"{"k3":1}"#])
        r.metricUUID = pick([nil, "A", "B", "C", "zz"]); r.metricName = pick([nil, "Oura"])
        r.status = pick(["pending", "linked", "dismissed", "unknown"])
        r.linked = pick([nil, sessions[0], sessions[1], UUID()]); r.suggested = pick([nil, sessions[0], UUID()])
        r.created = pick([1, 2, 3]); r.deleted = pick([nil, nil, 5, 6])
        return r
    }

    /// A record that matches nothing unless a key is given to it.
    mutating func plain() -> Record {
        var r = record()
        r.id = UUID(); r.uuid = UUID().uuidString; r.alternates = nil
        r.name = nil; r.bundle = "com.source\(Int.random(in: 0..<3, using: &random))"
        r.sync = nil; r.external = nil; r.ledger = nil
        return r
    }

    /// A joins C only through B: each neighbour shares one randomly chosen kind of key.
    mutating func chain(_ length: Int) -> [Record] {
        var links = (0..<length).map { _ in plain() }
        for i in 1..<length {
            let value = "link\(i)-\(Int.random(in: 0..<1_000_000, using: &random))"
            switch Int.random(in: 0..<6, using: &random) {
            case 0: links[i].id = links[i - 1].id
            case 1: links[i].ledger = #"{"\#(value)":2}"#
                links[i - 1].ledger = links[i - 1].ledger.map { $0.dropLast() + #","\#(value)":1}"# } ?? #"{"\#(value)":1}"#
            case 2 where links[i - 1].sync == nil:
                links[i].bundle = links[i - 1].bundle; links[i - 1].sync = value; links[i].sync = " \(value.uppercased()) "
            case 3 where links[i - 1].external == nil:
                links[i].bundle = links[i - 1].bundle; links[i - 1].external = value; links[i].external = value.uppercased()
            case 4: links[i - 1].alternates = (links[i - 1].alternates.map { $0 + "\n" } ?? "") + links[i].uuid
            default:
                for j in [i - 1, i] { links[j].alternates = (links[j].alternates.map { $0 + "\n" } ?? "") + value }
            }
        }
        return links
    }

    mutating func scenario() -> Scenario {
        var records = (0..<Int.random(in: 0...6, using: &random)).map { _ in chance(50) ? record() : plain() }
        if chance(60) { records += chain(Int.random(in: 2...6, using: &random)) }
        if records.count > 1, chance(25) { // Equal except nil and blank, so only the visiting order separates them.
            var copy = pick(records)
            if chance(50) { copy.name = copy.name == nil ? "" : copy.name; copy.sync = copy.sync == nil ? "" : copy.sync }
            records.append(copy)
        }
        records.shuffle(using: &random)
        var result = Scenario()
        let storedShare = pick([0, 30, 50, 80])
        for r in records {
            if chance(storedShare) { result.stored.append(r) } else { result.backup.append(r) }
            if chance(15) { // The same record on both sides, later edited.
                var other = r; other.status = pick(["linked", "dismissed"]); other.version = pick([nil, 1, 4])
                result.stored.append(r); result.backup.append(other)
            }
        }
        result.backup.shuffle(using: &random)
        return result
    }
}

@main
struct BackupInboxChecks {
    typealias Restore = @MainActor (BackupFile, ModelContext) throws -> Void
    @MainActor static var count = 0
    @MainActor static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("FAILED: \(message)")
            exit(1)
        }
        count += 1
    }

    @MainActor static let shipped: Restore = { try DataBackupService.restoreLegacy($0, context: $1, validate: false, save: false) }
    @MainActor static func copy(exhaustive: Bool, fault: String = "") -> Restore {
        { file, context in
            (InboxRestoreCopy.exhaustive, InboxRestoreCopy.fault) = (exhaustive, fault)
            try InboxRestoreCopy.restoreLegacy(file, context: context, validate: false, save: false)
        }
    }

    @MainActor static func main() throws {
        let seed = UInt64(CommandLine.arguments[1])!, cases = Int(CommandLine.arguments[2])!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("backup-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(
            CoachPersistence.recoveredConfigurationName, schema: schema, url: directory.appendingPathComponent("checks.store"), cloudKitDatabase: .none)])
        let setup = ModelContext(container)
        let workouts = (0..<2).map { _ in WorkoutSession(date: .now) }
        let runs = (0..<2).map { _ in RunningSession(distance: 5, duration: 1800) }
        for (workout, run) in zip(workouts, runs) { // One ID each, so a link resolves in either inbox.
            run.id = workout.id
            setup.insert(workout); setup.insert(run)
        }
        try setup.save()

        checkEveryFieldIsCompared(schema)
        try checkChains(container)
        try checkComparisonCount(container)

        var maker = ScenarioMaker(random: SeededGenerator(state: seed), sessions: workouts.map(\.id))
        var unnoticed = ["id", "healthUUID", "versionLedger", "syncIdentifier", "externalUUID", "order", "stale", "cardioRule", "watchRule"]
        var merged = 0, inserted = 0, noticedAt: [String: Int] = [:]
        for number in 1...cases {
            let scenario = maker.scenario()
            try withStored(scenario, container) { file in
                let expected = try outcome(shipped, file, container)
                let reference = try outcome(copy(exhaustive: true), file, container)
                check(expected == reference, difference(number, scenario, reference, expected))
                #if AGAINST_EARLIER
                let earlier = try outcome({ try EarlierInboxRestore.restoreLegacy($0, context: $1, validate: false, save: false) }, file, container)
                check(expected == earlier, difference(number, scenario, earlier, expected))
                #endif
                merged += expected.contains { $0.hasPrefix("deleted") } ? 1 : 0
                inserted += expected.contains { $0.contains("| new |") } ? 1 : 0
                for fault in unnoticed {
                    // A rule fault changes both sides; only the lookup is missing its key.
                    let correct = fault.hasSuffix("Rule") ? try outcome(copy(exhaustive: true, fault: fault), file, container) : reference
                    if try outcome(copy(exhaustive: false, fault: fault), file, container) != correct {
                        noticedAt[fault] = number
                        unnoticed.removeAll { $0 == fault }
                    }
                }
            }
        }
        check(unnoticed.isEmpty, "these faults went unnoticed: \(unnoticed)")
        check(merged > cases / 4 && inserted > cases / 4, "the cases must merge and add rows: \(merged), \(inserted)")
        print("cases=\(cases) deletedRows=\(merged) addedRows=\(inserted) faultsNoticedAtCase=\(noticedAt.sorted { $0.value < $1.value }.map { "\($0.key):\($0.value)" })")
        print("Backup inbox: \(count) checks passed")
    }

    // MARK: Running one restore

    static func file(_ records: [Record]) -> BackupFile {
        BackupFile(exportedAt: .distantPast, exerciseDefinitions: [], workoutSessions: [], exerciseLogs: [], runningSessions: [],
                   weightEntries: [], healthWorkoutInboxItems: records.map(\.watchDTO), cardioWorkoutInboxItems: records.map(\.cardioDTO))
    }

    @MainActor static func withStored(_ scenario: Scenario, _ container: ModelContainer, _ body: (BackupFile) throws -> Void) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let rows: [any PersistentModel] = scenario.stored.map(\.watchRow) + scenario.stored.map(\.cardioRow)
        rows.forEach { context.insert($0) }
        try context.save()
        InboxFetchOrder.ranks = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.persistentModelID, $0) })
        try body(file(scenario.backup))
        try context.fetch(FetchDescriptor<HealthWorkoutInboxItem>()).forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<CardioWorkoutInboxItem>()).forEach { context.delete($0) }
        try context.save()
    }

    /// Every remaining row with every field, and every stored row that was deleted. Nothing is saved, so each restore starts from the same store.
    @MainActor static func outcome(_ restore: Restore, _ file: BackupFile, _ container: ModelContainer) throws -> [String] {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        try restore(file, context)
        func line(_ model: any PersistentModel, _ fields: [(String, Any?)]) -> String {
            let identity = InboxFetchOrder.ranks[model.persistentModelID].map { "stored \($0)" } ?? "new"
            return "\(type(of: model)) | \(identity) | " + fields.map { "\($0.0)=\(String(reflecting: $0.1))" }.joined(separator: " ")
        }
        return (try context.fetch(FetchDescriptor<HealthWorkoutInboxItem>()).map { line($0, fields($0)) }
            + context.fetch(FetchDescriptor<CardioWorkoutInboxItem>()).map { line($0, fields($0)) }
            + context.deletedModelsArray.compactMap { InboxFetchOrder.ranks[$0.persistentModelID] }.map { "deleted \($0)" }).sorted()
    }

    static func fields(_ row: HealthWorkoutInboxItem) -> [(String, Any?)] {
        [("id", row.id), ("healthWorkoutUUID", row.healthWorkoutUUID), ("startDate", row.startDate), ("endDate", row.endDate),
         ("activityType", row.activityType), ("duration", row.duration), ("calories", row.calories), ("avgHeartRate", row.avgHeartRate),
         ("sourceName", row.sourceName), ("sourceBundleIdentifier", row.sourceBundleIdentifier),
         ("healthSyncIdentifier", row.healthSyncIdentifier), ("healthSyncVersion", row.healthSyncVersion),
         ("healthExternalUUID", row.healthExternalUUID), ("alternateHealthWorkoutUUIDsRaw", row.alternateHealthWorkoutUUIDsRaw),
         ("healthDeletionObservedAt", row.healthDeletionObservedAt), ("statusRaw", row.statusRaw),
         ("linkedWorkoutSessionID", row.linkedWorkoutSessionID), ("createdAt", row.createdAt)]
    }

    static func fields(_ row: CardioWorkoutInboxItem) -> [(String, Any?)] {
        [("id", row.id), ("healthWorkoutUUID", row.healthWorkoutUUID), ("alternateHealthWorkoutUUIDsRaw", row.alternateHealthWorkoutUUIDsRaw),
         ("startDate", row.startDate), ("endDate", row.endDate), ("activityType", row.activityType), ("distanceMeters", row.distanceMeters),
         ("duration", row.duration), ("calories", row.calories), ("avgHeartRate", row.avgHeartRate), ("maxHeartRate", row.maxHeartRate),
         ("minHeartRate", row.minHeartRate), ("sourceName", row.sourceName), ("sourceBundleIdentifier", row.sourceBundleIdentifier),
         ("healthSyncIdentifier", row.healthSyncIdentifier), ("healthSyncVersion", row.healthSyncVersion),
         ("healthExternalUUID", row.healthExternalUUID),
         ("healthSyncVersionsByStableIdentityRaw", row.healthSyncVersionsByStableIdentityRaw),
         ("metricSourceHealthWorkoutUUID", row.metricSourceHealthWorkoutUUID), ("metricSourceName", row.metricSourceName),
         ("metricSourceBundleIdentifier", row.metricSourceBundleIdentifier), ("healthDeletionObservedAt", row.healthDeletionObservedAt),
         ("statusRaw", row.statusRaw), ("linkedRunningSessionID", row.linkedRunningSessionID),
         ("suggestedRunningSessionID", row.suggestedRunningSessionID), ("createdAt", row.createdAt),
         ("healthDetailsLastAttemptAt", row.healthDetailsLastAttemptAt), ("healthDistanceLastAttemptAt", row.healthDistanceLastAttemptAt)]
    }

    static func difference(_ number: Int, _ scenario: Scenario, _ expected: [String], _ actual: [String]) -> String {
        "case \(number) restored different rows\nstored: \(scenario.stored)\nbackup: \(scenario.backup)\n"
            + "only without the lookup:\n\(Set(expected).subtracting(actual).sorted().joined(separator: "\n"))\n"
            + "only with the lookup:\n\(Set(actual).subtracting(expected).sorted().joined(separator: "\n"))"
    }

    // MARK: Fixed cases

    @MainActor static func checkEveryFieldIsCompared(_ schema: Schema) {
        let blank = Record()
        for (name, names) in [("HealthWorkoutInboxItem", fields(blank.watchRow).map(\.0)), ("CardioWorkoutInboxItem", fields(blank.cardioRow).map(\.0))] {
            let stored = schema.entities.first { $0.name == name }!.properties.map(\.name)
            check(Set(stored) == Set(names), "\(name) fields changed: \(Set(stored).symmetricDifference(names))")
        }
    }

    /// A shares an identifier only with B, and B only with C, so all three are one workout wherever each is kept.
    @MainActor static func checkChains(_ container: ModelContainer) throws {
        let a = Record(uuid: "one", created: 1), b = Record(uuid: "two", alternates: "one\nthree", created: 2), c = Record(uuid: "three", created: 3)
        let links = [a, b, c]
        for placement in 0..<8 { // One bit per record: stored or in the backup.
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                let scenario = Scenario(stored: order.filter { placement & (1 << $0) != 0 }.map { links[$0] },
                                        backup: order.filter { placement & (1 << $0) == 0 }.map { links[$0] })
                guard !scenario.backup.isEmpty else { continue }
                try withStored(scenario, container) { file in
                    let rows = try outcome(shipped, file, container)
                    check(rows == (try outcome(copy(exhaustive: true), file, container)), "chain \(placement) \(order) differs without the lookup")
                    let kept = rows.filter { !$0.hasPrefix("deleted") }
                    check(kept.count == 2, "chain \(placement) \(order) left \(kept.count) rows, not one per inbox:\n\(kept.joined(separator: "\n"))")
                    let keptStored = kept.filter { !$0.contains("| new |") }.count
                    check(rows.count - kept.count + keptStored == scenario.stored.count * 2, "chain \(placement) \(order) lost track of a stored row")
                }
            }
        }
    }

    /// Comparisons must grow with the number of items, not with items times rows.
    @MainActor static func checkComparisonCount(_ container: ModelContainer) throws {
        for (label, stored) in [("the same rows", true), ("an empty inbox", false)] {
            var records: [Record] = []
            for i in 0..<400 {
                records.append(Record(uuid: "workout-\(i)", start: Double(i) * 86_400, name: "Apple Watch", bundle: "com.apple.health", sync: "sync-\(i)"))
            }
            try withStored(Scenario(stored: stored ? records : [], backup: records), container) { file in
                InboxRestoreCopy.comparisons = 0
                let rows = try outcome(copy(exhaustive: false), file, container)
                check(rows.count == 800, "restoring onto \(label) kept \(rows.count) rows")
                check(InboxRestoreCopy.comparisons <= 4 * records.count,
                      "restoring 400 items per inbox onto \(label) took \(InboxRestoreCopy.comparisons) comparisons")
                print("comparisons onto \(label): \(InboxRestoreCopy.comparisons) for 400 items per inbox")
            }
        }
    }
}
