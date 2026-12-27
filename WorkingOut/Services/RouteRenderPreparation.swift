import Foundation
import CoreLocation
import MapKit

/// Pace bucket used to color route polylines. Kept as a plain enum so the
/// preparation work can run off the main actor and the view decides the colors.
enum RoutePaceClass: Sendable {
    case unknown
    case low
    case medium
    case high
}

struct RouteRenderSegment: Sendable {
    let points: [CLLocationCoordinate2D]
    let pace: RoutePaceClass
}

struct RouteRenderParameters: Sendable {
    var mapSimplifyMaxPoints: Int = 700
    var mapSimplifyMinDistanceMeters: Double = 6
    var scale = RouteSpeedScale()
}

struct RouteSpeedScale: Sendable, Equatable {
    private let lower: Double
    private let upper: Double
    private let unit: String?
    private let metersPerSecond: Double

    init(activity: String = "running", metric: Bool = false) {
        switch activity {
        case "cycling":
            (lower, upper) = metric ? (16, 24) : (10, 15)
        case "rowing":
            (lower, upper) = metric ? (5, 8) : (3, 5)
        default:
            (lower, upper) = (1.5, 3)
            unit = nil
            metersPerSecond = 1
            return
        }
        unit = metric ? "km/h" : "mph"
        metersPerSecond = metric ? 1 / 3.6 : 1609.344 / 3600
    }

    var labels: (low: String, medium: String, high: String) {
        guard let unit else { return ("Walk", "Jog", "Run") }
        let a = Int(lower), b = Int(upper)
        return ("≤\(a)", "\(a)–\(b)", ">\(b) \(unit)")
    }

    func classify(metersPerSecond speed: Double) -> RoutePaceClass {
        if speed <= lower * metersPerSecond { return .low }
        if speed <= upper * metersPerSecond { return .medium }
        return .high
    }
}

/// Limits how many marks a line chart draws. Swift Charts lays out every mark on
/// the main thread, and a phone chart is only a few hundred points wide.
enum ChartThinning {
    static let buckets = 150
    static let maximumPoints = buckets * 4 + 2

    /// Keeps the first, lowest, highest and last point of each bucket, in the
    /// original order. Buckets are equal slices of time, so both sides of a pause
    /// survive; if timestamps go backwards they are equal slices of the array.
    static func thin<Point>(_ points: [Point], time: (Point) -> Date, value: (Point) -> Double) -> [Point] {
        guard points.count > maximumPoints else { return points }
        let times = points.map { time($0).timeIntervalSinceReferenceDate }
        let values = points.map(value)
        let span = times[times.count - 1] - times[0]
        let usesTime = span > 0 && span.isFinite && zip(times, times.dropFirst()).allSatisfy { $0 <= $1 }
        func bucket(_ index: Int) -> Int {
            let position = usesTime ? (times[index] - times[0]) / span : Double(index) / Double(points.count)
            return min(Int(position * Double(buckets)), buckets - 1)
        }
        // These set the time axis, and can be interior points when timestamps go backwards.
        let earliest = times.indices.min { times[$0] < times[$1] }!
        let latest = times.indices.max { times[$0] < times[$1] }!

        var kept: [Point] = []
        kept.reserveCapacity(maximumPoints)
        var start = 0
        while start < points.count {
            let current = bucket(start)
            var end = start, lowest = start, highest = start
            while end + 1 < points.count, bucket(end + 1) == current {
                end += 1
                if values[end] < values[lowest] { lowest = end }
                if values[end] > values[highest] { highest = end }
            }
            var indices: Set = [start, lowest, highest, end]
            if (start...end).contains(earliest) { indices.insert(earliest) }
            if (start...end).contains(latest) { indices.insert(latest) }
            kept.append(contentsOf: indices.sorted().map { points[$0] })
            start = end + 1
        }
        return kept
    }
}

/// What the elevation chart draws. The shaded range covers every stored
/// altitude, including points without a timestamp that the line cannot place.
struct ElevationProfile: Sendable {
    let points: [RunCoordinate]
    let start: Date
    let minimum: Double
    let maximum: Double

    init?(_ coordinates: [RunCoordinate]) {
        let plotted = coordinates.filter { $0.altitude != nil && $0.timestamp != nil }
        let altitudes = coordinates.compactMap(\.altitude)
        guard !plotted.isEmpty,
              let start = coordinates.first(where: { $0.timestamp != nil })?.timestamp,
              let minimum = altitudes.min(), let maximum = altitudes.max() else { return nil }
        points = ChartThinning.thin(plotted, time: { $0.timestamp! }, value: { $0.altitude! })
        self.start = start
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// Everything the run detail screen needs, computed from a session's stored route
/// JSON. Decoding and simplifying a long route (thousands of points) is the
/// single largest chunk of synchronous work on the run detail screen, so this
/// is a pure value-in / value-out pipeline that can run on a background task.
struct RouteRenderPreparation: Sendable {
    let decoded: [RunCoordinate]
    let simplified: [CLLocationCoordinate2D]
    let segments: [RouteRenderSegment]
    let elevation: ElevationProfile?

    static let empty = RouteRenderPreparation(decoded: [], simplified: [], segments: [], elevation: nil)

    static func make(
        from locations: Data,
        duration: TimeInterval,
        parameters: RouteRenderParameters = RouteRenderParameters()
    ) -> RouteRenderPreparation {
        guard !locations.isEmpty,
              let decoded = try? JSONDecoder().decode([RunCoordinate].self, from: locations),
              !decoded.isEmpty else {
            return .empty
        }
        let retained = simplifyForMap(decoded, parameters: parameters)
        let simplified = retained.map(\.cl)
        let segments = buildSegments(from: retained, parameters: parameters)
        return RouteRenderPreparation(decoded: decoded, simplified: simplified, segments: segments,
                                      elevation: ElevationProfile(decoded))
    }

    // MARK: - Simplification

    private static func simplifyForMap(
        _ points: [RunCoordinate],
        parameters: RouteRenderParameters
    ) -> [RunCoordinate] {
        guard points.count > 2 else { return points }
        var reduced: [RunCoordinate] = [points[0]]
        reduced.reserveCapacity(min(points.count, parameters.mapSimplifyMaxPoints))
        var last = CLLocation(latitude: points[0].latitude, longitude: points[0].longitude)

        for point in points.dropFirst().dropLast() {
            let current = CLLocation(latitude: point.latitude, longitude: point.longitude)
            if current.distance(from: last) >= parameters.mapSimplifyMinDistanceMeters {
                reduced.append(point)
                last = current
            }
        }
        reduced.append(points[points.count - 1])
        return trimToMaxPoints(reduced, maxPoints: parameters.mapSimplifyMaxPoints)
    }

    private static func trimToMaxPoints(_ points: [RunCoordinate], maxPoints: Int) -> [RunCoordinate] {
        guard points.count > maxPoints, maxPoints > 2 else { return points }
        let first = points[0]
        let last = points[points.count - 1]
        let interiorLimit = maxPoints - 2
        let interiorCount = points.count - 2
        if interiorCount <= interiorLimit { return points }

        var trimmed: [RunCoordinate] = [first]
        trimmed.reserveCapacity(maxPoints)
        let step = Double(interiorCount) / Double(interiorLimit)
        var lastIndex = 0
        for i in 1...interiorLimit {
            let raw = Int((Double(i) * step).rounded(.down))
            let index = min(max(1, raw), points.count - 2)
            if index == lastIndex { continue }
            trimmed.append(points[index])
            lastIndex = index
        }
        trimmed.append(last)
        return trimmed
    }

    // MARK: - Pace segments

    private static func buildSegments(
        from points: [RunCoordinate],
        parameters: RouteRenderParameters
    ) -> [RouteRenderSegment] {
        guard points.count > 1 else { return [] }
        var segments: [RouteRenderSegment] = []
        var currentPace: RoutePaceClass? = nil
        var currentPoints: [CLLocationCoordinate2D] = []

        for i in 0..<(points.count - 1) {
            let a = points[i].cl
            let b = points[i + 1].cl
            let distance = MKMapPoint(a).distance(to: MKMapPoint(b))
            let pace: RoutePaceClass
            if let start = points[i].timestamp, let end = points[i + 1].timestamp,
               end > start, end.timeIntervalSince(start).isFinite {
                pace = parameters.scale.classify(metersPerSecond: distance / end.timeIntervalSince(start))
            } else {
                // Legacy or invalid timing cannot establish a segment's speed.
                pace = .unknown
            }
            if currentPace == nil {
                currentPace = pace
                currentPoints = [a, b]
            } else if pace == currentPace {
                currentPoints.append(b)
            } else {
                if currentPoints.count >= 2, let currentPace {
                    segments.append(RouteRenderSegment(points: currentPoints, pace: currentPace))
                }
                currentPace = pace
                currentPoints = [a, b]
            }
        }
        if currentPoints.count >= 2, let currentPace {
            segments.append(RouteRenderSegment(points: currentPoints, pace: currentPace))
        }
        return segments
    }
}
