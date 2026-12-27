import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private struct RNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func route(_ count: Int, altitude: (Int) -> Double?, time: (Int) -> Double?) -> [RunCoordinate] {
    (0..<count).map {
        RunCoordinate(latitude: 37 + Double($0) * 0.00003, longitude: -122, altitude: altitude($0),
                      timestamp: time($0).map(origin.addingTimeInterval))
    }
}

/// Largest gap between a stored altitude and the drawn line at that moment.
private func elevationError(_ all: [RunCoordinate], _ kept: [RunCoordinate]) -> Double {
    var segment = 0, worst = 0.0
    for point in all {
        while segment + 2 < kept.count, kept[segment + 1].timestamp! < point.timestamp! { segment += 1 }
        let a = kept[segment], b = kept[segment + 1]
        let width = b.timestamp!.timeIntervalSince(a.timestamp!)
        let fraction = width > 0 ? point.timestamp!.timeIntervalSince(a.timestamp!) / width : 0
        worst = max(worst, abs(a.altitude! + (b.altitude! - a.altitude!) * fraction - point.altitude!))
    }
    return worst
}

@discardableResult
private func check(_ name: String, _ coordinates: [RunCoordinate]) -> [RunCoordinate] {
    let plotted = coordinates.filter { $0.altitude != nil && $0.timestamp != nil }
    guard let profile = ElevationProfile(coordinates) else {
        require(plotted.isEmpty, "\(name): a drawable route lost its chart")
        return []
    }
    require(!plotted.isEmpty, "\(name): chart without drawable points")
    let kept = profile.points
    require(profile.start == coordinates.first { $0.timestamp != nil }!.timestamp, "\(name): start")
    require(profile.minimum == coordinates.compactMap(\.altitude).min(), "\(name): minimum")
    require(profile.maximum == coordinates.compactMap(\.altitude).max(), "\(name): maximum")
    require(kept.count <= ChartThinning.maximumPoints, "\(name): \(kept.count) marks")
    if plotted.count <= ChartThinning.maximumPoints {
        require(kept.map(\.id) == plotted.map(\.id), "\(name): short route changed")
        return kept
    }
    let position = Dictionary(uniqueKeysWithValues: plotted.enumerated().map { ($1.id, $0) })
    let order = kept.map { position[$0.id]! }
    require(zip(order, order.dropFirst()).allSatisfy { $0 < $1 }, "\(name): order")
    require(order.first == 0 && order.last == plotted.count - 1, "\(name): ends")
    require(kept.map { $0.altitude! }.min() == plotted.map { $0.altitude! }.min(), "\(name): lowest point")
    require(kept.map { $0.altitude! }.max() == plotted.map { $0.altitude! }.max(), "\(name): highest point")
    require(kept.map { $0.timestamp! }.min() == plotted.map { $0.timestamp! }.min(), "\(name): time axis start")
    require(kept.map { $0.timestamp! }.max() == plotted.map { $0.timestamp! }.max(), "\(name): time axis end")
    return kept
}

@main
enum ElevationProfileChecks {
    static func main() throws {
        let hills = { (i: Int) -> Double? in 40 + sin(Double(i) / 90) * 12 }
        let everySecond = { (i: Int) -> Double? in Double(i) }
        var cases = 0
        func run(_ name: String, _ coordinates: [RunCoordinate]) -> [RunCoordinate] {
            cases += 1
            return check(name, coordinates)
        }

        require(run("empty", []).isEmpty, "empty route")
        require(run("no altitudes", route(3_600, altitude: { _ in nil }, time: everySecond)).isEmpty, "no altitudes")
        require(run("no timestamps", route(3_600, altitude: hills, time: { _ in nil })).isEmpty, "no timestamps")
        for count in [1, 2, ChartThinning.maximumPoints, ChartThinning.maximumPoints + 1, 2_400, 3_600, 20_000] {
            _ = run("\(count) points", route(count, altitude: hills, time: everySecond))
        }
        _ = run("sparse altitudes", route(3_600, altitude: { $0 % 3 == 0 ? nil : hills($0) }, time: { $0 % 7 == 0 ? nil : Double($0) }))
        _ = run("altitude extremes without a timestamp",
                route(3_600, altitude: { $0 == 9 ? 900 : hills($0) }, time: { $0 == 9 ? nil : Double($0) }))
        _ = run("flat", route(3_600, altitude: { _ in 12 }, time: everySecond))
        _ = run("one timestamp", route(3_600, altitude: hills, time: { _ in 0 }))
        _ = run("reversed", route(3_600, altitude: hills, time: { -Double($0) }))
        _ = run("clock jump", route(3_600, altitude: hills, time: { $0 == 1_801 ? -500 : Double($0) }))
        _ = run("extreme dates", route(3_600, altitude: hills, time: { $0 == 0 ? -.greatestFiniteMagnitude : .greatestFiniteMagnitude }))

        // One-sample peaks and dips survive.
        let spiky = route(20_000, altitude: { $0 == 7_777 ? 300 : $0 == 15_001 ? -80 : hills($0) }, time: everySecond)
        let spikes = Set(run("spikes", spiky).map(\.id))
        require(spikes.contains(spiky[7_777].id) && spikes.contains(spiky[15_001].id), "one-sample peak and dip")

        // Resuming elsewhere after a pause must not slope the line before or after the gap.
        let paused = route(3_600, altitude: { $0 < 1_803 ? 20 : 95 }, time: { Double($0 < 1_803 ? $0 : $0 + 900) })
        let resumed = run("pause", paused)
        let ids = Set(resumed.map(\.id))
        require(ids.contains(paused[1_802].id) && ids.contains(paused[1_803].id), "both sides of a pause")
        require(elevationError(paused, resumed) == 0, "pause keeps the profile exact")

        // Random routes: the line never leaves the altitude range of the time slice it is in.
        var rng = RNG(state: 0x9E37_79B9_7F4A_7C15)
        for index in 0..<400 {
            var clock = 0.0, altitude = 50.0
            let shuffled = index % 4 == 0, gaps = index % 3 == 0
            let points = (0..<Int.random(in: 1...5_000, using: &rng)).map { _ -> RunCoordinate in
                clock += gaps && Int.random(in: 0..<400, using: &rng) == 0 ? 600 : Double.random(in: 0...4, using: &rng)
                altitude += Double.random(in: -1.5...1.5, using: &rng)
                let time = shuffled ? clock + Double.random(in: -30...30, using: &rng) : clock
                return RunCoordinate(latitude: 0, longitude: 0,
                    altitude: Int.random(in: 0..<20, using: &rng) == 0 ? nil : altitude,
                    timestamp: Int.random(in: 0..<20, using: &rng) == 0 ? nil : origin.addingTimeInterval(time))
            }
            let kept = run("random \(index)", points)
            let plotted = points.filter { $0.altitude != nil && $0.timestamp != nil }
            guard !shuffled, plotted.count > ChartThinning.maximumPoints else { continue }
            let first = plotted[0].timestamp!, span = plotted.last!.timestamp!.timeIntervalSince(first)
            let slices = Dictionary(grouping: plotted) {
                min(Int($0.timestamp!.timeIntervalSince(first) / span * Double(ChartThinning.buckets)), ChartThinning.buckets - 1)
            }
            let widest = slices.values.map { $0.map { $0.altitude! }.max()! - $0.map { $0.altitude! }.min()! }.max()!
            require(elevationError(plotted, kept) <= widest + 1e-9, "random \(index): error above one time slice")
        }

        // The full route still reaches the map and splits, and heart rate uses the same limit.
        let long = route(20_000, altitude: hills, time: everySecond)
        let prepared = RouteRenderPreparation.make(from: try JSONEncoder().encode(long), duration: 20_000)
        require(prepared.decoded.count == 20_000, "stored route is not thinned")
        require(prepared.elevation!.points.count <= ChartThinning.maximumPoints, "prepared profile")
        let heart = (0..<20_000).map { (timestamp: origin.addingTimeInterval(Double($0)), bpm: 140 + sin(Double($0) / 40) * 20) }
        let beats = ChartThinning.thin(heart, time: \.timestamp, value: \.bpm)
        require(beats.count <= ChartThinning.maximumPoints && beats.first! == heart.first! && beats.last! == heart.last!
            && beats.map(\.bpm).min() == heart.map(\.bpm).min() && beats.map(\.bpm).max() == heart.map(\.bpm).max(), "heart rate")
        require(ChartThinning.thin(Array(heart.prefix(600)), time: \.timestamp, value: \.bpm).count == 600, "short heart rate")
        print("Elevation profile checks passed (\(cases) routes)")
    }
}
