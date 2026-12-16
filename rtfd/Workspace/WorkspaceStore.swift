import AppKit
import Observation
import RTFDCore

/// Lean top-level workspace coordinator managing persisted project roots, security-scoped bookmarks,
/// and per-project `TabSession` state while delegating tree/CRUD/watching to `ProjectExplorerController`
/// and buffer/auto-save/conflict management to `DocumentSyncController`.
@MainActor
@Observable
final class WorkspaceStore {
    let formatRegistry: DocumentFormatRegistry
    let preferences: AppPreferences
    let explorerController: ProjectExplorerController
    let syncController: DocumentSyncController
    let formattedWebViewController: ReusableMarkdownWebViewController

    let persistence: WorkspacePersistence
    let bookmarkManager: BookmarkManager

    /// Maintained in alphabetical order on load/add/relink for O(1) UI reads.
    var projects: [ProjectRecord] = []
    var activeProjectID: UUID?
    var sessions: [UUID: TabSession] = [:]

    var resolvedProjectURLs: [UUID: URL] = [:]
    var projectErrors: [UUID: String] = [:]

    /// Incremented to trigger the active viewer/editor find bar (`Cmd+F`).
    var findTriggerNonce: Int = 0
    /// Pending cursor jump & mode request triggered by formatted-preview "Edit Here".
    var pendingEditorNavigation: EditorNavigationRequest?
    /// Non-nil when the user invokes `File > Save` (`⌘S`) on a tab with an unresolved external conflict.
    var pendingConflictSaveAlertTabID: UUID?
    var userErrorMessage: String?

    init(
        formatRegistry: DocumentFormatRegistry = .v1Default,
        preferences: AppPreferences = AppPreferences(),
        persistenceURL: URL? = nil
    ) {
        self.formatRegistry = formatRegistry
        self.preferences = preferences
        self.explorerController = ProjectExplorerController(formatRegistry: formatRegistry)
        self.syncController = DocumentSyncController()
        self.formattedWebViewController = ReusableMarkdownWebViewController()
        self.persistence = WorkspacePersistence(fileURL: persistenceURL ?? Self.defaultPersistenceURL())
        self.bookmarkManager = BookmarkManager()

        self.formattedWebViewController.onOpenLocalDocument = { [weak self] relativePath, fragment in
            self?.openLinkedLocalDocument(relativePath: relativePath, fragment: fragment)
        }
        self.formattedWebViewController.onEditHere = { [weak self] tabID, hit in
            self?.handleEditHere(tabID: tabID, hit: hit)
        }

        loadPersistedWorkspace()
    }

    static func defaultPersistenceURL() -> URL {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDir
            .appendingPathComponent("rtfd", isDirectory: true)
            .appendingPathComponent("workspace.json", isDirectory: false)
    }

    // MARK: - Computed State & Window Presentation

    var activeProject: ProjectRecord? {
        guard let activeProjectID else { return nil }
        return projects.first { $0.id == activeProjectID }
    }

    var activeProjectURL: URL? {
        guard let activeProjectID else { return nil }
        return resolvedProjectURLs[activeProjectID]
    }

    var activeSession: TabSession? {
        guard let activeProjectID else { return nil }
        return sessions[activeProjectID]
    }

    var activeTab: DocumentTab? {
        activeSession?.activeTab
    }

    var activeBuffer: DocumentBuffer? {
        guard let activeTab else { return nil }
        return syncController.buffers[activeTab.id]
    }

    var activeViewMode: DocumentViewMode {
        get { activeTab?.viewMode ?? .formatted }
        set {
            guard let activeProjectID,
                  var session = sessions[activeProjectID],
                  let activeTabID = session.activeTabID,
                  let index = session.openTabs.firstIndex(where: { $0.id == activeTabID })
            else { return }
            if session.openTabs[index].viewMode == newValue { return }
            saveActiveTabIfDirty()
            session.openTabs[index].viewMode = newValue
            sessions[activeProjectID] = session
            persistWorkspace()
        }
    }

    var canToggleSourceView: Bool { activeTab != nil }
    var canCloseActiveTab: Bool { activeTab != nil }

    var canSaveActiveDocument: Bool {
        guard let buffer = activeBuffer, buffer.isLoaded, buffer.loadError == nil else {
            return false
        }
        return true
    }

    /// Drives the standard macOS window close-button dirty dot (`NSWindow.isDocumentEdited`)
    /// and Window menu unsaved bullet whenever any open buffer has unsaved edits or a conflict.
    var isWindowDocumentEdited: Bool {
        syncController.hasAnyUnsavedBuffer
    }

    /// Drives the standard macOS titlebar document proxy icon and `⌘`-click folder path menu.
    var activeDocumentProxyURL: URL? {
        guard let activeTab,
              let rootURL = activeProjectURL,
              activeBuffer?.conflict != .deletedOnDisk
        else { return nil }
        return rootURL.appendingPathComponent(activeTab.relativePath)
    }

    var windowTitle: String {
        if let activeTab {
            return activeTab.title
        }
        if let activeProject {
            return activeProject.displayName
        }
        return "rtfd"
    }

    /// Standard macOS titlebar subtitle (`Edited`) when the active document has unsaved changes.
    var windowSubtitle: String {
        guard let buffer = activeBuffer, buffer.isLoaded else { return "" }
        if buffer.hasConflict {
            return "Edited — Conflict"
        }
        if buffer.isDirty {
            return "Edited"
        }
        return ""
    }

    // MARK: - Persistence & Lifecycle

    func persistWorkspace() {
        let validProjectIDs = Set(projects.map(\.id))
        let snapshot = WorkspaceSnapshot(
            projects: projects,
            activeProjectID: activeProjectID,
            sessions: sessions,
            expandedFolders: explorerController.persistedExpandedFolders(forProjectIDs: validProjectIDs)
        )
        do {
            try persistence.save(snapshot)
        } catch {
            userErrorMessage = "Failed to save workspace state: \(error.localizedDescription)"
        }
    }

    func prepareForTermination() {
        saveAllDirtyTabs()
        bookmarkManager.stopAll()
    }
}
