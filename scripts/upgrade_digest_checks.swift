// Recovery journals saved on people's phones hold the digests checked here.
// Compares the app's digests with a frozen copy of the original code, with
// fixed values, and with journals at every point the upgrade can stop.
import CryptoKit
import Foundation
import SQLite3
import SwiftData

/// The original 2.5 digest code, kept only to compare against. Do not update it.
enum Original {
    struct Failure: Error { let text: String }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func quote(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func table(_ db: OpaquePointer, _ table: String, columns: [String]?, entityNames: [Int64: String]? = nil) throws -> (columns: [String], digest: String) {
        let fields = columns.map { $0.map(quote).joined(separator: ",") } ?? "*"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT \(fields) FROM \(quote(table))", -1, &statement, nil) == SQLITE_OK, let query = statement else {
            throw Failure(text: "A persisted table or field could not be verified")
        }
        defer { sqlite3_finalize(query) }
        let names = (0..<sqlite3_column_count(query)).map { String(cString: sqlite3_column_name(query, $0)) }
        var rows: [String] = []
        while true {
            let step = sqlite3_step(query)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Failure(text: "A persisted row could not be verified") }
            var bytes = Data()
            for index in 0..<sqlite3_column_count(query) {
                let type = sqlite3_column_type(query, index)
                if names[Int(index)] == "Z_ENT", let entityNames {
                    guard type == SQLITE_INTEGER, let meaning = entityNames[sqlite3_column_int64(query, index)] else {
                        throw Failure(text: "A persisted row has an unknown entity identity.")
                    }
                    let value = Data(meaning.utf8)
                    bytes.append(Data("entity:\(value.count):".utf8)); bytes.append(value)
                    continue
                }
                bytes.append(Data("\(type):".utf8))
                let value: Data
                switch type {
                case SQLITE_NULL: value = Data()
                case SQLITE_INTEGER: value = Data(String(sqlite3_column_int64(query, index)).utf8)
                case SQLITE_FLOAT: value = Data(String(sqlite3_column_double(query, index).bitPattern).utf8)
                default:
                    let count = Int(sqlite3_column_bytes(query, index))
                    if count > 0, let pointer = sqlite3_column_blob(query, index) { value = Data(bytes: pointer, count: count) }
                    else { value = Data() }
                }
                bytes.append(Data("\(value.count):".utf8)); bytes.append(value)
            }
            rows.append(hash(bytes))
        }
        return (names, hash(Data((names.joined(separator: "|") + ":" + rows.sorted().joined()).utf8)))
    }

    /// Database digest, asset digest and record digest of a whole store.
    static func checkpoint(_ url: URL) throws -> (identity: String, records: String) {
        try CoachLocalOwnership.withReadableSource(url) { db in
            var entities: [Int64: String] = [:]
            for row in rows(db, "SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") { entities[Int64(row[0])!] = row[1] }
            let bookkeeping: Set = ["Z_METADATA", "Z_PRIMARYKEY", "Z_MODELCACHE", "ACHANGE", "ATRANSACTION", "ATRANSACTIONSTRING"]
            var all = "", records = ""
            for row in rows(db, "SELECT name, sql FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name") {
                let name = row[0], schema = row[1]
                all += "\(name.utf8.count):\(name)\(schema.utf8.count):\(schema)\(try table(db, name, columns: nil).digest)"
                guard !bookkeeping.contains(name), !name.hasPrefix("ANSCK") else { continue }
                records += "\(name.utf8.count):\(name)\(try table(db, name, columns: nil, entityNames: entities).digest)"
            }
            return (hash(Data(all.utf8)) + ":" + (try assets(url)), hash(Data(records.utf8)))
        }
    }

    static func assets(_ store: URL) throws -> String {
        let support = store.deletingLastPathComponent().appendingPathComponent(".\(store.deletingPathExtension().lastPathComponent)_SUPPORT").resolvingSymlinksInPath()
        let files = (FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
        return hash(Data(try files.map { file in
            String(file.resolvingSymlinksInPath().path.dropFirst(support.path.count)) + ":" + hash(try Data(contentsOf: file))
        }.sorted().joined(separator: "\n").utf8))
    }

    static func rows(_ db: OpaquePointer, _ sql: String) -> [[String]] {
        var query: OpaquePointer?, result: [[String]] = []
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { fatalError(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(query) }
        while sqlite3_step(query) == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(query)).map { sqlite3_column_text(query, $0).map { String(cString: $0) } ?? "" })
        }
        return result
    }
}

extension PersistenceController {
    enum CloudKitMode { case automatic, none }
    static var coachSchema: Schema { Schema(legacyModelTypes + CoachPersistence.modelTypes) }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

enum Cell { case null, integer(Int64), real(Double), text([UInt8]), blob([UInt8]) }

@main struct UpgradeDigestChecks {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        guard value else { print("FAILED: " + message); exit(1) }
        checks += 1
    }
    static func run(_ db: OpaquePointer, _ sql: String) {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { fatalError(sql + ": " + String(cString: sqlite3_errmsg(db))) }
    }
    static func open(_ path: String = ":memory:") -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else { fatalError("open") }
        return db
    }
    static func insert(_ db: OpaquePointer, _ table: String, _ row: [Cell]) {
        var statement: OpaquePointer?
        let marks = row.map { _ in "?" }.joined(separator: ",")
        guard sqlite3_prepare_v2(db, "INSERT INTO \(Original.quote(table)) VALUES (\(marks))", -1, &statement, nil) == SQLITE_OK else { fatalError(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, cell) in row.enumerated() {
            let index = Int32(offset + 1)
            switch cell {
            case .null: sqlite3_bind_null(statement, index)
            case .integer(let value): sqlite3_bind_int64(statement, index, value)
            case .real(let value): sqlite3_bind_double(statement, index, value)
            case .text(let bytes): (bytes + [0]).withUnsafeBufferPointer { p in _ = p.withMemoryRebound(to: CChar.self) { sqlite3_bind_text(statement, index, $0.baseAddress, Int32(bytes.count), copy) } }
            case .blob(let bytes): if bytes.isEmpty { sqlite3_bind_zeroblob(statement, index, 0) } else { sqlite3_bind_blob(statement, index, bytes, Int32(bytes.count), copy) }
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { fatalError(String(cString: sqlite3_errmsg(db))) }
    }

    /// Same columns and digest, or the same kind of failure.
    static func compare(_ db: OpaquePointer, _ table: String, columns: [String]? = nil, entityNames: [Int64: String]? = nil, _ label: String) {
        let old = Result { try Original.table(db, table, columns: columns, entityNames: entityNames) }
        let new = Result { try CoachLocalOwnership.tableDigest(db, table: table, columns: columns, entityNames: entityNames) }
        switch (old, new) {
        case (.success(let a), .success(let b)): check(a.columns == b.columns && a.digest == b.digest, "\(label): digest changed")
        case (.failure(let a as Original.Failure), .failure(let b)): check(b.localizedDescription.hasPrefix(a.text), "\(label): error changed to \(b.localizedDescription)")
        default: check(false, "\(label): one version failed and the other did not")
        }
    }

    static let special: [Cell] = [
        .null, .integer(0), .integer(-1), .integer(.max), .integer(.min), .integer(255),
        .real(0), .real(-0.0), .real(.infinity), .real(-.infinity), .real(.nan), .real(.leastNonzeroMagnitude), .real(1), .real(0.1),
        .text([]), .text(Array("7".utf8)), .text(Array("a\0b".utf8)), .text([0]), .text([0xff, 0xfe, 0x41]), .text([0xc3]),
        .text(Array("e\u{301} é 🏋️".utf8)), .text(Array("5:0:".utf8)), .blob([]), .blob([0]), .blob(Array("7".utf8)), .blob([0xff, 0x00, 0x0a, 0x10])
    ]

    static func randomTables() {
        for seed in 1...120 as ClosedRange<UInt64> {
            var random = Seeded(state: seed)
            let db = open(); defer { sqlite3_close(db) }
            if seed % 5 == 0 { run(db, "PRAGMA encoding='UTF-16le'") }
            let affinities = ["", "INTEGER", "FLOAT", "VARCHAR", "BLOB", "TIMESTAMP"]
            var names = (0..<Int.random(in: 1...10, using: &random)).map { "ZFIELD\($0)" }
            if seed % 3 == 0 { names[0] = "ZODD \"é|: name" }
            let hasEntity = seed % 2 == 0
            if hasEntity { names.insert("Z_ENT", at: Int.random(in: 0...names.count, using: &random)) }
            let entities: [Int64: String] = [1: "Workout", 2: "Exercise é", 3: "R"]
            run(db, "CREATE TABLE \"Z \"\"T\" (" + names.map { Original.quote($0) + " " + ($0 == "Z_ENT" ? "INTEGER" : affinities.randomElement(using: &random)!) }.joined(separator: ",") + ")")
            var previous: [Cell]?
            for _ in 0..<(seed % 10 == 0 ? 0 : Int.random(in: 1...80, using: &random)) {
                if let previous, Int.random(in: 0..<6, using: &random) == 0 { insert(db, "Z \"T", previous); continue }
                let row: [Cell] = names.map { name in
                    if name == "Z_ENT" { return .integer(Int64.random(in: 1...3, using: &random)) }
                    switch Int.random(in: 0..<8, using: &random) {
                    case 0...3: return special.randomElement(using: &random)!
                    case 4: return .integer(Int64(bitPattern: random.next()))
                    case 5: return .real(Double(bitPattern: random.next()))
                    case 6: return .text((0..<Int.random(in: 0...60, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
                    default: return .blob((0..<Int.random(in: 0...(Int.random(in: 0..<30, using: &random) == 0 ? 150_000 : 300), using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
                    }
                }
                insert(db, "Z \"T", row); previous = row
            }
            compare(db, "Z \"T", "seed \(seed)")
            compare(db, "Z \"T", entityNames: entities, "seed \(seed) named entities")
            compare(db, "Z \"T", entityNames: [1: "Workout"], "seed \(seed) unknown entity")
            let subset = names.shuffled(using: &random).prefix(Int.random(in: 1...names.count, using: &random))
            compare(db, "Z \"T", columns: Array(subset), entityNames: entities, "seed \(seed) chosen columns")
            compare(db, "Z \"T", columns: Array(subset), "seed \(seed) chosen columns, stored entities")
        }
    }

    /// Fixed values: these catch a change even if the frozen copy changes too.
    static func fixedTables() throws {
        check(CoachLocalOwnership.hash(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "SHA-256 of nothing")
        check(CoachLocalOwnership.hash(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 of abc")
        let db = open(); defer { sqlite3_close(db) }
        run(db, "CREATE TABLE ZEMPTY (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER); CREATE TABLE ZALL (Z_PK INTEGER, Z_ENT INTEGER, ZVALUE)")
        for (offset, cell) in (special + special).enumerated() { insert(db, "ZALL", [.integer(Int64(offset % special.count)), .integer(Int64(offset % 2 + 1)), cell]) }
        insert(db, "ZALL", [.integer(99), .integer(1), .blob((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })])
        check(Original.rows(db, "SELECT count(*) FROM ZALL WHERE Z_PK = 10 AND typeof(ZVALUE) = 'null'") == [["2"]], "SQLite stores NaN as NULL")
        let names: [Int64: String] = [1: "Workout", 2: "Run"]
        let actual = [
            try CoachLocalOwnership.tableDigest(db, table: "ZEMPTY", columns: nil).digest,
            try CoachLocalOwnership.tableDigest(db, table: "ZALL", columns: nil).digest,
            try CoachLocalOwnership.tableDigest(db, table: "ZALL", columns: nil, entityNames: names).digest,
            try CoachLocalOwnership.tableDigest(db, table: "ZALL", columns: ["ZVALUE", "Z_ENT"], entityNames: names).digest
        ]
        check(actual == expectedFixed, "fixed digests changed: \(actual)")
        for (table, label) in [("ZEMPTY", "no rows"), ("ZALL", "special values")] {
            compare(db, table, label); compare(db, table, entityNames: names, label)
        }
        compare(db, "ZALL", entityNames: [1: "Workout"], "an unknown entity number")
        run(db, "INSERT INTO ZALL VALUES (1, 'text', 1)"); compare(db, "ZALL", entityNames: names, "a text entity")
        run(db, "UPDATE ZALL SET Z_ENT = NULL"); compare(db, "ZALL", entityNames: names, "a missing entity")
        compare(db, "ZMISSING", "a missing table"); compare(db, "ZALL", columns: [], "no columns")
        compare(db, "ZALL", columns: ["ZNOPE"], "a missing column")
    }
    static let expectedFixed = [
        "41b0be375c459cf95d0e384b5883f937627e96ff22d4cd5e418b98ebe9098fb0",
        "d1d1ea9f5455175a9b98a54da11c1f5e9e1ab8ceb10fda1720ff8288f2684cff",
        "b858d27d998605a6c880aadd13576eb790bbeff315231d9c4b3ccde165a68b43",
        "e476dc91cde8c1ccf6085844615decc79a3600a0f8485f9858e6c173d59a0f9d"
    ]

    static func damagedTable(_ root: URL) throws {
        let url = root.appendingPathComponent("damaged.store")
        var db = open(url.path)
        run(db, "CREATE TABLE ZROWS (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZVALUE BLOB)")
        for index in 0..<200 { insert(db, "ZROWS", [.integer(Int64(index)), .integer(index == 0 ? 9 : 1), .blob([UInt8](repeating: UInt8(index), count: 400))]) }
        sqlite3_close(db)
        var bytes = try Data(contentsOf: url)
        bytes.replaceSubrange(bytes.count - 4096..<bytes.count, with: Data(repeating: 0xff, count: 4096))
        try bytes.write(to: url)
        db = open(url.path); defer { sqlite3_close(db) }
        check((try? Original.table(db, "ZROWS", columns: nil)) == nil, "the damaged table cannot be read")
        compare(db, "ZROWS", "a damaged page")
        compare(db, "ZROWS", entityNames: [1: "Workout"], "an unknown entity before a damaged page")
    }

    @MainActor static func journals(_ root: URL) throws {
        for stop in [nil, "prepared", "backingUp", "backedUp", "installed"] as [String?] {
            let label = stop ?? "uninterrupted"
            let folder = root.appendingPathComponent(label, isDirectory: true), ownership = folder.appendingPathComponent("ownership", isDirectory: true)
            try CoachLocalOwnership.prepareDirectory(folder)
            let legacy = folder.appendingPathComponent("default.store")
            func open(_ schema: Schema, _ url: URL) throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration("Checks", schema: schema, url: url, cloudKitDatabase: .none)])
            }
            try autoreleasepool {
                let container = try open(Schema(PersistenceController.legacyModelTypes), legacy), context = container.mainContext
                for index in 0..<40 {
                    let workout = WorkoutSession(notes: index % 3 == 0 ? nil : "Notes é \(index)", title: "Workout \(index)")
                    context.insert(workout)
                    let log = ExerciseLog(reps: index, weight: Double(index) * 2.5, setNumber: 1, exerciseName: "Press")
                    context.insert(log); log.workoutSession = workout
                }
                for step in [17, 29] {
                    context.insert(RunningSession(distance: 5, distanceUnit: "km", duration: 1_600, locations: Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* step &+ 5) })))
                }
                try context.save()
            }
            let original = try CoachLocalOwnership.rawCheckpoint(legacy), frozen = try Original.checkpoint(legacy)
            check(original.identity == frozen.identity && original.recordDigest == frozen.records, "\(label): app store digests changed")
            let routes = folder.appendingPathComponent(".default_SUPPORT/_EXTERNAL_DATA")
            check(try FileManager.default.contentsOfDirectory(atPath: routes.path).count == 2, "\(label): both routes are separate files")

            let selected = try CoachLocalOwnership.newStagingStore(root: ownership)
            try CoachLocalOwnership.copyStore(from: legacy, to: selected)
            try CoachLocalOwnership.copyAuxiliaryFiles(from: legacy, to: selected)
            try autoreleasepool {
                let container = try open(PersistenceController.coachSchema, selected), context = container.mainContext
                for workout in try context.fetch(FetchDescriptor<WorkoutSession>()).prefix(5) { workout.title = "Edited on 2.5" }
                context.insert(CoachNutritionLog()); context.insert(WeightEntry(weight: 77))
                try context.save()
            }
            // The 2.5 selection itself was saved with the original digests.
            let migration = CoachLocalOwnership.MigrationJournal(id: UUID(), source: legacy.standardizedFileURL.path,
                directory: selected.deletingLastPathComponent().lastPathComponent, phase: "verified", checkpoint: frozen.identity)
            try CoachLocalOwnership.writeJournal(migration, root: ownership)
            try CoachLocalOwnership.select(selected, legacy: legacy, root: ownership, journal: migration)
            check(try CoachLocalOwnership.matchesCheckpoint(frozen.identity, at: selected) == false, "\(label): edited history is told apart")
            try CoachLocalOwnership.verifyRetainedColumns(original, at: legacy)

            let journalURL = ownership.appendingPathComponent("iCloudRestoration/restoration.json")
            if let stop {
                do { _ = try CloudSyncRestoration.prepare(legacyURL: legacy, ownershipRoot: ownership, interruptAfter: stop == "backingUp" ? "prepared" : stop); check(false, "\(label): did not stop") }
                catch { check(error.localizedDescription.contains("Synthetic interruption"), "\(label): \(error.localizedDescription)") }
                var journal = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as! [String: Any]
                let stage = ownership.appendingPathComponent("iCloudRestoration/\(journal["directory"] as! String)")
                let staged = stage.appendingPathComponent("history/default.store")
                let expected = [
                    "sourceCheckpoint": try Original.checkpoint(selected).identity,
                    "coachCheckpoint": try Original.checkpoint(stage.appendingPathComponent("coach/coach.store")).identity,
                    "historyCheckpoint": try Original.checkpoint(FileManager.default.fileExists(atPath: staged.path) ? staged : legacy).identity,
                    "legacyCheckpoint": frozen.identity
                ]
                for (key, value) in expected { check(journal[key] as? String == value, "\(label): saved \(key) changed") }
                // Resume from exactly what the original code would have saved.
                journal.merge(expected) { $1 }
                if stop == "backingUp" { journal["phase"] = stop }
                try JSONSerialization.data(withJSONObject: journal).write(to: journalURL)
            }
            let coach = try CloudSyncRestoration.prepare(legacyURL: legacy, ownershipRoot: ownership)
            let finished = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as! [String: Any]
            check(finished["phase"] as? String == "complete", "\(label): the upgrade finishes")
            check(finished["historyCheckpoint"] as? String == (try Original.checkpoint(legacy).identity), "\(label): installed history matches its saved digest")
            check(finished["coachCheckpoint"] as? String == (try Original.checkpoint(coach).identity), "\(label): Coach history matches its saved digest")
        }
    }

    @MainActor static func main() throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upgrade-digest-\(UUID())", isDirectory: true)
        try CoachLocalOwnership.prepareDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        try fixedTables()
        randomTables()
        try damagedTable(root)
        try journals(root)
        print("Upgrade digests: \(checks) checks passed")
    }
}
