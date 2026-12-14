import SwiftUI

struct RetainedHistoryReviewView: View {
    let controller: PersistenceController
    @Environment(\.dismiss) private var dismiss
    @State private var includePhotos = true
    @State private var restoring = false
    @State private var failure: String?

    private var canAddToCurrentHistory: Bool { controller.isUsingRecoveredHistory || controller.isUsingContinuedHistory }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(canAddToCurrentHistory
                        ? "Choose a retained copy to add missing records. Current entries will be kept. Older copies may include records you previously deleted. All original files will be kept."
                        : "Choose a saved copy to recover. A retained copy may exclude later changes. All original files and other copies will be kept.")
                    if canAddToCurrentHistory {
                        Toggle("Include progress photos", isOn: $includePhotos)
                    }
                    if restoring { ProgressView("Recovering saved records…") }
                }
                if controller.retainedHistoryCandidates.isEmpty {
                    Text("No other readable saved copies were found on this device. You can import an external backup from Settings → Backup & Data.")
                }
                ForEach(controller.retainedHistoryCandidates) { candidate in
                    Section {
                        Text(candidate.title).font(.headline)
                        Text(candidate.summary)
                        Button(canAddToCurrentHistory ? "Add Missing Records from This Copy" : "Recover This Copy") {
                            if canAddToCurrentHistory {
                                restoring = true
                                Task {
                                    do {
                                        try await controller.importReviewedRetainedCopy(candidate, includePhotos: includePhotos)
                                        dismiss()
                                    } catch { failure = error.localizedDescription }
                                    restoring = false
                                }
                            } else {
                                dismiss()
                                Task { await controller.recoverRetainedCopy(candidate) }
                            }
                        }
                        .accessibilityIdentifier("storage.recoverCopy")
                        .disabled(restoring)
                    }
                }
            }
            .navigationTitle("Saved History")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(restoring)
                }
            }
            .interactiveDismissDisabled(restoring)
            .alert("Recovery Could Not Finish", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }
}
