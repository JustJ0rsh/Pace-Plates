import Foundation
import Observation
import os

// MARK: - Models

struct WatchActiveWorkout: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var startedAt = Date()
    var sourceTemplateID: UUID?
    var notes: String?
    var sets: [WatchSetPayload] = []

    var completedSetCount: Int { sets.count(where: \.isCompleted) }

    var exerciseGroups: [WatchExerciseGroup] { WatchExerciseGroup.groups(from: sets) }
}

/// One exercise within a workout. `order` is stable for the life of the draft, so it doubles as the navigation ID.
struct WatchExerciseGroup: Identifiable, Hashable, Sendable {
    let order: Int
    let name: String
    let muscleGroup: String?
    let sets: [WatchSetPayload]

    var id: Int { order }
    var completedCount: Int { sets.count(where: \.isCompleted) }
    var isFinished: Bool { !sets.isEmpty && completedCount == sets.count }
    var latestSet: WatchSetPayload? { sets.last(where: \.isCompleted) ?? sets.first }

    static func groups(from sets: [WatchSetPayload]) -> [WatchExerciseGroup] {
        Dictionary(grouping: sets, by: \.exerciseOrder)
            .map { order, members in
                let sorted = members.sorted { $0.setNumber < $1.setNumber }
                return WatchExerciseGroup(
                    order: order,
                    name: sorted[0].exerciseName,
                    muscleGroup: sorted[0].muscleGroup,
                    sets: sorted
                )
            }
            .sorted { $0.order < $1.order }
    }
}

enum WatchWorkoutSyncStatus: Codable, Hashable, Sendable {
    case pendingSync
    case syncing
    case synced
    case failed(String)
}

struct WatchStoredWorkout: Identifiable, Codable, Hashable, Sendable {
    var payload: WatchWorkoutPayload
    var syncStatus: WatchWorkoutSyncStatus = .pendingSync
    var lastSyncAttemptAt: Date?
    var syncedAt: Date?

    var id: UUID { payload.id }
    var isSynced: Bool { syncStatus == .synced }
}

enum WatchUnits {
    private static let poundsPerKilogram = 2.20462262185

    /// Converts between lbs and kg, rounded to the nearest 0.5 so prefilled weights stay readable.
    static func convert(_ weight: Double, from source: String, to target: String) -> Double {
        guard source != target, weight.isFinite, weight > 0 else { return weight }
        let raw = target == "kg" ? weight / poundsPerKilogram : weight * poundsPerKilogram
        return (raw * 2).rounded() / 2
    }
}

// MARK: - Disk storage

struct WatchWorkoutStorage: Sendable {
    enum File: String {
        case activeWorkout = "active_workout.json"
        case completedWorkouts = "completed_workouts.json"
        case companionContext = "companion_context.json"
    }

    private static let logger = Logger(subsystem: "PacePlatesWatch", category: "storage")
    let directory: URL

    static var standard: WatchWorkoutStorage {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return WatchWorkoutStorage(directory: base.appendingPathComponent("PacePlatesWatch", isDirectory: true))
    }

    func load<T: Decodable>(_ type: T.Type, from file: File) throws -> T? {
        let url = url(for: file)
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(type, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch let error as DecodingError {
            Self.logger.error("Unreadable \(file.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            // Keep the unreadable file: the next save would otherwise overwrite workouts that may be recoverable.
            let backup = url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try FileManager.default.moveItem(at: url, to: backup)
            return nil
        }
    }

    func save<T: Encodable>(_ value: T, to file: File) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(value).write(to: url(for: file), options: .atomic)
    }

    func remove(_ file: File) throws {
        do {
            try FileManager.default.removeItem(at: url(for: file))
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    private func url(for file: File) -> URL {
        directory.appendingPathComponent(file.rawValue)
    }
}

// MARK: - Store

@MainActor
@Observable
final class WatchWorkoutStore {
    private(set) var activeWorkout: WatchActiveWorkout?
    /// Newest first.
    private(set) var completedWorkouts: [WatchStoredWorkout] = []
    private(set) var companionContext: WatchCompanionContext?
    private(set) var preferredWeightUnit = "lbs"
    private(set) var templates: [WatchTemplateSummary] = []
    private(set) var recentExercises: [WatchExerciseSummary] = []
    private(set) var catalogExercises: [WatchExerciseSummary] = []
    private(set) var storageError: String?
    private(set) var needsStorageRetry = true

    /// Called after a finished workout is safely on disk.
    @ObservationIgnored var onWorkoutFinished: ((WatchWorkoutPayload) -> Void)?

    @ObservationIgnored private let storage: WatchWorkoutStorage
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var failedWrites: Set<WatchWorkoutStorage.File> = []
    /// Last completed set per exercise from Watch history; supplies details iPhone summaries don't carry.
    @ObservationIgnored private var lastLoggedSets: [String: WatchSetPayload] = [:]

    private static let historyLimit = 50
    private static let unitOverrideKey = "watch.unitOverride"
    private static let unitOverrideBaselineKey = "watch.unitOverrideBaseline"

    init(storage: WatchWorkoutStorage = .standard, defaults: UserDefaults = .standard) {
        self.storage = storage
        self.defaults = defaults

        retryStorageIfNeeded()
    }

    func retryStorageIfNeeded() {
        guard needsStorageRetry else {
            // Retry current state, never a stale edit or a deletion that didn't commit.
            if failedWrites.contains(.activeWorkout) { persistActiveWorkout(activeWorkout) }
            if failedWrites.contains(.completedWorkouts) { persistCompletedWorkouts(completedWorkouts) }
            if failedWrites.contains(.companionContext), let companionContext { persistCompanionContext(companionContext) }
            return
        }
        // A locked background launch must not replace protected files with empty history.
        let history: [WatchStoredWorkout]
        do {
            history = try storage.load([WatchStoredWorkout].self, from: .completedWorkouts) ?? []
            activeWorkout = try storage.load(WatchActiveWorkout.self, from: .activeWorkout)
        } catch {
            storageError = "Couldn’t open workouts. Unlock your Watch and retry."
            return
        }
        needsStorageRetry = false
        storageError = nil
        completedWorkouts = history.map { stored in
            // A push that was in flight when the app stopped has no known outcome, so send it again.
            var stored = stored
            if stored.syncStatus == .syncing { stored.syncStatus = .pendingSync }
            return stored
        }
        companionContext = try? storage.load(WatchCompanionContext.self, from: .companionContext)
        if let active = activeWorkout, completedWorkouts.contains(where: { $0.id == active.id }) {
            // The app stopped between saving the finished workout and clearing its draft.
            activeWorkout = nil
            persistActiveWorkout(nil)
        }
        rebuildDerivedState()
    }

    // MARK: Derived state

    var unsyncedWorkouts: [WatchStoredWorkout] { completedWorkouts.filter { !$0.isSynced } }
    var pendingSyncCount: Int { completedWorkouts.count { !$0.isSynced } }
    var isUsingStarterTemplates: Bool { companionContext?.templates.isEmpty ?? true }

    var muscleGroups: [String] {
        var groups = WatchDefaultCatalog.muscleGroups
        for exercise in catalogExercises
        where !groups.contains(where: { $0.caseInsensitiveCompare(exercise.muscleGroup) == .orderedSame }) {
            groups.append(exercise.muscleGroup)
        }
        return groups
    }

    func exercises(inMuscleGroup group: String) -> [WatchExerciseSummary] {
        catalogExercises.filter { $0.muscleGroup.caseInsensitiveCompare(group) == .orderedSame }
    }

    func exerciseGroup(order: Int) -> WatchExerciseGroup? {
        activeWorkout?.exerciseGroups.first { $0.order == order }
    }

    func set(id: UUID) -> WatchSetPayload? {
        activeWorkout?.sets.first { $0.id == id }
    }

    // MARK: Active workout

    func startQuickWorkout() {
        begin(WatchActiveWorkout(title: Self.defaultTitle(at: Date())))
    }

    func startWorkout(from template: WatchTemplateSummary) {
        var sets: [WatchSetPayload] = []
        for (order, exercise) in template.exercises.sorted(by: { $0.order < $1.order }).enumerated() {
            let seed = makeFirstSet(
                name: exercise.name,
                muscleGroup: exercise.muscleGroup,
                order: order,
                reps: exercise.reps,
                templateWeight: exercise.suggestedWeight,
                templateUnit: exercise.weightUnit,
                preferTemplateWeight: !template.isBuiltIn && exercise.usesRecentWeight != true
            )
            for number in 1...min(max(1, exercise.sets), 30) {
                var set = seed
                set.id = UUID()
                set.setNumber = number
                set.isCompleted = false
                sets.append(set)
            }
        }
        begin(WatchActiveWorkout(title: template.title, sourceTemplateID: template.id, sets: sets))
    }

    func renameActiveWorkout(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateActiveWorkout { $0.title = trimmed }
        WatchHaptics.play(.click)
    }

    func discardActiveWorkout() -> Bool {
        guard activeWorkout != nil, persistActiveWorkout(nil) else { return false }
        activeWorkout = nil
        WatchHaptics.play(.click)
        return true
    }

    /// Adds an exercise with its first set and returns its order. An exercise already in the workout is reused.
    @discardableResult
    func addExercise(name: String, muscleGroup: String? = nil) -> Int? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let workout = activeWorkout, !name.isEmpty else { return nil }
        let key = Self.key(name)
        if let existing = workout.sets.first(where: { Self.key($0.exerciseName) == key }) {
            WatchHaptics.play(.click)
            return existing.exerciseOrder
        }
        let known = summary(for: key)
        let order = (workout.sets.map(\.exerciseOrder).max() ?? -1) + 1
        let set = makeFirstSet(
            name: known?.name ?? name,
            muscleGroup: known?.muscleGroup ?? muscleGroup ?? "Other",
            order: order
        )
        mutateActiveWorkout { $0.sets.append(set) }
        WatchHaptics.play(.click)
        return order
    }

    /// Logs another set by repeating the exercise's last one.
    @discardableResult
    func addSet(toExercise order: Int) -> UUID? {
        guard var set = exerciseGroup(order: order)?.sets.last else { return nil }
        set.id = UUID()
        set.setNumber += 1
        set.isCompleted = true
        set.notes = nil
        mutateActiveWorkout { $0.sets.append(set) }
        WatchHaptics.play(.click)
        return set.id
    }

    /// Saves edited values. Position stays under the store's control so a stale draft can't undo renumbering.
    func updateSet(_ edited: WatchSetPayload) {
        guard let current = set(id: edited.id) else { return }
        var updated = edited
        updated.setNumber = current.setNumber
        updated.exerciseOrder = current.exerciseOrder
        guard updated != current else { return }
        mutateActiveWorkout { workout in
            guard let index = workout.sets.firstIndex(where: { $0.id == updated.id }) else { return }
            workout.sets[index] = updated
        }
    }

    /// Returns whether the set is now completed.
    @discardableResult
    func toggleSetCompletion(id: UUID) -> Bool {
        guard var set = set(id: id) else { return false }
        set.isCompleted.toggle()
        updateSet(set)
        WatchHaptics.play(set.isCompleted ? .success : .click)
        return set.isCompleted
    }

    func deleteSet(id: UUID) {
        guard let removed = set(id: id) else { return }
        mutateActiveWorkout { workout in
            workout.sets.removeAll { $0.id == id }
            for index in workout.sets.indices
            where workout.sets[index].exerciseOrder == removed.exerciseOrder
                && workout.sets[index].setNumber > removed.setNumber {
                workout.sets[index].setNumber -= 1
            }
        }
        WatchHaptics.play(.click)
    }

    func removeExercise(order: Int) {
        mutateActiveWorkout { $0.sets.removeAll { $0.exerciseOrder == order } }
        WatchHaptics.play(.click)
    }

    /// Moves the draft into history and hands it off for syncing. Returns nil, keeping the draft, if it has
    /// no sets or can't be written to disk.
    @discardableResult
    func finishWorkout(endedAt: Date = Date()) -> WatchStoredWorkout? {
        guard let workout = activeWorkout, !workout.sets.isEmpty else { return nil }
        let orderedSets = workout.exerciseGroups.enumerated().flatMap { index, group in
            group.sets.map { set in
                var set = set
                set.exerciseOrder = index
                return set
            }
        }
        let payload = WatchWorkoutPayload(
            id: workout.id,
            title: workout.title,
            startedAt: workout.startedAt,
            endedAt: endedAt,
            notes: workout.notes,
            sourceTemplateID: workout.sourceTemplateID,
            sets: orderedSets
        ).sanitized(fallbackUnit: preferredWeightUnit)
        guard !payload.sets.isEmpty else { return nil }

        let stored = WatchStoredWorkout(payload: payload)
        let history = Self.trimmed([stored] + completedWorkouts)
        guard persistCompletedWorkouts(history) else {
            WatchHaptics.play(.failure)
            return nil
        }
        completedWorkouts = history
        activeWorkout = nil
        persistActiveWorkout(nil)
        rebuildDerivedState()
        WatchHaptics.play(.success)
        onWorkoutFinished?(payload)
        return stored
    }

    // MARK: History and sync state

    /// Returns how many workouts were newly confirmed.
    @discardableResult
    func markSynced(workoutIDs: [UUID], at date: Date = Date()) -> Int {
        let ids = Set(workoutIDs)
        var changed = 0
        for index in completedWorkouts.indices
        where ids.contains(completedWorkouts[index].id) && !completedWorkouts[index].isSynced {
            completedWorkouts[index].syncStatus = .synced
            completedWorkouts[index].syncedAt = date
            changed += 1
        }
        guard changed > 0 else { return 0 }
        completedWorkouts = Self.trimmed(completedWorkouts)
        persistCompletedWorkouts(completedWorkouts)
        rebuildDerivedState()
        return changed
    }

    /// In-flight state is deliberately not written to disk; a relaunch treats it as pending.
    func markSyncing(workoutID: UUID) {
        updateUnsyncedWorkout(workoutID) {
            $0.syncStatus = .syncing
            $0.lastSyncAttemptAt = Date()
        }
    }

    func markPending(workoutID: UUID, error: String? = nil) {
        let changed = updateUnsyncedWorkout(workoutID) {
            $0.syncStatus = error.map(WatchWorkoutSyncStatus.failed) ?? .pendingSync
            $0.lastSyncAttemptAt = Date()
        }
        if changed { persistCompletedWorkouts(completedWorkouts) }
    }

    func deleteCompletedWorkout(id: UUID) -> Bool {
        guard let index = completedWorkouts.firstIndex(where: { $0.id == id }) else { return false }
        // A failed post-finish cleanup may leave a draft that only this history entry suppresses.
        if failedWrites.contains(.activeWorkout), !persistActiveWorkout(activeWorkout) { return false }
        var remaining = completedWorkouts
        remaining.remove(at: index)
        guard persistCompletedWorkouts(remaining) else { return false }
        completedWorkouts = remaining
        rebuildDerivedState()
        return true
    }

    // MARK: Companion context

    func applyCompanionContext(_ context: WatchCompanionContext) {
        guard !needsStorageRetry else { return }
        if let current = companionContext {
            // Deliveries can arrive out of order. Ignore older ones unless the stored date is implausibly ahead,
            // which would otherwise block updates after a clock correction.
            let isOlder = context.updatedAt < current.updatedAt
            guard context != current, !(isOlder && current.updatedAt <= Date().addingTimeInterval(300)) else { return }
        }
        companionContext = context
        if defaults.string(forKey: Self.unitOverrideBaselineKey) != context.preferredWeightUnit {
            clearUnitOverride()
        }
        persistCompanionContext(context)
        rebuildDerivedState()
    }

    /// Overrides the unit on this Watch until the preference next changes on iPhone.
    func togglePreferredWeightUnit() {
        let unit = preferredWeightUnit == "kg" ? "lbs" : "kg"
        let phoneUnit = companionContext?.preferredWeightUnit
        if unit == phoneUnit {
            clearUnitOverride()
        } else {
            defaults.set(unit, forKey: Self.unitOverrideKey)
            defaults.set(phoneUnit, forKey: Self.unitOverrideBaselineKey)
        }
        rebuildDerivedState()
        WatchHaptics.play(.click)
    }

    // MARK: - Private

    private func begin(_ workout: WatchActiveWorkout) {
        guard !needsStorageRetry else { return }
        activeWorkout = workout
        persistActiveWorkout(workout)
        WatchHaptics.play(.start)
    }

    private func mutateActiveWorkout(_ change: (inout WatchActiveWorkout) -> Void) {
        guard var workout = activeWorkout else { return }
        change(&workout)
        activeWorkout = workout
        persistActiveWorkout(workout)
    }

    @discardableResult
    private func updateUnsyncedWorkout(_ id: UUID, _ change: (inout WatchStoredWorkout) -> Void) -> Bool {
        guard let index = completedWorkouts.firstIndex(where: { $0.id == id }),
              !completedWorkouts[index].isSynced else { return false }
        change(&completedWorkouts[index])
        return true
    }

    /// User templates with an explicit weight respect the template's weight first (matching iPhone).
    /// Built-in starter templates and freeform adds prefer the last weight actually used.
    private func makeFirstSet(
        name: String,
        muscleGroup: String,
        order: Int,
        reps: Int? = nil,
        templateWeight: Double? = nil,
        templateUnit: String? = nil,
        preferTemplateWeight: Bool = false
    ) -> WatchSetPayload {
        let key = Self.key(name)
        let unit = preferredWeightUnit
        let recent = recentExercises.first { $0.id == key }
        let logged = lastLoggedSets[key]
        let isCardio = muscleGroup.caseInsensitiveCompare("Cardio") == .orderedSame

        let weight: Double
        if preferTemplateWeight, let templateWeight {
            weight = WatchUnits.convert(templateWeight, from: templateUnit ?? unit, to: unit)
        } else if let recent, let last = recent.lastWeight {
            weight = WatchUnits.convert(last, from: recent.weightUnit, to: unit)
        } else if let templateWeight {
            weight = WatchUnits.convert(templateWeight, from: templateUnit ?? unit, to: unit)
        } else if let known = summary(for: key), let last = known.lastWeight {
            weight = WatchUnits.convert(last, from: known.weightUnit, to: unit)
        } else {
            weight = 0
        }

        return WatchSetPayload(
            exerciseName: name,
            muscleGroup: muscleGroup,
            exerciseOrder: order,
            reps: isCardio ? 1 : reps ?? recent?.lastReps ?? summary(for: key)?.lastReps ?? 10,
            weight: isCardio ? 0 : weight,
            weightUnit: unit,
            isIsolated: recent?.isIsolated ?? logged?.isIsolated ?? false,
            exerciseType: isCardio ? "cardio" : "strength",
            durationSeconds: isCardio ? logged?.durationSeconds ?? 600 : nil
        )
    }

    private func summary(for key: String) -> WatchExerciseSummary? {
        recentExercises.first { $0.id == key } ?? catalogExercises.first { $0.id == key }
    }

    private func rebuildDerivedState() {
        let context = companionContext
        preferredWeightUnit = defaults.string(forKey: Self.unitOverrideKey) ?? context?.preferredWeightUnit ?? "lbs"

        let syncedTemplates = context?.templates ?? []
        templates = syncedTemplates.isEmpty
            ? WatchDefaultCatalog.starterTemplates(weightUnit: preferredWeightUnit)
            : syncedTemplates
        let syncedCatalog = context?.catalogExercises ?? []
        catalogExercises = syncedCatalog.isEmpty
            ? WatchDefaultCatalog.exercises(weightUnit: preferredWeightUnit)
            : syncedCatalog

        // Until iPhone's snapshot includes a Watch workout, that workout's weights are the newest ones known.
        var logged: [String: WatchSetPayload] = [:]
        var recents: [WatchExerciseSummary] = []
        var seen = Set<String>()
        for workout in completedWorkouts {
            let isInSnapshot = workout.isSynced
                && (context?.updatedAt ?? .distantPast) >= (workout.syncedAt ?? .distantFuture)
            for group in WatchExerciseGroup.groups(from: workout.payload.sets) {
                guard let set = group.sets.last(where: \.isCompleted) else { continue }
                let key = Self.key(group.name)
                // A late receipt for an older workout must not override a newer set already on iPhone.
                guard logged[key] == nil else { continue }
                logged[key] = set
                guard !isInSnapshot else { continue }
                seen.insert(key)
                recents.append(WatchExerciseSummary(
                    name: group.name,
                    muscleGroup: group.muscleGroup ?? "Other",
                    lastWeight: set.weight,
                    lastReps: set.reps,
                    isIsolated: set.isIsolated,
                    weightUnit: set.weightUnit
                ))
            }
        }
        for exercise in context?.recentExercises ?? [] where seen.insert(exercise.id).inserted {
            recents.append(exercise)
        }
        lastLoggedSets = logged
        recentExercises = recents
    }

    private func clearUnitOverride() {
        defaults.removeObject(forKey: Self.unitOverrideKey)
        defaults.removeObject(forKey: Self.unitOverrideBaselineKey)
    }

    @discardableResult
    private func persistActiveWorkout(_ workout: WatchActiveWorkout?) -> Bool {
        persist(.activeWorkout) { file in
            if let workout {
                try storage.save(workout, to: file)
            } else {
                try storage.remove(file)
            }
        }
    }

    @discardableResult
    private func persistCompletedWorkouts(_ history: [WatchStoredWorkout]) -> Bool {
        persist(.completedWorkouts) { try storage.save(history, to: $0) }
    }

    private func persistCompanionContext(_ context: WatchCompanionContext) {
        _ = persist(.companionContext) { try storage.save(context, to: $0) }
    }

    private func persist(_ file: WatchWorkoutStorage.File, _ write: (WatchWorkoutStorage.File) throws -> Void) -> Bool {
        do {
            try write(file)
            failedWrites.remove(file)
            if failedWrites.isEmpty, storageError != nil { storageError = nil }
            return true
        } catch {
            failedWrites.insert(file)
            storageError = "Couldn’t save on Apple Watch. Free up storage and try again."
            return false
        }
    }

    /// Caps history by dropping the oldest synced workouts. Unsynced workouts are always kept.
    private static func trimmed(_ workouts: [WatchStoredWorkout]) -> [WatchStoredWorkout] {
        let sorted = workouts.sorted { $0.payload.endedAt > $1.payload.endedAt }
        var syncedAllowance = max(0, historyLimit - sorted.count { !$0.isSynced })
        return sorted.filter { workout in
            guard workout.isSynced else { return true }
            guard syncedAllowance > 0 else { return false }
            syncedAllowance -= 1
            return true
        }
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func defaultTitle(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 4..<12: "Morning Workout"
        case 12..<17: "Afternoon Workout"
        case 17..<22: "Evening Workout"
        default: "Quick Workout"
        }
    }
}
