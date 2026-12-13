import Foundation
import RTFDCore

/// Active conflict state when an external tool modifies or deletes an open file with unsaved local edits.
enum DocumentConflict: Equatable, Sendable {
    case modifiedOnDisk(diskText: String, diskSnapshot: FileSnapshot)
    case deletedOnDisk
}

/// In-memory editing buffer, disk snapshot, and conflict state for an open Markdown document tab.
struct DocumentBuffer: Equatable, Sendable {
    var text: String
    var isDirty: Bool
    var isLoaded: Bool
    var loadError: String?
    /// Incremented whenever disk content is loaded or reloaded so the editor replaces its text cleanly.
    var externalRevision: Int
    /// Last snapshot known to be synchronized with disk (used for pre-write verification & external change checks).
    var lastSyncedSnapshot: FileSnapshot?
    /// Last text known to be synchronized with disk (shares copy-on-write storage with `text` when clean,
    /// allowing undo back to saved content to clear unsaved indicators immediately without rewriting disk).
    var lastSyncedText: String?
    /// Non-nil when an external edit/deletion conflicts with unsaved local edits (pauses auto-save).
    var conflict: DocumentConflict?

    var hasConflict: Bool {
        conflict != nil
    }

    var hasUnsavedChanges: Bool {
        isLoaded && (isDirty || hasConflict)
    }

    init(
        text: String = "",
        isDirty: Bool = false,
        isLoaded: Bool = false,
        loadError: String? = nil,
        externalRevision: Int = 0,
        lastSyncedSnapshot: FileSnapshot? = nil,
        lastSyncedText: String? = nil,
        conflict: DocumentConflict? = nil
    ) {
        self.text = text
        self.isDirty = isDirty
        self.isLoaded = isLoaded
        self.loadError = loadError
        self.externalRevision = externalRevision
        self.lastSyncedSnapshot = lastSyncedSnapshot
        self.lastSyncedText = lastSyncedText
        self.conflict = conflict
    }
}
