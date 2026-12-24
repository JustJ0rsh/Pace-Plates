/// Display-only keys for bundled demonstrations. These never identify a stored exercise.
enum ExerciseIllustrationKey: String, Codable, CaseIterable, Sendable {
    case abWheel, arnoldPress, assistedDip, backExtension, backSquat
    case backTuck, bandChestPress, bandDeadlift, bandPullApart, bandRow
    case bandShoulderPress, bandSquat, barbellBulgarian, barbellCurl, beltSquat, benchDip
    case benchPress, bicepCurl, bicycleCrunch, birdDog, boardPress
    case bodyweightLunge, bodyweightSplitSquat, bodyweightSquat, boxSquat, bridgeHold
    case bulgarianBodyweight, burpee, cableCrunch, cableCurl, cableFly
    case cableLateralRaise, cableOverheadExtension, calfRaise, cardioBike, cardioRow
    case cardioRun, catCow, chainSquat, chairDip, chestFly, chestSupportedRow
    case chinUp, closeGripPress, concentrationCurl, crunch, cycling
    case deadBug, deadlift, declineDumbbellPress, declineFly, declinePress
    case dip, dumbbellDeadlift, dumbbellFloorPress, dumbbellPress, dumbbellRDL
    case dumbbellRow, dumbbellShoulderPress, dumbbellSquat, elliptical, ezBarCurl
    case facePull, farmerCarry, floorPress, flutterKick, freestyleSwim
    case frontRaise, frontSquat, genericBarbell, genericBodyweight, genericCable
    case genericDumbbell, genericKettlebell, genericMachine, genericOther, gluteBridge
    case gluteHamRaise, gobletSquat, goodMorning, hackSquat, hammerCurl
    case hangingKneeRaise, hangingLegRaise, highKnees, highPlank, hipAbduction
    case hipAdduction, hipThrust, inclineDumbbellPress, inclineFly, inclinePress
    case inclinePushUp, jmPress, jogInPlace, jumpLunge, jumpRope
    case jumpSquat, jumpingJack, kettlebellCleanPress, kettlebellGobletSquat, kettlebellSwing
    case kneePushUp, latPulldown, lateralRaise, legCurl, legExtension
    case legPress, legRaise, lightJog, lunge, lyingKneeRaise
    case machineChestPress, machineCurl, machineDeclinePress, machineInclinePress, machineRow
    case machineShoulderPress, mountainClimber, nordicCurl, pecDeck, pikePushUp
    case plank, powerClean, preacherCurl, pullUp, pullUpAssist
    case pushUp, renegadeRow, reverseCurl, reverseFly, reverseHyper
    case reverseLunge, reversePecDeck, reverseWristCurl, romanianDeadlift, ropePushdown
    case row, russianTwist, seatedCableRow, seatedLegCurl, shoulderAbduction
    case shoulderPress, shoulderTap, shrug, sidePlank, singleArmRow
    case sitUp, skullCrusher, smithDeclinePress, smithInclinePress, smithPress
    case smithShoulderPress, smithSquat, speedBenchPress, speedDeadlift, splitSquat
    case splitStance, stairs, standingCalf, standingDumbbellPress, staticSquat, stepUp
    case stepUpBodyweight, superman, tBarRow, thruster, treadmillRun, treadmillWalk, tricepExtension
    case tricepPushdown, uprightRow, vUp, walking, walkingLunge
    case wallPushUp, wallSit, weightedPlank, weightedSitUp, widePushUp
    case woodchop, wristCurl, zercherCarry

    var hasFormPreview: Bool {
        switch self {
        case .genericBarbell, .genericBodyweight, .genericCable, .genericDumbbell,
             .genericKettlebell, .genericMachine, .genericOther: false
        default: true
        }
    }

    static func placeholder(for equipment: ExerciseEquipment) -> Self {
        switch equipment {
        case .barbell: .genericBarbell
        case .dumbbell: .genericDumbbell
        case .kettlebell: .genericKettlebell
        case .cable: .genericCable
        case .machine: .genericMachine
        case .bodyweight: .genericBodyweight
        case .other: .genericOther
        }
    }

    // Canonical names outside the picker and aliases whose movement differs from the
    // entry they search for. A partial word, muscle group or equipment alone isn't a demo.
    static let named: [String: Self] = [
        "ab wheel": .abWheel, "ab wheel rollout": .abWheel, "ab wheel roll out": .abWheel,
        "assisted dip": .assistedDip, "machine assisted dip": .assistedDip,
        "assisted pull up": .pullUpAssist, "machine assisted pull up": .pullUpAssist,
        "back flip": .backTuck, "backflip": .backTuck, "back tuck": .backTuck,
        "band chest press": .bandChestPress, "band press": .bandChestPress,
        "band deadlift": .bandDeadlift, "band pull apart": .bandPullApart,
        "band row": .bandRow, "band shoulder press": .bandShoulderPress, "band squat": .bandSquat,
        "barbell bulgarian split squat": .barbellBulgarian,
        "barbell curl": .barbellCurl, "barbell bicep curl": .barbellCurl, "ez bar curl": .ezBarCurl,
        "barbell floor press": .floorPress, "barbell good morning": .goodMorning,
        "barbell reverse curl": .reverseCurl, "barbell shoulder press": .shoulderPress,
        "belt squat": .beltSquat, "bench dip": .benchDip, "chair dip": .chairDip,
        "bicep curl machine": .machineCurl, "bike ride": .cycling,
        "board press": .boardPress, "3 board press": .boardPress,
        "bodyweight lunge": .bodyweightLunge, "bodyweight step up": .stepUpBodyweight,
        "bodyweight split squat": .bodyweightSplitSquat, "bodyweight bulgarian split squat": .bulgarianBodyweight,
        "box squat": .boxSquat, "box squat with chain": .chainSquat,
        "cable chest fly": .cableFly, "cable crossover": .cableFly, "cable fly": .cableFly,
        "cable overhead tricep extension": .cableOverheadExtension,
        "cable tricep extension": .cableOverheadExtension, "cable tricep pushdown": .tricepPushdown,
        "cable rope pushdown": .ropePushdown, "cable wood chop": .woodchop, "cable woodchopper": .woodchop,
        "cat cow": .catCow, "cat camel": .catCow, "chin up": .chinUp,
        "chest press": .machineChestPress, "close grip barbell bench press": .closeGripPress,
        "curl": .bicepCurl, "decline press": .declinePress, "incline press": .inclinePress,
        "decline barbell press": .declinePress, "decline dumbbell bench press": .declineDumbbellPress,
        "dumbbell bench press": .dumbbellPress, "dumbbell chest fly": .chestFly,
        "dumbbell deadlift": .dumbbellDeadlift, "dumbbell floor press": .dumbbellFloorPress,
        "dumbbell fly": .chestFly, "dumbbell goblet squat": .gobletSquat,
        "dumbbell hammer curl": .hammerCurl, "dumbbell lunge": .lunge,
        "dumbbell overhead press": .dumbbellShoulderPress, "dumbbell overhead tricep extension": .tricepExtension,
        "dumbbell rdl": .dumbbellRDL, "dumbbell romanian deadlift": .dumbbellRDL,
        "dumbbell renegade row": .renegadeRow, "dumbbell shoulder abduction": .lateralRaise,
        "dumbbell shrug": .shrug, "dumbbell split squat": .splitStance, "dumbbell squat": .dumbbellSquat,
        "dumbbell squat to press": .thruster, "dumbbell step up": .stepUp,
        "dumbbell thruster": .thruster, "dumbbell walking lunge": .walkingLunge,
        "farmer walk": .farmerCarry, "dumbbell farmer carry": .farmerCarry,
        "floor press": .floorPress, "forearm plank": .plank,
        "freestyle": .freestyleSwim, "front crawl": .freestyleSwim,
        "ghr": .gluteHamRaise, "glute ham raise": .gluteHamRaise,
        "glute hamstring raise": .gluteHamRaise, "glute bridge hold": .bridgeHold,
        "hanging leg raise": .hangingLegRaise, "hanging knee raise": .hangingKneeRaise,
        "high plank": .highPlank, "hip abduction machine": .hipAbduction, "hip adduction machine": .hipAdduction,
        "incline barbell press": .inclinePress, "incline dumbbell bench press": .inclineDumbbellPress,
        "incline push up": .inclinePushUp, "indoor cycling": .cardioBike,
        "jm press": .jmPress, "jog": .lightJog, "jogging": .lightJog, "jog in place": .jogInPlace,
        "jump lunge": .jumpLunge, "jumping lunge": .jumpLunge, "lunge jump": .jumpLunge,
        "jump squat": .jumpSquat, "squat jump": .jumpSquat, "jumping squat": .jumpSquat,
        "kettlebell clean and press": .kettlebellCleanPress,
        "kneeling cable crunch": .cableCrunch, "landmine row": .tBarRow,
        "lying knee raise": .lyingKneeRaise, "lying leg raise": .legRaise,
        "machine curl": .machineCurl, "nordic curl": .nordicCurl,
        "nordic hamstring curl": .nordicCurl, "nordic hamstring": .nordicCurl,
        "overhead cable extension": .cableOverheadExtension,
        "overhead cable tricep extension": .cableOverheadExtension,
        "overhead tricep extension": .tricepExtension, "pec deck": .pecDeck, "pec deck fly": .pecDeck,
        "pike push up": .pikePushUp, "plank shoulder tap": .shoulderTap, "shoulder tap": .shoulderTap,
        "power clean": .powerClean, "renegade row": .renegadeRow,
        "reverse curl": .reverseCurl, "reverse hyper": .reverseHyper,
        "reverse hyperextension": .reverseHyper, "reverse lunge": .reverseLunge, "reverse pec deck": .reversePecDeck,
        // Version 1.4.1 renamed Romanian Squats to Bulgarian Split Squats.
        "romanian squat": .splitSquat,
        "rope tricep extension": .ropePushdown, "rope pushdown": .ropePushdown,
        "rope tricep pushdown": .ropePushdown, "tricep rope pushdown": .ropePushdown,
        "row": .row, "rowing machine": .cardioRow, "run": .cardioRun,
        "seated leg curl": .seatedLegCurl, "seated hamstring curl": .seatedLegCurl,
        "seated machine row": .machineRow, "seated dumbbell shoulder press": .dumbbellShoulderPress, "shoulder abduction": .shoulderAbduction,
        "shoulder press": .shoulderPress, "single arm row": .singleArmRow,
        "sit up": .sitUp, "smith machine press": .smithPress, "smith squat": .smithSquat,
        "speed bench press": .speedBenchPress, "speed deadlift": .speedDeadlift,
        "split squat": .bodyweightSplitSquat, "stair climber": .stairs, "stairmaster": .stairs,
        "bodyweight calf raise": .standingCalf, "static squat": .staticSquat, "superman hold": .superman,
        "standing dumbbell press": .standingDumbbellPress, "standing dumbbell shoulder press": .standingDumbbellPress,
        "standing dumbbell overhead press": .standingDumbbellPress,
        "treadmill": .treadmillRun, "treadmill run": .treadmillRun, "treadmill running": .treadmillRun,
        "treadmill walk": .treadmillWalk, "treadmill walking": .treadmillWalk,
        "walk": .walking, "weighted plank": .weightedPlank, "weighted sit up": .weightedSitUp,
        "wide push up": .widePushUp, "wide grip push up": .widePushUp,
        "wood chop": .woodchop, "woodchop": .woodchop,
        "zercher carry": .zercherCarry, "zercher carry drill": .zercherCarry
    ]

    // Build the reverse lookup once, outside scrolling and search.
    private static let variants: [Self: [ExerciseEquipment: Self]] = {
        let families: [[ExerciseEquipment: Self]] = [
            [.barbell: .benchPress, .dumbbell: .dumbbellPress, .machine: .machineChestPress],
            [.barbell: .inclinePress, .dumbbell: .inclineDumbbellPress, .machine: .machineInclinePress],
            [.barbell: .declinePress, .dumbbell: .declineDumbbellPress, .machine: .machineDeclinePress],
            [.dumbbell: .chestFly, .machine: .pecDeck, .cable: .cableFly],
            [.barbell: .shoulderPress, .dumbbell: .dumbbellShoulderPress, .machine: .machineShoulderPress],
            [.dumbbell: .bicepCurl, .barbell: .barbellCurl, .cable: .cableCurl, .machine: .machineCurl],
            [.barbell: .row, .dumbbell: .dumbbellRow, .cable: .seatedCableRow, .machine: .machineRow],
            [.barbell: .backSquat, .dumbbell: .dumbbellSquat, .bodyweight: .bodyweightSquat],
            [.bodyweight: .shoulderAbduction, .dumbbell: .lateralRaise, .cable: .cableLateralRaise],
            [.dumbbell: .gobletSquat, .kettlebell: .kettlebellGobletSquat],
            [.barbell: .deadlift, .dumbbell: .dumbbellDeadlift],
            [.barbell: .romanianDeadlift, .dumbbell: .dumbbellRDL],
            [.barbell: .barbellBulgarian, .dumbbell: .splitSquat, .bodyweight: .bulgarianBodyweight],
            [.dumbbell: .splitStance, .bodyweight: .bodyweightSplitSquat],
            [.dumbbell: .stepUp, .bodyweight: .stepUpBodyweight],
            [.bodyweight: .bodyweightLunge, .dumbbell: .lunge],
            [.bodyweight: .pullUp, .machine: .pullUpAssist],
            [.bodyweight: .dip, .machine: .assistedDip],
            [.dumbbell: .tricepExtension, .cable: .cableOverheadExtension],
            [.bodyweight: .standingCalf, .machine: .calfRaise],
            [.bodyweight: .cardioRun, .machine: .treadmillRun],
            [.bodyweight: .walking, .machine: .treadmillWalk],
            [.barbell: .floorPress, .dumbbell: .dumbbellFloorPress],
            [.dumbbell: .reverseFly, .machine: .reversePecDeck],
        ]
        return Dictionary(uniqueKeysWithValues: families.flatMap { family in
            family.values.map { ($0, family) }
        })
    }()

    // Older built-in templates may lack equipment metadata. Never infer a user's gear from a title alone.
    @MainActor static func workoutEquipment(stored: [String]?, isBuiltIn: Bool, title: String) -> [String] {
        if let stored, !stored.isEmpty { return stored }
        guard isBuiltIn else { return [] }
        return BuiltInTemplateLibrary.allTemplates.first { $0.title == title }?.equipment ?? []
    }

    func adapted(to override: ExerciseEquipment?, name: String, workoutEquipment: [String] = []) -> Self {
        // A saved equipment tag may be an old default. Preserve explicitly named variations.
        if let override {
            guard let variant = Self.variants[self]?[override], variant != self else { return self }
            let key = ExerciseCatalogMetadata.canonicalKey(name)
            let explicit = ["dumbbell", "barbell", "kettlebell", "cable", "machine", "bodyweight", "assisted", "air", "treadmill"]
            return ExerciseCatalogMetadata.containsWord(key, anyOf: explicit) ? self : variant
        }

        // Template equipment disambiguates a few shared names. A manually added, explicitly
        // named variation in the same session must still play its own demonstration.
        guard !workoutEquipment.isEmpty else { return self }
        let dumbbells = workoutEquipment.contains("dumbbells")
        let barbell = workoutEquipment.contains("barbell")
        let unloaded = workoutEquipment.contains("bodyweight") && !dumbbells && !barbell
        switch (self, ExerciseCatalogMetadata.canonicalKey(name)) {
        case (.romanianDeadlift, "romanian deadlift"), (.romanianDeadlift, "rdl"):
            return dumbbells && !barbell ? .dumbbellRDL : self
        case (.dumbbellShoulderPress, "dumbbell shoulder press") where dumbbells && !workoutEquipment.contains("bench"):
            return .standingDumbbellPress
        case (.dumbbellRow, "dumbbell row") where !workoutEquipment.contains("bench"): return .singleArmRow
        case (.backSquat, "squat") where unloaded: return .bodyweightSquat
        case (.stepUp, "step up") where unloaded: return .stepUpBodyweight
        case (.splitSquat, "bulgarian split squat"), (.splitSquat, "romanian squat"):
            if unloaded { return .bulgarianBodyweight }
            return barbell && !dumbbells ? .barbellBulgarian : self
        case (.cableOverheadExtension, "tricep extension") where dumbbells && !workoutEquipment.contains("cables"):
            return .tricepExtension
        default: return self
        }
    }
}
