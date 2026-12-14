import SwiftUI
import SwiftData

struct WorkoutImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    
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
            .toolbarColorScheme(AppTheme.toolbarColorScheme, for: .navigationBar)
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
            do {
                // CRITICAL: Use the shared persistence controller's context
                let persistentContext = PersistenceController.shared.container.mainContext
                
                // Verify we have the correct database by checking built-in templates
                let builtInCheck = try persistentContext.fetch(FetchDescriptor<WorkoutTemplate>(
                    predicate: #Predicate { $0.isBuiltIn == true }
                ))
                print("🔍 Database verification: Found \(builtInCheck.count) built-in templates")
                
                if builtInCheck.isEmpty {
                    print("⚠️  WARNING: Database appears empty. This context might not be connected properly.")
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
                    if let existing = bySource.first {
                        print("✅ Import skipped (already imported): '\(existing.title)'")
                        Haptics.notify(.success)
                        isSaving = false
                        dismiss()
                        return
                    }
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
                        print("✅ Import skipped (duplicate content): '\(importedTitle)'")
                        Haptics.notify(.success)
                        isSaving = false
                        dismiss()
                        return
                    }
                }

                // If the title is already taken by a different import, create a unique title.
                let uniqueTitle: String = {
                    guard candidates.contains(where: { $0.title == importedTitle }) else { return importedTitle }
                    var i = 2
                    while true {
                        let candidate = "\(importedTitle) \(i)"
                        let existing = (try? persistentContext.fetch(FetchDescriptor<WorkoutTemplate>(
                            predicate: #Predicate { $0.title == candidate }
                        ))) ?? []
                        if existing.isEmpty { return candidate }
                        i += 1
                    }
                }()
                
                print("📝 Creating imported template: '\(uniqueTitle)'")
                print("   Source has \(sharedSession.exercises.count) exercises:")
                for (idx, ex) in sharedSession.exercises.enumerated() {
                    print("   [\(idx)] \(ex.name) - order: \(ex.order), sets: \(ex.sets.count)")
                }
                
                // Create a new WorkoutTemplate with explicit UUID and properties
                let templateID = UUID()
                let newTemplate = WorkoutTemplate(
                    id: templateID,
                    title: uniqueTitle,
                    notes: sharedSession.notes,
                    isBuiltIn: false, // CRITICAL: Must be false for imported templates
                    experienceLevel: "Imported",
                    goal: "Imported"
                )
                newTemplate.importSourceSessionID = sharedSession.id
                
                // Insert template first
                persistentContext.insert(newTemplate)
                
                // Add exercises to the template
                var exerciseCount = 0
                for sharedExercise in sharedSession.exercises {
                    // Skip if already processed (prevent duplicates)
                    if exerciseCount > 0 && sharedSession.exercises.filter({ $0.name == sharedExercise.name }).count > 1 {
                        // Check if we already added this exercise
                        let alreadyAdded = (0..<exerciseCount).contains { idx in
                            sharedSession.exercises[idx].name == sharedExercise.name && 
                            sharedSession.exercises[idx].order == sharedExercise.order
                        }
                        if alreadyAdded {
                            print("⚠️  Skipping duplicate exercise: \(sharedExercise.name)")
                            continue
                        }
                    }
                    
                    // Find or create ExerciseDefinition
                    _ = try findOrCreateExerciseDefinition(name: sharedExercise.name, type: sharedExercise.type, muscleGroup: sharedExercise.muscleGroup, context: persistentContext)
                    
                    let fields = sharedExercise.templateFields()
                    let templateExercise = TemplateExercise(
                        name: sharedExercise.name,
                        order: sharedExercise.order,
                        sets: sharedExercise.sets.count,
                        reps: fields.reps,
                        suggestedWeight: sharedExercise.sets.first?.weight,
                        weightUnit: sharedExercise.sets.first?.weightUnit ?? "lbs",
                        notes: fields.notes
                    )
                    templateExercise.template = newTemplate
                    
                    persistentContext.insert(templateExercise)
                    exerciseCount += 1
                    print("   Added exercise \(exerciseCount): \(sharedExercise.name) (\(sharedExercise.sets.count) sets)")
                }

                newTemplate.exerciseCount = exerciseCount
                
                // Explicitly save to catch any errors immediately
                print("💾 Saving template to database...")
                do {
                    try persistentContext.save()
                    print("✅ Save completed successfully")
                } catch {
                    print("❌ Save failed with error: \(error)")
                    print("   Error details: \(error.localizedDescription)")
                    throw error
                }
                
                // Give CloudKit a moment to process
                try await Task.sleep(nanoseconds: 300_000_000) // 0.3 seconds
                
                // Verify with ID-based fetch (more reliable than title)
                print("🔍 Verifying template with ID: \(templateID)")
                let verifyDescriptor = FetchDescriptor<WorkoutTemplate>(
                    predicate: #Predicate<WorkoutTemplate> { template in
                        template.id == templateID
                    }
                )
                let verified = try persistentContext.fetch(verifyDescriptor)
                print("   Found \(verified.count) templates with matching ID")
                
                // Also check by title as a fallback
                let allTemplates = try persistentContext.fetch(FetchDescriptor<WorkoutTemplate>())
                print("   Total templates in DB: \(allTemplates.count)")
                let byTitle = allTemplates.filter { $0.title == uniqueTitle }
                print("   Templates with title '\(uniqueTitle)': \(byTitle.count)")
                
                if let found = verified.first {
                    print("✅ Verified template in database:")
                    print("   - ID: \(found.id)")
                    print("   - Title: \(found.title)")
                    print("   - Experience Level: \(found.experienceLevel ?? "nil")")
                    print("   - Goal: \(found.goal ?? "nil")")
                    print("   - Is Built-in: \(found.isBuiltIn)")
                    print("   - Exercises: \(found.exercises?.count ?? 0)")
                    
                    // Success feedback
                    Haptics.notify(.success)
                    isSaving = false
                    dismiss()
                } else if let foundByTitle = byTitle.first {
                    print("⚠️  Found template by title but not by ID")
                    print("   - Actual ID: \(foundByTitle.id)")
                    print("   - Expected ID: \(templateID)")
                    print("   - This suggests the template was modified after save")
                    
                    // Still count as success since it exists
                    Haptics.notify(.success)
                    isSaving = false
                    dismiss()
                } else {
                    print("❌ Template not found by ID or title")
                    print("   Checking if ANY non-built-in templates exist...")
                    let imported = allTemplates.filter { !$0.isBuiltIn }
                    print("   Non-built-in templates: \(imported.count)")
                    for t in imported.prefix(5) {
                        print("      - \(t.title) (id: \(t.id))")
                    }
                    
                    throw NSError(domain: "WorkoutImport", code: -1, 
                                userInfo: [NSLocalizedDescriptionKey: "Template failed to persist. This may be a CloudKit sync issue. Try disabling iCloud sync in Settings > Apple ID > iCloud > Pace & Plates and try again."])
                }
            } catch {
                print("❌ Failed to save template: \(error)")
                isSaving = false
                saveError = "Failed to save template: \(error.localizedDescription)"
            }
        }
    }

    private func makeImportedTemplateKey(from session: SharedWorkoutSession, legacy: Bool = false) -> String {
        func normalize(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            t = t.replacingOccurrences(of: "\u{2019}", with: "'")
            t = t.replacingOccurrences(of: "\u{2018}", with: "'")
            while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
            return t
        }

        let exercises = session.exercises
        var parts: [String] = []
        // The fetch already matched the title including the local "(Imported)" suffix.
        parts.append("notes:\(normalize(session.notes ?? ""))")
        for ex in exercises {
            let fields = ex.templateFields(legacy: legacy)
            let weight = ex.sets.first?.weight
            let weightUnit = ex.sets.first?.weightUnit ?? "lbs"
            parts.append([
                "ex",
                "o:\(ex.order)",
                "n:\(normalize(ex.name))",
                "s:\(ex.sets.count)",
                "r:\(fields.reps)",
                "w:\(weight.map { String($0) } ?? "nil")",
                "u:\(normalize(weightUnit))",
                "notes:\(normalize(fields.notes))"
            ].joined(separator: "|"))
        }
        return parts.sorted().joined(separator: "||")
    }

    private func makeImportedTemplateKey(from template: WorkoutTemplate) -> String {
        func normalize(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            t = t.replacingOccurrences(of: "\u{2019}", with: "'")
            t = t.replacingOccurrences(of: "\u{2018}", with: "'")
            while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
            return t
        }

        let exercises = template.exercises ?? []
        var parts: [String] = []
        parts.append("notes:\(normalize(template.notes ?? ""))")
        for ex in exercises {
            parts.append([
                "ex",
                "o:\(ex.order)",
                "n:\(normalize(ex.name))",
                "s:\(ex.sets)",
                "r:\(ex.reps)",
                "w:\(ex.suggestedWeight.map { String($0) } ?? "nil")",
                "u:\(normalize(ex.weightUnit))",
                "notes:\(normalize(ex.notes ?? ""))"
            ].joined(separator: "|"))
        }
        return parts.sorted().joined(separator: "||")
    }
    
    private func findOrCreateExerciseDefinition(name: String, type: String, muscleGroup: String?, context: ModelContext) throws -> ExerciseDefinition {
        // Shared normalized find-or-create (case/spacing/punctuation-insensitive). `.firstFetched`
        // keeps the importer's historical first-match choice and verbatim name/"Other" defaults.
        try ExerciseCatalogResolver.findOrCreateThrowing(
            name: name,
            muscleGroup: muscleGroup ?? "Other",
            isUserDefined: true,
            in: context,
            policy: .firstFetched
        )
    }
}

private extension SharedExercise {
    var fitsLegacyPrecision: Bool {
        if type == "cardio" {
            return sets.allSatisfy { set in
                guard let distance = set.distance else { return true }
                return set.distanceUnit != nil && Double(String(format: "%.2f", distance)) == distance
            }
        }
        // The first load was also stored as a Double outside the human-readable notes.
        return sets.dropFirst().allSatisfy { Double(String(format: "%.1f", $0.weight)) == $0.weight }
    }

    /// Only use the old spelling to recognize imports saved before source IDs were recorded.
    func templateFields(legacy: Bool = false) -> (reps: Int, notes: String) {
        let reps = sets.first.map { set in
            legacy || type == "cardio" ? set.reps : WorkoutTemplateService.templateReps(set.reps, isIsolated: set.isIsolated)
        } ?? 0
        let lines = sets.enumerated().map { index, set -> String in
            if type != "cardio", !legacy {
                return WorkoutTemplateService.strengthSetLine(
                    number: index + 1, reps: set.reps, isIsolated: set.isIsolated,
                    weight: set.weight, unit: set.weightUnit, notes: set.notes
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
