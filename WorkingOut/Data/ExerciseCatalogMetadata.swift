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

enum ExerciseIllustrationKey: String, Codable, Sendable {
    case backSquat
    case bodyweightSquat
    case wallSit
    case smithSquat
    case frontSquat
    case splitSquat
    case deadlift
    case romanianDeadlift
    case goodMorning
    case backExtension
    case gobletSquat
    case hackSquat
    case hipAdduction
    case hipAbduction
    case legCurl
    case legExtension
    case legPress
    case lunge
    case calfRaise
    case hipThrust
    case gluteBridge
    case stepUp
    case benchPress
    case inclinePress
    case declinePress
    case smithPress
    case smithInclinePress
    case smithDeclinePress
    case chestFly
    case inclineFly
    case declineFly
    case pushUp
    case wallPushUp
    case kneePushUp
    case pullUp
    case latPulldown
    case row
    case chestSupportedRow
    case tBarRow
    case facePull
    case uprightRow
    case shoulderPress
    case lateralRaise
    case frontRaise
    case reverseFly
    case shrug
    case bicepCurl
    case preacherCurl
    case concentrationCurl
    case wristCurl
    case tricepPushdown
    case tricepExtension
    case skullCrusher
    case dip
    case plank
    case crunch
    case kettlebellSwing
    case cardioRun
    case cardioBike
    case cardioRow
    case genericBarbell
    case genericDumbbell
    case genericKettlebell
    case genericCable
    case genericMachine
    case genericBodyweight
    case genericOther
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
        CatalogExerciseEntry(name: "Walking Lunges", muscleGroup: "Legs", equipment: .dumbbell, illustration: .lunge),
        CatalogExerciseEntry(name: "Step-Ups", muscleGroup: "Legs", equipment: .dumbbell, illustration: .stepUp),
        CatalogExerciseEntry(name: "Calf Raises", muscleGroup: "Legs", equipment: .machine, illustration: .calfRaise),
        CatalogExerciseEntry(name: "Hip Thrusts", muscleGroup: "Legs", equipment: .barbell, illustration: .hipThrust),
        CatalogExerciseEntry(name: "Glute Bridges", muscleGroup: "Legs", equipment: .bodyweight, illustration: .gluteBridge),
        CatalogExerciseEntry(name: "Wall Sits", muscleGroup: "Legs", equipment: .bodyweight, illustration: .wallSit),
        CatalogExerciseEntry(name: "Kettlebell Swing", muscleGroup: "Legs", equipment: .kettlebell, illustration: .kettlebellSwing, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Kettlebell Goblet Squat", muscleGroup: "Legs", equipment: .kettlebell, illustration: .gobletSquat, isOnDemandCatalogEntry: true),

        // MARK: Chest
        CatalogExerciseEntry(name: "Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .benchPress),
        CatalogExerciseEntry(name: "Incline Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .inclinePress),
        CatalogExerciseEntry(name: "Decline Bench Press", muscleGroup: "Chest", equipment: .barbell, illustration: .declinePress),
        CatalogExerciseEntry(name: "Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .benchPress),
        CatalogExerciseEntry(name: "Incline Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .inclinePress),
        CatalogExerciseEntry(name: "Decline Dumbbell Press", muscleGroup: "Chest", equipment: .dumbbell, illustration: .declinePress),
        CatalogExerciseEntry(name: "Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .pushUp),
        CatalogExerciseEntry(name: "Knee Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .kneePushUp),
        CatalogExerciseEntry(name: "Wall Push-Ups", muscleGroup: "Chest", equipment: .bodyweight, illustration: .wallPushUp),
        CatalogExerciseEntry(name: "Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .chestFly),
        CatalogExerciseEntry(name: "Incline Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .inclineFly),
        CatalogExerciseEntry(name: "Decline Chest Flyes", muscleGroup: "Chest", equipment: .dumbbell, illustration: .declineFly),
        CatalogExerciseEntry(name: "Cable Chest Fly", muscleGroup: "Chest", equipment: .cable, illustration: .chestFly, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .benchPress),
        CatalogExerciseEntry(name: "Incline Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .inclinePress),
        CatalogExerciseEntry(name: "Flat Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .benchPress),
        CatalogExerciseEntry(name: "Decline Machine Chest Press", muscleGroup: "Chest", equipment: .machine, illustration: .declinePress),
        CatalogExerciseEntry(name: "Smith Machine Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithPress),
        CatalogExerciseEntry(name: "Smith Machine Incline Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithInclinePress),
        CatalogExerciseEntry(name: "Smith Machine Decline Bench Press", muscleGroup: "Chest", equipment: .machine, illustration: .smithDeclinePress),

        // MARK: Back
        CatalogExerciseEntry(name: "Deadlifts", muscleGroup: "Back", equipment: .barbell, illustration: .deadlift),
        CatalogExerciseEntry(name: "Romanian Deadlifts", muscleGroup: "Back", equipment: .barbell, illustration: .romanianDeadlift),
        CatalogExerciseEntry(name: "Pull-Ups", muscleGroup: "Back", equipment: .bodyweight, illustration: .pullUp),
        CatalogExerciseEntry(name: "Assisted Pull-Ups", muscleGroup: "Back", equipment: .machine, illustration: .pullUp),
        CatalogExerciseEntry(name: "Lat Pulldowns", muscleGroup: "Back", equipment: .cable, illustration: .latPulldown),
        CatalogExerciseEntry(name: "Seated Cable Rows", muscleGroup: "Back", equipment: .cable, illustration: .row),
        CatalogExerciseEntry(name: "Cable Rows", muscleGroup: "Back", equipment: .cable, illustration: .row),
        CatalogExerciseEntry(name: "Seated Rows", muscleGroup: "Back", equipment: .machine, illustration: .row),
        CatalogExerciseEntry(name: "Machine Rows", muscleGroup: "Back", equipment: .machine, illustration: .row),
        CatalogExerciseEntry(name: "Dumbbell Rows", muscleGroup: "Back", equipment: .dumbbell, illustration: .row),
        CatalogExerciseEntry(name: "Bent Over Rows", muscleGroup: "Back", equipment: .barbell, illustration: .row),
        CatalogExerciseEntry(name: "Barbell Rows", muscleGroup: "Back", equipment: .barbell, illustration: .row),
        CatalogExerciseEntry(name: "T-Bar Row", muscleGroup: "Back", equipment: .barbell, illustration: .tBarRow),
        CatalogExerciseEntry(name: "Chest-Supported Row", muscleGroup: "Back", equipment: .machine, illustration: .chestSupportedRow),
        CatalogExerciseEntry(name: "Face Pulls", muscleGroup: "Back", equipment: .cable, illustration: .facePull),
        CatalogExerciseEntry(name: "Reverse Flyes", muscleGroup: "Back", equipment: .dumbbell, illustration: .reverseFly),
        CatalogExerciseEntry(name: "Good Mornings", muscleGroup: "Back", equipment: .barbell, illustration: .goodMorning),
        CatalogExerciseEntry(name: "Hyperextensions", muscleGroup: "Back", equipment: .bodyweight, illustration: .backExtension),

        // MARK: Shoulders
        CatalogExerciseEntry(name: "Military Press", muscleGroup: "Shoulders", equipment: .barbell, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Dumbbell Shoulder Press", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Machine Shoulder Press", muscleGroup: "Shoulders", equipment: .machine, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Smith Machine Shoulder Press", muscleGroup: "Shoulders", equipment: .machine, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Arnold Press", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .shoulderPress),
        CatalogExerciseEntry(name: "Lateral Raises", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .lateralRaise),
        CatalogExerciseEntry(name: "Lateral Raises (Light)", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .lateralRaise),
        CatalogExerciseEntry(name: "Cable Lateral Raises", muscleGroup: "Shoulders", equipment: .cable, illustration: .lateralRaise),
        CatalogExerciseEntry(name: "Front Raises", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .frontRaise),
        CatalogExerciseEntry(name: "Front Raises (Light)", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .frontRaise),
        CatalogExerciseEntry(name: "Rear Delt Flyes", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .reverseFly),
        CatalogExerciseEntry(name: "Shrugs", muscleGroup: "Shoulders", equipment: .dumbbell, illustration: .shrug),
        CatalogExerciseEntry(name: "Upright Rows", muscleGroup: "Shoulders", equipment: .barbell, illustration: .uprightRow),
        CatalogExerciseEntry(name: "Kettlebell Clean & Press", muscleGroup: "Shoulders", equipment: .kettlebell, illustration: .shoulderPress, isOnDemandCatalogEntry: true),

        // MARK: Biceps
        CatalogExerciseEntry(name: "Bicep Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Dumbbell Bicep Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Machine Bicep Curls", muscleGroup: "Biceps", equipment: .machine, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Hammer Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Preacher Curls", muscleGroup: "Biceps", equipment: .barbell, illustration: .preacherCurl),
        CatalogExerciseEntry(name: "Concentration Curls", muscleGroup: "Biceps", equipment: .dumbbell, illustration: .concentrationCurl),
        CatalogExerciseEntry(name: "Reverse Grip Curls", muscleGroup: "Biceps", equipment: .barbell, illustration: .bicepCurl),
        CatalogExerciseEntry(name: "Cable Bicep Curls", muscleGroup: "Biceps", equipment: .cable, illustration: .bicepCurl, isOnDemandCatalogEntry: true),

        // MARK: Triceps
        CatalogExerciseEntry(name: "Tricep Pushdowns", muscleGroup: "Triceps", equipment: .cable, illustration: .tricepPushdown),
        CatalogExerciseEntry(name: "Tricep Pushdowns (Cable)", muscleGroup: "Triceps", equipment: .cable, illustration: .tricepPushdown),
        CatalogExerciseEntry(name: "Overhead Tricep Extension (Dumbbell)", muscleGroup: "Triceps", equipment: .dumbbell, illustration: .tricepExtension),
        CatalogExerciseEntry(name: "Tricep Extensions", muscleGroup: "Triceps", equipment: .cable, illustration: .tricepExtension),
        CatalogExerciseEntry(name: "Skull Crushers", muscleGroup: "Triceps", equipment: .barbell, illustration: .skullCrusher),
        CatalogExerciseEntry(name: "Close Grip Bench Press", muscleGroup: "Triceps", equipment: .barbell, illustration: .benchPress),
        CatalogExerciseEntry(name: "Dips", muscleGroup: "Triceps", equipment: .bodyweight, illustration: .dip),

        // MARK: Forearms
        CatalogExerciseEntry(name: "Wrist Curls", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .wristCurl),
        CatalogExerciseEntry(name: "Reverse Wrist Curls", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .wristCurl),
        CatalogExerciseEntry(name: "Farmer's Carry", muscleGroup: "Forearms", equipment: .dumbbell, illustration: .shrug),

        // MARK: Core
        CatalogExerciseEntry(name: "Plank", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),
        CatalogExerciseEntry(name: "Side Plank", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),
        CatalogExerciseEntry(name: "Crunches", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Bicycle Crunches", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Dead Bug", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Bird Dog", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),
        CatalogExerciseEntry(name: "Knee Raises", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Leg Raises", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Russian Twists", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Mountain Climbers", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),
        CatalogExerciseEntry(name: "Woodchoppers", muscleGroup: "Core", equipment: .cable, illustration: .crunch),
        CatalogExerciseEntry(name: "Cable Crunch", muscleGroup: "Core", equipment: .cable, illustration: .crunch, isOnDemandCatalogEntry: true),
        CatalogExerciseEntry(name: "Flutter Kicks", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "V-Ups", muscleGroup: "Core", equipment: .bodyweight, illustration: .crunch),
        CatalogExerciseEntry(name: "Cat-Cow Stretch", muscleGroup: "Core", equipment: .bodyweight, illustration: .plank),

        // MARK: Cardio
        CatalogExerciseEntry(name: "Walking", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Light Jogging", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Running", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Stationary Bike", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioBike),
        CatalogExerciseEntry(name: "Cycling", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioBike),
        CatalogExerciseEntry(name: "Elliptical", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Rowing", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioRow),
        CatalogExerciseEntry(name: "Stair Climbing", muscleGroup: "Cardio", equipment: .machine, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Swimming", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Jump Rope", muscleGroup: "Cardio", equipment: .other, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Burpees", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .pushUp),
        CatalogExerciseEntry(name: "High Knees", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
        CatalogExerciseEntry(name: "Jumping Jacks", muscleGroup: "Cardio", equipment: .bodyweight, illustration: .cardioRun),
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
        "seated leg curl": (.machine, .legCurl),
        "lying leg curl": (.machine, .legCurl),
        "leg extension": (.machine, .legExtension),
        "barbell bench press": (.barbell, .benchPress),
        "overhead press": (.barbell, .shoulderPress),
        "ohp": (.barbell, .shoulderPress),
        "lat pulldown": (.cable, .latPulldown),
        "pull up": (.bodyweight, .pullUp),
        "chin up": (.bodyweight, .pullUp),
        "push up": (.bodyweight, .pushUp),
        "hip thrust": (.barbell, .hipThrust),
        "calf raise": (.machine, .calfRaise),
        "kettlebell swings": (.kettlebell, .kettlebellSwing),
    ]

    static var onDemandCatalogEntries: [CatalogExerciseEntry] {
        entries.filter(\.isOnDemandCatalogEntry)
    }

    static func resolve(
        name: String,
        muscleGroup: String,
        equipmentOverride: ExerciseEquipment? = nil
    ) -> (equipment: ExerciseEquipment, illustration: ExerciseIllustrationKey) {
        let key = normalize(name)
        if let entry = byNormalizedName[key] {
            let equipment = equipmentOverride ?? entry.equipment
            return (equipment, entry.illustration)
        }
        if let alias = aliasLookup[key] {
            let equipment = equipmentOverride ?? alias.equipment
            return (equipment, alias.illustration)
        }

        let inferredEquipment = equipmentOverride ?? inferEquipment(fromNormalized: key, muscleGroup: muscleGroup)
        let inferredIllustration = inferIllustration(fromNormalized: key, equipment: inferredEquipment, muscleGroup: muscleGroup)
        return (inferredEquipment, inferredIllustration)
    }

    private static func inferEquipment(fromNormalized key: String, muscleGroup: String) -> ExerciseEquipment {
        if key.contains("kettlebell") || key.hasPrefix("kb ") { return .kettlebell }
        if key.contains("cable") || key.contains("pulldown") || key.contains("pushdown") || key.contains("face pull") { return .cable }
        if key.contains("smith") || key.contains("machine") || key.contains("leg press") || key.contains("hack squat")
            || key.contains("leg curl") || key.contains("leg extension") || key.contains("adduction") || key.contains("abduction")
            || key.contains("elliptical") || key.contains("stationary bike") || key.contains("treadmill") { return .machine }
        if key.contains("dumbbell") || key.hasPrefix("db ") || key.contains("goblet") || key.contains("hammer curl") || key.contains("arnold") { return .dumbbell }
        if key.contains("barbell") || key.hasPrefix("bb ") || key.contains("deadlift") || key.contains("bench press")
            || key.contains("skull crusher") || key.contains("ez bar") || key.contains("good morning") { return .barbell }
        if key.contains("bodyweight") || key.contains("push up") || key.contains("pull up") || key.contains("chin up")
            || key.contains("plank") || key.contains("crunch") || key.contains("burpee") || key.contains("dip")
            || key.contains("wall sit") || key.contains("glute bridge") || key.contains("walking") || key.contains("running") { return .bodyweight }
        if muscleGroup.lowercased() == "core" { return .bodyweight }
        return .other
    }

    private static func inferIllustration(
        fromNormalized key: String,
        equipment: ExerciseEquipment,
        muscleGroup: String
    ) -> ExerciseIllustrationKey {
        if key.contains("split squat") { return .splitSquat }
        if key.contains("goblet") { return .gobletSquat }
        if key.contains("front squat") { return .frontSquat }
        if key.contains("hack squat") { return .hackSquat }
        if key.contains("wall sit") { return .wallSit }
        if key.contains("squat") { return equipment == .bodyweight ? .bodyweightSquat : .backSquat }
        if key.contains("romanian") || key.contains("rdl") { return .romanianDeadlift }
        if key.contains("deadlift") { return .deadlift }
        if key.contains("abduction") { return .hipAbduction }
        if key.contains("adduction") { return .hipAdduction }
        if key.contains("leg curl") || key.contains("hamstring curl") { return .legCurl }
        if key.contains("leg extension") { return .legExtension }
        if key.contains("leg press") { return .legPress }
        if key.contains("lunge") || key.contains("step up") { return .lunge }
        if key.contains("calf") { return .calfRaise }
        if key.contains("glute bridge") { return .gluteBridge }
        if key.contains("hip thrust") { return .hipThrust }
        if key.contains("decline") && key.contains("press") { return .declinePress }
        if key.contains("incline") && key.contains("press") { return .inclinePress }
        if key.contains("bench") || key.contains("chest press") { return .benchPress }
        if key.contains("fly") { return .chestFly }
        if key.contains("push up") { return .pushUp }
        if key.contains("pull up") || key.contains("chin up") { return .pullUp }
        if key.contains("pulldown") { return .latPulldown }
        if key.contains("row") { return .row }
        if key.contains("shoulder press") || key.contains("overhead press") || key.contains("military press") { return .shoulderPress }
        if key.contains("raise") { return .lateralRaise }
        if key.contains("shrug") || key.contains("carry") { return .shrug }
        if key.contains("pushdown") { return .tricepPushdown }
        if key.contains("tricep") || key.contains("skull") { return .tricepExtension }
        if key.contains("dip") { return .dip }
        if key.contains("curl") { return .bicepCurl }
        if key.contains("swing") && equipment == .kettlebell { return .kettlebellSwing }
        if key.contains("plank") { return .plank }
        if key.contains("crunch") || key.contains("sit up") || key.contains("twist") { return .crunch }
        if key.contains("bike") || key.contains("cycl") { return .cardioBike }
        if muscleGroup.lowercased() == "cardio" { return .cardioRun }

        switch equipment {
        case .barbell: return .genericBarbell
        case .dumbbell: return .genericDumbbell
        case .kettlebell: return .genericKettlebell
        case .cable: return .genericCable
        case .machine: return .genericMachine
        case .bodyweight: return .genericBodyweight
        case .other: return .genericOther
        }
    }
}
