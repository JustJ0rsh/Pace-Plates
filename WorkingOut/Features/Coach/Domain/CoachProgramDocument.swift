import Foundation

// Portable prescriptions only. Actual results and local schedule state use separate models.
enum CoachWeightUnit: String, Codable, CaseIterable, Sendable { case kg, lb }
enum CoachDistanceUnit: String, Codable, CaseIterable, Sendable { case m, km, mi }
enum CoachPreferredDistanceUnit: String, Codable, CaseIterable, Sendable { case km, mi }
enum CoachSetRole: String, Codable, CaseIterable, Sendable { case warmup, working, backoff, drop }
enum CoachPrescriptionBasis: String, Codable, CaseIterable, Sendable { case total, perSide }
enum CoachLoadBasis: String, Codable, CaseIterable, Sendable { case totalExternal, perImplement, addedToBodyweight, assistance }
enum CoachActivity: String, Codable, CaseIterable, Sendable { case walk, jog, run, cycle, row, swim, elliptical, other }
enum CoachCheckInField: String, Codable, CaseIterable, Sendable { case sleep, soreness, energy, pain }
enum CoachAdvanceMode: String, Codable, CaseIterable, Sendable { case scheduled, reviewRequired }
enum CoachEffortScale: String, Codable, CaseIterable, Sendable { case rir, rpe }
struct CoachPreferredUnits: Codable, Equatable, Sendable {
    var weight: CoachWeightUnit = .kg
    var distance: CoachPreferredDistanceUnit = .km
}
struct CoachNumericRange: Codable, Equatable, Sendable { var min: Double; var max: Double }
struct CoachEffort: Codable, Equatable, Sendable {
    var scale: CoachEffortScale
    var min: Double
    var max: Double
}

struct CoachWeight: Codable, Equatable, Sendable {
    var value: Double
    var unit: CoachWeightUnit
}

struct CoachDistance: Codable, Equatable, Sendable {
    var value: Double
    var unit: CoachDistanceUnit
}

struct CoachExerciseChoice: Codable, Equatable, Sendable {
    var key: String
    var name: String
    var equipment: [String] = []
    var catalogExerciseId: String?
}

struct CoachStrengthSet: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var role: CoachSetRole
    var target: CoachSetTarget
    var load: CoachWeight?
    var effort: CoachEffort?
    var restAfterSeconds: Int?
    var notes: String?
}

struct CoachStrengthExercise: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var exercise: CoachExerciseChoice
    var prescriptionBasis: CoachPrescriptionBasis
    var loadBasis: CoachLoadBasis
    var sets: [CoachStrengthSet] = []
    var substitutions: [CoachExerciseChoice]?
    var notes: String?
}

struct CoachPaceRange: Codable, Equatable, Sendable {
    var minSeconds: Int
    var maxSeconds: Int
    var per: CoachPreferredDistanceUnit
}

struct CoachSegmentIntensity: Codable, Equatable, Sendable {
    var rpe: CoachEffort?
    var pace: CoachPaceRange?
    var cue: String?
}

struct CoachSegment: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "segment"
    var id: String = UUID().uuidString
    var title: String?
    var activity: CoachActivity
    var target: CoachSegmentTarget
    var intensity: CoachSegmentIntensity?
    var notes: String?
}

struct CoachRepeatBlock: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "repeat"
    var id: String = UUID().uuidString
    var count: Int
    var segments: [CoachSegment] = []
    var notes: String?
}

struct CoachStrengthSession: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "strength"
    var id: String = UUID().uuidString
    var title: String
    var exercises: [CoachStrengthExercise] = []
    var notes: String?
}

struct CoachCardioSession: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "cardio"
    var id: String = UUID().uuidString
    var title: String
    var warmup: [CoachIntervalBlock] = []
    var main: [CoachIntervalBlock] = []
    var cooldown: [CoachIntervalBlock] = []
    var notes: String?
}

struct CoachRecoverySession: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "recovery"
    var id: String = UUID().uuidString
    var title: String
    var durationSeconds: Int?
    var instructions: String
}

struct CoachRestSession: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "rest"
    var id: String = UUID().uuidString
    var title: String
    var notes: String?
}

struct CoachNutritionTargets: Codable, Equatable, Sendable {
    var caloriesKcal: Int?
    var proteinGrams: Double?
    var carbohydrateGrams: Double?
    var fatGrams: Double?
    var notes: String?
}

struct CoachRecoveryTargets: Codable, Equatable, Sendable {
    var sleepHours: CoachNumericRange?
    var checkInFields: [CoachCheckInField]?
    var notes: String?
}

struct CoachPhase: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var title: String
    var overview: String?
    var advanceMode: CoachAdvanceMode
    var nutritionTargets: CoachNutritionTargets?
    var recoveryTargets: CoachRecoveryTargets?
}

struct CoachSlot: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var dayOffset: Int
    var sessionTemplateId: String
    var label: String?
    var notes: String?
    var optional: Bool = false
}

extension CoachSlot {
    private enum CodingKeys: String, CodingKey { case id, dayOffset, sessionTemplateId, label, notes, optional }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        dayOffset = try c.decode(Int.self, forKey: .dayOffset)
        sessionTemplateId = try c.decode(String.self, forKey: .sessionTemplateId)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        optional = try c.decodeIfPresent(Bool.self, forKey: .optional) ?? false
    }
}

struct CoachWeekPattern: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var title: String
    var slots: [CoachSlot] = []
}

struct CoachWeek: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var phaseId: String
    var weekPatternId: String
    var label: String?
}

struct CoachDoubleProgressionRule: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "doubleProgression"
    var id: String = UUID().uuidString
    var title: String
    var sessionTemplateId: String
    var exerciseId: String
    var requiredSuccessfulOccurrences: Int
    var minimumRIR: Double
    var increment: CoachWeight
    var reviewRequired: Bool = true
    var notes: String?
}

struct CoachManualReviewRule: Codable, Equatable, Sendable, Identifiable {
    var kind: String = "manualReview"
    var id: String = UUID().uuidString
    var title: String
    var sessionTemplateIds: [String] = []
    var instructions: String
    var reviewRequired: Bool = true
}

struct CoachProgramDocumentV1: Codable, Equatable, Sendable {
    var format: String = "pace-and-plates.coach-program"
    var schemaVersion: Int = 1
    var programId: String = UUID().uuidString
    var revision: Int = 1
    var title: String
    var goal: String
    var overview: String?
    var guidance: String?
    var preferredUnits: CoachPreferredUnits = CoachPreferredUnits()
    var nutritionTargets: CoachNutritionTargets?
    var recoveryTargets: CoachRecoveryTargets?
    var phases: [CoachPhase] = []
    var sessionTemplates: [CoachSessionTemplate] = []
    var weekPatterns: [CoachWeekPattern] = []
    var weeks: [CoachWeek] = []
    var progressionRules: [CoachProgressionRule]?
}

typealias CoachPlanDocument = CoachProgramDocumentV1

private enum CoachDiscriminator: String, CodingKey { case kind, min, max, seconds, distance }

enum CoachSetTarget: Codable, Equatable, Sendable {
    case reps(min: Int, max: Int)
    case duration(seconds: Int)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CoachDiscriminator.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "reps": self = .reps(min: try c.decode(Int.self, forKey: .min), max: try c.decode(Int.self, forKey: .max))
        case "duration": self = .duration(seconds: try c.decode(Int.self, forKey: .seconds))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unsupported set target")
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CoachDiscriminator.self)
        switch self {
        case let .reps(min, max):
            try c.encode("reps", forKey: .kind); try c.encode(min, forKey: .min); try c.encode(max, forKey: .max)
        case let .duration(seconds):
            try c.encode("duration", forKey: .kind); try c.encode(seconds, forKey: .seconds)
        }
    }
}

enum CoachSegmentTarget: Codable, Equatable, Sendable {
    case duration(seconds: Int)
    case distance(CoachDistance)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CoachDiscriminator.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "duration": self = .duration(seconds: try c.decode(Int.self, forKey: .seconds))
        case "distance": self = .distance(try c.decode(CoachDistance.self, forKey: .distance))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unsupported segment target")
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CoachDiscriminator.self)
        switch self {
        case let .duration(seconds): try c.encode("duration", forKey: .kind); try c.encode(seconds, forKey: .seconds)
        case let .distance(distance): try c.encode("distance", forKey: .kind); try c.encode(distance, forKey: .distance)
        }
    }
}

enum CoachIntervalBlock: Codable, Equatable, Sendable {
    case segment(CoachSegment)
    case repeatBlock(CoachRepeatBlock)
    var id: String { switch self { case let .segment(v): v.id; case let .repeatBlock(v): v.id } }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CoachDiscriminator.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "segment": self = .segment(try CoachSegment(from: decoder))
        case "repeat": self = .repeatBlock(try CoachRepeatBlock(from: decoder))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unsupported interval block")
        }
    }
    func encode(to encoder: Encoder) throws {
        switch self { case let .segment(v): try v.encode(to: encoder); case let .repeatBlock(v): try v.encode(to: encoder) }
    }
}

enum CoachSessionTemplate: Codable, Equatable, Sendable, Identifiable {
    case strength(CoachStrengthSession)
    case running(CoachCardioSession)
    case cardio(CoachCardioSession)
    case recovery(CoachRecoverySession)
    case rest(CoachRestSession)
    var id: String {
        switch self { case let .strength(v): v.id; case let .running(v), let .cardio(v): v.id; case let .recovery(v): v.id; case let .rest(v): v.id }
    }
    var title: String {
        switch self { case let .strength(v): v.title; case let .running(v), let .cardio(v): v.title; case let .recovery(v): v.title; case let .rest(v): v.title }
    }
    var kind: String {
        switch self { case .strength: "strength"; case .running: "running"; case .cardio: "cardio"; case .recovery: "recovery"; case .rest: "rest" }
    }
    var notes: String? {
        switch self { case let .strength(v): v.notes; case let .running(v), let .cardio(v): v.notes; case let .recovery(v): v.instructions; case let .rest(v): v.notes }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CoachDiscriminator.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "strength": self = .strength(try CoachStrengthSession(from: decoder))
        case "running": self = .running(try CoachCardioSession(from: decoder))
        case "cardio": self = .cardio(try CoachCardioSession(from: decoder))
        case "recovery": self = .recovery(try CoachRecoverySession(from: decoder))
        case "rest": self = .rest(try CoachRestSession(from: decoder))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unsupported session kind")
        }
    }
    func encode(to encoder: Encoder) throws {
        switch self {
        case let .strength(v): try v.encode(to: encoder)
        case var .running(v): v.kind = "running"; try v.encode(to: encoder)
        case var .cardio(v): v.kind = "cardio"; try v.encode(to: encoder)
        case let .recovery(v): try v.encode(to: encoder)
        case let .rest(v): try v.encode(to: encoder)
        }
    }
}

enum CoachProgressionRule: Codable, Equatable, Sendable, Identifiable {
    case doubleProgression(CoachDoubleProgressionRule)
    case manualReview(CoachManualReviewRule)
    var id: String { switch self { case let .doubleProgression(v): v.id; case let .manualReview(v): v.id } }
    var title: String { switch self { case let .doubleProgression(v): v.title; case let .manualReview(v): v.title } }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CoachDiscriminator.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "doubleProgression": self = .doubleProgression(try CoachDoubleProgressionRule(from: decoder))
        case "manualReview": self = .manualReview(try CoachManualReviewRule(from: decoder))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unsupported progression rule")
        }
    }
    func encode(to encoder: Encoder) throws {
        switch self { case let .doubleProgression(v): try v.encode(to: encoder); case let .manualReview(v): try v.encode(to: encoder) }
    }
}
