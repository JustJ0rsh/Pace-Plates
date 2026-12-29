import Foundation
import SwiftData
import SQLite3

// Host-only adapters: no notification service, Health service, or user store.
@MainActor final class UNUserNotificationCenter {
    static let fixture = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { fixture }
    func removePendingNotificationRequests(withIdentifiers: [String]) {}
}
@MainActor enum WearableWorkoutInboxService {
    static var localDataPurgeGeneration = UUID()
    static func isCurrentLocalDataPurgeGeneration(_ value: UUID, context: ModelContext) -> Bool {
        value == localDataPurgeGeneration
    }
}

@main struct CoachRepositoryTests {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CoachRepositoryChecks-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.store")
        // Same composition as the app's coachSchema; the runner generates
        // PersistenceController.legacyModelTypes from the production source.
        let schema = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.configurationName,
            schema: schema, url: url, cloudKitDatabase: .none)])
        var checks = 0
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure(message) }
            checks += 1
        }
        func fresh() -> ModelContext { let c = ModelContext(container); c.autosaveEnabled = false; return c }
        func repository() -> CoachRepository { CoachRepository(context: fresh()) }
        func document(_ id: String, revision: Int = 1) -> CoachPlanDocument {
            var value = CoachPlanDocument(programId: id, title: "Fixture \(id)", goal: "Preserve reviewed plans",
                phases: [.init(id: "phase", title: "Phase", advanceMode: .scheduled)],
                sessionTemplates: [.recovery(.init(id: "mobility", title: "Mobility", instructions: "Gentle mobility"))],
                weekPatterns: [.init(id: "pattern", title: "Week", slots: [.init(id: "first", dayOffset: 0, sessionTemplateId: "mobility")])],
                weeks: [.init(id: "week", phaseId: "phase", weekPatternId: "pattern")])
            value.revision = revision
            return value
        }
        func digest() throws -> [String: [String]] {
            var database: OpaquePointer?
            guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else { throw Failure("snapshot open") }
            defer { sqlite3_close(database) }
            func query(_ sql: String) throws -> [[String]] {
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure("snapshot query") }
                defer { sqlite3_finalize(statement) }
                var rows: [[String]] = []
                var status = sqlite3_step(statement)
                while status == SQLITE_ROW {
                    rows.append((0..<sqlite3_column_count(statement)).map { column in
                        switch sqlite3_column_type(statement, column) {
                        case SQLITE_NULL: return "null"
                        case SQLITE_INTEGER: return "int:\(sqlite3_column_int64(statement, column))"
                        case SQLITE_FLOAT: return "float:\(sqlite3_column_double(statement, column).bitPattern)"
                        case SQLITE_BLOB:
                            let count = Int(sqlite3_column_bytes(statement, column))
                            return "blob:" + (sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: count).base64EncodedString() } ?? "")
                        default: return "text:" + String(cString: sqlite3_column_text(statement, column))
                        }
                    })
                    status = sqlite3_step(statement)
                }
                guard status == SQLITE_DONE else { throw Failure("snapshot step") }
                return rows
            }
            let tables = try query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
            var result: [String: [String]] = [:]
            for table in tables {
                let name = table[0].dropFirst(5).description
                result[name] = try query("SELECT * FROM \"\(name.replacingOccurrences(of: "\"", with: "\"\""))\"").map { row in
                    String(data: try! JSONEncoder().encode(row), encoding: .utf8)!
                }.sorted()
            }
            return result
        }
        let start = Date()
        let first = try await repository().importPlan(document: document("first"), startDate: start,
            activate: true, activationReview: .init(activePlanID: nil))
        try require(try fresh().fetch(FetchDescriptor<TrainingPlan>()).first { $0.id == first }?.status == "active", "reviewed empty state starts first plan")
        let dashboard = try repository().today(on: start)
        try require(dashboard.plan?.id == first && dashboard.today.count == 1, "repository dashboard reads the active schedule")
        try checkScheduleDisplay(require)
        try checkPlanPage(require)
        let second = try await repository().importPlan(document: document("second"), startDate: start, activate: true)
        var before = try digest()
        do {
            _ = try await repository().importPlan(document: document("stale"), startDate: start,
                activate: true, activationReview: .init(activePlanID: first))
            throw Failure("stale review accepted")
        } catch CoachRepositoryError.activationReviewChanged { checks += 1 }
        try require(try digest() == before, "stale active review leaves every database value unchanged")
        do {
            _ = try await repository().importPlan(document: document("stale-none"), startDate: start,
                activate: true, activationReview: .init(activePlanID: nil))
            throw Failure("stale empty review accepted")
        } catch CoachRepositoryError.activationReviewChanged { checks += 1 }
        try require(try digest() == before, "stale empty review leaves every database value unchanged")
        let incoming = try await repository().importPlan(document: document("incoming"), startDate: start,
            activate: true, activationReview: .init(activePlanID: second))
        var plans = try fresh().fetch(FetchDescriptor<TrainingPlan>())
        try require(plans.filter { $0.status == "active" }.map(\.id) == [incoming], "matching review activates exactly one plan")
        try require(plans.first { $0.id == first }?.status == "paused" && plans.first { $0.id == second }?.status == "paused", "previous plans retain paused history")
        let duplicate = fresh()
        let old = try duplicate.fetch(FetchDescriptor<TrainingPlan>()).first { $0.id == first }!
        old.status = "active"; try duplicate.save()
        before = try digest()
        do {
            _ = try await repository().importPlan(document: document("ambiguous"), startDate: start,
                activate: true, activationReview: .init(activePlanID: incoming))
            throw Failure("multiple active plans accepted")
        } catch CoachRepositoryError.activationReviewChanged { checks += 1 }
        try require(try digest() == before, "ambiguous active state leaves every database value unchanged")
        old.status = "paused"; try duplicate.save()
        let draftID = try await repository().importPlan(document: document("draft"), startDate: start, activate: false)
        let draft = try fresh().fetch(FetchDescriptor<TrainingPlan>()).first { $0.id == draftID }!
        let revision = draft.currentRevisionID, updated = draft.updatedAt, occurrenceID = draft.sessions!.first!.id
        try repository().moveSession(id: occurrenceID, to: start.addingTimeInterval(86_400))
        before = try digest()
        let replayID = try await repository().importPlan(document: document("draft", revision: 2), startDate: start,
            activate: true, replacingDraftID: draftID, expectedRevisionID: revision, expectedDraftUpdatedAt: updated,
            activationReview: .init(activePlanID: incoming))
        try require(replayID == draftID, "unchanged-content replay keeps the existing draft identity")
        try require(try digest() == before, "unchanged-content replay does not mutate schedule or active plan")
        var updatedDraft = document("draft", revision: 2)
        updatedDraft.title += " revised"
        do {
            _ = try await repository().importPlan(document: updatedDraft, startDate: start,
                activate: true, replacingDraftID: draftID, expectedRevisionID: revision, expectedDraftUpdatedAt: updated,
                activationReview: .init(activePlanID: incoming))
            throw Failure("stale timestamp accepted")
        } catch CoachRepositoryError.revisionConflict { checks += 1 }
        try require(try digest() == before, "new active-plan review does not bypass old stale-draft protection")
        let currentDraft = try fresh().fetch(FetchDescriptor<TrainingPlan>()).first { $0.id == draftID }!
        do {
            _ = try await repository().importPlan(document: updatedDraft, startDate: start,
                activate: true, replacingDraftID: draftID, expectedRevisionID: revision, expectedDraftUpdatedAt: currentDraft.updatedAt,
                activationReview: .init(activePlanID: second))
            throw Failure("current draft bypassed stale active review")
        } catch CoachRepositoryError.activationReviewChanged { checks += 1 }
        try require(try digest() == before, "current draft cannot bypass stale activation protection")
        let revised = try await repository().importPlan(document: updatedDraft, startDate: start,
            activate: true, replacingDraftID: draftID, expectedRevisionID: revision, expectedDraftUpdatedAt: currentDraft.updatedAt,
            activationReview: .init(activePlanID: incoming))
        try require(revised == draftID, "matching current reviews replace the same draft identity")
        plans = try fresh().fetch(FetchDescriptor<TrainingPlan>())
        try require(plans.filter { $0.status == "active" }.map(\.id) == [draftID] && plans.count == 4, "matching retry activates once with no duplicate rejected plans")
        let removed = fresh()
        let occurrence = try removed.fetch(FetchDescriptor<PlannedSession>()).first { $0.plan?.id == draftID }!
        occurrence.completionProvenance = "removed_by_reviewed_revision"; try removed.save()
        before = try digest()
        do { try repository().markSession(id: occurrence.id, status: .skipped); throw Failure("removed occurrence skipped") }
        catch CoachRepositoryError.invalidValue { checks += 1 }
        try require(try digest() == before, "removed skip changes no stored values")
        do { _ = try repository().beginExecution(occurrenceID: occurrence.id); throw Failure("removed occurrence started") }
        catch CoachRepositoryError.invalidValue { checks += 1 }
        try require(try digest() == before, "removed start creates no execution or edits")
        occurrence.completionProvenance = nil; try removed.save()
        let execution = try repository().beginExecution(occurrenceID: occurrence.id)
        let resumed = try repository().beginExecution(occurrenceID: occurrence.id)
        try require(execution.id == resumed.id && (try fresh().fetchCount(FetchDescriptor<CoachSessionExecution>())) == 1,
                    "valid occurrence starts once and resumes the same execution")
        // A plan synced from another device names a revision this store lacks.
        let localPlan = try fresh().fetch(FetchDescriptor<TrainingPlan>()).first { $0.id == draftID }!
        try require(try !repository().isFromAnotherDevice(localPlan), "a plan whose revision is here is local")
        let synced = fresh()
        let remote = TrainingPlan(title: "Synced", goal: "From another device", source: "coach", status: "draft", startDate: start)
        remote.currentRevisionID = UUID()
        synced.insert(remote); try synced.save()
        before = try digest()
        try require(try repository().isFromAnotherDevice(remote), "a plan whose revision is missing came from another device")
        try require(try digest() == before, "the other-device check changes no stored values")
        do {
            _ = try await repository().importPlan(document: document("remote", revision: 9), startDate: start,
                activate: false, replacingDraftID: remote.id, expectedRevisionID: remote.currentRevisionID,
                expectedDraftUpdatedAt: remote.updatedAt)
            throw Failure("replacing another device's plan accepted")
        } catch CoachRepositoryError.planFromAnotherDevice { checks += 1 }
        try require(try digest() == before, "a refused other-device replacement changes no stored values")
        let unrevised = TrainingPlan(title: "Legacy", goal: "No revision", source: "manual", status: "draft", startDate: start)
        try require(try !repository().isFromAnotherDevice(unrevised), "a plan with no revision is not flagged")
        // Reproduce a second device: only cloud-backed plan/occurrence records exist.
        let cloud = fresh()
        let restoredPlan = TrainingPlan(title: "Restored Coach plan", goal: "Preserve history", source: "coach_import", status: "paused", startDate: start)
        restoredPlan.currentRevisionID = UUID()
        let restored = PlannedSession(plan: restoredPlan, title: "Restored session", activityType: "recovery",
            scheduledDate: start, weekIndex: 0, dayIndex: 0)
        restored.revisionID = restoredPlan.currentRevisionID; restored.phaseID = "phase"
        restored.prescriptionData = try JSONEncoder().encode(document("restored").sessionTemplates[0])
        cloud.insert(restoredPlan); cloud.insert(restored); try cloud.save()
        func recoveryIssue(_ row: PlannedSession) throws -> CoachExecutionRecoveryIssue? {
            try CoachRepository.executionRecoveryIssue(for: row, context: fresh())
        }
        try require(try recoveryIssue(restored) == .planDetails, "cloud-only occurrence is visibly unavailable before Start")
        before = try digest()
        do { try repository().activate(planID: restoredPlan.id); throw Failure("cloud-only plan activated") }
        catch CoachExecutionRecoveryIssue.planDetails { checks += 1 }
        try require(try digest() == before, "rejected plan activation does not pause the other plan or mutate history")
        restoredPlan.status = "active"; try cloud.save()
        before = try digest()
        do { _ = try repository().beginExecution(occurrenceID: restored.id); throw Failure("cloud-only occurrence started") }
        catch CoachExecutionRecoveryIssue.planDetails { checks += 1 }
        try require(try digest() == before, "missing revision rejection creates no replacement execution")
        restored.status = "in_progress"; restored.executionID = UUID(); try cloud.save()
        try require(try recoveryIssue(restored) == .execution, "cloud-restored recording does not advertise Resume")
        before = try digest()
        do { _ = try repository().beginExecution(occurrenceID: restored.id); throw Failure("missing recording resumed") }
        catch CoachExecutionRecoveryIssue.execution { checks += 1 }
        try require(try digest() == before, "missing execution preserves occurrence identity and status")
        restored.executionID = nil; try cloud.save()
        try require(try recoveryIssue(restored) == .execution, "in-progress row without any execution ID is also blocked")
        before = try digest()
        do { _ = try repository().beginExecution(occurrenceID: restored.id); throw Failure("orphan recording resumed") }
        catch CoachExecutionRecoveryIssue.execution { checks += 1 }
        try require(try digest() == before, "orphan recording is never silently restarted")
        restored.status = "pending"; try cloud.save()
        let localRevision = CoachPlanRevision(id: restored.revisionID!)
        localRevision.planID = restoredPlan.id
        var reviewedDocument = document("restored")
        reviewedDocument.phases[0].advanceMode = .reviewRequired
        localRevision.documentData = try JSONEncoder().encode(reviewedDocument)
        cloud.insert(localRevision); try cloud.save()
        try require(try recoveryIssue(restored) == .phaseReview, "restored revision without its required review is explained")
        before = try digest()
        do { _ = try repository().beginExecution(occurrenceID: restored.id); throw Failure("missing review bypassed") }
        catch CoachExecutionRecoveryIssue.phaseReview { checks += 1 }
        try require(try digest() == before, "missing phase review does not fabricate readiness")
        let gate = CoachPhaseReview(); gate.planID = restoredPlan.id; gate.phaseID = "phase"; gate.revisionID = localRevision.id
        cloud.insert(gate); try cloud.save()
        try require(try recoveryIssue(restored) == nil, "restoring local review returns to the normal readiness flow")
        before = try digest()
        do { _ = try repository().beginExecution(occurrenceID: restored.id); throw Failure("unreviewed gate bypassed") }
        catch CoachRepositoryError.invalidValue { checks += 1 }
        try require(try digest() == before, "availability never bypasses the readiness acknowledgement")
        gate.statusRaw = "ready"; try cloud.save()
        let restoredExecution = try repository().beginExecution(occurrenceID: restored.id)
        let restoredAgain = try repository().beginExecution(occurrenceID: restored.id)
        try require(restoredExecution.id == restoredAgain.id, "recovered dependency graph starts once and resumes the same recording")
        let latest = try fresh().fetch(FetchDescriptor<PlannedSession>()).first { $0.id == restored.id }!
        try require(try recoveryIssue(latest) == nil, "restored execution removes the recovery warning")
        // Missing newer plan data must not block an intact already-saved recording.
        cloud.delete(localRevision); try cloud.save()
        try require(try recoveryIssue(latest) == nil, "intact execution can resume from its saved prescription without plan revision")
        try require(try repository().beginExecution(occurrenceID: restored.id).id == restoredExecution.id,
                    "existing local execution is not replaced when revision is absent")
        let finished = PlannedSession(title: "Historical completion", activityType: "strength", scheduledDate: start,
            weekIndex: 0, dayIndex: 0, status: "completed")
        finished.revisionID = UUID(); finished.executionID = UUID()
        try require(try recoveryIssue(finished) == nil, "completed history remains viewable without requiring a new execution")
        try checkRowPlanReuse(in: container, require)
        try await checkPreviousResults(in: directory, schema: schema, require)
        print("Coach repository: \(checks) checks passed")
    }

    /// Rows check their plan after every save. An unchanged plan is decoded once; any stored change is seen at once.
    @MainActor private static func checkRowPlanReuse(in container: ModelContainer, _ require: (Bool, String) throws -> Void) throws {
        func fresh() -> ModelContext { let c = ModelContext(container); c.autosaveEnabled = false; return c }
        func data(_ mode: CoachAdvanceMode, phase: String = "phase", title: String = "Rows") throws -> Data {
            try JSONEncoder().encode(CoachPlanDocument(programId: "rows", title: title, goal: "Check rows",
                phases: [.init(id: phase, title: "Phase", advanceMode: mode)], sessionTemplates: [], weekPatterns: [], weeks: []))
        }
        let screen = fresh(), scheduled = try data(.scheduled)
        let plan = TrainingPlan(title: "Rows", goal: "", source: "coach_import", startDate: Date())
        let revision = CoachPlanRevision(); revision.planID = plan.id; revision.documentData = scheduled; revision.fingerprint = "same"
        let id = revision.id
        plan.currentRevisionID = id
        screen.insert(plan); screen.insert(revision)
        let rows = (0..<9).map { index in
            let row = PlannedSession(plan: plan, title: "Row \(index)", activityType: "strength", scheduledDate: Date(), weekIndex: 0, dayIndex: index)
            row.revisionID = id; row.phaseID = "phase"
            screen.insert(row)
            return row
        }
        try screen.save()
        func issues() throws -> Set<CoachExecutionRecoveryIssue?> {
            Set(try rows.map { try CoachRepository.executionRecoveryIssue(for: $0, context: screen) })
        }
        /// Changes the stored revision from another context, as an import, restore or sync does.
        func change(_ edit: (CoachPlanRevision, ModelContext) throws -> Void) throws {
            let other = fresh()
            try edit(try other.fetch(FetchDescriptor<CoachPlanRevision>(predicate: #Predicate { $0.id == id }))[0], other)
            try other.save()
        }
        var decoded = CoachPlanPhaseModes.decodeCount
        for _ in 0..<5 { try require(try issues() == [nil], "rows of an intact plan are available") }
        try require(CoachPlanPhaseModes.decodeCount == decoded + 1, "nine rows and five saves decode an unchanged plan once")
        try change { row, _ in row.fingerprint = "changed" }
        try require(try issues() == [nil], "a changed fingerprint alone keeps the stored plan's answer")
        try change { row, _ in row.fingerprint = "same"; row.documentData = try data(.reviewRequired) }
        try require(try issues() == [.phaseReview], "a plan edited under the same ID and fingerprint is read again")
        try change { row, _ in row.documentData = scheduled.dropLast() }
        decoded = CoachPlanPhaseModes.decodeCount
        try require(try issues() == [.planDetails] && issues() == [.planDetails], "a damaged plan is still reported")
        try require(CoachPlanPhaseModes.decodeCount == decoded + 1, "a damaged plan is not decoded for every row")
        try change { row, _ in row.documentData = scheduled }
        try require(try issues() == [nil], "restoring the original plan restores its answer")
        try change { row, context in
            context.delete(row)
            let replacement = CoachPlanRevision(id: id); replacement.planID = row.planID
            replacement.documentData = try data(.scheduled, phase: "other"); replacement.fingerprint = "same"
            context.insert(replacement)
        }
        try require(try issues() == [.planDetails], "a replaced plan without this phase is read again")
        try change { row, _ in row.planID = UUID(); row.documentData = scheduled }
        try require(try issues() == [.planDetails], "a known plan that belongs to another program is not accepted")
        try change { row, context in row.planID = plan.id; let copy = CoachPlanRevision(id: id); copy.planID = plan.id; copy.documentData = scheduled; context.insert(copy) }
        try require(try issues() == [.planDetails], "duplicate revisions stay unavailable")
        let removal = fresh()
        for row in try removal.fetch(FetchDescriptor<CoachPlanRevision>(predicate: #Predicate { $0.id == id })) { removal.delete(row) }
        try removal.save()
        try require(try issues() == [.planDetails], "a deleted plan is unavailable even though it was just read")
        let next = CoachPlanRevision(); next.planID = plan.id; next.documentData = try data(.reviewRequired)
        screen.insert(next); rows.forEach { $0.revisionID = next.id }
        try require(try issues() == [.phaseReview], "an unsaved new revision is checked under its own ID")
        _ = CoachPlanPhaseModes.modes(in: scheduled)
        for index in 0..<CoachPlanPhaseModes.limit { _ = CoachPlanPhaseModes.modes(in: try data(.scheduled, title: "Other \(index)")) }
        decoded = CoachPlanPhaseModes.decodeCount
        _ = CoachPlanPhaseModes.modes(in: scheduled)
        try require(CoachPlanPhaseModes.decodeCount == decoded + 1, "only a bounded number of plans is remembered")
        screen.rollback()
    }

    @MainActor private static func checkPreviousResults(in directory: URL, schema: Schema, _ require: (Bool, String) throws -> Void) async throws {
        func open() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.configurationName,
                schema: schema, url: directory.appendingPathComponent("previous.store"), cloudKitDatabase: .none)])
        }
        let container = try open()
        let context = container.mainContext
        context.autosaveEnabled = false
        let now = Date(timeIntervalSince1970: 1_700_000_000), corrupt = Data("{".utf8)
        func exercise(_ id: String, _ key: String) -> CoachStrengthExercise {
            CoachStrengthExercise(id: id, exercise: .init(key: key, name: key, equipment: ["rack", "barbell"]), prescriptionBasis: .total, loadBasis: .totalExternal)
        }
        func set(_ key: String, _ reps: Int, _ state: CoachSetResult.State = .completed, equipment: String = "barbell,rack") -> CoachSetResult {
            CoachSetResult(id: "\(key)/\(reps)", exerciseID: "planned", setID: "\(reps)", performedExerciseID: key, performedExerciseName: key, equipment: equipment,
                           reps: reps, loadBasis: "totalExternal", repCounting: "total", state: state)
        }
        @discardableResult func session(daysAgo: Int, _ results: [CoachSetResult], status: String = "completed") throws -> CoachSessionExecution {
            var snapshot = CoachExecutionSnapshot()
            snapshot.setResults = results
            let execution = CoachSessionExecution()
            execution.startedAt = now.addingTimeInterval(Double(-daysAgo) * 86_400)
            execution.statusRaw = status
            execution.snapshotData = try JSONEncoder().encode(snapshot)
            context.insert(execution)
            return execution
        }
        func shown(_ exercises: [CoachStrengthExercise]) async throws -> [[Int?]] {
            var answers: [[Int?]] = []
            try await CoachPreviousResults(exercises: exercises, before: now).load(in: context) { answers.append($0.map(\.reps)) }
            return answers
        }
        let squat = exercise("a", "squat"), row = exercise("b", "row"), new = exercise("c", "new")

        try session(daysAgo: 0, [set("squat", 90)])
        try session(daysAgo: 1, [set("squat", 91)], status: "partial")
        try session(daysAgo: 2, [set("squat", 92, .skipped), set("squat", 93, equipment: "dumbbell"), set("front-squat", 94)])
        try session(daysAgo: 3, [set("squat", 5), set("squat", 6), set("squat", 95, .unlogged)])
        let superseded = try session(daysAgo: 4, [set("squat", 96)])
        for day in 5..<20 { try session(daysAgo: day, []) }
        let old = try session(daysAgo: 20, [set("row", 8)])
        try context.save()
        try require(try await shown([squat, new]) == [[5, 6]], "previous sets come from the newest earlier completed session with comparable work")
        try require(try await shown([squat, exercise("d", "squat")]) == [[5, 6, 5, 6]], "an exercise prescribed twice gets its previous sets each time")
        try require(try await shown([squat, row]) == [[5, 6], [5, 6, 8]], "work older than the first read is added once all history is read")

        // A second container on the same store stands in for an import while the screen is open.
        let imported = ModelContext(try open())
        imported.autosaveEnabled = false
        func change(daysAgo: Int, _ edit: (CoachSessionExecution) throws -> Void) throws {
            let date = now.addingTimeInterval(Double(-daysAgo) * 86_400)
            try imported.fetch(FetchDescriptor<CoachSessionExecution>(predicate: #Predicate { $0.startedAt == date })).forEach(edit)
            try imported.save()
        }
        func replace(_ results: [CoachSetResult]) -> (CoachSessionExecution) throws -> Void {
            { var snapshot = CoachExecutionSnapshot(); snapshot.setResults = results; $0.snapshotData = try JSONEncoder().encode(snapshot) }
        }
        try change(daysAgo: 20, replace([set("row", 9)]))
        try require(try await shown([row]).last == [9], "an old session edited by an import is read again")
        try change(daysAgo: 18, replace([set("row", 10)]))
        try require(try await shown([row]).last == [10], "a newer session filled in by an import takes over")
        try change(daysAgo: 18) { imported.delete($0) }
        try require(try await shown([row]).last == [9], "a session deleted by an import is no longer shown")
        try change(daysAgo: 20, replace([set("row", 8)]))

        // Four sessions share each date, across several batches.
        let tied = (0..<60).map { exercise("t\($0)", "tied-\($0 % 15)") }
        for index in 0..<60 { try session(daysAgo: 30 + index / 4, [set("tied-\(index % 15)", index)]) }
        try context.save()
        let everything = CoachPreviousResults(exercises: tied, before: now)
        try require(try await everything.all(in: container) == everything.all(in: context), "reading in batches keeps the order of one read, ties included")

        // Leaving the screen cancels the read. Its late answer must not reach a screen that loads again.
        // The main actor stays busy until the read has finished, then cancels before the answer arrives.
        var late: [[Int?]] = []
        var left: Task<Void, Error>?
        left = Task { @MainActor in
            try await CoachPreviousResults(exercises: [squat, row], before: now).load(in: context) { answer in
                late.append(answer.map(\.reps))
                if late.count == 1 { Task { @MainActor in Thread.sleep(forTimeInterval: 0.5); left?.cancel() } }
            }
        }
        let outcome = await left!.result
        try require(late == [[5, 6]] && (try? outcome.get()) == nil, "a cancelled read shows nothing more")

        old.snapshotData = nil
        try require(try await shown([row]) == [[]], "unsaved session changes are read from the screen's own context")
        old.snapshotData = corrupt
        try context.save()
        try require(try CoachPreviousResults(exercises: [new], before: now).recent(in: context).isEmpty, "the first read stays bounded when an exercise was never done")
        superseded.snapshotData = corrupt
        try context.save()
        let history = CoachPreviousResults(exercises: [squat], before: now)
        try require(try history.recent(in: context).map(\.reps) == [5, 6], "the first read stops once every exercise has an answer")
        var first: [Int?] = []
        do {
            try await history.load(in: context) { first = $0.map(\.reps) }
            throw Failure("an unreadable snapshot was not reported")
        } catch is DecodingError {
            try require(first == [5, 6], "an unreadable snapshot is still reported when a newer session has the answer")
        }
    }

    @MainActor private static func checkScheduleDisplay(_ require: (Bool, String) throws -> Void) throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let plan = TrainingPlan(title: "Active", goal: "", source: "coach", startDate: now)
        plan.timeZoneIdentifier = "Pacific/Auckland"
        let draft = TrainingPlan(title: "Draft", goal: "", source: "coach", status: "draft", startDate: now)
        func row(_ days: Int, _ status: String = "pending", activity: String = "strength") -> PlannedSession {
            PlannedSession(plan: plan, title: "Session", activityType: activity, scheduledDate: now.addingTimeInterval(Double(days * 86_400)),
                           weekIndex: 0, dayIndex: 1, status: status)
        }
        let rest = row(0, activity: "rest"), done = row(0, "completed"), moved = row(1)
        done.intraDayOrder = 1
        moved.currentCivilDate = CoachRepository.civilDate(now, timeZone: CoachRepository.timeZone(plan))
        let removed = row(0), other = row(0), overdue = row(-1, "in_progress")
        removed.completionProvenance = "removed_by_reviewed_revision"
        other.plan = draft
        let upcoming = (2...11).map { row($0) }
        let rows = [other, moved, done, rest, removed, overdue, row(-1, "completed"), row(1, activity: "rest")] + upcoming.reversed()
        let result = CoachRepository.today(on: now, plans: [draft, plan]) { rows }
        try require(result.today.map(\.id) == [rest.id, done.id, moved.id], "today respects civil dates, order, plan and revision")
        try require(result.overdue.map(\.id) == [overdue.id] && result.next.map(\.id) == upcoming.prefix(8).map(\.id),
                    "only unresolved non-rest sessions appear outside today, capped at eight upcoming")
        overdue.status = "completed"
        try require(CoachRepository.today(on: now, plans: [plan]) { rows }.overdue.isEmpty, "live status updates remove overdue sessions")
        let inactive = try CoachRepository.today(on: now, plans: [draft]) { throw Failure("unexpected query without active plan") }
        try require(inactive.plan == nil, "a draft needs no dashboard session query")
        do {
            _ = try CoachRepository.today(on: now, plans: [plan]) { throw CoachRepositoryError.missingRecord }
            throw Failure("failed schedule query treated as an empty plan")
        } catch CoachRepositoryError.missingRecord {}
        rest.sourceWeekID = "b"; rest.weekIndex = 2
        done.sourceWeekID = "b"; done.weekIndex = 5
        moved.sourceWeekID = "a"; moved.weekIndex = 1
        let weeks = CoachRepository.sourceWeeks(in: [overdue, rest, done, moved])
        try require(weeks.map(\.id) == ["a", "b"] && weeks.map(\.number) == [2, 3],
                    "repeat-week labels skip missing IDs and retain first schedule order per sorted source ID")
    }

    @MainActor private static func checkPlanPage(_ require: (Bool, String) throws -> Void) throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let plan = TrainingPlan(title: "Open", goal: "", source: "coach", startDate: now)
        let other = TrainingPlan(title: "Exported earlier", goal: "", source: "coach", startDate: now)
        func row(_ plan: TrainingPlan?, _ days: Int, order: Int = 0) -> PlannedSession {
            let row = PlannedSession(plan: plan, title: "Session", activityType: "run", scheduledDate: now.addingTimeInterval(Double(days * 86_400)),
                                     weekIndex: 0, dayIndex: 1)
            row.intraDayOrder = order
            return row
        }
        let late = row(plan, 2), second = row(plan, 1, order: 1), tieB = row(plan, 1), tieA = row(plan, 1), copy = row(plan, 3)
        copy.id = late.id
        let foreign = row(other, 0), unlinked = row(nil, 0)
        for (first, last) in [(tieA, tieB), (tieB, tieA)] {
            let rows = CoachRepository.sessions(of: plan, in: [late, foreign, second, first, unlinked, last, copy])
            let expected = [first, last, second, late, copy]
            try require(rows.count == expected.count && zip(rows, expected).allSatisfy { $0 === $1 },
                        "plan page keeps date and day order, query order for ties, and duplicate session IDs")
        }
        func mapping(_ id: UUID) -> CoachCalendarMapping { let value = CoachCalendarMapping(); value.plannedSessionID = id; return value }
        let rows = CoachRepository.sessions(of: plan, in: [late, foreign, second, copy])
        try require(!CoachRepository.hasCalendarEvents(for: rows, in: []) && !CoachRepository.hasCalendarEvents(for: [], in: [mapping(late.id)]),
                    "no calendar choice without exported events or sessions")
        try require(!CoachRepository.hasCalendarEvents(for: rows, in: [mapping(foreign.id), mapping(UUID())]),
                    "another plan's exported events never change this plan's delete choices")
        try require(CoachRepository.hasCalendarEvents(for: rows, in: [mapping(foreign.id), mapping(copy.id)]),
                    "one exported session is enough to ask about its calendar events")
    }

    struct Failure: Error { let message: String; init(_ message: String) { self.message = message } }
}
