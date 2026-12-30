import Foundation
import SQLite3
import SwiftData

// Compares the app's exercise merge with the one it replaced, on one phone and on two phones that sync.
// The runner copies the app's function into AppMerge, so this always tests the shipped code.

/// Stands in for the main context so a check can make chosen reads or the save fail.
@MainActor final class CheckedContext {
    struct Failure: Error {}
    let real: ModelContext
    var setReadsFail = false, firstSetReadFails = false, definitionReadsFail = false, saveFails = false
    var setReads = 0, readsAfterChanges = 0, setsSaved = 0

    init(_ real: ModelContext) { self.real = real; real.autosaveEnabled = false }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
        if T.self == ExerciseDefinition.self && definitionReadsFail { throw Failure() }
        if T.self == ExerciseLog.self {
            setReads += 1
            if real.hasChanges { readsAfterChanges += 1 }
            if setReadsFail || (firstSetReadFails && setReads == 1) { throw Failure() }
        }
        return try real.fetch(descriptor)
    }
    func fetchCount<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> Int { try real.fetchCount(descriptor) }
    func delete<T: PersistentModel>(_ model: T) { real.delete(model) }
}

@MainActor struct CheckedStore { let mainContext: CheckedContext }

@MainActor enum PersistenceSave {
    static func commit(_ context: CheckedContext, action: String) -> Bool {
        if context.saveFails { return false }
        context.setsSaved += context.real.changedModelsArray.filter { $0 is ExerciseLog }.count
        do { try context.real.save(); return true } catch { return false }
    }
}

/// The merge before this change, frozen for comparison. Not used by the app.
@MainActor struct OldMerge {
    let container: CheckedStore

    func deduplicateExerciseDefinitions() -> Int {
        let context = container.mainContext
        guard let defs = try? context.fetch(FetchDescriptor<ExerciseDefinition>()) else { return 0 }
        func normalize(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            t = t.replacingOccurrences(of: "\u{2019}", with: "'")
            t = t.replacingOccurrences(of: "\u{2018}", with: "'")
            t = t.replacingOccurrences(of: "\u{2013}", with: "-")
            t = t.replacingOccurrences(of: "\u{2014}", with: "-")
            t = t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }.reduce("") { $0 + String($1) }
            while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
            return t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var groups: [String: [ExerciseDefinition]] = [:]
        for d in defs { groups[normalize(d.name), default: []].append(d) }
        var removedCount = 0
        var changed = false
        for (_, items) in groups where items.count > 1 {
            let builtIn = items.first(where: { !$0.isUserDefined })
            let keeper = builtIn ?? items.first!
            let toDelete = items.filter { $0.id != keeper.id }
            if toDelete.isEmpty { continue }
            for dup in toDelete {
                let dupId = dup.id
                if let logs = try? context.fetch(FetchDescriptor<ExerciseLog>(predicate: #Predicate { $0.exerciseDefinition?.id == dupId })) {
                    for log in logs {
                        log.exerciseDefinition = keeper
                        if (log.exerciseName ?? "").lowercased() == dup.name.lowercased() { log.exerciseName = keeper.name }
                    }
                }
                context.delete(dup)
                removedCount += 1
                changed = true
            }
        }
        if changed { _ = PersistenceSave.commit(context, action: "save changes") }
        return removedCount
    }
}

/// What the app's upkeep around the merge needs. Each phone brings its own.
final class Marker {
    var value: String?
    func string(forKey: String) -> String? { value }
    func set(_ value: String, forKey: String) { self.value = value }
}
enum Upkeep {
    enum UserDefaults { @MainActor static var standard = Marker() }
    enum ExerciseLibrary {
        @MainActor static var missing: (Set<String>) -> [ExerciseDefinition] = { _ in [] }
        @MainActor static func populateInitialExercises(context: CheckedContext) {
            missing(Set((try! context.real.fetch(FetchDescriptor<ExerciseDefinition>())).map(\.name))).forEach(context.real.insert)
            try! context.real.save()
        }
    }
}
protocol OtherUpkeep {}
extension OtherUpkeep {
    func ensureDefaultExercisesPresent() {}
    func unifySynonymousExerciseDefinitions() {}
}
extension OldMerge: OtherUpkeep {}
extension AppMerge: OtherUpkeep {}

enum Rule: String, CaseIterable {
    case old = "main", new = "fix"
    @MainActor func merge(_ context: CheckedContext) -> Int {
        let store = CheckedStore(mainContext: context)
        return self == .old ? OldMerge(container: store).deduplicateExerciseDefinitions() : AppMerge(container: store).deduplicateExerciseDefinitions()
    }
    @MainActor func upkeep(_ context: CheckedContext) {
        let store = CheckedStore(mainContext: context)
        if self == .old { OldMerge(container: store).reconcileExerciseLibraryIfNeeded() } else { AppMerge(container: store).reconcileExerciseLibraryIfNeeded() }
    }
}

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// The version and variant bits stay free, which SwiftData does not mind.
    mutating func uuid() -> UUID {
        let a = next(), b = next()
        return withUnsafeBytes(of: (a, b)) { UUID(uuid: $0.load(as: uuid_t.self)) }
    }
}

var passed = 0
struct CheckFailure: Error, CustomStringConvertible { let description: String }
func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    guard condition else { throw CheckFailure(description: "FAILED: \(message())") }
    passed += 1
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exercise-merge-\(UUID())")
func makeStore(_ name: String, onDisk: Bool = true) throws -> ModelContainer {
    let schema = Schema(PersistenceController.legacyModelTypes)
    guard onDisk else { return try ModelContainer(for: schema, configurations: [ModelConfiguration(name, schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]) }
    return try ModelContainer(for: schema, configurations: [ModelConfiguration(
        name, schema: schema, url: folder.appendingPathComponent("\(name).store"), cloudKitDatabase: .none)])
}
func empty(_ store: ModelContainer) throws {
    let context = ModelContext(store)
    for row in try context.fetch(FetchDescriptor<ExerciseLog>()) { context.delete(row) }
    for row in try context.fetch(FetchDescriptor<ExerciseDefinition>()) { context.delete(row) }
    try context.save()
}

// MARK: One phone

struct Copy { var id: UUID, name: String, custom: Bool, sets: Int, snapshot: String? }

/// Every row and column the last saves changed, from the history iCloud uploads from. Sets are named by copy and number.
func changes(_ store: ModelContainer, after last: Int) throws -> (last: Int, rows: [String]) {
    var database: OpaquePointer?, statement: OpaquePointer?, rows: [String] = [], newest = last
    defer { sqlite3_finalize(statement); sqlite3_close(database) }
    let query = """
        select c.Z_PK, c.ZENTITY, c.ZCHANGETYPE, hex(c.ZCOLUMNS), l.ZREPS, l.ZWEIGHT from ACHANGE c join Z_PRIMARYKEY p on p.Z_ENT = c.ZENTITY
        left join ZEXERCISELOG l on p.Z_NAME = 'ExerciseLog' and l.Z_PK = c.ZENTITYPK where c.Z_PK > \(last)
        """
    guard sqlite3_open_v2(store.configurations.first!.url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { throw CheckFailure(description: String(cString: sqlite3_errmsg(database))) }
    while sqlite3_step(statement) == SQLITE_ROW {
        newest = max(newest, Int(sqlite3_column_int64(statement, 0)))
        rows.append((1..<6).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "-" }.joined(separator: "|"))
    }
    return (newest, rows.sorted())
}

@MainActor final class OnePhone {
    struct Result: Equatable { var removed: Int, exercises: [String], sets: [String], unlinked: Int, changed: [String] }
    let stores: [Rule: ModelContainer]
    var last: [Rule: Int] = [:]
    init() throws { stores = try [.old: makeStore("one-main"), .new: makeStore("one-fix")] }

    /// Same rows in the same order for either rule. Rows from `unsaved` on are still unsaved when the merge runs.
    func run(_ rule: Rule, _ copies: [Copy], unsaved: Int = .max, set up: (CheckedContext) throws -> Void = { _ in }) throws -> (Result, CheckedContext) {
        let store = stores[rule]!
        try empty(store)
        let context = CheckedContext(ModelContext(store))
        for (index, copy) in copies.enumerated() {
            if index == unsaved { try context.real.save() }
            let exercise = ExerciseDefinition(id: copy.id, name: copy.name, muscleGroup: "Chest", isUserDefined: copy.custom)
            context.real.insert(exercise)
            // One save per copy, so the fetch order is the order here.
            if index < unsaved { try context.real.save() }
            for number in 0..<copy.sets {
                let set = ExerciseLog(reps: index, weight: Double(number), setNumber: number + 1, exerciseName: copy.snapshot, notes: "copy \(index)")
                context.real.insert(set)
                set.exerciseDefinition = exercise
            }
        }
        if unsaved == .max {
            try context.real.save()
        } else if let edited = try context.real.fetch(FetchDescriptor<ExerciseLog>()).min(by: { ($0.reps, $0.weight) < ($1.reps, $1.weight) }) {
            edited.isCompleted = true
        }
        try up(context)
        last[rule] = try changes(store, after: last[rule] ?? 0).last
        let removed = rule.merge(context), saved = try changes(store, after: last[rule]!)
        // Read what reached the disk, not what the merge's own context believes.
        let after = ModelContext(store)
        let exercises = try after.fetch(FetchDescriptor<ExerciseDefinition>()), sets = try after.fetch(FetchDescriptor<ExerciseLog>())
        return (Result(removed: removed,
                       exercises: exercises.map { "\($0.id)|\($0.name)|\($0.muscleGroup)|\($0.isUserDefined)" }.sorted(),
                       sets: sets.map { "\($0.reps)|\($0.weight)|\($0.setNumber)|\($0.isCompleted)|\($0.notes ?? "-")|\($0.exerciseName ?? "no name")|\($0.exerciseDefinition?.id.uuidString ?? "no exercise")" }.sorted(),
                       unlinked: sets.filter { $0.exerciseDefinition == nil }.count, changed: saved.rows), context)
    }

    /// The same copy kept, the same values saved, and the same rows and columns changed. With unsaved changes,
    /// exercises are fetched in no fixed order, so there main's own choice of copy varies, and with it the capitals
    /// of the names stored on that copy's sets. Only the rest is compared.
    @discardableResult
    func same(_ name: String, _ copies: [Copy], unsaved: Int = .max, set up: (CheckedContext) throws -> Void = { _ in }) throws -> (Result, CheckedContext) {
        var (old, _) = try run(.old, copies, unsaved: unsaved, set: up)
        var (new, context) = try run(.new, copies, unsaved: unsaved, set: up)
        if unsaved != .max {
            func anyCopy(_ result: inout Result) {
                result.exercises = result.exercises.map { String($0.dropFirst(36)) }.sorted()
                result.sets = result.sets.map { ($0.hasSuffix("no exercise") ? $0 : String($0.dropLast(36))).lowercased() }
                result.changed = []
            }
            anyCopy(&old); anyCopy(&new)
        }
        try check(old == new, "\(name)\n main \(old)\n fix  \(new)\n from \(copies)")
        // Reading a set after changing others is what made main slow.
        if unsaved == .max && Set(copies.map(\.id)).count == copies.count && !context.setReadsFail {
            try check(context.readsAfterChanges == 0, "\(name): \(context.readsAfterChanges) reads after a change")
        }
        return (new, context)
    }
}

@MainActor func checkOnePhone() throws {
    let phone = try OnePhone()
    var random = Random(state: 1)
    let low = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, high = UUID(uuidString: "F0000000-0000-4000-8000-000000000001")!
    func copy(_ sets: Int, custom: Bool = false, id: UUID? = nil, name: String = "Bench Press", snapshot: String? = "Bench Press") -> Copy {
        Copy(id: id ?? random.uuid(), name: name, custom: custom, sets: sets, snapshot: snapshot)
    }

    var (new, context) = try phone.same("new phone", [copy(0), copy(6)])
    try check(context.setsSaved == 6 && new.unlinked == 0 && new.changed.count >= 7, "the comparison sees the moved sets \(new)")
    try phone.same("old phone", [copy(6), copy(0)])
    try phone.same("three copies", [copy(2), copy(5), copy(3)])
    for sets in [0, 3] { for ids in [[low, high], [high, low]] { try phone.same("tie", [copy(sets, id: ids[0]), copy(sets, id: ids[1])]) } }
    try phone.same("custom and two built-ins", [copy(9, custom: true), copy(1), copy(2)])
    try phone.same("custom and one built-in", [copy(9, custom: true), copy(0)])
    try phone.same("all custom", [copy(1, custom: true), copy(9, custom: true)])
    (new, context) = try phone.same("nothing to merge", [copy(4), copy(2, name: "Squats", snapshot: "Squats")])
    try check(context.setReads == 0 && new.changed.isEmpty, "nothing to merge reads and changes no sets")
    try phone.same("no name snapshot", [copy(0), copy(4, snapshot: nil), copy(2, snapshot: "My own name")])
    try phone.same("another spelling", [copy(1, name: "Push-Ups", snapshot: "push-ups"), copy(3, name: "Push Ups", snapshot: "push ups")])

    // Restored rows can share an ID, within a name or across names.
    for extra in [[], [copy(5)], [copy(0), copy(2, custom: true)]] {
        for shared in [[copy(1, id: low), copy(4, id: low)], [copy(0, id: low), copy(4, custom: true, id: low)]] {
            try phone.same("shared IDs", shared + extra)
            try phone.same("shared IDs last", extra + shared)
        }
    }
    (new, _) = try phone.same("shared IDs on two duplicates", [copy(1), copy(2, id: low), copy(3, id: low)])
    try check(new.unlinked == 0 && new.removed == 2, "sets stay linked \(new)")
    // Which name merges first is random, so main's own result varies here. No set may lose its exercise either way.
    for rule in Rule.allCases {
        for ids in [[low, high], [high, low], [low, low]] {
            for _ in 0..<4 {
                (new, _) = try phone.run(rule, [copy(1), copy(2, id: ids[0]), copy(1, id: low, name: "Squats"), copy(3, id: ids[1], name: "Squats")])
                try check(new.unlinked == 0 && new.sets.count == 7, "\(rule.rawValue), IDs shared across names \(new)")
            }
        }
    }

    // Two names that swap IDs pass their sets on, so main always leaves both sets on one exercise, whichever merges first.
    for rule in Rule.allCases {
        (new, _) = try phone.run(rule, [copy(0, id: low), copy(1, id: high), copy(0, id: high, name: "Squats"), copy(1, id: low, name: "Squats")])
        try check(new.unlinked == 0 && Set(new.sets.map { $0.suffix(36) }).count == 1, "\(rule.rawValue), swapped IDs \(new)")
    }

    // Sets another context moved or added after this one read the exercise's sets, as an iCloud import can.
    for reads in [false, true] {
        try phone.same("changed by another context", [copy(1), copy(4), copy(2, name: "Squats", snapshot: "Squats")]) { context in
            if reads { for exercise in try context.real.fetch(FetchDescriptor<ExerciseDefinition>()) { _ = exercise.logs?.map(\.reps) } }
            let other = ModelContext(context.real.container), exercises = try other.fetch(FetchDescriptor<ExerciseDefinition>())
            let sets = try other.fetch(FetchDescriptor<ExerciseLog>()).filter { $0.reps == 1 }.sorted { $0.weight < $1.weight }
            sets[0].exerciseDefinition = exercises.first { $0.name == "Squats" }
            sets[1].exerciseDefinition = exercises.first { $0.id == sets[2].exerciseDefinition?.id }
            let added = ExerciseLog(reps: 1, weight: 50, exerciseName: "Bench Press")
            other.insert(added)
            added.exerciseDefinition = sets[2].exerciseDefinition
            try other.save()
        }
    }

    let copies = [copy(0), copy(6)]
    try phone.same("failed exercise read", copies) { $0.definitionReadsFail = true }
    // Main deletes a copy even when its sets cannot be read, which unlinks them. This version leaves it for next time.
    for rule in Rule.allCases {
        let (result, _) = try phone.run(rule, copies) { $0.setReadsFail = true }
        try check(rule == .old ? result.unlinked == 6 && result.removed == 1 : result.unlinked == 0 && result.removed == 0 && result.changed.isEmpty,
                  "failed set read, \(rule.rawValue): \(result)")
    }
    (new, _) = try phone.run(.new, copies + [copy(2)]) { $0.firstSetReadFails = true }
    try check(new.removed == 1 && new.unlinked == 0 && new.exercises.count == 2, "one failed set read holds back only that copy \(new)")
    for rule in Rule.allCases {
        let (result, context) = try phone.run(rule, copies) { $0.saveFails = true }
        try check(result.removed == 1 && result.exercises.count == 2 && result.unlinked == 0 && context.real.hasChanges, "\(rule.rawValue) leaves the disk alone when the save fails")
    }
    for unsaved in 0...3 { try phone.same("unsaved from \(unsaved)", [copy(1), copy(3), copy(2)], unsaved: unsaved) }

    for round in 0..<150 {
        var random = Random(state: UInt64(round) + 100), copies: [Copy] = []
        for name in ["Bench Press", "Squats", "Dips"] {
            var last = random.uuid()
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                if Int.random(in: 0..<8, using: &random) > 0 { last = random.uuid() }
                copies.append(Copy(id: last, name: name, custom: Int.random(in: 0..<3, using: &random) == 0, sets: Int.random(in: 0...3, using: &random),
                                   snapshot: [name, name.lowercased(), nil, "Renamed"].randomElement(using: &random)!))
            }
        }
        copies.shuffle(using: &random)
        // Unsaved exercises are fetched in no fixed order, so with shared IDs even main's own result varies from run to run.
        let shared = Set(copies.map(\.id)).count < copies.count
        let unsaved = !shared && Bool.random(using: &random) ? Int.random(in: 0...copies.count, using: &random) : .max
        try phone.same("random \(round)", copies, unsaved: unsaved)
    }
}

// MARK: Two phones

/// Each record's newest state, as a CloudKit fetch returns it. `nil` means deleted. A set names its exercise by ID,
/// even one that was deleted or has not arrived, as synced to-one links do.
@MainActor final class Cloud {
    struct Exercise: Equatable { var name: String }
    struct Set: Equatable { var exercise: UUID?, name: String? }
    var exercises: [UUID: Exercise?] = [:], sets: [UUID: Set] = [:]
}

@MainActor final class Phone {
    let store: ModelContainer, rule: Rule, cloud: Cloud
    var known = (exercises: [UUID: Cloud.Exercise](), sets: [UUID: Cloud.Set]()), waiting: [UUID: UUID] = [:]
    var setsSaved = 0
    let marker = Marker()
    init(_ store: ModelContainer, _ rule: Rule, _ cloud: Cloud) { self.store = store; self.rule = rule; self.cloud = cloud }
    func add(_ id: UUID, _ name: String, sets: [UUID]) throws {
        let context = ModelContext(store), exercise = ExerciseDefinition(id: id, name: name, muscleGroup: "Chest")
        context.insert(exercise)
        try context.save()
        for id in sets {
            let set = ExerciseLog(id: id, exerciseName: name)
            context.insert(set)
            set.exerciseDefinition = exercise
        }
        try context.save()
    }
    func rows() throws -> (exercises: [UUID: Cloud.Exercise], sets: [UUID: Cloud.Set]) {
        let context = ModelContext(store)
        return (Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ExerciseDefinition>()).map { ($0.id, .init(name: $0.name)) }),
                Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ExerciseLog>()).map { ($0.id, .init(exercise: $0.exerciseDefinition?.id, name: $0.exerciseName)) }))
    }
    /// Uploads only what this phone changed itself.
    func upload() throws {
        let now = try rows()
        for (id, exercise) in now.exercises where known.exercises[id] != exercise && cloud.exercises[id] != .some(nil) { cloud.exercises[id] = .some(exercise) }
        for id in known.exercises.keys where now.exercises[id] == nil { cloud.exercises[id] = .some(nil) }
        for (id, set) in now.sets where known.sets[id] != set { cloud.sets[id] = set }
        known = now
    }
    /// Writes through a second context, as the iCloud import does. Changes not uploaded yet win over older ones from iCloud.
    func download(exercises arrived: (UUID) -> Bool = { _ in true }, sets arrivedSets: (UUID) -> Bool = { _ in true }) throws {
        let context = ModelContext(store), mine = try rows()
        var exercises = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ExerciseDefinition>()).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ExerciseLog>()).map { ($0.id, $0) })
        var names = Swift.Set<String>()
        // Arrival order decides which copy is found first, so it is part of the input: smallest ID first.
        for (id, exercise) in cloud.exercises.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where arrived(id) {
            if let exercise {
                guard exercises[id] == nil, known.exercises[id] == nil else { continue }
                // Rows saved together have no fixed order.
                if !names.insert(exercise.name).inserted { try context.save(); names = [exercise.name] }
                let row = ExerciseDefinition(id: id, name: exercise.name, muscleGroup: "Chest")
                context.insert(row)
                exercises[id] = row
                known.exercises[id] = exercise
                for (set, target) in waiting where target == id { sets[set]?.exerciseDefinition = row; known.sets[set]?.exercise = id; waiting[set] = nil }
            } else {
                if let row = exercises.removeValue(forKey: id) { context.delete(row) }
                known.exercises[id] = nil
                for (set, state) in known.sets where state.exercise == id { known.sets[set]!.exercise = nil }
            }
        }
        for (id, set) in cloud.sets where arrivedSets(id) && known.sets[id] == mine.sets[id] {
            if waiting[id] != nil && waiting[id] == set.exercise { continue }
            let row = sets[id] ?? ExerciseLog(id: id)
            if sets[id] == nil { context.insert(row) }
            let target = set.exercise.flatMap { exercises[$0] }
            if row.exerciseDefinition?.id != target?.id { row.exerciseDefinition = target }
            if row.exerciseName != set.name { row.exerciseName = set.name }
            waiting[id] = target == nil ? set.exercise : nil
            known.sets[id] = .init(exercise: target?.id, name: set.name)
        }
        try context.save()
    }
    /// The app's launch upkeep, which adds missing built-ins and then merges.
    func maintain(reseeding names: [String], _ random: inout Random) throws {
        let context = CheckedContext(ModelContext(store))
        var fresh = random
        Upkeep.UserDefaults.standard = marker
        Upkeep.ExerciseLibrary.missing = { present in
            names.filter { !present.contains($0) }.map { ExerciseDefinition(id: fresh.uuid(), name: $0, muscleGroup: "Chest") }
        }
        rule.upkeep(context)
        random = fresh
        setsSaved += context.setsSaved
    }
}

/// One copy of an exercise before the phones merge. A shared one is already on both phones and in iCloud.
struct Start: CustomStringConvertible {
    enum Place: String, CaseIterable { case shared, first, second }
    var place: Place, sets: Int
    var description: String { "\(place.rawValue) \(sets)" }
}

/// Per exercise name: sets with no exercise on either phone, and whether every copy that was there at first is gone from both.
struct Outcome: Equatable {
    var lost: [String: Int] = [:], deleted: Set<String> = [], rewritten = 0, settled = false
    var ends: [[UUID: Cloud.Set]] = [], exercises: [Set<UUID>] = []
}

@MainActor final class TwoPhones {
    typealias Rules = (first: Rule, second: Rule)
    static let pairings: [(name: String, rules: Rules)] = [("main + main", (.old, .old)), ("this + this", (.new, .new)), ("main + this", (.old, .new)), ("this + main", (.new, .old))]
    let stores: [ModelContainer]
    var worse: [String] = [], different: [String] = [], totals: [String: [String: [Int]]] = [:], rows: [String] = []
    init() throws { stores = try [makeStore("two-first", onDisk: false), makeStore("two-second", onDisk: false)] }

    /// `play` moves the phones about. Afterwards they exchange everything until neither has anything left to say.
    func run(_ rules: Rules, _ library: [(name: String, copies: [Start])], smallIDsFirst: Bool, reseed: Bool, secondUploadsFirst: Bool, seed: UInt64,
             _ play: (_ phones: [Phone], _ all: [UUID], _ log: (Phone, String) throws -> Void, _ maintain: (Phone) throws -> Void) throws -> Void) throws -> Outcome {
        for store in stores { try empty(store) }
        let cloud = Cloud(), phones = [Phone(stores[0], rules.first, cloud), Phone(stores[1], rules.second, cloud)]
        var random = Random(state: seed), outcome = Outcome(), nameOfSet: [UUID: String] = [:], originals: [String: Set<UUID>] = [:], all: [UUID] = []
        var own: [(phone: Int, id: UUID, name: String, sets: [UUID])] = []
        for (name, copies) in library {
            let ids = copies.map { _ in random.uuid() }.sorted { ($0.uuidString < $1.uuidString) == smallIDsFirst }
            for (id, copy) in zip(ids, copies) {
                let sets = (0..<copy.sets).map { _ in random.uuid() }
                all += [id] + sets
                originals[name, default: []].insert(id)
                for set in sets { nameOfSet[set] = name }
                if copy.place == .shared { try phones[0].add(id, name, sets: sets) } else { own.append((copy.place == .first ? 0 : 1, id, name, sets)) }
            }
        }
        try phones[0].upload(); try phones[1].download()
        for copy in own { try phones[copy.phone].add(copy.id, copy.name, sets: copy.sets) }
        for phone in phones { try phone.upload() }

        let names = reseed ? library.map(\.name) : []
        func maintain(_ phone: Phone) throws { try phone.maintain(reseeding: names, &random) }
        func log(_ phone: Phone, _ name: String) throws {
            let context = ModelContext(phone.store)
            guard let exercise = try context.fetch(FetchDescriptor<ExerciseDefinition>()).first(where: { $0.name == name }) else { return }
            let set = ExerciseLog(id: random.uuid(), exerciseName: name)
            context.insert(set)
            set.exerciseDefinition = exercise
            try context.save()
            nameOfSet[set.id] = name
        }
        try play(phones, all, log, maintain)

        let order = secondUploadsFirst ? [phones[1], phones[0]] : phones
        for phone in order { try phone.upload() }
        for _ in 0..<6 where !outcome.settled {
            let before = (cloud.exercises, cloud.sets)
            for phone in order { try phone.download(); try maintain(phone) }
            for phone in order { try phone.upload() }
            outcome.settled = before.0 == cloud.exercises && before.1 == cloud.sets
        }
        let ends = try phones.map { try $0.rows() }
        for end in ends { try check(Set(end.sets.keys) == Set(nameOfSet.keys), "no set is deleted") }
        for (id, name) in nameOfSet where ends.contains(where: { $0.sets[id]!.exercise == nil }) { outcome.lost[name, default: 0] += 1 }
        outcome.deleted = Set(originals.filter { name, ids in ends.allSatisfy { ids.isDisjoint(with: $0.exercises.keys) } }.keys)
        outcome.rewritten = phones[0].setsSaved + phones[1].setsSaved
        outcome.ends = ends.map(\.sets)
        outcome.exercises = ends.map { Set($0.exercises.keys) }
        return outcome
    }

    /// Plays the same input with each pairing. No exercise may end up worse than with main on both phones.
    func compare(_ row: String, _ scene: String, _ names: [String], _ result: (Rules) throws -> Outcome) throws {
        let main = try result((.old, .old))
        if totals[row] == nil { rows.append(row) }
        for (pairing, rules) in Self.pairings {
            let outcome = pairing == "main + main" ? main : try result(rules)
            for name in names {
                let sets = (main.lost[name] ?? 0, outcome.lost[name] ?? 0)
                if sets.1 > sets.0 { worse.append("\(pairing), \(row), \(scene), \(name): \(sets.0) -> \(sets.1) sets lost their exercise") }
                if outcome.deleted.contains(name) && !main.deleted.contains(name) { worse.append("\(pairing), \(row), \(scene), \(name): deleted on both phones") }
            }
            if outcome != main { different.append("\(pairing), \(row), \(scene)") }
            totals[row, default: [:]][pairing, default: [0, 0, 0]] = zip(totals[row]?[pairing] ?? [0, 0, 0], [outcome.lost.values.reduce(0, +), outcome.deleted.count, outcome.rewritten]).map(+)
        }
    }

    enum Arrival: String, CaseIterable { case complete, exercisesFirst = "exercises-first", setsFirst = "sets-first", halves }

    func checkArrivals(_ arrival: Arrival) throws {
        func s(_ sets: Int) -> Start { .init(place: .shared, sets: sets) }
        func a(_ sets: Int) -> Start { .init(place: .first, sets: sets) }
        func b(_ sets: Int) -> Start { .init(place: .second, sets: sets) }
        let library: [(name: String, copies: [Start])] = [
            ("shared, fewer sets", [s(1), b(2)]), ("shared, more sets", [s(3), b(1)]), ("shared, equal sets", [s(2), b(2)]),
            ("shared, no sets", [s(0), b(2)]), ("shared, no sets at all", [s(0), b(0)]), ("shared, first phone's copy", [s(1), a(2)]),
            ("shared, a copy each", [s(1), a(2), b(3)]), ("shared, an unused copy each", [s(2), a(0), b(0)]), ("two shared", [s(1), s(2)]),
            ("own, new second phone", [a(4), b(0)]), ("own, new first phone", [a(0), b(4)]), ("own, unused", [a(0), b(0)]),
            ("own, equal", [a(2), b(2)]), ("own, uneven", [a(1), b(3)]), ("only on one phone", [b(2)])]
        enum Turn: String, CaseIterable { case together = "together", first = "first phone first", second = "second phone first" }
        for turn in Turn.allCases {
            for secondUploadsFirst in [false, true] { for smallIDsFirst in [true, false] { for reseed in [false, true] {
                let scene = "\(turn.rawValue), \(secondUploadsFirst ? "second" : "first") uploads first, \(smallIDsFirst ? "small" : "large") IDs first\(reseed ? ", reseeding" : "")"
                try compare(arrival.rawValue, scene, library.map(\.name)) { rules in
                    try run(rules, library, smallIDsFirst: smallIDsFirst, reseed: reseed, secondUploadsFirst: secondUploadsFirst, seed: 7) { phones, all, _, maintain in
                        let half = Set(all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
                        @MainActor func start(_ phone: Phone) throws {
                            switch arrival {
                            case .complete: try phone.download()
                            case .exercisesFirst: try phone.download(sets: { _ in false })
                            case .setsFirst: try phone.download(exercises: { _ in false })
                            case .halves: try phone.download(exercises: half.contains, sets: half.contains)
                            }
                            try maintain(phone)
                        }
                        switch turn {
                        case .together: for phone in phones { try start(phone) }
                        case .first: try start(phones[0]); try phones[0].upload(); try start(phones[1])
                        case .second: try start(phones[1]); try phones[1].upload(); try start(phones[0])
                        }
                    }
                }
            }}}
        }
    }

    /// Mixed copies, and phones that download some, merge, log sets and upload in any order.
    func checkRandom(_ range: Range<Int>) throws {
        for round in range {
            var random = Random(state: UInt64(round) + 5_000)
            let library = ["Bench Press", "Squats", "Dips"].map { name in
                (name: name, copies: (0..<Int.random(in: 1...4, using: &random)).map { _ in Start(place: .allCases.randomElement(using: &random)!, sets: Int.random(in: 0...3, using: &random)) })
            }
            let small = Bool.random(using: &random), reseed = Bool.random(using: &random), second = Bool.random(using: &random), script = random
            try compare("random mixes", "round \(round) \(library.map { "\($0.name) \($0.copies)" })", library.map(\.name)) { rules in
                var random = script
                return try run(rules, library, smallIDsFirst: small, reseed: reseed, secondUploadsFirst: second, seed: UInt64(round)) { phones, _, log, maintain in
                    for _ in 0..<Int.random(in: 4...14, using: &random) {
                        let phone = phones.randomElement(using: &random)!, salt = random.next(), name = library.randomElement(using: &random)!.name
                        let exercises = Int.random(in: 0...3, using: &random), sets = Int.random(in: 0...3, using: &random)
                        func arrives(_ id: UUID, _ share: Int) -> Bool { var own = Random(state: salt ^ UInt64(id.uuid.0) ^ UInt64(id.uuid.1) << 8); return own.next() % 3 < share }
                        switch Int.random(in: 0..<7, using: &random) {
                        case 0...2: try phone.download(exercises: { arrives($0, exercises) }, sets: { arrives($0, sets) }); try maintain(phone)
                        case 3: try maintain(phone)
                        case 4: try log(phone, name)
                        default: try phone.upload()
                        }
                    }
                }
            }
        }
    }

    func finish() throws {
        print("Sets that lost their exercise / exercises deleted on both phones / sets rewritten")
        for row in rows {
            print("  \(row): " + Self.pairings.map { "\($0.name) \(totals[row]![$0.name]!.map(String.init).joined(separator: "/"))" }.joined(separator: ", "))
        }
        try check(worse.isEmpty, "\(worse.count) results worse than main on both phones, such as\n" + worse.prefix(12).joined(separator: "\n"))
        // The app now makes main's choice, so the phones must also end up with the same rows.
        try check(different.isEmpty, "\(different.count) results differ from main on both phones, such as\n" + different.prefix(12).joined(separator: "\n"))
        passed += rows.count
    }
}

@main struct Checks {
    @MainActor static func main() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // The parts share nothing, so the runner starts them side by side.
            let part = CommandLine.arguments.dropFirst().first ?? ""
            if part == "one-phone" { try checkOnePhone() } else {
                let phones = try TwoPhones()
                switch part {
                case "random": try phones.checkRandom(0..<150)
                default:
                    guard let arrival = TwoPhones.Arrival(rawValue: part) else { throw CheckFailure(description: "unknown part \(part)") }
                    try phones.checkArrivals(arrival)
                }
                try phones.finish()
            }
            print("Exercise merge: \(passed) checks passed")
        } catch { print(error); exit(1) }
    }
}
