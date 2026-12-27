import Foundation
import MapKit
import CoreLocation

// Global throttled reverse geocoder to avoid PlaceRequest throttling.
// Starts requests one at a time, in the order they were asked for, with a
// minimum delay between them. Callers asking for the same place share requests.
actor MapSearchService {
    static let shared = MapSearchService()

    typealias Geocoder = @Sendable (CLLocationCoordinate2D) async throws -> String?

    private struct Waiter {
        let id: UUID
        let coordinate: CLLocationCoordinate2D
        let continuation: CheckedContinuation<String?, Never>
        // The first request sent after this caller asked. Its failure ends the wait.
        var request: Int? = nil
    }

    // Cache by rounded coordinate key to coalesce nearby points
    private var cache: [String: String] = [:]
    private var waiters: [String: [Waiter]] = [:]
    // Places with at least one caller that has no request of its own yet, oldest first.
    private var queue: [String] = []
    private var isDraining = false
    private var requestCount = 0
    private var lastRequestAt: ContinuousClock.Instant? = nil
    // Requests sent before the latest clearAll() must not write to the cache.
    private var cacheGeneration = 0

    private let defaults: UserDefaults
    private let geocode: Geocoder
    // Monotonic, so changing the device clock can neither stall nor bunch up requests.
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async -> Void

    init(
        defaults: UserDefaults = .standard,
        geocode: @escaping Geocoder = { try await MapSearchService.mapKitName(near: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async -> Void = {
            try? await Task.sleep(until: $0, clock: .continuous)
        }
    ) {
        self.defaults = defaults
        self.geocode = geocode
        self.now = now
        self.sleepUntil = sleepUntil
    }

    // Persistent cache using UserDefaults
    private let cacheKey = "MapSearchService.locationCache"
    // Each entry is a rounded coordinate the user has been to. Bounding the map
    // keeps the on-disk location history finite and keeps the UserDefaults
    // dictionary (deserialized on every miss) from growing with each run.
    private let maxPersistentEntries = 400
    private var persistentCache: [String: String] {
        get {
            defaults.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
        }
        set {
            var trimmed = newValue
            if trimmed.count > maxPersistentEntries {
                // Dictionary order is arbitrary, so this evicts an arbitrary subset;
                // evicted names are simply re-resolved on the next lookup.
                let surplusKeys = Array(trimmed.keys.prefix(trimmed.count - maxPersistentEntries))
                for key in surplusKeys {
                    trimmed.removeValue(forKey: key)
                }
            }
            defaults.set(trimmed, forKey: cacheKey)
        }
    }

    /// Drops every cached coordinate-to-place mapping. Called from "Delete All
    /// Data" so the derived location history goes away with the runs it came from.
    /// Lookups still waiting are dropped, and requests already sent are ignored.
    func clearAll() {
        cache.removeAll()
        defaults.removeObject(forKey: cacheKey)
        cacheGeneration += 1
        let dropped = waiters.values.joined()
        waiters.removeAll()
        queue.removeAll()
        for waiter in dropped { waiter.continuation.resume(returning: nil) }
    }

    // Allow up to ~25 requests/minute (minDelay ~2.4s between calls) to stay well under Apple's limits
    // Apple allows ~400 requests per 10 minutes, so we target ~150 requests per 10 minutes for safety
    private let minDelay: TimeInterval = 4.0

    func reverseAddressName(near coordinate: CLLocationCoordinate2D) async -> String? {
        let key = Self.key(for: coordinate)

        // Check in-memory cache first
        if let cached = cache[key] { return cached }

        // Check persistent cache
        if let cached = persistentCache[key] {
            cache[key] = cached // Promote to in-memory cache
            return cached
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                // Queue even when a request for this place is already in flight: it may
                // be stuck or fail. If it answers first, the queued one is never sent.
                waiters[key, default: []].append(
                    Waiter(id: id, coordinate: coordinate, continuation: continuation)
                )
                if !queue.contains(key) { queue.append(key) }
                startDrainingIfNeeded()
            }
        } onCancel: {
            Task { await self.stopWaiting(id, for: key) }
        }
    }

    private func startDrainingIfNeeded() {
        guard !isDraining else { return }
        isDraining = true
        Task { await drainQueue() }
    }

    /// The only place requests start. A slot is used when a request is sent, never
    /// reserved ahead, so callers that leave cost the remaining ones nothing.
    private func drainQueue() async {
        while !queue.isEmpty {
            if let ready = lastRequestAt?.advanced(by: .seconds(minDelay)), now() < ready {
                await sleepUntil(ready)
            } else {
                sendRequest(for: queue.removeFirst())
            }
        }
        isDraining = false
    }

    private func sendRequest(for key: String) {
        guard var callers = waiters[key],
              let coordinate = callers.first(where: { $0.request == nil })?.coordinate else { return }
        requestCount += 1
        let request = requestCount
        for index in callers.indices where callers[index].request == nil {
            callers[index].request = request
        }
        waiters[key] = callers
        lastRequestAt = now()

        let generation = cacheGeneration
        // Not tied to any caller: a request that was sent still fills the cache
        // after everyone who wanted it has left the screen.
        Task {
            let name = try? await geocode(coordinate)
            finish(request, for: key, name: name, generation: generation)
        }
    }

    private func finish(_ request: Int, for key: String, name: String?, generation: Int) {
        guard generation == cacheGeneration else { return }
        let callers = waiters.removeValue(forKey: key) ?? []

        guard let name, !name.isEmpty else {
            // Callers that asked after this request was sent keep their place in the queue.
            let remaining = callers.filter { $0.request != request }
            if !remaining.isEmpty { waiters[key] = remaining }
            for caller in callers where caller.request == request {
                caller.continuation.resume(returning: nil)
            }
            return
        }

        cache[key] = name
        var persistent = persistentCache
        persistent[key] = name
        persistentCache = persistent
        queue.removeAll { $0 == key }
        for caller in callers { caller.continuation.resume(returning: name) }
    }

    private func stopWaiting(_ id: UUID, for key: String) {
        guard var callers = waiters[key],
              let index = callers.firstIndex(where: { $0.id == id }) else { return }
        let caller = callers.remove(at: index)
        waiters[key] = callers.isEmpty ? nil : callers
        if !callers.contains(where: { $0.request == nil }) { queue.removeAll { $0 == key } }
        caller.continuation.resume(returning: nil)
    }

    private static func mapKitName(near coordinate: CLLocationCoordinate2D) async throws -> String? {
        guard let request = MKReverseGeocodingRequest(
            location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        ) else {
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            request.getMapItems { items, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: items?.first?.name)
                }
            }
        }
    }

    private static func key(for coordinate: CLLocationCoordinate2D) -> String {
        // Round to ~11m resolution to reuse addresses for very close points
        let lat = (coordinate.latitude * 10000).rounded() / 10000
        let lon = (coordinate.longitude * 10000).rounded() / 10000
        return String(format: "%.4f,%.4f", lat, lon)
    }
}
