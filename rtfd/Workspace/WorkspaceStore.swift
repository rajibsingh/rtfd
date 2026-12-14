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

    private let persistence: WorkspacePersistence
    private let bookmarkManager: BookmarkManager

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

    // MARK: - Computed Views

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
        guard let activeTab,
              let buffer = syncController.buffers[activeTab.id],
              buffer.isLoaded,
              buffer.loadError == nil
        else { return false }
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

    // MARK: - Persistence & Restoration

    private func loadPersistedWorkspace() {
        do {
            let snapshot = try persistence.load()
            projects = snapshot.projects
            sortProjectsInPlace()
            sessions = snapshot.sessions
            explorerController.restoreExpandedFolders(from: snapshot.expandedFolders)

            var didRefreshAnyBookmark = false
            for index in projects.indices {
                let project = projects[index]
                switch bookmarkManager.activate(
                    projectID: project.id,
                    bookmarkData: project.bookmarkData,
                    fallbackPath: project.lastKnownPath
                ) {
                case .success(let resolved):
                    resolvedProjectURLs[project.id] = resolved.url
                    projectErrors.removeValue(forKey: project.id)
                    if let refreshed = resolved.refreshedBookmarkData {
                        projects[index].bookmarkData = refreshed
                        didRefreshAnyBookmark = true
                    }
                    let standardizedPath = resolved.url.standardizedFileURL.path
                    if projects[index].lastKnownPath != standardizedPath {
                        projects[index].lastKnownPath = standardizedPath
                        didRefreshAnyBookmark = true
                    }
                    pruneMissingTabs(for: project.id, rootURL: resolved.url)

                case .failure(let error):
                    projectErrors[project.id] = error.localizedDescription
                }
            }

            if let savedActive = snapshot.activeProjectID,
               projects.contains(where: { $0.id == savedActive })
            {
                activeProjectID = savedActive
            } else {
                activeProjectID = projects.first?.id
            }

            if didRefreshAnyBookmark {
                persistWorkspace()
            }

            activateCurrentProject()
        } catch {
            userErrorMessage = "Failed to load saved workspace: \(error.localizedDescription)"
        }
    }

    private func pruneMissingTabs(for projectID: UUID, rootURL: URL) {
        guard var session = sessions[projectID] else { return }
        let fm = FileManager.default
        let missingIDs = session.openTabs.compactMap { tab -> UUID? in
            let url = rootURL.appendingPathComponent(tab.relativePath)
            return fm.fileExists(atPath: url.path) ? nil : tab.id
        }
        for id in missingIDs {
            session.closeTab(id: id)
        }
        sessions[projectID] = session
    }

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

    private func sortProjectsInPlace() {
        projects.sort {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    private func activateCurrentProject() {
        refreshActiveProjectTree()
        updateActiveProjectFileWatcher()
        ensureActiveTabBufferLoaded()
    }

    // MARK: - Project Management

    private func presentFolderPicker(title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    func presentAddProjectPanel() {
        guard let url = presentFolderPicker(title: "Add Project Folder", prompt: "Add Project") else { return }
        addProject(url: url)
    }

    func addProject(url: URL) {
        let standardizedPath = url.standardizedFileURL.path
        if let existing = projects.first(where: { $0.lastKnownPath == standardizedPath }) {
            selectProject(id: existing.id)
            return
        }

        let bookmarkData: Data?
        do {
            bookmarkData = try bookmarkManager.createBookmark(for: url)
        } catch {
            bookmarkData = nil
            userErrorMessage = "Added project, but could not persist sandbox bookmark: \(error.localizedDescription)"
        }

        let record = ProjectRecord(
            displayName: url.lastPathComponent,
            bookmarkData: bookmarkData,
            lastKnownPath: standardizedPath
        )

        bookmarkManager.registerActiveURL(url, for: record.id, isSecurityScoped: true)
        resolvedProjectURLs[record.id] = url
        projectErrors.removeValue(forKey: record.id)

        saveActiveTabIfDirty()
        projects.append(record)
        sortProjectsInPlace()
        sessions[record.id] = TabSession()
        activeProjectID = record.id

        evictInactiveProjectBuffers()
        persistWorkspace()
        activateCurrentProject()
    }

    func relinkProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        guard let url = presentFolderPicker(
            title: "Relink Project Folder: \(projects[index].displayName)",
            prompt: "Relink Project"
        ) else { return }

        do {
            let bookmark = try bookmarkManager.createBookmark(for: url)
            projects[index].bookmarkData = bookmark
            projects[index].displayName = url.lastPathComponent
            projects[index].lastKnownPath = url.standardizedFileURL.path
            sortProjectsInPlace()

            bookmarkManager.registerActiveURL(url, for: id, isSecurityScoped: true)
            resolvedProjectURLs[id] = url
            projectErrors.removeValue(forKey: id)

            pruneMissingTabs(for: id, rootURL: url)
            persistWorkspace()
            if activeProjectID == id {
                activateCurrentProject()
            }
        } catch {
            userErrorMessage = "Could not relink project folder: \(error.localizedDescription)"
        }
    }

    func selectProject(id: UUID) {
        guard projects.contains(where: { $0.id == id }), activeProjectID != id else { return }
        saveActiveTabIfDirty()
        activeProjectID = id
        if sessions[id] == nil {
            sessions[id] = TabSession()
        }
        evictInactiveProjectBuffers()
        persistWorkspace()
        activateCurrentProject()
    }

    func removeProject(id: UUID) {
        if let session = sessions[id] {
            for tab in session.openTabs {
                discardTabState(for: tab.id)
            }
        }
        bookmarkManager.stopAccessing(projectID: id)
        explorerController.clearState(for: id)
        projects.removeAll { $0.id == id }
        sessions.removeValue(forKey: id)
        resolvedProjectURLs.removeValue(forKey: id)
        projectErrors.removeValue(forKey: id)

        if activeProjectID == id {
            activeProjectID = projects.first?.id
        }

        persistWorkspace()
        activateCurrentProject()
    }

    private func evictInactiveProjectBuffers() {
        let activeTabIDs = Set((activeSession?.openTabs ?? []).map(\.id))
        syncController.evictCleanBuffers(keepingTabIDs: activeTabIDs)
    }

    // MARK: - Explorer Tree & Live File Watching

    func refreshActiveProjectTree() {
        let projectID = activeProjectID
        explorerController.refreshTree(
            for: projectID,
            rootURL: activeProjectURL,
            isStillActive: { [weak self] in self?.activeProjectID == projectID },
            onExpandedFoldersPruned: { [weak self] in
                self?.persistWorkspace()
            },
            onError: { [weak self] message in
                if let projectID {
                    self?.projectErrors[projectID] = message
                }
            }
        )
    }

    func toggleFolderExpanded(_ relativePath: String, in projectID: UUID) {
        explorerController.toggleFolderExpanded(relativePath, in: projectID)
        persistWorkspace()
    }

    private func updateActiveProjectFileWatcher() {
        guard let projectID = activeProjectID, let rootURL = activeProjectURL else {
            explorerController.updateFileWatcher(rootURL: nil) { _ in }
            return
        }

        explorerController.updateFileWatcher(rootURL: rootURL) { [weak self] batch in
            self?.handleFileWatcherEvents(batch, for: projectID)
        }
    }

    private func handleFileWatcherEvents(_ batch: ProjectFileEventBatch, for projectID: UUID) {
        guard activeProjectID == projectID, let rootURL = resolvedProjectURLs[projectID] else { return }

        if batch.hasStructuralChange {
            explorerController.scheduleDebouncedTreeRefresh { [weak self] in
                self?.refreshActiveProjectTree()
            }
        }

        guard let session = sessions[projectID] else { return }
        syncController.handleExternalEvents(
            batch: batch,
            openTabs: session.openTabs,
            rootURL: rootURL,
            onDeletedClean: { [weak self] deletedTabID in
                self?.closeDeletedCleanTab(id: deletedTabID, in: projectID)
            }
        )
    }

    private func closeDeletedCleanTab(id: UUID, in projectID: UUID) {
        discardTabState(for: id)
        guard var session = sessions[projectID] else { return }
        session.closeTab(id: id)
        sessions[projectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    // MARK: - Tab Session Coordination

    private func mutateActiveSession(
        saveFirst: Bool = true,
        loadAfter: Bool = true,
        _ mutation: (inout TabSession) -> Void
    ) {
        guard let activeProjectID else { return }
        if saveFirst {
            saveActiveTabIfDirty()
        }
        var session = sessions[activeProjectID] ?? TabSession()
        mutation(&session)
        sessions[activeProjectID] = session
        persistWorkspace()
        if loadAfter {
            ensureActiveTabBufferLoaded()
        }
    }

    func openFile(relativePath: String, defaultViewMode: DocumentViewMode = .formatted) {
        mutateActiveSession { session in
            session.openOrFocus(relativePath: relativePath, defaultViewMode: defaultViewMode)
        }
    }

    func openLinkedLocalDocument(relativePath: String, fragment: String?) {
        guard let rootURL = activeProjectURL,
              let targetURL = MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: rootURL),
              formatRegistry.isSupported(targetURL),
              FileManager.default.fileExists(atPath: targetURL.path)
        else { return }

        mutateActiveSession { session in
            let tab = session.openOrFocus(relativePath: relativePath, defaultViewMode: .formatted)
            if let fragment {
                formattedWebViewController.pendingFragmentByTab[tab.id] = fragment
            }
        }
    }

    func selectTab(id: UUID) {
        guard activeSession?.activeTabID != id,
              activeSession?.openTabs.contains(where: { $0.id == id }) == true
        else { return }
        mutateActiveSession { session in
            session.activeTabID = id
        }
    }

    func selectPreviousTab() {
        mutateActiveSession { $0.selectPreviousTab() }
    }

    func selectNextTab() {
        mutateActiveSession { $0.selectNextTab() }
    }

    func closeTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }

        if let tab = session.openTabs.first(where: { $0.id == id }),
           let rootURL = resolvedProjectURLs[activeProjectID]
        {
            syncController.saveIfDirtySync(
                tabID: tab.id,
                fileURL: rootURL.appendingPathComponent(tab.relativePath),
                title: tab.title,
                onError: { [weak self] in self?.userErrorMessage = $0 }
            )
            if syncController.buffers[id]?.hasConflict == true {
                session.activeTabID = id
                sessions[activeProjectID] = session
                return
            }
        }

        discardTabState(for: id)
        session.closeTab(id: id)
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func closeActiveTab() {
        guard let activeTab else { return }
        closeTab(id: activeTab.id)
    }

    func toggleSourceView() {
        mutateActiveSession(saveFirst: true, loadAfter: false) { $0.toggleActiveTabViewMode() }
    }

    func triggerFindInActiveDocument() {
        guard activeTab != nil else { return }
        findTriggerNonce += 1
    }

    func revealInFinder(projectID: UUID, relativePath: String? = nil) {
        guard let rootURL = resolvedProjectURLs[projectID] else { return }
        let targetURL = (relativePath?.isEmpty == false)
            ? rootURL.appendingPathComponent(relativePath!)
            : rootURL
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    // MARK: - Document Buffer Forwarding

    func ensureActiveTabBufferLoaded() {
        guard let rootURL = activeProjectURL, let tab = activeTab else { return }
        syncController.ensureLoaded(tab: tab, rootURL: rootURL)
    }

    func retryLoadActiveTab() {
        guard let activeTab else { return }
        discardTabState(for: activeTab.id)
        ensureActiveTabBufferLoaded()
    }

    func updateBufferText(_ newText: String, for tabID: UUID) {
        guard let projectID = activeProjectID else { return }
        syncController.updateText(
            newText,
            for: tabID,
            resolveTarget: { [weak self] in
                guard let self,
                      let rootURL = self.resolvedProjectURLs[projectID],
                      let tab = self.sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
                else { return nil }
                return (rootURL.appendingPathComponent(tab.relativePath), tab.title)
            },
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }

    func saveActiveTabIfDirty() {
        guard let rootURL = activeProjectURL, let tab = activeTab else { return }
        syncController.saveIfDirtySync(
            tabID: tab.id,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            title: tab.title,
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }

    /// Flushes all dirty, non-conflicted open tabs across projects (used on resign, window close, and terminate).
    func saveAllDirtyTabs() {
        for (projectID, session) in sessions {
            guard let rootURL = resolvedProjectURLs[projectID] else { continue }
            for tab in session.openTabs {
                guard let buffer = syncController.buffers[tab.id],
                      buffer.isLoaded,
                      buffer.isDirty,
                      !buffer.hasConflict
                else { continue }
                syncController.saveIfDirtySync(
                    tabID: tab.id,
                    fileURL: rootURL.appendingPathComponent(tab.relativePath),
                    title: tab.title,
                    onError: { [weak self] in self?.userErrorMessage = $0 }
                )
            }
        }
    }

    func saveActiveTabNow() {
        guard let activeTab else { return }
        if syncController.buffers[activeTab.id]?.hasConflict == true {
            pendingConflictSaveAlertTabID = activeTab.id
            return
        }
        saveActiveTabIfDirty()
    }

    func presentSaveAsPanel() {
        guard let activeTab,
              let buffer = syncController.buffers[activeTab.id],
              buffer.isLoaded,
              buffer.loadError == nil
        else { return }

        let panel = NSSavePanel()
        panel.title = "Save As"
        panel.prompt = "Save"
        panel.nameFieldStringValue = activeTab.title
        panel.canCreateDirectories = true

        if let activeProjectURL {
            let currentFileURL = activeProjectURL.appendingPathComponent(activeTab.relativePath)
            panel.directoryURL = currentFileURL.deletingLastPathComponent()
        }

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        let standardizedDest = destinationURL.standardizedFileURL

        do {
            _ = try DocumentSyncEngine.forceSave(text: buffer.text, to: standardizedDest)

            // If saved inside the active project root with a supported format, open it in a tab and refresh Explorer
            if let rootURL = activeProjectURL?.standardizedFileURL {
                let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
                if standardizedDest.path.hasPrefix(rootPrefix) {
                    let relativePath = String(standardizedDest.path.dropFirst(rootPrefix.count))
                    syncController.recordSelfWrite(path: standardizedDest.path)
                    if formatRegistry.isSupported(standardizedDest) {
                        explorerController.expandAncestors(of: relativePath, in: activeProjectID ?? UUID())
                        openFile(relativePath: relativePath, defaultViewMode: activeTab.viewMode)
                    }
                    refreshActiveProjectTree()
                }
            }
        } catch {
            userErrorMessage = "Could not save copy to \"\(destinationURL.lastPathComponent)\": \(error.localizedDescription)"
        }
    }

    func handleEditHere(tabID: UUID, hit: PreviewClickHit) {
        guard let activeProjectID,
              var session = sessions[activeProjectID],
              let index = session.openTabs.firstIndex(where: { $0.id == tabID }),
              let buffer = syncController.buffers[tabID],
              buffer.isLoaded
        else { return }

        let targetOffset = MarkdownSourceMapper.resolveUTF16Offset(in: buffer.text, hit: hit)
        session.activeTabID = tabID
        session.openTabs[index].viewMode = .rawText
        sessions[activeProjectID] = session
        persistWorkspace()

        pendingEditorNavigation = EditorNavigationRequest(
            tabID: tabID,
            utf16Offset: targetOffset,
            enterViInsertMode: true
        )
    }

    func consumeEditorNavigation(id: UUID) {
        if pendingEditorNavigation?.id == id {
            pendingEditorNavigation = nil
        }
    }

    func resolveConflictByReloading(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let tab = sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
        else { return }

        syncController.resolveConflictByReloading(
            tabID: tabID,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            onDeletedDiscard: { [weak self] in
                self?.closeDeletedCleanTab(id: tabID, in: projectID)
            }
        )
    }

    func resolveConflictByKeepingLocal(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let tab = sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
        else { return }

        syncController.resolveConflictByKeepingLocal(
            tabID: tabID,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            title: tab.title,
            onRecreated: { [weak self] in self?.refreshActiveProjectTree() },
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }

    private func discardTabState(for tabID: UUID) {
        syncController.discardBuffer(for: tabID)
        formattedWebViewController.clearScrollState(for: tabID)
    }

    // MARK: - Explorer CRUD Forwarding

    func createFile(named rawName: String, formatID: String?, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.createFile(
            named: rawName,
            formatID: formatID,
            inParentRelativePath: parentRelativePath,
            projectID: activeProjectID,
            rootURL: rootURL
        ) {
        case .success(let created):
            syncController.recordSelfWrite(path: created.standardizedPath)
            openFile(relativePath: created.relativePath, defaultViewMode: .rawText)
            refreshActiveProjectTree()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func createFolder(named rawName: String, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.createFolder(
            named: rawName,
            inParentRelativePath: parentRelativePath,
            projectID: activeProjectID,
            rootURL: rootURL
        ) {
        case .success:
            persistWorkspace()
            refreshActiveProjectTree()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func renameNode(_ node: ExplorerNode, to rawNewName: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.renameNode(node, to: rawNewName, projectID: activeProjectID, rootURL: rootURL) {
        case .success(let newRelativePath):
            guard let newRelativePath else { return }
            if var session = sessions[activeProjectID] {
                session.updatePathsAfterRename(
                    oldRelativePath: node.relativePath,
                    newRelativePath: newRelativePath,
                    isDirectory: node.isDirectory
                )
                sessions[activeProjectID] = session
            }
            persistWorkspace()
            refreshActiveProjectTree()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func trashNode(_ node: ExplorerNode) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.trashNode(node, projectID: activeProjectID, rootURL: rootURL) {
        case .success:
            if var session = sessions[activeProjectID] {
                let before = Set(session.openTabs.map(\.id))
                session.closeTabs(matching: node.relativePath, isDirectory: node.isDirectory)
                let after = Set(session.openTabs.map(\.id))
                for closedID in before.subtracting(after) {
                    discardTabState(for: closedID)
                }
                sessions[activeProjectID] = session
            }
            persistWorkspace()
            refreshActiveProjectTree()
            ensureActiveTabBufferLoaded()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }
}
