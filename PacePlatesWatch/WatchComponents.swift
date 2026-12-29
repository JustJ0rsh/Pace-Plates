import SwiftUI
import WatchKit

enum WatchHaptics {
    @MainActor
    static func play(_ type: WKHapticType) {
        WKInterfaceDevice.current().play(type)
    }
}

enum WatchLayout {
    @MainActor static var compact: Bool { WKInterfaceDevice.current().screenBounds.height <= 200 }
}

enum WatchFormat {
    static func weight(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }

    static func volume(_ value: Double, unit: String) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)))) \(unit)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let (hours, minutes, remainder) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }

    static func set(_ set: WatchSetPayload) -> String {
        if set.exerciseType == "cardio" { return duration(TimeInterval(set.durationSeconds ?? 0)) }
        return load(weight: set.weight, unit: set.weightUnit, reps: set.reps)
    }

    static func load(weight: Double?, unit: String, reps: Int?) -> String {
        let repsText = reps.map { "\($0) rep\($0 == 1 ? "" : "s")" }
        guard let weight, weight > 0 else { return repsText ?? "" }
        let weightText = "\(self.weight(weight)) \(unit)"
        return reps.map { "\(weightText) × \($0)" } ?? weightText
    }

    static func sets(_ count: Int) -> String { "\(count) set\(count == 1 ? "" : "s")" }
}

struct WatchElapsedText: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(WatchFormat.duration(context.date.timeIntervalSince(startedAt)))
                .monospacedDigit()
        }
        .accessibilityLabel("Elapsed time")
    }
}

struct WatchSyncStatusLabel: View {
    let status: WatchWorkoutSyncStatus

    var body: some View {
        switch status {
        case .synced:
            Label("Synced", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .syncing:
            Label("Syncing", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
        case .pendingSync:
            Label("Pending Sync", systemImage: "clock.fill").foregroundStyle(.orange)
        case .failed:
            Label("Retry Needed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

struct WatchConnectionLabel: View {
    @Environment(WatchSessionClient.self) private var client

    var body: some View {
        Label {
            Text(client.isReachable ? "iPhone Connected" : "Offline — Queues on Watch")
        } icon: {
            Image(systemName: client.isReachable ? "iphone" : "iphone.slash")
                .foregroundStyle(client.isReachable ? .green : .secondary)
        }
        .font(.footnote)
        .accessibilityIdentifier("watch.connectionStatus")
    }
}

/// Shared by Home and History so both describe a push the same way.
struct WatchPushButton: View {
    @Environment(WatchWorkoutStore.self) private var store
    @Environment(WatchSessionClient.self) private var client

    var body: some View {
        Button {
            WatchHaptics.play(.click)
            client.pushAllPendingWorkouts()
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text("Push to iPhone").font(.headline)
                    Text("\(store.pendingSyncCount) waiting").font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "arrow.up.circle.fill").foregroundStyle(.orange)
            }
        }
        .accessibilityIdentifier("watch.pushNow")
    }
}
