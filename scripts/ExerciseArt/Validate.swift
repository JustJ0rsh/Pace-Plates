import Foundation
import ImageIO
import SwiftData

/// Host-only checks. Run with scripts/run_workout_statistics_checks.py.
enum ExerciseArtChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor static func run() throws -> Int {
        typealias Catalog = ExerciseCatalogMetadata
        typealias Art = ExerciseIllustrationKey
        var checks = 0

        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure(message) }
            checks += 1
        }
        func resolve(_ name: String, _ equipment: ExerciseEquipment? = nil, in workout: [String] = []) -> Art {
            Catalog.resolve(name: name, muscleGroup: "", equipmentOverride: equipment, workoutEquipment: workout).illustration
        }

        for entry in Catalog.entries {
            let key = resolve(entry.name)
            try require(key.hasFormPreview && key == entry.illustration, "Picker mismatch for \(entry.name)")
        }
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = try ModelContainer(for: WorkoutSession.self, ExerciseLog.self, ExerciseDefinition.self,
                                       configurations: configuration)
        let context = store.mainContext
        let custom = ExerciseDefinition(name: " PUSH—UPS ", muscleGroup: "Chest", isUserDefined: true)
        context.insert(custom)
        try ExerciseLibrary.populateInitialExercises(context: context)
        try context.save()
        try ExerciseLibrary.populateInitialExercises(context: context)
        let seeded = try context.fetch(FetchDescriptor<ExerciseDefinition>())
        try require(!context.hasChanges && seeded.contains { $0 === custom && $0.isUserDefined },
                    "Seeding must preserve a matching custom name and be safe to repeat")
        let onDemand: Set<String> = [
            "Hip Adduction", "Hip Abduction", "Kettlebell Swing", "Kettlebell Goblet Squat",
            "Cable Chest Fly", "Kettlebell Clean & Press", "Cable Bicep Curls", "Cable Crunch"
        ]
        let defaults = Catalog.entries.filter { !onDemand.contains($0.name) }
        try require(Set(seeded.map { Catalog.normalize($0.name) }) == Set(defaults.map(\.normalizedName)) &&
                    defaults.count == 111 &&
                    Dictionary(grouping: seeded, by: \.muscleGroup).mapValues(\.count) == [
                        "Legs": 17, "Chest": 19, "Back": 18, "Shoulders": 13, "Biceps": 7,
                        "Triceps": 7, "Forearms": 3, "Core": 14, "Cardio": 13
                    ], "Review the default exercise library when changing catalog membership")
        for aliases in Catalog.searchAliasesByNormalizedName.values {
            for alias in aliases {
                try require(resolve(alias).hasFormPreview, "Unhandled search alias \(alias)")
            }
        }
        for pair in Catalog.launchSynonymMerges {
            try require(resolve(pair.from) == resolve(pair.to), "Different demos across rename of \(pair.from)")
        }
        for (alias, key) in Art.named {
            try require(resolve(alias) == key, "Unreachable demo alias \(alias)")
        }
        var rows = 0
        for template in BuiltInTemplateLibrary.allTemplates {
            let legacy = Art.workoutEquipment(stored: nil, isBuiltIn: true, title: template.title)
            try require(legacy == template.equipment, "Legacy template equipment for \(template.title)")
            try require(Art.workoutEquipment(stored: nil, isBuiltIn: false, title: template.title).isEmpty,
                        "Custom template borrowed equipment from \(template.title)")
            for exercise in template.exercises {
                let key = resolve(exercise.name, in: template.equipment)
                try require(key.hasFormPreview, "\(template.title) lacks \(exercise.name)")
                rows += 1
            }
        }

        let examples: [(String, Art)] = [
            ("Glute Ham Raise", .gluteHamRaise), ("Hyperextensions", .backExtension),
            ("Romanian Squats", .splitSquat), ("Romanian Deadlifts (RDLs)", .romanianDeadlift),
            ("Nordic Curl", .nordicCurl), ("Seated Leg Curls", .seatedLegCurl),
            ("Lying Leg Curl", .legCurl), ("Barbell Curls", .barbellCurl),
            ("Bench Dips", .benchDip), ("Chair Dips", .chairDip), ("Assisted Dips", .assistedDip), ("Dips", .dip),
            ("EZ-Bar Curls", .ezBarCurl), ("DB Step Up", .stepUp),
            ("Back Squat - Set 1", .backSquat), ("Bench Press - Warm-up", .benchPress),
            ("DB RDL", .dumbbellRDL), ("RDL", .romanianDeadlift),
            ("Kettlebell Clean & Press", .kettlebellCleanPress), ("KB Clean and Press", .kettlebellCleanPress),
            ("Side Plank", .sidePlank), ("Dead Bug", .deadBug), ("Bird Dog", .birdDog),
            ("Hanging Leg Raises", .hangingLegRaise), ("Leg Raises", .legRaise),
            ("Burpees", .burpee), ("Stair Climbing", .stairs), ("Swimming", .freestyleSwim),
            ("Treadmill", .treadmillRun), ("Treadmill Walking", .treadmillWalk),
            ("Standing DB Shoulder Press", .standingDumbbellPress), ("Seated Dumbbell Press", .dumbbellShoulderPress),
            ("Back Flips", .backTuck), ("Farmer’s Carry", .farmerCarry)
        ]
        for (name, key) in examples {
            try require(resolve(name) == key, "Expected \(key) for \(name), got \(resolve(name))")
        }

        try require(resolve("Bench Press", .dumbbell) == .dumbbellPress, "Dumbbell equipment override")
        try require(resolve("Goblet Squats", .kettlebell) == .kettlebellGobletSquat, "Kettlebell equipment override")
        try require(resolve("Bicep Curls", .cable) == .cableCurl, "Cable equipment override")
        try require(resolve("Squat", in: ["bodyweight"]) == .bodyweightSquat, "Tabata squat")
        try require(resolve("Romanian Deadlift", in: ["dumbbells"]) == .dumbbellRDL, "Dumbbell RDL")
        try require(resolve("Bulgarian Split Squat", in: ["bodyweight", "chair"]) == .bulgarianBodyweight, "Chair split squat")
        try require(resolve("Step-ups", in: ["bodyweight", "chair"]) == .stepUpBodyweight, "Unloaded step-up")
        try require(resolve("Bulgarian Split Squat", in: ["barbell", "squat_rack"]) == .barbellBulgarian, "Weighted split squat")
        try require(resolve("Tricep Extension", in: ["dumbbells", "barbell"]) == .tricepExtension, "Dumbbell extension")
        try require(resolve("Barbell Squat", in: ["bodyweight"]) == .backSquat, "Explicit barbell squat")
        try require(resolve("Barbell RDL", in: ["dumbbells"]) == .romanianDeadlift, "Explicit barbell RDL")
        try require(resolve("Dumbbell Floor Press", .barbell) == .dumbbellFloorPress, "Explicit dumbbell floor press")
        try require(resolve("Running", .machine) == .treadmillRun, "Treadmill running")
        try require(resolve("Walking", .machine) == .treadmillWalk, "Treadmill walking")
        try require(resolve("Treadmill Run", .bodyweight) == .treadmillRun, "Explicit treadmill")
        try require(resolve("Dumbbell Shoulder Press", in: ["dumbbells"]) == .standingDumbbellPress, "No bench press")
        try require(resolve("Seated Dumbbell Shoulder Press", in: ["dumbbells"]) == .dumbbellShoulderPress, "Seated press")
        try require(resolve("Dumbbell Row", in: ["dumbbells"]) == .singleArmRow, "No bench row")
        try require(resolve("Dumbbell Row", in: ["dumbbells", "bench"]) == .dumbbellRow, "Bench-supported row")
        try require(resolve("Step-ups", .dumbbell, in: ["bodyweight"]) == .stepUp, "Local tag before workout default")
        for equipment in ExerciseEquipment.allCases {
            for name in ["", "Mystery Cardio", "Stone Throw", "My Unknown Bench Press", "Ice Curling"] {
                let key = Catalog.resolve(name: name, muscleGroup: "Cardio", equipmentOverride: equipment).illustration
                try require(key == .placeholder(for: equipment) && !key.hasFormPreview, "Unexpected demo for \(name)")
            }
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("WorkingOut/Resources/ExerciseAnimations")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "webp" }
        let expected = Set(Art.allCases.filter(\.hasFormPreview).map(\.rawValue))
        let actual = Set(files.map { $0.deletingPathExtension().lastPathComponent })
        try require(expected == actual, "Unmatched animations or keys \(actual.symmetricDifference(expected).sorted())")
        var frames = 0
        for file in files {
            frames += try autoreleasepool { try validate(file) }
            checks += 1
        }
        print("Exercise art: \(Catalog.entries.count) catalog entries, \(rows) exercise slots across \(BuiltInTemplateLibrary.allTemplates.count) workouts, \(files.count) demos, \(frames) frames")
        return checks
    }

    private static func validate(_ url: URL) throws -> Int {
        let name = url.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 1 else {
            throw Failure("Unreadable animation \(name)")
        }
        let count = CGImageSourceGetCount(source)
        var first: Data?
        var changes = false
        for i in 0..<count {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                  let timing = props[kCGImagePropertyWebPDictionary] as? [CFString: Any],
                  let delay = timing[kCGImagePropertyWebPUnclampedDelayTime] as? Double, delay >= 0.02,
                  let frame = CGImageSourceCreateImageAtIndex(source, i, nil),
                  frame.width == 256, frame.height == 256,
                  let buffer = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = buffer.data else { throw Failure("Invalid frame \(i) in \(name)") }
            buffer.draw(frame, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            func visible(_ x: Int, _ y: Int) -> Bool { pixels[(256 * y + x) * 4 + 3] != 0 }
            for n in 0..<256 where visible(n, 0) || visible(n, 255) || visible(0, n) || visible(255, n) {
                throw Failure("Cropped artwork in \(name) frame \(i)")
            }
            guard stride(from: 3, to: 256 * 1024, by: 4).contains(where: { pixels[$0] > 0 }) else {
                throw Failure("Empty \(name) frame \(i)")
            }
            if !changes {
                let bytes = Data(bytes: data, count: 256 * 1024)
                if let first { changes = first != bytes } else { first = bytes }
            }
        }
        guard changes else { throw Failure("No visible change in \(name)") }
        return count
    }
}
