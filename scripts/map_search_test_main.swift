import CoreLocation
import Foundation

// Runs the actual MapSearchService against a virtual clock and a fake geocoder.
// No real time passes and no request leaves the machine.

/// Runs every task on one serial queue, so a fixed number of yields is enough
/// for all work that is not waiting on the virtual clock to finish.
func useSerialExecutor() {
    typealias Original = @convention(thin) (UnownedJob) -> Void
    typealias Hook = @convention(thin) (UnownedJob, Original) -> Void
    guard let symbol = dlsym(dlopen(nil, RTLD_LAZY), "swift_task_enqueueGlobal_hook") else {
        fatalError("this Swift runtime has no enqueue hook")
    }
    symbol.assumingMemoryBound(to: Hook?.self).pointee = { job, _ in MainActor.shared.enqueue(job) }
}

@MainActor
final class VirtualTime {
    nonisolated(unsafe) private(set) var now = ContinuousClock.now
    private let start: ContinuousClock.Instant
    private var sleepers: [(id: UUID, until: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Never>)] = []

    init() { start = now }

    var seconds: Double { (now - start) / .seconds(1) }

    /// Ends early when cancelled, like Task.sleep.
    func sleep(until deadline: ContinuousClock.Instant) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await wait(until: deadline, id: id)
        } onCancel: {
            Task { @MainActor in self.wake(where: { $0.id == id }) }
        }
    }

    /// Ignores cancellation, like a MapKit request that was already sent.
    func wait(until deadline: ContinuousClock.Instant, id: UUID = UUID()) async {
        guard deadline > now else { return }
        await withCheckedContinuation { sleepers.append((id, deadline, $0)) }
    }

    private func wake(where matches: ((id: UUID, until: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Never>)) -> Bool) {
        let due = sleepers.filter(matches)
        sleepers.removeAll(where: matches)
        for sleeper in due { sleeper.continuation.resume() }
    }

    func settle() async { for _ in 0..<400 { await Task.yield() } }

    func advance(_ seconds: Double) async {
        let target = now.advanced(by: .seconds(seconds))
        await settle()
        while let next = sleepers.map(\.until).min(), next <= target {
            now = next
            wake(where: { $0.until <= next })
            await settle()
        }
        now = target
    }
}

/// Keeps values in memory, so the checks leave no preference files behind.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    init(empty: Void) { super.init(suiteName: nil)! }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}

@MainActor
final class World {
    enum Reply { case name, empty, error, never }

    let time = VirtualTime()
    let defaults: UserDefaults = MemoryDefaults(empty: ())
    var reply = Reply.name
    var latency = 0.3
    /// How late the next timers fire, in the order they are set. The system may delay long ones by seconds.
    var timerDelays: [Double] = []
    private(set) var requests: [(at: Double, latitude: Double)] = []
    private(set) var service: MapSearchService!

    init() {
        let time = time
        service = MapSearchService(
            defaults: defaults,
            geocode: { [unowned self] in try await self.answer($0) },
            now: { time.now },
            sleepUntil: { [unowned self] in await time.sleep(until: $0.advanced(by: .seconds(self.nextTimerDelay()))) }
        )
    }

    private func nextTimerDelay() -> Double { timerDelays.isEmpty ? 0 : timerDelays.removeFirst() }

    private func answer(_ coordinate: CLLocationCoordinate2D) async throws -> String? {
        requests.append((time.seconds, coordinate.latitude))
        let reply = reply
        await time.wait(until: time.now.advanced(by: .seconds(reply == .never ? 1e9 : latency)))
        switch reply {
        case .name: return World.name(coordinate)
        case .empty: return ""
        case .error, .never: throw URLError(.notConnectedToInternet)
        }
    }

    nonisolated static func name(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "Place %.4f", coordinate.latitude)
    }

    var saved: [String: String] {
        defaults.dictionary(forKey: "MapSearchService.locationCache") as? [String: String] ?? [:]
    }

    var smallestGap: Double {
        zip(requests.dropFirst(), requests).map { $0.at - $1.at }.min() ?? .infinity
    }
}

/// One appearance of the Runs tab: every row asks at once, and leaving cancels them all.
@MainActor
final class Visit {
    private(set) var names: [Int: (name: String?, at: Double)] = [:]
    private var tasks: [Task<Void, Never>] = []

    init(_ world: World, _ places: [CLLocationCoordinate2D]) {
        let service = world.service!
        for (row, place) in places.enumerated() {
            tasks.append(Task {
                let name = await service.reverseAddressName(near: place)
                self.names[row] = (name, world.time.seconds)
            })
        }
    }

    func leave() { tasks.forEach { $0.cancel() } }
    func leave(row: Int) { tasks[row].cancel() }
    var named: Int { names.values.filter { $0.name != nil }.count }
    var firstNameAt: Double? { names.values.filter { $0.name != nil }.map(\.at).min() }
    var lastNameAt: Double? { names.values.filter { $0.name != nil }.map(\.at).max() }
}

/// The same "random" visits on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64 = 0x9E3779B97F4A7C15
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

func places(_ count: Int, from latitude: Double = 10) -> [CLLocationCoordinate2D] {
    (0..<count).map { .init(latitude: latitude + Double($0) * 0.01, longitude: 20) }
}

@main
@MainActor
enum MapSearchChecks {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: Bool, _ message: String) {
        if condition { passed += 1 } else { failed += 1; print("FAILED: \(message)") }
    }

    static func scenario(_ body: (World) async -> Void) async {
        await body(World())
    }

    static func main() async {
        useSerialExecutor()
        let home = places(1)[0]

        await scenario { world in
            let visit = Visit(world, Array(repeating: home, count: 30))
            await world.time.advance(1)
            check(visit.named == 30 && world.requests.count == 1, "30 runs from one place share one request, sent \(world.requests.count)")
        }

        await scenario { world in
            let visit = Visit(world, places(30))
            await world.time.advance(117)
            check(visit.named == 30, "30 places are named in one visit")
            check(world.requests.map(\.at) == (0..<30).map { Double($0) * 4 }, "requests start exactly 4 s apart")
            check(world.requests.map(\.latitude) == places(30).map(\.latitude), "the newest rows are served first, in order")
        }

        await scenario { world in
            for index in 0..<4 {
                let visit = Visit(world, places(30, from: 20 + Double(index)))
                await world.time.advance(6)
                visit.leave()
            }
            let arrived = world.time.seconds
            let visit = Visit(world, places(3, from: 40))
            await world.time.advance(20)
            check((visit.firstNameAt ?? .infinity) - arrived < 4.5, "abandoned visits do not delay the next one")
            check(world.requests.map(\.at) == (0..<10).map { Double($0) * 4 }, "every turn goes to a row on screen, none is skipped or doubled")
        }

        await scenario { world in
            world.reply = .error
            let offline = Visit(world, places(3))
            await world.time.advance(10)
            offline.leave()
            world.reply = .name
            let arrived = world.time.seconds
            let online = Visit(world, places(3))
            await world.time.advance(20)
            check((online.firstNameAt ?? .infinity) - arrived < 4.5 && online.named == 3, "names appear soon after going back online")
            check(world.smallestGap >= 4, "failed requests still count towards the delay")
        }

        await scenario { world in
            let blocker = Visit(world, places(1, from: 30))
            await world.time.advance(1)
            let visit = Visit(world, [home, home] + places(2, from: 50))
            await world.time.advance(1)
            visit.leave(row: 0)
            visit.leave(row: 2)
            await world.time.settle()
            check(blocker.named == 1 && visit.names[0] != nil && visit.names[2] != nil, "a cancelled row returns immediately")
            await world.time.advance(10)
            check(visit.names[1]?.name == World.name(home), "cancelling one row keeps the request another row waits for")
            check(world.requests.map(\.at) == [0, 4, 8] && visit.names[3]?.name != nil, "a cancelled row's turn goes to the next row")
        }

        await scenario { world in
            world.latency = 3
            let first = Visit(world, [home, home])
            await world.time.advance(1)
            first.leave(row: 0)
            await world.time.advance(3)
            check(first.names[1]?.name == World.name(home) && world.requests.count == 1, "cancelling one row keeps a request already sent")
            let second = Visit(world, places(1, from: 60))
            await world.time.advance(1)
            second.leave()
            await world.time.advance(5)
            let back = Visit(world, places(1, from: 60))
            await world.time.settle()
            check(back.named == 1 && world.requests.count == 2, "a sent request fills the cache after its row left")
        }

        await scenario { world in
            world.latency = 5
            let visit = Visit(world, places(4))
            await world.time.advance(4.5)
            check(world.requests.count == 2, "two requests are in flight before the purge")
            await world.service.clearAll()
            await world.time.advance(60)
            check(world.saved.isEmpty, "a lookup finishing after Delete All Data saves nothing, saved \(world.saved.count)")
            check(world.requests.count == 2 && visit.names.count == 4 && visit.named == 0, "waiting lookups are dropped by the purge")
            let sent = world.requests.count
            let again = Visit(world, places(1))
            await world.time.advance(6)
            check(again.named == 1 && world.requests.count == sent + 1 && world.saved.count == 1, "lookups work normally after the purge")
        }

        await scenario { world in
            let before = Visit(world, places(1))
            await world.time.advance(1)
            await world.service.clearAll()
            let after = Visit(world, places(1))
            await world.time.advance(10)
            check(before.named == 1 && after.named == 1 && world.requests.map(\.at) == [0, 4], "the purge forgets names but not the delay")
        }

        for reply in [World.Reply.empty, .error] {
            await scenario { world in
                world.reply = reply
                let visit = Visit(world, [home])
                await world.time.advance(30)
                check(visit.names.count == 1 && visit.named == 0 && world.requests.count == 1 && world.saved.isEmpty, "a \(reply) reply gives no name and is not repeated in the same visit")
                world.reply = .name
                let later = Visit(world, [home])
                await world.time.advance(1)
                check(later.named == 1, "a \(reply) reply is retried on the next visit")
            }
        }

        await scenario { world in
            world.reply = .never
            let stuck = Visit(world, [home])
            await world.time.advance(1)
            stuck.leave()
            world.reply = .name
            let visit = Visit(world, [home])
            await world.time.advance(5)
            check(visit.named == 1 && world.requests.map(\.at) == [0, 4], "a stuck request does not block the next visit")
        }

        await scenario { world in
            world.latency = 2
            world.reply = .error
            let dropped = Visit(world, [home])
            await world.time.advance(1)
            world.reply = .name
            let visit = Visit(world, [home])
            await world.time.advance(6)
            check(dropped.names[0]?.name == nil && visit.named == 1, "a row that asked mid-request survives that request being dropped")
        }

        await scenario { world in
            world.latency = 10
            let visit = Visit(world, places(5))
            await world.time.advance(26)
            check(visit.named == 5 && world.requests.map(\.at) == [0, 4, 8, 12, 16], "slow replies neither delay nor bunch up requests")
        }

        await scenario { world in
            world.timerDelays = [3]
            let visit = Visit(world, places(3))
            await world.time.advance(20)
            check(visit.named == 3 && world.requests.map(\.at) == [0, 7, 11], "a timer firing late does not bunch up requests, got \(world.requests.map(\.at))")
        }

        await scenario { world in
            var random = SeededRandom()
            let rows = places(300)
            for _ in 0..<60 {
                world.reply = [.name, .name, .error, .empty].randomElement(using: &random)!
                world.latency = [0.3, 2, 10].randomElement(using: &random)!
                let visit = Visit(world, Array(rows.shuffled(using: &random).prefix(30)))
                await world.time.advance(Double.random(in: 0...9, using: &random))
                visit.leave()
                await world.time.settle()
                check(visit.names.count == 30, "every row returns after leaving")
            }
            world.reply = .name
            world.latency = 0.3
            let arrived = world.time.seconds
            let known = world.saved.count
            let visit = Visit(world, rows)
            await world.time.advance(1205)
            check(visit.named == 300, "300 rows are all named after 60 quick visits")
            check((visit.lastNameAt ?? .infinity) - arrived <= Double(300 - known) * 4 + 0.3, "60 quick visits leave no backlog")
            check(world.smallestGap >= 4 - 1e-6, "requests never start less than 4 s apart, got \(world.smallestGap)")
        }

        await scenario { world in
            let known = ["10.0000,20.0000": "Saved by an earlier version"]
            world.defaults.set(known, forKey: "MapSearchService.locationCache")
            let visit = Visit(world, [home])
            await world.time.settle()
            check(visit.names[0]?.name == known.values.first && world.requests.isEmpty, "names saved by earlier versions are used")
            let more = Visit(world, places(405, from: 30))
            await world.time.advance(405 * 4)
            check(more.named == 405 && world.saved.count == 400, "the saved cache is bounded to 400 places, has \(world.saved.count)")
            check(world.saved.allSatisfy { $0.value == "Place \($0.key.prefix(7))" || known[$0.key] == $0.value }, "the saved format is unchanged")
        }

        guard failed == 0 else {
            print("Map search: \(failed) of \(passed + failed) checks failed")
            exit(1)
        }
        print("Map search: \(passed) checks passed")
    }
}
