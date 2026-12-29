import Foundation

enum WatchDefaultCatalog {
    static let muscleGroups: [String] = [
        "Chest", "Back", "Legs", "Shoulders", "Biceps", "Triceps", "Core", "Cardio"
    ]

    static func exercises(weightUnit: String = "lbs") -> [WatchExerciseSummary] {
        let unit = WatchSetPayload.normalizedUnit(weightUnit)
        let isKg = unit == "kg"
        func wt(_ lbs: Double) -> Double {
            guard lbs > 0 else { return 0 }
            if isKg {
                let kg = lbs / 2.20462262185
                return (kg / 2.5).rounded() * 2.5
            }
            return lbs
        }
        return [
            // Chest
            WatchExerciseSummary(name: "Bench Press", muscleGroup: "Chest", lastWeight: wt(135), lastReps: 8, weightUnit: unit),
            WatchExerciseSummary(name: "Incline Dumbbell Press", muscleGroup: "Chest", lastWeight: wt(50), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Dumbbell Press", muscleGroup: "Chest", lastWeight: wt(55), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Machine Chest Press", muscleGroup: "Chest", lastWeight: wt(110), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Cable Chest Fly", muscleGroup: "Chest", lastWeight: wt(30), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Push-Ups", muscleGroup: "Chest", lastWeight: 0, lastReps: 15, weightUnit: unit),
            // Back
            WatchExerciseSummary(name: "Deadlifts", muscleGroup: "Back", lastWeight: wt(185), lastReps: 5, weightUnit: unit),
            WatchExerciseSummary(name: "Barbell Rows", muscleGroup: "Back", lastWeight: wt(115), lastReps: 8, weightUnit: unit),
            WatchExerciseSummary(name: "Lat Pulldowns", muscleGroup: "Back", lastWeight: wt(100), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Seated Cable Rows", muscleGroup: "Back", lastWeight: wt(100), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Dumbbell Rows", muscleGroup: "Back", lastWeight: wt(55), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Pull-Ups", muscleGroup: "Back", lastWeight: 0, lastReps: 8, weightUnit: unit),
            WatchExerciseSummary(name: "Face Pulls", muscleGroup: "Back", lastWeight: wt(35), lastReps: 15, weightUnit: unit),
            // Legs
            WatchExerciseSummary(name: "Squats", muscleGroup: "Legs", lastWeight: wt(155), lastReps: 8, weightUnit: unit),
            WatchExerciseSummary(name: "Romanian Deadlifts", muscleGroup: "Legs", lastWeight: wt(135), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Leg Press", muscleGroup: "Legs", lastWeight: wt(225), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Bulgarian Split Squats", muscleGroup: "Legs", lastWeight: wt(35), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Leg Extensions", muscleGroup: "Legs", lastWeight: wt(90), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Leg Curls", muscleGroup: "Legs", lastWeight: wt(80), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Calf Raises", muscleGroup: "Legs", lastWeight: wt(110), lastReps: 15, weightUnit: unit),
            WatchExerciseSummary(name: "Hip Thrusts", muscleGroup: "Legs", lastWeight: wt(135), lastReps: 10, weightUnit: unit),
            // Shoulders
            WatchExerciseSummary(name: "Military Press", muscleGroup: "Shoulders", lastWeight: wt(85), lastReps: 8, weightUnit: unit),
            WatchExerciseSummary(name: "Dumbbell Shoulder Press", muscleGroup: "Shoulders", lastWeight: wt(40), lastReps: 10, weightUnit: unit),
            WatchExerciseSummary(name: "Lateral Raises", muscleGroup: "Shoulders", lastWeight: wt(20), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Rear Delt Flyes", muscleGroup: "Shoulders", lastWeight: wt(20), lastReps: 15, weightUnit: unit),
            // Biceps
            WatchExerciseSummary(name: "Bicep Curls", muscleGroup: "Biceps", lastWeight: wt(30), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Hammer Curls", muscleGroup: "Biceps", lastWeight: wt(30), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Barbell Curls", muscleGroup: "Biceps", lastWeight: wt(65), lastReps: 10, weightUnit: unit),
            // Triceps
            WatchExerciseSummary(name: "Tricep Pushdowns", muscleGroup: "Triceps", lastWeight: wt(50), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Overhead Tricep Extensions", muscleGroup: "Triceps", lastWeight: wt(40), lastReps: 12, weightUnit: unit),
            WatchExerciseSummary(name: "Dips", muscleGroup: "Triceps", lastWeight: 0, lastReps: 10, weightUnit: unit),
            // Core
            WatchExerciseSummary(name: "Planks", muscleGroup: "Core", lastWeight: 0, lastReps: 1, weightUnit: unit),
            WatchExerciseSummary(name: "Cable Crunches", muscleGroup: "Core", lastWeight: wt(60), lastReps: 15, weightUnit: unit),
            WatchExerciseSummary(name: "Hanging Leg Raises", muscleGroup: "Core", lastWeight: 0, lastReps: 12, weightUnit: unit),
            // Cardio
            WatchExerciseSummary(name: "Treadmill", muscleGroup: "Cardio", lastWeight: 0, lastReps: 1, weightUnit: unit),
            WatchExerciseSummary(name: "Rowing Machine", muscleGroup: "Cardio", lastWeight: 0, lastReps: 1, weightUnit: unit),
            WatchExerciseSummary(name: "Stationary Bike", muscleGroup: "Cardio", lastWeight: 0, lastReps: 1, weightUnit: unit)
        ]
    }

    static func starterTemplates(weightUnit: String = "lbs") -> [WatchTemplateSummary] {
        let unit = WatchSetPayload.normalizedUnit(weightUnit)
        let isKg = unit == "kg"
        func wt(_ lbs: Double) -> Double {
            guard lbs > 0 else { return 0 }
            if isKg {
                return ((lbs / 2.20462262185) / 2.5).rounded() * 2.5
            }
            return lbs
        }
        return [
            WatchTemplateSummary(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
                title: "Push Day",
                isBuiltIn: true,
                exercises: [
                    WatchTemplateExerciseSummary(name: "Bench Press", muscleGroup: "Chest", order: 0, sets: 3, reps: 8, suggestedWeight: wt(135), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Incline Dumbbell Press", muscleGroup: "Chest", order: 1, sets: 3, reps: 10, suggestedWeight: wt(50), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Lateral Raises", muscleGroup: "Shoulders", order: 2, sets: 3, reps: 12, suggestedWeight: wt(20), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Tricep Pushdowns", muscleGroup: "Triceps", order: 3, sets: 3, reps: 12, suggestedWeight: wt(50), weightUnit: unit)
                ]
            ),
            WatchTemplateSummary(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
                title: "Pull Day",
                isBuiltIn: true,
                exercises: [
                    WatchTemplateExerciseSummary(name: "Lat Pulldowns", muscleGroup: "Back", order: 0, sets: 3, reps: 10, suggestedWeight: wt(100), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Seated Cable Rows", muscleGroup: "Back", order: 1, sets: 3, reps: 10, suggestedWeight: wt(100), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Face Pulls", muscleGroup: "Back", order: 2, sets: 3, reps: 15, suggestedWeight: wt(35), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Bicep Curls", muscleGroup: "Biceps", order: 3, sets: 3, reps: 12, suggestedWeight: wt(30), weightUnit: unit)
                ]
            ),
            WatchTemplateSummary(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
                title: "Leg Day",
                isBuiltIn: true,
                exercises: [
                    WatchTemplateExerciseSummary(name: "Squats", muscleGroup: "Legs", order: 0, sets: 3, reps: 8, suggestedWeight: wt(155), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Romanian Deadlifts", muscleGroup: "Legs", order: 1, sets: 3, reps: 10, suggestedWeight: wt(135), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Leg Extensions", muscleGroup: "Legs", order: 2, sets: 3, reps: 12, suggestedWeight: wt(90), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Leg Curls", muscleGroup: "Legs", order: 3, sets: 3, reps: 12, suggestedWeight: wt(80), weightUnit: unit)
                ]
            ),
            WatchTemplateSummary(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
                title: "Full Body",
                isBuiltIn: true,
                exercises: [
                    WatchTemplateExerciseSummary(name: "Squats", muscleGroup: "Legs", order: 0, sets: 3, reps: 8, suggestedWeight: wt(135), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Bench Press", muscleGroup: "Chest", order: 1, sets: 3, reps: 8, suggestedWeight: wt(135), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Barbell Rows", muscleGroup: "Back", order: 2, sets: 3, reps: 8, suggestedWeight: wt(115), weightUnit: unit),
                    WatchTemplateExerciseSummary(name: "Dumbbell Shoulder Press", muscleGroup: "Shoulders", order: 3, sets: 3, reps: 10, suggestedWeight: wt(40), weightUnit: unit)
                ]
            )
        ]
    }
}
