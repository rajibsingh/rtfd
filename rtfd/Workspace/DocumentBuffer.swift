import Foundation

/// In-memory editing buffer and load state for an open Markdown document tab.
struct DocumentBuffer: Equatable, Sendable {
    var text: String
    var isDirty: Bool
    var isLoaded: Bool
    var loadError: String?
    /// Incremented whenever disk content is forcibly loaded/reloaded so the editor knows to replace its text.
    var externalRevision: Int
    /// Set by Phase 5 `DocumentSyncEngine` when an external modification conflicts with unsaved local edits.
    var hasConflict: Bool

    init(
        text: String = "",
        isDirty: Bool = false,
        isLoaded: Bool = false,
        loadError: String? = nil,
        externalRevision: Int = 0,
        hasConflict: Bool = false
    ) {
        self.text = text
        self.isDirty = isDirty
        self.isLoaded = isLoaded
        self.loadError = loadError
        self.externalRevision = externalRevision
        self.hasConflict = hasConflict
    }
}
