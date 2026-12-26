import SwiftUI
import SwiftData

struct WorkoutImportView: View {
    @Environment(\.dismiss) private var dismiss
    
    let sharedSession: SharedWorkoutSession
    
    @State private var isSaving: Bool = false
    @State private var saveError: String? = nil
    
    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.backgroundColor.ignoresSafeArea()
                
                ScrollView {
                    VStack(spacing: 20) {
                        // Header
                        VStack(spacing: 8) {
                            Text("Import Workout")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            
                            Text(sharedSession.title)
                                .font(.title2)
                                .bold()
                                .multilineTextAlignment(.center)
                            
                            if let notes = sharedSession.notes, !notes.isEmpty {
                                Text(notes)
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal)
                            }
                        }
                        .padding(.top)
                        
                        // Exercises Preview
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Exercises")
                                .font(.headline)
                                .padding(.horizontal)
                            
                            ForEach(sharedSession.exercises) { exercise in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(exercise.name)
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.textColor)
                                    
                                    ForEach(exercise.sets) { set in
                                        HStack(spacing: 6) {
                                            Text("Set \(set.setNumber)")
                                                .foregroundStyle(.secondary)
                                                .frame(width: 50, alignment: .leading)
                                            
                                            if exercise.type == "cardio" {
                                                if let duration = set.durationSeconds {
                                                    Text("\(duration / 60):\(String(format: "%02d", duration % 60))")
                                                        .foregroundStyle(AppTheme.textColor)
                                                }
                                                if let distance = set.distance, let unit = set.distanceUnit {
                                                    Text("\(String(format: "%.2f", distance)) \(unit)")
                                                        .foregroundStyle(AppTheme.textColor)
                                                }
                                            } else {
                                                Text("\(set.displayRepsText) @ \(String(format: "%.1f", set.weight)) \(set.weightUnit)")
                                                    .foregroundStyle(AppTheme.textColor)
                                            }
                                        }
                                        .font(.subheadline)
                                    }
                                }
                                .padding()
                                .background(AppTheme.secondaryBackgroundColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .padding(.horizontal)
                            }
                        }
                        
                        Spacer()
                            .frame(height: 40)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
            .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveAsTemplate()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save as Template")
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("Error Saving", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(saveError ?? "Unknown error")
            }
        }
    }
    
    private func saveAsTemplate() {
        isSaving = true
        
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try WorkoutTemplateImport.save(sharedSession, in: PersistenceController.shared.container)
                Haptics.notify(.success)
                dismiss()
            } catch {
                saveError = "Failed to save template: \(error.localizedDescription)"
            }
        }
    }
}

@MainActor
enum WorkoutTemplateImport {
    private struct ExerciseKey: Hashable {
        let name: String
        let order: Int
    }

    static func save(_ session: SharedWorkoutSession, in container: ModelContainer,
                     commit: (ModelContext) throws -> Void = { try $0.save() }) throws {
        // Never autosave partial imports or roll back unrelated edits on the main context.
        let persistentContext = ModelContext(container)
        persistentContext.autosaveEnabled = false
        var sharedSession = session
        var seen = Set<ExerciseKey>()
        sharedSession.exercises = session.exercises.filter {
            seen.insert(ExerciseKey(name: $0.name, order: $0.order)).inserted
        }
        // Keep the original name but add (Imported) suffix (only once)
        let baseTitle = sharedSession.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let importedTitle = baseTitle.hasSuffix("(Imported)") ? baseTitle : "\(baseTitle) (Imported)"
        let sourceSessionID: UUID? = sharedSession.id

        // Prevent duplicates on re-import (by stable shared session id)
        do {
            let bySource = try persistentContext.fetch(FetchDescriptor<WorkoutTemplate>(
                predicate: #Predicate { t in
                    t.isBuiltIn == false &&
                    t.experienceLevel == "Imported" &&
                    t.importSourceSessionID == sourceSessionID
                }
            ))
            if !bySource.isEmpty { return }
        }

        // Backward-compatibility: prevent duplicates for older imports that didn't store source ids
        // by comparing against an import-derived content key.
        let candidates = try persistentContext.fetch(FetchDescriptor<WorkoutTemplate>(
            predicate: #Predicate { t in
                t.isBuiltIn == false &&
                t.experienceLevel == "Imported" &&
                (t.title == importedTitle || t.importSourceSessionID == nil)
            }
        ))
        let unidentified = candidates.filter { template in
            guard template.importSourceSessionID == nil else { return false }
            if template.title == importedTitle { return true }
            let prefix = importedTitle + " "
            guard template.title.hasPrefix(prefix),
                  let number = Int(template.title.dropFirst(prefix.count)), number >= 2 else { return false }
            return template.title == prefix + String(number)
        }
        if !unidentified.isEmpty {
            let importKey = makeImportedTemplateKey(from: sharedSession)
            // Old notes rounded secondary loads and distances. Never discard more precise incoming data.
            let legacyKey = sharedSession.exercises.allSatisfy(\.fitsLegacyPrecision)
                ? makeImportedTemplateKey(from: sharedSession, legacy: true) : nil
            if unidentified.contains(where: {
                let key = makeImportedTemplateKey(from: $0)
                return key == importKey || key == legacyKey
            }) {
                return
            }
        }

        // If the title is already taken by a different import, create a unique title.
        let uniqueTitle: String = try {
            guard candidates.contains(where: { $0.title == importedTitle }) else { return importedTitle }
            var i = 2
            while true {
                let candidate = "\(importedTitle) \(i)"
                let existing = try persistentContext.fetch(FetchDescriptor<WorkoutTemplate>(
                    predicate: #Predicate { $0.title == candidate }
                ))
                if existing.isEmpty { return candidate }
                i += 1
            }
        }()


        let template = WorkoutTemplate(id: UUID(), title: uniqueTitle, notes: sharedSession.notes,
                                       isBuiltIn: false, experienceLevel: "Imported", goal: "Imported")
        template.importSourceSessionID = sharedSession.id
        persistentContext.insert(template)
        for exercise in sharedSession.exercises {
            _ = try ExerciseCatalogResolver.findOrCreateThrowing(
                name: exercise.name, muscleGroup: exercise.muscleGroup ?? "Other",
                isUserDefined: true, in: persistentContext, policy: .firstFetched
            )
            let fields = exercise.templateFields()
            let row = TemplateExercise(name: exercise.name, order: exercise.order, sets: exercise.sets.count,
                reps: fields.reps, suggestedWeight: exercise.sets.first?.weight,
                weightUnit: exercise.sets.first?.weightUnit ?? "lbs", notes: fields.notes)
            row.template = template
            persistentContext.insert(row)
        }
        template.exerciseCount = sharedSession.exercises.count
        try commit(persistentContext)
    }

    private static func makeImportedTemplateKey(from session: SharedWorkoutSession, legacy: Bool = false) -> String {
        let keys = session.exercises.map { ex in
            let fields = ex.templateFields(legacy: legacy)
            return exerciseKey(order: ex.order, name: ex.name, sets: ex.sets.count, reps: fields.reps,
                               weight: ex.sets.first?.weight, unit: ex.sets.first?.weightUnit ?? "lbs", notes: fields.notes)
        }
        return importKey(notes: session.notes, exercises: keys)
    }

    private static func makeImportedTemplateKey(from template: WorkoutTemplate) -> String {
        let keys = (template.exercises ?? []).map { ex in
            exerciseKey(order: ex.order, name: ex.name, sets: ex.sets, reps: ex.reps,
                        weight: ex.suggestedWeight, unit: ex.weightUnit, notes: ex.notes ?? "")
        }
        return importKey(notes: template.notes, exercises: keys)
    }

    // The fetch already matched the title including the local "(Imported)" suffix.
    private static func importKey(notes: String?, exercises: [String]) -> String {
        (["notes:\(normalize(notes ?? ""))"] + exercises).sorted().joined(separator: "||")
    }

    private static func exerciseKey(order: Int, name: String, sets: Int, reps: Int,
                                    weight: Double?, unit: String, notes: String) -> String {
        [
            "ex", "o:\(order)", "n:\(normalize(name))", "s:\(sets)", "r:\(reps)",
            "w:\(weight.map { String($0) } ?? "nil")", "u:\(normalize(unit))", "notes:\(normalize(notes))"
        ].joined(separator: "|")
    }

    private static func normalize(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        text = text.replacingOccurrences(of: "\u{2019}", with: "'")
        text = text.replacingOccurrences(of: "\u{2018}", with: "'")
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        return text
    }
}

private extension SharedExercise {
    /// Only use the old spelling to recognize imports saved before source IDs were recorded.
    func templateFields(legacy: Bool = false) -> (reps: Int, notes: String) {
        let reps = sets.first.map { set in
            legacy || type == "cardio" ? set.reps : WorkoutTemplateService.templateReps(set.reps, isIsolated: set.isIsolated)
        } ?? 0
        let lines = sets.enumerated().map { index, set -> String in
            if type != "cardio", !legacy {
                return WorkoutTemplateService.strengthSetLine(
                    number: index + 1, reps: set.reps, isIsolated: set.isIsolated,
                    weight: set.weight, unit: set.weightUnit, notes: set.notes, durationSeconds: set.durationSeconds
                )
            }
            var line = "Set \(index + 1):"
            if type == "cardio" {
                // Older clients skip a distance-only line when another set has a time.
                if !legacy || set.durationSeconds != nil {
                    let duration = set.durationSeconds ?? 0
                    line += " \(duration / 60):\(String(format: "%02d", duration % 60))"
                }
                if let distance = set.distance, let unit = set.distanceUnit {
                    let amount = legacy ? String(format: "%.2f", distance) : WorkoutTemplateService.templateDecimal(distance)
                    line += " \(amount) \(unit)"
                }
            } else {
                line += " \(set.displayRepsText) @ \(String(format: "%.1f", set.weight)) \(set.weightUnit)"
            }
            if let notes = set.notes, !notes.isEmpty {
                if legacy {
                    line += "\n  Note: \(notes)"
                } else {
                    line += " | " + notes.components(separatedBy: .newlines).joined(separator: " ")
                }
            }
            return line
        }
        return (reps, lines.joined(separator: "\n"))
    }
}
