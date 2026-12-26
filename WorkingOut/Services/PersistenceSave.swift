import Foundation
import SwiftData
import os

enum PersistenceSave {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.paceandplates", category: "persistence")

    /// A failed operation must not leave partial edits for autosave, or roll back a separate draft.
    static func transaction<Value>(
        _ context: ModelContext,
        save: (ModelContext) throws -> Void = { try $0.save() },
        _ changes: () throws -> Value
    ) throws -> Value {
        if context.hasChanges { try context.save() }
        do {
            let result = try changes()
            try save(context)
            return result
        } catch {
            let modified = context.changedModelsArray + context.deletedModelsArray
            context.rollback()
            for model in modified { refresh(model, in: context) }
            throw error
        }
    }

    // On iOS 26, rollback can leave a retained model showing its failed edits
    // until the next fetch. Refresh that physical row so a retry sees the saved values.
    private static func refresh<Model: PersistentModel>(_ model: Model, in context: ModelContext) {
        let id = model.persistentModelID
        _ = try? context.fetch(FetchDescriptor<Model>(predicate: #Predicate { $0.persistentModelID == id }))
    }

    @discardableResult
    static func commit(
        _ context: ModelContext,
        action: String,
        userMessage: String = "Couldn’t save your changes. Please try again.",
        onFailure: ((String) -> Void)? = nil
    ) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            let nsError = error as NSError
            logger.error(
                "SwiftData save failed action=\(action, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code)"
            )
            onFailure?(userMessage)
            return false
        }
    }
}
