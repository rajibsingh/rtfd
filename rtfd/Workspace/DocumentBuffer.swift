import Foundation
import RTFDCore

/// Active conflict state when an external tool modifies or deletes an open file with unsaved local edits.
enum DocumentConflict: Equatable, Sendable {
    case modifiedOnDisk(diskText: String, diskSnapshot: FileSnapshot)
    case deletedOnDisk

    var isDestructiveReload: Bool {
        if case .deletedOnDisk = self { return true }
        return false
    }

    var reloadActionTitle: String {
        switch self {
        case .modifiedOnDisk: "Reload from Disk"
        case .deletedOnDisk: "Discard & Close"
        }
    }

    var keepLocalActionTitle: String {
        switch self {
        case .modifiedOnDisk: "Keep Local Changes"
        case .deletedOnDisk: "Save Local Copy"
        }
    }

    func bannerHeadline(for fileName: String) -> String {
        switch self {
        case .modifiedOnDisk:
            "\"\(fileName)\" changed on disk"
        case .deletedOnDisk:
            "\"\(fileName)\" was deleted on disk"
        }
    }

    var bannerDetail: String {
        switch self {
        case .modifiedOnDisk:
            "Auto-save is paused so your edits and the external changes aren't silently lost."
        case .deletedOnDisk:
            "Auto-save is paused. Save your local copy to recreate the file, or discard your changes."
        }
    }

    var saveAlertMessage: String {
        switch self {
        case .modifiedOnDisk:
            "This file was modified on disk by another tool while you had unsaved edits. Choose whether to reload the disk version or overwrite it with your local changes."
        case .deletedOnDisk:
            "This file was deleted on disk while you had unsaved edits. Save your local copy to recreate it, or discard your changes."
        }
    }
}

/// Observable lifecycle, dirty, and conflict metadata for an open Markdown document tab.
/// Live text storage lives in `DocumentSyncController`'s non-observed table so continuous typing
/// does not trigger redundant whole-window SwiftUI view invalidations.
struct DocumentBuffer: Equatable, Sendable {
    var isDirty: Bool
    var isLoaded: Bool
    var loadError: String?
    /// Incremented whenever disk content is loaded or reloaded so views refresh their text cleanly.
    var externalRevision: Int
    /// Last snapshot known to be synchronized with disk (used for pre-write verification & external change checks).
    var lastSyncedSnapshot: FileSnapshot?
    /// Non-nil when an external edit/deletion conflicts with unsaved local edits (pauses auto-save).
    var conflict: DocumentConflict?

    var hasConflict: Bool {
        conflict != nil
    }

    var hasUnsavedChanges: Bool {
        isLoaded && (isDirty || hasConflict)
    }

    init(
        isDirty: Bool = false,
        isLoaded: Bool = false,
        loadError: String? = nil,
        externalRevision: Int = 0,
        lastSyncedSnapshot: FileSnapshot? = nil,
        conflict: DocumentConflict? = nil
    ) {
        self.isDirty = isDirty
        self.isLoaded = isLoaded
        self.loadError = loadError
        self.externalRevision = externalRevision
        self.lastSyncedSnapshot = lastSyncedSnapshot
        self.conflict = conflict
    }
}
