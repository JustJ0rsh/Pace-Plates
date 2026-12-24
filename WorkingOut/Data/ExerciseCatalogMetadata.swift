import Foundation

enum ExerciseEquipment: String, CaseIterable, Identifiable, Codable, Sendable {
    case barbell = "Barbell"
    case dumbbell = "Dumbbell"
    case kettlebell = "Kettlebell"
    case cable = "Cable"
    case machine = "Machine"
    case bodyweight = "Bodyweight"
    case other = "Other"

    var id: String { rawValue }
    var displayName: String { rawValue }

    /// Primary filter chips displayed in the picker header.
    static let filterChips: [ExerciseEquipment] = [
        .barbell, .dumbbell, .kettlebell, .cable, .machine, .bodyweight
    ]
}

/// Immutable bundled metadata for catalog exercises. Kept strictly out of SwiftData/CloudKit
/// so browsing, filtering, and illustrations require zero schema migrations or database writes.
struct CatalogExerciseEntry: Identifiable, Sendable {
    let name: String
    let normalizedName: String
    let muscleGroup: String
    let equipment: ExerciseEquipment
    let illustration: ExerciseIllustrationKey
    /// When true, this entry appears in the picker catalog in memory and is only inserted
    /// into SwiftData via normalized find-or-create if the user actually adds it to a workout.
    let isOnDemandCatalogEntry: Bool

    var id: String { normalizedName }

    init(
        name: String,
        muscleGroup: String,
        equipment: ExerciseEquipment,
        illustration: ExerciseIllustrationKey,
        isOnDemandCatalogEntry: Bool = false
    ) {
        self.name = name
        self.normalizedName = WorkoutStatistics.normalizeExerciseName(name)
        self.muscleGroup = muscleGroup
        self.equipment = equipment
        self.illustration = illustration
        self.isOnDemandCatalogEntry = isOnDemandCatalogEntry
    }
}

enum ExerciseCatalogMetadata {
    /// Canonical display order for muscle groups; `"Other"` is included for Coach/imported exercises.
    static let canonicalMuscleGroups: [String] = [
        "Legs", "Chest", "Back", "Shoulders", "Biceps", "Triceps", "Forearms", "Core", "Cardio", "Other"
    ]

    static func sortMuscleGroups(_ groups: [String]) -> [String] {
        let order = Dictionary(uniqueKeysWithValues: canonicalMuscleGroups.enumerated().map { ($0.element.lowercased(), $0.offset) })
        return groups.sorted { lhs, rhs in
            let lRank = order[lhs.lowercased()] ?? Int.max
            let rRank = order[rhs.lowercased()] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    static func normalize(_ name: String) -> String {
        WorkoutStatistics.normalizeExerciseName(name)
    }

    /// Bundled catalog entries covering existing `ExerciseLibrary` names plus curated on-demand additions.
    /// Existing names are never renamed so persisted history and Coach mappings stay intact.
    static let entries: [CatalogExerciseEntry] = [
        // MARK: Legs
        CatalogExerciseEntry(name: "Squats", muscleGroup: "Legs", equipment: .barbell, illustration: .backSquat),
        CatalogExerciseEntry(name: "Front Squats", muscleGroup: "Legs", equipment: .barbell, illustration: .frontSquat),
        CatalogExerciseEntry(name: "Bulgarian Split Squats", muscleGroup: "Legs", equipment: .dumbbell, illustration: .splitSquat),
        CatalogExerciseEntry(name: "Goblet Squats", muscleGroup: "Legs", equipment: .dumbbell, illustration: .gobletSquat),
        CatalogExerciseEntry(name: "Bodyweight Squats", muscleGroup: "Legs", equipment: .bodyweight, illustration: .bodyweightSquat),
        CatalogExerciseEntry(name: "Hack Squat", muscleGroup: "Legs", equipment: .machine, illustration: .hackSquat),
        CatalogExerciseEntry(name: "Smith Machine Squat", muscleGroup: "Legs", equipment: .machine, illustration: .smithSquat),
        CatalogExerciseEntry(name: "Leg Press", muscleGroup: "Legs", equipment: .machine, illustration: .legPress),
        CatalogExerciseEntry(name: "Leg Extensions", muscleGroup: "Legs", equipment: .machine, illustration: .legExtension),
        CatalogExerciseEntry(name: "Leg Curls", muscleGroup: "Legs", equipment: .machine, illustration: .legCurl),
        CatalogExerciseEntry(name: "Hip Adduction", muscleGroup: "Legs", equipment: .machine, illustration: .hipAdduction, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Hip Abduction", muscleGroup: "Legs", equipment: .machine, illustration: .hipAbduction, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Lunges", muscleGroup: "Legs", equipment: .dumbbell, illustration: .lunge),
        CatalogExerciseEntry(name: "Walking Lunges", muscleGroup: "Legs", equipment: .dumbbell, illustration: .walkingLunge),
        CatalogExerciseEntry(name: "Step-Ups", muscleGroup: "Legs", equipment: .dumbbell, illustration: .stepUp),
        CatalogExerciseEntry(name: "Calf Raises", muscleGroup: "Legs", equipment: .machine, illustration: .calfRaise),
        CatalogExerciseEntry(name: "Hip Thrusts", muscleGroup: "Legs", equipment: .barbell, illustration: .hipThrust),
        CatalogExerciseEntry(name: "Glute Bridges", muscleGroup: "Legs", equipment: .bodyweight, illustration: .gluteBridge),
        CatalogExerciseEntry(name: "Wall Sits", muscleGroup: "Legs", equipment: .bodyweight, illustration: .wallSit),
        CatalogExerciseEntry(name: "Kettlebell Swing", muscleGroup: "Legs", equipment: .kettlebell, illustration: .kettlebellSwing, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Kettlebell Goblet Squat", muscleGroup: "Legs", equipment: .kettlebell, illustration: .kettlebellGobletSquat, isOnDemandCatalogEntry: true),

        // MARK: Chest
        CatalogExerciseEntry(name: "Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .benchPress),
        CatalogExerciseEntry(name: "Incline Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .inclinePress),
        CatalogExerciseEntry(name: "Decline Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .declinePress),
        CatalogExerciseEntry(name: "Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .dumbbellPress),
        CatalogExerciseEntry(name: "Incline Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .inclineDumbbellPress),
        CatalogExerciseEntry(name: "Decline Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .declineDumbbellPress),
        CatalogExerciseEntry(name: "Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .pushUp),
        CatalogExerciseEntry(name: "Knee Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .kneePushUp),
        CatalogExerciseEntry(name: "Wall Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .wallPushUp),
        CatalogExerciseEntry(name: "Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .chestFly),
        CatalogExerciseEntry(name: "Incline Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .inclineFly),
        CatalogExerciseEntry(name: "Decline Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .declineFly),
        CatalogExerciseEntry(name: "Cable Chest Fly", muscleGroup: "Chest", equipment: .cable, illustration: .cableFly, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .machineChestPress),
        CatalogExerciseEntry(name: "Incline Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .machineInclinePress),
        CatalogExerciseEntry(name: "Flat Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .machineChestPress),
        CatalogExerciseEntry(name: "Decline Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .machineDeclinePress),
        CatalogExerciseEntry(name: "Smith Machine Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithPress),
        CatalogExerciseEntry(name: "Smith Machine Incline Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithInclinePress),
        CatalogExerciseEntry(name: "Smith Machine Decline Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithDeclinePress),

        // MARK: Back
        CatalogExerciseEntry(name: "Deadlifts", muscleGroup: "Back", equipment: .barbell, illustration: .deadlift),
        CatalogExerciseEntry(name: "Romanian Deadlifts", muscleGroup: "Back", equipment: .barbell, illustration: .romanianDeadlift),
        CatalogExerciseEntry(name: "Pull-Ups", muscleGroup: "Back", equipment: .bodyweight, illustration: .pullUp),
        CatalogExerciseEntry(name: "Assisted Pull-Ups", muscleGroup: "Back", equipment: .machine, illustration: .pullUpAssist),
        CatalogExerciseEntry(name: "Lat Pulldowns", muscleGroup: "Back", equipment: .cable, illustration: .latPulldown),
        CatalogExerciseEntry(name: "Seated Cable Rows", muscleGroup: "Back", equipment: .cable, illustration: .seatedCableRow),
        CatalogExerciseEntry(name: "Cable Rows", muscleGroup: "Back", equipment: .cable, illustration: .seatedCableRow),
        CatalogExerciseEntry(name: "Seated Rows", muscleGroup: "Back", equipment: .machine, illustration: .machineRow),
        CatalogExerciseEntry(name: "Machine Rows", muscleGroup: "Back", equipment: .machine, illustration: .machineRow),
        CatalogExerciseEntry(name: "Dumbbell Rows", muscleGroup: "Back", equipment: .dumbbell, illustration: .dumbbellRow),
        CatalogExerciseEntry(name: "Bent Over Rows", muscleGroup: "Back", equipment: .barbell, illustration: .row),
        CatalogExerciseEntry(name: "Barbell Rows", muscleGroup: "Back", equipment: .barbell, illustration: .row),
        CatalogExerciseEntry(name: "T-Bar Row", muscleGroup: "Back", equipment: .barbell, illustration: .tBarRow),
        CatalogExerciseEntry(name: "Chest-Supported Row", muscleGroup: "Back", equipment: .dumbbell, illustration: .chestSupportedRow),
        CatalogExerciseEntry(name: "Face Pulls", muscleGroup: "Back", equipment: .cable, illustration: .facePull),
        CatalogExerciseEntry(name: "Reverse Flyes", muscleGroup: "Back", equipment: .dumbbell, illustration: .reverseFly),
        CatalogExerciseEntry(name: "Good Mornings", muscleGroup: "Back", equipment: .barbell, illustration: .goodMorning),
        CatalogExerciseEntry(name: "Hyperextensions", muscleGroup: "Back", equipment: .bodyweight, illustration: .backExtension),

        // MARK: Shoulders
        CatalogExerciseEntry(name: "Military Press", muscleGroup: "Shoulders", equipment: .barbell, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Dumbbell Shoulder Press", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .dumbbellShoulderPress),
        CatalogExerciseEntry(name: "Machine Shoulder Press", muscleGroup: "Shoulders", equipment: .machine, illustration: .machineShoulderPress),
        CatalogExerciseEntry(name: "Smith Machine Shoulder Press", muscleGroup: "Shoulders", equipment: .machine, illustration: .smithShoulderPress),
        CatalogExerciseEntry(name: "Arnold Press", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .arnoldPress),
        CatalogExerciseEntry(name: "Lateral Raises", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .lateralRaise),
        CatalogExerciseEntry(name: "Lateral Raises (Light)", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .lateralRaise),
        CatalogExerciseEntry(name: "Cable Lateral Raises", muscleGroup: "Shoulders", equipment: .cable, illustration: .cableLateralRaise),
        CatalogExerciseEntry(name: "Front Raises", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .frontRaise),
        CatalogExerciseEntry(name: "Front Raises (Light)", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .frontRaise),
        CatalogExerciseEntry(name: "Rear Delt Flyes", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .reverseFly),
        CatalogExerciseEntry(name: "Shrugs", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .shrug),
        CatalogExerciseEntry(name: "Upright Rows", muscleGroup: "Shoulders", equipment: .barbell, illustration: .uprightRow),
        CatalogExerciseEntry(name: "Kettlebell Clean & Press", muscleGroup: "Shoulders", equipment: .kettlebell, illustration: .kettlebellCleanPress, isOnDemandCatalogEntry: true),

        // MARK: Biceps
        CatalogExerciseEntry(name: "Bicep Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Dumbbell Bicep Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Machine Bicep Curls", muscleGroup: "Biceps", equipment: .machine, illustration: .machineCurl),
        CatalogExerciseEntry(name: "Hammer Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .hammerCurl),
        CatalogExerciseEntry(name: "Preacher Curls", muscleGroup: "Biceps", equipment: .barbell, illustration: .preacherCurl),
        CatalogExerciseEntry(name: "Concentration Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .concentrationCurl),
        CatalogExerciseEntry(name: "Reverse Grip Curls", muscleGroup: "Biceps", equipment: .barbell, illustration: .reverseCurl),
        CatalogExerciseEntry(name: "Cable Bicep Curls", muscleGroup: "Biceps", equipment: .cable, illustration: .cableCurl, isOnDemandCatalogEntry: true),

        // MARK: Triceps
        CatalogExerciseEntry(name: "Tricep Pushdowns", muscleGroup: "Triceps", equipment: .cable, illustration: .tricepPushdown),
        CatalogExerciseEntry(name: "Tricep Pushdowns (Cable)", muscleGroup: "Triceps", equipment: .cable, illustration: .tricepPushdown),
        CatalogExerciseEntry(name: "Overhead Tricep Extension (Dumbbell)", muscleGroup: "Triceps", equipment: .dumbbell, illustration: .tricepExtension),
        CatalogExerciseEntry(name: "Tricep Extensions", muscleGroup: "Triceps", equipment: .cable, illustration: .cableOverheadExtension),
        CatalogExerciseEntry(name: "Skull Crushers", muscleGroup: "Triceps", equipment: .barbell, illustration: .skullCrusher),
        CatalogExerciseEntry(name: "Close Grip Bench Press", muscleGroup: "Triceps", equipment: .barbell, illustration: .closeGripPress),
        CatalogExerciseEntry(name: "Dips", muscleGroup: "Triceps", equipment: .bodyweight, illustration: .dip),

        // MARK: Forearms
        CatalogExerciseEntry(name: "Wrist Curls", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .wristCurl),
        CatalogExerciseEntry(name: "Reverse Wrist Curls", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .reverseWristCurl),
        CatalogExerciseEntry(name: "Farmer's Carry", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .farmerCarry),

        // MARK: Core
        CatalogExerciseEntry(name: "Plank", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),
        CatalogExerciseEntry(name: "Side Plank", muscleGroup: "Core", equipment: .bodyweight, illustration: .sidePlank),
        CatalogExerciseEntry(name: "Crunches", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Bicycle Crunches", muscleGroup: "Core", equipment: .bodyweight, illustration: .bicycleCrunch),
        CatalogExerciseEntry(name: "Dead Bug", muscleGroup: "Core", equipment: .bodyweight, illustration: .deadBug),
        CatalogExerciseEntry(name: "Bird Dog", muscleGroup: "Core", equipment: .bodyweight, illustration: .birdDog),
        CatalogExerciseEntry(name: "Knee Raises", muscleGroup: "Core", equipment: .bodyweight, illustration: .hangingKneeRaise),
        CatalogExerciseEntry(name: "Leg Raises", muscleGroup: "Core", equipment: .bodyweight, illustration: .legRaise),
        CatalogExerciseEntry(name: "Russian Twists", muscleGroup: "Core", equipment: .bodyweight, illustration: .russianTwist),
        CatalogExerciseEntry(name: "Mountain Climbers", muscleGroup: "Core", equipment: .bodyweight, illustration: .mountainClimber),
        CatalogExerciseEntry(name: "Woodchoppers", muscleGroup: "Core", equipment: .cable, illustration: .woodchop),
        CatalogExerciseEntry(name: "Cable Crunch", muscleGroup: "Core", equipment: .cable, illustration: .cableCrunch, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Flutter Kicks", muscleGroup: "Core", equipment: .bodyweight, illustration: .flutterKick),
        CatalogExerciseEntry(name: "V-Ups", muscleGroup: "Core", equipment: .bodyweight, illustration: .vUp),
        CatalogExerciseEntry(name: "Cat-Cow Stretch", muscleGroup: "Core", equipment: .bodyweight, illustration: .catCow),

        // MARK: Cardio
        CatalogExerciseEntry(name: "Walking", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .walking),
        CatalogExerciseEntry(name: "Light Jogging", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .lightJog),
        CatalogExerciseEntry(name: "Running", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Stationary Bike", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioBike),
        CatalogExerciseEntry(name: "Cycling", muscleGroup: "Cardio", equipment: .machine, illustration: .cycling),
        CatalogExerciseEntry(name: "Elliptical", muscleGroup: "Cardio", equipment: .machine, illustration: .elliptical),
        CatalogExerciseEntry(name: "Rowing", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioRow),
        CatalogExerciseEntry(name: "Stair Climbing", muscleGroup: "Cardio", equipment: .machine, illustration: .stairs),
        CatalogExerciseEntry(name: "Swimming", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .freestyleSwim),
        CatalogExerciseEntry(name: "Jump Rope", muscleGroup: "Cardio", equipment: .other, illustration: .jumpRope),
        CatalogExerciseEntry(name: "Burpees", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .burpee),
        CatalogExerciseEntry(name: "High Knees", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .highKnees),
        CatalogExerciseEntry(name: "Jumping Jacks", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .jumpingJack),
    ]

    private static let byNormalizedName: [String: CatalogExerciseEntry] = {
        var map: [String: CatalogExerciseEntry] = [:]
        for entry in entries where map[entry.normalizedName] == nil {
            map[entry.normalizedName] = entry
        }
        return map
    }()

    /// Additional normalized aliases for common user-created or imported names.
    private static let aliasLookup: [String: (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey)] = [
        "barbell back squat": (.barbell, .backSquat),
        "back squat": (.barbell, .backSquat),
        "barbell squat": (.barbell, .backSquat),
        "barbell front squat": (.barbell, .frontSquat),
        "front squat": (.barbell, .frontSquat),
        "bulgarian split squat": (.dumbbell, .splitSquat),
        "deadlift": (.barbell, .deadlift),
        "barbell deadlift": (.barbell, .deadlift),
        "romanian deadlift": (.barbell, .romanianDeadlift),
        "rdl": (.barbell, .romanianDeadlift),
        "goblet squat": (.dumbbell, .gobletSquat),
        "leg curl": (.machine, .legCurl),
        "seated leg curl": (.machine, .seatedLegCurl),
        "lying leg curl": (.machine, .legCurl),
        "leg extension": (.machine, .legExtension),
        "barbell bench press": (.barbell, .benchPress),
        "overhead press": (.barbell, .shoulderPress),
        "ohp": (.barbell, .shoulderPress),
        "lat pulldown": (.cable, .latPulldown),
        "pull up": (.bodyweight, .pullUp),
        "chin up": (.bodyweight, .chinUp),
        "push up": (.bodyweight, .pushUp),
        "hip thrust": (.barbell, .hipThrust),
        "calf raise": (.machine, .calfRaise),
        "kettlebell swings": (.kettlebell, .kettlebellSwing),
        "barbell curl": (.barbell, .barbellCurl),
        "barbell bicep curl": (.barbell, .barbellCurl),
        "ez bar curl": (.barbell, .ezBarCurl),
        "abductor": (.machine, .hipAbduction),
        "adductor": (.machine, .hipAdduction),
        "hip abductor": (.machine, .hipAbduction),
        "hip adductor": (.machine, .hipAdduction),
        "seated abductor": (.machine, .hipAbduction),
        "seated adductor": (.machine, .hipAdduction),
        "seated hip abductor": (.machine, .hipAbduction),
        "seated hip adductor": (.machine, .hipAdduction),
        "leg abductor": (.machine, .hipAbduction),
        "leg adductor": (.machine, .hipAdduction),
        "outer thigh": (.machine, .hipAbduction),
        "inner thigh": (.machine, .hipAdduction),
        "outer thigh machine": (.machine, .hipAbduction),
        "inner thigh machine": (.machine, .hipAdduction),
    ]

    /// Strips read-only workout template suffixes like `" - Set 1"` or `" - Warm-up"` for lookup.
    private static func stripTemplateSuffix(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(
            of: #"\s*-\s*(set\s*\d+|warm[\s-]*up|working\s*set\s*\d*)$"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return trimmed
        }
        return String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var onDemandCatalogEntries: [CatalogExerciseEntry] {
        entries.filter(\.isOnDemandCatalogEntry)
    }

    static func resolve(
        name: String,
        muscleGroup: String,
        equipmentOverride: ExerciseEquipment? = nil,
        workoutEquipment: [String] = []
    ) -> (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey) {
        let baseName = stripTemplateSuffix(name)
        let key = normalize(baseName)
        let exact = byNormalizedName[key]
        let alias = aliasLookup[key]
        let entry = exact ?? (alias == nil ? catalogEntry(matching: baseName) : nil)
        // Keep the existing equipment rules. Prefill, strength scoring and identity use these too.
        let equipment = equipmentOverride ?? entry?.equipment ?? alias?.equipment
            ?? inferEquipment(fromNormalized: key, muscleGroup: muscleGroup)
        let motion = exact?.illustration ?? ExerciseIllustrationKey.named[canonicalKey(normalized: key)]
            ?? alias?.illustration ?? entry?.illustration
        guard let motion else { return (equipment, .placeholder(for: equipment)) }
        return (equipment, motion.adapted(to: equipmentOverride, name: baseName, workoutEquipment: workoutEquipment))
    }

    private static func inferEquipment(fromNormalized key: String, muscleGroup: String) -> ExerciseEquipment {
        if key.contains("kettlebell") || containsWord(key, anyOf: ["kb", "kbs"]) { return .kettlebell }
        if key.contains("band") || key.contains("banded") { return .other }
        if key.contains("cable") || key.contains("pulldown") || key.contains("pushdown") || key.contains("face pull") { return .cable }
        if key.contains("dumbbell") || containsWord(key, anyOf: ["db", "dbs"]) || key.contains("goblet") || key.contains("hammer curl") || key.contains("arnold") { return .dumbbell }
        if key.contains("smith") || key.contains("machine") || key.contains("pec deck") || key.contains("leg press") || key.contains("hack squat")
            || key.contains("leg curl") || key.contains("leg extension")
            || (!key.contains("shoulder") && (key.contains("adduction") || key.contains("abduction") || key.contains("adductor") || key.contains("abductor") || key.contains("inner thigh") || key.contains("outer thigh")))
            || key.contains("elliptical") || key.contains("stationary bike") || key.contains("treadmill") { return .machine }
        if key.contains("barbell") || containsWord(key, anyOf: ["bb"]) || key.contains("deadlift") || key.contains("bench press")
            || key.contains("skull crusher") || key.contains("ez bar") || key.contains("good morning") { return .barbell }
        if key.contains("bodyweight") || key.contains("air squat") || key.contains("push up") || key.contains("pull up") || key.contains("chin up")
            || key.contains("plank") || key.contains("crunch") || key.contains("burpee") || key.contains("dip")
            || key.contains("wall sit") || key.contains("glute bridge") || key.contains("nordic") || key.contains("glute ham")
            || key.contains("walking") || key.contains("running") { return .bodyweight }
        if muscleGroup.lowercased() == "core" { return .bodyweight }
        return .other
    }

    /// True when `key` (already normalized: lowercase, single-spaced) contains any of `words` as whole words.
    static func containsWord(_ key: String, anyOf words: [String]) -> Bool {
        let tokens = Set(key.split(separator: " ").map(String.init))
        return words.contains { tokens.contains($0) }
    }

    // MARK: - Canonical aliases & near-duplicate detection (pure, read-only)

    /// Token expansions applied before singularization (shorthand and glued compound words).
    private static let tokenExpansions: [String: String] = [
        "db": "dumbbell", "dbs": "dumbbell", "bb": "barbell", "kb": "kettlebell", "kbs": "kettlebell",
        "pullup": "pull up", "pullups": "pull up", "pushup": "push up", "pushups": "push up",
        "chinup": "chin up", "chinups": "chin up", "situp": "sit up", "situps": "sit up",
        "stepup": "step up", "stepups": "step up", "skullcrusher": "skull crusher", "skullcrushers": "skull crusher",
        "flye": "fly", "flyes": "fly", "flies": "fly", "triceps": "tricep", "biceps": "bicep",
        "deadlifts": "deadlift", "hyperextension": "hyperextension"
    ]

    /// Singularizes one token conservatively ("presses" → "press", "crunches" → "crunch", "rows" → "row").
    private static func singularize(_ token: String) -> String {
        if token.count <= 2 { return token }
        for suffix in ["sses", "ches", "shes", "xes"] where token.hasSuffix(suffix) {
            return String(token.dropLast(2))
        }
        if token.hasSuffix("ies"), token.count > 4 { return String(token.dropLast(3)) + "y" }
        if token.hasSuffix("ss") || token.hasSuffix("us") { return token }
        if token.hasSuffix("s") { return String(token.dropLast()) }
        return token
    }

    /// Canonical comparison key: normalized, shorthand expanded (`db`/`bb`/`kb`), glued words split
    /// (`pullup`), possessive `s` dropped, and every token singularized. Never persisted.
    static func canonicalKey(_ name: String) -> String {
        canonicalKey(normalized: normalize(name))
    }

    private static func canonicalKey(normalized: String) -> String {
        guard !normalized.isEmpty else { return "" }
        var tokens: [String] = []
        for raw in normalized.split(separator: " ").map(String.init) {
            if raw == "s" { continue } // "farmer's" → "farmer s"
            let expanded = tokenExpansions[raw] ?? raw
            for part in expanded.split(separator: " ").map(String.init) {
                tokens.append(singularize(part))
            }
        }
        return tokens.joined(separator: " ")
    }

    /// Common gym shorthand and alternate names mapped to the existing catalog entry name.
    /// Keys are canonical keys; targets must be names present in `entries`.
    private static let aliasToEntryName: [String: String] = [
        "rdl": "Romanian Deadlifts",
        "romanian deadlift rdl": "Romanian Deadlifts",
        "barbell rdl": "Romanian Deadlifts",
        "ohp": "Military Press",
        "overhead press": "Military Press",
        "barbell overhead press": "Military Press",
        "standing barbell press": "Military Press",
        "back squat": "Squats",
        "barbell squat": "Squats",
        "barbell back squat": "Squats",
        "barbell front squat": "Front Squats",
        "bench": "Bench Press",
        "flat bench": "Bench Press",
        "flat bench press": "Bench Press",
        "barbell bench press": "Bench Press",
        "barbell bench": "Bench Press",
        "incline bench": "Incline Bench Press",
        "decline bench": "Decline Bench Press",
        "dumbbell bench press": "Dumbbell Press",
        "dumbbell bench": "Dumbbell Press",
        "dumbbell chest press": "Dumbbell Press",
        "dumbbell row": "Dumbbell Rows",
        "one arm dumbbell row": "Dumbbell Rows",
        "single arm dumbbell row": "Dumbbell Rows",
        "barbell row": "Barbell Rows",
        "bent over barbell row": "Bent Over Rows",
        "lat pulldown": "Lat Pulldowns",
        "pulldown": "Lat Pulldowns",
        "pull up": "Pull-Ups",
        "push up": "Push-Ups",
        "dip": "Dips",
        "tricep pushdown": "Tricep Pushdowns",
        "rope pushdown": "Tricep Pushdowns (Cable)",
        "skull crusher": "Skull Crushers",
        "hamstring curl": "Leg Curls",
        "seated leg curl": "Leg Curls",
        "lying leg curl": "Leg Curls",
        "quad extension": "Leg Extensions",
        "hip adductor": "Hip Adduction",
        "adductor": "Hip Adduction",
        "adductor machine": "Hip Adduction",
        "seated adductor": "Hip Adduction",
        "seated hip adductor": "Hip Adduction",
        "leg adductor": "Hip Adduction",
        "inner thigh": "Hip Adduction",
        "inner thigh machine": "Hip Adduction",
        "hip abductor": "Hip Abduction",
        "abductor": "Hip Abduction",
        "abductor machine": "Hip Abduction",
        "seated abductor": "Hip Abduction",
        "seated hip abductor": "Hip Abduction",
        "leg abductor": "Hip Abduction",
        "outer thigh": "Hip Abduction",
        "outer thigh machine": "Hip Abduction",
        "air squat": "Bodyweight Squats",
        "barbell deadlift": "Deadlifts",
        "standing calf raise": "Calf Raises",
        "barbell hip thrust": "Hip Thrusts",
        "farmer walk": "Farmer's Carry",
        "farmer carry": "Farmer's Carry",
        "back extension": "Hyperextensions",
        "hyperextension": "Hyperextensions",
        "rear delt fly": "Rear Delt Flyes",
        "reverse fly": "Reverse Flyes",
        "dumbbell lateral raise": "Lateral Raises",
        "side raise": "Lateral Raises",
        "dumbbell front raise": "Front Raises",
        "kettlebell swing": "Kettlebell Swing",
        "hanging leg raise": "Leg Raises",
        "hanging knee raise": "Knee Raises",
        "dumbbell shoulder press": "Dumbbell Shoulder Press",
        "seated dumbbell press": "Dumbbell Shoulder Press",
        "dumbbell curl": "Dumbbell Bicep Curls",
        "barbell curl": "Bicep Curls",
        "cable curl": "Cable Bicep Curls",
        "treadmill": "Running",
        "bike": "Stationary Bike",
        "rower": "Rowing",
        "erg": "Rowing",
        "jump roping": "Jump Rope"
    ]

    private static let entriesByCanonicalKey: [String: CatalogExerciseEntry] = {
        var map: [String: CatalogExerciseEntry] = [:]
        for entry in entries {
            let key = canonicalKey(entry.name)
            if map[key] == nil { map[key] = entry }
        }
        return map
    }()

    private static let entryByName: [String: CatalogExerciseEntry] = {
        var map: [String: CatalogExerciseEntry] = [:]
        for entry in entries where map[entry.name] == nil { map[entry.name] = entry }
        return map
    }()

    /// Canonical alias search terms per catalog entry (normalized name keyed), used by picker search.
    static let searchAliasesByNormalizedName: [String: [String]] = {
        var map: [String: [String]] = [:]
        for (alias, target) in aliasToEntryName {
            guard let entry = entryByName[target] else { continue }
            map[entry.normalizedName, default: []].append(alias)
        }
        return map.mapValues { $0.sorted() }
    }()

    /// Bundled catalog entry that `name` refers to: exact normalized match first, then the
    /// plural/shorthand-insensitive canonical key, then a known alias. Pure lookup; never writes.
    static func catalogEntry(matching name: String) -> CatalogExerciseEntry? {
        let baseName = stripTemplateSuffix(name)
        let normalized = normalize(baseName)
        guard !normalized.isEmpty else { return nil }
        if let exact = byNormalizedName[normalized] { return exact }
        let canonical = canonicalKey(normalized: normalized)
        if let byCanonical = entriesByCanonicalKey[canonical] { return byCanonical }
        if let target = aliasToEntryName[canonical], let entry = entryByName[target] { return entry }
        return nil
    }

    /// Keep the full name for equality and search. Only catalog lookup strips template suffixes.
    struct NameKey {
        let normalized: String
        let canonical: String
        let entry: CatalogExerciseEntry?
        private let aliases: [String]

        init(_ rawName: String) {
            normalized = normalize(rawName)
            canonical = canonicalKey(normalized: normalized)
            entry = catalogEntry(matching: rawName)
            aliases = searchAliasesByNormalizedName[entry?.normalizedName ?? normalized] ?? []
        }

        func isNearDuplicate(of candidate: NameKey) -> Bool {
            guard !candidate.canonical.isEmpty else { return false }
            if canonical == candidate.canonical { return true }
            guard let target = candidate.entry else { return false }
            return entry?.normalizedName == target.normalizedName
        }

        /// Name keys match substrings, while aliases such as "rdl" match prefixes only.
        func matches(normalizedQuery: String, canonicalQuery: String) -> Bool {
            if normalizedQuery.isEmpty || normalized.contains(normalizedQuery) { return true }
            guard !canonicalQuery.isEmpty else { return false }
            return canonical.contains(canonicalQuery) || aliases.contains { $0.hasPrefix(canonicalQuery) }
        }
    }

    /// Built with the picker row so edits and local overrides update the searchable display values.
    struct PickerKeys {
        let name: NameKey
        private let group: String
        private let equipment: String

        init(name: String, muscleGroup: String, equipment: ExerciseEquipment) {
            self.name = NameKey(name)
            group = normalize(muscleGroup)
            self.equipment = normalize(equipment.displayName)
        }

        func matches(normalizedQuery: String, canonicalQuery: String) -> Bool {
            name.matches(normalizedQuery: normalizedQuery, canonicalQuery: canonicalQuery)
                || group.contains(normalizedQuery) || equipment.contains(normalizedQuery)
        }
    }

    static func searchMatches(query: String, name: String) -> Bool {
        NameKey(name).matches(normalizedQuery: normalize(query), canonicalQuery: canonicalKey(query))
    }

    /// Existing names that `candidate` is a near-duplicate of: same canonical key (ignoring plurals,
    /// `db`/`bb`/`kb` shorthand and punctuation) or the same resolved catalog entry/alias.
    /// Returned in the order provided. Pure; callers decide what to do with the result.
    static func nearDuplicates(of candidate: String, among existingNames: [String]) -> [String] {
        let canonical = canonicalKey(candidate)
        guard !canonical.isEmpty else { return [] }
        let candidateEntry = catalogEntry(matching: candidate)?.normalizedName
        return existingNames.filter { existing in
            if canonicalKey(existing) == canonical { return true }
            if let candidateEntry, catalogEntry(matching: existing)?.normalizedName == candidateEntry { return true }
            return false
        }
    }

    /// Body mass and assistance are not lifted loads for Game Center records.
    static func qualifiesForStrengthScore(_ log: ExerciseLog, equipmentOverride: ExerciseEquipment?) -> Bool {
        let name = log.exerciseName ?? log.exerciseDefinition?.name ?? ""
        let key = normalize(name)
        guard !key.isEmpty, !WorkoutStatistics.isAssistanceExerciseName(key),
              log.loadBasis?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "assistance" else { return false }
        let group = log.exerciseDefinition?.muscleGroup ?? ""
        let equipment = resolve(name: name, muscleGroup: group, equipmentOverride: equipmentOverride).equipment
        if equipment == .bodyweight {
            return WorkoutStatistics.isRecognizedExternalLoadBasis(log.loadBasis)
        }
        return true
    }

    /// Bodyweight movements whose new sets are prefilled with the user's latest body weight:
    /// exactly the exercises the catalog resolves to `.bodyweight` equipment (honoring a
    /// device-local equipment tag). Assistance movements never qualify (their entered weight is a
    /// counterweight), and neither do cardio entries such as Burpees or Running.
    static func usesBodyweightPrefill(
        name: String,
        muscleGroup: String = "",
        equipmentOverride: ExerciseEquipment? = nil
    ) -> Bool {
        let normalized = normalize(name)
        guard !normalized.isEmpty else { return false }
        if WorkoutStatistics.isAssistanceExerciseName(normalized) { return false }
        let trimmedGroup = muscleGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unknown group falls back to the catalog entry's group so cardio entries stay excluded.
        let group = trimmedGroup.isEmpty ? (catalogEntry(matching: name)?.muscleGroup ?? "") : trimmedGroup
        if group.caseInsensitiveCompare("Cardio") == .orderedSame { return false }
        return resolve(name: name, muscleGroup: group, equipmentOverride: equipmentOverride).equipment == .bodyweight
    }

    /// A name is usable only if it contains at least one letter or number, so punctuation-only
    /// names ("---", "!!!") can never become an exercise whose normalized key is empty.
    static func isUsableExerciseName(_ name: String) -> Bool {
        !normalize(name).isEmpty
    }

    // MARK: - Launch-time synonym merges (read-only mirror)

    /// Read-only mirror of the exact-name merges performed at launch by
    /// `PersistenceController.unifySynonymousExerciseDefinitions()`. Used only to warn before a
    /// user creates a custom exercise that would be merged into a built-in on the next launch.
    /// Keep in sync with that function; this list never drives any data mutation.
    static let launchSynonymMerges: [(from: String, to: String, muscleGroup: String)] = [
        (from: "Flat Bench Press", to: "Bench Press", muscleGroup: "Chest"),
        (from: "Incline Bench", to: "Incline Bench Press", muscleGroup: "Chest"),
        (from: "Romanian Deadlifts (RDLs)", to: "Romanian Deadlifts", muscleGroup: "Back"),
        (from: "Rows", to: "Barbell Rows", muscleGroup: "Back")
    ]

    /// The launch-time merge that would apply to `name`. Matches exactly like the launch merge's
    /// predicate (`name == from && muscleGroup == group`, case-sensitive) on the trimmed name, so
    /// "rows" or "Rows" in Chest is never flagged. A `nil` muscle group matches any group.
    static func launchSynonymMerge(forName name: String, muscleGroup: String? = nil)
        -> (from: String, to: String, muscleGroup: String)? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return launchSynonymMerges.first { merge in
            trimmed == merge.from && (muscleGroup == nil || merge.muscleGroup == muscleGroup)
        }
    }

    /// Muscle group to *display* for a persisted definition. Empty or `"Other"` groups that match a
    /// catalog entry or alias (e.g. an imported "Hip Adduction") display under the catalog group.
    /// Also regroups unambiguous hip/thigh abductor & adductor records stored under Shoulders/Delts.
    /// Display-only: the stored record is never mutated.
    static func displayMuscleGroup(name: String, storedGroup: String) -> String {
        let baseName = stripTemplateSuffix(name)
        let normalized = normalize(baseName)
        let trimmed = storedGroup.trimmingCharacters(in: .whitespacesAndNewlines)

        let isUnambiguousHipAbductionAdduction = !normalized.contains("shoulder")
            && !normalized.contains("delt")
            && (normalized.contains("abductor") || normalized.contains("adductor")
                || normalized.contains("hip abduction") || normalized.contains("hip adduction")
                || normalized.contains("inner thigh") || normalized.contains("outer thigh"))
        if isUnambiguousHipAbductionAdduction,
           trimmed.isEmpty
            || trimmed.caseInsensitiveCompare("Other") == .orderedSame
            || trimmed.caseInsensitiveCompare("Shoulders") == .orderedSame
            || trimmed.caseInsensitiveCompare("Delts") == .orderedSame {
            return "Legs"
        }

        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Other") == .orderedSame {
            if let entry = catalogEntry(matching: baseName) { return entry.muscleGroup }
            if normalized.contains("glute ham") || containsWord(normalized, anyOf: ["ghr"]) || normalized.contains("nordic") {
                return "Legs"
            }
            return "Other"
        }
        if let canonical = canonicalMuscleGroups.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return canonical
        }
        return trimmed
    }
}
