import Foundation

// MARK: - Shared Models

struct SharedWorkoutSession: Codable, Identifiable {
    var id: UUID
    var title: String
    var notes: String?
    var exercises: [SharedExercise]
    var date: Date
}

struct SharedExercise: Codable, Identifiable {
    var id: UUID
    var name: String
    var order: Int
    var type: String // "strength" or "cardio"
    var sets: [SharedExerciseSet]
    var muscleGroup: String? // To help map back to definitions if needed

    var fitsLegacyPrecision: Bool {
        if type == "cardio" {
            return sets.allSatisfy { set in
                guard let distance = set.distance else { return true }
                return set.distanceUnit != nil && Double(String(format: "%.2f", distance)) == distance
            }
        }
        // Legacy strength notes omitted time and rounded all loads except the separately stored first load.
        guard !sets.contains(where: { ($0.durationSeconds ?? 0) > 0 }) else { return false }
        return sets.dropFirst().allSatisfy { Double(String(format: "%.1f", $0.weight)) == $0.weight }
    }
}

struct SharedExerciseSet: Codable, Identifiable {
    var id: UUID
    var setNumber: Int
    var reps: Int
    var weight: Double
    var weightUnit: String
    var durationSeconds: Int?
    var distance: Double?
    var distanceUnit: String?
    var notes: String?
    var isIsolated: Bool = false

    var displayRepsText: String {
        isIsolated ? "\(reps) x 2" : "\(reps) reps"
    }
}

extension SharedExerciseSet {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        setNumber = try values.decode(Int.self, forKey: .setNumber)
        reps = try values.decode(Int.self, forKey: .reps)
        weight = try values.decode(Double.self, forKey: .weight)
        weightUnit = try values.decode(String.self, forKey: .weightUnit)
        durationSeconds = try values.decodeIfPresent(Int.self, forKey: .durationSeconds)
        distance = try values.decodeIfPresent(Double.self, forKey: .distance)
        distanceUnit = try values.decodeIfPresent(String.self, forKey: .distanceUnit)
        notes = try values.decodeIfPresent(String.self, forKey: .notes)
        // Earlier exports predate per-side reps. A present flag must still be a Boolean.
        if values.contains(.isIsolated) {
            isIsolated = try values.decode(Bool.self, forKey: .isIsolated)
        }
    }
}

// MARK: - Import limits

/// Bounds applied to any `SharedWorkoutSession` that originates outside the app
/// through a current or legacy workout file. Shared workouts
/// are small by construction, so these limits are far above anything the app
/// itself produces while stopping a crafted payload from exhausting memory or
/// flooding the template library.
enum SharedWorkoutLimits {
    static let maxPayloadBytes = 2 * 1_024 * 1_024
    static let maxExercises = 200
    static let maxSetsPerExercise = 100
    static let maxTitleLength = 200
    static let maxExerciseNameLength = 200
    static let maxNotesLength = 4_000
    static let maxReps = 10_000
    static let maxWeight = 10_000.0
    static let maxDurationSeconds = 7 * 24 * 60 * 60
    static let maxDistance = 10_000.0
}

enum SharedWorkoutImportError: LocalizedError {
    case payloadTooLarge
    case tooManyExercises(Int)
    case tooManySets(exercise: String, count: Int)

    var errorDescription: String? {
        switch self {
        case .payloadTooLarge:
            return "This workout file is too large to import."
        case .tooManyExercises(let count):
            return "This workout lists \(count) exercises, which is more than Pace & Plates can import (\(SharedWorkoutLimits.maxExercises))."
        case .tooManySets(let exercise, let count):
            return "\"\(exercise)\" has \(count) sets, which is more than Pace & Plates can import per exercise (\(SharedWorkoutLimits.maxSetsPerExercise))."
        }
    }
}

extension SharedWorkoutSession {
    /// Single entry point for decoding untrusted shared-workout bytes. Enforces
    /// the size cap before `JSONDecoder` touches the data and normalizes the
    /// result so downstream code can rely on bounded, finite values.
    static func decodeUntrusted(_ data: Data) throws -> SharedWorkoutSession {
        guard data.count <= SharedWorkoutLimits.maxPayloadBytes else {
            throw SharedWorkoutImportError.payloadTooLarge
        }
        return try JSONDecoder().decode(SharedWorkoutSession.self, from: data).sanitizedForImport()
    }

    /// Rejects structurally abusive payloads and clamps individual fields into
    /// sane ranges. Out-of-range numbers and overlong strings are coerced rather
    /// than rejected so a slightly odd but genuine file still imports.
    func sanitizedForImport() throws -> SharedWorkoutSession {
        guard exercises.count <= SharedWorkoutLimits.maxExercises else {
            throw SharedWorkoutImportError.tooManyExercises(exercises.count)
        }

        var copy = self
        copy.title = Self.clampString(title, maxLength: SharedWorkoutLimits.maxTitleLength, fallback: "Shared Workout")
        copy.notes = notes.map { Self.clampString($0, maxLength: SharedWorkoutLimits.maxNotesLength, fallback: "") }
        // Import deduplicates by name and order. Rank the entire list when clamping would merge distinct blocks.
        var ranks: [Int: Int] = [:]
        if exercises.contains(where: { !(0..<SharedWorkoutLimits.maxExercises).contains($0.order) }) {
            for (rank, order) in Set(exercises.map(\.order)).sorted().enumerated() {
                ranks[order] = rank
            }
        }
        copy.exercises = try exercises.map { exercise in
            guard exercise.sets.count <= SharedWorkoutLimits.maxSetsPerExercise else {
                throw SharedWorkoutImportError.tooManySets(exercise: exercise.name, count: exercise.sets.count)
            }
            var exercise = exercise
            exercise.name = Self.clampString(exercise.name, maxLength: SharedWorkoutLimits.maxExerciseNameLength, fallback: "Exercise")
            exercise.type = exercise.type == "cardio" ? "cardio" : "strength"
            exercise.order = ranks[exercise.order] ?? exercise.order
            exercise.muscleGroup = exercise.muscleGroup.map {
                Self.clampString($0, maxLength: SharedWorkoutLimits.maxExerciseNameLength, fallback: "Other")
            }
            exercise.sets = exercise.sets.map { set in
                var set = set
                set.setNumber = max(0, set.setNumber)
                set.reps = min(max(0, set.reps), SharedWorkoutLimits.maxReps)
                set.weight = Self.clampNumber(set.weight, max: SharedWorkoutLimits.maxWeight)
                set.weightUnit = UnitConverter.canonicalWeightUnit(set.weightUnit)
                set.durationSeconds = set.durationSeconds.map { min(max(0, $0), SharedWorkoutLimits.maxDurationSeconds) }
                if let unit = set.distanceUnit {
                    let normalized = UnitConverter.runDistance(set.distance ?? 0, unit: unit)
                    set.distanceUnit = UnitConverter.canonicalDistanceUnit(normalized.unit)
                    if set.distance != nil { set.distance = normalized.value }
                }
                set.distance = set.distance.map { Self.clampNumber($0, max: SharedWorkoutLimits.maxDistance) }
                set.notes = set.notes.map { Self.clampString($0, maxLength: SharedWorkoutLimits.maxNotesLength, fallback: "") }
                return set
            }
            return exercise
        }
        return copy
    }

    private static func clampString(_ value: String, maxLength: Int, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(maxLength))
    }

    private static func clampNumber(_ value: Double, max upper: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(0, value), upper)
    }

    fileprivate static func readBoundedFile(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var payload = Data()
        let limit = SharedWorkoutLimits.maxPayloadBytes
        while let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - payload.count)), !chunk.isEmpty {
            payload.append(chunk)
            guard payload.count <= limit else { throw SharedWorkoutImportError.payloadTooLarge }
        }
        return payload
    }

    fileprivate func makeTransferFile() throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileName = "\(Self.sanitizedFileStem(for: title)).paceandplates"
        let fileURL = tempDir.appendingPathComponent(fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
        return fileURL
    }

    private static func sanitizedFileStem(for title: String) -> String {
        let safeTitle = title
            .components(separatedBy: .init(charactersIn: "/\\?%*|\"<>:"))
            .joined(separator: "_")
        return safeTitle.isEmpty ? "Workout" : safeTitle
    }
}

// MARK: - Service

class WorkoutSharingService {
    static let shared = WorkoutSharingService()
    
    private init() {}
    
    // MARK: - File Export
    
    /// Exports a workout session to a temporary file URL
    func exportWorkout(session: WorkoutSession) -> URL? {
        do {
            return try convertToShared(session).makeTransferFile()
        } catch {
            print("Error exporting workout: \(error)")
            return nil
        }
    }
    
    /// Parses a workout from a file URL. Throws `SharedWorkoutImportError` when
    /// the file violates import limits, or a decoding error when it is malformed.
    func parseWorkoutFile(url: URL) throws -> SharedWorkoutSession {
        // Start accessing security scoped resource if needed
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        return try SharedWorkoutSession.decodeUntrusted(
            try SharedWorkoutSession.readBoundedFile(url)
        )
    }

    // MARK: - Conversion Helpers
    
    func convertToShared(_ session: WorkoutSession) -> SharedWorkoutSession {
        var sharedExercises: [SharedExercise] = []
        for group in session.exerciseGroups() {
            guard let firstLog = group.logs.first else { continue }
            let sharedSets = group.logs.map { log in
                SharedExerciseSet(
                    id: UUID(), // New ID for the shared set
                    setNumber: log.setNumber,
                    reps: log.reps,
                    weight: log.weight,
                    weightUnit: log.weightUnit,
                    durationSeconds: log.durationSeconds,
                    distance: log.distance,
                    distanceUnit: log.distanceUnit,
                    notes: log.notes,
                    isIsolated: log.isIsolated
                )
            }
            
            let sharedExercise = SharedExercise(
                id: UUID(),
                name: group.id.name,
                order: group.id.order,
                type: firstLog.exerciseType ?? "strength",
                sets: sharedSets,
                muscleGroup: firstLog.exerciseDefinition?.muscleGroup
            )
            
            sharedExercises.append(sharedExercise)
        }
        
        return SharedWorkoutSession(
            id: session.id,
            title: session.title,
            notes: session.notes,
            exercises: sharedExercises,
            date: session.date
        )
    }
}
