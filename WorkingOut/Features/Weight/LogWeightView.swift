import SwiftUI
import SwiftData

struct LogWeightView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    
    @State private var weight: Double? // Use optional Double for TextField
    @FocusState private var weightFocused: Bool
    @State private var weightUnit = UnitConverter.canonicalWeightUnit(UserDefaults.standard.string(forKey: "weightUnit") ?? "lbs")
    @State private var saveErrorMessage: String? = nil
    @State private var healthErrorMessage: String? = nil
    @State private var savedEntry: WeightEntry? = nil
    @State private var isSaving = false
    
    private var isInputValid: Bool {
        guard let weight else { return false }
        return weight.isFinite && weight > 0
    }
    
    var body: some View {
        NavigationStack {
            Form {
                if savedEntry != nil {
                    Section("Saved in Pace & Plates") {
                        if let healthErrorMessage {
                            Text(healthErrorMessage)
                            Button("Retry") { syncWeightToHealth() }
                                .accessibilityIdentifier("weight.health.retry")
                            Button("Done") { dismiss() }
                                .accessibilityIdentifier("weight.health.done")
                        } else {
                            ProgressView("Saving to Apple Health…")
                        }
                    }
                } else {
                    HStack {
                        Text("Weight")
                        Spacer()
                        TextField("Enter weight", value: $weight, format: .number)
                            // The floating iPad decimal pad covers Save in this sheet.
                            .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($weightFocused)
                    }

                    Picker("Unit", selection: $weightUnit) {
                        Text("Pounds (lbs)").tag("lbs")
                        Text("Kilograms (kg)").tag("kg")
                    }
                    .accessibilityIdentifier("weight.log.unit")
                }
            }
            .appBackground(AppTheme.gradientWeight)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .gesture(DragGesture().onChanged { _ in dismissKeyboard() })
            // The decimal pad has no return key, so give it an explicit Done.
            .keyboardToolbar(isFocused: weightFocused) {
                weightFocused = false
                dismissKeyboard()
            }
            .navigationTitle("Log Weight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if savedEntry == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { saveWeight() }
                            .disabled(!isInputValid)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onAppear { weightFocused = true }
            .alert("Save Failed", isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { saveErrorMessage = nil }
            } message: {
                Text(saveErrorMessage ?? "Couldn’t save your changes. Please try again.")
            }
        }
    }
    
    private func saveWeight() {
        guard savedEntry == nil, isInputValid, let weightValue = weight else { return }
        
        let newEntry = WeightEntry(weight: weightValue, weightUnit: weightUnit)
        if CoachPersistence.isLocal(modelContext) { newEntry.provenance = "manual" }
        modelContext.insert(newEntry)

        if PersistenceSave.commit(
            modelContext,
            action: "save weight entry",
            onFailure: { message in saveErrorMessage = message }
        ) {
            weightFocused = false
            savedEntry = newEntry
            syncWeightToHealth()
        } else {
            Haptics.notify(.error)
            modelContext.delete(newEntry)
        }
    }

    private func syncWeightToHealth() {
        guard let entry = savedEntry, !isSaving else { return }
        healthErrorMessage = nil
        isSaving = true
        Task {
            do {
                try await HealthKitManager.shared.saveBodyWeight(entry.weight, unit: entry.weightUnit, date: entry.date) { sampleID in
                    if CoachPersistence.isLocal(modelContext) {
                        entry.sourceHealthSampleID = sampleID.uuidString
                        try modelContext.save()
                    }
                }
                isSaving = false
                Haptics.notify(.success)
                dismiss()
            } catch {
                if CoachPersistence.isLocal(modelContext), entry.sourceHealthSampleID != nil {
                    entry.sourceHealthSampleID = nil
                    try? modelContext.save()
                }
                isSaving = false
                Haptics.notify(.error)
                healthErrorMessage = "Your weight was saved in Pace & Plates, but not in Apple Health. \(error.localizedDescription)"
            }
        }
    }
}
