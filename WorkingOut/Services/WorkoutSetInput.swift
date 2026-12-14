import Foundation

enum WorkoutSetInput {
    // Catalog categories are editable. A saved set keeps the type it was logged with.
    static func isCardio(_ log: ExerciseLog) -> Bool {
        if let type = log.exerciseType?.lowercased(), type == "strength" || type == "cardio" {
            return type == "cardio"
        }
        if log.weight > 0 || log.reps > 1 { return false }
        if log.distance != nil || log.caloriesBurned != nil || log.avgHeartRate != nil { return true }
        let name = log.exerciseName ?? log.exerciseDefinition?.name ?? ""
        let group = ExerciseCatalogMetadata.displayMuscleGroup(
            name: name, storedGroup: log.exerciseDefinition?.muscleGroup ?? ""
        )
        return group.caseInsensitiveCompare("Cardio") == .orderedSame
    }

    static func editableDecimal(_ value: Double?) -> String {
        guard let value else { return "" }
        let text = String(value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    static func decimal(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "٫", with: ".")
        guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func wholeNumber(_ raw: String) -> Int? {
        guard let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), value >= 0 else { return nil }
        return value
    }

    static func positive<T: Numeric & Comparable>(_ value: T?) -> T? {
        guard let value, value > 0 else { return nil }
        return value
    }

    static func weightLabel(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    static func isEmptyCardio(duration: Int, distance: String, calories: String, heartRate: String, notes: String) -> Bool {
        duration == 0 && positive(decimal(distance)) == nil && positive(wholeNumber(calories)) == nil
            && positive(wholeNumber(heartRate)) == nil && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
