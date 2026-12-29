import Foundation

enum WatchSyncSchema {
    static let currentVersion = 1
    static let watchProvenance = "watch_app"
}

struct WatchSetPayload: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var exerciseName: String
    var muscleGroup: String?
    var exerciseOrder: Int
    var setNumber: Int
    var reps: Int
    var weight: Double
    var weightUnit: String
    var isCompleted: Bool
    var isIsolated: Bool
    var exerciseType: String
    var durationSeconds: Int?
    var notes: String?

    init(
        id: UUID = UUID(),
        exerciseName: String,
        muscleGroup: String? = nil,
        exerciseOrder: Int = 0,
        setNumber: Int = 1,
        reps: Int = 10,
        weight: Double = 0,
        weightUnit: String = "lbs",
        isCompleted: Bool = true,
        isIsolated: Bool = false,
        exerciseType: String = "strength",
        durationSeconds: Int? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.exerciseName = exerciseName
        self.muscleGroup = muscleGroup
        self.exerciseOrder = exerciseOrder
        self.setNumber = setNumber
        self.reps = reps
        self.weight = weight
        self.weightUnit = weightUnit
        self.isCompleted = isCompleted
        self.isIsolated = isIsolated
        self.exerciseType = exerciseType
        self.durationSeconds = durationSeconds
        self.notes = notes
    }

    var effectiveReps: Int {
        guard isIsolated else { return max(0, reps) }
        let (total, overflow) = max(0, reps).multipliedReportingOverflow(by: 2)
        return overflow ? 0 : total
    }

    func sanitized(fallbackUnit: String = "lbs") -> WatchSetPayload? {
        let trimmedName = exerciseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let cleanWeight: Double = (weight.isFinite && weight >= 0) ? weight : 0
        let cleanUnit = Self.normalizedUnit(weightUnit, fallback: fallbackUnit)
        let cleanType = exerciseType.lowercased() == "cardio" ? "cardio" : "strength"
        let cleanDuration = durationSeconds.map { max(0, $0) }
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMuscle = muscleGroup?.trimmingCharacters(in: .whitespacesAndNewlines)

        return WatchSetPayload(
            id: id,
            exerciseName: trimmedName,
            muscleGroup: (cleanMuscle?.isEmpty == false) ? cleanMuscle : nil,
            exerciseOrder: max(0, exerciseOrder),
            setNumber: max(1, setNumber),
            reps: max(0, reps),
            weight: cleanWeight,
            weightUnit: cleanUnit,
            isCompleted: isCompleted,
            isIsolated: isIsolated,
            exerciseType: cleanType,
            durationSeconds: cleanDuration,
            notes: (cleanNotes?.isEmpty == false) ? cleanNotes : nil
        )
    }

    static func normalizedUnit(_ raw: String, fallback: String = "lbs") -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "kg" || lower == "kgs" { return "kg" }
        if lower == "lb" || lower == "lbs" { return "lbs" }
        return fallback.lowercased() == "kg" ? "kg" : "lbs"
    }
}

struct WatchWorkoutPayload: Identifiable, Codable, Hashable, Sendable {
    var schemaVersion: Int
    var id: UUID
    var title: String
    var startedAt: Date
    var endedAt: Date
    var notes: String?
    var sourceTemplateID: UUID?
    var sets: [WatchSetPayload]

    init(
        schemaVersion: Int = WatchSyncSchema.currentVersion,
        id: UUID = UUID(),
        title: String,
        startedAt: Date = Date(),
        endedAt: Date = Date(),
        notes: String? = nil,
        sourceTemplateID: UUID? = nil,
        sets: [WatchSetPayload] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.notes = notes
        self.sourceTemplateID = sourceTemplateID
        self.sets = sets
    }

    var completedSetCount: Int {
        sets.filter(\.isCompleted).count
    }

    var durationSeconds: TimeInterval {
        max(0, endedAt.timeIntervalSince(startedAt))
    }

    var uniqueExerciseCount: Int {
        Set(sets.map { $0.exerciseName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }).count
    }

    func totalVolume(preferredUnit: String) -> Double {
        let targetKg = preferredUnit.lowercased() == "kg"
        return sets.reduce(0.0) { partial, set in
            guard set.isCompleted, set.exerciseType != "cardio", set.weight.isFinite, set.weight > 0, set.effectiveReps > 0 else {
                return partial
            }
            let setIsKg = set.weightUnit.lowercased() == "kg"
            let convertedWeight: Double
            if setIsKg == targetKg {
                convertedWeight = set.weight
            } else if targetKg {
                convertedWeight = set.weight / 2.20462262185
            } else {
                convertedWeight = set.weight * 2.20462262185
            }
            return partial + (convertedWeight * Double(set.effectiveReps))
        }
    }

    func sanitized(fallbackUnit: String = "lbs") -> WatchWorkoutPayload {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = trimmedTitle.isEmpty ? "Watch Workout" : trimmedTitle
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEnd = endedAt >= startedAt ? endedAt : startedAt
        let cleanSets = sets.compactMap { $0.sanitized(fallbackUnit: fallbackUnit) }
        return WatchWorkoutPayload(
            schemaVersion: schemaVersion,
            id: id,
            title: cleanTitle,
            startedAt: startedAt,
            endedAt: cleanEnd,
            notes: (cleanNotes?.isEmpty == false) ? cleanNotes : nil,
            sourceTemplateID: sourceTemplateID,
            sets: cleanSets
        )
    }
}

struct WatchExerciseSummary: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var muscleGroup: String
    var lastWeight: Double?
    var lastReps: Int?
    var isIsolated: Bool?
    var weightUnit: String

    init(
        name: String,
        muscleGroup: String,
        lastWeight: Double? = nil,
        lastReps: Int? = nil,
        isIsolated: Bool? = nil,
        weightUnit: String = "lbs"
    ) {
        self.id = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.name = name
        self.muscleGroup = muscleGroup
        self.lastWeight = lastWeight
        self.lastReps = lastReps
        self.isIsolated = isIsolated
        self.weightUnit = weightUnit
    }
}

struct WatchTemplateExerciseSummary: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var muscleGroup: String
    var order: Int
    var sets: Int
    var reps: Int
    var suggestedWeight: Double?
    var usesRecentWeight: Bool?
    var weightUnit: String

    init(
        id: UUID = UUID(),
        name: String,
        muscleGroup: String = "Other",
        order: Int,
        sets: Int,
        reps: Int,
        suggestedWeight: Double? = nil,
        usesRecentWeight: Bool? = nil,
        weightUnit: String = "lbs"
    ) {
        self.id = id
        self.name = name
        self.muscleGroup = muscleGroup
        self.order = order
        self.sets = max(1, sets)
        self.reps = max(1, reps)
        self.suggestedWeight = suggestedWeight
        self.usesRecentWeight = usesRecentWeight
        self.weightUnit = weightUnit
    }
}

struct WatchTemplateSummary: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var isBuiltIn: Bool
    var exercises: [WatchTemplateExerciseSummary]

    init(
        id: UUID = UUID(),
        title: String,
        isBuiltIn: Bool = false,
        exercises: [WatchTemplateExerciseSummary]
    ) {
        self.id = id
        self.title = title
        self.isBuiltIn = isBuiltIn
        self.exercises = exercises.sorted { $0.order < $1.order }
    }
}

struct WatchCompanionContext: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var updatedAt: Date
    var preferredWeightUnit: String
    var templates: [WatchTemplateSummary]
    var recentExercises: [WatchExerciseSummary]
    var catalogExercises: [WatchExerciseSummary]

    init(
        schemaVersion: Int = WatchSyncSchema.currentVersion,
        updatedAt: Date = Date(),
        preferredWeightUnit: String = "lbs",
        templates: [WatchTemplateSummary] = [],
        recentExercises: [WatchExerciseSummary] = [],
        catalogExercises: [WatchExerciseSummary] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.preferredWeightUnit = WatchSetPayload.normalizedUnit(preferredWeightUnit)
        self.templates = templates
        self.recentExercises = recentExercises
        self.catalogExercises = catalogExercises
    }
}

struct WatchSyncAck: Codable, Equatable, Sendable {
    var workoutIDs: [UUID]
    var receivedAt: Date
    var importedCount: Int
    var duplicateCount: Int

    init(workoutIDs: [UUID], receivedAt: Date = Date(), importedCount: Int = 0, duplicateCount: Int = 0) {
        self.workoutIDs = workoutIDs
        self.receivedAt = receivedAt
        self.importedCount = importedCount
        self.duplicateCount = duplicateCount
    }
}

enum WatchWireMessageKind: String, Codable, Sendable {
    case workoutPush = "workout_push"
    case workoutAck = "workout_ack"
    case companionContext = "companion_context"
    case requestContext = "request_context"
}

enum WatchWireCodec {
    static let typeKey = "pp_type"
    static let dataKey = "pp_data"
    static let sentAtKey = "pp_sent_at"

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    static func encode<T: Encodable>(_ payload: T, kind: WatchWireMessageKind) throws -> [String: Any] {
        let data = try makeEncoder().encode(payload)
        return [
            typeKey: kind.rawValue,
            dataKey: data,
            sentAtKey: Date().timeIntervalSince1970
        ]
    }

    static func encodeRequestContext() -> [String: Any] {
        [
            typeKey: WatchWireMessageKind.requestContext.rawValue,
            sentAtKey: Date().timeIntervalSince1970
        ]
    }

    static func messageKind(in dictionary: [String: Any]) -> WatchWireMessageKind? {
        guard let raw = dictionary[typeKey] as? String else { return nil }
        return WatchWireMessageKind(rawValue: raw)
    }

    static func decode<T: Decodable>(_ type: T.Type, from dictionary: [String: Any], expectedKind: WatchWireMessageKind) -> T? {
        guard messageKind(in: dictionary) == expectedKind,
              let data = dictionary[dataKey] as? Data else {
            return nil
        }
        return try? makeDecoder().decode(type, from: data)
    }
}
