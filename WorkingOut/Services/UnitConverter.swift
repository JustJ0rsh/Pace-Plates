import Foundation

enum UnitConverter {
    static func weight(_ value: Double, from sourceUnit: String, to targetUnit: String) -> Double {
        if sourceUnit == targetUnit { return value }
        guard let from = massUnit(for: sourceUnit), let to = massUnit(for: targetUnit) else {
            return value
        }
        return Measurement(value: value, unit: from).converted(to: to).value
    }

    static func distance(_ value: Double, from sourceUnit: String, to targetUnit: String) -> Double {
        if sourceUnit == targetUnit { return value }
        guard let from = lengthUnit(for: sourceUnit), let to = lengthUnit(for: targetUnit) else {
            return value
        }
        return Measurement(value: value, unit: from).converted(to: to).value
    }

    static func canonicalWeightUnit(_ unit: String) -> String {
        massUnit(for: unit) == .kilograms ? "kg" : "lbs"
    }

    static func canonicalDistanceUnit(_ unit: String) -> String {
        lengthUnit(for: unit) == .kilometers ? "km" : "mi"
    }

    // Run stats and split markers use whole miles or kilometers, even for restored meter rows.
    static func runDistance(_ value: Double, unit: String) -> (value: Double, unit: String) {
        switch lengthUnit(for: unit) {
        case .meters: return (value / 1000, "km")
        case .kilometers: return (value, "km")
        case .miles: return (value, "mi")
        default: return (value, unit)
        }
    }

    private static func massUnit(for unit: String) -> UnitMass? {
        switch unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "kg", "kgs", "kilogram", "kilograms":
            return .kilograms
        case "lb", "lbs", "pound", "pounds":
            return .pounds
        default:
            return nil
        }
    }

    private static func lengthUnit(for unit: String) -> UnitLength? {
        switch unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "m", "meter", "meters", "metre", "metres":
            return .meters
        case "km", "kilometer", "kilometers":
            return .kilometers
        case "mi", "mile", "miles":
            return .miles
        default:
            return nil
        }
    }
}
