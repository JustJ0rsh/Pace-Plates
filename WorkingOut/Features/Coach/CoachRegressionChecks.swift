#if DEBUG
import SwiftUI
import SwiftData

struct CoachRegressionChecksView: View {
    @State private var result = "Running Coach checks…"
    var body: some View {
        Text(result).font(.caption).padding().background(.regularMaterial)
            .accessibilityIdentifier("coach.regression.result")
            .task {
                var phase = "storage transitions"
                do {
                    let storageCount = try await CoachStorageTransitionRegressionChecks.run()
                    phase = "execution"
                    let executionCount = try await CoachExecutionRegressionChecks.run()
                    phase = "persistence and backups"
                    let persistenceCount = try await CoachPersistenceRegressionChecks.run() + CoachSavedBackupRegressionChecks.run()
                    phase = "schedule"
                    let scheduleCount = try await CoachScheduleRegressionChecks.run()
                    phase = "calendar"
                    let calendarCount = try WorkoutCalendarPlanRegressionChecks.run()
                    phase = "cloud status"
                    let cloudStatusCount = try await CloudHistorySyncRegressionChecks.run()
                    phase = "cloud restore"
                    let cloudRestoreCount = try await CloudHistoryRestoreWorkflowRegressionChecks.run()
                    phase = "profile units"
                    let profileCount = try UserProfileUnitRegressionChecks.run()
                    phase = "continued history"
                    let continuationCount = try await LocalHistoryContinuationRegressionChecks.run()
                    phase = "retained history"
                    let retainedCount = try await RetainedHistoryRecoveryRegressionChecks.run()
                    result = "Coach checks passed: \(storageCount + executionCount + persistenceCount + scheduleCount + calendarCount + cloudStatusCount + cloudRestoreCount + profileCount + continuationCount + retainedCount)"
                } catch { result = "Coach checks failed: \(phase) — \(error.localizedDescription)" }
            }
    }
}
#endif
