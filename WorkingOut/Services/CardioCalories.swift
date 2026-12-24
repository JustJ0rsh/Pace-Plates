import Foundation
import SwiftData

enum CardioCalories {
    static var latestWeight: FetchDescriptor<WeightEntry> {
        var descriptor = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 1
        return descriptor
    }

    static func hasRecordedValue(_ session: RunningSession) -> Bool {
        guard let value = session.calories else { return false }
        return value.isFinite && value > 0
    }

    static func total(for session: RunningSession, weight: WeightEntry?) -> Double {
        if let recorded = session.calories, hasRecordedValue(session) { return recorded }
        guard session.duration.isFinite, session.duration > 0 else { return 0 }
        // Estimate calories using MET based on modality & speed with simple heuristics.
        let hours = max(session.duration / 3600.0, 0.0001)
        let miles = UnitConverter.distance(session.distance, from: session.distanceUnit, to: "mi")
        // Older Settings conversions used 1.60934 km/mi, enough to cross a MET cutoff.
        let mph = (miles / hours * 10_000).rounded() / 10_000
        let met: Double = {
            switch session.activityType {
            case "cycling":
                switch mph {
                case ..<10: return 4.0
                case 10..<12: return 6.0
                case 12..<14: return 8.0
                case 14..<16: return 10.0
                case 16..<19: return 12.0
                default: return 16.0
                }
            case "rowing":
                switch mph { // mph proxy for intensity; rowing usually slower speeds
                case ..<3: return 4.0
                case 3..<4.5: return 7.0
                default: return 10.0
                }
            case "elliptical":
                return 5.5 // moderate effort constant when distance may be 0
            case "stairStepper", "stairClimbing":
                return 8.0 // vigorous effort constant when distance may be 0
            default: // running/walking/hiking
                switch mph {
                case ..<2.5: return 2.5
                case 2.5..<3.0: return 3.3
                case 3.0..<3.5: return 3.8
                case 3.5..<4.0: return 4.3
                case 4.0..<5.0: return 5.0
                case 5.0..<5.5: return 8.3
                case 5.5..<6.0: return 9.0
                case 6.0..<7.0: return 9.8
                case 7.0..<8.0: return 11.0
                case 8.0..<9.0: return 11.8
                case 9.0..<10.0: return 12.8
                default: return 14.5
                }
            }
        }()
        let kg = weight.map { UnitConverter.weight($0.weight, from: $0.weightUnit, to: "kg") } ?? 70
        let minutes = session.duration / 60
        return met * 3.5 * (kg.isFinite && kg > 0 ? kg : 70) / 200 * minutes
    }
}
