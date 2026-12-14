import Foundation
import SwiftData

/// A restored library may have several physical rows with the same synced UUID.
/// The SwiftData identifier is used only during the pick, never stored or synced.
struct ExerciseCatalogSelection: Hashable, Sendable, Identifiable {
    private let rowID: PersistentIdentifier
    let definitionID: UUID
    let name: String
    let normalizedName: String
    let muscleGroup: String
    let equipment: ExerciseEquipment
    let illustration: ExerciseIllustrationKey
    let isUserDefined: Bool

    var id: String { normalizedName }

    init(definition: ExerciseDefinition, equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey) {
        rowID = definition.persistentModelID
        definitionID = definition.id
        name = definition.name
        normalizedName = ExerciseCatalogMetadata.normalize(definition.name)
        muscleGroup = ExerciseCatalogMetadata.displayMuscleGroup(name: definition.name, storedGroup: definition.muscleGroup)
        self.equipment = equipment
        self.illustration = illustration
        isUserDefined = definition.isUserDefined
    }

    func resolve(in definitions: [ExerciseDefinition]) -> ExerciseDefinition? {
        definitions.first { $0.persistentModelID == rowID && $0.id == definitionID && $0.name == name }
    }

    func canLinkToCoach(in definitions: [ExerciseDefinition]) -> Bool {
        let matching = definitions.filter { $0.id == definitionID }
        return matching.count == 1 && resolve(in: matching) != nil
    }
}

/// Shared normalized find-or-create for `ExerciseDefinition`, used by the exercise catalog
/// picker (Workouts, Templates, Coach) and the workout importer. It only reads and inserts in
/// the caller's context; it never saves, so the caller owns commit and rollback.
@MainActor
enum ExerciseCatalogResolver {
    /// How to choose between several persisted definitions sharing one normalized name.
    enum MatchPolicy {
        /// Deterministic: built-ins before user-defined, then lowest UUID string. Used by the picker.
        case preferBuiltIn
        /// First match in fetch order. Preserves the importer's historical behavior exactly.
        case firstFetched
    }

    struct Resolution {
        let definition: ExerciseDefinition
        /// True when this call inserted a new (unsaved) definition the caller may need to roll back.
        let insertedNew: Bool
    }

    /// Existing persisted definition whose normalized name equals `name`'s normalized name.
    static func existingDefinition(
        named name: String,
        in definitions: [ExerciseDefinition],
        policy: MatchPolicy = .preferBuiltIn
    ) -> ExerciseDefinition? {
        let target = ExerciseCatalogMetadata.normalize(name)
        switch policy {
        case .firstFetched:
            // Intentionally no empty-name guard: identical to the importer's previous comparison.
            return definitions.first { ExerciseCatalogMetadata.normalize($0.name) == target }
        case .preferBuiltIn:
            guard !target.isEmpty else { return nil }
            return definitions
                .filter { ExerciseCatalogMetadata.normalize($0.name) == target }
                .sorted { lhs, rhs in
                    if lhs.isUserDefined != rhs.isUserDefined { return !lhs.isUserDefined }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                .first
        }
    }

    /// Normalized find-or-create. Fetches live definitions from `context` (falling back to
    /// `fallback` if the fetch fails) and inserts a new definition only when none matches.
    static func findOrCreate(
        name: String,
        muscleGroup: String,
        isUserDefined: Bool,
        in context: ModelContext,
        fallback: [ExerciseDefinition] = [],
        policy: MatchPolicy = .preferBuiltIn
    ) -> Resolution {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = (try? context.fetch(FetchDescriptor<ExerciseDefinition>())) ?? fallback
        if let existing = existingDefinition(named: trimmed, in: live, policy: policy) {
            return Resolution(definition: existing, insertedNew: false)
        }
        let created = ExerciseDefinition(name: trimmed, muscleGroup: muscleGroup, isUserDefined: isUserDefined)
        context.insert(created)
        return Resolution(definition: created, insertedNew: true)
    }

    /// Throwing variant used by the importer so a failed fetch still surfaces as an error
    /// (identical to its previous behavior). The name is inserted exactly as given.
    static func findOrCreateThrowing(
        name: String,
        muscleGroup: String,
        isUserDefined: Bool,
        in context: ModelContext,
        policy: MatchPolicy
    ) throws -> ExerciseDefinition {
        let all = try context.fetch(FetchDescriptor<ExerciseDefinition>())
        if let existing = existingDefinition(named: name, in: all, policy: policy) {
            return existing
        }
        let created = ExerciseDefinition(name: name, muscleGroup: muscleGroup, isUserDefined: isUserDefined)
        context.insert(created)
        return created
    }
}

/// Maps a catalog pick to the Coach authored-movement shape. Uses the definition UUID string as
/// both key and catalog identity, reuses any choice already authored anywhere in the program
/// under that key verbatim (so name/equipment never conflict across sessions), and never copies
/// this device's local equipment tags into the program.
enum CoachCatalogChoice {
    /// Every authored movement choice in the document: strength exercises and their substitutions.
    static func authoredChoices(in document: CoachPlanDocument) -> [CoachExerciseChoice] {
        document.sessionTemplates.flatMap { template -> [CoachExerciseChoice] in
            guard case let .strength(session) = template else { return [] }
            return authoredChoices(in: session)
        }
    }

    static func authoredChoices(in session: CoachStrengthSession) -> [CoachExerciseChoice] {
        session.exercises.flatMap { [$0.exercise] + ($0.substitutions ?? []) }
    }

    static func choice(definitionID: UUID, name: String, existing: [CoachExerciseChoice]) -> CoachExerciseChoice {
        let key = definitionID.uuidString
        if let reused = existing.first(where: { $0.key == key }) { return reused }
        return CoachExerciseChoice(key: key, name: name, equipment: [], catalogExerciseId: key)
    }

    static func choice(for definition: ExerciseDefinition, existing: [CoachExerciseChoice]) -> CoachExerciseChoice {
        choice(definitionID: definition.id, name: definition.name, existing: existing)
    }
}
