import Foundation
import SwiftData

// Compares the app's exercise merge with the one it replaced, on one phone and on two phones that sync.
// The runner copies the app's functions into AppMerge, so this always tests the shipped code.

/// Stands in for the main context so a check can make chosen reads or the save fail.
@MainActor final class CheckedContext {
    struct Failure: Error {}
    let real: ModelContext
    var failingCounts: ClosedRange<Int>?, setReadsFail = false, definitionReadsFail = false, saveFails = false
    var counts = 0, setsSaved = 0

    init(_ real: ModelContext) { self.real = real; real.autosaveEnabled = false }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
        if (T.self == ExerciseLog.self && setReadsFail) || (T.self == ExerciseDefinition.self && definitionReadsFail) { throw Failure() }
        return try real.fetch(descriptor)
    }
    func fetchCount<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> Int {
        counts += 1
        if failingCounts?.contains(counts) == true { throw Failure() }
        return try real.fetchCount(descriptor)
    }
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

/// What the app's upkeep needs besides the merge. Each phone brings its own.
extension AppMerge {
    final class Marker {
        var value: String?
        func string(forKey: String) -> String? { value }
        func set(_ value: String, forKey: String) { self.value = value }
    }
    enum UserDefaults { @MainActor static var standard = Marker() }
    enum ExerciseLibrary {
        @MainActor static var runs = 0, missing: (Swift.Set<String>) -> [ExerciseDefinition] = { _ in [] }
        @MainActor static func populateInitialExercises(context: CheckedContext) {
            runs += 1
            missing(Swift.Set((try! context.real.fetch(FetchDescriptor<ExerciseDefinition>())).map(\.name))).forEach(context.real.insert)
        }
    }
    func ensureDefaultExercisesPresent() {}
    func unifySynonymousExerciseDefinitions() {}
}

enum Rule: String, CaseIterable {
    case old = "main", new = "fix"
    @MainActor func merge(_ context: CheckedContext) -> Int {
        let store = CheckedStore(mainContext: context)
        return self == .old ? OldMerge(container: store).deduplicateExerciseDefinitions() : AppMerge(container: store).deduplicateExerciseDefinitions()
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
func makeStore(_ name: String) throws -> ModelContainer {
    let schema = Schema(PersistenceController.legacyModelTypes)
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

@MainActor final class OnePhone {
    struct Result: Equatable { var removed: Int, exercises: [String], sets: [String], kept: Set<UUID>, unlinked: Int }
    let stores: [Rule: ModelContainer]
    init() throws { stores = try [.old: makeStore("one-main"), .new: makeStore("one-fix")] }

    /// Same rows in the same order for either rule. Rows from `unsaved` on are still unsaved when the merge runs.
    func run(_ rule: Rule, _ copies: [Copy], unsaved: Int = .max, set up: (CheckedContext) -> Void = { _ in }) throws -> (Result, CheckedContext) {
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
        up(context)
        let removed = rule.merge(context)
        // Read what reached the disk, not what the merge's own context believes.
        let after = ModelContext(store)
        let exercises = try after.fetch(FetchDescriptor<ExerciseDefinition>()), sets = try after.fetch(FetchDescriptor<ExerciseLog>())
        return (Result(removed: removed,
                       exercises: exercises.map { "\($0.name)|\($0.muscleGroup)|\($0.isUserDefined)" }.sorted(),
                       sets: sets.map { "\($0.reps)|\($0.weight)|\($0.setNumber)|\($0.isCompleted)|\($0.notes ?? "-")|\($0.exerciseName ?? "no name")|\($0.exerciseDefinition.map { "\($0.name) \($0.isUserDefined)" } ?? "no exercise")" }.sorted(),
                       kept: Set(exercises.map(\.id)), unlinked: sets.filter { $0.exerciseDefinition == nil }.count), context)
    }

    /// Everything but which of two interchangeable copies stayed must match. A set already on the kept copy is not
    /// rewritten, so its stored name may keep different capitals. The app ignores case when it matches names.
    @discardableResult
    func same(_ name: String, _ copies: [Copy], unsaved: Int = .max, exact: Bool = false, set up: (CheckedContext) -> Void = { _ in }) throws -> (old: Result, new: Result, context: CheckedContext) {
        var (old, _) = try run(.old, copies, unsaved: unsaved, set: up)
        let (new, context) = try run(.new, copies, unsaved: unsaved, set: up)
        let result = (old: old, new: new, context: context)
        if !exact { old.kept = new.kept; old.sets = old.sets.map { $0.lowercased() } }
        var comparable = new
        if !exact { comparable.sets = new.sets.map { $0.lowercased() } }
        try check(old == comparable, "\(name)\n main \(old)\n fix  \(new)\n from \(copies)")
        return result
    }
}

@MainActor func checkOnePhone() throws {
    let phone = try OnePhone()
    var random = Random(state: 1)
    let low = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, high = UUID(uuidString: "F0000000-0000-4000-8000-000000000001")!
    func copy(_ sets: Int, custom: Bool = false, id: UUID? = nil, name: String = "Bench Press", snapshot: String? = "Bench Press") -> Copy {
        Copy(id: id ?? random.uuid(), name: name, custom: custom, sets: sets, snapshot: snapshot)
    }

    var copies = [copy(0), copy(6)]
    var (_, new, context) = try phone.same("new phone", copies)
    try check(new.kept == [copies[1].id] && context.setsSaved == 0, "a new phone keeps the used copy and rewrites no sets, not \(context.setsSaved)")
    copies = [copy(6), copy(0)]
    (_, new, context) = try phone.same("old phone", copies)
    try check(new.kept == [copies[0].id] && context.setsSaved == 0, "an old phone keeps its own used copy")
    copies = [copy(2), copy(5), copy(3)]
    (_, new, context) = try phone.same("three copies", copies)
    try check(new.kept == [copies[1].id] && context.setsSaved == 5, "three copies keep the most used")
    for sets in [0, 3] {
        for ids in [[low, high], [high, low]] {
            (_, new, _) = try phone.same("tie", [copy(sets, id: ids[0]), copy(sets, id: ids[1])])
            try check(new.kept == [low], "a tie at \(sets) sets keeps the smallest ID in either order")
        }
    }
    copies = [copy(9, custom: true), copy(1), copy(2)]
    (_, new, _) = try phone.same("custom and two built-ins", copies)
    try check(new.kept == [copies[2].id], "a built-in beats a custom copy with more sets")
    (_, _, context) = try phone.same("custom and one built-in", [copy(9, custom: true), copy(0)], exact: true)
    try check(context.counts == 0, "one built-in needs no counts")
    (_, _, context) = try phone.same("all custom", [copy(1, custom: true), copy(9, custom: true)], exact: true)
    try check(context.counts == 0, "custom copies need no counts")
    (_, _, context) = try phone.same("nothing to merge", [copy(4), copy(2, name: "Squats", snapshot: "Squats")], exact: true)
    try check(context.counts == 0 && context.setsSaved == 0, "nothing to merge needs no counts")
    try phone.same("no name snapshot", [copy(0), copy(4, snapshot: nil), copy(2, snapshot: "My own name")])
    // The kept copy's spelling is the one its sets already show.
    copies = [copy(1, name: "Push-Ups", snapshot: "push-ups"), copy(3, name: "Push Ups", snapshot: "Push Ups")]
    (new, _) = try phone.run(.new, copies)
    try check(new.exercises == ["Push Ups|Chest|false"] && new.unlinked == 0 && new.sets.allSatisfy { $0.contains("|Push Ups|Push Ups false") },
              "a relinked set takes the kept copy's spelling \(new)")

    // Restored rows that share an ID keep exactly the old behaviour.
    for extra in [[], [copy(5)], [copy(0), copy(2, custom: true)]] {
        for shared in [[copy(1, id: low), copy(4, id: low)], [copy(0, id: low), copy(4, custom: true, id: low)]] {
            try phone.same("shared IDs", shared + extra, exact: true)
            try phone.same("shared IDs last", extra + shared, exact: true)
        }
    }

    // A count that cannot be read must not pass for zero. These winners would change if it did.
    for (failing, copies) in [(1, [copy(6, id: low), copy(2, id: high)]), (2, [copy(0, id: high), copy(6, id: low)])] {
        (_, _, context) = try phone.same("count \(failing) failed", copies, exact: true) { $0.failingCounts = failing...failing }
        try check(context.counts == failing, "the count did fail")
    }
    copies = [copy(0), copy(6)]
    try phone.same("failed exercise read", copies, exact: true) { $0.definitionReadsFail = true }
    // Main deletes a copy even when its sets cannot be read. Keeping the used copy leaves those sets alone.
    for rule in Rule.allCases {
        let (result, _) = try phone.run(rule, copies) { $0.setReadsFail = true }
        try check(result.unlinked == (rule == .old ? 6 : 0), "failed set read, \(rule.rawValue): \(result.unlinked) sets lost their exercise")
    }
    for rule in Rule.allCases {
        let (result, context) = try phone.run(rule, copies) { $0.saveFails = true }
        try check(result.removed == 1 && result.exercises.count == 2 && result.unlinked == 0 && context.real.hasChanges, "\(rule.rawValue) leaves the disk alone when the save fails")
    }
    for unsaved in 0...2 { try phone.same("unsaved from \(unsaved)", [copy(1), copy(3), copy(2)], unsaved: unsaved) }

    for round in 0..<rounds {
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
        // With every count failing, the result must be main's to the letter.
        let countsFail = unsaved == .max && Int.random(in: 0..<3, using: &random) == 0
        try phone.same("random \(round)", copies, unsaved: unsaved, exact: countsFail) { $0.failingCounts = countsFail ? 1...99 : nil }
    }
}

// MARK: Waiting for the download

@MainActor func checkWaiting() throws {
    let store = try makeStore("waiting"), used = UUID(), new = UUID()
    let seed = ModelContext(store)
    for id in [new, used] { seed.insert(ExerciseDefinition(id: id, name: "Dips", muscleGroup: "Chest")); try seed.save() }
    var status = CloudHistorySyncState(), time = Date(timeIntervalSince1970: 0)
    func download(_ finished: Bool, _ succeeded: Bool = true, store: String = "history", kind: CloudHistorySyncState.Event.Kind = .download) {
        time += 1
        status.receive(.init(storeIdentifier: store, kind: kind, completedAt: finished ? time : nil, succeeded: finished && succeeded))
    }
    func upkeep(force: Bool = false) throws -> Int {
        let context = CheckedContext(ModelContext(store))
        AppMerge(container: CheckedStore(mainContext: context), cloudHistoryStatus: status).reconcileExerciseLibraryIfNeeded(force: force)
        return try ModelContext(store).fetchCount(FetchDescriptor<ExerciseDefinition>())
    }
    AppMerge.UserDefaults.standard = .init(); AppMerge.ExerciseLibrary.missing = { _ in [] }; AppMerge.ExerciseLibrary.runs = 0
    status.openStore(identifier: "history", cloudBacked: true, repairPending: false)
    status.noteVerifiedHistory(at: time)
    try check(try upkeep() == 2, "a launch does not merge before a download, even with a saved verification")
    download(false)
    try check(try upkeep() == 2 && AppMerge.ExerciseLibrary.runs == 1, "waiting repeats no work while exercises are unchanged")
    download(true, store: "another"); download(true, kind: .setup); download(true, kind: .upload); download(true, false)
    try check(try upkeep() == 2, "another store, setup, an upload or a failed download does not end the wait")

    // The sets of the used copy arrive, then the download finishes.
    let context = ModelContext(store)
    let set = ExerciseLog(exerciseName: "Dips")
    context.insert(set)
    set.exerciseDefinition = try context.fetch(FetchDescriptor<ExerciseDefinition>()).first { $0.id == used }
    try context.save()
    try check(try upkeep() == 2, "sets arriving does not end the wait")
    download(true)
    try check(try upkeep() == 1, "a finished download ends the wait with nothing else changed")
    let left = ModelContext(store)
    try check(try left.fetch(FetchDescriptor<ExerciseDefinition>()).map(\.id) == [used]
              && left.fetch(FetchDescriptor<ExerciseLog>()).first?.exerciseDefinition?.id == used, "the used copy stays linked")
    let runs = AppMerge.ExerciseLibrary.runs
    download(false); _ = try upkeep(); download(true); _ = try upkeep()
    status.openStore(identifier: "history", cloudBacked: true, repairPending: false); _ = try upkeep()
    try check(AppMerge.ExerciseLibrary.runs == runs, "later downloads and launches repeat no work")

    func duplicate() throws { seed.insert(ExerciseDefinition(name: "Dips", muscleGroup: "Chest")); try seed.save() }
    try duplicate(); download(true)
    status.openStore(identifier: "history", cloudBacked: true, repairPending: false)
    try check(try upkeep() == 2, "opening the store again waits again")
    download(true); download(false)
    try check(try upkeep() == 2, "a running download holds the merge after an earlier one finished")
    try check(try upkeep(force: true) == 1, "restoring a backup still merges at once")
    for (name, identifier, cloud) in [("local history", "history", false), ("a store with no identity", nil, true)] as [(String, String?, Bool)] {
        try duplicate(); status.openStore(identifier: identifier, cloudBacked: cloud, repairPending: false)
        try check(try upkeep() == 1, "\(name) never waits")
    }
    try duplicate(); status = CloudHistorySyncState()
    try check(try upkeep() == 1, "a store without iCloud never waits")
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
    var setsSaved = 0, status = CloudHistorySyncState(), events = 0.0
    let marker = AppMerge.Marker()
    init(_ store: ModelContainer, _ rule: Rule, _ cloud: Cloud) { self.store = store; self.rule = rule; self.cloud = cloud; launch() }
    func launch() { status.openStore(identifier: "history", cloudBacked: true, repairPending: false) }
    func downloading(finished: Bool) {
        events += 1
        status.receive(.init(storeIdentifier: "history", kind: .download, completedAt: finished ? Date(timeIntervalSince1970: events) : nil, succeeded: finished))
    }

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
        for (id, exercise) in cloud.exercises where arrived(id) {
            if let exercise {
                guard exercises[id] == nil, known.exercises[id] == nil else { continue }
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
    /// The app adds missing built-ins before it merges.
    func maintain(reseeding names: [String], _ random: inout Random) throws {
        let context = CheckedContext(ModelContext(store))
        if rule == .old {
            let present = Swift.Set(try rows().exercises.values.map(\.name))
            for name in names where !present.contains(name) { try add(random.uuid(), name, sets: []) }
            _ = rule.merge(context)
        } else {
            var fresh = random
            AppMerge.UserDefaults.standard = marker
            AppMerge.ExerciseLibrary.missing = { present in
                names.filter { !present.contains($0) }.map { ExerciseDefinition(id: fresh.uuid(), name: $0, muscleGroup: "Chest") }
            }
            AppMerge(container: CheckedStore(mainContext: context), cloudHistoryStatus: status).reconcileExerciseLibraryIfNeeded()
            random = fresh
        }
        setsSaved += context.setsSaved
    }
}

struct Outcome { var lost: [String: Int] = [:], vanished: Swift.Set<String> = [], rewritten = 0, settled = false }

@MainActor func checkTwoPhones() throws {
    let stores = try (makeStore("two-old"), makeStore("two-new"))
    // Sets per exercise on the old phone, then on the new one before iCloud delivers.
    let library = [("used", 4, 0), ("unused", 0, 0), ("used on both", 3, 1), ("tie", 2, 2), ("mostly new", 1, 3), ("only new", 0, 2)]
    enum Arrival: String, CaseIterable { case complete = "everything at once", exercisesFirst = "exercises first", setsFirst = "sets first", halves = "half of each" }
    // Two downloads means the first one finished without the rest, because the other phone had not uploaded it yet.
    enum Delivery: String, CaseIterable { case one = "one download", two = "two downloads" }
    enum Order: String, CaseIterable { case newFirst = "new phone first", oldFirst = "old phone first", togetherNew = "both, new uploads first", togetherOld = "both, old uploads first" }

    func play(_ rules: (old: Rule, new: Rule), _ arrival: Arrival, _ delivery: Delivery, _ order: Order, oldIDSmaller: Bool, reseed: Bool) throws -> Outcome {
        try empty(stores.0); try empty(stores.1)
        let cloud = Cloud(), old = Phone(stores.0, rules.old, cloud), new = Phone(stores.1, rules.new, cloud)
        var random = Random(state: 7), outcome = Outcome(), firstHalf = Swift.Set<UUID>(), exerciseOfSet: [UUID: String] = [:]
        let names = library.map(\.0)
        for (index, (name, oldSets, newSets)) in library.enumerated() {
            let ids = [random.uuid(), random.uuid()].sorted { ($0.uuidString < $1.uuidString) == oldIDSmaller }
            let sets = (0..<(oldSets + newSets)).map { _ in random.uuid() }
            try old.add(ids[0], name, sets: Array(sets.prefix(oldSets)))
            try new.add(ids[1], name, sets: Array(sets.suffix(newSets)))
            for id in sets { exerciseOfSet[id] = name }
            if index % 2 == 0 { firstHalf.formUnion(ids) }
            firstHalf.formUnion(sets.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
        }
        try old.upload(); try new.upload()
        func maintain(_ phone: Phone) throws { try phone.maintain(reseeding: reseed ? names : [], &random) }
        func firstPart(_ phone: Phone) throws {
            phone.downloading(finished: false)
            switch arrival {
            case .complete: try phone.download()
            case .exercisesFirst: try phone.download(sets: { _ in false })
            case .setsFirst: try phone.download(exercises: { _ in false })
            case .halves: try phone.download(exercises: firstHalf.contains, sets: firstHalf.contains)
            }
            if delivery == .two || arrival == .complete { phone.downloading(finished: true) }
            try maintain(phone)
            // The app may also be closed and opened again in the middle.
            if delivery == .one { phone.launch(); try maintain(phone) }
        }
        func rest(_ phone: Phone) throws {
            phone.downloading(finished: false)
            try phone.download()
            phone.downloading(finished: true)
            try maintain(phone)
        }
        switch order {
        case .newFirst: try firstPart(new); try new.upload(); try rest(new); try new.upload(); try rest(old); try old.upload()
        case .oldFirst: try firstPart(old); try old.upload(); try rest(old); try old.upload(); try rest(new); try new.upload()
        case .togetherNew, .togetherOld:
            try firstPart(new); try firstPart(old)
            for phone in order == .togetherNew ? [new, old] : [old, new] { try phone.upload() }
        }
        // Exchange until neither phone has anything left to say. Phones that acted together keep doing so.
        let together = order == .togetherNew || order == .togetherOld
        for _ in 0..<6 where !outcome.settled {
            let before = (cloud.exercises, cloud.sets)
            for phone in [new, old] { try rest(phone); if !together { try phone.upload() } }
            if together { for phone in order == .togetherNew ? [new, old] : [old, new] { try phone.upload() } }
            outcome.settled = before.0 == cloud.exercises && before.1 == cloud.sets
        }
        let ends = try (old.rows(), new.rows())
        try check(ends.0.sets.count == exerciseOfSet.count && ends.1.sets.count == exerciseOfSet.count, "no set is deleted")
        if outcome.settled {
            try check(ends.0.exercises == ends.1.exercises && ends.0.exercises.count == Swift.Set(ends.0.exercises.values.map(\.name)).count, "settled phones agree, one copy per name")
        }
        for (id, name) in exerciseOfSet where ends.0.sets[id]!.exercise == nil || ends.1.sets[id]!.exercise == nil { outcome.lost[name, default: 0] += 1 }
        outcome.vanished = Swift.Set(names).subtracting(ends.0.exercises.values.map(\.name)).subtracting(ends.1.exercises.values.map(\.name))
        outcome.rewritten = old.setsSaved + new.setsSaved
        return outcome
    }

    var worse: [String] = [], main: [String: Outcome] = [:]
    for (label, rules) in [("both phones on this version", (old: Rule.new, new: Rule.new)),
                           ("only the new phone on this version", (.old, .new)), ("only the old phone on this version", (.new, .old))] {
        print("\n\(label): sets that lost their exercise / exercises deleted everywhere / sets rewritten, main -> fix")
        for (delivery, arrival) in Delivery.allCases.flatMap({ delivery in Arrival.allCases.map { (delivery, $0) } }) where delivery == .one || arrival != .complete {
            for order in Order.allCases {
                var totals = (old: [0, 0, 0], new: [0, 0, 0]), loops = (old: 0, new: 0)
                for oldIDSmaller in [true, false] {
                    let scene = "\(delivery.rawValue), \(arrival.rawValue), \(order.rawValue), old phone's IDs \(oldIDSmaller ? "smaller" : "larger")"
                    func result(_ rules: (old: Rule, new: Rule), reseed: Bool) throws -> Outcome {
                        try play(rules, arrival, delivery, order, oldIDSmaller: oldIDSmaller, reseed: reseed)
                    }
                    func mainResult(reseed: Bool) throws -> Outcome {
                        let key = scene + String(reseed)
                        if main[key] == nil { main[key] = try result((.old, .old), reseed: reseed) }
                        return main[key]!
                    }
                    let old = try mainResult(reseed: false), new = try result(rules, reseed: false)
                    for (name, _, _) in library {
                        let lost = (old.lost[name] ?? 0, new.lost[name] ?? 0)
                        if lost.1 > lost.0 { worse.append("\(label), \(scene), \(name): \(lost.0) -> \(lost.1) sets lost their exercise") }
                        if new.vanished.contains(name) && !old.vanished.contains(name) { worse.append("\(label), \(scene), \(name): deleted everywhere") }
                    }
                    for (index, pair) in [(old.lost.values.reduce(0, +), new.lost.values.reduce(0, +)), (old.vanished.count, new.vanished.count), (old.rewritten, new.rewritten)].enumerated() {
                        totals.old[index] += pair.0; totals.new[index] += pair.1
                    }
                    if !(try mainResult(reseed: true)).settled { loops.old += 1 }
                    if !(try result(rules, reseed: true)).settled { loops.new += 1 }
                }
                func text(_ values: [Int]) -> String { values.map(String.init).joined(separator: "/") }
                print("  \(delivery.rawValue), \(arrival.rawValue), \(order.rawValue): \(text(totals.old)) -> \(text(totals.new))"
                      + (loops == (0, 0) ? "" : ", still deleting and adding after 6 rounds in \(loops.old) -> \(loops.new) of 2"))
                if rules.old == .new && rules.new == .new {
                    try check(loops.new == 0, "two updated phones settle: \(arrival.rawValue), \(order.rawValue)")
                    if delivery == .one || arrival == .setsFirst {
                        try check(totals.new[0] == 0 && totals.new[1] == 0, "nothing is lost: \(delivery.rawValue), \(arrival.rawValue), \(order.rawValue)")
                    }
                }
            }
        }
    }
    try check(worse.isEmpty, "worse than main:\n" + worse.joined(separator: "\n"))
}

let rounds = 150

@main struct Checks {
    @MainActor static func main() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try checkOnePhone()
            try checkWaiting()
            try checkTwoPhones()
            print("\nExercise merge: \(passed) checks passed")
        } catch { print(error); exit(1) }
    }
}
