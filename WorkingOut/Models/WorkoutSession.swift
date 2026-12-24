import Foundation
import SwiftData

@Model
final class WorkoutSession {
    var id: UUID = UUID()
    // Old records retain their historical meaning even when set checkboxes are false.
    var executionStatusRaw: String = "legacy_recorded"
    var plannedSessionID: UUID? = nil
    var coachExecutionID: UUID? = nil
    var endedAt: Date? = nil
    var completionProvenance: String? = nil

    var countsAsPerformedActivity: Bool {
        executionStatusRaw == "legacy_recorded"
            || (["in_progress", "completed", "partial"].contains(executionStatusRaw)
                && ((exerciseLogs ?? []).contains(where: { $0.isCompleted }) || (healthDuration ?? 0) > 0))
    }

    var date: Date = Date()
    var title: String = ""
    var notes: String?
    @Relationship(deleteRule: .cascade, inverse: \ExerciseLog.workoutSession) var exerciseLogs: [ExerciseLog]?
    @Relationship(deleteRule: .nullify) var generatedTemplate: WorkoutTemplate?
    
    var shouldSaveAsTemplate: Bool = false
    var sourceTemplateID: UUID? // ID of the template this session was created from
    var isSampleData: Bool = false

    // Wearable link: set when this session is linked to an imported Health workout
    var healthWorkoutUUID: String? = nil
    var healthDuration: TimeInterval? = nil
    var healthCalories: Double? = nil
    var healthAvgHeartRate: Double? = nil
    var healthSourceName: String? = nil
    var healthActivityType: String? = nil
    
    init(id: UUID = UUID(), date: Date = Date(), notes: String? = nil, title: String? = nil, shouldSaveAsTemplate: Bool = false, sourceTemplateID: UUID? = nil, executionStatus: CoachExecutionStatus = .inProgress) {
        self.id = id
        self.executionStatusRaw = executionStatus.rawValue
        self.date = date
        self.notes = notes
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.title = title
        } else {
            self.title = "Gym Session"
        }
        self.shouldSaveAsTemplate = shouldSaveAsTemplate
        self.sourceTemplateID = sourceTemplateID
    }
}

extension WorkoutSession {
    struct ExerciseGroup: Identifiable {
        struct ID: Hashable {
            let order: Int
            let name: String
        }

        let id: ID
        let logs: [ExerciseLog]
    }

    /// A template can prescribe the same exercise at several distinct positions.
    /// Coach gives every set its own order, and repeating a Coach workout copies those values,
    /// so a new order only starts another block when the set numbers also start over.
    func exerciseGroups(newestFirst: Bool = false) -> [ExerciseGroup] {
        let byName = Dictionary(grouping: exerciseLogs ?? []) { $0.exerciseName ?? "Exercise" }
        return byName.flatMap { name, logs in
            var blocks: [[ExerciseLog]] = []
            let ordered = logs.sorted {
                if $0.exerciseOrder != $1.exerciseOrder { return $0.exerciseOrder < $1.exerciseOrder }
                if $0.setNumber != $1.setNumber { return $0.setNumber < $1.setNumber }
                return $0.id.uuidString < $1.id.uuidString
            }
            for log in ordered {
                if let last = blocks.last?.last,
                   coachExecutionID != nil || log.exerciseOrder == last.exerciseOrder || log.setNumber > last.setNumber {
                    blocks[blocks.count - 1].append(log)
                } else {
                    blocks.append([log])
                }
            }
            return blocks.map { ExerciseGroup(id: .init(order: $0[0].exerciseOrder, name: name), logs: $0) }
        }.sorted {
            if $0.id.order == $1.id.order { return $0.id.name < $1.id.name }
            return newestFirst ? $0.id.order > $1.id.order : $0.id.order < $1.id.order
        }
    }

    var displayedExerciseGroups: [ExerciseGroup] {
        exerciseGroups(newestFirst: sourceTemplateID == nil && plannedSessionID == nil && coachExecutionID == nil)
    }
}
