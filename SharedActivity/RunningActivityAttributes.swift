import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct RunningActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var startDate: Date
        var duration: TimeInterval
        var distanceMeters: Double
        var paceSecondsPerUnit: Double?
        var distanceUnit: String // "km" or "mi"
        var isPaused: Bool
        var timerReferenceDate: Date // Date() - duration; used by Text(date, style: .timer)

        // Computed properties for display
        var distanceInUnits: Double {
            distanceUnit == "km" ? distanceMeters / 1000.0 : distanceMeters / 1609.34
        }

        var formattedDuration: String {
            let hours = Int(duration) / 3600
            let minutes = (Int(duration) % 3600) / 60
            let seconds = Int(duration) % 60

            if hours > 0 {
                return String(format: "%d:%02d:%02d", hours, minutes, seconds)
            } else {
                return String(format: "%02d:%02d", minutes, seconds)
            }
        }

        var formattedPace: String {
            guard let pace = paceSecondsPerUnit, pace > 0 && pace.isFinite else {
                return "--:--"
            }
            let mins = Int(pace / 60)
            let secs = Int(pace.truncatingRemainder(dividingBy: 60))
            return String(format: "%d:%02d", mins, secs)
        }

        var formattedDistance: String {
            String(format: "%.2f", distanceInUnits)
        }
    }

    // Keep the original title field so activities already on the Lock Screen still decode.
    let title: String
    let activityType: String?

    init(activityType: String) {
        self.activityType = activityType
        title = Self.presentation(for: activityType).title
    }

    var presentation: (title: String, label: String, symbol: String) {
        Self.presentation(for: activityType ?? title)
    }

    private static func presentation(for type: String) -> (title: String, label: String, symbol: String) {
        switch type {
        case "walking", "Active Walk": return ("Active Walk", "Walking", "figure.walk")
        case "hiking", "Active Hike": return ("Active Hike", "Hiking", "figure.hiking")
        case "cycling", "cycle", "bike", "biking": return ("Active Ride", "Cycling", "bicycle")
        case "rowing", "row": return ("Active Row", "Rowing", "figure.rower")
        case "running", "Active Run": return ("Active Run", "Running", "figure.run")
        default: return ("Active Workout", "Workout", "figure.mixed.cardio")
        }
    }
}
